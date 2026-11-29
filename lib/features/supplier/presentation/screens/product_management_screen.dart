import '../../../../services/notify/notify_client.dart';
import 'package:flutter/material.dart' hide SearchBar;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/router/route_names.dart';
import '../../../../core/utils/formatters.dart';
import '../../../../core/utils/user_errors.dart';
import '../../../../models/product.dart';
import '../../../../services/model_generation/generation_decider.dart';
import '../../../../services/model_generation/model_generation_trigger.dart';
import '../../../../services/verification/verification_application_model.dart';
import '../../../../services/invoice/record_export.dart';
import '../../../../shared/widgets/app_feedback.dart';
import '../../../../shared/widgets/confirm_dialog.dart';
import '../../../../shared/widgets/empty_state.dart';
import '../../../../shared/widgets/filter_chip_bar.dart';
import '../../../../shared/widgets/floating_nav_bar.dart' show kFloatingNavBarClearance;
import '../../../../shared/widgets/page_heading.dart';
import '../../../../shared/widgets/product_image.dart';
import '../../../../shared/widgets/quantity_stepper.dart';
import '../../../../shared/widgets/search_bar.dart';
import '../../../../shared/widgets/stat_card.dart';
import '../../../auth/presentation/providers/auth_providers.dart';
import '../../../customer/marketplace/presentation/providers/marketplace_providers.dart';
import '../providers/supplier_providers.dart';

class ProductManagementScreen extends ConsumerStatefulWidget {
  const ProductManagementScreen({super.key});

  @override
  ConsumerState<ProductManagementScreen> createState() =>
      _ProductManagementScreenState();
}

enum _ProductFilter { all, active, paused, lowStock }

enum _OverflowAction { regenerate3D }

class _ProductManagementScreenState
    extends ConsumerState<ProductManagementScreen> {
  String _query = '';
  _ProductFilter _filter = _ProductFilter.all;

  final Map<String, bool> _activeOverride = {};

  final Set<String> _busy = {};

  // ── Navigation ─────────────────────────────────────────────────────────

  void _goNew() {
    final user = ref.read(currentUserProvider);
    final application =
        ref.read(myVerificationApplicationProvider).valueOrNull;
    final status = user == null
        ? 'none'
        : resolveVerificationStatus(user.verificationStatus, application);
    if (status == 'verified') {
      context.pushNamed(RouteNames.supplierProductNew);
      return;
    }
    showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Verify your IC first'),
        content: Text(switch (status) {
          'pending' =>
            'Your IC is being reviewed. You can list products once an admin approves it.',
          'rejected' =>
            'Your IC was not approved. Submit it again to start listing products.',
          'reupload' =>
            'The admin asked you to upload your IC again. Send new photos to start listing products.',
          _ =>
            'Upload the front and back of your IC. You can list products once an admin approves it.',
        }),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Not now'),
          ),
          if (status != 'pending')
            FilledButton(
              onPressed: () {
                Navigator.pop(dialog);
                context.pushNamed(RouteNames.supplierVerification);
              },
              child: const Text('Upload IC'),
            ),
        ],
      ),
    );
  }

  void _goEdit(Product p) => context.pushNamed(
        RouteNames.supplierProductEdit,
        pathParameters: {'id': p.id},
      );

  // ── Actions ────────────────────────────────────────────────────────────

  Future<void> _toggleActive(Product p, bool next) async {
    if (_busy.contains(p.id)) return;
    setState(() {
      _busy.add(p.id);
      _activeOverride[p.id] = next;
    });
    final repo = ref.read(marketplaceRepositoryProvider);
    try {
      await repo.setProductActive(p.id, next);
      if (mounted) {
        setState(() => _activeOverride.remove(p.id));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _activeOverride.remove(p.id));
      showAppSnackbar(
        context,
        userMessage(e,
            fallback:
                '${next ? 'Could not activate' : 'Could not pause'} "${p.name}". Please try again.'),
        isError: true,
        duration: const Duration(seconds: 4),
      );
    } finally {
      if (mounted) setState(() => _busy.remove(p.id));
    }
  }

  Future<void> _editStock(Product p) async {
    if (_busy.contains(p.id)) return;
    var stock = p.stock;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            backgroundColor: AppColors.surface,
            title: Text(
              'Edit stock',
              style: GoogleFonts.poppins(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.name,
                  style: GoogleFonts.poppins(
                    fontSize: 13,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Icon(Icons.inventory_2_outlined,
                        size: 18, color: AppColors.textSecondary),
                    const SizedBox(width: 8),
                    Text(
                      'Units available',
                      style: GoogleFonts.poppins(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const Spacer(),
                    QuantityStepper(
                      value: stock,
                      min: 0,
                      max: 9999,
                      onChanged: (v) => setDialogState(() => stock = v),
                    ),
                  ],
                ),
              ],
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              ConfirmDialogActions(
                confirmLabel: 'Save',
                onCancel: () => Navigator.pop(ctx, false),
                onConfirm: () => Navigator.pop(ctx, true),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true || stock == p.stock || !mounted) return;
    await _saveStock(p, stock);
  }

  Future<void> _saveStock(Product p, int stock) async {
    setState(() => _busy.add(p.id));
    final repo = ref.read(marketplaceRepositoryProvider);
    try {
      await repo.updateProduct(p.copyWith(stock: stock),
          originalStock: p.stock);
      if (mounted) {
        showAppSnackbar(context, 'Stock updated to $stock units for "${p.name}"',
            color: AppColors.success, duration: const Duration(seconds: 3));
      }
    } catch (e) {
      if (mounted) {
        showAppSnackbar(
            context,
            userMessage(e,
                fallback:
                    'Could not update stock for "${p.name}". Please try again.'),
            isError: true,
            duration: const Duration(seconds: 4));
      }
    } finally {
      if (mounted) setState(() => _busy.remove(p.id));
    }
  }

  Future<void> _delete(Product p) async {
    final confirmed = await showConfirmDialog(
      context,
      title: 'Delete ${p.name}?',
      message:
          'This will remove the product from the marketplace permanently. '
          'This cannot be undone.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy.add(p.id));
    final repo = ref.read(marketplaceRepositoryProvider);
    try {
      await repo.deleteProduct(p.id);
      NotifyClient.instance
          .audit('product.delete', targetType: 'product', targetId: p.id);
      if (mounted) {
        showAppSnackbar(context, '"${p.name}" was deleted',
            color: AppColors.success, duration: const Duration(seconds: 3));
      }
    } catch (e) {
      if (mounted) {
        showAppSnackbar(
            context,
            userMessage(e,
                fallback:
                    'Could not delete "${p.name}". Please try again.'),
            isError: true,
            duration: const Duration(seconds: 4));
      }
    } finally {
      if (mounted) setState(() => _busy.remove(p.id));
    }
  }

  void _retry3D(Product p) => _run3DGeneration(p, force: true);

  void _regenerate3D(Product p) => _run3DGeneration(p, force: true);

  void _run3DGeneration(Product p, {required bool force}) {
    final decision = kickOffProduct3DGeneration(p, force: force);
    if (!mounted) return;
    switch (decision.action) {
      case GenerationAction.submitNewTripo:
      case GenerationAction.stampProcedural:
        showAppSnackbar(
          context,
          decision.message.isEmpty
              ? 'Starting 3D generation for "${p.name}"…'
              : decision.message,
          color: AppColors.warning,
          duration: const Duration(seconds: 3),
        );
        break;
      case GenerationAction.pollExistingTask:
        showAppSnackbar(
          context,
          decision.message.isEmpty
              ? 'Continuing the running AI task for "${p.name}"…'
              : decision.message,
          color: AppColors.warning,
          duration: const Duration(seconds: 3),
        );
        break;
      case GenerationAction.none:
        showAppSnackbar(
          context,
          decision.message.isEmpty
              ? 'No 3D model change needed for "${p.name}".'
              : decision.message,
          color: AppColors.success,
          duration: const Duration(seconds: 4),
        );
        break;
      case GenerationAction.markFailed:
      case GenerationAction.markNoModel:
        showAppSnackbar(
          context,
          decision.message,
          color: AppColors.error,
          duration: const Duration(seconds: 4),
        );
        break;
    }
  }

  // ── Data derivation ────────────────────────────────────────────────────

  List<Product> _visible(List<Product> mine) {
    final query = _query.trim().toLowerCase();
    return mine.where((p) {
      if (query.isNotEmpty && !p.name.toLowerCase().contains(query)) {
        return false;
      }
      final override = _activeOverride[p.id];
      final isActive = override ?? p.isActive;
      return switch (_filter) {
        _ProductFilter.all => true,
        _ProductFilter.active => isActive,
        _ProductFilter.paused => !isActive,
        _ProductFilter.lowStock => p.stock > 0 && p.stock < 5,
      };
    }).toList();
  }

  // ── Build ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(currentUserProvider);
    final supplierId = user?.uid ?? '';
    final productsAsync = ref.watch(marketplaceProductsProvider);
    final isLoading =
        productsAsync.isLoading && productsAsync.valueOrNull == null;

    final all = productsAsync.valueOrNull ?? const <Product>[];
    final mine =
        supplierId.isEmpty ? <Product>[] : productsOfSupplier(all, supplierId);
    final activeCount =
        mine.where((p) => _activeOverride[p.id] ?? p.isActive).length;
    final lowCount = lowStockProducts(mine, supplierId).length;
    final visible = _visible(mine);

    final Widget body;
    if (isLoading) {
      body = const _ProductsSkeletonList();
    } else if (user == null) {
      body = _scrollableState(const EmptyState(
        icon: Icons.person_outline,
        title: 'Not signed in',
        subtitle: 'Sign in to manage your products.',
      ));
    } else if (productsAsync.hasError && all.isEmpty) {
      body = _scrollableState(EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load products',
        subtitle: 'Check your connection and try again.',
        actionLabel: 'Retry',
        onAction: _refresh,
      ));
    } else {
      body = _content(
        mine.length,
        activeCount,
        lowCount,
        visible,
        mine,
        marketplaceCount: all.length,
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      floatingActionButton: Padding(
        padding: const EdgeInsets.only(bottom: kFloatingNavBarClearance),
        child: FloatingActionButton(
          onPressed: _goNew,
          backgroundColor: AppColors.accent,
          child: const Icon(Icons.add, color: Colors.white),
        ),
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _refresh,
          color: AppColors.accent,
          child: body,
        ),
      ),
    );
  }

  Future<void> _refresh() async {
    try {
      final _ = await ref.refresh(marketplaceProductsProvider.future);
    } catch (_) {
    }
  }

  Widget _content(
      int total, int active, int low, List<Product> visible, List<Product> allMine,
      {int marketplaceCount = 0}) {
    final Widget emptyListArea = total == 0
        ? EmptyState(
            icon: Icons.storefront_outlined,
            title: 'No products yet',
            subtitle: marketplaceCount == 0
                ? 'Post your first product and it will appear in the '
                    'marketplace right away.'
                : 'The marketplace has $marketplaceCount product${marketplaceCount == 1 ? '' : 's'}, '
                    'but none of them belong to this account. Products only '
                    'appear here after you post them.',
            actionLabel: 'Add your first product',
            onAction: _goNew,
          )
        : Padding(
            padding: const EdgeInsets.only(top: 32),
            child: Column(
              children: [
                Icon(Icons.filter_list_off,
                    size: 48, color: AppColors.textHint),
                const SizedBox(height: 12),
                Text(
                  'No products match this filter',
                  style: GoogleFonts.poppins(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Try a different filter or clear to see all products.',
                  style: GoogleFonts.poppins(
                    fontSize: 12,
                    color: AppColors.textHint,
                  ),
                ),
                const SizedBox(height: 16),
                TextButton.icon(
                  onPressed: () => setState(() {
                    _query = '';
                    _filter = _ProductFilter.all;
                  }),
                  icon: const Icon(Icons.clear_all, size: 16),
                  label: const Text('Clear filters'),
                ),
              ],
            ),
          );
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
          16, 16, 16, MediaQuery.paddingOf(context).bottom + 24),
      children: [
        PageHeading(
          title: 'Products',
          actions: [
            Container(
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [AppColors.accent, AppColors.gradientGreen],
                ),
                borderRadius: BorderRadius.circular(10),
              ),
              child: ElevatedButton.icon(
                onPressed: _goNew,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.transparent,
                  shadowColor: Colors.transparent,
                  foregroundColor: Colors.white,
                  minimumSize: Size.zero,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add product',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        exportProducts(allMine),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: StatCard(
                icon: Icons.inventory_2_outlined,
                label: 'Total products',
                value: '$total',
                gradient: const [AppColors.primary, AppColors.primaryLight],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: StatCard(
                icon: Icons.visibility_outlined,
                label: 'Active',
                value: '$active',
                gradient: const [AppColors.accent, AppColors.gradientGreen],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: StatCard(
                icon: Icons.priority_high_outlined,
                label: 'Low stock',
                value: '$low',
                gradient: const [AppColors.warning, AppColors.gradientOrange],
                onTap: low > 0
                    ? () => setState(() => _filter = _ProductFilter.lowStock)
                    : null,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        SearchBar(
          hintText: 'Search your products…',
          onChanged: (q) => setState(() => _query = q),
        ),
        const SizedBox(height: 12),
        FilterChipBar<_ProductFilter>(
          prefixIcon: Padding(
            padding: EdgeInsets.only(left: 4),
            child: Icon(Icons.tune,
                size: 16, color: AppColors.textSecondary),
          ),
          options: _ProductFilter.values,
          selected: _filter,
          labelBuilder: (f) => switch (f) {
            _ProductFilter.all => 'All',
            _ProductFilter.active => 'Active',
            _ProductFilter.paused => 'Paused',
            _ProductFilter.lowStock => 'Low stock',
          },
          onSelected: (f) => setState(() => _filter = f),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 2),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${visible.length} of $total products',
                  style: GoogleFonts.poppins(
                    fontSize: 12,
                    color: AppColors.textHint,
                  ),
                ),
              ),
              TextButton.icon(
                key: const Key('bulk-upload'),
                onPressed: () =>
                    context.push('/supplier/products/bulk-upload'),
                icon: const Icon(Icons.upload_file_outlined, size: 18),
                label: const Text('Bulk upload'),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.accent,
                  textStyle: GoogleFonts.poppins(
                      fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
        if (visible.isEmpty)
          emptyListArea
        else
          ...visible.map((p) => _ProductTile(
                product: p,
                overrideActive: _activeOverride[p.id],
                busy: _busy.contains(p.id),
                onOpen: () => _goEdit(p),
                onToggleActive: (next) => _toggleActive(p, next),
                onEditStock: () => _editStock(p),
                onRetry3D: () => _retry3D(p),
                onRegenerate3D: () => _regenerate3D(p),
                onDelete: () => _delete(p),
              )),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _scrollableState(Widget child) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: child,
        ),
      ),
    );
  }
}

/// ── Product row ─────────────────────────────────────────────────────────

class _ProductTile extends StatelessWidget {
  const _ProductTile({
    required this.product,
    required this.overrideActive,
    required this.busy,
    required this.onOpen,
    required this.onToggleActive,
    required this.onEditStock,
    required this.onRetry3D,
    required this.onRegenerate3D,
    required this.onDelete,
  });

  final Product product;
  final bool? overrideActive;
  final bool busy;
  final VoidCallback onOpen;
  final ValueChanged<bool> onToggleActive;
  final VoidCallback onEditStock;

  final VoidCallback onRetry3D;

  final VoidCallback onRegenerate3D;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final isActive = overrideActive ?? product.isActive;
    return Container(
      margin: const EdgeInsets.only(top: 10),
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
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: 60,
                    height: 60,
                    child: ProductImage(
                      imageUrl: product.resolvedImages.isNotEmpty
                          ? product.resolvedImages.first
                          : '',
                      fit: BoxFit.cover,
                      errorIconSize: 20,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: InkWell(
                    onTap: busy ? null : onOpen,
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            product.name,
                            style: GoogleFonts.poppins(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Flexible(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    Formatters.myr(product.price),
                                    style: GoogleFonts.poppins(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.accent,
                                    ),
                                  ),
                                ),
                              ),
                              if (product.discountPercent != null) ...[
                                const SizedBox(width: 6),
                                _Pill(
                                  label: '-${product.discountPercent}%',
                                  color: AppColors.error,
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 4,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _stockPill(product),
                              InkWell(
                                onTap: busy ? null : onEditStock,
                                borderRadius: BorderRadius.circular(10),
                                child: Padding(
                                  padding: const EdgeInsets.all(3),
                                  child: Icon(
                                    Icons.mode_edit_outline,
                                    size: 13,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          _arStatusRow(product),
                          _photoFlagRow(product),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Switch(
                  value: isActive,
                  onChanged: busy ? null : onToggleActive,
                  activeTrackColor: AppColors.accentLight,
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: AppColors.divider),
          Row(
            children: [
              Flexible(
                flex: 3,
                child: _RowAction(
                  icon: Icons.edit_outlined,
                  label: 'Edit',
                  color: AppColors.textSecondary,
                  onTap: busy ? null : onOpen,
                ),
              ),
              Flexible(
                flex: 3,
                child: _RowAction(
                  icon: Icons.inventory_2_outlined,
                  label: 'Stock',
                  color: AppColors.textSecondary,
                  onTap: busy ? null : onEditStock,
                ),
              ),
              const Spacer(flex: 1),
              if (product.ar3d?.isReady ?? false)
                PopupMenuButton<_OverflowAction>(
                  tooltip: 'More actions',
                  icon: Icon(Icons.more_horiz,
                      size: 20, color: AppColors.textSecondary),
                  splashRadius: 20,
                  onSelected: (action) {
                    switch (action) {
                      case _OverflowAction.regenerate3D:
                        onRegenerate3D();
                    }
                  },
                  itemBuilder: (ctx) => const [
                    PopupMenuItem(
                      value: _OverflowAction.regenerate3D,
                      child: Row(
                        children: [
                          Icon(Icons.view_in_ar_outlined,
                              size: 18, color: AppColors.secondaryAccent),
                          SizedBox(width: 8),
                          Text('Regenerate 3D'),
                        ],
                      ),
                    ),
                  ],
                ),
              Flexible(
                flex: 3,
                child: _RowAction(
                  icon: Icons.delete_outline,
                  label: 'Delete',
                  color: busy ? AppColors.textHint : AppColors.error,
                  onTap: busy ? null : onDelete,
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
        ],
      ),
    );
  }

  // The upload-time photo check flagged this listing: tell the seller why
  // and what to do (buyers see a notice on the product page meanwhile).
  Widget _photoFlagRow(Product p) {
    final v = p.vision;
    if (v == null || !v.photoFlagOpen) return const SizedBox.shrink();
    return Container(
      key: Key('photo-flag-${p.id}'),
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.report_gmailerrorred_outlined,
                  size: 14, color: AppColors.warning),
              const SizedBox(width: 4),
              Text('Photo flagged',
                  style: GoogleFonts.poppins(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.warning)),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '${v.mismatchReason.isEmpty ? 'The photo may not match this listing.' : v.mismatchReason} '
            'Buyers see a notice until it is fixed — edit the photo or details.',
            style: GoogleFonts.poppins(
                fontSize: 11, height: 1.35, color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _arStatusRow(Product p) {
    final ar3d = p.ar3d;
    if (ar3d == null) return const SizedBox.shrink();
    final String label;
    final Color color;
    VoidCallback? onTap;
    switch (ar3d.status) {
      case 'ready':
        label = '3D ready · AR available';
        color = AppColors.success;
      case 'generating':
        label = '3D generating…';
        color = AppColors.warning;
      case 'failed':
        label = '3D failed · No AR';
        color = AppColors.error;
        onTap = busy ? null : onRetry3D;
      default:
        return const SizedBox.shrink();
    }
    final pill = _Pill(label: label, color: color);
    final padded = Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          pill,
          if (ar3d.status == 'failed') ...[
            const SizedBox(height: 3),
            Text(
              'Customers won\'t see AR for this product. '
              'Check dimensions (W×H×D) and product photo, then retry.',
              style: GoogleFonts.poppins(
                fontSize: 11,
                color: AppColors.textHint,
                height: 1.3,
              ),
            ),
          ],
        ],
      ),
    );
    if (onTap == null) return padded;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Semantics(
        button: true,
        label: 'Retry 3D generation',
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              pill,
              if (ar3d.status == 'failed') ...[
                const SizedBox(height: 3),
                Text(
                  'Customers won\'t see AR for this product. '
                  'Check dimensions (W×H×D) and product photo, then retry.',
                  style: GoogleFonts.poppins(
                    fontSize: 11,
                    color: AppColors.textHint,
                    height: 1.3,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _stockPill(Product p) {
    if (p.isOutOfStock) {
      return _Pill(label: 'Out of stock', color: AppColors.error);
    }
    if (p.isLowStock) {
      return _Pill(label: 'Low · ${p.stock} left', color: AppColors.warning);
    }
    return _Pill(label: 'In stock · ${p.stock}', color: AppColors.success);
  }

}

class _Pill extends StatelessWidget {
  const _Pill({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: GoogleFonts.poppins(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _RowAction extends StatelessWidget {
  const _RowAction({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15,
                color: enabled ? color : AppColors.textHint),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                style: GoogleFonts.poppins(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: enabled ? color : AppColors.textHint,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// ── Loading skeleton rows ───────────────────────────────────────────────

class _ProductsSkeletonList extends StatelessWidget {
  const _ProductsSkeletonList();

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      itemCount: 6,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, __) => Container(
        height: 104,
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.divider),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.02),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                color: AppColors.divider,
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    height: 12,
                    width: 160,
                    decoration: BoxDecoration(
                      color: AppColors.divider,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    height: 14,
                    width: 90,
                    decoration: BoxDecoration(
                      color: AppColors.divider,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    height: 10,
                    width: 70,
                    decoration: BoxDecoration(
                      color: AppColors.divider,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
