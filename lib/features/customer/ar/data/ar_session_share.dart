import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

import '../../../../config/app_config.dart';
import '../../../../models/product.dart';
import 'ar_saved_session.dart';
import 'glb_generator.dart' show FloorFinishType, WallFinishType;
import 'room_finishes.dart';

// Share a saved AR layout as a link (/a/<token>). The page lists every piece
// with its finish, colour and size, so each item is described here from the
// session's own records (finish sources, product catalogue, node footprints).

String _hex(int argb) =>
    '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

double? _numOf(Object? v) => v is num && v.isFinite ? v.toDouble() : null;

Map<String, dynamic> arShareItemOf(ArSavedItem item, {Product? product}) {
  final p = item.pose;
  final hasPose = p.length == 16;
  final yaw = hasPose ? math.atan2(p[8], p[10]) : 0.0;
  var x = hasPose ? p[12] : 0.0;
  var z = hasPose ? p[14] : 0.0;
  final src = item.source;
  final data = item.node['data'] is Map
      ? Map<String, dynamic>.from(item.node['data'] as Map)
      : const <String, dynamic>{};
  switch (src['k']) {
    case 'floor':
      final type = FloorFinishType.values
          .where((t) => t.name == src['type'])
          .firstOrNull;
      final argb = (src['color'] as num?)?.toInt();
      final size = _numOf(src['size']);
      return {
        'label': item.label,
        'kind': 'floor',
        'x': x,
        'z': z,
        'yaw': yaw,
        'widthM': size,
        'depthM': size,
        if (argb != null) 'colorHex': _hex(argb),
        if (argb != null && type != null)
          'colorName': RoomFinishCatalog.colorName(
              argb, RoomFinishCatalog.colorsForFloor(type)),
        if (type != null) 'finishType': RoomFinishCatalog.floorLabel(type),
      };
    case 'wall':
      final type = WallFinishType.values
          .where((t) => t.name == src['type'])
          .firstOrNull;
      final argb = (src['color'] as num?)?.toInt();
      return {
        'label': item.label,
        'kind': 'wall',
        'x': x,
        'z': z,
        'yaw': yaw,
        'widthM': _numOf(src['w']),
        'heightM': _numOf(src['h']),
        if (argb != null) 'colorHex': _hex(argb),
        if (argb != null && type != null)
          'colorName': RoomFinishCatalog.colorName(
              argb, RoomFinishCatalog.colorsForWall(type)),
        if (type != null) 'finishType': RoomFinishCatalog.wallLabel(type),
      };
  }
  // Furniture: the plan draws the footprint, whose centre can sit off the
  // model's pivot (local +X = (cos, −sin), +Z = (sin, cos)).
  final cx = _numOf(data['footprintCenterX']) ?? 0;
  final cz = _numOf(data['footprintCenterZ']) ?? 0;
  x += cx * math.cos(yaw) + cz * math.sin(yaw);
  z += -cx * math.sin(yaw) + cz * math.cos(yaw);
  final dims = product?.dimensions;
  final image = product?.image ?? '';
  return {
    'label': product?.name ?? item.label,
    'kind': 'furniture',
    'x': x,
    'z': z,
    'yaw': yaw,
    'widthM': (dims != null && dims.widthM > 0)
        ? dims.widthM
        : _numOf(data['footprintWidthM']),
    'depthM': (dims != null && dims.depthM > 0)
        ? dims.depthM
        : _numOf(data['footprintDepthM']),
    if (dims != null && dims.heightM > 0) 'heightM': dims.heightM,
    if (product != null) 'productId': product.id,
    if (product != null && product.price > 0) 'price': product.price,
    if (image.startsWith('https://')) 'imageUrl': image,
  };
}

class ArShareException implements Exception {
  const ArShareException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ArSessionShareClient {
  ArSessionShareClient({
    http.Client? client,
    Future<String?> Function()? idTokenProvider,
  })  : _client = client ?? http.Client(),
        _idTokenProvider = idTokenProvider ?? _firebaseIdToken;

  final http.Client _client;
  final Future<String?> Function() _idTokenProvider;
  static const Duration _timeout = Duration(seconds: 30);

  static Future<String?> _firebaseIdToken() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return null;
    return user.getIdToken();
  }

  String get _base =>
      '${AppConfig.verificationApiUrl.replaceAll(RegExp(r'/+$'), '')}/api/shared-ar-sessions';

  Future<String> createLink(ArSavedSession s,
      {Product? Function(String id)? productOf}) async {
    final token = await _idTokenProvider();
    if (token == null || token.isEmpty) {
      throw const ArShareException('Sign in to share your AR layout.');
    }
    final preview = s.preview;
    final resp = await _client
        .post(
          Uri.parse(_base),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            if (s.id.isNotEmpty) 'sessionId': s.id,
            'name': s.name,
            'items': [
              for (final i in s.items)
                arShareItemOf(i,
                    product: i.source['k'] == 'product'
                        ? productOf?.call('${i.source['id']}')
                        : null),
            ],
            'session': jsonEncode(s.toShareJson()),
            if (preview != null && preview.length <= 500000)
              'preview': base64Encode(preview),
          }),
        )
        .timeout(_timeout);
    if (resp.statusCode != 200 && resp.statusCode != 201) {
      throw const ArShareException(
          'Could not create a share link. Please try again.');
    }
    final url = (jsonDecode(resp.body) as Map<String, dynamic>)['url'];
    if (url is! String || url.isEmpty) {
      throw const ArShareException(
          'Could not create a share link. Please try again.');
    }
    return url;
  }

  // A shared layout opens as somebody else's: no id, so saving it makes the
  // viewer's own copy and never touches the sharer's.
  Future<ArSavedSession?> open(String token) async {
    final resp = await _client
        .get(Uri.parse('$_base/${Uri.encodeComponent(token)}'))
        .timeout(_timeout);
    if (resp.statusCode == 404) return null;
    if (resp.statusCode != 200) {
      throw const ArShareException(
          'Could not open the shared AR layout. Please try again.');
    }
    final body = jsonDecode(resp.body) as Map<String, dynamic>;
    final raw = body['session'];
    if (raw is! Map) return null;
    return ArSavedSession.fromJson('', Map<String, dynamic>.from(raw));
  }
}
