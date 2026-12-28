// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

// Chat list and chat thread. Part of doctor_pages.dart.
part of 'doctor_pages.dart';

class ChatPage extends StatelessWidget {
  const ChatPage({super.key});
  @override
  Widget build(BuildContext c) => const ChatListPage(focus: null);
}

class ChatListPage extends StatefulWidget {
  const ChatListPage({super.key, this.focus});
  final AppointmentDto? focus;
  @override
  State<ChatListPage> createState() => _ChatListState();
}

class _ChatListState extends State<ChatListPage> {
  late final ScreenRefresh _refresh;
  late final LiveChatHook _live;
  @override
  void initState() {
    super.initState();
    final cubit = context.read<DoctorCubit>();
    _refresh = ScreenRefresh(cubit.refreshChats,
        interval: const Duration(seconds: 30),
        enabled: () => filter != 'closed',
        hasError: () => cubit.state.error != null,
        networkChanges: cubit.connectivity?.changes);
    // New messages update the list at once.
    _live = LiveChatHook(
        wants: (nudge) => nudge.isResync || nudge.kind == 'CHAT',
        onNudge: () {
          unawaited(_refresh.run().catchError((Object _) {}));
          unawaited(UnreadChats.current?.refresh());
        });
    unawaited(context.read<DoctorCubit>().refreshChats());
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
    super.dispose();
  }

  String query = '';
  String filter = 'all';

  List<ChatDto> _visible(List<dynamic> source) {
    final base = widget.focus == null
        ? source.cast<ChatDto>()
        : source
            .cast<ChatDto>()
            .where((chat) => chat.appointmentId == widget.focus!.id);
    return base.where((chat) {
      final haystack = (chat.patientName ?? '').toLowerCase();
      final matchesQuery =
          query.trim().isEmpty || haystack.contains(query.toLowerCase());
      final active = !chat.isClosed;
      final matchesFilter = filter == 'all' ||
          (filter == 'active' && active) ||
          (filter == 'closed' && !active);
      return matchesQuery && matchesFilter;
    }).toList();
  }

  bool searching = false;

  @override
  Widget build(BuildContext c) {
    final s = c.watch<DoctorCubit>().state;
    final all = s.chats.cast<ChatDto>().toList();
    final chats = _visible(s.chats);
    final activeCount = all.where((x) => !x.isClosed).length;
    final closedCount = all.length - activeCount;
    final cubit = c.read<DoctorCubit>();
    const filters = ['all', 'active', 'closed'];
    PeerHeader header([List<Widget> actions = const []]) => PeerHeader(
        title: 'Consultation Chats',
        subtitle: 'Your patient conversations',
        onBack: Navigator.canPop(c) ? () => Navigator.maybePop(c) : null,
        actions: [...actions, ..._notificationBellActions(c)]);
    final Widget search = searching
        ? Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
            child: TextField(
                key: const ValueKey('doctor-chats-query'),
                autofocus: true,
                onChanged: (v) => setState(() => query = v),
                decoration: InputDecoration(
                    hintText: 'Search patient conversations…',
                    prefixIcon: const Icon(Icons.search_rounded),
                    filled: true,
                    fillColor: c.care.surface,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide(color: c.care.line)))))
        : const SizedBox(width: double.infinity);
    // The Peer Navigator chat list's look (product owner, 2026-11-20), on the
    // frosted page (2026-12-24).
    // No AppBar here, so without SafeArea the header renders straight under
    // the status bar (confirmed on-device).
    return SafeArea(
        bottom: false,
        child: Scaffold(
            body: s.loading && s.chats.isEmpty
                ? Column(children: [
                    header(),
                    const Expanded(
                        child: Skeleton(
                            height: 90,
                            radius: 22,
                            gap: 10,
                            padding: EdgeInsets.symmetric(horizontal: 14)))
                  ])
                : s.error != null && s.chats.isEmpty
                    ? Column(children: [
                        header(),
                        Expanded(
                            child: ErrorPanel(s.error!,
                                onRetry: cubit.refreshChats))
                      ])
                    : RefreshIndicator(
                        onRefresh: cubit.refreshChats,
                        child: ListView(
                            // Clear of Android's own buttons.
                            padding: EdgeInsets.only(
                                bottom: 24 + MediaQuery.paddingOf(c).bottom),
                            children: [
                              header([
                                _ChatSearchButton(
                                    key: const ValueKey('doctor-chats-search'),
                                    active: searching,
                                    onTap: () => setState(() {
                                          searching = !searching;
                                          if (!searching) query = '';
                                        })),
                              ]),
                              CacheStatusBar(
                                  offline: s.offline,
                                  refreshing: s.refreshing,
                                  lastUpdated: s.lastUpdatedAt),
                              // Always takes this place, so the search field
                              // and the rows below keep theirs.
                              s.error != null
                                  ? InlineError(s.error!,
                                      onRetry: cubit.refreshChats)
                                  : const SizedBox.shrink(),
                              motionOff(c)
                                  ? search
                                  : AnimatedSize(
                                      duration:
                                          const Duration(milliseconds: 220),
                                      curve: Curves.easeOutCubic,
                                      alignment: Alignment.topCenter,
                                      child: search),
                              _ChatFilterTabs(
                                  labels: const [
                                    'All Chats',
                                    'Active',
                                    'Expired'
                                  ],
                                  counts: [
                                    all.length,
                                    activeCount,
                                    closedCount
                                  ],
                                  selected: filters.indexOf(filter),
                                  onSelected: (i) =>
                                      setState(() => filter = filters[i])),
                              const SizedBox(height: 14),
                              if (chats.isEmpty)
                                Appear(
                                    key: ValueKey('chats-$filter-none'),
                                    child: Padding(
                                        padding: const EdgeInsets.all(36),
                                        child: Text(
                                            query.trim().isNotEmpty
                                                ? 'No conversations match your search.'
                                                : filter == 'closed'
                                                    ? 'Conversations move here when their consultation time is over. The history stays readable.'
                                                    : 'No conversations found',
                                            textAlign: TextAlign.center,
                                            style:
                                                TextStyle(color: c.care.grey))))
                              else
                                // Keyed by place, not by chat: the 30 s
                                // refresh never replays the entrance, a new
                                // filter does.
                                for (final (i, chat) in chats.indexed)
                                  Appear(
                                      key: ValueKey('chats-$filter-$i'),
                                      index: i,
                                      child: Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                              14, 0, 14, 10),
                                          child: _ConvCard(
                                              chat: chat,
                                              onTap: () => Navigator.push(
                                                  c,
                                                  MaterialPageRoute(
                                                      builder: (_) =>
                                                          ChatThreadPage(
                                                              chat: chat)))))),
                              if (s.hasMoreChats)
                                TextButton(
                                    onPressed: s.loadingMoreChats
                                        ? null
                                        : () => cubit.refreshChats(older: true),
                                    child: Text(s.loadingMoreChats
                                        ? 'Loading…'
                                        : 'Load more conversations'))
                            ]))));
  }
}

/// The round search button in the list's header: glass, tinted green while
/// the search field is open.
class _ChatSearchButton extends StatelessWidget {
  const _ChatSearchButton(
      {super.key, required this.active, required this.onTap});
  final bool active;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final g = context.glass;
    return Pressable(
        scale: .92,
        child: Tooltip(
            message: 'Search',
            child: Material(
                color: active ? g.selected : g.capsule,
                shape: CircleBorder(
                    side: BorderSide(
                        color: active ? g.selectedLine : g.capsuleLine)),
                child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onTap,
                    child: SizedBox(
                        width: 46,
                        height: 46,
                        child: Icon(Icons.search_rounded,
                            size: 22,
                            color: active
                                ? g.selectedText
                                : context.care.navy))))));
  }
}

/// All, Active and Expired with their counts: the chosen one is solid green,
/// the others are glass.
class _ChatFilterTabs extends StatelessWidget {
  const _ChatFilterTabs(
      {required this.labels,
      required this.counts,
      required this.selected,
      required this.onSelected});
  final List<String> labels;
  final List<int> counts;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Row(children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: _tab(context, i, active: i == selected)),
        ],
      ]));

  Widget _tab(BuildContext context, int i, {required bool active}) => Pressable(
      child: Material(
          color: active ? context.care.primary : context.glass.capsule,
          shape: StadiumBorder(
              side: BorderSide(
                  color: active
                      ? context.care.primaryInk
                      : context.glass.capsuleLine)),
          child: InkWell(
              key: ValueKey('peer-pill-${labels[i]}'),
              customBorder: const StadiumBorder(),
              onTap: () => onSelected(i),
              child: SizedBox(
                  height: 40,
                  child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                            child: Text(labels[i],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: active
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                    color: active
                                        ? Colors.white
                                        : context.care.navy))),
                        const SizedBox(width: 6),
                        Container(
                            constraints: const BoxConstraints(minWidth: 22),
                            height: 22,
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            decoration: BoxDecoration(
                                color: active
                                    ? context.care.surface
                                    : context.glass.selected,
                                borderRadius: BorderRadius.circular(11)),
                            child: RollingNumber(counts[i],
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: active
                                        ? context.care.primaryInk
                                        : context.glass.selectedText))),
                      ])))));
}

/// One conversation in the Peer Navigator chat list's look: photo, name,
/// what to do next, last activity and an Active / Expired pill.
class _ConvCard extends StatelessWidget {
  const _ConvCard({required this.chat, required this.onTap});
  final ChatDto chat;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext c) {
    final active = !chat.isClosed;
    final name = chat.patientName ?? 'Patient';
    final last = DateTime.tryParse(chat.lastMessageAt ?? '')
        ?.toUtc()
        .add(const Duration(hours: 3));
    final now = ServerClock.now().add(const Duration(hours: 3));
    return GlassCard(
        key: ValueKey('doctor-chat-${chat.id}'),
        onTap: onTap,
        padding: const EdgeInsets.fromLTRB(18, 16, 16, 16),
        child: Row(children: [
          PeerAvatar(name,
              size: 56,
              api: c.read<DoctorCubit>().repo.api,
              photoPath: chat.appointmentId == null
                  ? null
                  : appointmentCounterpartPhotoPath(chat.appointmentId!)),
          const SizedBox(width: 16),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: c.care.navy)),
                const SizedBox(height: 4),
                Text(active ? chat.actionLabel : 'Consultation time is over',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14.5, color: c.care.grey)),
              ])),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(last == null ? '' : peerListTime(last, now: now),
                style: TextStyle(fontSize: 13, color: c.care.grey)),
            const SizedBox(height: 8),
            Row(mainAxisSize: MainAxisSize.min, children: [
              UnreadChatsBuilder(builder: (context, unread) {
                final count = unread?.of(chat.id) ?? 0;
                return Semantics(
                    label: count > 0 ? '$count unread' : null,
                    child: UnreadBadge(count));
              }),
              const SizedBox(width: 6),
              Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                      color: active ? c.care.mint : c.care.field,
                      borderRadius: BorderRadius.circular(14)),
                  child: Text(active ? 'Active' : 'Expired',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: active ? c.care.peerGreenInk : c.care.grey))),
            ]),
          ]),
        ]));
  }
}

class ChatThreadPage extends StatefulWidget {
  const ChatThreadPage(
      {super.key, required this.chat, this.inCall = false, this.files});
  final ChatDto chat;

  /// The patient's files, shown above the messages during a call.
  final CallFiles? files;

  /// Shown over a live call (in-call chat): no "Start Video Call" button.
  final bool inCall;
  @override
  State<ChatThreadPage> createState() => _ChatThreadState();
}

class _ChatThreadState extends State<ChatThreadPage> {
  final input = TextEditingController();
  late final ScreenRefresh _screenRefresh;
  late final LiveChatHook _live;
  bool _polling = false;
  DateTime? _refreshFailure;
  bool hasOlder = true, loadingOlder = false;
  final _acknowledged = <String>{};
  final _displayed = <String>{};
  bool _ackBusy = false;

  /// Opens with the messages last seen on this phone; [load] adds what came
  /// since.
  late List<MessageDto> messages =
      context.read<DoctorCubit>().repo.savedMessages(widget.chat.id) ?? [];
  bool loading = true, sending = false, uploadingAttachment = false;
  Uint8List? pendingAttachment;
  String? pendingMime, pendingUploadKey, attachmentError;
  bool notSent = false;
  bool serverClosed = false;
  String? error;

  /// Read receipts and adaptive polling (2026-11-17): how far the patient has
  /// read, the text being sent (shown as "Sending…"), the last activity and
  /// the newest incoming message already marked read.
  DateTime? _peerReadUpTo;
  String? _pendingText;
  DateTime? _lastActivity;
  String? _lastMarkedRead;

  /// The newest message on screen, and whether it came in while the chat was
  /// open. Only such a message rises into place, once: history, polling and a
  /// reload never play it again.
  String? _newestId;
  bool _arrived = false;

  bool _justArrived(String newestId) {
    if (newestId != _newestId) {
      _arrived = _newestId != null;
      _newestId = newestId;
    }
    return _arrived;
  }

  /// 3 s while active (a message in the last 2 minutes), 10 s for the next
  /// 10 minutes, then 30 s — instead of a fixed 10 s for every open chat.
  Duration _pollInterval(DateTime now) {
    final last = _lastActivity;
    if (last == null) return const Duration(seconds: 10);
    final quiet = now.difference(last);
    if (quiet < const Duration(minutes: 2)) return const Duration(seconds: 3);
    if (quiet < const Duration(minutes: 12)) {
      return const Duration(seconds: 10);
    }
    return const Duration(seconds: 30);
  }

  /// After every successful fetch: picks up the patient's read receipt, notes
  /// activity, and marks the newest patient message read (once each).
  void _afterRefresh(List<MessageDto> fetched) {
    if (!mounted) return;
    final cubit = context.read<DoctorCubit>();
    final receipt = cubit.repo.peerReadUpTo(widget.chat.id);
    if (receipt != null && receipt != _peerReadUpTo) {
      setState(() => _peerReadUpTo = receipt);
    }
    if (fetched.isNotEmpty) _lastActivity = DateTime.now();
    final me = cubit.state.profile?.userId;
    if (me == null) return;
    for (final m in messages.reversed) {
      if (m.senderId == me) continue;
      if (m.id != _lastMarkedRead) {
        _lastMarkedRead = m.id;
        unawaited(cubit.repo
            .markChatRead(widget.chat.id, m.id)
            .catchError((Object _) => _lastMarkedRead = null));
      }
      break;
    }
  }

  /// Rebuilds the moment the chat window closes, so a screen left open turns
  /// read-only and shows "Expired" without being reopened.
  Timer? _expiryTimer;

  @override
  void dispose() {
    _live.dispose();
    _screenRefresh.dispose();
    _expiryTimer?.cancel();
    pendingAttachment = null;
    input.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    input.addListener(() {
      if (mounted) setState(() {});
    });
    load();
    unawaited(ack('CHAT_OPENED'));
    unawaited(ack('CONSULTATION_OPENED'));
    // Taken for this chat when Android closed the app behind the camera.
    unawaited(_attachPhoto(
        () async => (await _camera.collect(_photoPlace)).firstOrNull));
    // A live nudge for this conversation fetches it at once.
    _live = LiveChatHook(
        wants: (nudge) => nudge.concerns(widget.chat.id),
        onNudge: () =>
            unawaited(_screenRefresh.run().catchError((Object _) {})),
        onConnectionChange: () => _screenRefresh.reschedule());
    _screenRefresh = ScreenRefresh(() async {
      if (_polling || !mounted) return;
      _polling = true;
      try {
        final next = await refreshMessages();
        final failedAt = _refreshFailure;
        if (failedAt != null && mounted) {
          try {
            await context.read<DoctorCubit>().repo.acknowledgeChat(
                widget.chat, 'CHAT_REFRESH_FAILED',
                clientOccurredAt: failedAt);
            await ack('CHAT_REFRESH_SUCCEEDED');
            _refreshFailure = null;
          } catch (_) {
            /* Retry observational acknowledgement after recovery. */
          }
        }
        if (mounted) {
          setState(() {
            messages = merge(messages, next);
            error = null;
          });
          _afterRefresh(next);
        }
      } catch (_) {
        _refreshFailure ??= DateTime.now().toUtc();
        /* Keep visible history; manual refresh reports errors. */
      } finally {
        _polling = false;
      }
    },
        interval: const Duration(seconds: 10),
        // 30 s throughout while live nudges arrive.
        intervalFor: () => _live.pollEvery(_pollInterval(DateTime.now())),
        enabled: () => !widget.chat.isClosed && !serverClosed,
        hasError: () => _refreshFailure != null,
        networkChanges: context.read<DoctorCubit>().connectivity?.changes);
    final expiresAt = DateTime.tryParse(widget.chat.expiresAt ?? '');
    final untilExpiry = expiresAt?.difference(ServerClock.now());
    if (untilExpiry != null && !untilExpiry.isNegative) {
      _expiryTimer = Timer(untilExpiry + const Duration(seconds: 1), () {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _screenRefresh.attach(context);
  }

  Future<List<MessageDto>> refreshMessages() async {
    final source = context.read<DoctorCubit>().repo;
    if (messages.isEmpty) return source.messages(widget.chat.id);
    final result = <MessageDto>[];
    var after = messages.last;
    // Catch up incrementally; older pages stay in memory and are never redownloaded by a tick.
    for (var pageNumber = 0; pageNumber < 4; pageNumber++) {
      final page = await source.newerMessages(widget.chat.id, after);
      result.addAll(page);
      if (page.length < 50) break;
      after = page.last;
    }
    return result;
  }

  List<MessageDto> merge(List<MessageDto> old, List<MessageDto> next) {
    final all = {for (final m in old) m.id: m, for (final m in next) m.id: m}
        .values
        .toList();
    all.sort((a, b) {
      final time = compareMessageInstants(a.sentAt, b.sentAt);
      return time == 0 ? a.id.compareTo(b.id) : time;
    });
    return all;
  }

  Future<void> ack(String event, {List<String> ids = const []}) async {
    try {
      await context
          .read<DoctorCubit>()
          .repo
          .acknowledgeChat(widget.chat, event, messages: ids);
    } catch (_) {
      /* Observational acknowledgement; sending remains server-authorized. */
    }
  }

  Future<void> acknowledgeDisplayed() async {
    if (_ackBusy || !mounted) return;
    final ids = _displayed.difference(_acknowledged).take(50).toList();
    if (ids.isEmpty) return;
    _ackBusy = true;
    try {
      await context.read<DoctorCubit>().repo.acknowledgeChat(
          widget.chat, 'CHAT_READ_ACKNOWLEDGED',
          messages: ids);
      _acknowledged.addAll(ids);
    } catch (_) {/* Retry after another displayed refresh. */} finally {
      _ackBusy = false;
    }
  }

  Future<void> loadOlder() async {
    if (loadingOlder || !hasOlder || messages.isEmpty) return;
    setState(() => loadingOlder = true);
    try {
      final old = await context
          .read<DoctorCubit>()
          .repo
          .olderMessages(widget.chat.id, messages.first);
      if (mounted) {
        setState(() {
          messages = merge(messages, old);
          hasOlder = old.length == 50;
        });
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => loadingOlder = false);
    }
  }

  Future<void> load() async {
    if (mounted) setState(() => loading = true);
    try {
      final next = await refreshMessages();
      if (messages.isEmpty) hasOlder = next.length == 50;
      messages = merge(messages, next);
      error = null;
      _afterRefresh(next);
    } on ApiException catch (e) {
      if (e.status == 403 || e.status == 404) {
        // The doctor's access to this chat has ended.
        if (mounted) {
          context.read<DoctorCubit>().repo.forgetMessages(widget.chat.id);
        }
        messages = [];
      }
      error = 'Unable to load this conversation.';
    } catch (_) {
      error = 'Unable to load this conversation.';
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> send() async {
    final text = input.text.trim();
    if (text.isEmpty || sending || widget.chat.isClosed || serverClosed) return;
    await _sendText(text);
    // What was typed while it was on its way stays.
    if (!notSent && input.text.trim() == text) input.clear();
  }

  /// Shared by the text-field send button and the canned-reply pills below —
  /// mirrors the prototype's `sendDoctorCanned(text)`, which dispatches the
  /// preset clinical text immediately rather than merely prefilling the box
  /// (`docs/design/prototype/index.html` ~14763).
  Future<void> _sendText(String text) async {
    if (text.isEmpty || sending || widget.chat.isClosed || serverClosed) return;
    setState(() {
      sending = true;
      _pendingText = text;
      _arrived = false;
    });
    _lastActivity = DateTime.now();
    try {
      final sent = await context
          .read<DoctorCubit>()
          .repo
          .sendMessage(widget.chat.id, text);
      if (mounted) {
        // The stored message replaces the "Sending…" bubble in one frame.
        setState(() {
          notSent = false;
          _pendingText = null;
          messages = merge(messages, [MessageDto.fromJson(sent)]);
        });
      }
      _screenRefresh.reschedule();
      await load();
      // Refresh the bounded conversation-list cache after a confirmed send.
      if (mounted) await context.read<DoctorCubit>().loadAll();
    } catch (e) {
      final over = e is ApiException && e.status == 403 && await _isOver();
      if (mounted) {
        setState(() {
          notSent = true;
          if (over) serverClosed = true;
        });
      }
      if (mounted) showError(context, e);
    } finally {
      if (mounted) {
        setState(() {
          sending = false;
          _pendingText = null;
        });
      }
    }
  }

  /// Whether a refused send means the chat is over: only when the server's
  /// own list says so. Any other refusal keeps the text box.
  Future<bool> _isOver() async {
    if (!mounted) return false;
    final cubit = context.read<DoctorCubit>();
    await cubit.refreshChats();
    return cubit.state.chats
        .cast<ChatDto>()
        .any((c) => c.id == widget.chat.id && c.isClosed);
  }

  Future<void> pickAttachment() async {
    if (uploadingAttachment || widget.chat.isClosed || serverClosed) return;
    final select = await showModalBottomSheet<String>(
        context: context,
        builder: (context) => SafeArea(
            child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Attach to consultation',
                          style: TextStyle(
                              fontSize: 20, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Text('A JPEG or PNG clinical image',
                          style: TextStyle(color: context.care.textSub)),
                      const SizedBox(height: 8),
                      ListTile(
                          leading: const Icon(Icons.photo_camera_outlined),
                          title: const Text('Take a photo'),
                          onTap: () => Navigator.pop(context, 'camera')),
                      ListTile(
                          leading: const Icon(Icons.photo_library_outlined),
                          title: const Text('Choose from gallery'),
                          onTap: () => Navigator.pop(context, 'gallery')),
                      ListTile(
                          leading: const Icon(Icons.description_outlined),
                          title: const Text('Choose a file'),
                          onTap: () => Navigator.pop(context, 'file')),
                    ]))));
    if (select == null || !mounted) return;
    if (select != 'file') {
      final source =
          select == 'camera' ? ImageSource.camera : ImageSource.gallery;
      await _attachPhoto(() => _camera.pick(_photoPlace, source));
      return;
    }
    try {
      final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: const ['jpg', 'jpeg', 'png'],
          withData: true);
      if (result == null) return;
      final file = result.files.single;
      Uint8List bytes;
      try {
        if (!mounted) return;
        if (file.size > 10 * 1024 * 1024) {
          throw const ApiException(413, 'Select an image smaller than 10 MB.');
        }
        bytes = file.bytes ?? await File(file.path!).readAsBytes();
      } finally {
        await FilePicker.platform.clearTemporaryFiles();
      }
      final photo = await photoToSend(ReviewedPhoto(bytes,
          file.extension?.toLowerCase() == 'png' ? 'image/png' : 'image/jpeg'));
      if (!mounted) return;
      pendingAttachment = photo.bytes;
      pendingMime = photo.mimeType;
      pendingUploadKey = List.generate(
          16,
          (_) => Random.secure()
              .nextInt(256)
              .toRadixString(16)
              .padLeft(2, '0')).join();
      await uploadAttachment();
    } catch (e) {
      if (mounted) {
        setState(() => attachmentError = e is ApiException
            ? e.userMessage
            : 'Unable to select this image. Please retry.');
      }
    }
  }

  CameraReturn get _camera =>
      CameraReturn(context.read<DoctorCubit>().repo.api);
  String get _photoPlace => 'chat:${widget.chat.id}';

  /// Camera or gallery. The picker's own copy is deleted once read, so the
  /// clinical photo is not left in a generic disk cache.
  Future<void> _attachPhoto(Future<XFile?> Function() take) async {
    try {
      final file = await take();
      if (file == null || !mounted) return;
      final name = file.name.toLowerCase();
      final png = name.endsWith('.png');
      final jpeg = name.endsWith('.jpg') || name.endsWith('.jpeg');
      Uint8List? bytes;
      try {
        if (!png && !jpeg) {
          throw const ApiException(422, 'Select a JPEG or PNG image.');
        }
        if (await file.length() > 10 * 1024 * 1024) {
          throw const ApiException(413, 'Select an image smaller than 10 MB.');
        }
        bytes = await file.readAsBytes();
      } finally {
        try {
          final copy = File(file.path);
          if (await copy.exists()) await copy.delete();
        } catch (_) {/* best-effort cleanup */}
      }
      if (!mounted) return;
      final photo =
          await reviewPhoto(context, bytes, png ? 'image/png' : 'image/jpeg');
      if (photo == null || !mounted) return;
      pendingAttachment = photo.bytes;
      pendingMime = photo.mimeType;
      pendingUploadKey = List.generate(
          16,
          (_) => Random.secure()
              .nextInt(256)
              .toRadixString(16)
              .padLeft(2, '0')).join();
      await uploadAttachment();
    } catch (e) {
      if (mounted) {
        setState(() => attachmentError = e is ApiException
            ? e.userMessage
            : 'Unable to use this image. Please retry.');
      }
    }
  }

  Future<void> uploadAttachment() async {
    if (uploadingAttachment || pendingAttachment == null) return;
    setState(() {
      uploadingAttachment = true;
      attachmentError = null;
    });
    try {
      final message = await context
          .read<DoctorCubit>()
          .repo
          .uploadClinicalImage(widget.chat.id, pendingAttachment!, pendingMime!,
              pendingUploadKey!);
      if (!mounted) return;
      setState(() {
        messages = [...messages.where((m) => m.id != message.id), message];
        pendingAttachment = null;
        pendingMime = null;
        pendingUploadKey = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() => attachmentError = e is ApiException && e.isConflict
            ? 'Document upload is currently unavailable. Your image was not sent.'
            : e is ApiException
                ? e.userMessage
                : 'Upload was not confirmed. Please retry.');
      }
    } finally {
      if (mounted) setState(() => uploadingAttachment = false);
    }
  }

  @override
  Widget build(BuildContext c) {
    final chat = widget.chat;
    final name = chat.patientName ?? 'Patient';
    final myUserId = c.watch<DoctorCubit>().state.profile?.userId;
    return Scaffold(
        // Over a call it sits in a sheet with no frosted page behind it, so
        // it brings its own.
        backgroundColor: widget.inCall ? c.glass.page : null,
        body: SafeArea(
            child: Column(children: [
          _ChatTopBar(
              name: name,
              chat: chat,
              closed: chat.isClosed || serverClosed,
              inCall: widget.inCall),
          // Out of the way while typing: a small phone needs the room.
          if (widget.files != null && MediaQuery.viewInsetsOf(c).bottom == 0)
            _CallFilesStrip(
                files: widget.files!, appointmentId: chat.appointmentId ?? ''),
          if (chat.expiresAt != null || chat.isClosed)
            _ChatExpiryBar(chat: chat),
          // The placeholder and the error page only while nothing is shown yet;
          // a reload (after every send) keeps the conversation on screen
          // (bug audit Care L3: it flickered to a spinner after each send).
          Expanded(
              child: loading && messages.isEmpty
                  ? const Skeleton(
                      height: 56, radius: 12, padding: EdgeInsets.all(16))
                  : error != null && messages.isEmpty
                      ? ErrorPanel(error!, onRetry: load)
                      : messages.isEmpty
                          ? Center(
                              child: Text('No messages yet',
                                  style: TextStyle(color: c.care.textSub)))
                          : Appear(
                              child: ListView.builder(
                                  reverse: true,
                                  scrollCacheExtent:
                                      const ScrollCacheExtent.pixels(0),
                                  padding: const EdgeInsets.all(16),
                                  itemCount: messages.length +
                                      1 +
                                      (_pendingText != null ? 1 : 0),
                                  itemBuilder: (_, index) {
                                    final pending = _pendingText;
                                    if (pending != null && index == 0) {
                                      return Appear(
                                          key: const ValueKey('sending'),
                                          always: true,
                                          child: _PendingDoctorBubble(
                                              text: pending));
                                    }
                                    final i =
                                        pending != null ? index - 1 : index;
                                    if (i == messages.length) {
                                      return hasOlder
                                          ? TextButton(
                                              onPressed: loadingOlder
                                                  ? null
                                                  : loadOlder,
                                              child: Text(loadingOlder
                                                  ? 'Loading history...'
                                                  : 'Load earlier messages'))
                                          : const SizedBox.shrink();
                                    }
                                    final m = messages[messages.length - 1 - i];
                                    if (m.senderId != myUserId) {
                                      _displayed.add(m.id);
                                      WidgetsBinding.instance
                                          .addPostFrameCallback(
                                              (_) => acknowledgeDisplayed());
                                    }
                                    final bubble = ClinicalMessageBubble(
                                        message: m,
                                        myUserId: myUserId,
                                        receipt:
                                            receiptFor(m.sentAt, _peerReadUpTo),
                                        onViewAttachment: () => Navigator.push(
                                            c,
                                            MaterialPageRoute(
                                                builder: (_) =>
                                                    ClinicalImageViewer(
                                                        load: () => c
                                                            .read<DoctorCubit>()
                                                            .repo
                                                            .clinicalImage(
                                                                chat.id,
                                                                m.id)))));
                                    // The doctor's own text already rose into
                                    // place as the "Sending…" bubble.
                                    return index == 0 &&
                                            _justArrived(m.id) &&
                                            (m.senderId != myUserId ||
                                                m.attachmentId != null)
                                        ? Appear(
                                            key: ValueKey('arrived-${m.id}'),
                                            always: true,
                                            child: bubble)
                                        : bubble;
                                  }))),
          if (chat.isClosed || serverClosed)
            Padding(
                padding: const EdgeInsets.all(14),
                child: Text('Consultation ended. This history is read-only.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: c.care.danger, fontSize: 12)))
          else ...[
            Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                decoration: BoxDecoration(
                    color: c.glass.nav,
                    border: Border(top: BorderSide(color: c.glass.navLine))),
                child: Column(children: [
                  if (notSent)
                    Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                                'NOT SENT — reconnect and tap send again.',
                                style: TextStyle(
                                    color: c.care.danger, fontSize: 11)))),
                  if (attachmentError != null)
                    Text(attachmentError!,
                        style: TextStyle(color: c.care.danger)),
                  if (pendingAttachment != null && !uploadingAttachment)
                    TextButton(
                        onPressed: uploadAttachment,
                        child: const Text('Retry image upload')),
                  Row(children: [
                    Pressable(
                        scale: .92,
                        enabled: !uploadingAttachment,
                        child: IconButton(
                            tooltip: 'Attach clinical image',
                            onPressed:
                                uploadingAttachment ? null : pickAttachment,
                            icon: uploadingAttachment
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2))
                                : Icon(Icons.attach_file,
                                    color: c.care.primaryInk),
                            constraints: const BoxConstraints(
                                minWidth: 48, minHeight: 48))),
                    Expanded(
                        child: Container(
                            decoration: BoxDecoration(
                                color: c.care.surface,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(color: c.care.border)),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: TextField(
                                controller: input,
                                textInputAction: TextInputAction.send,
                                onSubmitted: (_) => send(),
                                minLines: 1,
                                maxLines: 4,
                                maxLength: 2000,
                                style: const TextStyle(fontSize: 12.5),
                                decoration: const InputDecoration(
                                    filled: false,
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                    disabledBorder: InputBorder.none,
                                    hintText: 'Type your message',
                                    isDense: true,
                                    counterText: '',
                                    contentPadding:
                                        EdgeInsets.symmetric(vertical: 10))))),
                    const SizedBox(width: 8),
                    Pressable(
                        scale: .92,
                        enabled: !sending && input.text.trim().isNotEmpty,
                        child: IconButton.filled(
                            tooltip: 'Send message',
                            onPressed: sending || input.text.trim().isEmpty
                                ? null
                                : send,
                            style: IconButton.styleFrom(
                                minimumSize: const Size(48, 48),
                                backgroundColor: c.care.primary,
                                foregroundColor: Colors.white,
                                disabledBackgroundColor: c.care.surfaceSubtle),
                            icon: sending
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: Colors.white))
                                : const Icon(Icons.send, size: 20))),
                  ])
                ]))
          ]
        ])));
  }
}

/// The files the patient attached before the call, side by side above the
/// messages. Nothing is shown while there are none.
class _CallFilesStrip extends StatefulWidget {
  const _CallFilesStrip({required this.files, required this.appointmentId});
  final CallFiles files;
  final String appointmentId;
  @override
  State<_CallFilesStrip> createState() => _CallFilesStripState();
}

class _CallFilesStripState extends State<_CallFilesStrip> {
  /// New when this panel opened, or since: marked until it is closed.
  final _new = <String>{};

  @override
  void initState() {
    super.initState();
    widget.files.addListener(_look);
    _look();
    unawaited(widget.files.refresh());
  }

  @override
  void dispose() {
    widget.files.removeListener(_look);
    super.dispose();
  }

  /// On screen now, so no longer counted on the call's chat button.
  void _look() {
    final fresh = widget.files.files.where(widget.files.isNew);
    if (fresh.isEmpty) return;
    _new.addAll([for (final file in fresh) file.id]);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.files.markSeen();
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: widget.files,
      builder: (context, _) {
        final files = widget.files.files;
        if (files.isEmpty) return const SizedBox.shrink();
        return Container(
            key: const ValueKey('call-files'),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
                border:
                    Border(bottom: BorderSide(color: context.glass.cardLine))),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Text('Patient’s files (${files.length})',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: context.care.navy))),
              const SizedBox(height: 8),
              SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(children: [
                    for (final (i, file) in files.indexed)
                      Padding(
                          padding: EdgeInsets.only(left: i == 0 ? 0 : 10),
                          child: SizedBox(
                              width: 232,
                              child: DocumentButton(
                                  title: _new.contains(file.id)
                                      ? 'File ${i + 1} • New'
                                      : 'File ${i + 1}',
                                  appointmentId: widget.appointmentId,
                                  documentId: file.id,
                                  mimeType: file.mimeType))),
                  ])),
            ]));
      });
}

class _ChatTopBar extends StatelessWidget {
  const _ChatTopBar(
      {required this.name,
      required this.chat,
      required this.closed,
      this.inCall = false});

  /// The chat can no longer be messaged (its time is over or it was closed).
  final bool closed;
  final bool inCall;
  final String name;
  final ChatDto chat;
  @override
  Widget build(BuildContext c) {
    final colors = _avatarColors(c, chat.patientId ?? chat.id);
    return Container(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
        decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.glass.cardLine))),
        child: Row(children: [
          Tooltip(
              message: 'Back',
              child: Pressable(
                  scale: .92,
                  child: InkWell(
                      onTap: () => Navigator.pop(c),
                      borderRadius: BorderRadius.circular(11),
                      child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                              color: c.glass.capsule,
                              borderRadius: BorderRadius.circular(11),
                              border: Border.all(color: c.glass.capsuleLine)),
                          alignment: Alignment.center,
                          child: const Icon(Icons.arrow_back, size: 20))))),
          const SizedBox(width: 8),
          PersonPhoto(
              api: c.read<DoctorCubit>().repo.api,
              path: chat.appointmentId == null
                  ? null
                  : appointmentCounterpartPhotoPath(chat.appointmentId!),
              size: 36,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.care.primaryInk, width: 1.5),
              fallback: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                      color: colors.$1,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.care.primaryInk, width: 1.5)),
                  alignment: Alignment.center,
                  child: Text(_personInitials(name),
                      style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                          color: colors.$2)))),
          const SizedBox(width: 10),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w800)),
                const SizedBox(height: 3),
                StatusChip(closed ? 'Expired' : 'Active',
                    key: ValueKey(
                        closed ? 'chat-status-expired' : 'chat-status-active'),
                    color: closed ? c.care.surfaceSubtle : c.care.primaryLight,
                    textColor: closed ? c.care.textSub : c.care.primaryDark)
              ])),
          Pressable(
              scale: .92,
              enabled: chat.appointmentId != null,
              child: InkWell(
                  onTap: chat.appointmentId == null
                      ? null
                      : () => Navigator.push(
                          c,
                          MaterialPageRoute(
                              builder: (_) => HistoryPage(
                                  appointmentId: chat.appointmentId!))),
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                          color: c.glass.capsule,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.glass.capsuleLine)),
                      alignment: Alignment.center,
                      child: const Icon(Icons.history, size: 17)))),
          const SizedBox(width: 6),
          if (chat.modality == 'VIDEO' && !closed && !inCall)
            _ChatIconBtn(
                icon: Icons.videocam_outlined,
                tooltip: 'Start Video Call',
                onTap: chat.modality != 'VIDEO' ||
                        chat.appointmentId == null ||
                        chat.isClosed
                    ? null
                    : () => _callScreenGuard.push(c,
                        (_) => AgoraPage(appointmentId: chat.appointmentId!))),
          const SizedBox(width: 6),
          if (!chat.isClosed)
            _ChatIconBtn(
                icon: Icons.medical_services_outlined,
                tooltip: 'Snap & Send Rx',
                // Opens with this chat's own consultation selected.
                onTap: () => Navigator.push(
                    c,
                    MaterialPageRoute(
                        builder: (_) => ScannerPage(
                            initialAppointment: c
                                .read<DoctorCubit>()
                                .state
                                .queue
                                .whereType<AppointmentDto>()
                                .where((a) => a.id == chat.appointmentId)
                                .firstOrNull))))
        ]));
  }
}

/// Small square icon-button used in the chat thread's top bar for quick
/// actions (prototype `.chat-icon-btn`, `docs/design/prototype/index.html` ~7470-7486).
class _ChatIconBtn extends StatelessWidget {
  const _ChatIconBtn(
      {required this.icon, required this.tooltip, required this.onTap});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    return Pressable(
        scale: .92,
        enabled: onTap != null,
        child: Tooltip(
            message: tooltip,
            child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(10),
                child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                        color: context.glass.capsule,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: context.glass.capsuleLine)),
                    alignment: Alignment.center,
                    child: Icon(icon,
                        size: 17,
                        color: onTap == null
                            ? context.care.textSub.withValues(alpha: 0.5)
                            : null)))));
  }
}

class _ChatExpiryBar extends StatelessWidget {
  const _ChatExpiryBar({required this.chat});
  final ChatDto chat;
  @override
  Widget build(BuildContext c) {
    final locked = chat.isClosed;
    final expiresAt = DateTime.tryParse(chat.expiresAt ?? '');
    final remaining = expiresAt?.difference(ServerClock.now());
    final label = locked
        ? 'Consultation time is over.'
        : (remaining == null || remaining.isNegative)
            ? 'Consultation chat active'
            : remaining.inHours > 0
                ? 'Chat open (${remaining.inHours}h ${remaining.inMinutes % 60}m left)'
                : 'Chat open (${remaining.inMinutes + 1} min left)';
    return Container(
        margin: const EdgeInsets.fromLTRB(14, 8, 14, 0),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
            color: locked
                ? c.care.pick(const Color(0xFFFEF2F2), CareDark.dangerContainer)
                : c.care.pick(const Color(0xFFECFDF5), CareDark.highlight),
            border: Border.all(
                color: locked
                    ? const Color(0xFFFECACA)
                    : c.care
                        .pick(const Color(0xFFA7F3D0), CareDark.highlightLine)),
            borderRadius: BorderRadius.circular(10)),
        child: Row(children: [
          Icon(locked ? Icons.lock_outline : Icons.hourglass_bottom,
              size: 14,
              color: locked
                  ? c.care.danger
                  : c.care.pick(const Color(0xFF065F46), CareDark.primaryText)),
          const SizedBox(width: 6),
          Expanded(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 11,
                      color: locked
                          ? c.care.danger
                          : c.care.pick(
                              const Color(0xFF065F46), CareDark.primaryText))))
        ]));
  }
}
