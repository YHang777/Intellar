import '../../../../../shared/widgets/guest_gate.dart';
import '../../../../../core/utils/input_formatters.dart';
import '../lighting_picker.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../../../core/constants/app_colors.dart';
import '../../../../../core/utils/native_scene_guard.dart';
import '../../../../../core/utils/user_errors.dart';
import '../../../../../core/utils/formatters.dart';
import '../../../../../models/product.dart';
import '../../../../../models/room_design.dart';
import '../../../../../services/material_scan_service.dart';
import '../../../../../services/invoice/floor_plan_pdf.dart';
import '../../../../../services/invoice/record_export.dart';
import '../../../marketplace/presentation/providers/marketplace_providers.dart';
import '../../../../../shared/widgets/app_feedback.dart';
import '../../../../../shared/widgets/catalog_picker_sheet.dart';
import '../../../../../shared/widgets/filter_chip_bar.dart';
import '../../../../../shared/widgets/float_button.dart';
import '../../../ar/data/furniture_model_library.dart';
import '../../../ar/data/glb_generator.dart' show FloorFinish, WallFinish;
import '../../../ar/data/room_finishes.dart';
import '../../../ar/presentation/ar_viewer_args.dart';
import '../../../homeowner/presentation/providers/design_providers.dart';
import '../../../../auth/presentation/providers/auth_providers.dart';
import '../../../walkthrough/presentation/plan_preview_3d.dart';
import '../../data/camera_rig.dart';
import '../../data/furniture_catalog.dart';
import '../../data/plan_scene_math.dart';
import '../../data/planner_scene_bridge.dart';
import '../../data/room_fit.dart';
import '../../data/room_shell.dart'
    show ShellGeometry, cutawaySignature, shellRing;
import '../scene3d_view.dart';
import '../widgets/room_size_bar.dart';
import '../share_design_link.dart';
import '../../../homeowner/presentation/screens/homeowner_shell.dart' show homeownerNavHidden;

export '../../data/room_fit.dart' show kMinRoomSideCm, kMaxRoomSideCm;

String? roomSideError(String text) {
  final v = double.tryParse(text.trim());
  if (v == null) return 'Enter a size';
  if (v < kMinRoomSideCm || v > kMaxRoomSideCm) {
    return '$kMinRoomSideCm–$kMaxRoomSideCm cm';
  }
  return null;
}

class RoomScannerScreen extends ConsumerStatefulWidget {
  const RoomScannerScreen({
    super.key,
    this.existingDesign,
    this.materialScanService,
    this.exportPdfOnOpen = false,
  });
  final RoomDesign? existingDesign;
  final MaterialScanService? materialScanService;
  // Opened from Saved Designs just to export: capture the 3D views, save
  // the PDF, then close again.
  final bool exportPdfOnOpen;

  @override
  ConsumerState<RoomScannerScreen> createState() => _RoomScannerScreenState();
}

enum _Stage { init, scanning, plan }

enum _SceneDrag { none, move, orbit, pinch }

typedef _Cat = RoomCatalogItem;

class _RoomScannerScreenState extends ConsumerState<RoomScannerScreen> {
  CameraController? _cam;
  List<CameraDescription>? _cameras;
  final List<_Found> _found = [];
  _Stage _stage = _Stage.init;
  // ── Room scan session (photo → AI reading → review → apply) ──
  Uint8List? _scanShot;
  bool _scanReading = false;
  String? _scanError;
  RoomMaterialScan? _scanFinish;
  final List<String> _scanItems = [];
  final Set<String> _scanPicked = {};
  int _scanViews = 0;
  String _roomType = 'living_room';
  // Design identity — separate from widget.existingDesign so a walkthrough
  // round-trip can adopt a plan that was saved while walking (the widget
  // arg is final, so a create would otherwise mint a second design id).
  String? _designId;
  String? _designName;
  DateTime? _designCreatedAt;

  late List<FurniturePlacement> _furniture;
  double _roomW = 400;
  double _roomH = 500;
  int _selectedIdx = -1;
  final _widthCtrl = TextEditingController();
  final _heightCtrl = TextEditingController();

  // RoomFinishCatalog names + palette argbs; the AI material scan writes
  // these and every design surface (save, snapshot, AR, walkthrough) reads
  // them back.
  String? _floorFinishType;
  int? _floorFinishColor;
  String? _wallFinishType;
  int? _wallFinishColor;

  late final MaterialScanService _materialScan =
      widget.materialScanService ?? MaterialScanService();

  @visibleForTesting
  List<Offset> get debugWalls => List.of(_walls);

  @visibleForTesting
  List<FurniturePlacement> get debugFurniture => List.of(_furniture);

  @visibleForTesting
  double get debugCameraDistanceM => _rig.distanceM;

  @visibleForTesting
  void debugAddFromCatalog(RoomCatalogItem item) => _addFromCatalog(item);

  @visibleForTesting
  void debugAdoptDesign(RoomDesign d) => _adoptDesign(d);

  // Puts the scanner in its review state with [scan] as if one photo had
  // been read — the camera itself can't run in widget tests.
  @visibleForTesting
  void debugShowScanResult(RoomMaterialScan scan) {
    setState(() {
      _stage = _Stage.scanning;
      _scanReading = false;
      _scanError = null;
      _scanViews = 1;
      _scanFinish = scan;
      _scanItems
        ..clear()
        ..addAll(scan.items);
      _scanPicked
        ..clear()
        ..addAll(scan.items);
    });
  }

  @visibleForTesting
  String? get debugDesignId => _designId;

  @visibleForTesting
  int debugAutoPlace(List<String> labels) {
    _found
      ..clear()
      ..addAll([for (final l in labels) _Found(label: l, confidence: 0.9)]);
    return _autoPlaceFound();
  }

  final List<Offset> _walls = [];
  // Interior wall chains drawn in wall mode; the room itself never changes.
  final List<List<Offset>> _interior = [];
  bool _chainOpen = false;
  final ValueNotifier<int> _wallsRev = ValueNotifier(0);
  bool _wallMode = false;
  bool _sceneExpanded = false;
  bool _sizeBarOpen = false;

  // Timestamp + counter: two adds in the same microsecond used to share an
  // id, and the overlap check skips a piece's own id.
  int _pieceSeq = 0;
  String _nextPieceId(String prefix) =>
      '$prefix-${DateTime.now().microsecondsSinceEpoch}-${_pieceSeq++}';
  String _catalogCategory = 'All';

  // ── native 3D scene ──
  final PlannerSceneBridge _bridge = PlannerSceneBridge();
  late final OrbitRig _rig;
  final ValueNotifier<int> _sceneRev = ValueNotifier(0);
  final GlobalKey _sceneKey = GlobalKey();
  // Bumped after AR / walk-through: their camera surface can leave the
  // planner's platform view black on return, so it is rebuilt fresh (the
  // bridge re-pushes the whole room on the new view id).
  int _sceneGen = 0;

  Future<void> _rebuildSceneWhenSettled() async {
    await NativeSceneGuard.settled();
    if (mounted) setState(() => _sceneGen++);
  }
  Size _viewport = Size.zero;
  Timer? _shellThrottle;
  Timer? _furnitureThrottle;
  String? _lastCutSig;

  _SceneDrag _drag = _SceneDrag.none;
  String? _moveId;
  Offset _grabDelta = Offset.zero;
  double _lastPinch = 1;

  void _touchWalls() {
    _wallsRev.value++;
    _shellThrottle?.cancel();
    _shellThrottle = Timer(const Duration(milliseconds: 200), _syncShell);
  }

  // Orbiting the dollhouse camera can drop or raise walls; only a mask
  // crossing regenerates the shell, free camera motion inside a mask is free.
  void _touchCutaway() {
    final shell = ShellGeometry(
        ringCm: shellRing(wallsCm: _walls, roomWCm: _roomW, roomHCm: _roomH));
    final sig = cutawaySignature(shell, _cutawayCameraCm);
    if (sig == _lastCutSig) return;
    _touchWalls();
  }

  Offset get _cutawayCameraCm =>
      Offset(_rig.pose.eyeX * 100, _rig.pose.eyeZ * 100);

  void _touchFurniture() {
    _furnitureThrottle?.cancel();
    // Live drag previews must follow the finger exactly — clamping belongs
    // to the commit, not the mid-drag mirror.
    _furnitureThrottle = Timer(
        const Duration(milliseconds: 120), () => _bridge.syncFurniture(_furniture));
  }

  void _syncShell() {
    final cam = _cutawayCameraCm;
    final shell = ShellGeometry(
        ringCm: shellRing(wallsCm: _walls, roomWCm: _roomW, roomHCm: _roomH));
    _lastCutSig = cutawaySignature(shell, cam);
    _bridge.syncShell(
        wallsCm: _walls,
        roomWCm: _roomW,
        roomHCm: _roomH,
        floor: _floorFinish,
        wall: _wallFinish,
        cutawayCameraCm: cam,
        interiorWallsCm: _interior);
  }

  void _syncFurnitureNow() {
    _furniture = clampAllPlacements(_furniture,
        roomW: _roomW, roomH: _roomH, walls: _walls, interiorWalls: _interior);
    _bridge.syncFurniture(_furniture);
  }

  FloorFinish get _floorFinish {
    final sel = finishSelectionFrom(_snapshotDesign());
    return FloorFinish(
      type: sel.floorType,
      colorArgb: sel.floorColorArgb,
      sizeM: sel.floorSizeM,
    );
  }

  WallFinish get _wallFinish {
    final sel = finishSelectionFrom(_snapshotDesign());
    return WallFinish(type: sel.wallType, colorArgb: sel.wallColorArgb);
  }



  // ML Kit names that have no exact catalog entry — mapped to the
  // closest catalog item before matching.
  static const _labelAliases = <String, String>{
    'couch': 'Sofa',
    'loveseat': 'Sofa',
    'sectional': 'Sofa',
    'settee': 'Sofa',
    'recliner': 'Armchair',
    'ottoman': 'Armchair',
    'stool': 'Armchair',
    'bench': 'Armchair',
    'carpet': 'Rug',
    'area rug': 'Rug',
    'bookcase': 'Bookshelf',
    'dresser': 'Cabinet',
    'chest of drawers': 'Cabinet',
    'nightstand': 'Cabinet',
    'night stand': 'Cabinet',
    'sideboard': 'Cabinet',
    'cupboard': 'Cabinet',
    'wardrobe': 'Cabinet',
    'closet': 'Cabinet',
    'mattress': 'Bed',
    'television': 'TV Stand',
    'tv': 'TV Stand',
    'monitor': 'TV Stand',
    'chandelier': 'Floor Lamp',
    'light': 'Floor Lamp',
    'table lamp': 'Floor Lamp',
    'floor lamp': 'Floor Lamp',
    'ceiling light': 'Floor Lamp',
  };

  // ─── Furniture catalog with image assets ───
  // Shared with the walkthrough so both pickers never drift apart.
  static const _catalog = roomCatalog;

  // ─── Room types ───
  static const _roomTypes = [
    ('living_room', 'Living Room', Icons.weekend),
    ('bedroom', 'Bedroom', Icons.bed),
    ('kitchen', 'Kitchen', Icons.kitchen),
    ('bathroom', 'Bathroom', Icons.bathtub),
    ('dining_room', 'Dining Room', Icons.table_restaurant),
    ('home_office', 'Home Office', Icons.desk),
  ];

  @override
  void initState() {
    super.initState();
    _furniture = widget.existingDesign?.furniture.toList() ?? [];
    _walls.addAll(widget.existingDesign?.walls ?? const []);
    _interior.addAll([
      for (final c in widget.existingDesign?.interiorWalls ?? const <List<Offset>>[])
        List<Offset>.of(c),
    ]);
    if (widget.existingDesign != null) {
      _roomW = widget.existingDesign!.widthCm;
      _roomH = widget.existingDesign!.heightCm;
      _roomType = widget.existingDesign!.roomType;
      // A shared copy arrives with no id: its first save is a new design.
      _designId = widget.existingDesign!.id.isEmpty
          ? null
          : widget.existingDesign!.id;
      _designName = widget.existingDesign!.name;
      _designCreatedAt = widget.existingDesign!.createdAt;
      _floorFinishType = widget.existingDesign!.floorFinishType;
      _floorFinishColor = widget.existingDesign!.floorFinishColor;
      _wallFinishType = widget.existingDesign!.wallFinishType;
      _wallFinishColor = widget.existingDesign!.wallFinishColor;
      _found.addAll(widget.existingDesign!.detectedItems
          .map((l) => _Found(label: l, confidence: 0.9)));
      _stage = _Stage.plan;
    } else {
      _stage = _Stage.plan;
    }

    // Render clamp: legacy/round-tripped placements settle instead of
    // drawing inside a wall.
    _furniture = clampAllPlacements(_furniture,
        roomW: _roomW, roomH: _roomH, walls: _walls, interiorWalls: _interior);
    _rig = OrbitRig.frameRoom(roomWCm: _roomW, roomHCm: _roomH);
    _reframeRig();
    _savedFingerprint = _fingerprint();

    // Syncs issued before the platform view exists are dropped — re-push the
    // whole scene the moment it binds.
    _bridge.onBound = (_) {
      _syncShell();
      _syncFurnitureNow();
      _pushCamera();
      if (widget.exportPdfOnOpen && !_autoExportStarted) {
        _autoExportStarted = true;
        Future.delayed(const Duration(milliseconds: 700), _autoExport);
      }
    };

    ref.listenManual(
      pendingChatPlacementsProvider,
      (prev, next) {
        if (next.isEmpty) return;
        final placements =
            ref.read(pendingChatPlacementsProvider.notifier).drain();
        _applyChatPlacements(placements);
      },
      fireImmediately: true,
    );
  }

  void _applyChatPlacements(List<FurniturePlacement> placements) {
    if (placements.isEmpty) return;
    var slot = _furniture.length;
    final added = <FurniturePlacement>[];
    final tooBig = <String>[];
    for (final p in placements) {
      final maxX = max(1.0, _roomW - p.width);
      final maxY = max(1.0, _roomH - p.height);
      final x = (20.0 + (slot % 3) * 110.0)
          .clamp(5.0, max(5.0, maxX - 5))
          .toDouble();
      final y = (40.0 + ((slot ~/ 3) % 3) * 130.0)
          .clamp(5.0, max(5.0, maxY - 5))
          .toDouble();
      // Wall- and piece-aware: settle on clear floor; a piece bigger than
      // the room is reported instead of being parked inside a wall.
      final fitted = fitInRoom(p.copyWith(x: x, y: y),
          roomW: _roomW,
          roomH: _roomH,
          walls: _walls,
          interiorWalls: _interior,
          others: [..._furniture, ...added]);
      if (fitted == null) {
        tooBig.add(p.name);
      } else {
        added.add(fitted);
      }
      slot++;
    }
    if (!mounted) return;
    setState(() => _furniture = [..._furniture, ...added]);
    _bridge.syncFurniture(_furniture);
    if (tooBig.isNotEmpty) {
      showAppSnackbar(
          context, '${tooBig.join(', ')} is too big for this room.',
          isError: true);
    }
  }

  Future<void> _setupCam() async {
    await _releaseCam();
    CameraController? cam;
    try {
      _cameras = await availableCameras();
      if (_cameras!.isEmpty) return;
      cam = CameraController(
        _cameras!.firstWhere(
            (c) => c.lensDirection == CameraLensDirection.back,
            orElse: () => _cameras!.first),
        ResolutionPreset.medium,
        enableAudio: false,
      );
      await cam.initialize();
      if (!mounted) {
        await cam.dispose();
        return;
      }
      _cam = cam;
      setState(() {});
    } catch (_) {
      try {
        await cam?.dispose();
      } catch (_) {}
      await _releaseCam();
    }
  }

  Future<void> _releaseCam() async {
    final cam = _cam;
    _cam = null;
    if (cam == null) return;
    try {
      await cam.stopImageStream();
    } catch (_) {}
    try {
      await cam.dispose();
    } catch (_) {}
  }

  Future<void>? _camOpening;

  Future<void> _ensureCam() {
    if (_cam != null && _cam!.value.isInitialized) return Future.value();
    return _camOpening ??= _setupCam().whenComplete(() => _camOpening = null);
  }

  // Opens the camera for a fresh scan session.
  Future<void> _openScanner() async {
    await _ensureCam();
    if (!mounted) return;
    if (_cam == null || !_cam!.value.isInitialized) {
      showAppSnackbar(context, 'Camera not available', isError: true);
      return;
    }
    setState(() {
      _stage = _Stage.init;
      _scanShot = null;
      _scanReading = false;
      _scanError = null;
      _scanFinish = null;
      _scanItems.clear();
      _scanPicked.clear();
      _scanViews = 0;
    });
  }

  // One photo → the server's vision model reads floor, walls and the
  // catalogue furniture it can clearly see. Several views can be combined.
  Future<void> _captureAndRead() async {
    final cam = _cam;
    if (cam == null || !cam.value.isInitialized || _scanReading) return;
    Uint8List jpeg;
    try {
      final shot = await cam.takePicture();
      jpeg = await shot.readAsBytes();
    } catch (_) {
      if (mounted) {
        showAppSnackbar(context, 'Could not take the photo. Try again.',
            isError: true);
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _stage = _Stage.scanning;
      _scanShot = jpeg;
      _scanReading = true;
      _scanError = null;
    });
    try {
      final scan = await _materialScan.analyzeFrame(
        jpeg,
        catalog: [for (final c in _catalog) c.name],
      );
      if (!mounted) return;
      setState(() {
        _scanReading = false;
        if (scan == null || scan.isEmpty) {
          _scanError =
              'Nothing recognisable in this photo. Try again with the floor, '
              'a wall and your furniture in view.';
          return;
        }
        _scanViews++;
        final prev = _scanFinish;
        _scanFinish = RoomMaterialScan(
          floorType: scan.floorType ?? prev?.floorType,
          floorColorArgb: scan.floorType != null
              ? scan.floorColorArgb
              : prev?.floorColorArgb,
          wallType: scan.wallType ?? prev?.wallType,
          wallColorArgb:
              scan.wallType != null ? scan.wallColorArgb : prev?.wallColorArgb,
        );
        for (final name in scan.items) {
          if (!_scanItems.contains(name)) {
            _scanItems.add(name);
            _scanPicked.add(name);
          }
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanReading = false;
        _scanError = userMessage(e,
            fallback: 'Could not read the photo right now. Try again.');
      });
    }
  }

  // Applies the reviewed result to the plan and closes the camera.
  Future<void> _applyScan() async {
    final finish = _scanFinish;
    _found
      ..clear()
      ..addAll([
        for (final n in _scanItems)
          if (_scanPicked.contains(n)) _Found(label: n, confidence: 0.9),
      ]);
    final added = _autoPlaceFound();
    final guessed = _designId == null ? _guessRoomType() : null;
    await _releaseCam();
    if (!mounted) return;
    setState(() {
      if (finish != null && !finish.isEmpty) _absorbMaterialScan(finish);
      if (guessed != null) _roomType = guessed;
      _stage = _Stage.plan;
    });
    _rebuildSceneWhenSettled();
    final parts = [
      if (added > 0) 'added $added item${added == 1 ? '' : 's'}',
      if (finish?.floorType != null)
        '${RoomFinishCatalog.floorLabel(finish!.floorType!).toLowerCase()} floor',
      if (finish?.wallType != null)
        '${RoomFinishCatalog.wallLabel(finish!.wallType!).toLowerCase()} walls',
    ];
    showAppSnackbar(
      context,
      parts.isEmpty
          ? 'Nothing applied — add furniture from the catalogue.'
          : 'Scan applied: ${parts.join(', ')}. Drag items to where they are.',
      duration: const Duration(seconds: 4),
    );
  }

  Future<void> _closeScanner() async {
    await _releaseCam();
    if (mounted) setState(() => _stage = _Stage.plan);
  }

  void _absorbMaterialScan(RoomMaterialScan scan) {
    _floorFinishType = scan.floorType?.name ?? _floorFinishType;
    _floorFinishColor = scan.floorColorArgb ?? _floorFinishColor;
    _wallFinishType = scan.wallType?.name ?? _wallFinishType;
    _wallFinishColor = scan.wallColorArgb ?? _wallFinishColor;
    _touchWalls();
  }

  @visibleForTesting
  RoomDesign debugApplyMaterialScan(RoomMaterialScan scan) {
    _absorbMaterialScan(scan);
    return _snapshotDesign();
  }

  String? _guessRoomType() {
    final labels = _found.map((f) => f.label.toLowerCase()).toSet();
    bool any(Set<String> keys) => labels.any(keys.contains);
    if (any({'bed', 'bed frame', 'mattress'})) return 'bedroom';
    if (any({'refrigerator', 'oven', 'microwave'})) return 'kitchen';
    if (any({'dining table'})) return 'dining_room';
    if (any({'desk'})) return 'home_office';
    return null;
  }

  @visibleForTesting
  String? debugGuessRoomType(List<String> labels) {
    _found
      ..clear()
      ..addAll([for (final l in labels) _Found(label: l, confidence: 0.9)]);
    return _guessRoomType();
  }

  // Scan labels ML Kit emits for surfaces/materials — never furniture.
  static const _scanJunk = {
    'floor', 'wood', 'hardwood', 'tile', 'wall', 'ceiling',
    'curtain', 'pillow', 'cushion', 'painting', 'picture frame',
    'wall art', 'mirror', 'vase', 'flower', 'light',
  };

  int _autoPlaceFound() {
    final cats = <_Cat>[];
    for (final f in _found) {
      final lower = f.label.toLowerCase();
      if (_scanJunk.contains(lower)) continue;
      final cat = _matchCatalog(f.label);
      if (cat.category == 'misc') continue; // no catalog match
      if (cats.any((c) => c.iconName == cat.iconName)) continue;
      cats.add(cat);
    }
    if (cats.isEmpty) return 0;

    // Flow left-to-right from the top-left, wrapping into a new row —
    // a tidy row-packed layout the user can then drag around.
    var cursorX = 25.0;
    var cursorY = 25.0;
    var rowH = 0.0;
    final base = DateTime.now().microsecondsSinceEpoch;
    final items = <FurniturePlacement>[];
    for (var i = 0; i < cats.length; i++) {
      final cat = cats[i];
      if (cursorX + cat.defaultWidth > _roomW - 25 && cursorX > 25) {
        cursorX = 25;
        cursorY += rowH + 25;
        rowH = 0;
      }
      var item = FurniturePlacement(
        id: '$base-$i',
        name: cat.name,
        iconName: cat.iconName,
        x: cursorX,
        y: cursorY,
        width: cat.defaultWidth,
        height: cat.defaultHeight,
        imageAsset: cat.imageAsset,
      );
      final fitted = fitInRoom(item,
          roomW: _roomW,
          roomH: _roomH,
          walls: _walls,
          interiorWalls: _interior,
          others: [..._furniture, ...items]);
      if (fitted == null) continue; // bigger than the room — never parked in a wall
      item = fitted;
      items.add(item);
      cursorX += cat.defaultWidth + 25;
      rowH = max(rowH, cat.defaultHeight);
    }
    if (!mounted) return items.length;
    setState(() => _furniture = [..._furniture, ...items]);
    return items.length;
  }

  _Cat _matchCatalog(String label) {
    final lower = label.toLowerCase().trim();
    final alias = _labelAliases[lower];
    if (alias != null) {
      for (final c in _catalog) {
        if (c.name == alias) return c;
      }
    }
    for (final c in _catalog) {
      if (c.name.toLowerCase().contains(lower) ||
          lower.contains(c.name.toLowerCase())) {
        return c;
      }
    }
    return _Cat(label, 'unknown', Icons.folder, 'misc', 80, 60, null);
  }

  // ─── Wall (room shape) geometry helpers ───
  // Thin wrappers over the shared implementation — the walkthrough walks
  // the same rules, so the truth lives in room_fit.dart.

  double _footprintW(FurniturePlacement f) => footprintW(f);
  double _footprintH(FurniturePlacement f) => footprintH(f);

  FurniturePlacement _resolveDrop(FurniturePlacement f) => resolveDrop(f,
      roomW: _roomW, roomH: _roomH, walls: _walls, interiorWalls: _interior, others: _furniture);

  FurniturePlacement? _fitInRoom(FurniturePlacement f) => fitInRoom(f,
      roomW: _roomW, roomH: _roomH, walls: _walls, interiorWalls: _interior, others: _furniture);

  String _sizeLabel(FurniturePlacement f) =>
      '${f.width.toInt()}×${f.height.toInt()} cm';

  // After the room shrinks or the outline changes: say which pieces can no
  // longer fit anywhere (once per distinct set — no snackbar spam).
  String _lastUnfitSig = '';

  void _warnUnfit() {
    final unfit = unfitPlacements(_furniture,
        roomW: _roomW, roomH: _roomH, walls: _walls, interiorWalls: _interior);
    final sig = unfit.map((f) => f.id).join(',');
    if (sig == _lastUnfitSig) return;
    _lastUnfitSig = sig;
    if (unfit.isEmpty || !mounted) return;
    final names = unfit.map((f) => f.name).toSet().join(', ');
    showAppSnackbar(
      context,
      unfit.length == 1
          ? '$names no longer fits this room. Resize or remove it.'
          : '${unfit.length} pieces no longer fit this room ($names).',
      isError: true,
    );
  }

  // ─── 3D scene interactions (screen ↔ floor plane) ───

  Rect get _roomRectCm {
    if (_walls.length >= 3) {
      var minX = _walls.first.dx;
      var minY = _walls.first.dy;
      var maxX = minX;
      var maxY = minY;
      for (final w in _walls.skip(1)) {
        minX = min(minX, w.dx);
        minY = min(minY, w.dy);
        maxX = max(maxX, w.dx);
        maxY = max(maxY, w.dy);
      }
      return Rect.fromLTRB(minX, minY, maxX, maxY);
    }
    return Rect.fromLTWH(0, 0, _roomW, _roomH);
  }

  void _reframeRig() {
    final rect = _roomRectCm;
    final diag =
        sqrt(rect.width * rect.width + rect.height * rect.height) / 100.0;
    _rig.targetXm = rect.center.dx / 100;
    _rig.targetZm = rect.center.dy / 100;
    final aspect = _viewport.height > 0 ? _viewport.width / _viewport.height : 0.0;
    _rig.distanceM = aspect > 0
        ? fitRoomDistanceM(
            roomWCm: rect.width,
            roomHCm: rect.height,
            fovDeg: _rig.fovDeg,
            aspect: aspect)
        : max(2.2, diag * 0.85);
    _rig.maxDistanceM = max(max(6.0, diag * 2.5), _rig.distanceM * 1.6);
  }

  // First real layout: reframe once for the true viewport aspect. Later size
  // changes (selection bar, fullscreen) keep the user's camera.
  bool _framedForViewport = false;

  void _frameForViewportOnce() {
    if (_framedForViewport || _viewport.isEmpty) return;
    _framedForViewport = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _reframeRig();
      _pushCamera();
    });
  }

  void _pushCamera() {
    _sceneRev.value++;
    _bridge.setCamera(_rig.pose);
    _touchCutaway();
  }

  Offset _sceneLocal(Offset global) {
    final box = _sceneKey.currentContext?.findRenderObject() as RenderBox?;
    return box == null || !box.hasSize ? global : box.globalToLocal(global);
  }

  String? _pickAt(Offset local) => pickPlacementId(
        _rig.pose,
        _viewport,
        local,
        _furniture,
        heightMOf: plannerHeightMOf,
      );

  void _onSceneTap(Offset local) {
    if (_wallMode) {
      final p = floorPointAt(_rig.pose, _viewport, local);
      if (p == null) return;
      _addInteriorCorner(Offset(
        p.dx.clamp(0.0, _roomW).toDouble(),
        p.dy.clamp(0.0, _roomH).toDouble(),
      ));
      return;
    }
    final id = _pickAt(local);
    setState(() {
      _selectedIdx =
          id == null ? -1 : _furniture.indexWhere((f) => f.id == id);
    });
  }

  void _onSceneLongPress(Offset local) {
    if (_wallMode) {
      _clearInteriorWalls();
      return;
    }
    final id = _pickAt(local);
    if (id == null) return;
    _removeFurniture(_furniture.indexWhere((f) => f.id == id));
  }

  void _onScaleStart(ScaleStartDetails d) {
    if (d.pointerCount >= 2) {
      _drag = _SceneDrag.pinch;
      _lastPinch = 1;
      return;
    }
    if (_wallMode) {
      // Corner handles own wall editing; an empty-canvas drag orbits.
      _drag = _SceneDrag.orbit;
      return;
    }
    final id = _pickAt(d.localFocalPoint);
    if (id == null) {
      _drag = _SceneDrag.orbit;
      return;
    }
    final idx = _furniture.indexWhere((e) => e.id == id);
    final f = _furniture[idx];
    final p = floorPointAt(_rig.pose, _viewport, d.localFocalPoint);
    _drag = _SceneDrag.move;
    _moveId = id;
    _grabDelta = p == null ? Offset.zero : Offset(f.x - p.dx, f.y - p.dy);
    if (idx != _selectedIdx) setState(() => _selectedIdx = idx);
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    switch (_drag) {
      case _SceneDrag.move:
        final id = _moveId;
        if (id == null) return;
        final idx = _furniture.indexWhere((e) => e.id == id);
        if (idx < 0) return;
        final p = floorPointAt(_rig.pose, _viewport, d.localFocalPoint);
        if (p == null) return;
        final f = _furniture[idx];
        final nx = (p.dx + _grabDelta.dx)
            .clamp(0.0, max(0.0, _roomW - _footprintW(f)))
            .toDouble();
        final ny = (p.dy + _grabDelta.dy)
            .clamp(0.0, max(0.0, _roomH - _footprintH(f)))
            .toDouble();
        setState(() => _furniture[idx] = f.copyWith(x: nx, y: ny));
        _touchFurniture();
      case _SceneDrag.orbit:
        _rig.orbit(-d.focalPointDelta.dx * 0.008, d.focalPointDelta.dy * 0.006);
        _pushCamera();
      case _SceneDrag.pinch:
        if (d.scale > 0) {
          _rig.dolly(_lastPinch / d.scale);
          _lastPinch = d.scale;
          _pushCamera();
        }
      case _SceneDrag.none:
        break;
    }
  }

  void _onScaleEnd(ScaleEndDetails d) {
    final id = _moveId;
    if (_drag == _SceneDrag.move && id != null) {
      final idx = _furniture.indexWhere((e) => e.id == id);
      if (idx >= 0) _commitFurniture(_furniture[idx]);
    }
    _drag = _SceneDrag.none;
    _moveId = null;
  }

  // Wall-mode corner handles: projected chips, draggable in place. Wall
  // editing lives behind wall mode so a furniture drag can never grab one.
  List<Widget> _wallHandles() {
    if (!_wallMode) return const [];
    final pose = _rig.pose;
    return [
      for (var c = 0; c < _interior.length; c++)
        for (var i = 0; i < _interior[c].length; i++)
          Builder(builder: (ctx) {
            final pt = _interior[c][i];
            final pos =
                projectWorldPoint(pose, _viewport, pt.dx / 100, 0, pt.dy / 100);
            if (pos == null) return const SizedBox.shrink();
            return Positioned(
              left: pos.dx - 14,
              top: pos.dy - 14,
              child: GestureDetector(
                key: ValueKey('interior-handle-$c-$i'),
                onPanUpdate: (d) {
                  final p = floorPointAt(
                      _rig.pose, _viewport, _sceneLocal(d.globalPosition));
                  if (p == null) return;
                  final point = Offset(p.dx.clamp(0.0, _roomW).toDouble(), p.dy.clamp(0.0, _roomH).toDouble());
                  final next = [for (final chain in _interior) List.of(chain)];
                  next[c][i] = point;
                  if (!validRoomWalls(_walls, next, _roomW, _roomH, _furniture)) return;
                  setState(() => _interior[c][i] = point);
                  _touchWalls();
                },
                onPanEnd: (_) => _syncFurnitureNow(),
                child: Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(color: AppColors.accent, width: 3),
                    ),
                  ),
                ),
              ),
            );
          }),
      if (_walls.length >= 3) ...[
      for (var i = 0; i < _walls.length; i++)
        Builder(
          builder: (ctx) {
            final pos = projectWorldPoint(
                pose, _viewport, _walls[i].dx / 100, 0, _walls[i].dy / 100);
            if (pos == null) return const SizedBox.shrink();
            return Positioned(
              left: pos.dx - 14,
              top: pos.dy - 14,
              child: GestureDetector(
                key: ValueKey('wall-handle-$i'),
                onPanUpdate: (d) {
                  final p = floorPointAt(
                      _rig.pose, _viewport, _sceneLocal(d.globalPosition));
                  if (p == null) return;
                  final point = Offset(p.dx.clamp(0.0, _roomW).toDouble(), p.dy.clamp(0.0, _roomH).toDouble());
                  final next = List.of(_walls)..[i] = point;
                  if (!validRoomWalls(next, _interior, _roomW, _roomH, _furniture)) return;
                  setState(() => _walls[i] = point);
                  _touchWalls();
                },
                child: Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: AppColors.accent,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    ];
  }

  List<Widget> _dimOverlay() {
    final rect = _roomRectCm;
    final pose = _rig.pose;
    final top = projectWorldPoint(
        pose, _viewport, rect.center.dx / 100, 0.15, rect.top / 100);
    final left = projectWorldPoint(
        pose, _viewport, rect.left / 100, 0.15, rect.center.dy / 100);
    final wText = '${_roomW.toInt()} cm';
    final hText = '${_roomH.toInt()} cm';
    final wLabel = top == null
        ? null
        : Rect.fromLTWH(top.dx - 30, top.dy - 22, _dimLabelLength(wText), 22);
    var hLabel = left == null
        ? null
        : Rect.fromLTWH(left.dx - 12, left.dy - 10, 22, _dimLabelLength(hText));
    // Small rooms bring both edge midpoints together; slide the side label
    // along its edge until the two no longer cover each other.
    if (wLabel != null && hLabel != null && wLabel.inflate(4).overlaps(hLabel)) {
      final dy = hLabel.center.dy <= wLabel.center.dy
          ? wLabel.top - 4 - hLabel.bottom
          : wLabel.bottom + 4 - hLabel.top;
      hLabel = hLabel.translate(0, dy);
    }
    return [
      if (wLabel != null)
        _dimLabel(wText, top: wLabel.top, left: wLabel.left),
      if (hLabel != null)
        _dimLabel(hText, left: hLabel.left, top: hLabel.top, vertical: true),
    ];
  }

  @visibleForTesting
  Offset? debugFloorToScreen(Offset planCm) => projectWorldPoint(
      _rig.pose, _viewport, planCm.dx / 100, 0, planCm.dy / 100);

  @visibleForTesting
  Offset? debugFloorAt(Offset sceneLocal) =>
      floorPointAt(_rig.pose, _viewport, sceneLocal);

  // Screen position of the piece's box center (mid-height) — the natural
  // press point for select/drag.
  @visibleForTesting
  Offset? debugPieceToScreen(FurniturePlacement f) => projectWorldPoint(
        _rig.pose,
        _viewport,
        (f.x + _footprintW(f) / 2) / 100,
        plannerHeightMOf(f) / 2,
        (f.y + _footprintH(f) / 2) / 100,
      );

  // Each tap extends the open chain with a real wall (the first tap of a
  // chain is a post); "Finish wall" closes it so the next tap starts a new,
  // separate wall. Pieces the new wall cuts through settle beside it.
  void _addInteriorCorner(Offset p) {
    final next = [for (final chain in _interior) List.of(chain)];
    if (_chainOpen && next.isNotEmpty) {
      next.last.add(p);
    } else {
      next.add([p]);
    }
    if (!validRoomWalls(_walls, next, _roomW, _roomH, _furniture)) {
      showAppSnackbar(context, 'That wall would cross another wall or a placed item.');
      return;
    }
    if (_chainOpen && _interior.isNotEmpty) {
      final chain = _interior.last;
      if ((chain.last - p).distance < 12) return;
      setState(() => chain.add(p));
    } else {
      setState(() {
        _interior.add([p]);
        _chainOpen = true;
      });
    }
    _touchWalls();
    _syncFurnitureNow();
  }

  void _finishInteriorWall() {
    if (!_chainOpen) return;
    setState(() {
      _chainOpen = false;
      // A chain that never got a second corner is a stray post - drop it.
      if (_interior.isNotEmpty && _interior.last.length < 2) {
        _interior.removeLast();
      }
    });
    _touchWalls();
  }

  void _clearInteriorWalls() {
    if (_interior.isEmpty) return;
    final snapshot = [for (final c in _interior) List<Offset>.of(c)];
    setState(() {
      _interior.clear();
      _chainOpen = false;
    });
    _touchWalls();
    if (!mounted) return;
    showAppSnackbar(
      context,
      'Interior walls cleared',
      duration: const Duration(seconds: 4),
      actionLabel: 'Undo',
      onAction: () {
        if (!mounted || _interior.isNotEmpty) return;
        setState(() => _interior.addAll(snapshot));
        _touchWalls();
        _syncFurnitureNow();
      },
    );
  }

  @visibleForTesting
  List<List<Offset>> get debugInteriorWalls =>
      [for (final c in _interior) List.of(c)];

  // ─── Furniture actions ───

  void _removeFurniture(int idx) {
    if (idx < 0 || idx >= _furniture.length) return;
    final removed = _furniture[idx];
    final wasSelected = _selectedIdx == idx;
    setState(() {
      _furniture.removeAt(idx);
      if (wasSelected) {
        _selectedIdx = -1;
      } else if (_selectedIdx > idx) {
        _selectedIdx--;
      }
    });
    _bridge.syncFurniture(_furniture);
    showAppSnackbar(
      context,
      '${removed.name} removed',
      duration: const Duration(seconds: 4),
      actionLabel: 'Undo',
      onAction: () {
        if (!mounted || idx > _furniture.length) return;
        setState(() => _furniture.insert(idx, removed));
        _bridge.syncFurniture(_furniture);
      },
    );
  }

  Future<void> _confirmClearAll() async {
    if (_furniture.isEmpty && _walls.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear the plan?'),
        content: Text(_furniture.isEmpty
            ? 'This removes the wall outline from the plan.'
            : 'This removes all ${_furniture.length} placed items'
                '${_walls.isEmpty ? '' : ' and the wall outline'} from the plan.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final furniture = _furniture.toList();
    final walls = List<Offset>.of(_walls);
    final interior = [for (final c in _interior) List<Offset>.of(c)];
    setState(() {
      _furniture.clear();
      _walls.clear();
      _interior.clear();
      _chainOpen = false;
      _selectedIdx = -1;
    });
    _bridge.syncFurniture(_furniture);
    if (walls.isNotEmpty || interior.isNotEmpty) _touchWalls();
    showAppSnackbar(
      context,
      'Plan cleared',
      duration: const Duration(seconds: 4),
      actionLabel: 'Undo',
      onAction: () {
        if (!mounted) return;
        setState(() {
          _furniture = furniture;
          _walls.addAll(walls);
          _interior.addAll(interior);
        });
        _bridge.syncFurniture(_furniture);
        if (walls.isNotEmpty || interior.isNotEmpty) _touchWalls();
      },
    );
  }

  void _rotateSelected() {
    if (_selectedIdx < 0 || _selectedIdx >= _furniture.length) return;
    final f = _furniture[_selectedIdx];
    // Swapping the footprint can push the piece into a wall — settle, and
    // refuse the turn when the turned piece fits nowhere.
    final turned =
        _resolveDrop(f.copyWith(rotation: (f.rotation + 90) % 360));
    if (!placementFits(turned, others: _furniture,
        roomW: _roomW, roomH: _roomH, walls: _walls, interiorWalls: _interior)) {
      showAppSnackbar(context, 'No room to turn ${f.name} here.',
          isError: true);
      return;
    }
    setState(() => _furniture[_selectedIdx] = turned);
    _bridge.syncFurniture(_furniture);
  }

  // Shared by the scene drag commit and the size dialog.
  void _commitFurniture(FurniturePlacement moved) {
    setState(() {
      final idx = _furniture.indexWhere((e) => e.id == moved.id);
      if (idx < 0) return;
      final resolved = _resolveDrop(moved);
      if (placementFits(resolved, roomW: _roomW, roomH: _roomH, walls: _walls,
          interiorWalls: _interior, others: _furniture)) _furniture[idx] = resolved;
    });
    _bridge.syncFurniture(_furniture);
  }

  _Cat? _catFor(String iconName) {
    for (final c in _catalog) {
      if (c.iconName == iconName) return c;
    }
    return null;
  }

  Future<void> _openSizeDialog() async {
    if (_selectedIdx < 0 || _selectedIdx >= _furniture.length) return;
    final item = _furniture[_selectedIdx];
    final result = await showDialog<({double w, double h})>(
      context: context,
      builder: (_) => _SizeDialog(item: item, cat: _catFor(item.iconName)),
    );
    if (result == null || !mounted) return;
    if (_selectedIdx < 0 || _selectedIdx >= _furniture.length) return;
    final resized =
        _furniture[_selectedIdx].copyWith(width: result.w, height: result.h);
    final fitted = _fitInRoom(resized);
    if (fitted == null) {
      showAppSnackbar(
          context,
          '${resized.name} at ${_sizeLabel(resized)} is bigger than this '
          'room (${_roomW.toInt()}×${_roomH.toInt()} cm).',
          isError: true);
      return;
    }
    setState(() => _furniture[_selectedIdx] = fitted);
    _bridge.syncFurniture(_furniture);
  }

  Future<void> _openDimensionEdit() async {
    _widthCtrl.text = _roomW.toInt().toString();
    _heightCtrl.text = _roomH.toInt().toString();
    await showDialog<void>(
      context: context,
      builder:
          (dialog) => StatefulBuilder(
            builder:
                (_, refresh) => AlertDialog(
                  title: const Text('Room dimensions'),
                  content: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (label, ctrl, key) in [
                          ('Width', _widthCtrl, 'room-width'),
                          ('Length', _heightCtrl, 'room-length'),
                        ])
                          TextField(
                            key: Key(key),
                            controller: ctrl,
                            keyboardType: TextInputType.number,
                            inputFormatters: AppFormatters.wholeNumber(4),
                            decoration: InputDecoration(
                              labelText: '$label (cm)',
                              errorText: roomSideError(ctrl.text),
                            ),
                            onChanged: (_) => refresh(() {}),
                          ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialog),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: () {
                        if (_finishDimensionEdit()) Navigator.pop(dialog);
                      },
                      child: const Text('Apply'),
                    ),
                  ],
                ),
          ),
    );
  }

  bool _finishDimensionEdit() {
    if (roomSideError(_widthCtrl.text) != null ||
        roomSideError(_heightCtrl.text) != null) {
      showAppSnackbar(context,
          'Room sides must be $kMinRoomSideCm–$kMaxRoomSideCm cm.',
          isError: true);
      return false;
    }
    final error = _applyRoomSize(double.parse(_widthCtrl.text.trim()),
        double.parse(_heightCtrl.text.trim()));
    if (error != null) {
      showAppSnackbar(context, error, isError: true);
      return false;
    }
    return true;
  }

  String? _applyRoomSize(double w, double h) {
    if (roomSideError('${w.round()}') != null || roomSideError('${h.round()}') != null) {
      return 'Room sides must be $kMinRoomSideCm–$kMaxRoomSideCm cm.';
    }
    if (w == _roomW && h == _roomH) return null;
    final sx = w / _roomW, sy = h / _roomH;
    Offset scale(Offset p) => Offset(p.dx * sx, p.dy * sy);
    final walls = [for (final p in _walls) scale(p)];
    final interior = [
      for (final chain in _interior) [for (final p in chain) scale(p)],
    ];
    if (!validRoomWalls(walls, interior, w, h, _furniture)) {
      return 'Furniture would be outside ${w.round()} × ${h.round()} cm. Move it first.';
    }
    setState(() {
      _roomW = w;
      _roomH = h;
      _walls
        ..clear()
        ..addAll(walls);
      _interior
        ..clear()
        ..addAll(interior);
    });
    _warnUnfit();
    _touchWalls();
    _syncFurnitureNow();
    _reframeRig();
    _pushCamera();
    return null;
  }

  // ─── Room size presets ────────────────────────────────────────────────

  static const _roomPresets = [
    ('Small', 300, 300),
    ('Medium', 400, 400),
    ('Large', 500, 400),
    ('Long', 600, 300),
  ];

  void _addFromCatalog(_Cat cat) {
    final id =
        _nextPieceId('cat');
    final maxX = max(1, (_roomW - cat.defaultWidth).toInt());
    final maxY = max(1, (_roomH - cat.defaultHeight).toInt());
    var x = ((20 + _furniture.length * 30) % maxX)
        .toDouble()
        .clamp(5, max(5.0, _roomW - cat.defaultWidth - 5))
        .toDouble();
    var y = ((15 + _furniture.length * 35) % maxY)
        .toDouble()
        .clamp(5, max(5.0, _roomH - cat.defaultHeight - 5))
        .toDouble();
    var item = FurniturePlacement(
      id: id,
      name: cat.name,
      iconName: cat.iconName,
      x: x,
      y: y,
      width: cat.defaultWidth,
      height: cat.defaultHeight,
      imageAsset: cat.imageAsset,
    );
    // Refuse pieces bigger than the room (either way round) instead of
    // parking them through a wall; otherwise land on clear floor and select
    // the new piece so it is easy to spot.
    final fitted = _fitInRoom(item);
    if (fitted == null) {
      showAppSnackbar(
          context,
          '${item.name} (${_sizeLabel(item)}) is bigger than this room '
          '(${_roomW.toInt()}×${_roomH.toInt()} cm).',
          isError: true);
      return;
    }
    setState(() {
      _furniture.add(fitted);
      _selectedIdx = _furniture.length - 1;
    });
    _bridge.syncFurniture(_furniture);
  }

  Future<void> _openFurniturePicker() async {
    final picked = await showCatalogPickerSheet<_Cat>(
      context: context,
      title: 'Add furniture',
      subtitle: 'Tap an item to place it on the plan',
      items: _catalog,
      labelOf: (c) => c.name,
      categoryOf: (c) => c.category,
      tileBuilder: (_, cat) => _CatalogThumb(cat: cat),
    );
    if (picked == null || !mounted) return;
    _addFromCatalog(picked);
  }

  // In-memory copy of the current plan for the walkthrough; id stays empty
  // until something has been saved, so its Save knows create vs update.
  RoomDesign _snapshotDesign() => RoomDesign(
        id: _designId ?? '',
        name: _designName ?? 'My $_roomTypeLabel Design',
        roomType: _roomType,
        widthCm: _roomW,
        heightCm: _roomH,
        furniture: List.of(_furniture),
        walls: List.of(_walls),
        interiorWalls: [for (final c in _interior) List.of(c)],
        detectedItems: _found.map((f) => f.label).toList(),
        floorFinishType: _floorFinishType,
        floorFinishColor: _floorFinishColor,
        wallFinishType: _wallFinishType,
        wallFinishColor: _wallFinishColor,
        createdAt: _designCreatedAt ?? DateTime.now(),
        updatedAt: DateTime.now(),
        userId: widget.existingDesign?.userId ?? '',
      );

  // Pull a walkthrough result back into the editor — adopted fields make
  // the next save update the same design instead of minting a duplicate.
  void _adoptDesign(RoomDesign d) {
    setState(() {
      // An unsaved plan comes back with an empty id; keep it "not saved yet".
      _designId = d.id.isEmpty ? null : d.id;
      _designName = _designId == null ? _designName : d.name;
      _designCreatedAt = _designId == null ? _designCreatedAt : d.createdAt;
      _roomW = d.widthCm;
      _roomH = d.heightCm;
      _roomType = d.roomType;
      _walls
        ..clear()
        ..addAll(d.walls);
      _interior
        ..clear()
        ..addAll([for (final c in d.interiorWalls) List.of(c)]);
      _chainOpen = false;
      // Render clamp: round-tripped placements settle instead of drawing
      // inside a wall.
      _furniture = clampAllPlacements(List.of(d.furniture),
          roomW: _roomW, roomH: _roomH, walls: _walls, interiorWalls: _interior);
      _floorFinishType = d.floorFinishType;
      _floorFinishColor = d.floorFinishColor;
      _wallFinishType = d.wallFinishType;
      _wallFinishColor = d.wallFinishColor;
      _selectedIdx = -1;
    });
    _touchWalls();
    _bridge.syncFurniture(_furniture);
    _reframeRig();
    _pushCamera();
  }

  Future<void> _shareLink() => shareDesignLink(context, ref, _snapshotDesign());

  bool _autoExportStarted = false;
  bool _capturing = false;

  int? _priceOf(FurniturePlacement f) {
    final id = f.productId;
    if (id == null || id.isEmpty) return null;
    for (final p in ref.read(marketplaceProductsProvider).valueOrNull ?? const <Product>[]) {
      if (p.id == id) return p.price;
    }
    return null;
  }

  // Front/corner/side/top pictures straight from the 3D view; the user's
  // camera is put back afterwards.
  Future<List<PlanView>> _captureViews() async {
    if (!_bridge.controller.isBound) return const [];
    final saved = (_rig.azimuthRad, _rig.polarRad, _rig.distanceM, _rig.targetXm, _rig.targetZm);
    setState(() {
      _capturing = true;
      _selectedIdx = -1;
    });
    final shots = <PlanView>[];
    try {
      await _bridge.settled;
      for (final (label, az, polar) in [
        ('Corner view', -pi / 4, 0.95),
        ('Front view', pi / 2, 0.9),
        ('Side view', 0.0, 0.9),
        ('Top view', pi / 2, 0.06),
      ]) {
        if (!mounted) break;
        _reframeRig();
        _rig
          ..azimuthRad = az
          ..polarRad = polar;
        _pushCamera();
        await Future.delayed(const Duration(milliseconds: 350));
        await _bridge.settled;
        await Future.delayed(const Duration(milliseconds: 450));
        final bytes = await _bridge.controller.snapshot();
        if (bytes != null && bytes.isNotEmpty) shots.add((label: label, bytes: bytes));
      }
    } finally {
      _rig
        ..azimuthRad = saved.$1
        ..polarRad = saved.$2
        ..distanceM = saved.$3
        ..targetXm = saved.$4
        ..targetZm = saved.$5;
      if (mounted) {
        _pushCamera();
        setState(() => _capturing = false);
      }
    }
    return shots;
  }

  Future<void> _exportPlanPdf() async {
    final views = await _captureViews();
    if (!mounted) return;
    await saveExport(context, 'Floor_plan_${_designName ?? 'design'}', ExportFormat.pdf,
        () => floorPlanPdf(
            _hasUnsavedChanges || widget.existingDesign == null
                ? _snapshotDesign()
                : _snapshotDesign().copyWith(updatedAt: widget.existingDesign!.updatedAt),
            views: views,
            priceOf: _priceOf));
  }

  Future<void> _exportPlanMenu() async {
    final f = await pickExportFormat(context, what: 'floor plan');
    if (f == null || !mounted) return;
    if (f == ExportFormat.csv) {
      await exportPlanCsv(context, _snapshotDesign());
    } else {
      await _exportPlanPdf();
    }
  }

  Future<void> _autoExport() async {
    if (!mounted) return;
    await _exportPlanPdf();
    if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
  }

  String? _savedFingerprint;

  String _fingerprint() {
    final m = _snapshotDesign().toJson()
      ..remove('id')
      ..remove('name')
      ..remove('createdAt')
      ..remove('updatedAt')
      ..remove('userId')
      ..remove('detectedItems');
    return jsonEncode(m);
  }

  bool get _hasUnsavedChanges =>
      _stage == _Stage.plan && _fingerprint() != _savedFingerprint;

  Future<void> _confirmLeave() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save your changes?'),
        content: const Text('You changed this design. Leaving now will lose those changes.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: const Text('Discard')),
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Keep editing')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            style: ElevatedButton.styleFrom(minimumSize: Size.zero),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'discard') {
      _savedFingerprint = _fingerprint();
      Navigator.of(context).pop();
    } else if (choice == 'save') {
      await _saveDesign();
    }
  }

  // A new design never reuses a saved name, so the Saved list stays readable.
  String _freshDesignName() {
    final base = 'My $_roomTypeLabel Design';
    final taken = {
      for (final d in ref.read(savedDesignsProvider).valueOrNull ?? const <RoomDesign>[])
        d.name.trim().toLowerCase(),
    };
    if (!taken.contains(base.toLowerCase())) return base;
    var n = 2;
    while (taken.contains('$base $n'.toLowerCase())) {
      n++;
    }
    return '$base $n';
  }

  Future<void> _saveDesign() async {
    if (!await requireAccount(context, ref, 'save your designs')) return;
    if (!mounted) return;
    final user = ref.read(currentUserProvider);
    if (user == null) {
      if (mounted) {
        showAppSnackbar(context, 'Please sign in to save designs',
            isError: true);
      }
      return;
    }

    final nameCtrl = TextEditingController(
        text: _designName ?? _freshDesignName());

    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        actionsAlignment: MainAxisAlignment.center,
        title: const Text('Save Design'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Design name',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, nameCtrl.text.trim()),
            style: ElevatedButton.styleFrom(minimumSize: Size.zero),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (name == null || name.isEmpty) return;

    final ds = ref.read(roomDesignDatasourceProvider);
    final now = DateTime.now();
    final existingId =
        (_designId == null || _designId!.isEmpty) ? null : _designId;
    final designId = existingId ?? 'design-${now.millisecondsSinceEpoch}';

    final design = RoomDesign(
      id: designId,
      name: name,
      roomType: _roomType,
      widthCm: _roomW,
      heightCm: _roomH,
      furniture: _furniture,
      walls: List.of(_walls),
      interiorWalls: [for (final c in _interior) List.of(c)],
      detectedItems: _found.map((f) => f.label).toList(),
      floorFinishType: _floorFinishType,
      floorFinishColor: _floorFinishColor,
      wallFinishType: _wallFinishType,
      wallFinishColor: _wallFinishColor,
      userId: user.uid,
      createdAt: _designCreatedAt ?? now,
      updatedAt: now,
    );

    try {
      if (existingId != null) {
        await ds.updateDesign(designId, design.toJson());
      } else {
        await ds.createDesign(
            designId: designId, data: design.toJson());
      }
      _designId = designId;
      _designName = name;
      _designCreatedAt = design.createdAt;
      _savedFingerprint = _fingerprint();
    } catch (e) {
      if (mounted) {
        showAppSnackbar(
          context,
          userMessage(e,
              fallback: 'Could not save your design. Please try again.'),
          isError: true,
          duration: const Duration(seconds: 4),
        );
      }
      return;
    }
    if (!mounted) return;
    showAppSnackbar(
      context,
      'Design "$name" saved!',
      duration: const Duration(seconds: 3),
    );
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop(true);
  }

  String get _roomTypeLabel {
    for (final rt in _roomTypes) {
      if (rt.$1 == _roomType) return rt.$2;
    }
    return _roomType;
  }

  Future<void> _pickRoomType() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Room type'),
        children: [
          for (final rt in _roomTypes)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, rt.$1),
              child: Row(
                children: [
                  Icon(rt.$3, size: 20),
                  const SizedBox(width: 10),
                  Text(rt.$2),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _roomType = picked);
  }

  Future<void> _onPlannerMenu(String action) async {
    switch (action) {
      case 'scan':
        await _openScanner();
      case 'ar':
        // Same round-trip as Walk Through: capture a scanned outline in AR
        // and adopt it back here.
        final updated = await context.push<RoomDesign>(
          '/ar-viewer',
          extra: ArViewerArgs(
            items: ArFurnitureLibrary.fromIconNames(
                _furniture.map((f) => f.iconName).toList()),
            design: _snapshotDesign(),
          ),
        );
        if (!mounted) return;
        if (updated != null) _adoptDesign(updated);
        _rebuildSceneWhenSettled();
      case 'walk':
        final saved = await context.push<RoomDesign>(
          '/walkthrough',
          extra: _snapshotDesign(),
        );
        if (!mounted) return;
        if (saved != null) _adoptDesign(saved);
        _rebuildSceneWhenSettled();
      case 'share':
        await _shareLink();
      case 'export':
        await _exportPlanMenu();
    }
  }

  // The scanner is a full-screen tool: hide the tab bar while it is open.
  void _syncTabBar() {
    final hide = _stage != _Stage.plan;
    if (homeownerNavHidden.value != hide) homeownerNavHidden.value = hide;
  }

  @override
  void dispose() {
    if (homeownerNavHidden.value) homeownerNavHidden.value = false;
    _shellThrottle?.cancel();
    _furnitureThrottle?.cancel();
    try {
      _cam?.dispose();
    } catch (_) {}
    _wallsRev.dispose();
    _sceneRev.dispose();
    _widthCtrl.dispose();
    _heightCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = _stage != _Stage.plan;
    final bgColor = isDark ? Colors.black : AppColors.background;
    final fgColor = isDark ? Colors.white : AppColors.textPrimary;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncTabBar();
    });
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: PopScope(
        // Back while scanning closes the scanner, not the planner/tab; a
        // pushed editor with unsaved edits asks before throwing them away.
        canPop: _stage == _Stage.plan &&
            !(Navigator.of(context).canPop() && _hasUnsavedChanges),
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_stage != _Stage.plan) {
            if (!_scanReading) _closeScanner();
          } else {
            _confirmLeave();
          }
        },
        child: Scaffold(
        backgroundColor: bgColor,
        body: Column(
          children: [
            // ── Page controls (no AppBar band) ──
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 4, 4),
                child: Row(
                  children: [
                    if (Navigator.of(context).canPop()) ...[
                      FloatingBackButton(
                        onTap: () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 8),
                    ] else
                      const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        switch (_stage) {
                          _Stage.init || _Stage.scanning => 'Scan your room',
                          _Stage.plan => _designId != null
                              ? 'Edit: ${_designName ?? 'Design'}'
                              : 'Room Planner',
                        },
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: isDark
                            ? GoogleFonts.poppins(
                                color: fgColor,
                                fontWeight: FontWeight.w600,
                                fontSize: 18,
                              )
                            : GoogleFonts.poppins(
                                color: fgColor,
                                fontWeight: FontWeight.w700,
                                fontSize: 22,
                                letterSpacing: -0.3,
                                height: 1.2,
                              ),
                      ),
                    ),
                    // One labelled Save plus a labelled menu: five bare icons
                    // squeezed the title onto two lines and were unclear.
                    if (_stage == _Stage.plan) ...[
                      Tooltip(
                        message: 'Save Design',
                        child: TextButton.icon(
                          key: const Key('planner-save'),
                          onPressed: _saveDesign,
                          icon: Icon(Icons.save_outlined,
                              size: 18, color: fgColor),
                          label: Text('Save',
                              style: GoogleFonts.poppins(
                                  color: fgColor,
                                  fontWeight: FontWeight.w600)),
                          style: TextButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8)),
                        ),
                      ),
                      PopupMenuButton<String>(
                        key: const Key('planner-more'),
                        tooltip: 'More options',
                        icon: Icon(Icons.more_vert, color: fgColor),
                        onSelected: _onPlannerMenu,
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'scan',
                            child: ListTile(
                              leading: Icon(Icons.camera_alt_outlined),
                              title: Text('Scan room'),
                              subtitle: Text('Read floor, walls and furniture'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          PopupMenuItem(
                            value: 'ar',
                            child: ListTile(
                              leading: Icon(Icons.view_in_ar_outlined),
                              title: Text('View in AR'),
                              subtitle: Text('See it in your real room'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          PopupMenuItem(
                            value: 'walk',
                            child: ListTile(
                              leading: Icon(Icons.directions_walk),
                              title: Text('Walk through'),
                              subtitle: Text('Explore it in first person'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          PopupMenuItem(
                            value: 'share',
                            child: ListTile(
                              key: Key('planner-share'),
                              leading: Icon(Icons.share_outlined),
                              title: Text('Share link'),
                              subtitle: Text('Anyone can view it in 3D'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                          PopupMenuItem(
                            value: 'export',
                            child: ListTile(
                              key: Key('planner-export'),
                              leading: Icon(Icons.download_outlined),
                              title: Text('Export floor plan'),
                              subtitle: Text('PDF with 3D views, or CSV'),
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          // ── Body ──
          Expanded(
            child: switch (_stage) {
              _Stage.init => _initView(),
              _Stage.scanning => _scanView(),
              _Stage.plan => _planEditor(),
            },
          ),
        ],
        ),
      ),
      ),
    );
  }

  // ─── Init view (camera preview) ───
  Widget _camPreview() {
    final cam = _cam;
    if (cam == null || !cam.value.isInitialized) {
      return const ColoredBox(
          color: Colors.black,
          child: Center(
              child:
                  Icon(Icons.camera_alt, size: 64, color: Colors.white38)));
    }
    return CameraPreview(cam);
  }

  // Camera view: one clear action, a tip, and a way back.
  Widget _initView() {
    final ready = _cam != null && _cam!.value.isInitialized;
    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: _camPreview()),
              ),
              Positioned(
                left: 12,
                right: 12,
                top: 12,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    'Stand back and fit the floor, a wall and your furniture '
                    'in the picture. Good light helps.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.poppins(
                        fontSize: 13, color: Colors.white),
                  ),
                ),
              ),
              if (_scanViews > 0)
                Positioned(
                  right: 12,
                  bottom: 12,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                        color: AppColors.accent,
                        borderRadius: BorderRadius.circular(20)),
                    child: Text(
                        '$_scanViews view${_scanViews == 1 ? '' : 's'} read',
                        style: GoogleFonts.poppins(
                            color: Colors.white, fontSize: 12)),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const Key('scan-cancel'),
                  onPressed: _scanViews > 0
                      ? () => setState(() => _stage = _Stage.scanning)
                      : _closeScanner,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white38),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: Text(_scanViews > 0 ? 'Review' : 'Cancel'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: ElevatedButton.icon(
                  key: const Key('scan-capture'),
                  onPressed: ready ? _captureAndRead : null,
                  icon: const Icon(Icons.camera, size: 22),
                  label: const Text('Scan this view'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // Review: the photo, what was read, and what to do with it.
  Widget _scanView() {
    final shot = _scanShot;
    final finish = _scanFinish;
    final hasResult = _scanViews > 0;
    final white = GoogleFonts.poppins(fontSize: 14, color: Colors.white);
    final muted = GoogleFonts.poppins(fontSize: 12, color: Colors.white70);

    Widget swatchRow(String label, String? value, int? argb) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: argb == null ? Colors.white12 : Color(argb),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.white38),
                ),
              ),
              const SizedBox(width: 10),
              Text('$label  ', style: muted),
              Expanded(
                child: Text(value ?? 'Not recognised',
                    style: white, overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
        );

    return Column(
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: shot == null
                    ? const ColoredBox(color: Colors.black)
                    : Image.memory(shot, fit: BoxFit.cover),
              ),
              if (_scanReading)
                Container(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const CircularProgressIndicator(color: Colors.white),
                      const SizedBox(height: 14),
                      Text('Reading your room…', style: white),
                      const SizedBox(height: 4),
                      Text('The first scan can take up to a minute.',
                          style: muted),
                    ],
                  ),
                ),
            ],
          ),
        ),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_scanError != null) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.info_outline,
                        color: Colors.orangeAccent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_scanError!, style: white)),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              if (hasResult && !_scanReading) ...[
                swatchRow(
                    'Floor',
                    finish?.floorType == null
                        ? null
                        : RoomFinishCatalog.floorLabel(finish!.floorType!),
                    finish?.floorColorArgb),
                swatchRow(
                    'Walls',
                    finish?.wallType == null
                        ? null
                        : RoomFinishCatalog.wallLabel(finish!.wallType!),
                    finish?.wallColorArgb),
                const SizedBox(height: 4),
                Text(
                    _scanItems.isEmpty
                        ? 'No furniture recognised yet.'
                        : 'Furniture found — untick anything you do not want:',
                    style: muted),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final name in _scanItems)
                      FilterChip(
                        key: Key('scan-item-$name'),
                        label: Text(name),
                        selected: _scanPicked.contains(name),
                        onSelected: (v) => setState(() =>
                            v ? _scanPicked.add(name) : _scanPicked.remove(name)),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const Key('scan-again'),
                  onPressed: _scanReading
                      ? null
                      : () => setState(() {
                            _scanError = null;
                            _stage = _Stage.init;
                          }),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: const BorderSide(color: Colors.white38),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: Text(hasResult ? 'Scan another view' : 'Try again'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton(
                  key: const Key('scan-apply'),
                  onPressed: (_scanReading || !hasResult) ? null : _applyScan,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  child: const Text('Use in my room'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ─── Floor plan editor ───
  Widget _planEditor() {
    // Short screens (or large text) can't fit the fixed panels plus a usable
    // 3D view. The scene always keeps the leftover space (and its gestures —
    // a scrolling page stole wall-handle drags); only the bottom panels
    // scroll, capped at half the height, and the preset chips step aside.
    return LayoutBuilder(builder: (context, constraints) {
      final ts = MediaQuery.textScalerOf(context).scale(1);
      final compact = !_sceneExpanded &&
          constraints.maxHeight.isFinite &&
          constraints.maxHeight < 600 * ts;
      return _planEditorColumn(
          compact: compact,
          bottomMax: constraints.maxHeight.isFinite
              ? constraints.maxHeight * 0.5
              : double.infinity);
    });
  }

  Widget _planEditorColumn({required bool compact, required double bottomMax}) {
    final bottomClearance = MediaQuery.paddingOf(context).bottom + 8;
    return Column(
      children: [
        if (!compact &&
            !_sceneExpanded &&
            _furniture.isEmpty &&
            widget.existingDesign == null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            color: AppColors.surface,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.crop_square, size: 16, color: AppColors.accent),
                    const SizedBox(width: 6),
                    Text('Room Size',
                        style: GoogleFonts.poppins(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary)),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text('— then add furniture from the catalog below',
                          style: GoogleFonts.poppins(
                              fontSize: 11, color: AppColors.textHint)),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _roomPresets.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, i) {
                      final p = _roomPresets[i];
                      final isSelected = _roomW == p.$2.toDouble() && _roomH == p.$3.toDouble();
                      return GestureDetector(
                        onTap: () {
                          if (!validRoomWalls(_walls, _interior, p.$2.toDouble(), p.$3.toDouble(), _furniture)) {
                            showAppSnackbar(context, 'The existing walls do not fit this room size.');
                            return;
                          }
                          setState(() {
                            _roomW = p.$2.toDouble();
                            _roomH = p.$3.toDouble();
                          });
                          _warnUnfit();
                          _touchWalls();
                          _syncFurnitureNow();
                          _reframeRig();
                          _pushCamera();
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                          decoration: BoxDecoration(
                            color: isSelected ? AppColors.accent : AppColors.background,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isSelected ? AppColors.accent : AppColors.border,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(p.$1,
                                  style: GoogleFonts.poppins(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: isSelected ? Colors.white : AppColors.textPrimary)),
                              const SizedBox(width: 6),
                              Text('${p.$2}×${p.$3}cm',
                                  style: GoogleFonts.poppins(
                                      fontSize: 11,
                                      color: isSelected ? Colors.white70 : AppColors.textHint)),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),

        Expanded(
          child: Padding(
            padding: _sceneExpanded
                ? const EdgeInsets.fromLTRB(6, 4, 6, 6)
                : const EdgeInsets.all(16),
            child: LayoutBuilder(
              builder: (ctx, constraints) {
                _viewport = constraints.biggest;
                _frameForViewportOnce();
                return Stack(
                  key: _sceneKey,
                  children: [
                    Positioned.fill(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Scene3DView(
                          key: ValueKey('planner-scene3d-$_sceneGen'),
                          controller: _bridge.controller,
                          onTap: _onSceneTap,
                          onLongPress: _onSceneLongPress,
                          onScaleStart: _onScaleStart,
                          onScaleUpdate: _onScaleUpdate,
                          onScaleEnd: _onScaleEnd,
                          fallback: _fallbackPreview(),
                        ),
                      ),
                    ),
                    // Projected overlays: re-project on every camera move.
                    // The inner Stack is hit-transparent except for the
                    // wall handles, so scene gestures pass through.
                    ValueListenableBuilder<int>(
                      valueListenable: _sceneRev,
                      builder: (_, __, ___) => Stack(
                        children: [
                          if (_selectedIdx >= 0 &&
                              _selectedIdx < _furniture.length)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: CustomPaint(
                                  painter: _SelectionBoxPainter(
                                    pose: _rig.pose,
                                    viewport: _viewport,
                                    item: _furniture[_selectedIdx],
                                    heightM: plannerHeightMOf(
                                        _furniture[_selectedIdx]),
                                  ),
                                ),
                              ),
                            ),
                          ..._dimOverlay(),
                          ..._wallHandles(),
                        ],
                      ),
                    ),
                    Positioned(
                      top: 6,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: GestureDetector(
                          onTap: _pickRoomType,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 3),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.75),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      _roomTypeLabel,
                                      style: GoogleFonts.poppins(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                const Icon(Icons.arrow_drop_down,
                                    size: 14, color: Colors.white),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Top-left: the right-hand control column can grow to the
                    // top on shorter screens and used to cover this button.
                    Positioned(
                      top: 6,
                      left: 6,
                      child: _cameraResetButton(),
                    ),
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: _zoomControls(),
                    ),
                    if (_sizeBarOpen)
                      Positioned(
                        left: 8,
                        right: 60,
                        bottom: 8,
                        child: RoomSizeBar(
                          key: const ValueKey('planner-size-bar'),
                          widthCm: _roomW,
                          depthCm: _roomH,
                          onApply: (w, h, _) => _applyRoomSize(w, h),
                          onClose: () => setState(() => _sizeBarOpen = false),
                        ),
                      ),
                    // The 3D surface is captured directly, so this banner
                    // never shows up in the pictures.
                    if (_capturing)
                      Positioned.fill(
                        child: AbsorbPointer(
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: Container(
                              key: const ValueKey('planner-capturing'),
                              margin: const EdgeInsets.only(bottom: 16),
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(
                                color: AppColors.textPrimary.withValues(alpha: 0.85),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                                SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
                                SizedBox(width: 10),
                                Text('Taking 3D pictures for your PDF…',
                                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                              ]),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),

        _BottomPanels(
          compact: compact,
          maxHeight: bottomMax,
          children: [
        if (_selectedIdx >= 0 &&
            _selectedIdx < _furniture.length)
          Container(
            key: const ValueKey('planner-selection-bar'),
            padding: const EdgeInsets.fromLTRB(
                16, 4, 8, 2),
            color: AppColors.surface,
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 34,
                    height: 34,
                    child: _selectionThumb(_furniture[_selectedIdx]),
                  ),
                ),
                const SizedBox(width: 8),
                Icon(Icons.touch_app,
                    size: 16, color: AppColors.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${_furniture[_selectedIdx].name} · '
                    '${_furniture[_selectedIdx].width.toInt()}×'
                    '${_furniture[_selectedIdx].height.toInt()} cm',
                    style: GoogleFonts.poppins(
                        fontWeight: FontWeight.w600,
                        fontSize: 13),
                  ),
                ),
                if (_furniture[_selectedIdx].rotation % 360 != 0)
                  const Padding(
                    padding: EdgeInsets.only(right: 4),
                    child: Icon(Icons.rotate_90_degrees_cw,
                        key: ValueKey('rotation-badge'),
                        size: 14,
                        color: AppColors.accent),
                  ),
                TextButton.icon(
                  onPressed: _openSizeDialog,
                  icon: const Icon(Icons.aspect_ratio, size: 15),
                  label: const Text('Size'),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.accent,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8),
                    minimumSize: Size.zero,
                    visualDensity:
                        VisualDensity.compact,
                  ),
                ),
                TextButton.icon(
                  onPressed: _rotateSelected,
                  icon: const Icon(
                      Icons.rotate_90_degrees_cw,
                      size: 15),
                  label: const Text('Rotate'),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.accent,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8),
                    minimumSize: Size.zero,
                    visualDensity:
                        VisualDensity.compact,
                  ),
                ),
                IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: AppColors.error),
                  onPressed: () =>
                      _removeFurniture(_selectedIdx),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
          ),

        if (!_sceneExpanded) _catalogPanel(),

        if (!_sceneExpanded)
        Container(
          padding:
              const EdgeInsets.fromLTRB(16, 8, 16, 8),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border:
                Border(top: BorderSide(color: AppColors.border)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
                GestureDetector(
                  onTap: _openDimensionEdit,
                  child: Row(
                    children: [
                      Icon(Icons.crop_free,
                          size: 18,
                          color: AppColors.textSecondary),
                      const SizedBox(width: 6),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                              'Room: ${_roomW.toInt()} × ${_roomH.toInt()} cm'
                              '${_walls.length >= 3 ? '  •  ${_walls.length}-wall shape' : ''}',
                              maxLines: 1,
                              style: GoogleFonts.poppins(
                                  fontSize: 13,
                                  color: AppColors.textSecondary)),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(Icons.edit,
                          size: 14, color: AppColors.textHint),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              // One row on every phone: a wrapping layout pushed Clear onto a
              // second line on narrow screens and squeezed the catalogue.
              // Labels scale down instead of being cut off.
              Row(
                children: [
                  Expanded(
                    flex: 5,
                    child: FilledButton.icon(
                      onPressed: _openFurniturePicker,
                      icon: const Icon(Icons.add, size: 18),
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          _furniture.isEmpty
                              ? 'Add furniture'
                              : 'Add · ${_furniture.length} placed',
                          maxLines: 1,
                        ),
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.accent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 12),
                        minimumSize: Size.zero,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 4,
                    child: GestureDetector(
                      onLongPress:
                          _interior.isEmpty ? null : _clearInteriorWalls,
                      child: OutlinedButton.icon(
                        key: const ValueKey('planner-walls-toggle'),
                        onPressed: () {
                          if (_wallMode) _finishInteriorWall();
                          setState(() => _wallMode = !_wallMode);
                        },
                        icon: Icon(
                          _wallMode ? Icons.check : Icons.polyline_outlined,
                          size: 18,
                        ),
                        label: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(_wallMode ? 'Done' : 'Add walls',
                              maxLines: 1),
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 12),
                          minimumSize: Size.zero,
                          foregroundColor: _wallMode
                              ? AppColors.accent
                              : AppColors.textPrimary,
                          side: BorderSide(
                              color: _wallMode
                                  ? AppColors.accent
                                  : AppColors.border),
                        ),
                      ),
                    ),
                  ),
                  if (_wallMode && _chainOpen) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 4,
                      child: FilledButton.tonalIcon(
                        key: const ValueKey('planner-finish-wall'),
                        onPressed: _finishInteriorWall,
                        icon: const Icon(Icons.done_all, size: 18),
                        label: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('Finish wall', maxLines: 1),
                        ),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 12),
                          minimumSize: Size.zero,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: OutlinedButton.icon(
                      onPressed: (_furniture.isEmpty &&
                              _walls.isEmpty &&
                              _interior.isEmpty)
                          ? null
                          : _confirmClearAll,
                      icon: const Icon(Icons.clear_all, size: 18),
                      label: const FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text('Clear', maxLines: 1),
                      ),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 12),
                        minimumSize: Size.zero,
                      ),
                    ),
                  ),
                ],
              ),
              if (_wallMode) ...[
                const SizedBox(height: 6),
                Text(
                  _chainOpen
                      ? 'Tap to continue this wall · Finish wall to start another · drag a corner to adjust'
                      : 'Tap the floor to start an interior wall — each tap adds a corner. Long-press to clear walls.',
                  style: GoogleFonts.poppins(
                      fontSize: 11, color: AppColors.accent),
                ),
              ],
            ],
          ),
        ),
        SizedBox(height: bottomClearance),
          ],
        ),
      ],
    );
  }

  static double _dimLabelLength(String text) => text.length * 7.0 + 16;

  Widget _dimLabel(String text,
      {double? top, double? left, bool vertical = false}) {
    final child = IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: AppColors.border),
        ),
        child: Text(text,
            style: GoogleFonts.poppins(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary)),
      ),
    );
    return Positioned(
      top: top,
      left: left,
      child: vertical
          ? RotatedBox(quarterTurns: 3, child: child)
          : child,
    );
  }

  // ─── Static 3D fallback (unsupported platforms) ───
  // Never spins — the planner room must not auto-rotate.

  Widget _fallbackPreview() => PlanPreview3D(
        design: _snapshotDesign(),
        finishes: _previewFinishes,
        spin: false,
      );

  // Zoom = dolly the orbit camera toward / away from the room center; the
  // expand toggle gives the 3D view the whole screen.
  void _zoomBy(double factor) {
    _rig.dolly(factor);
    _pushCamera();
  }

  Widget _roundSceneButton({
    required Key key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: AppColors.surface.withValues(alpha: 0.92),
        shape: const CircleBorder(),
        elevation: 2,
        child: InkWell(
          key: key,
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(9),
            child: Icon(icon, size: 20, color: AppColors.textPrimary),
          ),
        ),
      ),
    );
  }

  Widget _zoomControls() {
    final preset = ref.watch(lightingPresetProvider);
    if (_bridge.controller.lighting != preset) {
      _bridge.controller.setLighting(preset);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _roundSceneButton(
          key: const ValueKey('planner-lighting'),
          icon: preset.icon,
          tooltip: 'Lighting: ${preset.label}',
          onTap: () => showLightingSheet(context, ref),
        ),
        const SizedBox(height: 10),
        _roundSceneButton(
          key: const ValueKey('planner-room-size'),
          icon: Icons.straighten,
          tooltip: 'Room size',
          onTap: () => setState(() => _sizeBarOpen = !_sizeBarOpen),
        ),
        const SizedBox(height: 10),
        _roundSceneButton(
          key: const ValueKey('planner-expand'),
          icon: _sceneExpanded ? Icons.fullscreen_exit : Icons.fullscreen,
          tooltip: _sceneExpanded ? 'Exit full view' : 'Full view',
          onTap: () => setState(() => _sceneExpanded = !_sceneExpanded),
        ),
        const SizedBox(height: 10),
        _roundSceneButton(
          key: const ValueKey('planner-zoom-in'),
          icon: Icons.add,
          tooltip: 'Zoom in',
          onTap: () => _zoomBy(0.8),
        ),
        const SizedBox(height: 8),
        _roundSceneButton(
          key: const ValueKey('planner-zoom-out'),
          icon: Icons.remove,
          tooltip: 'Zoom out',
          onTap: () => _zoomBy(1.25),
        ),
      ],
    );
  }

  Widget _cameraResetButton() {
    return GestureDetector(
      key: const ValueKey('planner-camera-reset'),
      onTap: () {
        _reframeRig();
        _pushCamera();
      },
      child: Container(
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: AppColors.surface,
          shape: BoxShape.circle,
          border: Border.all(color: AppColors.border),
        ),
        child: Icon(Icons.filter_center_focus,
            size: 16, color: AppColors.textSecondary),
      ),
    );
  }

  Widget _selectionThumb(FurniturePlacement item) {
    final path = _imagePathOf(item);
    final fallback = Container(
      color: AppColors.accent.withValues(alpha: 0.08),
      child: Icon(_iconFor(item.iconName), size: 18, color: AppColors.accent),
    );
    final url = item.imageUrl;
    if (url != null && url.startsWith('http')) {
      return ColoredBox(
        color: Colors.white,
        child: Image.network(url,
            fit: BoxFit.contain, errorBuilder: (_, __, ___) => fallback),
      );
    }
    if (path == null) return fallback;
    return Image.asset(
      path,
      fit: BoxFit.contain,
      errorBuilder: (_, __, ___) => fallback,
    );
  }

  FinishSelection? get _previewFinishes {
    if (_floorFinishType == null && _wallFinishType == null) return null;
    return finishSelectionFrom(_snapshotDesign());
  }

  // ─── Photo catalogue panel (Homestyler-style) ───

  String _catLabel(String category) => category == 'All'
      ? 'All'
      : category[0].toUpperCase() + category.substring(1);

  static const _marketCategory = 'Marketplace';

  // Live marketplace products with a ready 3D model sit first under "All" and
  // in their own tab; they place at the seller's size with their own GLB.
  static const double _tileImageH = 72;

  Widget _catalogPanel() {
    final market = ref.watch(marketplace3dProductsProvider);
    final categories = <String>[
      'All',
      if (market.isNotEmpty) _marketCategory,
      ...{for (final c in _catalog) c.category},
    ];
    if (!categories.contains(_catalogCategory)) _catalogCategory = 'All';
    final tiles = <Widget>[
      if (_catalogCategory == 'All' || _catalogCategory == _marketCategory)
        for (final p in market) _productTile(p),
      if (_catalogCategory != _marketCategory)
        for (final c in _catalog)
          if (_catalogCategory == 'All' || c.category == _catalogCategory)
            _photoTile(c),
    ];
    return Container(
      key: const ValueKey('planner-catalog-panel'),
      padding: const EdgeInsets.fromLTRB(16, 6, 0, 6),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FilterChipBar<String>(
            options: categories,
            selected: _catalogCategory,
            labelBuilder: _catLabel,
            onSelected: (c) => setState(() => _catalogCategory = c),
          ),
          SizedBox(
            // Fixed picture box + up to two name lines + price line.
            height: _tileImageH + 50,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 16),
              itemCount: tiles.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (_, i) => tiles[i],
            ),
          ),
        ],
      ),
    );
  }

  Widget _photoTile(_Cat cat) {
    return GestureDetector(
      key: ValueKey('catalog-tile-${cat.iconName}'),
      onTap: () => _addFromCatalog(cat),
      child: SizedBox(
        width: 84,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: _tileImageH,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppColors.background,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.border),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: _CatalogThumb(cat: cat),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              cat.name,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.poppins(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _productTile(Product p) {
    final dims = p.dimensions;
    return GestureDetector(
      key: ValueKey('catalog-product-${p.id}'),
      onTap: () => _addFromProduct(p),
      child: SizedBox(
        width: 84,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: _tileImageH,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.accent),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      // Same near-square box as the catalogue tiles, so the
                      // photo fills it with only a slight trim.
                      child: p.image.isEmpty
                          ? Icon(_iconFor(iconNameForProduct(p)),
                              color: AppColors.accent)
                          : Image.network(
                              p.image,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Icon(
                                  _iconFor(iconNameForProduct(p)),
                                  color: AppColors.accent),
                            ),
                    ),
                  ),
                  Positioned(
                    left: 4,
                    top: 4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 1),
                      decoration: BoxDecoration(
                        color: AppColors.accent,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Icon(Icons.view_in_ar,
                          size: 11, color: Colors.white),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              p.name,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.poppins(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                  color: AppColors.textPrimary),
            ),
            // One line that shrinks to fit the 84dp tile instead of wrapping
            // into the fixed-height strip.
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                dims == null
                    ? Formatters.myr(p.price)
                    : '${Formatters.myr(p.price)} · ${(dims.widthM * 100).round()}×${(dims.depthM * 100).round()}',
                maxLines: 1,
                style: GoogleFonts.poppins(
                    fontSize: 11, color: AppColors.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _addFromProduct(Product product) {
    final item = placementForProduct(product,
            id: _nextPieceId('market-${product.id}'))
        .copyWith(x: 20, y: 15);
    final fitted = _fitInRoom(item);
    if (fitted == null) {
      showAppSnackbar(
          context,
          '${item.name} (${_sizeLabel(item)}) is bigger than this room '
          '(${_roomW.toInt()}×${_roomH.toInt()} cm).',
          isError: true);
      return;
    }
    setState(() {
      _furniture.add(fitted);
      _selectedIdx = _furniture.length - 1;
    });
    _bridge.syncFurniture(_furniture);
  }

  @visibleForTesting
  void debugAddFromProduct(Product p) => _addFromProduct(p);

  // ─── Icon lookup ───
}

IconData _iconFor(String iconName) {
  for (final c in _RoomScannerScreenState._catalog) {
    if (c.iconName == iconName) return c.icon;
  }
  return Icons.folder;
}

String? _imagePathOf(FurniturePlacement item) {
  final direct = item.imageAsset;
  if (direct != null && direct.isNotEmpty) return direct;
  for (final c in _RoomScannerScreenState._catalog) {
    if (c.iconName == item.iconName && c.imageAsset != null) {
      return c.imageAsset;
    }
  }
  return null;
}

// ─── Precise furniture size dialog ───
// Owns its controllers so the exit animation can still rebuild the fields;
// disposing them the moment the future completes would crash that rebuild.
class _SizeDialog extends StatefulWidget {
  const _SizeDialog({required this.item, required this.cat});

  final FurniturePlacement item;
  final _Cat? cat;

  @override
  State<_SizeDialog> createState() => _SizeDialogState();
}

class _SizeDialogState extends State<_SizeDialog> {
  late final TextEditingController _wCtrl;
  late final TextEditingController _hCtrl;
  String _error = '';

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.round().toString() : '$v';

  @override
  void initState() {
    super.initState();
    _wCtrl = TextEditingController(text: _fmt(widget.item.width));
    _hCtrl = TextEditingController(text: _fmt(widget.item.height));
  }

  @override
  void dispose() {
    _wCtrl.dispose();
    _hCtrl.dispose();
    super.dispose();
  }

  void _apply() {
    final w = double.tryParse(_wCtrl.text.trim());
    final h = double.tryParse(_hCtrl.text.trim());
    if (w == null || h == null || w < 20 || h < 20 || w > 500 || h > 500) {
      setState(() => _error = 'Must be 20–500 cm');
      return;
    }
    Navigator.pop(context, (w: w, h: h));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Size — ${widget.item.name}'),
      content: SizedBox(
        width: 260,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _wCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: AppFormatters.centimetres,
              decoration: InputDecoration(
                labelText: 'Width (cm)',
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8)),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _hCtrl,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: AppFormatters.centimetres,
              decoration: InputDecoration(
                labelText: 'Depth (cm)',
                helperText: 'Front to back, on the floor',
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8)),
                isDense: true,
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: widget.cat == null
                    ? null
                    : () {
                        setState(() {
                          _wCtrl.text = _fmt(widget.cat!.defaultWidth);
                          _hCtrl.text = _fmt(widget.cat!.defaultHeight);
                          _error = '';
                        });
                      },
                child: const Text('Catalog default'),
              ),
            ),
            if (_error.isNotEmpty)
              Text(
                _error,
                style:
                    GoogleFonts.poppins(fontSize: 12, color: AppColors.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _apply,
          style: ElevatedButton.styleFrom(minimumSize: Size.zero),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

// ─── Catalog item ───
class _CatalogThumb extends StatelessWidget {
  const _CatalogThumb({required this.cat});

  final _Cat cat;

  @override
  Widget build(BuildContext context) {
    final image = cat.imageAsset;
    if (image != null) {
      return Image.asset(
        image,
        fit: BoxFit.contain,
        width: double.infinity,
        height: double.infinity,
        errorBuilder: (_, __, ___) => _iconFallback(),
      );
    }
    return _iconFallback();
  }

  Widget _iconFallback() => Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          color: AppColors.accent.withValues(alpha: 0.08),
          shape: BoxShape.circle,
        ),
        child: Icon(cat.icon, size: 24, color: AppColors.accent),
      );
}

// ─── Selected piece wireframe ───
class _SelectionBoxPainter extends CustomPainter {
  _SelectionBoxPainter({
    required this.pose,
    required this.viewport,
    required this.item,
    required this.heightM,
  });

  final ScenePose pose;
  final Size viewport;
  final FurniturePlacement item;
  final double heightM;

  @override
  void paint(Canvas canvas, Size size) {
    final fw = footprintW(item) / 100;
    final fh = footprintH(item) / 100;
    final x0 = item.x / 100;
    final z0 = item.y / 100;
    final base = (item.elevationCm ?? 0) / 100;
    final pts = <Offset?>[
      for (final y in [base, base + heightM])
        for (final xz in [
          [x0, z0],
          [x0 + fw, z0],
          [x0 + fw, z0 + fh],
          [x0, z0 + fh],
        ])
          projectWorldPoint(pose, viewport, xz[0], y, xz[1]),
    ];
    final paint = Paint()
      ..color = const Color(0xFF2D6CDF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    void edge(int a, int b) {
      final p1 = pts[a];
      final p2 = pts[b];
      if (p1 != null && p2 != null) canvas.drawLine(p1, p2, paint);
    }

    for (var i = 0; i < 4; i++) {
      edge(i, (i + 1) % 4);
      edge(4 + i, 4 + (i + 1) % 4);
      edge(i, 4 + i);
    }
  }

  @override
  bool shouldRepaint(covariant _SelectionBoxPainter old) =>
      old.item != item ||
      old.heightM != heightM ||
      old.viewport != viewport ||
      old.pose.eyeX != pose.eyeX ||
      old.pose.eyeY != pose.eyeY ||
      old.pose.eyeZ != pose.eyeZ ||
      old.pose.targetX != pose.targetX ||
      old.pose.targetY != pose.targetY ||
      old.pose.targetZ != pose.targetZ ||
      old.pose.fovDeg != pose.fovDeg;
}

// ─── Data classes ───
class _Found {
  final String label;
  final double confidence;
  const _Found({required this.label, required this.confidence});
}

// Selection bar + catalogue + toolbar. Normally they lay out at natural
// height; on short screens they scroll inside a capped box so the 3D scene
// above keeps a usable height and its own gestures.
class _BottomPanels extends StatelessWidget {
  const _BottomPanels(
      {required this.compact, required this.maxHeight, required this.children});

  final bool compact;
  final double maxHeight;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final column = Column(mainAxisSize: MainAxisSize.min, children: children);
    if (!compact) return column;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(child: column),
    );
  }
}
