import '../../../../../services/invoice/record_export.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../../core/constants/app_colors.dart';
import '../../../../../core/router/route_names.dart';
import '../../../../../core/utils/formatters.dart';
import '../../../../../models/order.dart';
import '../../../../../models/quote_request.dart';
import '../../../../../shared/widgets/empty_state.dart';
import '../../../../../shared/widgets/float_button.dart';
import '../../../../../shared/widgets/page_heading.dart';
import '../../../../../shared/widgets/product_image.dart';
import '../../../../../shared/widgets/status_badge.dart';
import '../providers/marketplace_providers.dart';

class OrderHistoryScreen extends ConsumerWidget {
  const OrderHistoryScreen({super.key, this.openQuotes = false});

  final bool openQuotes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ordersAsync = ref.watch(customerOrdersProvider);

    // Order tabs keep their own loading/error handling so a failed orders
    // stream can't hide the Quotes tab (it reads an independent stream).
    final orderTabs = ordersAsync.when<List<Widget>>(
      skipLoadingOnRefresh: true,
      loading: () => List.filled(4, const _OrdersSkeleton()),
      error: (_, __) => List.filled(
        4,
        EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Could not load your orders',
          subtitle: 'Check your connection and try again.',
          actionLabel: 'Retry',
          onAction: () => ref.invalidate(customerOrdersProvider),
        ),
      ),
      data: (orders) {
        final sorted = [...orders]
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        return [
          _OrdersTab(
            orders: sorted,
            emptyIcon: Icons.receipt_long_outlined,
            emptyTitle: 'No orders yet',
            emptySubtitle:
                'Your purchases will appear here with live tracking.',
            emptyAction: 'Browse the store',
          ),
          _OrdersTab(
            orders: sorted
                .where((o) => !o.status.isTerminal)
                .toList(),
            emptyIcon: Icons.inventory_2_outlined,
            emptyTitle: 'Nothing being processed',
            emptySubtitle:
                'Orders awaiting confirmation, being prepared or '
                'ready for collection will appear here.',
            emptyAction: 'Browse the store',
          ),
          _OrdersTab(
            orders: sorted
                .where((o) => o.status == OrderStatus.collected)
                .toList(),
            emptyIcon: Icons.handshake_outlined,
            emptyTitle: 'No collected orders yet',
            emptySubtitle:
                'Completed orders land here, ready to be reviewed.',
            emptyAction: 'Browse the store',
          ),
          _OrdersTab(
            orders: sorted
                .where((o) => o.status == OrderStatus.cancelled)
                .toList(),
            emptyIcon: Icons.cancel_outlined,
            emptyTitle: 'No cancelled orders',
            emptySubtitle: 'Cancelled orders will appear here.',
          ),
        ];
      },
    );

    return DefaultTabController(
      length: 5,
      initialIndex: openQuotes ? 4 : 0,
      child: Scaffold(
        backgroundColor: AppColors.background,
        body: Stack(
          children: [
            SafeArea(
              child: Column(
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 64, 16, 0),
                    child: PageHeading(title: 'My Orders'),
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: TabBar(
                      isScrollable: true,
                      tabAlignment: TabAlignment.start,
                      indicatorColor: AppColors.accent,
                      indicatorWeight: 3,
                      labelColor: AppColors.accent,
                      unselectedLabelColor: AppColors.textSecondary,
                      labelStyle: GoogleFonts.poppins(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                      unselectedLabelStyle: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                      ),
                      tabs: [
                        Tab(text: 'All'),
                        Tab(text: 'Processing'),
                        Tab(text: 'Collected'),
                        Tab(text: 'Cancelled'),
                        Tab(text: 'Quotes'),
                      ],
                    ),
                  ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        ...orderTabs,
                        const _QuotesTab(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              top: MediaQuery.viewPaddingOf(context).top + 8,
              left: 8,
              child: const FloatingBackButton(),
            ),
          ],
        ),
      ),
    );
  }
}

class _OrdersTab extends ConsumerWidget {
  const _OrdersTab({
    required this.orders,
    required this.emptyIcon,
    required this.emptyTitle,
    this.emptySubtitle,
    this.emptyAction,
  });

  final List<Order> orders;
  final IconData emptyIcon;
  final String emptyTitle;
  final String? emptySubtitle;
  final String? emptyAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (orders.isEmpty) {
      return EmptyState(
        icon: emptyIcon,
        title: emptyTitle,
        subtitle: emptySubtitle,
        actionLabel: emptyAction,
        onAction: emptyAction == null
            ? null
            : () => context.goNamed(RouteNames.homeownerMarketplace),
      );
    }

    return RefreshIndicator(
      onRefresh: () async =>
          ref.invalidate(customerOrdersProvider),
      child: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: orders.length + 1,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, index) {
          if (index == 0) return exportTransactions(orders);
          return _OrderCard(order: orders[index - 1]);
        },
      ),
    );
  }
}

class _QuotesTab extends ConsumerWidget {
  const _QuotesTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final quotesAsync = ref.watch(customerQuoteRequestsProvider);

    return quotesAsync.when(
      skipLoadingOnRefresh: true,
      loading: () => const Center(
        child: CircularProgressIndicator(color: AppColors.accent),
      ),
      error: (_, __) => EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load your quote requests',
        subtitle: 'Check your connection and try again.',
        actionLabel: 'Retry',
        onAction: () => ref.invalidate(customerQuoteRequestsProvider),
      ),
      data: (quotes) {
        final products = ref.watch(marketplaceProductsProvider).valueOrNull ?? const [];
        QuoteSeller? sellerOf(QuoteRequest q) {
          for (final p in products) {
            if (p.id != q.productId) continue;
            final s = p.supplier;
            if (s.name.trim().isEmpty || s.name == 'Unknown Supplier') return null;
            return (name: s.name, phone: s.phone, email: s.email);
          }
          return null;
        }
        if (quotes.isEmpty) {
          return const EmptyState(
            icon: Icons.request_quote_outlined,
            title: 'No quote requests yet',
            subtitle: 'Tap "Request bulk quote" on any product to ask a '
                'supplier for bulk pricing.',
          );
        }
        return RefreshIndicator(
          onRefresh: () async => ref.invalidate(customerQuoteRequestsProvider),
          color: AppColors.accent,
          child: ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: quotes.length + 1,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (context, index) =>
                index == 0
                    ? exportQuotes(quotes, sellerOf: sellerOf)
                    : _QuoteRequestCard(request: quotes[index - 1]),
          ),
        );
      },
    );
  }
}

class _QuoteRequestCard extends ConsumerWidget {
  const _QuoteRequestCard({required this.request});

  final QuoteRequest request;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final contacted = request.isContacted;
    final note = request.note.trim();
    String seller = 'the seller';
    String sellerPhone = '';
    String sellerEmail = '';
    String? image = request.productImage;
    for (final p in ref.watch(marketplaceProductsProvider).valueOrNull ?? const []) {
      if (p.id == request.productId) {
        if (p.supplier.name.trim().isNotEmpty &&
            p.supplier.name != 'Unknown Supplier') {
          seller = p.supplier.name;
          sellerPhone = p.supplier.phone;
          sellerEmail = p.supplier.email;
        }
        if ((image == null || image.isEmpty) && p.images.isNotEmpty) {
          image = p.images.first;
        }
        break;
      }
    }
    final contactVia = [
      if (request.customerPhone.trim().isNotEmpty)
        Formatters.phone(request.customerPhone),
      if (request.customerEmail.trim().isNotEmpty) request.customerEmail,
    ].join(' or ');
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        key: Key('quote-card-${request.id}'),
        borderRadius: BorderRadius.circular(14),
        onTap: request.productId.isEmpty
            ? null
            : () => context.push('/marketplace/product/${request.productId}'),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: ProductImage(
                      imageUrl: image,
                      width: 56,
                      height: 56,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          request.productName,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Bulk quote · Qty ${request.quantity}',
                          style: TextStyle(
                            fontSize: 13,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusBadge(
                    label: contacted ? 'Contacted' : 'Sent',
                    color: contacted ? AppColors.success : AppColors.secondaryAccent,
                    compact: true,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _QuoteStep(
                done: true,
                title: 'Request sent to $seller',
                subtitle: Formatters.shortDateTime(request.createdAt),
              ),
              _QuoteStep(
                done: contacted,
                last: true,
                title: contacted
                    ? '${seller == 'the seller' ? 'The seller' : seller} contacted you'
                    : 'Waiting for $seller to contact you',
                subtitle: contacted
                    ? (request.contactedAt == null
                        ? null
                        : Formatters.shortDateTime(request.contactedAt!))
                    : (contactVia.isEmpty ? null : 'They will reach you at $contactVia'),
              ),
              ExportButton(
                onPressed: () => exportOne(
                    context,
                    buyerQuoteSpec((_) => seller == 'the seller'
                        ? null
                        : (name: seller, phone: sellerPhone, email: sellerEmail)),
                    request,
                    name: 'Quote_request'),
              ),
              if (note.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  'Your note: $note',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textHint,
                    height: 1.4,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _QuoteStep extends StatelessWidget {
  const _QuoteStep({
    required this.done,
    required this.title,
    this.subtitle,
    this.last = false,
  });

  final bool done;
  final String title;
  final String? subtitle;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final color = done ? AppColors.success : AppColors.textHint;
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(done ? Icons.check_circle : Icons.schedule,
              size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: done ? AppColors.textPrimary : AppColors.textSecondary,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style: TextStyle(fontSize: 12, color: AppColors.textHint),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OrderCard extends StatelessWidget {
  const _OrderCard({required this.order});

  final Order order;

  @override
  Widget build(BuildContext context) {
    const thumbCount = 3;
    final itemCount = order.items.length;
    final thumbs = order.items.take(thumbCount).toList();
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => context.pushNamed(
          RouteNames.homeownerOrderDetail,
          pathParameters: {'id': order.id},
        ),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'Order ${order.orderNumber}',
                        maxLines: 1,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusBadge.order(order.status, compact: true),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${Formatters.shortDate(order.createdAt)} · '
                      '$itemCount item${itemCount == 1 ? '' : 's'}',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  Text(
                    Formatters.myr(order.total),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.accent,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                height: 46,
                child: Row(
                  children: [
                    for (var t = 0; t < thumbs.length; t++) ...[
                      if (t > 0) const SizedBox(width: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: ProductImage(
                          imageUrl: thumbs[t].image,
                          width: 46,
                          height: 46,
                          fit: BoxFit.cover,
                          errorIconSize: 18,
                        ),
                      ),
                    ],
                    if (itemCount > thumbCount) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '+${itemCount - thumbCount} more',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (order.refundStatus != null) ...[
                const SizedBox(height: 10),
                StatusBadge.refund(order.refundStatus!, compact: true),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _OrdersSkeleton extends StatelessWidget {
  const _OrdersSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      physics: const NeverScrollableScrollPhysics(),
      children: [
        for (var i = 0; i < 4; i++) ...[
          if (i > 0) const SizedBox(height: 12),
          Container(
            height: 130,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.divider),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 140,
                      height: 13,
                      decoration: BoxDecoration(
                        color: AppColors.border,
                        borderRadius: BorderRadius.circular(5),
                      ),
                    ),
                    const Spacer(),
                    Container(
                      width: 64,
                      height: 18,
                      decoration: BoxDecoration(
                        color: AppColors.divider,
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  width: 110,
                  height: 11,
                  decoration: BoxDecoration(
                    color: AppColors.divider,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const Spacer(),
                Row(
                  children: [
                    for (var j = 0; j < 3; j++) ...[
                      if (j > 0) const SizedBox(width: 6),
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: AppColors.divider,
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
