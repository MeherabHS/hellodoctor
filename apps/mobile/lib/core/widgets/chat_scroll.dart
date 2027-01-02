// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/scheduler.dart';

import 'unread_badge.dart';

/// The messages of one chat, the newest at the bottom, for chats of 500 and
/// more (edge cases 2027-01-01, EC-44). While one reads further up, a message
/// that comes in goes below and nothing moves; a button with their number
/// leads back down. Older messages are asked for on the way up.
class ChatScroll extends StatefulWidget {
  const ChatScroll({
    super.key,
    required this.ids,
    required this.itemBuilder,
    required this.newestLabel,
    this.ownNewest = false,
    this.sending,
    this.earlier,
    this.onEarlier,
    this.padding = const EdgeInsets.all(16),
    this.cacheExtent,
  });

  /// The messages, oldest first.
  final List<String> ids;
  final Widget Function(BuildContext context, int index) itemBuilder;

  /// What the button down says; the number that came in since, or 0.
  final String Function(int count) newestLabel;

  /// The newest one was written here, so it is shown at once.
  final bool ownNewest;

  /// A message on its way, under the newest one.
  final Widget? sending;

  /// Shown above the oldest one while the server has older ones.
  final Widget? earlier;

  /// Asks for them. Null while that is under way.
  final VoidCallback? onEarlier;
  final EdgeInsets padding;
  final ScrollCacheExtent? cacheExtent;

  @override
  State<ChatScroll> createState() => _ChatScrollState();
}

class _ChatScrollState extends State<ChatScroll> {
  final _scroll = ScrollController();
  final _history = UniqueKey();

  /// The newest message when one was last at the bottom. What comes in later
  /// goes into a list of its own below it.
  late String? _upTo = widget.ids.lastOrNull;
  bool _away = false;
  bool _marginBelow = false;
  bool _jumping = false;

  /// The oldest message when older ones were asked for. Without an answer only
  /// the button asks again.
  String? _askedBefore;

  int get _below {
    final at = _upTo == null ? -1 : widget.ids.lastIndexOf(_upTo!);
    return at < 0 ? 0 : widget.ids.length - 1 - at;
  }

  @override
  void didUpdateWidget(ChatScroll old) {
    super.didUpdateWidget(old);
    final wrote = widget.sending != null && old.sending == null ||
        widget.ownNewest && widget.ids.lastOrNull != old.ids.lastOrNull;
    if (wrote) {
      _upTo = widget.ids.lastOrNull;
      WidgetsBinding.instance.addPostFrameCallback((_) => _toEnd());
    } else if (!_away) {
      _upTo = widget.ids.lastOrNull;
    }
    // The margin at the bottom moves under the first one that came in.
    if (!_marginBelow && _below > 0 && _scroll.hasClients) {
      _scroll.position.correctBy(-widget.padding.bottom);
    }
    _marginBelow = _below > 0;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _toEnd([double up = 0]) {
    if (!mounted) return;
    setState(() {
      _upTo = widget.ids.lastOrNull;
      _away = _marginBelow = false;
    });
    if (!_scroll.hasClients) return;
    _jumping = true; // measured against the list as it was: not for _onScroll
    _scroll.jumpTo(up);
    _jumping = false;
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || _jumping) return false;
    final at = n.metrics;
    final away = at.pixels > at.minScrollExtent + 80;
    // All the way down again: what came in since is seen, and part of the rest.
    if (n is ScrollEndNotification && !away && _below > 0) {
      final up = at.pixels - at.minScrollExtent;
      WidgetsBinding.instance.addPostFrameCallback((_) => _toEnd(up));
    }
    final ask = n is ScrollUpdateNotification &&
        widget.onEarlier != null &&
        at.extentAfter < 800 &&
        _askedBefore != widget.ids.firstOrNull;
    if (!ask && away == _away) return false;
    void act() {
      if (!mounted) return;
      if (ask) {
        _askedBefore = widget.ids.firstOrNull;
        widget.onEarlier?.call();
      }
      if (away != _away) setState(() => _away = away);
    }

    // A list that was just laid out reports too.
    SchedulerBinding.instance.schedulerPhase ==
            SchedulerPhase.persistentCallbacks
        ? WidgetsBinding.instance.addPostFrameCallback((_) => act())
        : act();
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final below = _below, known = widget.ids.length - below;
    final sending = widget.sending, earlier = widget.earlier;
    final first = sending == null ? 0 : 1;
    final pad = widget.padding;
    return NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: Stack(children: [
          Positioned.fill(
              child: CustomScrollView(
                  controller: _scroll,
                  reverse: true,
                  center: _history,
                  scrollCacheExtent: widget.cacheExtent,
                  slivers: [
                if (below > 0)
                  SliverPadding(
                      padding: pad.copyWith(top: 0),
                      sliver: SliverList.builder(
                          itemCount: below,
                          itemBuilder: (c, i) =>
                              widget.itemBuilder(c, known + i))),
                SliverPadding(
                    key: _history,
                    padding: below > 0 ? pad.copyWith(bottom: 0) : pad,
                    sliver: SliverList.builder(
                        itemCount: first + known + (earlier == null ? 0 : 1),
                        itemBuilder: (c, i) {
                          if (i < first) return sending;
                          final index = known - 1 - (i - first);
                          return index < 0
                              ? earlier
                              : widget.itemBuilder(c, index);
                        })),
              ])),
          if (_away)
            Positioned(
                right: 12,
                bottom: 12,
                child: _ToNewest(
                    count: below,
                    label: widget.newestLabel(below),
                    onTap: _toEnd)),
        ]));
  }
}

class _ToNewest extends StatelessWidget {
  const _ToNewest(
      {required this.count, required this.label, required this.onTap});
  final int count;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Stack(clipBehavior: Clip.none, children: [
      Material(
          color: colors.surface,
          elevation: 3,
          shape: const CircleBorder(),
          child: IconButton(
              key: const ValueKey('chat-to-newest'),
              tooltip: label,
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              onPressed: onTap,
              icon: Icon(Icons.keyboard_arrow_down_rounded,
                  size: 28, color: colors.primary))),
      if (count > 0)
        Positioned(
            top: -6,
            right: 0,
            child: ExcludeSemantics(child: UnreadBadge(count))),
    ]);
  }
}

String newestMessagesLabel(int count) => switch (count) {
      0 => 'Go to the newest message',
      1 => '1 new message',
      _ => '$count new messages',
    };
