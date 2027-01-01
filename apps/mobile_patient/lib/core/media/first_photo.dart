// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../cache/encrypted_file_store.dart';
import '../cache/saved_photos.dart';
import '../network/api_client.dart';
import '../widgets/photo_review.dart';

/// The profile picture chosen in the first step of signing up (product owner,
/// 2027-01-02).
///
/// There is no account yet and nothing was agreed to, so it waits on the
/// phone, encrypted. It is sent once, to the account made with the same email
/// address, when that one is signed in: at once for a patient, later for
/// doctors and Peer Navigators. Somebody else signing in deletes it, and so
/// does [_keep]. Sending it never holds anything up.
class FirstPhoto {
  FirstPhoto(TokenStore secure)
      : _store = EncryptedFileStore(secure,
            folder: 'first_photo',
            keyName: 'first_photo_key_v1',
            maxTotalBytes: 4 << 20);

  @visibleForTesting
  FirstPhoto.on(this._store, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  /// The app's own one; null in tests and previews: nothing is kept.
  static FirstPhoto? current;

  final EncryptedFileStore _store;
  DateTime Function() _now = DateTime.now;

  static const _keep = Duration(days: 30), _unsent = Duration(minutes: 30);
  static const _photo = 'photo', _about = 'about';

  /// One thing after the other, in the order it was asked for.
  Future<void> _work = Future<void>.value();
  Future<T?> _then<T>(Future<T?> Function() job) {
    final done = _work.then((_) async {
      try {
        return await job();
      } catch (_) {
        return null; // without a picture, which can be added any time
      }
    });
    _work = done;
    return done;
  }

  static String _address(String email) => email.trim().toLowerCase();

  /// What is known about the photo; null when there is none, or it is too old.
  Future<Map<String, dynamic>?> _read() async {
    final file = await _store.get(_about);
    if (file == null) return null;
    final about = jsonDecode(utf8.decode(file.bytes)) as Map<String, dynamic>;
    final age = _now().difference(DateTime.parse(about['at'] as String));
    if (age.isNegative || age > (about['email'] == null ? _unsent : _keep)) {
      await _store.clear();
      return null;
    }
    return about;
  }

  Future<void> _write(Map<String, dynamic> about) => _store.put(
      _about,
      TypedBytes(
          bytes: Uint8List.fromList(utf8.encode(jsonEncode(about))),
          contentType: null));

  Future<void> keep(ReviewedPhoto photo) => _then(() async {
        await _store.put(_photo,
            TypedBytes(bytes: photo.bytes, contentType: photo.mimeType));
        await _write({'at': _now().toIso8601String()});
      });

  Future<void> remove() => _then(_store.clear);

  /// The sign-up was left before it was sent: the next person on this phone
  /// does not find the photo in theirs.
  Future<void> left() => _then(() async {
        if ((await _read())?['email'] == null) await _store.clear();
      });

  /// The one chosen shortly before, when signing up is opened again: after the
  /// code screen, or when Android closed the app meanwhile.
  Future<ReviewedPhoto?> chosen() => _then(() async {
        final about = await _read();
        if (about == null ||
            _now().difference(DateTime.parse(about['at'] as String)) >
                _unsent) {
          return null;
        }
        final file = await _store.get(_photo);
        return file == null
            ? null
            : ReviewedPhoto(file.bytes, file.contentType ?? 'image/jpeg');
      });

  /// The sign-up with this address is being sent.
  Future<void> belongsTo(String email) => _then(() async {
        final about = await _read();
        if (about != null) await _write({...about, 'email': _address(email)});
      });

  /// This address has just been signed in.
  Future<void> signedIn(String email) => _then(() async {
        final about = await _read();
        if (about == null) return;
        if (about['email'] != _address(email)) return _store.clear();
        await _write({...about, 'mine': true});
      });

  /// Sends it to the signed-in account, which keeps a picture it already has:
  /// [existing] reads it, [key] is its name in [SavedPhotos], so a page that
  /// shows it shares the question and the answer. Without an answer the next
  /// start of the app tries again; a refusal ends it. True when it was sent.
  Future<bool> send(String key,
          {required Future<Uint8List?> Function() existing,
          required Future<void> Function(Uint8List bytes, String mimeType)
              upload}) async =>
      await _then(() async {
        if ((await _read())?['mine'] != true) return false;
        final file = await _store.get(_photo);
        if (file == null || await SavedPhotos.load(key, existing) != null) {
          await _store.clear();
          return false;
        }
        try {
          await upload(file.bytes, file.contentType ?? 'image/jpeg');
        } on ApiException catch (e) {
          final status = e.status;
          if (status != null &&
              status < 500 &&
              !const [401, 408, 429].contains(status)) {
            await _store.clear();
          }
          return false;
        }
        SavedPhotos.put(key, file.bytes);
        await _store.clear();
        return true;
      }) ??
      false;
}
