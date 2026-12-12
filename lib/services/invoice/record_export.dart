import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../../core/constants/app_colors.dart';
import '../../core/utils/formatters.dart';
import '../../models/order.dart';
import '../../models/product.dart';
import '../../models/quote_request.dart';
import '../../models/room_design.dart';
import '../../shared/widgets/app_feedback.dart';
import 'floor_plan_pdf.dart';
import 'pdf_kit.dart';

enum ExportFormat { pdf, csv }

String encodeCsv(List<List<Object?>> rows) {
  String field(Object? value) {
    var s = value?.toString() ?? '';
    if (value is String && RegExp(r'^\s*[=+@-]|^[\t\r\n]').hasMatch(s)) s = "'$s";
    return '"${s.replaceAll('"', '""')}"';
  }

  return rows.map((row) => row.map(field).join(',')).join('\r\n');
}

String _date(DateTime? d) => d == null ? '' : Formatters.shortDateTime(d);
String _rm(int v) => (v).toStringAsFixed(2);

class ExportSpec<T> {
  const ExportSpec({
    required this.title,
    required this.fileName,
    required this.label,
    required this.csv,
    required this.pdf,
  });

  final String title;
  final String fileName;
  final String Function(T) label;
  final List<List<Object?>> Function(List<T>) csv;
  final Future<Uint8List> Function(List<T>) pdf;

  Future<Uint8List> bytes(List<T> records, ExportFormat f) async => f == ExportFormat.csv
      ? Uint8List.fromList(utf8.encode('﻿${encodeCsv(csv(records))}'))
      : pdf(records);
}

// ── Transactions ──

// A seller's copy never lists orders that hold none of their items.
List<Order> _withShare(List<Order> orders, String? supplierId) => supplierId == null
    ? orders
    : [for (final o in orders) if (o.items.any((i) => i.supplierId == supplierId)) o];

List<List<Object?>> transactionCsv(List<Order> orders, {String? supplierId}) => [
      [
        'Order', 'Placed', 'Order status', 'Payment status', 'Paid at', 'Payment method', 'Payment reference',
        'Customer', 'Email', 'Phone', 'Product ID', 'Product', 'Quantity', 'Unit price (RM)', 'Line total (RM)',
        supplierId == null ? 'Order subtotal (RM)' : 'Your subtotal (RM)',
        supplierId == null ? 'Discount (RM)' : 'Discount share (RM)',
        supplierId == null ? 'Tax (RM)' : 'Tax share (RM)',
        supplierId == null ? 'Order total (RM)' : 'Your total (RM)',
        'Refund (RM)',
      ],
      for (final o in _withShare(orders, supplierId))
        for (final (items, sub, disc, tax, total) in [_share(o, supplierId)])
          for (final i in items)
            [
              o.orderNumber, _date(o.createdAt), o.status.label, o.paymentStatus.label, _date(o.paidAt),
              o.paymentMethodLabel, o.paymentIntentId, o.customerName, o.customerEmail, o.customerPhone,
              i.productId, i.name, i.quantity, _rm(i.unitPrice), _rm(i.lineTotal),
              _rm(sub), _rm(disc), _rm(tax), _rm(total), _refundShare(o, total) == 0 ? '' : _rm(_refundShare(o, total)),
            ],
    ];

// A seller's copy carries its pro-rata slice of a refund, never the whole
// order's refund.
int _refundShare(Order o, int shareTotal) {
  final refund = (o.refundAmount ??
      (o.paymentStatus == PaymentStatus.refunded ? o.total : 0)).clamp(0, o.total);
  if (refund <= 0 || o.total <= 0) return 0;
  if (shareTotal >= o.total) return refund;
  return (refund * shareTotal / o.total).round().clamp(0, shareTotal);
}

(List<OrderItem>, int, int, int, int) _share(Order o, String? supplierId) {
  if (supplierId == null) return (o.items, o.subtotal, o.discount, o.tax, o.total);
  final inv = OrderInvoice.issue(order: o, supplierId: supplierId, supplierName: '', invoiceNumber: '');
  return (inv.items, inv.subtotal, inv.discountAllocated, inv.taxAllocated, inv.total);
}

Future<Uint8List> transactionPdf(List<Order> orders, {String? supplierId}) async {
  orders = _withShare(orders, supplierId);
  final kit = await PdfKit.load();
  final images = await PdfKit.images(orders.expand((o) => o.items.map((i) => i.image)));
  final shares = [for (final o in orders) _share(o, supplierId)];
  var received = 0, awaiting = 0, refunded = 0;
  for (var k = 0; k < orders.length; k++) {
    final o = orders[k];
    final total = shares[k].$5;
    final refund = _refundShare(o, total);
    switch (o.paymentStatus) {
      case PaymentStatus.paid:
        received += total - refund;
        refunded += refund;
      case PaymentStatus.refunded:
        received += total - refund;
        refunded += refund;
      case PaymentStatus.unpaid || PaymentStatus.failed:
        awaiting += total;
    }
  }
  final doc = pw.Document(title: 'Transaction records', author: 'Intellar');
  doc.addPage(pw.MultiPage(
    pageTheme: kit.page(),
    footer: (c) => kit.footer(c, 'Transaction records  |  exported ${Formatters.shortDateTime(DateTime.now())}'),
    build: (_) => [
      kit.header(
        title: orders.length == 1 ? 'Transaction ${orders.first.orderNumber}' : 'Transaction Records',
        subtitle: supplierId == null ? 'Orders and payments' : 'Your share of each order',
        meta: [('Records', '${orders.length}'), ('Exported', Formatters.shortDate(DateTime.now()))],
      ),
      kit.stats([
        (supplierId == null ? 'Received (net)' : 'Your net sales', Formatters.myr(received)),
        ('Orders', '${orders.length}'),
        ('Awaiting payment', Formatters.myr(awaiting)),
        ('Refunded', Formatters.myr(refunded)),
      ]),
      for (var k = 0; k < orders.length; k++) ...[
        pw.SizedBox(height: 14),
        _orderBlock(kit, orders[k], shares[k], images),
      ],
    ],
  ));
  return doc.save();
}

pw.Widget _orderBlock(PdfKit kit, Order o, (List<OrderItem>, int, int, int, int) share,
    Map<String, pw.ImageProvider> images) {
  final (items, sub, disc, tax, total) = share;
  final statusColor = switch (o.paymentStatus) {
    PaymentStatus.paid => PdfKit.accent,
    PaymentStatus.refunded => PdfKit.danger,
    _ => PdfKit.muted,
  };
  return pw.Container(
    decoration: pw.BoxDecoration(
      border: pw.Border.all(color: PdfKit.line),
      borderRadius: pw.BorderRadius.circular(8),
    ),
    padding: const pw.EdgeInsets.all(10),
    child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      pw.Row(children: [
        pw.Expanded(
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            pw.Text(kit.t(Formatters.formatOrderNumber(o.orderNumber)), style: kit.s(11, bold: true)),
            pw.Text(kit.t('${_date(o.createdAt)}  |  ${o.customerName}  |  ${o.paymentMethodLabel}'),
                style: kit.s(8, color: PdfKit.muted)),
          ]),
        ),
        kit.badge(o.paymentStatus.label, color: statusColor),
        pw.SizedBox(width: 6),
        kit.badge(o.status.label,
            color: o.status == OrderStatus.cancelled ? PdfKit.danger : PdfKit.accent),
        pw.SizedBox(width: 10),
        pw.Text(kit.t(Formatters.myr(total)), style: kit.s(12, bold: true)),
      ]),
      pw.SizedBox(height: 8),
      kit.table(
        headers: ['Product', 'Qty', 'Unit price', 'Amount'],
        flex: [6, 1, 2, 2],
        right: {1, 2, 3},
        images: [for (final i in items) images[i.image]],
        rows: [
          for (final i in items)
            [i.name, '${i.quantity}', Formatters.myr(i.unitPrice), Formatters.myr(i.lineTotal)]
        ],
      ),
      pw.SizedBox(height: 6),
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.end, children: [
        pw.Text(
          kit.t('Subtotal ${Formatters.myr(sub)}'
              '${disc > 0 ? '   Discount -${Formatters.myr(disc)}' : ''}'
              '   Tax ${Formatters.myr(tax)}'
              '${_refundShare(o, total) > 0 ? '   Refunded ${Formatters.myr(_refundShare(o, total))}' : ''}'
              '${o.paymentIntentId.isNotEmpty ? '   Ref ${o.paymentIntentId}' : ''}'),
          style: kit.s(7.5, color: PdfKit.muted),
        ),
      ]),
    ]),
  );
}

// Same words the order page uses, so a cancelled paid order never reads "paid".
String _orderState(Order o) => o.status == OrderStatus.cancelled
    ? 'Cancelled, ${switch (o.paymentStatus) {
        PaymentStatus.refunded => 'refunded',
        PaymentStatus.paid => 'refund on its way',
        _ => 'nothing charged',
      }}'
    : '${o.status.label}, ${o.paymentStatus.label.toLowerCase()}';

ExportSpec<Order> transactionSpec({String? supplierId}) => ExportSpec<Order>(
      title: 'transactions',
      fileName: 'Transactions',
      label: (o) => '${o.orderNumber}  |  ${_orderState(o)}  |  ${Formatters.myr(o.total)}',
      csv: (l) => transactionCsv(l, supplierId: supplierId),
      pdf: (l) => transactionPdf(l, supplierId: supplierId),
    );

List<List<Object?>> transactionRows(Order order) => transactionCsv([order]);

// ── Quotes ──

typedef QuoteSeller = ({String name, String phone, String email});

String _quoteStatus(QuoteRequest q, {required bool buyerCopy}) =>
    q.isContacted ? 'Contacted' : (buyerCopy ? 'Sent' : 'Pending');

List<List<Object?>> quoteCsv(List<QuoteRequest> quotes, {QuoteSeller? Function(QuoteRequest)? sellerOf}) => [
      [
        'Request', 'Submitted', 'Status', 'Contacted', 'Product ID', 'Product', 'Quantity',
        if (sellerOf != null) ...['Seller', 'Seller phone', 'Seller email'],
        'Buyer', 'Email', 'Phone', 'Note',
      ],
      for (final q in quotes)
        [
          q.id, _date(q.createdAt), _quoteStatus(q, buyerCopy: sellerOf != null), _date(q.contactedAt),
          q.productId, q.productName, q.quantity,
          if (sellerOf != null)
            for (final s in [sellerOf(q)]) ...[s?.name ?? '', s?.phone ?? '', s?.email ?? ''],
          q.customerName, q.customerEmail, q.customerPhone, q.note,
        ],
    ];

List<List<Object?>> quoteRows(QuoteRequest q) => quoteCsv([q]);

Future<Uint8List> quotePdf(List<QuoteRequest> quotes, {QuoteSeller? Function(QuoteRequest)? sellerOf}) async {
  final buyerCopy = sellerOf != null;
  final kit = await PdfKit.load();
  final images = await PdfKit.images(quotes.map((q) => q.productImage ?? ''));
  final contacted = quotes.where((q) => q.isContacted).length;
  final doc = pw.Document(title: 'Quote requests', author: 'Intellar');
  doc.addPage(pw.MultiPage(
    pageTheme: kit.page(),
    footer: (c) => kit.footer(c, 'Bulk quote requests  |  exported ${Formatters.shortDateTime(DateTime.now())}'),
    build: (_) => [
      kit.header(
        title: quotes.length == 1 ? 'Quote Request' : 'Quote Requests',
        subtitle: buyerCopy
            ? 'Your bulk pricing requests and the sellers who will contact you'
            : 'Bulk pricing requests from buyers',
        meta: [('Records', '${quotes.length}'), ('Exported', Formatters.shortDate(DateTime.now()))],
      ),
      kit.stats([
        ('Requests', '${quotes.length}'),
        ('Units asked', '${quotes.fold<int>(0, (s, q) => s + q.quantity)}'),
        ('Contacted', '$contacted'),
        (buyerCopy ? 'Awaiting reply' : 'Pending', '${quotes.length - contacted}'),
      ]),
      kit.section('Requests'),
      kit.table(
        headers: ['Product', 'Qty', buyerCopy ? 'Seller' : 'Buyer', 'Status', 'Submitted'],
        flex: [5, 1, 4, 2, 3],
        right: {1},
        images: [for (final q in quotes) images[q.productImage ?? '']],
        rows: [
          for (final q in quotes)
            [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text(kit.t(q.productName), style: kit.s(9, bold: true)),
                if (q.note.trim().isNotEmpty)
                  pw.Text(kit.t('"${q.note.trim()}"'), style: kit.s(7.5, color: PdfKit.muted)),
              ]),
              '${q.quantity}',
              for (final (name, email, phone) in [
                buyerCopy
                    ? (sellerOf(q)?.name ?? 'Seller', sellerOf(q)?.email ?? '', sellerOf(q)?.phone ?? '')
                    : (q.customerName, q.customerEmail, q.customerPhone)
              ])
                pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                  pw.Text(kit.t(name), style: kit.s(8.5, bold: true)),
                  if (email.isNotEmpty) pw.Text(kit.t(email), style: kit.s(7.5, color: PdfKit.muted)),
                  if (phone.isNotEmpty) pw.Text(kit.t(phone), style: kit.s(7.5, color: PdfKit.muted)),
                ]),
              kit.badge(_quoteStatus(q, buyerCopy: buyerCopy),
                  color: q.isContacted ? PdfKit.accent : PdfKit.muted),
              Formatters.shortDate(q.createdAt),
            ],
        ],
      ),
    ],
  ));
  return doc.save();
}

final quoteSpec = buyerQuoteSpec(null);

// [sellerOf] set = the buyer's copy (seller contact shown); null = the
// seller's copy (buyer contact shown).
ExportSpec<QuoteRequest> buyerQuoteSpec(QuoteSeller? Function(QuoteRequest)? sellerOf) => ExportSpec<QuoteRequest>(
      title: 'quotes',
      fileName: 'Quote_requests',
      label: (q) => '${q.productName}  |  x${q.quantity}  |  ${Formatters.shortDate(q.createdAt)}',
      csv: (l) => quoteCsv(l, sellerOf: sellerOf),
      pdf: (l) => quotePdf(l, sellerOf: sellerOf),
    );

// ── Product catalogue ──

List<List<Object?>> productCsv(List<Product> products) => [
      ['Product ID', 'Name', 'Category', 'Design style', 'Price (RM)', 'Original price (RM)', 'Stock', 'Status',
        'Width (m)', 'Height (m)', 'Depth (m)', 'Rating', 'Reviews', 'Sold', 'Views', 'Eco-friendly', '3D model',
        'Seller', 'Listed', 'Image', 'Description'],
      for (final p in products)
        [p.id, p.name, p.category, p.designStyle, _rm(p.price), p.originalPrice == null ? '' : _rm(p.originalPrice!),
          p.stock, _listingStatus(p), p.dimensions?.widthM ?? '', p.dimensions?.heightM ?? '',
          p.dimensions?.depthM ?? '', p.rating.toStringAsFixed(1), p.ratingCount, p.soldCount, p.viewCount,
          p.isEcoFriendly ? 'Yes' : 'No', p.ar3d?.isReady == true ? 'Ready' : 'No', p.supplier.name,
          _date(p.createdAt), p.image, p.description],
    ];

String _listingStatus(Product p) => !p.isActive ? 'Hidden' : (p.stock <= 0 ? 'Out of stock' : 'Active');

Future<Uint8List> productPdf(List<Product> products) async {
  final kit = await PdfKit.load();
  final images = await PdfKit.images(products.map((p) => p.image));
  final active = products.where((p) => p.isActive).length;
  final low = products.where((p) => p.stock <= 5).length;
  final stockValue = products.fold<int>(0, (s, p) => s + p.price * math.max(0, p.stock));
  final doc = pw.Document(title: 'Product catalogue', author: 'Intellar');
  doc.addPage(pw.MultiPage(
    pageTheme: kit.page(landscape: true),
    footer: (c) => kit.footer(c, 'Product catalogue  |  exported ${Formatters.shortDateTime(DateTime.now())}'),
    build: (_) => [
      kit.header(
        title: 'Product Catalogue',
        subtitle: products.isEmpty ? '' : 'Listings from ${{for (final p in products) p.supplier.name}.where((n) => n.isNotEmpty).join(', ')}',
        meta: [('Products', '${products.length}'), ('Exported', Formatters.shortDate(DateTime.now()))],
      ),
      kit.stats([
        ('Stock value', Formatters.myr(stockValue)),
        ('Products', '${products.length}'),
        ('Active', '$active'),
        ('Low stock (5 or less)', '$low'),
      ]),
      kit.section('Listings'),
      kit.table(
        headers: ['Product', 'Category', 'Price', 'Stock', 'Size (W x H x D)', 'Sold', 'Rating', 'Status'],
        flex: [7, 3, 2, 2, 4, 1, 2, 2],
        right: {2, 3, 5},
        images: [for (final p in products) images[p.image]],
        rows: [
          for (final p in products)
            [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text(kit.t(p.name), style: kit.s(9, bold: true)),
                pw.Text(kit.t(p.description.length > 90 ? '${p.description.substring(0, 90)}...' : p.description),
                    style: kit.s(7, color: PdfKit.muted)),
              ]),
              '${p.category}${p.designStyle.isEmpty ? '' : '\n${p.designStyle}'}',
              Formatters.myr(p.price),
              '${p.stock}',
              p.dimensions?.isComplete == true
                  ? '${p.dimensions!.widthM} x ${p.dimensions!.heightM} x ${p.dimensions!.depthM} m'
                  : '-',
              '${p.soldCount}',
              p.ratingCount == 0 ? 'New' : '${p.rating.toStringAsFixed(1)} (${p.ratingCount})',
              kit.badge(_listingStatus(p),
                  color: !p.isActive ? PdfKit.muted : (p.stock <= 0 ? PdfKit.danger : PdfKit.accent)),
            ],
        ],
      ),
    ],
  ));
  return doc.save();
}

final productSpec = ExportSpec<Product>(
  title: 'products',
  fileName: 'Product_catalogue',
  label: (p) => '${p.name}  |  ${Formatters.myr(p.price)}  |  stock ${p.stock}',
  csv: productCsv,
  pdf: productPdf,
);

// ── Floor plan ──

List<Offset> _outline(RoomDesign d) => d.walls.isNotEmpty
    ? d.walls
    : [Offset.zero, Offset(d.widthCm, 0), Offset(d.widthCm, d.heightCm), Offset(0, d.heightCm)];

List<List<Object?>> planRows(RoomDesign d) => [
      ['Plan', d.name],
      ['Room type', d.roomType],
      ['Width (cm)', d.widthCm],
      ['Depth (cm)', d.heightCm],
      [],
      ['Wall chain', 'Vertex', 'X (cm)', 'Y (cm)'],
      for (final (i, chain) in [_outline(d), ...d.interiorWalls].indexed)
        for (final (j, p) in chain.indexed) [i == 0 ? 'Outline' : 'Partition $i', j + 1, p.dx, p.dy],
      [],
      ['Item', 'X (cm)', 'Y (cm)', 'Width (cm)', 'Depth (cm)', 'Rotation (deg)'],
      for (final f in d.furniture) [f.name, f.x, f.y, f.width, f.height, f.rotation],
    ];

Future<Uint8List> planPdf(RoomDesign d) => floorPlanPdf(d);

Future<Uint8List> recordBytes(String title, String format, List<List<Object?>> rows, {RoomDesign? design}) async {
  if (format == 'csv') return Uint8List.fromList(utf8.encode('﻿${encodeCsv(rows)}'));
  if (design != null) return planPdf(design);
  final kit = await PdfKit.load();
  final doc = pw.Document();
  doc.addPage(pw.MultiPage(pageTheme: kit.page(), build: (_) => [
    kit.header(title: title),
    kit.table(headers: [for (final c in rows.first) '$c'], rows: rows.skip(1).toList()),
  ]));
  return doc.save();
}

// ── Saving + choosing ──

Future<ExportFormat?> pickExportFormat(BuildContext context, {required String what}) {
  Widget tile(BuildContext sheet, ExportFormat f, IconData icon, String title, String sub) => ListTile(
        key: Key('export-${f.name}'),
        leading: CircleAvatar(
          backgroundColor: Theme.of(sheet).colorScheme.primary.withValues(alpha: 0.1),
          child: Icon(icon, color: Theme.of(sheet).colorScheme.primary),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(sub),
        onTap: () => Navigator.pop(sheet, f),
      );
  return showModalBottomSheet<ExportFormat>(
    context: context,
    builder: (sheet) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text('Export $what as', style: Theme.of(sheet).textTheme.titleMedium),
        ),
        tile(sheet, ExportFormat.pdf, Icons.picture_as_pdf_outlined, 'PDF document',
            'Formatted pages with photos, ready to print or share'),
        tile(sheet, ExportFormat.csv, Icons.table_chart_outlined, 'CSV spreadsheet',
            'Every detail in columns, opens in Excel or Google Sheets'),
        const SizedBox(height: 12),
      ]),
    ),
  );
}

Future<void> saveExport(BuildContext context, String baseName, ExportFormat format,
    Future<Uint8List> Function() build) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    if (messenger != null) {
      showAppSnackbarOn(messenger, 'Preparing your file…',
          color: AppColors.primaryLight, duration: const Duration(seconds: 30));
    }
    final bytes = await build();
    messenger?.hideCurrentSnackBar();
    final date = DateTime.now().toIso8601String().substring(0, 10);
    final name = '${baseName.replaceAll(RegExp(r"[^A-Za-z0-9_-]+"), "_")}_$date.${format.name}';
    final mime = format == ExportFormat.csv ? 'text/csv' : 'application/pdf';
    final saved = await FilePicker.saveFile(fileName: name, bytes: bytes, mimeType: mime);
    if (saved != null && context.mounted) {
      showAppSnackbar(
        context,
        'Saved $name',
        color: AppColors.success,
        duration: const Duration(seconds: 8),
        actionLabel: 'Share',
        onAction: () async {
          try {
            await SharePlus.instance.share(ShareParams(
                files: [XFile.fromData(bytes, mimeType: mime, name: name)],
                fileNameOverrides: [name]));
          } catch (_) {}
        },
      );
    }
  } catch (_) {
    messenger?.hideCurrentSnackBar();
    if (context.mounted) showAppSnackbar(context, 'Could not export this file. Please try again.', isError: true);
  }
}

Future<void> exportRecord(BuildContext context, String title, String format, List<List<Object?>> rows,
    {RoomDesign? design}) =>
    saveExport(context, title, format == 'csv' ? ExportFormat.csv : ExportFormat.pdf,
        () => recordBytes(title, format, rows, design: design));

Future<void> exportOne<T>(BuildContext context, ExportSpec<T> spec, T record, {String? name}) async {
  final f = await pickExportFormat(context, what: 'this record');
  if (f == null || !context.mounted) return;
  await saveExport(context, name ?? spec.fileName, f, () => spec.bytes([record], f));
}

Future<void> exportPlanCsv(BuildContext context, RoomDesign design) =>
    saveExport(context, 'Floor_plan_${design.name}', ExportFormat.csv,
        () async => Uint8List.fromList(utf8.encode('﻿${encodeCsv(planRows(design))}')));

// Saved Designs: CSV saves directly; PDF opens the design in the 3D planner
// for a moment so the PDF can carry real 3D pictures of it.
Future<void> exportPlan(BuildContext context, RoomDesign design) async {
  final f = await pickExportFormat(context, what: 'floor plan');
  if (f == null || !context.mounted) return;
  if (f == ExportFormat.csv) {
    await exportPlanCsv(context, design);
  } else {
    await GoRouter.of(context).push('/design-editor', extra: PlanExportRequest(design));
  }
}

class PlanExportRequest {
  const PlanExportRequest(this.design);
  final RoomDesign design;
}

class ExportButton extends StatelessWidget {
  const ExportButton({super.key, required this.onPressed, this.label = 'Export'});
  final VoidCallback? onPressed;
  final String label;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerRight,
        child: OutlinedButton.icon(
          icon: const Icon(Icons.download_outlined, size: 18),
          onPressed: onPressed,
          label: Text(label),
        ),
      );
}

class RecordSelectionButton<T> extends StatelessWidget {
  const RecordSelectionButton({super.key, required this.spec, required this.records});
  final ExportSpec<T> spec;
  final List<T> records;

  Future<void> _choose(BuildContext context) async {
    final selected = <int>{for (var i = 0; i < records.length; i++) i};
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (_, refresh) => AlertDialog(
          title: Text('Export ${spec.title}'),
          contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
          content: SizedBox(
            width: 420,
            height: 340,
            child: Column(children: [
              CheckboxListTile(
                title: Text('Select all (${records.length})'),
                value: selected.length == records.length,
                onChanged: (all) => refresh(() {
                  selected.clear();
                  if (all == true) selected.addAll(Iterable<int>.generate(records.length));
                }),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  itemCount: records.length,
                  itemBuilder: (_, i) {
                    final parts = spec.label(records[i]).split('  |  ');
                    return CheckboxListTile(
                    dense: true,
                    value: selected.contains(i),
                    title: Text(parts.first, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: parts.length > 1 ? Text(parts.skip(1).join('  ·  ')) : null,
                    onChanged: (on) => refresh(() => on == true ? selected.add(i) : selected.remove(i)),
                  );
                  },
                ),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
            FilledButton(
              onPressed: selected.isEmpty ? null : () => Navigator.pop(dialog, true),
              child: Text('Next (${selected.length})'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    final picked = [for (final i in selected.toList()..sort()) records[i]];
    final f = await pickExportFormat(context, what: '${picked.length} ${spec.title}');
    if (f == null || !context.mounted) return;
    await saveExport(context, spec.fileName, f, () => spec.bytes(picked, f));
  }

  @override
  Widget build(BuildContext context) => ExportButton(
        label: 'Export ${spec.title}',
        onPressed: records.isEmpty ? null : () => _choose(context),
      );
}

Widget exportQuotes(List<QuoteRequest> quotes, {QuoteSeller? Function(QuoteRequest)? sellerOf}) =>
    RecordSelectionButton<QuoteRequest>(spec: buyerQuoteSpec(sellerOf), records: quotes);

Widget exportTransactions(List<Order> orders, {String? supplierId}) =>
    RecordSelectionButton<Order>(spec: transactionSpec(supplierId: supplierId), records: orders);

Widget exportProducts(List<Product> products) => RecordSelectionButton<Product>(spec: productSpec, records: products);
