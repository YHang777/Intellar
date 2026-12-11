import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'room_shape_match.dart';

// Firestore rejects arrays nested directly in arrays, so inner lists are
// stored as {'_l': [...]} and unwrapped again on read.
Object? fsSafe(Object? v, {bool inList = false}) {
  if (v is Map) {
    return {for (final e in v.entries) e.key.toString(): fsSafe(e.value)};
  }
  if (v is List) {
    final list = [for (final x in v) fsSafe(x, inList: true)];
    return inList ? {'_l': list} : list;
  }
  return v;
}

Object? fsRestore(Object? v) {
  if (v is Map) {
    if (v.length == 1 && v['_l'] is List) return fsRestore(v['_l']);
    return <String, dynamic>{
      for (final e in v.entries) e.key.toString(): fsRestore(e.value)
    };
  }
  if (v is List) return [for (final x in v) fsRestore(x)];
  return v;
}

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

  factory ArSavedSession.fromJson(String id, Map<String, dynamic> raw) {
    final preview = raw['preview'];
    final j = fsRestore(Map.of(raw)..remove('preview')) as Map<String, dynamic>;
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
      preview: preview is Blob ? preview.bytes : null,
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

  ArSavedSession withId(String newId) => ArSavedSession(
        id: newId,
        name: name,
        createdAt: createdAt,
        items: items,
        walls: walls,
        planeIds: planeIds,
        cloudAnchorId: cloudAnchorId,
        cloudAnchorExpiresAt: cloudAnchorExpiresAt,
        originAboveFloorM: originAboveFloorM,
        preview: preview,
        cameraYawOffset: cameraYawOffset,
      );

  bool get cloudAnchorLive =>
      cloudAnchorId != null &&
      (cloudAnchorExpiresAt == null || cloudAnchorExpiresAt!.isAfter(DateTime.now()));

  Map<String, dynamic> toJson() => {
        ...fsSafe(_plainJson()) as Map<String, dynamic>,
        if (preview != null) 'preview': Blob(Uint8List.fromList(preview!)),
      };

  // Plain JSON (nested lists kept, no preview) for share links.
  Map<String, dynamic> toShareJson() => _plainJson();

  Map<String, dynamic> _plainJson() => {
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

  Future<String> save(ArSavedSession session, {String? overwriteId}) async {
    final ref = overwriteId == null ? _col.doc() : _col.doc(overwriteId);
    await ref.set(session.toJson());
    return ref.id;
  }

  Future<void> delete(String id) => _col.doc(id).delete();
}
