import 'dart:math' as math;

import 'package:vector_math/vector_math_64.dart';

enum FinishKind { floor, wall }

// World-space rectangle of a placed floor tile or wall panel. Used to refuse
// placements that would stack on top of an already placed finish — stacked
// patches z-fight and read as "multiple tiles together" in AR.
class FinishFootprint {
  FinishFootprint.floor({
    required Vector3 center,
    required double yaw,
    required double sizeM,
  }) : this._(FinishKind.floor, center, yaw, sizeM, sizeM);

  FinishFootprint.wall({
    required Vector3 center,
    required double yaw,
    required double widthM,
    required double heightM,
  }) : this._(FinishKind.wall, center, yaw, widthM, heightM);

  FinishFootprint._(this.kind, Vector3 center, this.yaw, this.widthM,
      this.heightM)
      : center = Vector3.copy(center);

  // Yaw convention matches placement_policy anchors: local +Z points at
  // (sin yaw, 0, cos yaw) — toward the camera for floors, out of the wall
  // for wall panels.
  factory FinishFootprint.fromTransform(
    FinishKind kind,
    Matrix4 transform, {
    required double widthM,
    required double heightM,
  }) {
    final z = transform.getColumn(2);
    return FinishFootprint._(
      kind,
      transform.getTranslation() + Vector3(0, kind == FinishKind.wall ? heightM / 2 : 0, 0),
      math.atan2(z.x, z.z),
      widthM,
      heightM,
    );
  }

  final FinishKind kind;

  final Vector3 center;

  final double yaw;

  // Floor patches: both sides lie in XZ (width along local X, height along
  // local Z). Wall panels: width runs along the wall, height is vertical.
  final double widthM;

  final double heightM;

  FinishFootprint withYaw(double newYaw) =>
      FinishFootprint._(kind, center, newYaw, widthM, heightM);

  FinishFootprint withCenter(Vector3 newCenter) =>
      FinishFootprint._(kind, newCenter, yaw, widthM, heightM);

  bool overlaps(FinishFootprint other, {double toleranceM = 0.005}) {
    if (other.kind != kind) {
      final wall = kind == FinishKind.wall ? this : other;
      final floor = kind == FinishKind.floor ? this : other;
      return _wallCrossesFloor(wall, floor, math.max(toleranceM, 0.03));
    }
    final delta = other.center - center;
    if (kind == FinishKind.floor) {
      if (delta.y.abs() >= 0.5) return false;
      return _obbOverlap(delta, other, toleranceM, vertical: false);
    }
    final n1 = _normal();
    final facing = n1.dot(other._normal());
    if (facing <= -0.7) return false;
    if (facing < 0.7) return _wallsCross(this, other, toleranceM);
    if (delta.dot(n1).abs() >= 0.3) return false;
    return _obbOverlap(delta, other, toleranceM, vertical: true);
  }

  // Panels on two different walls (e.g. at a corner): thin slabs that may
  // only meet edge to edge, never pass through each other.
  static bool _wallsCross(
      FinishFootprint a, FinishFootprint b, double toleranceM) {
    if ((a.center.y - b.center.y).abs() >=
        (a.heightM + b.heightM) / 2 - toleranceM) {
      return false;
    }
    final d = Vector3(b.center.x - a.center.x, 0, b.center.z - a.center.z);
    const halfThick = 0.025;
    final au = a._tangent(), av = a._normal();
    final bu = b._tangent(), bv = b._normal();
    for (final axis in [au, av, bu, bv]) {
      final e1 = a.widthM / 2 * au.dot(axis).abs() + halfThick * av.dot(axis).abs();
      final e2 = b.widthM / 2 * bu.dot(axis).abs() + halfThick * bv.dot(axis).abs();
      if (d.dot(axis).abs() >= e1 + e2 - toleranceM) return false;
    }
    return true;
  }

  static bool _wallCrossesFloor(
      FinishFootprint wall, FinishFootprint floor, double toleranceM) {
    final wallBottom = wall.center.y - wall.heightM / 2;
    if (wallBottom > floor.center.y + toleranceM) return false;
    if (wall.center.y + wall.heightM / 2 < floor.center.y - toleranceM) {
      return false;
    }
    final d = Vector3(floor.center.x - wall.center.x, 0,
        floor.center.z - wall.center.z);
    final wu = wall._tangent(), wv = wall._normal();
    final fu = floor._axisX(), fv = floor._axisZ();
    const halfThick = 0.025;
    for (final axis in [wu, wv, fu, fv]) {
      final dist = d.dot(axis).abs();
      final e1 = wall.widthM / 2 * wu.dot(axis).abs() +
          halfThick * wv.dot(axis).abs();
      final e2 = floor.widthM / 2 * fu.dot(axis).abs() +
          floor.heightM / 2 * fv.dot(axis).abs();
      if (dist >= e1 + e2 - toleranceM) return false;
    }
    return true;
  }

  // Tapping beside a tile drops the new one on top of it (it is centred on
  // the finger). Slide it flush against the nearest free side of the tile
  // it hits, aligned with that tile; null when no side is free nearby.
  static FinishFootprint? snapBeside(
      FinishFootprint want, List<FinishFootprint> placed,
      {double maxShiftM = 0.75}) {
    bool free(FinishFootprint c) => !placed.any((p) => c.overlaps(p));
    FinishFootprint? best;
    var bestDist = double.infinity;
    for (final e in placed) {
      if (e.kind != want.kind || !want.overlaps(e)) continue;
      if (want.kind == FinishKind.wall && e._normal().dot(want._normal()) < 0.7) {
        continue;
      }
      final u = want.kind == FinishKind.wall ? e._tangent() : e._axisX();
      final v = want.kind == FinishKind.wall ? Vector3(0, 1, 0) : e._axisZ();
      final du = (e.widthM + want.widthM) / 2;
      final dv = (e.heightM + want.heightM) / 2;
      final base = want.kind == FinishKind.floor
          ? Vector3(e.center.x, want.center.y, e.center.z)
          : e.center;
      for (final offset in [u * du, u * -du, v * dv, v * -dv]) {
        final c = FinishFootprint._(
            want.kind, base + offset, e.yaw, want.widthM, want.heightM);
        final d = (c.center - want.center).length;
        if (d > maxShiftM || d >= bestDist || !free(c)) continue;
        best = c;
        bestDist = d;
      }
    }
    return best;
  }

  // Anchor transform that reproduces this footprint (inverse of
  // [fromTransform]): yaw-only rotation, wall origin at the panel bottom.
  Matrix4 toTransform() => Matrix4.rotationY(yaw)
    ..setTranslation(center -
        Vector3(0, kind == FinishKind.wall ? heightM / 2 : 0, 0));

  Vector3 _normal() => Vector3(math.sin(yaw), 0, math.cos(yaw));

  Vector3 _tangent() => Vector3(math.cos(yaw), 0, -math.sin(yaw));

  // Separating-axis test for the two rectangles. [vertical] panels live in
  // the (tangent, Y) plane; floor patches in the (local X, local Z) plane.
  bool _obbOverlap(Vector3 delta, FinishFootprint other, double toleranceM,
      {required bool vertical}) {
    final u1 = vertical ? _tangent() : _axisX();
    final v1 = vertical ? Vector3(0, 1, 0) : _axisZ();
    final u2 = vertical ? other._tangent() : other._axisX();
    final v2 = vertical ? Vector3(0, 1, 0) : other._axisZ();
    final hu1 = widthM / 2;
    final hv1 = heightM / 2;
    final hu2 = other.widthM / 2;
    final hv2 = other.heightM / 2;
    for (final axis in [u1, v1, u2, v2]) {
      final dist = delta.dot(axis).abs();
      final e1 = hu1 * u1.dot(axis).abs() + hv1 * v1.dot(axis).abs();
      final e2 = hu2 * u2.dot(axis).abs() + hv2 * v2.dot(axis).abs();
      if (dist >= e1 + e2 - toleranceM) return false;
    }
    return true;
  }

  Vector3 _axisX() => Vector3(math.cos(yaw), 0, -math.sin(yaw));

  Vector3 _axisZ() => Vector3(math.sin(yaw), 0, math.cos(yaw));
}
