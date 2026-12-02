import 'package:flutter/foundation.dart';

import 'constants.dart';

enum LauncherEntryAction { goHome, cancelOnly }

LauncherEntryAction resolveLauncherEntryAction({
  required Uri currentUri,
  required bool signedIn,
  required bool requiredSetupComplete,
  required bool guideActive,
  required bool updateOverlayActive,
}) {
  if (!signedIn ||
      !requiredSetupComplete ||
      guideActive ||
      updateOverlayActive) {
    return LauncherEntryAction.cancelOnly;
  }

  final path = currentUri.path;
  const protectedPaths = {
    AppRoutes.root,
    AppRoutes.login,
    AppRoutes.resetPassword,
    AppRoutes.permissionOnboarding,
    AppRoutes.featureTour,
    AppRoutes.eventEdit,
    AppRoutes.voiceAction,
    AppRoutes.confirm,
    AppRoutes.groupEventCreate,
  };
  final segments = currentUri.pathSegments;
  final editingGroupEvent = segments.length == 4 &&
      segments.first == 'groups' &&
      segments[2] == 'events' &&
      segments[3] == 'create';
  if (protectedPaths.contains(path) ||
      path.startsWith('${AppRoutes.eventEdit}/') ||
      editingGroupEvent) {
    return LauncherEntryAction.cancelOnly;
  }
  return LauncherEntryAction.goHome;
}

class HomeTabResetSignal extends ChangeNotifier {
  HomeTabResetSignal._();

  static final instance = HomeTabResetSignal._();

  void requestReset() => notifyListeners();
}

bool applyLauncherEntry({
  required int? sequence,
  required LauncherEntryAction Function() resolveAction,
  required VoidCallback cancelWidgetRoute,
  required VoidCallback goHome,
}) {
  if (sequence == null) return false;

  final action = resolveAction();
  cancelWidgetRoute();
  if (action == LauncherEntryAction.goHome) {
    goHome();
    HomeTabResetSignal.instance.requestReset();
  }
  return true;
}
