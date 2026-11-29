import 'dart:typed_data';

import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/utils/formatters.dart';
import '../../models/order.dart';
import 'pdf_kit.dart';

class ReceiptPdf {
  const ReceiptPdf._();

  static Future<Uint8List> bytes(Order order) async {
    final kit = await PdfKit.load();
    final images = await PdfKit.images(order.items.map((i) => i.image));
    final doc = pw.Document(title: 'Receipt ${order.orderNumber}', author: 'Intellar');
    doc.addPage(pw.MultiPage(
      pageTheme: kit.page(),
      footer: (c) => kit.footer(c, 'Receipt ${order.orderNumber}  |  Intellar Marketplace'),
      build: (_) => _body(kit, order, images),
    ));
    return doc.save();
  }

  static Future<void> share(Order order) async {
    await Printing.sharePdf(bytes: await bytes(order), filename: 'Receipt-${order.orderNumber}.pdf');
  }

  static Future<void> print(Order order) async {
    await Printing.layoutPdf(name: 'Receipt ${order.orderNumber}', onLayout: (_) => bytes(order));
  }
}

List<pw.Widget> _body(PdfKit kit, Order o, Map<String, pw.ImageProvider> images) {
  final paid = o.paymentStatus == PaymentStatus.paid;
  final refunded = o.paymentStatus == PaymentStatus.refunded;
  return [
    kit.header(
      title: 'Payment Receipt',
      subtitle: refunded
          ? 'This payment was refunded'
          : paid
              ? 'Thank you for your purchase'
              : 'Payment not completed',
      meta: [
        ('Order', Formatters.formatOrderNumber(o.orderNumber)),
        ('Placed', Formatters.shortDate(o.createdAt)),
        if (o.paidAt != null) ('Paid', Formatters.shortDateTime(o.paidAt!)),
      ],
    ),
    kit.stats([
      (refunded ? 'Amount refunded' : paid ? 'Amount paid' : 'Amount due', Formatters.myr(o.total)),
      ('Items', '${o.items.fold<int>(0, (s, i) => s + i.quantity)}'),
      ('Status', o.paymentStatus.label),
    ]),
    pw.SizedBox(height: 12),
    kit.cards([
      ('Received by', ['Intellar Marketplace', 'Collected on behalf of the sellers below']),
      ('Billed to', [o.customerName, o.customerPhone, o.customerEmail]),
      ('Payment', [
        o.paymentMethodLabel.isEmpty ? 'Card' : o.paymentMethodLabel,
        if (o.paymentIntentId.isNotEmpty) 'Ref ${o.paymentIntentId}',
        if (o.membershipTier.isNotEmpty) 'Member tier: ${o.membershipTier}',
      ]),
    ]),
    kit.section('Items purchased'),
    if (o.items.isEmpty)
      pw.Text('No items on this receipt.', style: kit.s(9, color: PdfKit.muted))
    else
      kit.table(
        headers: ['Product', 'Qty', 'Unit price', 'Amount'],
        flex: [6, 1, 2, 2],
        right: {1, 2, 3},
        images: [for (final i in o.items) images[i.image]],
        rows: [
          for (final i in o.items)
            [
              pw.Text(kit.t(i.name), style: kit.s(9, bold: true)),
              '${i.quantity}',
              Formatters.myr(i.unitPrice),
              Formatters.myr(i.lineTotal),
            ],
        ],
      ),
    pw.SizedBox(height: 12),
    kit.totals(
      [
        ('Subtotal', Formatters.myr(o.subtotal)),
        if (o.discount > 0) ('Member discount', '-${Formatters.myr(o.discount)}'),
        ('SST ${(o.chargedTaxRate * 100).toStringAsFixed(0)}%', Formatters.myr(o.tax)),
      ],
      grandLabel: refunded ? 'Refunded' : paid ? 'Total paid' : 'Total due',
      grandValue: Formatters.myr(o.total),
    ),
    kit.note(
      'Collect your order from each seller\'s store. The sellers will contact you to arrange pickup. '
      'Keep this receipt for your records.',
    ),
  ];
}
