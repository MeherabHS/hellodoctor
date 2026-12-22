// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../network/api_client.dart';
import 'tokens.dart';

/// Dark mode switch for the whole Care app. While false the app is always
/// light and the Appearance toggle is hidden, so screens can be moved to
/// [CareColors] one at a time without a half-dark app reaching users.
const careDarkModeEnabled = true;

enum CareThemeChoice { auto, light, dark }

/// The Appearance choice. A device preference only: stored on this phone
/// (it survives sign-out, see [keptOnSignOutKeys]) and never sent to the
/// server.
class CareThemeController extends ChangeNotifier {
  CareThemeController(this.store);

  static const storageKey = 'care_theme_v1';

  final TokenStore store;
  CareThemeChoice _choice = CareThemeChoice.auto;
  int _revision = 0;
  bool _disposed = false;

  CareThemeChoice get choice => _choice;

  ThemeMode get mode => switch (_choice) {
        CareThemeChoice.auto => ThemeMode.system,
        CareThemeChoice.light => ThemeMode.light,
        CareThemeChoice.dark => ThemeMode.dark,
      };

  Future<void> load() async {
    final revision = _revision;
    try {
      final saved = await store.read(storageKey);
      // A choice made while this was loading wins over the stored one.
      if (_disposed || revision != _revision) return;
      final choice =
          CareThemeChoice.values.where((c) => c.name == saved).firstOrNull;
      if (choice != null && choice != _choice) {
        _choice = choice;
        notifyListeners();
      }
    } catch (_) {/* Follow the phone. */}
  }

  Future<void> choose(CareThemeChoice choice) async {
    if (_disposed || choice == _choice) return;
    _revision++;
    _choice = choice;
    notifyListeners();
    try {
      await store.write(storageKey, choice.name);
    } catch (_) {/* Applied for this session; stored next time. */}
  }

  @override
  void dispose() {
    _disposed = true;
    _revision++;
    super.dispose();
  }
}

class CareThemeScope extends InheritedNotifier<CareThemeController> {
  const CareThemeScope(
      {super.key,
      required CareThemeController controller,
      required super.child})
      : super(notifier: controller);

  static CareThemeController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<CareThemeScope>()?.notifier;
}

/// Status bar icons that stay readable on screens without an [AppBar]
/// (an AppBar sets its own).
SystemUiOverlayStyle careOverlayStyle(Brightness brightness) =>
    SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness:
          brightness == Brightness.dark ? Brightness.light : Brightness.dark,
      statusBarBrightness: brightness,
    );

/// Keeps [child] light whatever the app theme: sign-in, registration and
/// onboarding stay light by design.
class CareLightOnly extends StatelessWidget {
  const CareLightOnly({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Theme(
      data: DoctorTokens.theme(),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: careOverlayStyle(Brightness.light), child: child));
}
