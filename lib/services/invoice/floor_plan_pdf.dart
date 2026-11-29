import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/utils/formatters.dart';
import '../../features/customer/ar/data/glb_generator.dart' show FloorFinishType;
import '../../features/customer/ar/data/room_finishes.dart';
import '../../features/customer/scanner/data/room_fit.dart' show footprintW, footprintH;
import '../../models/room_design.dart';
import 'pdf_kit.dart';

// One captured 3D view of the design (JPEG/PNG bytes from the planner).
typedef PlanView = ({String label, Uint8List bytes});

List<Offset> planOutline(RoomDesign d) => d.walls.isNotEmpty
    ? d.walls
    : [Offset.zero, Offset(d.widthCm, 0), Offset(d.widthCm, d.heightCm), Offset(0, d.heightCm)];

String _roomTypeLabel(String t) =>
    t.split('_').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ');

PdfColor _argb(int argb) => PdfColor.fromInt(argb | 0xFF000000);

PdfColor _shade(PdfColor c, double f) =>
    PdfColor((c.red * f).clamp(0, 1), (c.green * f).clamp(0, 1), (c.blue * f).clamp(0, 1));

// [views]: 3D pictures from the planner (empty = plan pages only).
// [priceOf]: catalogue price in RM for a placed piece, null when unknown.
Future<Uint8List> floorPlanPdf(
  RoomDesign d, {
  List<PlanView> views = const [],
  int? Function(FurniturePlacement)? priceOf,
}) async {
  final kit = await PdfKit.load();
  final finish = finishSelectionFrom(d);
  final floorColor = _argb(finish.floorColorArgb);
  final wallColor = _argb(finish.wallColorArgb);
  final floorName =
      '${RoomFinishCatalog.colorName(finish.floorColorArgb, RoomFinishCatalog.colorsForFloor(finish.floorType))} '
      '${RoomFinishCatalog.floorLabel(finish.floorType)}';
  final wallName =
      '${RoomFinishCatalog.colorName(finish.wallColorArgb, RoomFinishCatalog.colorsForWall(finish.wallType))} '
      '${RoomFinishCatalog.wallLabel(finish.wallType)}';

  final images = await PdfKit.images(d.furniture.map((f) => f.imageUrl ?? ''));
  for (final f in d.furniture) {
    final asset = f.imageAsset;
    if (asset == null || asset.isEmpty || images.containsKey(asset)) continue;
    try {
      images[asset] = pw.MemoryImage((await rootBundle.load(asset)).buffer.asUint8List());
    } catch (_) {}
  }
  pw.ImageProvider? imageOf(FurniturePlacement f) =>
      images[f.imageUrl ?? ''] ?? images[f.imageAsset ?? ''];

  final prices = [for (final f in d.furniture) priceOf?.call(f)];
  final priced = prices.whereType<int>();
  final total = priced.fold<int>(0, (s, p) => s + p);
  final area = d.widthCm * d.heightCm / 10000;
  final title = d.name.trim().isEmpty ? 'Room Design' : d.name;
  final subtitle = '${_roomTypeLabel(d.roomType)}  |  ${d.widthCm.round()} x ${d.heightCm.round()} cm';

  pw.Widget header() => kit.header(
        title: title,
        subtitle: subtitle,
        meta: [('Updated', Formatters.shortDate(d.updatedAt)), ('Items', '${d.furniture.length}')],
      );

  final doc = pw.Document(title: 'Floor plan $title', author: 'Intellar');
  final theme = kit.page();
  final availW = theme.pageFormat.width -
      (theme.margin?.horizontal ?? (theme.pageFormat.marginLeft + theme.pageFormat.marginRight));

  // ── Page 1: the design in 3D ──
  if (views.isNotEmpty) {
    doc.addPage(pw.Page(
      pageTheme: theme,
      build: (ctx) {
        final shots = views.take(4).toList();
        const gap = 10.0;
        final colW = (availW - gap) / 2;
        pw.Widget shot(PlanView v, double w, double h) => pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Container(
                  width: w,
                  height: h,
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfKit.line),
                    borderRadius: pw.BorderRadius.circular(8),
                  ),
                  child: pw.ClipRRect(
                    horizontalRadius: 8,
                    verticalRadius: 8,
                    child: pw.Image(pw.MemoryImage(v.bytes), fit: pw.BoxFit.cover, width: w, height: h),
                  ),
                ),
                pw.SizedBox(height: 4),
                pw.Text(kit.t(v.label), style: kit.s(8.5, bold: true)),
              ],
            );
        final heroH = colW * 0.95;
        final smallH = colW * 0.8;
        return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          header(),
          kit.stats([
            ('Room size', '${d.widthCm.round()} x ${d.heightCm.round()} cm'),
            ('Floor area', '${area.toStringAsFixed(1)} m2'),
            ('Furniture', '${d.furniture.length} pieces'),
            ('Furniture cost', priced.isEmpty ? '-' : Formatters.myr(total)),
          ]),
          kit.section('Your design in 3D'),
          pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            shot(shots[0], colW, heroH),
            if (shots.length > 1) ...[pw.SizedBox(width: gap), shot(shots[1], colW, heroH)],
          ]),
          if (shots.length > 2) ...[
            pw.SizedBox(height: 10),
            pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              shot(shots[2], colW, smallH),
              if (shots.length > 3) ...[pw.SizedBox(width: gap), shot(shots[3], colW, smallH)],
            ]),
          ],
          pw.Spacer(),
          pw.Text(kit.t('Floor: $floorName   |   Walls: $wallName'), style: kit.s(8, color: PdfKit.muted)),
        ]);
      },
    ));
  }

  // ── Page 2: plan to scale + furniture list ──
  doc.addPage(pw.MultiPage(
    pageTheme: theme,
    footer: (c) => kit.footer(c, 'Floor plan  |  $title'),
    build: (ctx) => [
      if (views.isEmpty) ...[
        header(),
        kit.stats([
          ('Room size', '${d.widthCm.round()} x ${d.heightCm.round()} cm'),
          ('Floor area', '${area.toStringAsFixed(1)} m2'),
          ('Furniture', '${d.furniture.length} pieces'),
          ('Furniture cost', priced.isEmpty ? '-' : Formatters.myr(total)),
        ]),
      ],
      kit.section('Floor plan (to scale)'),
      _planDrawing(d, kit, availW - 18,
          floorColor: floorColor, wallColor: wallColor, floorType: finish.floorType, imageOf: imageOf),
      pw.SizedBox(height: 6),
      pw.Row(children: [
        _legendSwatch(floorColor, kit, 'Floor: $floorName'),
        pw.SizedBox(width: 14),
        _legendSwatch(wallColor, kit, 'Walls: $wallName'),
      ]),
      if (d.furniture.isNotEmpty) ...[
        kit.section('Furniture in this design'),
        kit.table(
          headers: ['Item', 'Size (W x D)', 'Placed at', 'Price'],
          flex: [6, 3, 3, 2],
          right: {3},
          images: [for (final f in d.furniture) imageOf(f)],
          rows: [
            for (final (i, f) in d.furniture.indexed)
              [
                pw.Text(kit.t('${i + 1}.  ${f.name}'), style: kit.s(9, bold: true)),
                '${f.width.round()} x ${f.height.round()} cm',
                '${(f.x / 100).toStringAsFixed(1)} m, ${(f.y / 100).toStringAsFixed(1)} m'
                    '${f.rotation % 360 == 0 ? '' : '  (turned ${f.rotation.round() % 360} deg)'}',
                prices[i] == null ? '-' : Formatters.myr(prices[i]!),
              ],
          ],
        ),
        if (priced.isNotEmpty)
          pw.Container(
            margin: const pw.EdgeInsets.only(top: 8),
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: pw.BoxDecoration(color: PdfKit.accent, borderRadius: pw.BorderRadius.circular(6)),
            child: pw.Row(children: [
              pw.Expanded(
                child: pw.Text(kit.t('Furniture total  (${priced.length} of ${d.furniture.length} pieces priced)'),
                    style: kit.s(9.5, color: PdfColors.white, bold: true)),
              ),
              pw.Text(kit.t(Formatters.myr(total)), style: kit.s(11, color: PdfColors.white, bold: true)),
            ]),
          ),
        kit.note('Positions are measured from the top-left corner of the plan. Prices are current marketplace '
            'prices; pieces from the built-in catalogue show "-".'),
      ],
    ],
  ));
  return doc.save();
}

pw.Widget _legendSwatch(PdfColor c, PdfKit kit, String label) => pw.Row(children: [
      pw.Container(
        width: 10,
        height: 10,
        decoration: pw.BoxDecoration(
          color: c,
          border: pw.Border.all(color: PdfKit.line, width: 0.5),
          borderRadius: pw.BorderRadius.circular(2),
        ),
      ),
      pw.SizedBox(width: 5),
      pw.Text(kit.t(label), style: kit.s(8, color: PdfKit.muted)),
    ]);

pw.Widget _planDrawing(
  RoomDesign d,
  PdfKit kit,
  double maxW, {
  required PdfColor floorColor,
  required PdfColor wallColor,
  required FloorFinishType floorType,
  required pw.ImageProvider? Function(FurniturePlacement) imageOf,
}) {
  final outline = planOutline(d);
  var minX = 0.0, minY = 0.0, maxX = d.widthCm, maxY = d.heightCm;
  for (final p in [...outline, ...d.interiorWalls.expand((c) => c)]) {
    minX = math.min(minX, p.dx);
    minY = math.min(minY, p.dy);
    maxX = math.max(maxX, p.dx);
    maxY = math.max(maxY, p.dy);
  }
  const pad = 26.0;
  const maxH = 300.0;
  final spanX = maxX - minX, spanY = maxY - minY;
  final scale = math.min((maxW - pad * 2) / spanX, (maxH - pad * 2) / spanY);
  final w = spanX * scale + pad * 2;
  final h = spanY * scale + pad * 2;
  double sx(double x) => pad + (x - minX) * scale;
  double sy(double y) => pad + (y - minY) * scale;
  final wallDark = _shade(wallColor, 0.45);
  final lineColor = _shade(floorColor, 0.82);

  final painter = pw.CustomPaint(
    size: PdfPoint(w, h),
    painter: (canvas, size) {
      // PDF space is y-up: flip so plan y (down) maps onto the page.
      double py(double y) => size.y - sy(y);
      void path(List<Offset> pts, {bool close = true}) {
        canvas.moveTo(sx(pts.first.dx), py(pts.first.dy));
        for (final p in pts.skip(1)) {
          canvas.lineTo(sx(p.dx), py(p.dy));
        }
        if (close) canvas.closePath();
      }

      // Floor fill + finish pattern clipped to the room.
      canvas
        ..saveContext()
        ..setFillColor(floorColor);
      path(outline);
      canvas.fillPath();
      path(outline);
      canvas.clipPath();
      canvas
        ..setStrokeColor(lineColor)
        ..setLineWidth(0.5);
      final step = switch (floorType) {
        FloorFinishType.woodPlanks => 18.0,
        FloorFinishType.parquet => 30.0,
        FloorFinishType.ceramicTiles => 60.0,
        FloorFinishType.cement => 0.0,
      };
      if (step > 0) {
        for (var y = minY; y <= maxY; y += step) {
          canvas
            ..moveTo(sx(minX), py(y))
            ..lineTo(sx(maxX), py(y));
        }
        if (floorType != FloorFinishType.woodPlanks) {
          for (var x = minX; x <= maxX; x += step) {
            canvas
              ..moveTo(sx(x), py(minY))
              ..lineTo(sx(x), py(maxY));
          }
        } else {
          // Staggered plank joints.
          var row = 0;
          for (var y = minY; y <= maxY; y += step, row++) {
            for (var x = minX + (row.isOdd ? 60 : 0); x <= maxX; x += 120) {
              canvas
                ..moveTo(sx(x), py(y))
                ..lineTo(sx(x), py(math.min(maxY, y + step)));
            }
          }
        }
        canvas.strokePath();
      }
      canvas.restoreContext();

      // Walls.
      canvas
        ..setStrokeColor(wallDark)
        ..setLineWidth(math.max(4.0, 12 * scale))
        ..setLineJoin(PdfLineJoin.miter);
      path(outline);
      canvas.strokePath();
      canvas.setLineWidth(math.max(3.0, 8 * scale));
      for (final chain in d.interiorWalls) {
        if (chain.length < 2) continue;
        path(chain, close: false);
        canvas.strokePath();
      }
    },
  );

  pw.Widget piece(int i, FurniturePlacement f) {
    final fw = footprintW(f) * scale, fh = footprintH(f) * scale;
    final img = imageOf(f);
    return pw.Positioned(
      left: sx(f.x),
      top: sy(f.y),
      child: pw.Container(
        width: fw,
        height: fh,
        decoration: pw.BoxDecoration(
          color: const PdfColor(1, 1, 1, 0.92),
          border: pw.Border.all(color: PdfKit.accent, width: 0.9),
          borderRadius: pw.BorderRadius.circular(2),
        ),
        child: pw.Stack(children: [
          if (img != null && math.min(fw, fh) > 10)
            pw.Positioned.fill(
              child: pw.Padding(
                padding: const pw.EdgeInsets.all(2),
                child: pw.Center(child: pw.Image(img, fit: pw.BoxFit.contain)),
              ),
            )
          else if (fw > 24 && fh > 12)
            pw.Positioned.fill(
              child: pw.Center(
                child: pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 2),
                  child: pw.Text(kit.t(f.name),
                      maxLines: 2, textAlign: pw.TextAlign.center, style: kit.s(6, color: PdfKit.ink)),
                ),
              ),
            ),
          pw.Positioned(
            left: 1.5,
            top: 1.5,
            child: pw.Container(
              padding: const pw.EdgeInsets.symmetric(horizontal: 2.5, vertical: 0.5),
              decoration: pw.BoxDecoration(color: PdfKit.ink, borderRadius: pw.BorderRadius.circular(3)),
              child: pw.Text('${i + 1}', style: kit.s(6, color: PdfColors.white, bold: true)),
            ),
          ),
        ]),
      ),
    );
  }

  // Scale bar: 1 m.
  final meter = 100 * scale;
  return pw.Container(
    padding: const pw.EdgeInsets.all(8),
    decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfKit.line), borderRadius: pw.BorderRadius.circular(8)),
    child: pw.Column(children: [
      pw.Center(
        child: pw.SizedBox(
          width: w,
          height: h,
          child: pw.Stack(children: [
            painter,
            for (final (i, f) in d.furniture.indexed) piece(i, f),
            // Width along the top, depth down the left.
            pw.Positioned(
              left: sx(minX),
              top: 4,
              child: pw.SizedBox(
                width: spanX * scale,
                child: pw.Text(kit.t('${spanX.round()} cm'),
                    textAlign: pw.TextAlign.center, style: kit.s(7.5, color: PdfKit.muted, bold: true)),
              ),
            ),
            pw.Positioned(
              left: 4,
              top: sy(minY),
              child: pw.SizedBox(
                height: spanY * scale,
                child: pw.Center(
                  child: pw.Transform.rotateBox(
                    angle: math.pi / 2,
                    child: pw.Text(kit.t('${spanY.round()} cm'),
                        softWrap: false, style: kit.s(7.5, color: PdfKit.muted, bold: true)),
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
      pw.SizedBox(height: 4),
      pw.Row(mainAxisAlignment: pw.MainAxisAlignment.center, children: [
        pw.Container(
          width: meter,
          height: 4,
          decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfKit.ink, width: 0.8)),
        ),
        pw.SizedBox(width: 5),
        pw.Text('1 m', style: kit.s(7, color: PdfKit.muted)),
        pw.SizedBox(width: 14),
        pw.Text(kit.t('Numbers match the furniture list below'), style: kit.s(7, color: PdfKit.muted)),
      ]),
    ]),
  );
}
