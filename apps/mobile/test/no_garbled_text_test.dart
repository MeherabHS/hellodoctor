// Bug audit Care M3 (2026-12-22): the call screen showed "â€¦" instead of
// "…": text saved in the wrong encoding. No source file may carry it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no garbled characters in the app text', () {
    // "â€" starts the garbled form of … — ’ “ ”; "Ã" starts that of é and
    // other accented letters.
    final garbled = RegExp('â€|Ã[\u0080-¿]');
    final found = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (garbled.hasMatch(lines[i])) found.add('${file.path}:${i + 1}');
      }
    }
    expect(found, isEmpty);
  });
}
