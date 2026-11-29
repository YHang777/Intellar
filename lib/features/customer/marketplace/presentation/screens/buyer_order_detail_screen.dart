import '../../../../../services/invoice/record_export.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../../../core/constants/app_colors.dart';
import '../../../../../core/router/route_names.dart';
import '../../../../../core/utils/formatters.dart';
import '../../../../../core/utils/pricing.dart';
import '../../../../../core/utils/user_errors.dart';
import '../../../../auth/presentation/providers/auth_providers.dart';
import '../../../../../models/order.dart';
import '../../../../../models/product.dart';
import '../../../../../models/review.dart';
import '../../../../../services/marketplace_api.dart';
import '../../../../../shared/widgets/app_feedback.dart';
import '../../../../../shared/widgets/confirm_dialog.dart';
import '../../../../../shared/widgets/empty_state.dart';
import '../../../../../shared/widgets/float_button.dart';
import '../../../../../shared/widgets/page_heading.dart';
import '../../../../../shared/widgets/price_summary.dart';
import '../../../../../shared/widgets/product_image.dart';
import '../../../../../shared/widgets/status_badge.dart';
import '../../../../../shared/widgets/verified_badge.dart';
import '../providers/marketplace_providers.dart';

class BuyerOrderDetailScreen extends ConsumerStatefulWidget {
  const BuyerOrderDetailScreen({super.key, required this.orderId});

  final String orderId;

  @override
  ConsumerState<BuyerOrderDetailScreen> createState() =>
      _BuyerOrderDetailScreenState();
}

class _BuyerOrderDetailScreenState
    extends ConsumerState<BuyerOrderDetailScreen> {
  bool _working = false;

  Future<void> _cancelOrder(Order order) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Cancel this order?',
      message: order.paymentStatus == PaymentStatus.paid
          ? 'The order will be cancelled and ${Formatters.myr(order.total)} '
              'refunded to your card. Refunds usually take 5–10 business days. '
              'This cannot be undone.'
          : 'The order will be cancelled. This cannot be undone.',
      confirmLabel: 'Cancel order',
      destructive: true,
    );
    if (!confirmed || !mounted) return;

    setState(() => _working = true);
    try {
      await MarketplaceApi().cancelOrder(order.id);
      if (mounted) {
        showAppSnackbar(context, 'Order cancelled', color: AppColors.error);
      }
    } catch (e) {
      if (mounted) {
        showAppSnackbar(
            context,
            userMessage(e,
                fallback: 'Could not cancel the order. Please try again.'),
            color: AppColors.error, duration: const Duration(seconds: 4));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _reorder(Order order) async {
    setState(() => _working = true);
    try {
      final products = await ref.read(marketplaceProductsProvider.future);
      final byId = {for (final p in products) p.id: p};

      var added = 0;
      var skipped = 0;
      for (final item in order.items) {
        final product = byId[item.productId];
        if (product == null || !product.isActive || product.isOutOfStock) {
          skipped++;
          continue;
        }
        ref.read(cartProvider.notifier).addItem(product, qty: item.quantity);
        added++;
      }
      if (!mounted) return;

      if (added == 0) {
        showAppSnackbar(context, 'These items are no longer available',
            color: AppColors.warning);
      } else if (skipped > 0) {
        showAddedToCartSnack(
          context,
          'Added $added of ${order.items.length} available items to your '
          'cart',
          onViewCart: () =>
              context.pushNamed(RouteNames.homeownerCart),
        );
      } else {
        showAddedToCartSnack(
          context,
          '$added item${added == 1 ? '' : 's'} added to your cart',
          onViewCart: () =>
              context.pushNamed(RouteNames.homeownerCart),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppSnackbar(
            context,
            userMessage(e,
                fallback: 'Could not load those products. Please try again.'),
            color: AppColors.error, duration: const Duration(seconds: 4));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final orderAsync = ref.watch(orderDetailProvider(widget.orderId));
    final order = orderAsync.valueOrNull;
    final canPop = Navigator.of(context).canPop();

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Stack(
        children: [
          SafeArea(
            child: orderAsync.isLoading && order == null
                ? const _OrderSkeleton()
                : orderAsync.hasError
                    ? EmptyState(
                        icon: Icons.cloud_off_outlined,
                        title: 'Could not load this order',
                        subtitle: 'Check your connection and try again.',
                        actionLabel: 'Retry',
                        onAction: () => ref.invalidate(
                            orderDetailProvider(widget.orderId)),
                      )
                    : order == null
                        ? EmptyState(
                            icon: Icons.receipt_long_outlined,
                            title: 'Order not found',
                            subtitle:
                                'It may have been removed from your account.',
                            actionLabel: 'Back to orders',
                            onAction: () => context
                                .goNamed(RouteNames.homeownerOrderHistory),
                          )
                        : _OrderBody(order: order),
          ),
          Positioned(
            top: MediaQuery.viewPaddingOf(context).top + 8,
            left: 8,
            child: FloatingBackButton(
              onTap: canPop
                  ? null
                  : () => context.goNamed(RouteNames.homeownerDashboard),
            ),
          ),
        ],
      ),
      bottomNavigationBar: order == null ? null : _actionBar(order),
    );
  }

  Widget _actionBar(Order order) {
    final buttons = <Widget>[
      Expanded(
        child: Container(
          height: 52,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [AppColors.accent, AppColors.gradientGreen],
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: ElevatedButton(
            onPressed: _working ? null : () => _reorder(order),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.transparent,
              shadowColor: Colors.transparent,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: const Text('Reorder',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          ),
        ),
      ),
    ];
    if (order.status == OrderStatus.pending) {
      buttons.insert(
        0,
        SizedBox(
          height: 52,
          width: 140,
          child: OutlinedButton(
            onPressed: _working ? null : () => _cancelOrder(order),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.error,
              side: BorderSide(color: AppColors.error.withValues(alpha: 0.5)),
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            child: const Text('Cancel order',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          ),
        ),
      );
      buttons.insert(1, const SizedBox(width: 10));
    }
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.border)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Row(children: buttons),
        ),
      ),
    );
  }
}

class _OrderBody extends ConsumerWidget {
  const _OrderBody({required this.order});

  final Order order;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final taxLabel = 'Tax (${taxPercentLabel(order.chargedTaxRate)})';
    final breakdown = PriceBreakdown.fromStored(
      subtotal: order.subtotal,
      discount: order.discount,
      tax: order.tax,
      total: order.total,
    );

    final liveProducts = {
      for (final p
          in ref.watch(marketplaceProductsProvider).valueOrNull ??
              const <Product>[])
        p.id: p,
    };

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 60, 16, 24),
      children: [
        PageHeading(title: 'Order ${order.orderNumber}'),
        Wrap(children: [for (final format in ['pdf','csv']) TextButton(
          onPressed: () => exportRecord(context, 'Transaction ${order.orderNumber}', format, transactionRows(order)),
          child: Text('Export '+format.toUpperCase()))]),
        const SizedBox(height: 16),
        _StatusCard(order: order),
        const SizedBox(height: 14),
        _sectionCard(
          context,
          'Items (${order.items.length})',
          child: Column(
            children: [
              for (var i = 0; i < order.items.length; i++) ...[
                if (i > 0) const Divider(height: 14, thickness: 0.6),
                _ItemRow(
                  item: order.items[i],
                  liveProduct: _liveProductFor(order.items[i], liveProducts),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        _sectionCard(
          context,
          'Payment summary',
          child: PriceSummaryCard(
            breakdown: breakdown,
            discountLabel: 'Membership discount'
                '${order.membershipTier.isEmpty ? '' : ' (${order.membershipTier})'}',
            taxLabel: taxLabel,
            dividerVerticalPadding: 6,
          ),
        ),
        // ── Invoices: the buyer's receipt — one per seller on a shared
        if (order.invoices.isNotEmpty) ...[
          const SizedBox(height: 14),
          _sectionCard(
            context,
            order.invoices.length == 1 ? 'Invoice' : 'Invoices',
            child: _invoiceEntry(context, order),
          ),
        ],
        const SizedBox(height: 14),
        _sectionCard(
          context,
          'Payment & pickup',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _MetaRow(
                Icons.check_circle_outline,
                order.paymentStatus.label,
                sub: order.paidAt == null
                    ? null
                    : 'Paid ${Formatters.shortDateTime(order.paidAt!)}',
              ),
              const SizedBox(height: 8),
              _MetaRow(
                Icons.credit_card,
                order.paymentMethodLabel,
                sub: order.paymentIntentId.isEmpty
                    ? null
                    : 'Ref ${order.paymentIntentId}',
              ),
              const SizedBox(height: 8),
              _MetaRow(Icons.event_outlined,
                  'Placed ${Formatters.shortDateTime(order.createdAt)}'),
              const SizedBox(height: 8),
              _MetaRow(
                Icons.person_outline,
                order.customerName,
                sub: order.customerPhone.trim().isEmpty
                    ? null
                    : Formatters.phone(order.customerPhone.trim()),
              ),
            ],
          ),
        ),
        if (order.status != OrderStatus.cancelled) ...[
          const SizedBox(height: 14),
          _sectionCard(
            context,
            order.supplierIdsInItemOrder.length > 1
                ? 'Pickup locations'
                : 'Pickup location',
            child: _PickupLocations(order: order, liveProducts: liveProducts),
          ),
        ],
        if (order.paymentStatus == PaymentStatus.paid &&
            order.paymentIntentId.isNotEmpty) ...[
          const SizedBox(height: 14),
          _sectionCard(
            context,
            'Payment receipt',
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => context.pushNamed(
                  RouteNames.orderReceipt,
                  pathParameters: {'orderId': order.id},
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.accent,
                  side: BorderSide(
                      color: AppColors.accent.withValues(alpha: 0.4)),
                  padding: const EdgeInsets.symmetric(
                      vertical: 12, horizontal: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: const Icon(Icons.receipt_outlined, size: 18),
                label: const Text('View payment receipt',
                    style:
                        TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
              ),
            ),
          ),
        ],
        // ── Reviews: once collected, one review per item per order ──────
        if (order.status == OrderStatus.collected) ...[
          const SizedBox(height: 14),
          _sectionCard(
            context,
            'Rate your items',
            child: Column(
              children: [
                for (final item in order.items) ...[
                  if (item != order.items.first)
                    const Divider(height: 14, thickness: 0.6),
                  _ReviewEntryRow(
                    order: order,
                    item: item,
                    onWrite: () => _submitReview(context, ref, order, item),
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          'Order ${order.id}',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: AppColors.textHint),
        ),
      ],
    );
  }

  Widget _sectionCard(BuildContext context, String title,
      {required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

Product? _liveProductFor(OrderItem item, Map<String, Product> liveProducts) {
  final product = liveProducts[item.productId];
  if (product == null) return null;
  return product.resolvedSupplierId == item.supplierId ? product : null;
}

// ── Pickup: one entry per supplier, address from the live catalogue ─────────

class _PickupLocations extends StatelessWidget {
  const _PickupLocations({required this.order, required this.liveProducts});

  final Order order;
  final Map<String, Product> liveProducts;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < order.supplierIdsInItemOrder.length; i++) {
      final supplierId = order.supplierIdsInItemOrder[i];
      final firstItem = order.items.firstWhere(
        (it) => it.supplierId == supplierId,
        orElse: () => order.items.first,
      );
      final supplier =
          _liveProductFor(firstItem, liveProducts)?.supplier;
      final name = supplier?.name.trim().isNotEmpty == true
          ? supplier!.name.trim()
          : 'Supplier store';
      final address = supplier?.address.trim() ?? '';
      if (i > 0) rows.add(const Divider(height: 14, thickness: 0.6));
      rows.add(
        _MetaRow(
          Icons.storefront_outlined,
          name,
          sub: address.isEmpty
              ? 'Contact the supplier to arrange collection'
              : address,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: rows,
    );
  }
}

void _openInvoice(BuildContext context, OrderInvoice invoice) {
  context.pushNamed(
    RouteNames.orderInvoice,
    pathParameters: {
      'orderId': invoice.orderId,
      'supplierId': invoice.supplierId,
    },
  );
}

Widget _invoiceEntry(BuildContext context, Order order) {
  final invoices = order.invoices.values.toList();
  if (invoices.length == 1) {
    final invoice = invoices.single;
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        onPressed: () => _openInvoice(context, invoice),
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.accent,
          side: BorderSide(color: AppColors.accent.withValues(alpha: 0.4)),
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: const Text('View invoice',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
      ),
    );
  }
  return Column(
    children: [
      for (var i = 0; i < invoices.length; i++) ...[
        if (i > 0) const Divider(height: 14, thickness: 0.6),
        _InvoiceRow(
          invoice: invoices[i],
          onTap: () => _openInvoice(context, invoices[i]),
        ),
      ],
    ],
  );
}

Future<void> _submitReview(
  BuildContext context,
  WidgetRef ref,
  Order order,
  OrderItem item,
) async {
  final user = ref.read(currentUserProvider);
  if (user == null) return;

  final submitted = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _ReviewSheet(
      order: order,
      item: item,
      userId: user.uid,
      userName: user.name.trim().isEmpty ? 'Anonymous' : user.name,
    ),
  );
  if (submitted != true || !context.mounted) return;

  ref.invalidate(orderReviewProvider((
    productId: item.productId,
    orderId: order.id,
  )));
  showAppSnackbar(context, 'Thanks! Your review is live.',
      color: AppColors.success);
}

// ── Status card: header + timeline (or the cancelled banner) ────────────────

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.order});

  final Order order;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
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
              const Expanded(
                child: Text(
                  'Status',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              StatusBadge.order(order.status, compact: true),
            ],
          ),
          const SizedBox(height: 16),
          if (order.status == OrderStatus.cancelled)
            _CancelledBanner(order: order)
          else
            _StatusTimeline(order: order),
        ],
      ),
    );
  }
}

class _CancelledBanner extends StatelessWidget {
  const _CancelledBanner({required this.order});

  final Order order;

  @override
  Widget build(BuildContext context) {
    final cancelDate = order.statusHistory[OrderStatus.cancelled.name];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.error.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.error.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          const Icon(Icons.cancel_outlined, color: AppColors.error, size: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Order cancelled',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.error,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${switch (order.paymentStatus) {
                    PaymentStatus.refunded => 'Payment refunded',
                    PaymentStatus.paid => 'Refund on its way',
                    _ => 'Nothing was charged',
                  }}${cancelDate == null ? '' : ' on ${Formatters.shortDateTime(cancelDate)}'}',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusTimeline extends StatelessWidget {
  const _StatusTimeline({required this.order});

  final Order order;

  static const _steps = [
    (OrderStatus.pending, 'Pending'),
    (OrderStatus.confirmed, 'Confirmed'),
    (OrderStatus.waitingCollection, 'Ready for collection'),
    (OrderStatus.collected, 'Collected'),
  ];

  String? _captionFor(int index) {
    if (index != order.status.index) return null;
    return switch (order.status) {
      OrderStatus.pending => 'Awaiting supplier confirmation',
      OrderStatus.confirmed => 'Your items are being prepared',
      OrderStatus.waitingCollection => 'Collect from the supplier\'s store',
      OrderStatus.collected => 'Enjoy your new space!',
      OrderStatus.cancelled => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final reached = switch (order.status) {
      OrderStatus.pending => 1,
      OrderStatus.confirmed => 2,
      OrderStatus.waitingCollection => 3,
      OrderStatus.collected => 4,
      OrderStatus.cancelled => 0,
    };

    return Column(
      children: [
        for (var i = 0; i < _steps.length; i++)
          _stepRow(
            index: i,
            done: i < reached,
            date: order.statusHistory[_steps[i].$1.name] ??
                (i == 0 ? order.createdAt : null),
            caption: _captionFor(i),
          ),
      ],
    );
  }

  Widget _stepRow({
    required int index,
    required bool done,
    required DateTime? date,
    required String? caption,
  }) {
    final isLast = index == _steps.length - 1;
    final isCurrent = done && (index == order.status.index);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 26,
            child: Column(
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: done ? AppColors.accent : AppColors.surface,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: done ? AppColors.accent : AppColors.border,
                      width: 2,
                    ),
                    boxShadow: isCurrent
                        ? [
                            BoxShadow(
                              color: AppColors.accent.withValues(alpha: 0.3),
                              blurRadius: 8,
                              spreadRadius: 2,
                            ),
                          ]
                        : null,
                  ),
                  child: done
                      ? const Icon(Icons.check,
                          size: 13, color: AppColors.textOnDark)
                      : null,
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2.4,
                      color: done
                          ? AppColors.accent.withValues(alpha: 0.35)
                          : AppColors.border,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : 18, top: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        _steps[index].$2,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight:
                              done ? FontWeight.w700 : FontWeight.w500,
                          color:
                              done ? AppColors.textPrimary : AppColors.textHint,
                        ),
                      ),
                      if (caption != null) ...[
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            caption,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: AppColors.accent,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (date != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      Formatters.shortDateTime(date),
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.textHint,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Line item row ───────────────────────────────────────────────────────────

class _ItemRow extends StatelessWidget {
  const _ItemRow({required this.item, this.liveProduct});

  final OrderItem item;

  final Product? liveProduct;

  @override
  Widget build(BuildContext context) {
    final seller = liveProduct?.supplier;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 44,
              height: 44,
              child: ProductImage(
                imageUrl: item.image,
                fit: BoxFit.cover,
                errorIconSize: 18,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                    height: 1.3,
                  ),
                ),
                if (seller != null)
                  VerifiedSellerLine(
                    supplier: seller,
                    nameStyle: TextStyle(
                      fontSize: 11,
                      color: AppColors.textHint,
                      height: 1.3,
                    ),
                  ),
                const SizedBox(height: 2),
                Text(
                  '${item.quantity} × ${Formatters.myr(item.unitPrice)}',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textHint,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            Formatters.myr(item.lineTotal),
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Per-item "write review / reviewed ✓" state row ──────────────────────────

class _ReviewEntryRow extends ConsumerWidget {
  const _ReviewEntryRow({
    required this.order,
    required this.item,
    required this.onWrite,
  });

  final Order order;
  final OrderItem item;
  final VoidCallback onWrite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reviewAsync = ref.watch(orderReviewProvider((
      productId: item.productId,
      orderId: order.id,
    )));

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 38,
              height: 38,
              child: ProductImage(
                imageUrl: item.image,
                fit: BoxFit.cover,
                errorIconSize: 16,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              item.name,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: AppColors.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          reviewAsync.when(
            loading: () => const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            error: (_, __) => TextButton(
              onPressed: () => ref.invalidate(orderReviewProvider((
                productId: item.productId,
                orderId: order.id,
              ))),
              child: const Text('Retry', style: TextStyle(fontSize: 12)),
            ),
            data: (review) => review == null
                ? TextButton.icon(
                    onPressed: onWrite,
                    icon: const Icon(Icons.rate_review_outlined,
                        size: 16, color: AppColors.accent),
                    label: const Text('Write review',
                        style: TextStyle(
                            fontSize: 13, color: AppColors.accent)),
                  )
                : Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.success.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.check_circle_outline,
                            size: 13, color: AppColors.success),
                        SizedBox(width: 4),
                        Text('Reviewed ✓',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.success)),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

// ── Write-review bottom sheet ───────────────────────────────────────────────

class _ReviewSheet extends ConsumerStatefulWidget {
  const _ReviewSheet({
    required this.order,
    required this.item,
    required this.userId,
    required this.userName,
  });

  final Order order;
  final OrderItem item;
  final String userId;
  final String userName;

  @override
  ConsumerState<_ReviewSheet> createState() => _ReviewSheetState();
}

class _ReviewSheetState extends ConsumerState<_ReviewSheet> {
  static const int _minCommentLength = 10;

  int _rating = 0;
  bool _submitting = false;
  String? _commentError;
  final _commentCtrl = TextEditingController();

  @override
  void dispose() {
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting || _rating == 0) return;
    final comment = _commentCtrl.text.trim();
    if (comment.length < _minCommentLength) {
      setState(() => _commentError =
          'Please share at least $_minCommentLength characters of feedback');
      return;
    }
    setState(() {
      _commentError = null;
      _submitting = true;
    });

    try {
      final review = Review(
        id: widget.order.id,
        orderId: widget.order.id,
        userId: widget.userId,
        userName: widget.userName,
        rating: _rating,
        comment: comment,
        createdAt: DateTime.now(),
      );
      await ref
          .read(marketplaceRepositoryProvider)
          .addReview(widget.item.productId, review);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() => _submitting = false);
        showAppSnackbar(
            context,
            userMessage(e,
                fallback: 'Could not submit your review. Please try again.'),
            color: AppColors.error, duration: const Duration(seconds: 4));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: ProductImage(
                      imageUrl: widget.item.image,
                      fit: BoxFit.cover,
                      errorIconSize: 16,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    widget.item.name,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            const Text(
              'How was it?',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 1; i <= 5; i++)
                  InkWell(
                    onTap: _submitting
                        ? null
                        : () => setState(() => _rating = i),
                    borderRadius: BorderRadius.circular(24),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        i <= _rating ? Icons.star : Icons.star_border,
                        size: 34,
                        color: i <= _rating
                            ? AppColors.warning
                            : AppColors.border,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _commentCtrl,
              enabled: !_submitting,
              maxLength: 300,
              maxLines: 4,
              decoration: InputDecoration(
                hintText: 'Share what you liked (or didn’t)…',
                errorText: _commentError,
                errorMaxLines: 2,
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _submitting || _rating == 0 ? null : _submit,
                child: _submitting
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : Text(
                        _rating == 0
                            ? 'Tap the stars to rate'
                            : 'Submit review',
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Small building blocks ───────────────────────────────────────────────────

class _InvoiceRow extends StatelessWidget {
  const _InvoiceRow({required this.invoice, required this.onTap});

  final OrderInvoice invoice;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final seller = invoice.supplierName.trim().isEmpty
        ? 'Seller'
        : invoice.supplierName.trim();
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            const Icon(Icons.receipt_long_outlined,
                size: 18, color: AppColors.accent),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    seller,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    invoice.invoiceNumber,
                    style: TextStyle(
                        fontSize: 12, color: AppColors.textHint),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: AppColors.textHint),
          ],
        ),
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow(this.icon, this.label, {this.sub});

  final IconData icon;
  final String label;
  final String? sub;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: AppColors.textSecondary),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: AppColors.textPrimary,
                ),
              ),
              if (sub != null && sub!.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  sub!,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

// ── Loading skeleton ────────────────────────────────────────────────────────

class _OrderSkeleton extends StatelessWidget {
  const _OrderSkeleton();

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 60, 16, 16),
      physics: const NeverScrollableScrollPhysics(),
      children: [
        for (var i = 0; i < 4; i++) ...[
          if (i > 0) const SizedBox(height: 14),
          Container(
            height: i == 0 ? 200 : 175,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.divider),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 110,
                  height: 13,
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(5),
                  ),
                ),
                const SizedBox(height: 18),
                for (var j = 0; j < 3; j++) ...[
                  if (j > 0) const SizedBox(height: 16),
                  Row(
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        decoration: const BoxDecoration(
                          color: AppColors.divider,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Container(
                          height: 11,
                          decoration: BoxDecoration(
                            color: AppColors.divider,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}
