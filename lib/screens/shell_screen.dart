import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../onboarding/real_ui_guide/guide_contract.dart';
import '../onboarding/real_ui_guide/guide_scope.dart';
import '../onboarding/real_ui_guide/guide_guards.dart';
import '../onboarding/real_ui_guide/guide_host.dart';
import '../onboarding/real_ui_guide/guide_providers.dart';
import 'onboarding/legacy_intro_screen.dart';
import '../core/constants.dart';
import '../core/diag_logger.dart';
import '../core/env.dart';
import '../core/launcher_entry_policy.dart';
import '../core/responsive.dart';
import '../data/models/user_settings_model.dart';
import '../data/repositories/settings_repository.dart';
import '../providers/auth_provider.dart';
import '../services/app_permission_service.dart';
import '../services/briefing_scheduler_service.dart';
import '../services/calendar_auto_sync_service.dart';
import '../services/calendar_sync_service.dart';
import '../services/critical_alarm_channel_migration_service.dart';
import '../services/departure_acknowledgement_store.dart';
import '../services/departure_alarm_service.dart';
import '../services/external_calendar_sync_guide_service.dart';
import '../services/feature_tour_service.dart';
import '../services/manual_event_side_effect_service.dart';
import '../core/startup_route_gate.dart';
import '../services/onboarding_startup_gate.dart';
import '../services/interaction_idle_gate.dart';
import '../services/pending_departure_store.dart';
import '../l10n/app_l10n.dart';
import 'calendar/calendar_screen.dart';
import 'home/home_screen.dart';
import 'settings/settings_screen.dart';
import '../widgets/planflow_action_buttons.dart';

bool completeShellRequiredSetup({
  required bool flowCompleted,
  required String flowUserId,
  required AuthProvider auth,
  required StartupRouteGate gate,
}) {
  if (!flowCompleted || !auth.isSignedIn || auth.userId != flowUserId) {
    return false;
  }
  gate.completeRequiredSetup(flowUserId);
  return gate.requiredSetupCompleteFor(flowUserId);
}

// The route-information URI can still be /home after an imperative push.
// Inspect the top match to avoid replacing a user's newer navigation.
Uri _visibleShellRoute(GoRouter router) {
  final configuration = router.routerDelegate.currentConfiguration;
  if (configuration.isEmpty) return router.routeInformationProvider.value.uri;
  RouteMatchBase last = configuration.matches.last;
  while (last is ShellRouteMatch && last.matches.isNotEmpty) {
    last = last.matches.last;
  }
  return last is ImperativeRouteMatch ? last.matches.uri : configuration.uri;
}

const _shellDestinations = <_ShellDestination>[
  _ShellDestination(
    label: '홈',
    icon: Icons.home_outlined,
    selectedIcon: Icons.home,
  ),
  _ShellDestination(
    label: '일정',
    icon: Icons.event_note_outlined,
    selectedIcon: Icons.event_note,
  ),
  _ShellDestination(
    label: '설정',
    icon: Icons.settings_outlined,
    selectedIcon: Icons.settings,
  ),
];

const double _shellTabSwipeEdgeWidth = 24;

enum _ExternalCalendarGuideAction {
  skipGuide,
  dismissStale,
  confirmTutorial,
  decline,
  openSettings
}

class _ShellDestination {
  const _ShellDestination({
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// 온보딩 단계 하나(이름 + 실행 함수).
@visibleForTesting
class OnboardingStage {
  const OnboardingStage(this.name, this.run);

  final String name;
  final Future<void> Function() run;
}

/// 상호작용 화면(라우트 push / 다이얼로그)을 띄운 **직후**, 화면이 닫히기를
/// 기다리지 않고 [releaseGate]를 호출한다.
///
/// `context.push`/`showDialog`는 라우트를 동기적으로 네비게이터 스택에 올리고
/// Future만 나중에 완료시킨다. 따라서 [present] 호출 직후에 게이트를 내려도
///  - push가 먹혔으면 다음 프레임에 새 라우트가 로딩 화면 위를 덮으므로 홈이
///    깜빡이지 않고,
///  - push가 먹히지 않았으면(라우트를 렌더하지 못한 채 Future를 영영 돌려주지
///    않는 실패 경로) 사용자는 "로딩 중" 대신 즉시 홈을 본다.
///
/// "사용자가 화면을 읽는 중"과 "'로딩 중'이 보이는 중"은 상호배타이므로, 이
/// 실패 경로를 presentation timeout(분 단위)에 맡기면 신고된 무한로딩과 사실상
/// 같은 체감이 된다. 그래서 대기 상한이 아니라 게이트 해제 **시점**으로 푼다.
/// [present]가 동기적으로 던지더라도 게이트는 풀린다.
@visibleForTesting
Future<T> presentInteractiveOnboardingScreen<T>(
  Future<T> Function() present,
  void Function() releaseGate,
) {
  try {
    return present();
  } finally {
    releaseGate();
  }
}

/// Reads whether the first-run feature tour is still required. `null` means the
/// preference could not be established (timeout or error), so callers must
/// fail closed and keep onboarding incomplete.
Future<bool?> probeFeatureTourRequirement({
  required Future<bool> Function() read,
  required Duration timeout,
}) async {
  try {
    return await read()
        .then<bool?>((value) => value)
        .timeout(timeout, onTimeout: () => null);
  } catch (_) {
    return null;
  }
}

/// A recreated shell may encounter an onboarding flow already owned by another
/// shell. Only the same account may join that flow, and joining releases this
/// shell's visual gate without claiming that onboarding completed.
@visibleForTesting
bool releaseGateForJoiningOnboardingFlow({
  required String joiningUserId,
  required String? flowUserId,
  required void Function() releaseGate,
}) {
  if (flowUserId != joiningUserId) return false;
  releaseGate();
  return true;
}

/// 온보딩 단계들을 선언 순서대로(앞 단계가 끝나야 다음 단계 시작) 실행하고,
/// 어떤 경로로 끝나든 [releaseGate]를 반드시 호출한다.
///
/// 반환값은 "모든 단계가 중단 없이 끝났는가"(= 세션 완료로 표시해도 되는가)다.
/// 게이트 해제는 이 반환값과 무관하게 보장되므로, UI 잠금 해제와 완료 판정이
/// 분리된다.
@visibleForTesting
Future<bool> runOnboardingStageChain({
  required List<OnboardingStage> stages,
  required bool Function() shouldContinue,
  required void Function() releaseGate,
  required Duration presentationTimeout,
  void Function(String message)? log,
}) async {
  void writeLog(String message) {
    if (log != null) {
      log(message);
      return;
    }
    DiagLogger.log('Onboarding', message);
  }

  try {
    for (final stage in stages) {
      if (!shouldContinue()) {
        return false;
      }
      await _runIsolatedOnboardingStage(stage, presentationTimeout, writeLog);
    }
    return true;
  } catch (error, stackTrace) {
    writeLog('stage chain failed: $error');
    debugPrintStack(stackTrace: stackTrace);
    return false;
  } finally {
    releaseGate();
  }
}

/// 온보딩 단계 하나를 상한 시간·예외로부터 격리해 실행한다.
///
/// 타임아웃이든 예외든 다음 단계로 넘어가고, 어느 경우에도 호출부의 게이트
/// 해제(finally)에 반드시 도달한다. 릴리즈 빌드 logcat에서 어느 단계가 멈췄는지
/// 구분할 수 있도록 start/done/timeout/error를 남긴다.
Future<void> _runIsolatedOnboardingStage(
  OnboardingStage stage,
  Duration timeout,
  void Function(String message) log,
) async {
  log('stage=${stage.name} start');
  var timedOut = false;
  try {
    await stage.run().timeout(
      timeout,
      onTimeout: () {
        timedOut = true;
      },
    );
    log('stage=${stage.name} ${timedOut ? 'timeout' : 'done'}');
  } catch (error, stackTrace) {
    log('stage=${stage.name} error: $error');
    debugPrintStack(stackTrace: stackTrace);
  }
}

class ShellScreen extends StatefulWidget {
  const ShellScreen({
    super.key,
    this.initialIndex = 0,
    this.initialCalendarDate,
    this.suppressInitialCalendarDaySheet = false,
    this.initialSettingsAction,
    this.briefingIsMorning,
    this.authProviderOverride,
    this.startupRouteGateOverride,
    this.featureTourStore,
    this.runPostTourOnboardingStages = true,
    this.runStartupTasks = true,
  });

  final int initialIndex;
  final DateTime? initialCalendarDate;
  final bool suppressInitialCalendarDaySheet;
  final SettingsInitialAction? initialSettingsAction;

  /// When set, the calendar tab runs the briefing inline instead of opening a
  /// separate result page. Null keeps the normal shell behavior.
  final bool? briefingIsMorning;
  @visibleForTesting
  final AuthProvider? authProviderOverride;
  @visibleForTesting
  final StartupRouteGate? startupRouteGateOverride;
  @visibleForTesting
  final FeatureTourStore? featureTourStore;
  @visibleForTesting
  final bool runPostTourOnboardingStages;

  /// Disables only non-onboarding timers/deferred jobs in integration tests.
  /// The signed-in onboarding chain and required feature tour still run.
  @visibleForTesting
  final bool runStartupTasks;

  @visibleForTesting
  static void resetSessionOnboardingStateForTest() {
    _ShellScreenState.resetSessionOnboardingStateForTest();
  }

  @override
  State<ShellScreen> createState() => _ShellScreenState();
}

class _ShellScreenState extends State<ShellScreen> with WidgetsBindingObserver {
  @visibleForTesting
  static void resetSessionOnboardingStateForTest() {
    _sessionOnboardingUserId = null;
    _sessionOnboardingFlow = null;
    _sessionOnboardingFlowUserId = null;
    _sessionDeferredWorkUserId = null;
    _sessionAuthEpoch = 0;
  }

  AuthProvider get _authProvider => widget.authProviderOverride ?? authProvider;
  StartupRouteGate get _routeGate =>
      widget.startupRouteGateOverride ?? startupRouteGate;
  FeatureTourStore get _tourStore =>
      widget.featureTourStore ??
      GuideAccountFeatureTourStore(
          uidProvider: () => _authProvider.userId,
          progress: ProviderScope.containerOf(context, listen: false)
              .read(realUiGuideProgressStoreProvider));
  // GoRouter may recreate ShellScreen for each bottom-tab route. These
  // process/session claims keep that implementation detail from rerunning
  // onboarding and expensive post-onboarding work for the same account.
  static String? _sessionOnboardingUserId;
  static Future<void>? _sessionOnboardingFlow;
  static String? _sessionOnboardingFlowUserId;
  static String? _sessionDeferredWorkUserId;
  // Bumped on every observed auth identity transition. An onboarding flow may
  // only record required-setup completion when no transition happened while
  // it ran (a->b->a must not let the stale 'a' flow complete the new 'a').
  static int _sessionAuthEpoch = 0;

  late int _currentIndex;
  late final List<Widget?> _tabChildren;
  late final ScrollController _homeScrollController;
  final AppPermissionService _permissionService = AppPermissionService();
  final CalendarAutoSyncService _calendarAutoSyncService =
      CalendarAutoSyncService();
  late final ExternalCalendarSyncGuideService _externalCalendarGuideService =
      ExternalCalendarSyncGuideService(
    calendarAutoSyncService: _calendarAutoSyncService,
  );
  final DepartureAlarmService _departureAlarmService =
      const DepartureAlarmService();
  final CriticalAlarmChannelMigrationService _criticalAlarmMigrationService =
      const CriticalAlarmChannelMigrationService();
  final BriefingSchedulerService _briefingSchedulerService =
      BriefingSchedulerService();
  final PendingDepartureStore _pendingDepartureStore =
      const SharedPreferencesPendingDepartureStore();
  final DepartureAcknowledgementStore _departureAckStore =
      const SharedPreferencesDepartureAcknowledgementStore();
  Timer? _pendingDepartureTimer;
  // 45초 타이머·resume·startup 세 경로가 동시에 pending을 읽어 같은 알람 화면을
  // 중복 push하는 레이스를 막는 재진입 가드.
  bool _pendingDepartureCheckInFlight = false;
  bool _checkedPermissionOnboarding = false;
  bool _checkedExternalCalendarGuide = false;
  VoidCallback? _guideHomeStateChanged;
  Completer<bool>? _guideHomeWaiter;
  bool _checkedGoogleCalendarAutoPrompt = false;
  bool _checkedFeatureTour = false;
  bool _requiredFeatureTourConfirmed = true;
  bool _requiredPermissionConfirmed = true;
  bool _postOnboardingStartupTasksQueued = false;
  final OnboardingStartupGate _startupGate = OnboardingStartupGate();
  final InteractionIdleGate _interactionIdleGate = InteractionIdleGate.instance;
  int _startupWorkGeneration = 0;
  String? _observedUserId;
  // 로그인 직후 홈이 깜빡였다가 온보딩으로 넘어가는 플래시를 막기 위해,
  // 온보딩 필요 여부 판단이 끝날 때까지 홈 대신 로딩 화면을 보여준다.
  bool _onboardingDecisionPending = false;

  // 온보딩 단계의 "표시 여부 판단" I/O(prefs·네트워크) 상한.
  // 정상 경로에서는 수십~수백 ms면 끝나고, 이 구간이 멈추면 화면에는 아무것도
  // 뜨지 않은 채 "로딩 중"만 남는다. 느린 기기의 콜드스타트 여유까지 감안해
  // 6초로 잡고, 초과하면 "표시하지 않음"으로 안전하게 판정해 다음 단계로 간다.
  static const Duration _onboardingProbeTimeout = Duration(seconds: 6);

  // 온보딩 단계의 "사용자 상호작용 화면"(투어·권한 온보딩·안내 다이얼로그)
  // 상한. 이 구간은 사용자가 직접 읽고 조작하는 시간이라 초 단위로 끊으면
  // 정상 흐름이 깨진다(투어를 읽는 도중 다음 단계 화면이 위에 push된다).
  // 따라서 라우터/다이얼로그가 결과를 영영 돌려주지 않는 hang만 끊기 위한
  // 최후 상한으로만 쓴다.
  static const Duration _onboardingPresentationTimeout = Duration(minutes: 5);

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _homeScrollController = ScrollController(keepScrollOffset: false);
    _tabChildren = List<Widget?>.filled(3, null);
    _tabChildren[_currentIndex] = _buildTabChild(_currentIndex);
    _observedUserId = _authProvider.userId;
    _onboardingDecisionPending =
        _observedUserId != null && _observedUserId!.isNotEmpty;
    if (_observedUserId != null &&
        _observedUserId!.isNotEmpty &&
        _sessionOnboardingUserId == _observedUserId) {
      _onboardingDecisionPending = false;
    }
    if (_onboardingDecisionPending) {
      _routeGate.beginStartupWorkDeferral();
    }
    if (_observedUserId != null && _observedUserId!.isNotEmpty) {
      // Silent, idempotent account-scoped claim (safe during build).
      _routeGate.beginRequiredSetup(_observedUserId!);
    }
    WidgetsBinding.instance.addObserver(this);
    _authProvider.addListener(_handleAuthChanged);
    HomeTabResetSignal.instance.addListener(_resetHomeTabOnLauncherEntry);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_runSignedInStartupTasks(reason: 'app_start'));
    });
    if (widget.runStartupTasks) {
      _pendingDepartureTimer = Timer.periodic(
        const Duration(seconds: 45),
        (_) => unawaited(_maybeShowPendingDepartureAlarm()),
      );
    }
  }

  @override
  void dispose() {
    final waiter = _guideHomeWaiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete(false);
    _startupWorkGeneration += 1;
    _authProvider.removeListener(_handleAuthChanged);
    HomeTabResetSignal.instance.removeListener(_resetHomeTabOnLauncherEntry);
    WidgetsBinding.instance.removeObserver(this);
    _homeScrollController.dispose();
    _pendingDepartureTimer?.cancel();
    _routeGate.completeStartupWorkDeferral();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _guideHomeStateChanged?.call();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      _guideHomeStateChanged?.call();
      if (_onboardingDecisionPending) return;
      // Resume recovery and deferred startup share one singleflight future.
      // _runAlarmRecovery() internally awaits _refreshDepartureAlarmsAndMonitor()
      // and _maybeShowPendingDepartureAlarm(). Briefing rescheduling is a
      // separate idempotent backstop (scheduleDaily is safe to call on every
      // resume) so it must never be dropped from this branch again — losing
      // it previously caused permanent silence until a cold start.
      if (!widget.runStartupTasks) return;
      unawaited(_routeGate.startupWorkAllowedWhenIdle.then((_) async {
        await _runAlarmRecovery();
        await _ensureBriefingsScheduled(reason: 'app_resumed');
      }));
    }
  }

  /// 출발 전용 알람이 백그라운드/포그라운드 전환 중에 알림 대신 곧바로
  /// 화면으로 뜰 수 있도록, 보류 중인 출발 알람 정보를 확인해 이동한다.
  Future<void> _maybeShowPendingDepartureAlarm() async {
    if (!mounted || _pendingDepartureCheckInFlight) return;
    _pendingDepartureCheckInFlight = true;
    try {
      final pending = await _pendingDepartureStore.read();
      if (pending == null) {
        return;
      }
      final age = DateTime.now().difference(pending.fireAt);
      if (age.isNegative || age > const Duration(minutes: 5)) {
        await _pendingDepartureStore.clear();
        return;
      }
      if (await _departureAckStore.isAcknowledged(pending.eventId)) {
        await _pendingDepartureStore.clear();
        return;
      }
      await _pendingDepartureStore.clear();
      if (!mounted) return;
      final uri = '${AppRoutes.departureAlarm}'
          '?eventId=${Uri.encodeComponent(pending.eventId)}'
          '&title=${Uri.encodeComponent(pending.title)}';
      context.go(uri);
    } finally {
      _pendingDepartureCheckInFlight = false;
    }
  }

  void _handleAuthChanged() {
    final currentUserId = _authProvider.userId;
    if (_observedUserId == currentUserId) {
      return;
    }
    _guideHomeStateChanged?.call();

    _observedUserId = currentUserId;
    _sessionAuthEpoch += 1;
    if (currentUserId != null && currentUserId.isNotEmpty) {
      _routeGate.beginRequiredSetup(currentUserId);
    } else {
      _runOutsideBuild(_routeGate.resetRequiredSetup);
    }
    _checkedPermissionOnboarding = false;
    _checkedExternalCalendarGuide = false;
    _checkedGoogleCalendarAutoPrompt = false;
    _checkedFeatureTour = false;
    _requiredFeatureTourConfirmed = true;
    _requiredPermissionConfirmed = true;
    _postOnboardingStartupTasksQueued = false;
    _startupGate.reset();
    _startupWorkGeneration += 1;

    // Only an actual auth identity transition resets the process-scoped
    // claims. Recreating ShellScreen for a tab change must not reset them.
    _sessionOnboardingUserId = null;
    _sessionOnboardingFlow = null;
    _sessionOnboardingFlowUserId = null;
    _sessionDeferredWorkUserId = null;

    if (!mounted) {
      return;
    }

    setState(() {
      _onboardingDecisionPending =
          currentUserId != null && currentUserId.isNotEmpty;
    });
    if (currentUserId != null && currentUserId.isNotEmpty) {
      _routeGate.beginStartupWorkDeferral();
    } else {
      _routeGate.completeStartupWorkDeferral();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_runSignedInStartupTasks(reason: 'auth_changed'));
      }
    });
  }

  Future<void> _runSignedInStartupTasks({required String reason}) async {
    final userId = _authProvider.userId;
    if (userId == null || userId.isEmpty) {
      // The auth provider can transiently expose an empty id while startup is
      // resolving. Never leave this shell's loading gate up on that path.
      _clearOnboardingGate();
      return;
    }
    _routeGate.beginRequiredSetup(userId);
    final guide = GuideScope.maybeOf(context)?.state.value;
    final replayPending = guide != null &&
        guide.uid == userId &&
        guide.isReplay &&
        guide.isInProgress;
    bool guideChoicePending() => _guideChoicePendingFor(userId);

    if (_sessionOnboardingUserId == userId &&
        !replayPending &&
        !guideChoicePending()) {
      if (mounted && _onboardingDecisionPending) {
        setState(() => _onboardingDecisionPending = false);
      }
      // Already-complete early return: this account finished the required
      // chain earlier in this process. Record it through the same seam (the
      // gate may have been reset by a sign-out while no Shell was mounted).
      completeShellRequiredSetup(
        flowCompleted: true,
        flowUserId: userId,
        auth: _authProvider,
        gate: _routeGate,
      );
      return;
    }
    final inFlight = _sessionOnboardingFlow;
    if (inFlight != null &&
        releaseGateForJoiningOnboardingFlow(
          joiningUserId: userId,
          flowUserId: _sessionOnboardingFlowUserId,
          releaseGate: _clearOnboardingGate,
        )) {
      // The owner continues the single-flight flow. This shell must not wait
      // for an interactive onboarding route's Future: on a first install that
      // can stay pending for the entire visit. Releasing only this instance's
      // visual gate does not mark the session complete or start duplicate work.
      DiagLogger.log(
          'Onboarding', 'joined in-flight flow; local gate released');
      // The 7/7 confirmation can replace the previous shell. Its startup
      // flow cannot present dialogs once it is gone, so let Home take over.
      if (widget.initialIndex == 0 && guideChoicePending()) {
        final authEpoch = _sessionAuthEpoch;
        await inFlight;
        if (mounted &&
            _authProvider.userId == userId &&
            _sessionAuthEpoch == authEpoch &&
            guideChoicePending()) {
          await _runSignedInStartupTasks(reason: reason);
        }
      }
      return;
    }
    if (inFlight != null) {
      // A flow owned by another account is not joinable. Auth transitions
      // invalidate the static pointer, but this check also closes the race
      // where an old future was already read by this method.
      DiagLogger.log(
          'Onboarding', 'ignoring in-flight flow for another account');
    }

    final flow = _performSignedInStartupTasks(reason: reason, userId: userId);
    _sessionOnboardingFlow = flow;
    _sessionOnboardingFlowUserId = userId;
    try {
      await flow;
    } finally {
      if (identical(_sessionOnboardingFlow, flow)) {
        _sessionOnboardingFlow = null;
        _sessionOnboardingFlowUserId = null;
      }
    }
  }

  Future<void> _performSignedInStartupTasks({
    required String reason,
    required String userId,
  }) async {
    final startedAt = DateTime.now();
    final authEpoch = _sessionAuthEpoch;
    var flowCompleted = false;
    try {
      // 단계는 선언 순서대로 순차 실행된다(투어가 끝나야 권한 온보딩이 뜬다).
      // 게이트 해제(UI 잠금 해제)와 완료 판정(세션 캐시 기록)은 분리돼 있다:
      // 해제는 상호작용 화면을 띄우는 순간(_presentInteractive) 또는 체인이
      // 끝나는 순간 중 먼저 오는 쪽에서 일어나고, 완료 판정은 아래 finally에서
      // 체인 전체가 중단 없이 끝났을 때만 한다.
      // The guide holds calendar imports only, never auth/session/profile reads.
      _routeGate.completeStartupWorkDeferral();
      flowCompleted = await runGuideStartupSequence(
        ready: () => waitForGuideState(
            coordinator: GuideScope.maybeOf(context)!,
            uid: userId,
            auth: _authProvider,
            currentUid: () => _authProvider.userId,
            ready: (s) => s.uid == userId),
        intro: _maybeOpenFeatureTour,
        introConfirmed: () => _requiredFeatureTourConfirmed,
        guide: () => _waitForRealGuide(userId),
        sameAccount: () =>
            mounted &&
            _authProvider.userId == userId &&
            authEpoch == _sessionAuthEpoch,
        syncChoice: () => widget.runPostTourOnboardingStages &&
                _guideChoicePendingFor(userId)
            ? _maybeShowExternalCalendarSyncGuide()
            : runOnboardingStageChain(
                stages: <OnboardingStage>[
                  if (widget.runPostTourOnboardingStages) ...<OnboardingStage>[
                    OnboardingStage(
                      'external_calendar_guide',
                      () async {
                        await _maybeShowExternalCalendarSyncGuide();
                      },
                    ),
                  ],
                ],
                // 위젯이 사라졌으면 이후 단계는 의미가 없다. 체인은 false를 돌려주고
                // (세션 완료 표시를 하지 않는다 — 실제로 온보딩을 못 보여줬기 때문)
                // 게이트는 그래도 풀린다.
                shouldContinue: () =>
                    mounted &&
                    _authProvider.userId == userId &&
                    _requiredFeatureTourConfirmed &&
                    _requiredPermissionConfirmed,
                releaseGate: () {
                  if (mounted &&
                      _observedUserId == userId &&
                      _authProvider.userId == userId) {
                    _clearOnboardingGate();
                  }
                },
                presentationTimeout: _onboardingPresentationTimeout,
              ),
      );
    } catch (error, stackTrace) {
      // 어떤 예외도 게이트 해제를 막아선 안 된다. 호출부가 unawaited라
      // 여기서 새면 예외가 그대로 삼켜지고 "로딩 중"만 남는다.
      DiagLogger.log('Onboarding', 'startup tasks failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    } finally {
      // Always release the route gate, including onboarding/prefs exceptions.
      // Nonessential platform work has its own settled-idle permit, so this
      // cannot strand the app behind a permanent startup lock.
      _routeGate.completeStartupWorkDeferral();
      // 이 finally는 mounted와 무관하게 끝까지 실행된다. 그 효과를 정확히
      // 적어 둔다.
      //
      // 실제로 해결되는 것:
      //  - 조기 return으로 이 블록의 뒷부분(세션 완료 표시·진단 로그·후속
      //    작업 큐잉)이 통째로 스킵되지 않는다. 특히 static인
      //    _sessionOnboardingUserId 기록은 인스턴스가 교체돼도 남으므로,
      //    새 인스턴스가 온보딩을 처음부터 다시 돌리는 루프를 끊는다.
      //  - 현재 계정이 계속 같은 경우 살아 있는 인스턴스의 게이트가
      //    반드시 해제된다. 계정 전환 뒤에는 이전 flow가 새 세션의 게이트를
      //    잘못 내리지 않도록 identity를 확인한다.
      //
      //  - 새 인스턴스는 같은 계정의 단일 실행 flow에 합류할 때 기다리지
      //    않고 자기 UI 게이트를 내린다. 원래 소유 인스턴스만 전체 흐름 완료를
      //    기록하므로 route 표시와 세션 완료 판정은 분리된다.
      if (_observedUserId == userId && _authProvider.userId == userId) {
        _clearOnboardingGate();
      }
      if (completeShellRequiredSetup(
          flowCompleted: flowCompleted && authEpoch == _sessionAuthEpoch,
          flowUserId: userId,
          auth: _authProvider,
          gate: _routeGate)) {
        _sessionOnboardingUserId = userId;
      }
      DiagLogger.log(
        'Onboarding',
        'gate released in ${DateTime.now().difference(startedAt).inMilliseconds}ms '
            '(completed=$flowCompleted, mounted=$mounted)',
      );
      if (flowCompleted &&
          widget.runStartupTasks &&
          _authProvider.userId == userId) {
        _queuePostOnboardingStartupTasks(
          reason: reason,
          generation: _startupWorkGeneration,
        );
      }
    }
  }

  /// 상호작용 화면(라우트 push / 다이얼로그)을 띄우면서, 그 화면이 닫히기를
  /// 기다리지 않고 로딩 게이트를 즉시 내린다. 자세한 근거는
  /// [presentInteractiveOnboardingScreen] 문서 참고.
  Future<T> _presentInteractive<T>(Future<T> Function() present) {
    final flowUserId = _sessionOnboardingFlowUserId;
    return presentInteractiveOnboardingScreen(present, () {
      if (flowUserId != null && _authProvider.userId == flowUserId) {
        _clearOnboardingGate();
      }
    });
  }

  void _queuePostOnboardingStartupTasks({
    required String reason,
    required int generation,
  }) {
    final userId = _authProvider.userId;
    if (userId == null ||
        userId.isEmpty ||
        _sessionDeferredWorkUserId == userId) {
      return;
    }
    _sessionDeferredWorkUserId = userId;
    if (_postOnboardingStartupTasksQueued) {
      return;
    }
    _postOnboardingStartupTasksQueued = true;
    unawaited(
      _startupGate
          .runAfterFirstHomeFrame(
        () => _runDeferredStartupTasks(
          reason: reason,
          generation: generation,
        ),
      )
          .catchError((Object error, StackTrace stackTrace) {
        // A failed deferred task must not consume the session claim. The next
        // resume/auth lifecycle can retry after the transient failure.
        if (_sessionDeferredWorkUserId == userId) {
          _sessionDeferredWorkUserId = null;
        }
        _postOnboardingStartupTasksQueued = false;
        DiagLogger.log('Onboarding', 'deferred startup failed; claim cleared');
        debugPrintStack(stackTrace: stackTrace);
      }),
    );
  }

  Future<void> _runDeferredStartupTasks({
    required String reason,
    required int generation,
  }) async {
    DiagLogger.log('Onboarding', 'deferred startup begin reason=$reason');
    final userId = _authProvider.userId;
    if (!mounted ||
        generation != _startupWorkGeneration ||
        userId == null ||
        userId.isEmpty) {
      throw StateError('deferred startup became obsolete');
    }
    // Leave the first home frame completely quiet before releasing the global
    // startup permit. A frame being drawn does not mean the user has stopped
    // interacting, so require a short grace period plus a settled idle window.
    await Future<void>.delayed(const Duration(seconds: 1));
    await _interactionIdleGate.waitForStableIdle();
    if (!mounted ||
        generation != _startupWorkGeneration ||
        _authProvider.userId != userId) {
      DiagLogger.log(
        'Onboarding',
        'deferred startup cancelled before gate release',
      );
      throw StateError('deferred startup became obsolete');
    }
    _routeGate.completeStartupWorkDeferral();
    // CalendarAutoSyncService is owned by PlanFlowApp.  Shell instances can
    // be recreated when navigation changes, so starting it here caused each
    // recreation to compete for the UI isolate and CalDAV parser.
    Future<bool> runWhenIdle(Future<void> Function() work) async {
      final idleGeneration = _interactionIdleGate.generation;
      await _interactionIdleGate.waitForIdle();
      if (!mounted ||
          generation != _startupWorkGeneration ||
          _authProvider.userId != userId ||
          idleGeneration != _interactionIdleGate.generation) {
        DiagLogger.log('Onboarding', 'deferred startup task cancelled');
        throw StateError('deferred startup cancelled by interaction');
      }
      await work();
      return true;
    }

    await runWhenIdle(_migrateFutureCriticalAlarms);
    await runWhenIdle(_runAlarmRecovery);
    await runWhenIdle(() => _ensureBriefingsScheduled(reason: reason));
    if (reason == 'app_start') {
      await runWhenIdle(_maybeRecalculateAllAlarms);
    }
    await runWhenIdle(_maybeAutoConnectGoogleCalendar);
  }

  Future<void> _maybeOpenFeatureTour() async {
    if (_checkedFeatureTour || !mounted) return;
    _checkedFeatureTour = true;
    final store = _tourStore;
    // Preference unavailability must not silently skip the mandatory tour.
    // The stage-chain timeout releases the visual loading gate, while
    // `_requiredFeatureTourConfirmed` keeps this session incomplete.
    final shouldShow = await probeFeatureTourRequirement(
      read: store.shouldShow,
      timeout: _onboardingProbeTimeout,
    );
    if (shouldShow == null) {
      _requiredFeatureTourConfirmed = false;
      DiagLogger.log(
        'Onboarding',
        'feature tour preference unavailable; session remains incomplete',
      );
      return;
    }
    if (shouldShow && mounted) {
      _requiredFeatureTourConfirmed = false;
      // push 호출 즉시 로딩 게이트를 내린다(화면이 닫히기를 기다리지 않는다).
      await _presentInteractive(
        () => Navigator.of(context, rootNavigator: true).push<void>(
          MaterialPageRoute(builder: (_) => LegacyIntroScreen(store: store)),
        ),
      );
      // Do not treat an externally dismissed route (for example, navigation
      // replacing the stack) as completion. Only the tour's final confirmation
      // writes this flag to local storage.
      final stillRequired = await probeFeatureTourRequirement(
        read: store.shouldShow,
        timeout: _onboardingProbeTimeout,
      );
      _requiredFeatureTourConfirmed = stillRequired == false;
      if (stillRequired != false) {
        DiagLogger.log(
          'Onboarding',
          'feature tour completion could not be confirmed; session remains incomplete',
        );
      }
    } else {
      _requiredFeatureTourConfirmed = true;
    }
  }

  Future<void> _waitForRealGuide(String uid) async {
    final coordinator = GuideScope.maybeOf(context);
    if (coordinator == null) throw StateError('Root guide scope unavailable');
    _clearOnboardingGate();
    // The final prompts can start only after the actual detail
    // acknowledgement. Auth changes cancel this waiter.
    Future<void> waitUntil(bool Function(GuideSnapshot) ready) =>
        waitForGuideState(
            coordinator: coordinator,
            uid: uid,
            auth: _authProvider,
            currentUid: () => _authProvider.userId,
            ready: ready);
    await waitUntil((s) => s.uid == uid);
    if (!mounted || _authProvider.userId != uid) return;
    var s = coordinator.state.value;
    if (s.step == GuideStep.intro) {
      await coordinator
          .dispatch(IntroFinished(uid: uid, expectedRevision: s.revision));
    }
    await waitUntil((s) =>
        s.uid == uid &&
        (_isGuideFinalPrompt(s, uid) || s.run == GuideRun.terminal));
  }

  Future<void> _maybeRecalculateAllAlarms() async {
    final userId = _authProvider.userId;
    if (userId == null || userId.isEmpty) return;
    try {
      const key = 'alarm_recalc_last_run';
      final prefs = await SharedPreferences.getInstance();
      final lastRun = prefs.getInt(key) ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastRun < const Duration(hours: 24).inMilliseconds) return;
      await ManualEventSideEffectService().recalculateUpcomingAlarmsForUser(
        userId: userId,
      );
      await prefs.setInt(key, now);
    } catch (error, stackTrace) {
      debugPrint('Alarm recalculation failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  Future<void> _maybeAutoConnectGoogleCalendar() async {
    debugPrint('[GCAL] _maybeAutoConnect 진입');
    if (_checkedGoogleCalendarAutoPrompt || !mounted) {
      debugPrint(
        '[GCAL] return: alreadyChecked=$_checkedGoogleCalendarAutoPrompt '
        'mounted=$mounted',
      );
      return;
    }
    if (_routeGate.calendarSyncHeldFor(_authProvider.userId)) return;
    _checkedGoogleCalendarAutoPrompt = true;

    // Google 계정이 아니면 스킵
    debugPrint('[GCAL] isGoogleAccount=${_authProvider.isGoogleAccount}');
    if (!_authProvider.isGoogleAccount) {
      debugPrint('[GCAL] return: isGoogleAccount=false');
      return;
    }

    final userId = _authProvider.userId;
    debugPrint('[GCAL] userId=$userId');
    if (userId == null || userId.isEmpty) {
      debugPrint('[GCAL] return: userId is null or empty');
      return;
    }

    // Google Calendar 연동 상태 확인
    final calendarSync = CalendarSyncService(
      googleServerClientId: AppEnv.googleServerClientId,
    );
    final status = await calendarSync.getGoogleStatus();
    final isConnected = status.status == CalendarIntegrationStatus.ready ||
        status.status == CalendarIntegrationStatus.synced;
    debugPrint(
      '[GCAL] googleStatus=${status.status} isConnected=$isConnected',
    );
    if (isConnected) {
      // 이미 연동됐으면 종료
      debugPrint('[GCAL] return: already connected');
      return;
    }

    // Startup/resume must never open the account picker. Interactive Google
    // sign-in is reserved for the explicit Calendar sync button in Settings;
    // this status probe is intentionally silent and leaves an unlinked account
    // for the user to connect on demand.
    debugPrint(
      '[GCAL] startup status check complete; interactive sign-in deferred '
      'to explicit Calendar sync action',
    );
  }

  Future<void> _refreshDepartureAlarmsAndMonitor() async {
    final result = await _departureAlarmService.refreshUpcoming();
    await _departureAlarmService.scheduleNextMonitor(
      interval: result.nextMonitorInterval,
    );
  }

  Future<void>? _alarmRecoveryFuture;

  Future<void> _runAlarmRecovery() {
    final existing = _alarmRecoveryFuture;
    if (existing != null) return existing;
    final future = () async {
      await _refreshDepartureAlarmsAndMonitor();
      await _maybeShowPendingDepartureAlarm();
    }();
    late final Future<void> tracked;
    tracked = future.whenComplete(() {
      if (identical(_alarmRecoveryFuture, tracked)) _alarmRecoveryFuture = null;
    });
    _alarmRecoveryFuture = tracked;
    return tracked;
  }

  Future<void> _migrateFutureCriticalAlarms() async {
    final userId = _authProvider.userId;
    if (userId == null || userId.isEmpty) {
      return;
    }
    await _criticalAlarmMigrationService.migrateFutureCriticalAlarmsIfNeeded(
      userId,
    );
  }

  @override
  void didUpdateWidget(covariant ShellScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialIndex != widget.initialIndex &&
        _currentIndex != widget.initialIndex) {
      setState(() {
        _currentIndex = widget.initialIndex;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tabChildren[_currentIndex] == null) {
          setState(() =>
              _tabChildren[_currentIndex] = _buildTabChild(_currentIndex));
        }
      });
    }
    if (oldWidget.initialCalendarDate != widget.initialCalendarDate ||
        oldWidget.suppressInitialCalendarDaySheet !=
            widget.suppressInitialCalendarDaySheet) {
      setState(() {
        if (widget.initialCalendarDate != null) _currentIndex = 1;
        if (_currentIndex == 1 || _tabChildren[1] != null) {
          _tabChildren[1] = _buildTabChild(1);
        }
      });
    }
    _guideHomeStateChanged?.call();
  }

  void _showHomeAtTop() {
    if (!_homeScrollController.hasClients) {
      return;
    }

    _homeScrollController.jumpTo(0);
  }

  void _resetHomeTabOnLauncherEntry() => _goToTab(0);

  void _goToTab(int index) {
    if (index == _currentIndex) {
      return;
    }
    setState(() {
      _currentIndex = index;
    });
    _guideHomeStateChanged?.call();
    // Keep this Shell alive while switching tabs. The inactive tab gets a
    // cheap placeholder for the transition frame and is mounted afterward.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (index == 0) _showHomeAtTop();
      if (_tabChildren[index] == null) {
        setState(() => _tabChildren[index] = _buildTabChild(index));
      }
    });
  }

  void _handleTabSwipe(DragEndDetails details) {
    final velocityX = details.primaryVelocity ?? 0;
    if (velocityX.abs() < 250) {
      return;
    }
    if (velocityX < 0) {
      _goToTab((_currentIndex + 1).clamp(0, 2));
    } else {
      _goToTab((_currentIndex - 1).clamp(0, 2));
    }
  }

  // Retained for contextual permission flows; never inserted into the guide.
  // ignore: unused_element
  Future<void> _maybeOpenPermissionOnboarding() async {
    if (_checkedPermissionOnboarding || !mounted) {
      return;
    }
    _checkedPermissionOnboarding = true;
    _requiredPermissionConfirmed = false;

    final userId = _authProvider.userId;
    if (userId == null || userId.isEmpty) {
      return;
    }

    try {
      // 조회가 멈추면 온보딩을 띄우지 않고 넘어간다(completed=true로 판정).
      // 권한 온보딩은 설정 화면에서 다시 진입할 수 있고, 다음 실행에서 재판정
      // 되므로 "로딩 중"에 갇히는 쪽보다 안전하다.
      final completed = await _permissionService
          .isOnboardingCompleted(userId)
          .timeout(_onboardingProbeTimeout);
      if (!mounted) {
        return;
      }
      // 게이트는 push **직전**이 아니라 **직후**에 내린다. 직전에 내리면 온보딩이
      // 올라오기 전에 홈이 1~2 프레임 깜빡인다(2026-08-12 회귀). 직후에는 이미
      // 라우트가 스택에 올라가 있어 깜빡임이 없고, push가 렌더되지 못한 실패
      // 경로에서도 "로딩 중"이 분 단위로 남지 않는다.
      _requiredPermissionConfirmed = completed;
      if (!completed && mounted) {
        await _presentInteractive(
          () => context.push(AppRoutes.permissionOnboarding),
        );
        // A popped route is not completion. Read back the typed flag the
        // permission screen persists on its finish path (denied optional
        // permissions still finish onboarding); cancel/error stays false.
        if (_authProvider.userId != userId) return;
        final confirmed = await _permissionService
            .isOnboardingCompleted(userId)
            .timeout(_onboardingProbeTimeout);
        if (_authProvider.userId != userId) return;
        _requiredPermissionConfirmed = confirmed;
        if (!confirmed) {
          DiagLogger.log(
            'Onboarding',
            'permission onboarding not confirmed; session remains incomplete',
          );
        }
      }
    } catch (error, stackTrace) {
      debugPrint('Permission onboarding check failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  /// Gate notifications wake the widget-route coordinator and app listeners;
  /// never deliver them while the widget tree is building.
  void _runOutsideBuild(VoidCallback action) {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => action());
      return;
    }
    action();
  }

  void _clearOnboardingGate() {
    if (!_onboardingDecisionPending) {
      return;
    }
    // 플래그 자체는 mounted와 무관하게 항상 내린다. dispose된 위젯에 setState를
    // 부르면 크래시하므로 리빌드 트리거만 mounted로 가드한다.
    _onboardingDecisionPending = false;
    if (mounted) {
      setState(() {});
    }
  }

  bool _guideChoicePendingFor(String uid) {
    final snapshot = GuideScope.maybeOf(context)?.state.value;
    return snapshot != null && _isGuideFinalPrompt(snapshot, uid);
  }

  bool _completionNeedsRetry(GuideSnapshot snapshot) =>
      snapshot.step == GuideStep.completionConfirm &&
      snapshot.run == GuideRun.blocked &&
      snapshot.failureDiagnostic?.kind == GuideFailureKind.progressSaveFailed;

  bool _isGuideFinalPrompt(GuideSnapshot snapshot, String uid) =>
      snapshot.uid == uid &&
      snapshot.sessionId?.isNotEmpty == true &&
      (snapshot.step == GuideStep.completionConfirm ||
          snapshot.step == GuideStep.syncChoiceConfirmed) &&
      (snapshot.run == GuideRun.active ||
          (snapshot.run == GuideRun.paused &&
              snapshot.pauseReason == GuidePauseReason.background) ||
          _completionNeedsRetry(snapshot));

  Future<bool> _waitForGuideHome(
      GoRouter router, bool Function() stillOwnsPrompt,
      {bool Function()? guideReady}) async {
    _clearOnboardingGate();
    final waiter = Completer<bool>();
    void checkRoute() {
      if (waiter.isCompleted) return;
      if (!stillOwnsPrompt()) {
        waiter.complete(false);
      } else if (_currentIndex == 0 &&
          (guideReady?.call() ?? true) &&
          _visibleShellRoute(router).path == AppRoutes.home) {
        final lifecycle = WidgetsBinding.instance.lifecycleState;
        if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
          waiter.complete(true);
        }
      }
    }

    _guideHomeWaiter = waiter;
    _guideHomeStateChanged = checkRoute;
    router.routerDelegate.addListener(checkRoute);
    try {
      checkRoute();
      return await waiter.future;
    } finally {
      router.routerDelegate.removeListener(checkRoute);
      if (identical(_guideHomeWaiter, waiter)) {
        _guideHomeWaiter = null;
        _guideHomeStateChanged = null;
      }
    }
  }

  Future<bool> _maybeShowExternalCalendarSyncGuide() async {
    if (_checkedExternalCalendarGuide || !mounted) {
      return false;
    }
    _checkedExternalCalendarGuide = true;

    final userId = _authProvider.userId;
    if (userId == null || userId.isEmpty) {
      return false;
    }
    final authEpoch = _sessionAuthEpoch;
    bool sameAccount() =>
        mounted &&
        _authProvider.userId == userId &&
        _sessionAuthEpoch == authEpoch;

    final router = GoRouter.of(context);
    final coordinator = GuideScope.maybeOf(context);
    final snapshot = coordinator?.state.value;
    final guideChoice =
        snapshot != null && _isGuideFinalPrompt(snapshot, userId)
            ? snapshot
            : null;
    final syncStore = GuideSyncChoiceStore();
    bool ownsGuide() =>
        sameAccount() &&
        identical(
          context.getInheritedWidgetOfExactType<GuideScope>()?.coordinator,
          coordinator,
        );
    bool sameGuideSession(GuideSnapshot current) =>
        guideChoice != null &&
        current.uid == userId &&
        current.version == guideChoice.version &&
        current.sessionId == guideChoice.sessionId &&
        current.createdEventId == guideChoice.createdEventId &&
        current.isReplay == guideChoice.isReplay;

    Future<GuideSnapshot?> readyGuidePrompt(GuideStep step) async {
      final guide = coordinator!;
      bool stillOwnsStep() {
        final current = guide.state.value;
        return ownsGuide() &&
            sameGuideSession(current) &&
            current.step == step &&
            current.run != GuideRun.terminal;
      }

      // After an unsuccessful retry, the existing recovery UI can restore the
      // same checkpoint. Keep observing it without initiating another retry.
      bool guideReady() {
        final current = guide.state.value;
        return step != GuideStep.completionConfirm ||
            current.run != GuideRun.blocked ||
            !const {
              GuideFailureKind.timeout,
              GuideFailureKind.network,
              GuideFailureKind.backendUnavailable,
            }.contains(current.failureDiagnostic?.kind);
      }

      while (await _waitForGuideHome(router, stillOwnsStep,
          guideReady: guideReady)) {
        if (!stillOwnsStep()) return null;
        final current = guide.state.value;
        if (!guideReady()) continue;
        if (!_isGuideFinalPrompt(current, userId)) return null;
        if (current.run == GuideRun.active || _completionNeedsRetry(current)) {
          return current;
        }
        await guide.dispatch(ResumeRequested(
            uid: userId,
            sessionId: current.sessionId!,
            expectedRevision: current.revision));
        if (identical(guide.state.value, current)) return null;
      }
      return null;
    }

    if (guideChoice != null) {
      // The acknowledgement saves progress before asking the router to go
      // Home. Let that route build before placing either dialog over it.
      await SchedulerBinding.instance.endOfFrame;
      if (!sameAccount()) return false;
    }

    Widget syncDialog(NavigatorState navigator) => AlertDialog(
          title: const Text('외부 캘린더 동기화 안내'),
          content: const Text(
            '기존에 다른 캘린더 프로그램(구글, 네이버, 삼성)을 쓰고 계셨다면 '
            '일정 동기화를 위해 설정탭에서 동기화를 진행해 주세요.',
          ),
          actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
          actions: [
            PlanFlowActionButtons(
              buttons: [
                PlanFlowActionButton(
                  label: '동기화 안 함',
                  onPressed: () =>
                      navigator.pop(_ExternalCalendarGuideAction.decline),
                  type: ActionButtonType.secondary,
                  flex: 1,
                ),
                PlanFlowActionButton(
                  label: '동기화 설정',
                  onPressed: () =>
                      navigator.pop(_ExternalCalendarGuideAction.openSettings),
                  type: ActionButtonType.primary,
                  flex: 1,
                ),
              ],
            ),
          ],
        );

    bool isCurrentGuidePrompt(GuideSnapshot current, GuideStep step) =>
        ownsGuide() &&
        sameGuideSession(current) &&
        current.step == step &&
        _isGuideFinalPrompt(current, userId);

    Future<_ExternalCalendarGuideAction?> presentPrompt(
      GuideStep step, {
      bool needsRetry = false,
    }) async {
      final scope = context.getInheritedWidgetOfExactType<GuideScope>();
      final allowGuideBack =
          guideChoice != null && scope?.allowBackSkip == true;
      final navigator = Navigator.of(context, rootNavigator: true);
      final route = DialogRoute<_ExternalCalendarGuideAction>(
        context: context,
        themes: InheritedTheme.capture(from: context, to: navigator.context),
        barrierDismissible: step != GuideStep.completionConfirm,
        builder: (dialogContext) {
          final dialog = step == GuideStep.completionConfirm
              ? AlertDialog(
                  icon: const Icon(Icons.celebration_outlined),
                  title: const Text('튜토리얼 완료'),
                  content: needsRetry
                      ? const Text('완료 확인을 저장하지 못했어요. 다시 시도해 주세요.')
                      : const Text('모든 튜토리얼이 끝났습니다. 이제 자유롭게 사용해보세요.'),
                  actions: [
                    FilledButton(
                      onPressed: () {
                        if (ModalRoute.isCurrentOf(dialogContext) != true) {
                          return;
                        }
                        navigator
                            .pop(_ExternalCalendarGuideAction.confirmTutorial);
                      },
                      child: Text(needsRetry ? '다시 시도' : '확인'),
                    ),
                  ],
                )
              : syncDialog(navigator);
          if (!allowGuideBack) return dialog;
          return PopScope<_ExternalCalendarGuideAction>(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && ModalRoute.isCurrentOf(dialogContext) == true) {
                navigator.pop(
                  GuideScope.allowBackSkipOf(context) &&
                          isCurrentGuidePrompt(coordinator!.state.value, step)
                      ? _ExternalCalendarGuideAction.skipGuide
                      : _ExternalCalendarGuideAction.dismissStale,
                );
              }
            },
            child: dialog,
          );
        },
      );
      final unregisterBack = guideChoice != null
          ? scope?.registerSyncChoiceRoute?.call(route)
          : null;
      try {
        return await _presentInteractive(() => navigator.push(route));
      } finally {
        unregisterBack?.call();
      }
    }

    Future<bool> leaveGuide(GuideStep step) async {
      final current = coordinator!.state.value;
      if (!GuideScope.allowBackSkipOf(context) ||
          !isCurrentGuidePrompt(current, step)) {
        _checkedExternalCalendarGuide = false;
        return false;
      }
      try {
        await coordinator.terminate(GuideExit.skip);
      } catch (_) {
        // Still check whether the coordinator reached the exit checkpoint.
      }
      bool ownsExit() {
        final latest = coordinator.state.value;
        return ownsGuide() &&
            sameGuideSession(latest) &&
            latest.run == GuideRun.terminal &&
            latest.step == GuideStep.skipped;
      }

      if (!ownsExit()) return false;
      try {
        await syncStore.close(userId);
      } catch (_) {
        // Release the route gate for this process if prefs are unavailable.
      }
      if (!ownsExit()) return false;
      _routeGate.closeGuideChoice(userId);
      return true;
    }

    if (guideChoice?.step == GuideStep.completionConfirm) {
      const step = GuideStep.completionConfirm;
      while (sameAccount()) {
        final before = await readyGuidePrompt(step);
        if (before == null) {
          _checkedExternalCalendarGuide = false;
          return false;
        }
        final action = await presentPrompt(step,
            needsRetry: _completionNeedsRetry(before));
        if (!sameAccount()) return false;
        if (action == _ExternalCalendarGuideAction.skipGuide) {
          return leaveGuide(step);
        }
        final current = coordinator!.state.value;
        if (action == _ExternalCalendarGuideAction.dismissStale ||
            !isCurrentGuidePrompt(current, step)) {
          _checkedExternalCalendarGuide = false;
          return false;
        }
        if (action != _ExternalCalendarGuideAction.confirmTutorial ||
            current.revision != before.revision ||
            _visibleShellRoute(router).path != AppRoutes.home) {
          continue;
        }
        if (_completionNeedsRetry(current)) {
          await coordinator.dispatch(ResumeRequested(
            uid: userId,
            sessionId: current.sessionId!,
            expectedRevision: current.revision,
          ));
          continue;
        }
        if (current.run != GuideRun.active) continue;
        final confirmed = await coordinator.dispatch(GuideCompletionConfirmed(
          uid: userId,
          sessionId: before.sessionId!,
          expectedRevision: before.revision,
        ));
        final latest = coordinator.state.value;
        if (latest.revision != before.revision &&
            isCurrentGuidePrompt(latest, step)) {
          // A failed or suspended write may leave the same completion
          // checkpoint. Show a new prompt rather than replaying its action.
          continue;
        }
        if (!ownsGuide() ||
            !sameGuideSession(confirmed) ||
            confirmed.step != GuideStep.completed ||
            confirmed.run != GuideRun.terminal ||
            !identical(latest, confirmed)) {
          _checkedExternalCalendarGuide = false;
          return false;
        }
        break;
      }
    }

    if (!sameAccount()) return false;
    // Recover checkpoints created by older versions before offering sync.
    if (guideChoice?.step == GuideStep.syncChoiceConfirmed) {
      final current = await readyGuidePrompt(GuideStep.syncChoiceConfirmed);
      if (current == null || !sameAccount()) {
        _checkedExternalCalendarGuide = false;
        return false;
      }
      final completed = await coordinator!.dispatch(SyncChoiceClosed(
          uid: userId,
          sessionId: current.sessionId!,
          expectedRevision: current.revision));
      if (!sameAccount()) return false;
      if (!sameGuideSession(completed) ||
          completed.step != GuideStep.completed ||
          completed.run != GuideRun.terminal) {
        _checkedExternalCalendarGuide = false;
        throw StateError('Guide completion not confirmed');
      }
    }
    final completedGuide = coordinator?.state.value;
    await syncStore.close(userId);
    if (!sameAccount()) return false;
    _routeGate.closeGuideChoice(userId);

    bool ownsOptionalSync() {
      if (!ownsGuide()) return false;
      final current = coordinator?.state.value;
      if (current == null || completedGuide == null) {
        return current == null && completedGuide == null;
      }
      return current.uid == userId &&
          current.run == GuideRun.terminal &&
          !current.isReplay &&
          current.step == completedGuide.step &&
          current.version == completedGuide.version &&
          current.sessionId == completedGuide.sessionId &&
          current.createdEventId == completedGuide.createdEventId;
    }

    if (!ownsOptionalSync()) return sameAccount();
    final shouldShow = await _externalCalendarGuideService
        .shouldShowForUser(userId)
        .timeout(_onboardingProbeTimeout, onTimeout: () => false);
    if (!shouldShow ||
        !ownsOptionalSync() ||
        !await _waitForGuideHome(router, ownsOptionalSync) ||
        !ownsOptionalSync()) {
      return sameAccount();
    }

    final choice = await _presentInteractive(
      () => showDialog<_ExternalCalendarGuideAction>(
        context: context,
        builder: (dialogContext) =>
            syncDialog(Navigator.of(dialogContext, rootNavigator: true)),
      ),
    );
    if (!ownsOptionalSync()) return sameAccount();
    await _externalCalendarGuideService.markSeen(userId).timeout(
          _onboardingProbeTimeout,
          onTimeout: () {},
        );
    if (ownsOptionalSync() && choice == _ExternalCalendarGuideAction.openSettings) {
      router.go('${AppRoutes.settings}?open=naver-caldav');
    }
    return sameAccount();
  }

  /// Google 계정 로그인 사용자이고 Google Calendar가 미연동 상태이면
  /// interactive sync를 1회 자동 호출해 팝업을 띄운다.
  List<NavigationDestination> _buildNavigationBarDestinations() {
    final labels = _localizedDestinationLabels();
    return _shellDestinations.indexed
        .map(
          (entry) => NavigationDestination(
            icon: Icon(entry.$2.icon),
            selectedIcon: Icon(entry.$2.selectedIcon),
            label: labels[entry.$1],
          ),
        )
        .toList(growable: false);
  }

  List<String> _localizedDestinationLabels() {
    final l10n = appL10n(context);
    return <String>[l10n.homeTab, l10n.calendarTab, l10n.settingsTab];
  }

  List<NavigationRailDestination> _buildNavigationRailDestinations() {
    final labels = _localizedDestinationLabels();
    return _shellDestinations.indexed
        .map(
          (entry) => NavigationRailDestination(
            icon: Icon(entry.$2.icon),
            selectedIcon: Icon(entry.$2.selectedIcon),
            label: Text(labels[entry.$1]),
          ),
        )
        .toList(growable: false);
  }

  Widget _buildShellBody() {
    return Stack(
      fit: StackFit.expand,
      children: [
        IndexedStack(
          index: _currentIndex,
          children: List<Widget>.generate(
            3,
            (index) => _tabChildren[index] ?? const SizedBox.shrink(),
          ),
        ),
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: _shellTabSwipeEdgeWidth,
          child: _ShellTabSwipeEdge(
            key: const Key('shell-left-swipe-edge'),
            onHorizontalDragEnd: _handleTabSwipe,
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: _shellTabSwipeEdgeWidth,
          child: _ShellTabSwipeEdge(
            key: const Key('shell-right-swipe-edge'),
            onHorizontalDragEnd: _handleTabSwipe,
          ),
        ),
      ],
    );
  }

  Widget _buildTabChild(int index) {
    switch (index) {
      case 0:
        return HomeScreen(scrollController: _homeScrollController);
      case 1:
        final briefingIsMorning = widget.briefingIsMorning;
        final calendar = CalendarScreen(
          initialDate: widget.initialCalendarDate,
          suppressInitialDaySheet: widget.suppressInitialCalendarDaySheet,
          // The briefing route opens the selected-day agenda sheet itself;
          // the loader lives inside that sheet rather than over the month
          // grid. Normal CalendarScreen callers may still use
          // suppressInitialDaySheet for non-briefing flows.
          briefingIsMorning: briefingIsMorning,
        );
        return calendar;
      case 2:
        return SettingsScreen(
          key: ValueKey<String?>(
            'settings-${_authProvider.userId}-'
            '${widget.initialSettingsAction?.name ?? 'none'}',
          ),
          userId: _authProvider.userId,
          initialAction: widget.initialSettingsAction,
          onTutorialRestarted: _openHomeForTutorialReplay,
        );
      default:
        return const SizedBox.shrink();
    }
  }

  void _openHomeForTutorialReplay(String uid) {
    if (!mounted || _authProvider.userId != uid) return;
    _routeGate.reopenGuideChoice(uid);
    _checkedExternalCalendarGuide = false;
    final router = GoRouter.of(context);
    if (_visibleShellRoute(router).path != AppRoutes.home) {
      router.go(AppRoutes.home);
      return;
    }
    _goToTab(0);
    unawaited(_runSignedInStartupTasks(reason: 'tutorial_replay'));
  }

  Widget _buildBottomNavigationBar() {
    return NavigationBar(
      selectedIndex: _currentIndex,
      onDestinationSelected: _goToTab,
      destinations: _buildNavigationBarDestinations(),
    );
  }

  Widget _buildNavigationRail(PlanFlowResponsiveSize layoutSize) {
    final extended = layoutSize == PlanFlowResponsiveSize.expanded;

    return SafeArea(
      child: NavigationRail(
        selectedIndex: _currentIndex,
        onDestinationSelected: _goToTab,
        labelType: extended ? null : NavigationRailLabelType.selected,
        extended: extended,
        minWidth: 72,
        minExtendedWidth: 208,
        destinations: _buildNavigationRailDestinations(),
      ),
    );
  }

  Future<void> _ensureBriefingsScheduled({required String reason}) async {
    final userId = _authProvider.userId;
    if (userId == null || userId.isEmpty) {
      debugPrint('Briefing schedule skipped ($reason): signed out');
      return;
    }

    try {
      final settings = await _loadBriefingSettings(userId);
      final result = await _briefingSchedulerService.scheduleDaily(
        morningTime: settings.morningBriefingAt,
        eveningTime: settings.eveningBriefingAt,
        userId: userId,
        briefingEnabled: settings.briefingEnabled,
      );
      debugPrint(
        'Briefing schedule ensured ($reason): '
        'morning=${result.morning.scheduledAt.toIso8601String()} '
        'scheduled=${result.morning.scheduled}, '
        'evening=${result.evening.scheduledAt.toIso8601String()} '
        'scheduled=${result.evening.scheduled}, userId=$userId',
      );
    } catch (error, stackTrace) {
      debugPrint('Briefing schedule setup skipped ($reason): $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  Future<UserSettingsModel> _loadBriefingSettings(String userId) async {
    if (!AppEnv.isSupabaseReady) {
      return UserSettingsModel.defaults(userId: userId);
    }

    try {
      final repository = SettingsRepository.supabase();
      return await repository.fetchSettings(userId) ??
          UserSettingsModel.defaults(userId: userId);
    } catch (error, stackTrace) {
      debugPrint('Briefing settings load failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      return UserSettingsModel.defaults(userId: userId);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_onboardingDecisionPending) {
      // 로그인 직후 온보딩 여부 판단 중에는 홈 대신 로딩 화면을 보여줘
      // 홈이 깜빡였다가 온보딩으로 넘어가는 플래시를 막는다.
      return const Scaffold(
        backgroundColor: Colors.white,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('로딩 중'),
            ],
          ),
        ),
      );
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _interactionIdleGate.notifyInteraction(),
      onPointerMove: (_) => _interactionIdleGate.notifyInteraction(),
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) {
            return;
          }
          final skipped = skipActiveGuideOnBack(context);
          if (_currentIndex != 0) {
            if (skipped && GoRouter.maybeOf(context) != null) {
              context.go(AppRoutes.home);
              return;
            }
            setState(() {
              _currentIndex = 0;
            });
            if (_tabChildren[0] == null) {
              setState(() => _tabChildren[0] = _buildTabChild(0));
            }
            return;
          }
          if (!skipped) SystemNavigator.pop();
        },
        child: LayoutBuilder(
          builder: (context, constraints) {
            final windowInfo = PlanFlowResponsive.windowInfoOf(
              context,
              constraints: constraints,
            );
            final layoutSize = windowInfo.sizeClass;
            final useRail = windowInfo.useNavigationRail;

            return Scaffold(
              body: useRail
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildNavigationRail(layoutSize),
                        VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: Theme.of(context).colorScheme.outlineVariant,
                        ),
                        Expanded(child: _buildShellBody()),
                      ],
                    )
                  : _buildShellBody(),
              bottomNavigationBar: useRail ? null : _buildBottomNavigationBar(),
            );
          },
        ),
      ),
    );
  }
}

class _ShellTabSwipeEdge extends StatelessWidget {
  const _ShellTabSwipeEdge({
    super.key,
    required this.onHorizontalDragEnd,
  });

  final GestureDragEndCallback onHorizontalDragEnd;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragEnd: onHorizontalDragEnd,
      child: const SizedBox.expand(),
    );
  }
}
