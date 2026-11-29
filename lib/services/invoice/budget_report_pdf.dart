import 'dart:typed_data';

import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../core/utils/formatters.dart';
import '../../features/customer/budget/data/budget_estimates.dart';
import 'pdf_kit.dart';

class BudgetReportPdf {
  const BudgetReportPdf._();

  static Future<Uint8List> bytes({
    required String room,
    required int budgetRm,
    required List<EstimateLine> lines,
    required DateTime generatedAt,
    required bool ecoFriendly,
  }) async {
    final kit = await PdfKit.load();
    final total = estimateTotal(lines);
    final remaining = budgetRm - total;
    final doc = pw.Document(title: 'Budget report', author: 'Intellar');
    doc.addPage(pw.MultiPage(
      pageTheme: kit.page(),
      footer: (c) => kit.footer(c, 'Budget report  |  $room'),
      build: (_) => [
        kit.header(
          title: 'Budget Report',
          subtitle: '$room renovation',
          meta: [('Generated', Formatters.shortDate(generatedAt)), ('Lines', '${lines.length}')],
        ),
        kit.stats([
          ('Budget', Formatters.myr(budgetRm)),
          ('Total estimate', Formatters.myr(total)),
          (remaining >= 0 ? 'Remaining' : 'Over budget by', Formatters.myr(remaining.abs())),
        ]),
        if (budgetRm > 0) ...[
          pw.SizedBox(height: 10),
          pw.ClipRRect(
            horizontalRadius: 4,
            verticalRadius: 4,
            child: pw.Container(
              height: 8,
              color: PdfKit.zebra,
              child: pw.Row(children: [
                pw.Expanded(
                  flex: (total.clamp(0, budgetRm) * 1000 ~/ budgetRm).clamp(1, 1000),
                  child: pw.Container(color: remaining >= 0 ? PdfKit.accent : PdfKit.danger),
                ),
                if (total < budgetRm) pw.Expanded(flex: ((budgetRm - total) * 1000 ~/ budgetRm).clamp(1, 1000), child: pw.SizedBox()),
              ]),
            ),
          ),
        ],
        kit.section('Cost breakdown'),
        kit.table(
          headers: ['Item', 'Material', 'Seller', 'Listings', 'Price'],
          flex: [5, 3, 3, 2, 3],
          right: {3, 4},
          rows: [
            for (final l in lines)
              [
                pw.Text(kit.t(l.label), style: kit.s(9, bold: true)),
                l.material ?? '-',
                l.supplier ?? '-',
                '${l.matches}',
                l.hasData ? Formatters.myr(l.price!) : 'No price data yet',
              ],
          ],
        ),
        pw.SizedBox(height: 10),
        kit.totals([], grandLabel: 'Total estimate', grandValue: Formatters.myr(total)),
        kit.note('Prices are the lowest active listing per category${ecoFriendly ? ' (eco-friendly listings only)' : ''}. '
            "A line shows 'No price data yet' when the catalogue has no matching listing."),
      ],
    ));
    return doc.save();
  }

  static Future<void> share({
    required String room,
    required int budgetRm,
    required List<EstimateLine> lines,
    required DateTime generatedAt,
    required bool ecoFriendly,
  }) async {
    await Printing.sharePdf(
      bytes: await bytes(
        room: room,
        budgetRm: budgetRm,
        lines: lines,
        generatedAt: generatedAt,
        ecoFriendly: ecoFriendly,
      ),
      filename: _filename(room, generatedAt),
    );
  }

  static Future<void> print({
    required String room,
    required int budgetRm,
    required List<EstimateLine> lines,
    required DateTime generatedAt,
    required bool ecoFriendly,
  }) async {
    await Printing.layoutPdf(
      name: _filename(room, generatedAt),
      onLayout: (format) => bytes(
        room: room,
        budgetRm: budgetRm,
        lines: lines,
        generatedAt: generatedAt,
        ecoFriendly: ecoFriendly,
      ),
    );
  }
}

String _filename(String room, DateTime generatedAt) {
  final slug = room
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  final d = generatedAt;
  final stamp = '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
  return 'budget-report-${slug.isEmpty ? 'room' : slug}-$stamp.pdf';
}
