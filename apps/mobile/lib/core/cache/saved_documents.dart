// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../network/api_client.dart';
import 'encrypted_file_store.dart';

/// Consultation files a doctor has opened, kept on the phone so that opening
/// one again does not download it again (product owner, 2026-12-24).
///
/// A stored file never changes on the server: a correction is a new file.
/// Encrypted, 20 MB at most, deleted when unused for 60 days, and wiped at
/// sign-out ([EncryptedFileStore]). The list of files still comes from the
/// server, which decides what this doctor may see.
class SavedDocuments {
  SavedDocuments._();

  static EncryptedFileStore? _store;

  static void configure(TokenStore secure) {
    final store = _store = EncryptedFileStore(secure,
        folder: 'saved_documents',
        keyName: 'saved_documents_key_v1',
        maxTotalBytes: 20 * 1024 * 1024);
    unawaited(store.tidy().catchError((_) {}));
  }

  @visibleForTesting
  static set store(EncryptedFileStore? value) => _store = value;

  /// The saved file, or the one from [download], which is then saved.
  static Future<TypedBytes> load(
      String key, Future<TypedBytes> Function() download) async {
    final store = _store;
    final name = EncryptedFileStore.nameFor(key);
    try {
      final saved = await store?.get(name);
      if (saved != null) return saved;
    } catch (_) {/* read from the server instead */}
    final file = await download();
    unawaited(
        store?.put(name, file).catchError((_) {}) ?? Future<void>.value());
    return file;
  }

  static Future<void> clear() => _store?.clear() ?? Future<void>.value();
}
