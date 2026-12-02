import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:planflow/core/constants.dart';
import 'package:planflow/core/env.dart';
import 'package:planflow/data/models/user_settings_model.dart';
import 'package:planflow/data/repositories/settings_repository.dart';
import 'package:planflow/screens/voice/voice_input_screen.dart';
import 'package:planflow/services/stt_service.dart';
import 'package:planflow/services/voice_conversation_ad_gate.dart';
import 'package:planflow/services/voice_conversation_entitlement.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _firstWidgetEntry = '/voice?autoStart=1&wl=first';
const _secondWidgetEntry = '/voice?autoStart=1&wl=second';
const _firstListenStarted = Duration(milliseconds: 600);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('widget relaunch waits for previous recording cancellation',
      (tester) async {
    final stt = _RecordingStt();
    final router = await _mountVoiceRoute(tester, stt, _firstWidgetEntry);
    try {
      await tester.pump(_firstListenStarted);
      expect(stt.calls, ['listen']);

      unawaited(router.pushReplacement<void>(_secondWidgetEntry));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      final callsWhileCancelling = List<String>.of(stt.calls);
      stt.releaseFirstCancel();
      await tester.pump();

      expect(callsWhileCancelling, ['listen', 'cancel']);
      expect(stt.calls, ['listen', 'cancel', 'cancelled', 'listen']);
    } finally {
      await _unmountVoiceRoute(tester, stt);
    }
  });

  testWidgets('late cancel automatically starts the widget recording on settle',
      (tester) async {
    final stt = _RecordingStt();
    final router = await _mountVoiceRoute(tester, stt, _firstWidgetEntry);
    try {
      await tester.pump(_firstListenStarted);
      expect(stt.calls, ['listen']);

      unawaited(router.pushReplacement<void>(_secondWidgetEntry));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1499));
      expect(stt.calls, ['listen', 'cancel']);
      final preparingMessage = find.text('준비 중이에요. 잠시만 기다려 주세요.');
      expect(preparingMessage, findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      final callsAtDeadline = List<String>.of(stt.calls);
      final messageAtDeadline = preparingMessage.evaluate().length;
      stt.releaseFirstCancel();
      await tester.pump();
      expect(stt.clearedListens, [1]);
      expect(callsAtDeadline, ['listen', 'cancel']);
      expect(messageAtDeadline, 1);
      expect(stt.calls, ['listen', 'cancel', 'cancelled', 'listen']);
      expect(stt.hasActiveListen, isTrue);
    } finally {
      await _unmountVoiceRoute(tester, stt);
    }
  });

  testWidgets(
      'widget recording resumes once when cleanup finishes in the background',
      (tester) async {
    final stt = _RecordingStt();
    final binding = tester.binding;
    void resume() {
      if (binding.lifecycleState == AppLifecycleState.paused) {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      }
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }

    resume();
    final router = await _mountVoiceRoute(tester, stt, _firstWidgetEntry);
    try {
      await tester.pump(_firstListenStarted);
      expect(stt.calls, ['listen']);

      unawaited(router.pushReplacement<void>(_secondWidgetEntry));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(stt.calls, ['listen', 'cancel']);

      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      stt.releaseFirstCancel();
      await tester.pump(const Duration(seconds: 1));
      expect(stt.calls, ['listen', 'cancel', 'cancelled']);
      expect(stt.clearedListens, [1]);

      resume();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();

      expect(stt.calls, ['listen', 'cancel', 'cancelled', 'listen']);
      expect(stt.hasActiveListen, isTrue);
    } finally {
      resume();
      await _unmountVoiceRoute(tester, stt);
    }
  });

  testWidgets(
      'widget recording waits for a completed screen to finish stopping',
      (tester) async {
    final stt = _RecordingStt();
    final router = await _mountVoiceRoute(tester, stt, _firstWidgetEntry);
    try {
      await tester.pump(_firstListenStarted);
      expect(stt.calls, ['listen']);
      await tester.tap(find.byKey(const ValueKey('voice-primary-button')));
      await tester.pump();
      expect(stt.calls, ['listen', 'stop']);

      // Let any route-exit cancellation finish; the Done stop is still live.
      stt.releaseFirstCancel();
      unawaited(router.pushReplacement<void>(_secondWidgetEntry));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1500));
      final listenCountWhileStopping =
          stt.calls.where((call) => call == 'listen').length;

      stt.releaseFirstStop();
      await tester.pump();

      expect(listenCountWhileStopping, 1);
      expect(stt.calls,
          ['listen', 'stop', 'cancel', 'cancelled', 'stopped', 'listen']);
      expect(stt.clearedListens, [1]);
      expect(stt.hasActiveListen, isTrue);
    } finally {
      await _unmountVoiceRoute(tester, stt);
    }
  });

  testWidgets('widget recording cannot overlap a pending native listen start',
      (tester) async {
    final stt = _RecordingStt(delayFirstStart: true);
    final router = await _mountVoiceRoute(tester, stt, _firstWidgetEntry);
    try {
      await tester.pump(_firstListenStarted);
      expect(stt.calls, ['listen']);
      expect(stt.hasActiveListen, isFalse);

      stt.releaseFirstCancel();
      unawaited(router.pushReplacement<void>(_secondWidgetEntry));
      await tester.pump();
      final preparingMessage = find.text('준비 중이에요. 잠시만 기다려 주세요.');
      await tester.pump(const Duration(milliseconds: 1499));
      expect(preparingMessage, findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      final callsBeforeReady = List<String>.of(stt.calls);
      final messageAtDeadline = preparingMessage.evaluate().length;

      stt.releaseFirstStart();
      await tester.pump();
      await tester.pump();

      expect(callsBeforeReady, ['listen', 'cancel', 'cancelled']);
      expect(messageAtDeadline, 1);
      expect(stt.calls, [
        'listen',
        'cancel',
        'cancelled',
        'ready',
        'cancel',
        'cancelled',
        'listen'
      ]);
      expect(stt.clearedListens, [1]);
      expect(stt.hasActiveListen, isTrue);
    } finally {
      await _unmountVoiceRoute(tester, stt);
    }
  });

  testWidgets('an outgoing query approval cannot stop the new widget recording',
      (tester) async {
    final gate = _DelayedQueryGate();
    VoiceConversationAdGate.instance.delegateForTest = gate;
    addTearDown(() => VoiceConversationAdGate.instance.delegateForTest = null);
    final stt = _RecordingStt();
    final router = await _mountVoiceRoute(tester, stt, _firstWidgetEntry);
    try {
      stt.releaseFirstStop();
      stt.releaseFirstCancel();
      await tester.pump(_firstListenStarted);
      stt.emitPartial('내일 일정 보여줘');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('voice-primary-button')));
      await tester.pump();
      expect(gate.entered, isTrue);

      // Keep the first screen mounted beneath the new widget route.
      unawaited(router.push<void>(_secondWidgetEntry));
      await tester.pump();
      await tester.pump(_firstListenStarted);
      expect(stt.hasActiveListen, isTrue);
      expect(stt.calls.where((call) => call == 'listen'), hasLength(2));
      final callsBeforeApproval = List<String>.of(stt.calls);

      gate.release();
      await tester.pump();
      await tester.pump();

      expect(stt.calls, callsBeforeApproval);
      expect(stt.clearedListens, [1]);
      expect(stt.hasActiveListen, isTrue);
      expect(find.text('Test conversation'), findsNothing);
    } finally {
      gate.release();
      await _unmountVoiceRoute(tester, stt);
    }
  });

  testWidgets('append waits for cleanup and preserves the existing transcript',
      (tester) async {
    final stt = _RecordingStt();
    final router = await _mountVoiceRoute(tester, stt, _firstWidgetEntry);
    try {
      await tester.pump(_firstListenStarted);
      unawaited(router.pushReplacement<void>(_secondWidgetEntry));
      await tester.pump();
      final input = find.byType(TextField);
      await tester.enterText(input, '내일 오후 3시');
      await tester.tap(find.byKey(const ValueKey('voice-primary-button')));
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('voice-append-existing-text-button')));
      await tester.pumpAndSettle();
      expect(stt.calls, ['listen', 'cancel']);
      expect(tester.widget<TextField>(input).controller!.text, '내일 오후 3시');

      stt.releaseFirstCancel();
      await tester.pump();
      await tester.pump();

      expect(stt.calls, ['listen', 'cancel', 'cancelled', 'listen']);
      expect(stt.clearedListens, [1]);
      expect(stt.hasActiveListen, isTrue);
      stt.emitPartial('정장집 방문');
      await tester.pump();
      expect(
          tester.widget<TextField>(input).controller!.text, '내일 오후 3시 정장집 방문');
    } finally {
      await _unmountVoiceRoute(tester, stt);
    }
  });

  group('signed-in user with voiceAutoStart disabled', () {
    setUpAll(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      await Supabase.initialize(
        url: 'https://planflow-voice-widget.invalid',
        anonKey: 'local-test-fixture',
        httpClient: MockClient((request) async =>
            http.Response('Network forbidden in voice widget test', 403)),
        authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: EmptyLocalStorage(),
        ),
        debug: false,
      );
      final expiry =
          DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch ~/
              1000;
      final payload = base64Url
          .encode(utf8.encode(jsonEncode({'exp': expiry})))
          .replaceAll('=', '');
      await Supabase.instance.client.auth.recoverSession(jsonEncode({
        'access_token': 'eyJhbGciOiJub25lIn0.$payload.test',
        'refresh_token': 'local-test-fixture',
        'token_type': 'bearer',
        'expires_in': 86400,
        'user': {'id': 'voice-test-user', 'aud': 'authenticated'},
      }));
    });

    tearDownAll(() async {
      AppEnv.resetSupabaseInitializationState();
      await Supabase.instance.dispose();
    });

    testWidgets('explicit autoStart=1&wl still starts listening',
        (tester) async {
      AppEnv.markSupabaseInitialized();
      addTearDown(AppEnv.resetSupabaseInitializationState);
      final settings = _VoiceAutoStartDisabledSettings();
      final normalEntryStt = _RecordingStt();
      await _mountVoiceRoute(
        tester,
        normalEntryStt,
        AppRoutes.voice,
        settings: settings,
      );
      try {
        await tester.pump(const Duration(milliseconds: 700));
        expect(settings.fetchCount, 1);
        expect(normalEntryStt.calls, isEmpty);
      } finally {
        await _unmountVoiceRoute(tester, normalEntryStt);
      }

      final widgetEntryStt = _RecordingStt();
      await _mountVoiceRoute(
        tester,
        widgetEntryStt,
        _firstWidgetEntry,
        settings: settings,
      );
      try {
        await tester.pump(_firstListenStarted);
        expect(widgetEntryStt.calls, ['listen']);
        expect(settings.fetchCount, 1);
      } finally {
        await _unmountVoiceRoute(tester, widgetEntryStt);
      }
    });
  });
}

Future<void> _unmountVoiceRoute(WidgetTester tester, _RecordingStt stt) async {
  stt.releaseFirstStart();
  stt.releaseFirstCancel();
  stt.releaseFirstStop();
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

Future<GoRouter> _mountVoiceRoute(
  WidgetTester tester,
  _RecordingStt stt,
  String entry, {
  SettingsRepository? settings,
}) async {
  final router = GoRouter(
    initialLocation: entry,
    routes: [
      GoRoute(
        path: AppRoutes.voice,
        pageBuilder: (context, state) => NoTransitionPage<void>(
          key: state.pageKey,
          child: VoiceInputScreen(
            sttService: stt,
            settingsRepository: settings,
            userIdOverride: 'local-voice-widget-test',
            autoStartOverride:
                state.uri.queryParameters['autoStart'] == '1' ? true : null,
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.voiceConversation,
        builder: (context, state) => const Text('Test conversation'),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  return router;
}

class _RecordingStt extends SttService {
  _RecordingStt({this.delayFirstStart = false});

  final bool delayFirstStart;
  final calls = <String>[];
  final clearedListens = <int>[];
  final _firstCancellation = Completer<void>();
  final _firstStop = Completer<void>();
  final _firstStart = Completer<void>();
  Completer<SttListenResult>? _active;
  ValueChanged<String>? _onPartialResult;
  int? _activeListenNumber;
  int _listenNumber = 0;
  bool _didCancel = false;

  bool get hasActiveListen => _active != null;

  void releaseFirstCancel() {
    if (!_firstCancellation.isCompleted) _firstCancellation.complete();
  }

  void releaseFirstStop() {
    if (!_firstStop.isCompleted) _firstStop.complete();
  }

  void releaseFirstStart() {
    if (!_firstStart.isCompleted) _firstStart.complete();
  }

  void emitPartial(String text) => _onPartialResult?.call(text);

  @override
  Future<void> warmUp() async {}

  @override
  Future<SttListenResult> listen({
    ValueChanged<String>? onPartialResult,
    ValueChanged<int>? onRestart,
    ValueChanged<SttNativeStatusEvent>? onStatus,
    SttListenMode mode = SttListenMode.dictation,
  }) async {
    calls.add('listen');
    final number = ++_listenNumber;
    if (delayFirstStart && number == 1) {
      await _firstStart.future;
      calls.add('ready');
    }
    final active = Completer<SttListenResult>();
    _active = active;
    _activeListenNumber = number;
    _onPartialResult = onPartialResult;
    onStatus?.call(const SttNativeStatusEvent(status: SttNativeStatus.ready));
    return active.future;
  }

  @override
  Future<void> cancelActiveListen() async {
    calls.add('cancel');
    if (!_didCancel) {
      _didCancel = true;
      await _firstCancellation.future;
    }
    _completeSharedListen('cancelled');
  }

  @override
  Future<void> stopActiveListen() async {
    calls.add('stop');
    await _firstStop.future;
    _completeSharedListen('stopped');
  }

  void _completeSharedListen(String completion) {
    // The service clears whichever shared handler exists when native cleanup
    // returns. If a new listen slipped in, it loses that handler too.
    final active = _active;
    _active = null;
    _onPartialResult = null;
    if (active != null && !active.isCompleted) {
      clearedListens.add(_activeListenNumber!);
      active.complete(SttListenResult.failure(
        failure: SttListenFailure.unavailable,
        message: 'Ended in test',
      ));
    }
    _activeListenNumber = null;
    calls.add(completion);
  }
}

class _DelayedQueryGate implements VoiceConversationAdGateDelegate {
  final _approval = Completer<void>();
  bool entered = false;

  void release() {
    if (!_approval.isCompleted) _approval.complete();
  }

  @override
  Future<int?> getRemainingFreeTrialCount(String userId) async => null;

  @override
  Future<int?> useFreeTrial(String userId) async => null;

  @override
  Future<void> tryEnter({
    required BuildContext context,
    required String userId,
    required void Function(VoiceConversationEntryGrant grant) onEnterAllowed,
    required VoiceConversationAdGate gate,
  }) async {
    entered = true;
    await _approval.future;
    onEnterAllowed(const VoiceConversationEntryGrant(
      sessionId: 'local-delayed-approval',
      source: EntitlementSource.remoteDisabled,
      initialRemainingAtGate: 0,
      dailyRemainingAtGate: 0,
    ));
  }
}

class _VoiceAutoStartDisabledSettings extends SettingsRepository {
  int fetchCount = 0;

  @override
  Future<UserSettingsModel?> fetchSettings(String userId) async {
    fetchCount++;
    return UserSettingsModel(
      id: 'voice-settings',
      userId: userId,
      voiceAutoStart: false,
    );
  }

  @override
  Future<UserSettingsModel> upsertSettings(UserSettingsModel settings) async =>
      throw UnsupportedError('Voice settings are read only in this test');
}
