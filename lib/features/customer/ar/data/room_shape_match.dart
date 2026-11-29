import 'dart:math' as math;

class WallLine {
  const WallLine(this.x1, this.z1, this.x2, this.z2);

  factory WallLine.fromList(List<dynamic> v) => WallLine(
        (v[0] as num).toDouble(),
        (v[1] as num).toDouble(),
        (v[2] as num).toDouble(),
        (v[3] as num).toDouble(),
      );

  final double x1, z1, x2, z2;

  List<double> toList() => [x1, z1, x2, z2];

  double get length => math.sqrt(math.pow(x2 - x1, 2) + math.pow(z2 - z1, 2));

  double get angle {
    var a = math.atan2(z2 - z1, x2 - x1) % math.pi;
    if (a < 0) a += math.pi;
    return a;
  }

  double get midX => (x1 + x2) / 2;
  double get midZ => (z1 + z2) / 2;

  WallLine transformed(RoomPose p) {
    final c = math.cos(p.yaw), s = math.sin(p.yaw);
    return WallLine(
      c * x1 - s * z1 + p.x,
      s * x1 + c * z1 + p.z,
      c * x2 - s * z2 + p.x,
      s * x2 + c * z2 + p.z,
    );
  }

  double distanceToSegment(double px, double pz) {
    final dx = x2 - x1, dz = z2 - z1;
    final len2 = dx * dx + dz * dz;
    final t = len2 < 1e-12
        ? 0.0
        : (((px - x1) * dx + (pz - z1) * dz) / len2).clamp(0.0, 1.0);
    final cx = x1 + t * dx, cz = z1 + t * dz;
    return math.sqrt(math.pow(px - cx, 2) + math.pow(pz - cz, 2));
  }

  double distanceToLine(double px, double pz) {
    final dx = x2 - x1, dz = z2 - z1;
    final len = length;
    if (len < 1e-9) return math.sqrt(math.pow(px - x1, 2) + math.pow(pz - z1, 2));
    return ((px - x1) * dz - (pz - z1) * dx).abs() / len;
  }
}

class RoomPose {
  const RoomPose(this.yaw, this.x, this.z);
  final double yaw, x, z;
}

class RoomShapeMatch {
  const RoomShapeMatch(this.pose, this.matchedWalls, this.meanErrorM);
  final RoomPose pose;
  final int matchedWalls;
  final double meanErrorM;
}

double _angleGap(double a, double b) {
  var d = (a - b).abs() % math.pi;
  if (d > math.pi / 2) d = math.pi - d;
  return d;
}

(double, double)? _intersect(WallLine a, WallLine b) {
  final d1x = a.x2 - a.x1, d1z = a.z2 - a.z1;
  final d2x = b.x2 - b.x1, d2z = b.z2 - b.z1;
  final den = d1x * d2z - d1z * d2x;
  if (den.abs() < 1e-9) return null;
  final t = ((b.x1 - a.x1) * d2z - (b.z1 - a.z1) * d2x) / den;
  return (a.x1 + t * d1x, a.z1 + t * d1z);
}

const _angleTol = 10 * math.pi / 180;

({int count, double length, double error}) _score(
    List<WallLine> saved, List<WallLine> live, RoomPose pose, double maxErr) {
  final moved = [for (final w in saved) w.transformed(pose)];
  var count = 0;
  var length = 0.0;
  var error = 0.0;
  for (final l in live) {
    double? best;
    for (final t in moved) {
      if (_angleGap(t.angle, l.angle) > _angleTol) continue;
      final e = math.max(t.distanceToSegment(l.x1, l.z1),
          t.distanceToSegment(l.x2, l.z2));
      if (e <= maxErr && (best == null || e < best)) best = e;
    }
    if (best != null) {
      count++;
      length += l.length;
      error += best;
    }
  }
  return (count: count, length: length, error: count == 0 ? 0 : error / count);
}

RoomShapeMatch? matchRoomShape(
  List<WallLine> saved,
  List<WallLine> live, {
  double maxErrM = 0.15,
  double minWallM = 0.6,
}) {
  final s = saved.where((w) => w.length >= minWallM).toList();
  final l = live.where((w) => w.length >= minWallM).toList();
  if (s.length < 2 || l.length < 2) return null;

  final scored = <(RoomPose, ({int count, double length, double error}))>[];
  for (var i = 0; i < s.length; i++) {
    for (var k = 0; k < s.length; k++) {
      if (i == k) continue;
      final sGap = _angleGap(s[i].angle, s[k].angle);
      if (sGap < math.pi / 6) continue;
      final sc = _intersect(s[i], s[k]);
      if (sc == null) continue;
      for (var j = 0; j < l.length; j++) {
        for (var m = 0; m < l.length; m++) {
          if (j == m) continue;
          if ((_angleGap(l[j].angle, l[m].angle) - sGap).abs() > _angleTol) continue;
          final lc = _intersect(l[j], l[m]);
          if (lc == null) continue;
          for (final flip in [0.0, math.pi]) {
            final yaw = l[j].angle - s[i].angle + flip;
            final c = math.cos(yaw), sn = math.sin(yaw);
            final pose = RoomPose(
              yaw,
              lc.$1 - (c * sc.$1 - sn * sc.$2),
              lc.$2 - (sn * sc.$1 + c * sc.$2),
            );
            final turnedK = s[k].transformed(pose);
            if (_angleGap(turnedK.angle, l[m].angle) > _angleTol) continue;
            scored.add((pose, _score(s, l, pose, maxErrM)));
          }
        }
      }
    }
  }
  if (scored.isEmpty) return null;
  scored.sort((a, b) => b.$2.length.compareTo(a.$2.length));
  final best = scored.first;
  if (best.$2.count < 2) return null;
  for (final other in scored.skip(1)) {
    final dYaw = math
        .atan2(math.sin(other.$1.yaw - best.$1.yaw),
            math.cos(other.$1.yaw - best.$1.yaw))
        .abs();
    final dPos = math.sqrt(math.pow(other.$1.x - best.$1.x, 2) +
        math.pow(other.$1.z - best.$1.z, 2));
    final samePose = dYaw < _angleTol && dPos < 0.3;
    if (samePose) continue;
    if (other.$2.length > best.$2.length * 0.85) return null;
    break;
  }
  return RoomShapeMatch(best.$1, best.$2.count, best.$2.error);
}
