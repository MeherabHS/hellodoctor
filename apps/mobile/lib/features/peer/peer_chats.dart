// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../core/theme/care_colors.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/media/camera_return.dart';
import '../../core/network/api_client.dart';
import '../../core/network/chat_live.dart';
import '../../core/network/keep_fresh.dart';
import '../../core/network/retry_key.dart';
import '../../core/network/screen_refresh.dart';
import '../../core/widgets/chat_scroll.dart';
import '../../core/widgets/motion.dart';
import '../../core/widgets/person_photo.dart';
import '../../core/widgets/unread_badge.dart';
import '../../core/notifications/unread_chats.dart';
import '../doctor/agora_page.dart';
import 'peer_referral.dart';
import 'peer_repository.dart';
import 'peer_ui.dart';
import '../../core/widgets/photo_review.dart';

/// Voice/video for an accepted request, on the shared Agora screen with the
/// peer join-window and token endpoints (no doctor close-out). [chat] is the
/// session chat shown from the in-call chat button; null hides the button.
void openPeerCall(BuildContext context, PeerRepository repo, String requestId,
        {Widget Function()? chat, String? chatId}) =>
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => AgoraPage(
            appointmentId: requestId,
            loadJoin: () => repo.joinEligibility(requestId),
            loadToken: () => repo.rtcToken(requestId),
            peerChatId: chatId,
            loadChat: chat == null ? null : () async => chat())));

// ---------------------------------------------------------------------------
// Chats (references 05 and 05b)
// ---------------------------------------------------------------------------

/// What the Peer tabs last showed, so coming back to one shows it at once
/// while it is fetched again. Kept by the signed-in shell and gone with it.
/// Requests are left out: a request that was answered must not stay on screen
/// to be answered again.
class PeerSeen {
  List<PeerChatSummary>? chats;
}

class PeerChatsTab extends StatefulWidget {
  const PeerChatsTab(
      {super.key, required this.repo, required this.onViewRequests, this.seen});
  final PeerRepository repo;
  final VoidCallback onViewRequests;

  /// What this tab last showed, kept by the shell (see [PeerSeen]).
  final PeerSeen? seen;
  @override
  State<PeerChatsTab> createState() => _PeerChatsTabState();
}

class _PeerChatsTabState extends State<PeerChatsTab> {
  late Future<List<PeerChatSummary>> _load = widget.repo.chats();
  int tab = 0; // All, Active, Archived (session marked complete)
  bool searching = false;
  String query = '', mode = 'ALL';
  void _reload() => setState(() {
        _load = widget.repo.chats();
      });

  /// Brings the open list up to date; a failure leaves it as it is.
  Future<void> _refresh() async {
    try {
      final chats = await widget.repo.chats();
      UnreadChats.current?.known(0, unreadPeerChats(chats));
      if (mounted) {
        setState(() {
          _load = peerFresh(chats);
        });
      }
    } catch (_) {/* the next time */}
  }

  Future<void> _filter() async {
    final picked = await showModalBottomSheet<String>(
        context: context,
        builder: (c) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              const ListTile(
                  title: Text('Support type',
                      style: TextStyle(fontWeight: FontWeight.w800))),
              for (final (value, label) in [
                ('ALL', 'All'),
                ('CHAT', 'Chat support'),
                ('CALL', 'Call support'),
              ])
                ListTile(
                    title: Text(label),
                    trailing: mode == value
                        ? Icon(Icons.check_rounded,
                            color: context.care.peerGreenInk)
                        : null,
                    onTap: () => Navigator.pop(c, value)),
            ])));
    if (picked != null) setState(() => mode = picked);
  }

  void _open(PeerChatSummary c) => Navigator.of(context)
      .push(MaterialPageRoute(
          builder: (_) => PeerChatPage(
              repo: widget.repo,
              chatId: c.id,
              requestId: c.requestId,
              name: c.name,
              status: c.requestStatus,
              callClosed: c.callClosed)))
      .then((_) => _reload());

  @override
  Widget build(BuildContext context) => KeepFresh(
      refresh: _refresh,
      every: const Duration(seconds: 30),
      child: RefreshIndicator(
          onRefresh: () async {
            _reload();
            await _load;
          },
          child: PeerLoader<List<PeerChatSummary>>(
              future: _load,
              onRetry: _reload,
              // Nothing is decided in this list; a chat loads its own messages.
              keepShown: true,
              last: widget.seen?.chats ?? widget.repo.savedChats,
              // Starts where the rows will be, below the title and tabs.
              firstLoad: const Skeleton(
                  count: 5,
                  height: 88,
                  radius: 22,
                  gap: 10,
                  padding: EdgeInsets.fromLTRB(14, 126, 14, 0)),
              builder: (chats) {
                widget.seen?.chats = chats;
                final sorted = [...chats]..sort((a, b) =>
                    (b.lastMessageAt ?? b.start)
                        .compareTo(a.lastMessageAt ?? a.start));
                final active = sorted
                    .where((c) => c.requestStatus != 'COMPLETED')
                    .toList();
                final archived = sorted
                    .where((c) => c.requestStatus == 'COMPLETED')
                    .toList();
                final q = query.trim().toLowerCase();
                final shown = [sorted, active, archived][tab]
                    .where((c) =>
                        (mode == 'ALL' || c.supportType == mode) &&
                        (q.isEmpty ||
                            c.name.toLowerCase().contains(q) ||
                            (c.lastMessage ?? '').toLowerCase().contains(q)))
                    .toList();
                return ListView(padding: peerTabEnd(context), children: [
                  PeerHeader(
                      title: 'Chats',
                      subtitle: chats.isEmpty
                          ? 'Your conversations and support sessions'
                          : 'Your peer support conversations',
                      actions: [
                        PeerCircleButton(
                            key: const ValueKey('peer-chats-search'),
                            icon: Icons.search_rounded,
                            tooltip: 'Search',
                            active: searching,
                            onTap: () => setState(() {
                                  searching = !searching;
                                  if (!searching) query = '';
                                })),
                        PeerCircleButton(
                            icon: Icons.filter_alt_outlined,
                            tooltip: 'Filter',
                            active: mode != 'ALL',
                            onTap: _filter),
                      ]),
                  if (searching)
                    Padding(
                        padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                        child: TextField(
                            key: const ValueKey('peer-chats-query'),
                            autofocus: true,
                            onChanged: (v) => setState(() => query = v),
                            decoration: InputDecoration(
                                hintText: 'Search conversations',
                                prefixIcon: const Icon(Icons.search_rounded),
                                filled: true,
                                fillColor: context.care.surface,
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(24),
                                    borderSide: BorderSide(
                                        color: context.care.line))))),
                  PeerPillTabs(
                      labels: const ['All Chats', 'Active', 'Archived'],
                      selected: tab,
                      counts: {if (chats.isNotEmpty) 0: chats.length},
                      icons: chats.isEmpty
                          ? const {
                              0: Icons.chat_bubble_outline_rounded,
                              1: Icons.bolt_rounded,
                              2: Icons.check_box_outlined
                            }
                          : const {},
                      onSelected: (i) => setState(() => tab = i)),
                  const SizedBox(height: 14),
                  if (chats.isEmpty)
                    Appear(
                        child: PeerEmptyState(
                            asset: 'assets/peer/empty_chats.webp',
                            title: 'No conversations yet',
                            body:
                                'Your chats will appear here once you accept a support request or start a session.',
                            action: 'View Requests',
                            actionIcon: Icons.chat_bubble_outline_rounded,
                            onAction: widget.onViewRequests))
                  else if (shown.isEmpty)
                    Appear(
                        key: ValueKey('none-$tab-$mode'),
                        child: Padding(
                            padding: const EdgeInsets.all(36),
                            child: Text(
                                q.isNotEmpty || mode != 'ALL'
                                    ? 'No conversations match your search.'
                                    : tab == 2
                                        ? 'Conversations move here when you mark a session complete. They stay open.'
                                        : 'No active conversations.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: context.care.grey))))
                  else
                    for (final (i, c) in shown.indexed)
                      Appear(
                          key: ValueKey('$tab-$mode-${c.id}'),
                          index: i,
                          child: Padding(
                              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                              child: _ChatRow(
                                  chat: c,
                                  api: widget.repo.api,
                                  onTap: () => _open(c)))),
                ]);
              })));
}

class _ChatRow extends StatelessWidget {
  const _ChatRow({required this.chat, required this.api, required this.onTap});
  final PeerChatSummary chat;
  final ApiClient api;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final unread = chat.unread > 0;
    final card = PeerCard(
        key: ValueKey('peer-chat-${chat.id}'),
        color: unread ? context.care.mintSoft : context.care.surface,
        border: unread
            ? context.care.pick(const Color(0xFFD7EFDF), CareDark.highlight)
            : context.care.line,
        radius: 22,
        onTap: onTap,
        padding: const EdgeInsets.fromLTRB(18, 16, 16, 16),
        child: Row(children: [
          PeerAvatar(chat.name,
              size: 56,
              api: api,
              photoPath: peerRequestCounterpartPhotoPath(chat.requestId)),
          const SizedBox(width: 16),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(chat.name,
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: context.care.navy)),
                const SizedBox(height: 4),
                Text(chat.lastMessage ?? 'No messages yet',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14.5, color: context.care.grey)),
              ])),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(peerListTime(chat.lastMessageAt ?? chat.start),
                style: TextStyle(
                    fontSize: 13,
                    color: unread
                        ? context.care.peerGreenInk
                        : context.care.grey)),
            if (unread) ...[
              const SizedBox(height: 8),
              Semantics(
                  label: '${chat.unread} unread',
                  child: UnreadBadge(chat.unread)),
            ],
          ]),
        ]));
    if (!unread) return card;
    // Unread rows carry a green left edge.
    return Pressable(
        child: Stack(children: [
      card,
      Positioned(
          left: 0,
          top: 12,
          bottom: 12,
          child: Container(
              width: 3,
              decoration: BoxDecoration(
                  color: context.care.peerGreen,
                  borderRadius: BorderRadius.circular(2)))),
    ]));
  }
}

// ---------------------------------------------------------------------------
// Chat (reference 06). Never closes; images allowed as in doctor chat.
// ---------------------------------------------------------------------------

/// The chat after the server's newest messages came: they replace what is shown
/// from there on, and older pages stay. The server lists 50 at a time, so
/// without this nothing before them could ever be read (edge cases
/// 2027-01-01, EC-11). When the two have nothing in common, messages may be
/// missing in between: then only the newest count.
List<PeerChatMessage> withNewestPeerMessages(
    List<PeerChatMessage>? shown, List<PeerChatMessage> newest) {
  if (shown == null || newest.isEmpty) return newest;
  final ids = {for (final m in newest) m.id};
  if (!shown.any((m) => ids.contains(m.id))) return newest;
  return [
    ...shown.where(
        (m) => !ids.contains(m.id) && !m.sentAt.isAfter(newest.first.sentAt)),
    ...newest
  ];
}

class PeerChatPage extends StatefulWidget {
  const PeerChatPage(
      {super.key,
      required this.repo,
      required this.chatId,
      required this.requestId,
      required this.name,
      required this.status,
      this.callClosed = false,
      this.pickImage});
  final PeerRepository repo;
  final String chatId, requestId, name, status;

  /// The session's call can no longer be started: no call button.
  final bool callClosed;

  /// Injectable picker for tests: returns (bytes, mime) or null.
  final Future<(Uint8List, String)?> Function(ImageSource source)? pickImage;
  @override
  State<PeerChatPage> createState() => _PeerChatPageState();
}

class _PeerChatPageState extends State<PeerChatPage> {
  final _text = TextEditingController();
  List<PeerChatMessage>? _messages;
  String? _error, _me;

  /// The newest message, once it was sent or came in while the chat was open:
  /// the only one that slides in.
  String? _arrived;
  bool _sending = false;

  /// Nothing older is left on the server.
  bool _wholeChat = false;
  bool _loadingOlder = false;

  /// Messages came that were not marked read yet: the chat was not on screen,
  /// or the server did not hear it.
  bool _readPending = true;
  late final ScreenRefresh _refresh;
  late final LiveChatHook _live;

  /// The last look for new messages got no answer: the next ones wait longer.
  bool _pollFailed = false;

  /// The same photo picked again after a lost answer is the same message.
  final _photoSend = RetryKey();

  @override
  void initState() {
    super.initState();
    _openSaved();
    _load();
    _live = LiveChatHook(
        wants: (nudge) => nudge.concerns(widget.chatId),
        onNudge: () => _load(quiet: true));
    // Every 10 s, or every 30 s while live nudges arrive (a nudge for this
    // chat fetches it at once), and less often while the server is away.
    _refresh = ScreenRefresh(() => _load(quiet: true),
        interval: const Duration(seconds: 10),
        intervalFor: () => _live.pollEvery(const Duration(seconds: 10)),
        hasError: () => _pollFailed);
    unawaited(_collectPhoto());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _refresh.attach(context);
  }

  @override
  void dispose() {
    _live.dispose();
    _refresh.dispose();
    _text.dispose();
    super.dispose();
  }

  /// The messages last seen on this phone are being read: no loading sign.
  bool _opening = true;

  Future<void> _openSaved() async {
    final saved = widget.repo.savedMessages(widget.chatId);
    if (saved != null) {
      // Which side a bubble is on depends on who is signed in.
      _me ??= peerUserIdFromToken(await widget.repo.api.read('access_token'));
    }
    if (!mounted) return;
    setState(() {
      _opening = false;
      _messages ??= saved;
    });
  }

  /// Messages added here (sent) since the page opened. An answer that was
  /// already on its way then does not have them yet.
  int _added = 0;

  Future<void> _load({bool quiet = false}) async {
    try {
      final added = _added;
      final messages = await widget.repo.messages(widget.chatId);
      _pollFailed = false;
      _me ??= peerUserIdFromToken(await widget.repo.api.read('access_token'));
      if (!mounted || added != _added) return;
      final shown = _messages;
      // By message, not by number: a long chat always lists 50 (edge cases
      // 2027-01-01, EC-12).
      final known = {...?shown?.map((m) => m.id)};
      final grew = messages.any((m) => !known.contains(m.id));
      setState(() {
        if (shown != null &&
            messages.isNotEmpty &&
            shown.every((m) => m.id != messages.last.id)) {
          _arrived = messages.last.id;
        }
        _messages = withNewestPeerMessages(shown, messages);
        if (shown?.firstOrNull?.id != _messages!.firstOrNull?.id) {
          _wholeChat = false;
        }
        _error = null;
      });
      _readPending |= grew;
      if (_readPending && _refresh.visible) {
        _readPending = false;
        try {
          await widget.repo.markRead(widget.chatId);
        } catch (_) {
          // A failed read receipt must not hide the conversation.
          _readPending = true;
        }
      }
    } catch (e) {
      _pollFailed = true;
      if (mounted && !quiet) setState(() => _error = peerErrorText(e));
    }
  }

  Future<void> _loadOlder() async {
    final oldest = _messages!.first;
    setState(() => _loadingOlder = true);
    try {
      final older = await widget.repo.olderMessages(widget.chatId, oldest);
      if (!mounted || _messages!.first.id != oldest.id) return;
      setState(() {
        _messages = [...older, ..._messages!];
        _wholeChat = older.length < 50;
      });
    } catch (e) {
      if (mounted) peerToast(context, peerErrorText(e));
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  void _add(PeerChatMessage message) => setState(() {
        _added++;
        _arrived = message.id;
        _messages = [...?_messages, message];
      });

  Future<void> _send() async {
    final content = _text.text.trim();
    if (content.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final message = await widget.repo.send(widget.chatId, content);
      if (!mounted) return;
      // What was typed while it was on its way stays.
      if (_text.text.trim() == content) _text.clear();
      _add(message);
    } catch (e) {
      if (mounted) peerToast(context, peerErrorText(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// The picked photo, after the person has checked it and turned it upright
  /// if needed (product owner, 2026-12-23).
  Future<(Uint8List, String)?> _pick(ImageSource source) async {
    final file = await _camera.pick(_photoPlace, source);
    return file == null ? null : _checked(file);
  }

  CameraReturn get _camera => CameraReturn(widget.repo.api);
  String get _photoPlace => 'peer-chat:${widget.chatId}';

  /// Taken for this chat when Android closed the app behind the camera.
  Future<void> _collectPhoto() async {
    final photos = await _camera.collect(_photoPlace);
    if (photos.isEmpty || !mounted) return;
    await _sendPhoto(() => _checked(photos.first));
  }

  Future<(Uint8List, String)?> _checked(XFile file) async {
    final picked = await _read(file);
    if (!mounted) return null;
    final photo = await reviewPhoto(context, picked);
    return photo == null ? null : (photo.bytes, photo.mimeType);
  }

  /// The picker's own copy is deleted once read so the photo is not left in a
  /// generic disk cache.
  Future<Uint8List> _read(XFile file) async {
    try {
      if (await file.length() > 10 * 1024 * 1024) {
        throw const ApiException(413, 'Select an image smaller than 10 MB.');
      }
      return await file.readAsBytes();
    } finally {
      try {
        final copy = File(file.path);
        if (await copy.exists()) await copy.delete();
      } catch (_) {/* best-effort cleanup */}
    }
  }

  /// The session can be referred once it is accepted or completed.
  bool get _canRefer =>
      widget.status == 'ACCEPTED' || widget.status == 'COMPLETED';

  /// Doctor referral (product owner boards, 2026-12-04): the three-step
  /// flow; the sent referral card joins the conversation.
  Future<void> _refer() async {
    final sent = await Navigator.of(context).push<PeerChatMessage>(
        MaterialPageRoute(
            builder: (_) => PeerReferralFlow(
                repo: widget.repo,
                chatId: widget.chatId,
                patientName: widget.name)));
    if (sent == null || !mounted) return;
    _add(sent);
    peerToast(context, peerSentence('Referral sent to ${widget.name}'),
        success: true);
  }

  /// Chat options (+): photo from camera or gallery, or a doctor referral.
  Future<void> _attach() async {
    Widget option(
            Key key, IconData icon, String label, String value, BuildContext c,
            {bool highlight = false}) =>
        Expanded(
            child: Padding(
                padding: const EdgeInsets.all(6),
                child: Pressable(
                    child: Material(
                        color: highlight ? c.care.mintSoft : c.care.field,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                            side: BorderSide(
                                color: highlight
                                    ? c.care.peerGreenInk
                                    : Colors.transparent)),
                        child: InkWell(
                            key: key,
                            borderRadius: BorderRadius.circular(16),
                            onTap: () => Navigator.pop(c, value),
                            child: SizedBox(
                                height: 92,
                                child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(icon,
                                          size: 30, color: c.care.peerGreenInk),
                                      const SizedBox(height: 8),
                                      Text(label,
                                          textAlign: TextAlign.center,
                                          style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w700,
                                              color: c.care.navy)),
                                    ])))))));
    final choice = await showModalBottomSheet<String>(
        context: context,
        builder: (c) => SafeArea(
            child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 14, 10, 10),
                child: Row(children: [
                  option(const ValueKey('peer-attach-camera'),
                      Icons.photo_camera_outlined, 'Take Photo', 'camera', c),
                  option(
                      const ValueKey('peer-attach-gallery'),
                      Icons.photo_library_outlined,
                      'Choose Photo',
                      'gallery',
                      c),
                  if (_canRefer)
                    option(
                        const ValueKey('peer-option-refer'),
                        Icons.medical_services_outlined,
                        'Refer to Doctor',
                        'refer',
                        c,
                        highlight: true),
                ]))));
    if (choice == null || !mounted) return;
    if (choice == 'refer') return _refer();
    final source =
        choice == 'camera' ? ImageSource.camera : ImageSource.gallery;
    await _sendPhoto(() => (widget.pickImage ?? _pick)(source));
  }

  Future<void> _sendPhoto(Future<(Uint8List, String)?> Function() take) async {
    setState(() => _sending = true);
    try {
      final picked = await take();
      if (picked == null) return;
      final key = _photoSend.of('${sha256.convert(picked.$1)}');
      final message =
          await widget.repo.sendImage(widget.chatId, picked.$1, picked.$2, key);
      _photoSend.answered();
      if (mounted) _add(message);
    } catch (e) {
      if (mounted) peerToast(context, peerErrorText(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _viewImage(PeerChatMessage m) async {
    try {
      final bytes = await widget.repo.image(widget.chatId, m.id);
      if (!mounted) return;
      await showDialog<void>(
          context: context,
          builder: (c) => Dialog(
              clipBehavior: Clip.antiAlias,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                InteractiveViewer(
                    child: Image.memory(bytes, gaplessPlayback: true)),
                TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('Close')),
              ])));
    } catch (e) {
      if (mounted) peerToast(context, peerErrorText(e));
    }
  }

  Widget _message(PeerChatMessage m) => m.referral != null
      ? PeerReferralCard(
          referral: m.referral!,
          patientName: widget.name,
          sentAt: m.sentAt,
          isRead: m.isRead,
          api: widget.repo.api)
      : _Bubble(
          message: m,
          mine: m.senderId == _me,
          name: widget.name,
          api: widget.repo.api,
          photoPath: peerRequestCounterpartPhotoPath(widget.requestId),
          onView: m.hasImage ? () => _viewImage(m) : null);

  @override
  Widget build(BuildContext context) {
    final messages = _messages;
    return Scaffold(
        backgroundColor: context.care.surface,
        body: SafeArea(
            child: Column(children: [
          // Header: back, avatar, name, status.
          Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
              child: Row(children: [
                PeerCircleButton(
                    icon: Icons.arrow_back_rounded,
                    tooltip: 'Back',
                    filled: true,
                    onTap: () => Navigator.of(context).maybePop()),
                const SizedBox(width: 12),
                PeerAvatar(widget.name,
                    size: 56,
                    api: widget.repo.api,
                    photoPath:
                        peerRequestCounterpartPhotoPath(widget.requestId)),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(widget.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 21,
                              fontWeight: FontWeight.w800,
                              color: context.care.navy)),
                      Text('Peer Support Chat',
                          style: TextStyle(
                              fontSize: 14, color: context.care.grey)),
                    ])),
                PeerStatusPill(widget.status),
              ])),
          Appear(
              child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                  child: PeerCard(
                      color: context.care.pick(
                          const Color(0xFFEAF6EF), CareDark.highlightSoft),
                      wave: true,
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                      child: IntrinsicHeight(
                          child: Row(children: [
                        Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                                color: context.care.pick(
                                    const Color(0xFFD5F0E0),
                                    CareDark.highlight),
                                shape: BoxShape.circle),
                            child: Icon(Icons.chat_outlined,
                                color: context.care.peerGreenInk)),
                        const SizedBox(width: 10),
                        VerticalDivider(
                            width: 1,
                            thickness: 1.2,
                            color: context.care.mintLine),
                        const SizedBox(width: 12),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text('Peer support conversation active.',
                                  style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                      color: context.care.navy)),
                              const SizedBox(height: 3),
                              Text(
                                  'You\'re connected with ${widget.name} for peer support, guidance, and follow-up.',
                                  style: TextStyle(
                                      fontSize: 13.5,
                                      height: 1.35,
                                      color: context.care.grey)),
                            ])),
                      ]))))),
          Expanded(
              child: _error != null && messages == null
                  ? Center(
                      child: TextButton(onPressed: _load, child: Text(_error!)))
                  : messages == null
                      ? _opening
                          ? const SizedBox.shrink()
                          : const Center(child: CircularProgressIndicator())
                      : messages.isEmpty
                          ? Center(
                              child: Text('No messages yet. Say hello.',
                                  style: TextStyle(color: context.care.grey)))
                          : Appear(
                              child: ChatScroll(
                                  ids: [for (final m in messages) m.id],
                                  newestLabel: newestMessagesLabel,
                                  ownNewest: messages.last.senderId == _me,
                                  padding:
                                      const EdgeInsets.fromLTRB(12, 12, 12, 8),
                                  onEarlier: _loadingOlder ? null : _loadOlder,
                                  earlier: !_wholeChat && messages.length >= 50
                                      ? TextButton(
                                          key:
                                              const ValueKey('peer-chat-older'),
                                          onPressed:
                                              _loadingOlder ? null : _loadOlder,
                                          child: Text(_loadingOlder
                                              ? 'Loading history...'
                                              : 'Load earlier messages'))
                                      : null,
                                  itemBuilder: (_, index) {
                                    final m = messages[index];
                                    // The key keeps it still at later polls.
                                    return m.id == _arrived &&
                                            index == messages.length - 1
                                        ? Appear(
                                            key: ValueKey('arrived-${m.id}'),
                                            always: true,
                                            child: _message(m))
                                        : _message(m);
                                  }))),
          if (widget.status == 'ACCEPTED' && !widget.callClosed)
            Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                child: Center(
                    child: OutlinedButton.icon(
                        key: const ValueKey('peer-chat-call'),
                        style: OutlinedButton.styleFrom(
                            foregroundColor: context.care.peerGreenInk,
                            minimumSize: const Size(270, 52),
                            side: BorderSide(
                                color: context.care.peerGreenInk, width: 1.4),
                            shape: const StadiumBorder(),
                            textStyle: const TextStyle(
                                fontFamily: 'Plus Jakarta Sans',
                                fontSize: 17,
                                fontWeight: FontWeight.w800)),
                        onPressed: () => openPeerCall(
                            context, widget.repo, widget.requestId,
                            chatId: widget.chatId,
                            // The same chat over the call, without its own
                            // call button.
                            chat: () => PeerChatPage(
                                repo: widget.repo,
                                chatId: widget.chatId,
                                requestId: widget.requestId,
                                name: widget.name,
                                status: widget.status,
                                callClosed: true)),
                        icon: const Icon(Icons.call_rounded, size: 26),
                        label: const Text('Start Support Call')))),
          Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Row(children: [
                Expanded(
                    child: Container(
                        decoration: BoxDecoration(
                            color: context.care.surface,
                            borderRadius: BorderRadius.circular(28),
                            border: Border.all(
                                color: context.care.pick(
                                    const Color(0xFFD5DADF), CareDark.border))),
                        child: Row(children: [
                          IconButton(
                              key: const ValueKey('peer-attach'),
                              tooltip: 'Chat options',
                              onPressed: _sending ? null : _attach,
                              icon: Icon(Icons.add_circle_outline_rounded,
                                  color: context.care.peerGreenInk)),
                          Container(
                              width: 1,
                              height: 26,
                              color: context.care.pick(
                                  const Color(0xFFD5DADF), CareDark.border)),
                          const SizedBox(width: 10),
                          Expanded(
                              child: TextField(
                                  key: const ValueKey('peer-message-input'),
                                  controller: _text,
                                  maxLength: 2000,
                                  minLines: 1,
                                  maxLines: 4,
                                  decoration: const InputDecoration(
                                      counterText: '',
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                      filled: false,
                                      hintText: 'Type a message...'))),
                        ]))),
                const SizedBox(width: 10),
                Pressable(
                    scale: .92,
                    enabled: !_sending,
                    child: Material(
                        color: context.care.peerGreen,
                        shape: const CircleBorder(),
                        child: InkWell(
                            key: const ValueKey('peer-send'),
                            customBorder: const CircleBorder(),
                            onTap: _sending ? null : _send,
                            child: const SizedBox(
                                width: 56,
                                height: 56,
                                child: Icon(Icons.send_rounded,
                                    semanticLabel: 'Send message',
                                    color: Colors.white,
                                    size: 26))))),
              ])),
        ])));
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble(
      {required this.message,
      required this.mine,
      required this.name,
      required this.api,
      required this.photoPath,
      this.onView});
  final PeerChatMessage message;
  final bool mine;
  final String name;
  final ApiClient api;
  final String photoPath;
  final VoidCallback? onView;
  @override
  Widget build(BuildContext context) {
    final bubble = Container(
        key: ValueKey('peer-message-${message.id}'),
        constraints:
            BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.74),
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.fromLTRB(16, 12, 14, 10),
        decoration: BoxDecoration(
            color: mine
                ? context.care.pick(const Color(0xFFDDF3E5), CareDark.highlight)
                : context.care.pick(const Color(0xFFF1F2F5), CareDark.subtle),
            borderRadius: BorderRadius.circular(20)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Align(
              alignment: Alignment.centerLeft,
              child: message.hasImage
                  ? TextButton.icon(
                      key: ValueKey('peer-view-image-${message.id}'),
                      style: TextButton.styleFrom(
                          foregroundColor: context.care.navy,
                          padding: EdgeInsets.zero),
                      onPressed: onView,
                      icon: const Icon(Icons.image_outlined),
                      label: const Text('Photo · View image'))
                  : Text(message.content,
                      style: TextStyle(
                          fontSize: 15.5,
                          height: 1.4,
                          color: context.care.navy))),
          const SizedBox(height: 6),
          Row(mainAxisSize: MainAxisSize.min, children: [
            Text(peerTime(message.sentAt),
                style: TextStyle(fontSize: 12.5, color: context.care.grey)),
            if (mine) ...[
              const SizedBox(width: 6),
              Icon(message.isRead ? Icons.done_all_rounded : Icons.done_rounded,
                  size: 18,
                  color: message.isRead
                      ? context.care.peerGreenInk
                      : context.care.grey),
            ],
          ]),
        ]));
    return Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: mine
            ? bubble
            : Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                    Padding(
                        padding: const EdgeInsets.only(bottom: 8, right: 8),
                        child: PeerAvatar(name,
                            size: 38, api: api, photoPath: photoPath)),
                    Flexible(child: bubble),
                  ]));
  }
}

/// The signed-in user's id from the (unverified) access-token payload; used
/// only to tell own messages apart.
String? peerUserIdFromToken(String? token) {
  if (token == null) return null;
  final parts = token.split('.');
  if (parts.length != 3) return null;
  try {
    final payload =
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
    final match = RegExp(r'"user_id"\s*:\s*"([^"]+)"').firstMatch(payload);
    return match?.group(1);
  } catch (_) {
    return null;
  }
}
