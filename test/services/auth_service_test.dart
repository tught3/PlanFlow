import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:planflow/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AuthService departure preflight cleanup', () {
    const firstKey = 'departure_alarm:preflight:first:departure';
    const secondKey = 'departure_alarm:preflight:second:departure';
    late SupabaseClient client;
    late AuthService service;
    late SharedPreferences prefs;

    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      FlutterLocalNotificationsPlatform.instance =
          IOSFlutterLocalNotificationsPlugin();
      const channel =
          MethodChannel('dexterous.com/flutter/local_notifications');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        return call.method == 'initialize' ? true : null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
      });
      SharedPreferences.setMockInitialValues({
        firstKey: _preflight('first', 'first-user'),
        secondKey: _preflight('second', 'second-user'),
      });
      prefs = await SharedPreferences.getInstance();
      client = SupabaseClient(
        'https://planflow-fixture.test.invalid',
        'local-fixture-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          if (request.url.queryParameters['grant_type'] == 'refresh_token') {
            return http.Response(
              '{"code":"refresh_token_not_found","msg":"Refresh token expired"}',
              400,
              headers: {'content-type': 'application/json'},
            );
          }
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final userId = (body['email'] as String).split('@').first;
          return http.Response(
            _session(userId),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.dispose);
      service = AuthService(client: client);
    });

    StreamIterator<AuthState> observeAuth() {
      final events = StreamIterator(service.authStateChanges);
      addTearDown(events.cancel);
      return events;
    }

    Future<void> signIn(String userId) => client.auth.signInWithPassword(
          email: '$userId@example.test',
          password: 'fixture-password',
        );

    test('SDK sign-out on refresh token expiry removes the previous snapshot',
        () async {
      await signIn('first-user');
      final events = observeAuth();
      expect(await events.moveNext(), isTrue);
      expect(events.current.session?.user.id, 'first-user');
      final next = events.moveNext();
      await expectLater(
          client.auth.refreshSession(), throwsA(isA<AuthException>()));
      expect(await next.timeout(const Duration(seconds: 3)), isTrue);
      expect(events.current.event, AuthChangeEvent.signedOut);
      expect(prefs.containsKey(firstKey), isFalse);
      expect(prefs.containsKey(secondKey), isTrue);
    });

    test('switching active accounts removes only the previous snapshot',
        () async {
      await signIn('first-user');
      final events = observeAuth();
      expect(await events.moveNext(), isTrue);
      expect(events.current.session?.user.id, 'first-user');
      final next = events.moveNext();
      await signIn('second-user');
      expect(await next, isTrue);
      expect(events.current.session?.user.id, 'second-user');
      expect(prefs.containsKey(firstKey), isFalse);
      expect(prefs.containsKey(secondKey), isTrue);
    });

    test('sessionless startup and same-account sign-in keep snapshots',
        () async {
      final events = observeAuth();
      final initial = events.moveNext();
      await client.auth.signOut(scope: SignOutScope.local);
      expect(await initial, isTrue);
      expect(events.current.session, isNull);
      expect(prefs.containsKey(firstKey), isTrue);

      for (var login = 0; login < 2; login++) {
        final next = events.moveNext();
        await signIn('first-user');
        expect(await next, isTrue);
        expect(events.current.session?.user.id, 'first-user');
        expect(prefs.containsKey(firstKey), isTrue);
        expect(prefs.containsKey(secondKey), isTrue);
      }
    });
  });

  group('AuthService OAuth scopes', () {
    test('Kakao login does not request unconfigured account_email scope', () {
      final scopes = AuthService.oauthScopesFor(PlanFlowOAuthProvider.kakao);

      expect(scopes, isNotNull);
      expect(scopes, isNot(contains('account_email')));
      expect(scopes, contains('openid'));
      expect(scopes, contains('profile_nickname'));
    });

    test('Naver login keeps the email scope for custom provider userinfo', () {
      expect(
        AuthService.oauthScopesFor(PlanFlowOAuthProvider.naver),
        'email',
      );
    });

    test('Naver calendar connection requests calendar consent scope', () {
      expect(
        AuthService.oauthScopesFor(
          PlanFlowOAuthProvider.naver,
          forCalendar: true,
        ),
        'email,calendar',
      );
    });

    test('Naver recheck uses reprompt without changing normal login', () {
      expect(
        AuthService.oauthQueryParamsFor(PlanFlowOAuthProvider.naver),
        isNull,
      );
      expect(
        AuthService.oauthQueryParamsFor(
          PlanFlowOAuthProvider.naver,
          forceConsent: true,
        ),
        const <String, String>{'auth_type': 'reprompt'},
      );
      expect(
        AuthService.oauthQueryParamsFor(
          PlanFlowOAuthProvider.kakao,
          forceConsent: true,
        ),
        isNull,
      );
    });

    test('Apple login uses the native Supabase Apple provider contract', () {
      expect(AuthService.oauthScopesFor(PlanFlowOAuthProvider.apple), isNull);
      expect(
        AuthService.oauthQueryParamsFor(PlanFlowOAuthProvider.apple),
        isNull,
      );
    });
  });
}

String _preflight(String eventId, String userId) => jsonEncode({
      'id': eventId,
      'user_id': userId,
      'title': 'Departure',
      'start_at': '2026-12-30T12:00:00Z',
      'departure_at': '2026-12-30T11:00:00Z',
      'safety_margin_micros': 0,
      'travel_mode': 'transit',
    });

String _session(String userId) {
  final expiresAt =
      DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch ~/
          1000;
  final claims = base64Url
      .encode(utf8.encode(jsonEncode({'exp': expiresAt, 'sub': userId})))
      .replaceAll('=', '');
  return jsonEncode({
    'access_token': 'eyJhbGciOiJub25lIn0.$claims.fixture',
    'refresh_token': 'fixture-refresh',
    'token_type': 'bearer',
    'expires_in': 86400,
    'user': {'id': userId, 'aud': 'authenticated'},
  });
}
