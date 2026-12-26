// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Messages waiting in one conversation, and the consultation it belongs to
/// (none for a Peer Navigator chat).
typedef UnreadChat = ({int count, String? appointment});

/// Asks the server for the conversations that hold unread messages, by id.
typedef UnreadSource = Future<Map<String, UnreadChat>> Function();

/// How many chat messages wait to be read: the red number on the bottom bar
/// and beside each chat (product owner, 2026-12-26). The server knows, so the
/// number is right on every phone of the account. It is asked when something
/// may have changed (signed in, back in the app, a new-message notice), never
/// on a timer of its own, and a chat that was just read is taken off at once.
class UnreadChats extends ValueNotifier<Map<String, UnreadChat>>
    with WidgetsBindingObserver {
  UnreadChats(this._sources)
      : _answers = [for (final _ in _sources) const {}],
        super(const {}) {
    current = this;
  }

  /// The signed-in session's numbers; null while signed out.
  static UnreadChats? current;

  final List<UnreadSource> _sources;

  /// The last answer of each source: one that fails keeps its own.
  final List<Map<String, UnreadChat>> _answers;
  bool _running = false, _closed = false, _busy = false, _again = false;

  int get total => value.values.fold(0, (n, chat) => n + chat.count);
  int of(String conversation) => value[conversation]?.count ?? 0;
  int ofAppointment(String id) => value.values
      .where((chat) => chat.appointment == id)
      .fold(0, (n, chat) => n + chat.count);

  /// Asks for the first time, and again whenever the app comes back. Calling
  /// it once more only asks again.
  void start() {
    if (_closed) return;
    if (!_running) {
      _running = true;
      WidgetsBinding.instance.addObserver(this);
    }
    unawaited(refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  Future<void> refresh() async {
    if (!_running || _closed) return;
    // One question at a time; whatever changed meanwhile is asked once more.
    _again = true;
    if (_busy) return;
    _busy = true;
    try {
      while (_again && !_closed) {
        _again = false;
        final answers = await Future.wait([
          for (final source in _sources)
            Future.sync(source).then<Map<String, UnreadChat>?>((a) => a,
                onError: (Object _) => null)
        ]);
        // A chat read while the question was on its way: that answer is old.
        if (_again || _closed) continue;
        for (final (i, answer) in answers.indexed) {
          if (answer != null) _answers[i] = answer;
        }
        _publish();
      }
    } finally {
      _busy = false;
    }
  }

  /// The numbers belong to somebody else now (another family profile): they go
  /// at once, and the new ones are asked for.
  Future<void> forget() {
    if (!_closed) {
      _answers.fillRange(0, _answers.length, const {});
      _publish();
    }
    return refresh();
  }

  /// What a list on screen was just told by the server, so that it is not
  /// asked twice.
  void known(int source, Map<String, UnreadChat> answer) {
    if (_closed || _busy) return;
    _answers[source] = answer;
    _publish();
  }

  /// The server has recorded that [conversation] was read to its end.
  void read(String conversation) {
    if (_closed) return;
    if (_busy) _again = true;
    for (final (i, answer) in _answers.indexed) {
      if (answer.containsKey(conversation)) {
        _answers[i] = {...answer}..remove(conversation);
      }
    }
    _publish();
  }

  void _publish() {
    final all = {for (final answer in _answers) ...answer};
    if (!mapEquals(all, value)) value = all;
  }

  @override
  void dispose() {
    _closed = true;
    if (identical(current, this)) current = null;
    if (_running) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// Builds with the numbers of the signed-in session, and again when they
/// change; with null when nobody counts (signed out, tests).
class UnreadChatsBuilder extends StatelessWidget {
  const UnreadChatsBuilder({super.key, required this.builder});
  final Widget Function(BuildContext context, UnreadChats? unread) builder;

  @override
  Widget build(BuildContext context) {
    final unread = UnreadChats.current;
    if (unread == null) return builder(context, null);
    return ListenableBuilder(
        listenable: unread, builder: (context, _) => builder(context, unread));
  }
}
