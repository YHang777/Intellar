import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/utils/formatters.dart';
import '../../features/customer/scanner/data/room_fit.dart' show footprintW, footprintH;
import '../../models/order.dart';
import '../../models/product.dart';
import '../../models/quote_request.dart';
import '../../models/room_design.dart';
import '../../shared/widgets/app_feedback.dart';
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
      for (final o in orders)
        for (final (items, sub, disc, tax, total) in [_share(o, supplierId)])
          for (final i in items)
            [
              o.orderNumber, _date(o.createdAt), o.status.name, o.paymentStatus.label, _date(o.paidAt),
              o.paymentMethodLabel, o.paymentIntentId, o.customerName, o.customerEmail, o.customerPhone,
              i.productId, i.name, i.quantity, _rm(i.unitPrice), _rm(i.lineTotal),
              _rm(sub), _rm(disc), _rm(tax), _rm(total), o.refundAmount == null ? '' : _rm(o.refundAmount!),
            ],
    ];

(List<OrderItem>, int, int, int, int) _share(Order o, String? supplierId) {
  if (supplierId == null) return (o.items, o.subtotal, o.discount, o.tax, o.total);
  final inv = OrderInvoice.issue(order: o, supplierId: supplierId, supplierName: '', invoiceNumber: '');
  return (inv.items, inv.subtotal, inv.discountAllocated, inv.taxAllocated, inv.total);
}

Future<Uint8List> transactionPdf(List<Order> orders, {String? supplierId}) async {
  final kit = await PdfKit.load();
  final images = await PdfKit.images(orders.expand((o) => o.items.map((i) => i.image)));
  final shares = [for (final o in orders) _share(o, supplierId)];
  final value = shares.fold<int>(0, (s, x) => s + x.$5);
  final paid = orders.where((o) => o.paymentStatus == PaymentStatus.paid).length;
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
        (supplierId == null ? 'Total value' : 'Your sales', Formatters.myr(value)),
        ('Orders', '${orders.length}'),
        ('Paid', '$paid'),
        ('Units', '${shares.fold<int>(0, (s, x) => s + x.$1.fold<int>(0, (a, i) => a + i.quantity))}'),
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
        kit.badge(o.status.name),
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
              '${o.refundAmount != null ? '   Refunded ${Formatters.myr(o.refundAmount!)}' : ''}'
              '${o.paymentIntentId.isNotEmpty ? '   Ref ${o.paymentIntentId}' : ''}'),
          style: kit.s(7.5, color: PdfKit.muted),
        ),
      ]),
    ]),
  );
}

ExportSpec<Order> transactionSpec({String? supplierId}) => ExportSpec<Order>(
      title: 'transactions',
      fileName: 'Transactions',
      label: (o) => '${o.orderNumber}  |  ${o.paymentStatus.label}  |  ${Formatters.myr(o.total)}',
      csv: (l) => transactionCsv(l, supplierId: supplierId),
      pdf: (l) => transactionPdf(l, supplierId: supplierId),
    );

List<List<Object?>> transactionRows(Order order) => transactionCsv([order]);

// ── Quotes ──

List<List<Object?>> quoteCsv(List<QuoteRequest> quotes) => [
      ['Request', 'Submitted', 'Status', 'Contacted', 'Product ID', 'Product', 'Quantity', 'Buyer', 'Email', 'Phone', 'Note'],
      for (final q in quotes)
        [q.id, _date(q.createdAt), q.status, _date(q.contactedAt), q.productId, q.productName, q.quantity,
          q.customerName, q.customerEmail, q.customerPhone, q.note],
    ];

List<List<Object?>> quoteRows(QuoteRequest q) => quoteCsv([q]);

Future<Uint8List> quotePdf(List<QuoteRequest> quotes) async {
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
        subtitle: 'Bulk pricing requests between buyers and sellers',
        meta: [('Records', '${quotes.length}'), ('Exported', Formatters.shortDate(DateTime.now()))],
      ),
      kit.stats([
        ('Requests', '${quotes.length}'),
        ('Units asked', '${quotes.fold<int>(0, (s, q) => s + q.quantity)}'),
        ('Contacted', '$contacted'),
        ('Waiting', '${quotes.length - contacted}'),
      ]),
      kit.section('Requests'),
      kit.table(
        headers: ['Product', 'Qty', 'Buyer', 'Status', 'Submitted'],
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
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text(kit.t(q.customerName), style: kit.s(8.5, bold: true)),
                pw.Text(kit.t(q.customerEmail), style: kit.s(7.5, color: PdfKit.muted)),
                pw.Text(kit.t(q.customerPhone), style: kit.s(7.5, color: PdfKit.muted)),
              ]),
              kit.badge(q.isContacted ? 'Contacted' : 'Waiting',
                  color: q.isContacted ? PdfKit.accent : PdfKit.muted),
              Formatters.shortDate(q.createdAt),
            ],
        ],
      ),
    ],
  ));
  return doc.save();
}

final quoteSpec = ExportSpec<QuoteRequest>(
  title: 'quotes',
  fileName: 'Quote_requests',
  label: (q) => '${q.productName}  |  x${q.quantity}  |  ${Formatters.shortDate(q.createdAt)}',
  csv: quoteCsv,
  pdf: quotePdf,
);

// ── Product catalogue ──

List<List<Object?>> productCsv(List<Product> products) => [
      ['Product ID', 'Name', 'Category', 'Design style', 'Price (RM)', 'Original price (RM)', 'Stock', 'Status',
        'Width (m)', 'Height (m)', 'Depth (m)', 'Rating', 'Reviews', 'Sold', 'Views', 'Eco-friendly', '3D model',
        'Seller', 'Listed', 'Image', 'Description'],
      for (final p in products)
        [p.id, p.name, p.category, p.designStyle, _rm(p.price), p.originalPrice == null ? '' : _rm(p.originalPrice!),
          p.stock, p.isActive ? 'Active' : 'Hidden', p.dimensions?.widthM ?? '', p.dimensions?.heightM ?? '',
          p.dimensions?.depthM ?? '', p.rating.toStringAsFixed(1), p.ratingCount, p.soldCount, p.viewCount,
          p.isEcoFriendly ? 'Yes' : 'No', p.ar3d?.isReady == true ? 'Ready' : 'No', p.supplier.name,
          _date(p.createdAt), p.image, p.description],
    ];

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
              kit.badge(p.isActive ? 'Active' : 'Hidden', color: p.isActive ? PdfKit.accent : PdfKit.muted),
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

pw.Widget _drawing(RoomDesign d, PdfKit kit) {
  final svg = StringBuffer(
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="-10 -10 ${d.widthCm + 20} ${d.heightCm + 20}">');
  String points(List<Offset> chain) => chain.map((p) => '${p.dx},${p.dy}').join(' ');
  svg.write('<polygon points="${points(_outline(d))}" fill="#F8F9FA" stroke="#1A1A2E" stroke-width="5"/>');
  for (final chain in d.interiorWalls) {
    svg.write('<polyline points="${points(chain)}" fill="none" stroke="#1A1A2E" stroke-width="4"/>');
  }
  for (final (i, f) in d.furniture.indexed) {
    final w = footprintW(f), h = footprintH(f);
    svg.write('<rect x="${f.x}" y="${f.y}" width="$w" height="$h" rx="4" fill="#E8F3EA" stroke="#2E7D32" stroke-width="2"/>');
    svg.write('<text x="${f.x + w / 2}" y="${f.y + h / 2 + 7}" font-size="20" text-anchor="middle" fill="#1A1A2E">${i + 1}</text>');
  }
  svg.write('</svg>');
  final ratio = d.heightCm / d.widthCm;
  const maxW = 460.0, maxH = 280.0;
  final w = ratio * maxW > maxH ? maxH / ratio : maxW;
  return pw.Container(
    padding: const pw.EdgeInsets.all(12),
    decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfKit.line), borderRadius: pw.BorderRadius.circular(8)),
    child: pw.Column(children: [
      pw.Center(child: pw.SvgImage(svg: svg.toString(), width: w, height: w * ratio)),
      pw.SizedBox(height: 6),
      pw.Text(kit.t('${d.widthCm.round()} cm wide  x  ${d.heightCm.round()} cm deep  |  numbers match the furniture list'),
          style: kit.s(7.5, color: PdfKit.muted)),
    ]),
  );
}

Future<Uint8List> planPdf(RoomDesign d) async {
  final kit = await PdfKit.load();
  final area = d.widthCm * d.heightCm / 10000;
  final doc = pw.Document(title: 'Floor plan ${d.name}', author: 'Intellar');
  doc.addPage(pw.MultiPage(
    pageTheme: kit.page(),
    footer: (c) => kit.footer(c, 'Floor plan  |  ${d.name}'),
    build: (_) => [
      kit.header(
        title: d.name.trim().isEmpty ? 'Floor Plan' : d.name,
        subtitle: 'Floor plan  |  ${d.roomType.split('_').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ')}',
        meta: [('Updated', Formatters.shortDate(d.updatedAt)), ('Items', '${d.furniture.length}')],
      ),
      kit.stats([
        ('Room size', '${d.widthCm.round()} x ${d.heightCm.round()} cm'),
        ('Floor area', '${area.toStringAsFixed(1)} m2'),
        ('Furniture', '${d.furniture.length}'),
        ('Walls', '${_outline(d).length + d.interiorWalls.length}'),
      ]),
      kit.section('Layout'),
      _drawing(d, kit),
      if (d.furniture.isNotEmpty) ...[
        kit.section('Furniture'),
        kit.table(
          headers: ['#', 'Item', 'Position (x, y)', 'Size (W x D)', 'Rotation'],
          flex: [1, 6, 4, 4, 2],
          right: {4},
          rows: [
            for (final (i, f) in d.furniture.indexed)
              ['${i + 1}', f.name, '${f.x.round()}, ${f.y.round()} cm', '${f.width.round()} x ${f.height.round()} cm', '${f.rotation.round()} deg'],
          ],
        ),
      ],
      kit.section('Wall corners'),
      kit.table(
        headers: ['Wall', 'Corner', 'X (cm)', 'Y (cm)'],
        flex: [3, 2, 2, 2],
        right: {2, 3},
        rows: [
          for (final (i, chain) in [_outline(d), ...d.interiorWalls].indexed)
            for (final (j, p) in chain.indexed)
              [i == 0 ? 'Outline' : 'Partition $i', '${j + 1}', p.dx.round(), p.dy.round()],
        ],
      ),
    ],
  ));
  return doc.save();
}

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
  try {
    final bytes = await build();
    final date = DateTime.now().toIso8601String().substring(0, 10);
    final name = '${baseName.replaceAll(RegExp(r"[^A-Za-z0-9_-]+"), "_")}_$date.${format.name}';
    final saved = await FilePicker.saveFile(
      fileName: name,
      bytes: bytes,
      mimeType: format == ExportFormat.csv ? 'text/csv' : 'application/pdf',
    );
    if (saved != null && context.mounted) showAppSnackbar(context, 'File saved.');
  } catch (_) {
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

Future<void> exportPlan(BuildContext context, RoomDesign design) async {
  final f = await pickExportFormat(context, what: 'floor plan');
  if (f == null || !context.mounted) return;
  await saveExport(context, 'Floor_plan_${design.name}', f, () async => f == ExportFormat.csv
      ? Uint8List.fromList(utf8.encode('﻿${encodeCsv(planRows(design))}'))
      : planPdf(design));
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
                  itemBuilder: (_, i) => CheckboxListTile(
                    dense: true,
                    value: selected.contains(i),
                    title: Text(spec.label(records[i])),
                    onChanged: (on) => refresh(() => on == true ? selected.add(i) : selected.remove(i)),
                  ),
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

Widget exportQuotes(List<QuoteRequest> quotes) => RecordSelectionButton<QuoteRequest>(spec: quoteSpec, records: quotes);

Widget exportTransactions(List<Order> orders, {String? supplierId}) =>
    RecordSelectionButton<Order>(spec: transactionSpec(supplierId: supplierId), records: orders);

Widget exportProducts(List<Product> products) => RecordSelectionButton<Product>(spec: productSpec, records: products);
