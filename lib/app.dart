import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kDebugMode, kIsWeb, visibleForTesting;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:go_router/go_router.dart';
import 'package:home_widget/home_widget.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:planflow/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'onboarding/real_ui_guide/guide_contract.dart' show GuideRun;
import 'onboarding/real_ui_guide/guide_host.dart';
import 'services/guide_quota_adapter.dart';
import 'core/constants.dart';
import 'core/diag_logger.dart';
import 'core/env.dart';
import 'core/home_widget_launch_token.dart';
import 'core/launcher_entry_policy.dart';
import 'core/region_settings.dart';
import 'core/router.dart';
import 'core/safe_prefs.dart';
import 'core/startup_route_gate.dart';
import 'core/supabase_auth_options.dart';
import 'core/home_widget_route_coordinator.dart';
import 'core/theme.dart';

// 순수 헬퍼(enum/도착 확인 resolver/queryParametersEqual/소비 게이트)는
// coordinator 파일로 이동했다. 기존에 app.dart에서 이 심볼들을 import하던
// 경로의 호환을 위해 재노출한다.
export 'core/home_widget_route_coordinator.dart'
    show
        HomeWidgetArrivalCheckResult,
        resolveHomeWidgetArrivalCheckResult,
        shouldConsumeHomeWidgetLaunch,
        queryParametersEqual;
export 'core/home_widget_launch_token.dart'
    show shouldIgnoreDuplicateHomeWidgetRoute;
import 'data/repositories/settings_repository.dart';
import 'features/groups/services/group_calendar_widget_service.dart';
import 'providers/auth_provider.dart';
import 'services/calendar_auto_sync_service.dart';
import 'services/app_feedback_service.dart';
import 'services/auth_service.dart';
import 'services/briefing_scheduler_service.dart';
import 'services/event_reminder_channel_migration_service.dart';
import 'services/activity_tracking_service.dart';
import 'services/smart_preparation_payload_migration_service.dart';
import 'services/naver_ics_share_store.dart';
import 'services/naver_ics_share_filter.dart';
import 'services/launch_signal_ledger.dart';
import 'services/notification_service.dart';
import 'services/notification_route_contract.dart';
import 'services/interaction_idle_gate.dart';
import 'services/oauth_callback_handler.dart';
import 'services/update_service.dart';
import 'services/ios_app_store_update_service.dart';
import 'widgets/planflow_action_buttons.dart';
import 'widgets/ios_app_store_update_prompt.dart';

HomeWidgetRouteReadiness resolveAppHomeWidgetReadiness({
  required AuthProvider auth,
  required StartupRouteGate gate,
  required bool supabaseReady,
}) {
  if (!supabaseReady || !auth.hasResolvedInitialSession) {
    return HomeWidgetRouteReadiness.notReady;
  }
  if (!auth.isSignedIn) return HomeWidgetRouteReadiness.needsAuth;
  return gate.requiredSetupCompleteFor(auth.userId)
      ? HomeWidgetRouteReadiness.ready
      : HomeWidgetRouteReadiness.notReady;
}

@visibleForTesting
LauncherEntryAction resolveAppLauncherEntryAction({
  required Uri currentUri,
  required AuthProvider auth,
  required StartupRouteGate gate,
  required bool updateOverlayActive,
}) {
  final uid = auth.userId;
  return resolveLauncherEntryAction(
    currentUri: currentUri,
    signedIn: auth.isSignedIn,
    requiredSetupComplete: gate.requiredSetupCompleteFor(uid),
    guideActive: GuideQuotaRuntime.current(() => uid ?? '')?.state.value.run ==
        GuideRun.active,
    updateOverlayActive: updateOverlayActive,
  );
}

/// Keeps native launcher deliveries monotonic before applying their action.
@visibleForTesting
class LauncherEntrySequenceHandler {
  int? lastSequence;

  bool apply({
    required int? sequence,
    required LauncherEntryAction Function() resolveAction,
    required VoidCallback cancelWidgetRoute,
    required VoidCallback goHome,
  }) {
    if (sequence == null || sequence <= (lastSequence ?? 0)) return false;
    lastSequence = sequence;
    return applyLauncherEntry(
      sequence: sequence,
      resolveAction: resolveAction,
      cancelWidgetRoute: cancelWidgetRoute,
      goHome: goHome,
    );
  }
}

/// Dispatches a consume request only for the current submission.
@visibleForTesting
Future<bool> consumeCurrentHomeWidgetLaunch({
  required ({int sequence, String? nativeToken})? submission,
  required int currentSequence,
  required Future<void> Function(Map<String, String>? arguments) consume,
}) async {
  if (submission == null || submission.sequence != currentSequence) {
    return false;
  }
  // banned-ok: this is a one-time widget launch token, not an authentication secret.
  final token = submission.nativeToken;
  await consume(token == null ? null : {'launchToken': token});
  return true;
}

/// Visible top-of-stack location used for widget-route arrival checks.
///
/// `routeInformationProvider.value` is NOT reliable after an imperative
/// push: once the pushed page is built, go_router (13.x, with
/// optionURLReflectsImperativeAPIs=false) silently reports the base
/// configuration uri (e.g. /home) back into the provider, so an arrival check
/// that runs after the frame sees the base location and re-pushes the target.
/// The delegate's current configuration keeps the pushed match.
Uri currentAppRouterLocation(GoRouter router) {
  final configuration = router.routerDelegate.currentConfiguration;
  if (configuration.isEmpty) {
    return router.routeInformationProvider.value.uri;
  }
  RouteMatchBase last = configuration.matches.last;
  while (last is ShellRouteMatch && last.matches.isNotEmpty) {
    last = last.matches.last;
  }
  if (last is ImperativeRouteMatch) {
    return last.matches.uri;
  }
  return configuration.uri;
}

/// While a resolved signed-in account is still completing required setup
/// (tour/permission onboarding in the Shell), the widget launch hold must not
/// keep suppressing redirects: the app has to reach HOME so the Shell can run
/// that setup. Releasing the hold neither consumes nor navigates the pending
/// target (the coordinator retains it and replays on the gate's completion
/// notification) and re-enables, not bypasses, the normal router guards.
/// Returns true when the hold should be released.
bool shouldReleaseWidgetHoldAwaitingRequiredSetup({
  required HomeWidgetRouteReadiness readiness,
  required AuthProvider auth,
  required StartupRouteGate gate,
  required bool supabaseReady,
}) {
  return readiness == HomeWidgetRouteReadiness.notReady &&
      supabaseReady &&
      auth.hasResolvedInitialSession &&
      auth.isSignedIn &&
      gate.widgetLaunchPending &&
      !gate.requiredSetupCompleteFor(auth.userId);
}

/// Seeds HOME and queues one push owned by the current submission.
/// Capture before seeding: router notifications may synchronously supersede it.
void seedHomeAndDeferHomeWidgetPush({
  required String route,
  required HomeWidgetRouteCoordinator Function() currentCoordinator,
  required bool Function() isMounted,
  required VoidCallback seedHome,
  required void Function(String route) push,
}) {
  final coordinator = currentCoordinator();
  final generation = coordinator.generation;
  seedHome();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!isMounted() ||
        !identical(currentCoordinator(), coordinator) ||
        coordinator.generation != generation ||
        coordinator.pendingRoute != route) {
      return;
    }
    push(route);
  });
  // The post-frame callback only fires when the scheduler next produces a
  // frame. If the binding is idle (e.g. the shared HOME seed is a no-op
  // because the router is already on /home), nothing else requests a new
  // frame, so the queued push is silently dropped. Ask the binding for a
  // visual update AFTER registering the callback so a frame is guaranteed
  // regardless of the binding's prior state. The mounted/coordinator/
  // generation/exact-pending guards remain inside the callback and own the
  // actual push; this line only requests the frame the callback relies on.
  WidgetsBinding.instance.ensureVisualUpdate();
}

const _isolatedGuideQa = bool.fromEnvironment('PLANFLOW_ISOLATED_GUIDE_QA');
const _guideQaPackageName = 'com.fluxstudio.planflow.guideqa';

bool get _isAndroidDebug =>
    kDebugMode && !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

Future<bool> _matchesGuideQaPackage({
  Future<String> Function()? readPackageName,
}) async {
  final packageName = readPackageName == null
      ? (await PackageInfo.fromPlatform()).packageName
      : await readPackageName();
  return packageName == _guideQaPackageName;
}

@visibleForTesting
Future<bool> canSwitchGuideQaAccount({
  bool isolatedGuideQa = _isolatedGuideQa,
  bool? androidDebug,
  Future<String> Function()? readPackageName,
}) async {
  final supportedPlatform = androidDebug ?? _isAndroidDebug;
  if (!isolatedGuideQa || !supportedPlatform) return false;
  try {
    return await _matchesGuideQaPackage(readPackageName: readPackageName);
  } catch (_) {
    return false;
  }
}

@visibleForTesting
({String? uid, bool qaAccountMismatch}) resolveGuideEntry({
  required AuthProvider auth,
  required bool isGuideQa,
  required bool qaPackageCheckPending,
  String expectedQaUid =
      const String.fromEnvironment('PLANFLOW_GUIDE_QA_EXPECTED_UID'),
}) {
  final uid = auth.userId;
  if (qaPackageCheckPending ||
      !auth.hasActiveSession ||
      uid == null ||
      uid.isEmpty) {
    return (uid: null, qaAccountMismatch: false);
  }
  if (isGuideQa && expectedQaUid.isNotEmpty && uid != expectedQaUid) {
    return (uid: null, qaAccountMismatch: true);
  }
  return (uid: uid, qaAccountMismatch: false);
}

@visibleForTesting
class GuideQaAccountSwitch extends ChangeNotifier {
  static const _providerConfirmationTimeout = Duration(seconds: 8);
  static GuideQaAccountSwitch? _explicitSignOutOwner;

  bool _inFlight = false;
  bool _confirming = false;
  bool _disposed = false;
  Completer<void>? _providerSignOutWait;
  ({AuthProvider auth, String uid, VoidCallback listener})? _signOutRecovery;
  bool get inFlight => _inFlight;
  bool get needsSignOutRecovery => _signOutRecovery != null;

  bool canSwitch(AuthProvider auth) =>
      !_disposed &&
      !_confirming &&
      !_inFlight &&
      auth.userId?.isNotEmpty == true &&
      (needsSignOutRecovery ||
          auth.sessionStatus == AuthSessionStatus.active ||
          auth.sessionStatus == AuthSessionStatus.reauthRequired);

  Future<bool> signOut({
    required String uid,
    required AuthProvider auth,
    required AuthSessionClient service,
    Future<bool> Function()? confirmCurrentAccount,
  }) async {
    bool canStart() {
      final owner = _explicitSignOutOwner;
      final recovery = _signOutRecovery;
      final ownsRetry = identical(owner, this) &&
          identical(recovery?.auth, auth) &&
          recovery?.uid == uid;
      return canSwitch(auth) &&
          auth.userId == uid &&
          !PlanFlowAuthLocalStorage.isSessionRemovalAllowed &&
          (ownsRetry ||
              (owner == null &&
                  !PlanFlowAuthLocalStorage.isExplicitSignOutInProgress));
    }
    if (!canStart()) return false;

    final session = service.currentSession;
    final sessionUid = session?.user.id;
    final sdkUid = service.currentUser?.id;
    if (sdkUid != sessionUid) return false;
    final recovery = _signOutRecovery;
    if (recovery != null && session != null) {
      // Retrying provider confirmation must never sign out a new SDK session.
      recovery.listener();
      return false;
    }
    final needsConfirmation = sessionUid != null && sessionUid != uid;

    final sessionChanged = Completer<void>();
    bool signedOut() =>
          auth.userId == null && auth.sessionStatus == AuthSessionStatus.signedOut;
    bool sdkSignedOut() =>
        service.currentSession == null && service.currentUser == null;
    var superseded = false;
    void onAuthChange() {
      final currentUid = auth.userId;
      if (currentUid != null &&
          (currentUid != uid || sessionChanged.isCompleted)) {
        superseded = true;
      }
      if (!sessionChanged.isCompleted && (superseded || signedOut())) {
        sessionChanged.complete();
      }
    }

    var started = false;
    auth.addListener(onAuthChange);
    try {
      if (needsConfirmation) {
        if (confirmCurrentAccount == null) return false;
        _confirming = true;
        if (!await confirmCurrentAccount()) return false;
        _confirming = false;
        // Confirmation applies only to the exact SDK session the user saw.
        if (superseded ||
            !canStart() ||
            !identical(service.currentSession, session) ||
            service.currentUser?.id != sdkUid) {
          return false;
        }
      }

      // Keep the barrier up through the SDK call even if signedOut is published
      // earlier. The existing AuthService signs out the current local session.
      started = true;
      _inFlight = true;
      _explicitSignOutOwner = this;
      PlanFlowAuthLocalStorage.beginExplicitSignOut();
      try {
        final logout = service.signOut();
        if (!_disposed) notifyListeners();
        await logout;
      } catch (_) {
        if (superseded) return false;
        // Revocation may fail after the SDK has already signed out locally.
        if (!sdkSignedOut() || (session == null && !signedOut())) rethrow;
      }

      if (_disposed || superseded || !sdkSignedOut()) return false;
      _providerSignOutWait = sessionChanged;
      await sessionChanged.future.timeout(
        _providerConfirmationTimeout,
        onTimeout: () {},
      );
      if (_disposed || superseded) return false;
      if (signedOut() && sdkSignedOut()) return true;
      // The SDK finished but the provider still has the old account snapshot.
      // Keep input blocked and let the user retry without changing the snapshot.
      if (auth.userId == uid) _trackSignOutRecovery(auth, uid, service);
      return false;
    } finally {
      _providerSignOutWait = null;
      auth.removeListener(onAuthChange);
      _confirming = false;
      if (started) {
        _inFlight = false;
        // AuthProvider must still treat a late signedOut as explicit while
        // the QA recovery barrier owns the old snapshot.
        if (!needsSignOutRecovery) _releaseExplicitSignOut();
        if (!_disposed) notifyListeners();
      }
    }
  }

  void _trackSignOutRecovery(
    AuthProvider auth,
    String uid,
    AuthSessionClient service,
  ) {
    _clearSignOutRecovery();
    void onAuthChange() {
      final hasReplacementSession = auth.hasActiveSession &&
          service.currentSession?.user.id == uid &&
          service.currentUser?.id == uid;
      if (auth.userId == uid && !hasReplacementSession) return;
      _clearSignOutRecovery();
      if (!_disposed) notifyListeners();
    }

    _signOutRecovery = (auth: auth, uid: uid, listener: onAuthChange);
    auth.addListener(onAuthChange);
    onAuthChange();
  }

  void _clearSignOutRecovery() {
    final recovery = _signOutRecovery;
    if (recovery == null) return;
    _signOutRecovery = null;
    recovery.auth.removeListener(recovery.listener);
    if (!_inFlight) _releaseExplicitSignOut();
  }

  void _releaseExplicitSignOut() {
    if (!identical(_explicitSignOutOwner, this)) return;
    _explicitSignOutOwner = null;
    PlanFlowAuthLocalStorage.endExplicitSignOut();
  }

  @override
  void dispose() {
    _disposed = true;
    _clearSignOutRecovery();
    final wait = _providerSignOutWait;
    if (wait != null && !wait.isCompleted) wait.complete();
    super.dispose();
  }
}

@visibleForTesting
class GuideQaAccountSwitchBarrier extends StatelessWidget {
  const GuideQaAccountSwitchBarrier({
    super.key,
    required this.pending,
    required this.child,
    this.onRetry,
  });

  final bool pending;
  final Widget child;
  final VoidCallback? onRetry;

  @visibleForTesting
  static Widget wrap({
    required bool enabled,
    required bool pending,
    required Widget child,
    VoidCallback? onRetry,
  }) =>
      enabled
          ? GuideQaAccountSwitchBarrier(
              pending: pending,
              onRetry: onRetry,
              child: child,
            )
          : child;

  @override
  Widget build(BuildContext context) {
    final blocked = pending || onRetry != null;
    return Stack(fit: StackFit.expand, children: [
      ExcludeFocus(
        excluding: blocked,
        child: ExcludeSemantics(
          excluding: blocked,
          child: IgnorePointer(ignoring: blocked, child: child),
        ),
      ),
      if (blocked) ...[
        const ModalBarrier(dismissible: false, color: Colors.black45),
        SafeArea(
          child: Center(
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (pending) ...[
                      const CircularProgressIndicator(),
                      const SizedBox(height: 12),
                      const Text('계정을 로그아웃하고 있어요. 잠시만 기다려 주세요.'),
                    ] else ...[
                      const Text('로그아웃을 확인하지 못했어요.'),
                      TextButton(
                        onPressed: onRetry,
                        child: const Text('다시 확인'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    ]);
  }
}

class PlanFlowApp extends StatefulWidget {
  const PlanFlowApp({super.key}) : _guideQa = false;

  const PlanFlowApp._forGuideQa({super.key}) : _guideQa = true;

  /// Host QA must opt in at compile time as well as at this call site.
  factory PlanFlowApp.forGuideQa({Key? key}) {
    if (!kDebugMode || !const bool.fromEnvironment('PLANFLOW_GUIDE_QA')) {
      throw StateError('Guide QA requires debug and PLANFLOW_GUIDE_QA=true');
    }
    return PlanFlowApp._forGuideQa(key: key);
  }

  final bool _guideQa;

  @override
  State<PlanFlowApp> createState() => _PlanFlowAppState();
}

class _PlanFlowAppState extends State<PlanFlowApp> {
  static const String _pendingUpdateRestoreRouteKey =
      'startup:update_restore_route';
  static const String _pendingUpdateRestoreSavedAtKey =
      'startup:update_restore_route_saved_at';
  static const int _homeWidgetArrivalMaxAttempts = 10;
  // 라우터/Supabase/세션이 모두 준비될 때까지 기다릴 최대 시간. 이 시간 안에
  // ready가 되지 않으면 pending은 소비되지 않고 RETAINED로 보존된다(타임아웃이
  // 곧 성공/소비를 의미하지 않는다). 도착 확인 재시도(1.2초)보다 훨씬 길게
  // 잡아, 콜드스타트 직후 Supabase 초기화 지연/네트워크 지연으로 readiness가
  // 늦게 도착하는 경우에도 pending URI(선택 date/voice autoStart 포함)가
  // 사라지지 않게 한다.
  static const Duration _homeWidgetReadinessMaxWait = Duration(seconds: 15);
  // RETAINED 상태에서는 auth/gate 변화 또는 foreground resume으로 이벤트
  // 기반 재시도하므로 로그인/온보딩에 무한 갇히지 않는다.

  StreamSubscription<Uri?>? _homeWidgetClickSubscription;
  StreamSubscription<Uri>? _planFlowLinkSubscription;
  StreamSubscription<List<SharedMediaFile>>? _sharedIcsSubscription;
  StreamSubscription<bool>? _foregroundBriefingSubscription;
  Timer? _foregroundBriefingPollTimer;
  bool _reauthSnackBarShown = false;
  // null means this opted-in build has not verified its package yet.
  bool? _verifiedGuideQaPackage =
      _isolatedGuideQa && _isAndroidDebug ? null : false;
  bool _guideQaPackageCheckFailed = false;
  bool get _canSwitchGuideQaAccount => _verifiedGuideQaPackage == true;
  GuideQaAccountSwitch? _qaAccountSwitch;
  GuideQaAccountSwitch get _guideQaAccountSwitch =>
      _qaAccountSwitch ??= GuideQaAccountSwitch();
  late final _guideQaRecoveryChanges =
      Listenable.merge([authProvider, _guideQaAccountSwitch]);
  bool _startupUpdateCheckRunning = false;
  bool _startupUpdateRestoreTaken = false;
  int _startupUpdateCheckGeneration = 0;
  bool _startupSessionSyncRunning = false;
  int _startupSessionSyncGeneration = 0;
  final AppLinks _appLinks = AppLinks();
  final OAuthCallbackHandler _oauthCallbackHandler = OAuthCallbackHandler();
  final CalendarAutoSyncService _calendarAutoSyncService =
      CalendarAutoSyncService();
  final NaverIcsShareStore _naverIcsShareStore = const NaverIcsShareStore();
  bool _briefingDialogShowing = false;
  final NotificationService _notificationService = NotificationService();
  final ActivityTrackingService _activityTrackingService =
      ActivityTrackingService();
  final InteractionIdleGate _interactionIdleGate = InteractionIdleGate.instance;
  late final AppLifecycleListener _lifecycleListener;
  final _homeWidgetLaunchTracker = HomeWidgetLaunchTracker();
  int _homeWidgetSubmitSequence = 0;
  final _launcherEntrySequences = LauncherEntrySequenceHandler();
  int? get _lastLauncherEntrySequence => _launcherEntrySequences.lastSequence;
  late final Future<bool> _initialLauncherEntryCheck;
  late Future<bool> _latestLauncherEntryCheck;
  late final Future<List<void>> _initialWidgetEntryChecks;
  ({int sequence, String? nativeToken})? _activeHomeWidgetSubmission;
  bool? _homeWidgetShouldSeedHomeBase;
  // pending 위젯 라우트의 상태(pending target/generation/deferral/도착 확인/
  // givingUp 보존)를 coordinator가 온전히 소유한다. 앱은 readiness 판정,
  // 실제 네비게이션, 로그인 리다이렉트, 게이트 해제 콜백만 주입한다.
  // givingUp은 이제 소비/clear가 아니라 RETAINED(보존)이며, auth/gate 변화
  // 또는 foreground resume(kickPendingRoute) 때 이벤트 기반으로 재시도한다.
  late final HomeWidgetRouteCoordinator _homeWidgetRouteCoordinator =
      HomeWidgetRouteCoordinator(
    readinessResolver: _resolveHomeWidgetReadiness,
    wakeSignal: Listenable.merge(<Listenable>[authProvider, startupRouteGate]),
    navigate: _navigatePendingHomeWidgetRoute,
    currentUri: () => currentAppRouterLocation(appRouter),
    consume: (_) => _consumeHomeWidgetLaunch(),
    onDeferred: _onHomeWidgetRouteDeferred,
    onTerminal: _onHomeWidgetRouteTerminal,
    arrivalMaxAttempts: _homeWidgetArrivalMaxAttempts,
    readinessTimeout: _homeWidgetReadinessMaxWait,
  );
  final Map<String, Future<void>> _startupLifecycleJobs =
      <String, Future<void>>{};

  @override
  void initState() {
    super.initState();
    if (!widget._guideQa) _oauthCallbackHandler.start();
    authProvider.addListener(_onAuthProviderChange);
    startupRouteGate.addListener(_onStartupRouteGateChange);
    // 보존(retained)된 위젯 라우트가 온보딩 완료 등으로 정확히 목적지에 도착한
    // 경우 확인/소비할 수 있게 한다(확인 전용, 네비게이션/예산 리셋 없음).
    appRouter.routeInformationProvider.addListener(_onRouterLocationChanged);
    appRouter.routerDelegate.addListener(_onRouterLocationChanged);
    if (_verifiedGuideQaPackage == null) {
      unawaited(_enableGuideQaAccountSwitch());
    }
    if (widget._guideQa) return;
    _lifecycleListener = AppLifecycleListener(
      onPause: () {
        unawaited(_deferStartupLifecycleWork(
          'foreground_state',
          () => BriefingSchedulerService.recordAppForegroundState(false),
        ));
      },
      onResume: () {
        final previousLauncherEntry = _lastLauncherEntrySequence;
        final launcherEntry = _latestLauncherEntryCheck = _takeLauncherEntry();
        unawaited(_deferStartupLifecycleWork('resume', () async {
          final handledLauncherEntry = await launcherEntry;
          await _markForegroundAndCheckPendingBriefing();
          if (!handledLauncherEntry &&
              previousLauncherEntry == _lastLauncherEntrySequence) {
            await _resumeHomeWidgetCheck();
          }
          await _activityTrackingService.recordActive();
        }));
        unawaited(_scheduleDeferredSessionSync(reason: 'foreground_idle'));
        unawaited(_scheduleDeferredUpdateCheck());
      },
    );
    _foregroundBriefingSubscription = BriefingSchedulerService
        .foregroundBriefingStream
        .listen(_showForegroundBriefingDialog);
    unawaited(_deferStartupLifecycleWork(
      'initial_briefing',
      _markForegroundAndCheckPendingBriefing,
    ));
    // alarm_service의 알람 콜백은 별도 Dart VM에서 실행되므로 IsolateNameServer가
    // 작동하지 않는다. SharedPreferences pending key를 2초마다 확인해 모달로 전환한다.
    _foregroundBriefingPollTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) {
        // 포그라운드 heartbeat 갱신: 앱이 백그라운드/종료되면 이 타이머가 멈춰
        // heartbeat가 낡고, 알람 콜백이 이를 백그라운드로 판정해 알림을 발화한다.
        unawaited(_deferStartupLifecycleWork('briefing_heartbeat', () async {
          await BriefingSchedulerService.refreshForegroundHeartbeat();
          await BriefingSchedulerService.checkPendingModalTrigger();
        }));
      },
    );
    unawaited(_scheduleDeferredSessionSync(reason: 'startup'));
    unawaited(
        _deferStartupLifecycleWork('shared_ics', _listenForSharedIcsFiles));
    unawaited(_deferStartupLifecycleWork(
      'naver_ics_reminder',
      _notificationService.scheduleMonthlyNaverIcsReminder,
    ));
    // 이전 버전이 예약해 둔 베타 후기 알림은 업데이트 후에도 남을 수
    // 있으므로, 새 예약 없이 기존 예약만 한 번 정리한다.
    unawaited(_deferStartupLifecycleWork(
        'beta_survey_cleanup', _notificationService.cancelBetaSurveyReminder));
    _initialLauncherEntryCheck =
        _latestLauncherEntryCheck = _takeLauncherEntry();
    final initialHomeWidgetCheck = _routeInitialHomeWidgetLaunch();
    unawaited(_routeInitialNotificationLaunch());
    _initialWidgetEntryChecks = Future.wait<void>([
      initialHomeWidgetCheck,
      _listenForPlanFlowDeepLinks(),
    ]);
    _homeWidgetClickSubscription = HomeWidget.widgetClicked.listen((uri) {
      _handleHomeWidgetUri(uri, isProbe: false, source: 'widget_stream');
    });
    unawaited(_scheduleDeferredUpdateCheck());
    unawaited(_deferStartupLifecycleWork(
        'alarm_permissions', _logStartupAlarmPermissions));
  }

  Future<void> _deferStartupLifecycleWork(
    String key,
    Future<void> Function() work,
  ) {
    final existing = _startupLifecycleJobs[key];
    if (existing != null) return existing;
    final future = () async {
      try {
        await startupRouteGate.startupWorkAllowedWhenIdle;
        await work();
      } catch (error, stackTrace) {
        debugPrint('Deferred startup lifecycle work skipped: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
    }();
    late final Future<void> tracked;
    tracked = future.whenComplete(() {
      if (identical(_startupLifecycleJobs[key], tracked)) {
        _startupLifecycleJobs.remove(key);
      }
    });
    _startupLifecycleJobs[key] = tracked;
    return tracked;
  }

  Future<void> _markForegroundAndCheckPendingBriefing() async {
    await BriefingSchedulerService.recordAppForegroundState(true);
    await BriefingSchedulerService.checkPendingModalTrigger();
  }

  /// 앱 시작 시 알림/정확알람 권한 상태를 진단로그에 항상 기록한다.
  /// 전체 알람(브리핑 포함) 미발생의 1차 원인이 권한 거부인지 기기에서 바로 확인용.
  Future<void> _logStartupAlarmPermissions() async {
    try {
      final status = await _notificationService.checkPermissionStatus();
      final pending = await _notificationService.pendingNotificationCount();
      DiagLogger.log(
        'AlarmPerm',
        'startup notifications=${status.notificationsEnabled} '
            'exact=${status.exactAlarmsEnabled} '
            'fullScreen=${status.fullScreenIntentStatus} '
            'pending=$pending',
      );
    } catch (error) {
      DiagLogger.log('AlarmPerm', 'startup check failed: $error');
    }
  }

  Future<void> _syncSessionAndCalendar({required String reason}) async {
    if (startupRouteGate.startupWorkDeferred) {
      return;
    }
    if (!await _waitForInitialAuthResolution()) {
      return;
    }
    final signedIn = await authProvider.syncCurrentSession();
    if (!signedIn) {
      return;
    }
    await _syncRegionSettings();
    unawaited(_activityTrackingService.recordActive());
    unawaited(_runChannelMigrations());
    // 그룹 달력 홈위젯 데이터 사전 갱신: 사용자가 그룹 화면에 진입하지 않고
    // 앱을 정상 실행/재개하기만 해도 gw_groups_json이 채워져 위젯 배치가
    // 가능하도록 한다(개인 위젯이 홈 로드마다 갱신되는 것과 동등). 과거엔
    // GroupEventProvider(그룹 화면 진입 시)에서만 갱신돼, 위젯 배치 시
    // "앱을 먼저 실행해 그룹을 불러오세요"만 뜨고 배치가 안 됐다. refresh()는
    // Android-only·10초 디바운스·내부 예외 catch라 무해하다.
    final gwUserId = authProvider.userId;
    if (gwUserId != null && gwUserId.isNotEmpty) {
      unawaited(GroupCalendarWidgetService().refresh(userId: gwUserId));
    }
    final pendingIcsPaths = await _naverIcsShareStore.takePendingPaths();
    if (pendingIcsPaths.isNotEmpty) {
      appRouter.go(AppRoutes.naverIcsImport, extra: pendingIcsPaths);
      return;
    }
    // Keep the app-level in-flight guard held until the calendar service has
    // actually finished.  Launching this unawaited allowed a second resume
    // or Shell instance to overlap the CalDAV import after the guard cleared.
    if (startupRouteGate.calendarSyncHeldFor(authProvider.userId)) return;
    await _calendarAutoSyncService.syncConnectedCalendars(reason: reason);
  }

  Future<void> _runChannelMigrations() async {
    final userId = authProvider.userId;
    if (userId == null || userId.isEmpty) {
      return;
    }
    try {
      await EventReminderChannelMigrationService()
          .migrateFutureEventRemindersIfNeeded(userId);
    } catch (error, stackTrace) {
      debugPrint('Channel migration skipped: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
    try {
      await SmartPreparationPayloadMigrationService().migrateIfNeeded(userId);
    } catch (error, stackTrace) {
      debugPrint('Smart preparation migration skipped: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  Future<void> _scheduleDeferredSessionSync({required String reason}) async {
    if (!mounted) {
      return;
    }
    final generation = ++_startupSessionSyncGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final graceDelay = (reason == 'startup' || reason == 'foreground_idle')
          ? const Duration(seconds: 4)
          : Duration.zero;
      Future<void>.delayed(graceDelay, () {
        if (!mounted || generation != _startupSessionSyncGeneration) {
          return;
        }
        // Keep the first interactive frames free of network/CalDAV work.  An
        // idle-priority task is automatically postponed while the user is
        // tapping or scrolling, unlike a fixed timer which fires mid-gesture.
        SchedulerBinding.instance.scheduleTask<void>(
          () => _runDeferredSessionSync(generation, reason: reason, attempt: 0),
          Priority.idle,
        );
      });
    });
  }

  void _runDeferredSessionSync(
    int generation, {
    required String reason,
    required int attempt,
  }) {
    if (!mounted || generation != _startupSessionSyncGeneration) {
      return;
    }
    if (!_interactionIdleGate.isIdle) {
      _retryDeferredSessionSync(generation, reason: reason, attempt: attempt);
      return;
    }
    if (_startupSessionSyncRunning) {
      return;
    }
    if (!authProvider.hasResolvedInitialSession ||
        startupRouteGate.startupWorkDeferred) {
      _retryDeferredSessionSync(generation, reason: reason, attempt: attempt);
      return;
    }

    final currentRoute = _currentRouteLocation();
    if (currentRoute == null ||
        currentRoute == AppRoutes.root ||
        _isOnboardingRoute(currentRoute)) {
      _retryDeferredSessionSync(generation, reason: reason, attempt: attempt);
      return;
    }

    unawaited(() async {
      final interactionGeneration = _interactionIdleGate.generation;
      await _interactionIdleGate.waitForIdle();
      if (!mounted ||
          interactionGeneration != _interactionIdleGate.generation ||
          !_interactionIdleGate.isIdle) {
        _retryDeferredSessionSync(generation, reason: reason, attempt: attempt);
        return;
      }
      _startupSessionSyncRunning = true;
      try {
        await _syncSessionAndCalendar(reason: reason);
      } catch (error, stackTrace) {
        debugPrint('Deferred session sync skipped: $error');
        debugPrintStack(stackTrace: stackTrace);
      } finally {
        _startupSessionSyncRunning = false;
      }
    }());
  }

  void _retryDeferredSessionSync(
    int generation, {
    required String reason,
    required int attempt,
  }) {
    if (!mounted || generation != _startupSessionSyncGeneration) {
      return;
    }
    if (attempt >= 20) {
      // Do not abandon the sync after repeated interaction blocks. Wait for
      // one settled idle window, then restart the bounded backoff sequence.
      unawaited(_interactionIdleGate.waitForStableIdle().then((_) {
        _runDeferredSessionSync(generation, reason: reason, attempt: 0);
      }));
      return;
    }
    final delay = Duration(milliseconds: attempt == 0 ? 80 : 160);
    unawaited(
      Future<void>.delayed(delay, () {
        _runDeferredSessionSync(
          generation,
          reason: reason,
          attempt: attempt + 1,
        );
      }),
    );
  }

  Future<void> _scheduleDeferredUpdateCheck() async {
    if (!mounted) {
      return;
    }
    final generation = ++_startupUpdateCheckGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _runDeferredUpdateCheck(generation, attempt: 0);
    });
  }

  void _runDeferredUpdateCheck(
    int generation, {
    required int attempt,
  }) {
    if (!mounted || generation != _startupUpdateCheckGeneration) {
      return;
    }
    if (_startupUpdateCheckRunning) {
      return;
    }

    if (!_canRunDeferredUpdateCheck) {
      _retryDeferredUpdateCheck(generation, attempt: attempt);
      return;
    }

    unawaited(() async {
      await _initialWidgetEntryChecks;
      await _latestLauncherEntryCheck;
      if (!mounted ||
          generation != _startupUpdateCheckGeneration ||
          _startupUpdateCheckRunning) {
        return;
      }
      if (!_canRunDeferredUpdateCheck) {
        _retryDeferredUpdateCheck(generation, attempt: attempt);
        return;
      }

      _startupUpdateCheckRunning = true;
      try {
        bool canRunCurrentCheck() =>
            mounted &&
            generation == _startupUpdateCheckGeneration &&
            _canRunDeferredUpdateCheck;
        final restored = await _restoreStartupUpdateRoute(
          canRestore: () => canRunCurrentCheck() && authProvider.isSignedIn,
        );
        if (!mounted) return;
        if (!canRunCurrentCheck()) {
          _retryDeferredUpdateCheck(_startupUpdateCheckGeneration, attempt: 0);
          return;
        }
        if (restored) {
          _retryDeferredUpdateCheck(generation, attempt: attempt + 1);
          return;
        }

        final currentRoute = currentAppRouterLocation(appRouter).toString();
        await _savePendingUpdateRestoreRoute(currentRoute);
        final started = await UpdateService.checkAndPrompt(
          onIosUpdateAvailable: _showIosUpdatePrompt,
        );
        if (!started) {
          await _clearPendingUpdateRestoreRoute();
        }
      } catch (error, stackTrace) {
        debugPrint('Deferred update check skipped: ${error.runtimeType}');
        debugPrintStack(stackTrace: stackTrace);
      } finally {
        _startupUpdateCheckRunning = false;
      }
    }());
  }

  bool get _canRunDeferredUpdateCheck {
    if (!authProvider.hasResolvedInitialSession ||
        startupRouteGate.startupWorkDeferred) {
      return false;
    }
    final path = currentAppRouterLocation(appRouter).path;
    return path.isNotEmpty &&
        path != AppRoutes.root &&
        !_isOnboardingRoute(path);
  }

  Future<void> _showIosUpdatePrompt(IosAppStoreUpdate update) async {
    final context = appRouter.routerDelegate.navigatorKey.currentContext;
    if (!mounted || context == null || !context.mounted) return;
    await showIosAppStoreUpdatePrompt(
      context: context,
      update: update,
    );
  }

  void _retryDeferredUpdateCheck(
    int generation, {
    required int attempt,
  }) {
    if (!mounted || generation != _startupUpdateCheckGeneration) {
      return;
    }
    if (attempt >= 20) {
      unawaited(_interactionIdleGate.waitForStableIdle().then((_) {
        _runDeferredUpdateCheck(generation, attempt: 0);
      }));
      return;
    }
    final delay = Duration(milliseconds: attempt == 0 ? 80 : 160);
    unawaited(
      Future<void>.delayed(delay, () {
        _runDeferredUpdateCheck(generation, attempt: attempt + 1);
      }),
    );
  }

  String? _currentRouteLocation() {
    try {
      final uri = appRouter.routeInformationProvider.value.uri;
      final path = uri.path.trim();
      if (path.isEmpty) {
        return null;
      }
      final query = uri.hasQuery ? '?${uri.query}' : '';
      return '$path$query';
    } catch (_) {
      return null;
    }
  }

  bool _isOnboardingRoute(String route) {
    return route == AppRoutes.login ||
        route == AppRoutes.permissionOnboarding ||
        route == AppRoutes.featureTour;
  }

  bool _hasExplicitUpdateRestoreEntry() =>
      _lastLauncherEntrySequence != null ||
      _homeWidgetSubmitSequence != 0;

  Future<bool> _restoreStartupUpdateRoute({
    required bool Function() canRestore,
  }) async {
    if (_startupUpdateRestoreTaken) return false;
    // Later checks can save a route for the next process, not for this resume.
    _startupUpdateRestoreTaken = true;
    final prefs = await tryGetPrefs();
    if (!mounted || prefs == null) return false;
    return restoreUpdateRouteForStartup(
      preferences: prefs,
      now: DateTime.now(),
      hasExplicitLaunch: _hasExplicitUpdateRestoreEntry,
      canRestore: canRestore,
      router: appRouter,
    );
  }

  Future<void> _savePendingUpdateRestoreRoute(String route) async {
    final prefs = await tryGetPrefs();
    if (prefs == null) return;
    final sanitized = sanitizeUpdateRestoreRoute(route);
    if (sanitized == null) {
      await _clearPendingUpdateRestoreRoute(prefs);
      return;
    }
    // The route is committed last, so an interrupted write cannot create a
    // new entry without an expiration timestamp.
    if (!await prefs.setInt(
      _pendingUpdateRestoreSavedAtKey,
      DateTime.now().millisecondsSinceEpoch,
    )) {
      return;
    }
    if (!await prefs.setString(_pendingUpdateRestoreRouteKey, sanitized)) {
      await _clearPendingUpdateRestoreRoute(prefs);
    }
  }

  Future<void> _clearPendingUpdateRestoreRoute([
    SharedPreferences? preferences,
  ]) async {
    final prefs = preferences ?? await tryGetPrefs();
    if (prefs == null) return;
    await _removePendingUpdateRestoreRoute(prefs);
  }

  Future<void> _syncRegionSettings() async {
    final userId = authProvider.userId;
    if (userId == null || userId.isEmpty || !AppEnv.isSupabaseReady) {
      return;
    }
    try {
      final settings =
          await SettingsRepository.supabase().fetchSettings(userId);
      if (settings == null) {
        return;
      }
      PlanFlowRegionController.instance.setRegion(
        PlanFlowRegions.byLocaleAndTimeZone(
          countryCode: settings.countryCode,
          localeCode: settings.localeCode,
          timeZoneId: settings.timeZoneId,
        ),
      );
    } catch (error) {
      debugPrint('Region settings sync skipped: $error');
    }
  }

  void _showForegroundBriefingDialog(bool isMorning) {
    if (_briefingDialogShowing) return;
    // 앱 시작 직후에는 splash→home 초기 라우팅(go)이 다이얼로그를 덮어
    // 사용자가 누르기도 전에 사라진다. 라우팅이 안정된 뒤(다음 프레임 + 약간의
    // 지연)에 표시하고, barrierDismissible=false로 실수/초기 전환에 닫히지
    // 않게 한다. pending은 소비되기 전까지 재확인되므로 한 번은 반드시 뜬다.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (!mounted || _briefingDialogShowing) return;
      final context = appRouter.routerDelegate.navigatorKey.currentContext;
      if (context == null || !context.mounted) return;
      _briefingDialogShowing = true;
      // 다이얼로그 표시와 동시에 사전 로드 시작.
      unawaited(
        BriefingSchedulerService().preloadBriefing(isMorning: isMorning),
      );
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: Text(isMorning ? '모닝 브리핑' : '이브닝 브리핑'),
          content: const Text('브리핑 알람이 도착했습니다.\n지금 재생하시겠습니까?'),
          actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
          actions: [
            PlanFlowActionButtons(
              buttons: [
                PlanFlowActionButton(
                  label: '내일 다시',
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    unawaited(_rescheduleBriefingForTomorrow(isMorning));
                  },
                  type: ActionButtonType.secondary,
                  flex: 1,
                ),
                PlanFlowActionButton(
                  label: '재생',
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    final type = isMorning ? 'morning' : 'evening';
                    // 브리핑은 별도 결과 화면으로 이동하지 않고, 일정 탭의
                    // 동일한 달력 위에서 실행한다. 일정 목록을 보면서 들을 수
                    // 있고, 기존 달력/바텀시트 상태도 그대로 유지된다.
                    // 모달 pop과 go를 같은 동기 콜백에서 호출하면 Navigator가
                    // 아직 모달 route를 정리하는 중이라 이동 요청이 유실될 수
                    // 있다. 모달이 실제로 닫힌 다음 프레임에 브리핑 route를
                    // 열어 일정 탭과 선택 날짜 상세 시트를 보장한다.
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (!mounted) return;
                      appRouter.go('${AppRoutes.briefing}?type=$type');
                    });
                  },
                  type: ActionButtonType.primary,
                  flex: 1,
                ),
              ],
            ),
          ],
        ),
      ).whenComplete(() => _briefingDialogShowing = false);
    });
  }

  Future<void> _rescheduleBriefingForTomorrow(bool isMorning) async {
    final scheduled = await BriefingSchedulerService().rescheduleNextBriefing(
      isMorning: isMorning,
    );
    if (!mounted) {
      return;
    }
    final label = isMorning ? '모닝 브리핑' : '이브닝 브리핑';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          scheduled
              ? '$label을 내일 다시 알려드릴게요.'
              : '$label 재알림을 예약하지 못했어요. 알림 권한을 확인해 주세요.',
        ),
      ),
    );
  }

  Future<void> _enableGuideQaAccountSwitch() async {
    try {
      final isGuideQa = await _matchesGuideQaPackage();
      if (mounted) setState(() => _verifiedGuideQaPackage = isGuideQa);
    } catch (_) {
      if (mounted) setState(() => _guideQaPackageCheckFailed = true);
    }
  }

  Widget _guideQaAccountNotice({
    required String? uid,
    required Future<void> Function(String uid)? onSwitchAccount,
  }) {
    return Positioned(
      left: 0,
      top: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: _guideQaPackageCheckFailed
            ? MaterialBanner(
                content: const Text('테스트 앱을 확인하지 못했어요.'),
                actions: [
                  TextButton(
                    onPressed: () {
                      setState(() => _guideQaPackageCheckFailed = false);
                      unawaited(_enableGuideQaAccountSwitch());
                    },
                    child: const Text('다시 확인'),
                  ),
                ],
              )
            : MaterialBanner(
                key: const ValueKey('guide-qa-account-mismatch'),
                content: const Text('튜토리얼을 시작하려면 테스트 계정으로 로그인해 주세요.'),
                actions: [
                  TextButton(
                    onPressed: uid == null || onSwitchAccount == null
                        ? null
                        : () async {
                            try {
                              await onSwitchAccount(uid);
                            } catch (_) {
                              if (!mounted || authProvider.userId != uid) return;
                              AppFeedbackService
                                  .scaffoldMessengerKey.currentState
                                  ?.showSnackBar(const SnackBar(
                                content: Text(
                                  '계정을 바꾸지 못했어요. 설정에서 다시 로그인해 주세요.',
                                ),
                              ));
                            }
                          },
                    child: const Text('계정 바꾸기'),
                  ),
                ],
              ),
      ),
    );
  }

  Future<void> _switchGuideQaAccount(String uid) async {
    if (!_canSwitchGuideQaAccount ||
        !mounted ||
        !_guideQaAccountSwitch.canSwitch(authProvider)) {
      return;
    }
    final service = AuthService();
    var confirmationDismissed = false;
    final retryingConfirmation = _guideQaAccountSwitch.needsSignOutRecovery;
    final signedOut = await _guideQaAccountSwitch.signOut(
      uid: uid,
      auth: authProvider,
      service: service,
      confirmCurrentAccount: () async {
        final confirmed = await _confirmGuideQaCurrentAccount();
        confirmationDismissed = !confirmed;
        return confirmed && mounted;
      },
    );
    if (!mounted || confirmationDismissed) return;
    if (!signedOut) {
      if (authProvider.userId == uid &&
          !retryingConfirmation &&
          !_guideQaAccountSwitch.needsSignOutRecovery) {
        throw StateError('Guide QA account switch did not sign out');
      }
      return;
    }
    if (authProvider.sessionStatus == AuthSessionStatus.signedOut &&
        authProvider.userId == null &&
        service.currentSession == null &&
        service.currentUser == null) {
      appRouter.go(AppRoutes.login);
    }
  }

  Future<void> _retryGuideQaSignOutConfirmation() async {
    final uid = authProvider.userId;
    if (uid == null || !_guideQaAccountSwitch.needsSignOutRecovery) return;
    try {
      await _switchGuideQaAccount(uid);
    } catch (_) {
      // The retry notice remains available if the SDK cannot confirm logout.
    }
  }

  Future<bool> _confirmGuideQaCurrentAccount() async {
    final context = appRouter.routerDelegate.navigatorKey.currentContext;
    if (context == null || !context.mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('계정 바꾸기'),
            content: const Text(
              '표시된 계정과 현재 로그인 세션이 달라요. '
              '이 기기의 현재 세션에서 로그아웃하고 QA 계정으로 다시 로그인할까요?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('취소'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('로그아웃'),
              ),
            ],
          ),
        ) ??
        false;
  }

  void _onAuthProviderChange() {
    if (!authProvider.isSignedIn) startupRouteGate.resetRequiredSetup();
    if (authProvider.hasResolvedInitialSession &&
        authProvider.hasAttemptedStartupSync &&
        authProvider.needsReauthentication &&
        authProvider.hasAccountSnapshot &&
        !_reauthSnackBarShown) {
      _reauthSnackBarShown = true;
      // 로그인 화면으로 강제 이동하지 않고, 앱 내에서 배너로 안내
      AppFeedbackService.scaffoldMessengerKey.currentState?.showSnackBar(
        SnackBar(
          content: const Text('세션이 만료되었어요. 설정에서 다시 로그인해 주세요.'),
          action: SnackBarAction(
            label: '재로그인',
            onPressed: () => appRouter.go(AppRoutes.login),
          ),
          duration: const Duration(seconds: 10),
        ),
      );
    } else if (authProvider.isSignedIn) {
      // 정상 로그인 복구 시 플래그 리셋
      _reauthSnackBarShown = false;
    }
    if (widget._guideQa) return;
    unawaited(_scheduleDeferredSessionSync(reason: 'auth_changed'));
    unawaited(_scheduleDeferredUpdateCheck());
  }

  void _onRouterLocationChanged() {
    if (!widget._guideQa) _homeWidgetRouteCoordinator.notifyLocationChanged();
  }

  void _onStartupRouteGateChange() {
    if (widget._guideQa) return;
    unawaited(_scheduleDeferredSessionSync(reason: 'startup_gate'));
    unawaited(_scheduleDeferredUpdateCheck());
  }

  @override
  void dispose() {
    _qaAccountSwitch?.dispose();
    authProvider.removeListener(_onAuthProviderChange);
    startupRouteGate.removeListener(_onStartupRouteGateChange);
    appRouter.routeInformationProvider.removeListener(_onRouterLocationChanged);
    appRouter.routerDelegate.removeListener(_onRouterLocationChanged);
    // coordinator가 소유한 타이머/리스너와 pending 상태까지 함께 정리한다.
    if (!widget._guideQa) _homeWidgetRouteCoordinator.dispose();
    _homeWidgetClickSubscription?.cancel();
    _planFlowLinkSubscription?.cancel();
    _sharedIcsSubscription?.cancel();
    _foregroundBriefingSubscription?.cancel();
    _foregroundBriefingPollTimer?.cancel();
    if (!widget._guideQa) {
      unawaited(_oauthCallbackHandler.dispose());
      unawaited(BriefingSchedulerService.recordAppForegroundState(false));
      _lifecycleListener.dispose();
    }
    super.dispose();
  }

  Future<void> _listenForSharedIcsFiles() async {
    _sharedIcsSubscription = ReceiveSharingIntent.instance
        .getMediaStream()
        .listen(_handleSharedMediaFiles, onError: (Object error, stackTrace) {
      DiagLogger.log('LaunchSignal',
          'ics-share source=stream files=0 candidates=0 mimes=[] exts=[] decision=stream-error');
    });

    final initialMedia = await ReceiveSharingIntent.instance.getInitialMedia();
    if (initialMedia.isNotEmpty) {
      try {
        await _handleSharedMediaFiles(initialMedia, source: 'initial');
      } finally {
        await ReceiveSharingIntent.instance.reset();
      }
    }
  }

  Future<void> _handleSharedMediaFiles(List<SharedMediaFile> files,
      {String source = 'stream'}) async {
    final paths = files
        .where(_isIcsShare)
        .map((file) => file.path.trim())
        .where((path) => path.isNotEmpty)
        .toSet()
        .toList(growable: false);
    void logDecision(String decision) {
      const knownMimes = <String>{
        'text/calendar',
        'text/x-vcalendar',
        'application/ics',
        'application/octet-stream',
        'application/pdf',
        'image/png',
        'image/jpeg',
      };
      final mimes = files
          .map((file) {
            final mime = file.mimeType?.trim().toLowerCase() ?? '';
            return mime.isEmpty
                ? 'none'
                : knownMimes.contains(mime)
                    ? mime
                    : 'other';
          })
          .toSet()
          .toList()
        ..sort();
      final exts = files
          .map((file) {
            final path = file.path.trim().toLowerCase();
            for (final ext in const [
              'ics',
              'pdf',
              'png',
              'jpg',
              'jpeg',
              'txt'
            ]) {
              if (path.endsWith('.$ext')) return ext;
            }
            return 'other';
          })
          .toSet()
          .toList()
        ..sort();
      DiagLogger.log(
          'LaunchSignal',
          'ics-share source=$source files=${files.length} candidates=${paths.length} '
              'mimes=$mimes exts=$exts decision=$decision');
    }

    final decision = await decideIcsShare(
      source: source,
      paths: paths,
      ledger: LaunchSignalLedger(),
    );
    logDecision(switch (decision) {
      IcsShareDecision.noCandidate => 'no-candidate',
      IcsShareDecision.skipMissingFile => 'skip-missing-file',
      IcsShareDecision.skipAlreadyHandled => 'skip-already-handled',
      IcsShareDecision.route => 'route',
    });
    if (decision != IcsShareDecision.route) return;

    if (!await _waitForInitialAuthResolution()) {
      await _naverIcsShareStore.savePendingPaths(paths);
      appRouter.go(AppRoutes.login);
      return;
    }

    final signedIn =
        authProvider.isSignedIn || await authProvider.syncCurrentSession();
    if (!signedIn) {
      await _naverIcsShareStore.savePendingPaths(paths);
      appRouter.go(AppRoutes.login);
      return;
    }

    appRouter.go(AppRoutes.naverIcsImport, extra: paths);
  }

  Future<bool> _waitForInitialAuthResolution() async {
    if (!AppEnv.isSupabaseReady || authProvider.hasResolvedInitialSession) {
      return true;
    }
    final resolved = await authProvider.waitForInitialSessionResolution();
    if (!resolved) {
      debugPrint('Session sync deferred: initial auth unresolved');
    }
    return resolved;
  }

  bool _isIcsShare(SharedMediaFile file) {
    return isIcsShareCandidate(path: file.path, mimeType: file.mimeType);
  }

  Future<void> _routeInitialHomeWidgetLaunch() async {
    final sequence = _homeWidgetSubmitSequence;
    if (await _initialLauncherEntryCheck ||
        !mounted ||
        sequence != _homeWidgetSubmitSequence) {
      return;
    }
    try {
      final uri = await HomeWidget.initiallyLaunchedFromHomeWidget();
      if (!mounted || sequence != _homeWidgetSubmitSequence) return;
      _handleHomeWidgetUri(uri, isProbe: true, source: 'initial_probe');
      if (uri != null) return;
    } catch (error) {
      DiagLogger.log(
          'WidgetRoute', 'initial probe failed: ${error.runtimeType}');
    }
    _retryInitialHomeWidgetLaunchProbe(attempt: 0, sequence: sequence);
  }

  void _retryInitialHomeWidgetLaunchProbe({
    required int attempt,
    required int sequence,
  }) {
    if (!mounted ||
        sequence != _homeWidgetSubmitSequence ||
        _homeWidgetRouteCoordinator.hasPendingRoute ||
        attempt >= 6) {
      return;
    }
    // 첫 재시도는 50ms(플러그인 초기화 타이밍), 이후 150ms 간격
    final delayMs = attempt == 0 ? 50 : 150 * attempt;
    unawaited(
      Future<void>.delayed(Duration(milliseconds: delayMs), () async {
        if (!mounted ||
            sequence != _homeWidgetSubmitSequence ||
            _homeWidgetRouteCoordinator.hasPendingRoute) {
          return;
        }
        try {
          final uri = await HomeWidget.initiallyLaunchedFromHomeWidget();
          if (!mounted || sequence != _homeWidgetSubmitSequence) return;
          if (uri != null) {
            _handleHomeWidgetUri(uri, isProbe: true, source: 'retry_probe');
            return;
          }
        } catch (error) {
          // 재시도 도중 플러그인 측 race condition(예: native bridge가 아직
          // attach 되지 않음, MethodChannel 응답 누락)이 발생해도 다음 시도
          // 기회를 유지해 cold-start launch를 놓치지 않게 한다. 첫 호출의
          // catch는 _routeInitialHomeWidgetLaunch에 있지만 그 직후의 재시도
          // 반복에서도 동일한 보호가 필요해 여기서도 catch한다.
          DiagLogger.log(
            'WidgetRoute',
            'retry probe attempt=${attempt + 1} failed: ${error.runtimeType}',
          );
        }
        _retryInitialHomeWidgetLaunchProbe(
          attempt: attempt + 1,
          sequence: sequence,
        );
      }),
    );
  }

  static const _settingsMethodChannel =
      MethodChannel('planflow/android_settings');

  Future<bool> _takeLauncherEntry() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    final int? sequence;
    try {
      sequence = await _settingsMethodChannel.invokeMethod<int>(
        'takeLauncherEntry',
      );
    } catch (error) {
      DiagLogger.log('LauncherEntry', 'take failed: ${error.runtimeType}');
      return false;
    }
    if (!mounted) return false;
    return _launcherEntrySequences.apply(
      sequence: sequence,
      resolveAction: () {
        final action = resolveAppLauncherEntryAction(
          currentUri: currentAppRouterLocation(appRouter),
          auth: authProvider,
          gate: startupRouteGate,
          updateOverlayActive:
              _showUpdateOverlay(UpdateService.instance.uiState.value),
        );
        DiagLogger.log(
          'LauncherEntry',
          'sequence=$sequence decision=${action.name}',
        );
        return action;
      },
      cancelWidgetRoute: _cancelWidgetRouteForLauncherEntry,
      goHome: () => appRouter.go(AppRoutes.home),
    );
  }

  void _cancelWidgetRouteForLauncherEntry() {
    // Invalidate work already queued on another frame or waiting for a probe.
    _homeWidgetSubmitSequence++;
    _activeHomeWidgetSubmission = null;
    _homeWidgetShouldSeedHomeBase = null;
    _homeWidgetLaunchTracker.resetUntaggedDedupeWindow();
    _homeWidgetRouteCoordinator.cancel();
    startupRouteGate.completeWidgetLaunch();
  }

  bool _showUpdateOverlay(UpdateUiState state) =>
      state == UpdateUiState.updating ||
      state == UpdateUiState.openingPlayStore;

  /// 처리 완료 후 native intent action을 MAIN으로 재설정해 onResume 오탐 방지
  Future<void> _consumeHomeWidgetLaunch() async {
    // The coordinator invokes consume synchronously on confirmation, before
    // any native await. Take the token of its submitted route, not a pending
    // tap that is still queued, so native can check which Intent it owns.
    await consumeCurrentHomeWidgetLaunch(
      submission: _activeHomeWidgetSubmission,
      currentSequence: _homeWidgetSubmitSequence,
      consume: (arguments) async {
        DiagLogger.log(
          'WidgetRoute',
          'consumeHomeWidgetLaunch arrival_confirmed tagged=${arguments != null}',
        );
        try {
          await _settingsMethodChannel.invokeMethod<bool>(
            'consumeHomeWidgetLaunch',
            arguments,
          );
        } catch (e) {
          debugPrint('App consumeHomeWidgetLaunch 무시: ${e.runtimeType}');
        }
      },
    );
  }

  /// warm-start fallback: widgetClicked 스트림이 유실된 경우 onResume에서 재확인
  Future<void> _resumeHomeWidgetCheck() async {
    final sequence = _homeWidgetSubmitSequence;
    try {
      final uri = await HomeWidget.initiallyLaunchedFromHomeWidget();
      if (!mounted || sequence != _homeWidgetSubmitSequence) return;
      _handleHomeWidgetUri(uri, isProbe: true, source: 'resume_probe');
    } catch (error) {
      DiagLogger.log(
          'WidgetRoute', 'resume probe failed: ${error.runtimeType}');
    }
    // A new native launch supersedes retained work. Without one, resume
    // gives the coordinator another opportunity to deliver its pending route.
    if (!mounted || sequence != _homeWidgetSubmitSequence) return;
    if (_homeWidgetRouteCoordinator.hasPendingRoute) {
      _homeWidgetRouteCoordinator.kickPendingRoute();
    }
  }

  Future<void> _listenForPlanFlowDeepLinks() {
    _planFlowLinkSubscription = _appLinks.uriLinkStream.listen(
      (uri) {
        _handleHomeWidgetUri(uri, isProbe: false, source: 'app_links_stream');
      },
      onError: (Object error) {
        debugPrint('PlanFlow deep link stream failed: ${error.runtimeType}');
      },
    );
    final sequence = _homeWidgetSubmitSequence;
    return _appLinks.getInitialLink().then<void>(
      (uri) async {
        if (await _initialLauncherEntryCheck ||
            !mounted ||
            sequence != _homeWidgetSubmitSequence) {
          return;
        }
        _handleHomeWidgetUri(uri, isProbe: true, source: 'app_links_initial');
      },
      onError: (Object error) {
        DiagLogger.log(
          'WidgetRoute',
          'initial link failed: ${error.runtimeType}',
        );
      },
    );
  }

  /// 앱이 완전히 꺼진 상태에서 알림(브리핑 등)을 눌러 실행된 경우, 저장된
  /// launch details로 목적지 라우트를 복구한다. 홈위젯 라우트와 동일한
  /// gate(startupRouteGate)·재시도 메커니즘을 재사용한다.
  Future<void> _routeInitialNotificationLaunch() async {
    // Pending widget routes discard this alert, so do not consume its token.
    final sequence = _homeWidgetSubmitSequence;
    if (await _initialLauncherEntryCheck ||
        !mounted ||
        sequence != _homeWidgetSubmitSequence ||
        _homeWidgetRouteCoordinator.hasPendingRoute) {
      return;
    }
    final route = await _notificationService.resolveColdStartLaunchRoute();
    // The pending route may have changed while the notification was resolving.
    if (!mounted ||
        route == null ||
        sequence != _homeWidgetSubmitSequence ||
        _homeWidgetRouteCoordinator.hasPendingRoute) {
      return;
    }
    _scheduleHomeWidgetRoute(route);
  }

  void _handleHomeWidgetUri(
    Uri? uri, {
    required bool isProbe,
    required String source,
  }) {
    if (!mounted) return;
    final launch = _homeWidgetLaunchTracker.accept(
      uri,
      isProbe: isProbe,
      now: DateTime.now(),
      resolveRoute: resolveHomeWidgetRoute,
    );
    if (launch == null) return;
    DiagLogger.log(
      'WidgetRoute',
      'launch accepted source=$source tagged=${launch.nativeToken != null} '
          'destination=${_homeWidgetLogDestination(launch.route)}',
    );
    _scheduleHomeWidgetRoute(launch.route, nativeToken: launch.nativeToken);
  }

  String _homeWidgetLogDestination(String route) =>
      switch (Uri.tryParse(route)?.path) {
        AppRoutes.home => AppRoutes.home,
        AppRoutes.voice => AppRoutes.voice,
        AppRoutes.calendar => AppRoutes.calendar,
        _ => 'other',
      };

  void _scheduleHomeWidgetRoute(String route, {String? nativeToken}) {
    final sequence = ++_homeWidgetSubmitSequence;
    // 첫 평가는 한 프레임 뒤에 실행해 기존 post-frame 적용 타이밍을 유지한다
    // (라우터/첫 프레임 안정화 이후 readiness 판정). 이후 deferral/givingUp
    // 보존/재시도는 전부 coordinator가 이벤트 기반으로 소유한다.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || sequence != _homeWidgetSubmitSequence) {
        return;
      }
      _activeHomeWidgetSubmission = (
        sequence: sequence,
        nativeToken: nativeToken,
      );
      _homeWidgetShouldSeedHomeBase = null;
      unawaited(_homeWidgetRouteCoordinator.submitRoute(route));
    });
    startupRouteGate.beginWidgetLaunch();
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// coordinator가 pending 라우트 평가를 위해 호출하는 readiness 판정.
  /// Supabase 준비 + 초기 세션 해석 + signed-in까지 왔을 때만 ready다.
  /// resolved-signed-out은 needsAuth: coordinator는 pending을 계속 들고
  /// 있고, 로그인 리다이렉트는 앱 소유 콜백(_onHomeWidgetRouteDeferred)이
  /// 담당한다(로그인/온보딩 강제 유지, 보호 화면 우회 없음).
  HomeWidgetRouteReadiness _resolveHomeWidgetReadiness() =>
      resolveAppHomeWidgetReadiness(
        auth: authProvider,
        gate: startupRouteGate,
        supabaseReady: AppEnv.isSupabaseReady,
      );

  /// pending 라우트가 readiness에 막혀 deferred될 때마다 호출된다.
  /// resolved-signed-out 상태면 로그인 화면으로 안내한다(pending은
  /// coordinator가 보존하므로 로그인 성공 시 이벤트 기반으로 재시도된다).
  void _onHomeWidgetRouteDeferred(
    String route,
    HomeWidgetRouteReadiness readiness,
  ) {
    final sequence = _activeHomeWidgetSubmission?.sequence;
    if (sequence != _homeWidgetSubmitSequence) return;
    if (readiness == HomeWidgetRouteReadiness.notReady) {
      // Deliver the gate notification outside the coordinator's evaluation
      // (and any build); re-check the policy when it actually runs.
      scheduleMicrotask(() {
        if (mounted &&
            sequence == _homeWidgetSubmitSequence &&
            shouldReleaseWidgetHoldAwaitingRequiredSetup(
              readiness: _resolveHomeWidgetReadiness(),
              auth: authProvider,
              gate: startupRouteGate,
              supabaseReady: AppEnv.isSupabaseReady,
            )) {
          DiagLogger.log(
              'WidgetRoute', 'hold released while awaiting required setup');
          startupRouteGate.completeWidgetLaunch();
        }
      });
      return;
    }
    if (readiness != HomeWidgetRouteReadiness.needsAuth) {
      return;
    }
    final currentPath = appRouter.routeInformationProvider.value.uri.path;
    if (currentPath == AppRoutes.login) {
      return;
    }
    DiagLogger.log(
      'WidgetRoute',
      'pending widget route deferred to login',
    );
    appRouter.go(AppRoutes.login);
  }

  /// coordinator가 도착 확인을 시작할 때 목적지 도달이 필요할 때만 호출하는
  /// 실제 네비게이션. 콜드스타트(스택 없음)에서는 홈을 먼저 깔고 그 위에
  /// 목표 화면을 push해 뒤로가기 시 앱 종료를 막는다(기존 seed-home-base
  /// 로직 유지). 위젯 라우트 홀드(startupRouteGate.beginWidgetLaunch)도
  /// 여기서 건다. 같은 경로에 이미 도착해 있으면 현재 스택을 확인하고,
  /// 새 위젯 토큰의 같은 경로이면 맨 위 페이지를 교체한다.
  void _navigatePendingHomeWidgetRoute(String route) {
    if (_activeHomeWidgetSubmission?.sequence != _homeWidgetSubmitSequence) {
      return;
    }
    // Navigate first, then raise the hold. beginWidgetLaunch() refreshes the
    // router, which re-parses routeInformationProvider.value; right after a
    // pop (e.g. the required tour/permission route closing at HOME) that value
    // can still be the popped location until the next frame reports, so a
    // refresh before the navigation could resurrect the popped onboarding
    // route on top of the target. Navigation only runs when readiness is
    // ready (signed in + required setup complete), so no redirect depends on
    // the hold for this call.
    try {
      _navigatePendingHomeWidgetRouteUnheld(route);
    } finally {
      startupRouteGate.beginWidgetLaunch();
    }
  }

  void _navigatePendingHomeWidgetRouteUnheld(String route) {
    final sequence = _homeWidgetSubmitSequence;
    if (_homeWidgetShouldSeedHomeBase == null) {
      _homeWidgetShouldSeedHomeBase = shouldSeedHomeBaseForHomeWidgetRoute(
        route: route,
        canPop: appRouter.canPop(),
      );
      if (_homeWidgetShouldSeedHomeBase!) {
        // 콜드스타트에서는 홈을 먼저 실제로 마운트한 뒤 목표 화면을
        // push해야 초기 root redirect/라우터 복원과 경합하지 않는다.
        seedHomeAndDeferHomeWidgetPush(
          route: route,
          currentCoordinator: () => _homeWidgetRouteCoordinator,
          isMounted: () => mounted && sequence == _homeWidgetSubmitSequence,
          seedHome: () => appRouter.go(AppRoutes.home),
          push: _navigateHomeWidgetRouteOnCurrentStack,
        );
        return;
      }
    }
    _navigateHomeWidgetRouteOnCurrentStack(route);
  }

  void _navigateHomeWidgetRouteOnCurrentStack(String route) {
    navigateHomeWidgetRouteOnStack(
      appRouter,
      route,
      currentUri: currentAppRouterLocation(appRouter),
    );
  }

  /// pending 라우트가 터미널 결과에 도달했을 때의 앱 소유 정책.
  ///
  /// - confirmed: 네이티브 intent 소비는 coordinator의 consume 콜백이 이미
  ///   정확히 1회 실행했다. 게이트는 700ms 뒤 해제(기존 타이밍 유지).
  /// - givingUp: pending은 coordinator가 RETAINED 보존한다(소비 없음).
  ///   게이트를 즉시 해제해 로그인/온보딩 강제가 정상 동작하게 하고,
  ///   auth/gate 변화·foreground resume(kickPendingRoute) 때 이벤트 기반
  ///   으로 재시도된다. 타임아웃은 성공/소비가 아니다.
  /// - cancelled: 새 요청으로 대체되었거나 cancel/dispose된 경우.
  void _onHomeWidgetRouteTerminal(
    String route,
    HomeWidgetRouteOutcome outcome,
  ) {
    final sequence = _activeHomeWidgetSubmission?.sequence;
    if (sequence != _homeWidgetSubmitSequence) return;
    switch (outcome) {
      case HomeWidgetRouteOutcome.confirmed:
        DiagLogger.log('WidgetRoute',
            'arrival confirmed destination=${_homeWidgetLogDestination(route)}');
        final generation = _homeWidgetRouteCoordinator.generation;
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 700), () {
            if (!mounted ||
                sequence != _homeWidgetSubmitSequence ||
                generation != _homeWidgetRouteCoordinator.generation) {
              return;
            }
            startupRouteGate.completeWidgetLaunch();
          }),
        );
        break;
      case HomeWidgetRouteOutcome.givingUp:
        DiagLogger.log(
          'WidgetRoute',
          'arrival not confirmed destination=${_homeWidgetLogDestination(route)} '
              'retained=true consume=false (givingUp keeps pending)',
        );
        // suppression bypass 방지: 보존 중에도 로그인/온보딩 강제는 정상
        // 동작해야 하므로 위젯 홀드를 푼다.
        startupRouteGate.completeWidgetLaunch();
        break;
      case HomeWidgetRouteOutcome.cancelled:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: PlanFlowRegionController.instance,
      builder: (context, _) {
        return ValueListenableBuilder<UpdateUiState>(
          valueListenable: UpdateService.instance.uiState,
          builder: (context, updateState, _) {
            return MaterialApp.router(
              debugShowCheckedModeBanner: false,
              scaffoldMessengerKey: AppFeedbackService.scaffoldMessengerKey,
              title: 'PlanFlow',
              theme: buildPlanFlowTheme(),
              locale: PlanFlowRegionController.instance.region.uiLocale,
              supportedLocales: const [
                Locale('ko', 'KR'),
                Locale('en', 'US'),
              ],
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
              ],
              routerConfig: appRouter,
              builder: (context, child) {
                final showUpdateOverlay = _showUpdateOverlay(updateState);
                return ListenableBuilder(
                  listenable: _canSwitchGuideQaAccount
                      ? _guideQaRecoveryChanges
                      : authProvider,
                  builder: (context, _) {
                    final entry = resolveGuideEntry(
                      auth: authProvider,
                      isGuideQa: _canSwitchGuideQaAccount,
                      qaPackageCheckPending: _verifiedGuideQaPackage == null,
                    );
                    final switchAccount = _canSwitchGuideQaAccount &&
                            _guideQaAccountSwitch.canSwitch(authProvider)
                        ? _switchGuideQaAccount
                        : null;
                    return GuideQaAccountSwitchBarrier.wrap(
                      enabled: _canSwitchGuideQaAccount,
                      pending: _canSwitchGuideQaAccount &&
                          _guideQaAccountSwitch.inFlight,
                      onRetry: _canSwitchGuideQaAccount &&
                              _guideQaAccountSwitch.needsSignOutRecovery
                          ? _retryGuideQaSignOutConfirmation
                          : null,
                      child: RootGuideScope(
                        uid: entry.uid,
                        backButtonDispatcher: appRouter.backButtonDispatcher,
                        router: appRouter,
                        isGuideQa: _canSwitchGuideQaAccount,
                        onSwitchQaAccount: switchAccount,
                        bindRuntime: (coordinator) => GuideQuotaRuntime.bind(
                            coordinator, uid: entry.uid!),
                        unbindRuntime: GuideQuotaRuntime.unbind,
                        child: Stack(children: <Widget>[
                          child ?? const SizedBox.shrink(),
                          if (entry.qaAccountMismatch ||
                              (authProvider.hasActiveSession &&
                                  _guideQaPackageCheckFailed))
                            _guideQaAccountNotice(
                              uid: authProvider.userId,
                              onSwitchAccount: switchAccount,
                            ),
                          if (showUpdateOverlay)
                            _UpdateProgressOverlay(state: updateState),
                        ]),
                      ),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}

class _UpdateProgressOverlay extends StatelessWidget {
  const _UpdateProgressOverlay({required this.state});

  final UpdateUiState state;

  @override
  Widget build(BuildContext context) {
    final (title, subtitle) = switch (state) {
      UpdateUiState.checking => (
          '업데이트 확인 중...',
          '잠시만 기다려 주세요.',
        ),
      UpdateUiState.updating => (
          '업데이트 중...',
          '업데이트가 끝날 때까지 잠시만 기다려 주세요.',
        ),
      UpdateUiState.openingPlayStore => (
          '업데이트 페이지를 여는 중...',
          '조금만 기다려 주세요.',
        ),
      UpdateUiState.idle => (
          '',
          '',
        ),
    };

    return Positioned.fill(
      child: Stack(
        children: <Widget>[
          const ModalBarrier(
            dismissible: false,
            color: Colors.black45,
          ),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 300),
              child: Material(
                elevation: 10,
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 22,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const SizedBox(
                        height: 28,
                        width: 28,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style:
                            Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        subtitle,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: Colors.black54,
                            ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

@visibleForTesting
String? sanitizeUpdateRestoreRoute(String? route) {
  final uri = route == null ? null : Uri.tryParse(route.trim());
  if (uri == null || uri.hasScheme || uri.hasAuthority) return null;

  final path = uri.path.toLowerCase().replaceFirst(RegExp(r'/+$'), '');
  const excludedPaths = {
    AppRoutes.login,
    AppRoutes.resetPassword,
    AppRoutes.permissionOnboarding,
    AppRoutes.featureTour,
    AppRoutes.groupInviteLink,
  };
  if (!path.startsWith('/') ||
      path.startsWith('//') ||
      path.startsWith(AppRoutes.voice) ||
      excludedPaths.contains(path)) {
    return null;
  }

  const excludedParameters = {
    'wl',
    'pflaunch',
    'autostart',
    'token',
    'tokenhash',
    'accesstoken',
    'refreshtoken',
    'providertoken',
    'providerrefreshtoken',
    'idtoken',
    'invitetoken',
    'sessiontoken',
    'code',
    'authcode',
    'authorizationcode',
    'codeverifier',
    'state',
    'password',
    'apikey',
    'clientsecret',
  };
  final safeParameters = Map.of(uri.queryParametersAll)
    ..removeWhere((key, _) => excludedParameters.contains(
          key.toLowerCase().replaceAll(RegExp(r'[-_]'), ''),
        ));
  return safeParameters.isEmpty
      ? uri.path
      : uri
          .removeFragment()
          .replace(queryParameters: safeParameters)
          .toString();
}

@visibleForTesting
bool shouldApplyUpdateRestoreRoute({
  required String? route,
  required DateTime? savedAt,
  required DateTime now,
  required bool hasExplicitLaunch,
}) {
  if (hasExplicitLaunch || sanitizeUpdateRestoreRoute(route) == null) {
    return false;
  }
  if (savedAt == null) return true;

  final age = now.difference(savedAt);
  return !age.isNegative && age <= const Duration(minutes: 30);
}

@visibleForTesting
Future<bool> restoreUpdateRouteForStartup({
  required SharedPreferences preferences,
  required DateTime now,
  required bool Function() hasExplicitLaunch,
  required bool Function() canRestore,
  required GoRouter router,
}) async {
  var freshColdLauncherEntry = false;
  if (!kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      !hasExplicitLaunch() &&
      preferences.containsKey(_PlanFlowAppState._pendingUpdateRestoreRouteKey)) {
    // Cold MAIN passes through Android unchanged. Its Home route still wins
    // over a saved update route when the native launch was fresh.
    try {
      freshColdLauncherEntry = await _PlanFlowAppState._settingsMethodChannel
              .invokeMethod<bool>('isFreshColdLauncherEntry') ==
          true;
    } catch (error) {
      DiagLogger.log(
        'LauncherEntry',
        'cold observation failed: ${error.runtimeType}',
      );
    }
  }

  bool launchTakesPriority() => freshColdLauncherEntry || hasExplicitLaunch();
  final route = await takePendingUpdateRestoreRoute(
    preferences: preferences,
    now: now,
    hasExplicitLaunch: launchTakesPriority,
  );
  if (route == null ||
      launchTakesPriority() ||
      !canRestore() ||
      route == currentAppRouterLocation(router).toString()) {
    return false;
  }
  router.go(route);
  return true;
}

@visibleForTesting
Future<String?> takePendingUpdateRestoreRoute({
  required SharedPreferences preferences,
  required DateTime now,
  required bool Function() hasExplicitLaunch,
}) async {
  final storedRoute =
      preferences.get(_PlanFlowAppState._pendingUpdateRestoreRouteKey);
  final storedAt =
      preferences.get(_PlanFlowAppState._pendingUpdateRestoreSavedAtKey);
  if (!await _removePendingUpdateRestoreRoute(preferences) ||
      storedRoute is! String ||
      (storedAt != null && storedAt is! int)) {
    return null;
  }

  final DateTime? savedAt;
  try {
    savedAt = storedAt is int
        ? DateTime.fromMillisecondsSinceEpoch(storedAt, isUtc: true)
        : null;
  } on ArgumentError {
    return null;
  }
  return shouldApplyUpdateRestoreRoute(
    route: storedRoute,
    savedAt: savedAt,
    now: now,
    hasExplicitLaunch: hasExplicitLaunch(),
  )
      ? sanitizeUpdateRestoreRoute(storedRoute)
      : null;
}

Future<bool> _removePendingUpdateRestoreRoute(SharedPreferences prefs) async {
  final routeKey = _PlanFlowAppState._pendingUpdateRestoreRouteKey;
  final savedAtKey = _PlanFlowAppState._pendingUpdateRestoreSavedAtKey;
  // Remove the route first. If removal fails, keep its expiration timestamp.
  if (prefs.containsKey(routeKey) && !await prefs.remove(routeKey)) {
    return false;
  }
  return !prefs.containsKey(savedAtKey) || await prefs.remove(savedAtKey);
}

@visibleForTesting
String? resolveHomeWidgetRoute(Uri? uri) {
  if (uri == null || uri.scheme != 'planflow') {
    return null;
  }

  final query = uri.hasQuery ? '?${uri.query}' : '';
  switch (uri.host) {
    case 'schedule':
      final scheduleId =
          uri.pathSegments.isNotEmpty ? uri.pathSegments.first.trim() : '';
      return scheduleId.isNotEmpty
          ? '${AppRoutes.eventDetail}/$scheduleId'
          : AppRoutes.calendar;
    case 'day':
      return NotificationRouteContract.canonicalPath(uri);
    case 'voice-launcher':
      return '${AppRoutes.voice}?autoStart=1';
    case 'voice':
      return '${AppRoutes.voice}$query';
    case 'voice-conversation':
      return '${AppRoutes.voiceConversation}?autoStart=1';
    case 'calendar':
      return '${AppRoutes.calendar}$query';
    case 'event':
      final pathId =
          uri.pathSegments.isNotEmpty ? uri.pathSegments.first.trim() : '';
      final queryId = uri.queryParameters['eventId']?.trim() ??
          uri.queryParameters['event_id']?.trim() ??
          '';
      final eventId = pathId.isNotEmpty ? pathId : queryId;
      return eventId.isNotEmpty
          ? '${AppRoutes.eventDetail}/$eventId'
          : AppRoutes.calendar;
    case 'group-invite':
      final groupId = uri.queryParameters['groupId']?.trim() ??
          uri.queryParameters['group_id']?.trim() ??
          '';
      final token = uri.queryParameters['token']?.trim() ?? '';
      return groupId.isNotEmpty && token.isNotEmpty
          ? AppRoutes.groupInviteLinkFor(groupId: groupId, token: token)
          : AppRoutes.groups;
    case 'group-calendar':
      // 홈 위젯 탭: planflow://group-calendar?groupId=<gid>[&date=yyyy-MM-dd]
      // → 해당 그룹의 이벤트 목록(캘린더 보기)으로 이동. 날짜 셀을 탭한
      // 경우 date가 함께 오며, 그 날짜의 캘린더 보기로 바로 진입한다
      // (query를 그대로 붙여 router의 _parseRouteDate가 읽게 한다).
      final gcGroupId = uri.queryParameters['groupId']?.trim() ??
          uri.queryParameters['group_id']?.trim() ??
          '';
      final gcBase = gcGroupId.isNotEmpty
          ? AppRoutes.groupEventsForId(gcGroupId)
          : AppRoutes.groupEvents;
      return '$gcBase$query';
  }

  if (uri.path == '/voice') {
    return '${AppRoutes.voice}$query';
  }
  if (uri.path == '/voice-conversation') {
    return '${AppRoutes.voiceConversation}?autoStart=1';
  }
  if (uri.path == '/calendar') {
    return '${AppRoutes.calendar}$query';
  }
  final canonicalPath = NotificationRouteContract.canonicalPath(uri);
  if (canonicalPath != null) {
    return canonicalPath;
  }
  return null;
}

/// 홈 위젯/딥링크로 목표 [route]에 진입할 때, 홈 화면을 먼저 스택
/// 베이스로 깔아야 하는지 판단한다.
///
/// [canPop]이 false라는 것은 현재 라우터 스택에 뒤로 갈 대상이 없다는
/// 뜻이다(콜드스타트 또는 백그라운드 상태에서 위젯을 탭해 막 진입한
/// 경우). 이 상태에서 목표 라우트로 바로 `go()`하면 그 라우트가 스택의
/// 유일한 엔트리가 되어, 뒤로가기를 눌러도 pop할 대상이 없어 앱이
/// 종료된다. 따라서 이 경우에는 true를 반환해 호출부가 홈을 먼저
/// `go()`한 뒤 목표 라우트를 `push()`하도록 한다.
///
/// 이미 앱을 쓰던 중이라 정상적인 뒤로가기 스택이 있으면([canPop]==true)
/// 홈으로 스택을 초기화할 필요가 없으므로 false를 반환한다(호출부는
/// 그 위에 `push()`만 한다). 목표가 이미 홈 라우트인 경우도 false를
/// 반환한다(그대로 `go()`하면 된다).
@visibleForTesting
bool shouldSeedHomeBaseForHomeWidgetRoute({
  required String route,
  required bool canPop,
}) {
  if (canPop) {
    return false;
  }
  return Uri.parse(route).path != AppRoutes.home;
}
