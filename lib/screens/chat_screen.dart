import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../models/chat.dart';
import '../models/item.dart';
import '../services/auth_service.dart';
import '../services/chat_service.dart';
import '../services/item_service.dart';
import '../services/presence_service.dart';
import '../theme/theme.dart';
import '../widgets/contact_actions.dart';
import '../widgets/forum_widgets.dart';
import '../widgets/user_avatar.dart';

class ChatScreen extends StatefulWidget {
  final Conversation conversation;

  const ChatScreen({
    super.key,
    required this.conversation,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  static const Duration _sendCooldown = Duration(seconds: 3);

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final ImagePicker _imagePicker = ImagePicker();
  ChatMessage? _replyingTo;

  Timer? _cooldownTimer;
  int _cooldownRemaining = 0;

  static const List<String> _marketplaceQuickReplies = [
    'Is this still available?',
    'I am at the meetup spot',
    'Can we negotiate the price?',
    'What time are you available?',
    'Thank you!',
  ];

  static const List<String> _lostAndFoundQuickReplies = [
    "Hi! I think that's mine.",
    'Where can we meet on campus to claim it?',
    'I can describe specific details to verify.',
    'What time are you available on campus?',
    'Thank you for finding and posting this!',
  ];

  /// Returns context-specific quick replies depending on whether the active
  /// listing is a Marketplace item or a Lost & Found item.
  List<String> get _activeQuickReplies {
    final item = ItemService.instance.byId(widget.conversation.itemId);
    if (item != null && item.postType != PostType.marketplace) {
      return _lostAndFoundQuickReplies;
    }
    return _marketplaceQuickReplies;
  }

  @override
  void initState() {
    super.initState();

    final uid = AuthService.instance.currentUser?.uid ?? '';

    ChatService.instance.markConversationRead(
      widget.conversation.id,
      uid,
    );

    ChatService.instance.addListener(_onChatChanged);
  }

  @override
  void dispose() {
    ChatService.instance.removeListener(_onChatChanged);
    _cooldownTimer?.cancel();
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  /// Keep the thread read while it is open.
  void _onChatChanged() {
    if (!mounted) return;

    final uid = AuthService.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return;

    final convo = widget.conversation;

    final hasUnreadIncoming = convo.messages.any(
          (m) =>
      !m.isContextHeader &&
          m.senderId != uid &&
          m.readAt == null &&
          !m.deletedForEveryone &&
          !m.deletedFor.contains(uid),
    );

    if (hasUnreadIncoming) {
      ChatService.instance.markConversationRead(convo.id, uid);
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _sendMessage([String? textToSend]) {
    final text = (textToSend ?? _controller.text).trim();

    if (text.isEmpty) return;

    if (_cooldownRemaining > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Please wait ${_cooldownRemaining}s before sending again.',
          ),
          duration: const Duration(seconds: 1),
        ),
      );
      return;
    }

    final currentUid = AuthService.instance.currentUser?.uid ?? '';
    if (currentUid.isEmpty) return;

    final sent = ChatService.instance.send(
      widget.conversation.id,
      currentUid,
      text,
      replyToMessage: _replyingTo,
    );

    if (!sent) return;

    if (textToSend == null) {
      _controller.clear();
    }

    setState(() {
      _replyingTo = null;
    });

    _scrollToBottom();
    _startCooldown();
  }

  // Pick and send an image attachment (maximum 2 MB).
  Future<void> _pickAndSendImage() async {
    if (_cooldownRemaining > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Please wait ${_cooldownRemaining}s before sending again.',
          ),
          duration: const Duration(seconds: 1),
        ),
      );
      return;
    }

    try {
      final XFile? picked = await _imagePicker.pickImage(
        source: ImageSource.gallery,
      );

      if (picked == null || !mounted) return;

      const maxImageSize = 2 * 1024 * 1024;

      final fileSize = await picked.length();

      if (!mounted) return;

      if (fileSize > maxImageSize) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Image must not exceed 2 MB.'),
          ),
        );
        return;
      }

      final Uint8List imageBytes = await picked.readAsBytes();

      if (!mounted) return;

      // Double-check the actual image data size.
      if (imageBytes.length > maxImageSize) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Image must not exceed 2 MB.'),
          ),
        );
        return;
      }

      final currentUid = AuthService.instance.currentUser?.uid ?? '';
      if (currentUid.isEmpty) return;

      final sent = ChatService.instance.send(
        widget.conversation.id,
        currentUid,
        '',
        imageBytes: imageBytes,
        replyToMessage: _replyingTo,
      );

      if (!sent) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unable to send this image.'),
          ),
        );
        return;
      }
      setState(() {
        _replyingTo = null;
      });

      _scrollToBottom();
      _startCooldown();
    } catch (e) {
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Something went wrong while selecting the image.',
          ),
        ),
      );
    }
  }

  void _startCooldown() {
    _cooldownTimer?.cancel();

    setState(() {
      _cooldownRemaining = _sendCooldown.inSeconds;
    });

    _cooldownTimer = Timer.periodic(
      const Duration(seconds: 1),
          (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }

        if (_cooldownRemaining <= 1) {
          timer.cancel();

          setState(() {
            _cooldownRemaining = 0;
          });
        } else {
          setState(() {
            _cooldownRemaining -= 1;
          });
        }
      },
    );
  }

  Future<void> _handleContactAction(String action) async {
    final currentUid = AuthService.instance.currentUser?.uid ?? '';
    final otherUid = widget.conversation.otherParty(currentUid);
    final otherName = AuthService.instance.nameForUid(otherUid);

    ContactActionResult result;

    switch (action) {
      case 'report':
        result = await reportContactFlow(
          context,
          uid: otherUid,
          name: otherName,
          conversationId: widget.conversation.id,
        );
        break;

      case 'remove':
        result = await confirmRemoveContact(
          context,
          uid: otherUid,
          name: otherName,
        );
        break;

      case 'block':
        result = await confirmBlockContact(
          context,
          uid: otherUid,
          name: otherName,
        );
        break;

      default:
        return;
    }

    if (!mounted) return;

    if (result == ContactActionResult.removed ||
        result == ContactActionResult.blocked) {
      Navigator.pop(context);
    } else {
      setState(() {});
    }
  }

  void _unblock(String otherUid) {
    final currentUid = AuthService.instance.currentUser?.uid ?? '';

    ChatService.instance.unblockContact(currentUid, otherUid);

    setState(() {});
  }

  // Context-aware Quick Reply Bar (Marketplace vs Lost & Found)
  Widget _buildQuickReplyBar() {
    final item = ItemService.instance.byId(widget.conversation.itemId);
    final isLostAndFound =
        item != null && item.postType != PostType.marketplace;
    final replies = _activeQuickReplies;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(
          top: BorderSide(
            color: AppColors.surfaceTint.withValues(alpha: 0.2),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.bolt_rounded,
                size: 16,
                color: AppColors.primary,
              ),
              const SizedBox(width: 4),
              Text(
                isLostAndFound
                    ? 'LOST & FOUND QUICK REPLIES'
                    : 'MARKETPLACE QUICK REPLIES',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.5,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final replyText in replies)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: InkWell(
                onTap: () => _sendMessage(replyText),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.neutralLight,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppColors.surfaceTint.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.reply_rounded,
                        size: 16,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          replyText,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static const List<String> _availableReactions = [
    '❤️',
    '😂',
    '😮',
    '😢',
    '👍',
    '👎',
  ];

  Future<void> _addReaction(ChatMessage message) async {
    final emoji = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(20),
        ),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 18,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'React to message',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                children: _availableReactions.map((emoji) {
                  return InkWell(
                    borderRadius: BorderRadius.circular(24),
                    onTap: () => Navigator.pop(sheetContext, emoji),
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        emoji,
                        style: const TextStyle(fontSize: 28),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ),
    );

    if (!mounted || emoji == null) return;

    final uid = AuthService.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return;

    ChatService.instance.toggleReaction(
      widget.conversation.id,
      message.id,
      uid,
      emoji,
    );
  }

  Future<void> _editMessage(ChatMessage message) async {
    final textController = TextEditingController(
      text: message.text,
    );

    try {
      final editedText = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Edit message'),
          content: TextField(
            controller: textController,
            autofocus: true,
            minLines: 1,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              hintText: 'Edit your message...',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                Navigator.pop(
                  dialogContext,
                  textController.text.trim(),
                );
              },
              child: const Text('Save'),
            ),
          ],
        ),
      );

      if (!mounted || editedText == null) return;

      final uid = AuthService.instance.currentUser?.uid ?? '';
      if (uid.isEmpty) return;

      final updated = ChatService.instance.editMessage(
        widget.conversation.id,
        message.id,
        uid,
        editedText,
      );

      if (!updated &&
          editedText.trim().isNotEmpty &&
          editedText.trim() != message.text) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unable to edit this message.'),
          ),
        );
      }
    } finally {
      textController.dispose();
    }
  }

  Future<void> _showMessageActions(
      ChatMessage message,
      bool isMe,
      ) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(20),
        ),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.reply_rounded),
              title: const Text('Reply'),
              onTap: () => Navigator.pop(sheetContext, 'reply'),
            ),
            if (isMe)
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Edit message'),
                onTap: () => Navigator.pop(sheetContext, 'edit'),
              ),
            ListTile(
              leading: const Icon(Icons.add_reaction_outlined),
              title: const Text('Add reaction'),
              onTap: () => Navigator.pop(sheetContext, 'react'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Delete for me'),
              onTap: () => Navigator.pop(sheetContext, 'delete_me'),
            ),
            if (isMe)
              ListTile(
                leading: Icon(
                  Icons.delete_forever_outlined,
                  color: AppColors.danger,
                ),
                title: Text(
                  'Delete for everyone',
                  style: TextStyle(color: AppColors.danger),
                ),
                onTap: () => Navigator.pop(
                  sheetContext,
                  'delete_everyone',
                ),
              ),
          ],
        ),
      ),
    );

    if (!mounted || action == null) return;

    if (action == 'reply') {
      setState(() {
        _replyingTo = message;
      });
      return;
    }

    final uid = AuthService.instance.currentUser?.uid ?? '';
    if (uid.isEmpty) return;

    if (action == 'edit') {
      await _editMessage(message);
    } else if (action == 'react') {
      await _addReaction(message);
    } else if (action == 'delete_me') {
      ChatService.instance.deleteMessageForMe(
        widget.conversation.id,
        message.id,
        uid,
      );
    } else if (action == 'delete_everyone') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Delete for everyone?'),
          content: const Text(
            'This message will be removed from the conversation for both people.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(
                'Delete',
                style: TextStyle(color: AppColors.danger),
              ),
            ),
          ],
        ),
      );

      if (confirmed == true && mounted) {
        ChatService.instance.deleteMessageForEveryone(
          widget.conversation.id,
          message.id,
          uid,
        );
      }
    }
  }

  Widget _buildReactionBar(
      ChatMessage message,
      String currentUid,
      ) {
    final counts = <String, int>{};

    for (final emoji in message.reactions.values) {
      counts[emoji] = (counts[emoji] ?? 0) + 1;
    }

    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 5,
            runSpacing: 4,
            children: counts.entries.map((entry) {
              final selected = message.reactions[currentUid] == entry.key;

              return InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () {
                  ChatService.instance.toggleReaction(
                    widget.conversation.id,
                    message.id,
                    currentUid,
                    entry.key,
                  );
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? AppColors.primary.withValues(alpha: 0.14)
                        : Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: selected
                          ? AppColors.primary
                          : AppColors.surfaceTint.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Text(
                    '${entry.key} ${entry.value}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              );
            }).toList(),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(
              minWidth: 32,
              minHeight: 32,
            ),
            padding: EdgeInsets.zero,
            tooltip: 'Add reaction',
            icon: Icon(
              Icons.add_reaction_outlined,
              size: 18,
              color: AppColors.textMuted,
            ),
            onPressed: () => _addReaction(message),
          ),
        ],
      ),
    );
  }

  /// PBI-7: Presence line under the contact name.
  Widget _buildPresenceLine(String otherUid) {
    return AnimatedBuilder(
      animation: PresenceService.instance,
      builder: (context, _) {
        if (!PresenceService.instance.canShowStatus(otherUid)) {
          return const SizedBox.shrink();
        }

        final online = PresenceService.instance.isOnline(otherUid);
        final lastSeen = PresenceService.instance.lastSeenFor(otherUid);
        final relative = lastSeen == null ? null : timeAgo(lastSeen);

        final label = online
            ? 'Online'
            : relative == null
            ? 'Offline'
            : relative == 'just now'
            ? 'Last seen just now'
            : 'Last seen $relative ago';

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: online ? AppColors.success : Colors.white70,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.0,
                  color: online ? Colors.white : Colors.white70,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// PBI-6 & PBI-8: Queued / Sent / Delivered / Read indicator.
  Widget _buildStatusLine(
      ChatMessage message,
      String recipientUid,
      ) {
    final state = ChatService.instance.visibleStateFor(
      message,
      recipientUid,
    );

    final IconData icon;
    final String label;
    final Color color;

    switch (state) {
      case MessageDeliveryState.queued:
        icon = Icons.access_time_rounded;
        label = 'Queued (Offline)';
        color = Colors.deepOrange;
        break;

      case MessageDeliveryState.sent:
        icon = Icons.check;
        label = 'Sent';
        color = AppColors.textMuted;
        break;

      case MessageDeliveryState.delivered:
        icon = Icons.done_all;
        label = 'Delivered';
        color = AppColors.textMuted;
        break;

      case MessageDeliveryState.read:
        icon = Icons.done_all;
        label = 'Read';
        color = AppColors.primary;
        break;
    }

    return Padding(
      padding: const EdgeInsets.only(top: 2, right: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  /// Inline item-topic card rendered directly in the thread whenever the
  /// conversation starts or switches to another listing.
  Widget _buildInlineItemContextCard(ChatMessage message) {
    final itemId = message.contextItemId ?? '';
    final item = ItemService.instance.byId(itemId);
    final imageUrl = item?.imageURL;
    final uri = imageUrl == null ? null : Uri.tryParse(imageUrl);
    final hasNetworkImage =
        uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
    final isMarketplace = item?.postType == PostType.marketplace;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppColors.primary.withValues(alpha: 0.25),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 52,
              height: 52,
              child: hasNetworkImage
                  ? Image.network(
                imageUrl!,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                const Icon(Icons.image_outlined),
              )
                  : Container(
                color: AppColors.neutralLight,
                child: Icon(
                  isMarketplace
                      ? Icons.shopping_bag_outlined
                      : Icons.help_outline_rounded,
                  color: AppColors.primary,
                  size: 24,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isMarketplace
                      ? 'MARKETPLACE INQUIRY'
                      : 'LOST & FOUND INQUIRY',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.4,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item?.title ?? message.contextItemTitle ?? message.text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (item != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    isMarketplace
                        ? '₱${item.price?.toStringAsFixed(2) ?? '—'}'
                        : item.description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuotedReply(ChatMessage original, bool isMe) {
    final currentUid = AuthService.instance.currentUser?.uid ?? '';

    final senderName = original.senderId == currentUid
        ? 'You'
        : AuthService.instance.nameForUid(original.senderId);

    final previewText = original.deletedForEveryone
        ? 'Message unavailable'
        : original.text.trim().isNotEmpty
        ? original.text
        : '📷 Photo';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: isMe
            ? Colors.white.withValues(alpha: 0.15)
            : AppColors.neutralLight,
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(
            color: isMe ? Colors.white70 : AppColors.primary,
            width: 3,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            senderName,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: isMe ? Colors.white : AppColors.primary,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            previewText,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: isMe ? Colors.white70 : AppColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMessageItem(
      ChatMessage message,
      String currentUid,
      String otherUid,
      ) {
    if (message.isContextHeader) {
      return _buildInlineItemContextCard(message);
    }

    final isMe = message.senderId == currentUid;

    if (message.deletedForEveryone ||
        message.deletedFor.contains(currentUid)) {
      return const SizedBox.shrink();
    }

    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: () => _showMessageActions(message, isMe),
        child: Column(
          crossAxisAlignment:
          isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 10,
              ),
              constraints: BoxConstraints(
                maxWidth: MediaQuery.of(context).size.width * 0.72,
              ),
              decoration: BoxDecoration(
                color: isMe ? AppColors.primary : Colors.white,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(16),
                  topRight: const Radius.circular(16),
                  bottomLeft: Radius.circular(isMe ? 16 : 0),
                  bottomRight: Radius.circular(isMe ? 0 : 16),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 4,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (message.replyToMessage != null)
                    _buildQuotedReply(message.replyToMessage!, isMe),

                  if (message.replyToMessage != null &&
                      (message.imageBytes != null || message.text.trim().isNotEmpty))
                    const SizedBox(height: 4),
                  if (message.imageBytes != null)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.memory(
                        message.imageBytes!,
                        width: 220,
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) {
                          return const Text('Unable to display image.');
                        },
                      ),
                    ),
                  if (message.imageBytes != null &&
                      message.text.trim().isNotEmpty)
                    const SizedBox(height: 8),
                  if (message.text.trim().isNotEmpty)
                    Text(
                      message.text,
                      style: TextStyle(
                        color: isMe ? Colors.white : AppColors.textDark,
                        fontSize: 14,
                      ),
                    ),
                ],
              ),
            ),
            if (message.isEdited)
              Padding(
                padding: const EdgeInsets.only(
                  top: 2,
                  left: 4,
                  right: 4,
                ),
                child: Text(
                  'Edited',
                  style: TextStyle(
                    fontSize: 10,
                    fontStyle: FontStyle.italic,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            if (isMe && !message.deletedForEveryone)
              _buildStatusLine(message, otherUid),
            if (message.reactions.isNotEmpty)
              _buildReactionBar(message, currentUid)
            else
              Align(
                alignment:
                isMe ? Alignment.centerRight : Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: IconButton(
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 28,
                    ),
                    padding: EdgeInsets.zero,
                    tooltip: 'Add reaction',
                    icon: Icon(
                      Icons.add_reaction_outlined,
                      size: 17,
                      color: AppColors.textMuted,
                    ),
                    onPressed: () => _addReaction(message),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildReplyPreview() {
    final message = _replyingTo;

    if (message == null) {
      return const SizedBox.shrink();
    }

    final currentUid = AuthService.instance.currentUser?.uid ?? '';
    final senderName = message.senderId == currentUid
        ? 'You'
        : AuthService.instance.nameForUid(message.senderId);

    final previewText = message.text.trim().isNotEmpty
        ? message.text
        : '📷 Photo';

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.neutralLight,
        borderRadius: BorderRadius.circular(12),
        border: Border(
          left: BorderSide(
            color: AppColors.primary,
            width: 4,
          ),
        ),
      ),
      child: Row(
        children: [
          if (message.imageBytes != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.memory(
                message.imageBytes!,
                width: 42,
                height: 42,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Replying to $senderName',
                  style: TextStyle(
                    color: AppColors.primary,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  previewText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Cancel reply',
            visualDensity: VisualDensity.compact,
            onPressed: () {
              setState(() {
                _replyingTo = null;
              });
            },
            icon: const Icon(Icons.close_rounded, size: 20),
          ),
        ],
      ),
    );
  }

  // Pinned listing preview at the top of the chat.
  Widget _buildPinnedItemCard() {
    final item = ItemService.instance.byId(
      widget.conversation.itemId,
    );

    final imageUrl = item?.imageURL;
    final uri = imageUrl == null ? null : Uri.tryParse(imageUrl);

    final hasNetworkImage = uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https');

    final isMarketplace = item?.postType == PostType.marketplace;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppColors.surfaceTint.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 65,
              height: 65,
              child: hasNetworkImage
                  ? Image.network(
                imageUrl!,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) {
                  return const Icon(Icons.image_outlined);
                },
              )
                  : Container(
                color: AppColors.neutralLight,
                child: Icon(
                  Icons.image_outlined,
                  color: AppColors.textMuted,
                  size: 28,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isMarketplace ? 'MARKETPLACE LISTING' : 'LOST & FOUND',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  item?.title ?? widget.conversation.itemTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  item == null
                      ? 'Listing details unavailable'
                      : isMarketplace
                      ? '₱${item.price?.toStringAsFixed(2) ?? '—'}'
                      : item.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final convo = widget.conversation;

    final currentUid = AuthService.instance.currentUser?.uid ?? '';
    final otherUid = convo.otherParty(currentUid);
    final otherName = AuthService.instance.nameForUid(otherUid);
    final otherPhoto =
        AuthService.instance.profileForUid(otherUid)?.photoURL;

    final blockedByMe =
    ChatService.instance.hasBlocked(currentUid, otherUid);
    final blockedMe =
    ChatService.instance.hasBlocked(otherUid, currentUid);

    final isBlocked = blockedByMe || blockedMe;

    return Scaffold(
      backgroundColor: AppColors.neutralLight,
      appBar: AppBar(
        toolbarHeight: 70,
        titleSpacing: 0,
        actions: [
          // PBI-8: Wi-Fi / Offline simulation toggle.
          AnimatedBuilder(
            animation: ChatService.instance,
            builder: (context, _) {
              final online = ChatService.instance.isDeviceOnline;

              return IconButton(
                tooltip: online
                    ? 'Simulate Wi-Fi loss (Go Offline)'
                    : 'Reconnect Wi-Fi (Flush Offline Queue)',
                icon: Icon(
                  online ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                  color: online ? Colors.white : Colors.amberAccent,
                ),
                onPressed: () {
                  ChatService.instance.setDeviceOnline(!online);
                },
              );
            },
          ),
          PopupMenuButton<String>(
            tooltip: 'Contact options',
            icon: const Icon(Icons.more_vert),
            onSelected: _handleContactAction,
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'report',
                child: Text('Report contact'),
              ),
              PopupMenuItem(
                value: 'remove',
                child: Text('Remove contact'),
              ),
              PopupMenuItem(
                value: 'block',
                child: Text('Block contact'),
              ),
            ],
          ),
        ],
        title: Row(
          children: [
            UserAvatar(
              radius: 16,
              photoURL: otherPhoto,
              backgroundColor: Colors.white,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    otherName,
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 16,
                      height: 1.05,
                      fontWeight: FontWeight.w700,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  _buildPresenceLine(otherUid),
                  if (convo.itemTitle.isNotEmpty)
                    Text(
                      convo.itemTitle,
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: 11,
                        height: 1.0,
                        color: Colors.white70,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          // Private chat banner.
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 8,
            ),
            color: AppColors.primary.withValues(alpha: 0.1),
            child: Row(
              children: [
                Icon(
                  Icons.lock_outline,
                  size: 16,
                  color: AppColors.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'This is a private chat between you and $otherName.',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.primary,
                    ),
                  ),
                ),
              ],
            ),
          ),

          // PBI-8: Offline Queue status banner.
          AnimatedBuilder(
            animation: ChatService.instance,
            builder: (context, _) {
              if (ChatService.instance.isDeviceOnline) {
                return const SizedBox.shrink();
              }

              final queuedCount =
                  ChatService.instance.queuedMessageCount;

              return Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                color: Colors.amber.withValues(alpha: 0.18),
                child: Row(
                  children: [
                    const Icon(
                      Icons.wifi_off_rounded,
                      size: 16,
                      color: Colors.orange,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        queuedCount > 0
                            ? 'You are offline. $queuedCount message(s) saved locally and will send automatically when Wi-Fi returns.'
                            : 'You are offline. Typed messages will be queued locally until connection returns.',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.deepOrange,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),

          if (isBlocked)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 8,
              ),
              color: AppColors.danger.withValues(alpha: 0.1),
              child: Row(
                children: [
                  Icon(
                    Icons.block,
                    size: 16,
                    color: AppColors.danger,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      blockedByMe
                          ? 'You blocked this contact. Unblock to continue messaging.'
                          : 'You can no longer message this contact.',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.danger,
                      ),
                    ),
                  ),
                  if (blockedByMe)
                    TextButton(
                      onPressed: () => _unblock(otherUid),
                      child: const Text('Unblock'),
                    ),
                ],
              ),
            ),

          // Pinned listing preview.
          _buildPinnedItemCard(),

          // Message Thread Stream.
          Expanded(
            child: StreamBuilder<List<ChatMessage>>(
              stream: ChatService.instance.messages(convo.id),
              initialData: convo.messages,
              builder: (context, snapshot) {
                final messages = snapshot.data ?? const [];
                final hasRealMessages =
                messages.any((m) => !m.isContextHeader);

                if (!hasRealMessages) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'Say hello to start the conversation about\n"${convo.itemTitle}".',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: AppColors.textMuted,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  );
                }

                return ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final msg = messages[index];

                    return _buildMessageItem(
                      msg,
                      currentUid,
                      otherUid,
                    );
                  },
                );
              },
            ),
          ),

          if (!isBlocked) ...[
            // Context-aware Quick-Reply Bar.
            _buildQuickReplyBar(),

            // Input field bar.
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 8,
              ),
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border(
                  top: BorderSide(
                    color: AppColors.surfaceTint.withValues(alpha: 0.3),
                  ),
                ),
              ),
              child: SafeArea(
                top: false,
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                    // Reply preview.
                    _buildReplyPreview(),

                // Message input row.
                Row(
                  children: [
                    // Image attachment button.
                    IconButton(
                      tooltip: 'Attach image (max 2 MB)',
                      icon: Icon(
                        Icons.image_outlined,
                        color: AppColors.primary,
                      ),
                      onPressed: _cooldownRemaining > 0
                          ? null
                          : _pickAndSendImage,
                    ),

                    Expanded(
                      child: TextField(
                        controller: _controller,
                        decoration: InputDecoration(
                          hintText: 'Type a message...',
                          hintStyle: TextStyle(
                            fontSize: 14,
                            color: AppColors.textMuted,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          filled: true,
                          fillColor: AppColors.neutralLight,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: BorderSide.none,
                          ),
                        ),
                        onSubmitted: (_) => _sendMessage(),
                      ),
                    ),

                    const SizedBox(width: 8),

                    // Send button.
                    IconButton(
                      tooltip: _cooldownRemaining > 0
                          ? 'Please wait ${_cooldownRemaining}s'
                          : 'Send',
                      icon: _cooldownRemaining > 0
                          ? Text(
                        '${_cooldownRemaining}s',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textMuted,
                        ),
                      )
                          : Icon(
                        Icons.send_rounded,
                        color: AppColors.primary,
                      ),
                      onPressed: _cooldownRemaining > 0
                          ? null
                          : () => _sendMessage(),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}