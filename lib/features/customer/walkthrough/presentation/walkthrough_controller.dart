import 'dart:math';

import 'package:flutter/material.dart';

import '../../../../models/room_design.dart';
import '../../scanner/data/furniture_catalog.dart';
import '../../scanner/data/room_fit.dart';

// Pose + movement + placement for the walkthrough. Deliberately pure data
// behind ChangeNotifier: position/heading is the stream the 3D renderer
// consumes — only the rendering layer changes when VR arrives.
class WalkthroughController extends ChangeNotifier {
  WalkthroughController({required RoomDesign design})
      : roomW = design.widthCm,
        roomH = design.heightCm,
        walls = List.of(design.walls),
        interiorWalls = [for (final c in design.interiorWalls) List.of(c)],
        furniture = List.of(design.furniture) {
    walker = _findSpawn();
  }

  final double roomW;
  final double roomH;
  final List<Offset> walls;
  final List<List<Offset>> interiorWalls;
  final List<FurniturePlacement> furniture;

  // Room coords in cm (y grows south); heading in radians, 0 = east.
  late Offset walker;
  double heading = 0;
  double zoom = 1;

  static const stepCm = 30.0;
  static const walkerRadiusCm = 30.0; // shoulder clearance — 18 cm put the eye on the wall
  static const turnStepRad = pi / 12; // 15° per press — Street View feel
  static const walkOverHeightCm = 30.0; // rugs etc. — stepped on, not around

  bool _validSpot(Offset p, {Offset? escapeFrom}) {
    if (p.dx < walkerRadiusCm ||
        p.dy < walkerRadiusCm ||
        p.dx > roomW - walkerRadiusCm ||
        p.dy > roomH - walkerRadiusCm) {
      return false;
    }
    if (walls.length >= 3) {
      if (!pointInPolygon(p, walls)) return false;
      for (var i = 0; i < walls.length; i++) {
        final a = walls[i];
        final b = walls[(i + 1) % walls.length];
        if (distToSegment(p, a, b) < walkerRadiusCm) return false;
      }
    }
    // Interior walls are 10 cm slabs: keep the walker radius off each face.
    for (final (a, b) in interiorWallSegments(interiorWalls)) {
      if (distToSegment(p, a, b) < walkerRadiusCm + kInteriorWallHalfCm) {
        return false;
      }
    }
    return !_furnitureBlocked(p, escapeFrom);
  }

  // Standing inside a placed piece (it was just placed at your feet) always
  // lets you leave it — otherwise the piece traps the camera.
  bool _furnitureBlocked(Offset p, Offset? escapeFrom) {
    for (final f in furniture) {
      // Raised pieces (wall art, pendant lamps, tabletop decor) are above
      // the walker; rugs and other low pieces are stepped on.
      if (f.isRaised) continue;
      if ((f.heightCm ?? heightCmForFurniture(f.iconName)) < walkOverHeightCm) {
        continue;
      }
      final r = furnitureRect(f);
      if (escapeFrom != null && distToRect(escapeFrom, r) < walkerRadiusCm) {
        continue;
      }
      if (distToRect(p, r) < walkerRadiusCm) return true;
    }
    return false;
  }

  Offset _findSpawn() {
    final c = Offset(roomW / 2, roomH / 2);
    if (_validSpot(c)) return c;
    // Same ring walk the planner uses on a bad drop — spawn at the first
    // free spot instead of materializing inside a wall.
    final maxR = sqrt(roomW * roomW + roomH * roomH);
    for (var r = 5.0; r <= maxR; r += 5.0) {
      for (var i = 0; i < 16; i++) {
        final a = 2 * pi * i / 16;
        final cand = Offset(c.dx + cos(a) * r, c.dy + sin(a) * r);
        if (_validSpot(cand)) return cand;
      }
    }
    return c;
  }

  // First view of a room: stand just inside a corner or wall and face across
  // the floor toward the furniture (or the room centre when it is empty), so
  // the room reads at a glance instead of a wall filling the screen.
  void startAtOverviewIf(bool enabled) {
    if (enabled) startAtOverview();
  }

  void startAtOverview() {
    final grounded = [
      for (final f in furniture)
        if (!f.isRaised) furnitureRect(f).center,
    ];
    final target = grounded.isEmpty
        ? Offset(roomW / 2, roomH / 2)
        : grounded.reduce((a, b) => a + b) / grounded.length.toDouble();
    const inset = walkerRadiusCm + 30;
    final candidates = [
      const Offset(inset, inset),
      Offset(roomW - inset, inset),
      Offset(inset, roomH - inset),
      Offset(roomW - inset, roomH - inset),
      Offset(roomW / 2, inset),
      Offset(roomW / 2, roomH - inset),
      Offset(inset, roomH / 2),
      Offset(roomW - inset, roomH / 2),
    ];
    Offset? best;
    var bestScore = -1.0;
    for (final c in candidates) {
      if (!_validSpot(c)) continue;
      final score = (c - target).distance;
      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }
    if (best == null) return;
    walker = best;
    final d = target - best;
    if (d.distance > 1) heading = atan2(d.dy, d.dx);
    notifyListeners();
  }

  // Street View semantics: forward/back travel along wherever the camera
  // faces; the arrows only turn when you ask them to.
  void walk(double along) {
    if (along == 0) return;
    move(Offset(cos(heading) * along, sin(heading) * along));
  }

  void turn(double delta) {
    if (delta == 0) return;
    heading += delta;
    notifyListeners();
  }

  // One arrow press = one step; blocked moves slide along a single axis so
  // walking beside a wall keeps forward progress instead of stalling.
  void move(Offset dir) {
    if (dir == Offset.zero) return;
    final target = walker + dir * stepCm;
    Offset? next;
    if (_validSpot(target, escapeFrom: walker)) {
      next = target;
    } else if (_validSpot(Offset(target.dx, walker.dy), escapeFrom: walker)) {
      next = Offset(target.dx, walker.dy);
    } else if (_validSpot(Offset(walker.dx, target.dy), escapeFrom: walker)) {
      next = Offset(walker.dx, target.dy);
    }
    final turned = atan2(dir.dy, dir.dx) != heading;
    heading = atan2(dir.dy, dir.dx);
    if (next != null && next != walker) {
      walker = next;
      notifyListeners();
    } else if (turned) {
      notifyListeners();
    }
  }

  void setZoom(double z) {
    final clamped = z.clamp(0.6, 3.0);
    if (clamped == zoom) return;
    zoom = clamped;
    notifyListeners();
  }

  // Walker-centered drop target, settled by the planner's ring search so
  // the ghost always shows where the piece will actually land — on clear
  // floor, not inside another piece.
  FurniturePlacement resolveGhost(FurniturePlacement f) {
    final tl = Offset(
      walker.dx - footprintW(f) / 2,
      walker.dy - footprintH(f) / 2,
    );
    return resolveDrop(
      f.copyWith(x: tl.dx, y: tl.dy),
      roomW: roomW,
      roomH: roomH,
      walls: walls,
      others: furniture,
      interiorWalls: interiorWalls,
    );
  }

  // False when the piece cannot fit anywhere in this room at its current
  // orientation — the screen refuses the placement.
  bool ghostFits(FurniturePlacement f) => placementFits(resolveGhost(f), others: furniture,
      roomW: roomW, roomH: roomH, walls: walls, interiorWalls: interiorWalls);

  FurniturePlacement place(FurniturePlacement f) {
    final placed = resolveGhost(f);
    furniture.add(placed);
    notifyListeners();
    return placed;
  }
}
