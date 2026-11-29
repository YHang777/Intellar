import 'dart:typed_data';

import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/utils/formatters.dart';
import '../../models/order.dart';
import 'pdf_kit.dart';

class InvoicePdf {
  const InvoicePdf._();

  static Future<Uint8List> bytes(OrderInvoice invoice) async {
    final kit = await PdfKit.load();
    final images = await PdfKit.images(invoice.items.map((i) => i.image));
    final doc = pw.Document(title: invoice.invoiceNumber, author: 'Intellar');
    doc.addPage(pw.MultiPage(
      pageTheme: kit.page(),
      footer: (c) => kit.footer(c, '${invoice.invoiceNumber}  |  Issued by Intellar for ${invoice.supplierName}'),
      build: (_) => _body(kit, invoice, images),
    ));
    return doc.save();
  }

  static Future<void> share(OrderInvoice invoice) async {
    await Printing.sharePdf(bytes: await bytes(invoice), filename: '${invoice.invoiceNumber}.pdf');
  }

  static Future<void> print(OrderInvoice invoice) async {
    await Printing.layoutPdf(name: invoice.invoiceNumber, onLayout: (_) => bytes(invoice));
  }
}

List<pw.Widget> _body(PdfKit kit, OrderInvoice inv, Map<String, pw.ImageProvider> images) {
  final paid = inv.paidAt != null;
  return [
    kit.header(
      title: 'Tax Invoice',
      subtitle: paid ? 'Paid in full on ${Formatters.shortDate(inv.paidAt!)}' : 'Awaiting payment',
      meta: [
        ('Invoice', inv.invoiceNumber),
        ('Issued', Formatters.shortDate(inv.issuedAt)),
        if (inv.orderNumber.trim().isNotEmpty) ('Order', Formatters.formatOrderNumber(inv.orderNumber)),
      ],
    ),
    kit.cards([
      ('Billed by', [inv.supplierName, inv.supplierAddress, inv.supplierPhone, inv.supplierEmail]),
      ('Billed to', [inv.customerName, inv.customerPhone, inv.customerEmail]),
      ('Payment', [
        paid ? 'Paid' : 'Unpaid',
        if (inv.paymentMethod.trim().isNotEmpty) 'Method: ${paymentMethodLabelOf(inv.paymentMethod)}',
        'Ordered ${Formatters.shortDate(inv.orderCreatedAt)}',
        if (inv.paymentIntentId.isNotEmpty) 'Ref ${inv.paymentIntentId}',
      ]),
    ]),
    kit.section('Items'),
    if (inv.items.isEmpty)
      pw.Text('No items on this invoice.', style: kit.s(9, color: PdfKit.muted))
    else
      kit.table(
        headers: ['Product', 'Qty', 'Unit price', 'Amount'],
        flex: [6, 1, 2, 2],
        right: {1, 2, 3},
        images: [for (final i in inv.items) images[i.image]],
        rows: [
          for (final i in inv.items)
            [
              pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text(kit.t(i.name), style: kit.s(9, bold: true)),
                pw.Text('Product ID ${i.productId}', style: kit.s(7, color: PdfKit.muted)),
              ]),
              '${i.quantity}',
              Formatters.myr(i.unitPrice),
              Formatters.myr(i.lineTotal),
            ],
        ],
      ),
    pw.SizedBox(height: 6),
    pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.Text(
          '${inv.lineCount} line item${inv.lineCount == 1 ? '' : 's'}  |  ${inv.unitCount} unit${inv.unitCount == 1 ? '' : 's'}',
          style: kit.s(8, color: PdfKit.muted)),
    ),
    pw.SizedBox(height: 10),
    kit.totals(
      [
        ('Items subtotal', Formatters.myr(inv.subtotal)),
        if (inv.discountAllocated > 0) ('Discount share', '-${Formatters.myr(inv.discountAllocated)}'),
        if (inv.taxAllocated > 0) ('Tax share', Formatters.myr(inv.taxAllocated)),
      ],
      grandLabel: paid ? 'Total paid' : 'Total due',
      grandValue: Formatters.myr(inv.total),
    ),
    kit.note(
      '${inv.supplierName.trim().isEmpty ? 'This invoice covers only the items billed on this document.' : 'This invoice covers only the items supplied by ${inv.supplierName.trim()}.'} '
      'The order may include items from other suppliers, invoiced separately. Items are collected from the seller\'s pickup address.',
    ),
  ];
}
