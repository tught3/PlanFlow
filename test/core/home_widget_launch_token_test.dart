import 'package:flutter_test/flutter_test.dart';
import 'package:planflow/app.dart' show resolveHomeWidgetRoute;
import 'package:planflow/core/home_widget_launch_token.dart';

void main() {
  final now = DateTime.utc(2026, 11, 30, 9);
  late HomeWidgetLaunchTracker launches;

  HomeWidgetLaunch? accept(
    String link, {
    bool isProbe = false,
    Duration elapsed = Duration.zero,
  }) =>
      launches.accept(
        Uri.parse(link),
        isProbe: isProbe,
        now: now.add(elapsed),
        resolveRoute: resolveHomeWidgetRoute,
      );

  setUp(() => launches = HomeWidgetLaunchTracker());

  test('extracts the launch token and preserves the other URI components', () {
    final result = HomeWidgetLaunchToken.extract(Uri.parse(
      'planflow://calendar?date=2026-11-10&pf_launch=process-1'
      '&filter=personal&filter=group#date',
    ));

    expect(result.token, 'process-1');
    expect(
        result.uri,
        Uri.parse(
          'planflow://calendar?date=2026-11-10&filter=personal&filter=group#date',
        ));
  });

  test('a tagged mic launch keeps autoStart and adds the launch identity', () {
    final launch = accept('planflow://voice-launcher?pf_launch=process-1');

    expect(launch?.route, '/voice?autoStart=1&wl=process-1');
    expect(launch?.nativeToken, 'process-1');
    expect(resolveHomeWidgetRoute(Uri.parse('planflow://voice-launcher')),
        '/voice?autoStart=1');
  });

  test('a tagged calendar launch keeps the date and strips native metadata',
      () {
    final launch = accept(
      'planflow://calendar?date=2026-11-10&pf_launch=process-2',
      isProbe: true,
    );

    expect(launch?.route, '/calendar?date=2026-11-10&wl=process-2');
    expect(launch?.nativeToken, 'process-2');
  });

  test('the probe and a late AppLinks event share one native launch', () {
    const link = 'planflow://voice-launcher?pf_launch=process-1';

    expect(accept(link, isProbe: true), isNotNull);
    expect(accept(link, elapsed: const Duration(minutes: 1)), isNull);
  });

  test('two new tokens open the same destination independently', () {
    final first = accept('planflow://voice-launcher?pf_launch=process-1');
    final second = accept('planflow://voice-launcher?pf_launch=process-2');

    expect(first?.route, '/voice?autoStart=1&wl=process-1');
    expect(second?.route, '/voice?autoStart=1&wl=process-2');
  });

  test('the native dedupe window retains only the 32 most recent tokens', () {
    String link(int n) => 'planflow://voice-launcher?pf_launch=process-$n';

    for (var i = 0; i < 33; i++) {
      expect(accept(link(i)), isNotNull);
    }
    expect(accept(link(1)), isNull);
    expect(accept(link(32)), isNull);
    expect(accept(link(0)), isNotNull);
  });

  test('untagged probes handle each URI once across retries and resumes', () {
    const link = 'planflow://calendar?date=2026-11-10';
    final first = accept(link, isProbe: true);

    expect(first, isNotNull);
    expect(first?.nativeToken, isNull);
    expect(first?.token, 'probe:$link');
    expect(
      accept(link, isProbe: true, elapsed: const Duration(hours: 1)),
      isNull,
    );
    expect(
      accept('planflow://calendar?date=2026-11-11', isProbe: true),
      isNotNull,
    );
  });

  test('untagged stream duplicates are ignored only within two seconds', () {
    const link = 'planflow://voice-launcher';
    final first = accept(link);

    expect(first, isNotNull);
    expect(accept(link, elapsed: const Duration(milliseconds: 1999)), isNull);
    final next = accept(link, elapsed: const Duration(seconds: 2));
    expect(next, isNotNull);
    expect(next?.token, isNot(first?.token));
    expect(next?.nativeToken, isNull);
  });

  test('non-voice/calendar routes keep the bound native token out of the URL',
      () {
    final first = accept('planflow://schedule/example?pf_launch=process-1');
    final second = accept('planflow://schedule/example?pf_launch=process-2');

    expect(
        first?.route,
        resolveHomeWidgetRoute(Uri.parse(
          'planflow://schedule/example',
        )));
    expect(second?.route, first?.route);
    expect(first?.nativeToken, 'process-1');
    expect(second?.nativeToken, 'process-2');
  });

  test('auth callbacks bypass route resolution and do not claim a token', () {
    final result = launches.accept(
      Uri.parse('planflow://auth-callback/voice?pf_launch=process-1'),
      isProbe: false,
      now: now,
      resolveRoute: (_) => fail('Auth callback entered the widget resolver'),
    );

    expect(result, isNull);
    expect(accept('planflow://voice-launcher?pf_launch=process-1'), isNotNull);
  });
}
