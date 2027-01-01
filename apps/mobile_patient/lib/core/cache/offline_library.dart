// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../network/api_client.dart';
import 'encrypted_file_store.dart';
import 'first_preparation.dart';
import 'saved_content.dart';

/// Lists by name, each row as the server sent it.
typedef OfflineRows = Map<String, List<dynamic>>;

/// Something published by the programme that is kept whole on the phone, so it
/// opens without internet even when it was never opened before (product owner,
/// 2027-01-01: the education; 2027-01-02: the facilities).
///
/// Fetched whole while there is a connection, [maxAge] apart at least, so a
/// row that was corrected or taken back is corrected or gone here too. What a
/// page loads meanwhile ([SavedContent]) is newer and goes first. Encrypted,
/// and wiped at sign-out, as everything kept on the phone.
class OfflineLibrary {
  OfflineLibrary(this.folder,
      {required this.path, required this.show, this.maxBytes = 10 << 20});

  final String folder;

  /// The API path of the lists; pages saved under it before a refresh are
  /// older than the library from then on.
  final String path;

  /// Gets all rows, also when they were read from the phone or wiped.
  final void Function(OfflineRows rows) show;
  final int maxBytes;

  /// Once a day is enough, for the phone and for the server: what is opened
  /// with a connection asks the server anyway.
  static const maxAge = Duration(hours: 24);
  static const _name = 'library';

  /// Whether there is something to read without a connection.
  final ValueNotifier<bool> ready = ValueNotifier(false);

  EncryptedFileStore? _store;
  DateTime? _savedAt;
  Future<void> _reading = Future<void>.value();
  Future<bool>? _fetching;
  int _generation = 0;

  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  /// Configured once at app start; what is on the phone is read at once.
  /// Without it nothing is fetched ahead (tests and previews).
  void configure(TokenStore secure) => store = EncryptedFileStore(secure,
      folder: folder, keyName: '${folder}_key_v1', maxTotalBytes: maxBytes);

  @visibleForTesting
  set store(EncryptedFileStore? value) {
    _generation++;
    _take(const {}, null);
    _store = value;
    _reading = value == null ? Future<void>.value() : _read(value);
  }

  @visibleForTesting
  Future<void> get read => _reading;

  Future<void> _read(EncryptedFileStore store) async {
    final generation = _generation;
    try {
      final file = await store.get(_name);
      if (file == null) return;
      final saved = await compute(_unpack, file.bytes);
      if (generation != _generation) return;
      _take(OfflineRows.from(saved['lists'] as Map),
          DateTime.tryParse('${saved['saved_at']}'));
    } catch (_) {/* fetched again with the next connection */}
  }

  void _take(OfflineRows rows, DateTime? at) {
    _savedAt = at;
    show(rows);
    ready.value = rows.values.any((l) => l.isNotEmpty);
  }

  static Uint8List _pack(Map<String, dynamic> saved) =>
      Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(saved))));
  static Map<String, dynamic> _unpack(Uint8List bytes) =>
      jsonDecode(utf8.decode(gzip.decode(bytes))) as Map<String, dynamic>;

  /// Brings the library up to date when it is older than [maxAge]; true when
  /// it did. [fetch] asks for every page and calls its argument after each
  /// one, which pauses and is false when it should stop. Without a connection,
  /// or when it breaks off half-way, the one on the phone stays.
  Future<bool> refresh(
          Future<OfflineRows> Function(Future<bool> Function() goOn) fetch,
          {bool Function()? still}) =>
      _fetching ??= _fetch(fetch, still ?? () => true)
          .whenComplete(() => _fetching = null);

  Future<bool> _fetch(
      Future<OfflineRows> Function(Future<bool> Function() goOn) fetch,
      bool Function() still) async {
    final store = _store;
    if (store == null) return false;
    await _reading;
    final at = _savedAt, now = clock();
    // A clock that was set back counts as old.
    if (at != null && !at.isAfter(now) && now.difference(at) < maxAge) {
      return false;
    }
    final generation = _generation;
    bool go() => generation == _generation && still();
    try {
      if (!go()) return false;
      final rows = await fetch(() async {
        await Future<void>.delayed(FirstPreparation.pause);
        return go();
      });
      if (!go()) return false;
      _take(rows, now);
      SavedContent.forget((key) => key.startsWith(path));
      final bytes = await compute(
          _pack, {'saved_at': now.toIso8601String(), 'lists': rows});
      if (!go()) return false;
      await store.put(_name, TypedBytes(bytes: bytes, contentType: null));
      return true;
    } catch (_) {
      return false; // the next time
    }
  }

  /// Every row as [parse] reads it. One this version of the app cannot read
  /// is left out, not the rest.
  static List<T> parsed<T>(
      List<dynamic>? rows, T Function(Map<String, dynamic> json) parse) {
    final found = <T>[];
    for (final row in rows ?? const []) {
      try {
        found.add(parse(Map<String, dynamic>.from(row as Map)));
      } catch (_) {}
    }
    return found;
  }

  /// Sign-out: nothing stays in memory or on the phone.
  Future<void> clear() {
    _generation++;
    _take(const {}, null);
    return _store?.clear() ?? Future<void>.value();
  }
}

/// Whether the server gave no answer, so that the copy on the phone may be
/// shown. Never for a refusal: that is an answer.
bool noAnswer(Object error) =>
    error is ApiException && (error.status == null || error.status! >= 500);
