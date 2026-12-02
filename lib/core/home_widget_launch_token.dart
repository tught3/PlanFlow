import 'dart:async';

import 'package:go_router/go_router.dart';

import 'constants.dart';
import 'home_widget_route_coordinator.dart';

typedef HomeWidgetLaunch = ({String route, String token, String? nativeToken});

abstract final class HomeWidgetLaunchToken {
  static const _parameter = 'pf_launch';

  static ({Uri uri, String? token}) extract(Uri uri) {
    final parameters = uri.queryParametersAll;
    final values = parameters[_parameter];
    if (values == null) return (uri: uri, token: null);

    final launchValue = values.first;
    return (
      uri: uri.replace(queryParameters: Map.of(parameters)..remove(_parameter)),
      token: launchValue.isEmpty ? null : launchValue,
    );
  }
}

class HomeWidgetLaunchTracker {
  static const _recentNativeLimit = 32;
  final _recentNativeTokens = <String>{};
  final _handledProbes = <String>{};
  String? _lastUntaggedRoute;
  DateTime? _lastUntaggedAt;
  int _streamSequence = 0;

  /// Lets a new untagged stream event through after a launcher entry.
  /// Keeps the native and probe history so earlier launches cannot replay.
  void resetUntaggedDedupeWindow() {
    _lastUntaggedRoute = null;
    _lastUntaggedAt = null;
  }

  HomeWidgetLaunch? accept(
    Uri? uri, {
    required bool isProbe,
    required DateTime now,
    required String? Function(Uri?) resolveRoute,
  }) {
    if (uri == null ||
        uri.scheme != 'planflow' ||
        uri.host == 'auth-callback') {
      return null;
    }
    final launch = HomeWidgetLaunchToken.extract(uri);
    final route = resolveRoute(launch.uri);
    if (route == null) return null;

    final nativeLaunchValue = launch.token;
    final String launchId;
    if (nativeLaunchValue != null) {
      if (!_recentNativeTokens.add(nativeLaunchValue)) return null;
      if (_recentNativeTokens.length > _recentNativeLimit) {
        _recentNativeTokens.remove(_recentNativeTokens.first);
      }
      launchId = nativeLaunchValue;
    } else {
      // Legacy platforms can deliver the same intent through the link stream
      // and the startup probe. A later probe cannot resurrect that delivery.
      final probeToken = 'probe:${launch.uri}';
      final firstProbe = _handledProbes.add(probeToken);
      if (isProbe && !firstProbe) return null;
      if (shouldIgnoreDuplicateHomeWidgetRoute(
        route: route,
        previousRoute: _lastUntaggedRoute,
        previousHandledAt: _lastUntaggedAt,
        now: now,
      )) {
        return null;
      }
      _lastUntaggedRoute = route;
      _lastUntaggedAt = now;
      launchId = isProbe ? probeToken : 'stream:${++_streamSequence}';
    }

    final destination = Uri.parse(route);
    final widgetRoute = destination.path == AppRoutes.voice ||
            destination.path == AppRoutes.calendar
        ? destination.replace(queryParameters: {
            ...destination.queryParametersAll,
            'wl': launchId,
          }).toString()
        : route;
    return (route: widgetRoute, token: launchId, nativeToken: nativeLaunchValue);
  }
}

bool shouldIgnoreDuplicateHomeWidgetRoute({
  required String route,
  required String? previousRoute,
  required DateTime? previousHandledAt,
  required DateTime now,
}) {
  return route == previousRoute &&
      previousHandledAt != null &&
      now.difference(previousHandledAt) < const Duration(seconds: 2);
}

void navigateHomeWidgetRouteOnStack(
  GoRouter router,
  String route, {
  required Uri currentUri,
}) {
  final destination = Uri.parse(route);
  if (defaultHomeWidgetRouteMatches(currentUri, destination)) return;
  if (destination.path == AppRoutes.home) {
    router.go(route);
  } else if (currentUri.path == destination.path) {
    unawaited(router.pushReplacement<void>(route));
  } else {
    unawaited(router.push<void>(route));
  }
}
