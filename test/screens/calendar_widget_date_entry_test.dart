import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:planflow/app.dart' show currentAppRouterLocation;
import 'package:planflow/core/constants.dart';
import 'package:planflow/core/env.dart';
import 'package:planflow/core/local_time.dart';
import 'package:planflow/core/responsive.dart';
import 'package:planflow/core/router.dart';
import 'package:planflow/core/startup_route_gate.dart';
import 'package:planflow/data/models/event_model.dart';
import 'package:planflow/data/repositories/event_repository.dart';
import 'package:planflow/features/groups/models/calendar_overlay_item.dart';
import 'package:planflow/features/groups/models/group_model.dart';
import 'package:planflow/features/groups/providers/group_calendar_overlay_provider.dart';
import 'package:planflow/providers/auth_provider.dart';
import 'package:planflow/screens/calendar/calendar_screen.dart';
import 'package:planflow/screens/shell_screen.dart';
import 'package:planflow/services/event_prefetch_service.dart';
import 'package:planflow/services/feature_tour_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../support/test_guide_scope.dart';

const _uid = '00000000-0000-4000-8000-000000000001';

DateTime _widgetDay({int monthsAhead = 1}) {
  final now = planflowNow();
  return DateTime(now.year, now.month + monthsAhead, 10);
}

DateTime _eventStart(DateTime day) =>
    planflowLocalDateTimeToUtc(DateTime(day.year, day.month, day.day, 10));

EventModel _personalEvent(String id, DateTime day) {
  final start = _eventStart(day);
  return EventModel(
    id: id,
    userId: _uid,
    title: 'Personal $id',
    startAt: start,
    endAt: start.add(const Duration(hours: 1)),
  );
}

CalendarOverlayItem _groupEvent(String id, DateTime day) {
  final start = _eventStart(day);
  return CalendarOverlayItem(
    id: id,
    type: CalendarOverlayItemType.group,
    title: 'Group $id',
    startAt: start,
    endAt: start.add(const Duration(hours: 1)),
    source: 'group',
    groupId: 'test-group',
    groupName: 'Widget test group',
  );
}

String _calendarRoute(DateTime day, String launchToken) => Uri(
      path: AppRoutes.calendar,
      queryParameters: {
        'date': day.toIso8601String().split('T').first,
        'wl': launchToken,
      },
    ).toString();

DayEventsSheet _sheet(WidgetTester tester) {
  final sheet = find.byType(DayEventsSheet);
  expect(sheet, findsOneWidget, reason: 'The requested day should open a sheet');
  return tester.widget<DayEventsSheet>(sheet);
}

Future<void> _closeSheet(WidgetTester tester) async {
  Navigator.of(tester.element(find.byType(DayEventsSheet))).pop();
  await tester.pumpAndSettle();
  expect(find.byType(DayEventsSheet), findsNothing);
}

void _useSurface(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      SharedPreferencesFeatureTourStore.completedKey: true,
    });
    EventPrefetchService().invalidate();
    ShellScreen.resetSessionOnboardingStateForTest();
  });

  testWidgets('cold date entry shows the same date and lists as a grid tap',
      (tester) async {
    _useSurface(tester, const Size(540, 1000));
    final day = _widgetDay();
    final nextDay = DateTime(day.year, day.month, day.day + 1);
    final events = _EventRepository([
      _personalEvent('requested', day),
      _personalEvent('other-day', nextDay),
    ]);
    final groups = _GroupOverlay([
      _groupEvent('requested-group', day),
      _groupEvent('other-group', nextDay),
    ]);
    addTearDown(groups.dispose);

    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: CalendarScreen(
          initialDate: day,
          eventRepository: events,
          userId: _uid,
          groupCalendarOverlayProvider: groups,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final widgetSheet = _sheet(tester);
    final personalIds = widgetSheet.personalEvents.map((event) => event.id);
    final groupIds = widgetSheet.groupEvents.map((event) => event.id);
    expect(widgetSheet.day, day);
    expect(personalIds, ['requested']);
    expect(groupIds, ['requested-group']);

    await _closeSheet(tester);
    await tester.tap(find.text('${day.day}').hitTestable());
    await tester.pumpAndSettle();

    final tappedSheet = _sheet(tester);
    expect(tappedSheet.day, widgetSheet.day);
    expect(tappedSheet.personalEvents.map((event) => event.id), personalIds);
    expect(tappedSheet.groupEvents.map((event) => event.id), groupIds);
    await _closeSheet(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('real calendar route opens a different month and reopens a date',
      (tester) async {
    _useSurface(tester, const Size(540, 1000));
    final day = _widgetDay();
    final otherMonth = _widgetDay(monthsAhead: 2);
    final events = [
      _personalEvent('first-month', day),
      _personalEvent('second-month', otherMonth),
    ];

    final auth = AuthProvider()..start();
    auth.setUser(_uid);
    final gate = StartupRouteGate();
    final client = MockClient((request) async {
      final isRead = request.method == 'GET' &&
          request.url.host == 'calendar-widget.test';
      final isEventList = request.url.path == '/rest/v1/events';
      final query = request.url.queryParameters;
      final offset = int.tryParse(query['offset'] ?? '') ?? 0;
      final limit = int.tryParse(query['limit'] ?? '') ?? events.length;
      final result = isEventList
          ? events
              .skip(offset)
              .take(limit)
              .map((event) => event.toJson())
              .toList()
          : const [];
      return http.Response(
        isRead ? jsonEncode(result) : '{"message":"mock allows reads only"}',
        isRead ? 200 : 403,
        headers: {'content-type': 'application/json'},
        request: request,
      );
    });
    final router = createAppRouter(
      authProviderOverride: auth,
      featureTourStore: const SharedPreferencesFeatureTourStore(),
      startupRouteGateOverride: gate,
      runShellStartupTasks: false,
      runPostTourOnboardingStages: false,
      supabaseReadyOverride: true,
    );
    addTearDown(() {
      router.dispose();
      gate.dispose();
      auth.dispose();
      AppEnv.resetSupabaseInitializationState();
    });
    var initialized = false;
    addTearDown(() async {
      if (initialized) await Supabase.instance.dispose();
      client.close();
    });

    await tester.runAsync(() async {
      await Supabase.initialize(
        url: 'https://calendar-widget.test',
        anonKey: 'calendar-widget-test',
        httpClient: client,
        authOptions: const FlutterAuthClientOptions(
          detectSessionInUri: false,
          autoRefreshToken: false,
          localStorage: EmptyLocalStorage(),
        ),
      );
      initialized = true;
      await Supabase.instance.client.auth.recoverSession(_sessionFixture());
    });
    AppEnv.markSupabaseInitialized();

    router.go(_calendarRoute(day, 'native-1'));
    await tester.pumpWidget(ProviderScope(
      child: TestGuideScope(
        auth: auth,
        child: MaterialApp.router(routerConfig: router),
      ),
    ));
    await tester.pumpAndSettle();

    expect(currentAppRouterLocation(router).path, AppRoutes.calendar);
    expect(_sheet(tester).day, day);
    expect(_sheet(tester).personalEvents.map((event) => event.id), [
      'first-month',
    ]);
    await _closeSheet(tester);

    router.pushReplacement(_calendarRoute(otherMonth, 'native-2'));
    await tester.pumpAndSettle();
    expect(find.text('${otherMonth.year}년 ${otherMonth.month}월'), findsWidgets);
    expect(_sheet(tester).day, otherMonth);
    expect(_sheet(tester).personalEvents.map((event) => event.id), [
      'second-month',
    ]);
    await _closeSheet(tester);

    router.pushReplacement(_calendarRoute(otherMonth, 'native-3'));
    await tester.pumpAndSettle();
    expect(_sheet(tester).day, otherMonth);
    await _closeSheet(tester);

    final navigation = find.byType(NavigationBar);
    tester.widget<NavigationBar>(navigation).onDestinationSelected!(0);
    await tester.pumpAndSettle();
    expect(tester.widget<NavigationBar>(navigation).selectedIndex, 0);
    expect(currentAppRouterLocation(router).path, AppRoutes.calendar);

    router.pushReplacement(_calendarRoute(otherMonth, 'native-4'));
    await tester.pumpAndSettle();
    expect(tester.widget<NavigationBar>(navigation).selectedIndex, 1);
    expect(_sheet(tester).day, otherMonth);

    await _closeSheet(tester);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('two-pane date entry selects the date without opening a sheet',
      (tester) async {
    _useSurface(tester, const Size(1200, 900));
    final day = _widgetDay();
    final nextDay = DateTime(day.year, day.month, day.day + 1);
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: CalendarScreen(
          initialDate: day,
          eventRepository: _EventRepository([
            _personalEvent('wide-requested', day),
            _personalEvent('wide-next', nextDay),
          ]),
          userId: _uid,
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final panes = find.byType(ResponsiveTwoPane);
    expect(panes, findsOneWidget);
    expect(find.byType(DayEventsSheet), findsNothing);
    final agenda = tester.widget<ResponsiveTwoPane>(panes).secondary;
    final agendaFinder = find.byWidget(agenda);
    expect(
      find.descendant(
        of: agendaFinder,
        matching: find.text('Personal wide-requested'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: agendaFinder,
        matching: find.text('Personal wide-next'),
      ),
      findsNothing,
    );
  });
}

String _sessionFixture() {
  final expiry =
      DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch ~/
          1000;
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({'exp': expiry})))
      .replaceAll('=', '');
  return jsonEncode({
    'access_token': 'eyJhbGciOiJub25lIn0.$payload.widget-test',
    'refresh_token': 'local-fixture',
    'token_type': 'bearer',
    'expires_in': 86400,
    'expires_at': expiry,
    'user': {
      'id': _uid,
      'aud': 'authenticated',
      'role': 'authenticated',
      'app_metadata': {},
      'user_metadata': {},
      'created_at': DateTime.now().toUtc().toIso8601String(),
    },
  });
}

class _EventRepository extends EventRepository {
  _EventRepository(this.events);

  final List<EventModel> events;

  @override
  Future<List<EventModel>> listEvents({String? userId}) async => events;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _GroupOverlay extends ChangeNotifier
    implements GroupCalendarOverlayProvider {
  _GroupOverlay(this.items);

  @override
  final List<CalendarOverlayItem> items;

  @override
  GroupModel? get selectedGroup => null;

  @override
  String? get error => null;

  @override
  Future<void> loadForMonth(String userId, DateTime focusedMonth) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
