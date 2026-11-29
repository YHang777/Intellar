import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

class PdfKit {
  PdfKit._(this.theme, this.logo, this._hasFonts);

  final pw.ThemeData theme;
  final pw.ImageProvider? logo;
  final bool _hasFonts;

  static const ink = PdfColor.fromInt(0xFF1A1A2E);
  static const accent = PdfColor.fromInt(0xFF2E7D32);
  static const accentSoft = PdfColor.fromInt(0xFFE8F3EA);
  static const muted = PdfColor.fromInt(0xFF6B7280);
  static const line = PdfColor.fromInt(0xFFE5E7EB);
  static const zebra = PdfColor.fromInt(0xFFF8F9FA);
  static const danger = PdfColor.fromInt(0xFFDC2626);

  static Future<PdfKit> load() async {
    pw.Font? regular, semi, bold;
    try {
      regular = pw.Font.ttf(await rootBundle.load('assets/fonts/Poppins-Regular.ttf'));
      semi = pw.Font.ttf(await rootBundle.load('assets/fonts/Poppins-SemiBold.ttf'));
      bold = pw.Font.ttf(await rootBundle.load('assets/fonts/Poppins-Bold.ttf'));
    } catch (_) {}
    pw.ImageProvider? logo;
    try {
      logo = pw.MemoryImage(
          (await rootBundle.load('assets/images/app_logo.png')).buffer.asUint8List());
    } catch (_) {}
    final theme = regular == null
        ? pw.ThemeData.base()
        : pw.ThemeData.withFont(base: regular, bold: bold ?? semi, italic: regular, boldItalic: bold);
    return PdfKit._(theme, logo, regular != null);
  }

  String t(Object? v) {
    final s = v?.toString() ?? '';
    if (_hasFonts) return s;
    return s
        .replaceAll(RegExp('[–—−]'), '-')
        .replaceAll('×', 'x')
        .replaceAll('·', '|')
        .replaceAll(RegExp(r'[^\x20-\x7E\n]'), '');
  }

  pw.TextStyle s(double size, {PdfColor color = ink, bool bold = false, double? spacing}) =>
      pw.TextStyle(
        fontSize: size,
        color: color,
        fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
        letterSpacing: spacing,
      );

  pw.PageTheme page({bool landscape = false}) => pw.PageTheme(
        theme: theme,
        pageFormat: landscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(36, 32, 36, 28),
        buildBackground: (_) => pw.FullPage(
          ignoreMargins: true,
          child: pw.Align(
            alignment: pw.Alignment.topCenter,
            child: pw.Container(height: 6, color: accent),
          ),
        ),
      );

  pw.Widget header({
    required String title,
    String? subtitle,
    List<(String, String)> meta = const [],
  }) {
    return pw.Column(children: [
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          if (logo != null) ...[
            pw.ClipOval(child: pw.Image(logo!, width: 46, height: 46)),
            pw.SizedBox(width: 12),
          ],
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('INTELLAR', style: s(9, color: accent, bold: true, spacing: 2)),
                pw.Text('AI & AR Interior Design', style: s(8, color: muted)),
                pw.SizedBox(height: 8),
                pw.Text(t(title), style: s(20, bold: true)),
                if (subtitle != null && subtitle.isNotEmpty)
                  pw.Text(t(subtitle), style: s(9.5, color: muted)),
              ],
            ),
          ),
          if (meta.isNotEmpty)
            pw.Container(
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                color: zebra,
                border: pw.Border.all(color: line),
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  for (final (k, v) in meta)
                    pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
                      child: pw.Row(mainAxisSize: pw.MainAxisSize.min, children: [
                        pw.Text('${t(k)}  ', style: s(8, color: muted)),
                        pw.Text(t(v), style: s(8.5, bold: true)),
                      ]),
                    ),
                ],
              ),
            ),
        ],
      ),
      pw.SizedBox(height: 14),
      pw.Divider(height: 1, thickness: 0.8, color: line),
      pw.SizedBox(height: 14),
    ]);
  }

  pw.Widget cards(List<(String, List<String>)> items) => pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) pw.SizedBox(width: 10),
            pw.Expanded(
              child: pw.Container(
                padding: const pw.EdgeInsets.all(10),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: line),
                  borderRadius: pw.BorderRadius.circular(8),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(t(items[i].$1).toUpperCase(),
                        style: s(7.5, color: accent, bold: true, spacing: 1)),
                    pw.SizedBox(height: 4),
                    for (final (j, l) in items[i].$2.where((x) => x.trim().isNotEmpty).indexed)
                      pw.Text(t(l), style: j == 0 ? s(10, bold: true) : s(8.5, color: muted)),
                  ],
                ),
              ),
            ),
          ],
        ],
      );

  pw.Widget stats(List<(String, String)> items) => pw.Row(children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) pw.SizedBox(width: 8),
          pw.Expanded(
            child: pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: pw.BoxDecoration(
                color: i == 0 ? accentSoft : zebra,
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
                pw.Text(t(items[i].$1), style: s(7.5, color: muted)),
                pw.SizedBox(height: 2),
                pw.Text(t(items[i].$2), style: s(12, bold: true, color: i == 0 ? accent : ink)),
              ]),
            ),
          ),
        ],
      ]);

  pw.Widget section(String title) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 14, bottom: 6),
        child: pw.Row(children: [
          pw.Container(width: 3, height: 12, color: accent),
          pw.SizedBox(width: 6),
          pw.Text(t(title), style: s(11, bold: true)),
        ]),
      );

  pw.Widget table({
    required List<String> headers,
    required List<List<Object?>> rows,
    List<int>? flex,
    Set<int> right = const {},
    List<pw.ImageProvider?>? images,
  }) {
    final f = flex ?? List.filled(headers.length, 1);
    final withImg = images != null;
    pw.Widget cell(Object? v, int i, {bool head = false}) {
      final w = v is pw.Widget
          ? v
          : pw.Text(t(v),
              style: head ? s(7.5, color: PdfColors.white, bold: true, spacing: 0.5) : s(8.5),
              textAlign: right.contains(i) ? pw.TextAlign.right : pw.TextAlign.left);
      return pw.Expanded(
        flex: f[i],
        child: pw.Padding(padding: const pw.EdgeInsets.symmetric(horizontal: 4), child: w),
      );
    }

    return pw.Column(children: [
      pw.Container(
        padding: const pw.EdgeInsets.symmetric(vertical: 7, horizontal: 4),
        decoration: pw.BoxDecoration(color: ink, borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Row(children: [
          if (withImg) pw.SizedBox(width: 40),
          for (var i = 0; i < headers.length; i++) cell(headers[i].toUpperCase(), i, head: true),
        ]),
      ),
      for (var r = 0; r < rows.length; r++)
        pw.Container(
          padding: pw.EdgeInsets.symmetric(vertical: withImg ? 5 : 6, horizontal: 4),
          decoration: pw.BoxDecoration(
            color: r.isOdd ? zebra : null,
            border: const pw.Border(bottom: pw.BorderSide(color: line, width: 0.5)),
          ),
          child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
            if (withImg)
              pw.Padding(
                padding: const pw.EdgeInsets.only(right: 6),
                child: thumb(r < images.length ? images[r] : null),
              ),
            for (var i = 0; i < headers.length; i++) cell(i < rows[r].length ? rows[r][i] : '', i),
          ]),
        ),
    ]);
  }

  pw.Widget thumb(pw.ImageProvider? img, {double size = 34}) => pw.Container(
        width: size,
        height: size,
        decoration: pw.BoxDecoration(
          color: zebra,
          border: pw.Border.all(color: line, width: 0.5),
          borderRadius: pw.BorderRadius.circular(5),
        ),
        child: img == null
            ? pw.Center(child: pw.Text('-', style: s(8, color: muted)))
            : pw.ClipRRect(
                horizontalRadius: 5,
                verticalRadius: 5,
                child: pw.Image(img, fit: pw.BoxFit.cover, width: size, height: size)),
      );

  pw.Widget totals(List<(String, String)> lines, {String? grandLabel, String? grandValue}) =>
      pw.Row(children: [
        pw.Spacer(flex: 5),
        pw.Expanded(
          flex: 4,
          child: pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: line),
              borderRadius: pw.BorderRadius.circular(8),
            ),
            child: pw.Column(children: [
              for (final (k, v) in lines)
                pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(vertical: 2),
                  child: pw.Row(children: [
                    pw.Expanded(child: pw.Text(t(k), style: s(9, color: muted))),
                    pw.Text(t(v), style: s(9)),
                  ]),
                ),
              if (grandLabel != null) ...[
                pw.SizedBox(height: 6),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: pw.BoxDecoration(color: accent, borderRadius: pw.BorderRadius.circular(6)),
                  child: pw.Row(children: [
                    pw.Expanded(child: pw.Text(t(grandLabel), style: s(10, color: PdfColors.white, bold: true))),
                    pw.Text(t(grandValue ?? ''), style: s(12, color: PdfColors.white, bold: true)),
                  ]),
                ),
              ],
            ]),
          ),
        ),
      ]);

  pw.Widget badge(String text, {PdfColor color = accent}) => pw.Row(mainAxisSize: pw.MainAxisSize.min, children: [pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: color, width: 0.7),
          borderRadius: pw.BorderRadius.circular(8),
        ),
        child: pw.Text(t(text), style: s(7, color: color, bold: true)),
      )]);

  pw.Widget note(String text) => pw.Container(
        width: double.infinity,
        margin: const pw.EdgeInsets.only(top: 14),
        padding: const pw.EdgeInsets.all(9),
        decoration: pw.BoxDecoration(color: zebra, borderRadius: pw.BorderRadius.circular(6)),
        child: pw.Text(t(text), style: s(8, color: muted)),
      );

  pw.Widget footer(pw.Context c, String left) => pw.Container(
        margin: const pw.EdgeInsets.only(top: 10),
        padding: const pw.EdgeInsets.only(top: 6),
        decoration: const pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(color: line, width: 0.5))),
        child: pw.Row(children: [
          pw.Expanded(child: pw.Text(t(left), style: s(7.5, color: muted))),
          pw.Text('Page ${c.pageNumber} of ${c.pagesCount}', style: s(7.5, color: muted)),
        ]),
      );

  static String thumbUrl(String url) {
    if (url.contains('res.cloudinary.com') && url.contains('/upload/')) {
      return url.replaceFirst('/upload/', '/upload/f_jpg,w_160,h_160,c_fill,q_75/');
    }
    return url;
  }

  static Future<Map<String, pw.ImageProvider>> Function(Iterable<String>)? debugImageLoader;

  static Future<Map<String, pw.ImageProvider>> images(Iterable<String> urls,
      {http.Client? client}) async {
    final loader = debugImageLoader;
    if (loader != null) return loader(urls);
    final c = client ?? http.Client();
    final out = <String, pw.ImageProvider>{};
    try {
      await Future.wait({
        for (final u in urls)
          if (u.startsWith('http')) u,
      }.map((u) async {
        try {
          final res = await c.get(Uri.parse(thumbUrl(u))).timeout(const Duration(seconds: 8));
          final b = res.bodyBytes;
          final jpg = b.length > 3 && b[0] == 0xFF && b[1] == 0xD8;
          final png = b.length > 8 && b[0] == 0x89 && b[1] == 0x50;
          if (res.statusCode == 200 && (jpg || png)) out[u] = pw.MemoryImage(Uint8List.fromList(b));
        } catch (_) {}
      }));
    } finally {
      if (client == null) c.close();
    }
    return out;
  }
}
