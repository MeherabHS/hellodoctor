// What the app does when an answer gets lost on a weak network.
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/retry_key.dart';
import 'package:hellodoctor_mobile_patient/core/video/call_reports.dart';

void main() {
  test('the same content keeps its key for two minutes', () {
    final key = RetryKey();
    final at = DateTime(2026, 12, 28, 10);
    final first = key.of('Yes', now: at);
    expect(key.of('Yes', now: at.add(const Duration(seconds: 119))), first);
    expect(key.of('No', now: at), isNot(first));
    final again = key.of('Yes', now: at);
    expect(again, isNot(first));
    // Minutes later a second "Yes" is meant.
    expect(
        key.of('Yes', now: at.add(const Duration(minutes: 2))), isNot(again));
    // A phone clock that was put back does not keep a key for ever.
    expect(
        key.of('Yes', now: at.subtract(const Duration(days: 1))), isNot(again));
    final sent = key.of('Yes', now: at);
    key.answered();
    expect(key.of('Yes', now: at), isNot(sent));
  });

  testWidgets('call reports arrive in order, also after a gap', (tester) async {
    final reports = CallReports();
    final arrived = <String>[], lost = <Object>[];
    var down = 2;
    Future<void> report(String name, {Object? always}) =>
        reports.send(() async {
          if (always != null) throw always;
          if (down-- > 0) throw const ApiException(null, 'offline');
          arrived.add(name);
        }, (error, _) => lost.add(error));

    report('joined');
    report('left');
    await tester.pump(const Duration(seconds: 1));
    expect(arrived, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 5));
    expect(arrived, ['joined', 'left']);

    // Refused for good: given up at once, and the next one still goes.
    report('refused', always: const ApiException(404, 'gone'));
    report('joined again');
    await tester.pump();
    expect(lost, hasLength(1));
    expect(arrived.last, 'joined again');

    // Not for ever either.
    report('away', always: const ApiException(503, 'down'));
    await tester.pump(const Duration(seconds: 60));
    for (final wait in [2, 5, 15, 30]) {
      await tester.pump(Duration(seconds: wait));
    }
    expect(lost, hasLength(2));
  });
}
