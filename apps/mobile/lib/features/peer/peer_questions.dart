// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';
import '../../core/widgets/kenyan_ring.dart';
import '../doctor/doctor_models.dart' show QnaDto;
import '../doctor/doctor_pages.dart' show QnaRole, QnaTriage;
import 'peer_repository.dart';

/// Open questions patients sent to Peer Navigators, on the doctors' own
/// screen and frosted page (product owner, 2026-12-24).
class PeerQuestionsPage extends StatefulWidget {
  const PeerQuestionsPage({super.key, required this.repo});
  final PeerRepository repo;
  @override
  State<PeerQuestionsPage> createState() => _PeerQuestionsPageState();
}

class _PeerQuestionsPageState extends State<PeerQuestionsPage> {
  List<QnaDto> _questions = const [];
  bool _loading = true, _refreshing = false, _failed = false;
  DateTime? _updated;
  int _turn = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  /// Waiting questions are asked for on their own, so newer answered ones
  /// can never push an old one off the list.
  Future<void> _refresh() async {
    final turn = ++_turn;
    if (mounted) setState(() => _refreshing = true);
    List<QnaDto>? loaded;
    try {
      final open = await widget.repo.questions('OPEN');
      final answered = await widget.repo.questions('ANSWERED');
      // One answered in between is in both lists: the answered one counts.
      loaded = {
        for (final q in [...open, ...answered]) q.id: q
      }.values.toList()
        ..sort((a, b) => (b.createdAt ?? '').compareTo(a.createdAt ?? ''));
    } catch (_) {/* shown as failed below */}
    // Only the latest load counts: an older one can miss a new answer.
    if (!mounted || turn != _turn) return;
    setState(() {
      _loading = _refreshing = false;
      _failed = loaded == null;
      if (loaded != null) {
        _questions = loaded;
        _updated = DateTime.now();
      }
    });
  }

  @override
  Widget build(BuildContext context) => Theme(
      data: Theme.of(context).brightness == Brightness.dark
          ? DoctorTokens.doctorDarkTheme()
          : DoctorTokens.doctorTheme(),
      child: KenyanRingBackdrop(
          child: QnaTriage(
              role: QnaRole.peer,
              questions: _questions,
              loading: _loading,
              refreshing: _refreshing,
              failed: _failed,
              lastUpdated: _updated,
              onRefresh: _refresh,
              onAnswer: widget.repo.answerQuestion)));
}
