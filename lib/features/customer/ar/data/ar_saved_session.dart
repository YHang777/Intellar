import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'room_shape_match.dart';

class ArSavedItem {
  const ArSavedItem({
    required this.label,
    required this.source,
    required this.node,
    required this.pose,
    this.planeId,
    this.finish,
  });

  factory ArSavedItem.fromJson(Map<String, dynamic> j) => ArSavedItem(
        label: j['label'] as String? ?? 'Item',
        source: Map<String, dynamic>.from(j['source'] as Map? ?? const {}),
        node: Map<String, dynamic>.from(j['node'] as Map? ?? const {}),
        pose: [for (final v in (j['pose'] as List? ?? const [])) (v as num).toDouble()],
        planeId: j['planeId']?.toString(),
        finish: (j['finish'] as List?)?.toList(),
      );

  final String label;
  final Map<String, dynamic> source;
  final Map<String, dynamic> node;
  final List<double> pose;
  final String? planeId;
  final List<dynamic>? finish;

  Map<String, dynamic> toJson() => {
        'label': label,
        'source': source,
        'node': node,
        'pose': pose,
        if (planeId != null) 'planeId': planeId,
        if (finish != null) 'finish': finish,
      };
}

class ArSavedSession {
  const ArSavedSession({
    required this.id,
    required this.name,
    required this.createdAt,
    required this.items,
    required this.walls,
    required this.planeIds,
    this.cloudAnchorId,
    this.cloudAnchorExpiresAt,
    this.originAboveFloorM,
    this.preview,
    this.cameraYawOffset,
  });

  factory ArSavedSession.fromJson(String id, Map<String, dynamic> j) {
    DateTime? date(Object? v) => v is Timestamp
        ? v.toDate()
        : v is String
            ? DateTime.tryParse(v)
            : null;
    return ArSavedSession(
      id: id,
      name: j['name'] as String? ?? 'AR layout',
      createdAt: date(j['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      items: [
        for (final i in (j['items'] as List? ?? const []))
          ArSavedItem.fromJson(Map<String, dynamic>.from(i as Map)),
      ],
      walls: [
        for (final w in (j['walls'] as List? ?? const []))
          if (w is List && w.length == 4) WallLine.fromList(w),
      ],
      planeIds: [for (final p in (j['planeIds'] as List? ?? const [])) p.toString()],
      cloudAnchorId: j['cloudAnchorId'] as String?,
      cloudAnchorExpiresAt: date(j['cloudAnchorExpiresAt']),
      originAboveFloorM: (j['originAboveFloorM'] as num?)?.toDouble(),
      preview: j['preview'] is Blob ? (j['preview'] as Blob).bytes : null,
      cameraYawOffset: (j['cameraYawOffset'] as num?)?.toDouble(),
    );
  }

  final String id;
  final String name;
  final DateTime createdAt;
  final List<ArSavedItem> items;
  final List<WallLine> walls;
  final List<String> planeIds;
  final String? cloudAnchorId;
  final DateTime? cloudAnchorExpiresAt;
  final double? originAboveFloorM;
  final List<int>? preview;
  final double? cameraYawOffset;

  bool get cloudAnchorLive =>
      cloudAnchorId != null &&
      (cloudAnchorExpiresAt == null || cloudAnchorExpiresAt!.isAfter(DateTime.now()));

  Map<String, dynamic> toJson() => {
        'name': name,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'items': [for (final i in items) i.toJson()],
        'walls': [for (final w in walls) w.toList()],
        'planeIds': planeIds,
        if (cloudAnchorId != null) 'cloudAnchorId': cloudAnchorId,
        if (cloudAnchorExpiresAt != null)
          'cloudAnchorExpiresAt': cloudAnchorExpiresAt!.toUtc().toIso8601String(),
        if (originAboveFloorM != null) 'originAboveFloorM': originAboveFloorM,
        if (cameraYawOffset != null) 'cameraYawOffset': cameraYawOffset,
        if (preview != null) 'preview': Blob(Uint8List.fromList(preview!)),
      };
}

class ArSessionStore {
  ArSessionStore(this.uid, {FirebaseFirestore? db}) : _db = db ?? FirebaseFirestore.instance;

  final String uid;
  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      _db.collection('users').doc(uid).collection('ar_sessions');

  Future<List<ArSavedSession>> list() async {
    final snap = await _col.orderBy('createdAt', descending: true).limit(50).get();
    return [for (final d in snap.docs) ArSavedSession.fromJson(d.id, d.data())];
  }

  Future<String> save(ArSavedSession session) async {
    final ref = _col.doc();
    await ref.set(session.toJson());
    return ref.id;
  }

  Future<void> delete(String id) => _col.doc(id).delete();
}
