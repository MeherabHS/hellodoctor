// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';
import 'package:path_provider/path_provider.dart';

import '../network/api_client.dart';

/// Files kept on this phone for the signed-in account only.
///
/// Each file is AES-256-GCM encrypted with a per-install random key held in
/// the existing secure storage, bound to its name (so files cannot be
/// swapped), and written to the app's private support directory. Everything,
/// files and key, is wiped at sign-out and session expiry ([clear]). The
/// total size is capped: the files opened longest ago go first.
class EncryptedFileStore {
  EncryptedFileStore(this.secure,
      {required this.folder,
      required this.keyName,
      required this.maxTotalBytes,
      Future<Directory> Function()? directory})
      : _directory = directory;

  final TokenStore secure;
  final String folder, keyName;
  final int maxTotalBytes;
  final Future<Directory> Function()? _directory;

  /// Bumped by [clear]. A save that started before a sign-out never keeps a
  /// new key or a file afterwards (bug audit B13: such a save could leave a
  /// readable clinical document on the phone after sign-out).
  int _generation = 0;
  Future<SecretKey?>? _key;
  Future<void>? _clearing;
  Future<void> _saves = Future<void>.value();

  /// Bytes on disk, counted once and then kept up to date.
  int? _total;

  static final _algorithm = AesGcm.with256bits();
  static final _safeId = RegExp(r'^[A-Za-z0-9-]{1,64}$');

  /// Larger files are locked and unlocked off the screen's thread, where they
  /// would hold up a frame.
  static const _large = 32 * 1024;

  /// A file name for any key (an API path, for example).
  static String nameFor(String key) =>
      sha256.convert(utf8.encode(key)).toString();

  Future<Directory> _dir() async =>
      await _directory?.call() ??
      Directory('${(await getApplicationSupportDirectory()).path}'
          '${Platform.pathSeparator}$folder');

  /// The key of this session, or null when there is none ([create] false) or
  /// the account signed out meanwhile. Two saves at once share one key. A
  /// failure to read it is not remembered.
  Future<SecretKey?> _secret({required bool create}) async {
    final generation = _generation;
    final reading = _key ??= _readKey();
    try {
      final known = await reading;
      if (known != null) return generation == _generation ? known : null;
      if (generation != _generation) return null;
      if (!create) {
        if (identical(_key, reading)) _key = null;
        return null;
      }
      if (_key == null || identical(_key, reading)) {
        _key = _newKey(generation);
      }
      return await _key;
    } catch (_) {
      if (generation == _generation) _key = null;
      rethrow;
    }
  }

  Future<SecretKey?> _readKey() async {
    final saved = await secure.read(keyName);
    return saved == null ? null : SecretKey(base64Decode(saved));
  }

  Future<SecretKey?> _newKey(int generation) async {
    final key = await _algorithm.newSecretKey();
    final bytes = await key.extractBytes();
    if (generation != _generation) return null;
    await secure.write(keyName, base64Encode(bytes));
    return key;
  }

  Future<File?> _file(String id) async {
    if (!_safeId.hasMatch(id)) return null;
    return File('${(await _dir()).path}${Platform.pathSeparator}$id.bin');
  }

  /// Saves [document] under [id], replacing any earlier copy. Saves run one
  /// after another; one still waiting at sign-out is dropped.
  Future<void> put(String id, TypedBytes document) {
    final generation = _generation;
    final save = _saves.then((_) => _put(id, document, generation));
    _saves = save.catchError((_) {});
    return save;
  }

  Future<void> _put(String id, TypedBytes document, int generation) async {
    await _clearing;
    if (generation != _generation) return;
    final file = await _file(id);
    if (file == null) return;
    final key = await _secret(create: true);
    // Signed out meanwhile: nothing is kept.
    if (key == null || generation != _generation) return;
    final secret = await key.extractBytes();
    final type = document.contentType ?? '';
    final clear = document.bytes;
    final sealed = clear.length < _large
        ? await _seal(secret, id, type, clear)
        : await Isolate.run(() => _seal(secret, id, type, clear));
    if (generation != _generation) return;
    // Written aside and then moved into place, so a reader never sees half a
    // file and an interrupted save leaves the earlier copy.
    final aside = File('${file.path}.new');
    await aside.parent.create(recursive: true);
    final before = await file.exists() ? await file.length() : 0;
    await aside.writeAsBytes(sealed, flush: true);
    if (generation == _generation) await aside.rename(file.path);
    if (generation != _generation) {
      // Signed out while writing: the copy must not outlive the session.
      await _drop(aside);
      await _drop(file);
      return;
    }
    final total = _total;
    _total = total == null ? null : total + sealed.length - before;
    await _makeRoom(keep: file.path);
  }

  /// The saved file, or null when it was never saved or cannot be read.
  Future<TypedBytes?> get(String id) async {
    await _clearing;
    final generation = _generation;
    final file = await _file(id);
    if (file == null || !await file.exists()) return null;
    final SecretKey? key;
    try {
      key = await _secret(create: false);
    } catch (_) {
      return null; // the key could not be read just now: the file stays
    }
    if (generation != _generation) return null;
    try {
      if (key == null) throw StateError('No key.');
      final secret = await key.extractBytes();
      final raw = await file.readAsBytes();
      final (bytes, type) = raw.length < _large
          ? await _open(secret, id, raw)
          : await Isolate.run(() => _open(secret, id, raw));
      if (generation != _generation) return null;
      // Touched, so making room keeps recently opened files.
      await file.setLastModified(DateTime.now());
      return TypedBytes(bytes: bytes, contentType: type.isEmpty ? null : type);
    } catch (_) {
      // Tampered, truncated or from a wiped key: drop it.
      await _drop(file);
      _total = null;
      return null;
    }
  }

  /// The files opened most recently, newest first, [maxBytes] of them in all:
  /// read, unlocked and handed to [read] in one go off the screen's thread, so
  /// that the app can have them ready before a page asks. [read] must be a
  /// static or top-level function; what it returns null for is left out.
  Future<List<T>> recent<T extends Object>(
      int maxBytes, FutureOr<T?> Function(TypedBytes file) read,
      {int maxFile = 1 << 30}) async {
    await _clearing;
    final generation = _generation;
    final path = (await _dir()).path;
    if (!await Directory(path).exists()) return const [];
    final secret = await (await _secret(create: false))?.extractBytes();
    if (secret == null || generation != _generation) return const [];
    final found =
        await Isolate.run(() => _recent(path, secret, maxBytes, maxFile, read));
    return generation == _generation ? found : const [];
  }

  static Future<List<T>> _recent<T extends Object>(
      String path,
      List<int> secret,
      int maxBytes,
      int maxFile,
      FutureOr<T?> Function(TypedBytes file) read) async {
    final files = [
      for (final entry in Directory(path).listSync())
        if (entry is File && entry.path.endsWith('.bin'))
          (entry, entry.statSync())
    ]..sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
    final found = <T>[];
    var total = 0;
    for (final (file, stat) in files) {
      if (stat.size > maxFile) continue;
      if ((total += stat.size) > maxBytes) break;
      try {
        final id = file.uri.pathSegments.last.replaceAll('.bin', '');
        final (bytes, type) = await _open(secret, id, file.readAsBytesSync());
        final item = await read(TypedBytes(bytes: bytes, contentType: type));
        if (item != null) found.add(item);
      } catch (_) {/* [get] deals with a damaged file */}
    }
    return found;
  }

  /// Marks a file as used now, so that it is not deleted as an old one.
  Future<void> touch(String id) async {
    try {
      await (await _file(id))?.setLastModified(DateTime.now());
    } catch (_) {/* not saved, or already gone */}
  }

  Future<void> remove(String id) async {
    final file = await _file(id);
    if (file == null) return;
    await _drop(file);
    _total = null;
  }

  /// Names of every saved file.
  Future<Set<String>> savedIds() async {
    final dir = await _dir();
    if (!await dir.exists()) return {};
    return {
      await for (final entry in dir.list())
        if (entry is File && entry.path.endsWith('.bin'))
          entry.uri.pathSegments.last.replaceAll('.bin', ''),
    };
  }

  /// Whether a new file would push an older one out.
  Future<bool> get isFull async =>
      (_total ??= (await _sizes()).values.fold<int>(0, (n, s) => n + s.size)) >
      maxTotalBytes * 9 ~/ 10;

  /// Deletes what nobody opened for [unused].
  Future<void> tidy({Duration unused = const Duration(days: 60)}) async {
    final before = DateTime.now().subtract(unused);
    for (final entry in (await _sizes()).entries) {
      if (entry.value.modified.isBefore(before)) await _drop(entry.key);
    }
    _total = null;
  }

  Future<Map<File, FileStat>> _sizes() async {
    final dir = await _dir();
    if (!await dir.exists()) return {};
    return {
      await for (final entry in dir.list())
        if (entry is File) entry: await entry.stat(),
    };
  }

  Future<void> _makeRoom({required String keep}) async {
    final known = _total;
    if (known != null && known <= maxTotalBytes) return;
    final sizes = await _sizes();
    var total = sizes.values.fold<int>(0, (sum, s) => sum + s.size);
    final oldestFirst = sizes.keys.toList()
      ..sort((a, b) => sizes[a]!.modified.compareTo(sizes[b]!.modified));
    for (final file in oldestFirst) {
      if (total <= maxTotalBytes) break;
      if (file.path == keep) continue;
      total -= sizes[file]!.size;
      await _drop(file);
    }
    _total = total;
  }

  static Future<void> _drop(File file) async {
    try {
      await file.delete();
    } catch (_) {/* already gone */}
  }

  Future<void> clear() {
    _generation++;
    _key = null;
    _total = null;
    final wipe = _wipe();
    _clearing = wipe;
    return wipe;
  }

  Future<void> _wipe() async {
    // Key first: without it no saved copy can be decrypted, even before the
    // files themselves are gone.
    try {
      await secure.delete(keyName);
    } catch (_) {}
    try {
      final dir = await _dir();
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  static Future<Uint8List> _seal(
      List<int> secret, String id, String type, Uint8List clear) async {
    final box = await _algorithm.encrypt(clear,
        secretKey: SecretKey(secret), aad: utf8.encode(id));
    final kind = utf8.encode(type);
    if (kind.length > 255) throw ArgumentError('Type too long.');
    return (BytesBuilder(copy: false)
          ..addByte(1) // format version
          ..addByte(kind.length)
          ..add(kind)
          ..add(box.nonce)
          ..add(box.mac.bytes)
          ..add(box.cipherText))
        .takeBytes();
  }

  static Future<(Uint8List, String)> _open(
      List<int> secret, String id, Uint8List raw) async {
    if (raw.isEmpty || raw[0] != 1) throw const FormatException('Unknown.');
    var at = 2 + raw[1];
    final type = utf8.decode(raw.sublist(2, at));
    final nonce = raw.sublist(at, at += 12);
    final mac = Mac(raw.sublist(at, at += 16));
    final clear = await _algorithm.decrypt(
        SecretBox(Uint8List.sublistView(raw, at), nonce: nonce, mac: mac),
        secretKey: SecretKey(secret),
        aad: utf8.encode(id));
    return (clear is Uint8List ? clear : Uint8List.fromList(clear), type);
  }
}
