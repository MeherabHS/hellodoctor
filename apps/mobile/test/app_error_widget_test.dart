import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/core/widgets/startup_error_page.dart';

// Care L7 (bug audit 2026-12-22, as Patient B16): after start-up, a widget
// that failed to build showed the whole "could not start" page in its slot.
void main() {
  final details = FlutterErrorDetails(exception: StateError('broken tile'));

  test('during start-up the full error page shows, so boot is never blank', () {
    expect(appErrorWidget(details, started: false), isA<StartupErrorPage>());
  });

  test('after start-up a broken piece leaves an empty space', () {
    expect(appErrorWidget(details, started: true), isA<SizedBox>());
  });
}
