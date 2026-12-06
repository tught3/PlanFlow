import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/constants.dart';
import '../../core/env.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../data/models/voice_correction_rule.dart';
import '../../data/repositories/settings_repository.dart';
import '../../services/feature_tour_service.dart';
import '../../data/repositories/voice_correction_rule_repository.dart';
import '../../core/analytics_service.dart';
import '../../services/gpt_service.dart';
import '../../services/stt_service.dart';
import '../../services/voice_correction_learning_service.dart';
import '../../services/voice_command_router.dart';
import '../../services/voice_command_analysis_service.dart';
import '../../services/voice_conversation_ad_gate.dart';
import '../../services/voice_conversation_entitlement.dart';
import 'voice_conversation_screen.dart';
import '../../services/voice_text_cleanup_service.dart';
import '../../widgets/planflow_action_buttons.dart';
import '../../l10n/app_l10n.dart';
import '../../onboarding/real_ui_guide/guide_bubble_visibility.dart';
import '../../onboarding/real_ui_guide/guide_contract.dart';
import '../../onboarding/real_ui_guide/guide_scope.dart';
import 'confirm_screen.dart';
import '../../onboarding/real_ui_guide/guide_providers.dart';
import '../../providers/auth_provider.dart';
import '../../widgets/guided_anchor.dart';

class VoiceInputScreen extends StatefulWidget {
  const VoiceInputScreen({
    super.key,
    this.sttService = const SttService(),
    this.gptService,
    this.voiceAnalysisService,
    this.autoStartOverride,
    this.settingsRepository,
    this.userIdOverride,
  });

  final SttService sttService;
  final GptService? gptService;
  final VoiceCommandAnalysisService? voiceAnalysisService;
  final bool? autoStartOverride;

  /// query intent(일정 조회) → AI일정대화 진입 게이트에 쓰일 userId를
  /// 강제 지정한다. null이면 실제 로그인 세션(Supabase auth)에서 읽는다.
  /// 테스트 전용 백도어이며 프로덕션 경로에서는 지정하지 않는다.
  final String? userIdOverride;
  final SettingsRepository? settingsRepository;

  @override
  State<VoiceInputScreen> createState() => _VoiceInputScreenState();
}

class _VoiceInputScreenState extends State<VoiceInputScreen>
    with WidgetsBindingObserver {
  static const String _voiceConversationClosedMessage =
      'AI 일정 대화를 종료했어요. 새로 말하려면 음성 입력을 다시 시작해 주세요.';
  static const _explicitAutoStartDelay = Duration(milliseconds: 600);
  static const _maxScreenCleanupWait = Duration(milliseconds: 1500);

  // SttService shares its recognizer across route instances. Navigation can
  // mount a replacement before it deactivates the outgoing route.
  static _VoiceInputScreenState? _listenOwner;
  static final _screenCleanups = <Future<void>>{};

  final TextEditingController _rawTextController = TextEditingController();
  final FocusNode _rawTextFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  Timer? _draftPreparationDebounce;
  late final VoiceCommandAnalysisService _voiceAnalysisService;
  late final VoiceCommandRouter _voiceCommandRouter;

  bool _isListening = false;
  String? _recognizedText;
  String? _statusMessage;
  String? _analysisStatusMessage;
  int _sttRestartCount = 0;
  bool _didResolveAutoStart = false;
  bool _isApplyingTranscriptProgrammatically = false;
  bool _didEditTranscriptManually = false;
  bool _manualEditInterruptedListening = false;
  bool _isSubmittingVoiceCommand = false;
  bool _hasSubmittedVoiceCommand = false;
  bool _isDisposing = false;
  bool _isExitingVoiceInput = false;
  /// 완료를 누른 뒤 다음 화면이 올라올 때까지 이전 화면을 가리는 상태.
  bool _isRoutingToNextScreen = false;
  bool _keepGuideVoiceViewDuringSubmit = false;
  bool _isVoiceRouteOpen = false;
  bool _didCancelForRouteExit = false;
  Future<void>? _screenCancellation;
  Future<void>? _screenStop;
  _VoiceListenRequest? _screenListen;
  Completer<void>? _voiceStartResumeWaiter;
  bool _isFinishingVoiceFlow = false;
  int _submitGeneration = 0;
  int _partialTranscriptToken = 0;
  int _listenSessionGeneration = 0;
  int _draftPreparationToken = 0;
  Map<String, dynamic>? _preparedDraft;
  String? _preparedDraftSourceText;
  String? _lastSubmittedSignature;
  String _listenPrefixText = '';
  // 이번 인식 세션에서 "아니"가 이미 앞선 초안에 적용됐는지 기억한다.
  // 부분 인식 콜백은 매번 같은 prefix에서 다시 계산하므로, 표시만으로는
  // 다음 발화에서 취소가 사라진다.
  String? _undoCorrectedPrefix;
  int _undoCorrectedGeneration = -1;
  String? _lastProgrammaticTranscript;
  String? _manualEditOriginalTranscript;
  final VoiceCorrectionLearningService _voiceCorrectionLearningService =
      const VoiceCorrectionLearningService();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_showFirstVoiceInputTip());
    });
    WidgetsBinding.instance.addObserver(this);
    _voiceAnalysisService =
        widget.voiceAnalysisService ?? VoiceCommandAnalysisService();
    _voiceCommandRouter = const VoiceCommandRouter();
    _rawTextController.addListener(_handleRawTextChanged);
    // 화면 진입 즉시 STT 엔진을 백그라운드로 미리 깨워, 첫 음성 입력 지연을 줄인다.
    unawaited(widget.sttService.warmUp());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeAutoStartVoiceInput();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextCoordinator = GuideScope.maybeOf(context);
    if (identical(nextCoordinator, _guideCoordinator)) return;
    _guideCoordinator?.state.removeListener(_handleGuideStateChanged);
    _guideCoordinator = nextCoordinator;
    _guideCoordinator?.state.addListener(_handleGuideStateChanged);
  }

  void _handleGuideStateChanged() {
    if (!mounted) return;
    setState(() {});
  }

  /// True while the real-UI guide is on the speaking step. The transcript
  /// field and the microphone button are the two controls the tutorial
  /// points at, so both are highlighted.
  bool get _guideHighlightsVoiceControls {
    final snapshot = _guideCoordinator?.state.value;
    if (snapshot == null) return false;
    return snapshot.run == GuideRun.active &&
        snapshot.step == GuideStep.createSpeech;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _releaseVoiceStartResumeWaiter();
    }
    // 전화·화면잠금·앱전환 시 STT 즉시 취소
    if (state == AppLifecycleState.paused &&
        _isListening &&
        identical(_listenOwner, this)) {
      unawaited(_trackScreenCancellation());
    }
  }

  void _releaseVoiceStartResumeWaiter() {
    final waiter = _voiceStartResumeWaiter;
    _voiceStartResumeWaiter = null;
    waiter?.complete();
  }

  Future<void> _showFirstVoiceInputTip() async {
    const store = SharedPreferencesFeatureTourStore();
    if (!await store.shouldShowTip('voice') || !mounted) return;
    await store.markTipShown('voice');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('말한 뒤에는 내용을 확인하고 저장할 수 있어요.'),
        duration: Duration(seconds: 4),
      ),
    );
  }

  @override
  void deactivate() {
    // 페이지를 벗어나는 즉시(pop 직전) STT 무조건 종료 — dispose보다 빠른 시점
    if (_isListening && identical(_listenOwner, this)) {
      _cancelForRouteExit();
    }
    super.deactivate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _guideCoordinator?.state.removeListener(_handleGuideStateChanged);
    _isDisposing = true;
    _releaseVoiceStartResumeWaiter();
    _partialTranscriptToken++;
    _listenSessionGeneration++;
    _draftPreparationDebounce?.cancel();
    _resetVoiceSessionState();
    if (!_isExitingVoiceInput &&
        !_didCancelForRouteExit &&
        (_listenOwner == null || identical(_listenOwner, this))) {
      _cancelForRouteExit();
    }
    if (identical(_listenOwner, this)) {
      _listenOwner = null;
    }
    _rawTextController.removeListener(_handleRawTextChanged);
    _rawTextController.dispose();
    _rawTextFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _cancelForRouteExit() {
    _didCancelForRouteExit = true;
    // A covered route can stay mounted while its query approval is pending.
    // Its eventual result must no longer cancel STT or open another page.
    _submitGeneration++;
    _isSubmittingVoiceCommand = false;
    _hasSubmittedVoiceCommand = false;
    _isRoutingToNextScreen = false;
    _lastSubmittedSignature = null;
    _releaseVoiceStartResumeWaiter();
    _listenSessionGeneration++;
    _partialTranscriptToken++;
    _isListening = false;
    _isFinishingVoiceFlow = false;
    if (identical(_listenOwner, this)) {
      _listenOwner = null;
    }
    final listen = _screenListen;
    final startedBeforeCancel = listen?.started.isCompleted ?? false;
    final cancellation = _trackScreenCancellation();
    if (listen == null) return;

    // A cancellation can finish before the old request installs its native
    // listener. Keep the handoff closed until the listen itself has returned.
    final service = widget.sttService;
    _trackScreenCleanup(() async {
      try {
        await cancellation;
      } finally {
        try {
          if (!startedBeforeCancel && !listen.settled.isCompleted) {
            await Future.any<void>([listen.started.future, listen.settled.future]);
            if (!listen.settled.isCompleted) {
              await service.cancelActiveListen();
            }
          }
        } finally {
          await listen.settled.future;
        }
      }
    }, phase: 'listen_handoff');
  }

  Future<void> _trackScreenCancellation() =>
      _screenCancellation ??= _trackScreenCleanup(
        widget.sttService.cancelActiveListen,
        phase: 'cancel',
        onSettled: () => _screenCancellation = null,
      );

  Future<void> _trackScreenStop() => _screenStop ??= _trackScreenCleanup(
        widget.sttService.stopActiveListen,
        phase: 'stop',
        onSettled: () => _screenStop = null,
      );

  Future<void> _trackScreenCleanup(
    Future<void> Function() perform, {
    required String phase,
    VoidCallback? onSettled,
  }) {
    final cleanup = Future<void>.sync(perform);
    // Both native stop and cancel can clear the shared recognizer after their
    // await. Keep each operation tracked until its actual completion.
    _screenCleanups.add(cleanup);
    void clearCleanup() {
      _screenCleanups.remove(cleanup);
      onSettled?.call();
    }

    unawaited(cleanup.then<void>(
      (_) => clearCleanup(),
      onError: (Object _, StackTrace __) {
        clearCleanup();
        debugPrint('VoiceInput lifecycle=${phase}_failed');
      },
    ));
    return cleanup;
  }

  void _beginAutoStartHandoff() {
    final previous = _listenOwner;
    if (previous != null &&
        !identical(previous, this) &&
        !previous._isExitingVoiceInput) {
      previous.setState(previous._cancelForRouteExit);
    }
  }

  void _showVoiceHandoffRetry() => setState(() {
        _statusMessage = appL10n(context).voiceCancelled;
      });

  void _handleRawTextChanged() {
    if (!_isApplyingTranscriptProgrammatically &&
        _rawTextController.text.trim().isNotEmpty) {
      // A keyboard correction is authoritative.  An older STT submission may
      // still be awaiting cleanup, so invalidate only that earlier request.
      _submitGeneration++;
      _manualEditOriginalTranscript ??= _lastProgrammaticTranscript;
      _didEditTranscriptManually = true;
      _hasSubmittedVoiceCommand = false;
      _isSubmittingVoiceCommand = false;
      _lastSubmittedSignature = null;
      _clearPreparedDraft();
      // Typed correction AFTER actual recognition is allowed per handoff.
      // It is informational only; do not treat as initial typed text evidence.
      unawaited(_dispatchGuideCorrectionObserved());
    }
    if (mounted) {
      setState(() {});
    }
  }

  Map<String, Object?>? _guideCaptureEvidence;

  /// Coordinator of the active real-UI guide, when this screen runs inside
  /// the tutorial. Used to highlight the transcript field and mic button.
  GuideCoordinator? _guideCoordinator;

  // ---- Real UI guide integration ----
  // These hooks are only meaningful while the coordinator is bound to a real
  // session (uid + sessionId present, run == active). When the coordinator
  // is absent (normal app usage), these are no-ops and never fabricate
  // voice-success evidence from a tap or initial typed text.

  /// Immutable identity of the guide scope at submission start.
  ///
  /// Read synchronously before any await on the submit path: correction-rule
  /// lookup, intent classification, text cleanup, `_finishVoiceFlow`, and the
  /// native STT teardown all suspend, and the guide can advance, pause, or be
  /// replaced underneath us while they do. Capturing at route-push time would
  /// silently adopt whatever phase the guide drifted into meanwhile.
  ///
  /// Returns null when the submission did not begin inside an active create or
  /// correct phase, which keeps ordinary (non-guide) requests untouched.
  ({GuideCoordinator coordinator, GuideSnapshot snapshot})?
      _captureGuideSubmissionOrigin() {
    final coordinator = GuideScope.maybeOf(context);
    if (coordinator == null) return null;
    final snapshot = coordinator.state.value;
    if (snapshot.run != GuideRun.active ||
        (snapshot.step != GuideStep.createSpeech &&
            snapshot.step != GuideStep.correctAndSave)) {
      return null;
    }
    return (coordinator: coordinator, snapshot: snapshot);
  }

  Future<void> _dispatchGuideCaptureStarted() async {
    final coordinator = GuideScope.maybeOf(context);
    if (coordinator == null) return;
    final state = coordinator.state.value;
    if (state.uid.isEmpty ||
        state.sessionId == null ||
        state.run != GuideRun.active ||
        state.step != GuideStep.createSpeech) {
      return;
    }
    unawaited(coordinator.dispatch(CaptureStarted(
      uid: state.uid,
      sessionId: state.sessionId!,
      expectedRevision: state.revision,
    )));
  }

  bool _matchesGuideSubmission(
    Object? draft,
    int submitGeneration,
    ({GuideCoordinator coordinator, GuideSnapshot snapshot}) origin,
  ) {
    final coordinator = origin.coordinator;
    final originSnapshot = origin.snapshot;
    // Validate the immutable submission origin before the non-create-phase
    // early return below. Every await between submission start and here
    // (correction rules, intent detection, cleanup, native teardown) is a window
    // in which the guide can be replaced, paused, finished, or advanced, so a
    // stale origin must fail closed rather than fall through as a normal
    // create-phase early return. A terminal run is rejected by the same
    // non-active check, because the origin is only ever captured while active.
    if (!mounted ||
        _isDisposing ||
        _isExitingVoiceInput ||
        originSnapshot.run != GuideRun.active ||
        (originSnapshot.step != GuideStep.createSpeech &&
            originSnapshot.step != GuideStep.correctAndSave) ||
        !identical(GuideScope.maybeOf(context), coordinator) ||
        coordinator.state.value.uid != originSnapshot.uid ||
        coordinator.state.value.sessionId != originSnapshot.sessionId ||
        coordinator.state.value.revision != originSnapshot.revision ||
        coordinator.state.value.run != originSnapshot.run ||
        coordinator.state.value.step != originSnapshot.step) {
      return false;
    }
    final state = coordinator.state.value;
    final evidence = _guideCaptureEvidence;
    if (state.run != GuideRun.active ||
        evidence == null ||
        evidence['uid'] != state.uid ||
        evidence['sessionId'] != state.sessionId ||
        evidence['revision'] != state.revision ||
        draft is! Map<String, dynamic> ||
        (draft['raw_text'] as String? ?? '').trim().isEmpty ||
        draft['parse_failed'] == true ||
        !mounted ||
        _isDisposing ||
        _isExitingVoiceInput ||
        submitGeneration != _submitGeneration) {
      return false;
    }
    return true;
  }

  Future<bool> _dispatchGuideParseConfirmed(
    Object? draft,
    int submitGeneration, {
    ({GuideCoordinator coordinator, GuideSnapshot snapshot})? origin,
    bool Function()? isCurrentRoute,
    bool Function()? beginGuideTransition,
  }) async {
    if (origin == null) return true;
    if (isCurrentRoute?.call() == false ||
        !_matchesGuideSubmission(draft, submitGeneration, origin)) {
      return false;
    }
    final coordinator = origin.coordinator;
    final state = coordinator.state.value;
    final evidence = _guideCaptureEvidence!;
    if (state.step == GuideStep.correctAndSave) return true;
    // Once a guide revision can commit, keep Confirm open until that result
    // can be checked against the captured submission.
    if (beginGuideTransition?.call() == false) return false;
    final accepted = await coordinator.dispatch(ParseConfirmed(
      uid: state.uid,
      sessionId: state.sessionId!,
      expectedRevision: state.revision,
      operationId: '${evidence['captureId']}:$submitGeneration',
    ));
    final current = mounted &&
        !_isDisposing &&
        !_isExitingVoiceInput &&
        submitGeneration == _submitGeneration &&
        isCurrentRoute?.call() != false &&
        identical(_guideCaptureEvidence, evidence) &&
        identical(GuideScope.maybeOf(context), coordinator) &&
        identical(coordinator.state.value, accepted) &&
        accepted.uid == state.uid &&
        accepted.sessionId == state.sessionId &&
        accepted.run == GuideRun.active &&
        accepted.step == GuideStep.correctAndSave;
    if (current) evidence['revision'] = accepted.revision;
    return current;
  }

  void _recordGuideVoiceEvidence(GuideSnapshot? captured, int generation) {
    if (captured == null ||
        !_isCurrentListenSession(generation) ||
        captured.run != GuideRun.active ||
        captured.sessionId == null) {
      return;
    }
    final current = GuideScope.maybeOf(context)?.state.value;
    if (current?.uid != captured.uid ||
        current?.sessionId != captured.sessionId ||
        current?.revision != captured.revision ||
        current?.run != GuideRun.active) {
      return;
    }
    _guideCaptureEvidence = <String, Object?>{
      'uid': captured.uid,
      'sessionId': captured.sessionId,
      'revision': captured.revision,
      'captureId': 'voiceInput:${identityHashCode(this)}:$generation',
      'capturedAtUtc': DateTime.now().toUtc().toIso8601String(),
      'source': 'stt_service_capture',
    };
  }

  void _dispatchGuideSpeechObserved(bool present, int generation, int token) {
    if (!mounted ||
        !_isCurrentListenSession(generation) ||
        token != _partialTranscriptToken ||
        _isFinishingVoiceFlow) {
      return;
    }
    final coordinator = GuideScope.maybeOf(context);
    final state = coordinator?.state.value;
    if (coordinator == null ||
        state == null ||
        state.uid.isEmpty ||
        state.sessionId == null ||
        state.run != GuideRun.active ||
        state.step != GuideStep.createSpeech) {
      return;
    }
    unawaited(coordinator.dispatch(SpeechObserved(
      uid: state.uid,
      sessionId: state.sessionId!,
      expectedRevision: state.revision,
      present: present,
    )));
  }

  Future<void> _dispatchGuideCorrectionObserved() async {
    final coordinator = GuideScope.maybeOf(context);
    if (coordinator == null) return;
    final state = coordinator.state.value;
    if (state.uid.isEmpty ||
        state.sessionId == null ||
        state.run != GuideRun.active) {
      return;
    }
    if (!_didEditTranscriptManually) return;
    unawaited(coordinator.dispatch(CorrectionObserved(
      uid: state.uid,
      sessionId: state.sessionId!,
      expectedRevision: state.revision,
    )));
  }

  Future<void> _maybeAutoStartVoiceInput() async {
    if (!mounted || _didResolveAutoStart) {
      return;
    }
    _didResolveAutoStart = true;

    final explicitAutoStart = widget.autoStartOverride == true;
    final shouldAutoStart = widget.autoStartOverride ??
        await _resolveAutoStartSetting(defaultValue: false);
    if (!mounted || !shouldAutoStart || _rawTextController.text.isNotEmpty) {
      return;
    }

    final startGeneration = _submitGeneration;
    bool canStart() {
      if (!mounted ||
          _isDisposing ||
          _isExitingVoiceInput ||
          startGeneration != _submitGeneration ||
          _rawTextController.text.isNotEmpty ||
          _rawTextFocusNode.hasFocus ||
          _isListening) {
        return false;
      }
      return !explicitAutoStart || ModalRoute.of(context)?.isCurrent != false;
    }

    if (explicitAutoStart) {
      if (!canStart()) return;
      _beginAutoStartHandoff();
      final deadline = Timer(_maxScreenCleanupWait, () {
        if (_screenCleanups.isNotEmpty && canStart()) {
          debugPrint('VoiceInput lifecycle=stt_cleanup_timeout');
          setState(() => _statusMessage = appL10n(context).voiceTourPreparing);
        }
      });
      try {
        await Future<void>.delayed(_explicitAutoStartDelay);
        await _waitForVoiceHandoff(canStart);
      } finally {
        deadline.cancel();
      }
    }
    if (!canStart()) return;

    await _startVoiceFlow(
      autoRetryOnEarlyFailure: explicitAutoStart,
    );
  }

  Future<void> _waitForVoiceHandoff(bool Function() canStart) async {
    while (canStart()) {
      if (_screenCleanups.isNotEmpty) {
        await Future.wait(_screenCleanups.toList()).then<void>(
          (_) {},
          onError: (Object _, StackTrace __) {},
        );
        continue;
      }
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle == null || lifecycle == AppLifecycleState.resumed) return;
      await (_voiceStartResumeWaiter ??= Completer<void>()).future;
    }
  }

  Future<void> _startManualVoiceFlow({bool continueExisting = false}) async {
    if (_screenCleanups.isNotEmpty) {
      final generation = ++_submitGeneration;
      final route = ModalRoute.of(context);
      final transcript = _rawTextController.text;
      _rawTextFocusNode.unfocus();
      setState(() => _statusMessage = appL10n(context).voiceTourPreparing);

      bool canStart() =>
          mounted &&
          !_isDisposing &&
          !_isExitingVoiceInput &&
          generation == _submitGeneration &&
          route?.isCurrent != false &&
          transcript == _rawTextController.text &&
          !_rawTextFocusNode.hasFocus &&
          !_isListening;

      // Allow the accepted mic action's unfocus to settle before checking it.
      await Future<void>.value();
      await _waitForVoiceHandoff(canStart);
      if (!canStart()) return;
    }
    await _startVoiceFlow(continueExisting: continueExisting);
  }

  Future<bool> _resolveAutoStartSetting({required bool defaultValue}) async {
    if (!AppEnv.isSupabaseReady) {
      return defaultValue;
    }
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null || userId.trim().isEmpty) {
      return defaultValue;
    }

    try {
      final repository =
          widget.settingsRepository ?? SettingsRepository.supabase();
      final settings = await repository.fetchSettings(userId);
      return settings?.voiceAutoStart ?? defaultValue;
    } catch (error, stackTrace) {
      debugPrint('Voice auto-start setting lookup failed: $error');
      debugPrintStack(stackTrace: stackTrace);
      return defaultValue;
    }
  }

  Future<void> _startVoiceFlow({
    bool continueExisting = false,
    bool autoRetryOnEarlyFailure = false,
  }) async {
    if (_screenCleanups.isNotEmpty) {
      _showVoiceHandoffRetry();
      return;
    }
    if (_isListening) {
      // 이전 세션이 자동완료(말 멈춤)·화면 이동 등으로 _isListening을 정리하지
      // 못한 채 남아 있으면, 여기서 막혀 재입력이 안 먹는다(일정확인→뒤로→재입력).
      // 막지 말고 남아있는 STT 세션을 강제로 취소·리셋한 뒤 새로 시작한다.
      _listenSessionGeneration++;
      _isFinishingVoiceFlow = true;
      await _trackScreenCancellation();
      if (!mounted || _isDisposing) {
        return;
      }
      setState(() => _isListening = false);
    }

    if (_screenCleanups.isNotEmpty) {
      _showVoiceHandoffRetry();
      return;
    }

    _listenOwner = this;
    _didCancelForRouteExit = false;
    final listenGeneration = ++_listenSessionGeneration;
    _submitGeneration++;
    _guideCaptureEvidence = null;
    final captureGuide = GuideScope.maybeOf(context)?.state.value;
    unawaited(AnalyticsService.logVoiceInputStarted());
    _clearPreparedDraft();
    if (!continueExisting) {
      _voiceAnalysisService.resetSession();
      _listenPrefixText = '';
    } else if (!_hasSubmittedVoiceCommand) {
      _listenPrefixText = _rawTextController.text.trim();
    } else {
      _listenPrefixText = '';
    }
    _undoCorrectedPrefix = null;
    _undoCorrectedGeneration = -1;

    setState(() {
      _isListening = true;
      _isFinishingVoiceFlow = false;
      _manualEditInterruptedListening = false;
      _didEditTranscriptManually = false;
      _recognizedText = null;
      _sttRestartCount = 0;
      _statusMessage = null;
      _analysisStatusMessage = null;
    });

    final listen = _VoiceListenRequest();
    _screenListen = listen;
    try {
      final result = await Future<SttListenResult>.sync(() =>
          widget.sttService.listen(
        onPartialResult: (text) {
          listen.markStarted();
          if (_isCurrentListenSession(listenGeneration) &&
              !_isFinishingVoiceFlow &&
              !_didEditTranscriptManually) {
            final token = ++_partialTranscriptToken;
            unawaited(_applyNormalizedPartialTranscript(
              text,
              token,
              listenGeneration,
              captureGuide,
            ));
          }
        },
        onRestart: (count) {
          if (!mounted || !_isCurrentListenSession(listenGeneration)) {
            return;
          }
          setState(() {
            _sttRestartCount = count;
            _statusMessage = appL10n(context).voiceAutoRestarted;
          });
        },
        onStatus: (status) {
          if (status.status == SttNativeStatus.ready ||
              status.status == SttNativeStatus.speechStart) {
            listen.markStarted();
          }
          if (_isCurrentListenSession(listenGeneration) &&
              status.status == SttNativeStatus.ready) {
            unawaited(_dispatchGuideCaptureStarted());
          }
        },
        mode: SttListenMode.dictation,
      )).whenComplete(() {
        listen.settled.complete();
        if (identical(_screenListen, listen)) _screenListen = null;
      });
      if (!mounted || _isDisposing) {
        return;
      }
      if (!_isCurrentListenSession(listenGeneration)) {
        return;
      }

      if (result.failure == null &&
          result.hasText &&
          (result.text ?? '').trim().isNotEmpty &&
          captureGuide != null &&
          captureGuide.run == GuideRun.active &&
          captureGuide.sessionId != null) {
        _recordGuideVoiceEvidence(captureGuide, listenGeneration);
      }
      if (_manualEditInterruptedListening) {
        _focusManualInput();
        return;
      }

      if (result.failure == null &&
          result.hasText &&
          !_didEditTranscriptManually) {
        final rawFinal = result.text ?? '';
        final finalBase =
            _correctedPrefixForSession(listenGeneration, rawFinal);
        final finalSource = SttService.startsWithSpokenUndo(rawFinal)
            ? SttService.stripLeadingSpokenUndo(rawFinal)
            : rawFinal;
        _setTranscriptText(_mergeVoiceTranscript(finalBase, finalSource));
      }

      if (result.isSuccess) {
        unawaited(AnalyticsService.logVoiceInputCompleted(
          textLength: (result.text ?? '').trim().length,
        ));
        // 자동완료(말 멈춤)로 listen이 끝난 경우에도 리스닝 상태를 정리한다.
        // 정리하지 않으면 일정확인→뒤로→재입력 시 _isListening이 true로 남아,
        // 재시작 진입부에서 불필요한 STT 취소(cancelActiveListen)가 일어나
        // 2초가량 음성이 안 먹는 텀이 생긴다.
        if (mounted && _isListening) {
          setState(() => _isListening = false);
        }
        // 완료 버튼(_handleVoiceDonePressed)이 먼저 정지를 요청했으면
        // capturedText 경로에서 제출하므로 여기서는 건너뛴다.
        if (!_isFinishingVoiceFlow) {
          await _continueWithRawText();
        }
        return;
      }

      if (autoRetryOnEarlyFailure &&
          _shouldRetryAutoStartedListen(result) &&
          !_didEditTranscriptManually &&
          !_manualEditInterruptedListening) {
        setState(() {
          _isListening = false;
          _statusMessage = '음성 입력을 다시 준비하고 있어요.';
        });
        await Future<void>.delayed(const Duration(milliseconds: 650));
        if (!mounted ||
            !_isCurrentListenSession(listenGeneration) ||
            _rawTextController.text.trim().isNotEmpty ||
            _isListening) {
          return;
        }
        await _startVoiceFlow();
        return;
      }

      unawaited(AnalyticsService.logVoiceInputFailed(reason: 'stt_no_result'));
      setState(() {
        _statusMessage = result.message ?? appL10n(context).voiceNoResult;
      });
      _focusManualInput();
    } catch (_) {
      if (!mounted || !_isCurrentListenSession(listenGeneration)) {
        return;
      }
      unawaited(AnalyticsService.logVoiceInputFailed(reason: 'stt_exception'));
      setState(() {
        _statusMessage = appL10n(context).voiceFailed;
      });
      _focusManualInput();
    } finally {
      if (mounted && _isCurrentListenSession(listenGeneration)) {
        setState(() {
          _isListening = false;
          _isFinishingVoiceFlow = false;
        });
      }
    }
  }

  bool _isCurrentListenSession(int generation) {
    return !_isDisposing && generation == _listenSessionGeneration;
  }

  bool _shouldRetryAutoStartedListen(SttListenResult result) {
    if (result.hasText) {
      return false;
    }
    return result.failure == SttListenFailure.silence ||
        result.failure == SttListenFailure.unavailable;
  }

  Future<void> _handleVoiceStartPressed() async {
    if (_isListening) {
      await _finishVoiceFlow();
      return;
    }

    if (_rawTextController.text.trim().isEmpty) {
      await _startManualVoiceFlow();
      return;
    }

    final choice = await _showVoiceTextExistsSheet();
    if (!mounted) {
      return;
    }
    switch (choice) {
      case _ExistingVoiceTextChoice.append:
        await _startManualVoiceFlow(continueExisting: true);
        return;
      case _ExistingVoiceTextChoice.restart:
        _resetTranscriptForFreshVoiceInput();
        await _startManualVoiceFlow();
        return;
      case _ExistingVoiceTextChoice.cancel:
      case null:
        _focusManualInput();
        return;
    }
  }

  Future<void> _finishVoiceFlow() async {
    if (_isListening) {
      _isFinishingVoiceFlow = true;
      _partialTranscriptToken++;
      await _trackScreenStop();
    }
  }

  /// "완료" 버튼 전용 핸들러.
  /// STT 종료 결과(result.isSuccess)에 의존하지 않고, 화면에 인식된 텍스트가 있으면
  /// 즉시 제출해 한 번의 클릭으로 다음 화면으로 넘어가게 한다.
  /// (기존엔 stop만 하고 listen() result가 실패로 오면 제출이 누락되어 두 번 눌러야 했음)
  ///
  /// [성능 개선] stopActiveListen()을 unawaited로 전환해 화면 전환 지연 제거.
  /// 네이티브 STT stop은 350ms 고정 지연이 있어 await 시 confirm 화면 진입이 2초 이상 걸렸음.
  /// rawText는 stop 호출 전에 이미 캡처되므로 텍스트 오염 없음.
  /// _isListening = false / _isFinishingVoiceFlow = true 로 먼저 가드를 세우므로
  /// 부분 transcript 갱신·재진입 레이스는 기존과 동일하게 차단됨.
  Future<void> _handleVoiceDonePressed() async {
    if (!_isListening) {
      return;
    }
    final capturedText = _rawTextController.text.trim().isNotEmpty
        ? _rawTextController.text.trim()
        : _recognizedText?.trim() ?? '';
    // Keep the guide's recording view in place while its transition is
    // verified, so the next visible screen is the real confirmation route.
    setState(() {
      _isRoutingToNextScreen = true;
      _keepGuideVoiceViewDuringSubmit = _captureGuideSubmissionOrigin() != null;
    });
    _isFinishingVoiceFlow = true;
    _partialTranscriptToken++;
    // listenSessionGeneration을 증가시켜 listen() 루프가 이 세션의 result를
    // 처리하지 못하도록 무효화한다. 이렇게 하면 stop이 listen future를
    // 완료시켜도 _isCurrentListenSession() 가드에 막혀 _continueWithRawText
    // 중복 호출이 발생하지 않는다.
    _listenSessionGeneration++;
    // STT 종료를 백그라운드에서 실행 — stop을 await하지 않으므로 화면 전환이 즉시 시작된다.
    // 위젯에서 즉시 재진입해도 실제 stop 종료 뒤에만 다음 듣기가 시작된다.
    unawaited(_trackScreenStop());
    if (!mounted) {
      return;
    }
    setState(() => _isListening = false);
    if (capturedText.isNotEmpty) {
      // 부분 인식이 아직 반영되기 전에 완료를 눌러도 "아니" 교정이 빠지지 않도록
      // 앞선 초안과 마지막 발화를 같은 규칙으로 한 번 더 합친다.
      final mergedText = _mergeVoiceTranscript(_listenPrefixText, capturedText);
      // listen() 자동 제출 경로와는 _beginVoiceCommandSubmit signature 가드로 중복 차단됨.
      try {
        await _continueWithRawText(
            rawTextOverride:
                mergedText.trim().isEmpty ? capturedText : mergedText);
      } finally {
        // push 요청만으로는 새 화면의 전환이 끝난 것이 아니다. 경로가
        // 열렸다면 뒤로 돌아올 때까지 가림막을 유지해 이전 버튼 노출을 막는다.
        if (mounted && !_isVoiceRouteOpen) {
          setState(() => _isRoutingToNextScreen = false);
        }
      }
    } else if (mounted) {
      setState(() => _isRoutingToNextScreen = false);
    }
  }

  Future<void> _activateManualTranscriptEditing() async {
    if (_isListening) {
      _manualEditInterruptedListening = true;
      _didEditTranscriptManually = true;
      _partialTranscriptToken++;
      _listenSessionGeneration++;
      _isFinishingVoiceFlow = false;
      // 타이핑 시작 시 STT를 확정 종료한다. 상태와 종료 신호를 같이 맞춘다.
      await _trackScreenStop();
      if (!mounted) {
        return;
      }
      setState(() {
        _isListening = false;
        _statusMessage = '음성 인식을 잠시 멈췄어요. 키보드로 수정해 주세요.';
      });
    }
    _focusManualInput();
  }

  Future<void> _cancelVoiceFlow() async {
    _guideCaptureEvidence = null;
    _submitGeneration++;
    if (!_isListening) {
      return;
    }
    _partialTranscriptToken++;
    _listenSessionGeneration++;
    _isFinishingVoiceFlow = false;
    await _trackScreenCancellation();
    if (!mounted) {
      return;
    }
    setState(() {
      _isListening = false;
      _statusMessage = appL10n(context).voiceCancelled;
    });
  }

  void _resetVoiceSessionState() {
    _guideCaptureEvidence = null;
    _submitGeneration++;
    _listenPrefixText = '';
    _manualEditInterruptedListening = false;
    _didEditTranscriptManually = false;
    _isFinishingVoiceFlow = false;
    _isSubmittingVoiceCommand = false;
    _isRoutingToNextScreen = false;
    _hasSubmittedVoiceCommand = false;
    _lastSubmittedSignature = null;
    _recognizedText = null;
    _lastProgrammaticTranscript = null;
    _manualEditOriginalTranscript = null;
    _isListening = false;
  }

  Future<void> _exitVoiceInput(VoidCallback navigate) async {
    if (_isExitingVoiceInput || _isDisposing) {
      return;
    }
    _isExitingVoiceInput = true;
    debugPrint('VoiceInput lifecycle=exit');
    _partialTranscriptToken++;
    _listenSessionGeneration++;
    _draftPreparationDebounce?.cancel();
    if (mounted) {
      _clearPreparedDraft();
    } else {
      _draftPreparationToken += 1;
      _preparedDraft = null;
      _preparedDraftSourceText = null;
      _analysisStatusMessage = null;
    }
    setState(() {
      _statusMessage = null;
      _resetVoiceSessionState();
    });
    await _trackScreenCancellation();
    if (!mounted) {
      return;
    }
    navigate();
  }

  Future<void> _handleBackNavigation() async {
    skipActiveGuideOnBack(context);
    await _exitVoiceInput(() => context.go(AppRoutes.home));
  }

  Future<void> _undoLastSegment() async {
    final nextText = _isListening
        ? await widget.sttService.undoLastSpeechSegment()
        : _removeLastWord(_rawTextController.text);
    _setTranscriptText(nextText);
    if (!mounted) {
      return;
    }
    setState(() {
      _statusMessage = nextText.trim().isEmpty
          ? appL10n(context).voiceClearedEmpty
          : appL10n(context).voiceDeletedLast;
    });
  }

  Future<void> _clearTranscript() async {
    if (_isListening) {
      await widget.sttService.clearActiveTranscript();
    }
    _resetTranscriptForFreshVoiceInput();
    if (!mounted) {
      return;
    }
    setState(() {
      _statusMessage = appL10n(context).voiceClearedAll;
    });
  }

  void _resetTranscriptForFreshVoiceInput() {
    _guideCaptureEvidence = null;
    _submitGeneration++;
    _listenPrefixText = '';
    _partialTranscriptToken++;
    _listenSessionGeneration++;
    _lastSubmittedSignature = null;
    _hasSubmittedVoiceCommand = false;
    _isSubmittingVoiceCommand = false;
    _didEditTranscriptManually = false;
    _manualEditInterruptedListening = false;
    _lastProgrammaticTranscript = null;
    _manualEditOriginalTranscript = null;
    _clearPreparedDraft();
    _setTranscriptText('');
    _undoCorrectedPrefix = null;
    _undoCorrectedGeneration = -1;
  }

  Future<void> _applyNormalizedPartialTranscript(
    String text,
    int token,
    int listenGeneration,
    GuideSnapshot? captureGuide,
  ) async {
    if (!_isCurrentListenSession(listenGeneration) ||
        !_isListening ||
        _isFinishingVoiceFlow ||
        token != _partialTranscriptToken) {
      return;
    }

    var shouldClearAll = false;
    var shouldCancel = false;

    final normalizedText = SttService.normalizeVoiceTranscript(
      text,
      onCommand: (command) {
        if (command == SttVoiceCommand.clearAll) {
          shouldClearAll = true;
        } else if (command == SttVoiceCommand.cancel) {
          shouldCancel = true;
        }
      },
      includeCancelCommands: true,
    );

    if (!mounted ||
        !_isCurrentListenSession(listenGeneration) ||
        _isFinishingVoiceFlow ||
        token != _partialTranscriptToken) {
      return;
    }

    if (shouldCancel) {
      await _cancelVoiceFlow();
      if (!mounted) {
        return;
      }
      _listenPrefixText = '';
      _clearPreparedDraft();
      _setTranscriptText('');
      return;
    }

    if (shouldClearAll) {
      _listenPrefixText = '';
      _undoCorrectedPrefix = null;
      _undoCorrectedGeneration = -1;
      await _clearTranscript();
      _dispatchGuideSpeechObserved(
          false, listenGeneration, _partialTranscriptToken);
      if (!mounted ||
          !_isCurrentListenSession(listenGeneration) ||
          _isFinishingVoiceFlow ||
          token != _partialTranscriptToken) {
        return;
      }
      return;
    }

    if (!_isCurrentListenSession(listenGeneration) ||
        !_isListening ||
        _isFinishingVoiceFlow ||
        token != _partialTranscriptToken) {
      return;
    }
    if (normalizedText.trim().isNotEmpty) {
      _recordGuideVoiceEvidence(captureGuide, listenGeneration);
    }
    // "아니"는 정규화 단계에서 소비되어 사라질 수 있으므로 원문에서 먼저 판별한다.
    // 같은 세션에서 한 번만 앞선 초안에 적용하고, 이후 발화는 그 결과 위에 쌓는다.
    final base = _correctedPrefixForSession(listenGeneration, text);
    final mergeSource = SttService.startsWithSpokenUndo(text)
        ? SttService.stripLeadingSpokenUndo(text)
        : normalizedText;
    _setTranscriptText(_mergeVoiceTranscript(base, mergeSource));
    _dispatchGuideSpeechObserved(
        normalizedText.trim().isNotEmpty, listenGeneration, token);
  }

  Future<void> _continueWithRawText({String? rawTextOverride}) async {
    final submitGeneration = _submitGeneration;
    // Freeze the guide origin here, before the first await on this path, so the
    // parse confirmation can be validated against the phase/session/revision
    // the submission actually began in.
    final guideOrigin = _captureGuideSubmissionOrigin();
    final sourceText = (rawTextOverride ?? _rawTextController.text).trim();
    final normalizedText = SttService.normalizeVoiceTranscript(sourceText);
    if (!mounted) {
      return;
    }
    var rawText =
        VoiceTextCleanupService.cleanLocally(normalizedText).cleanedText;
    rawText = await _applyTranscriptCorrectionRules(rawText);
    if (!mounted || submitGeneration != _submitGeneration) {
      return;
    }
    if (rawText.isEmpty) {
      await _pushVoiceRoute(AppRoutes.confirm,
          extra: const <String, dynamic>{},
          submitGeneration: submitGeneration,
          guideOrigin: guideOrigin);
      return;
    }
    if (!_beginVoiceCommandSubmit(rawText)) {
      return;
    }

    final preparedDraft = _preparedDraftForCurrentText(rawText);
    final preparedAction = _resolvePreparedActionForText(
      preparedDraft,
      rawText,
    );
    final commandAction =
        preparedAction ?? await _detectCommandActionForSubmit(rawText);
    if (!mounted || submitGeneration != _submitGeneration) {
      return;
    }
    if (commandAction == _VoiceCommandAction.choose) {
      final isAmbiguousFieldAddition =
          _voiceCommandRouter.isAmbiguousFieldAddition(rawText);
      final choice = await _showAmbiguousFieldAdditionSheet(
        rawText,
        isAmbiguousFieldAddition: isAmbiguousFieldAddition,
      );
      if (!mounted || submitGeneration != _submitGeneration) {
        return;
      }
      switch (choice) {
        case _AmbiguousFieldAdditionChoice.updateExisting:
          _resetVoiceCommandSubmitGuard(clearSignature: true);
          await _openVoiceActionFromText(
            normalizedText,
            rawText,
            _VoiceCommandAction.edit,
            submitGeneration: submitGeneration,
            guideOrigin: guideOrigin,
          );
          return;
        case _AmbiguousFieldAdditionChoice.createNew:
          _resetVoiceCommandSubmitGuard(clearSignature: true);
          await _openAddConfirmFromText(
            rawText,
            preparedDraft,
            submitGeneration: submitGeneration,
            guideOrigin: guideOrigin,
          );
          return;
        case _AmbiguousFieldAdditionChoice.editText:
        case null:
          _resetVoiceCommandSubmitGuard(clearSignature: true);
          if (choice == _AmbiguousFieldAdditionChoice.editText) {
            _focusManualInput();
          }
          return;
      }
    }
    if (commandAction == _VoiceCommandAction.add) {
      await _openAddConfirmFromText(
        rawText,
        preparedDraft,
        submitGeneration: submitGeneration,
        guideOrigin: guideOrigin,
      );
      return;
    }
    await _openVoiceActionFromText(
      normalizedText,
      rawText,
      commandAction,
      submitGeneration: submitGeneration,
      guideOrigin: guideOrigin,
    );
  }

  Future<String> _applyTranscriptCorrectionRules(String rawText) async {
    if (!AppEnv.isSupabaseReady || rawText.trim().isEmpty) {
      return rawText;
    }
    // 보정 규칙은 부가 기능이므로 Supabase 조회가 느려도 확인 페이지 이동을
    // 막지 않는다. 150ms 안에 못 끝내면 원본 텍스트로 즉시 진행한다.
    // (기존 500ms → 150ms: stopActiveListen이 unawaited로 백그라운드 전환되었으므로
    //  correction이 남은 화면 전환 지연의 주범이 되지 않도록 timeout을 단축한다.
    //  Supabase가 캐시 히트 상태면 50~100ms 안에 완료되므로 정상 경로에서도 적용됨.)
    try {
      return await _applyTranscriptCorrectionRulesInner(rawText).timeout(
        const Duration(milliseconds: 150),
        onTimeout: () => rawText,
      );
    } catch (error) {
      debugPrint('VoiceInputScreen correction timeout/skip: $error');
      return rawText;
    }
  }

  Future<String> _applyTranscriptCorrectionRulesInner(String rawText) async {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null || userId.trim().isEmpty) {
      return rawText;
    }
    try {
      final settingsRepository =
          widget.settingsRepository ?? SettingsRepository.supabase();
      final settings = await settingsRepository.fetchSettings(userId);
      if (settings?.voiceCorrectionLearningEnabled == false) {
        return rawText;
      }
      final repository = VoiceCorrectionRuleRepository.supabase();
      final rules = <VoiceCorrectionRule>[
        ...await repository.fetchPersonalRules(userId),
        if (settings?.voiceCommonLearningOptIn == true)
          ...await repository.fetchTrustedCommonRules(),
      ];
      return _voiceCorrectionLearningService
          .applyRules(
            rawText,
            rules: rules,
            stage: VoiceCorrectionStage.stt,
            field: VoiceCorrectionField.transcript,
          )
          .text;
    } catch (error, stackTrace) {
      debugPrint('VoiceInputScreen correction apply skipped: $error');
      debugPrintStack(stackTrace: stackTrace);
      return rawText;
    }
  }

  bool _beginVoiceCommandSubmit(String rawText) {
    final signature = VoiceTextCleanupService.normalizeBasic(rawText);
    if (_isSubmittingVoiceCommand || _lastSubmittedSignature == signature) {
      return false;
    }
    setState(() {
      _isSubmittingVoiceCommand = true;
      _hasSubmittedVoiceCommand = true;
      _lastSubmittedSignature = signature;
    });
    return true;
  }

  void _resetVoiceCommandSubmitGuard({bool clearSignature = false}) {
    if (!mounted) {
      return;
    }
    setState(() {
      _isSubmittingVoiceCommand = false;
      _isRoutingToNextScreen = false;
      if (clearSignature) {
        _lastSubmittedSignature = null;
      }
    });
  }

  Future<bool> _prepareVoiceRoute(int submitGeneration) async {
    await _finishVoiceFlow();
    if (!mounted || submitGeneration != _submitGeneration) {
      if (mounted) {
        setState(() => _isFinishingVoiceFlow = false);
      }
      return false;
    }
    // 완료 버튼은 native stop을 기다리지 않고 다음 화면으로 이동한다. 이때
    // `_isListening`은 이미 false여서 deactivate의 취소 경로를 타지 않을 수
    // 있다. 다음 화면에서 입력을 허용하기 전에 현재 세션을 무효화하고
    // native recognizer를 cancel해, 이전 명령의 늦은 결과가 다음 입력에 섞이는
    // 것을 막는다.
    _partialTranscriptToken++;
    _listenSessionGeneration++;
    _isFinishingVoiceFlow = true;
    await _trackScreenCancellation();
    if (!mounted || submitGeneration != _submitGeneration) {
      if (mounted) {
        setState(() => _isFinishingVoiceFlow = false);
      }
      return false;
    }
    return true;
  }

  Future<void> _pushVoiceRoute(
    String location, {
    Object? extra,
    required int submitGeneration,
    ({GuideCoordinator coordinator, GuideSnapshot snapshot})? guideOrigin,
  }) async {
    if (location == AppRoutes.confirm &&
        _keepGuideVoiceViewDuringSubmit &&
        _isRoutingToNextScreen &&
        guideOrigin != null) {
      if (!_matchesGuideSubmission(extra, submitGeneration, guideOrigin)) {
        _resetVoiceCommandSubmitGuard(clearSignature: true);
        return;
      }
      final draft = extra! as Map<String, dynamic>;
      _openVoiceRoute(
        location,
        PendingGuideConfirm(
          parsedSchedule: draft,
          authorize: (isCurrentRoute, beginGuideTransition) async {
            if (!await _prepareVoiceRoute(submitGeneration)) return false;
            return _dispatchGuideParseConfirmed(
              draft,
              submitGeneration,
              origin: guideOrigin,
              isCurrentRoute: isCurrentRoute,
              beginGuideTransition: beginGuideTransition,
            );
          },
        ),
      );
      return;
    }
    if (!await _prepareVoiceRoute(submitGeneration)) return;
    if (location == AppRoutes.confirm &&
        !await _dispatchGuideParseConfirmed(extra, submitGeneration,
            origin: guideOrigin)) {
      _resetVoiceCommandSubmitGuard(clearSignature: true);
      return;
    }
    if (!mounted ||
        _isDisposing ||
        _isExitingVoiceInput ||
        submitGeneration != _submitGeneration) {
      if (mounted) {
        setState(() => _isRoutingToNextScreen = false);
      }
      return;
    }
    _openVoiceRoute(location, extra);
  }

  void _openVoiceRoute(String location, Object? extra) {
    final routeFuture = context.push<Object?>(location, extra: extra);
    _isVoiceRouteOpen = true;
    unawaited(routeFuture.then<void>(
      (result) => _handleVoiceRouteReturned(location, result),
      onError: (Object error, StackTrace stack) {
        if (!mounted) return;
        _isVoiceRouteOpen = false;
        _resetVoiceCommandSubmitGuard(clearSignature: true);
        FlutterError.reportError(FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'voice route transition'));
      },
    ));
  }

  Future<void> _handleVoiceRouteReturned(
      String location, Object? result) async {
    _isVoiceRouteOpen = false;
    if (!mounted) {
      return;
    }
    if (_shouldCancelResidualListenOnReturn(location)) {
      await _trackScreenCancellation();
      if (!mounted) {
        return;
      }
    }
    // 일정확인 등에서 돌아오면 다음 음성 입력에 대비해 STT 엔진을 미리 깨운다.
    // (재입력 시 엔진 재초기화로 생기던 텀을 줄임)
    unawaited(widget.sttService.warmUp());
    // confirm에서 'cancelled'로 돌아온 경우 텍스트를 유지해 재편집·재제출 허용.
    // 저장 완료(context.go(home))나 기타 pop은 리셋.
    final shouldResetTranscript =
        (location == AppRoutes.confirm && result != 'cancelled') ||
            location == AppRoutes.voiceAction ||
            (_isVoiceConversationRoute(location) &&
                result == voiceConversationClosedResult);
    if (shouldResetTranscript) {
      _resetTranscriptForFreshVoiceInput();
      if (_isVoiceConversationRoute(location) &&
          result == voiceConversationClosedResult) {
        setState(() {
          _statusMessage = _voiceConversationClosedMessage;
        });
      } else {
        setState(() {
          _statusMessage = null;
        });
      }
    }
    _resetVoiceCommandSubmitGuard(clearSignature: true);
    // confirm 취소 등으로 트랜스크립트 텍스트를 유지하더라도, 이전 파싱의
    // stale draft 캐시는 항상 비운다. (안 비우면 같은 텍스트 재입력 시
    // _preparedDraftForCurrentText가 옛 draft를 반환해 제목/장소가 오염됨)
    _clearPreparedDraft();
  }

  bool _shouldCancelResidualListenOnReturn(String location) {
    return location == AppRoutes.confirm ||
        location == AppRoutes.voiceAction ||
        _isVoiceConversationRoute(location);
  }

  bool _isVoiceConversationRoute(String location) {
    return location == AppRoutes.voiceConversation ||
        location.startsWith('${AppRoutes.voiceConversation}?');
  }

  Future<void> _openAddConfirmFromText(
      String sourceText, Map<String, dynamic>? preparedDraft,
      {required int submitGeneration,
      ({
        GuideCoordinator coordinator,
        GuideSnapshot snapshot
      })? guideOrigin}) async {
    if (preparedDraft != null) {
      await _pushVoiceRoute(
        AppRoutes.confirm,
        extra: <String, dynamic>{
          ...preparedDraft,
          // A partial draft is only an optimistic preview. Always run the
          // final AI parse on the submitted text so the confirm screen owns
          // the authoritative fields and blocking loader.
          'raw_text': sourceText,
          'parse_pending': true,
          if (_manualEditOriginalTranscript?.trim().isNotEmpty == true)
            'stt_original_text': _manualEditOriginalTranscript!.trim(),
          if (_didEditTranscriptManually) 'manual_text_confirmed': true,
        },
        submitGeneration: submitGeneration,
        guideOrigin: guideOrigin,
      );
      return;
    }

    final cleanup = await _cleanupVoiceTextForRouting(sourceText);
    if (!mounted || submitGeneration != _submitGeneration) {
      return;
    }
    final cleanedText = cleanup.cleanedText;
    if (cleanedText.isEmpty) {
      await _pushVoiceRoute(AppRoutes.confirm,
          extra: const <String, dynamic>{},
          submitGeneration: submitGeneration,
          guideOrigin: guideOrigin);
      return;
    }

    final inferredStartAt = GptService().inferStartAtFromRawText(cleanedText);
    await _pushVoiceRoute(
      AppRoutes.confirm,
      extra: <String, dynamic>{
        'raw_text': cleanedText,
        if (_manualEditOriginalTranscript?.trim().isNotEmpty == true)
          'stt_original_text': _manualEditOriginalTranscript!.trim(),
        if (cleanup.changed) 'original_raw_text': cleanup.originalText,
        if (cleanup.changed) 'voice_cleanup_method': cleanup.method.name,
        if (cleanup.changed) 'voice_cleanup_reason': cleanup.reason,
        if (inferredStartAt != null)
          'start_at': inferredStartAt.toIso8601String(),
        'parse_pending': true,
        if (_didEditTranscriptManually) 'manual_text_confirmed': true,
      },
      submitGeneration: submitGeneration,
      guideOrigin: guideOrigin,
    );
  }

  Future<void> _openVoiceActionFromText(
    String normalizedText,
    String rawText,
    _VoiceCommandAction commandAction, {
    required int submitGeneration,
    ({GuideCoordinator coordinator, GuideSnapshot snapshot})? guideOrigin,
  }) async {
    final cleanup = await _cleanupVoiceTextForRouting(normalizedText);
    if (!mounted || submitGeneration != _submitGeneration) {
      return;
    }
    if (commandAction == _VoiceCommandAction.query) {
      await _openVoiceConversationForQuery(
        cleanup.cleanedText.isEmpty ? rawText : cleanup.cleanedText,
        submitGeneration: submitGeneration,
        guideOrigin: guideOrigin,
      );
      return;
    }
    await _pushVoiceRoute(
      AppRoutes.voiceAction,
      extra: <String, dynamic>{
        'raw_text': rawText,
        if (_manualEditOriginalTranscript?.trim().isNotEmpty == true)
          'stt_original_text': _manualEditOriginalTranscript!.trim(),
        if (cleanup.changed) 'original_raw_text': cleanup.originalText,
        if (cleanup.changed) 'voice_cleanup_method': cleanup.method.name,
        if (cleanup.changed) 'voice_cleanup_reason': cleanup.reason,
        'action': commandAction.name,
      },
      submitGeneration: submitGeneration,
      guideOrigin: guideOrigin,
    );
  }

  /// query intent(일정 조회) 발화를 AI일정대화(음성 대화) 화면으로 넘기기
  /// 전에 [VoiceConversationAdGate]를 거치도록 강제한다. 과거에는 광고/무료
  /// 횟수 게이트를 완전히 우회해 무제한으로 진입할 수 있었던 경로다.
  ///
  /// - 광고 시청 등으로 시간이 벌어질 수 있으므로 게이트 통과 콜백 안에서
  ///   mounted/submitGeneration을 다시 확인해 stale 콜백을 무시한다.
  /// - 무료 횟수 실제 소비(consume)는 이 메서드가 아니라
  ///   VoiceConversationScreen의 단일 소비 관문(_submitText)이 담당한다.
  ///   여기서는 게이트가 승인한 [VoiceConversationEntryGrant]를 화면까지
  ///   전달하는 역할만 한다(중복 소비 방지).
  Future<void> _openVoiceConversationForQuery(
    String queryText, {
    required int submitGeneration,
    ({GuideCoordinator coordinator, GuideSnapshot snapshot})? guideOrigin,
  }) async {
    final overrideUserId = widget.userIdOverride?.trim();
    final userId = (overrideUserId != null && overrideUserId.isNotEmpty)
        ? overrideUserId
        : (AppEnv.isSupabaseReady
            ? Supabase.instance.client.auth.currentSession?.user.id
            : null);
    if (userId == null || userId.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('로그인 세션이 없습니다. 다시 로그인해 주세요.'),
            ),
          );
      }
      return;
    }
    if (!mounted || submitGeneration != _submitGeneration) {
      return;
    }
    final coordinator = GuideScope.maybeOf(context);
    final state = coordinator?.state.value;
    final replay = state != null && state.isReplay && state.isInProgress
        ? state
        : null;
    if (replay != null &&
        (replay.run != GuideRun.active ||
            replay.uid != userId ||
            replay.sessionId == null ||
            replay.step != GuideStep.querySpeech)) {
      return;
    }
    void openConversation(
        {VoiceConversationEntryGrant? grant, GuidePermit? permit}) {
      if (!mounted || submitGeneration != _submitGeneration) return;
      final current = GuideScope.maybeOf(context)?.state.value;
      final captured = _guideCaptureEvidence;
      final operationId = permit?.operationId ?? grant?.guideReplay?.id;
      final valid = operationId != null &&
          captured != null &&
          captured['uid'] == current?.uid &&
          captured['sessionId'] == current?.sessionId;
      unawaited(_pushVoiceRoute(
        '${AppRoutes.voiceConversation}?autoStart=1',
        extra: <String, dynamic>{
          'initial_text': queryText,
          if (grant != null) 'entry_grant': grant,
          if (permit != null) 'guideEntryPermit': permit,
          if (valid)
            'guideInitialVoiceEvidence': <String, Object?>{
              ...captured,
              'operationId': operationId,
              'operation': 'query',
              'inputText': queryText,
            },
        },
        submitGeneration: submitGeneration,
        guideOrigin: guideOrigin,
      ));
    }

    await VoiceConversationAdGate.instance.tryEnterVoiceConversation(
      context: context,
      userId: userId,
      guideCoordinator: state?.isInProgress == true ? coordinator : null,
      guideOperation: GuideOperation.query,
      onGuideDenied: (_) {
        if (!mounted || submitGeneration != _submitGeneration) return;
        _resetVoiceCommandSubmitGuard(clearSignature: true);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(
            content: Text('안내를 계속하지 못했어요. 잠시 후 다시 시도해 주세요.'),
          ));
      },
      onGuideAllowed: (permit) => openConversation(permit: permit),
      onGuideReplayAllowed: (entry) {
        if (!mounted ||
            ModalRoute.of(context)?.isCurrent == false ||
            !entry.allows(
              coordinator: GuideScope.maybeOf(context),
              uid: overrideUserId ?? authProvider.userId,
              kind: GuideChargeKind.voiceConversation,
              operation: GuideOperation.query,
            )) {
          return;
        }
        openConversation(grant: VoiceConversationEntryGrant.forGuideReplay(entry));
      },
      onDenied: (reason) {
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                  content: Text(voiceConversationGateDenialMessage(reason))),
            );
        }
      },
      onEnterAllowed: (grant) => openConversation(grant: grant),
    );
  }

  Future<_AmbiguousFieldAdditionChoice?> _showAmbiguousFieldAdditionSheet(
    String rawText, {
    bool isAmbiguousFieldAddition = true,
  }) {
    return showModalBottomSheet<_AmbiguousFieldAdditionChoice>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '어떤 뜻인가요?',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: PlanFlowColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  rawText,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: PlanFlowColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 16),
                PlanFlowActionButtons(
                  alignment: WrapAlignment.start,
                  buttons: [
                    PlanFlowActionButton(
                      label: isAmbiguousFieldAddition
                          ? '기존 일정에 내용 추가'
                          : '기존 일정 수정',
                      onPressed: () => Navigator.of(context).pop(
                        _AmbiguousFieldAdditionChoice.updateExisting,
                      ),
                      type: ActionButtonType.primary,
                    ),
                    PlanFlowActionButton(
                      label: '새 일정으로 추가',
                      onPressed: () => Navigator.of(context).pop(
                        _AmbiguousFieldAdditionChoice.createNew,
                      ),
                      type: ActionButtonType.secondary,
                    ),
                    PlanFlowActionButton(
                      label: '직접 편집',
                      onPressed: () => Navigator.of(context).pop(
                        _AmbiguousFieldAdditionChoice.editText,
                      ),
                      type: ActionButtonType.secondary,
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<_ExistingVoiceTextChoice?> _showVoiceTextExistsSheet() {
    return showModalBottomSheet<_ExistingVoiceTextChoice>(
      context: context,
      showDragHandle: true,
      backgroundColor: PlanFlowColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) {
        final theme = Theme.of(context);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '현재 입력된 내용이 있어요',
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: PlanFlowColors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '기존 문장 뒤에 이어서 말하거나, 내용을 지우고 처음부터 다시 입력할 수 있어요.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: PlanFlowColors.textSecondary,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 16),
                PlanFlowActionButtons(
                  alignment: WrapAlignment.start,
                  buttons: [
                    PlanFlowActionButton(
                      buttonKey:
                          const ValueKey('voice-append-existing-text-button'),
                      label: '이어서 말하기',
                      onPressed: () => Navigator.of(context).pop(
                        _ExistingVoiceTextChoice.append,
                      ),
                      type: ActionButtonType.primary,
                    ),
                    PlanFlowActionButton(
                      buttonKey: const ValueKey(
                          'voice-restart-with-empty-text-button'),
                      label: '지우고 다시 입력',
                      onPressed: () => Navigator.of(context).pop(
                        _ExistingVoiceTextChoice.restart,
                      ),
                      type: ActionButtonType.secondary,
                    ),
                    PlanFlowActionButton(
                      buttonKey:
                          const ValueKey('voice-keep-existing-text-button'),
                      label: '취소하고 현재 내용 유지',
                      onPressed: () => Navigator.of(context).pop(
                        _ExistingVoiceTextChoice.cancel,
                      ),
                      type: ActionButtonType.secondary,
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<VoiceTextCleanupResult> _cleanupVoiceTextForRouting(
    String normalizedText,
  ) async {
    // 확인 화면 전환 속도를 위해 라우팅 단계의 GPT 정제를 생략하고 로컬 정제만 한다.
    // (확인 화면에서 어차피 GPT 파싱으로 정제·구조화되므로, 여기서 GPT를 또 부르면
    //  이중 호출 + 완료→확인 전환 1~2초 지연이 발생함)
    return VoiceTextCleanupService.cleanLocally(normalizedText);
  }

  _VoiceCommandAction _detectCommandAction(String text) {
    return _actionFromRouteIntent(_voiceCommandRouter.resolveIntent(text));
  }

  Future<_VoiceCommandAction> _detectCommandActionForSubmit(
    String text,
  ) async {
    // 완료 → 확인 화면 전환 지연(1~2초)의 주원인이던 GPT 의도 재분류
    // (_voiceAnalysisService.analyze, stage:complete)를 제거한다.
    // 로컬 규칙(_detectCommandAction)으로 즉시 판별해 곧바로 화면을 전환하고,
    // 정밀 일정 파싱은 확인 화면에서 로더와 함께 처리된다.
    return _detectCommandAction(text);
  }

  _VoiceCommandAction _actionFromRouteIntent(VoiceCommandRouteIntent intent) {
    return switch (intent) {
      VoiceCommandRouteIntent.add => _VoiceCommandAction.add,
      VoiceCommandRouteIntent.edit => _VoiceCommandAction.edit,
      VoiceCommandRouteIntent.delete => _VoiceCommandAction.delete,
      VoiceCommandRouteIntent.query => _VoiceCommandAction.query,
      VoiceCommandRouteIntent.choose => _VoiceCommandAction.choose,
    };
  }

  _VoiceCommandAction? _actionFromPreparedDraft(Map<String, dynamic>? draft) {
    final intent = draft?['voice_intent']?.toString().trim();
    return switch (intent) {
      'add' => _VoiceCommandAction.add,
      'edit' => _VoiceCommandAction.edit,
      'delete' => _VoiceCommandAction.delete,
      'query' => _VoiceCommandAction.query,
      'choose' => _VoiceCommandAction.choose,
      _ => null,
    };
  }

  _VoiceCommandAction? _resolvePreparedActionForText(
    Map<String, dynamic>? draft,
    String text,
  ) {
    final action = _actionFromPreparedDraft(draft);
    if (action == null) {
      return null;
    }
    // Partial analysis may finish after the user changes the transcript. The
    // final submit text is authoritative for routing and the conversation ad
    // gate must never inherit a stale prepared intent.
    final submittedAction =
        _actionFromRouteIntent(_voiceCommandRouter.resolveIntent(text));
    return submittedAction;
  }

  void _setTranscriptText(String text) {
    if (!mounted) {
      return;
    }
    final nextText = text.trim();
    _isApplyingTranscriptProgrammatically = true;
    setState(() {
      _recognizedText = nextText.isEmpty ? null : nextText;
      _rawTextController.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: nextText.length),
      );
    });
    _lastProgrammaticTranscript = nextText.isEmpty ? null : nextText;
    _isApplyingTranscriptProgrammatically = false;
    _scheduleDraftPreparation(nextText);
  }

  /// 이번 인식 세션의 기준 초안을 돌려준다. 첫 "아니"에서 직전에 말한 항목 하나만
  /// 취소해 두고, 같은 세션의 다음 발화들은 그 결과 위에 이어 붙인다.
  String _correctedPrefixForSession(int listenGeneration, String rawText) {
    if (_undoCorrectedGeneration != listenGeneration &&
        SttService.startsWithSpokenUndo(rawText)) {
      _undoCorrectedPrefix = SttService.cancelLastSpokenSlot(_listenPrefixText);
      _undoCorrectedGeneration = listenGeneration;
    }
    if (_undoCorrectedGeneration == listenGeneration) {
      return _undoCorrectedPrefix ?? _listenPrefixText;
    }
    return _listenPrefixText;
  }

  String _mergeVoiceTranscript(String prefix, String nextText) {
    // "아니"는 누적 초안에서 직전에 말한 항목만 취소하고, "다시"는 전체를 지운다.
    // 규칙은 서비스 한 곳에만 두고 화면은 그 결과만 반영한다.
    return SttService.mergeCommittedUtterance(prefix, nextText);
  }

  String _removeLastWord(String text) {
    final words = text.trim().split(RegExp(r'\s+'));
    if (words.isEmpty || words.first.isEmpty) {
      return '';
    }
    words.removeLast();
    return words.join(' ');
  }

  void _focusManualInput() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _rawTextFocusNode.requestFocus();
      if (!_scrollController.hasClients) {
        return;
      }
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _confirmManualText() async {
    await _continueWithRawText();
  }

  void _scheduleDraftPreparation(String text) {
    final normalizedText = VoiceTextCleanupService.cleanLocally(
      SttService.normalizeVoiceTranscript(text),
    ).cleanedText;

    if (!_isListening ||
        _didEditTranscriptManually ||
        normalizedText.isEmpty ||
        _detectCommandAction(normalizedText) != _VoiceCommandAction.add) {
      _clearPreparedDraft();
      return;
    }

    if (_preparedDraft != null && _preparedDraftSourceText == normalizedText) {
      return;
    }

    _draftPreparationDebounce?.cancel();
    final token = ++_draftPreparationToken;

    if (mounted) {
      setState(() {
        _analysisStatusMessage = '일정 분석 중';
      });
    }

    _draftPreparationDebounce = Timer(
      const Duration(milliseconds: 500),
      () {
        unawaited(_prepareDraft(normalizedText, token));
      },
    );
  }

  Future<void> _prepareDraft(String text, int token) async {
    if (!mounted || token != _draftPreparationToken) {
      return;
    }

    try {
      final analysis = await _voiceAnalysisService.analyze(
        text,
        stage: VoiceCommandAnalysisStage.partial,
      );
      if (!mounted || token != _draftPreparationToken) {
        return;
      }
      final draft = analysis.toParsedScheduleMap();
      setState(() {
        _preparedDraft = <String, dynamic>{
          ...draft,
          'raw_text': draft['raw_text'] ?? text,
          if (analysis.confidence < 0.7) 'parse_pending': true,
        };
        _preparedDraftSourceText = text;
        _analysisStatusMessage = '준비됨';
      });
    } catch (error) {
      debugPrint('VoiceInputScreen draft preparation failed: $error');
      if (!mounted || token != _draftPreparationToken) {
        return;
      }
      setState(() {
        _preparedDraft = null;
        _preparedDraftSourceText = null;
        _analysisStatusMessage = null;
      });
    }
  }

  Map<String, dynamic>? _preparedDraftForCurrentText(String currentText) {
    if (_didEditTranscriptManually) {
      return null;
    }
    if (_preparedDraft == null || _preparedDraftSourceText != currentText) {
      return null;
    }
    return Map<String, dynamic>.from(_preparedDraft!);
  }

  void _clearPreparedDraft() {
    _draftPreparationDebounce?.cancel();
    _draftPreparationDebounce = null;
    _draftPreparationToken += 1;
    if (!mounted) {
      return;
    }
    setState(() {
      _preparedDraft = null;
      _preparedDraftSourceText = null;
      _analysisStatusMessage = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = appL10n(context);
    // 말하는 동안 안내 말풍선을 잠시 걷어 음성 원문이 가려지지 않게 한다.
    // 빌드 중 리스너 알림을 피하려고 마이크로태스크로 미룬다.
    final keepVoiceView =
        _isRoutingToNextScreen && _keepGuideVoiceViewDuringSubmit;
    final showRecording = _isListening || keepVoiceView;
    final hideGuideBubble = showRecording && _guideHighlightsVoiceControls;
    if (guideListeningBubbleHidden.value != hideGuideBubble) {
      scheduleMicrotask(
          () => guideListeningBubbleHidden.value = hideGuideBubble);
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_handleBackNavigation());
        }
      },
      child: Scaffold(
        resizeToAvoidBottomInset: true,
        appBar: AppBar(
          title: Text(l10n.voiceInputTitle),
          leading: GuidedAnchor(
            id: 'guide.back',
            registry: realUiGuideAnchorRegistry,
            child: IconButton(
              tooltip: '뒤로가기',
              icon: const Icon(Icons.arrow_back),
              onPressed: () => unawaited(_handleBackNavigation()),
            ),
          ),
        ),
        bottomNavigationBar: AbsorbPointer(
          absorbing: keepVoiceView,
          child: _VoiceBottomControls(
            isListening: showRecording,
            hasText: _rawTextController.text.trim().isNotEmpty,
            statusMessage: _statusMessage ?? _analysisStatusMessage,
            onCancel: _cancelVoiceFlow,
            onUndo: _undoLastSegment,
            onClear: _clearTranscript,
            onManualSubmit: _confirmManualText,
            onHome: () => unawaited(
              _exitVoiceInput(() => context.go(AppRoutes.home)),
            ),
            onCalendar: () => unawaited(
              _exitVoiceInput(() => context.go(AppRoutes.calendar)),
            ),
            onSettings: () => unawaited(
              _exitVoiceInput(() => context.go(AppRoutes.settings)),
            ),
          ),
        ),
        body: Stack(children: [
          AbsorbPointer(
            absorbing: keepVoiceView,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(AppConstants.defaultPadding),
                child: ResponsiveContent(
                  maxWidth: context.planflowWindowInfo.contentMaxWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: _VoiceCommandGuide(theme: theme)),
                      const SizedBox(height: 8),
                      _ListeningGuide(
                        isListening: showRecording,
                        restartCount: _sttRestartCount,
                      ),
                      const SizedBox(height: 10),
                      GuidedAnchor(
                        id: 'voice.review',
                        registry: realUiGuideAnchorRegistry,
                        child: _VoiceTranscriptSection(
                          isListening: showRecording,
                          recognizedText: _recognizedText,
                          controller: _rawTextController,
                          focusNode: _rawTextFocusNode,
                          onTapTranscript: () =>
                              unawaited(_activateManualTranscriptEditing()),
                          onManualSubmit: _continueWithRawText,
                          highlighted: _guideHighlightsVoiceControls,
                        ),
                      ),
                      const SizedBox(height: 8),
                      _VoicePrimaryButton(
                        isListening: showRecording,
                        hasText: _rawTextController.text.trim().isNotEmpty,
                        onTapStart: _handleVoiceStartPressed,
                        onTapFinish: _handleVoiceDonePressed,
                        onManualSubmit: _confirmManualText,
                        highlighted: _guideHighlightsVoiceControls,
                      ),
                      if (_rawTextController.text.trim().isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            '현재 내용으로 입력하려면 텍스트를 먼저 입력해 주세요.',
                            style:
                                Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: PlanFlowColors.textSecondary,
                                    ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_isRoutingToNextScreen && !keepVoiceView)
            const Positioned.fill(child: _NextScreenTransitionBarrier()),
        ]),
      ),
    );
  }
}

/// 음성 완료 후 다음 화면이 올라오기 전까지 이전 화면이 잠깐 보이던
/// 문제를 막는 가림막. 누르기는 막고 진행 표시만 보여준다.
class _NextScreenTransitionBarrier extends StatelessWidget {
  const _NextScreenTransitionBarrier();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AbsorbPointer(
      child: ColoredBox(
        color: scheme.surface,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 28,
                height: 28,
                child: Icon(Icons.hourglass_top_rounded, size: 28),
              ),
              const SizedBox(height: 16),
              Text(
                '일정 확인 화면으로 이동 중이에요',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: PlanFlowColors.textSecondary,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceListenRequest {
  final started = Completer<void>();
  final settled = Completer<void>();

  void markStarted() {
    if (!started.isCompleted) started.complete();
  }
}

enum _VoiceCommandAction { add, edit, delete, query, choose }

enum _AmbiguousFieldAdditionChoice { updateExisting, createNew, editText }

enum _ExistingVoiceTextChoice { append, restart, cancel }

class _VoiceCommandGuide extends StatelessWidget {
  const _VoiceCommandGuide({required this.theme});

  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final l10n = appL10n(context);
    final isKorean = l10n.localeName == 'ko';
    final bullets = isKorean
        ? const <String>[
            '예) "매주 화요일 오전 10시 강남역에서 팀장님 면접 준비"',
            '기본 : <날짜,시간 - (장소) - 내용> 장소는 필수아님',
            '일정: "5월 10일 하루종일 휴가" / "매주 화요일 팀 미팅"',
            '수정/조회: "그 일정 다음주로 변경해" / "오늘 일정 알려줘"',
            '제어: 다시=전체삭제 · 아니=교정 · 마지막삭제=일부삭제 · 취소=종료',
          ]
        : const <String>[
            'e.g. "Team meeting at Gangnam Station every Tuesday at 10 AM"',
            'Basic: leading time=when · rest=title · add place & repeat freely',
            'Event: "Vacation all day May 10" / "Team meeting every Tuesday"',
            'Edit/Query: "Move that to next week" / "Show today\'s schedule"',
            'Control: start over=clear · no=correct · delete last=undo · stop=exit',
          ];
    final compactBullets = isKorean
        ? const <String>[
            '예) "매주 화요일 오전 10시 강남역에서 팀장님 면접 준비"',
            '제어: 다시=전체삭제 · 아니=교정 · 마지막삭제=일부삭제 · 취소=종료',
          ]
        : const <String>[
            'e.g. "Team meeting at Gangnam Station every Tuesday at 10 AM"',
            'Control: start over=clear · no=correct · delete last=undo · stop=exit',
          ];

    return LayoutBuilder(
      builder: (context, constraints) {
        return Card(
          elevation: 0,
          color: const Color(0xFFEAF4FF),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: const BorderSide(color: Color(0xFF92BEE8), width: 0.8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: LayoutBuilder(
              builder: (context, innerConstraints) {
                final visibleBullets =
                    innerConstraints.maxHeight < 112 ? compactBullets : bullets;

                return SingleChildScrollView(
                  physics: const NeverScrollableScrollPhysics(),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: innerConstraints.maxHeight,
                    ),
                    child: SizedBox(
                      width: innerConstraints.maxWidth,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            l10n.voiceGuideTitle,
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: PlanFlowColors.primary,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          ...visibleBullets.map(
                            (line) => Text(
                              '• $line',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: PlanFlowColors.textSecondary,
                                height: 1.22,
                              ),
                            ),
                          ),
                          Text(
                            l10n.voiceGuideFooter,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: PlanFlowColors.primary,
                              height: 1.15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (isKorean)
                            Text(
                              'AI와 편하게 대화도 가능합니다',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: PlanFlowColors.primary,
                                height: 1.15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

class _ListeningGuide extends StatelessWidget {
  const _ListeningGuide({
    required this.isListening,
    required this.restartCount,
  });

  final bool isListening;
  final int restartCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = appL10n(context);
    return Card(
      elevation: 0,
      color: PlanFlowColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: PlanFlowColors.primaryFaint, width: 0.5),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Text(
          isListening
              ? restartCount == 0
                  ? l10n.voiceListenActive
                  : l10n.voiceListenRestarted(restartCount)
              : l10n.voiceListenIdle,
          style: theme.textTheme.bodySmall?.copyWith(
            color: PlanFlowColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _VoiceTranscriptSection extends StatelessWidget {
  const _VoiceTranscriptSection({
    required this.isListening,
    required this.recognizedText,
    required this.controller,
    required this.focusNode,
    required this.onTapTranscript,
    required this.onManualSubmit,
    this.highlighted = false,
  });

  final bool isListening;
  final String? recognizedText;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onTapTranscript;
  final VoidCallback onManualSubmit;

  /// The real-UI guide highlights the transcript field so the user knows
  /// where the recognized text can be corrected by hand.
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = appL10n(context);

    return Card(
      elevation: highlighted ? 8 : 0,
      shadowColor: PlanFlowColors.primary.withValues(alpha: 0.45),
      color: PlanFlowColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(
          color: highlighted
              ? PlanFlowColors.primary
              : PlanFlowColors.primaryFaint,
          width: highlighted ? 2 : 0.5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.voiceTranscriptTitle,
              style: theme.textTheme.titleSmall?.copyWith(
                color: PlanFlowColors.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: controller,
              focusNode: focusNode,
              maxLines: 4,
              minLines: 2,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(hintText: l10n.voiceInputHint),
              onTap: onTapTranscript,
              onSubmitted: (_) {
                FocusScope.of(context).unfocus();
                onManualSubmit();
              },
            ),
            if (recognizedText != null) ...[
              const SizedBox(height: 6),
              Text(
                isListening
                    ? l10n.voiceListeningContinue
                    : l10n.voiceCheckRecognized,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: PlanFlowColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _VoicePrimaryButton extends StatelessWidget {
  const _VoicePrimaryButton({
    required this.isListening,
    required this.hasText,
    required this.onTapStart,
    required this.onTapFinish,
    required this.onManualSubmit,
    this.highlighted = false,
  });

  final bool isListening;
  final bool hasText;
  final VoidCallback onTapStart;
  final VoidCallback onTapFinish;
  final VoidCallback onManualSubmit;

  /// The real-UI guide highlights the microphone button: it is the control
  /// that actually starts speech recognition.
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final l10n = appL10n(context);
    final voiceLabel = isListening
        ? l10n.voiceDone
        : hasText
            ? '음성으로 다시 입력하기'
            : l10n.voicePrimaryStart;
    final voiceButton = GuidedAnchor(
      id: 'voice.start',
      registry: realUiGuideAnchorRegistry,
      child: FilledButton.icon(
      key: const ValueKey('voice-primary-button'),
      onPressed: isListening ? onTapFinish : onTapStart,
      icon: Icon(isListening ? Icons.check : Icons.mic),
      label: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(voiceLabel),
      ),
      style: isListening
          ? null
          : (highlighted
              ? _highlightedAccentButtonStyle()
              : _tertiaryAccentButtonStyle()),
      ),
    );

    if (isListening) {
      return SizedBox(width: double.infinity, child: voiceButton);
    }

    return Row(
      children: [
        Expanded(child: voiceButton),
        const SizedBox(width: 8),
        Expanded(
          child: GuidedAnchor(
            id: 'voice.submit',
            registry: realUiGuideAnchorRegistry,
            child: FilledButton.icon(
            key: const ValueKey('voice-input-confirm-current-text-button'),
            onPressed: hasText ? onManualSubmit : null,
            icon: const Icon(Icons.check_circle_outline),
            label: const FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('현재 내용으로 입력'),
            ),
            ),
          ),
        ),
      ],
    );
  }

  ButtonStyle _highlightedAccentButtonStyle() {
    return FilledButton.styleFrom(
      backgroundColor: PlanFlowColors.tertiaryAccent,
      foregroundColor: Colors.white,
      disabledBackgroundColor:
          PlanFlowColors.tertiaryAccent.withValues(alpha: 0.42),
      disabledForegroundColor: Colors.white.withValues(alpha: 0.88),
      side: const BorderSide(color: PlanFlowColors.primary, width: 2.5),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
    );
  }

  ButtonStyle _tertiaryAccentButtonStyle() {
    return FilledButton.styleFrom(
      backgroundColor: PlanFlowColors.tertiaryAccent,
      foregroundColor: Colors.white,
      disabledBackgroundColor:
          PlanFlowColors.tertiaryAccent.withValues(alpha: 0.42),
      disabledForegroundColor: Colors.white.withValues(alpha: 0.88),
      side: const BorderSide(color: PlanFlowColors.tertiaryAccent),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
    );
  }
}

class _VoiceActionButtons extends StatelessWidget {
  const _VoiceActionButtons({
    required this.isListening,
    required this.hasText,
    required this.onCancel,
    required this.onUndo,
    required this.onClear,
    required this.onManualSubmit,
  });

  final bool isListening;
  final bool hasText;
  final VoidCallback onCancel;
  final VoidCallback onUndo;
  final VoidCallback onClear;
  final VoidCallback onManualSubmit;

  @override
  Widget build(BuildContext context) {
    final l10n = appL10n(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final compactLabels = constraints.maxWidth < 380 || isListening;
        return Row(
          children: [
            Expanded(
              child: _VoiceActionButton(
                label: compactLabels
                    ? l10n.voiceClearAllCompact
                    : l10n.voiceClearAll,
                onPressed: hasText ? onClear : null,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _VoiceActionButton(
                label: compactLabels
                    ? l10n.voiceDeleteLastCompact
                    : l10n.voiceDeleteLast,
                onPressed: hasText ? onUndo : null,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _VoiceActionButton(
                label: compactLabels
                    ? l10n.voiceManualInputCompact
                    : l10n.voiceManualInput,
                onPressed: hasText ? onManualSubmit : null,
              ),
            ),
            if (isListening) ...[
              const SizedBox(width: 6),
              SizedBox.square(
                dimension: 40,
                child: IconButton.outlined(
                  tooltip: l10n.voiceCancelTooltip,
                  onPressed: onCancel,
                  icon: const Icon(Icons.close, size: 20),
                  padding: EdgeInsets.zero,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _VoiceActionButton extends StatelessWidget {
  const _VoiceActionButton({
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 40),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          label,
          maxLines: 1,
          softWrap: false,
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: PlanFlowColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: PlanFlowColors.primaryFaint, width: 0.5),
      ),
      child: Text(
        message,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: PlanFlowColors.textSecondary,
        ),
      ),
    );
  }
}

class _VoiceBottomControls extends StatelessWidget {
  const _VoiceBottomControls({
    required this.isListening,
    required this.hasText,
    required this.statusMessage,
    required this.onCancel,
    required this.onUndo,
    required this.onClear,
    required this.onManualSubmit,
    required this.onHome,
    required this.onCalendar,
    required this.onSettings,
  });

  final bool isListening;
  final bool hasText;
  final String? statusMessage;
  final VoidCallback onCancel;
  final VoidCallback onUndo;
  final VoidCallback onClear;
  final VoidCallback onManualSubmit;
  final VoidCallback onHome;
  final VoidCallback onCalendar;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final bottomInset =
        mediaQuery.viewInsets.bottom > 0 ? 8.0 : mediaQuery.viewPadding.bottom;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: 3,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppConstants.defaultPadding,
                8,
                AppConstants.defaultPadding,
                6,
              ),
              child: _VoiceActionButtons(
                isListening: isListening,
                hasText: hasText,
                onCancel: onCancel,
                onUndo: onUndo,
                onClear: onClear,
                onManualSubmit: onManualSubmit,
              ),
            ),
            if (statusMessage != null)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  AppConstants.defaultPadding,
                  0,
                  AppConstants.defaultPadding,
                  bottomInset > 0 ? 2 : 8,
                ),
                child: _StatusBanner(message: statusMessage!),
              ),
            _VoiceBottomNavigation(
              onHome: onHome,
              onCalendar: onCalendar,
              onSettings: onSettings,
            ),
          ],
        ),
      ),
    );
  }
}

class _VoiceBottomNavigation extends StatelessWidget {
  const _VoiceBottomNavigation({
    required this.onHome,
    required this.onCalendar,
    required this.onSettings,
  });

  final VoidCallback onHome;
  final VoidCallback onCalendar;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final l10n = appL10n(context);
    return NavigationBar(
      selectedIndex: 0,
      onDestinationSelected: (index) {
        switch (index) {
          case 0:
            onHome();
            break;
          case 1:
            onCalendar();
            break;
          case 2:
            onSettings();
            break;
        }
      },
      destinations: [
        NavigationDestination(
          key: const ValueKey('voice-bottom-home-tab'),
          icon: const Icon(Icons.home_outlined),
          selectedIcon: const Icon(Icons.home),
          label: l10n.homeTab,
        ),
        NavigationDestination(
          key: const ValueKey('voice-bottom-calendar-tab'),
          icon: const Icon(Icons.calendar_month_outlined),
          selectedIcon: const Icon(Icons.calendar_month),
          label: l10n.calendarTab,
        ),
        NavigationDestination(
          key: const ValueKey('voice-bottom-settings-tab'),
          icon: const Icon(Icons.settings_outlined),
          selectedIcon: const Icon(Icons.settings),
          label: l10n.settingsTab,
        ),
      ],
    );
  }
}
