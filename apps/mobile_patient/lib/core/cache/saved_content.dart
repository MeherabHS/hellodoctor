// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../network/api_client.dart';
import 'encrypted_file_store.dart';

/// [at]: when it came from the server; null when it was read from the phone.
typedef _Answer = ({Object? json, int size, int hash, DateTime? at});

/// What a page last showed, kept on the phone so that the page opens with it
/// and then refreshes, instead of starting empty at every visit (product
/// owner, 2026-12-24: "like Messenger").
///
/// Compressed, encrypted, 5 MB at most, deleted when unused for 60 days, and
/// wiped at sign-out ([EncryptedFileStore]). A key names the request it
/// answers, including the family profile it is about ([keyOf]), so one
/// person's page is never shown for another.
///
/// Only for showing: what a person may do is always decided by the server's
/// new answer.
class SavedContent {
  SavedContent._();

  static EncryptedFileStore? _store;

  /// Configured once at app start: the saved answers are read into memory
  /// while the app opens. Without it content stays in memory only.
  static void configure(TokenStore secure) {
    final store = _store = EncryptedFileStore(secure,
        folder: 'saved_content',
        keyName: 'saved_content_key_v1',
        maxTotalBytes: 5 * 1024 * 1024);
    unawaited(_ready = getReady(store));
  }

  static Future<void> _ready = Future<void>.value();

  /// Whether content stays on the phone (not in tests and previews).
  static bool get keeps => _store != null;

  /// Whether there is an answer in memory or on the phone.
  static Future<bool> has(String key) async {
    await _ready;
    final name = EncryptedFileStore.nameFor(key);
    if (!_seen.containsKey(key)) return await _store?.get(name) != null;
    await _store?.touch(name);
    return true;
  }

  @visibleForTesting
  static set store(EncryptedFileStore? value) => _store = value;

  @visibleForTesting
  static Future<void> getReady(EncryptedFileStore store) async {
    final generation = _generation;
    try {
      await store.tidy();
      final saved = await store.recent(2 * 1024 * 1024, _unpack);
      if (generation != _generation) return;
      for (final (key, answer) in saved.reversed) {
        // An answer that came in meanwhile is newer.
        if (!_seen.containsKey(key)) _remember(key, answer);
      }
    } catch (_) {/* the pages load as on a first visit */}
  }

  static const _maxInMemory = 300;
  static final _seen = <String, _Answer>{};
  static int _generation = 0;

  /// The key of a GET request.
  static String keyOf(String path, [Map<String, dynamic>? query]) {
    final names = (query ?? const {}).keys.toList()..sort();
    return [path, for (final n in names) '$n=${query![n]}'].join('&');
  }

  /// The last answer, or null. It is in memory, so a page can show it in its
  /// first frame.
  static Object? peek(String key) => _seen[key]?.json;

  /// The last answer as a list, or null when there is none that fits.
  static List<T>? list<T>(
      String key, T Function(Map<String, dynamic> json) parse) {
    final json = peek(key);
    if (json is! List) return null;
    try {
      return [for (final e in json) parse(Map<String, dynamic>.from(e as Map))];
    } catch (_) {
      return null; // saved by another version of the app
    }
  }

  /// The last answer as one thing, or null when there is none that fits.
  static T? one<T extends Object>(
      String key, T Function(Map<String, dynamic> json) parse) {
    final json = peek(key);
    if (json is! Map) return null;
    try {
      return parse(Map<String, dynamic>.from(json));
    } catch (_) {
      return null;
    }
  }

  /// Whether the answer came from the server within [age]. Older ones are only
  /// for showing, never for deciding something (accepting a request).
  static bool isRecent(String key,
      [Duration age = const Duration(seconds: 30)]) {
    final at = _seen[key]?.at;
    return at != null && DateTime.now().difference(at) < age;
  }

  /// Something was done that changes this answer: it no longer counts as
  /// recent.
  static void outdate(String key) {
    final a = _seen[key];
    if (a != null) {
      _seen[key] = (json: a.json, size: a.size, hash: a.hash, at: null);
    }
  }

  /// Keeps [json], the server's answer; true when it differs from the last
  /// one. A page that refreshes every few seconds writes to the phone only
  /// then.
  static bool write(String key, Object? json) {
    final String text;
    try {
      text = jsonEncode({'key': key, 'data': json});
    } catch (_) {
      return true; // not plain content
    }
    final before = _seen[key];
    final answer = (
      json: json,
      size: text.length,
      hash: text.hashCode,
      at: DateTime.now()
    );
    _remember(key, answer);
    if (before?.size == answer.size && before?.hash == answer.hash) {
      return false;
    }
    final store = _store;
    if (store == null) return true;
    final generation = _generation;
    unawaited(() async {
      try {
        final bytes = await compute(_pack, text);
        if (generation != _generation) return;
        await store.put(EncryptedFileStore.nameFor(key),
            TypedBytes(bytes: bytes, contentType: null));
      } catch (_) {/* saving is best-effort */}
    }());
    return true;
  }

  static Uint8List _pack(String text) =>
      Uint8List.fromList(gzip.encode(utf8.encode(text)));

  static (String, _Answer)? _unpack(TypedBytes file) {
    final text = utf8.decode(gzip.decode(file.bytes));
    final saved = jsonDecode(text);
    if (saved is! Map || saved['key'] is! String) return null;
    return (
      saved['key'] as String,
      (json: saved['data'], size: text.length, hash: text.hashCode, at: null)
    );
  }

  /// Forgets one answer (it is gone, or no longer allowed).
  static void remove(String key) {
    _seen.remove(key);
    unawaited(_store?.remove(EncryptedFileStore.nameFor(key)) ??
        Future<void>.value());
  }

  /// Forgets every answer in memory that [which] names.
  static void forget(bool Function(String key) which) =>
      _seen.keys.where(which).toList().forEach(remove);

  static void _remember(String key, _Answer answer) {
    _seen.remove(key);
    _seen[key] = answer;
    if (_seen.length > _maxInMemory) _seen.remove(_seen.keys.first);
  }

  /// Sign-out: nothing of this account stays in memory or on the phone.
  static Future<void> clear() {
    _generation++;
    _seen.clear();
    return _store?.clear() ?? Future<void>.value();
  }
}
