import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:file_picker/file_picker.dart';

import '../../models/order.dart';
import '../../models/quote_request.dart';
import '../../models/room_design.dart';
import '../../shared/widgets/app_feedback.dart';
import '../../features/customer/scanner/data/room_fit.dart' show footprintW, footprintH;

String encodeCsv(List<List<Object?>> rows) {
  String field(Object? value) {
    var s = value?.toString() ?? '';
    if (value is String && RegExp(r'^\s*[=+@-]|^[\t\r\n]').hasMatch(s)) s = "'$s";
    return '"${s.replaceAll('"', '""')}"';
  }

  return rows.map((row) => row.map(field).join(',')).join('\r\n');
}

List<List<Object?>> transactionRows(Order order) => [
  ['Order', order.orderNumber],
  ['Payment status', order.paymentStatus.name],
  ['Paid at', order.paidAt?.toIso8601String()],
  ['Payment method', order.paymentMethod],
  ['Payment reference', order.paymentIntentId],
  ['Subtotal (RM)', order.subtotal],
  ['Discount (RM)', order.discount],
  ['Tax (RM)', order.tax],
  ['Total (RM)', order.total],
  if (order.refundStatus != null) ...[
    ['Refund status', order.refundStatus?.name],
    ['Refund amount (RM)', order.refundAmount],
  ],
  [],
  ['Product ID', 'Product', 'Quantity', 'Unit price (RM)', 'Line total (RM)'],
  for (final item in order.items)
    [item.productId, item.name, item.quantity, item.unitPrice, item.lineTotal],
];

List<List<Object?>> quoteRows(QuoteRequest q) => [
  ['Request', q.id],
  ['Product', q.productName],
  ['Product ID', q.productId],
  ['Quantity', q.quantity],
  ['Buyer', q.customerName],
  ['Email', q.customerEmail],
  ['Phone', q.customerPhone],
  ['Submitted', q.createdAt.toIso8601String()],
  ['Status', q.status],
  ['Note', q.note],
];

List<Offset> _outline(RoomDesign d) =>
    d.walls.isNotEmpty
        ? d.walls
        : [
          Offset.zero,
          Offset(d.widthCm, 0),
          Offset(d.widthCm, d.heightCm),
          Offset(0, d.heightCm),
        ];

List<List<Object?>> planRows(RoomDesign d) => [
  ['Plan', d.name],
  ['Width (cm)', d.widthCm],
  ['Depth (cm)', d.heightCm],
  [],
  ['Wall chain', 'Vertex', 'X (cm)', 'Y (cm)'],
  for (final (i, chain) in [_outline(d), ...d.interiorWalls].indexed)
    for (final (j, p) in chain.indexed)
      [i == 0 ? 'Outline' : 'Partition $i', j + 1, p.dx, p.dy],
  [],
  ['Item', 'X (cm)', 'Y (cm)', 'Width (cm)', 'Depth (cm)', 'Rotation (deg)'],
  for (final f in d.furniture) [f.name, f.x, f.y, f.width, f.height, f.rotation],
];

pw.Widget _drawing(RoomDesign d) {
  final scale = 360 / math.max(d.widthCm, d.heightCm);
  final svg = StringBuffer(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="-2 -2 ${d.widthCm + 4} ${d.heightCm + 4}">',
  );
  String points(List<Offset> chain) => chain.map((p) => '${p.dx},${p.dy}').join(' ');
  svg.write(
    '<polygon points="${points(_outline(d))}" fill="#ffffff" stroke="#202020" stroke-width="3"/>',
  );
  for (final chain in d.interiorWalls) {
    svg.write(
      '<polyline points="${points(chain)}" fill="none" stroke="#444444" stroke-width="3"/>',
    );
  }
  for (final f in d.furniture) {
    svg.write(
      '<rect x="${f.x}" y="${f.y}" width="${footprintW(f)}" height="${footprintH(f)}" fill="#afc5c0" stroke="#304843"/>',
    );
  }
  svg.write('</svg>');
  return pw.SvgImage(svg: svg.toString(), width: d.widthCm * scale, height: d.heightCm * scale);
}

Iterable<List<List<String>>> _sections(List<List<Object?>> rows) sync* {
  var section = <List<String>>[];
  for (final row in rows) {
    if (row.isEmpty) {
      if (section.isNotEmpty) yield section;
      section = [];
    } else {
      section.add([for (final cell in row) cell?.toString() ?? '']);
    }
  }
  if (section.isNotEmpty) yield section;
}

Future<Uint8List> recordBytes(
  String title,
  String format,
  List<List<Object?>> rows, {
  RoomDesign? design,
}) async {
  if (format == 'csv') {
    return Uint8List.fromList(utf8.encode('\uFEFF${encodeCsv(rows)}'));
  }
  final doc = pw.Document();
  doc.addPage(
    pw.MultiPage(
      maxPages: math.max(20, rows.length * 2),
      build:
          (_) => [
            pw.Header(level: 0, text: title),
            if (design != null) _drawing(design),
            for (final section in _sections(rows)) ...[
              pw.SizedBox(height: 10),
              pw.TableHelper.fromTextArray(
                data: section,
                headerCount: section.first.length == 2 ? 0 : 1,
                cellStyle: const pw.TextStyle(fontSize: 9),
                headerStyle: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
              ),
            ],
          ],
    ),
  );
  return doc.save();
}

Future<void> exportRecord(
  BuildContext context,
  String title,
  String format,
  List<List<Object?>> rows, {
  RoomDesign? design,
}) async {
  try {
    final bytes = await recordBytes(title, format, rows, design: design);
    final date = DateTime.now().toIso8601String().substring(0, 10);
    final name =
        '${title.replaceAll(RegExp(r"[^A-Za-z0-9_-]+"), "_")}_$date.$format';
    final saved = await FilePicker.saveFile(
      fileName: name,
      bytes: bytes,
      mimeType: format == 'csv' ? 'text/csv' : 'application/pdf',
    );
    if (saved != null && context.mounted) showAppSnackbar(context, 'File saved.');
  } catch (_) {
    if (context.mounted)
      showAppSnackbar(context, 'Could not export this file. Please try again.', isError: true);
  }
}

class RecordSelectionButton<T> extends StatelessWidget {
  const RecordSelectionButton({
    super.key,
    required this.title,
    required this.records,
    required this.label,
    required this.rows,
  });
  final String title;
  final List<T> records;
  final String Function(T) label;
  final List<List<Object?>> Function(T) rows;

  Future<void> _choose(BuildContext context) async {
    final selected = <int>{};
    final format = await showDialog<String>(
      context: context,
      builder:
          (dialog) => StatefulBuilder(
            builder:
                (_, refresh) => AlertDialog(
                  title: Text('Export $title'),
                  contentPadding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
                  content: SizedBox(
                    width: 420,
                    height: 330,
                    child: Column(
                      children: [
                        CheckboxListTile(
                          title: Text('Select all (${records.length})'),
                          value: selected.length == records.length,
                          onChanged:
                              (all) => refresh(() {
                                selected.clear();
                                if (all == true)
                                  selected.addAll(Iterable<int>.generate(records.length));
                              }),
                        ),
                        Expanded(
                          child: ListView.builder(
                            itemCount: records.length,
                            itemBuilder:
                                (_, i) => CheckboxListTile(
                                  value: selected.contains(i),
                                  title: Text(label(records[i])),
                                  onChanged:
                                      (on) => refresh(() {
                                        if (on == true) {
                                          selected.add(i);
                                        } else {
                                          selected.remove(i);
                                        }
                                      }),
                                ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialog),
                      child: const Text('Cancel'),
                    ),
                    for (final type in ['csv', 'pdf'])
                      FilledButton.tonal(
                        onPressed: selected.isEmpty ? null : () => Navigator.pop(dialog, type),
                        child: Text('Save ${type.toUpperCase()}'),
                      ),
                  ],
                ),
          ),
    );
    if (format == null || !context.mounted) return;
    final data = <List<Object?>>[];
    for (final i in selected.toList()..sort()) {
      if (data.isNotEmpty) data.add([]);
      data.addAll(rows(records[i]));
    }
    await exportRecord(context, title, format, data);
  }

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerRight,
    child: OutlinedButton.icon(
      icon: const Icon(Icons.download_outlined, size: 18),
      onPressed: records.isEmpty ? null : () => _choose(context),
      label: Text('Export $title'),
    ),
  );
}

Widget exportQuotes(List<QuoteRequest> quotes) => RecordSelectionButton<QuoteRequest>(
  title: 'quotes',
  records: quotes,
  label: (q) => '${q.productName}  |  ${q.quantity}  |  ${q.id}',
  rows: quoteRows,
);

Widget exportTransactions(List<Order> orders, {String? supplierId}) =>
    RecordSelectionButton<Order>(
      title: 'transactions',
      records: orders,
      label: (o) => '${o.orderNumber}  |  ${o.paymentStatus.name}',
      rows: (o) {
        if (supplierId == null) return transactionRows(o);
        final invoice = OrderInvoice.issue(
          order: o,
          supplierId: supplierId,
          supplierName: '',
          invoiceNumber: '',
        );
        return [
          ['Order', o.orderNumber],
          ['Payment status', o.paymentStatus.name],
          ['Placed', o.createdAt.toIso8601String()],
          ['Payment reference', o.paymentIntentId],
          ['Supplier subtotal (RM)', invoice.subtotal],
          ['Allocated discount (RM)', invoice.discountAllocated],
          ['Allocated tax (RM)', invoice.taxAllocated],
          ['Supplier total (RM)', invoice.total],
          [],
          ['Product', 'Quantity', 'Unit price (RM)', 'Line total (RM)'],
          for (final item in invoice.items)
            [item.name, item.quantity, item.unitPrice, item.lineTotal],
        ];
      },
    );
