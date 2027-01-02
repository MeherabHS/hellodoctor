// Copyright © 2026 Meherab Hossain. All rights reserved. See LICENSE.

import '../../../core/l10n/app_words.dart';
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/network/api_client.dart';
import 'chat_models.dart';
import 'chat_repository.dart';

const _unset = Object();

class ChatState {
  const ChatState({
    this.loading = false,
    this.error,
    this.messages = const [],
    this.sending = false,
    this.notSent = false,
    this.serverLocked = false,
    this.hasOlder = true,
    this.loadingOlder = false,
    this.uploadingImage = false,
    this.imageError,
    this.imagePending = false,
    this.peerReadUpTo,
    this.pendingText,
  });
  final bool loading, sending, notSent, serverLocked, hasOlder, loadingOlder;
  final String? error;

  /// An image is being sent; [imageError] is why the last one was not, and
  /// [imagePending] means it is kept for a retry.
  final bool uploadingImage, imagePending;
  final String? imageError;
  final List<ChatMessageDto> messages;

  /// The other party has read every message sent at or before this time
  /// (server read receipt); null until they read anything.
  final DateTime? peerReadUpTo;

  /// Text of the message being sent, shown as a "Sending…" bubble until the
  /// server confirms it.
  final String? pendingText;

  /// Delivery state of one of the caller's own messages.
  MessageReceipt receiptFor(ChatMessageDto m) {
    final read = peerReadUpTo;
    return read != null && !m.sentAt.toUtc().isAfter(read)
        ? MessageReceipt.read
        : MessageReceipt.sent;
  }

  ChatState copyWith({
    bool? loading,
    Object? error = _unset,
    List<ChatMessageDto>? messages,
    bool? sending,
    bool? notSent,
    bool? serverLocked,
    bool? hasOlder,
    bool? loadingOlder,
    bool? uploadingImage,
    Object? imageError = _unset,
    bool? imagePending,
    Object? peerReadUpTo = _unset,
    Object? pendingText = _unset,
  }) =>
      ChatState(
        loading: loading ?? this.loading,
        error: identical(error, _unset) ? this.error : error as String?,
        messages: messages ?? this.messages,
        sending: sending ?? this.sending,
        notSent: notSent ?? this.notSent,
        serverLocked: serverLocked ?? this.serverLocked,
        hasOlder: hasOlder ?? this.hasOlder,
        loadingOlder: loadingOlder ?? this.loadingOlder,
        uploadingImage: uploadingImage ?? this.uploadingImage,
        imageError: identical(imageError, _unset)
            ? this.imageError
            : imageError as String?,
        imagePending: imagePending ?? this.imagePending,
        peerReadUpTo: identical(peerReadUpTo, _unset)
            ? this.peerReadUpTo
            : peerReadUpTo as DateTime?,
        pendingText: identical(pendingText, _unset)
            ? this.pendingText
            : pendingText as String?,
      );
}

/// Sending (in flight, before the server confirms), sent (stored by the
/// server), read (the other party has read up to it).
enum MessageReceipt { sending, sent, read }

/// Owns one consultation-scoped thread. Both Patient and Doctor clients
/// refresh the same authoritative history while their threads are open.
class ChatCubit extends Cubit<ChatState> {
  ChatCubit(this.repo,
      {required this.conversationId,
      this.myUserId,
      this.appointmentId,
      this.onConversation})
      : super(ChatState(
            messages: repo.savedMessages(conversationId) ?? const [])) {
    _fromPhone = state.messages.isNotEmpty;
  }
  final ChatRepository repo;
  final String conversationId;

  /// The signed-in user's id: messages from anyone else are incoming and are
  /// marked read once shown. Without it no read receipt is sent.
  final String? myUserId;

  /// Whose chat this is, to ask the server again whether it is over.
  final String? appointmentId;

  /// The server's latest answer about this chat, when it was asked again.
  final void Function(ChatConversationDto conversation)? onConversation;
  DateTime? _lastActivity;
  String? _lastMarkedRead;

  /// Adaptive polling (2026-11-17): every 3 s while the conversation is
  /// active (a message sent or received in the last 2 minutes), 10 s for the
  /// next 10 minutes, then 30 s. Replaces the fixed 10 s poll that made every
  /// open chat cost the same whether anyone was typing or not.
  Duration pollInterval(DateTime now) {
    final last = _lastActivity;
    if (last == null) return const Duration(seconds: 10);
    final quiet = now.difference(last);
    if (quiet < const Duration(minutes: 2)) return const Duration(seconds: 3);
    if (quiet < const Duration(minutes: 12)) {
      return const Duration(seconds: 10);
    }
    return const Duration(seconds: 30);
  }

  /// After every successful fetch: picks up the other party's read receipt,
  /// notes activity when a new message arrived, and records that the newest
  /// incoming message has been read (once per message, best-effort).
  void _afterRefresh(List<ChatMessageDto> fetched) {
    if (isClosed) return;
    final receipt = repo.peerReadUpTo(conversationId);
    if (receipt != null && receipt != state.peerReadUpTo) {
      emit(state.copyWith(peerReadUpTo: receipt));
    }
    if (fetched.isNotEmpty && state.messages.isNotEmpty) {
      final newest = state.messages.last.sentAt;
      if (_lastActivity == null || newest.isAfter(_lastActivity!)) {
        _lastActivity = newest.toLocal();
      }
    }
    final me = myUserId;
    if (me == null) return;
    for (final m in state.messages.reversed) {
      if (m.senderId == me) continue;
      if (m.id != _lastMarkedRead) {
        _lastMarkedRead = m.id;
        unawaited(repo.markRead(conversationId, m.id).catchError((Object _) {
          _lastMarkedRead = null; // retried on the next refresh
        }));
      }
      break;
    }
  }

  /// The messages on screen are the ones kept from an earlier visit. The first
  /// answer replaces them: more than one page may have come in since, and
  /// catching up from the last one kept could leave a gap for good.
  bool _fromPhone = false;

  List<ChatMessageDto> _shown(List<ChatMessageDto> fetched) {
    final replace = _fromPhone;
    _fromPhone = false;
    return replace ? merge(const [], fetched) : merge(state.messages, fetched);
  }

  void Function(bool succeeded)? onRefreshOutcome;
  bool _loadInFlight = false;

  List<ChatMessageDto> merge(
      List<ChatMessageDto> previous, List<ChatMessageDto> next) {
    final all = {
      for (final m in previous) m.id: m,
      for (final m in next) m.id: m
    }.values.toList();
    all.sort((a, b) {
      final time = a.sentAt.compareTo(b.sentAt);
      return time == 0 ? a.id.compareTo(b.id) : time;
    });
    return all;
  }

  Future<void> loadOlder() async {
    if (state.loadingOlder || !state.hasOlder || state.messages.isEmpty) return;
    if (_fromPhone) return;
    emit(state.copyWith(loadingOlder: true));
    try {
      final older =
          await repo.olderMessages(conversationId, state.messages.first);
      if (!isClosed) {
        emit(state.copyWith(
            messages: merge(state.messages, older),
            hasOlder: older.length == 50,
            loadingOlder: false));
      }
    } catch (e) {
      if (!isClosed) {
        emit(state.copyWith(
            loadingOlder: false,
            error: e is ApiException
                ? e.userMessage
                : say((t) => t.errChatLoadOlder,
                    'Unable to load older messages.')));
      }
    }
  }

  /// The newest message the server's own list has brought. Catching up goes on
  /// from there and never from one sent here: a message that came in just
  /// before that one is older, and would never be asked for.
  ChatMessageDto? _caughtUpTo;

  Future<List<ChatMessageDto>> refreshMessages() async {
    final source = repo;
    final known = _caughtUpTo;
    if (known == null) {
      final page = await source.messages(conversationId);
      if (page.isNotEmpty) _caughtUpTo = page.last;
      return page;
    }
    final result = <ChatMessageDto>[];
    var after = known;
    // Catch up incrementally; older pages stay in memory and are never redownloaded by a tick.
    for (var pageNumber = 0; pageNumber < 4; pageNumber++) {
      final page = await source.newerMessages(conversationId, after);
      result.addAll(page);
      if (page.isNotEmpty) after = page.last;
      if (page.length < 50) break;
    }
    _caughtUpTo = after;
    return result;
  }

  Future<void> load() async {
    if (_loadInFlight) return;
    _loadInFlight = true;
    if (state.messages.isEmpty) {
      emit(state.copyWith(loading: true, error: null));
    }
    try {
      final messages = await refreshMessages();
      onRefreshOutcome?.call(true);
      if (isClosed) return;
      final first = state.messages.isEmpty || _fromPhone;
      emit(state.copyWith(
          loading: false,
          error: null,
          messages: _shown(messages),
          hasOlder: first ? messages.length == 50 : state.hasOlder));
      _afterRefresh(messages);
    } catch (e) {
      onRefreshOutcome?.call(false);
      if (isClosed) return;
      emit(state.copyWith(
        loading: false,
        error: e is ApiException
            ? e.userMessage
            : say((t) => t.errChatLoad, 'Unable to load this conversation.'),
      ));
    } finally {
      _loadInFlight = false;
    }
  }

  /// Best-effort background refresh — a transient failure is silent, same
  /// rationale as `WaitingRoomCubit.poll`.
  Future<void> poll() async {
    if (_loadInFlight || isClosed) return;
    _loadInFlight = true;
    try {
      final messages = await refreshMessages();
      onRefreshOutcome?.call(true);
      if (isClosed) return;
      final first = state.messages.isEmpty || _fromPhone;
      emit(state.copyWith(
          messages: _shown(messages),
          hasOlder: first ? messages.length == 50 : state.hasOlder));
      _afterRefresh(messages);
    } catch (_) {
      onRefreshOutcome?.call(false);
      // Intentionally silent — see doc comment above.
    } finally {
      _loadInFlight = false;
    }
  }

  /// The session can run out in the middle of a send. The app renews it and
  /// asks for the send again: nothing was stored, and the message keeps its
  /// key, so that is done here instead of telling the patient to retry.
  Future<ChatMessageDto> _sendAgainOnce(
      Future<ChatMessageDto> Function() send) async {
    try {
      return await send();
    } on ApiException catch (e) {
      if (e.code != 'SESSION_RENEWED' || isClosed) rethrow;
      return send();
    }
  }

  /// Whether a refused send means the chat is over. Only the server knows:
  /// a refusal for any other reason, or no answer now, leaves the text box.
  /// An open chat was once shown as closed for good after one such refusal.
  Future<bool> _isOver(Object error) async {
    if (error is! ApiException || error.status != 403) return false;
    final appointment = appointmentId;
    if (appointment == null) return true;
    try {
      final now = await repo.conversationForAppointment(appointment);
      if (!isClosed) onConversation?.call(now);
      return now.isExpired;
    } catch (_) {
      return false;
    }
  }

  Future<void> send(String content) async {
    final trimmed = content.trim();
    if (trimmed.isEmpty || state.sending || state.serverLocked) return;
    emit(state.copyWith(sending: true, pendingText: trimmed));
    _lastActivity = DateTime.now();
    try {
      final sent =
          await _sendAgainOnce(() => repo.sendMessage(conversationId, trimmed));
      if (isClosed) return;
      // The stored message replaces the "Sending…" bubble in the same frame.
      emit(state.copyWith(
          sending: false,
          notSent: false,
          pendingText: null,
          messages: merge(state.messages, [sent])));
      await load();
    } catch (e) {
      final over = await _isOver(e);
      if (isClosed) return;
      emit(state.copyWith(
          sending: false,
          pendingText: null,
          notSent: true,
          serverLocked: over));
    }
  }

  ({Uint8List bytes, String mime, String key})? _pendingImage;

  /// Sends a JPEG or PNG. On failure the image and its request key are kept,
  /// so [retryImage] cannot post it twice.
  Future<void> sendImage(Uint8List bytes, String mimeType) async {
    if (state.uploadingImage || state.serverLocked) return;
    final key = List.generate(
            16,
            (_) =>
                Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
    _pendingImage = (bytes: bytes, mime: mimeType, key: key);
    await retryImage();
  }

  Future<void> retryImage() async {
    final pending = _pendingImage;
    if (pending == null || state.uploadingImage || isClosed) return;
    emit(state.copyWith(uploadingImage: true, imageError: null));
    try {
      final message = await _sendAgainOnce(() => repo.uploadClinicalImage(
          conversationId, pending.bytes, pending.mime, pending.key));
      _pendingImage = null;
      if (isClosed) return;
      emit(state.copyWith(
          uploadingImage: false,
          imagePending: false,
          messages: merge(state.messages, [message])));
    } catch (e) {
      final over = await _isOver(e);
      if (isClosed) return;
      if (over) _pendingImage = null;
      emit(state.copyWith(
          uploadingImage: false,
          imagePending: !over,
          serverLocked: over || state.serverLocked,
          imageError:
              e is ApiException && e.status != 403 ? e.userMessage : ''));
    }
  }
}
