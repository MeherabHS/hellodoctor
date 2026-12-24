import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/cache/encrypted_file_store.dart';
import 'package:hellodoctor_mobile_patient/core/cache/first_preparation.dart';
import 'package:hellodoctor_mobile_patient/core/cache/saved_content.dart';
import 'package:hellodoctor_mobile_patient/core/cache/saved_photos.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:image/image.dart' as img;

/// What the app keeps on the phone: pages and photos (product owner,
/// 2026-12-24). Encrypted, small, gone at sign-out, never downloaded twice.
class _Tokens implements TokenStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> clear() async => values.clear();
}

Uint8List _noise(int length, [int seed = 1]) {
  final random = Random(seed);
  return Uint8List.fromList(
      [for (var i = 0; i < length; i++) random.nextInt(256)]);
}

void main() {
  late Directory phone;
  late _Tokens tokens;

  EncryptedFileStore store(String folder, {int cap = 5 * 1024 * 1024}) =>
      EncryptedFileStore(tokens,
          folder: folder,
          keyName: '${folder}_key',
          maxTotalBytes: cap,
          directory: () async => Directory('${phone.path}/$folder'));

  /// Everything there, also a copy still being written.
  List<File> allFiles(String folder) {
    final dir = Directory('${phone.path}/$folder');
    return dir.existsSync()
        ? dir.listSync().whereType<File>().toList()
        : const [];
  }

  /// The finished copies.
  List<File> files(String folder) =>
      allFiles(folder).where((f) => f.path.endsWith('.bin')).toList();

  /// Saving goes on behind the page; waits until [done].
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 400 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'Not saved in time.');
  }

  /// The app is closed and opened again: memory is empty, the phone is not.
  Future<void> restart() async {
    SavedContent.store = null;
    SavedPhotos.store = null;
    await SavedContent.clear();
    await SavedPhotos.clear();
    final content = store('content'), photos = store('photos');
    SavedContent.store = content;
    SavedPhotos.store = photos;
    await SavedContent.getReady(content);
    await SavedPhotos.getReady(photos);
  }

  setUp(() {
    phone = Directory.systemTemp.createTempSync('saved_copies');
    tokens = _Tokens();
    SavedContent.store = store('content');
    SavedPhotos.store = store('photos');
    FirstPreparation.pause = Duration.zero;
  });

  tearDown(() async {
    await SavedContent.clear();
    await SavedPhotos.clear();
    SavedContent.store = null;
    SavedPhotos.store = null;
    SavedPhotos.now = DateTime.now;
    try {
      phone.deleteSync(recursive: true);
    } catch (_) {/* Windows may still hold it */}
  });

  group('pages', () {
    test('are there again after a restart, compressed and unreadable on disk',
        () async {
      final rows = [
        for (var i = 0; i < 200; i++) {'id': '$i', 'name': 'Siaya Hospital'}
      ];
      expect(SavedContent.write('/facilities', rows), isTrue);
      await until(() => files('content').isNotEmpty);
      final raw = files('content').single.readAsBytesSync();
      expect(raw.length, lessThan(jsonEncode(rows).length ~/ 4));
      expect(latin1.decode(raw), isNot(contains('Siaya')));
      expect(files('content').single.path, isNot(contains('facilities')));

      await restart();
      expect(SavedContent.peek('/facilities'), rows);
    });

    test('an unchanged answer is not written again, a changed one is',
        () async {
      SavedContent.write('/slots', [1, 2]);
      await until(() => files('content').isNotEmpty);
      final first = files('content').single.readAsBytesSync();
      expect(SavedContent.write('/slots', [1, 2]), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(files('content').single.readAsBytesSync(), first);
      expect(SavedContent.write('/slots', [2]), isTrue);
      expect(SavedContent.peek('/slots'), [2]);
      await until(() => !_same(files('content').single, first));
      await restart();
      expect(SavedContent.peek('/slots'), [2]);
    });

    test('each family profile has its own copy', () {
      final mine = SavedContent.keyOf('/a', {'status': 'past'});
      final child =
          SavedContent.keyOf('/a', {'profile_id': 'kid', 'status': 'past'});
      SavedContent.write(mine, ['mine']);
      expect(SavedContent.peek(child), isNull);
      expect(SavedContent.keyOf('/a', {'status': 'past', 'profile_id': 'kid'}),
          child);
    });

    test('only an answer of the last moments counts as recent', () async {
      SavedContent.write('/peer/requests', ['r1']);
      expect(SavedContent.isRecent('/peer/requests'), isTrue);
      expect(SavedContent.isRecent('/peer/requests', Duration.zero), isFalse);
      await until(() => files('content').isNotEmpty);
      SavedContent.outdate('/peer/requests');
      expect(SavedContent.isRecent('/peer/requests'), isFalse);
      expect(SavedContent.peek('/peer/requests'), ['r1']);
      await restart();
      expect(SavedContent.peek('/peer/requests'), ['r1']);
      expect(SavedContent.isRecent('/peer/requests'), isFalse);
    });

    test('a copy from another version of the app is ignored', () {
      SavedContent.write('/doctors', [
        {'other': 'shape'}
      ]);
      expect(SavedContent.list('/doctors', (j) => j['id'] as String), isNull);
      expect(SavedContent.one('/doctors', (j) => j), isNull);
    });

    test('sign-out leaves nothing, not even what was being saved', () async {
      SavedContent.write('/a', ['kept']);
      await until(() => files('content').isNotEmpty);
      SavedContent.write('/b', ['on its way']);
      await SavedContent.clear();
      expect(SavedContent.peek('/a'), isNull);
      expect(tokens.values, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(allFiles('content'), isEmpty);
      expect(tokens.values, isEmpty);
      await restart();
      expect(SavedContent.peek('/a'), isNull);
      expect(SavedContent.peek('/b'), isNull);
    });
  });

  group('files', () {
    test('two saves at once share one key', () async {
      final s = store('docs');
      await Future.wait([
        for (var i = 0; i < 6; i++)
          s.put('d$i', TypedBytes(bytes: _noise(50, i), contentType: 't')),
      ]);
      final again = store('docs');
      for (var i = 0; i < 6; i++) {
        expect((await again.get('d$i'))?.bytes, _noise(50, i));
      }
    });

    test('stay under the limit: the one opened longest ago goes', () async {
      final s = store('docs', cap: 10 * 1024);
      final start = DateTime.now().subtract(const Duration(hours: 1));
      for (var i = 0; i < 3; i++) {
        await s.put('d$i', TypedBytes(bytes: _noise(3000), contentType: null));
        File('${phone.path}/docs/d$i.bin')
            .setLastModifiedSync(start.add(Duration(minutes: i)));
      }
      expect(await s.get('d0'), isNotNull); // opened: now the newest
      await s.put('d3', TypedBytes(bytes: _noise(3000), contentType: null));
      expect(await s.savedIds(), {'d0', 'd2', 'd3'});
    });

    test('unused for 60 days are deleted', () async {
      final s = store('docs');
      await s.put('old', TypedBytes(bytes: _noise(9), contentType: null));
      await s.put('new', TypedBytes(bytes: _noise(9), contentType: null));
      File('${phone.path}/docs/old.bin').setLastModifiedSync(
          DateTime.now().subtract(const Duration(days: 61)));
      await s.tidy();
      expect(await s.savedIds(), {'new'});
    });

    test('a swapped or damaged file is never opened', () async {
      final s = store('docs');
      await s.put('a', TypedBytes(bytes: _noise(40), contentType: null));
      await s.put('b', TypedBytes(bytes: _noise(40, 2), contentType: null));
      File('${phone.path}/docs/a.bin').copySync('${phone.path}/docs/b.bin');
      expect(await s.get('b'), isNull);
      File('${phone.path}/docs/a.bin').writeAsBytesSync([1, 0, 3]);
      expect(await s.get('a'), isNull);
    });
  });

  group('photos', () {
    test('are downloaded once, also after a restart', () async {
      var downloads = 0;
      Future<List<int>> download() async {
        downloads++;
        return _noise(5000);
      }

      expect(await SavedPhotos.load('/d/1/photo', download), _noise(5000));
      expect(SavedPhotos.peek('/d/1/photo'), isNotNull);
      await SavedPhotos.load('/d/1/photo', download);
      await until(() => files('photos').isNotEmpty);
      await restart();
      // In memory before a page asks: it is there in the first frame.
      expect(SavedPhotos.peek('/d/1/photo'), _noise(5000));
      await SavedPhotos.load('/d/1/photo', download);
      expect(downloads, 1);
    });

    test('a picture from a chat is read when it is opened', () async {
      var downloads = 0;
      Future<List<int>> download() async => _noise(100 + ++downloads);
      await SavedPhotos.load('/chat/1/messages/2/x', download, fixed: true);
      await until(() => files('photos').isNotEmpty);
      await restart();
      expect(SavedPhotos.peek('/chat/1/messages/2/x'), isNull);
      expect(
          await SavedPhotos.load('/chat/1/messages/2/x', download, fixed: true),
          _noise(101));
      expect(downloads, 1);
    });

    test('several avatars of one person cause one download', () async {
      var downloads = 0;
      final wait = Completer<void>();
      Future<List<int>> download() async {
        downloads++;
        await wait.future;
        return _noise(10);
      }

      final all = [
        for (var i = 0; i < 5; i++) SavedPhotos.load('/p', download)
      ];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      wait.complete();
      expect((await Future.wait(all)).toSet(), hasLength(1));
      expect(downloads, 1);
    });

    test('a failed download is tried again', () async {
      await expectLater(
          SavedPhotos.load('/p', () async => throw Exception('offline')),
          throwsException);
      expect(await SavedPhotos.load('/p', () async => _noise(10)), _noise(10));
    });

    test('at most four are downloaded at a time', () async {
      var running = 0, most = 0;
      await Future.wait([
        for (var i = 0; i < 12; i++)
          SavedPhotos.load('/p$i', () async {
            most = max(most, ++running);
            await Future<void>.delayed(const Duration(milliseconds: 5));
            running--;
            return _noise(10, i);
          })
      ]);
      expect(most, 4);
    });

    test('a changed photo replaces the saved one while that is showing',
        () async {
      final start = DateTime.now();
      SavedPhotos.now = () => start;
      await SavedPhotos.load('/p', () async => _noise(10));
      SavedPhotos.now = () => start.add(const Duration(minutes: 61));
      final before = SavedPhotos.changes.value;
      // At once the saved one, without waiting for the network.
      expect(
          await SavedPhotos.load('/p', () async => _noise(10, 2)), _noise(10));
      await until(() => SavedPhotos.changes.value > before);
      expect(SavedPhotos.peek('/p'), _noise(10, 2));
    });

    test('a photo with its version in the address is never asked for again',
        () async {
      final start = DateTime.now();
      SavedPhotos.now = () => start;
      await SavedPhotos.load('/p?v=1', () async => _noise(10), fixed: true);
      SavedPhotos.now = () => start.add(const Duration(days: 9));
      var asked = false;
      await SavedPhotos.load('/p?v=1', () async {
        asked = true;
        return _noise(10);
      }, fixed: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(asked, isFalse);
    });

    test('no longer allowed: the saved photo goes; no connection: it stays',
        () async {
      final start = DateTime.now();
      SavedPhotos.now = () => start;
      await SavedPhotos.load('/p', () async => _noise(10));
      await until(() => files('photos').isNotEmpty);
      SavedPhotos.now = () => start.add(const Duration(hours: 2));
      await SavedPhotos.load('/p', () async => throw Exception('offline'));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(SavedPhotos.peek('/p'), isNotNull);
      await SavedPhotos.load(
          '/p', () async => throw const ApiException(403, 'No.'));
      await until(() => SavedPhotos.peek('/p') == null);
      await until(() => files('photos').isEmpty);
    });

    test('a large decorative photo is saved small, a medical one unchanged',
        () async {
      final wide = img.Image(width: 1600, height: 900);
      final random = Random(4);
      for (final p in wide) {
        p.setRgb(random.nextInt(256), p.x % 256, p.y % 256);
      }
      final large = Uint8List.fromList(img.encodeJpg(wide, quality: 95));
      final small = SavedPhotos.shrunk(large);
      expect(small.length, lessThan(large.length ~/ 2));
      expect(img.decodeImage(small)!.width, 960);

      await SavedPhotos.load('/rx', () async => large, fixed: true);
      await until(() => files('photos').isNotEmpty);
      await restart();
      expect(
          await SavedPhotos.load('/rx', () async => fail('Downloaded again.'),
              fixed: true),
          large);
    });

    test('sign-out: a download still on its way is not kept', () async {
      final wait = Completer<List<int>>();
      final load = SavedPhotos.load('/p', () => wait.future);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await SavedPhotos.clear();
      wait.complete(_noise(10));
      expect(await load, isNull);
      expect(SavedPhotos.peek('/p'), isNull);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(allFiles('photos'), isEmpty);
    });
  });

  group('the first preparation', () {
    test('runs once after installing, not at later starts', () async {
      var steps = 0;
      Future<void> run() => FirstPreparation.run([
            () async => steps++,
            () async => steps++,
          ], still: () => true);
      await run();
      expect(steps, 2);
      await run();
      await until(() => files('content').isNotEmpty);
      await restart();
      await run();
      expect(steps, 2);
    });

    test('goes on at the next start when the connection was lost', () async {
      var steps = 0, online = false;
      Future<void> run() => FirstPreparation.run([
            () async => steps++,
            () async {
              if (!online) throw const ApiException(0, 'offline');
              steps++;
            },
          ], still: () => true);
      await run();
      expect(steps, 1);
      online = true;
      await run();
      expect(steps, 3);
    });

    test('a page this account may not see does not stop the others', () async {
      var steps = 0;
      await FirstPreparation.run([
        () async => throw const ApiException(403, 'No.'),
        () async => steps++,
      ], still: () => true);
      expect(steps, 1);
      expect(await SavedContent.has('first-preparation-1'), isTrue);
    });

    test('stops at sign-out; the next account gets its own', () async {
      var steps = 0, signedIn = true;
      await FirstPreparation.run([
        () async {
          steps++;
          signedIn = false;
          await SavedContent.clear();
        },
        () async => steps++,
      ], still: () => signedIn);
      expect(steps, 1);
      expect(await SavedContent.has('first-preparation-1'), isFalse);
      await FirstPreparation.run([() async => steps++], still: () => true);
      expect(steps, 2);
    });
  });
}

bool _same(File file, List<int> bytes) {
  try {
    final now = file.readAsBytesSync();
    return now.length == bytes.length &&
        [for (var i = 0; i < now.length; i++) now[i] == bytes[i]]
            .every((e) => e);
  } catch (_) {
    return true; // just being replaced
  }
}
