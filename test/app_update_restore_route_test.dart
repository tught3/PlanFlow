import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:planflow/app.dart';
import 'package:planflow/core/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _routeKey = 'startup:update_restore_route';
const _savedAtKey = 'startup:update_restore_route_saved_at';
const _calendar = '/calendar?date=2026-11-30';
final _now = DateTime.utc(2026, 11, 30, 3);

class _RestorePreferences extends InMemorySharedPreferencesStore {
  _RestorePreferences() : super.empty();

  void Function()? onRouteRemoval;

  @override
  Future<bool> remove(String key) async {
    if (key == 'flutter.$_routeKey') {
      // A widget or launcher can arrive while the platform deletion is pending.
      await Future<void>.value();
      onRouteRemoval?.call();
    }
    return super.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('sanitizeUpdateRestoreRoute', () {
    test('drops launch parameters and private URL data, preserving repeats',
        () {
      final route = sanitizeUpdateRestoreRoute(
        '$_calendar&openSheet=0&filter=personal&filter=group%20calendar'
        '&wl=warm-1&pf_launch=process-1&autoStart=1&autostart=true'
        '&access_token=sample&refresh_token=sample&code=sample#fragment',
      );

      expect(route, isNotNull);
      final uri = Uri.parse(route!);
      expect(uri.path, '/calendar');
      expect(uri.queryParametersAll, {
        'date': ['2026-11-30'],
        'openSheet': ['0'],
        'filter': ['personal', 'group calendar'],
      });
      expect(uri.hasFragment, isFalse);
    });

    test('excludes every voice route even without auto-start parameters', () {
      for (final route in const [
        '/voice',
        '/voice?autoStart=1&wl=sample',
        '/voice/launcher',
        '/voice/conversation',
        '/voice/action',
        '/voice/confirm',
      ]) {
        expect(sanitizeUpdateRestoreRoute(route), isNull, reason: route);
      }
    });

    test('excludes startup gates and external or authority-relative URLs', () {
      for (final route in const [
        '/',
        '/login?sample=1',
        '/permission-onboarding',
        '/reset-password',
        'planflow://auth-callback?code=sample',
        'https://example.test/calendar',
        '//example.test/calendar',
      ]) {
        expect(sanitizeUpdateRestoreRoute(route), isNull, reason: route);
      }
    });
  });

  group('shouldApplyUpdateRestoreRoute', () {
    bool shouldApply(DateTime? savedAt, {bool hasExplicitLaunch = false}) =>
        shouldApplyUpdateRestoreRoute(
          route: _calendar,
          savedAt: savedAt,
          now: _now,
          hasExplicitLaunch: hasExplicitLaunch,
        );

    test('applies through 30 minutes and rejects a route one millisecond older',
        () {
      final boundary = _now.subtract(const Duration(minutes: 30));
      expect(shouldApply(boundary), isTrue);
      expect(
        shouldApply(boundary.subtract(const Duration(milliseconds: 1))),
        isFalse,
      );
    });

    test('allows an eligible legacy route when no explicit launch occurred',
        () {
      expect(shouldApply(null), isTrue);
    });

    test('an explicit launch wins over fresh and legacy restore routes', () {
      expect(shouldApply(_now, hasExplicitLaunch: true), isFalse);
      expect(shouldApply(null, hasExplicitLaunch: true), isFalse);
    });
  });

  group('takePendingUpdateRestoreRoute', () {
    late SharedPreferencesStorePlatform previousPlatform;
    late _RestorePreferences platform;
    late SharedPreferences preferences;

    setUp(() async {
      previousPlatform = SharedPreferencesStorePlatform.instance;
      SharedPreferences.resetStatic();
      platform = _RestorePreferences();
      SharedPreferencesStorePlatform.instance = platform;
      preferences = await SharedPreferences.getInstance();
    });

    tearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = previousPlatform;
    });

    Future<String?> take({bool Function()? hasExplicitLaunch}) =>
        takePendingUpdateRestoreRoute(
          preferences: preferences,
          now: _now,
          hasExplicitLaunch: hasExplicitLaunch ?? () => false,
        );

    test('consumes a legacy route once and removes it from the platform store',
        () async {
      await preferences.setString(_routeKey, '$_calendar&wl=old');

      expect(await take(), _calendar);
      await preferences.reload();
      expect(preferences.containsKey(_routeKey), isFalse);
      expect(await take(), isNull);
    });

    test('deletes both keys for an expired route without returning it',
        () async {
      await preferences.setString(_routeKey, _calendar);
      await preferences.setInt(
        _savedAtKey,
        _now.subtract(const Duration(minutes: 31)).millisecondsSinceEpoch,
      );

      expect(await take(), isNull);
      await preferences.reload();
      expect(preferences.containsKey(_routeKey), isFalse);
      expect(preferences.containsKey(_savedAtKey), isFalse);
    });

    test('deletes an otherwise eligible route after an explicit launch',
        () async {
      await preferences.setString(_routeKey, _calendar);
      await preferences.setInt(_savedAtKey, _now.millisecondsSinceEpoch);

      expect(await take(hasExplicitLaunch: () => true), isNull);
      await preferences.reload();
      expect(preferences.containsKey(_routeKey), isFalse);
      expect(preferences.containsKey(_savedAtKey), isFalse);
    });

    test('an explicit launch during preference deletion wins the race',
        () async {
      await preferences.setString(_routeKey, _calendar);
      await preferences.setInt(_savedAtKey, _now.millisecondsSinceEpoch);
      var launchEpoch = 0;
      platform.onRouteRemoval = () => launchEpoch++;

      expect(await take(hasExplicitLaunch: () => launchEpoch != 0), isNull);
      expect(launchEpoch, 1);
      await preferences.reload();
      expect(preferences.containsKey(_routeKey), isFalse);
      expect(preferences.containsKey(_savedAtKey), isFalse);
    });
  });

  for (final freshColdIcon in [true, false]) {
    testWidgets(
      freshColdIcon
          ? 'the Android cold launcher leaves the startup router on Home'
          : 'startup restores an eligible route without a cold launcher entry',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          _routeKey: _calendar,
          _savedAtKey: _now.millisecondsSinceEpoch,
        });
        final prefs = await SharedPreferences.getInstance();
        final router = GoRouter(
          initialLocation: AppRoutes.home,
          routes: [
            GoRoute(
              path: AppRoutes.home,
              builder: (_, __) => const Text('Test Home'),
            ),
            GoRoute(
              path: AppRoutes.calendar,
              builder: (_, __) => const Text('Test Calendar'),
            ),
          ],
        );
        addTearDown(router.dispose);
        const androidSettings = MethodChannel('planflow/android_settings');
        final messenger = tester.binding.defaultBinaryMessenger;
        final coldObservation = Completer<bool>();
        final calls = <String>[];
        messenger.setMockMethodCallHandler(androidSettings, (call) {
          calls.add(call.method);
          return coldObservation.future;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(androidSettings, null),
        );

        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        await tester.pumpAndSettle();
        final restored = restoreUpdateRouteForStartup(
          preferences: prefs,
          now: _now,
          hasExplicitLaunch: () => false,
          canRestore: () => true,
          router: router,
        );
        try {
          await tester.pump();
          expect(calls, ['isFreshColdLauncherEntry']);
          expect(prefs.getString(_routeKey), _calendar);
          expect(find.text('Test Home'), findsOneWidget);

          coldObservation.complete(freshColdIcon);
          await tester.pumpAndSettle();
          expect(await restored, !freshColdIcon);
          expect(
            currentAppRouterLocation(router).toString(),
            freshColdIcon ? AppRoutes.home : _calendar,
          );
          expect(
            find.text(freshColdIcon ? 'Test Home' : 'Test Calendar'),
            findsOneWidget,
          );
          await prefs.reload();
          expect(prefs.containsKey(_routeKey), isFalse);
          expect(prefs.containsKey(_savedAtKey), isFalse);
        } finally {
          if (!coldObservation.isCompleted) {
            coldObservation.complete(freshColdIcon);
          }
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );
  }
}
