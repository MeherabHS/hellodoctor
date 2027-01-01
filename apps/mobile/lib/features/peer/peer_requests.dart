// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/time/server_clock.dart';
import '../../core/widgets/hold_to_confirm.dart';
import '../../core/theme/care_colors.dart';
import 'package:flutter/material.dart';

import '../../core/network/api_client.dart';
import '../../core/network/keep_fresh.dart';
import '../../core/widgets/motion.dart';
import '../../core/widgets/person_photo.dart';
import 'peer_chats.dart';
import 'peer_referral.dart';
import 'peer_repository.dart';
import 'peer_ui.dart';

/// "Today, 2:12 AM".
String _when(DateTime t) => '${peerDayLabel(t)}, ${peerTime(t)}';
String _mode(PeerInboxItem r) => r.isCall ? 'Call' : 'Chat';

/// "3 h 5 min left to reply": a request closes by itself at its start time.
String _replyLeft(PeerInboxItem r) {
  final left = r.start.difference(ServerClock.now());
  final time = left.inHours >= 24
      ? (left.inDays == 1 ? '1 day' : '${left.inDays} days')
      : left.inMinutes >= 60
          ? '${left.inHours} h ${left.inMinutes % 60} min'
          : '${left.inMinutes < 1 ? 1 : left.inMinutes} min';
  return '$time left to reply';
}

/// Asks for an optional note, then declines. Returns true when declined.
Future<bool> peerDecline(
    BuildContext context, PeerRepository repo, PeerInboxItem r) async {
  final note = await peerPromptText(context,
      title: 'Decline this request?',
      hint: 'Optional note, e.g. a better time',
      confirm: 'Hold to decline',
      hold: true,
      fieldKey: const ValueKey('peer-decline-note'),
      confirmKey: const ValueKey('peer-decline-confirm'));
  if (note == null) return false;
  try {
    await repo.decide(r.id, 'decline', note: note);
    if (context.mounted) peerToast(context, 'Request declined.');
    return true;
  } catch (e) {
    if (context.mounted) peerToast(context, peerErrorText(e));
    return false;
  }
}

// ---------------------------------------------------------------------------
// Support Requests (references 02 and 02b)
// ---------------------------------------------------------------------------

/// What still needs the peer first: waiting requests and sessions to come,
/// soonest first. Then the finished ones, latest first; oldest first put an
/// accepted session below every one before it (edge cases 2027-01-01, EC-13).
List<PeerInboxItem> peerRequestsInOrder(
    List<PeerInboxItem> items, DateTime now) {
  int rank(PeerInboxItem r) => r.isPending
      ? 0
      : r.status == 'ACCEPTED' && r.end.isAfter(now)
          ? 1
          : 2;
  return [...items]..sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      if (byRank != 0) return byRank;
      return rank(a) == 2
          ? b.start.compareTo(a.start)
          : a.start.compareTo(b.start);
    });
}

class PeerRequestsTab extends StatefulWidget {
  const PeerRequestsTab(
      {super.key, required this.repo, required this.onSetAvailability});
  final PeerRepository repo;
  final VoidCallback onSetAvailability;
  @override
  State<PeerRequestsTab> createState() => _PeerRequestsTabState();
}

class _PeerRequestsTabState extends State<PeerRequestsTab> {
  /// Requests loaded moments ago (by Home) are shown at once; older ones are
  /// not, because they can be answered here.
  late Future<List<PeerInboxItem>> _load;
  @override
  void initState() {
    super.initState();
    final recent = widget.repo.recentRequests;
    _load = recent == null ? widget.repo.requests() : peerFresh(recent);
    if (recent != null) _refresh();
  }

  int tab = 0; // 0 Pending, 1 Accepted, 2 All Requests
  bool banner = true, searching = false;
  String query = '', mode = 'ALL';
  String? _busy;
  void _reload() => setState(() {
        _load = widget.repo.requests();
      });

  /// New requests appear, and answered or cancelled ones leave, while the
  /// page is open. A failure leaves the list as it is.
  Future<void> _refresh() async {
    if (_busy != null) return;
    try {
      final items = await widget.repo.requests();
      if (mounted && _busy == null) {
        setState(() {
          _load = peerFresh(items);
        });
      }
    } catch (_) {/* the next time */}
  }

  Future<void> _accept(PeerInboxItem r) async {
    setState(() => _busy = r.id);
    try {
      await widget.repo.decide(r.id, 'accept');
      if (mounted) {
        peerToast(context, 'Request accepted. The chat is open.',
            success: true);
      }
      _reload();
    } catch (e) {
      if (mounted) {
        final accepted = await _nowAccepted(r);
        if (!mounted) return;
        accepted
            ? peerToast(context, 'Request accepted. The chat is open.',
                success: true)
            : peerToast(context, peerErrorText(e));
        // It may have been answered or cancelled meanwhile.
        _reload();
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  /// Whether [r] is accepted on the server after all: the reply to the first
  /// try can be lost, and a second one is then refused as already answered.
  Future<bool> _nowAccepted(PeerInboxItem r) async {
    try {
      final items = await widget.repo.requests();
      return items.any((i) => i.id == r.id && i.status == 'ACCEPTED');
    } catch (_) {
      return false;
    }
  }

  Future<void> _decline(PeerInboxItem r) async {
    setState(() => _busy = r.id);
    final done = await peerDecline(context, widget.repo, r);
    if (!mounted) return;
    setState(() => _busy = null);
    if (done) _reload();
  }

  Future<void> _open(PeerInboxItem r) async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PeerRequestDetailPage(repo: widget.repo, request: r)));
    _reload();
  }

  void _openChat(PeerInboxItem r) => Navigator.of(context)
      .push(MaterialPageRoute(
          builder: (_) => PeerChatPage(
              repo: widget.repo,
              chatId: r.conversationId!,
              requestId: r.id,
              name: r.patientName,
              status: r.status,
              callClosed: r.callClosed)))
      .then((_) => _reload());

  Future<void> _filter() async {
    final picked = await showModalBottomSheet<String>(
        context: context,
        builder: (c) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              const ListTile(
                  title: Text('Requested mode',
                      style: TextStyle(fontWeight: FontWeight.w800))),
              for (final (value, label) in [
                ('ALL', 'All modes'),
                ('CHAT', 'Chat'),
                ('CALL', 'Call'),
              ])
                ListTile(
                    key: ValueKey('peer-filter-$value'),
                    title: Text(label),
                    trailing: mode == value
                        ? Icon(Icons.check_rounded,
                            color: context.care.peerGreenInk)
                        : null,
                    onTap: () => Navigator.pop(c, value)),
            ])));
    if (picked != null) setState(() => mode = picked);
  }

  bool _matches(PeerInboxItem r) {
    final q = query.trim().toLowerCase();
    return (mode == 'ALL' || r.supportType == mode) &&
        (q.isEmpty ||
            r.patientName.toLowerCase().contains(q) ||
            r.topic.toLowerCase().contains(q));
  }

  Widget _pendingBanner() => Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: PeerCard(
          color: context.care
              .pick(const Color(0xFFEAF6EF), CareDark.highlightSoft),
          padding: const EdgeInsets.fromLTRB(14, 14, 6, 14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
                width: 52,
                height: 46,
                decoration: BoxDecoration(
                    color: context.care
                        .pick(const Color(0xFFD5F0E0), CareDark.highlight),
                    shape: BoxShape.circle),
                child: Icon(Icons.handshake_outlined,
                    color: context.care.peerGreenInk, size: 25)),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text('Pending Requests',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: context.care.navy)),
                  const SizedBox(height: 3),
                  Text(
                      'Review request details and accept to start a support conversation.',
                      style: TextStyle(
                          fontSize: 12.5,
                          height: 1.35,
                          color: context.care.grey)),
                ])),
            IconButton(
                key: const ValueKey('peer-requests-banner-close'),
                tooltip: 'Dismiss',
                onPressed: () => setState(() => banner = false),
                icon: Icon(Icons.close_rounded, color: context.care.grey)),
          ])));

  @override
  Widget build(BuildContext context) => KeepFresh(
      refresh: _refresh,
      every: const Duration(seconds: 30),
      child: RefreshIndicator(
          onRefresh: () async {
            _reload();
            await _load;
          },
          child: PeerLoader<List<PeerInboxItem>>(
              future: _load,
              onRetry: _reload,
              // Starts where the cards will be, below the title and tabs.
              firstLoad: const Skeleton(
                  count: 3,
                  height: 236,
                  radius: 22,
                  gap: 14,
                  padding: EdgeInsets.fromLTRB(16, 126, 16, 0)),
              builder: (loaded) {
                final items = peerRequestsInOrder(loaded, ServerClock.now());
                final pending = items.where((r) => r.isPending).toList();
                final accepted = items
                    .where((r) =>
                        r.status == 'ACCEPTED' || r.status == 'COMPLETED')
                    .toList();
                final shown =
                    [pending, accepted, items][tab].where(_matches).toList();
                return ListView(padding: peerTabEnd(context), children: [
                  PeerHeader(
                      title: 'Support Requests',
                      subtitle: 'Review and respond to peer support requests',
                      actions: [
                        PeerCircleButton(
                            key: const ValueKey('peer-requests-search'),
                            icon: Icons.search_rounded,
                            tooltip: 'Search',
                            active: searching,
                            onTap: () => setState(() {
                                  searching = !searching;
                                  if (!searching) query = '';
                                })),
                        PeerCircleButton(
                            key: const ValueKey('peer-requests-filter'),
                            icon: Icons.filter_alt_outlined,
                            tooltip: 'Filter',
                            active: mode != 'ALL',
                            onTap: _filter),
                      ]),
                  if (searching)
                    Padding(
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                        child: TextField(
                            key: const ValueKey('peer-requests-query'),
                            autofocus: true,
                            onChanged: (v) => setState(() => query = v),
                            decoration: InputDecoration(
                                hintText: 'Search by name or topic',
                                prefixIcon: const Icon(Icons.search_rounded),
                                filled: true,
                                fillColor: context.care.surface,
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(24),
                                    borderSide: BorderSide(
                                        color: context.care.line))))),
                  PeerPillTabs(
                      labels: const ['Pending', 'Accepted', 'All Requests'],
                      selected: tab,
                      counts: {0: pending.length, 1: accepted.length},
                      onSelected: (i) => setState(() => tab = i)),
                  if (items.isEmpty)
                    Appear(
                        child: PeerEmptyState(
                            asset: 'assets/peer/empty_requests.webp',
                            title: 'No support requests yet',
                            body:
                                'When patients send you a support request, it will appear here for your review.',
                            action: 'Set Availability',
                            actionIcon: Icons.notifications_none_rounded,
                            onAction: widget.onSetAvailability,
                            footer: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.edit_calendar_outlined,
                                      color: context.care.grey),
                                  const SizedBox(width: 10),
                                  Flexible(
                                      child: Text(
                                          'Or create support slots from Schedule',
                                          style: TextStyle(
                                              fontSize: 14,
                                              color: context.care.grey))),
                                ])))
                  else ...[
                    if (tab == 0)
                      AnimatedSize(
                          // Keeps its place when the search field opens.
                          key: const ValueKey('peer-requests-banner'),
                          // 1 ms, not zero: ending at once would ask for a
                          // new layout during its own.
                          duration: Duration(
                              milliseconds: motionOff(context) ? 1 : 220),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: banner
                              ? Appear(child: _pendingBanner())
                              : const SizedBox(width: double.infinity)),
                    if (shown.isEmpty)
                      Appear(
                          key: ValueKey('none-$tab-$mode'),
                          child: Padding(
                              padding: const EdgeInsets.all(36),
                              child: Text(
                                  query.isNotEmpty || mode != 'ALL'
                                      ? 'No requests match your search.'
                                      : tab == 0
                                          ? 'No pending requests right now.'
                                          : 'No accepted requests yet.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: context.care.grey)))),
                    for (final (i, r) in shown.indexed)
                      Appear(
                          key: ValueKey('$tab-$mode-${r.id}'),
                          index: i,
                          child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
                              child: _RequestCard(
                                  request: r,
                                  api: widget.repo.api,
                                  busy: _busy != null,
                                  onOpen: () => _open(r),
                                  onAccept: () => _accept(r),
                                  onDecline: () => _decline(r),
                                  onChat: r.conversationId == null
                                      ? null
                                      : () => _openChat(r)))),
                  ],
                ]);
              })));
}

class _AgeChip extends StatelessWidget {
  const _AgeChip(this.age);
  final String age;
  @override
  Widget build(BuildContext context) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
          color: context.care.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: context.care.line)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.person_outline_rounded, size: 15, color: context.care.grey),
        const SizedBox(width: 4),
        Flexible(
            child: Text('Age ${age.replaceAll('-', '–')}',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: context.care.grey))),
      ]));
}

class _RequestCard extends StatelessWidget {
  const _RequestCard(
      {required this.request,
      required this.api,
      required this.busy,
      required this.onOpen,
      required this.onAccept,
      required this.onDecline,
      this.onChat});
  final PeerInboxItem request;
  final ApiClient api;
  final bool busy;
  final VoidCallback onOpen, onAccept, onDecline;
  final VoidCallback? onChat;
  @override
  Widget build(BuildContext context) {
    final r = request;
    Widget meta(IconData icon, String label, String value) => Expanded(
            child: Row(children: [
          Icon(icon, size: 20, color: context.care.navy),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(label,
                    style: TextStyle(fontSize: 11, color: context.care.grey)),
                Text(value,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: context.care.navy)),
              ])),
        ]));
    return PeerCard(
        key: ValueKey('peer-request-${r.id}'),
        onTap: onOpen,
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            PeerAvatar(r.patientName,
                size: 40,
                api: api,
                photoPath: peerRequestCounterpartPhotoPath(r.id)),
            const SizedBox(width: 12),
            Expanded(
                child: Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                  Text(r.patientName,
                      style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w800,
                          color: context.care.navy)),
                  if (r.ageRange != null) _AgeChip(r.ageRange!),
                ])),
            const SizedBox(width: 8),
            PeerStatusPill(r.displayStatus),
          ]),
          const SizedBox(height: 10),
          Container(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
              decoration: BoxDecoration(
                  color: context.care
                      .pick(const Color(0xFFF5F6F8), CareDark.subtle),
                  borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Icon(Icons.chat_bubble_outline_rounded,
                    size: 20, color: context.care.navy),
                const SizedBox(width: 14),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text('Topic',
                          style: TextStyle(
                              fontSize: 11, color: context.care.grey)),
                      Text(r.topic,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 13.5, color: context.care.navy)),
                    ])),
              ])),
          const SizedBox(height: 10),
          IntrinsicHeight(
              child: Row(children: [
            meta(r.isCall ? Icons.call_outlined : Icons.chat_bubble_outline,
                'Requested Mode', _mode(r)),
            VerticalDivider(color: context.care.line, width: 20),
            meta(Icons.calendar_month_outlined, 'Requested Time',
                _when(r.start)),
          ])),
          const SizedBox(height: 12),
          if (r.isPending) ...[
            Row(children: [
              Icon(Icons.hourglass_top_rounded,
                  size: 17, color: context.care.amberText),
              const SizedBox(width: 6),
              Expanded(
                  child: Text(_replyLeft(r),
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: context.care.amberText))),
            ]),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                  flex: 11,
                  child: PeerPrimaryButton(
                      key: ValueKey('accept-${r.id}'),
                      height: 44,
                      label: 'Accept Request',
                      icon: Icons.check_rounded,
                      onPressed: busy ? null : onAccept)),
              const SizedBox(width: 12),
              Expanded(
                  flex: 9,
                  child: PeerDangerOutlineButton(
                      key: ValueKey('decline-${r.id}'),
                      height: 44,
                      label: 'Decline',
                      onPressed: busy ? null : onDecline)),
            ]),
          ] else if (onChat != null)
            OutlinedButton(
                key: ValueKey('open-conversation-${r.id}'),
                style: OutlinedButton.styleFrom(
                    foregroundColor: context.care.peerGreenInk,
                    minimumSize: const Size.fromHeight(50),
                    side: BorderSide(color: context.care.line),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14))),
                onPressed: onChat,
                child: const Row(children: [
                  Icon(Icons.chat_bubble_outline_rounded),
                  SizedBox(width: 14),
                  Expanded(
                      child: Text('Open Conversation',
                          style: TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w800))),
                  Icon(Icons.chevron_right_rounded),
                ])),
        ]));
  }
}

// ---------------------------------------------------------------------------
// Support Request Details (reference 03) + accepted-session actions
// ---------------------------------------------------------------------------

class PeerRequestDetailPage extends StatefulWidget {
  const PeerRequestDetailPage(
      {super.key, required this.repo, required this.request});
  final PeerRepository repo;
  final PeerInboxItem request;
  @override
  State<PeerRequestDetailPage> createState() => _PeerRequestDetailPageState();
}

class _PeerRequestDetailPageState extends State<PeerRequestDetailPage> {
  late PeerInboxItem r = widget.request;
  bool busy = false;

  Future<void> _complete() async {
    if (await confirmByHold(context,
            title: 'Mark this session complete?',
            message:
                'Support calls for this session close. The chat stays open. This cannot be undone.',
            holdLabel: 'Hold to complete',
            icon: Icons.check_rounded,
            cancelLabel: 'Not yet') &&
        mounted) {
      await _act('complete', 'Session marked complete. The chat stays open.');
    }
  }

  Future<void> _act(String action, String done) async {
    setState(() => busy = true);
    try {
      final updated = await widget.repo.decide(r.id, action);
      if (!mounted) return;
      setState(() => r = updated);
      peerToast(context, done, success: true);
    } catch (e) {
      if (mounted) peerToast(context, peerErrorText(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// Doctor referral: the same three-step flow as the chat's + menu; the
  /// referral card lands in the session's chat.
  Future<void> _refer() async {
    final chat = r.conversationId;
    if (chat == null) return;
    final sent = await Navigator.of(context).push<PeerChatMessage>(
        MaterialPageRoute(
            builder: (_) => PeerReferralFlow(
                repo: widget.repo, chatId: chat, patientName: r.patientName)));
    if (sent == null || !mounted) return;
    setState(() => r = PeerInboxItem(
        id: r.id,
        patientName: r.patientName,
        ageRange: r.ageRange,
        start: r.start,
        end: r.end,
        supportType: r.supportType,
        topic: r.topic,
        status: r.status,
        conversationId: r.conversationId,
        callClosed: r.callClosed,
        missedAt: r.missedAt,
        referredAt: sent.sentAt));
    peerToast(context,
        '${peerSentence('Referral sent to ${r.patientName}')} It is in your chat.',
        success: true);
  }

  Future<void> _decline() async {
    setState(() => busy = true);
    final done = await peerDecline(context, widget.repo, r);
    if (!mounted) return;
    setState(() => busy = false);
    if (done) Navigator.of(context).pop();
  }

  void _chat() => Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PeerChatPage(
          repo: widget.repo,
          chatId: r.conversationId!,
          requestId: r.id,
          name: r.patientName,
          status: r.status,
          callClosed: r.callClosed)));

  @override
  Widget build(BuildContext context) {
    Widget row(IconData icon, String label, String value,
            {bool last = false}) =>
        Container(
            padding: const EdgeInsets.symmetric(vertical: 14),
            decoration: BoxDecoration(
                border: last
                    ? null
                    : Border(bottom: BorderSide(color: context.care.line))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(icon, size: 24, color: context.care.grey),
              const SizedBox(width: 14),
              SizedBox(
                  width: 124,
                  child: Text(label,
                      style:
                          TextStyle(fontSize: 14, color: context.care.grey))),
              Expanded(
                  child: Text(value,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: context.care.navy))),
            ]));
    final pending = r.isPending;
    final accepted = r.status == 'ACCEPTED';
    final age = r.ageRange?.replaceAll('-', '–');
    return Scaffold(
        backgroundColor: context.care.surface,
        body: SafeArea(
            child:
                ListView(padding: const EdgeInsets.only(bottom: 24), children: [
          PeerHeader(
              title: 'Support Request Details',
              subtitle:
                  'Review the request and decide to start a support session',
              onBack: () => Navigator.of(context).maybePop()),
          Appear(
              child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: PeerCard(
                      color: context.care
                          .pick(const Color(0xFFEDF7F1), CareDark.subtle),
                      wave: true,
                      padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
                      child: Row(children: [
                        Container(
                            width: 66,
                            height: 66,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                                color: context.care.pick(
                                    const Color(0xFFD6F1E1),
                                    CareDark.highlight),
                                shape: BoxShape.circle),
                            child: Text(peerInitials(r.patientName),
                                style: TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.w800,
                                    color: context.care.peerGreenInk))),
                        const SizedBox(width: 14),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(r.patientName,
                                  style: TextStyle(
                                      fontSize: 21,
                                      fontWeight: FontWeight.w800,
                                      color: context.care.navy)),
                              Text('Peer Support Request',
                                  style: TextStyle(
                                      fontSize: 14.5,
                                      color: context.care.grey)),
                              if (r.ageRange != null) ...[
                                const SizedBox(height: 6),
                                _AgeChip(r.ageRange!),
                              ],
                            ])),
                        PeerStatusPill(r.displayStatus,
                            pendingLabel: 'Waiting'),
                      ])))),
          Appear(
              index: 1,
              child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: PeerCard(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(children: [
                        row(Icons.sms_outlined, 'Topic', r.topic),
                        row(Icons.calendar_month_outlined, 'Date & Time',
                            '${_when(r.start)} – ${peerTime(r.end)}'),
                        row(
                            r.isCall
                                ? Icons.call_outlined
                                : Icons.chat_outlined,
                            'Requested Mode',
                            r.isCall ? 'Call Support' : 'Chat Support',
                            last: age == null),
                        if (age != null)
                          row(Icons.people_outline_rounded, 'Age Group', age,
                              last: true),
                      ])))),
          Appear(
              index: 2,
              child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: PeerCard(
                      color: context.care
                          .pick(const Color(0xFFEDF7F1), CareDark.subtle),
                      child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.info_outline_rounded,
                                color: context.care.peerGreenInk, size: 28),
                            const SizedBox(width: 14),
                            Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                  Text(
                                      pending
                                          ? 'About the Request'
                                          : accepted
                                              ? 'Session Status'
                                              : 'About this Session',
                                      style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w800,
                                          color: context.care.navy)),
                                  const SizedBox(height: 4),
                                  Text(
                                      switch (r.displayStatus) {
                                        'MISSED' =>
                                          'This session was missed: its time passed without a call or chat. You can still message them.',
                                        'PENDING' =>
                                          '${_replyLeft(r)}. Accept to start a peer support ${r.isCall ? 'call' : 'chat'} on the topic above, or decline if you\'re not available. At the start time the request closes by itself.',
                                        'EXPIRED' =>
                                          'This request closed because its start time came before a reply. We let them know, and they can pick another time.',
                                        'ACCEPTED' =>
                                          'Support session accepted and ready. After your conversation, mark the session as complete. The chat stays open.',
                                        'COMPLETED' =>
                                          'Session complete. You can still chat with them.',
                                        _ =>
                                          'This request is ${r.status.toLowerCase()}.',
                                      },
                                      style: TextStyle(
                                          fontSize: 14,
                                          height: 1.4,
                                          color: context.care.grey)),
                                ])),
                          ])))),
          Appear(
              // The buttons of a new status come in again.
              key: ValueKey(r.displayStatus),
              index: 2,
              child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                  child: pending
                      ? Row(children: [
                          Expanded(
                              flex: 11,
                              child: PeerPrimaryButton(
                                  key: const ValueKey('peer-detail-accept'),
                                  label: 'Accept Request',
                                  icon: Icons.check_rounded,
                                  busy: busy,
                                  onPressed: () => _act('accept',
                                      'Request accepted. The chat is open.'))),
                          const SizedBox(width: 14),
                          Expanded(
                              flex: 9,
                              child: PeerDangerOutlineButton(
                                  key: const ValueKey('peer-detail-decline'),
                                  label: 'Decline',
                                  onPressed: busy ? null : _decline)),
                        ])
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                              if (accepted && !r.callClosed)
                                PeerPrimaryButton(
                                    key: const ValueKey('peer-detail-call'),
                                    label: 'Start Support Call',
                                    icon: Icons.call_rounded,
                                    onPressed: () => openPeerCall(
                                        context, widget.repo, r.id,
                                        chatId: r.conversationId,
                                        chat: r.conversationId == null
                                            ? null
                                            : () => PeerChatPage(
                                                repo: widget.repo,
                                                chatId: r.conversationId!,
                                                requestId: r.id,
                                                name: r.patientName,
                                                status: r.status,
                                                callClosed: true))),
                              if (r.conversationId != null) ...[
                                const SizedBox(height: 12),
                                SizedBox(
                                    height: 52,
                                    child: OutlinedButton.icon(
                                        key: const ValueKey('peer-detail-chat'),
                                        style: OutlinedButton.styleFrom(
                                            foregroundColor: context.care.navy,
                                            side: BorderSide(
                                                color: context.care.line),
                                            shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(16))),
                                        onPressed: _chat,
                                        icon: const Icon(
                                            Icons.chat_bubble_outline_rounded),
                                        label: const Text('Open Chat',
                                            style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w700)))),
                              ],
                              if (accepted) ...[
                                const SizedBox(height: 12),
                                SizedBox(
                                    height: 52,
                                    child: OutlinedButton.icon(
                                        key: const ValueKey('mark-complete'),
                                        style: OutlinedButton.styleFrom(
                                            foregroundColor:
                                                context.care.peerGreenInk,
                                            side: BorderSide(
                                                color:
                                                    context.care.peerGreenInk,
                                                width: 1.3),
                                            shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(16))),
                                        onPressed: busy ? null : _complete,
                                        icon: const Icon(Icons.check_rounded),
                                        label: const Text(
                                            'Mark Session Complete',
                                            style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w800)))),
                              ],
                              // GHI programme: refer the patient to a doctor
                              // (product owner, 2026-12-04). The referral card
                              // goes into the session's chat.
                              if ((accepted || r.status == 'COMPLETED') &&
                                  r.conversationId != null) ...[
                                const SizedBox(height: 12),
                                if (r.referredAt != null)
                                  Appear(
                                      child: Container(
                                          key: const ValueKey('peer-referred'),
                                          padding: const EdgeInsets.all(14),
                                          decoration: BoxDecoration(
                                              color: context.care.mint,
                                              borderRadius:
                                                  BorderRadius.circular(16)),
                                          child: Row(children: [
                                            Icon(Icons.medical_services_rounded,
                                                color:
                                                    context.care.peerGreenInk),
                                            const SizedBox(width: 12),
                                            Expanded(
                                                child: Text(
                                                    'Referred to a doctor. The referral card is in your chat.',
                                                    style: TextStyle(
                                                        fontSize: 14,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: context
                                                            .care.navy))),
                                          ]))),
                                if (r.referredAt != null)
                                  const SizedBox(height: 12),
                                SizedBox(
                                    height: 52,
                                    child: OutlinedButton.icon(
                                        key:
                                            const ValueKey('peer-detail-refer'),
                                        style: OutlinedButton.styleFrom(
                                            foregroundColor: context.care.navy,
                                            side: BorderSide(
                                                color: context.care.line),
                                            shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(16))),
                                        onPressed: busy ? null : _refer,
                                        icon: const Icon(
                                            Icons.medical_services_outlined),
                                        label: Text(
                                            r.referredAt == null
                                                ? 'Refer to a Doctor'
                                                : 'Refer to Another Doctor',
                                            style: const TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w700)))),
                              ],
                            ]))),
        ])));
  }
}
