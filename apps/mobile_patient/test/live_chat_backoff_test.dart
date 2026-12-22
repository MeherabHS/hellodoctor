import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hellodoctor_mobile_patient/core/network/api_client.dart';
import 'package:hellodoctor_mobile_patient/core/network/chat_live.dart';
import 'package:hellodoctor_mobile_patient/core/network/screen_refresh.dart';

class _Store implements TokenStore {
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

void main() {
  // B4 (bug audit 2026-12-22): `1 << failures` wrapped after 62 failures and
  // the app reconnected about every second.
  test('the reconnect delay stays between 1 and 60 seconds forever', () {
    expect(ChatLive.reconnectDelaySeconds(0), 1);
    expect(ChatLive.reconnectDelaySeconds(1), 2);
    expect(ChatLive.reconnectDelaySeconds(5), 32);
    for (var failures = 6; failures <= 200; failures++) {
      expect(ChatLive.reconnectDelaySeconds(failures), 60,
          reason: '$failures failures');
    }
  });

  // B4: the Messages tab stays alive in the shell and held the socket all session.
  test('a hidden screen lets go of the socket and takes it back', () {
    final live = ChatLive(ApiClient(dio: Dio(), tokenStore: _Store()),
        observeLifecycle: false);
    ChatLive.current = live;
    addTearDown(() => ChatLive.current = null);
    final hook = LiveChatHook(wants: (_) => true, onNudge: () {});
    expect(live.holders, 1);
    hook.setHeld(false);
    hook.setHeld(false);
    expect(live.holders, 0, reason: 'released once');
    hook.setHeld(true);
    expect(live.holders, 1);
    hook.dispose();
    expect(live.holders, 0);
    final hidden = LiveChatHook(wants: (_) => true, onNudge: () {})
      ..setHeld(false);
    hidden.dispose();
    expect(live.holders, 0,
        reason: 'disposing a released hook frees nothing twice');
  });

  // B5 (bug audit 2026-12-22): on the Past tab, a route change or app resume
  // stopped the Messages polling for good.
  testWidgets('polling resumes after a route change while switched off',
      (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    var on = false;
    var runs = 0;
    final refresh = ScreenRefresh(() => runs++,
        interval: const Duration(seconds: 30), enabled: () => on);
    refresh.didPushNext(); // another screen opens (timer stopped)
    refresh.didPopNext(); // and closes while this one is still switched off
    on = true; // back to Active
    await tester.pump(const Duration(seconds: 31));
    expect(runs, 1);
    refresh.dispose();
  });
}
