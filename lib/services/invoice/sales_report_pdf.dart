import 'dart:typed_data';

import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/utils/formatters.dart';
import 'pdf_kit.dart';

class SalesReportMonth {
  const SalesReportMonth({required this.month, required this.revenue});

  final DateTime month;
  final int revenue;
}

class SalesReportProduct {
  const SalesReportProduct({
    required this.name,
    required this.units,
    required this.revenue,
  });

  final String name;
  final int units;
  final int revenue;
}

class SalesReportData {
  const SalesReportData({
    required this.sellerName,
    required this.generatedAt,
    required this.totalSales,
    required this.totalOrders,
    required this.monthly,
    required this.topProducts,
    required this.uniqueCustomers,
    required this.newCustomers,
    this.averageRating,
    this.conversionRate,
    this.avgOrderValue,
    this.retentionRate,
    this.repeatPurchaseRate,
  });

  final String sellerName;
  final DateTime generatedAt;

  final int totalSales;

  final int totalOrders;

  final double? averageRating;

  final double? conversionRate;

  final List<SalesReportMonth> monthly;
  final List<SalesReportProduct> topProducts;

  final int uniqueCustomers;
  final int newCustomers;
  final int? avgOrderValue;
  final double? retentionRate;
  final double? repeatPurchaseRate;
}

class SalesReportPdf {
  const SalesReportPdf._();

  static Future<Uint8List> bytes(SalesReportData data) async {
    final kit = await PdfKit.load();
    final peak = data.monthly.fold<int>(0, (m, x) => x.revenue > m ? x.revenue : m);
    final doc = pw.Document(title: 'Sales report', author: 'Intellar');
    doc.addPage(pw.MultiPage(
      pageTheme: kit.page(),
      footer: (c) => kit.footer(c, 'Sales report  |  ${data.sellerName}'),
      build: (_) => [
        kit.header(
          title: 'Sales Report',
          subtitle: data.sellerName,
          meta: [('Generated', Formatters.shortDate(data.generatedAt))],
        ),
        kit.stats([
          ('Total sales', Formatters.myr(data.totalSales)),
          ('Orders', '${data.totalOrders}'),
          ('Average rating', _rating(data.averageRating)),
          ('Conversion', _percent(data.conversionRate)),
        ]),
        kit.section('Monthly sales'),
        if (data.monthly.isEmpty)
          pw.Text('No monthly data.', style: kit.s(9, color: PdfKit.muted))
        else
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfKit.line), borderRadius: pw.BorderRadius.circular(8)),
            child: pw.Column(children: [
              for (final m in data.monthly)
                pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(vertical: 3),
                  child: pw.Row(children: [
                    pw.SizedBox(width: 60, child: pw.Text('${Formatters.monthShort(m.month.month)} ${m.month.year}', style: kit.s(8.5))),
                    pw.Expanded(
                      child: pw.Row(children: [
                        pw.Expanded(
                          flex: peak == 0 ? 1 : (m.revenue * 1000 ~/ peak).clamp(1, 1000),
                          child: pw.Container(height: 10, decoration: pw.BoxDecoration(color: PdfKit.accent, borderRadius: pw.BorderRadius.circular(3))),
                        ),
                        pw.Expanded(flex: peak == 0 ? 1000 : ((peak - m.revenue) * 1000 ~/ peak).clamp(1, 1000), child: pw.SizedBox()),
                      ]),
                    ),
                    pw.SizedBox(width: 70, child: pw.Text(Formatters.myr(m.revenue), style: kit.s(8.5, bold: true), textAlign: pw.TextAlign.right)),
                  ]),
                ),
            ]),
          ),
        kit.section('Top products'),
        if (data.topProducts.isEmpty)
          pw.Text('No sales yet. Orders will appear here.', style: kit.s(9, color: PdfKit.muted))
        else
          kit.table(
            headers: ['#', 'Product', 'Units', 'Revenue'],
            flex: [1, 7, 2, 3],
            right: {2, 3},
            rows: [
              for (final (i, p) in data.topProducts.indexed)
                ['${i + 1}', pw.Text(kit.t(p.name), style: kit.s(9, bold: true)), '${p.units}', Formatters.myr(p.revenue)],
            ],
          ),
        kit.section('Customers'),
        kit.stats([
          ('Unique customers', '${data.uniqueCustomers}'),
          ('New (6 months)', '${data.newCustomers}'),
          ('Avg order value', data.avgOrderValue == null ? '-' : Formatters.myr(data.avgOrderValue!)),
          ('Repeat purchase', _percent(data.repeatPurchaseRate)),
        ]),
        pw.SizedBox(height: 8),
        kit.stats([('Retention rate', _percent(data.retentionRate))]),
        kit.note('Conversion rate = collected orders / all orders. Customer metrics come from your order history. '
            'Cancelled orders are excluded.'),
      ],
    ));
    return doc.save();
  }

  static Future<void> share(SalesReportData data) async {
    await Printing.sharePdf(
      bytes: await bytes(data),
      filename: 'sales-report-${_fileDate(data.generatedAt)}.pdf',
    );
  }

  static Future<void> print(SalesReportData data) async {
    await Printing.layoutPdf(
      name: 'Sales Report',
      onLayout: (format) => bytes(data),
    );
  }

  static String _fileDate(DateTime at) {
    final m = at.month.toString().padLeft(2, '0');
    final d = at.day.toString().padLeft(2, '0');
    return '${at.year}-$m-$d';
  }
}

String _percent(double? rate) => rate == null ? '-' : '${(rate * 100).round()}%';

String _rating(double? rating) => rating == null ? '-' : rating.toStringAsFixed(1);
