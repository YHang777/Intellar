import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:interior_design_recommendation/features/customer/ar/data/finish_footprint.dart';
import 'package:vector_math/vector_math_64.dart';

FinishFootprint floorTile({double x = 0, double y = 0, double z = 0, double yaw = 0, double size = 3.0}) {
  return FinishFootprint.floor(
    center: Vector3(x, y, z),
    yaw: yaw,
    sizeM: size,
  );
}

FinishFootprint wallPanel({double x = 0, double y = 1.35, double z = 0, double yaw = 0, double w = 2.4, double h = 2.7}) {
  return FinishFootprint.wall(
    center: Vector3(x, y, z),
    yaw: yaw,
    widthM: w,
    heightM: h,
  );
}

void main() {
  group('FinishFootprint floor tiles', () {
    test('a tile placed on top of another always overlaps', () {
      expect(floorTile().overlaps(floorTile()), isTrue);
    });

    test('edge-to-edge neighbors never overlap', () {
      // 3 m tiles with centers exactly 3 m apart share an edge only.
      expect(floorTile(x: 1.5).overlaps(floorTile(x: -1.5)), isFalse);
    });

    test('only sub-centimetre jitter is tolerated', () {
      expect(floorTile(x: 1.497).overlaps(floorTile(x: -1.5)), isFalse);
      expect(floorTile(x: 1.49).overlaps(floorTile(x: -1.5)), isTrue);
    });

    test('a real overlap zone is refused', () {
      expect(floorTile(x: 1.0).overlaps(floorTile(x: -1.0)), isTrue);
    });

    test('diagonal neighbors touching at the corner never overlap', () {
      expect(
        floorTile(x: 1.5, z: 1.5).overlaps(floorTile(x: -1.5, z: -1.5)),
        isFalse,
      );
    });

    test('a rotated tile poking into a neighbor is caught', () {
      expect(
        floorTile(x: 2.0, yaw: math.pi / 4)
            .overlaps(floorTile(x: -0.6, yaw: 0)),
        isTrue,
      );
    });

    test('far apart tiles never overlap', () {
      expect(floorTile(x: 5).overlaps(floorTile(x: -5)), isFalse);
    });

    test('tiles at different heights never overlap', () {
      expect(floorTile(y: 0).overlaps(floorTile(y: 1.0)), isFalse);
    });
  });

  group('FinishFootprint wall panels', () {
    test('a panel placed on top of another always overlaps', () {
      expect(wallPanel().overlaps(wallPanel()), isTrue);
    });

    test('side-by-side panels on the same wall never overlap', () {
      expect(wallPanel(x: 1.2).overlaps(wallPanel(x: -1.2)), isFalse);
    });

    test('panels on the same wall with a real overlap zone are refused', () {
      expect(wallPanel(x: 0.8).overlaps(wallPanel(x: -0.8)), isTrue);
    });

    test('panels facing opposite directions never stack', () {
      expect(wallPanel(yaw: 0).overlaps(wallPanel(yaw: math.pi)), isFalse);
    });

    test('panels on perpendicular walls meet at the corner but never cross', () {
      expect(wallPanel(yaw: 0).overlaps(wallPanel(yaw: math.pi / 2)), isTrue);
      expect(
        wallPanel(x: 1.2, z: 0.025)
            .overlaps(wallPanel(x: 0.025, z: 1.25, yaw: math.pi / 2)),
        isFalse,
      );
      expect(
        wallPanel(x: 1.2, z: 0.025)
            .overlaps(wallPanel(x: 0.025, z: 1.25, yaw: math.pi / 2, y: 5)),
        isFalse,
      );
    });

    test('panels on parallel walls at different depths never stack', () {
      expect(wallPanel(z: 0).overlaps(wallPanel(z: 0.5)), isFalse);
      expect(wallPanel(z: 0).overlaps(wallPanel(z: 0.1)), isTrue);
    });

    test('vertically offset panels only stack when heights overlap', () {
      expect(wallPanel(y: 0.6).overlaps(wallPanel(y: 3.5)), isFalse);
      expect(wallPanel(y: 0.6).overlaps(wallPanel(y: 1.8)), isTrue);
    });
  });

  group('FinishFootprint cross-kind', () {
    test('a floor tile running through a wall panel overlaps it', () {
      expect(floorTile().overlaps(wallPanel()), isTrue);
      expect(wallPanel().overlaps(floorTile()), isTrue);
    });

    test('a floor tile flush against a wall panel is allowed', () {
      expect(floorTile(z: 1.5).overlaps(wallPanel()), isFalse);
      expect(wallPanel().overlaps(floorTile(z: -1.52)), isFalse);
    });

    test('a wall panel hung above the floor never touches the floor tile', () {
      expect(wallPanel(y: 1.35 + 0.5).overlaps(floorTile()), isFalse);
    });

    test('fromTransform reads center and yaw like the anchors write them', () {
      final m = Matrix4.identity()
        ..setTranslation(Vector3(1, 0, 2))
        ..rotateY(math.pi / 2);
      final fp = FinishFootprint.fromTransform(
        FinishKind.floor,
        m,
        widthM: 3,
        heightM: 3,
      );
      expect(fp.center.x, closeTo(1, 1e-9));
      expect(fp.center.z, closeTo(2, 1e-9));
      expect(fp.yaw, closeTo(math.pi / 2, 1e-9));
    });

    test('withYaw only changes the yaw', () {
      final fp = floorTile(x: 1, z: 2).withYaw(1.2);
      expect(fp.yaw, closeTo(1.2, 1e-9));
      expect(fp.center.x, closeTo(1, 1e-9));
    });
  });

  group('FinishFootprint.snapBeside', () {
    test('a wall tap half on a panel slides flush beside it', () {
      final first = wallPanel(w: 0.5, h: 0.5, y: 0.25);
      final tap = wallPanel(x: 0.35, w: 0.5, h: 0.5, y: 0.5);
      final snapped = FinishFootprint.snapBeside(tap, [first])!;
      expect(snapped.center.x, closeTo(0.5, 1e-9));
      expect(snapped.center.y, closeTo(0.25, 1e-9));
      expect(snapped.overlaps(first), isFalse);
    });

    test('a floor tap on a tile snaps to the nearest free side', () {
      final a = floorTile(size: 0.6);
      final b = floorTile(x: 0.6, size: 0.6);
      final tap = floorTile(x: 0.5, z: 0.2, size: 0.6);
      final snapped = FinishFootprint.snapBeside(tap, [a, b])!;
      expect(snapped.overlaps(a) || snapped.overlaps(b), isFalse);
      expect(snapped.center.z, closeTo(0.6, 1e-9));
    });

    test('a tap far from any free side is refused', () {
      final first = floorTile(size: 0.6);
      final tap = floorTile(size: 0.6);
      expect(FinishFootprint.snapBeside(tap, [first], maxShiftM: 0.3), isNull);
    });

    test('toTransform round-trips through fromTransform', () {
      final w = wallPanel(x: 1, y: 0.9, z: -2, yaw: -2.18, w: 0.5, h: 0.6);
      final back = FinishFootprint.fromTransform(FinishKind.wall, w.toTransform(),
          widthM: 0.5, heightM: 0.6);
      expect((back.center - w.center).length, closeTo(0, 1e-9));
      expect(back.yaw, closeTo(-2.18, 1e-9));
    });
  });
}
