// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../network/api_client.dart';
import 'encrypted_file_store.dart';

/// Health Records available offline (product owner, 2026-11-20).
///
/// CLAUDE.md §1.7: clinical documents are never put in a generic disk cache.
/// Each saved document is AES-256-GCM encrypted with a per-install random key
/// held in the existing secure storage, bound to its document id (so files
/// cannot be swapped), and written to the app's private support directory.
/// Everything — files and key — is wiped at sign-out and session expiry
/// ([OfflineDocuments.clear]). Total size is capped; the oldest saved
/// documents are evicted first.
class OfflineDocuments {
  OfflineDocuments._();

  static OfflineDocumentStore? _store;

  /// Configured once at app start with the app's secure storage.
  static void configure(TokenStore secure) =>
      _store = OfflineDocumentStore(secure);

  static OfflineDocumentStore? get store => _store;

  /// Sign-out / session expiry: removes the key (which makes every saved
  /// copy unreadable at once) and then the files. Callers do not wait for
  /// it: file deletion must never hold up signing out.
  static Future<void> clear() async => _store?.clear();
}

/// 25 MB: at least 40 prescription photos at the server's 600 KB ceiling, and
/// far more at their usual size (60 MB until 2026-12-24).
class OfflineDocumentStore extends EncryptedFileStore {
  OfflineDocumentStore(super.secure, {super.directory})
      : super(
            folder: 'offline_documents',
            keyName: 'offline_documents_key_v1',
            maxTotalBytes: 25 * 1024 * 1024);
}
