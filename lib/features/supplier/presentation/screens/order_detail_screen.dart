import '../../../../core/utils/pricing.dart';
import '../../../../services/notify/notify_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/router/route_names.dart';
import '../../../../core/utils/formatters.dart';
import '../../../../core/utils/user_errors.dart';
import '../../../../models/order.dart';
import '../../../../services/marketplace_api.dart';
import '../../../../shared/widgets/app_feedback.dart';
import '../../../../shared/widgets/confirm_dialog.dart';
import '../../../../shared/widgets/empty_state.dart';
import '../../../../shared/widgets/float_button.dart';
import '../../../../shared/widgets/page_heading.dart';
import '../../../../shared/widgets/price_summary.dart';
import '../../../../shared/widgets/product_image.dart';
import '../../../../shared/widgets/status_badge.dart';
import '../../../auth/presentation/providers/auth_providers.dart';
import '../../../customer/marketplace/presentation/providers/marketplace_providers.dart';
import '../providers/supplier_providers.dart';

class SupplierOrderDetailScreen extends ConsumerStatefulWidget {
  const SupplierOrderDetailScreen({super.key, required this.orderId});

  final String orderId;

  @override
  ConsumerState<SupplierOrderDetailScreen> createState() =>
      _SupplierOrderDetailScreenState();
}

class _SupplierOrderDetailScreenState
    extends ConsumerState<SupplierOrderDetailScreen> {
  bool _working = false;

  // ── Actions ────────────────────────────────────────────────────────────

  Future<void> _advance(Order order, OrderStatus next) async {
    final actionLabel = switch (next) {
      OrderStatus.confirmed => 'Confirm',
      OrderStatus.waitingCollection => 'Mark as ready for collection',
      _ => 'Mark as collected',
    };
    final confirmed = await showConfirmDialog(
      context,
      title: switch (next) {
        OrderStatus.confirmed => 'Confirm this order?',
        OrderStatus.waitingCollection =>
          'Mark this order as ready for collection?',
        _ => 'Mark this order as collected?',
      },
      message: switch (next) {
        OrderStatus.confirmed =>
          'Confirming locks in the order and tells the buyer you are '
              'fulfilling it.',
        OrderStatus.waitingCollection =>
          'This tells the buyer their items are ready for pickup at your '
              'location.',
        _ => 'Marking it collected completes the order once the buyer has '
              'picked up the items.',
      },
      confirmLabel: actionLabel,
    );
    if (!confirmed || !mounted) return;

    setState(() => _working = true);
    final repo = ref.read(marketplaceRepositoryProvider);
    try {
      await repo.updateOrderStatus(order.id, next);
      NotifyClient.instance.orderStatusChanged(order.id);
      if (mounted) {
        showAppSnackbar(
          context,
          switch (next) {
            OrderStatus.confirmed => 'Order confirmed',
            OrderStatus.waitingCollection =>
              'Items marked as ready for collection',
            _ => 'Order marked as collected',
          },
          color: AppColors.success,
          duration: const Duration(seconds: 3),
        );
      }
    } catch (e) {
      if (mounted) {
        showAppSnackbar(
            context,
            userMessage(e,
                fallback: 'Could not update the order. Please try again.'),
            isError: true,
            duration: const Duration(seconds: 4));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _issueInvoice(Order order, {required bool accepting}) async {
    final confirmed = await showConfirmDialog(
      context,
      title: accepting ? 'Accept this order?' : 'Create invoice?',
      message: accepting
          ? 'Confirming locks in the order, tells the buyer you are '
              'fulfilling it, and creates your invoice for these items in '
              'one step.'
          : 'This creates your invoice for the items you supply on this '
              'order. The order status will not change.',
      confirmLabel: accepting ? 'Accept & create invoice' : 'Create invoice',
    );
    if (!confirmed || !mounted) return;

    final supplier = ref.read(currentSupplierProvider);
    if (supplier == null) {
      if (mounted) {
        showAppSnackbar(
            context,
            accepting
                ? 'Could not accept this order. Please try again.'
                : 'Could not create the invoice. Please try again.',
            isError: true,
            duration: const Duration(seconds: 4));
      }
      return;
    }

    setState(() => _working = true);
    final repo = ref.read(marketplaceRepositoryProvider);
    try {
      final invoice = await repo.acceptOrderAndIssueInvoice(
        orderId: order.id,
        supplierId: supplier.id,
        supplierName: supplier.name,
        supplierPhone: supplier.phone,
        supplierAddress: supplier.address,
        supplierEmail: supplier.email,
      );
      NotifyClient.instance.orderStatusChanged(order.id);
      if (mounted) {
        showAppSnackbar(
            context,
            accepting ? 'Order accepted — invoice created' : 'Invoice created',
            color: AppColors.success,
            duration: const Duration(seconds: 3));
        _openInvoice(order.id, invoice.supplierId);
      }
    } catch (e) {
      if (mounted) {
        showAppSnackbar(
            context,
            userMessage(e,
                fallback: accepting
                    ? 'Could not accept this order. Please try again.'
                    : 'Could not create the invoice. Please try again.'),
            isError: true,
            duration: const Duration(seconds: 4));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  void _openInvoice(String orderId, String supplierId) {
    context.pushNamed(
      RouteNames.orderInvoice,
      pathParameters: {'orderId': orderId, 'supplierId': supplierId},
    );
  }

  Future<void> _cancel(Order order) async {
    final sharedOrder = order.resolvedSupplierIds.length > 1;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Cancel this order?',
      message: 'The buyer will be notified and product stock for every item in '
          'the order is restored automatically. This cannot be undone.'
          '${sharedOrder ? '\n\nThis order also contains items from other '
              'sellers — cancelling ends the ENTIRE order for everyone.' : ''}',
      confirmLabel: 'Cancel order',
      destructive: true,
    );
    if (!confirmed || !mounted) return;

    setState(() => _working = true);
    try {
      await MarketplaceApi().cancelOrder(order.id);
      if (mounted) {
        showAppSnackbar(context, 'Order cancelled — stock has been restored',
            color: AppColors.success, duration: const Duration(seconds: 3));
      }
    } catch (e) {
      if (mounted) {
        showAppSnackbar(
            context,
            userMessage(e,
                fallback: 'Could not cancel the order. Please try again.'),
            isError: true,
            duration: const Duration(seconds: 4));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _callBuyer(String phone) async {
    final digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) return;
    try {
      final uri = Uri(scheme: 'tel', path: digits);
      final ok = await launchUrl(uri);
      if (!ok && mounted) {
        showAppSnackbar(context, 'Could not open the dialer',
            isError: true, duration: const Duration(seconds: 3));
      }
    } catch (_) {
      if (mounted) {
        showAppSnackbar(context, 'Could not open the dialer',
            isError: true, duration: const Duration(seconds: 3));
      }
    }
  }

  // ── Build ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final supplierId = user?.uid ?? '';
    final ordersAsync = ref.watch(supplierOrdersProvider(supplierId));
    final isLoading =
        ordersAsync.isLoading && ordersAsync.valueOrNull == null;

    final order = ordersAsync.valueOrNull
        ?.where((o) => o.id == widget.orderId)
        .firstOrNull;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Stack(
        children: [
          SafeArea(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : order == null
                    ? ordersAsync.hasError
                        ? EmptyState(
                            icon: Icons.cloud_off_outlined,
                            title: 'Could not load this order',
                            subtitle: 'Check your connection and try again.',
                            actionLabel: 'Go back',
                            onAction: () =>
                                Navigator.of(context).maybePop(),
                          )
                        : EmptyState(
                            icon: Icons.receipt_long_outlined,
                            title: 'Order not found',
                            subtitle: 'It may have been removed.',
                            actionLabel: 'Go back',
                            onAction: () =>
                                Navigator.of(context).maybePop(),
                          )
                    : _body(order),
          ),
          Positioned(
            top: MediaQuery.viewPaddingOf(context).top + 8,
            left: 8,
            child: const FloatingBackButton(),
          ),
        ],
      ),
      bottomNavigationBar: order == null || order.status.isTerminal || _working
          ? null
          : _actionBar(order),
    );
  }

  Widget _body(Order order) {
    final uid = ref.read(currentUserProvider)?.uid ?? '';
    final myItems = orderItemsForSupplier(order, uid);
    final others = order.items.where((i) => i.supplierId != uid).toList();
    final myTotal = mySubtotal(order, uid);
    final invoice = order.invoiceFor(uid);

    return ListView(
      padding: EdgeInsets.fromLTRB(
          16, 60, 16, MediaQuery.paddingOf(context).bottom + 32),
      children: [
        PageHeading(title: 'Order ${order.orderNumber}'),
        const SizedBox(height: 16),
        _sectionCard(
          'Order status',
          child: _StatusTimeline(order: order),
        ),
        const SizedBox(height: 14),
        _sectionCard('Buyer', child: _buyerBlock(order)),
        const SizedBox(height: 14),
        _sectionCard(
          'Your items',
          trailing: StatusBadge.order(order.status, compact: true),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final item in myItems) _ItemRow(item: item, mine: true),
              if (others.isNotEmpty) ...[
                const SizedBox(height: 6),
                Divider(height: 1, thickness: 1, color: AppColors.divider),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    'Other sellers in this order',
                    style: GoogleFonts.poppins(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textHint,
                    ),
                  ),
                ),
                for (final item in others)
                  Opacity(opacity: 0.55, child: _ItemRow(item: item)),
              ],
              const SizedBox(height: 6),
              Divider(height: 1, thickness: 1, color: AppColors.divider),
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  children: [
                    Icon(Icons.receipt_long_outlined,
                        size: 16, color: AppColors.textSecondary),
                    const SizedBox(width: 6),
                    Text(
                      'Payment: ${order.paymentMethodLabel}',
                      style: GoogleFonts.poppins(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              SummaryLine('Your items', Formatters.myr(myTotal)),
              if (invoice != null && invoice.discountAllocated > 0)
                SummaryLine(
                  'Discount share',
                  '-${Formatters.myr(invoice.discountAllocated)}',
                  valueColor: AppColors.success,
                ),
              if (invoice != null && invoice.taxAllocated > 0) ...[
                SummaryLine('Tax collected (${taxPercentLabel(order.chargedTaxRate)})',
                    Formatters.myr(invoice.taxAllocated)),
                SummaryLine('Invoice total (incl. tax)',
                    Formatters.myr(invoice.total)),
              ],
              Divider(height: 1, thickness: 1, color: AppColors.divider),
              SummaryLine(
                'Your earnings',
                Formatters.myr(
                    myTotal - (invoice?.discountAllocated ?? 0)),
                bold: true,
                valueColor: AppColors.accent,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Order ${order.orderNumber} · ${order.id}',
          textAlign: TextAlign.center,
          style: GoogleFonts.poppins(
            fontSize: 11,
            color: AppColors.textHint,
          ),
        ),
      ],
    );
  }

  Widget _buyerBlock(Order order) {
    final phone = order.customerPhone.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.person_outline,
                  size: 20, color: AppColors.accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    order.customerName,
                    style: GoogleFonts.poppins(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    order.customerEmail,
                    style: GoogleFonts.poppins(
                      fontSize: 12,
                      color: AppColors.textHint,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (phone.isNotEmpty) ...[
          const SizedBox(height: 12),
          InkWell(
            onTap: () => _callBuyer(phone),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(Icons.phone_outlined,
                      size: 16, color: AppColors.accent),
                  const SizedBox(width: 8),
                  Text(
                    Formatters.phone(phone),
                    style: GoogleFonts.poppins(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: AppColors.accent,
                    ),
                  ),
                  const Spacer(),
                  const Icon(Icons.call_outlined,
                      size: 16, color: AppColors.accent),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.handshake_outlined,
                size: 16, color: AppColors.textSecondary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Contact the buyer to arrange collection of their items.',
                style: GoogleFonts.poppins(
                  fontSize: 13,
                  height: 1.4,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ── Timeline ───────────────────────────────────────────────────────────

  Widget _sectionCard(String title, {required Widget child, Widget? trailing}) {
    return Container(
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
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                title,
                style: GoogleFonts.poppins(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }

  Widget _actionBar(Order order) {
    final actions = <Widget>[];
    final myId = ref.read(currentUserProvider)?.uid ?? '';

    // ── Button matrix ──────────────────────────────────────────────────
    if (order.status == OrderStatus.pending) {
      actions.add(_actionButton(
        label: 'Accept & create invoice',
        filled: true,
        onTap: _working ? null : () => _issueInvoice(order, accepting: true),
      ));
    } else {
      final hasInvoice = order.invoiceFor(myId) != null;
      actions.add(_actionButton(
        label: hasInvoice ? 'View invoice' : 'Create invoice',
        filled: false,
        onTap: _working
            ? null
            : () => hasInvoice
                ? _openInvoice(order.id, myId)
                : _issueInvoice(order, accepting: false),
      ));
      final next = order.status.next;
      if (next != null) {
        actions.add(_actionButton(
          label: switch (next) {
            OrderStatus.waitingCollection => 'Mark as ready for collection',
            OrderStatus.collected => 'Mark as collected',
            _ => 'Mark as ${next.label.toLowerCase()}',
          },
          filled: true,
          onTap: _working ? null : () => _advance(order, next),
        ));
      }
    }
    if (order.status == OrderStatus.pending ||
        order.status == OrderStatus.confirmed) {
      actions.add(_actionButton(
        label: order.status == OrderStatus.pending ? 'Cancel order' : 'Cancel',
        filled: false,
        danger: true,
        onTap: _working ? null : () => _cancel(order),
      ));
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
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              for (var i = 0; i < actions.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(child: actions[i]),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _actionButton({
    required String label,
    required bool filled,
    required VoidCallback? onTap,
    bool danger = false,
  }) {
    return SizedBox(
      height: 52,
      child: filled
          ? Container(
              decoration: BoxDecoration(
                gradient: onTap != null
                    ? const LinearGradient(
                        colors: [AppColors.accent, AppColors.gradientGreen],
                      )
                    : null,
                borderRadius: BorderRadius.circular(14),
                color: onTap == null ? AppColors.border : null,
              ),
              child: ElevatedButton(
                onPressed: onTap,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.transparent,
                  shadowColor: Colors.transparent,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: Colors.transparent,
                  disabledForegroundColor: AppColors.textHint,
                  padding:
                      const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: onTap == null
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : Text(label,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 14)),
              ),
            )
          : OutlinedButton(
              onPressed: onTap,
              style: OutlinedButton.styleFrom(
                foregroundColor:
                    danger ? AppColors.error : AppColors.textPrimary,
                side: BorderSide(
                    color: danger
                        ? AppColors.error.withValues(alpha: .5)
                        : AppColors.border),
                padding:
                    const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: onTap == null
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: danger
                              ? AppColors.error
                              : AppColors.textSecondary),
                    )
                  : Text(label,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 13)),
            ),
    );
  }
}

/// ── Status timeline (Pending → Confirmed → Ready for collection → Collected) ─

class _StatusTimeline extends StatelessWidget {
  const _StatusTimeline({required this.order});

  final Order order;

  @override
  Widget build(BuildContext context) {
    if (order.status == OrderStatus.cancelled) return _cancelled();

    final currentIndex = switch (order.status) {
      OrderStatus.pending => 0,
      OrderStatus.confirmed => 1,
      OrderStatus.waitingCollection => 2,
      _ => 3,
    };
    const steps = [
      (OrderStatus.pending, 'Pending', 'Order received'),
      (OrderStatus.confirmed, 'Confirmed', 'Fulfilment started'),
      (OrderStatus.waitingCollection, 'Ready for collection', 'Ready for pickup'),
      (OrderStatus.collected, 'Collected', 'Picked up — order complete'),
    ];
    return Column(
      children: [
        for (var i = 0; i < steps.length; i++)
          _stepRow(
            index: i,
            total: steps.length,
            status: steps[i].$1,
            isCurrent: i == currentIndex,
            isDone: i < currentIndex,
            caption: _stepCaption(i, steps[i].$1, currentIndex),
          ),
      ],
    );
  }

  String? _stepCaption(int index, OrderStatus status, int currentIndex) {
    if (index > currentIndex) return null;
    final when = index == 0
        ? (order.statusHistory[status.name] ?? order.createdAt)
        : order.statusHistory[status.name];
    if (when == null) return null;
    final verb = index == 0 ? 'Placed' : 'Reached';
    return '$verb ${Formatters.shortDateTime(when)}';
  }

  Widget _cancelled() {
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
          Icon(Icons.cancel_outlined, color: AppColors.error, size: 26),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Order cancelled',
                  style: GoogleFonts.poppins(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.error,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  order.statusHistory[OrderStatus.cancelled.name] != null
                      ? 'Cancelled ${Formatters.shortDateTime(order.statusHistory[OrderStatus.cancelled.name]!)}'
                      : 'Placed ${Formatters.shortDateTime(order.createdAt)}',
                  style: GoogleFonts.poppins(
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

  Widget _stepRow({
    required int index,
    required int total,
    required OrderStatus status,
    required bool isCurrent,
    required bool isDone,
    required String? caption,
  }) {
    final lineColor = (isDone || isCurrent)
        ? AppColors.accent.withValues(alpha: 0.35)
        : AppColors.border;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 26,
            child: Column(
              children: [
                _dot(isDone: isDone, isCurrent: isCurrent),
                if (index < total - 1)
                  Expanded(
                    child: Container(width: 2.4, color: lineColor),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(
                bottom: index < total - 1 ? 18 : 0,
                top: index == 0 ? 2 : 0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        status.label,
                        style: GoogleFonts.poppins(
                          fontSize: 14,
                          fontWeight: isCurrent
                              ? FontWeight.w700
                              : FontWeight.w600,
                          color: isCurrent
                              ? AppColors.accent
                              : isDone
                                  ? AppColors.textPrimary
                                  : AppColors.textHint,
                        ),
                      ),
                      if (isCurrent) ...[
                        const SizedBox(width: 8),
                        _PillPending(status: status),
                      ],
                    ],
                  ),
                  if (caption != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      caption,
                      style: GoogleFonts.poppins(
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

  Widget _dot({required bool isDone, required bool isCurrent}) {
    final Color bg;
    final Color borderColor;
    final Widget child;
    if (isDone || isCurrent) {
      bg = AppColors.accent;
      borderColor = AppColors.accent;
      child = Icon(Icons.check, size: 14, color: AppColors.textOnDark);
    } else {
      bg = AppColors.surface;
      borderColor = AppColors.border;
      child = const SizedBox.shrink();
    }
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
        border: Border.all(color: borderColor, width: 2),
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
      child: Center(child: child),
    );
  }
}

class _PillPending extends StatelessWidget {
  const _PillPending({required this.status});

  final OrderStatus status;

  @override
  Widget build(BuildContext context) {
    final label = switch (status) {
      OrderStatus.pending => 'Action needed',
      OrderStatus.confirmed => 'In progress',
      OrderStatus.waitingCollection => 'Awaiting pickup',
      _ => '',
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: GoogleFonts.poppins(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: AppColors.accent,
        ),
      ),
    );
  }
}

/// ── Line item row ───────────────────────────────────────────────────────

class _ItemRow extends StatelessWidget {
  const _ItemRow({required this.item, this.mine = false});

  final OrderItem item;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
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
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.name,
                        style: GoogleFonts.poppins(
                          fontSize: 13,
                          fontWeight: mine
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    if (mine) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.accent.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'Your item',
                          style: GoogleFonts.poppins(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${item.quantity} × ${Formatters.myr(item.unitPrice)}',
                  style: GoogleFonts.poppins(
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
            style: GoogleFonts.poppins(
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
