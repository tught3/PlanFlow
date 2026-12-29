import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/constants.dart';
import '../../core/diag_logger.dart';
import '../../core/env.dart';
import '../../core/korean_calendar_date.dart';
import '../../core/local_time.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../onboarding/real_ui_guide/guide_bubble_visibility.dart';
import '../../data/models/event_model.dart';
import '../../data/models/voice_correction_rule.dart';
import '../../data/repositories/event_repository.dart';
import '../../data/repositories/settings_repository.dart';
import '../../data/repositories/voice_correction_rule_repository.dart';
import '../../core/analytics_service.dart';
import '../../features/groups/models/group_event_model.dart';
import '../../features/groups/models/group_model.dart';
import '../../features/groups/providers/group_context_provider.dart';
import '../../features/groups/repositories/group_event_repository.dart';
import '../../features/groups/widgets/group_multi_select_sheet.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/planflow_action_buttons.dart';
import '../location/location_pick_flow.dart';
import '../../services/review_service.dart';
import '../../services/calendar_auto_sync_service.dart';
import '../../services/critical_alarm_preflight_service.dart';
import '../../services/departure_alarm_service.dart';
import '../../services/event_refresh_bus.dart';
import '../../services/event_preparation_service.dart';
import '../../services/app_permission_service.dart';
import '../../services/app_feedback_service.dart';
import '../../services/event_range_utils.dart';
import '../../services/gpt_service.dart';
import '../../services/home_widget_service.dart';
import '../../services/voice_correction_learning_service.dart';
import '../../services/voice_schedule_structure_service.dart';
import '../../data/models/user_settings_model.dart';
import '../../services/location_lookup_service.dart';
import '../../services/manual_event_side_effect_service.dart';
import '../../services/notification_service.dart';
import '../../services/smart_preparation_alarm_service.dart';
import '../../services/travel_time_buffer_service.dart';
import '../../widgets/calendar_style_event_editor.dart';
import '../../widgets/overlap_warning_dialog.dart';
import '../../widgets/recurrence_selector.dart';
import '../../widgets/reminder_offset_selector.dart';
import '../../widgets/rewarded_ad_dialog.dart';
import '../../widgets/schedule_save_scope_card.dart';
import '../../widgets/schedule_progress_overlay.dart';
import '../../services/ad_service.dart';
import '../../services/ad_reward_state.dart';
import '../../services/guide_quota_adapter.dart';
import '../../services/real_ui_guide_grant_service.dart'
    show SupabaseClientAccess;
import '../../services/schedule_parse_ad_gate.dart';
import '../../services/schedule_parse_entitlement.dart';
import '../../onboarding/real_ui_guide/guide_contract.dart';
import '../../onboarding/real_ui_guide/guide_providers.dart';
import '../../onboarding/real_ui_guide/guide_scope.dart';
import '../../onboarding/real_ui_guide/guide_guards.dart';
import '../../onboarding/real_ui_guide/guide_create_location_policy.dart';
import '../../widgets/guided_anchor.dart';
part 'confirm_widgets.dart';

/// In-memory route payload for a voice submission still being authorized.
class PendingGuideConfirm {
  const PendingGuideConfirm({
    required this.parsedSchedule,
    required this.authorize,
  });

  final Map<String, dynamic> parsedSchedule;
  final Future<bool> Function(
    bool Function() isCurrentRoute,
    bool Function() beginGuideTransition,
  ) authorize;
}

class ConfirmScreen extends StatefulWidget {
  ConfirmScreen({
    super.key,
    this.parsedSchedule = const <String, dynamic>{},
    this.pendingGuideConfirm,
    this.userId,
    this.eventRepository,
    this.groupContextProvider,
    this.groupEventRepository,
    GptService? gptService,
    ConfirmScreenBackend? backend,
    NotificationService? notificationService,
    HomeWidgetService? homeWidgetService,
    LocationLookupService? locationLookupService,
    SmartPreparationAlarmService? smartPreparationAlarmService,
    this.departureAlarmService = const DepartureAlarmService(),
    this.permissionService,
    this.voiceCorrectionRuleRepository,
    VoiceCorrectionLearningService? voiceCorrectionLearningService,
    TravelTimeBufferService? travelTimeBufferService,
    this.exportCalendarAfterSave,
    this.nowProvider,
  })  : backend = backend ?? const SupabaseConfirmScreenBackend(),
        gptService = gptService ?? GptService(),
        notificationService = notificationService ?? NotificationService(),
        homeWidgetService = homeWidgetService ?? HomeWidgetService(),
        locationLookupService =
            locationLookupService ?? LocationLookupService(),
        smartPreparationAlarmService = smartPreparationAlarmService ??
            SmartPreparationAlarmService(
              notificationService: notificationService,
            ),
        voiceCorrectionLearningService = voiceCorrectionLearningService ??
            const VoiceCorrectionLearningService(),
        travelTimeBufferService =
            travelTimeBufferService ?? TravelTimeBufferService();

  final Map<String, dynamic> parsedSchedule;
  final PendingGuideConfirm? pendingGuideConfirm;
  final String? userId;
  final EventRepository? eventRepository;
  final GroupContextProvider? groupContextProvider;
  final GroupEventRepository? groupEventRepository;
  final GptService gptService;
  final ConfirmScreenBackend backend;
  final NotificationService notificationService;
  final HomeWidgetService homeWidgetService;
  final LocationLookupService locationLookupService;
  final SmartPreparationAlarmService smartPreparationAlarmService;
  final DepartureAlarmService departureAlarmService;
  final AppPermissionService? permissionService;
  final VoiceCorrectionRuleRepository? voiceCorrectionRuleRepository;
  final VoiceCorrectionLearningService voiceCorrectionLearningService;
  final TravelTimeBufferService travelTimeBufferService;
  final Future<void> Function(EventModel)? exportCalendarAfterSave;
  final DateTime Function()? nowProvider;

  @override
  State<ConfirmScreen> createState() => _ConfirmScreenState();

  /// 격리된 디버그 가이드 QA 실행에서만 선택적 지도(지오코딩) 조회를
  /// 건너뛸 수 있게 하는 순수 가드.
  ///
  /// 네 조건(디버그 빌드, 가이드 QA opt-in, 격리 QA, 명시적 지도 제외)이
  /// 모두 참이어야 한다. 릴리스 빌드나 단독 QA 플래그로는 절대로 우회할 수
  /// 없고, 위치 권한 요청·저장 흐름에는 어떤 영향도 주지 않는다.
  @visibleForTesting
  static bool canSkipGuideMapLookup({
    required bool debug,
    required bool guideQa,
    required bool isolatedQa,
    required bool skipMap,
  }) =>
      debug && guideQa && isolatedQa && skipMap;
}

abstract class ConfirmScreenBackend {
  const ConfirmScreenBackend();

  Future<List<String>> fetchPastSupplies({
    required String userId,
    required String location,
  });

  Future<void> insertPreActions(List<Map<String, dynamic>> payloads);

  Future<void> insertReminders(List<Map<String, dynamic>> payloads);

  Future<void> insertLocationHistory(Map<String, dynamic> payload);

  Future<void> insertVoiceLog(Map<String, dynamic> payload);
}

class _PostSaveFollowUpResult {
  const _PostSaveFollowUpResult({
    this.alarmFailures = const <_AlarmScheduleFailure>[],
  });

  final List<_AlarmScheduleFailure> alarmFailures;

  String? get alarmWarningMessage {
    if (alarmFailures.isEmpty) {
      return null;
    }
    if (alarmFailures.any(
      (failure) =>
          failure.status == NotificationScheduleStatus.permissionBlocked,
    )) {
      return '일정은 저장했지만 알림 권한이 꺼져 있어 알람을 예약하지 못했어요.';
    }
    return '일정은 저장했지만 알람 예약에 실패했어요. 알림 설정을 확인해 주세요.';
  }
}

/// 그룹 리더의 "그룹에 일정을 공유할까요?" 다이얼로그 응답.
class _LeaderShareChoice {
  const _LeaderShareChoice({required this.share, required this.dontAskAgain});

  final bool share;
  final bool dontAskAgain;
}

enum _ConfirmAlarmPermissionAction {
  none,
  exactAlarmSettings,
  batteryOptimizationSettings,
}

class _AlarmScheduleFailure {
  const _AlarmScheduleFailure({
    required this.label,
    required this.status,
    required this.message,
  });

  final String label;
  final NotificationScheduleStatus status;
  final String message;
}

class SupabaseConfirmScreenBackend extends ConfirmScreenBackend {
  const SupabaseConfirmScreenBackend();

  SupabaseClient get _client => Supabase.instance.client;

  @override
  Future<List<String>> fetchPastSupplies({
    required String userId,
    required String location,
  }) async {
    final response = await _client
        .from('location_history')
        .select('supplies, visited_at')
        .eq('user_id', userId)
        .eq('location', location)
        .order('visited_at', ascending: false)
        .limit(10);

    final supplies = <String>[];
    final seen = <String>{};

    for (final row in response as List<dynamic>) {
      final rowMap = Map<String, dynamic>.from(row as Map);
      final rowSupplies = rowMap['supplies'];
      if (rowSupplies is! List) {
        continue;
      }

      for (final item in rowSupplies) {
        final supply = item.toString().trim();
        if (supply.isEmpty || seen.contains(supply)) {
          continue;
        }
        seen.add(supply);
        supplies.add(supply);
      }
    }

    return supplies;
  }

  @override
  Future<void> insertPreActions(List<Map<String, dynamic>> payloads) async {
    if (payloads.isEmpty) {
      return;
    }
    await _client.from('pre_actions').insert(payloads);
  }

  @override
  Future<void> insertReminders(List<Map<String, dynamic>> payloads) async {
    if (payloads.isEmpty) {
      return;
    }
    await _client.from('reminders').insert(payloads);
  }

  @override
  Future<void> insertLocationHistory(Map<String, dynamic> payload) async {
    await _client.from('location_history').insert(payload);
  }

  @override
  Future<void> insertVoiceLog(Map<String, dynamic> payload) async {
    await _client.from('voice_logs').insert(payload);
  }
}

class _ConfirmScreenState extends State<ConfirmScreen>
    with WidgetsBindingObserver {
  // 권한 설정 화면으로 이동 중일 때 true — 앱 복귀(resumed) 시 저장 후 목적지로 이동
  bool _pendingNavigateAfterSave = false;

  late final TextEditingController _titleController;
  late final TextEditingController _locationController;
  late final TextEditingController _memoController;
  late final TextEditingController _newSupplyController;
  final ScrollController _scrollController = ScrollController(
    keepScrollOffset: false,
  );
  final FocusNode _newSupplyFocusNode = FocusNode();
  final GlobalKey _suppliesKey = GlobalKey();
  late final List<_SupplyDraft> _supplies;
  late final List<_PreActionDraft> _preActions;
  late DateTime _startAt;
  DateTime? _endAt;
  double? _locationLat;
  double? _locationLng;
  String? _resolvedLocationLabel;
  late RecurrenceSelection _recurrenceSelection;
  bool _isMultiDay = false;
  String _category = '기타';
  late bool _isCritical;
  bool _strongAlarm = false;
  bool _isSaving = false;
  bool _isLookingUpLocation = false;
  bool _isHydratingParsedSchedule = false;
  bool _showInitialHydrationLoader = false;
  Duration? _reminderOffset = ReminderOffsetSelector.defaultValue;
  Timer? _locationDebounce;
  String? _supplyErrorText;
  String? _hydrateMessage;
  bool _isApplyingHydration = false;
  bool _adGateHandled = false;
  bool _parseAuthorized = false;
  bool _parseConsumptionPending = false;
  late final String _parseAttemptId;
  // ScheduleParseAdGate가 승인한 진입 스냅샷. 승인 시점의 sessionId를
  // 실제 파싱 시작 시점(_hydrateParsedSchedule)의 consume() 멱등 키로
  // 재사용한다. 모든 GPT 자동 정리 진입은 게이트 승인을 거치므로
  // manual_text_confirmed 경로도 예외 없이 이 grant를 사용한다.
  ScheduleParseEntryGrant? _scheduleParseGrant;
  bool _titleEditedByUser = false;
  bool _locationEditedByUser = false;
  bool _memoEditedByUser = false;
  bool _startEditedByUser = false;
  bool _endEditedByUser = false;
  bool _timePeriodAmbiguous = false;
  int? _ambiguousTimeHour;
  int? _ambiguousTimeMinute;
  bool _hasPromptedTimePeriodClarification = false;
  Map<String, dynamic>? _initialParsedForLearning;
  GroupContextProvider? _groupContextProvider;
  bool _ownsGroupContextProvider = false;
  GroupEventRepository? _groupEventRepositoryCache;
  ScheduleSaveTarget _saveTarget = ScheduleSaveTarget.personalOnly;
  // 사용자가 저장 범위를 직접 바꾼 뒤에는 자동 공유 기본값이 덮어쓰지 않도록 표시.
  bool _saveTargetTouchedByUser = false;
  // 여러 그룹에 소속된 경우 공유할 그룹 id 집합. 기본값=자동선택된 대표 그룹 1개.
  final Set<String> _selectedGroupIds = <String>{};

  bool get _parseFailed => widget.parsedSchedule['parse_failed'] == true;

  /// QA 전용 지도 조회 생략 여부(격리 디버그 가이드 QA에서만 true).
  bool get _skipOptionalMapLookupForQa => ConfirmScreen.canSkipGuideMapLookup(
        debug: kDebugMode,
        guideQa: const bool.fromEnvironment('PLANFLOW_GUIDE_QA'),
        isolatedQa: const bool.fromEnvironment('PLANFLOW_ISOLATED_GUIDE_QA'),
        skipMap: const bool.fromEnvironment('PLANFLOW_GUIDE_QA_SKIP_MAP'),
      );

  DateTime _localNow() {
    final now = widget.nowProvider?.call();
    return now == null ? planflowNow() : (now.isUtc ? planflowLocal(now) : now);
  }

  String _scheduleParseBinding(String rawText) => sha256
      .convert(utf8.encode('$_parseAttemptId\n${rawText.trim()}'))
      .toString();

  bool _editorInitialized = false;
  bool _guidePreparationRejected = false;
  bool _guideTransitionCommitting = false;

  @override
  void initState() {
    super.initState();
    final pending = widget.pendingGuideConfirm;
    if (pending == null) {
      _initializeEditor();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_authorizeGuidePreparation(pending));
    });
  }

  Future<void> _authorizeGuidePreparation(PendingGuideConfirm pending) async {
    final route = ModalRoute.of(context);
    bool isCurrent() => mounted && route?.isCurrent == true;

    bool beginGuideTransition() {
      if (!isCurrent() || _guideTransitionCommitting) return false;
      setState(() => _guideTransitionCommitting = true);
      return true;
    }

    var authorized = false;
    try {
      if (isCurrent()) {
        authorized = await pending.authorize(isCurrent, beginGuideTransition);
      }
    } catch (error) {
      debugPrint(
          'ConfirmScreen guide preparation failed: ${error.runtimeType}');
    }
    if (!mounted) return;
    if (!authorized || !isCurrent()) {
      if (isCurrent() && context.canPop()) {
        context.pop('cancelled');
      } else {
        setState(() {
          _guideTransitionCommitting = false;
          _guidePreparationRejected = true;
        });
      }
      return;
    }
    setState(_initializeEditor);
  }

  void _cancelGuidePreparation() {
    if (!_guideTransitionCommitting) _handleCancelBack();
  }

  void _handleCancelBack() {
    unawaited(AnalyticsService.logScheduleCancelled());
    final skipped = skipActiveGuideOnBack(context);
    if (GoRouter.maybeOf(context) != null) {
      if (skipped) {
        context.go(AppRoutes.home);
      } else if (context.canPop()) {
        context.pop('cancelled');
      }
    } else if (Navigator.canPop(context)) {
      Navigator.of(context).pop('cancelled');
    }
  }

  void _initializeEditor() {
    _editorInitialized = true;
    _parseAttemptId = _stringValue(widget.parsedSchedule['parse_attempt_id']) ??
        '${DateTime.now().microsecondsSinceEpoch}-${identityHashCode(widget.parsedSchedule)}';
    widget.parsedSchedule['parse_attempt_id'] = _parseAttemptId;
    WidgetsBinding.instance.addObserver(this);
    _initialParsedForLearning = Map<String, dynamic>.from(
      widget.parsedSchedule,
    );
    final rawTextForLocalParse = _stringValue(
      widget.parsedSchedule['raw_text'],
    );
    // parse_pending 진입은 GPT hydrate가 끝날 때까지 편집기를 숨긴다.
    // 첫 프레임부터 로더를 표시해 로컬 초안이 잠깐 노출되지 않게 한다.
    _showInitialHydrationLoader =
        widget.parsedSchedule['parse_pending'] == true &&
            rawTextForLocalParse != null &&
            rawTextForLocalParse.isNotEmpty;
    final parsedTitle = _stringValue(widget.parsedSchedule['title']) ?? '';
    // parse_pending이면 GPT 결과를 기다리는 동안 제목이 비어 보임.
    // rawText로 로컬 파싱 제목을 즉시 채워 1초대에 표시되도록 한다.
    // GPT hydrate 완료 시 _titleEditedByUser=false라 덮어씌워진다.
    final initialTitle = parsedTitle.isNotEmpty
        ? parsedTitle
        : (rawTextForLocalParse != null && rawTextForLocalParse.isNotEmpty
            ? const VoiceScheduleStructureService().normalizeLocalVoiceTitle(
                rawTextForLocalParse,
              )
            : '');
    _titleController = TextEditingController(text: initialTitle);
    _locationController = TextEditingController(
      text: _stringValue(widget.parsedSchedule['location']) ?? '',
    );
    _memoController = TextEditingController(
      text: _stringValue(widget.parsedSchedule['memo']) ?? '',
    );
    _newSupplyController = TextEditingController();
    // 저장 화면에 새로 들어오면 '중요한 일정' 안내부터 다시 시작한다.
    guideConfirmUserScrolled.value = false;
    guideConfirmReady.value = false;
    guideSaveStage.value = GuideSaveStage.important;
    _supplies = _stringListValue(
      widget.parsedSchedule['supplies'],
    ).map(_SupplyDraft.new).toList(growable: true);
    _preActions = _initialPreActions();
    _startAt = _safeStartAt(
      widget.parsedSchedule['start_at'],
      rawText: rawTextForLocalParse,
    );
    _endAt = _safeEndAt(
      widget.parsedSchedule['end_at'],
      _startAt,
      rawText: rawTextForLocalParse,
    );
    _setAmbiguousTimeFromParsed(widget.parsedSchedule);
    _locationLat = _doubleValue(widget.parsedSchedule['location_lat']);
    _locationLng = _doubleValue(widget.parsedSchedule['location_lng']);
    if (_locationLat != null && _locationLng != null) {
      _resolvedLocationLabel = _locationController.text.trim();
    }
    _recurrenceSelection = RecurrenceSelection.fromRRule(
      _stringValue(widget.parsedSchedule['recurrence_rule']),
    );
    _isMultiDay = _endAt != null && !DateUtils.isSameDay(_startAt, _endAt);
    _category = '기타';
    _isCritical = widget.parsedSchedule['is_critical'] == true;
    _strongAlarm = widget.parsedSchedule['use_strong_alarm'] == true;
    if (_strongAlarm) _isCritical = true;
    _titleController.addListener(_markTitleEdited);
    _locationController.addListener(_markLocationEdited);
    _memoController.addListener(_markMemoEdited);

    _groupContextProvider = widget.groupContextProvider;
    if (_groupContextProvider == null && AppEnv.isSupabaseReady) {
      try {
        _groupContextProvider = GroupContextProvider();
        _ownsGroupContextProvider = true;
      } catch (error) {
        debugPrint('ConfirmScreen group context unavailable: $error');
      }
    }
    unawaited(_loadGroupContextIfNeeded());

    _groupContextProvider = widget.groupContextProvider;
    if (_groupContextProvider == null && AppEnv.isSupabaseReady) {
      try {
        _groupContextProvider = GroupContextProvider();
        _ownsGroupContextProvider = true;
      } catch (error) {
        debugPrint('ConfirmScreen group context unavailable: $error');
      }
    }
    unawaited(_loadGroupContextIfNeeded());

    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_maybeRunAdGateThenHydrate());
      unawaited(_resolveLocationCoordinatesIfNeeded());
      _maybePromptTimePeriodClarification();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 권한 설정 화면에서 돌아왔을 때 저장된 일정을 바로 확인하게 이동.
    if (state == AppLifecycleState.resumed &&
        _pendingNavigateAfterSave &&
        mounted) {
      _pendingNavigateAfterSave = false;
      _navigateAfterSave();
    }
  }

  @override
  void dispose() {
    if (!_editorInitialized) {
      _scrollController.dispose();
      _newSupplyFocusNode.dispose();
      super.dispose();
      return;
    }
    final dismissGuideSaveFeedback = _dismissGuideSaveFeedback;
    if (dismissGuideSaveFeedback != null) {
      // The feedback host is above this route. Don't mark it dirty while the
      // Navigator is disposing the form during a build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        dismissGuideSaveFeedback();
      });
    }
    // A rewarded-ad callback can outlive this route when the user backs out.
    // Always clear the process-wide overlay so it cannot cover the next page.
    RewardedAdLoadingOverlay.hide();
    WidgetsBinding.instance.removeObserver(this);
    _locationDebounce?.cancel();
    _titleController.removeListener(_markTitleEdited);
    _locationController.removeListener(_markLocationEdited);
    _memoController.removeListener(_markMemoEdited);
    _titleController.dispose();
    _locationController.dispose();
    _memoController.dispose();
    _newSupplyController.dispose();
    _scrollController.dispose();
    _newSupplyFocusNode.dispose();
    for (final draft in _supplies) {
      draft.dispose();
    }
    for (final draft in _preActions) {
      draft.dispose();
    }
    if (_ownsGroupContextProvider) {
      _groupContextProvider?.dispose();
    }
    super.dispose();
  }

  Future<void> _loadGroupContextIfNeeded() async {
    final provider = _groupContextProvider;
    if (provider == null) {
      return;
    }
    final userId = _resolveUserId();
    if (userId == null || userId.trim().isEmpty) {
      return;
    }
    await provider.load(userId.trim());
    if (mounted) {
      await _ensureDefaultGroupSelection(userId.trim());
      unawaited(_applyAutoShareDefaultIfNeeded());
    }
  }

  /// 소속된 활성 그룹 전체.
  List<GroupModel> get _allActiveGroups =>
      _groupContextProvider?.groups
          .where((group) => group.isActive)
          .toList(growable: false) ??
      const <GroupModel>[];

  /// 공유 대상으로 선택된 활성 그룹들.
  List<GroupModel> get _selectedGroupsForSharing => _allActiveGroups
      .where((group) => _selectedGroupIds.contains(group.id))
      .toList(growable: false);

  /// 아직 그룹 선택이 없으면 가장 최근에 공유했던 그룹(들)을, 없으면 자동선택된
  /// 대표 그룹 1개를 기본 선택한다.
  Future<void> _ensureDefaultGroupSelection(String? userId) async {
    if (_selectedGroupIds.isNotEmpty) {
      return;
    }
    final activeIds = _allActiveGroups.map((group) => group.id).toSet();
    if (activeIds.isEmpty) {
      return;
    }

    if (userId != null && userId.trim().isNotEmpty) {
      final lastUsed = await _readLastSharedGroupIds(userId.trim());
      final restored = lastUsed.where(activeIds.contains).toSet();
      if (restored.isNotEmpty) {
        if (mounted) {
          setState(() {
            _selectedGroupIds.addAll(restored);
          });
        }
        return;
      }
    }

    final primary = _groupContextProvider?.selectedGroup;
    if (primary != null && primary.isActive) {
      if (mounted) {
        setState(() {
          _selectedGroupIds.add(primary.id);
        });
      }
    }
  }

  String _lastSharedGroupsPrefKey(String userId) =>
      'planflow:group_last_shared_ids:v1:$userId';

  Future<Set<String>> _readLastSharedGroupIds(String userId) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final stored = preferences.getStringList(
        _lastSharedGroupsPrefKey(userId),
      );
      if (stored == null || stored.isEmpty) {
        return const <String>{};
      }
      return stored.toSet();
    } catch (error) {
      debugPrint('ConfirmScreen last shared groups read error: $error');
      return const <String>{};
    }
  }

  Future<void> _persistLastSharedGroupIds(
    String userId,
    Set<String> groupIds,
  ) async {
    if (groupIds.isEmpty) {
      return;
    }
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setStringList(
        _lastSharedGroupsPrefKey(userId),
        groupIds.toList(growable: false),
      );
    } catch (error) {
      debugPrint('ConfirmScreen last shared groups persist error: $error');
    }
  }

  /// 저장범위 카드 표시/자동공유 기본값 계산에 쓸 대표 그룹.
  GroupModel? get _selectedGroupForSharing {
    final selected = _selectedGroupsForSharing;
    if (selected.isNotEmpty) {
      return selected.first;
    }
    final primary = _groupContextProvider?.selectedGroup;
    if (primary != null && primary.isActive) {
      return primary;
    }
    return null;
  }

  bool get _canShareToSelectedGroup => _selectedGroupForSharing != null;

  Future<void> _pickGroupsForSharing() async {
    final all = _allActiveGroups;
    if (all.isEmpty) {
      return;
    }
    final result = await showGroupMultiSelectSheet(
      context,
      options: all
          .map((group) => GroupSelectOption(id: group.id, name: group.name))
          .toList(growable: false),
      initiallySelected: Set<String>.from(_selectedGroupIds),
      title: '공유할 그룹 선택',
    );
    if (result != null && mounted) {
      setState(() {
        _selectedGroupIds
          ..clear()
          ..addAll(result);
        _saveTargetTouchedByUser = true;
      });
    }
  }

  bool get _shouldSavePersonalEvent =>
      !_canShareToSelectedGroup ||
      _saveTarget == ScheduleSaveTarget.personalOnly ||
      _saveTarget == ScheduleSaveTarget.personalAndGroup;

  bool get _shouldSaveGroupEvent =>
      _canShareToSelectedGroup &&
      (_saveTarget == ScheduleSaveTarget.personalAndGroup ||
          _saveTarget == ScheduleSaveTarget.groupOnly);

  GroupEventRepository get _groupEventRepository =>
      widget.groupEventRepository ??
      (_groupEventRepositoryCache ??= GroupEventRepository.supabase());

  String _autoSharePrefKey(String userId, String groupId) =>
      'planflow:group_auto_share:v1:$userId:$groupId';

  Future<void> _applyAutoShareDefaultIfNeeded() async {
    // 사용자가 이미 저장 범위를 직접 골랐으면 자동 공유 기본값으로 덮어쓰지 않는다.
    if (_saveTargetTouchedByUser) {
      return;
    }

    final group = _selectedGroupForSharing;
    if (group == null) {
      return;
    }

    final userId = _resolveUserId();
    if (userId == null || userId.trim().isEmpty) {
      return;
    }

    try {
      final preferences = await SharedPreferences.getInstance();
      final key = _autoSharePrefKey(userId, group.id);
      final autoShareEnabled = preferences.getBool(key) ?? false;

      // await 사이에 사용자가 직접 골랐을 수 있으므로 적용 직전에 다시 확인.
      if (autoShareEnabled && mounted && !_saveTargetTouchedByUser) {
        setState(() {
          _saveTarget = ScheduleSaveTarget.personalAndGroup;
        });
      }
    } catch (error) {
      debugPrint('ConfirmScreen auto-share default error: $error');
    }
  }

  /// 그룹 리더가 저장 범위를 직접 고르지 않았고, 이 그룹에 대한 공유 여부를
  /// 아직 결정(다시 보지 않기/설정탭 토글)한 적이 없으면 등록 직전에 물어본다.
  Future<void> _maybePromptLeaderAutoShareIfNeeded(String userId) async {
    if (_saveTargetTouchedByUser) {
      return;
    }
    final group = _selectedGroupForSharing;
    if (group == null) {
      return;
    }
    final isLeaderOfGroup = _groupContextProvider?.leaderGroups.any(
          (leaderGroup) => leaderGroup.id == group.id,
        ) ??
        false;
    if (!isLeaderOfGroup) {
      return;
    }

    try {
      final preferences = await SharedPreferences.getInstance();
      final key = _autoSharePrefKey(userId, group.id);
      if (preferences.containsKey(key)) {
        // 이미 결정된 값이 있으면(다시 보지 않기 또는 설정탭) 물어보지 않고 그대로 적용.
        final enabled = preferences.getBool(key) ?? false;
        if (enabled && mounted && !_saveTargetTouchedByUser) {
          setState(() {
            _saveTarget = ScheduleSaveTarget.personalAndGroup;
          });
        }
        return;
      }

      if (!mounted) {
        return;
      }
      final choice = await _showLeaderShareConfirmDialog(group.name);
      if (choice == null || !mounted || _saveTargetTouchedByUser) {
        return;
      }

      if (choice.dontAskAgain) {
        await preferences.setBool(key, choice.share);
      }
      setState(() {
        _saveTarget = choice.share
            ? ScheduleSaveTarget.personalAndGroup
            : ScheduleSaveTarget.personalOnly;
      });
    } catch (error) {
      debugPrint('ConfirmScreen leader auto-share prompt error: $error');
    }
  }

  Future<_LeaderShareChoice?> _showLeaderShareConfirmDialog(String groupName) {
    var dontAskAgain = false;
    return showDialog<_LeaderShareChoice>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) {
            return AlertDialog(
              title: const Text('그룹에 일정을 공유할까요?'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('"$groupName" 그룹의 리더로서 이 일정을 그룹에도 공유할 수 있어요.'),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    key: const ValueKey('leader-share-dialog-dont-ask-again'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: dontAskAgain,
                    onChanged: (value) {
                      setDialogState(() {
                        dontAskAgain = value ?? false;
                      });
                    },
                    title: const Text('다시 보지 않기'),
                  ),
                ],
              ),
              actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              actions: [
                PlanFlowActionButtons(
                  buttons: [
                    PlanFlowActionButton(
                      buttonKey: const ValueKey('leader-share-decline-button'),
                      label: '아니요',
                      type: ActionButtonType.secondary,
                      flex: 1,
                      onPressed: () => Navigator.of(dialogContext).pop(
                        _LeaderShareChoice(
                          share: false,
                          dontAskAgain: dontAskAgain,
                        ),
                      ),
                    ),
                    PlanFlowActionButton(
                      buttonKey: const ValueKey('leader-share-accept-button'),
                      label: '공유',
                      type: ActionButtonType.primary,
                      flex: 1,
                      onPressed: () => Navigator.of(dialogContext).pop(
                        _LeaderShareChoice(
                          share: true,
                          dontAskAgain: dontAskAgain,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<GroupEventModel?> _createGroupEventFromDraft(
    EventModel draft,
    String userId, {
    required GroupModel group,
    String? personalEventId,
  }) async {
    final startAt = draft.startAt;
    if (startAt == null) {
      throw StateError('그룹 일정에는 시작 시간이 필요합니다.');
    }
    final endAt = draft.endAt ?? _eventRangeEnd(startAt, draft.endAt);
    final recurrenceType = _groupRecurrenceTypeFor(draft.recurrenceRule);
    return _groupEventRepository.createGroupEvent(
      GroupEventModel(
        id: '',
        groupId: group.id,
        title: draft.title,
        description: draft.memo,
        location: draft.location,
        startAt: startAt,
        endAt: endAt,
        allDay: draft.isAllDay,
        recurrenceType: recurrenceType,
        createdBy: userId,
        personalEventId: personalEventId,
        status: 'active',
      ),
    );
  }

  String _groupRecurrenceTypeFor(String? recurrenceRule) {
    final rule = recurrenceRule?.toUpperCase() ?? '';
    if (rule.contains('FREQ=DAILY')) {
      return 'daily';
    }
    if (rule.contains('FREQ=WEEKLY')) {
      return 'weekly';
    }
    if (rule.contains('FREQ=MONTHLY')) {
      return 'monthly';
    }
    return 'none';
  }

  void _markTitleEdited() {
    if (!_isApplyingHydration) {
      _titleEditedByUser = true;
    }
  }

  void _markLocationEdited() {
    if (!_isApplyingHydration) {
      _locationEditedByUser = true;
    }
  }

  void _handleLocationTextChanged(String value) {
    if (_isApplyingHydration) {
      return;
    }
    final trimmed = value.trim();
    if (_resolvedLocationLabel != null &&
        trimmed == _resolvedLocationLabel!.trim()) {
      return;
    }
    if (_locationLat == null && _locationLng == null) {
      return;
    }
    setState(() {
      _locationLat = null;
      _locationLng = null;
      _resolvedLocationLabel = null;
    });
  }

  void _markMemoEdited() {
    if (!_isApplyingHydration) {
      _memoEditedByUser = true;
    }
  }

  void _removeResolvedLocationFromTitle({
    required String previousLocationText,
    required String? resolvedLocationText,
  }) {
    if (_titleEditedByUser) {
      return;
    }

    final candidates = <String>{
      previousLocationText,
      if (resolvedLocationText != null) resolvedLocationText,
    };
    var title = _titleController.text.trim();
    for (final candidate in candidates) {
      title = _stripLocationCandidateFromTitle(title, candidate);
    }

    if (title.isEmpty || title == _titleController.text.trim()) {
      return;
    }

    _isApplyingHydration = true;
    _titleController.text = title;
    _isApplyingHydration = false;
  }

  String _stripLocationCandidateFromTitle(String title, String candidate) {
    final normalizedCandidate = candidate
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'\s*(?:에서|으로|로|에)$'), '')
        .trim();
    if (normalizedCandidate.length < 2) {
      return title;
    }

    final escaped = RegExp.escape(normalizedCandidate);
    final compactEscaped = RegExp.escape(
      normalizedCandidate.replaceAll(RegExp(r'\s+'), ''),
    );
    return title
        .replaceFirst(RegExp('^\\s*$escaped\\s*(?:에서|으로|로|에)?\\s*'), '')
        .replaceFirst(RegExp('^\\s*$compactEscaped\\s*(?:에서|으로|로|에)?\\s*'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  Future<void> _lookupLocation() async {
    final query = _locationController.text.trim();
    if (_isLookingUpLocation) {
      return;
    }

    setState(() {
      _isLookingUpLocation = true;
    });

    try {
      debugPrint('PlanFlow operation start: confirm.pick_location');

      // 좌표가 이미 고정된 경우: 현재 좌표로 바로 지도 열기
      LocationLookupResult? lockedResult;
      if (_locationLat != null && _locationLng != null) {
        lockedResult = LocationLookupResult(
          name: query.isNotEmpty ? query : '현재 위치',
          address: query,
          latitude: _locationLat!,
          longitude: _locationLng!,
          provider: LocationLookupProvider.manual,
        );
      }

      final selected = await pickLocationFromQuery(
        context: context,
        query: query,
        locationLookupService: widget.locationLookupService,
        appPermissionService: widget.permissionService,
        lockedResult: lockedResult,
      );

      if (!mounted || selected == null) {
        return;
      }

      final resolvedLabel = selected.bestPlaceLabel.trim();
      setState(() {
        _locationController.text =
            resolvedLabel.isNotEmpty ? resolvedLabel : selected.label;
        _locationLat = selected.latitude;
        _locationLng = selected.longitude;
        _resolvedLocationLabel =
            resolvedLabel.isNotEmpty ? resolvedLabel : selected.label.trim();
      });
      _removeResolvedLocationFromTitle(
        previousLocationText: query,
        resolvedLocationText: _resolvedLocationLabel,
      );
      _showMessage('정확한 위치를 선택했어요.');
    } catch (error, stackTrace) {
      debugPrint('ConfirmScreen location pick failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      _showMessage('위치 선택에 실패했어요. 잠시 후 다시 시도해 주세요.');
    } finally {
      debugPrint('PlanFlow operation end: confirm.pick_location');
      if (mounted) {
        setState(() {
          _isLookingUpLocation = false;
        });
      }
    }
  }

  Future<void> _resolveLocationCoordinatesIfNeeded() async {
    if (_skipOptionalMapLookupForQa) {
      // 격리 디버그 가이드 QA에서만 선택적 지도 조회를 생략한다.
      // 권한 요청·저장 흐름은 그대로 진행된다.
      debugPrint('[GeoResolve] stage=skip reason=qa_map_skip');
      return;
    }
    final query = _locationController.text.trim();
    if (_locationEditedByUser ||
        query.isEmpty ||
        _shouldSkipAutomaticLocationResolution(query) ||
        (_locationLat != null && _locationLng != null)) {
      // 좌표가 비어 있는데 조회를 건너뛴 이유를 기기 로그로 남긴다.
      debugPrint('[GeoResolve] stage=skip '
          'edited=$_locationEditedByUser empty=${query.isEmpty} '
          'alias=${query.isNotEmpty && _shouldSkipAutomaticLocationResolution(query)} '
          'hasCoords=${_locationLat != null && _locationLng != null}');
      return;
    }

    if (mounted) {
      setState(() {
        _isLookingUpLocation = true;
      });
    }
    try {
      final gpsFuture = _permissionService
          .getCurrentLocationWithPermission(requestIfMissing: false)
          .catchError((Object error, StackTrace stackTrace) {
        debugPrint('ConfirmScreen background GPS lookup skipped: $error');
        debugPrintStack(stackTrace: stackTrace);
        return null;
      });
      unawaited(gpsFuture);
      final results = await widget.locationLookupService.search(
        query,
        origin: null,
      );
      if (!mounted ||
          _locationEditedByUser ||
          query != _locationController.text.trim() ||
          results.isEmpty) {
        debugPrint('[GeoResolve] stage=no_result '
            'mounted=$mounted edited=$_locationEditedByUser '
            'queryChanged=${query != _locationController.text.trim()} '
            'count=${results.length}');
        return;
      }

      final selected = results.first;
      final resolvedLabel = selected.bestPlaceLabel.trim();
      _isApplyingHydration = true;
      setState(() {
        if (resolvedLabel.isNotEmpty) {
          _locationController.text = resolvedLabel;
        }
        _locationLat = selected.latitude;
        _locationLng = selected.longitude;
        _resolvedLocationLabel =
            resolvedLabel.isNotEmpty ? resolvedLabel : query;
      });
      _isApplyingHydration = false;
      _removeResolvedLocationFromTitle(
        previousLocationText: query,
        resolvedLocationText: _resolvedLocationLabel,
      );
    } catch (error) {
      debugPrint(
          'ConfirmScreen automatic location resolution failed: ${error.runtimeType}');
    } finally {
      if (mounted) {
        setState(() {
          _isLookingUpLocation = false;
        });
      }
    }
  }

  /// 저장 후 백그라운드에서 장소 좌표를 채운다(저장 자체는 막지 않음).
  /// [savedEvent]가 있으면(개인 일정 저장) 해상도 성공 시 그 이벤트를
  /// 장소와 좌표를 갱신한다. 화면이 이미 닫혔어도(mounted==false) DB
  /// 업데이트는 계속 진행한다 — UI 상태(_locationLat 등)만 mounted를 확인한다.
  Future<EventModel?> _resolveLocationCoordinatesAfterSave({
    required EventModel? savedEvent,
    required EventRepository repository,
  }) async {
    if (_skipOptionalMapLookupForQa) {
      debugPrint('[GeoResolve] stage=skip reason=qa_map_skip after_save');
      return savedEvent;
    }
    final query = (savedEvent?.location ?? _locationController.text).trim();
    final hasCoordinates = savedEvent?.hasValidLocationCoordinates ??
        (_locationLat != null && _locationLng != null);
    if (query.isEmpty ||
        _shouldSkipAutomaticLocationResolution(query) ||
        hasCoordinates) {
      // 이미 좌표가 있거나 개인 별칭이면 스킵
      DiagLogger.log(
        'GeoResolve',
        '스킵: 쿼리="${query.isEmpty ? '(빈값)' : query}" '
            '이미보유=$hasCoordinates '
            '개인별칭=${query.isNotEmpty && _shouldSkipAutomaticLocationResolution(query)}',
      );
      return savedEvent;
    }

    if (mounted) {
      setState(() {
        _isLookingUpLocation = true;
      });
    }
    try {
      final gpsFuture = _permissionService
          .getCurrentLocationWithPermission(requestIfMissing: false)
          .catchError((Object error, StackTrace stackTrace) {
        debugPrint('ConfirmScreen save-time GPS lookup skipped: $error');
        debugPrintStack(stackTrace: stackTrace);
        return null;
      });
      unawaited(gpsFuture);
      DiagLogger.log('GeoResolve', '검색시작: 쿼리="$query"');
      final results = await widget.locationLookupService.search(
        query,
        origin: null,
      );
      DiagLogger.log(
        'GeoResolve',
        '검색결과: 쿼리="$query" 결과수=${results.length}'
            '${results.isNotEmpty ? ' 1위="${results.first.name}" lat=${results.first.latitude} lng=${results.first.longitude}' : ''}',
      );
      // 화면이 이미 닫혔어도(저장 후 일정탭으로 이동) DB 업데이트는 계속
      // 진행한다 — mounted는 UI 반영 여부만 가른다(아래).
      if ((mounted && query != _locationController.text.trim()) ||
          results.isEmpty) {
        if (results.isEmpty) {
          DiagLogger.log('GeoResolve', '실패: 쿼리="$query" 결과없음 → 좌표 미설정');
        }
        return savedEvent;
      }

      final selected = results.first;
      // Keep the bound place text stable while the guide edits the time.
      final resolvedLabel =
          _confirmGuideOwner == null ? selected.bestPlaceLabel.trim() : query;
      final finalLabel = resolvedLabel.isNotEmpty ? resolvedLabel : query;
      if (mounted) {
        _isApplyingHydration = true;
        setState(() {
          if (resolvedLabel.isNotEmpty) {
            _locationController.text = resolvedLabel;
          }
          _locationLat = selected.latitude;
          _locationLng = selected.longitude;
          _resolvedLocationLabel = finalLabel;
        });
        _isApplyingHydration = false;
        _removeResolvedLocationFromTitle(
          previousLocationText: query,
          resolvedLocationText: finalLabel,
        );
      }
      DiagLogger.log(
        'GeoResolve',
        '성공: 쿼리="$query" 선택="${selected.name}" lat=${selected.latitude} lng=${selected.longitude}',
      );
      if (savedEvent != null) {
        final resolved = await repository.resolveEventLocationIfUnchanged(
          original: savedEvent,
          location: finalLabel,
          latitude: selected.latitude,
          longitude: selected.longitude,
        );
        if (resolved != null) {
          EventRefreshBus.instance.notifyChanged(
            reason: 'confirm_location_resolved',
            eventId: resolved.id,
            startAt: resolved.startAt,
          );
          return resolved;
        }
        return await repository.fetchEvent(savedEvent.id,
            userId: savedEvent.userId);
      }
    } catch (error) {
      debugPrint('ConfirmScreen save-time location resolution failed: $error');
      DiagLogger.log('GeoResolve', '오류: 쿼리="$query" error=$error');
    } finally {
      _isApplyingHydration = false;
      if (mounted) {
        setState(() {
          _isLookingUpLocation = false;
        });
      }
    }
    return savedEvent;
  }

  bool _shouldSkipAutomaticLocationResolution(String query) {
    final normalized = query.replaceAll(RegExp(r'\s+'), '');
    if (normalized.isEmpty) {
      return true;
    }
    if (_looksLikePersonalPlaceAlias(normalized)) {
      return true;
    }
    return false;
  }

  bool _looksLikePersonalPlaceAlias(String normalized) {
    const exactAliases = <String>{
      '집',
      '우리집',
      '내집',
      '자택',
      '본가',
      '처가',
      '시댁',
      '회사',
      '사무실',
    };
    if (exactAliases.contains(normalized)) {
      return true;
    }
    if (RegExp(r'^(우리|내|친정|부모님|엄마|아빠|할머니|할아버지).*(집|댁)$').hasMatch(normalized)) {
      return true;
    }
    if (normalized.length <= 6 &&
        (normalized.endsWith('집') ||
            normalized.endsWith('자택') ||
            normalized.endsWith('본가') ||
            normalized.endsWith('회사') ||
            normalized.endsWith('사무실'))) {
      return true;
    }
    return false;
  }

  bool _guideOwnsParseAdmission() => GuideQuotaRuntime.blocksOrdinaryUse(
        uid: authProvider.userId ?? SupabaseClientAccess.authCurrentId(),
        scoped: GuideScope.maybeOf(context),
      );

  void _guideParseDenied() {
    if (!mounted) return;
    setState(() {
      widget.parsedSchedule['parse_pending'] = false;
      widget.parsedSchedule['parse_failed'] = true;
      _isHydratingParsedSchedule = false;
      _showInitialHydrationLoader = false;
      _hydrateMessage = '안내 사용 승인을 확인하지 못했어요. 일반 무료 사용으로 전환하지 않았어요.';
    });
  }

  void _maybeHydrateParsedSchedule({
    GuidePermit? guidePermit,
    GuideReplayEntry? replayEntry,
  }) {
    if (widget.parsedSchedule['manual_text_confirmed'] == true &&
        widget.parsedSchedule['parse_pending'] != true) {
      return;
    }
    final rawText = _stringValue(widget.parsedSchedule['raw_text']);
    final shouldHydrate = widget.parsedSchedule['parse_pending'] == true ||
        widget.parsedSchedule['parse_failed'] == true ||
        (_titleController.text.trim().isEmpty &&
            rawText != null &&
            rawText.isNotEmpty);
    if (!shouldHydrate || rawText == null || rawText.isEmpty) {
      return;
    }
    unawaited(_hydrateParsedSchedule(
      rawText,
      guidePermit: guidePermit,
      replayEntry: replayEntry,
    ));
  }

  Future<bool> _restoreOrdinaryParseGrant(String parseBinding) async {
    // 이전 parse 성공 후 entitlement RPC가 실패한 경우에는 앱 재시작 뒤에도
    // 새 GPT 호출보다 먼저 같은 sessionId 소비를 재시도한다.
    final pendingBinding = await AdRewardState.instance.pendingConsumeBinding(
      feature: 'schedule_parse',
    );
    if (!mounted || _guideOwnsParseAdmission()) return false;
    if (pendingBinding != null && pendingBinding != parseBinding) {
      // The original draft is no longer available in this route. Discard the
      // orphaned local state and continue through a fresh gate instead of
      // permanently blocking all future schedules after an app restart.
      await AdRewardState.instance.clearPendingConsume(
        feature: 'schedule_parse',
      );
      if (!mounted || _guideOwnsParseAdmission()) return false;
      await AdService.instance.clearReward(feature: 'schedule_parse');
    }
    final pendingConsume =
        pendingBinding == null || pendingBinding != parseBinding
            ? null
            : await AdRewardState.instance.pendingConsumeRequestId(
                binding: parseBinding,
                feature: 'schedule_parse',
              );
    if (!mounted || _guideOwnsParseAdmission()) return false;
    if (pendingConsume != null) {
      _scheduleParseGrant = ScheduleParseEntryGrant(
        sessionId: pendingConsume,
        source: ScheduleParseEntitlementSource.dailyFree,
        dailyRemainingAtGate: 0,
      );
      _parseConsumptionPending = true;
      await _retryPendingParseConsumption();
      return true;
    }

    // 보상 잔여 상태가 있으면 (앱 재시작 후 또는 이전 시도 잔여) hydrate.
    var reentry = await AdRewardState.instance.consumeActiveRequestId(
      feature: 'schedule_parse',
    );
    if (!mounted || _guideOwnsParseAdmission()) return false;
    if (reentry != null) {
      final activeBinding = await AdRewardState.instance.activeGrantBinding(
        feature: 'schedule_parse',
      );
      if (!mounted || _guideOwnsParseAdmission()) return false;
      if (activeBinding == null || activeBinding != parseBinding) {
        await AdRewardState.instance.clear(
          feature: 'schedule_parse',
        );
        reentry = null;
      }
    }
    if (reentry != null) {
      // Recover the persisted reward as the grant for this parse attempt. It
      // must remain available until a successful parse clears it; otherwise a
      // process death/retry path could run GPT without consuming the granted
      // entitlement.
      _scheduleParseGrant = ScheduleParseEntryGrant(
        sessionId: reentry,
        source: ScheduleParseEntitlementSource.adRewarded,
        dailyRemainingAtGate: 0,
      );
      _maybeHydrateParsedSchedule();
      return true;
    }
    return false;
  }

  /// Check the guide or ordinary entitlement before automatic parsing.
  Future<void> _maybeRunAdGateThenHydrate() async {
    if (_adGateHandled) return;
    _adGateHandled = true;

    final rawText = _stringValue(widget.parsedSchedule['raw_text']);
    if (widget.parsedSchedule['parse_pending'] != true ||
        rawText == null ||
        rawText.isEmpty) {
      _maybeHydrateParsedSchedule();
      return;
    }

    final parseBinding = _scheduleParseBinding(rawText);
    final startedInGuide = _guideOwnsParseAdmission();
    if (!startedInGuide && await _restoreOrdinaryParseGrant(parseBinding)) {
      return;
    }
    if (!mounted) return;

    // ScheduleParseAdGate가 하루 무료 잔여를 먼저 확인한다. 잔여가 남아
    // 있으면 광고 다이얼로그 없이 즉시 onEnterAllowed가 호출되고, 소진된
    // 경우에만 다이얼로그 → 광고 순으로 진행한다(게이트 내부에서 처리).
    bool overlayVisible = false;
    // 이 진입(요청)의 가이드 레인. permit은 승인 콜백에서 로컬로만 잡아
    // dispatch 시점에 _hydrateParsedSchedule으로 직접 전달한다. 필드에
    // 캐시하지 않으므로 다음 재시도/재파싱이 이전 permit을 재사용할 수
    // 없고, 매 시도는 게이트에서 새 서버 승인(고유 operationId)을 받는다.
    GuidePermit? freshGuidePermit;
    GuideReplayEntry? freshReplayEntry;
    try {
      final guideCoordinator = GuideScope.maybeOf(context);
      final guideParseAttempt = startedInGuide || _guideOwnsParseAdmission();
      if (guideParseAttempt && guideCoordinator == null) {
        _guideParseDenied();
        return;
      }
      ScheduleParseEntryGrant? approvedGrant;
      await ScheduleParseAdGate.instance.tryEnterScheduleParse(
        context: context,
        guideCoordinator: guideParseAttempt ? guideCoordinator : null,
        guideOperation: guideParseAttempt ? GuideOperation.createParse : null,
        onGuideAllowed: (permit) {
          freshGuidePermit = permit;
          _parseAuthorized = true;
        },
        onGuideReplayAllowed: (entry) {
          freshReplayEntry = entry;
          _parseAuthorized = true;
        },
        onGuideDenied: (_) => _guideParseDenied(),
        onAdProgress: (stage) {
          if (!mounted) {
            return;
          }
          RewardedAdLoadingOverlay.hide();
          overlayVisible = false;
          if (stage == 'shown' || stage == 'loading') {
            RewardedAdLoadingOverlay.show(context, stage: stage);
            overlayVisible = true;
          }
        },
        onEnterAllowed: (grant) => approvedGrant = grant,
        onDenied: (reason) {
          if (!mounted) {
            return;
          }
          setState(() {
            // 광고를 거절하면 이 초안은 AI 파싱 대기 상태가 아니라
            // 사용자가 직접 편집·저장하는 수동 입력 상태가 된다. 대기
            // 플래그를 남겨두면 같은 라우트가 다시 만들어질 때 광고
            // 게이트와 hydrate가 반복되어, 사용자가 입력한 값이
            // 덮어써지거나 저장 직전에 다시 광고를 요구할 수 있다.
            widget.parsedSchedule['parse_pending'] = false;
            widget.parsedSchedule['manual_text_confirmed'] = true;
            widget.parsedSchedule['parse_failed'] = true;
            _hydrateMessage = scheduleParseGateDenialMessage(reason);
            if (_titleController.text.trim().isEmpty) {
              _titleController.text = rawText;
            }
            _isHydratingParsedSchedule = false;
            _showInitialHydrationLoader = false;
          });
        },
      );

      if (!mounted) return;
      final grant = approvedGrant;
      if (freshGuidePermit != null || freshReplayEntry != null) {
        _maybeHydrateParsedSchedule(
          guidePermit: freshGuidePermit,
          replayEntry: freshReplayEntry,
        );
      } else if (!guideParseAttempt && grant != null) {
        if (_guideOwnsParseAdmission()) {
          _guideParseDenied();
          return;
        }
        _recordScheduleParseGrant(grant);
        await AdRewardState.instance.bindActiveGrant(
          binding: parseBinding,
          feature: 'schedule_parse',
        );
        if (!mounted) return;
        // 진입 승인됨. GPT 파싱 실행(실제 소비는 파싱 시작 시점에 처리).
        _maybeHydrateParsedSchedule();
      }
    } catch (error, stackTrace) {
      debugPrint('ConfirmScreen rewarded parse flow failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      if (mounted) {
        setState(() {
          widget.parsedSchedule['parse_pending'] = false;
          widget.parsedSchedule['parse_failed'] = true;
          _isHydratingParsedSchedule = false;
          _showInitialHydrationLoader = false;
          _hydrateMessage = 'AI 정리를 시작하지 못했어요. 입력 내용을 확인하고 다시 시도해 주세요.';
        });
      }
    } finally {
      if (overlayVisible) {
        RewardedAdLoadingOverlay.hide();
      }
    }
  }

  void _recordScheduleParseGrant(ScheduleParseEntryGrant grant) {
    _scheduleParseGrant = grant;
    if (grant.source == ScheduleParseEntitlementSource.adRewarded) {
      unawaited(
          AnalyticsService.logAdFeatureSuccess(requestId: grant.sessionId));
    }
  }

  Future<void> _retryAiHydration() async {
    final guideParseAttempt = _guideOwnsParseAdmission();
    if (_parseConsumptionPending && !guideParseAttempt) {
      unawaited(_retryPendingParseConsumption());
      return;
    }
    final rawText = _stringValue(widget.parsedSchedule['raw_text']);
    if (!_parseAuthorized || rawText == null || rawText.trim().isEmpty) {
      return;
    }
    _adGateHandled = true;

    // 재시도마다 "지금" 가이드가 살아 있는지 실제 스냅숏으로 다시 확인한다.
    // 저장해 둔 모드 플래그나 이전 permit으로 레인을 정하지 않는다. 가이드가
    // 살아 있으면 이번 시도도 게이트에서 새 서버 승인(고유 operationId)을
    // 받아야 하며, 승인 거절(만료/uid 불일치/phase 불일치/replay)은 일반
    // 무료 사용이나 AI 호출로 절대 대체하지 않는다(fail-closed).
    final guideCoordinator = GuideScope.maybeOf(context);

    if (guideParseAttempt) {
      if (guideCoordinator == null) {
        _guideParseDenied();
        return;
      }
      GuidePermit? retryPermit;
      GuideReplayEntry? retryReplayEntry;
      try {
        await ScheduleParseAdGate.instance.tryEnterScheduleParse(
          context: context,
          guideCoordinator: guideCoordinator,
          guideOperation: GuideOperation.createParse,
          // 가이드 경로는 onEnterAllowed에 절대 도달하지 않는다(fail-closed).
          // 콜백 시그니처상 필수이므로 불변식 감시용 카운터만 둔다.
          onEnterAllowed: (_) {
            assert(false, 'guide path must never reach onEnterAllowed');
          },
          onGuideAllowed: (permit) {
            retryPermit = permit;
            _parseAuthorized = true;
          },
          onGuideReplayAllowed: (entry) {
            retryReplayEntry = entry;
            _parseAuthorized = true;
          },
          onGuideDenied: (_) => _guideParseDenied(),
        );
      } catch (error, stackTrace) {
        debugPrint('ConfirmScreen guided parse retry failed: $error');
        debugPrintStack(stackTrace: stackTrace);
        if (mounted) {
          setState(() {
            widget.parsedSchedule['parse_pending'] = false;
            widget.parsedSchedule['parse_failed'] = true;
            _isHydratingParsedSchedule = false;
            _showInitialHydrationLoader = false;
            _hydrateMessage = 'AI 정리를 시작하지 못했어요. 입력 내용을 확인하고 다시 시도해 주세요.';
          });
        }
        return;
      }
      if (!mounted) {
        return;
      }
      if (retryPermit == null && retryReplayEntry == null) {
        // onGuideDenied가 이미 fail-closed 상태를 반영했다. 일반 전환 없음.
        return;
      }
      setState(() {
        widget.parsedSchedule['parse_pending'] = true;
        widget.parsedSchedule['parse_failed'] = false;
        _hydrateMessage = null;
        _showInitialHydrationLoader = true;
      });
      // dispatch 시점에 잡은 permit을 이 요청의 레인으로 고정한다. 응답을
      // 기다리는 동안 가이드가 skip/종료되어도 이 요청은 일반 소비로
      // 전환되지 않는다(_hydrateParsedSchedule은 파라미터로만 판단).
      unawaited(_hydrateParsedSchedule(
        rawText.trim(),
        guidePermit: retryPermit,
        replayEntry: retryReplayEntry,
      ));
      return;
    }

    // 가이드 밖 재시도. 남아 있는 일반 grant가 있으면 기존과 동일하게 같은
    // 승인을 재사용한다(성공 시 정확히 1회 consume). grant가 없는데 가이드도
    // 이미 끝났다면 이 요청은 새로운 유료 대상 요청이므로 일반 게이트에서
    // 새 승인을 받고 성공 시 일반 사용량을 정확히 1회 소비해야 한다.
    final parseBinding = _scheduleParseBinding(rawText);
    if (_scheduleParseGrant == null) {
      bool overlayVisible = false;
      ScheduleParseEntryGrant? approvedGrant;
      try {
        await ScheduleParseAdGate.instance.tryEnterScheduleParse(
          context: context,
          onEnterAllowed: (grant) => approvedGrant = grant,
          onDenied: (reason) {
            if (!mounted) {
              return;
            }
            setState(() {
              widget.parsedSchedule['parse_pending'] = false;
              widget.parsedSchedule['manual_text_confirmed'] = true;
              widget.parsedSchedule['parse_failed'] = true;
              _hydrateMessage = scheduleParseGateDenialMessage(reason);
              if (_titleController.text.trim().isEmpty) {
                _titleController.text = rawText;
              }
              _isHydratingParsedSchedule = false;
              _showInitialHydrationLoader = false;
            });
          },
          onAdProgress: (stage) {
            if (!mounted) {
              return;
            }
            RewardedAdLoadingOverlay.hide();
            overlayVisible = false;
            if (stage == 'shown' || stage == 'loading') {
              RewardedAdLoadingOverlay.show(context, stage: stage);
              overlayVisible = true;
            }
          },
        );
        final grant = approvedGrant;
        if (!mounted) return;
        if (_guideOwnsParseAdmission()) {
          _guideParseDenied();
          return;
        }
        if (grant != null) _recordScheduleParseGrant(grant);
        final freshGrant = _scheduleParseGrant;
        if (freshGrant != null &&
            freshGrant.source == ScheduleParseEntitlementSource.adRewarded) {
          await AdRewardState.instance.bindActiveGrant(
            binding: parseBinding,
            feature: 'schedule_parse',
          );
        }
      } catch (error, stackTrace) {
        debugPrint('ConfirmScreen normal parse retry failed: $error');
        debugPrintStack(stackTrace: stackTrace);
        if (mounted) {
          setState(() {
            widget.parsedSchedule['parse_pending'] = false;
            widget.parsedSchedule['parse_failed'] = true;
            _isHydratingParsedSchedule = false;
            _showInitialHydrationLoader = false;
            _hydrateMessage = 'AI 정리를 시작하지 못했어요. 입력 내용을 확인하고 다시 시도해 주세요.';
          });
        }
        return;
      } finally {
        if (overlayVisible) {
          RewardedAdLoadingOverlay.hide();
        }
      }
      if (_scheduleParseGrant == null) {
        // 승인 거절: onDenied가 수동 입력 상태로 전환했다.
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      widget.parsedSchedule['parse_pending'] = true;
      widget.parsedSchedule['parse_failed'] = false;
      _hydrateMessage = null;
      _showInitialHydrationLoader = true;
    });
    unawaited(_hydrateParsedSchedule(rawText.trim()));
  }

  Future<void> _retryPendingParseConsumption() async {
    if (!mounted ||
        _guideOwnsParseAdmission() ||
        _isHydratingParsedSchedule ||
        _scheduleParseGrant == null) {
      return;
    }
    final rawText = _stringValue(widget.parsedSchedule['raw_text']);
    if (rawText == null || rawText.trim().isEmpty) {
      return;
    }
    if (mounted) {
      setState(() {
        _isHydratingParsedSchedule = true;
        _showInitialHydrationLoader = false;
        _hydrateMessage = null;
      });
    }
    // 보류된 소비 재시도는 항상 일반 레인의 연속이다: _parseConsumptionPending은
    // 일반 grant의 파싱이 성공한 뒤 consume RPC가 실패했을 때만 설정된다. 과거
    // 가이드 permit 필드가 있었다고 해서 이 소비를 건너뛰지 않는다(캐시된
    // permit 재사용 금지, 미납 소비 누수 방지).
    final grant = _scheduleParseGrant!;
    final consumed =
        await ScheduleParseEntitlementService.instance.consume(grant.sessionId);
    if (consumed == null) {
      if (mounted) {
        setState(() {
          _isHydratingParsedSchedule = false;
          _hydrateMessage = 'AI 정리는 완료됐지만 사용량 반영에 실패했어요. 잠시 후 다시 시도해 주세요.';
        });
      }
      return;
    }
    await AdRewardState.instance.clearPendingConsume(
      feature: 'schedule_parse',
    );
    await AdService.instance.clearReward(feature: 'schedule_parse');
    _parseConsumptionPending = false;
    if (mounted) {
      setState(() {
        widget.parsedSchedule['parse_pending'] = true;
        widget.parsedSchedule['parse_failed'] = false;
        _isHydratingParsedSchedule = false;
        _showInitialHydrationLoader = true;
      });
    }
    _hydrateParsedSchedule(rawText.trim());
  }

  Future<void> _hydrateParsedSchedule(
    String rawText, {
    GuidePermit? guidePermit,
    GuideReplayEntry? replayEntry,
  }) async {
    if (!mounted || _isHydratingParsedSchedule) {
      return;
    }
    final guided = guidePermit != null || replayEntry != null;
    if (replayEntry != null &&
        (ModalRoute.of(context)?.isCurrent == false ||
            !replayEntry.allows(
              coordinator: GuideScope.maybeOf(context),
              uid: authProvider.userId ?? SupabaseClientAccess.authCurrentId(),
              kind: GuideChargeKind.scheduleParse,
              operation: GuideOperation.createParse,
            ))) {
      _guideParseDenied();
      return;
    }
    if (!guided && _guideOwnsParseAdmission()) {
      _guideParseDenied();
      return;
    }

    _parseAuthorized = true;

    // 소비는 GPT 파싱이 성공한 뒤에만 수행한다. 시작 직후 소비하면
    // 취소·네트워크 오류·parse_failed 결과도 무료 횟수를 차감하게 된다.
    // ScheduleParseAdGate가 승인한 진입(grant가 있는 경우)에서만 그
    // grant.sessionId로 consume()을 호출한다(서버가 같은 sessionId 재호출을
    // 멱등 처리). 재시도 버튼은 같은 승인 grant를 재사용하므로, 새 광고나
    // 무료 횟수 차감 없이 성공한 한 번만 consume한다.
    //
    // guidePermit은 이 요청의 dispatch 시점에 고정된 가이드 레인이다. 응답을
    // 기다리는 동안 가이드가 skip·종료·단계 변경돼도 이 파라미터는 바뀌지
    // 않으므로, 승인받은 가이드 파싱이 일반 소비로 전환되지 않는다. 가이드
    // 종료 이후의 "새" 요청은 이 값을 전달받지 않으므로 정상적으로 1회
    // 소비한다.
    final grant = _scheduleParseGrant;

    setState(() {
      _isHydratingParsedSchedule = true;
      _showInitialHydrationLoader = false;
      _hydrateMessage = null;
    });

    try {
      final parsed = await widget.gptService.parseSchedule(rawText);
      if (!mounted) {
        return;
      }

      if (parsed['parse_failed'] == true) {
        unawaited(AnalyticsService.logScheduleParseFailed(reason: 'fallback'));
        _hydrateMessage = '일정을 바로 정리하지 못했어요. 입력 내용을 확인하고 다시 시도해 주세요.';
      }

      // 무료 횟수는 실제 AI 정리가 성공한 경우에만 차감한다. 실패한
      // 결과에서는 grant를 유지해 사용자가 재시도할 수 있고, 광고 보상
      // grant도 같은 시도에서 중복 소비되지 않는다.
      if (parsed['parse_failed'] != true &&
          !guided &&
          grant != null &&
          grant.source != ScheduleParseEntitlementSource.adFailedFreePass) {
        // Persist the server-side idempotent consume before clearing the
        // local reward. If the RPC is temporarily unavailable, retain the
        // reward so a later re-entry can retry the same session instead of
        // silently losing the grant or opening an unbounded free path.
        final consumed = _guideOwnsParseAdmission()
            ? null
            : await ScheduleParseEntitlementService.instance
                .consume(grant.sessionId);
        if (consumed != null) {
          await AdRewardState.instance.clearPendingConsume(
            feature: 'schedule_parse',
          );
          _scheduleParseGrant = null;
          await AdService.instance.clearReward(feature: 'schedule_parse');
        } else {
          await AdRewardState.instance.markPendingConsume(
            requestId: grant.sessionId,
            binding: _scheduleParseBinding(rawText),
            feature: 'schedule_parse',
          );
          _parseConsumptionPending = true;
          if (mounted) {
            setState(() {
              widget.parsedSchedule['parse_pending'] = true;
              widget.parsedSchedule['parse_failed'] = true;
              _isHydratingParsedSchedule = false;
              _showInitialHydrationLoader = false;
              _hydrateMessage = 'AI 정리는 완료됐지만 사용량 반영에 실패했어요. 잠시 후 다시 시도해 주세요.';
            });
          }
          return;
        }
      }

      if (parsed['parse_failed'] != true) {
        unawaited(
          AnalyticsService.logScheduleParsed(
            hasTime: parsed['start_at'] != null || parsed['end_at'] != null,
            hasLocation: _stringValue(parsed['location'])?.isNotEmpty == true,
          ),
        );
      }

      _isApplyingHydration = true;
      widget.parsedSchedule['parse_pending'] = false;
      widget.parsedSchedule['parse_failed'] = parsed['parse_failed'] == true;
      _initialParsedForLearning = Map<String, dynamic>.from(parsed);
      setState(() {
        final title = _stringValue(parsed['title']);
        if (!_titleEditedByUser && title != null && title.isNotEmpty) {
          _titleController.text = title;
        }

        final location = _stringValue(parsed['location']);
        if (!_locationEditedByUser && location != null && location.isNotEmpty) {
          final previousLocation = _locationController.text.trim();
          final parsedLat = _doubleValue(parsed['location_lat']);
          final parsedLng = _doubleValue(parsed['location_lng']);
          _locationController.text = location;
          final locationChanged = previousLocation.isNotEmpty &&
              previousLocation != location.trim();
          if (parsedLat != null && parsedLng != null) {
            _locationLat = parsedLat;
            _locationLng = parsedLng;
            _resolvedLocationLabel = location.trim();
          } else if (locationChanged) {
            _locationLat = null;
            _locationLng = null;
            _resolvedLocationLabel = null;
          }
        }

        final memo = _stringValue(parsed['memo']);
        if (!_memoEditedByUser && memo != null && memo.isNotEmpty) {
          _memoController.text = memo;
        }

        final supplies = _stringListValue(parsed['supplies']);
        if (supplies.isNotEmpty && _supplies.isEmpty) {
          _supplies.addAll(supplies.map(_SupplyDraft.new));
        }

        final parsedPreActions = _preActionsFromValue(parsed['pre_actions']);
        if (parsedPreActions.isNotEmpty && _preActions.isEmpty) {
          _preActions.addAll(parsedPreActions);
        }

        final parsedRecurrence = RecurrenceSelection.fromRRule(
          _stringValue(parsed['recurrence_rule']),
        );
        if (!parsedRecurrence.isNone) {
          _recurrenceSelection = parsedRecurrence;
        }

        if (!_startEditedByUser) {
          _startAt = _safeStartAt(
            parsed['start_at'] ?? _startAt,
            rawText: rawText,
          );
        }
        _setAmbiguousTimeFromParsed(parsed);
        if (!_endEditedByUser) {
          _endAt = _safeEndAt(parsed['end_at'], _startAt, rawText: rawText);
        }
        if (parsed['is_critical'] == true) {
          _isCritical = true;
        }
        if (parsed['use_strong_alarm'] == true) {
          _strongAlarm = true;
          _isCritical = true;
        }
      });
      _isApplyingHydration = false;
      unawaited(_resolveLocationCoordinatesIfNeeded());
    } catch (error) {
      if (mounted) {
        unawaited(AnalyticsService.logScheduleParseFailed(reason: 'gpt_error'));
        setState(() {
          widget.parsedSchedule['parse_pending'] = false;
          widget.parsedSchedule['parse_failed'] = true;
          _hydrateMessage = '일정을 바로 정리하지 못했어요. 필요한 내용만 직접 수정해 주세요.';
        });
      }
      debugPrint('ConfirmScreen hydration failed: $error');
    } finally {
      if (mounted) {
        setState(() {
          _isHydratingParsedSchedule = false;
        });
        _maybePromptTimePeriodClarification();
      }
    }
  }

  String? _resolveUserId() {
    final userId = widget.userId ??
        authProvider.userId ??
        Supabase.instance.client.auth.currentUser?.id;
    if (userId == null || userId.trim().isEmpty) {
      return null;
    }
    return userId.trim();
  }

  EventRepository? _resolveEventRepository() {
    if (widget.eventRepository != null) {
      return widget.eventRepository;
    }
    if (!AppEnv.isSupabaseReady) {
      return null;
    }
    return EventRepository.supabase();
  }

  AppPermissionService get _permissionService =>
      widget.permissionService ?? AppPermissionService();

  /// 알람 예약 후 권한이 부족한 경우 사용자에게 안내 다이얼로그를 표시.
  ///
  /// 실제 시스템 설정 화면을 여는 작업은 다이얼로그 밖에서 수행한다.
  /// 그래야 외부 Activity가 즉시 resumed를 발생시키더라도 그 전에
  /// [_pendingNavigateAfterSave]를 세울 수 있고, 저장된 일정을 다시 생성하는
  /// 중복 저장 상태를 만들지 않는다.
  Future<_ConfirmAlarmPermissionAction>
      _showAlarmPermissionGuardIfNeeded() async {
    if (!mounted) {
      return _ConfirmAlarmPermissionAction.none;
    }
    try {
      final snapshot = await _permissionService.checkAll();
      if (!mounted || snapshot.alarmWillFire) {
        return _ConfirmAlarmPermissionAction.none;
      }

      final missingExact = !snapshot.exactAlarmsGranted;
      final missingBattery = !snapshot.batteryOptimizationIgnored;
      final action = await showDialog<_ConfirmAlarmPermissionAction>(
            context: context,
            builder: (_) => _AlarmPermissionGuardDialog(
              missingExactAlarm: missingExact,
              missingBatteryOptimization: missingBattery,
            ),
          ) ??
          _ConfirmAlarmPermissionAction.none;
      if (!mounted || action == _ConfirmAlarmPermissionAction.none) {
        return action;
      }

      bool opened = false;
      if (action == _ConfirmAlarmPermissionAction.exactAlarmSettings) {
        opened = await GuideScope.openPermissionSettings(
            context, _permissionService.openAlarmSettings);
        if (!opened && mounted) {
          final cancel = GuideScope.beginPermissionSettingsReturnOf(context);
          try {
            opened = await _permissionService.requestExactAlarmPermission();
          } finally {
            if (!opened && WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed) {
              cancel?.call();
            }
          }
        }
      } else if (action ==
          _ConfirmAlarmPermissionAction.batteryOptimizationSettings) {
        opened = await GuideScope.openPermissionSettings(
            context, _permissionService.requestIgnoreBatteryOptimizations);
      }

      if (mounted && _confirmGuideOwner != null) {
        _showGuideSaveBlocked(
          opened ? 'alarm_settings_selected' : 'alarm_settings_unavailable',
          opened
              ? '알람 권한 설정을 선택해 일정을 저장하지 않았어요. 권한을 확인한 뒤 다시 저장해 주세요.'
              : '알람 설정을 열지 못해 저장하지 않았어요. Android 설정에서 알람 권한을 확인해 주세요.',
        );
      } else if (!opened && mounted) {
        _showMessage(
          '시스템 알람 설정 화면을 열지 못했어요. Android 설정에서 PlanFlow의 정확한 알람을 허용해 주세요.',
        );
      }
      return action;
    } catch (error) {
      if (_confirmGuideOwner != null) {
        _logSaveIssue('alarm_permission_check_failed');
      } else {
        debugPrint(
            'Alarm permission guard check failed (non-blocking): $error');
      }
      return _ConfirmAlarmPermissionAction.none;
    }
  }

  DateTime _eventRangeEnd(DateTime startAt, DateTime? endAt) {
    if (endAt != null && endAt.isAfter(startAt)) {
      return endAt;
    }
    if (_isMultiDay) {
      return startAt.add(const Duration(days: 1));
    }
    return startAt.add(const Duration(minutes: 30));
  }

  Future<bool> _showOverlapWarning(List<EventModel> overlappingEvents) {
    return showOverlapWarningDialog(
      context: context,
      overlappingEvents: overlappingEvents,
    );
  }

  bool _confirmSaveInFlight = false;
  bool _confirmCreateAttempted = false;
  GuideSnapshot? _confirmGuideOwner;
  String? _confirmAuthUid;
  EventModel? _confirmPersistedEvent;
  bool _confirmPostSaveTriggered = false;
  String? _confirmOperationId;
  VoidCallback? _dismissGuideSaveFeedback;

  static const _guideSaveOwnerChangedMessage =
      '로그인 또는 안내 세션이 바뀌어 저장하지 않았어요. 현재 안내를 확인해 주세요.';
  static const _guideSaveLocationMessage = '일정 장소를 입력해 주세요.';
  static const _guideSavedEventMessage =
      '일정은 저장됐어요. 안내가 이어지지 않았어요. 일정 목록에서 확인해 주세요.';
  static const _guideSaveUncertainMessage =
      '일정이 이미 저장됐을 수 있어요. 일정 목록에서 저장 여부를 확인해 주세요.';

  void _showGuideSaveBlocked(String reasonCode, String message) {
    _logSaveIssue(reasonCode);
    if (!mounted) return;
    _dismissGuideSaveFeedback = AppFeedbackService.showGuideSaveBlocked(
      context: context,
      reasonCode: reasonCode,
      message: message,
    );
    if (_dismissGuideSaveFeedback == null) _showMessage(message);
  }

  void _showSaveBlocked(String reasonCode, String message) {
    if (_confirmGuideOwner != null) {
      _showGuideSaveBlocked(reasonCode, message);
    } else if (mounted) {
      _showMessage(message);
    }
  }

  void _logSaveIssue(String reasonCode) {
    if (kDebugMode) debugPrint('ConfirmScreen save: $reasonCode');
  }

  bool _saveScreenIsMounted() {
    if (mounted) return true;
    if (_confirmGuideOwner != null) _logSaveIssue('screen_closed');
    return false;
  }

  bool _saveOwnerStillCurrent(String? originalUid) {
    if (!_saveScreenIsMounted()) return false;
    if (_resolveUserId() == originalUid) return true;
    if (_confirmGuideOwner != null) {
      _showGuideSaveBlocked(
        'owner_changed_during_location_permission',
        _guideSaveOwnerChangedMessage,
      );
    }
    return false;
  }

  void _showSaveFailure(String reasonCode, String fallbackMessage) {
    final message = _confirmPersistedEvent != null
        ? _guideSavedEventMessage
        : _confirmCreateAttempted
            ? _guideSaveUncertainMessage
            : fallbackMessage;
    _showSaveBlocked(reasonCode, message);
  }

  bool _sameGuideOwner(GuideSnapshot owner, {bool revision = false}) {
    if (!mounted ||
        _resolveUserId() != owner.uid ||
        (authProvider.userId != _confirmAuthUid)) {
      return false;
    }
    final current = GuideScope.maybeOf(context)?.state.value;
    return current != null &&
        current.uid == owner.uid &&
        current.sessionId == owner.sessionId &&
        current.run != GuideRun.terminal &&
        (!revision || current.revision == owner.revision);
  }

  Future<void> _save() async {
    if (_confirmSaveInFlight) return;
    _dismissGuideSaveFeedback?.call();
    _dismissGuideSaveFeedback = null;
    _confirmSaveInFlight = true;
    VoidCallback? endGuideSaveProgress;
    try {
      final coordinator = GuideScope.maybeOf(context);
      final current = coordinator?.state.value;
      if (_confirmGuideOwner != null && !_sameGuideOwner(_confirmGuideOwner!)) {
        final mayHaveSaved = _confirmCreateAttempted ||
            _confirmPersistedEvent != null ||
            _confirmGuideOwner!.createdEventId != null;
        _showGuideSaveBlocked(
          'owner_changed',
          mayHaveSaved
              ? _guideSaveUncertainMessage
              : _guideSaveOwnerChangedMessage,
        );
        return;
      }
      if (widget.pendingGuideConfirm != null &&
          (current == null || current.run == GuideRun.terminal)) {
        _showGuideSaveBlocked('owner_changed', _guideSaveOwnerChangedMessage);
        return;
      }
      if (current != null && current.run != GuideRun.terminal) {
        if (_confirmGuideOwner == null) {
          _confirmAuthUid = authProvider.userId;
          _confirmGuideOwner = current;
        }
        if (!_sameGuideOwner(_confirmGuideOwner!) ||
            current.sessionId == null) {
          _showGuideSaveBlocked(
              'guide_session_unavailable', '안내 로그인 상태를 확인해 주세요.');
          return;
        }
        // A new tap takes a fresh revision after validating the same owner.
        // The revision stays fixed for the rest of this save attempt.
        _confirmGuideOwner = current;
        final route = ModalRoute.of(context);
        if (route != null && coordinator != null) {
          endGuideSaveProgress = beginGuideSaveProgress(coordinator, route);
        }
        setState(() {});
        // A real saved ID must never re-enter createEvent, even after remount.
        if (_confirmPersistedEvent != null || current.createdEventId != null) {
          _confirmOperationId ??= current.savedCreateOperationId;
          final id = _confirmPersistedEvent?.id ?? current.createdEventId!;
          if (_confirmOperationId == null) {
            // Never leave the save tap silently doing nothing: the persisted
            // id exists but the guide operation binding is missing, so a
            // retry cannot be matched. Ask the user to check the list.
            _showGuideSaveBlocked('checkpoint_operation_missing',
                '이미 저장된 일정이에요. 일정 목록에서 확인해 주세요.');
            return;
          }
          final repository = _resolveEventRepository();
          if (repository == null) {
            _showGuideSaveBlocked(
                'checkpoint_repository_unavailable', _guideSavedEventMessage);
            return;
          }
          _confirmPersistedEvent ??=
              await repository.fetchEvent(id, userId: current.uid);
          if (!_saveScreenIsMounted()) return;
          if (!_sameGuideOwner(_confirmGuideOwner!)) {
            _showGuideSaveBlocked(
                'checkpoint_owner_changed', _guideSaveUncertainMessage);
            return;
          }
          if (_confirmPersistedEvent == null ||
              _confirmPersistedEvent!.id != id) {
            _showGuideSaveBlocked(
                'checkpoint_event_unavailable', _guideSaveUncertainMessage);
            return;
          }
          if (await _dispatchGuideSaveObserved(_confirmPersistedEvent!)) {
            await _finalizeConfirmSave(
              userId: current.uid,
              savedEvent: _confirmPersistedEvent,
              repository: repository,
            );
          }
          return;
        }
        if (_confirmCreateAttempted) {
          _showGuideSaveBlocked(
              'create_result_unknown', _guideSaveUncertainMessage);
          return;
        }
        if (current.run != GuideRun.active ||
            current.errorCode != null ||
            current.step != GuideStep.correctAndSave) {
          _showGuideSaveBlocked('guide_not_ready', '안내가 준비되지 않아 저장할 수 없어요.');
          return;
        }
      }
      await _saveActual();
    } catch (_) {
      // 제목·시작시간 같은 모호한 값으로 저장 여부를 추정하지 않는다.
      // 재연결 근거는 저장소 응답으로 확인된 실제 일정(또는 정식 ID)뿐이다.
      final recovered = _confirmPersistedEvent;
      if (!_saveScreenIsMounted()) return;
      if (recovered != null) {
        _confirmPersistedEvent = recovered;
        _confirmOperationId ??= _confirmSavedOperationId();
        var observed = false;
        try {
          observed = await _dispatchGuideSaveObserved(recovered);
        } catch (_) {
          _showGuideSaveBlocked(
              'checkpoint_reconnect_failed', _guideSavedEventMessage);
        }
        if (observed) {
          final repository = _resolveEventRepository();
          if (repository != null) {
            await _finalizeConfirmSave(
              userId: recovered.userId,
              savedEvent: recovered,
              repository: repository,
            );
          }
        }
        return;
      }
      if (_confirmGuideOwner != null) {
        _showGuideSaveBlocked('save_check_failed', _guideSaveUncertainMessage);
      } else {
        _showMessage('저장 상태를 확인하지 못했어요. 잠시 후 확인해 주세요.');
      }
    } finally {
      _confirmSaveInFlight = false;
      endGuideSaveProgress?.call();
      if (mounted && _confirmGuideOwner != null) setState(() {});
    }
  }

  Future<void> _saveActual() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      _showSaveBlocked('title_required', '제목을 입력해 주세요.');
      return;
    }

    // A guide event needs a place name. Coordinate lookup can finish in the
    // background, just as it does for a normal save.
    final guideCoordinator = GuideScope.maybeOf(context);
    final guideSnapshot = guideCoordinator?.state.value;
    final guideGateActive = guideSnapshot != null &&
        guideSnapshot.uid.isNotEmpty &&
        guideSnapshot.sessionId != null &&
        guideSnapshot.run == GuideRun.active &&
        guideSnapshot.step == GuideStep.correctAndSave;
    if (guideGateActive) {
      final locationText = _locationController.text.trim();
      final placeSatisfied = guideCreateLocationAllowed(
        location: locationText,
        latitude: _locationLat,
        longitude: _locationLng,
        allowUnresolvedCoordinates: true,
      );
      if (!placeSatisfied) {
        _showGuideSaveBlocked(
            'place_or_coordinates_required', _guideSaveLocationMessage);
        return;
      }
    }

    if (AppEnv.isSupabaseReady) {
      try {
        await authProvider.syncCurrentSession();
      } catch (error) {
        if (_confirmGuideOwner != null) {
          _logSaveIssue('session_sync_failed');
        } else {
          debugPrint('ConfirmScreen session sync failed before save: $error');
        }
      }
    }
    if (!_saveScreenIsMounted()) return;

    final userId = _resolveUserId();
    if (userId == null) {
      _showSaveBlocked('login_required', '로그인이 필요합니다.');
      return;
    }

    final repository = _resolveEventRepository();
    if (repository == null) {
      if (_confirmGuideOwner != null) {
        _showGuideSaveBlocked(
            'repository_unavailable', '일정 저장에 연결할 수 없어요. 잠시 후 다시 시도해 주세요.');
      } else {
        _showMessage('Supabase 환경이 설정되지 않아 저장할 수 없어요.');
        if (mounted) {
          context.go(AppRoutes.home);
        }
      }
      return;
    }

    if (_confirmGuideOwner == null) {
      await _maybePromptLeaderAutoShareIfNeeded(userId);
    }
    if (!_saveScreenIsMounted()) return;

    // 정확한 알람/배터리 권한이 필요한 Android에서는 실제 저장 전에
    // 먼저 권한을 확인한다. 사용자가 설정으로 이동하면 이번 저장은 중단하고,
    // 앱으로 돌아온 뒤 다시 저장을 눌렀을 때 권한이 확인된 경우에만 생성한다.
    final alarmPermissionAction = await _showAlarmPermissionGuardIfNeeded();
    if (!_saveScreenIsMounted()) return;
    if (alarmPermissionAction != _ConfirmAlarmPermissionAction.none) {
      return;
    }

    // 좌표 보정(외부 지오코딩 API 호출)은 더 이상 저장을 막지 않는다. 이전엔
    // 여기서 await로 결과를 기다려 저장 버튼을 눌러도 API 응답이 올 때까지
    // 몇 초씩 지연됐다(사용자 지적, 2026-07-23). 장소 이름(문자열)은 아래
    // draftEvent에 그대로 즉시 들어가고, 좌표만 저장 후 백그라운드에서 채운다.
    // 이 pass가 실패하거나 화면이 이미 닫혀도 home_screen의
    // _resolveEventsMissingCoords가 다음 홈 로드 때 이어서 보정하므로 안전망이
    // 이미 있다(중복 안전망, 데이터 유실 없음).
    final normalizedStartAt = planflowLocalDateTimeToUtc(_startAt);
    final normalizedEndAt =
        _endAt == null ? null : planflowLocalDateTimeToUtc(_endAt!);
    final isMultiDayByRange =
        _endAt != null && !DateUtils.isSameDay(_startAt, _endAt);

    final draftEvent = EventModel(
      id: '',
      userId: userId,
      title: title,
      startAt: normalizedStartAt,
      endAt: normalizedEndAt,
      location: _emptyToNull(_locationController.text),
      locationLat: _locationLat,
      locationLng: _locationLng,
      memo: _emptyToNull(_memoController.text),
      supplies: List<String>.unmodifiable(
        _supplies
            .map((draft) => draft.titleController.text.trim())
            .where((item) => item.isNotEmpty),
      ),
      participants: const <String>[],
      targets: const <String>[],
      isCritical: _isCritical,
      useStrongAlarm: _strongAlarm,
      recurrenceRule: _recurrenceSelection.toRRule(),
      isMultiDay: isMultiDayByRange,
      category: _category,
    );

    if (_confirmGuideOwner != null &&
        !_allowGuideCreate(draftEvent, _confirmGuideOwner!)) {
      return;
    }

    // Ask for foreground location only in response to this explicit Save tap,
    // and only when a personal, one-off future event already has destination
    // coordinates. Permission is optional: denial or platform errors must not
    // block persistence or fabricate an origin/ETA.
    final recurrenceRule = draftEvent.recurrenceRule?.trim();
    final isOneOff = recurrenceRule == null || recurrenceRule.isEmpty;
    final eventStartForPermission = draftEvent.startAt ?? _startAt;
    final isFutureEvent = eventStartForPermission.isAfter(_localNow());
    final hasResolvedDestination =
        draftEvent.locationLat != null && draftEvent.locationLng != null;
    if (_shouldSavePersonalEvent &&
        isOneOff &&
        isFutureEvent &&
        hasResolvedDestination) {
      final ownerBeforePermission = _resolveUserId();
      try {
        final alreadyGranted =
            await _permissionService.checkLocationPermission();
        if (!_saveOwnerStillCurrent(ownerBeforePermission)) return;
        if (!alreadyGranted) {
          await _permissionService.requestLocationPermission();
          if (!_saveOwnerStillCurrent(ownerBeforePermission)) return;
          // Keep session state fresh after the OS prompt before persisting.
          if (AppEnv.isSupabaseReady) {
            try {
              await authProvider.syncCurrentSession();
            } catch (error) {
              if (_confirmGuideOwner != null) {
                _logSaveIssue('session_sync_after_location_permission_failed');
              } else {
                debugPrint(
                    'ConfirmScreen session sync after location prompt failed: $error');
              }
            }
            if (!_saveOwnerStillCurrent(ownerBeforePermission)) return;
          }
        }
      } catch (error) {
        // Location is an optional preparation enhancement, never a save gate.
        if (_confirmGuideOwner != null) {
          _logSaveIssue('location_permission_check_failed');
        } else {
          debugPrint(
              'ConfirmScreen location permission request skipped: $error');
        }
        if (!_saveOwnerStillCurrent(ownerBeforePermission)) return;
      }
    }
    if (_shouldSavePersonalEvent) {
      final eventStart = draftEvent.startAt ?? _startAt;
      // 중복 시간대 조회는 경고용이다. 네트워크 오류로 조회가 실패해도
      // 저장 자체를 막지 않는다(이전에는 이 단계 예외가 '저장 상태를 확인하지
      // 못했어요'로 보이며 저장이 아예 중단됐다).
      List<EventModel> overlappingEvents = const <EventModel>[];
      try {
        overlappingEvents = await repository.findOverlappingEvents(
          rangeStart: eventStart,
          rangeEnd: _eventRangeEnd(eventStart, draftEvent.endAt),
          userId: userId,
        );
      } catch (error) {
        if (_confirmGuideOwner != null) {
          _logSaveIssue('overlap_lookup_failed');
        } else {
          debugPrint('Overlap lookup skipped before save: $error');
        }
      }
      if (!_saveScreenIsMounted()) return;
      final duplicateWarningEvents = filterDuplicateWarningEvents(
        draft: draftEvent,
        candidates: overlappingEvents,
      );
      if (!_saveScreenIsMounted()) return;
      if (duplicateWarningEvents.isNotEmpty) {
        unawaited(AnalyticsService.logConflictDetected());
        final shouldContinue = await _showOverlapWarning(
          duplicateWarningEvents,
        );
        if (!_saveScreenIsMounted()) return;
        if (!shouldContinue) {
          if (_confirmGuideOwner != null) {
            _showGuideSaveBlocked(
                'overlap_save_canceled', '겹치는 일정 확인에서 저장을 취소했어요.');
          }
          return;
        }
      }
    }

    setState(() {
      _isSaving = true;
    });
    try {
      EventModel? savedEvent;
      if (_confirmGuideOwner != null &&
          !_allowGuideCreate(draftEvent, _confirmGuideOwner!)) {
        return;
      }
      if (_shouldSavePersonalEvent) {
        if (_confirmGuideOwner != null) _confirmCreateAttempted = true;
        savedEvent = await repository.createEvent(draftEvent);
      }

      if (_confirmGuideOwner != null && savedEvent != null) {
        // Retain the real repository insert response before any fallible work.
        _confirmPersistedEvent = savedEvent;
        _confirmOperationId ??= _confirmSavedOperationId();
        if (!await _dispatchGuideSaveObserved(savedEvent)) return;
      }
      if (_confirmGuideOwner == null && _shouldSaveGroupEvent) {
        final targetGroups = _selectedGroupsForSharing;
        if (savedEvent == null) {
          // 그룹 전용 저장: 선택한 그룹마다 독립 그룹일정 생성.
          for (final group in targetGroups) {
            await _createGroupEventFromDraft(draftEvent, userId, group: group);
          }
        } else {
          // 개인+그룹: 선택한 그룹마다 개인일정에 연동된 그룹일정 생성.
          // events.group_event_id는 대표(첫) 그룹일정을 가리킨다(연동 여부 플래그).
          String? primaryGroupEventId;
          for (final group in targetGroups) {
            final createdGroupEvent = await _createGroupEventFromDraft(
              savedEvent,
              userId,
              group: group,
              personalEventId: savedEvent.id,
            );
            primaryGroupEventId ??= createdGroupEvent?.id;
          }
          if (primaryGroupEventId != null) {
            savedEvent = await repository.updateEvent(
              savedEvent.copyWith(groupEventId: primaryGroupEventId),
            );
          }
        }
        unawaited(
          _persistLastSharedGroupIds(
            userId,
            targetGroups.map((group) => group.id).toSet(),
          ),
        );
      }

      await _finalizeConfirmSave(
        userId: userId,
        savedEvent: savedEvent,
        repository: repository,
        groupStartAt: draftEvent.startAt,
      );
    } on StateError catch (error) {
      if (_confirmGuideOwner == null) {
        debugPrint('ConfirmScreen save state error: $error');
      }
      _showSaveFailure('save_state_error', _messageForSaveStateError(error));
    } on PostgrestException catch (error) {
      if (_confirmGuideOwner == null) {
        debugPrint(
          'ConfirmScreen save postgrest error: '
          'code=${error.code} message=${error.message} details=${error.details}',
        );
      }
      _showSaveFailure(
          'save_repository_error', _messageForPostgrestError(error));
    } catch (error, stackTrace) {
      if (_confirmGuideOwner == null) {
        debugPrint('ConfirmScreen save failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
      _showSaveFailure('save_failed', '저장하지 못했어요. 잠시 후 다시 시도해 주세요.');
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  Future<void> _finalizeConfirmSave({
    required String userId,
    required EventModel? savedEvent,
    required EventRepository repository,
    DateTime? groupStartAt,
  }) async {
    if (_confirmPostSaveTriggered) return;
    final guideOwner = _confirmGuideOwner;
    if (guideOwner != null && !_sameGuideOwner(guideOwner)) return;
    final guide = guideOwner == null ? null : GuideScope.maybeOf(context);
    _confirmPostSaveTriggered = true;
    final query = (savedEvent?.location ?? _locationController.text).trim();
    final needsCoordinates = !_shouldSkipAutomaticLocationResolution(query) &&
        (savedEvent?.hasUnresolvedLocation ??
            (_locationLat == null || _locationLng == null));
    final locationResolution = needsCoordinates
        ? _resolveLocationCoordinatesAfterSave(
            savedEvent: savedEvent,
            repository: repository,
          )
        : null;

    _PostSaveFollowUpResult? postSaveResult;
    if (savedEvent != null) {
      unawaited(_recordVoiceCorrectionLearning(userId: userId));
      postSaveResult = await _scheduleImmediateAlarmNotifications(
        event: savedEvent,
      );
      Future<void> followUps() => _runPostSaveFollowUps(
            userId: userId,
            event: savedEvent,
            repository: repository,
            locationResolution: guide == null ? null : locationResolution,
            guided: guide != null,
          );
      if (guide == null) {
        unawaited(followUps());
      } else {
        unawaited(GuideEventSaveFollowUps.enqueue(savedEvent, followUps));
        GuideEventSaveFollowUps.deferCalendarSync(
          state: guide.state,
          event: savedEvent,
          repository: repository,
          stillOwnsEvent: () =>
              authProvider.userId == _confirmAuthUid &&
              (repository is! SupabaseEventRepository ||
                  authProvider.userId == userId),
          export: _exportCalendarAfterSave,
        );
      }
    }

    if (!mounted || (guideOwner != null && !_sameGuideOwner(guideOwner))) {
      return;
    }
    if (savedEvent == null) _showMessage('그룹에 일정을 공유했어요.');
    EventRefreshBus.instance.notifyChanged(
      reason: 'confirm_saved',
      eventId: savedEvent?.id,
      startAt: savedEvent?.startAt ?? groupStartAt,
    );
    unawaited(AnalyticsService.logScheduleConfirmed());
    if (savedEvent != null) {
      unawaited(AnalyticsService.logEventCreated(source: 'voice'));
      if (guideOwner == null) unawaited(ReviewService.onEventSaved());
    }
    final alarmWarning = postSaveResult?.alarmWarningMessage;
    if (alarmWarning != null) _showMessage(alarmWarning);
    _navigateAfterSave(savedStartAt: savedEvent?.startAt ?? groupStartAt);
  }

  String _messageForSaveStateError(StateError error) {
    final text = error.message.toLowerCase();
    if (text.contains('signed-in user') || text.contains('current user')) {
      return '로그인 상태를 다시 확인해 주세요.';
    }
    if (text.contains('must match the signed-in user')) {
      return '로그인한 계정과 저장하려는 일정의 사용자 정보가 맞지 않아요. 다시 로그인해 주세요.';
    }
    return '저장할 준비가 아직 안 되었어요. 로그인 상태를 다시 확인해 주세요.';
  }

  bool get _shouldShowTimePeriodClarification {
    return _timePeriodAmbiguous &&
        _ambiguousTimeHour != null &&
        _ambiguousTimeMinute != null;
  }

  /// 오전/오후가 애매한 시각이 감지되면 화면 안에 조용히 카드로 두지 않고
  /// 모달로 바로 띄워 확인을 놓치지 않게 한다. 화면당 최초 1회만 자동으로
  /// 띄우고(초기 로컬 파싱 시점과 GPT hydrate 완료 시점 양쪽에서 호출되므로
  /// 중복 호출 대비 플래그로 가드), 이후에는 시간 필드 아래 작은 버튼으로
  /// 다시 열 수 있게 한다.
  void _maybePromptTimePeriodClarification() {
    if (!mounted ||
        _hasPromptedTimePeriodClarification ||
        !_shouldShowTimePeriodClarification) {
      return;
    }
    _hasPromptedTimePeriodClarification = true;
    unawaited(_showTimePeriodClarificationDialog());
  }

  Future<void> _showTimePeriodClarificationDialog() async {
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => _TimePeriodClarificationDialog(
        morningLabel: _ambiguousTimeLabel(afternoon: false),
        afternoonLabel: _ambiguousTimeLabel(afternoon: true),
        isMorningSelected: _isAmbiguousPeriodSelected(afternoon: false),
        isAfternoonSelected: _isAmbiguousPeriodSelected(afternoon: true),
        onSelect: (afternoon) {
          _applyAmbiguousTimePeriod(afternoon: afternoon);
          Navigator.of(dialogContext).pop();
        },
      ),
    );
  }

  void _applyAmbiguousTimePeriod({required bool afternoon}) {
    final hour = _ambiguousTimeHour;
    final minute = _ambiguousTimeMinute;
    if (hour == null || minute == null) {
      return;
    }
    final resolvedHour = afternoon
        ? hour == 12
            ? 12
            : hour + 12
        : hour == 12
            ? 0
            : hour;
    final previousStart = _startAt;
    final nextStart = DateTime(
      _startAt.year,
      _startAt.month,
      _startAt.day,
      resolvedHour,
      minute,
    );
    setState(() {
      _startEditedByUser = true;
      _startAt = nextStart;
      _endAt = shiftEventEndWhenStartChanges(
        previousStart: previousStart,
        newStart: _startAt,
        currentEnd: _endAt,
        endEditedByUser: _endEditedByUser,
      );
      if (_endAt != null && _endAt!.isBefore(_startAt)) {
        _endAt = _startAt;
      }
    });
  }

  String _ambiguousTimeLabel({required bool afternoon}) {
    final hour = _ambiguousTimeHour ?? _startAt.hour;
    final minute = _ambiguousTimeMinute ?? _startAt.minute;
    final minuteText = minute.toString().padLeft(2, '0');
    return '${afternoon ? '오후' : '오전'} $hour:$minuteText';
  }

  bool _isAmbiguousPeriodSelected({required bool afternoon}) {
    final hour = _ambiguousTimeHour;
    if (hour == null) {
      return false;
    }
    final resolvedHour = afternoon
        ? hour == 12
            ? 12
            : hour + 12
        : hour == 12
            ? 0
            : hour;
    return _startAt.hour == resolvedHour;
  }

  void _navigateAfterSave({DateTime? savedStartAt}) {
    if (!mounted) {
      return;
    }
    final owner = _confirmGuideOwner;
    if (owner == null) {
      final local = savedStartAt == null ? _startAt : planflowLocal(savedStartAt);
      final date = local.toIso8601String().split('T').first;
      context.go('${AppRoutes.calendar}?date=$date&openSheet=0');
      return;
    }
    if (!_sameGuideOwner(owner)) return;
    final current = GuideScope.maybeOf(context)!.state.value;
    if (current.version == owner.version &&
        current.step == GuideStep.savedDetail &&
        current.createdEventId?.isNotEmpty == true &&
        current.savedCreateOperationId == _confirmOperationId) {
      context.go(AppRoutes.home);
    }
  }

  // ---- Real UI guide integration ----
  // SaveObserved is dispatched only with the actual returned String ID and
  // readback EventModel. A late checkpoint failure does not undo the real
  // event — core retains createdEventId/savedCreateOperationId so the same
  // retry can reconnect without recreating the event.

  String _confirmSavedOperationId() =>
      'confirmSave:$_parseAttemptId:${identityHashCode(this)}';

  bool _denyGuideCreate(String reasonCode, String message) {
    _showGuideSaveBlocked(reasonCode, message);
    return false;
  }

  bool _allowGuideCreate(EventModel draft, GuideSnapshot owner) {
    final current = GuideScope.maybeOf(context)?.state.value;
    if (!_sameGuideOwner(owner) ||
        current == null ||
        current.sessionId == null ||
        draft.userId != owner.uid) {
      return _denyGuideCreate(
          'create_owner_changed', _guideSaveOwnerChangedMessage);
    }
    if (!_sameGuideOwner(owner, revision: true)) {
      return _denyGuideCreate(
          'create_revision_changed', '안내 상태가 바뀌어 저장하지 않았어요. 현재 안내를 확인해 주세요.');
    }
    if (current.errorCode != null) {
      return _denyGuideCreate(
          'create_guide_not_ready', '안내가 준비되지 않아 저장할 수 없어요.');
    }
    if (draft.isMultiDay || _saveTarget != ScheduleSaveTarget.personalOnly) {
      return _denyGuideCreate(
          'create_not_single_personal', '안내에서는 하루 안에 끝나는 개인 일정만 저장할 수 있어요.');
    }
    if (!guideCreateLocationAllowed(
      location: _locationController.text,
      latitude: _locationLat,
      longitude: _locationLng,
      allowUnresolvedCoordinates: true,
    )) {
      return _denyGuideCreate(
          'place_or_coordinates_required', _guideSaveLocationMessage);
    }
    final decision = GuideMutationPolicy.check(
      guide: current,
      intent: GuideMutationIntent(
        kind: GuideWriteKind.createPersonal,
        operationId: _confirmSavedOperationId(),
        isPersonal: true,
        isRecurrence: draft.recurrenceRule != null,
        changedFields: const <String>{},
        userConfirmed: true,
      ),
    );
    if (!decision.allowed) {
      final message = current.createdEventId != null
          ? _guideSavedEventMessage
          : draft.recurrenceRule != null
              ? '안내에서는 반복하지 않는 개인 일정만 저장할 수 있어요.'
              : '현재 안내 단계에서는 일정을 저장할 수 없어요.';
      return _denyGuideCreate(
          decision.reasonCode ?? 'create_policy_denied', message);
    }
    return true;
  }

  Future<bool> _dispatchGuideSaveObserved(EventModel persistedEvent) async {
    final owner = _confirmGuideOwner;
    if (!_saveScreenIsMounted()) return false;
    if (owner == null || !_sameGuideOwner(owner)) {
      _showGuideSaveBlocked(
          'checkpoint_owner_changed', _guideSaveUncertainMessage);
      return false;
    }
    final coordinator = GuideScope.maybeOf(context)!;
    final state = coordinator.state.value;
    if (persistedEvent.id.isEmpty ||
        persistedEvent.userId != owner.uid ||
        persistedEvent.groupEventId != null ||
        persistedEvent.externalId != null ||
        persistedEvent.recurrenceRule != null ||
        persistedEvent.isMultiDay) {
      _showGuideSaveBlocked(
          'checkpoint_event_ineligible', _guideSaveUncertainMessage);
      return false;
    }
    final result = await coordinator.dispatch(SaveObserved(
        uid: owner.uid,
        sessionId: owner.sessionId!,
        expectedRevision: state.revision,
        persistedEvent: persistedEvent,
        operationId: _confirmOperationId!));
    final accepted = _sameGuideOwner(owner) &&
        result.run == GuideRun.active &&
        result.step == GuideStep.savedDetail &&
        result.createdEventId == persistedEvent.id &&
        result.savedCreateOperationId == _confirmOperationId;
    if (!accepted && mounted && _sameGuideOwner(owner)) {
      // 격리된 QA 빌드에서만, 실제로 저장된 일정이 있으면 안내 단계를 다음으로
      // 넘겨 나머지 튜토리얼을 시험할 수 있게 한다. 본앱은 기존 재시도 안내를
      // 그대로 유지한다.
      if (_qaUnconfirmedSaveContinuationAllowed) {
        try {
          var current = coordinator.state.value;
          if (_sameGuideOwner(owner) &&
              current.uid == owner.uid &&
              current.sessionId == owner.sessionId &&
              current.run == GuideRun.blocked &&
              current.errorCode == guideCreatedCheckpointPendingCode &&
              current.createdEventId == persistedEvent.id &&
              current.savedCreateOperationId == _confirmOperationId) {
            // Retry the identical idempotent server bind before QA-local continuation.
            final rebound = await coordinator.dispatch(SaveObserved(
                uid: current.uid,
                sessionId: current.sessionId!,
                expectedRevision: current.revision,
                persistedEvent: persistedEvent,
                operationId: _confirmOperationId!));
            if (_sameGuideOwner(owner) &&
                rebound.step == GuideStep.savedDetail &&
                rebound.createdEventId == persistedEvent.id) {
              return true;
            }
            current = coordinator.state.value;
            if (_sameGuideOwner(owner) &&
                current.uid == owner.uid &&
                current.sessionId == owner.sessionId &&
                current.run == GuideRun.blocked &&
                current.errorCode == guideCreatedCheckpointPendingCode &&
                current.createdEventId == persistedEvent.id &&
                current.savedCreateOperationId == _confirmOperationId) {
              final local = await coordinator.dispatch(SaveUnconfirmedObserved(
                  uid: current.uid,
                  sessionId: current.sessionId!,
                  expectedRevision: current.revision,
                  persistedEvent: persistedEvent,
                  operationId: _confirmOperationId!));
              if (_sameGuideOwner(owner) &&
                  local.step == GuideStep.savedDetail &&
                  local.createdEventId == persistedEvent.id) {
                _showMessage('일정은 저장됐어요. 안내 연결 없이 다음 단계로 넘어갑니다.');
                return true;
              }
            }
          }
        } catch (_) {
          _logSaveIssue('qa_checkpoint_continuation_failed');
        }
      }
    }
    if (!accepted) {
      if (!_saveScreenIsMounted()) return false;
      if (!_sameGuideOwner(owner)) {
        _showGuideSaveBlocked(
            'checkpoint_owner_changed', _guideSaveUncertainMessage);
      } else {
        _showGuideSaveBlocked(
            'checkpoint_not_accepted', _guideSavedEventMessage);
      }
    }
    return accepted;
  }

  /// 저장 확인(서버 바인딩) 없이도 QA에서 안내를 이어갈 수 있는 빌드인가.
  /// kDebugMode + 격리 QA 플래그 두 개가 모두 있어야 한다.
  bool get _qaUnconfirmedSaveContinuationAllowed => guideQaAdvanceEnabled;

  /// 저장 전 오전/오후 확인은 [_showTimePeriodClarificationDialog] 모달이
  /// 담당한다(자동 1회 표시). 이 버튼은 사용자가 모달을 닫아버렸거나
  /// 다시 선택을 바꾸고 싶을 때 재확인용으로 남겨둔다.
  Widget _buildTimePeriodClarificationReopenButton() {
    return Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        onPressed: () => unawaited(_showTimePeriodClarificationDialog()),
        icon: const Icon(Icons.schedule_outlined, size: 16),
        label: Text(
          '오전/오후 확인: ${_ambiguousTimeLabel(afternoon: _startAt.hour >= 12)}',
        ),
        style: OutlinedButton.styleFrom(
          foregroundColor: PlanFlowColors.primaryMid,
          side: const BorderSide(color: PlanFlowColors.primaryFaint),
        ),
      ),
    );
  }

  String _messageForPostgrestError(PostgrestException error) {
    final code = error.code?.toUpperCase() ?? '';
    final text =
        '${error.message} ${error.details} ${error.hint}'.toLowerCase();
    if (code == '42501' ||
        text.contains('row-level security') ||
        text.contains('permission denied')) {
      return 'Supabase 권한 설정이 막고 있어요. 로그인 상태와 RLS를 확인해 주세요.';
    }
    if (code == '23503' || text.contains('foreign key')) {
      return '로그인 프로필이 아직 준비되지 않았어요. 다시 로그인한 뒤 저장해 주세요.';
    }
    if (text.contains('users') && text.contains('does not exist')) {
      return '사용자 정보가 아직 준비되지 않았어요. 잠시 후 다시 시도해 주세요.';
    }
    if (text.contains('events') && text.contains('does not exist')) {
      return '일정 저장 테이블이 아직 준비되지 않았어요. Supabase 설정을 확인해 주세요.';
    }
    return '저장하지 못했어요. Supabase 연결 상태를 확인해 주세요.';
  }

  void _setAmbiguousTimeFromParsed(Map<String, dynamic> parsed) {
    final rawText = _stringValue(parsed['raw_text']);
    final clock = _ambiguousClockFromRawText(rawText) ??
        (parsed['time_period_ambiguous'] == true
            ? _AmbiguousMeridiemClock.fromDateTime(_startAt)
            : null);
    _timePeriodAmbiguous = clock != null;
    _ambiguousTimeHour = clock?.hour;
    _ambiguousTimeMinute = clock?.minute;
  }

  _AmbiguousMeridiemClock? _ambiguousClockFromRawText(String? rawText) {
    if (rawText == null || rawText.trim().isEmpty) {
      return null;
    }
    final text = rawText.replaceAll(RegExp(r'\s+'), '');
    final numericMatch = RegExp(
      r'(?:(오전|오후|아침|낮|점심|저녁|밤|새벽))?(\d{1,2})시(?:(\d{1,2})분?|(반))?',
    ).firstMatch(text);
    if (numericMatch != null) {
      if (numericMatch.group(1) != null) {
        return null;
      }
      final hour = int.tryParse(numericMatch.group(2) ?? '');
      final minute = numericMatch.group(4) != null
          ? 30
          : int.tryParse(numericMatch.group(3) ?? '') ?? 0;
      return _ambiguousClockFromParts(hour: hour, minute: minute);
    }
    // 분 표현은 반드시 "N분"처럼 리터럴 "분"이 뒤따라야만 group3으로
    // 캡처된다("분?"이 아니라 "분" 필수). "반"만 있고 "분"이 없는 경우
    // (예: "여덟시반에") group3 alt는 실패해야 "반" alt(group4)로 정상
    // 폴백하며, 뒤에 붙는 조사("에" 등)를 group3이 그리디하게 삼켜버리는
    // 것을 방지한다(gpt_service.dart와 동일 근본원인, 커밋 9cdcd9f 참고).
    final koreanMatch = RegExp(
      r'(?:(오전|오후|아침|낮|점심|저녁|밤|새벽))?([가-힣]{1,8})시(?:([가-힣]{1,8}|\d{1,2})분|(반))?',
    ).firstMatch(text);
    if (koreanMatch == null || koreanMatch.group(1) != null) {
      return null;
    }
    final minuteText = koreanMatch.group(3);
    final minute = koreanMatch.group(4) != null || minuteText == '반'
        ? 30
        : int.tryParse(minuteText ?? '') ?? _koreanNumber(minuteText) ?? 0;
    return _ambiguousClockFromParts(
      hour: _koreanNumber(koreanMatch.group(2)),
      minute: minute,
    );
  }

  _AmbiguousMeridiemClock? _ambiguousClockFromParts({
    required int? hour,
    required int minute,
  }) {
    if (hour == null || hour < 7 || hour > 12 || minute < 0 || minute > 59) {
      return null;
    }
    return _AmbiguousMeridiemClock(hour: hour, minute: minute);
  }

  int? _koreanNumber(String? rawText) {
    if (rawText == null || rawText.isEmpty) {
      return null;
    }
    const values = <String, int>{
      '영': 0,
      '공': 0,
      '한': 1,
      '하나': 1,
      '일': 1,
      '두': 2,
      '둘': 2,
      '이': 2,
      '세': 3,
      '셋': 3,
      '삼': 3,
      '네': 4,
      '넷': 4,
      '사': 4,
      '다섯': 5,
      '오': 5,
      '여섯': 6,
      '육': 6,
      '일곱': 7,
      '칠': 7,
      '여덟': 8,
      '팔': 8,
      '아홉': 9,
      '구': 9,
      '열': 10,
      '십': 10,
      '열한': 11,
      '열하나': 11,
      '십일': 11,
      '열두': 12,
      '열둘': 12,
      '십이': 12,
      '삼십': 30,
      '사십': 40,
      '오십': 50,
    };
    final text = rawText.replaceAll(' ', '');
    final direct = values[text];
    if (direct != null) {
      return direct;
    }
    return _sinoKoreanTensFallback(text);
  }

  // 사이노-한글 조합 수사(십오=15, 이십=20, 이십오=25, 삼십오=35 등) 폴백.
  // gpt_service.dart의 _parseKoreanNumber와 동일한 로직(회귀 검증됨,
  // 수정 시 두 구현을 함께 갱신할 것).
  int? _sinoKoreanTensFallback(String text) {
    const sinoDigits = <String, int>{
      '일': 1,
      '이': 2,
      '삼': 3,
      '사': 4,
      '오': 5,
      '육': 6,
      '륙': 6,
      '칠': 7,
      '팔': 8,
      '구': 9,
    };
    if (text == '십') {
      return 10;
    }
    final tenMatch = RegExp(
      r'^(?:(일|이|삼|사|오|육|륙|칠|팔|구)?십)?(일|이|삼|사|오|육|륙|칠|팔|구)?$',
    ).firstMatch(text);
    if (tenMatch != null && tenMatch.group(0)!.isNotEmpty) {
      final tens = tenMatch.group(1);
      final ones = tenMatch.group(2);
      var value = text.contains('십') ? (sinoDigits[tens] ?? 1) * 10 : 0;
      value += sinoDigits[ones] ?? 0;
      return value == 0 ? null : value;
    }
    return null;
  }

  Future<void> _recordVoiceCorrectionLearning({required String userId}) async {
    if (!AppEnv.isSupabaseReady) {
      return;
    }
    try {
      final settings = await SettingsRepository.supabase().fetchSettings(
        userId,
      );
      if (settings?.voiceCorrectionLearningEnabled == false) {
        return;
      }
      final repository = widget.voiceCorrectionRuleRepository ??
          VoiceCorrectionRuleRepository.supabase();
      final rules = <VoiceCorrectionRule>[];

      final originalStt = _stringValue(
        widget.parsedSchedule['stt_original_text'],
      );
      final rawText = _stringValue(widget.parsedSchedule['raw_text']);
      if (widget.parsedSchedule['manual_text_confirmed'] == true &&
          originalStt != null &&
          rawText != null &&
          originalStt != rawText) {
        rules.addAll(
          widget.voiceCorrectionLearningService.extractRules(
            originalText: originalStt,
            correctedText: rawText,
            stage: VoiceCorrectionStage.stt,
            field: VoiceCorrectionField.transcript,
            userId: userId,
          ),
        );
      }

      final initial = _initialParsedForLearning ?? widget.parsedSchedule;
      rules.addAll(
        _extractParseCorrectionRules(userId: userId, initial: initial),
      );

      var recorded = false;
      for (final rule in rules) {
        if (!widget.voiceCorrectionLearningService.shouldRecordRule(rule)) {
          continue;
        }
        await repository.recordPersonalRule(rule);
        recorded = true;
      }
      if (recorded && mounted) {
        _showMessage('이 수정 패턴을 다음에도 참고할게요.');
      }
    } catch (error, stackTrace) {
      debugPrint('ConfirmScreen correction learning skipped: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  List<VoiceCorrectionRule> _extractParseCorrectionRules({
    required String userId,
    required Map<String, dynamic> initial,
  }) {
    final rules = <VoiceCorrectionRule>[];
    void addRule({
      required VoiceCorrectionField field,
      required String? original,
      required String corrected,
    }) {
      if (original == null || original.trim() == corrected.trim()) {
        return;
      }
      rules.addAll(
        widget.voiceCorrectionLearningService.extractRules(
          originalText: original,
          correctedText: corrected,
          stage: VoiceCorrectionStage.parse,
          field: field,
          userId: userId,
        ),
      );
    }

    addRule(
      field: VoiceCorrectionField.title,
      original: _stringValue(initial['title']),
      corrected: _titleController.text.trim(),
    );
    addRule(
      field: VoiceCorrectionField.location,
      original: _stringValue(initial['location']),
      corrected: _locationController.text.trim(),
    );
    addRule(
      field: VoiceCorrectionField.supplies,
      original: _stringListValue(initial['supplies']).join(', '),
      corrected: _supplies
          .map((draft) => draft.titleController.text.trim())
          .where((item) => item.isNotEmpty)
          .join(', '),
    );
    addRule(
      field: VoiceCorrectionField.recurrence,
      original: _stringValue(initial['recurrence_rule']),
      corrected: _recurrenceSelection.toRRule() ?? '',
    );
    return rules;
  }

  Future<void> _saveRelatedRecords({
    required String userId,
    required EventModel event,
    Duration departureSafetyMargin = DepartureAlarmService.safetyMargin,
  }) async {
    final eventStartAt = event.startAt ?? _startAt;
    final preActionPayloads = _buildPreActionPayloads(
      userId: userId,
      eventId: event.id,
      eventStartAt: eventStartAt,
    );
    final travelPreAction = await _buildTravelPreActionPayload(
      userId: userId,
      eventId: event.id,
      eventStartAt: eventStartAt,
    );
    if (travelPreAction != null) {
      preActionPayloads.add(travelPreAction);
    }
    final reminderPayloads = _buildReminderPayloads(
      userId: userId,
      eventId: event.id,
      eventStartAt: eventStartAt,
      reminderOffset: _reminderOffset,
    );

    await _tryFollowUp(
      () => widget.backend.insertPreActions(preActionPayloads),
      label: 'pre_actions',
    );
    await _tryFollowUp(() {
      DiagLogger.log(
        'SmartPrep',
        'payloads=${preActionPayloads.length} loc="${event.location ?? ''}"',
      );
      return widget.smartPreparationAlarmService.schedulePayloads(
        eventId: event.id,
        eventTitle: event.title,
        payloads: preActionPayloads,
        notificationKeyPrefix: 'pre_action',
      );
    }, label: 'smart_preparation_alarm_notifications');
    await _tryFollowUp(
      () => widget.backend.insertReminders(reminderPayloads),
      label: 'reminders',
    );
    await _tryFollowUp(() async {
      final result = await widget.departureAlarmService.scheduleForEvent(
        event,
        safetyMarginOverride: departureSafetyMargin,
      );
      final hasCoords = event.locationLat != null && event.locationLng != null;
      // 릴리즈 기기에서도 확인 가능하도록 DiagLogger로 등록/스킵 사유를 남긴다.
      DiagLogger.log(
        'DepartureAlarm',
        result.isScheduled
            ? 'scheduled hasCoords=$hasCoords loc="${event.location ?? ''}"'
            : 'skipped reason=${result.skippedReason ?? 'unknown'} '
                'hasCoords=$hasCoords loc="${event.location ?? ''}"',
      );
    }, label: 'departure_alarm');

    final location = _emptyToNull(_locationController.text);
    if (location != null) {
      await _tryFollowUp(
        () => widget.backend.insertLocationHistory(<String, dynamic>{
          'user_id': userId,
          'event_id': event.id,
          'location': location,
          'supplies': event.supplies,
        }),
        label: 'location_history',
      );
    }

    final rawText = _stringValue(widget.parsedSchedule['raw_text']);
    if (rawText != null) {
      await _tryFollowUp(
        () => widget.backend.insertVoiceLog(<String, dynamic>{
          'user_id': userId,
          'event_id': event.id,
          'raw_text': rawText,
          'parsed_json': widget.parsedSchedule,
        }),
        label: 'voice_logs',
      );
    }
  }

  Future<_PostSaveFollowUpResult> _scheduleImmediateAlarmNotifications({
    required EventModel event,
  }) async {
    final alarmFailures = <_AlarmScheduleFailure>[];
    final eventStartAt = event.startAt ?? _startAt;
    final reminderPayloads = _buildReminderPayloads(
      userId: event.userId,
      eventId: event.id,
      eventStartAt: eventStartAt,
      reminderOffset: _reminderOffset,
    );
    await _scheduleCriticalAlarmFromReminderPayloads(
      event: event,
      reminderPayloads: reminderPayloads,
      alarmFailures: alarmFailures,
    );

    final reminderOffset = _reminderOffset;
    if (!_isCritical && reminderOffset != null) {
      var eventReminderNotifyAt = eventStartAt.subtract(reminderOffset);
      // 기본 60분 전 알림 시각이 이미 과거지만 일정 시작은 아직 미래라면
      // (= 1시간 이내 시작 일정) 스킵되지 않도록 시작 정각으로 보정한다.
      final reminderNow = DateTime.now();
      if (!eventReminderNotifyAt.isAfter(reminderNow) &&
          eventStartAt.isAfter(reminderNow)) {
        eventReminderNotifyAt = eventStartAt;
      }
      await _tryFollowUp(() async {
        final result =
            await widget.notificationService.scheduleEventReminderWithResult(
          id: widget.notificationService.notificationIdFor(
            '${event.id}:push',
          ),
          title: event.title,
          body: '일정 시작: ${event.title}',
          notifyAt: eventReminderNotifyAt,
          payload: 'event:${event.id}',
        );
        _recordAlarmScheduleResult(
          result,
          label: 'local_event_reminder',
          failures: alarmFailures,
        );
      }, label: 'local_event_reminder');
    }
    return _PostSaveFollowUpResult(alarmFailures: alarmFailures);
  }

  Future<void> _scheduleCriticalAlarmFromReminderPayloads({
    required EventModel event,
    required List<Map<String, dynamic>> reminderPayloads,
    required List<_AlarmScheduleFailure> alarmFailures,
  }) async {
    final payload = reminderPayloads
        .where((row) => row['type'] == 'system_alarm')
        .firstOrNull;
    if (payload == null) {
      return;
    }
    final notifyAtValue = payload['notify_at'];
    final notifyAt = notifyAtValue is DateTime
        ? notifyAtValue
        : DateTime.tryParse(notifyAtValue?.toString() ?? '');
    if (notifyAt == null || !notifyAt.isAfter(DateTime.now())) {
      debugPrint(
        'ConfirmScreen critical alarm skipped because notify_at is invalid.',
      );
      return;
    }

    await _tryFollowUp(() async {
      // Android+좌표 있는 강한알람은 트리거 시각에 조용히 preflight를 돌려
      // 신선한 GPS·경로 API로 재계산된 출발 시각에 재무장한다(예: 12:00 →
      // 12:30). 그 외(iOS/약한알람/무좌표)는 기존 예약 그대로다.
      final service = CriticalAlarmPreflightService(
        notificationService: widget.notificationService,
      );
      final result = await service.scheduleCriticalAlarmWithTravelRecalc(
        event: event,
        id: widget.notificationService.notificationIdFor(
          '${event.id}:critical',
        ),
        title: event.title,
        notifyAt: notifyAt,
        body: '중요 일정이 곧 시작됩니다.',
        payload: 'event:${event.id}',
        useStrongAlarm: _strongAlarm,
      );
      _recordAlarmScheduleResult(
        result,
        label: 'critical_alarm',
        failures: alarmFailures,
      );
    }, label: 'critical_alarm');
  }

  void _recordAlarmScheduleResult(
    NotificationScheduleResult result, {
    required String label,
    required List<_AlarmScheduleFailure> failures,
  }) {
    if (result.isScheduled) {
      DiagLogger.log(
        'ConfirmScreen',
        '$label scheduled notifyAt=${result.notifyAt.toIso8601String()}',
      );
      return;
    }
    final message = result.message ?? '알림을 예약하지 못했습니다.';
    DiagLogger.log(
      'ConfirmScreen',
      '$label failed status=${result.status.name} '
          'notifyAt=${result.notifyAt.toIso8601String()} message=$message',
    );
    if (result.status == NotificationScheduleStatus.skippedPast) {
      return;
    }
    failures.add(
      _AlarmScheduleFailure(
        label: label,
        status: result.status,
        message: message,
      ),
    );
  }

  Future<void> _tryFollowUp(
    Future<void> Function() action, {
    required String label,
  }) async {
    try {
      await action();
    } catch (error, stackTrace) {
      debugPrint('ConfirmScreen follow-up save failed ($label): $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  Future<void> _runPostSaveFollowUps({
    required String userId,
    required EventModel event,
    required EventRepository repository,
    Future<EventModel?>? locationResolution,
    bool guided = false,
  }) async {
    UserSettingsModel? settings;
    if (AppEnv.isSupabaseReady) {
      try {
        settings = await SettingsRepository.supabase().fetchSettings(userId);
      } catch (error, stackTrace) {
        debugPrint('ConfirmScreen settings load skipped after save: $error');
        debugPrintStack(stackTrace: stackTrace);
      }
    }
    final departureSafetyMargin = Duration(
      minutes: settings?.departureSafetyMarginMin ??
          DepartureAlarmService.safetyMargin.inMinutes,
    );
    final resolved =
        locationResolution == null ? event : await locationResolution;
    if (resolved == null ||
        (guided && authProvider.userId != _confirmAuthUid)) {
      return;
    }
    // The edit may already have committed; its queued reschedule needs the
    // create reminder's original offset, even if geocoding returned the edit.
    final effectiveEvent = guided
        ? event.copyWith(
            locationLat: resolved.locationLat,
            locationLng: resolved.locationLng,
          )
        : resolved;
    await _saveRelatedRecords(
      userId: userId,
      event: effectiveEvent,
      departureSafetyMargin: departureSafetyMargin,
    );
    await _resyncExternalPreparationForDay(
      userId: userId,
      event: effectiveEvent,
      settings: settings,
      preferCurrent: guided,
    );
    await _updateHomeWidget(repository, effectiveEvent);
    final preparation = EventPreparationService(
      eventRepository: repository,
      departureAlarmService: widget.departureAlarmService,
    ).prepareAfterSave(
      effectiveEvent,
      departureSafetyMargin: departureSafetyMargin,
      resolveCoordinates: !guided || effectiveEvent.hasResolvedLocation,
    );
    if (guided) {
      await preparation;
    } else {
      unawaited(_exportCalendarAfterSave(effectiveEvent));
      unawaited(preparation);
    }
  }

  Future<void> _exportCalendarAfterSave(EventModel event) async {
    final export = widget.exportCalendarAfterSave;
    if (export == null) {
      await CalendarAutoSyncService().syncAfterEventSave(event);
    } else {
      await export(event);
    }
  }

  List<Map<String, dynamic>> _buildPreActionPayloads({
    required String userId,
    required String eventId,
    required DateTime eventStartAt,
  }) {
    return _preActions
        .map((draft) {
          final title = draft.titleController.text.trim();
          if (title.isEmpty) {
            return null;
          }

          final offsetHours =
              int.tryParse(draft.offsetController.text.trim()) ?? 1;
          final notifyAt = eventStartAt.subtract(
            Duration(hours: offsetHours < 0 ? 0 : offsetHours),
          );

          return <String, dynamic>{
            'event_id': eventId,
            'user_id': userId,
            'title': title,
            'notify_at': notifyAt.toIso8601String(),
            'is_done': false,
          };
        })
        .whereType<Map<String, dynamic>>()
        .toList(growable: true);
  }

  Future<void> _resyncExternalPreparationForDay({
    required String userId,
    required EventModel event,
    UserSettingsModel? settings,
    bool preferCurrent = false,
  }) async {
    final eventStartAt = event.startAt;
    final repository = _resolveEventRepository();
    if (eventStartAt == null || repository == null) {
      return;
    }
    try {
      final resolvedSettings =
          settings ?? await SettingsRepository.supabase().fetchSettings(userId);
      final events = await repository.listEvents(userId: userId);
      if (preferCurrent &&
          !events.any((candidate) =>
              candidate.id == event.id &&
              candidate.startAt == eventStartAt &&
              candidate.endAt == event.endAt)) {
        // A later edit will resync from its own current schedule.
        return;
      }
      final updatedEvents = <EventModel>[
        for (final candidate in events)
          if (!preferCurrent && candidate.id == event.id) event else candidate,
      ];
      if (updatedEvents.every((candidate) => candidate.id != event.id)) {
        updatedEvents.add(event);
      }
      await ManualEventSideEffectService(
        notificationService: widget.notificationService,
      ).resyncExternalPreparationForDay(
        dayEvents: updatedEvents,
        userId: userId,
        dayReference: eventStartAt,
        prepTimeMin: resolvedSettings?.prepTimeMin ??
            SmartPreparationAlarmService.defaultPrepTimeMin,
        prepPreAlarmOffset: resolvedSettings?.prepPreAlarmOffset ??
            SmartPreparationAlarmService.defaultPrepPreAlarmOffset,
        departPreAlarmOffset: resolvedSettings?.departPreAlarmOffset ??
            SmartPreparationAlarmService.defaultDepartPreAlarmOffset,
        departureSafetyMargin: Duration(
          minutes: resolvedSettings?.departureSafetyMarginMin ??
              DepartureAlarmService.safetyMargin.inMinutes,
        ),
        travelMode: resolvedSettings?.travelMode ?? 'car',
      );
    } catch (error, stackTrace) {
      debugPrint('ConfirmScreen external prep resync skipped: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  Future<Map<String, dynamic>?> _buildTravelPreActionPayload({
    required String userId,
    required String eventId,
    required DateTime eventStartAt,
  }) async {
    try {
      final destinationLat = _locationLat;
      final destinationLng = _locationLng;
      if (destinationLat == null || destinationLng == null) {
        return null;
      }

      final permissionService =
          widget.permissionService ?? AppPermissionService();
      final origin = await permissionService.getLastKnownLocation();
      if (origin == null) {
        return null;
      }

      final estimate = await widget.travelTimeBufferService.estimateWithMapApis(
        originLat: origin.latitude,
        originLng: origin.longitude,
        destinationLat: destinationLat,
        destinationLng: destinationLng,
        locationText: _emptyToNull(_locationController.text),
      );
      final notifyAt = eventStartAt.subtract(estimate.buffer);
      if (!notifyAt.isAfter(DateTime.now())) {
        return null;
      }

      return <String, dynamic>{
        'event_id': eventId,
        'user_id': userId,
        'title':
            '출발 준비 (${_travelSourceLabel(estimate.source)} 기준 ${estimate.minutes}분)',
        'notify_at': notifyAt.toIso8601String(),
        'is_done': false,
      };
    } catch (error, stackTrace) {
      debugPrint('Travel pre-action calculation failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      return null;
    }
  }

  String _travelSourceLabel(TravelTimeBufferSource source) {
    return switch (source) {
      TravelTimeBufferSource.tmap => 'T맵',
      TravelTimeBufferSource.naverMap => '네이버 지도',
      TravelTimeBufferSource.googleMaps => 'Google 지도',
      TravelTimeBufferSource.coordinates => '좌표 추정',
      TravelTimeBufferSource.locationText => '장소명 추정',
      TravelTimeBufferSource.defaultFallback => '기본값',
    };
  }

  List<Map<String, dynamic>> _buildReminderPayloads({
    required String userId,
    required String eventId,
    required DateTime eventStartAt,
    required Duration? reminderOffset,
  }) {
    final now = DateTime.now();
    final payloads = <Map<String, dynamic>>[];
    if (_isCritical) {
      final criticalNotifyAt = _resolveCriticalNotifyAt(
        eventStartAt: eventStartAt,
        offset: reminderOffset ?? Duration.zero,
      );
      if (criticalNotifyAt != null) {
        payloads.add(
          _reminderPayload(
            userId: userId,
            eventId: eventId,
            type: 'system_alarm',
            notifyAt: criticalNotifyAt,
          ),
        );
      }
    } else {
      final pushNotifyAt =
          reminderOffset == null ? null : eventStartAt.subtract(reminderOffset);
      if (pushNotifyAt == null || !pushNotifyAt.isAfter(now)) {
        return payloads;
      }
      payloads.add(
        _reminderPayload(
          userId: userId,
          eventId: eventId,
          type: 'push',
          notifyAt: pushNotifyAt,
        ),
      );
    }

    return payloads;
  }

  DateTime? _resolveCriticalNotifyAt({
    required DateTime eventStartAt,
    required Duration offset,
  }) {
    final now = DateTime.now();
    if (!eventStartAt.isAfter(now)) {
      return null;
    }
    final desired = eventStartAt.subtract(offset);
    if (desired.isAfter(now)) {
      return desired;
    }
    return now.add(const Duration(seconds: 10));
  }

  Future<void> _updateHomeWidget(
    EventRepository repository,
    EventModel fallbackEvent,
  ) async {
    try {
      final userId = _resolveUserId();
      if (userId == null) {
        return;
      }
      final now = DateTime.now();
      final events = await repository.listEvents(userId: userId);
      final nextEvent = _nextFutureEvent(events, now) ?? fallbackEvent;
      await widget.homeWidgetService.updateSchedulePayload(
        HomeWidgetSchedulePayloadBuilder.fromEvents(
          events: events,
          now: now,
          emptyTitle: fallbackEvent.startAt == null
              ? '예정된 일정이 없어요'
              : fallbackEvent.title,
          nextTravelBufferMinutes: await _resolveTravelBufferMinutesForWidget(
            nextEvent,
          ),
        ),
      );
    } catch (e) {
      debugPrint('ConfirmScreen 위젯 갱신 무시: $e');
    }
  }

  Future<int> _resolveTravelBufferMinutesForWidget(EventModel event) {
    return widget.travelTimeBufferService.estimateMinutesWithGoogleMaps(
      origin: _resolveTravelOrigin() ?? '',
      destination: event.location ?? '',
      latitude: event.locationLat,
      longitude: event.locationLng,
      locationText: event.location,
    );
  }

  EventModel? _nextFutureEvent(List<EventModel> events, DateTime now) {
    final futureEvents = events.where((event) {
      final startAt = event.startAt;
      if (startAt == null) {
        return false;
      }
      return !startAt.isBefore(now);
    }).toList(growable: false)
      ..sort((a, b) => a.startAt!.compareTo(b.startAt!));
    return futureEvents.isEmpty ? null : futureEvents.first;
  }

  String? _resolveTravelOrigin() {
    const keys = <String>[
      'travel_origin',
      'origin_location',
      'origin',
      'departure_location',
    ];
    for (final key in keys) {
      final value = _stringValue(widget.parsedSchedule[key]);
      if (value != null) {
        return value;
      }
    }
    return null;
  }

  Future<void> _addSupplyFromInput() async {
    final supply = _newSupplyController.text.trim();
    if (supply.isEmpty) {
      setState(() {
        _supplyErrorText = '추가할 준비물을 먼저 입력해 주세요.';
      });
      _newSupplyFocusNode.requestFocus();
      return;
    }

    late final bool wasAdded;
    setState(() {
      wasAdded = _addSupply(supply);
      _newSupplyController.clear();
      _supplyErrorText = wasAdded ? null : '이미 추가된 준비물이에요.';
    });
    _showMessage(wasAdded ? '$supply 준비물을 추가했어요.' : '이미 추가된 준비물이에요.');
    if (wasAdded) {
      _scrollToKey(_suppliesKey);
    } else {
      _newSupplyFocusNode.requestFocus();
    }
  }

  bool _addSupply(String supply) {
    if (_supplies.any((draft) => draft.titleController.text.trim() == supply)) {
      return false;
    }
    _supplies.add(_SupplyDraft(supply));
    return true;
  }

  void _removeSupply(_SupplyDraft draft) {
    setState(() {
      _supplies.remove(draft);
      draft.dispose();
    });
  }

  List<_PreActionDraft> _initialPreActions() {
    return _preActionsFromValue(widget.parsedSchedule['pre_actions']);
  }

  List<_PreActionDraft> _preActionsFromValue(Object? rawPreActions) {
    if (rawPreActions is! List) {
      return <_PreActionDraft>[];
    }

    return rawPreActions
        .whereType<Map>()
        .map(
          (item) => _PreActionDraft.auto(
            title: _stringValue(item['title']),
            offsetHours: _intValue(item['offset_hours']) ?? 1,
          ),
        )
        .toList(growable: true);
  }

  Map<String, dynamic> _reminderPayload({
    required String userId,
    required String eventId,
    required String type,
    required DateTime notifyAt,
  }) {
    return <String, dynamic>{
      'event_id': eventId,
      'user_id': userId,
      'type': type,
      'notify_at': notifyAt.toIso8601String(),
      'is_sent': false,
    };
  }

  void _showMessage(String message) {
    AppFeedbackService.showSnackBar(message, context: context);
  }

  void _scrollToKey(GlobalKey key, {FocusNode? focusNode}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final targetContext = key.currentContext;
      if (!mounted || targetContext == null) {
        return;
      }
      Scrollable.ensureVisible(
        targetContext,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        alignment: 0.1,
      );
      focusNode?.requestFocus();
    });
  }

  Widget _buildSaveTargetCard(BuildContext context) {
    final group = _selectedGroupForSharing;
    if (group == null) {
      return const SizedBox.shrink();
    }

    final selectedGroups = _selectedGroupsForSharing;
    final summary = selectedGroups.length <= 1
        ? group.name
        : '${selectedGroups.first.name} 외 ${selectedGroups.length - 1}곳';

    return ScheduleSaveScopeCard(
      groupName: summary,
      selected: _saveTarget,
      onChanged: (target) {
        setState(() {
          _saveTarget = target;
          _saveTargetTouchedByUser = true;
        });
      },
      onPickGroups: _allActiveGroups.length > 1 ? _pickGroupsForSharing : null,
      selectedGroupCount: selectedGroups.isEmpty ? 1 : selectedGroups.length,
      totalGroupCount: _allActiveGroups.length,
    );
  }

  /// 저장 화면 안내(스포트라이트)를 화면에 띄워도 되는 상태인가.
  ///
  /// AI 파싱과 하이드레이션이 끝나야 실제 편집기 내용이 화면에 있다.
  /// 그전에는 화면이 흐려진 상태라 안내가 그 위를 덮으면 안 된다.
  bool get _guideConfirmReadyNow =>
      !_isHydratingParsedSchedule &&
      widget.parsedSchedule['parse_pending'] != true;

  /// 파싱 상태 변화가 안내 호스트에 반영되도록 다음 프레임에 갱신한다.
  ///
  /// build 중에는 `ValueNotifier` 를 바꾸지 않는다. 안내 호스트가 알림을
  /// 받고 `setState` 을 호출하면 build 중 setState 오류가 난다.
  void _scheduleGuideConfirmReadySync() {
    if (guideConfirmReady.value == _guideConfirmReadyNow) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ready = _guideConfirmReadyNow;
      if (guideConfirmReady.value != ready) {
        guideConfirmReady.value = ready;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_editorInitialized) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _cancelGuidePreparation();
        },
        child: Scaffold(
          appBar: AppBar(
            title: const Text('일정 생성'),
            leading: IconButton(
              tooltip: '취소',
              icon: const Icon(Icons.arrow_back),
              onPressed:
                  _guideTransitionCommitting ? null : _cancelGuidePreparation,
            ),
          ),
          body: GuidedAnchor(
            id: 'confirm.guidePending',
            registry: realUiGuideAnchorRegistry,
            child: Center(
              child: _guidePreparationRejected
                  ? const Text('안내 상태가 바뀌었어요. 음성 입력에서 다시 시도해 주세요.')
                  : const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 16),
                        Text('일정 내용을 준비하고 있어요.'),
                      ],
                    ),
            ),
          ),
        ),
      );
    }
    final theme = Theme.of(context);
    final showParsePendingLoader =
        widget.parsedSchedule['parse_pending'] == true &&
            (_showInitialHydrationLoader || _isHydratingParsedSchedule);

    _scheduleGuideConfirmReadySync();
    final scaffold = Scaffold(
      appBar: AppBar(
        title: const Text('일정 생성'),
        leading: IconButton(
          tooltip: '취소',
          icon: const Icon(Icons.arrow_back),
          onPressed: _handleCancelBack,
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: GuidedAnchor(
              id: 'confirm.save.top',
              registry: realUiGuideAnchorRegistry,
              child: FilledButton.icon(
                onPressed: (_isSaving ||
                        showParsePendingLoader ||
                        _parseConsumptionPending)
                    ? null
                    : _save,
                icon: _isSaving
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined, size: 18),
                label: const Text('저장'),
                style: FilledButton.styleFrom(
                  backgroundColor: PlanFlowColors.primary,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(92, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: _ConfirmBottomNavigation(
        onHome: () => context.go(AppRoutes.home),
        onCalendar: () => context.go(AppRoutes.calendar),
        onSettings: () => context.go(AppRoutes.settings),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: NotificationListener<ScrollNotification>(
                onNotification: guideHandleUserScrollNotification,
                child: SingleChildScrollView(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(AppConstants.defaultPadding),
                  child: ResponsiveContent(
                    maxWidth: context.planflowWindowInfo.contentMaxWidth,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: PlanFlowColors.briefing,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            'GPT가 정리한 내용을 확인하고 바로 저장할 수 있어요. 필요한 항목은 지금 수정해도 됩니다.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: Colors.white,
                            ),
                          ),
                        ),
                        if (_isHydratingParsedSchedule ||
                            _hydrateMessage != null) ...[
                          const SizedBox(height: AppConstants.sectionSpacing),
                          Card(
                            color: const Color(0xFFF7F9FF),
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: const BorderSide(
                                color: PlanFlowColors.primaryFaint,
                                width: 0.5,
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Row(
                                children: [
                                  if (_isHydratingParsedSchedule)
                                    const SizedBox.square(
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  else
                                    const Icon(
                                      Icons.info_outline,
                                      color: PlanFlowColors.primaryMid,
                                    ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          _hydrateMessage ??
                                              'AI가 입력 내용을 정리하고 있습니다. 잠시 기다려 주세요.',
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: PlanFlowColors.textSecondary,
                                          ),
                                        ),
                                        if (_parseAuthorized &&
                                            !_isHydratingParsedSchedule &&
                                            _hydrateMessage != null)
                                          TextButton(
                                            key: const ValueKey(
                                                'retry-ai-parse'),
                                            onPressed: _retryAiHydration,
                                            child: const Text('AI로 다시 정리'),
                                          ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: AppConstants.sectionSpacing),
                        if (_parseFailed)
                          Card(
                            color: theme.colorScheme.errorContainer,
                            child: const Padding(
                              padding: EdgeInsets.all(
                                AppConstants.defaultPadding,
                              ),
                              child: Text('자동 파싱에 실패했어요. 내용을 확인하고 직접 입력해 주세요.'),
                            ),
                          ),
                        if (_shouldShowTimePeriodClarification) ...[
                          const SizedBox(height: AppConstants.sectionSpacing),
                          _buildTimePeriodClarificationReopenButton(),
                        ],
                        const SizedBox(height: AppConstants.sectionSpacing),
                        _buildSaveTargetCard(context),
                        if (_selectedGroupForSharing != null)
                          const SizedBox(height: AppConstants.sectionSpacing),
                        GuidedAnchor(
                          id: 'confirm.review',
                          registry: realUiGuideAnchorRegistry,
                          child: CalendarStyleEventEditor(
                            guideFieldAnchorPrefix: 'confirm',
                            titleController: _titleController,
                            locationController: _locationController,
                            memoController: _memoController,
                            startAt: _startAt,
                            endAt: _endAt,
                            category: _category,
                            recurrence: _recurrenceSelection,
                            reminderOffset: _reminderOffset,
                            isCritical: _isCritical,
                            useStrongAlarm: _strongAlarm,
                            isLookingUpLocation: _isLookingUpLocation,
                            isSearchingLocation: _isLookingUpLocation,
                            locationLat: _locationLat,
                            locationLng: _locationLng,
                            locationHelperText:
                                '같은 장소의 과거 준비물을 아래에서 다시 쓸 수 있어요.',
                            initiallyExpandClassification:
                                !_recurrenceSelection.isNone,
                            initiallyExpandDetails: false,
                            initiallyExpandAlarm: true,
                            initiallyExpandCriticalAlarm:
                                _isCritical || guideSaveStageActive.value,
                            onLocationTextChanged: _handleLocationTextChanged,
                            onStartChanged: (value) {
                              setState(() {
                                final previousStart = _startAt;
                                _startEditedByUser = true;
                                _startAt = value;
                                _endAt = shiftEventEndWhenStartChanges(
                                  previousStart: previousStart,
                                  newStart: _startAt,
                                  currentEnd: _endAt,
                                  endEditedByUser: _endEditedByUser,
                                );
                                if (_endAt != null &&
                                    _endAt!.isBefore(_startAt)) {
                                  _endAt = _startAt;
                                }
                              });
                            },
                            onEndChanged: (value) {
                              setState(() {
                                _endEditedByUser = true;
                                _endAt = value;
                              });
                            },
                            onCategoryChanged: (value) {
                              setState(() {
                                _category = value;
                              });
                            },
                            onRecurrenceChanged: (value) {
                              setState(() {
                                _recurrenceSelection = value;
                              });
                            },
                            onReminderChanged: (value) {
                              setState(() {
                                _reminderOffset = value;
                              });
                            },
                            onCriticalChanged: (value) {
                              setState(() {
                                _isCritical = value;
                                if (!value) _strongAlarm = false;
                              });
                            },
                            onStrongAlarmChanged: (value) {
                              setState(() {
                                _strongAlarm = value;
                              });
                            },
                            onLocationPick: _lookupLocation,
                            extraAfterLocation: KeyedSubtree(
                              key: _suppliesKey,
                              child: _SuppliesEditor(
                                supplies: _supplies,
                                newSupplyController: _newSupplyController,
                                newSupplyFocusNode: _newSupplyFocusNode,
                                errorText: _supplyErrorText,
                                onAdd: _addSupplyFromInput,
                                onRemove: _removeSupply,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 24),
                        GuidedAnchor(
                            id: 'confirm.save',
                            registry: realUiGuideAnchorRegistry,
                            child: FilledButton.icon(
                              onPressed: (_isSaving ||
                                      showParsePendingLoader ||
                                      _parseConsumptionPending)
                                  ? null
                                  : _save,
                              icon: _isSaving
                                  ? const SizedBox.square(
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.save),
                              label: Text(_isSaving ? '저장 중' : '일정 저장'),
                            )),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    final editor = PopScope(
      canPop: !GuideScope.isActiveBackSkippableOf(context),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && GuideScope.isActiveBackSkippableOf(context)) {
          _handleCancelBack();
        }
      },
      child: scaffold,
    );
    final showGuideSaveLoader = _confirmSaveInFlight &&
        _confirmGuideOwner != null &&
        ModalRoute.isCurrentOf(context) != false;
    return Stack(
      children: [
        editor,
        if (showParsePendingLoader || showGuideSaveLoader)
          Positioned.fill(
            child: ScheduleProgressOverlay(
              dark: showGuideSaveLoader,
              message: showGuideSaveLoader
                  ? '일정을 저장하고 있어요.'
                  : 'AI가 입력 내용을 정리하고 있습니다. 잠시 기다려 주세요.',
            ),
          ),
      ],
    );
  }

  String? _stringValue(Object? value) {
    final text = value?.toString().trim();
    if (text == null || text.isEmpty) {
      return null;
    }
    return text;
  }

  String? _emptyToNull(String value) {
    final text = value.trim();
    return text.isEmpty ? null : text;
  }

  List<String> _stringListValue(Object? value) {
    if (value is List) {
      return value
          .map((item) => item.toString().trim())
          .where((item) => item.isNotEmpty)
          .toList(growable: true);
    }
    return const <String>[];
  }

  DateTime? _dateTimeValue(Object? value) {
    if (value is DateTime) {
      return value.isUtc ? planflowLocal(value) : value;
    }
    final text = _stringValue(value);
    if (text == null) {
      return null;
    }
    final parsed = DateTime.tryParse(text);
    if (parsed == null) {
      return null;
    }
    return parsed.isUtc ? planflowLocal(parsed) : parsed;
  }

  DateTime _safeStartAt(Object? value, {String? rawText}) {
    final now = _localNow();
    final parsed = _dateTimeValue(value);
    if (parsed != null &&
        !parsed.isBefore(now.subtract(const Duration(days: 1)))) {
      return parsed;
    }
    if (rawText != null && koreanMonthDayPattern.hasMatch(rawText)) {
      final inferred = GptService(now: () => now).inferStartAtFromRawText(rawText);
      if (inferred != null) {
        return parsed != null && planflowIsSameLocalDay(parsed, inferred)
            ? parsed
            : inferred;
      }
    }
    return DateTime(now.year, now.month, now.day, 9);
  }

  DateTime? _safeEndAt(Object? value, DateTime startAt, {String? rawText}) {
    final now = _localNow();
    final parsed = _dateTimeValue(value);
    if (parsed == null || parsed.isBefore(startAt)) {
      return null;
    }
    final source = rawText?.trim() ?? '';
    // Missing raw_text is not evidence of an explicit cross-day request.
    // Fail closed so an AI-provided next-day end_at cannot turn a single
    // explicit date into a two-day event. User-edited end dates are applied
    // through the picker path and are not routed through this hydration guard.
    if (!DateUtils.isSameDay(startAt, parsed) &&
        !const VoiceScheduleStructureService().hasExplicitCrossDayIntent(
          source,
          now: now,
        )) {
      return null;
    }
    return parsed;
  }

  int? _intValue(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return int.tryParse(value.toString());
  }

  double? _doubleValue(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is double) {
      return value;
    }
    if (value is num) {
      return value.toDouble();
    }
    return double.tryParse(value.toString());
  }
}

class _AmbiguousMeridiemClock {
  const _AmbiguousMeridiemClock({required this.hour, required this.minute});

  factory _AmbiguousMeridiemClock.fromDateTime(DateTime value) {
    final hour = value.hour == 0
        ? 12
        : value.hour > 12
            ? value.hour - 12
            : value.hour;
    return _AmbiguousMeridiemClock(hour: hour, minute: value.minute);
  }

  final int hour;
  final int minute;
}

/// 알람 권한이 부족할 때 저장 직후 표시하는 안내 다이얼로그.
///
/// 정확한 알람 권한 누락 / 배터리 최적화 예외 미적용 여부에 따라
/// 해당 설정 화면으로 이동하는 버튼을 표시한다.
/// [저장을 막지 않으며] dismiss 후 홈으로 이동한다.
class _AlarmPermissionGuardDialog extends StatelessWidget {
  const _AlarmPermissionGuardDialog({
    required this.missingExactAlarm,
    required this.missingBatteryOptimization,
  });

  final bool missingExactAlarm;
  final bool missingBatteryOptimization;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final missingBoth = missingExactAlarm && missingBatteryOptimization;

    return AlertDialog(
      icon: const Icon(
        Icons.alarm_off_outlined,
        color: PlanFlowColors.primaryMid,
        size: 32,
      ),
      title: const Text('알람이 제때 울리지 않을 수 있어요'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            missingBoth
                ? '정확한 알람 권한과 절전(배터리 최적화) 예외가 꺼져 있습니다. '
                    '두 가지 모두 켜야 알람이 정확한 시각에 울립니다.'
                : missingExactAlarm
                    ? '정확한 알람 권한이 꺼져 있습니다. '
                        'Android 알람 설정에서 PlanFlow를 허용해야 알람이 정확한 시각에 울립니다.'
                    : '절전(배터리 최적화) 예외가 꺼져 있습니다. '
                        '삼성·샤오미 등 일부 기기에서 백그라운드 알람을 막을 수 있어요.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: PlanFlowColors.textSecondary,
            ),
          ),
          if (missingExactAlarm) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).pop(
                _ConfirmAlarmPermissionAction.exactAlarmSettings,
              ),
              icon: const Icon(Icons.alarm_outlined, size: 18),
              label: const Text('정확한 알람 설정으로 이동'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(40),
                foregroundColor: PlanFlowColors.primaryMid,
                side: const BorderSide(color: PlanFlowColors.primaryFaint),
              ),
            ),
          ],
          if (missingBatteryOptimization) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).pop(
                _ConfirmAlarmPermissionAction.batteryOptimizationSettings,
              ),
              icon: const Icon(Icons.battery_saver_outlined, size: 18),
              label: const Text('절전 예외 설정으로 이동'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(40),
                foregroundColor: PlanFlowColors.primaryMid,
                side: const BorderSide(color: PlanFlowColors.primaryFaint),
              ),
            ),
          ],
        ],
      ),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
      actions: [
        PlanFlowActionButtons(
          buttons: [
            PlanFlowActionButton(
              label: '나중에',
              onPressed: () => Navigator.of(context).pop(
                _ConfirmAlarmPermissionAction.none,
              ),
              type: ActionButtonType.secondary,
            ),
          ],
        ),
      ],
    );
  }
}

/// 말한 시각이 오전/오후 모두 가능할 때(예: "8시") 저장 전에 확정을
/// 놓치지 않도록 모달로 띄워 확인받는다. 인라인 카드는 눈에 잘 안 띈다는
/// 피드백으로 모달로 전환됨.
class _TimePeriodClarificationDialog extends StatelessWidget {
  const _TimePeriodClarificationDialog({
    required this.morningLabel,
    required this.afternoonLabel,
    required this.isMorningSelected,
    required this.isAfternoonSelected,
    required this.onSelect,
  });

  final String morningLabel;
  final String afternoonLabel;
  final bool isMorningSelected;
  final bool isAfternoonSelected;
  final ValueChanged<bool> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      icon: const Icon(
        Icons.schedule_outlined,
        color: PlanFlowColors.primaryMid,
        size: 32,
      ),
      title: const Text('오전/오후를 확인해 주세요'),
      content: Text(
        '말한 시간이 오전과 오후 모두 가능한 시간대예요. 저장 전에 확정해 주세요.',
        style: theme.textTheme.bodyMedium?.copyWith(
          color: PlanFlowColors.textSecondary,
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
      actions: [
        PlanFlowActionButtons(
          buttons: [
            PlanFlowActionButton(
              label: morningLabel,
              onPressed: () => onSelect(false),
              type: isMorningSelected
                  ? ActionButtonType.primary
                  : ActionButtonType.secondary,
              borderWidth: isMorningSelected ? 2.5 : 1.0,
              fontSize: isMorningSelected ? 16 : 13,
            ),
            PlanFlowActionButton(
              label: afternoonLabel,
              onPressed: () => onSelect(true),
              type: isAfternoonSelected
                  ? ActionButtonType.primary
                  : ActionButtonType.secondary,
              borderWidth: isAfternoonSelected ? 2.5 : 1.0,
              fontSize: isAfternoonSelected ? 16 : 13,
            ),
          ],
        ),
      ],
    );
  }
}
