import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import '../models/chat.dart';
import '../models/contact.dart';
import 'auth_service.dart';
import 'notification_service.dart';
import 'presence_service.dart';
import 'report_service.dart';

/// Internal queue entry representing a message held locally while offline.
class _QueuedOutgoingMessage {
  final String conversationId;
  final ChatMessage message;

  _QueuedOutgoingMessage({
    required this.conversationId,
    required this.message,
  });
}

/// Mock store for private 1-on-1 student conversations + admin broadcasts
/// (mirrors a Firestore `Conversations` collection scoped by participant ids).
///
/// Extends [ChangeNotifier] so the nav-bar message badge and the inbox update
/// live whenever a message arrives or a thread is opened/read.
class ChatService extends ChangeNotifier {
  ChatService._() {
    PresenceService.instance.addListener(_onPresenceChanged);
    _onPresenceChanged();
  }

  static final ChatService instance = ChatService._();

  final List<Conversation> _conversations = [];
  final Map<String, StreamController<List<ChatMessage>>> _controllers = {};

  /// PBI-8: Simulated/tracked device connectivity state + local offline queue.
  bool _isDeviceOnline = true;
  final List<_QueuedOutgoingMessage> _offlineQueue = [];

  bool get isDeviceOnline => _isDeviceOnline;
  int get queuedMessageCount => _offlineQueue.length;

  /// Toggles device connection state. When connection returns, all locally
  /// queued messages are automatically flushed and delivered in order.
  void setDeviceOnline(bool online) {
    if (_isDeviceOnline == online) return;
    _isDeviceOnline = online;
    if (_isDeviceOnline) {
      flushOfflineQueue();
    }
    notifyListeners();
  }

  /// Sends all locally stored offline messages once connection is restored.
  void flushOfflineQueue() {
    if (!_isDeviceOnline || _offlineQueue.isEmpty) return;

    final pending = List<_QueuedOutgoingMessage>.from(_offlineQueue);
    _offlineQueue.clear();
    final affectedConversations = <Conversation>{};

    for (final item in pending) {
      final convo = _byId(item.conversationId);
      if (convo == null) continue;

      final recipient = convo.otherParty(item.message.senderId);
      if (isBlockedBetween(item.message.senderId, recipient)) continue;

      final now = DateTime.now();
      item.message.isQueued = false;
      if (PresenceService.instance.isOnline(recipient)) {
        item.message.deliveredAt = now;
      }

      _hiddenFor(recipient).remove(convo.id);
      _hiddenFor(item.message.senderId).remove(convo.id);

      final senderName = AuthService.instance.nameForUid(item.message.senderId);
      NotificationService.instance.push(
        userId: recipient,
        type: AppNotificationType.message,
        title: 'New message from $senderName',
        body: 'About "${convo.itemTitle}": '
            '${item.message.text.trim().isNotEmpty ? item.message.text : 'Sent you a photo.'}',
        targetId: convo.id,
      );

      affectedConversations.add(convo);
    }

    for (final convo in affectedConversations) {
      _controllers[convo.id]?.add(List.unmodifiable(convo.messages));
    }
    notifyListeners();
  }

  /// Per-user "Read Receipts" privacy preference (default enabled).
  final Map<String, bool> _readReceiptsEnabled = {};

  /// Admin → everyone broadcast messages, visible to every signed-in user.
  final List<BroadcastMessage> _broadcasts = [];

  /// Last time the current device opened a given conversation / the broadcast
  /// thread, used to compute the unread badge.
  final Map<String, DateTime> _lastRead = {};
  DateTime? _broadcastLastRead;

  /// Conversation ids a user has removed from their contact list. The thread is
  /// hidden from that user only; a new incoming message brings it back.
  final Map<String, Set<String>> _hiddenThreads = {};

  /// blocker uid → uids they have blocked. Blocking is one-directional to store
  /// but enforced both ways so neither party can message the other.
  final Map<String, Set<String>> _blocked = {};

  /// Returns the single unified 1-on-1 conversation between [buyerId] and
  /// [sellerId], creating it if none exists yet. Inserts an inline topic card
  /// whenever the conversation switches to a different item so both students
  /// can clearly see which listing is being discussed.
  Conversation openConversation({
    required String itemId,
    required String itemTitle,
    required String buyerId,
    required String sellerId,
  }) {
    final participants = [buyerId, sellerId]..sort();
    final id = 'chat_${participants[0]}_${participants[1]}';
    var createdNew = false;

    final convo = _conversations.firstWhere(
          (c) => c.id == id,
      orElse: () {
        createdNew = true;
        final created = Conversation(
          id: id,
          itemId: itemId,
          itemTitle: itemTitle,
          buyerId: buyerId,
          sellerId: sellerId,
        );
        _conversations.add(created);
        return created;
      },
    );

    final topicChanged = itemId.isNotEmpty && convo.itemId != itemId;
    if (topicChanged && itemTitle.isNotEmpty) {
      convo.itemId = itemId;
      convo.itemTitle = itemTitle;
    }

    // Add an inline item-topic card at the start of the thread or whenever
    // the discussion switches to a different listing.
    final lastEntry = convo.messages.isEmpty ? null : convo.messages.last;
    final alreadyShowingThisHeader =
        lastEntry != null && lastEntry.contextItemId == itemId;

    if (itemId.isNotEmpty &&
        itemTitle.isNotEmpty &&
        (createdNew || topicChanged) &&
        !alreadyShowingThisHeader) {
      final now = DateTime.now();
      convo.messages.add(
        ChatMessage(
          id: 'ctx_${now.microsecondsSinceEpoch}',
          senderId: buyerId,
          text: itemTitle,
          sentAt: now,
          deliveredAt: now,
          readAt: now,
          contextItemId: itemId,
          contextItemTitle: itemTitle,
        ),
      );
      _publishMessages(convo);
    }

    // Explicitly opening a thread brings it back into the contact list.
    final unhidden = _hiddenFor(buyerId).remove(id);
    final alsoUnhidden = _hiddenFor(sellerId).remove(id);
    if (createdNew || topicChanged || unhidden || alsoUnhidden) {
      notifyListeners();
    }
    return convo;
  }

  /// All conversations [uid] takes part in, most-recently-active first.
  ///
  /// Threads the user removed and conversations with blocked users are hidden.
  List<Conversation> conversationsFor(String uid) {
    final hidden = _hiddenThreads[uid] ?? const <String>{};
    final list = _conversations
        .where((c) =>
    c.includes(uid) &&
        !hidden.contains(c.id) &&
        !isBlockedBetween(uid, c.otherParty(uid)))
        .toList()
      ..sort((a, b) {
        final at = a.messages.isEmpty ? DateTime(0) : a.messages.last.sentAt;
        final bt = b.messages.isEmpty ? DateTime(0) : b.messages.last.sentAt;
        return bt.compareTo(at);
      });
    return list;
  }

  /// One [Contact] per person [uid] has a visible conversation with, newest
  /// activity first.
  List<Contact> contactsFor(String uid) {
    final grouped = <String, List<Conversation>>{};
    for (final c in conversationsFor(uid)) {
      grouped.putIfAbsent(c.otherParty(uid), () => []).add(c);
    }
    final contacts = grouped.entries
        .map((e) => Contact(uid: e.key, conversations: e.value))
        .toList()
      ..sort((a, b) {
        final at = a.lastActivity ?? DateTime(0);
        final bt = b.lastActivity ?? DateTime(0);
        return bt.compareTo(at);
      });
    return contacts;
  }

  /// Removes [otherUid] from [uid]'s contact list by hiding their threads.
  /// This does not block them — a new message will surface the thread again.
  void removeContact(String uid, String otherUid) {
    final hidden = _hiddenFor(uid);
    for (final c in _conversations) {
      if (c.includes(uid) && c.includes(otherUid)) hidden.add(c.id);
    }
    notifyListeners();
  }

  /// Blocks [otherUid] so neither party can send messages to the other.
  void blockContact(String uid, String otherUid) {
    if (uid.isEmpty || otherUid.isEmpty || uid == otherUid) return;
    _blocked.putIfAbsent(uid, () => <String>{}).add(otherUid);
    notifyListeners();
  }

  /// Lifts a block [uid] previously placed on [otherUid].
  void unblockContact(String uid, String otherUid) {
    _blocked[uid]?.remove(otherUid);
    notifyListeners();
  }

  /// True if [blockerId] has explicitly blocked [blockedId].
  bool hasBlocked(String blockerId, String blockedId) =>
      _blocked[blockerId]?.contains(blockedId) ?? false;

  /// True if either [a] or [b] has blocked the other.
  bool isBlockedBetween(String a, String b) =>
      hasBlocked(a, b) || hasBlocked(b, a);

  /// Whether [viewerId] may see content authored by [authorId].
  ///
  /// Blocking is symmetric for visibility: if either side blocked the other,
  /// neither sees the other's posts. Admins bypass this for moderation.
  bool canSeeContentFrom(String viewerId, String authorId) {
    if (viewerId.isEmpty || authorId.isEmpty || viewerId == authorId) {
      return true;
    }
    if (AuthService.instance.profileForUid(viewerId)?.isAdmin ?? false) {
      return true;
    }
    return !isBlockedBetween(viewerId, authorId);
  }

  /// Convenience wrapper around [canSeeContentFrom] for the signed-in user.
  bool canSeeContentFromCurrentUser(String authorId) {
    final viewerId = AuthService.instance.currentUser?.uid ?? '';
    return canSeeContentFrom(viewerId, authorId);
  }

  /// Uids that [uid] has blocked.
  List<String> blockedContactsFor(String uid) =>
      (_blocked[uid] ?? const <String>{}).toList();

  /// Records a moderation report against [reportedUid] for admin review.
  void reportContact(
      String reporterId,
      String reportedUid,
      String reason, {
        String? conversationId,
      }) {
    if (reporterId.isEmpty ||
        reportedUid.isEmpty ||
        reporterId == reportedUid) {
      return;
    }
    final convo = conversationId == null ? null : _byId(conversationId);
    ReportService.instance.submitContact(
      reporterId: reporterId,
      reportedUid: reportedUid,
      reason: reason,
      reporterName: AuthService.instance.nameForUid(reporterId),
      reportedName: AuthService.instance.nameForUid(reportedUid),
      conversationId: conversationId,
      contextLabel: convo?.itemTitle,
    );
  }

  Stream<List<ChatMessage>> messages(String conversationId) {
    final ctrl = _controllers.putIfAbsent(
      conversationId,
          () => StreamController<List<ChatMessage>>.broadcast(),
    );
    // Prime late subscribers with the current history.
    final convo = _byId(conversationId);
    scheduleMicrotask(() {
      if (!ctrl.isClosed) {
        ctrl.add(List.unmodifiable(convo?.messages ?? const []));
      }
    });
    return ctrl.stream;
  }

  /// Sends [text] from [senderId]. If the device is offline, saves locally
  /// into the offline queue to be sent automatically upon reconnection.
  bool send(
      String conversationId,
      String senderId,
      String text, {
        Uint8List? imageBytes,
        ChatMessage? replyToMessage,
      }) {
    final convo = _byId(conversationId);
    final trimmedText = text.trim();

    if (convo == null ||
        !convo.includes(senderId) ||
        (trimmedText.isEmpty && imageBytes == null)) {
      return false;
    }

    final recipient = convo.otherParty(senderId);

    // Blocking stops contact in both directions.
    if (isBlockedBetween(senderId, recipient)) return false;

    final now = DateTime.now();
    final offline = !_isDeviceOnline;

    final msg = ChatMessage(
      id: 'm_${now.microsecondsSinceEpoch}',
      senderId: senderId,
      text: trimmedText,
      imageBytes: imageBytes,
      replyToMessageId: replyToMessage?.id,
      replyToMessage: replyToMessage,
      isQueued: offline,
      deliveredAt:
      (!offline && PresenceService.instance.isOnline(recipient)) ? now : null,
    );

    convo.messages.add(msg);
    _controllers[conversationId]?.add(List.unmodifiable(convo.messages));

    if (offline) {
      // Save locally on the device until connection returns.
      _offlineQueue.add(_QueuedOutgoingMessage(
        conversationId: conversationId,
        message: msg,
      ));
      notifyListeners();
      return true;
    }

    // A new message brings a previously removed thread back for both parties.
    _hiddenFor(recipient).remove(conversationId);
    _hiddenFor(senderId).remove(conversationId);

    // Notify the recipient so they see it in their bell + message badge.
    final senderName = AuthService.instance.nameForUid(senderId);
    final notificationText =
    trimmedText.isNotEmpty ? trimmedText : 'Sent you a photo.';

    NotificationService.instance.push(
      userId: recipient,
      type: AppNotificationType.message,
      title: 'New message from $senderName',
      body: 'About "${convo.itemTitle}": $notificationText',
      targetId: convo.id,
    );

    notifyListeners();
    return true;
  }

  /// Edits an existing message. Only its original sender may edit it.
  /// The original sentAt and delivery/read timestamps are preserved.
  bool editMessage(
      String conversationId,
      String messageId,
      String requesterUid,
      String newText,
      ) {
    final convo = _byId(conversationId);
    final trimmedText = newText.trim();

    if (convo == null ||
        !convo.includes(requesterUid) ||
        trimmedText.isEmpty) {
      return false;
    }

    final message = _messageById(convo, messageId);
    if (message == null ||
        message.isContextHeader ||
        message.senderId != requesterUid ||
        message.deletedForEveryone ||
        message.deletedFor.contains(requesterUid) ||
        message.text == trimmedText) {
      return false;
    }

    message.text = trimmedText;
    message.isEdited = true;
    message.editedAt = DateTime.now();

    _publishMessages(convo);
    return true;
  }

  // ---- Message reactions and deletion ----

  /// Adds, changes, or removes the current user's reaction.
  /// Tapping the same emoji twice removes that user's reaction.
  bool toggleReaction(
      String conversationId,
      String messageId,
      String uid,
      String emoji,
      ) {
    final convo = _byId(conversationId);
    if (convo == null || !convo.includes(uid) || emoji.trim().isEmpty) {
      return false;
    }

    final message = _messageById(convo, messageId);
    if (message == null ||
        message.isContextHeader ||
        message.deletedForEveryone ||
        message.deletedFor.contains(uid)) {
      return false;
    }

    if (message.reactions[uid] == emoji) {
      message.reactions.remove(uid);
    } else {
      message.reactions[uid] = emoji;
    }

    _publishMessages(convo);
    return true;
  }

  /// Hides a message only for [uid].
  bool deleteMessageForMe(
      String conversationId,
      String messageId,
      String uid,
      ) {
    final convo = _byId(conversationId);
    if (convo == null || !convo.includes(uid)) return false;

    final message = _messageById(convo, messageId);
    if (message == null ||
        message.isContextHeader ||
        message.deletedForEveryone) {
      return false;
    }

    message.deletedFor.add(uid);
    message.reactions.remove(uid);
    _offlineQueue.removeWhere((q) => q.message.id == messageId);
    _publishMessages(convo);
    return true;
  }

  /// Hides a message for both participants. Only its original sender may do this.
  bool deleteMessageForEveryone(
      String conversationId,
      String messageId,
      String requesterUid,
      ) {
    final convo = _byId(conversationId);
    if (convo == null || !convo.includes(requesterUid)) return false;

    final message = _messageById(convo, messageId);
    if (message == null ||
        message.isContextHeader ||
        message.senderId != requesterUid) {
      return false;
    }

    message.deletedForEveryone = true;
    message.reactions.clear();
    _offlineQueue.removeWhere((q) => q.message.id == messageId);
    _publishMessages(convo);
    return true;
  }

  ChatMessage? _messageById(Conversation convo, String messageId) {
    for (final message in convo.messages) {
      if (message.id == messageId) return message;
    }
    return null;
  }

  void _publishMessages(Conversation convo) {
    _controllers[convo.id]?.add(List.unmodifiable(convo.messages));
    notifyListeners();
  }

  // ---- Admin broadcasts ----
  List<BroadcastMessage> get broadcasts => List.unmodifiable(
    _broadcasts.reversed,
  );

  bool get hasBroadcasts => _broadcasts.isNotEmpty;

  BroadcastMessage? get latestBroadcast =>
      _broadcasts.isEmpty ? null : _broadcasts.last;

  /// Admin sends a message to every user. Also drops a notification in each
  /// (non-admin) user's bell.
  void sendBroadcast(String senderName, String text) {
    final t = text.trim();
    if (t.isEmpty) return;
    _broadcasts.add(BroadcastMessage(
      id: 'b_${DateTime.now().microsecondsSinceEpoch}',
      senderName: senderName,
      text: t,
    ));
    for (final p in AuthService.instance.allProfiles()) {
      if (p.isAdmin) continue;
      NotificationService.instance.push(
        userId: p.uid,
        type: AppNotificationType.message,
        title: 'Message from $senderName',
        body: t,
        targetId: 'broadcast',
      );
    }
    notifyListeners();
  }

  // ---- Unread tracking ----
  /// Unread badge count for [uid]: conversations with an unseen incoming
  /// message, plus 1 if there are unseen admin broadcasts.
  int unreadFor(String uid) {
    var count = 0;
    for (final c in conversationsFor(uid)) {
      final realMessages =
      c.messages.where((m) => !m.isContextHeader).toList();
      if (realMessages.isEmpty) continue;
      final last = realMessages.last;
      if (last.isQueued) continue;
      final seenAt = _lastRead['$uid:${c.id}'];
      if (last.senderId != uid &&
          (seenAt == null || last.sentAt.isAfter(seenAt))) {
        count++;
      }
    }
    if (_broadcasts.isNotEmpty) {
      final last = _broadcasts.last.sentAt;
      if (_broadcastLastRead == null || last.isAfter(_broadcastLastRead!)) {
        count++;
      }
    }
    return count;
  }

  /// Marks the thread seen for [uid] and advances the read receipts on every
  /// incoming message (including delivery if it had not arrived yet).
  ///
  /// Timestamps are always recorded so unread badges stay correct; whether the
  /// sender is shown "Read" is capped by [visibleStateFor] using the reader's
  /// Read Receipts preference.
  void markConversationRead(String conversationId, String uid) {
    if (uid.isEmpty) return;
    final now = DateTime.now();
    final key = '$uid:$conversationId';
    var changed = _lastRead[key] == null;
    _lastRead[key] = now;

    final convo = _byId(conversationId);
    if (convo != null) {
      for (final message in convo.messages) {
        if (message.isContextHeader ||
            message.senderId == uid ||
            message.deletedForEveryone ||
            message.isQueued) {
          continue;
        }
        if (message.deliveredAt == null) {
          message.deliveredAt = now;
          changed = true;
        }
        if (message.readAt == null) {
          message.readAt = now;
          changed = true;
        }
      }
    }

    if (!changed) return;
    if (convo != null) {
      _publishMessages(convo);
    } else {
      notifyListeners();
    }
  }

  // ---- Delivery + read receipts ----

  /// Whether [uid] shows read receipts to the people they chat with.
  bool readReceiptsEnabledFor(String uid) =>
      _readReceiptsEnabled[uid] ?? true;

  /// Updates [uid]'s Read Receipts privacy preference.
  void setReadReceiptsEnabled(String uid, bool enabled) {
    if (uid.isEmpty) return;
    if (readReceiptsEnabledFor(uid) == enabled) return;
    _readReceiptsEnabled[uid] = enabled;
    notifyListeners();
  }

  /// The state [recipientUid]'s device lets the sender see for [message].
  ///
  /// When the recipient disabled read receipts the state is capped at
  /// "Delivered", even though the message may already be read internally.
  MessageDeliveryState visibleStateFor(
      ChatMessage message,
      String recipientUid,
      ) {
    if (message.isQueued) {
      return MessageDeliveryState.queued;
    }
    if (message.readAt != null && readReceiptsEnabledFor(recipientUid)) {
      return MessageDeliveryState.read;
    }
    if (message.deliveredAt != null) {
      return MessageDeliveryState.delivered;
    }
    return MessageDeliveryState.sent;
  }

  /// Marks every incoming message for [uid] as delivered (called when the
  /// recipient's device becomes active).
  void _markDeliveredFor(String uid) {
    if (uid.isEmpty) return;
    final now = DateTime.now();
    for (final convo in _conversations) {
      if (!convo.includes(uid)) continue;
      var changed = false;
      for (final message in convo.messages) {
        if (message.isContextHeader ||
            message.senderId == uid ||
            message.deliveredAt != null ||
            message.isQueued) {
          continue;
        }
        message.deliveredAt = now;
        changed = true;
      }
      if (changed) _publishMessages(convo);
    }
  }

  void _onPresenceChanged() {
    for (final uid in PresenceService.instance.onlineUids) {
      _markDeliveredFor(uid);
    }
  }

  void markBroadcastsRead() {
    _broadcastLastRead = DateTime.now();
    notifyListeners();
  }

  Set<String> _hiddenFor(String uid) =>
      _hiddenThreads.putIfAbsent(uid, () => <String>{});

  Conversation? _byId(String id) {
    for (final c in _conversations) {
      if (c.id == id) return c;
    }
    return null;
  }
}

/// A campus-wide message published by an admin to all users.
class BroadcastMessage {
  final String id;
  final String senderName;
  final String text;
  final DateTime sentAt;

  BroadcastMessage({
    required this.id,
    required this.senderName,
    required this.text,
    DateTime? sentAt,
  }) : sentAt = sentAt ?? DateTime.now();
}