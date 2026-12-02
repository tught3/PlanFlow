import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:planflow/app.dart'
    show
        LauncherEntrySequenceHandler,
        consumeCurrentHomeWidgetLaunch,
        currentAppRouterLocation,
        resolveAppLauncherEntryAction;
import 'package:planflow/core/constants.dart';
import 'package:planflow/core/home_widget_launch_token.dart';
import 'package:planflow/core/home_widget_route_coordinator.dart';
import 'package:planflow/core/launcher_entry_policy.dart';
import 'package:planflow/core/router.dart';
import 'package:planflow/core/startup_route_gate.dart';
import 'package:planflow/onboarding/real_ui_guide/guide_contract.dart';
import 'package:planflow/providers/auth_provider.dart';
import 'package:planflow/screens/shell_screen.dart';
import 'package:planflow/screens/voice/voice_input_screen.dart';
import 'package:planflow/services/feature_tour_service.dart';
import 'package:planflow/services/guide_quota_adapter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/test_guide_scope.dart';

const _uid = 'launcher-route-user';
const _oldWidgetRoute = '/calendar?date=2026-12-10&openSheet=0&wl=old';
const _voiceRoute = '/voice?autoStart=1';
const _androidSettings = MethodChannel('planflow/android_settings');
const _androidPermissions = MethodChannel('planflow/android_permissions');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://planflow-launcher-entry.invalid',
      anonKey: 'launcher-entry-test-fixture',
      httpClient: MockClient((request) async => http.Response(
            request.method == 'GET' ? '[]' : '{}',
            request.method == 'GET' ? 200 : 403,
            headers: {'content-type': 'application/json'},
          )),
      authOptions: const FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
        autoRefreshToken: false,
        detectSessionInUri: false,
      ),
      debug: false,
    );
  });

  tearDownAll(() => Supabase.instance.dispose());

  setUp(() {
    ShellScreen.resetSessionOnboardingStateForTest();
    SharedPreferences.setMockInitialValues({
      SharedPreferencesFeatureTourStore.completedKey: true,
      'feature_tour_tip_v1:voice': true,
    });
  });

  test('launcher sequence is handled once and a newer sequence is handled', () {
    final handler = LauncherEntrySequenceHandler();
    var homes = 0;
    var cancellations = 0;
    bool apply(int sequence) => handler.apply(
          sequence: sequence,
          resolveAction: () => LauncherEntryAction.goHome,
          cancelWidgetRoute: () => cancellations++,
          goHome: () => homes++,
        );

    expect(apply(1), isTrue);
    expect(apply(1), isFalse);
    expect(homes, 1);
    expect(cancellations, 1);
    expect(apply(2), isTrue);
    expect(homes, 2);
    expect(cancellations, 2);
  });

  testWidgets('cancelOnly launcher entry cancels a pending widget route',
      (tester) async {
    final coordinator = HomeWidgetRouteCoordinator(
      readinessResolver: () => HomeWidgetRouteReadiness.notReady,
      navigate: (_) => fail('pending route must not navigate'),
      currentUri: () => Uri.parse(AppRoutes.home),
      consume: (_) async => fail('pending route must not be consumed'),
    );
    addTearDown(coordinator.dispose);
    final pending = coordinator.submitRoute(_oldWidgetRoute);
    await tester.pump();
    expect(coordinator.hasPendingRoute, isTrue);
    var homes = 0;
    final handled = LauncherEntrySequenceHandler().apply(
      sequence: 1,
      resolveAction: () => LauncherEntryAction.cancelOnly,
      cancelWidgetRoute: coordinator.cancel,
      goHome: () => homes++,
    );
    expect(handled, isTrue);
    expect(coordinator.hasPendingRoute, isFalse);
    expect(await pending, HomeWidgetRouteOutcome.cancelled);
    expect(homes, 0);
  });

  test('new widget tap tokens reach the native consume payload', () async {
    final tracker = HomeWidgetLaunchTracker();
    final sent = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_androidSettings, (call) async {
      if (call.method == 'consumeHomeWidgetLaunch') sent.add(call.arguments);
      return true;
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(_androidSettings, null));
    Future<void> consume(Map<String, String>? arguments) async {
      await _androidSettings.invokeMethod<bool>(
        'consumeHomeWidgetLaunch',
        arguments,
      );
    }

    var sequence = 0;
    for (final token in ['first', 'second']) {
      final launch = tracker.accept(
        Uri.parse('planflow://voice-launcher?pf_launch=$token'),
        isProbe: false,
        now: DateTime.utc(2026, 12, 2),
        resolveRoute: (_) => _voiceRoute,
      );
      expect(launch, isNotNull);
      final submission =
          (sequence: ++sequence, nativeToken: launch!.nativeToken);
      final consumed = await consumeCurrentHomeWidgetLaunch(
        submission: submission,
        currentSequence: sequence,
        consume: consume,
      );
      expect(consumed, isTrue);
    }
    expect(sent, [
      {'launchToken': 'first'},
      {'launchToken': 'second'},
    ]);
    final consumedStale = await consumeCurrentHomeWidgetLaunch(
      submission: (sequence: 1, nativeToken: 'first'),
      currentSequence: 2,
      consume: consume,
    );
    expect(consumedStale, isFalse);
    expect(sent.length, 2, reason: 'a stale submission cannot call native');
  });

  testWidgets('launcher resume cancels a retained widget route before replay',
      (tester) async {
    final app = await _mountRouter(tester);
    try {
      app.widgetRouteReady = false;
      final submitted = app.coordinator.submitRoute(_oldWidgetRoute);
      await tester.pump(const Duration(milliseconds: 150));
      expect(app.coordinator.phase, HomeWidgetRoutePhase.retained);
      expect(app.location.path, AppRoutes.home);

      app.widgetRouteReady = true;
      await _resume(tester, app, launcherSequence: 1);

      expect(app.widgetNavigations, isEmpty,
          reason: 'old widget navigation must not run on an icon entry');
      expect(app.coordinator.hasPendingRoute, isFalse);
      expect(await submitted, HomeWidgetRouteOutcome.cancelled);
      expect(app.location.path, AppRoutes.home);
      expect(_selectedTab(tester), 0);
    } finally {
      await _unmount(tester);
    }
  });

  testWidgets('app icon returns from voice auto-start to Home index zero',
      (tester) async {
    final app = await _mountRouter(tester);
    try {
      app.router.go(_voiceRoute);
      await tester.pumpAndSettle();
      expect(app.location.toString(), _voiceRoute);
      expect(find.byType(VoiceInputScreen), findsOneWidget);

      await _resume(tester, app, launcherSequence: 2);

      expect(app.location.path, AppRoutes.home);
      expect(_selectedTab(tester), 0);
      expect(find.byType(VoiceInputScreen), findsNothing);
    } finally {
      await _unmount(tester);
    }
  });

  testWidgets('app icon resets the tab of the existing Home Shell',
      (tester) async {
    final app = await _mountRouter(tester);
    try {
      final shell = tester.element(find.byType(ShellScreen));
      await _selectCalendarTab(tester);
      expect(app.location.path, AppRoutes.home);
      expect(_selectedTab(tester), 1);

      await _resume(tester, app, launcherSequence: 3);

      expect(app.location.path, AppRoutes.home);
      expect(_selectedTab(tester), 0);
      expect(tester.element(find.byType(ShellScreen)), same(shell));
    } finally {
      await _unmount(tester);
    }
  });

  testWidgets('resume without an icon keeps the current Shell and Calendar tab',
      (tester) async {
    final app = await _mountRouter(tester);
    try {
      app.router.go(_oldWidgetRoute);
      await tester.pumpAndSettle();
      final shell = tester.element(find.byType(ShellScreen));
      expect(_selectedTab(tester), 1);

      await _resume(tester, app);

      expect(app.location.toString(), _oldWidgetRoute);
      expect(_selectedTab(tester), 1);
      expect(tester.element(find.byType(ShellScreen)), same(shell));
      expect(app.resumeWidgetChecks, 1);
    } finally {
      await _unmount(tester);
    }
  });

  for (final run in [GuideRun.active, GuideRun.paused, GuideRun.blocked]) {
    testWidgets('app icon handles a ${run.name} guide', (tester) async {
      final app = await _mountRouter(tester);
      final guide = _BoundGuide(run);
      final guideBinding = GuideQuotaRuntime.bind(guide, uid: _uid);
      try {
        app.router.go(_oldWidgetRoute);
        await tester.pumpAndSettle();
        expect(app.location.toString(), _oldWidgetRoute);
        expect(_selectedTab(tester), 1);

        await _resume(tester, app, launcherSequence: 4);

        final staysOnCalendar = run == GuideRun.active;
        expect(app.location.toString(),
            staysOnCalendar ? _oldWidgetRoute : AppRoutes.home);
        expect(_selectedTab(tester), staysOnCalendar ? 1 : 0);
      } finally {
        GuideQuotaRuntime.unbind(guideBinding);
        guide.state.dispose();
        await _unmount(tester);
      }
    });
  }
}

class _BoundGuide implements GuideCoordinator {
  _BoundGuide(GuideRun run)
      : state = ValueNotifier(GuideSnapshot(
          uid: _uid,
          version: 'real_ui_v1',
          sessionId: 'launcher-test-session',
          revision: 0,
          serverRevision: 0,
          step: GuideStep.savedDetail,
          run: run,
        ));

  @override
  final ValueNotifier<GuideSnapshot> state;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AppHarness {
  _AppHarness(this.auth, this.gate, this.router) {
    coordinator = HomeWidgetRouteCoordinator(
      readinessResolver: () => widgetRouteReady
          ? HomeWidgetRouteReadiness.ready
          : HomeWidgetRouteReadiness.notReady,
      navigate: (route) {
        widgetNavigations.add(route);
        unawaited(router.push<void>(route));
      },
      currentUri: () => location,
      consume: (_) async {},
      readinessTimeout: const Duration(milliseconds: 120),
    );
    lifecycle = AppLifecycleListener(onResume: () => unawaited(onResume()));
  }

  final AuthProvider auth;
  final StartupRouteGate gate;
  final GoRouter router;
  late final HomeWidgetRouteCoordinator coordinator;
  late final AppLifecycleListener lifecycle;
  final widgetNavigations = <String>[];
  bool widgetRouteReady = true;
  int? nextLauncherSequence;
  int sequenceReads = 0;
  int resumeWidgetChecks = 0;

  Uri get location => currentAppRouterLocation(router);

  Future<void> onResume() async {
    final sequence =
        await _androidSettings.invokeMethod<int>('takeLauncherEntry');
    final handled = applyLauncherEntry(
      sequence: sequence,
      cancelWidgetRoute: coordinator.cancel,
      resolveAction: () => resolveAppLauncherEntryAction(
        currentUri: location,
        auth: auth,
        gate: gate,
        updateOverlayActive: false,
      ),
      goHome: () => router.go(AppRoutes.home),
    );
    if (!handled) {
      resumeWidgetChecks++;
      coordinator.kickPendingRoute();
    }
  }

  void dispose() {
    lifecycle.dispose();
    coordinator.dispose();
    router.dispose();
    gate.dispose();
    auth.dispose();
  }
}

Future<_AppHarness> _mountRouter(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(540, 1000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final auth = AuthProvider()..start();
  auth.setUser(_uid);
  final gate = StartupRouteGate()
    ..beginGuideChoice(_uid)
    ..closeGuideChoice(_uid);
  final router = createAppRouter(
    authProviderOverride: auth,
    startupRouteGateOverride: gate,
    featureTourStore: const SharedPreferencesFeatureTourStore(),
    runShellStartupTasks: false,
    runPostTourOnboardingStages: false,
    supabaseReadyOverride: true,
  );
  final harness = _AppHarness(auth, gate, router);
  addTearDown(harness.dispose);

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_androidSettings, (call) async {
    if (call.method != 'takeLauncherEntry') return null;
    harness.sequenceReads++;
    final entry = harness.nextLauncherSequence;
    harness.nextLauncherSequence = null;
    return entry;
  });
  messenger.setMockMethodCallHandler(_androidPermissions, (_) async => false);
  addTearDown(() {
    messenger.setMockMethodCallHandler(_androidSettings, null);
    messenger.setMockMethodCallHandler(_androidPermissions, null);
  });

  await tester.pumpWidget(ProviderScope(
    child: TestGuideScope(
      auth: auth,
      child: MaterialApp.router(routerConfig: router),
    ),
  ));
  await tester.pumpAndSettle();
  expect(harness.location.path, AppRoutes.home);
  expect(gate.requiredSetupCompleteFor(_uid), isTrue);
  expect(_selectedTab(tester), 0);
  return harness;
}

Future<void> _selectCalendarTab(WidgetTester tester) async {
  await tester.tap(find.byType(NavigationDestination).at(1));
  await tester.pumpAndSettle();
}

int _selectedTab(WidgetTester tester) =>
    tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;

Future<void> _resume(
  WidgetTester tester,
  _AppHarness app, {
  int? launcherSequence,
}) async {
  final binding = tester.binding;
  final previousReads = app.sequenceReads;
  binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  app.nextLauncherSequence = launcherSequence;
  binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pump();
  await tester.pumpAndSettle();
  expect(app.sequenceReads, previousReads + 1);
  expect(app.nextLauncherSequence, isNull);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  // Drain the voice route's scheduled auto-start after it has unmounted.
  await tester.pump(const Duration(seconds: 2));
}
