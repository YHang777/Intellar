import 'dart:typed_data';

import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/utils/formatters.dart';
import '../../features/customer/homeowner/data/design_report.dart';
import 'pdf_kit.dart';

class DesignReportPdf {
  const DesignReportPdf._();

  static Future<Uint8List> bytes(DesignReportData report) async {
    final kit = await PdfKit.load();
    final d = report.design;
    final e = report.expenses;
    String money(int? v) => e.hasData && v != null ? Formatters.myr(v) : '-';
    final doc = pw.Document(title: 'Design report ${d.name}', author: 'Intellar');
    doc.addPage(pw.MultiPage(
      pageTheme: kit.page(),
      footer: (c) => kit.footer(c, 'Design report  |  ${d.name}'),
      build: (_) => [
        kit.header(
          title: d.name.trim().isEmpty ? 'Design Report' : d.name,
          subtitle: 'Design report  |  ${d.roomTypeLabel}',
          meta: [('Generated', Formatters.shortDate(report.generatedAt)), ('Created', Formatters.shortDate(d.createdAt))],
        ),
        kit.stats([
          ('Total expenses', money(e.total)),
          ('Room size', '${d.widthCm.round()} x ${d.heightCm.round()} cm'),
          ('Items', '${report.items.length}'),
          ('Style', report.derivedStyle ?? 'Not specified'),
        ]),
        kit.section('Furniture estimate'),
        if (report.items.isEmpty)
          pw.Text('No furniture placed in this design yet.', style: kit.s(9, color: PdfKit.muted))
        else
          kit.table(
            headers: ['Item', 'Category', 'Listings', 'Estimated price'],
            flex: [5, 3, 2, 3],
            right: {2, 3},
            rows: [
              for (final i in report.items)
                [
                  pw.Text(kit.t(i.name), style: kit.s(9, bold: true)),
                  i.category,
                  '${i.matches}',
                  i.hasData ? Formatters.myr(i.estimatedPrice!) : 'No price data yet',
                ],
            ],
          ),
        pw.SizedBox(height: 10),
        kit.totals([
          ('Furniture', money(e.furniture)),
          ('Installation (est.)', money(e.installation)),
        ], grandLabel: 'Total expenses', grandValue: money(e.total)),
        kit.note('Prices are estimated from current marketplace listings (median). Installation is estimated at 10% of '
            'furniture cost. Orders are collected from the seller, so there is no delivery fee.'),
      ],
    ));
    return doc.save();
  }

  static Future<void> share(DesignReportData report) async {
    await Printing.sharePdf(
      bytes: await bytes(report),
      filename: _filename(report),
    );
  }

  static Future<void> print(DesignReportData report) async {
    await Printing.layoutPdf(
      name: _filename(report),
      onLayout: (format) => bytes(report),
    );
  }
}

String _filename(DesignReportData report) {
  final slug = report.design.name
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  final d = report.generatedAt;
  final stamp = '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
  return 'design-report-${slug.isEmpty ? 'design' : slug}-$stamp.pdf';
}
