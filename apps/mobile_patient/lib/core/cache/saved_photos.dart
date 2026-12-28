// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:collection';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../device/device_settings.dart';
import '../network/api_client.dart';
import 'encrypted_file_store.dart';

/// Every photo the app downloads, kept on the phone so that opening a page
/// again never downloads it again (product owner, 2026-12-24: people,
/// facilities, article covers and pictures in chats, "like Messenger").
///
/// Saved copies are encrypted, take 20 MB at most, are deleted when unused for
/// 60 days, and are wiped at sign-out ([EncryptedFileStore]).
class SavedPhotos {
  SavedPhotos._();

  static EncryptedFileStore? _store;

  /// Configured once at app start. Without it photos stay in memory only.
  static void configure(TokenStore secure) {
    final store = _store = EncryptedFileStore(secure,
        folder: 'saved_photos',
        keyName: 'saved_photos_key_v1',
        maxTotalBytes: 20 * 1024 * 1024);
    unawaited(getReady(store));
  }

  /// The photos used last are in memory before a page asks for them: they are
  /// there in its first frame, as the app's own artwork is.
  @visibleForTesting
  static Future<void> getReady(EncryptedFileStore store) async {
    final generation = _generation;
    try {
      await store.tidy();
      final recent =
          await store.recent(6 * 1024 * 1024, _unpack, maxFile: 200 * 1024);
      if (generation != _generation) return;
      for (final p in recent.reversed) {
        if (_seen.containsKey(p.key)) continue;
        _remember(p.key, p.bytes, p.at);
        _unused.add(p.key);
      }
    } catch (_) {/* they are read one by one instead */}
  }

  static ({String key, Uint8List bytes, DateTime at})? _unpack(
      TypedBytes file) {
    final (at, key) = _label(file.contentType);
    // Pictures sent in a chat are read when they are opened.
    if (at == null || key.isEmpty || key.contains('/messages/')) return null;
    return (key: key, bytes: file.bytes, at: at);
  }

  /// When a photo was downloaded, and its key when that was short enough.
  static (DateTime?, String) _label(String? type) {
    final parts = (type ?? '').split(' ');
    final at = int.tryParse(parts.first);
    return (
      at == null ? null : DateTime.fromMillisecondsSinceEpoch(at),
      parts.length > 1 ? parts[1] : ''
    );
  }

  @visibleForTesting
  static set store(EncryptedFileStore? value) => _store = value;

  /// The clock (tests move it forward).
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  /// A photo that can change behind the same address (a person's profile
  /// photo) is shown at once and asked for again in the background after this
  /// long, so a photo its owner changed or removed does not stay for good.
  static const recheckAfter = Duration(hours: 1);

  /// "No photo" is asked again sooner: the answer is tiny.
  static const _noneFor = Duration(minutes: 10);

  static int get _maxInMemory =>
      (DeviceSettings.weakPhone.value ? 8 : 24) * 1024 * 1024;
  static const _atOnce = 4;

  static final _seen = <String, ({Uint8List? bytes, DateTime at})>{};
  static final _running = <String, Future<Uint8List?>>{};
  static final _checking = <String>{};

  /// In memory from the start of the app, and not shown yet.
  static final _unused = <String>{};
  static final _waiting = Queue<Completer<void>>();
  static int _busy = 0, _inMemory = 0, _generation = 0;

  /// Bumps when a photo already on screen was replaced or removed.
  static final changes = ValueNotifier<int>(0);

  /// The photo, when it is already in memory: it shows in the first frame.
  static Uint8List? peek(String key) => _seen[key]?.bytes;

  /// The photo named [key]: from memory, else from the phone, else from
  /// [download] (null: there is no photo). [fixed] marks a key whose picture
  /// can never change, such as one that carries a version; it is downloaded
  /// once. [shrink] saves a smaller copy of a large decorative photo; medical
  /// pictures are saved exactly as the server sent them.
  static Future<Uint8List?> load(
      String key, Future<List<int>?> Function() download,
      {bool fixed = false, bool shrink = false}) {
    final seen = _seen[key];
    if (seen != null) {
      final age = now().difference(seen.at);
      if (seen.bytes != null || age < _noneFor) {
        // Last used, last to leave the memory.
        _seen[key] = _seen.remove(key)!;
        if (_unused.remove(key)) {
          unawaited(_store?.touch(EncryptedFileStore.nameFor(key)) ??
              Future<void>.value());
        }
        if (seen.bytes != null && !fixed && age >= recheckAfter) {
          unawaited(_check(key, download, shrink));
        }
        return Future.value(seen.bytes);
      }
    }
    return _running[key] ??=
        _find(key, download, fixed, shrink).whenComplete(() {
      // Not returned: whenComplete would wait for the future it is part of.
      _running.remove(key);
    });
  }

  static Future<Uint8List?> _find(String key,
      Future<List<int>?> Function() download, bool fixed, bool shrink) async {
    final generation = _generation;
    final saved = await _read(key);
    if (generation != _generation) return null;
    if (saved != null) {
      _remember(key, saved.bytes, saved.at);
      if (!fixed && now().difference(saved.at) >= recheckAfter) {
        unawaited(_check(key, download, shrink));
      }
      return saved.bytes;
    }
    final bytes = _bytes(await _inTurn(download));
    // Signed out meanwhile: the photo is not kept for the next account.
    if (generation != _generation) return null;
    _remember(key, bytes, now());
    if (bytes != null) unawaited(_write(key, bytes, now(), shrink));
    return bytes;
  }

  /// Asks for a changeable photo again while the saved one stays on screen.
  static Future<void> _check(
      String key, Future<List<int>?> Function() download, bool shrink) async {
    if (!_checking.add(key)) return;
    final generation = _generation;
    try {
      Uint8List? fresh;
      try {
        fresh = _bytes(await _inTurn(download));
      } on ApiException catch (e) {
        // No longer allowed to see it: the saved copy goes too.
        if (e.status != 403 && e.status != 404) return;
      }
      if (generation != _generation) return;
      final known = _seen[key]?.bytes;
      if (fresh != null && known != null && listEquals(fresh, known)) {
        _remember(key, known, now());
        await _write(key, known, now(), shrink);
      } else {
        put(key, fresh, shrink: shrink);
      }
    } catch (_) {
      // No connection: the saved photo stays, and the next use asks again.
    } finally {
      _checking.remove(key);
    }
  }

  /// Records a photo the user just saved (or removed, with null).
  static void put(String key, Uint8List? bytes, {bool shrink = false}) {
    _remember(key, bytes, now());
    if (bytes == null) {
      unawaited(_store?.remove(EncryptedFileStore.nameFor(key)) ??
          Future<void>.value());
    } else {
      unawaited(_write(key, bytes, now(), shrink));
    }
    changes.value++;
  }

  /// Sign-out: nothing of this account stays in memory or on the phone.
  static Future<void> clear() {
    _generation++;
    _seen.clear();
    _running.clear();
    _unused.clear();
    _inMemory = 0;
    changes.value++;
    return _store?.clear() ?? Future<void>.value();
  }

  static Uint8List? _bytes(List<int>? value) =>
      value == null || value is Uint8List
          ? value as Uint8List?
          : Uint8List.fromList(value);

  static void _remember(String key, Uint8List? bytes, DateTime at) {
    _inMemory += (bytes?.length ?? 0) - (_seen.remove(key)?.bytes?.length ?? 0);
    _seen[key] = (bytes: bytes, at: at);
    while (_inMemory > _maxInMemory && _seen.length > 1) {
      _inMemory -= _seen.remove(_seen.keys.first)?.bytes?.length ?? 0;
    }
  }

  /// A few at a time: a list of twenty photos must not fill the queue the
  /// page's own requests wait in.
  static Future<T> _inTurn<T>(Future<T> Function() job) async {
    if (_busy >= _atOnce) {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    } else {
      _busy++;
    }
    try {
      return await job();
    } finally {
      if (_waiting.isEmpty) {
        _busy--;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }

  static Future<({Uint8List bytes, DateTime at})?> _read(String key) async {
    try {
      final file = await _store?.get(EncryptedFileStore.nameFor(key));
      final (at, _) = _label(file?.contentType);
      return file == null || at == null ? null : (bytes: file.bytes, at: at);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _write(
      String key, Uint8List bytes, DateTime at, bool shrink) async {
    final store = _store;
    if (store == null) return;
    final generation = _generation;
    try {
      final small = shrink && bytes.length > _smallEnough
          ? await Isolate.run(() => shrunk(bytes))
          : bytes;
      if (generation != _generation) return;
      await store.put(
          EncryptedFileStore.nameFor(key),
          TypedBytes(
              bytes: small,
              contentType: key.length > 200
                  ? '${at.millisecondsSinceEpoch}'
                  : '${at.millisecondsSinceEpoch} $key'));
    } catch (_) {/* saving is best-effort */}
  }

  static const _smallEnough = 60 * 1024;

  /// A decorative photo at the size it is shown: at most 960 pixels a side,
  /// JPEG. Returns [bytes] itself when that would not be smaller.
  @visibleForTesting
  static Uint8List shrunk(Uint8List bytes) {
    try {
      final photo = img.decodeImage(bytes);
      if (photo == null) return bytes;
      final wide = photo.width >= photo.height;
      final side = wide ? photo.width : photo.height;
      final small = side <= 960
          ? photo
          : img.copyResize(photo,
              width: wide ? 960 : null,
              height: wide ? null : 960,
              interpolation: img.Interpolation.average);
      final out = img.encodeJpg(small, quality: 78);
      return out.length < bytes.length ? out : bytes;
    } catch (_) {
      return bytes;
    }
  }
}
