import 'package:flutter_test/flutter_test.dart';
import 'package:interior_design_recommendation/features/customer/ar/data/ar_saved_session.dart';
import 'package:interior_design_recommendation/features/customer/ar/data/room_shape_match.dart';

void main() {
  test('a saved AR session survives a round trip', () {
    final s = ArSavedSession(
      id: 'x',
      name: 'Living room',
      createdAt: DateTime.utc(2026, 11, 29),
      items: const [
        ArSavedItem(
          label: 'Sofa',
          source: {'k': 'lib'},
          node: {'type': 0, 'uri': 'assets/models/sofa.glb'},
          pose: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0.5, 0, -1, 1],
          planeId: '42',
          finish: ['wall', 1.2, 2.4],
        ),
      ],
      walls: const [WallLine(0, 0, 3, 0)],
      planeIds: const ['42'],
      cloudAnchorId: 'ua-123',
      cloudAnchorExpiresAt: DateTime.utc(2099),
      originAboveFloorM: 0,
      preview: const [1, 2, 3],
    );
    final back = ArSavedSession.fromJson('x', s.toJson());
    expect(back.name, 'Living room');
    expect(back.items.single.pose[12], 0.5);
    expect(back.items.single.planeId, '42');
    expect(back.items.single.finish, ['wall', 1.2, 2.4]);
    expect(back.walls.single.x2, 3);
    expect(back.cloudAnchorLive, isTrue);
    expect(back.preview, [1, 2, 3]);
  });

  test('an expired cloud anchor is not used', () {
    final s = ArSavedSession(
      id: 'x', name: 'n', createdAt: DateTime.now(), items: const [], walls: const [], planeIds: const [],
      cloudAnchorId: 'ua', cloudAnchorExpiresAt: DateTime.utc(2000),
    );
    expect(s.cloudAnchorLive, isFalse);
  });

  test('a saved session holds no array directly inside an array', () {
    bool nested(Object? v, {bool inList = false}) => v is Map
        ? v.values.any(nested)
        : v is List
            ? inList || v.any((x) => nested(x, inList: true))
            : false;
    final s = ArSavedSession(
      id: 'x', name: 'Room', createdAt: DateTime.utc(2026, 12, 11),
      items: const [
        ArSavedItem(label: 'Floor', source: {'k': 'floor'}, node: {
          'data': {
            'holes': [
              [0.1, 0.2],
              [0.3, 0.4]
            ]
          }
        }, pose: [1, 0, 0, 0], planeId: '7', finish: ['floor', 1.0, 2.0]),
      ],
      walls: const [WallLine(0, 0, 2, 0), WallLine(2, 0, 2, 3)],
      planeIds: const ['7'],
    );
    final json = s.toJson();
    expect(nested(json), isFalse);
    final back = ArSavedSession.fromJson('x', json);
    expect(back.walls.map((w) => w.toList()).toList(), [
      [0.0, 0.0, 2.0, 0.0],
      [2.0, 0.0, 2.0, 3.0]
    ]);
    expect(back.items.single.node['data']['holes'], [
      [0.1, 0.2],
      [0.3, 0.4]
    ]);
    expect(back.items.single.planeId, '7');
  });
}
