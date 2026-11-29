import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:interior_design_recommendation/features/customer/ar/data/room_shape_match.dart';

List<WallLine> lRoom() => const [
      WallLine(0, 0, 4, 0),
      WallLine(4, 0, 4, 2),
      WallLine(4, 2, 2, 2),
      WallLine(2, 2, 2, 3.5),
      WallLine(2, 3.5, 0, 3.5),
      WallLine(0, 3.5, 0, 0),
    ];

void main() {
  test('finds the rotation and offset of a scanned L-shaped room', () {
    const truth = RoomPose(0.7, 1.3, -2.1);
    final live = [for (final w in lRoom()) w.transformed(truth)];
    final m = matchRoomShape(lRoom(), live)!;
    expect(m.pose.yaw % (2 * math.pi), closeTo(0.7, 0.01));
    expect(m.pose.x, closeTo(1.3, 0.01));
    expect(m.pose.z, closeTo(-2.1, 0.01));
    expect(m.matchedWalls, 6);
  });

  test('works when only part of the room is rescanned, with noise', () {
    const truth = RoomPose(-1.2, 0.4, 0.9);
    final live = [
      for (final w in lRoom().take(3)) w.transformed(truth),
    ].map((w) => WallLine(w.x1 + 0.03, w.z1 - 0.02, w.x2 + 0.02, w.z2 + 0.03)).toList();
    final m = matchRoomShape(lRoom(), live)!;
    final p = const WallLine(1, 1, 1, 1).transformed(m.pose);
    final q = const WallLine(1, 1, 1, 1).transformed(truth);
    expect((p.x1 - q.x1).abs() + (p.z1 - q.z1).abs(), lessThan(0.12));
  });

  test('refuses a plain rectangle seen from one corner (ambiguous)', () {
    const rect = [
      WallLine(0, 0, 4, 0),
      WallLine(4, 0, 4, 4),
      WallLine(4, 4, 0, 4),
      WallLine(0, 4, 0, 0),
    ];
    final live = [rect[0], rect[1]];
    expect(matchRoomShape(rect, live), isNull);
  });

  test('needs at least two walls', () {
    expect(matchRoomShape(lRoom(), [lRoom().first]), isNull);
  });
}
