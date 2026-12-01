import 'package:flutter/material.dart';

import '../models/item.dart';
import '../services/auth_service.dart';
import '../services/chat_service.dart';
import '../services/item_service.dart';
import '../theme/theme.dart';
import '../widgets/item_image.dart';
import '../widgets/pill_button.dart';
import '../widgets/user_avatar.dart';
import 'chat_screen.dart';
import 'item_form_screen.dart';

/// Read view for a single listing with Edit + Delete + Mark Sold/Claimed.
class ItemDetailScreen extends StatefulWidget {
  final MarketItem item;

  const ItemDetailScreen({super.key, required this.item});

  @override
  State<ItemDetailScreen> createState() => _ItemDetailScreenState();
}

class _ItemDetailScreenState extends State<ItemDetailScreen> {
  final _pageController = PageController();
  int _page = 0;
  bool _updatingStatus = false;

  MarketItem get _liveItem =>
      ItemService.instance.byId(widget.item.itemID) ?? widget.item;

  bool get _isMarket => _liveItem.postType == PostType.marketplace;

  void _messageSeller() {
    final item = _liveItem;
    if (item.isResolved) return;

    final me = AuthService.instance.currentUser?.uid ?? 'me';
    if (me == item.posterID) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('This is your own listing.')));
      return;
    }
    if (ChatService.instance.isBlockedBetween(me, item.posterID)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('This user is not available to message.')));
      return;
    }
    final convo = ChatService.instance.openConversation(
      itemId: item.itemID,
      itemTitle: item.title,
      buyerId: me,
      sellerId: item.posterID,
    );
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ChatScreen(conversation: convo)),
    );
  }

  Future<void> _toggleStatus() async {
    final item = _liveItem;
    final targetStatus = item.isResolved
        ? ItemStatus.active
        : (_isMarket ? ItemStatus.sold : ItemStatus.claimed);

    final actionLabel = item.isResolved
        ? 'Reopen Listing'
        : (_isMarket ? 'Mark as Sold' : 'Mark as Claimed / Returned');

    final confirmText = item.isResolved
        ? 'Make "${item.title}" active and available again?'
        : _isMarket
        ? 'Mark "${item.title}" as Sold? Buyers will no longer be able to send new inquiries.'
        : 'Mark "${item.title}" as Claimed / Returned? Other students will see that this item has been returned.';

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape:
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: Text(actionLabel),
        content: Text(confirmText),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );

    if (ok != true || !mounted) return;
    setState(() => _updatingStatus = true);
    await ItemService.instance.updateStatus(item.itemID, targetStatus);
    if (!mounted) return;
    setState(() => _updatingStatus = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          targetStatus == ItemStatus.active
              ? 'Listing reopened.'
              : targetStatus == ItemStatus.sold
              ? 'Item marked as Sold.'
              : 'Item marked as Claimed / Returned.',
        ),
      ),
    );
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Widget _posterRow(MarketItem item) {
    final me = AuthService.instance.currentUser?.uid ?? '';
    final isMine = item.posterID == me;
    final name = AuthService.instance.nameForUid(item.posterID);
    final photo =
        AuthService.instance.profileForUid(item.posterID)?.photoURL;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surfaceTint.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(AppRadii.field),
      ),
      child: Row(
        children: [
          UserAvatar(photoURL: photo, radius: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_isMarket ? 'Posted by' : 'Reported by',
                    style: TextStyle(
                        fontSize: 11.5, color: AppColors.textMuted)),
                const SizedBox(height: 2),
                Text(isMine ? '$name (You)' : name,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: AppColors.textDark)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context, MarketItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape:
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Text('Delete listing?'),
        content: Text('"${item.title}" will be permanently removed.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete',
                style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ItemService.instance.deleteItem(item.itemID);
    if (!context.mounted) return;
    Navigator.pop(context);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Listing deleted.')));
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<MarketItem>>(
      stream: ItemService.instance.streamByType(widget.item.postType),
      builder: (context, _) {
        final item = _liveItem;
        return AnimatedBuilder(
          animation: ChatService.instance,
          builder: (context, _) {
            if (!ChatService.instance
                .canSeeContentFromCurrentUser(item.posterID)) {
              return _unavailableScaffold();
            }
            return _buildContent(context, item);
          },
        );
      },
    );
  }

  Widget _unavailableScaffold() {
    return Scaffold(
      backgroundColor: AppColors.neutralLight,
      appBar: AppBar(title: const Text('Listing')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.visibility_off_outlined,
                  size: 54, color: AppColors.textMuted),
              const SizedBox(height: 12),
              Text(
                'This listing is no longer available.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppColors.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context, MarketItem item) {
    final me = AuthService.instance.currentUser?.uid ?? '';
    final isMine = item.posterID == me;
    final canModify = AuthService.instance.canModify(item.posterID);
    final media = <Widget>[
      for (final img in item.images) ItemImage(source: img),
      for (final _ in item.videos)
        Container(
          color: Colors.black87,
          alignment: Alignment.center,
          child: const Icon(Icons.play_circle_fill_rounded,
              color: Colors.white, size: 64),
        ),
    ];

    return Scaffold(
      backgroundColor: AppColors.neutralLight,
      appBar: AppBar(
        title: const Text('Listing'),
        actions: [
          if (canModify) ...[
            IconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: 'Edit',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      ItemFormScreen(type: item.postType, existing: item),
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Delete',
              onPressed: () => _confirmDelete(context, item),
            ),
          ],
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (item.isResolved)
            Container(
              margin: const EdgeInsets.only(bottom: 14),
              padding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: (item.isSold ? AppColors.danger : AppColors.success)
                    .withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: item.isSold ? AppColors.danger : AppColors.success,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    item.isSold
                        ? Icons.sell_outlined
                        : Icons.verified_outlined,
                    size: 18,
                    color:
                    item.isSold ? AppColors.danger : AppColors.success,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.isSold
                          ? 'This item has been marked as SOLD.'
                          : 'This item has been CLAIMED and returned to its owner.',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: item.isSold
                            ? AppColors.danger
                            : AppColors.success,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.card),
            child: AspectRatio(
              aspectRatio: 1.3,
              child: media.isEmpty
                  ? ItemImage(
                source: null,
                fallbackIcon: _isMarket
                    ? Icons.shopping_bag_outlined
                    : Icons.help_outline_rounded,
              )
                  : Stack(
                children: [
                  PageView(
                    controller: _pageController,
                    onPageChanged: (i) => setState(() => _page = i),
                    children: media,
                  ),
                  if (media.length > 1)
                    Positioned(
                      bottom: 10,
                      left: 0,
                      right: 0,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: List.generate(
                          media.length,
                              (i) => AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            margin: const EdgeInsets.symmetric(
                                horizontal: 3),
                            width: i == _page ? 18 : 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: i == _page
                                  ? Colors.white
                                  : Colors.white60,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    top: 10,
                    right: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.collections,
                              size: 14, color: Colors.white),
                          const SizedBox(width: 4),
                          Text('${_page + 1}/${media.length}',
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            item.title,
            style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w900,
                color: AppColors.textDark),
          ),
          const SizedBox(height: 6),
          Text(
            _isMarket && item.price != null
                ? '₱${item.price!.toStringAsFixed(0)}'
                : 'Lost & Found',
            style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: AppColors.primary),
          ),
          if (_isMarket) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: AppColors.surfaceTint.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(item.category.icon,
                        size: 16, color: AppColors.primary),
                    const SizedBox(width: 6),
                    Text(item.category.label,
                        style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                            color: AppColors.primary)),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 18),
          _posterRow(item),
          const SizedBox(height: 20),
          Text('Description',
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textDark)),
          const SizedBox(height: 8),
          Text(
            item.description.isEmpty
                ? 'No description provided.'
                : item.description,
            style: TextStyle(color: AppColors.textMuted, height: 1.6),
          ),
          const SizedBox(height: 30),
          if (isMine)
            PillButton(
              label: _updatingStatus
                  ? 'Updating...'
                  : item.isResolved
                  ? 'Reopen Listing'
                  : (_isMarket
                  ? 'Mark as Sold'
                  : 'Mark as Claimed / Returned'),
              icon: item.isResolved
                  ? Icons.refresh_rounded
                  : Icons.check_circle_outline,
              onPressed: _updatingStatus ? null : _toggleStatus,
            )
          else
            PillButton(
              label: item.isResolved
                  ? (item.isSold ? 'Item Sold' : 'Item Already Claimed')
                  : (_isMarket ? 'Message Seller' : 'Claim Item'),
              icon: item.isResolved
                  ? Icons.block_outlined
                  : Icons.chat_bubble_outline,
              onPressed: item.isResolved ? null : _messageSeller,
            ),
        ],
      ),
    );
  }
}