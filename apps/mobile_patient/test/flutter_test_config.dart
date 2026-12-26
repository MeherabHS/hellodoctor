import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/cache/saved_content.dart';
import 'package:hellodoctor_mobile_patient/core/cache/saved_photos.dart';
import 'package:hellodoctor_mobile_patient/core/widgets/entrances.dart';

/// Runs around every test file here (found by `flutter test` itself). What
/// one test loaded must not be on the page of the next, as after a sign-out.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() async {
    await SavedPhotos.clear();
    await SavedContent.clear();
    Entrances.forget();
  });
  await testMain();
}
