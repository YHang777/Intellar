import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:interior_design_recommendation/features/customer/ar/data/ar_saved_session.dart';
import 'package:interior_design_recommendation/features/customer/ar/data/ar_session_share.dart';
import 'package:interior_design_recommendation/features/customer/ar/data/glb_generator.dart';
import 'package:interior_design_recommendation/features/customer/ar/data/room_finishes.dart';
import 'package:interior_design_recommendation/features/customer/ar/data/room_shape_match.dart';
import 'package:interior_design_recommendation/models/product.dart';
import 'package:vector_math/vector_math_64.dart';

List<double> pose(double x, double z, double yaw) =>
    (Matrix4.rotationY(yaw)..setTranslation(Vector3(x, 0, z))).storage.toList();

void main() {
  test('a floor tile carries its finish, colour name and size', () {
    final argb = RoomFinishCatalog.colorsForFloor(FloorFinishType.woodPlanks).first.argb;
    final j = arShareItemOf(ArSavedItem(
      label: 'Oak Floor',
      source: {'k': 'floor', 'type': 'woodPlanks', 'color': argb, 'size': 0.6},
      node: const {},
      pose: pose(1, 2, 0.5),
    ));
    expect(j['kind'], 'floor');
    expect(j['x'], closeTo(1, 1e-9));
    expect(j['z'], closeTo(2, 1e-9));
    expect(j['yaw'], closeTo(0.5, 1e-9));
    expect(j['widthM'], 0.6);
    expect(j['depthM'], 0.6);
    expect(j['finishType'], RoomFinishCatalog.floorLabel(FloorFinishType.woodPlanks));
    expect(j['colorName'],
        RoomFinishCatalog.colorsForFloor(FloorFinishType.woodPlanks).first.name);
    expect(j['colorHex'], matches(RegExp(r'^#[0-9a-f]{6}$')));
  });

  test('a wall panel carries width and height', () {
    final j = arShareItemOf(ArSavedItem(
      label: 'White Paint Wall',
      source: {'k': 'wall', 'type': 'paint', 'color': 0xFFF5F3EE, 'w': 0.5, 'h': 0.3},
      node: const {},
      pose: pose(0, 0, 0),
    ));
    expect(j['kind'], 'wall');
    expect(j['widthM'], 0.5);
    expect(j['heightM'], 0.3);
    expect(j['finishType'], RoomFinishCatalog.wallLabel(WallFinishType.paint));
  });

  test('marketplace furniture uses the product name, size, price and photo', () {
    final product = Product.fromJson({
      'id': 'p1',
      'name': 'Oak Plant Stand',
      'price': 120,
      'stock': 3,
      'image': 'https://img/p1.jpg',
      'description': '',
      'designStyle': 'Modern',
      'category': 'Decor',
      'supplier': {'id': 's', 'name': 'Shop', 'phone': '', 'address': '', 'email': ''},
      'dimensions': {'widthM': 0.4, 'depthM': 0.35, 'heightM': 0.9},
    });
    final j = arShareItemOf(
      ArSavedItem(
        label: 'Plant Stand',
        source: {'k': 'product', 'id': 'p1'},
        node: {
          'data': {'footprintCenterX': 0.1, 'footprintCenterZ': 0.0}
        },
        pose: pose(0, 0, math.pi / 2),
      ),
      product: product,
    );
    expect(j['label'], 'Oak Plant Stand');
    expect(j['price'], 120);
    expect(j['imageUrl'], 'https://img/p1.jpg');
    expect(j['productId'], 'p1');
    // Footprint centre offset along local +X = (cos, −sin) at yaw 90°.
    expect(j['x'], closeTo(0, 1e-9));
    expect(j['z'], closeTo(-0.1, 1e-9));
  });

  test('library furniture falls back to its placed footprint', () {
    final j = arShareItemOf(ArSavedItem(
      label: 'Sofa',
      source: {'k': 'lib'},
      node: {
        'data': {'footprintWidthM': 2.0, 'footprintDepthM': 0.9}
      },
      pose: pose(0, 0, 0),
    ));
    expect(j['kind'], 'furniture');
    expect(j['widthM'], 2.0);
    expect(j['depthM'], 0.9);
    expect(j.containsKey('price'), isFalse);
  });

  test('a shared session keeps nested walls through the plain JSON', () {
    final s = ArSavedSession(
      id: 'x',
      name: 'Room',
      createdAt: DateTime.utc(2026, 12, 11),
      items: const [],
      walls: const [WallLine(0, 0, 2, 0)],
      planeIds: const [],
      cloudAnchorId: 'ua-1',
    );
    final back = ArSavedSession.fromJson('', s.toShareJson());
    expect(back.id, '');
    expect(back.walls.single.toList(), [0.0, 0.0, 2.0, 0.0]);
    expect(back.cloudAnchorId, 'ua-1');
  });
}
