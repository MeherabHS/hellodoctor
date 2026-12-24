// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';

import '../../core/network/keep_fresh.dart';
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
  late List<QnaDto> _questions = _joined(
      widget.repo.savedQuestions('OPEN') ?? const [],
      widget.repo.savedQuestions('ANSWERED') ?? const []);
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
  ///
  /// [quiet]: the open page is brought up to date without saying so, and a
  /// failure leaves it as it is.
  Future<void> _refresh({bool quiet = false}) async {
    if (quiet && (_refreshing || _failed)) return;
    final turn = ++_turn;
    if (mounted && !quiet) setState(() => _refreshing = true);
    List<QnaDto>? loaded;
    try {
      // Together: one after the other took twice as long.
      final both = await Future.wait(
          [widget.repo.questions('OPEN'), widget.repo.questions('ANSWERED')]);
      loaded = _joined(both[0], both[1]);
    } catch (_) {/* shown as failed below */}
    // Only the latest load counts: an older one can miss a new answer.
    if (!mounted || turn != _turn || (quiet && loaded == null)) return;
    setState(() {
      _loading = _refreshing = false;
      _failed = loaded == null;
      if (loaded != null) {
        _questions = loaded;
        _updated = DateTime.now();
      }
    });
  }

  /// One answered in between is in both lists: the answered one counts.
  static List<QnaDto> _joined(List<QnaDto> open, List<QnaDto> answered) => {
        for (final q in [...open, ...answered]) q.id: q
      }.values.toList()
        ..sort((a, b) => (b.createdAt ?? '').compareTo(a.createdAt ?? ''));

  @override
  Widget build(BuildContext context) => Theme(
      data: Theme.of(context).brightness == Brightness.dark
          ? DoctorTokens.doctorDarkTheme()
          : DoctorTokens.doctorTheme(),
      child: KenyanRingBackdrop(
          child: KeepFresh(
              refresh: () => _refresh(quiet: true),
              child: QnaTriage(
                  role: QnaRole.peer,
                  questions: _questions,
                  loading: _loading,
                  refreshing: _refreshing,
                  failed: _failed,
                  lastUpdated: _updated,
                  onRefresh: _refresh,
                  onAnswer: widget.repo.answerQuestion))));
}
