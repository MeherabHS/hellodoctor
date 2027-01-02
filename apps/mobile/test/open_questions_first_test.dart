// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile/features/doctor/doctor_repository.dart';

import 'fake_server.dart';

/// Edge cases 2027-01-01, EC-10: Care asked for the newest 25 questions of any
/// kind, so 25 newer answered ones hid every question still waiting.
void main() {
  Map<String, dynamic> question(String id, String status) => {
        'id': id,
        'question_text': 'Question $id',
        'status': status,
        'created_at': '2027-01-01T08:00:00Z',
      };

  test('waiting questions are asked for on their own', () async {
    final asked = <Map<String, dynamic>>[];
    final server = FakeServer();
    server.answers['/doctor/qna/questions'] = (Map<String, dynamic> q) {
      asked.add(q);
      return q['status'] == 'OPEN'
          ? [question('old', 'OPEN'), question('just', 'OPEN')]
          // Answered by a colleague between the two requests.
          : [question('just', 'ANSWERED'), question('done', 'ANSWERED')];
    };
    final all = await DoctorRepository(server.api).questions();
    expect({for (final q in all) q.id: q.status},
        {'old': 'OPEN', 'just': 'ANSWERED', 'done': 'ANSWERED'});
    expect({for (final q in asked) '${q['status']} ${q['limit']}'},
        {'OPEN 100', 'ANSWERED 25'});
  });
}
