// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:hellodoctor_mobile_patient/core/network/paged_list.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final everybody = List.generate(150, (i) => i);
  late List<(int, int)> asked;
  Future<(List<int>, int)> server(int limit, int offset) async {
    asked.add((limit, offset));
    return (
      everybody.skip(offset).take(limit.clamp(1, 100)).toList(),
      everybody.length
    );
  }

  setUp(() => asked = []);

  test('the list arrives in parts, each person once', () async {
    final list = PagedList<int>(server, idOf: (x) => x);
    await list.first();
    expect(list.items, everybody.take(25));
    while (list.hasMore) {
      await list.more();
    }
    expect(list.items, everybody);
    expect(asked.length, 6);
    await list.more();
    expect(asked.length, 6, reason: 'nothing is asked for after the end');
  });

  test('reading it again keeps everybody who was on the screen', () async {
    final list = PagedList<int>(server, idOf: (x) => x);
    await list.first();
    while (list.hasMore) {
      await list.more();
    }
    await list.again();
    expect(asked.last, (100, 0));
    expect(list.items, everybody);
    expect(list.hasMore, isFalse);
  });

  test('a failed part keeps the list and can be asked for again', () async {
    var down = false;
    final list = PagedList<int>(
        (limit, offset) =>
            down ? Future.error('offline') : server(limit, offset),
        idOf: (x) => x);
    await list.first();
    down = true;
    await list.more();
    expect(list.items!.length, 25);
    expect(list.error, 'offline');
    down = false;
    await list.more();
    expect(list.items!.length, 50);
    expect(list.error, isNull);
  });

  test('the answer to an older search is dropped', () async {
    final answers = <Completer<(List<int>, int)>>[];
    final list = PagedList<int>((_, __) {
      answers.add(Completer());
      return answers.last.future;
    }, idOf: (x) => x);
    final old = list.first(), latest = list.first();
    answers[1].complete(([2], 1));
    await latest;
    answers[0].complete(([1], 1));
    await old;
    expect(list.items, [2]);
  });
}
