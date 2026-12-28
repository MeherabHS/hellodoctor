// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/foundation.dart';

/// One file the patient attached to the consultation.
typedef CallFile = ({String id, String? mimeType});

/// The patient's files during a call (product owner, 2026-12-28): asked for
/// when the call starts and again while it runs, so that a file attached in
/// the waiting room shows up in front of the doctor. The server decides each
/// time whether this doctor may see them; nothing is kept on the phone.
class CallFiles extends ChangeNotifier {
  CallFiles(this._load, this._seen);
  final Future<List<CallFile>> Function() _load;

  /// Files already shown to this doctor since signing in, so that joining the
  /// call again does not announce them twice.
  final Set<String> _seen;

  List<CallFile> files = const [];
  bool _busy = false, _closed = false;

  bool isNew(CallFile file) => !_seen.contains(file.id);
  int get unseen => files.where(isNew).length;

  /// A failed answer keeps the files that are shown; the next one follows.
  Future<void> refresh() async {
    if (_busy || _closed) return;
    _busy = true;
    try {
      final next = await _load();
      if (_closed || listEquals(next, files)) return;
      files = next;
      notifyListeners();
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  /// The doctor is looking at them.
  void markSeen() {
    if (_closed || unseen == 0) return;
    _seen.addAll([for (final file in files) file.id]);
    notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }
}
