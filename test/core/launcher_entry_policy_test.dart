import 'package:flutter_test/flutter_test.dart';
import 'package:planflow/core/constants.dart';
import 'package:planflow/core/launcher_entry_policy.dart';

void main() {
  LauncherEntryAction resolve(
    String location, {
    bool signedIn = true,
    bool requiredSetupComplete = true,
    bool guideActive = false,
    bool updateOverlayActive = false,
  }) =>
      resolveLauncherEntryAction(
        currentUri: Uri.parse(location),
        signedIn: signedIn,
        requiredSetupComplete: requiredSetupComplete,
        guideActive: guideActive,
        updateOverlayActive: updateOverlayActive,
      );

  test('an eligible launcher entry from voice returns Home', () {
    expect(
      resolve('${AppRoutes.voice}?autoStart=1&wl=previous'),
      LauncherEntryAction.goHome,
    );
  });

  test('login required cancels the widget without changing routes', () {
    expect(
      resolve(AppRoutes.calendar, signedIn: false),
      LauncherEntryAction.cancelOnly,
    );
  });

  test('required setup must finish before changing routes', () {
    expect(
      resolve(AppRoutes.calendar, requiredSetupComplete: false),
      LauncherEntryAction.cancelOnly,
    );
  });

  test('an active guide owns the current route', () {
    expect(
      resolve(AppRoutes.calendar, guideActive: true),
      LauncherEntryAction.cancelOnly,
    );
  });

  test('an update overlay owns the current route', () {
    expect(
      resolve(AppRoutes.calendar, updateOverlayActive: true),
      LauncherEntryAction.cancelOnly,
    );
  });

  for (final route in [
    AppRoutes.root,
    AppRoutes.login,
    AppRoutes.resetPassword,
    AppRoutes.permissionOnboarding,
    '${AppRoutes.featureTour}?required=true',
    AppRoutes.eventEdit,
    '${AppRoutes.eventEdit}/event-id',
    AppRoutes.voiceAction,
    AppRoutes.confirm,
    AppRoutes.groupEventCreate,
    AppRoutes.groupEventCreateForId('group-id'),
  ]) {
    test('keeps the protected route $route', () {
      expect(resolve(route), LauncherEntryAction.cancelOnly);
    });
  }

  test('a protected route still cancels the pending widget', () {
    final calls = <String>[];
    final handled = applyLauncherEntry(
      sequence: 1,
      resolveAction: () => LauncherEntryAction.cancelOnly,
      cancelWidgetRoute: () => calls.add('cancel'),
      goHome: () => calls.add('home'),
    );

    expect(handled, isTrue);
    expect(calls, ['cancel']);
  });
}
