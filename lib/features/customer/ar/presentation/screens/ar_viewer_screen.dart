import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:ar_flutter_plugin_2/ar_flutter_plugin.dart';
import 'package:ar_flutter_plugin_2/datatypes/config_planedetection.dart';
import 'package:ar_flutter_plugin_2/datatypes/hittest_result_types.dart';
import 'package:ar_flutter_plugin_2/datatypes/node_types.dart';
import 'package:ar_flutter_plugin_2/managers/ar_anchor_manager.dart';
import 'package:ar_flutter_plugin_2/managers/ar_location_manager.dart';
import 'package:ar_flutter_plugin_2/managers/ar_object_manager.dart';
import 'package:ar_flutter_plugin_2/managers/ar_session_manager.dart';
import 'package:ar_flutter_plugin_2/models/ar_anchor.dart';
import 'package:ar_flutter_plugin_2/models/ar_hittest_result.dart';
import 'package:ar_flutter_plugin_2/models/ar_node.dart';
import 'package:ar_flutter_plugin_2/models/ar_plane_info.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:vector_math/vector_math_64.dart' hide Colors;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'ar_previews_screen.dart';
import '../../../../../core/constants/app_colors.dart';
import '../../../../../core/utils/boot_trace.dart';
import '../../../../../core/utils/native_scene_guard.dart';
import 'package:go_router/go_router.dart';

import '../../../../../core/utils/user_errors.dart';
import '../../../../../models/product.dart';
import '../../../../../models/room_design.dart';
import '../../../../../shared/widgets/app_feedback.dart';
import '../../../../../shared/widgets/catalog_picker_sheet.dart';
import '../../../../../shared/widgets/float_button.dart';
import '../../../../../services/model_generation/model_glb_resolver.dart';
import '../../data/ar_product_entry.dart';
import '../../data/ar_saved_session.dart';
import '../../data/ar_session_share.dart';
import '../../data/room_shape_match.dart';
import '../../../../auth/presentation/providers/auth_providers.dart';
import '../../../marketplace/presentation/providers/marketplace_providers.dart';
import '../../data/ar_session_recorder.dart';
import '../../data/cloud_zone_builder.dart';
import '../../data/depth_cloud.dart';
import '../../data/furniture_model_library.dart';
import '../../data/glb_bounds.dart';
import '../../data/overlay_lock.dart';
import '../../data/overlay_merge.dart';
import '../../data/placement_policy.dart';
import '../../data/plane_memory.dart';
import '../../data/finish_footprint.dart';
import '../../data/glb_file_saver.dart';
import '../../data/glb_generator.dart';
import '../../data/room_finishes.dart';
import '../../data/placement_reticle.dart';
import '../../data/plane_overlay_math.dart';
import '../../data/room_outline_builder.dart';
import '../../data/scan_coach.dart';
import '../../data/room_walls.dart';
import '../../data/wall_raycast.dart';
import '../../data/wall_snap.dart';
import '../widgets/placement_reticle.dart';
import '../widgets/plane_overlay.dart';
import '../widgets/scan_coach_overlay.dart';
import '../widgets/ar_first_run_guide.dart';
import '../../data/floor_trim.dart';
import 'package:shared_preferences/shared_preferences.dart';

// One overlay frame: geometry + the same-frame projection matrix. Kept in
// a ValueNotifier so ~30 Hz plane events repaint only PlaneOverlay instead
// of rebuilding the whole screen (platform view + chips + reticle).
class _OverlaySnapshot {
  _OverlaySnapshot({
    required this.vp,
    required this.quads,
    required this.masks,
    required this.synthetic,
    this.floorCuts = const [],
  });

  // Floor-plane regions behind detected obstacles: cut from the floor only.
  final List<PlaneQuad> floorCuts;

  final Matrix4 vp;
  final List<PlaneQuad> quads;

  // Stable list identity for the snapshot's life — a fresh list per rebuild
  // made shouldRepaint always true and forced the full boolean paint on
  // every ancestor setState.
  late final List<PlaneQuad> renderQuads = [
    if (synthetic != null) synthetic!,
    ...quads,
  ];

  // Reused across paints of this snapshot so zone booleans run once.
  late final OverlayZoneCache zoneCache = OverlayZoneCache();

  // Furniture/object quads: punched out of the overlay and refused by
  // placement when they sit between the camera and the tap.
  final List<PlaneQuad> masks;

  // Render-only floor at the probe-corrected height when ARCore has no
  // floor-zone plane there — never feeds placement gates.
  final PlaneQuad? synthetic;
}

class _PlacedItem {
  _PlacedItem(this.label, this.node, this.anchor,
      {this.footprint, this.source = const {}});

  final String label;
  final Map<String, dynamic> source;
  final ARNode node;
  final ARAnchor anchor;
  FinishFootprint? footprint;
}

class _PendingFinish {
  const _PendingFinish({
    required this.kindWord,
    required this.label,
    required this.filePath,
    required this.scaleMeters,
    required this.footprintWidthM,
    required this.footprintHeightM,
    this.floorFinish,
    this.source = const {},
  });

  final Map<String, dynamic> source;

  final String kindWord;

  final String label;


  final String filePath;

  final double scaleMeters;

  final double footprintWidthM;

  final double footprintHeightM;

  // Floor recipe kept for the placement-time cut bake — the selection may
  // change between prepare and place.
  final FloorFinish? floorFinish;
}

class _BarEntry {
  _BarEntry.library(this.item) : product = null;

  _BarEntry.product(this.product) : item = null;

  final ArFurnitureItem? item;

  ArProductEntry? product;

  bool get isProduct => product != null;

  String get name => isProduct ? product!.name : item!.name;

  bool get placeable => !isProduct || product!.isResolved;
}

class ArViewerScreen extends StatefulWidget {
  const ArViewerScreen({
    super.key,
    this.items,
    this.product,
    this.design,
    this.title = 'AR Preview',
    this.sharedSession,
  });

  // Opened from a share link: restore this layout as soon as AR is up.
  final ArSavedSession? sharedSession;

  final List<ArFurnitureItem>? items;

  final Product? product;

  // When set, the top bar gains a "Use room shape" action that pops this
  // design back with an outline built from the painted wall quads.
  final RoomDesign? design;

  final String title;

  @override
  State<ArViewerScreen> createState() => _ArViewerScreenState();
}

class _ArViewerScreenState extends State<ArViewerScreen> {
  static const _channel =
      MethodChannel('com.example.interior_design_recommendation/arcore');
  static const _arCoreStoreUrl =
      'https://play.google.com/store/apps/details?id=com.google.ar.core';

  ARSessionManager? _session;
  bool _savingPreview = false;
  ARObjectManager? _objects;
  ARAnchorManager? _anchors;

  late final List<_BarEntry> _entries = _buildCatalog();

  bool _productGenerating = false;

  DateTime? _generationStartedAt;

  Timer? _generationTicker;

  int _selectedIndex = 0;

  final List<_PlacedItem> _placed = [];
  String? _selectedNodeName;
  // The detection overlay is painted above the camera image, models
  // included, so it tints placed furniture. It fades once something is
  // placed; the More menu can show it fully again (or hide it).
  bool? _overlayShown;

  bool get _overlayVisible => _overlayShown ?? _placed.isEmpty;
  String? _arError;
  bool _planesFound = false;
  bool _busy = false;
  ArSavedSession? _sessionToRestore;
  Timer? _restoreShapeTimer;
  ArSavedSession? _openedSession;

  bool _checking = true;
  bool _arCoreAvailable = false;

  bool _arUnresponsive = false;
  Timer? _watchdog;

  bool _showPlacedChip = false;
  Timer? _chipTimer;

  String? _finishChipText;

  bool _sessionWasLive = false;

  // ─── Room mode (floor / wall finishes) ───

  bool _roomMode = false;

  FinishSelection _selection = const FinishSelection();

  FloorFinishType get _floorType => _selection.floorType;
  WallFinishType get _wallType => _selection.wallType;
  double get _floorSizeM => _selection.floorSizeM;
  int get _floorColorArgb => _selection.floorColorArgb;
  int get _wallColorArgb => _selection.wallColorArgb;

  // Both finishes stay ready; a tap places whichever matches the surface.
  _PendingFinish? _pendingFloor;
  _PendingFinish? _pendingWall;
  bool _editWall = false;
  int _floorPrepToken = 0;
  int _wallPrepToken = 0;


  DateTime? _lastNoFinishHintAt;

  DateTime? _lastPlacementHintAt;

  List<ARPlaneInfo> _livePlanes = const [];

  DateTime? _livePlanesAt;

  static const Duration _liveFloorFreshFor = Duration(seconds: 2);

  // Zone camera-height freshness: longer than the coach window so one
  // failed getCameraPose tick can't drop/mask every floor quad.
  static const Duration _zoneCameraYFreshFor = Duration(seconds: 10);

  // Persistent per-plane state: smoothing + reclassification, and a room
  // floor estimate that survives the floor leaving view and self-corrects
  // when new frames confirm a surface is furniture or a wall.
  PlaneMemory _planeMemory = PlaneMemory();

  // Flipped once, ArPlacementPolicy.relaxGatesAfter into the session: the
  // placement / reticle gates drop to their relaxed sizes and the plane
  // memory lowers its floor-establishment threshold (see _maybeRelaxGates).
  bool _gatesRelaxed = false;

  // Last successful camera height, used by the scan coach to reject
  // furniture as floor coverage while floorY is still unknown.
  double? _lastCameraY;
  DateTime? _lastCameraYAt;
  Vector3? _lastCameraPos;

  // Recent depth points standing 0.25-1.8 m above the floor (walls, doors,
  // furniture): the floor paint stops where they start.
  final List<(Vector3, DateTime)> _floorObstacles = [];
  ArSessionRecorder? _recorder;
  bool _arCounted = false;
  final RoomAxis _roomAxis = RoomAxis(tolRad: 20 * math.pi / 180);
  RoomWalls _roomWalls = RoomWalls();
  Offset? _lastTapPx;
  Size? _arViewSize;
  double? _lastCameraPitchDeg;
  DateTime? _lastCameraPitchAt;

  double? get _currentLiveFloorY => _planeMemory.isFresh ? _planeMemory.floorY : null;

  // ─── Scan coach ───

  bool _scanCoachDismissed = false;

  bool _scanCoachCompleted = false;

  DateTime? _sessionStartedAt;

  String? _trackingIssue;

  DateTime? _trackingIssueAt;

  String? _scanCoachKey;

  Timer? _scanCoachReadyTimer;

  Timer? _scanCoachTicker;

  bool get _scanCoachActive =>
      !_scanCoachCompleted &&
      _arError == null &&
      !_arUnresponsive &&
      _sessionStartedAt != null;

  bool get _scanCoachVisible =>
      _scanCoachActive && !_scanCoachDismissed && !_guideActive;

  // ── First-visit guide (floor, then walls; ticks on finished areas) ──
  static const _guideDoneKey = 'ar_first_run_guide_done_v1';
  static const _guideWallWidthM = 2.0;
  bool _guideActive = false;
  ArGuideStep _guideStep = ArGuideStep.floor;
  double _guideProgress = 0;
  List<Vector3> _guideTicks = const [];
  Timer? _guideCloseTimer;

  ReticleState _reticle = const ReticleState(ReticleStatus.searching);

  Timer? _reticleTimer;

  // ─── Plane overlay (true polygons, same-frame projection) ───

  // Only PlaneOverlay listens; placement gates read .value on demand.
  final ValueNotifier<_OverlaySnapshot?> _overlay = ValueNotifier(null);

  // Freshest camera matrices from the 50 ms poll — PlaneOverlay prefers
  // these over the snapshot's same-frame pair so painted polygons
  // reproject at camera cadence between plane events instead of freezing
  // and sliding with the preview.
  final ValueNotifier<Matrix4?> _overlayVp = ValueNotifier(null);

  // Cloud-derived obstacle cells and RANSAC walls — rebuilt each ticker
  // tick, merged into every overlay build and into the memory ingest.
  List<PlaneQuad> _cloudMasks = const [];
  // World XZ where the render-only synthetic floor first painted, plus the
  // refY it painted at — the stand-in must hold that spot instead of
  // re-centering under the moving camera (its pure function follows the
  // camera by design; this anchor cancels that at the call site).
  Vector3? _syntheticAnchor;
  double? _syntheticAnchorY;
  List<ARPlaneInfo> _syntheticWalls = const [];
  // Temporal tracks: 1 Hz depth masks/ RANSAC fits flicker tick to tick —
  // a real cluster is seen twice running, a noise cell never is, and a
  // briefly-missing wall holds instead of teleporting the overlay.
  List<MaskTrack> _maskTracks = const [];
  List<WallTrack> _wallTracks = const [];
  // ARCore drops planes from the payload on movement beats — once seen, a
  // plane keeps its geometry for 60 s (bounded at 64 entries) so turning
  // back to it still paints. Live payload entries always overwrite, so
  // tracking updates win over held geometry.
  final _payloadPlaneHold = <int, ({ARPlaneInfo plane, DateTime at})>{};
  final _overlayPolyEma = <int, List<Vector3>>{};

  // Per-id EMA of the reported center height — the polygon idealizer
  // flattens onto quad.center.y, so raw per-frame Y jitter bobs the whole
  // green patch up and down ("floating outline").
  final _overlayCenterY = <int, double>{};

  // Per-id geometry freeze — once an observation streak confirms the
  // plane is stable, center/yaw/extents/polygon hold their detected
  // values so paint never rides live refits or camera-correlated drift.
  final _overlayLock = <int, OverlayLock>{};

  bool _payloadWasNonEmpty = false;

  int _overlayEpoch = 0;

  // Native sends planes+matrices every 3rd rendered frame; rebuild at most
  // every 60 ms. Zone booleans are bounded (caps of 14/10/12 polygons) so
  // the geometry can track the camera near-continuously without a frame
  // drain — the vp poll repaints even faster between rebuilds.
  static const _overlayMinInterval = Duration(milliseconds: 60);

  DateTime? _overlayLastBuildAt;

  // Raw planes from the newest payload — rebuilds re-merge them against
  // the current hold/synthetic state.
  List<ARPlaneInfo> _lastPayloadPlanes = const [];

  Timer? _overlayVpTimer;

  bool _vpPollInFlight = false;

  // Throttle for the whole planes pipeline (ingest + coach + overlay).
  DateTime? _lastPipelineAt;

  // Cached coach card state — build() must not re-run the O(n²) coverage
  // math on every rebuild; the ticker/planes callback refresh it ≥1 Hz.
  ScanCoachState? _lastCoachState;

  // True when no overlay rebuild has landed for 2 s — the planes stream
  // cadences every 3rd native frame (~600 ms even at 5 fps), so a 200 ms
  // bar would starve the analysis tick on slow devices and pause floorY
  // self-correction + synthetic wall fitting exactly when the session lags.
  // 2 s only trips when the pipeline is genuinely stalled.
  bool get _overlayStarved =>
      _overlayLastBuildAt != null &&
      DateTime.now().difference(_overlayLastBuildAt!) >
          const Duration(seconds: 2);

  // Last logged overlay shape — the rebuild log only fires on change.
  String? _overlayStateKey;

  // Slow-path timing: rebuild/paint over 12 ms logged at most every 2 s,
  // so device traces show WHERE frames go when the user reports lag.
  DateTime? _lastSlowRebuildAt;

  // Attribution throttles: wall bottoms below the clamp base (should be
  // impossible post-fix) and yaw-unlock events are rare but bursty.
  DateTime? _lastWallDipLogAt;
  DateTime? _lastUnlockLogAt;

  static const double _furnitureBarHeight = 72;
  static const double _roomBarHeight = 228;
  double get _bottomBarHeight =>
      _roomMode ? _roomBarHeight : _furnitureBarHeight;

  double get _barOverlayInset => MediaQuery.viewPaddingOf(context).bottom;

  _BarEntry? get _selectedEntry => (_entries.isEmpty ||
          _selectedIndex >= _entries.length)
      ? null
      : _entries[_selectedIndex];

  List<_BarEntry> _buildCatalog() {
    final product = widget.product;
    if (product != null) {
      return [_BarEntry.product(ArProductEntry(product: product))];
    }
    final items = (widget.items == null || widget.items!.isEmpty)
        ? ArFurnitureLibrary.all
        : widget.items!;
    return [for (final item in items) _BarEntry.library(item)];
  }

  @override
  void initState() {
    super.initState();
    BootTrace.log('ar-screen: initState product=${widget.product != null}');
    // The design's stored finishes (AI material scan / planner) open the
    // finish overlays already matched; no design keeps the default look.
    _selection = finishSelectionFrom(widget.design);
    _resolveProductModel();
    _loadGuideFlag();
    _checkArCore();
  }

  @override
  void dispose() {
    _restoreShapeTimer?.cancel();
    _watchdog?.cancel();
    _chipTimer?.cancel();
    _generationTicker?.cancel();
    _scanCoachReadyTimer?.cancel();
    _guideCloseTimer?.cancel();
    _scanCoachTicker?.cancel();
    _reticleTimer?.cancel();
    _overlayVpTimer?.cancel();
    _recorder?.close();
    _recorder = null;
    _stopRotateHold();
    _overlay.dispose();
    _overlayVp.dispose();
    // Null before super: an in-flight ticker callback resumes after this
    // point, and `await _session?.…` must short-circuit — a depth call that
    // slipped past native dispose SIGSEGV'd in ARCore (tombstone 2026-11-10).
    _session?.dispose();
    _session = null;
    if (_arCounted) NativeSceneGuard.arClosed();
    super.dispose();
  }

  void _startWatchdog() {
    _watchdog?.cancel();
    // Pipeline-silence watchdog: every onPlanesUpdate callback (even an
    // empty payload — ARCore heartbeats every 2nd frame) re-arms this, so a
    // healthy session scanning a white floor is never declared dead. Only a
    // truly silent native pipeline shows the failure overlay (which hides
    // the reticle and scan coach) after 20s.
    _watchdog = Timer(const Duration(seconds: 20), () {
      if (!mounted) return;
      if (_planesFound || _arError != null || _placed.isNotEmpty) return;
      BootTrace.log('ar-screen: watchdog — pipeline silent for 20s');
      setState(() => _arUnresponsive = true);
    });
  }

  // ─── Product true-size mode ───

  Future<void> _resolveProductModel() async {
    final product = widget.product;
    if (product == null) return;

    final resolver = ModelGlbResolver();
    ResolvedGlb? resolved;
    String? failure;
    try {
      resolved = await resolver.resolveProductGlb(product);
    } on No3dAvailableException catch (e) {
      failure = e.reason == No3dAvailableException.generatingSentinel
          ? No3dAvailableException.generatingSentinel
          : userMessage(e,
              fallback: "This product's 3D view isn't available right now.");
    } catch (e) {
      failure = userMessage(e,
          fallback: "Couldn't load this product's 3D view. Check your "
              'connection and try again.');
    } finally {
      resolver.dispose();
    }
    if (!mounted) return;

    if (resolved != null) {
      final file = resolved.file;
      setState(() {
        _productGenerating = false;
        _generationTicker?.cancel();
        _generationTicker = null;
        for (final entry in _entries) {
          if (entry.isProduct) {
            entry.product =
                ArProductEntry(product: product, resolvedFile: file);
          }
        }
      });
      return;
    }

    if (failure == No3dAvailableException.generatingSentinel) {
      setState(() {
        _productGenerating = true;
        _generationStartedAt =
            product.ar3d?.submittedAt ?? DateTime.now();
      });
      _generationTicker?.cancel();
      _generationTicker =
          Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        setState(() {});
      });
      return;
    }

    setState(() {
      _productGenerating = false;
      _generationTicker?.cancel();
      _generationTicker = null;
      for (final entry in _entries) {
        if (entry.isProduct) {
          entry.product = ArProductEntry(
              product: product, productError: failure);
        }
      }
    });
    _showMessage(
      failure ?? 'No 3D model is available for this product yet.',
      color: AppColors.warning,
      duration: const Duration(seconds: 6),
    );
  }

  String get _generationElapsed {
    final since = _generationStartedAt;
    if (since == null) return '';
    final total = DateTime.now().difference(since).inSeconds;
    if (total < 0) return '0s';
    if (total < 60) return '${total}s';
    return '${total ~/ 60}m ${(total % 60).toString().padLeft(2, '0')}s';
  }

  void _showProductChip() {
    _chipTimer?.cancel();
    if (!mounted) return;
    setState(() => _showPlacedChip = true);
    _chipTimer = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _showPlacedChip = false);
    });
  }

  void _dismissProductChip() {
    _chipTimer?.cancel();
    if (mounted) setState(() => _showPlacedChip = false);
  }

  String? get _placedChipText {
    if (_finishChipText != null) return _finishChipText;
    final product = widget.product;
    if (product == null) return null;
    final dims = product.dimensions?.label ?? '';
    return dims.isEmpty ? product.name : '${product.name} · $dims';
  }

  // ─── ARCore availability ───

  Future<void> _checkArCore() async {
    await NativeSceneGuard.beforeArOpen();
    if (!mounted) return;
    NativeSceneGuard.arOpened();
    _arCounted = true;
    var available = false;
    try {
      available = await _channel.invokeMethod<bool>('isArCoreAvailable') ??
          false;
    } catch (_) {
      available = true;
    }
    if (!mounted) return;
    BootTrace.log('ar-screen: arCoreAvailable=$available');
    setState(() {
      _arCoreAvailable = available;
      _checking = false;
    });
  }

  Future<void> _openArCoreInstall() async {
    final uri = Uri.parse(_arCoreStoreUrl);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      _showMessage('Could not open the Play Store. Search for '
          '"Google Play Services for AR" manually.');
    }
  }

  // ─── AR lifecycle ───

  void _onArViewCreated(
    ARSessionManager session,
    ARObjectManager objects,
    ARAnchorManager anchors,
    ARLocationManager location,
  ) {
    _session = session;
    _objects = objects;
    _anchors = anchors;
    _sessionStartedAt = DateTime.now();
    BootTrace.log('ar-screen: ar view created');
    final shared = widget.sharedSession;
    if (shared != null) {
      Future<void>.delayed(const Duration(milliseconds: 800), () {
        if (mounted && _sessionToRestore == null) _beginRestore(shared);
      });
    }
    ArSessionRecorder.start().then((r) {
      if (!mounted) {
        r?.close();
        return;
      }
      _recorder = r;
    });

    _session!
        .onInitialize(
      showAnimatedGuide: false,
      // Off: the native side rebuilds every point-cloud scene node on each
      // slow frame while this is on, which pinned the session near 5 fps.
      // All probes read the frame cloud directly, so nothing else needs it.
      showFeaturePoints: false,
      // SceneView's raw ARCore polygons are replaced by the smoothed,
      // class-colored overlay drawn from the plane memory.
      showPlanes: false,
      handleTaps: true,
      handlePans: true,
      handleRotation: true,
    )
        .catchError((Object e) {
      // init failures used to die as unawaited-future noise; trace them and
      // surface the same error state a native onError would.
      BootTrace.log('ar-screen: init failed: $e');
      if (mounted) setState(() => _arError = 'AR failed to start on this device.');
    });
    _objects!.onInitialize();

    _session!.onPlaneOrPointTap = _onPlaneOrPointTap;
    _session!.onPlaneDetected = (count) {
      if (mounted && count > 0 && !_planesFound) {
        setState(() {
          _planesFound = true;
          _sessionWasLive = true;
          _arUnresponsive = false;
        });
      }
    };
    _session!.onPlanesUpdate = (planes, vp) {
      if (!mounted) return;
      // Any callback proves the native pipeline is alive — re-arm the
      // silence watchdog and clear a watchdog tripped earlier.
      _startWatchdog();
      if (_arUnresponsive) setState(() => _arUnresponsive = false);
      // Native fires every 3rd rendered frame (~20 Hz); the UI isolate
      // takes it at ~16 Hz so overlay geometry stays near the camera
      // cadence without starving the frame budget.
      final now = DateTime.now();
      if (_lastPipelineAt != null &&
          now.difference(_lastPipelineAt!) <
              const Duration(milliseconds: 60)) {
        return;
      }
      _lastPipelineAt = now;
      // Evidence trail: a non-empty payload followed by empties while the
      // memory still holds records means planes stopped arriving (resume
      // wipe, tracking loss) — the presence prune will kill them in 60s.
      if (planes.isEmpty && _payloadWasNonEmpty && _planeMemory.floorPlanes.isNotEmpty) {
        BootTrace.log(
            'ar-screen: payload empty (floorRecords=${_planeMemory.floorPlanes.length} floorY=${_planeMemory.floorY})');
      }
      _payloadWasNonEmpty = planes.isNotEmpty;
      _recorder?.planes(planes, vp);
      // Subsumed planes never feed memory: their coverage already lives
      // inside the parent polygon (counting both fakes early readiness).
      // Synthetic cloud walls are never subsumed — they feed memory and
      // the coach until the cloud stops seeing them.
      _planeMemory.ingest([
        for (final p in [...planes, ..._syntheticWalls])
          if (!p.subsumed) p
      ]);
      _livePlanes = _planeMemory.smoothedPlanes();
      _livePlanesAt = DateTime.now();
      _maybeUpdateScanCoach();
      _updatePlaneOverlay(planes, vp);
    };
    _session!.onTrackingFailure = (reason) {
      if (!mounted) return;
      if (reason == null || reason == 'NONE') {
        final lostAt = _trackingIssueAt;
        // Short drops (a dialog, a quick turn) relocalize into the same
        // world frame — wiping the scan then forced a full rescan. Only a
        // long loss can leave the remembered planes in a shifted frame.
        if (lostAt != null &&
            DateTime.now().difference(lostAt) >= const Duration(seconds: 10)) {
          _forgetSceneAfterTrackingLoss(_trackingIssue);
        }
        _trackingIssue = null;
        _trackingIssueAt = null;
      } else {
        _trackingIssue = reason;
        _trackingIssueAt = DateTime.now();
      }
      setState(() {});
      _maybeUpdateScanCoach();
    };
    _session!.onError = (error) {
      BootTrace.log('ar-screen: onError $error');
      if (mounted) setState(() => _arError = error);
    };
    _objects!.onNodeTap = _onNodeTap;
    _objects!.onRotationEnd = (name, transform) {
      if (!mounted) return;
      _syncFootprintFromTransform(name, transform);
    };
    _objects!.onPanEnd = (name, transform) {
      if (!mounted) return;
      _syncFootprintFromTransform(name, transform);
    };

    _startWatchdog();
    _startScanCoachTicker();
    _startReticlePoll();
    _startOverlayVpPoll();
  }

  void _startScanCoachTicker() {
    _scanCoachTicker?.cancel();
    _scanCoachTicker = Timer.periodic(const Duration(seconds: 1), (_) async {
      // Relaxation first — a slow/failed pose fetch must not delay it.
      _maybeRelaxGates();
      // Feed the camera height to the plane memory — the floor sits ~1–2 m
      // below a handheld phone, which is what keeps table tops from ever
      // being mistaken for it.
      try {
        final pose = await _session?.getCameraPose();
        final t = pose?.getTranslation();
        final y = t?.y;
        if (pose != null) _recorder?.camera(pose);
        if (y != null && y.isFinite && mounted) {
          _lastCameraY = y;
          _lastCameraPos = t;
          _lastCameraYAt = DateTime.now();
          _planeMemory.noteCameraY(y);
          // Refocus signal: the point cloud sees the real floor even when
          // plane telemetry has gone quiet — a low-percentile probe can
          // pull a floorY that locked onto a wrong surface back down.
          final fy = _planeMemory.floorY;
          if (fy != null && !_overlayStarved) {
            // Native probe only warms its accumulator for the cloud read
            // below — its wide-band p20 sits on walls over a white floor
            // (−0.7 m against a −0.94 m floor) and would own a streak it
            // can never satisfy. The merged tight-band dart reading is the
            // only voice that may noteFloorYCandidate.
            await _session?.probeFloorY(floorY: fy);
            // Feature points starve on white surfaces (logged: 16–29 pts
            // total, 0 in the floor band for seconds); the depth map stays
            // dense regardless of texture. Merge both sources into one
            // cloud — assign (never append) so each tick fully replaces
            // the previous analysis.
            final feature = await _session?.acquireCloudPoints();
            final depth = await _session?.acquireDepthPoints();
            final pts = mergeClouds([
              if (feature != null && feature.isNotEmpty) feature,
              if (depth != null && depth.isNotEmpty) depth,
            ]);
            if (pts.isNotEmpty && mounted) {
              // Long-lived memory, not the 4 s smoothed view: a wall that
              // briefly leaves the payload must keep exempting its base or
              // its own depth cells punch the painted wall away.
              final wallPlanes = <int, ARPlaneInfo>{
                for (final p in [
                  ..._planeMemory.wallPlanes,
                  ..._syntheticWalls,
                ])
                  if (p.planeType == 2) p.id: p,
              }.values.toList();
              final rawMasks = obstacleMaskQuads(
                  points: pts, refY: fy, walls: wallPlanes);
              _maskTracks =
                  updateMaskTracks(tracks: _maskTracks, curr: rawMasks);
              _cloudMasks = emitMaskTracks(_maskTracks);
              final now = DateTime.now();
              _floorObstacles.removeWhere(
                  (e) => now.difference(e.$2) >
                      const Duration(seconds: 4));
              for (var i = 0; i + 2 < pts.length; i += 3) {
                final y = pts[i + 1] - fy;
                if (y >= kObstacleMinAboveFloorM &&
                    y <= kObstacleMaxAboveFloorM) {
                  _floorObstacles
                      .add((Vector3(pts[i], pts[i + 1], pts[i + 2]), now));
                }
              }
              if (_floorObstacles.length > 1500) {
                _floorObstacles.removeRange(0, _floorObstacles.length - 1500);
              }
              final probe = floorProbeCandidate(points: pts, refY: fy);
              _recorder?.cloud(pts,
                  probe: probe,
                  feature: (feature?.length ?? 0) ~/ 3,
                  depth: (depth?.length ?? 0) ~/ 3);
              if (probe != null) {
                _planeMemory.noteFloorYCandidate(probe);
                BootTrace.log(
                    'ar-screen: probe $probe → floorY=${_planeMemory.floorY}');
              }
              final fits = fitWallPlanes(
                points: pts,
                refY: fy,
                // Reference walls: live + held payload telemetry and the
                // currently-emitted synthetics. Memory walls excluded —
                // stale duplicates would over-reject fresh fits.
                existing: [
                  for (final e in _payloadPlaneHold.values)
                    if (e.plane.planeType == 2 && !e.plane.subsumed)
                      e.plane,
                  ..._syntheticWalls,
                ],
              );
              _wallTracks = updateWallTracks(
                tracks: _wallTracks,
                curr: fits,
                cameraPos: _lastCameraPos,
              );
              _syntheticWalls = emitWallTracks(_wallTracks);
            }
          }
        }
        // Camera pitch from the pose's Z column: the camera looks along
        // −Z, so forward.y = −zAxis.y and pitch = asin(forward.y) —
        // 0° at the horizon, negative when aimed at the floor.
        final zy = pose?.entry(1, 2);
        if (zy != null && zy.isFinite && mounted) {
          _lastCameraPitchDeg =
              math.asin((-zy).clamp(-1.0, 1.0)) * 180 / math.pi;
          _lastCameraPitchAt = DateTime.now();
        }
      } catch (_) {
        // Pose can be unavailable early in tracking; the next tick retries.
      }
      if (!mounted || !_scanCoachVisible) return;
      _maybeUpdateScanCoach();
    });
  }

  // A small or heavily fragmented floor may never reach the strict extent
  // gates — after a long scan the relaxed sizes take over so placement is
  // not locked out forever. Runs even when the coach card is dismissed.
  void _maybeRelaxGates() {
    if (_gatesRelaxed || _sessionStartedAt == null) return;
    final elapsed = DateTime.now().difference(_sessionStartedAt!);
    if (elapsed < ArPlacementPolicy.relaxGatesAfter) return;
    _gatesRelaxed = true;
    _planeMemory.relaxGates();
    _scanCoachKey = null; // recompute the coach against the relaxed gate
  }

  // Rebuilds straight from the planes event — geometry and viewProjection
  // come from the same frame, so the overlay stops lagging behind the camera.
  void _updatePlaneOverlay(List<ARPlaneInfo> planes, Matrix4? vp) {
    _lastPayloadPlanes = planes;
    final now = DateTime.now();
    // Held geometry ages out: a plane you turn back to within a minute is
    // still painted (matching PlaneMemory's window), and the cap bounds
    // per-rebuild cost no matter how long the session runs.
    _payloadPlaneHold
        .removeWhere((_, e) => now.difference(e.at) > const Duration(seconds: 60));
    for (final p in planes) {
      _payloadPlaneHold[p.id] = (plane: p, at: now);
    }
    if (_payloadPlaneHold.length > 64) {
      final byAge = _payloadPlaneHold.entries.toList()
        ..sort((a, b) => a.value.at.compareTo(b.value.at));
      for (final e in byAge.take(_payloadPlaneHold.length - 64)) {
        _payloadPlaneHold.remove(e.key);
      }
    }
    // Held entries never overwrite live ones; live planes refresh their `at`
    // above, so they are never the ones evicted. Synthetic cloud walls ride
    // every rebuild (async and direct paths alike). Held-only copies are
    // re-presented fresh=false so their frozen flags cannot feed the lock
    // streak — see mergeOverlayPlanes.
    final liveIds = <int>{for (final p in planes) p.id};
    final merged = mergeOverlayPlanes(
      live: _lastPayloadPlanes,
      held: [for (final e in _payloadPlaneHold.values) e.plane],
      synthetics: _syntheticWalls,
    );
    if (vp == null) {
      // Stale native side still sends the bare list — fetch matrices the
      // old way so the overlay keeps tracking during the transition.
      final epoch = ++_overlayEpoch;
      _session?.getCameraViewProjection().then((v) {
        if (mounted && v != null && epoch == _overlayEpoch) {
          _rebuildPlaneOverlay(merged, v, liveIds);
        }
      });
      return;
    }
    final last = _overlayLastBuildAt;
    if (last != null &&
        DateTime.now().difference(last) < _overlayMinInterval) {
      return;
    }
    _rebuildPlaneOverlay(merged, vp, liveIds);
  }

  // Plane events carry same-frame matrices but arrive throttled — between
  // them the painted polygons froze and slid with the preview. Fetch the
  // latest matrices at camera cadence (a cheap latestFrame read) and write
  // ONLY the vp notifier: PlaneOverlay reprojects the same world-space
  // geometry, so no rebuild/zone work runs at this rate.
  void _startOverlayVpPoll() {
    _overlayVpTimer?.cancel();
    _overlayVpTimer =
        Timer.periodic(const Duration(milliseconds: 50), (_) async {
      if (!mounted || _session == null || _arError != null || _arUnresponsive) {
        return;
      }
      if (_vpPollInFlight) return;
      if (_overlay.value == null || !_overlayVisible) return;
      _vpPollInFlight = true;
      try {
        final v = await _session?.getCameraViewProjection();
        if (!mounted || v == null) return;
        _overlayVp.value = v;
      } finally {
        _vpPollInFlight = false;
      }
    });
  }

  void _rebuildPlaneOverlay(
      List<ARPlaneInfo> planes, Matrix4 vp, Set<int> liveIds) {
    _overlayEpoch++;
    _overlayLastBuildAt = DateTime.now();
    final slowWatch = Stopwatch()..start();
    final quads = <PlaneQuad>[];
    final masks = <PlaneQuad>[];
    final seenIds = <int>{};
    final floorY = _planeMemory.floorY;
    final trusted = _planeMemory.floorYRenderTrusted;
    // A stale pose must not drive band decisions, but a single failed
    // getCameraPose must not blank the overlay either — the zone window is
    // longer than the coach's 2 s so held floors survive a pose gap.
    final cameraAt = _lastCameraYAt;
    final cameraY = cameraAt != null &&
            DateTime.now().difference(cameraAt) <= _zoneCameraYFreshFor
        ? _lastCameraY
        : null;
    // Payload-lowest horizontal plane: the untrusted-floorY reference and
    // a fail-safe — a plane above it can never paint floor. Subsumed planes
    // are mask material, never the floor anchor. Held geometry still
    // anchors: ARCore drops the real floor from the live payload on
    // movement beats, and a live-only reference re-anchors to a tabletop
    // and paints it as floor. A held plane far below the remembered floor
    // is a stale ghost and stays excluded.
    final lowestPlaneY = overlayLowestPlaneY(
      planes: planes,
      liveIds: liveIds,
      floorY: floorY,
      cameraY: cameraY,
    );
    // Floor paint lands HERE, not on the plane's own drifted center height:
    // ARCore fitted Ys sit 7-20 cm above the probe-proven floor, which is
    // exactly the sheet that hovers through furniture. Fresh cloud
    // corroboration pins the height — a stray plane below (reflection)
    // may not pull paint down and mask the real floor.
    final corroborated = _planeMemory.floorYCorroborated();
    final refY = (trusted && floorY != null)
        ? trustedOverlayRefY(
            floorY: floorY,
            lowestPlaneY: lowestPlaneY,
            corroborateFloorY: corroborated,
          )
        : null;
    // Lowest floor actually painted this rebuild — the untrusted refY
    // fallback for wall bases, so walls meet the green they are painted
    // against instead of a stale raw floorY 7-20 cm below it.
    double? minFloorPaintY;
    for (final p in planes) {
      final st = p.id == 0 ? null : _overlayLock[p.id];
      // A live observation far from the frozen geometry is a genuine
      // re-fit — unfreeze, adopt it instantly, and re-run the streak.
      // agree stays 0 so this same frame's _advanceOverlayLock counts the
      // observation exactly once (agree=1 would double-count and re-lock
      // one confirmation early).
      if (st != null && st.locked && st.deviates(p)) {
        _overlayPolyEma.remove(p.id);
        _overlayCenterY.remove(p.id);
        final dyaw = wrapYaw(p.yaw - st.yaw);
        st.adopt(p);
        st.agree = 0;
        st.locked = false;
        final now = DateTime.now();
        final last = _lastUnlockLogAt;
        if (last == null || now.difference(last) > const Duration(seconds: 2)) {
          _lastUnlockLogAt = now;
          BootTrace.log('ar-screen: unlock id=${p.id} '
              'dyaw=${dyaw.toStringAsFixed(2)}');
        }
      }
      final lk = (st != null && st.locked) ? st : null;
      final smoothY = lk != null
          ? lk.centerY
          : _smoothOverlayCenterY(p.id, p.centerY);
      final ring = lk != null
          ? lk.polygon
          : _smoothOverlayPolygon(p.id, polygonFromFlat(p.polygon));
      final zone = overlayZoneOf(
        planeType: p.planeType,
        centerY: smoothY,
        floorY: floorY,
        cameraY: cameraY,
        lowestPlaneY: lowestPlaneY,
        floorYTrusted: trusted,
        corroborateFloorY: corroborated,
        floorYCameraBacked: _planeMemory.floorYCameraBacked,
        extentX: lk != null ? lk.extentX : p.extentX,
        extentZ: lk != null ? lk.extentZ : p.extentZ,
      );
      // Presence, not paint, keeps state: a wall patch dipping under the
      // 1 m² gate for a frame must not lose its lock — re-freezing from
      // scratch is what let paint chase ARCore refits while the camera
      // moved. Streaks still only advance on painted frames (below).
      if (p.id != 0) seenIds.add(p.id);
      if (zone == OverlayZoneKind.drop) continue;
      // A subsumed plane's outline already lives inside its parent's
      // polygon — only its elevated shape is news, and that is a mask.
      if (p.subsumed && zone != OverlayZoneKind.mask) continue;
      final paintY =
          zone == OverlayZoneKind.floor && refY != null ? refY : smoothY;
      if (zone == OverlayZoneKind.floor &&
          (minFloorPaintY == null || paintY < minFloorPaintY)) {
        minFloorPaintY = paintY;
      }
      final quad = PlaneQuad(
        planeId:p.id == 0 ? null : p.id,
        center: Vector3(
          lk != null ? lk.centerX : p.centerX,
          paintY,
          lk != null ? lk.centerZ : p.centerZ,
        ),
        yaw: lk != null ? lk.yaw : p.yaw,
        extentX: lk != null ? lk.extentX : p.extentX,
        extentZ: lk != null ? lk.extentZ : p.extentZ,
        vertical: p.planeType == 2,
        kind: zone == OverlayZoneKind.wall
            ? PlaneQuadKind.wall
            : PlaneQuadKind.floor,
        polygon: ring,
      );
      if (lk == null) _advanceOverlayLock(p, ring, smoothY);
      if (zone == OverlayZoneKind.mask) {
        masks.add(quad);
      } else {
        quads.add(quad);
      }
    }
    // Cloud obstacle cells bypass zone classification — they are holes.
    masks.addAll(_cloudMasks);
    final freeSpace = _floorFreeSpace();
    // Wall bottoms must reach the floor: a wall quad stopping 10–20 cm
    // short leaves exactly the green base strip at the wall foot, and the
    // floor−wall clip can't cut what the wall doesn't cover. Merging
    // near-coplanar fragments afterwards turns ARCore's patchwork
    // silhouette into one clean rectangle (the "tetris" look).
    // Untrusted windows fall back to the lowest painted green, not raw
    // floorY — otherwise walls stretch 7-20 cm BELOW the floor they meet.
    // With no green painted at all (early session), raw floorY still beats
    // shipping unclamped wall geometry that dips into the floor area.
    final baseY = refY ?? minFloorPaintY ?? floorY;
    var clampCount = 0;
    if (baseY != null) {
      final walls = <PlaneQuad>[];
      final rest = <PlaneQuad>[];
      for (final q in quads) {
        if (q.kind == PlaneQuadKind.wall) {
          final before = _wallBottomY(q);
          final stretched = withWallBaseAt(q, refY: baseY);
          if (_wallBottomY(stretched) > before + 1e-9) clampCount++;
          walls.add(stretched);
        } else {
          rest.add(q);
        }
      }
      quads
        ..clear()
        ..addAll(rest)
        // join last: closes the perpendicular seam at corners the merge
        // cap (0.26 rad) can never bridge.
        ..addAll(joinWallCorners(
            _roomWalls.update(_snapWalls(walls), baseY: baseY)));
      // Post-clamp canary: withWallBaseAt guarantees bottoms ≥ baseY, so
      // any dip here proves a bypass path — the symptom-A trace.
      var minWallBottom = double.infinity;
      for (final q in quads) {
        if (q.kind != PlaneQuadKind.wall) continue;
        final b = _wallBottomY(q);
        if (b < minWallBottom) minWallBottom = b;
      }
      if (minWallBottom.isFinite && minWallBottom < baseY - 0.01) {
        final now = DateTime.now();
        final last = _lastWallDipLogAt;
        if (last == null || now.difference(last) > const Duration(seconds: 5)) {
          _lastWallDipLogAt = now;
          BootTrace.log('ar-screen: wall dip base='
              '${baseY.toStringAsFixed(3)} '
              'min=${minWallBottom.toStringAsFixed(3)}');
        }
      }
    }
    _overlayPolyEma.removeWhere((id, _) => !seenIds.contains(id));
    _overlayCenterY.removeWhere((id, _) => !seenIds.contains(id));
    _overlayLock.removeWhere((id, _) => !seenIds.contains(id));
    // The synthetic stand-in may only paint at a PROVEN height — otherwise
    // it floats at a wrong floorY next to (or instead of) the real floor.
    // It also must HOLD the spot where it first painted: re-centering it
    // under the camera every rebuild is the one overlay element that moves
    // with the view. A refY jump >0.15 m re-anchors at the new height.
    if (refY != null &&
        _syntheticAnchor != null &&
        _syntheticAnchorY != null &&
        (refY - _syntheticAnchorY!).abs() > 0.15) {
      final cam = _lastCameraPos;
      _syntheticAnchor =
          cam == null ? null : Vector3(cam.x, cam.y, cam.z);
      _syntheticAnchorY = cam == null ? null : refY;
    }
    final synthetic = syntheticFloorQuad(
      floorY: refY,
      cameraPos: _syntheticAnchor ?? _lastCameraPos,
      existing: quads,
    );
    final cutY = refY ?? minFloorPaintY ?? floorY;
    final floorCuts = freeSpace == null || cutY == null
        ? const <PlaneQuad>[]
        : [
            for (final ring in freeSpace.cutRegions(cutY))
              PlaneQuad(
                center: ring.first,
                yaw: 0,
                extentX: 0,
                extentZ: 0,
                vertical: false,
                kind: PlaneQuadKind.floor,
                polygon: ring,
              ),
          ];
    if (synthetic == null) {
      _syntheticAnchor = null;
      _syntheticAnchorY = null;
    } else if (_syntheticAnchor == null && _lastCameraPos != null) {
      final cam = _lastCameraPos!;
      _syntheticAnchor = Vector3(cam.x, cam.y, cam.z);
      _syntheticAnchorY = refY;
    }
    _overlay.value = _OverlaySnapshot(
      vp: vp,
      quads: quads,
      masks: masks,
      synthetic: synthetic,
      floorCuts: floorCuts,
    );
    _recorder?.paint(
      quads: quads,
      masks: masks,
      synthetic: synthetic,
      floorY: floorY,
      refY: refY,
      cameraY: cameraY,
      trusted: trusted,
      syntheticWalls: _syntheticWalls,
    );
    // Throttled: only log when the overlay state actually changes shape.
    // cameraY deliberately stays out — at 2 dp it changes most rebuilds
    // and turned the trace into a 10 Hz file-IO stream. syn/clamp
    // attribute paint bursts to RANSAC sources and clamp activity.
    final key = '$trusted|${floorY?.toStringAsFixed(2)}|'
        '${quads.length}|${masks.length}|${lowestPlaneY?.toStringAsFixed(2)}|'
        '${synthetic != null}|${_cloudMasks.length}'
        '|syn=${_syntheticWalls.length}|clamp=$clampCount';
    if (key != _overlayStateKey) {
      _overlayStateKey = key;
      BootTrace.log('ar-screen: overlay $key');
    }
    final ms = slowWatch.elapsedMilliseconds;
    if (ms >= 6) {
      final now = DateTime.now();
      final last = _lastSlowRebuildAt;
      if (last == null || now.difference(last) > const Duration(seconds: 2)) {
        _lastSlowRebuildAt = now;
        BootTrace.log(
            'ar-screen: slow rebuild ${ms}ms quads=${quads.length} '
            'masks=${masks.length}');
      }
    }
  }

  ARHitTestResult? _paintedWallHitAtTap() {
    final px = _lastTapPx;
    final size = _arViewSize;
    final vp = _overlayVp.value ?? _overlay.value?.vp;
    if (px == null || size == null || vp == null) return null;
    final ray = screenRay(vp, px, size);
    if (ray == null) return null;
    final h = raycastWalls(
        origin: ray.origin, dir: ray.dir, walls: _wallZoneQuads);
    if (h == null) return null;
    BootTrace.log('ar-screen: painted wall hit d=${h.distance.toStringAsFixed(2)} '
        'w=${h.wall.extentX.toStringAsFixed(2)} h=${h.wall.extentZ.toStringAsFixed(2)}');
    return ARHitTestResult(
      ARHitTestResultType.plane,
      h.distance,
      wallHitPose(h),
      planeType: 2,
      planeId:h.wall.planeId,
      planeExtentX: h.wall.extentX,
      planeExtentZ: h.wall.extentZ,
    );
  }

  // Floor twin of _paintedWallHitAtTap: aiming at painted green floor counts
  // as a floor hit (at the floor height) even where ARCore's raw patch has a
  // gap — so the ring and taps agree with what the user sees.
  ARHitTestResult? _paintedFloorHitAt(Offset? px) {
    final size = _arViewSize;
    final vp = _overlayVp.value ?? _overlay.value?.vp;
    final floorY = _currentLiveFloorY;
    if (px == null || size == null || vp == null || floorY == null) return null;
    final ray = screenRay(vp, px, size);
    if (ray == null) return null;
    final h = raycastFloor(
        origin: ray.origin,
        dir: ray.dir,
        floors: _floorZoneQuads,
        floorY: floorY);
    if (h == null) return null;
    return ARHitTestResult(
      ARHitTestResultType.plane,
      h.distance,
      Matrix4.translationValues(h.point.x, h.point.y, h.point.z),
      planeType: 1,
      planeId:h.floor.planeId,
      planeExtentX: h.floor.extentX,
      planeExtentZ: h.floor.extentZ,
    );
  }

  // After ARCore loses tracking (too dark, blank wall, fast turn) and
  // recovers, its world coordinates can shift — device recording
  // 2026-11-20: floor 55 cm lower after two INSUFFICIENT_LIGHT pauses.
  // Every remembered wall, floor height and lock was in the OLD frame, so
  // ghost walls stayed on screen in the wrong place and refused taps
  // ("Too close to the wall"). Start detection afresh; placed furniture
  // is anchored natively and stays.
  void _forgetSceneAfterTrackingLoss(String? reason) {
    BootTrace.log('ar-screen: tracking recovered after $reason — '
        'clearing remembered planes and walls');
    _planeMemory = PlaneMemory();
    _roomAxis.reset();
    _roomWalls = RoomWalls();
    _cloudMasks = const [];
    _syntheticWalls = const [];
    _maskTracks = const [];
    _wallTracks = const [];
    _payloadPlaneHold.clear();
    _floorObstacles.clear();
    _overlayPolyEma.clear();
    _overlayCenterY.clear();
    _overlayLock.clear();
    _livePlanes = const [];
    _livePlanesAt = null;
    _lastPayloadPlanes = const [];
    _overlayLastBuildAt = null;
    _overlay.value = null;
  }

  FloorFreeSpace? _floorFreeSpace() {
    final cam = _lastCameraPos;
    if (cam == null || _floorObstacles.isEmpty) return null;
    return FloorFreeSpace.fromObstacles(
        camera: cam, obstacles: [for (final e in _floorObstacles) e.$1]);
  }

  List<PlaneQuad> _snapWalls(List<PlaneQuad> walls) {
    final hadAxis = _roomAxis.axis != null;
    _roomAxis.observe(walls);
    final ax = _roomAxis.axis;
    if (!hadAxis && ax != null) {
      BootTrace.log('ar-screen: room axis ${(ax * 180 / math.pi).toStringAsFixed(1)}°');
    }
    return _roomAxis.snap(walls);
  }

  // Id-keyed vertex EMA so plane corners stop wobbling frame to frame.
  // Untouched ids (rect fallback, id-less telemetry) pass through raw.
  List<Vector3> _smoothOverlayPolygon(int id, List<Vector3> pts) {
    if (id == 0 || pts.length < 3) return pts;
    final smoothed = emaPolygon(_overlayPolyEma[id], pts);
    _overlayPolyEma[id] = smoothed;
    return smoothed;
  }

  // Same idea for the reported height: the idealizer flattens onto this Y,
  // so smoothing it stops the whole patch from bobbing. Id-less telemetry
  // passes through raw.
  double _smoothOverlayCenterY(int id, double y) {
    if (id == 0 || !y.isFinite) return y;
    final prev = _overlayCenterY[id];
    if (prev == null) {
      _overlayCenterY[id] = y;
      return y;
    }
    // A jump past the deadband is a re-fit, not jitter — snap like
    // emaPolygon does so render height never glides on a stale EMA.
    if ((y - prev).abs() > 0.15) {
      _overlayCenterY[id] = y;
      return y;
    }
    final next = prev + (y - prev) * 0.35;
    _overlayCenterY[id] = next;
    return next;
  }

  // Thin wrapper: the streak/freeze logic lives in OverlayLock so it can
  // be unit-tested; this adds the once-per-id lock attribution.
  void _advanceOverlayLock(ARPlaneInfo p, List<Vector3> ring, double smoothY) {
    if (p.id == 0) return;
    final st = _overlayLock.putIfAbsent(p.id, OverlayLock.new);
    if (st.locked) return;
    if (st.advance(p, ring: ring, smoothY: smoothY)) {
      BootTrace.log('ar-screen: lock id=${p.id} '
          'yaw=${p.yaw.toStringAsFixed(2)} fresh=${p.fresh}');
    }
  }

  double _wallBottomY(PlaneQuad q) {
    if (q.polygon.length >= 3) {
      var minY = double.infinity;
      for (final c in planeQuadCorners(q)) {
        if (c.y < minY) minY = c.y;
      }
      if (minY.isFinite) return minY;
    }
    return q.center.y - q.extentZ / 2;
  }

  ScanCoachState _computeScanCoach() {
    final now = DateTime.now();
    final fresh = _livePlanesAt != null &&
        now.difference(_livePlanesAt!) <= _liveFloorFreshFor;
    final issueAt = _trackingIssueAt;
    final issue =
        issueAt != null && now.difference(issueAt) < const Duration(seconds: 3)
            ? _trackingIssue
            : null;
    final cameraAt = _lastCameraYAt;
    final cameraY = cameraAt != null &&
            now.difference(cameraAt) <= _liveFloorFreshFor
        ? _lastCameraY
        : null;
    final pitchAt = _lastCameraPitchAt;
    final pitchDeg = pitchAt != null &&
            now.difference(pitchAt) <= _liveFloorFreshFor
        ? _lastCameraPitchDeg
        : null;
    return ScanCoach.evaluate(
      planes: fresh ? _livePlanes : const <ARPlaneInfo>[],
      elapsed: _sessionStartedAt == null
          ? Duration.zero
          : now.difference(_sessionStartedAt!),
      trackingIssue: issue,
      floorY: _planeMemory.floorY,
      floorCoverageM: fresh ? _planeMemory.floorCoverageExtentM() : null,
      cameraY: cameraY,
      cameraPitchDeg: pitchDeg,
      wall: _reticleIntent == PlacementType.wall,
    );
  }

  Future<void> _loadGuideFlag() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_guideDoneKey) ?? false) return;
    } catch (_) {
      return;
    }
    if (mounted) _startGuide();
  }

  void _startGuide() {
    _guideCloseTimer?.cancel();
    setState(() {
      _guideActive = true;
      _guideStep = ArGuideStep.floor;
      _guideProgress = 0;
      _guideTicks = const [];
    });
  }

  Future<void> _finishGuide({bool skipped = false}) async {
    _guideCloseTimer?.cancel();
    if (skipped) {
      setState(() => _guideActive = false);
    } else {
      HapticFeedback.mediumImpact();
      setState(() => _guideStep = ArGuideStep.done);
      _guideCloseTimer = Timer(const Duration(milliseconds: 2200), () {
        if (mounted) setState(() => _guideActive = false);
      });
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_guideDoneKey, true);
    } catch (_) {}
  }

  // Floor step uses the floor coach ladder (whatever item is selected);
  // wall step counts confirmed painted wall width. Ticks mark the centre
  // of the floor and of every confirmed wall.
  void _updateGuide() {
    if (!_guideActive || _guideStep == ArGuideStep.done) return;
    final floorState = ScanCoach.evaluate(
      planes: _livePlanes,
      elapsed: _sessionStartedAt == null
          ? Duration.zero
          : DateTime.now().difference(_sessionStartedAt!),
      trackingIssue: _trackingIssue,
      floorY: _planeMemory.floorY,
      floorCoverageM: _planeMemory.floorCoverageExtentM(),
      cameraY: _lastCameraY,
      cameraPitchDeg: _lastCameraPitchDeg,
    );
    final quads = _overlay.value?.renderQuads ?? const <PlaneQuad>[];
    final ticks = <Vector3>[];
    PlaneQuad? bigFloor;
    var wallWidth = 0.0;
    for (final q in quads) {
      if (q.kind == PlaneQuadKind.floor) {
        if (bigFloor == null ||
            q.extentX * q.extentZ > bigFloor.extentX * bigFloor.extentZ) {
          bigFloor = q;
        }
      } else if (q.vertical) {
        wallWidth += q.extentX;
        ticks.add(Vector3(q.center.x, (q.center.y), q.center.z));
      }
    }
    if (floorState.ready && bigFloor != null) {
      ticks.add(bigFloor.center.clone());
    }
    var step = _guideStep;
    var progress = _guideProgress;
    if (step == ArGuideStep.floor) {
      progress = floorState.progress;
      if (floorState.ready) {
        step = ArGuideStep.walls;
        progress = 0;
        HapticFeedback.mediumImpact();
      }
    } else {
      progress = (wallWidth / _guideWallWidthM).clamp(0.0, 1.0);
    }
    final changed = step != _guideStep ||
        (progress - _guideProgress).abs() > 0.02 ||
        ticks.length != _guideTicks.length;
    _guideStep = step;
    _guideProgress = progress;
    _guideTicks = ticks;
    if (step == ArGuideStep.walls && progress >= 1.0) {
      _finishGuide();
      return;
    }
    if (changed && mounted) setState(() {});
  }

  void _maybeUpdateScanCoach() {
    final state = _computeScanCoach();
    _lastCoachState = state;
    _updateGuide();
    final key = '${state.step.index}|${state.ready ? 1 : 0}|'
        '${(state.progress * 20).round()}|${state.tip}';
    if (key == _scanCoachKey) return;
    _scanCoachKey = key;
    if (state.ready && !_scanCoachCompleted && _scanCoachReadyTimer == null) {
      _scanCoachReadyTimer = Timer(const Duration(seconds: 6), () {
        if (!mounted) return;
        setState(() => _scanCoachCompleted = true);
      });
    } else if (!state.ready && _scanCoachReadyTimer != null) {
      _scanCoachReadyTimer?.cancel();
      _scanCoachReadyTimer = null;
    }
    setState(() {});
  }

  void _markScanCoachDone() {
    _scanCoachCompleted = true;
    _scanCoachReadyTimer?.cancel();
    _scanCoachReadyTimer = null;
  }

  void _startReticlePoll() {
    _reticleTimer?.cancel();
    _reticleTimer = Timer.periodic(const Duration(milliseconds: 350), (_) {
      _pollReticle();
    });
  }

  Future<void> _pollReticle() async {
    if (!mounted || _session == null) return;
    if (_arError != null || !_arCoreAvailable || _checking || _arUnresponsive) {
      return;
    }
    final size = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final hits =
        await _session!.hitTest(size.width / 2 * dpr, size.height / 2 * dpr);
    if (!mounted) return;
    final intent = _reticleIntent;
    final viewSize = _arViewSize;
    final paintedFloor = intent == PlacementType.wall || viewSize == null
        ? null
        : _paintedFloorHitAt(
            Offset(viewSize.width / 2, viewSize.height / 2));
    final next = ReticleAdvisor.evaluate(
      hits: [
        ..._memoryFiltered(hits, intent),
        if (paintedFloor != null) paintedFloor,
      ],
      intent: intent,
      liveFloorY: _currentLiveFloorY,
      vouchedFloor: _vouchedFloor,
      vouchedWall: _vouchedWall,
      relaxed: _gatesRelaxed,
    );
    // Rebuild only on a real change: the size curve moves ≤1 px per 0.1 m,
    // so tenths of a meter is the useful resolution.
    final prev = _reticle;
    if (prev.status == next.status &&
        ((prev.distanceM ?? -1) * 10).round() ==
            ((next.distanceM ?? -1) * 10).round()) {
      return;
    }
    setState(() => _reticle = next);
  }

  PlacementType get _reticleIntent {
    if (_roomMode) return PlacementType.any;
    final entry = _selectedEntry;
    return entry?.isProduct == true
        ? PlacementType.floor
        : entry?.item?.placement ?? PlacementType.floor;
  }

  String get _reticleLabel {
    if (_trackingIssue != null) {
      return switch (_trackingIssue) {
        'INSUFFICIENT_LIGHT' => 'Tracking lost — add more light',
        'EXCESSIVE_MOTION' => 'Tracking lost — move more slowly',
        _ => 'Tracking lost — aim at a textured area',
      };
    }
    switch (_reticle.status) {
      case ReticleStatus.locked:
        if (_roomMode) return 'Tap the floor or a wall';
        final intent = _reticleIntent;
        if (intent == PlacementType.wall) return 'Tap to place on the wall';
        if (intent == PlacementType.floor) return 'Tap to place on the floor';
        return 'Tap to place here';
      case ReticleStatus.searching:
        return 'Keep scanning';
      case ReticleStatus.noFloorYet:
        return 'Scan the floor first';
      case ReticleStatus.tooFar:
        return 'Too far — step closer';
      case ReticleStatus.tooClose:
        return 'Too close — step back';
      case ReticleStatus.tooSmall:
        return 'Wall section too small — keep scanning';
    }
  }

  Future<void> _onPlaneOrPointTap(List<ARHitTestResult> hits) async {
    if (_busy) return;
    if (_trackingIssue != null) {
      _showMessage('Tracking is lost — move the phone slowly over a '
          'textured area, then tap again.',
          color: AppColors.warning);
      return;
    }
    final restoring = _sessionToRestore;
    if (restoring != null) {
      final planes = hits.where((hit) => hit.type == ARHitTestResultType.plane);
      if (planes.isEmpty) {
        _showMessage('Tap the floor where the first item was.', color: AppColors.primaryLight);
        return;
      }
      final origin = await _tapOrigin(planes.first);
      if (origin != null) await _restoreSession(restoring, origin, 'your tap');
      return;
    }
    if (hits.isEmpty &&
        _reticleIntent != PlacementType.wall &&
        _paintedFloorHitAt(_lastTapPx) == null &&
        (!_roomMode || _paintedWallHitAtTap() == null)) {
      // An empty tap used to return in silence — the user just saw their
      // tap do nothing. Say why (the hint text depends on the intent).
      BootTrace.log('ar-screen: tap 0 plane hits intent=$_reticleIntent');
      _showPlacementHint(_reticleIntent);
      return;
    }
    BootTrace.log('ar-screen: tap hits=${hits.length} intent=$_reticleIntent '
        'floorY=${_planeMemory.floorY} fresh=${_planeMemory.isFresh} '
        'trusted=${_planeMemory.floorYRenderTrusted} '
        'quads=${_overlay.value?.quads.length ?? 0} '
        'masks=${_overlay.value?.masks.length ?? 0} '
        'placeable=${_selectedEntry?.placeable}');

    if (_arError != null) {
      _showMessage('AR session stopped — close and reopen the viewer.',
          color: AppColors.warning);
      return;
    }

    if (_roomMode) {
      final wall = _tapIsOnWall(hits);
      final pending = wall ? _pendingWall : _pendingFloor;
      BootTrace.log('ar-screen: finish tap surface=${wall ? 'wall' : 'floor'} '
          'ready=${pending != null}');
      if (pending == null) {
        final now = DateTime.now();
        if (_lastNoFinishHintAt == null ||
            now.difference(_lastNoFinishHintAt!) > const Duration(seconds: 2)) {
          _lastNoFinishHintAt = now;
          _showMessage('Getting the ${wall ? 'wall' : 'floor'} finish ready — '
              'tap again in a moment.',
              color: AppColors.primaryLight,
              duration: const Duration(seconds: 2));
        }
        return;
      }
      await _placePendingFinish(pending, hits);
      return;
    }

    final entry = _selectedEntry;
    if (entry == null) return;
    if (!entry.placeable) {
      final p = entry.product;
      if (p != null && p.hasError) {
        _showMessage(p.productError!, color: AppColors.warning,
            duration: const Duration(seconds: 6));
      } else if (p != null && _productGenerating) {
        _showMessage(
            'Generating 3D model… $_generationElapsed — this product '
            'places only once its model is ready.',
            color: AppColors.primaryLight);
      } else {
        _showMessage('The 3D model is still preparing — try again in a '
            'moment.',
            color: AppColors.primaryLight);
      }
      return;
    }

    _busy = true;
    try {
      final footprintDims = await _footprintFor(entry);
      final node = _buildNode(entry, footprint: footprintDims);
      final placement = entry.isProduct
          ? PlacementType.floor
          : entry.item!.placement;
      final placed = await _placeNodeAtTap(
        hits,
        node,
        entry.name,
        failureMessage: 'Could not load the 3D model for ${entry.name}.',
        requiredPlacement: placement,
        footprintDims: footprintDims,
        source: entry.isProduct
            ? {'k': 'product', 'id': entry.product!.product.id}
            : {'k': 'lib'},
      );
      if (placed == null) return;
      if (!mounted) return;
      setState(() {
        _placed.add(placed);
        _sessionWasLive = true;
        _finishChipText = null;
        _markScanCoachDone();
      });
      if (entry.isProduct) _showProductChip();
    } catch (_) {
      if (mounted) _showMessage("Could not load this model. Select it again or choose another item.");
    } finally {
      _busy = false;
    }
  }

  static Matrix4 _anchorTransformFor(
    ARHitTestResult hit,
    PlacementType placement, {
    Vector3? cameraPosition,
  }) {
    if (placement == PlacementType.wall) {
      return ArPlacementPolicy.wallAnchorTransform(hit);
    }
    return ArPlacementPolicy.floorAnchorTransform(hit,
        cameraPosition: cameraPosition);
  }

  // Floor queries only ever ask the floor stream, wall queries only the
  // wall stream — the two detections stay separate end to end.
  bool _vouchedFloor(ARHitTestResult hit) {
    final p = hit.worldTransform.getTranslation();
    return _planeMemory.knowsFloorAt(p.x, p.z) ||
        _planeMemory.classNear(p.x, p.y, p.z, planeType: 1) == PlaneClass.floor;
  }

  bool _vouchedWall(ARHitTestResult hit) {
    final p = hit.worldTransform.getTranslation();
    return _planeMemory.classNear(p.x, p.y, p.z, planeType: 2) ==
        PlaneClass.wall;
  }

  // A surface the memory already classified as furniture never hosts floor
  // placement, and one it knows is too small never hosts a wall — floor
  // detection can never bleed onto walls or furniture, or the reverse.
  List<ARHitTestResult> _memoryFiltered(
      List<ARHitTestResult> hits, PlacementType intent) {
    return hits.where((h) {
      final p = h.worldTransform.getTranslation();
      if (intent != PlacementType.wall &&
          ArPlacementPolicy.isHorizontalPlane(h)) {
        final cls = _planeMemory.classNear(p.x, p.y, p.z, planeType: 1);
        return cls != PlaneClass.elevatedSurface &&
            cls != PlaneClass.smallSurface;
      }
      if (intent != PlacementType.floor &&
          !ArPlacementPolicy.isHorizontalPlane(h)) {
        final cls = _planeMemory.classNear(p.x, p.y, p.z, planeType: 2);
        return cls != PlaneClass.smallSurface;
      }
      return true;
    }).toList();
  }

  Future<_PlacedItem?> _placeNodeAtTap(
    List<ARHitTestResult> hits,
    ARNode node,
    String label, {
    String failureMessage = 'Could not place the item.',
    PlacementType requiredPlacement = PlacementType.any,
    FinishFootprint Function(Matrix4 transform)? footprintOf,
    ({double widthM, double depthM, double centerX, double centerZ})?
        footprintDims,
    Future<void> Function(Matrix4 transform)? cutoutBaker,
    Map<String, dynamic> source = const {},
  }) async {
    final ARHitTestResult? hit;
    final liveFloorY = _currentLiveFloorY;
    // Only finishes pass footprintOf — they get CUT around objects, never
    // refused for them (masks) or slid body-first (push).
    final isFinish = footprintOf != null;
    // Painted walls join AFTER the memory filter: a small ARCore scrap at
    // the same spot must not veto the wall the user can see.
    final painted = requiredPlacement == PlacementType.floor
        ? null
        : _paintedWallHitAtTap();
    final paintedFloor = requiredPlacement == PlacementType.wall
        ? null
        : _paintedFloorHitAt(_lastTapPx);
    final candidates = [
      ..._memoryFiltered(hits, requiredPlacement),
      if (painted != null) painted,
      if (paintedFloor != null) paintedFloor,
    ];
    switch (requiredPlacement) {
      case PlacementType.floor:
        if (liveFloorY == null) {
          BootTrace.log('ar-screen: refuse floorY-null floorY='
              '${_planeMemory.floorY} fresh=${_planeMemory.isFresh} '
              'gatesRelaxed=$_gatesRelaxed');
          _showLiveFloorScanHint();
          return null;
        }
        hit = ArPlacementPolicy.chooseFloorHit(candidates,
            liveFloorY: liveFloorY,
            vouchedFloor: _vouchedFloor,
            relaxed: _gatesRelaxed);
        break;
      case PlacementType.wall:
        hit = ArPlacementPolicy.chooseWallHit(candidates,
            vouchedWall: _vouchedWall);
        break;
      case PlacementType.any:
        hit = ArPlacementPolicy.chooseAnyHit(candidates,
            liveFloorY: liveFloorY,
            vouchedFloor: _vouchedFloor,
            vouchedWall: _vouchedWall,
            relaxed: _gatesRelaxed);
        break;
    }

    if (hit == null) {
      final firstY = hits.isEmpty
          ? null
          : hits.first.worldTransform.getTranslation().y;
      BootTrace.log('ar-screen: refuse no-hit placement=$requiredPlacement '
          'raw=${hits.length} candidates=${candidates.length} '
          'firstY=$firstY liveFloorY=$liveFloorY relaxed=$_gatesRelaxed');
      _showPlacementHint(requiredPlacement, rawHits: hits);
      return null;
    }

    final seed = hit.worldTransform.getTranslation();

    // Placed items face the phone instead of a fixed world direction.
    final cameraPose = await _session?.getCameraPose();
    final cameraPos = cameraPose?.getTranslation();

    // Furniture between the camera and the tap (seat tops, counter slabs):
    // refuse instead of sinking the item behind the real object. Wall-kind
    // quads block the same way — a tap into the gap below a misdetected
    // furniture-wall reads the under-space floor as placeable, and the
    // model lands inside the wall plane.
    final overlayMasks = _overlay.value?.masks ?? const <PlaneQuad>[];
    final wallQuads = _wallZoneQuads;
    if (cameraPos != null) {
      final behindFurniture = overlayMasks
          .any((q) => segmentBlockedByQuad(origin: cameraPos, target: seed, quad: q));
      final behindWall = !behindFurniture &&
          wallQuads
              .any((q) => segmentBlockedByQuad(origin: cameraPos, target: seed, quad: q));
      if (behindFurniture || behindWall) {
        BootTrace.log('ar-screen: refuse behind-'
            '${behindFurniture ? 'furniture' : 'wall'} '
            'masks=${overlayMasks.length} walls=${wallQuads.length}');
        _showMessage(
            behindFurniture
                ? 'That spot is behind furniture — tap an open area.'
                : 'That spot is behind the wall — tap the open floor.',
            color: AppColors.primaryLight);
        return null;
      }
    }

    // A floor tap grazing a detected object would hug its edge (the item
    // reads as floating on it) — slide it into the open floor first. The
    // slide knows the item's body (half extents at the placement yaw), so
    // a wide sofa moves far enough for its EDGE — not just its center —
    // to clear the object.
    final onFloorHit =
        requiredPlacement == PlacementType.floor || hit.planeType == 1;
    var landing = seed;
    if (cameraPos != null && onFloorHit) {
      landing = pushIntoFloorZone(
        point: seed,
        masks: overlayMasks,
        floorZones: _floorZoneQuads,
        walls: wallQuads,
        cameraPos: cameraPos,
        clearanceM: 0.3,
        minDistanceM: ArPlacementPolicy.minPlacementDistanceM,
        maxDistanceM: ArPlacementPolicy.maxPlacementDistanceM,
        halfWidthM: isFinish || footprintDims == null
            ? null
            : footprintDims.widthM / 2,
        halfDepthM: isFinish || footprintDims == null
            ? null
            : footprintDims.depthM / 2,
        footprintYaw: isFinish || footprintDims == null
            ? null
            : ArPlacementPolicy.faceCameraYaw(seed, cameraPos),
      );
    }

    // Refine the surface from ARCore's raw point cloud (RANSAC). A confident
    // fit beats ARCore's jittery plane polygon, which is what made placed
    // items drift / float. Fall back to the raw hit when the fit is weak
    // (clutter, too few points) — never worse than before.
    final fit = await _session?.refinePlane(
      seed: landing,
      radiusM: 0.6,
      wantHorizontal: requiredPlacement != PlacementType.wall,
    );
    final useRefined = fit != null &&
        fit.confidence >= ArPlacementPolicy.minRefinedConfidence &&
        (requiredPlacement != PlacementType.floor ||
            fit.normal.y.abs() > 0.85);

    var transform = useRefined
        ? ArPlacementPolicy.refinedAnchorTransform(
            fit,
            isFloor: requiredPlacement != PlacementType.wall,
            anchorAt: landing,
            cameraPosition: cameraPos,
          )
        : _anchorTransformFor(hit, requiredPlacement,
            cameraPosition: cameraPos);
    if (!useRefined) {
      final t = transform.getTranslation();
      if ((t.x - landing.x).abs() > 1e-6 || (t.z - landing.z).abs() > 1e-6) {
        transform.setTranslation(Vector3(landing.x, t.y, landing.z));
      }
    }

    // The item's whole body must fit the detected floor — a sofa wider
    // than the scanned area would sink into (and hide) real furniture.
    if (footprintDims != null && onFloorHit) {
      final col2 = transform.getColumn(2);
      final yaw = math.atan2(col2.x, col2.z);
      final t = transform.getTranslation();
      // The anchor is the model's pivot; the footprint rect is centered on
      // the geometry's bounds center — offset along the item's axes
      // (FinishFootprint convention: +X = (cos, −sin), +Z = (sin, cos)).
      final cx = footprintDims.centerX;
      final cz = footprintDims.centerZ;
      final center = Vector3(
        t.x + cx * math.cos(yaw) + cz * math.sin(yaw),
        t.y,
        t.z - cx * math.sin(yaw) + cz * math.cos(yaw),
      );
      // A body crossing a wall-kind plane is stuck in it on landing —
      // refuse with the specific reason before the generic floor gate.
      final bodyWalls = isFinish ? const <PlaneQuad>[] : wallQuads;
      if (footprintStraddlesWall(
        center: center,
        yaw: yaw,
        widthM: footprintDims.widthM,
        depthM: footprintDims.depthM,
        walls: bodyWalls,
      )) {
        BootTrace.log('ar-screen: refuse wall-straddle walls=${bodyWalls.length} '
            'w=${footprintDims.widthM.toStringAsFixed(2)} '
            'd=${footprintDims.depthM.toStringAsFixed(2)} '
            'center=(${center.x.toStringAsFixed(2)},'
            '${center.z.toStringAsFixed(2)}) '
            'yaw=${yaw.toStringAsFixed(2)}');
        _showMessage('Too close to the wall — tap in front of it.',
            color: AppColors.primaryLight);
        return null;
      }
      if (!footprintFitsInZones(
        center: center,
        yaw: yaw,
        widthM: footprintDims.widthM,
        depthM: footprintDims.depthM,
        floorZones: _floorZoneQuads,
        // Finishes are cut around objects, not refused by them.
        masks: isFinish ? const [] : overlayMasks,
        walls: bodyWalls,
      )) {
        BootTrace.log(
            'ar-screen: refuse footprint zones=${_floorZoneQuads.length} '
            'masks=${overlayMasks.length} '
            'w=${footprintDims.widthM.toStringAsFixed(2)} '
            'd=${footprintDims.depthM.toStringAsFixed(2)} '
            'center=(${center.x.toStringAsFixed(2)},'
            '${center.z.toStringAsFixed(2)}) '
            'yaw=${yaw.toStringAsFixed(2)}');
        _showMessage(
            isFinish
                ? 'This finish is bigger than the scanned floor — pick a '
                    'smaller size.'
                : 'Not enough open floor for $label — try a wider spot.',
            color: AppColors.primaryLight);
        return null;
      }
    }

    // Floor tiles / wall panels may never stack — stacked patches z-fight
    // and read as multiple tiles glued together in AR.
    FinishFootprint? footprint;
    final makeFootprint = footprintOf;
    if (makeFootprint != null) {
      final fp = makeFootprint(transform);
      BootTrace.log('ar-screen: tile gate ${fp.kind.name} '
          '${fp.widthM.toStringAsFixed(2)}x${fp.heightM.toStringAsFixed(2)} '
          'c=${_v3(fp.center)} yaw=${fp.yaw.toStringAsFixed(2)} vs '
          '${[for (final p in _placed) if (p.footprint case final e?) '${e.kind.name}@${_v3(e.center)}/${e.yaw.toStringAsFixed(2)}'].join(' ')}');
      final others = [
        for (final p in _placed)
          if (p.footprint case final e?) e
      ];
      var placedFp = fp;
      if (others.any(fp.overlaps)) {
        final snapped = FinishFootprint.snapBeside(fp, others);
        BootTrace.log('ar-screen: tile overlap → snap '
            '${snapped == null ? 'none' : _v3(snapped.center)}');
        if (snapped == null) {
          _showMessage('That spot is already covered — tap next to it.',
              color: AppColors.primaryLight);
          return null;
        }
        placedFp = snapped;
        transform = snapped.toTransform();
      }
      footprint = placedFp;
    }

    // Transform is final here — bake the object cut-outs into a fresh GLB
    // and swap it in before the node is added.
    final bake = cutoutBaker;
    if (bake != null) await bake(transform);

    if (hit.planeId != null) {
      node.data?['planeId'] = hit.planeId;
    } else {
      final plane = hit.worldTransform;
      final normal = plane.getColumn(1);
      final location = plane.getTranslation();
      final distance = normal.x * location.x + normal.y * location.y + normal.z * location.z;
      node.data?['sourcePlaneId'] = 'estimated-${hit.planeType}-${(normal.x*10).round()}-${(normal.z*10).round()}-${(distance*10).round()}';
    }
    final anchor = ARPlaneAnchor(transformation: transform);
    final anchorOk = await _anchors?.addAnchor(anchor) ?? false;
    if (anchorOk != true) {
      _showMessage('Could not create anchor — keep moving your phone.');
      return null;
    }
    final nodeOk = await _objects?.addNode(node, planeAnchor: anchor) ?? false;
    if (nodeOk != true) {
      await _anchors?.removeAnchor(anchor);
      _showMessage(
          _objects?.lastAddError == 'TILE_OVERLAP'
              ? 'That spot is already covered — tap next to it.'
              : failureMessage,
          color: AppColors.primaryLight);
      return null;
    }
    return _PlacedItem(label, node, anchor, footprint: footprint, source: source);
  }

  void _showLiveFloorScanHint() {
    final now = DateTime.now();
    if (_lastPlacementHintAt != null &&
        now.difference(_lastPlacementHintAt!) <= const Duration(seconds: 2)) {
      return;
    }
    _lastPlacementHintAt = now;
    BootTrace.log('ar-screen: hint floorY-null-scan');
    _showMessage('Move your phone slowly to scan the floor, then tap.',
        color: AppColors.warning, duration: const Duration(seconds: 2));
  }

  void _showPlacementHint(PlacementType requiredPlacement,
      {List<ARHitTestResult>? rawHits}) {
    final now = DateTime.now();
    if (_lastPlacementHintAt != null &&
        now.difference(_lastPlacementHintAt!) <= const Duration(seconds: 2)) {
      return;
    }
    _lastPlacementHintAt = now;
    final raw = rawHits ?? const <ARHitTestResult>[];
    String text;
    if (requiredPlacement == PlacementType.floor) {
      final fy = _planeMemory.floorY;
      final sawFurniture = fy != null &&
          raw.any((h) {
            if (!ArPlacementPolicy.isHorizontalPlane(h)) return false;
            return h.worldTransform.getTranslation().y > fy + 0.3;
          });
      final sawFloorish = raw.any(ArPlacementPolicy.isHorizontalPlane);
      if (sawFurniture) {
        text = 'That looks like furniture — tap the open floor instead.';
      } else if (sawFloorish) {
        text = 'That floor spot is too small — keep scanning to grow it.';
      } else {
        text = 'Point your phone at the floor, then tap to place.';
      }
    } else if (requiredPlacement == PlacementType.wall) {
      final sawWall = raw.any((h) => !ArPlacementPolicy.isHorizontalPlane(h));
      text = sawWall
          ? 'That wall section is too small — keep scanning to grow it.'
          : 'Point your phone at a wall, then tap to place.';
    } else {
      text = 'Point your phone at a floor or wall, then tap to place.';
    }
    BootTrace.log('ar-screen: hint "$text" raw=${raw.length}');
    _showMessage(text,
        color: AppColors.warning, duration: const Duration(seconds: 2));
  }

  // World footprint of what's about to be placed — null when the geometry
  // can't be read (fail open: placement then behaves exactly as before).
  Future<({double widthM, double depthM, double centerX, double centerZ})?>
      _footprintFor(_BarEntry entry) async {
    if (entry.isProduct) return entry.product!.worldFootprint;
    return entry.item!.worldFootprint();
  }

  List<PlaneQuad> get _floorZoneQuads => [
        for (final q in _overlay.value?.quads ?? const <PlaneQuad>[])
          if (q.kind == PlaneQuadKind.floor) q,
      ];

  List<PlaneQuad> get _wallZoneQuads => [
        for (final q in _overlay.value?.quads ?? const <PlaneQuad>[])
          if (q.kind == PlaneQuadKind.wall) q,
      ];

  ARNode _buildNode(_BarEntry entry,
      {({double widthM, double depthM, double centerX, double centerZ})?
          footprint}) {
    final position = Vector3(0.0, 0.0, 0.0);
    final rotation = Vector4(1.0, 0.0, 0.0, 0.0);
    // The footprint rides along in the node's data so the native drag
    // handler can keep the body inside the detected floor.
    Map<String, Object> data(bool horizontalOnly) => {
          'horizontalOnly': horizontalOnly,
          if (footprint != null) ...{
            'footprintWidthM': footprint.widthM,
            'footprintDepthM': footprint.depthM,
            'footprintCenterX': footprint.centerX,
            'footprintCenterZ': footprint.centerZ,
          },
        };
    if (entry.isProduct) {
      final e = entry.product!;
      return ARNode(
        type: NodeType.fileSystemAppFolderGLB,
        uri: Uri.file(e.resolvedFile!.path).toString(),
        scale: Vector3.all(e.scaleToMeters),
        position: position,
        rotation: rotation,
        data: data(true),
      );
    }
    final item = entry.item!;
    return ARNode(
      type: NodeType.localGLTF2,
      uri: item.uri,
      scale: Vector3.all(item.widthMeters),
      position: position,
      rotation: rotation,
      data: data(item.placement == PlacementType.floor),
    );
  }

  // ─── Room mode: floor / wall finish placement ───

  // ── FinishSelection behavior methods (fix 24): every selection change
  //    OLD selection (fix 13). ────────────────────────────────────────────

  void _selectFloorType(FloorFinishType type) {
    if (type == _selection.floorType) return;
    setState(() => _selection = _selection.selectFloorType(type));
    _refreshFinish(wall: false);
  }

  void _selectFloorColor(int argb) {
    if (argb == _selection.floorColorArgb) return;
    setState(() => _selection = _selection.selectFloorColor(argb));
    _refreshFinish(wall: false);
  }

  void _selectFloorSize(double sizeM) {
    if (sizeM == _selection.floorSizeM) return;
    setState(() => _selection = _selection.selectFloorSize(sizeM));
    _refreshFinish(wall: false);
  }

  void _selectWallType(WallFinishType type) {
    if (type == _selection.wallType) return;
    setState(() => _selection = _selection.selectWallType(type));
    _refreshFinish(wall: true);
  }

  void _selectWallColor(int argb) {
    if (argb == _selection.wallColorArgb) return;
    setState(() => _selection = _selection.selectWallColor(argb));
    _refreshFinish(wall: true);
  }

  void _selectWallSize(double widthM, double heightM) {
    if (widthM == _panelWidth && heightM == _panelHeight) return;
    setState(() {
      _panelWidth = widthM;
      _panelHeight = heightM;
    });
    _refreshFinish(wall: true);
  }

  void _setRoomMode(bool room) {
    if (room == _roomMode) return;
    setState(() => _roomMode = room);
    if (room) {
      if (_pendingFloor == null) _refreshFinish(wall: false);
      if (_pendingWall == null) _refreshFinish(wall: true);
    }
  }

  void _refreshFinish({required bool wall}) {
    setState(() => wall ? _pendingWall = null : _pendingFloor = null);
    _prepareFinishPlacement(isFloor: !wall);
  }

  // A tap decides floor or wall from the surface it lands on: the nearest
  // qualifying plane, a painted wall, then the floor.
  bool _tapIsOnWall(List<ARHitTestResult> hits) {
    final paintedWall = _paintedWallHitAtTap();
    final paintedFloor = _paintedFloorHitAt(_lastTapPx);
    final best = ArPlacementPolicy.chooseAnyHit(
      [
        ..._memoryFiltered(hits, PlacementType.any),
        if (paintedWall != null) paintedWall,
        if (paintedFloor != null) paintedFloor,
      ],
      liveFloorY: _currentLiveFloorY,
      vouchedFloor: _vouchedFloor,
      vouchedWall: _vouchedWall,
      relaxed: _gatesRelaxed,
    );
    if (best != null) return !ArPlacementPolicy.isHorizontalPlane(best);
    return paintedWall != null && paintedFloor == null;
  }

  double _panelWidth = RoomFinishCatalog.wallWidthM;
  double _panelHeight = RoomFinishCatalog.wallHeightM;

  Future<void> _prepareFinishPlacement({required bool isFloor}) async {
    final selection = _selection;
    final panelW = _panelWidth, panelH = _panelHeight;
    final token = isFloor ? ++_floorPrepToken : ++_wallPrepToken;
    bool current() =>
        mounted &&
        token == (isFloor ? _floorPrepToken : _wallPrepToken) &&
        selection == _selection &&
        panelW == _panelWidth &&
        panelH == _panelHeight;
    try {
      final floorFinish = isFloor
          ? FloorFinish(
              type: selection.floorType,
              colorArgb: selection.floorColorArgb,
              sizeM: selection.floorSizeM,
            )
          : null;
      final bytes = isFloor
          ? generateFloorGlb(finish: floorFinish!)
          : generateWallGlb(
              widthM: panelW, heightM: panelH,
              finish: WallFinish(
                type: selection.wallType,
                colorArgb: selection.wallColorArgb,
              ));
      final colorArgb =
          isFloor ? selection.floorColorArgb : selection.wallColorArgb;
      final fileName = isFloor
          ? 'finish_floor_${selection.floorType.name}_'
              '${_hexColor(colorArgb)}_'
              '${_sizeToken(selection.floorSizeM)}m.glb'
          : 'finish_wall_${selection.wallType.name}_'
              '${_hexColor(colorArgb)}_${panelW}x$panelH.glb';
      final path = await saveGlbToAppDocuments(bytes, fileName: fileName);

      final bounds = _glbBounds(bytes);
      final scaleMeters = bounds == null
          ? _fallbackExtent(isFloor, selection)
          : math.max(bounds.widthM, math.max(bounds.heightM, bounds.depthM));
      final footprintWidthM = bounds?.widthM ?? _fallbackExtent(isFloor, selection);
      final footprintHeightM = (isFloor ? bounds?.depthM : bounds?.heightM) ??
          _fallbackExtent(isFloor, selection);

      final palette = isFloor
          ? RoomFinishCatalog.colorsForFloor(selection.floorType)
          : RoomFinishCatalog.colorsForWall(selection.wallType);
      final typeLabel = isFloor
          ? RoomFinishCatalog.floorLabel(selection.floorType)
          : RoomFinishCatalog.wallLabel(selection.wallType);
      final kindWord = isFloor ? 'floor' : 'wall';
      final colorName = RoomFinishCatalog.colorName(colorArgb, palette);
      final label = '$colorName $typeLabel '
          '${kindWord[0].toUpperCase()}${kindWord.substring(1)}';

      if (!current()) return;
      final ready = _PendingFinish(
          kindWord: kindWord,
          label: label,
          filePath: path,
          scaleMeters: scaleMeters,
          footprintWidthM: footprintWidthM,
          footprintHeightM: footprintHeightM,
          floorFinish: floorFinish,
          source: isFloor
              ? {
                  'k': 'floor',
                  'type': selection.floorType.name,
                  'color': selection.floorColorArgb,
                  'size': selection.floorSizeM,
                }
              : {
                  'k': 'wall',
                  'type': selection.wallType.name,
                  'color': selection.wallColorArgb,
                  'w': panelW,
                  'h': panelH,
                },
      );
      setState(() => isFloor ? _pendingFloor = ready : _pendingWall = ready);
    } catch (e) {
      if (current()) {
        _showMessage('Could not prepare the ${isFloor ? 'floor' : 'wall'} '
            'finish. Please try again.');
      }
    }
  }

  GlbBounds? _glbBounds(Uint8List bytes) {
    try {
      return GlbBounds.fromGlbBytes(bytes);
    } catch (_) {
      return null;
    }
  }

  double _fallbackExtent(bool isFloor, FinishSelection selection) {
    if (isFloor) {
      return selection.floorSizeM > 0
          ? selection.floorSizeM
          : RoomFinishCatalog.defaultFloorSizeM;
    }
    return math.max(_panelWidth,_panelHeight);
  }

  static String _v3(Vector3 v) => '(${v.x.toStringAsFixed(2)},'
      '${v.y.toStringAsFixed(2)},${v.z.toStringAsFixed(2)})';

  static String _hexColor(int argb) => argb.toRadixString(16).padLeft(8, '0');

  static String _sizeToken(double meters) =>
      meters == meters.roundToDouble() ? '${meters.round()}' : meters.toString();

  // Re-bake the floor GLB with cut-outs around detected objects at the
  // final transform, then swap the node's uri (unique filename — the model
  // loader caches by path). Never throws: a failed bake keeps the uncut
  // prepare-time file.
  Future<void> _bakeFinishCutouts(
      ARNode node, FloorFinish finish, Matrix4 transform) async {
    try {
      final holes = _finishCutoutHoles(transform);
      if (holes.isEmpty) return;
      final bytes = generateFloorGlb(finish: finish, holes: holes);
      final fileName = 'finish_floor_${finish.type.name}_'
          '${_hexColor(finish.colorArgb)}_'
          '${_sizeToken(finish.sizeM)}m_'
          '${DateTime.now().microsecondsSinceEpoch}.glb';
      final path = await saveGlbToAppDocuments(bytes, fileName: fileName);
      node.uri = Uri.file(path).toString();
    } catch (e) {
      BootTrace.log('ar-screen: finish cut bake failed: $e');
    }
  }

  // Detected-object masks → finish-local XZ outlines. World → local undoes
  // the anchor's yaw about Y (scale factor is 1: scaleToUnits normalizes
  // longest edge to the meter bounds the mesh already has).
  List<List<double>> _finishCutoutHoles(Matrix4 transform) {
    final masks = _overlay.value?.masks ?? const <PlaneQuad>[];
    if (masks.isEmpty) return const [];
    final col2 = transform.getColumn(2);
    final yaw = math.atan2(col2.x, col2.z);
    final c = math.cos(yaw);
    final s = math.sin(yaw);
    final t = transform.getTranslation();
    final holes = <List<double>>[];
    for (final q in masks) {
      final world = planeQuadCorners(q);
      if (world.length < 3) continue;
      final flat = <double>[];
      for (final p in world) {
        final dx = p.x - t.x;
        final dz = p.z - t.z;
        flat.add(dx * c - dz * s);
        flat.add(dx * s + dz * c);
      }
      holes.add(flat);
    }
    return holes;
  }

  Future<void> _placePendingFinish(
      _PendingFinish pending, List<ARHitTestResult> hits) async {
    _busy = true;
    try {
      final node = ARNode(
        type: NodeType.fileSystemAppFolderGLB,
        uri: Uri.file(pending.filePath).toString(),
        scale: Vector3.all(pending.scaleMeters),
        data: {'horizontalOnly': pending.kindWord == 'floor', 'finishKind': pending.kindWord,
          'finishWidth':pending.footprintWidthM, 'finishHeight':pending.footprintHeightM},
      );
      final isFloor = pending.kindWord == 'floor';
      final requiredPlacement =
          isFloor ? PlacementType.floor : PlacementType.wall;
      final floorFinish = pending.floorFinish;
      final placed = await _placeNodeAtTap(
        hits,
        node,
        pending.label,
        failureMessage: 'Could not load the ${pending.kindWord} finish.',
        requiredPlacement: requiredPlacement,
        // Finishes push point-wise (they may sit over a detected table);
        // only furniture bodies slide whole. The fit gate still sizes the
        // patch against the scanned floor.
        footprintDims: isFloor
            ? (
                widthM: pending.footprintWidthM,
                depthM: pending.footprintHeightM,
                centerX: 0.0,
                centerZ: 0.0,
              )
            : null,
        footprintOf: (t) => FinishFootprint.fromTransform(
          isFloor ? FinishKind.floor : FinishKind.wall,
          t,
          widthM: pending.footprintWidthM,
          heightM: pending.footprintHeightM,
        ),
        cutoutBaker: isFloor && floorFinish != null
            ? (transform) => _bakeFinishCutouts(node, floorFinish, transform)
            : null,
        source: pending.source,
      );
      if (placed == null) return;
      if (!mounted) return;
      setState(() {
        _placed.add(placed);
        _sessionWasLive = true;
        _finishChipText = 'Placed ${pending.label}';
        _markScanCoachDone();
      });
      _showProductChip();
    } finally {
      _busy = false;
    }
  }

  void _onNodeTap(List<String> nodeNames) {
    if (nodeNames.isEmpty) return;
    _stopRotateHold();
    final tapped = nodeNames.first;
    // Native serializes a null anchor name as the string "null" — that is a
    // non-furniture node (feature point, renderer), never a selectable item.
    if (tapped.isEmpty || tapped == 'null') {
      BootTrace.log('ar-screen: nodeTap ignored tapped="$tapped" '
          'placed=${_placed.length}');
      return;
    }
    BootTrace.log('ar-screen: nodeTap "$tapped" placed=${_placed.length}');
    setState(() {
      _selectedNodeName = tapped;
      _sessionWasLive = true;
    });
  }

  static const double _rotateStepRad = 5.0 * math.pi / 180.0;

  // Gesture rotations and drags happen natively — resync the finish
  // footprint from the node's world transform so the no-stacking check
  // stays honest after the user turns or moves a tile.
  void _syncFootprintFromTransform(String name, Matrix4 transform) {
    for (final p in _placed) {
      if (p.node.name != name && p.anchor.name != name) continue;
      final fp = p.footprint;
      if (fp == null) return;
      p.footprint = FinishFootprint.fromTransform(
        fp.kind,
        transform,
        widthM: fp.widthM,
        heightM: fp.heightM,
      );
      return;
    }
  }

  // Native owns orientation; Dart only ever sends fixed-size deltas (tap
  // 5°, hold 3°) — no absolute yaw and no wrap boundary anywhere, so a
  // 360° inspection is just cumulative deltas with nothing to flick back.
  Future<void> _rotateSelected(double deltaYawRad) async {
    final selected = _selectedNodeName;
    if (selected == null) return;
    _PlacedItem? entry;
    for (final p in _placed) {
      if (p.node.name == selected || p.anchor.name == selected) {
        entry = p;
        break;
      }
    }
    if (entry == null) return;
    try {
      if (await _objects?.rotateNodeY(entry.node.name, deltaYawRad) != true) return;
    } catch (_) {
      return;
    }
    final fp = entry.footprint;
    if (fp != null) {
      entry.footprint = fp.withYaw(fp.yaw + deltaYawRad);
    }
  }

  Timer? _rotateHoldTimer;

  static const double _rotateHoldStepRad = 3.0 * math.pi / 180.0;

  static const Duration _rotateHoldTick = Duration(milliseconds: 40);

  void _beginRotateHold(double dirSign) {
    _rotateHoldTimer?.cancel();
    _rotateSelected(dirSign * _rotateHoldStepRad);
    _rotateHoldTimer = Timer.periodic(_rotateHoldTick, (_) {
      _rotateSelected(dirSign * _rotateHoldStepRad);
    });
  }

  void _stopRotateHold() {
    _rotateHoldTimer?.cancel();
    _rotateHoldTimer = null;
  }

  Future<void> _deleteNode(String name) async {
    _PlacedItem? entry;
    for (final p in _placed) {
      if (p.node.name == name || p.anchor.name == name) {
        entry = p;
        break;
      }
    }
    if (entry == null) return;
    await _deletePlaced(entry);
  }

  Future<void> _clearAll() async {
    for (final p in _placed) {
      await _objects?.removeNode(p.node);
      await _anchors?.removeAnchor(p.anchor);
    }
    if (mounted) {
      setState(() {
        _placed.clear();
        _selectedNodeName = null;
      });
    }
  }

  void _showPlacedSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1E1E2A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, refreshSheet) {
          final items = _placed.toList();
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(sheetContext).size.height * 0.6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
                    child: Row(
                      children: [
                        Text(
                          'Placed items (${items.length})',
                          style: GoogleFonts.poppins(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: Colors.white),
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.close,
                              color: Colors.white70),
                          tooltip: 'Close',
                          onPressed: () => Navigator.of(sheetContext).pop(),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: items.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              'Nothing placed yet.',
                              style: GoogleFonts.poppins(
                                  fontSize: 13, color: Colors.white54),
                            ),
                          )
                        : ListView.builder(
                            shrinkWrap: true,
                            itemCount: items.length,
                            itemBuilder: (_, i) {
                              final item = items[i];
                              return ListTile(
                                dense: true,
                                leading: const Icon(Icons.chair_outlined,
                                    color: Colors.white70, size: 20),
                                title: Text(
                                  item.label,
                                  style: GoogleFonts.poppins(
                                      fontSize: 13,
                                      color: Colors.white),
                                ),
                                trailing: IconButton(
                                  icon: const Icon(Icons.delete_outline,
                                      color: AppColors.error),
                                  tooltip: 'Remove ${item.label}',
                                  onPressed: () => _removePlaced(
                                      item, sheetContext, refreshSheet),
                                ),
                              );
                            },
                          ),
                  ),
                  if (items.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                      child: TextButton.icon(
                        onPressed: () async {
                          await _clearAll();
                          if (sheetContext.mounted) {
                            Navigator.of(sheetContext).pop();
                          }
                        },
                        icon: const Icon(Icons.delete_sweep_outlined,
                            size: 18),
                        label: Text(
                          'Remove all (${items.length})',
                          style: GoogleFonts.poppins(
                              fontWeight: FontWeight.w600),
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: AppColors.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _removePlaced(
      _PlacedItem item, BuildContext sheetContext, StateSetter refreshSheet) {
    return _deletePlaced(item).then((_) {
      if (sheetContext.mounted) refreshSheet(() {});
    });
  }

  Future<void> _deletePlaced(_PlacedItem item) async {
    await _objects?.removeNode(item.node);
    await _anchors?.removeAnchor(item.anchor);
    if (!mounted) return;
    setState(() {
      _placed.remove(item);
      if (_selectedNodeName != null &&
          (item.node.name == _selectedNodeName ||
              item.anchor.name == _selectedNodeName)) {
        _selectedNodeName = null;
        _stopRotateHold();
      }
    });
  }

  void _showMessage(
    String message, {
    Color color = AppColors.error,
    Duration duration = const Duration(seconds: 4),
  }) {
    if (!mounted) return;
    showAppSnackbar(
      context,
      message,
      color: color,
      duration: duration,
      isError: color == AppColors.error,
    );
  }

  // ─── UI ───

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: _checking
          ? const ColoredBox(
              color: Colors.black,
              child: Center(
                  child:
                      CircularProgressIndicator(color: AppColors.accent)),
            )
          : !_arCoreAvailable
              ? ColoredBox(
                  color: Colors.black, child: _buildArCoreMissing())
              : _buildArView(),
    );
  }

  Widget _buildArCoreMissing() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.view_in_ar,
                size: 72, color: AppColors.textHint),
            const SizedBox(height: 16),
            Text('AR is not available yet',
                style: GoogleFonts.poppins(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: Colors.white)),
            const SizedBox(height: 10),
            Text(
              'To place furniture in AR, your phone needs\n'
              '"Google Play Services for AR" (ARCore).\n'
              'It is free and takes a minute to install.',
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(
                  fontSize: 14, color: Colors.white70, height: 1.6),
            ),
            const SizedBox(height: 24),
            ElevatedButton.icon(
              onPressed: _openArCoreInstall,
              icon: const Icon(Icons.get_app),
              label: const Text('Install from Play Store'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(
                    horizontal: 28, vertical: 14),
              ),
            ),
            const SizedBox(height: 12),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Back',
                  style: TextStyle(color: Colors.white70)),
            ),
            const SizedBox(height: 24),
            Text(
              'Note: some phones cannot run AR even after installing. '
              'If AR still does not start, try another Android phone.',
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(
                  fontSize: 11, color: Colors.white38),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildArErrorOverlay() {
    final wasLive = _sessionWasLive;
    return Positioned(
      left: 24,
      right: 24,
      top: 120,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xF2262626),
          borderRadius: BorderRadius.circular(16),
          border:
              Border.all(color: wasLive ? AppColors.warning : AppColors.error),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              wasLive ? Icons.pause_circle_outline : Icons.error_outline,
              color: wasLive ? AppColors.warning : AppColors.error,
              size: 32,
            ),
            const SizedBox(height: 8),
            Text(
              wasLive ? 'AR session stopped' : 'AR is not available',
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Colors.white),
            ),
            const SizedBox(height: 6),
            Text(
              wasLive
                  ? '$_arError\n\nThe session ran and then stopped — '
                      'close the viewer and reopen it for a fresh session.'
                  : '$_arError',
              textAlign: TextAlign.center,
              style: GoogleFonts.poppins(
                  fontSize: 11, color: Colors.white70, height: 1.5),
            ),
            const SizedBox(height: 10),
            if (wasLive)
              ElevatedButton.icon(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, size: 18),
                label: const Text('Close'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.error,
                  foregroundColor: Colors.white,
                ),
              )
            else
              ElevatedButton.icon(
                onPressed: _openArCoreInstall,
                icon: const Icon(Icons.get_app, size: 18),
                label: const Text('Install Google Play Services for AR'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  foregroundColor: Colors.white,
                ),
              ),
          ],
        ),
      ),
    );
  }

  // Capture what the scan painted: the same merged/corner-joined wall quads
  // the overlay draws become a planner-outline plan handed back to the caller.
  void _useRoomShape() {
    final design = widget.design;
    if (design == null) return;
    final snap = _overlay.value;
    final outline = buildRoomOutline([
      if (snap != null)
        for (final q in snap.quads)
          if (q.kind == PlaneQuadKind.wall) q,
    ]);
    if (outline == null) {
      showAppSnackbar(context, 'Not enough walls yet — scan around the room',
          isError: true);
      return;
    }
    Navigator.of(context).pop(design.copyWith(
      walls: outline.walls,
      widthCm: outline.widthCm,
      heightCm: outline.heightCm,
      updatedAt: DateTime.now(),
    ));
  }

  Widget _buildArView() {
    return LayoutBuilder(builder: (context, box) {
      _arViewSize = box.biggest;
      return Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) => _lastTapPx = e.localPosition,
        child: _buildArStack(),
      );
    });
  }

  Widget _buildArStack() {
    return Stack(
      fit: StackFit.expand,
      children: [
        ARView(
          onARViewCreated: _onArViewCreated,
          planeDetectionConfig: PlaneDetectionConfig.horizontalAndVertical,
        ),

        ValueListenableBuilder<_OverlaySnapshot?>(
          valueListenable: _overlay,
          builder: (context, snap, _) {
            if (snap == null ||
                (snap.quads.isEmpty && snap.synthetic == null)) {
              return const SizedBox.shrink();
            }
            // Hidden — not just transparent — once furniture is placed:
            // a partly transparent layer over the camera view plus the
            // furniture cut-outs recomputed on every camera move made
            // placing feel very laggy. The More menu can show it again.
            if (!_overlayVisible) return const SizedBox.shrink();
            // Tracking paused: the camera pose is frozen, so painted planes
            // would sit still on screen while the room moves behind them.
            if (_trackingIssue != null) return const SizedBox.shrink();
            return Positioned.fill(
              // Inner listenable: matrix-only updates reproject the same
              // quads (cheap paint) instead of waiting for the next plane
              // event's rebuild — that gap was the camera swim.
              child: ValueListenableBuilder<Matrix4?>(
                valueListenable: _overlayVp,
                builder: (context, vp, _) => PlaneOverlay(
                  viewProjection: vp ?? snap.vp,
                  quads: snap.renderQuads,
                  masks: snap.masks,
                  zoneCache: snap.zoneCache,
                  floorCuts: snap.floorCuts,
                  ticks: _guideActive ? _guideTicks : const [],
                ),
              ),
            );
          },
        ),

        // The first-visit guide owns the centre (its progress ring); the
        // placement target returns once the guide is done.
        if (_sessionStartedAt != null &&
            _arError == null &&
            !_arUnresponsive &&
            !_busy &&
            !(_guideActive && _guideStep != ArGuideStep.done))
          Positioned.fill(
            child: IgnorePointer(
              child: Center(
                child: PlacementReticle(
                  state: _reticle,
                  label: _reticleLabel,
                  intent: _reticleIntent,
                ),
              ),
            ),
          ),

        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                children: [
                  FloatingBackButton(
                    onTap: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 4),
                  // The toolbar can leave the title only a sliver on narrow
                  // phones; show it on one line, or not at all, never wrapped
                  // letter by letter.
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) => box.maxWidth < 96
                          ? const SizedBox.shrink()
                          : Text(
                              widget.title,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.poppins(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                  shadows: const [
                                    Shadow(
                                        blurRadius: 6, color: Colors.black87),
                                  ]),
                            ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: _placed.isEmpty
                        ? 'Nothing placed yet'
                        : '${_placed.length} '
                            '${_placed.length == 1 ? 'item' : 'items'} placed',
                    child: InkWell(
                      onTap: _placed.isEmpty ? null : _showPlacedSheet,
                      borderRadius: BorderRadius.circular(16),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('${_placed.length} placed',
                                style: GoogleFonts.poppins(
                                    fontSize: 12, color: Colors.white)),
                            if (_placed.isNotEmpty) ...[
                              const SizedBox(width: 2),
                              const Icon(Icons.expand_less,
                                  size: 14, color: Colors.white70),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _MoreButton(onTap: _openArMenu),
                ],
              ),
            ),
          ),
        ),

        if (!_scanCoachVisible && !_guideActive)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Center(
                child: Container(
                  margin:
                      const EdgeInsets.only(top: 56, left: 24, right: 24),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _hintText,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.poppins(
                        fontSize: 12, color: Colors.white),
                  ),
                ),
              ),
            ),
          ),

        if (_guideActive && _sessionStartedAt != null && _arError == null)
          Positioned.fill(
            child: SafeArea(
              child: ArFirstRunGuide(
                step: _guideStep,
                progress: _guideProgress,
                onSkip: () => _finishGuide(skipped: true),
              ),
            ),
          ),

        if (_scanCoachVisible)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: ScanCoachOverlay(
                state: _lastCoachState ?? _computeScanCoach(),
                onDismiss: () => setState(() => _scanCoachDismissed = true),
              ),
            ),
          ),

        if (_arError != null) _buildArErrorOverlay(),

        if (_arUnresponsive && _arError == null)
          Positioned(
            left: 24,
            right: 24,
            top: 176,
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xF2262626),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.warning),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.warning_amber,
                      color: AppColors.warning, size: 32),
                  const SizedBox(height: 8),
                  Text("Can't find the floor yet",
                      textAlign: TextAlign.center,
                      style: GoogleFonts.poppins(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Colors.white)),
                  const SizedBox(height: 6),
                  Text(
                    'Point at the floor in good light and move the phone '
                    'slowly. Plain or shiny floors take longer to find.\n\n'
                    'If it never finds the floor, this phone may not fully '
                    'support AR. You can still design your room in the '
                    'Room Planner.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.poppins(
                        fontSize: 11, color: Colors.white70, height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TextButton(
                        onPressed: () {
                          setState(() => _arUnresponsive = false);
                          _startWatchdog();
                        },
                        child: const Text('Keep trying',
                            style: TextStyle(color: AppColors.accentLight)),
                      ),
                      const SizedBox(width: 12),
                      ElevatedButton.icon(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close, size: 16),
                        label: const Text('Close'),
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(0, 48),
                          backgroundColor: AppColors.error,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 10),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

        if (_selectedNodeName != null)
          Positioned(
            right: 16,
            bottom: _bottomBarHeight + _barOverlayInset + 24,
            child: FloatingActionButton.small(
              heroTag: 'ar-delete',
              backgroundColor: AppColors.error,
              foregroundColor: Colors.white,
              tooltip: 'Remove item',
              onPressed: () => _deleteNode(_selectedNodeName!),
              child: const Icon(Icons.delete_outline),
            ),
          ),

        if (_selectedNodeName != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: _bottomBarHeight + _barOverlayInset + 56,
            child: Center(child: _buildRotateControls()),
          ),

        if (_showPlacedChip && _placedChipText != null)
          Positioned(
            left: 16,
            right: 88,
            bottom: _bottomBarHeight +
                _barOverlayInset +
                (_selectedNodeName != null ? 108 : 46),
            child: Center(
              child: GestureDetector(
                onTap: _dismissProductChip,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xE6262626),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: AppColors.accentLight),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.25),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.straighten,
                          size: 14, color: AppColors.accentLight),
                      const SizedBox(width: 6),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            _placedChipText!,
                            maxLines: 1,
                            style: GoogleFonts.poppins(
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                                color: Colors.white),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.close,
                          size: 12, color: Colors.white54),
                    ],
                  ),
                ),
              ),
            ),
          ),

        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SafeArea(
            child:
                _roomMode ? _buildRoomBar() : _buildFurnitureBar(),
          ),
        ),

        Positioned(
          left: 0,
          right: 0,
          bottom: _bottomBarHeight + _barOverlayInset + 8,
          child: Center(child: _buildModeSwitcher()),
        ),
      ],
    );
  }

  // ─── Bottom bar (Furniture mode) ───

  BoxDecoration get _barDecoration => BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
      );

  // One working product needs no picker: the bar already shows its name and
  // size. Keep it for a catalogue, or to read why a model failed.
  bool get _pickerUseful =>
      _entries.length > 1 || (_selectedEntry?.product?.hasError ?? false);

  Widget _buildFurnitureBar() {
    final selected = _selectedEntry;
    return Container(
      height: _furnitureBarHeight,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: _barDecoration,
      child: Row(
        children: [
          Expanded(child: _buildSelectionChip(selected)),
          if (_pickerUseful) ...[
            const SizedBox(width: 8),
            _buildOpenPickerButton(),
          ],
        ],
      ),
    );
  }

  Widget _buildSelectionChip(_BarEntry? entry) {
    if (entry == null) {
      return Text(
        'No furniture to place',
        style: GoogleFonts.poppins(fontSize: 12, color: Colors.white70),
      );
    }
    final item = entry.item;
    final product = entry.product;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _pickerUseful ? _openFurniturePicker : null,
      child: Container(
        height: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.accentLight, width: 1.5),
        ),
        child: Row(
          children: [
            if (item != null) ...[
              Icon(item.icon, size: 22, color: Colors.white),
            ] else if (product != null) ...[
              Icon(
                product.hasError
                    ? Icons.error_outline
                    : product.isResolved
                        ? Icons.auto_awesome
                        : Icons.hourglass_top,
                size: 20,
                color: product.hasError
                    ? AppColors.warning
                    : Colors.white,
              ),
            ],
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.name,
                    style: GoogleFonts.poppins(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white),
                  ),
                  if (product != null)
                    Text(
                      product.hasError
                          ? 'Tap here to see what went wrong'
                          : product.isResolved
                              ? product.dimsLabel
                              : 'Preparing 3D…',
                      style: GoogleFonts.poppins(
                          fontSize: 11, color: Colors.white70),
                    ),
                ],
              ),
            ),
            if (_entries.length > 1) ...[
              const SizedBox(width: 6),
              const Icon(Icons.expand_less, size: 18, color: Colors.white70),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildOpenPickerButton() {
    return Material(
      color: AppColors.accent,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _entries.isEmpty ? null : _openFurniturePicker,
        child: SizedBox(
          height: double.infinity,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.grid_view, size: 18, color: Colors.white),
                const SizedBox(width: 6),
                Text(
                  _entries.length > 1 ? 'Catalog' : 'Details',
                  style: GoogleFonts.poppins(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.white),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openFurniturePicker() async {
    if (_entries.isEmpty) return;
    final picked = await showCatalogPickerSheet<int>(
      context: context,
      title: widget.product != null ? 'This product' : 'Furniture catalog',
      subtitle: widget.product != null
          ? null
          : 'Tap an item to select it, then tap the floor to place',
      items: [for (var i = 0; i < _entries.length; i++) i],
      labelOf: (i) => _entries[i].name,
      tileBuilder: (_, i) => _buildPickerTile(_entries[i]),
    );
    if (picked == null || !mounted) return;
    setState(() => _selectedIndex = picked);
    final entry = _entries[picked];
    final product = entry.product;
    if (product != null && product.hasError && product.productError != null) {
      _showMessage(product.productError!,
          color: AppColors.warning, duration: const Duration(seconds: 6));
    }
  }

  Widget _buildPickerTile(_BarEntry entry) {
    final item = entry.item;
    if (item != null) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: AppColors.accent.withValues(alpha: 0.08),
              shape: BoxShape.circle,
            ),
            child: Icon(item.icon, size: 22, color: AppColors.accent),
          ),
        ],
      );
    }
    final product = entry.product!;
    if (!product.isResolved) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (product.hasError)
            const Icon(Icons.error_outline, size: 28, color: AppColors.warning)
          else
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          const SizedBox(height: 6),
          Text(
            product.hasError ? 'Unavailable' : 'Generating…',
            textAlign: TextAlign.center,
            style: GoogleFonts.poppins(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: product.hasError
                    ? AppColors.warning
                    : AppColors.textSecondary),
          ),
        ],
      );
    }
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.auto_awesome, size: 16, color: AppColors.accent),
            const SizedBox(width: 4),
            _SourceBadge(text: product.badgeText),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          product.dimsLabel,
          textAlign: TextAlign.center,
          style: GoogleFonts.poppins(
              fontSize: 11, color: AppColors.textSecondary),
        ),
      ],
    );
  }

  Widget _buildModeSwitcher() {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildModeSegment(
              'Furniture', active: !_roomMode, onTap: () => _setRoomMode(false)),
          const SizedBox(width: 2),
          _buildModeSegment(
              'Room', active: _roomMode, onTap: () => _setRoomMode(true)),
        ],
      ),
    );
  }

  Widget _buildModeSegment(String label,
      {required bool active, required VoidCallback onTap}) {
    return Semantics(
      button: true,
      selected: active,
      label: '$label mode',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 32,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: active ? AppColors.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(17),
          ),
          child: Text(
            label,
            style: GoogleFonts.poppins(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: active ? Colors.white : Colors.white70,
            ),
          ),
        ),
      ),
    );
  }

  // ─── Rotation controls (above the bottom panel) ───

  Widget _buildRotateControls() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xE6262626),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: Colors.white24),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildRotateButton(
            icon: Icons.rotate_left,
            tooltip: 'Rotate left — tap for 5°, hold to spin',
            dirSign: 1.0,
          ),
          _buildRotateButton(
            icon: Icons.rotate_right,
            tooltip: 'Rotate right — tap for 5°, hold to spin',
            dirSign: -1.0,
          ),
        ],
      ),
    );
  }

  Widget _buildRotateButton({
    required IconData icon,
    required String tooltip,
    required double dirSign,
  }) {
    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            _rotateSelected(dirSign * _rotateStepRad);
          },
          onLongPressStart: (_) => _beginRotateHold(dirSign),
          onLongPressEnd: (_) => _stopRotateHold(),
          onLongPressCancel: _stopRotateHold,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Icon(icon, color: Colors.white, size: 24),
          ),
        ),
      ),
    );
  }

  // ─── Bottom bar (Room mode) — floor / wall finishes ───

  Widget _buildRoomBar() {
    final wall = _editWall;
    return Container(
      height: _roomBarHeight,
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: _barDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: _buildSurfaceSwitch()),
            const SizedBox(width: 8),
            _buildUndoFinishButton(),
          ]),
          const SizedBox(height: 8),
          _buildFinishRow(
            label: 'Finish',
            children: [
              if (wall)
                for (final type in RoomFinishCatalog.wallTypes.keys) ...[
                  _buildChoiceChip(
                    label: RoomFinishCatalog.wallLabel(type),
                    selected: type == _wallType,
                    onTap: () => _selectWallType(type),
                  ),
                  const SizedBox(width: 6),
                ]
              else
                for (final type in RoomFinishCatalog.floorTypes.keys) ...[
                  _buildChoiceChip(
                    label: RoomFinishCatalog.floorLabel(type),
                    selected: type == _floorType,
                    onTap: () => _selectFloorType(type),
                  ),
                  const SizedBox(width: 6),
                ],
            ],
          ),
          const SizedBox(height: 6),
          _buildColourRow(wall),
          const SizedBox(height: 6),
          _buildSizeRow(wall),
          const Spacer(),
          _buildFinishSummary(),
        ],
      ),
    );
  }

  Widget _buildSurfaceSwitch() {
    Widget seg(String label, IconData icon, bool active, VoidCallback onTap) =>
        Expanded(
          child: Semantics(
            button: true,
            selected: active,
            label: 'Edit $label finish',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                height: 34,
                decoration: BoxDecoration(
                  color: active ? AppColors.accent : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(icon, size: 15, color: Colors.white),
                    const SizedBox(width: 6),
                    Text(label,
                        style: GoogleFonts.poppins(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Colors.white)),
                  ],
                ),
              ),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        seg('Floor', Icons.grid_on, !_editWall,
            () => setState(() => _editWall = false)),
        seg('Wall', Icons.view_agenda_outlined, _editWall,
            () => setState(() => _editWall = true)),
      ]),
    );
  }

  _PlacedItem? get _lastPlacedFinish {
    for (final p in _placed.reversed) {
      final k = p.source['k'];
      if (k == 'floor' || k == 'wall') return p;
    }
    return null;
  }

  Widget _buildUndoFinishButton() {
    final last = _lastPlacedFinish;
    return Semantics(
      button: true,
      enabled: last != null,
      label: 'Undo last tile',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: last == null || _busy ? null : () => _deletePlaced(last),
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: last == null ? 0.05 : 0.14),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.undo,
                size: 16, color: last == null ? Colors.white30 : Colors.white),
            const SizedBox(width: 4),
            Text('Undo',
                style: GoogleFonts.poppins(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: last == null ? Colors.white30 : Colors.white)),
          ]),
        ),
      ),
    );
  }

  Widget _buildColourRow(bool wall) {
    final colors = wall
        ? RoomFinishCatalog.colorsForWall(_wallType)
        : RoomFinishCatalog.colorsForFloor(_floorType);
    final selected = wall ? _wallColorArgb : _floorColorArgb;
    return _buildFinishRow(
      label: 'Colour',
      children: [
        for (final c in colors) ...[
          _buildSwatch(
            c,
            name: RoomFinishCatalog.colorName(c.argb, colors),
            selected: c.argb == selected,
            onTap: () =>
                wall ? _selectWallColor(c.argb) : _selectFloorColor(c.argb),
          ),
          const SizedBox(width: 6),
        ],
        const SizedBox(width: 4),
        Text(RoomFinishCatalog.colorName(selected, colors),
            style: GoogleFonts.poppins(fontSize: 12, color: Colors.white70)),
      ],
    );
  }

  static const List<(double, double)> _wallSizePresetsM = [
    (RoomFinishCatalog.wallWidthM, RoomFinishCatalog.wallHeightM),
    (1.2, 2.4),
    (0.6, 1.2),
    (0.6, 0.6),
    (0.3, 0.6),
  ];

  static String _cm(double m) => '${(m * 100).round()}';

  Widget _buildSizeRow(bool wall) {
    final chips = <Widget>[];
    var preset = false;
    if (wall) {
      for (final (w, h) in _wallSizePresetsM) {
        final on = (w - _panelWidth).abs() < 0.005 && (h - _panelHeight).abs() < 0.005;
        preset |= on;
        chips.add(_buildChoiceChip(
          label: '${_cm(w)}×${_cm(h)} cm',
          selected: on,
          onTap: () => _selectWallSize(w, h),
        ));
        chips.add(const SizedBox(width: 6));
      }
    } else {
      for (final size in RoomFinishCatalog.floorSizeOptionsM.where((v) => v > 0)) {
        final on = (size - _floorSizeM).abs() < 0.005;
        preset |= on;
        chips.add(_buildChoiceChip(
          label: '${size.toStringAsFixed(0)}×${size.toStringAsFixed(0)} m',
          selected: on,
          onTap: () => _selectFloorSize(size),
        ));
        chips.add(const SizedBox(width: 6));
      }
    }
    chips.add(_buildChoiceChip(
      label: preset
          ? 'Custom'
          : wall
              ? '${_cm(_panelWidth)}×${_cm(_panelHeight)} cm ✎'
              : '${_cm(_floorSizeM)}×${_cm(_floorSizeM)} cm ✎',
      selected: !preset,
      onTap: () => _showCustomSizeDialog(wall: wall),
    ));
    return _buildFinishRow(label: wall ? 'Tile' : 'Area', children: chips);
  }

  String _finishDescription(bool wall) {
    if (wall) {
      final colors = RoomFinishCatalog.colorsForWall(_wallType);
      return '${RoomFinishCatalog.colorName(_wallColorArgb, colors)} '
          '${RoomFinishCatalog.wallLabel(_wallType)} · '
          '${_cm(_panelWidth)}×${_cm(_panelHeight)} cm';
    }
    final colors = RoomFinishCatalog.colorsForFloor(_floorType);
    return '${RoomFinishCatalog.colorName(_floorColorArgb, colors)} '
        '${RoomFinishCatalog.floorLabel(_floorType)} · '
        '${_floorSizeM.toStringAsFixed(_floorSizeM == _floorSizeM.roundToDouble() ? 0 : 1)}'
        '×${_floorSizeM.toStringAsFixed(_floorSizeM == _floorSizeM.roundToDouble() ? 0 : 1)} m';
  }

  Widget _buildFinishSummary() {
    Widget line(IconData icon, String where, String what, bool ready) => Row(
          children: [
            Icon(icon, size: 14, color: AppColors.accentLight),
            const SizedBox(width: 6),
            Expanded(
              child: Text.rich(
                TextSpan(children: [
                  TextSpan(
                      text: '$where  ',
                      style: const TextStyle(color: Colors.white60)),
                  TextSpan(
                      text: ready ? what : '$what (getting ready…)',
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w600)),
                ]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.poppins(fontSize: 11.5),
              ),
            ),
          ],
        );
    return Column(mainAxisSize: MainAxisSize.min, children: [
      line(Icons.grid_on, 'Tap the floor →', _finishDescription(false),
          _pendingFloor != null),
      const SizedBox(height: 3),
      line(Icons.view_agenda_outlined, 'Tap a wall →', _finishDescription(true),
          _pendingWall != null),
    ]);
  }

  Future<void> _showCustomSizeDialog({required bool wall}) async {
    final w = TextEditingController(
        text: _cm(wall ? _panelWidth : _floorSizeM));
    final h = TextEditingController(text: _cm(wall ? _panelHeight : _floorSizeM));
    String? error;
    final result = await showDialog<(double, double)>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (_, refresh) => AlertDialog(
          title: Text(wall ? 'Wall tile size' : 'Floor area size'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('finish-size-w'),
                controller: w,
                autofocus: true,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                    labelText: wall ? 'Width' : 'Side length',
                    suffixText: 'cm'),
              ),
              if (wall)
                TextField(
                  key: const Key('finish-size-h'),
                  controller: h,
                  keyboardType: TextInputType.number,
                  decoration:
                      const InputDecoration(labelText: 'Height', suffixText: 'cm'),
                ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(error!,
                      style: const TextStyle(color: AppColors.error)),
                ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                final cw = double.tryParse(w.text.trim());
                final ch = wall ? double.tryParse(h.text.trim()) : cw;
                final (min, max) = wall ? (5.0, 1000.0) : (50.0, 1000.0);
                if (cw == null || ch == null || cw < min || ch < min ||
                    cw > max || ch > max) {
                  refresh(() => error =
                      'Enter a size from ${min.round()} to ${max.round()} cm.');
                  return;
                }
                Navigator.pop(dialog, (cw / 100, ch / 100));
              },
              child: const Text('Use size'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return;
    if (wall) {
      _selectWallSize(result.$1, result.$2);
    } else {
      _selectFloorSize(result.$1);
    }
  }

  // ── Saved previews (FR14): keep this exact AR view to share or compare. ──
  // Every AR action in one labelled list — the old row of bare icons was
  // unreadable, and squeezed the title on narrow phones.
  Future<void> _openArMenu() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheet) {
        Widget item(String key, IconData icon, String title, String subtitle,
                {bool danger = false}) =>
            ListTile(
              key: Key('ar-menu-$key'),
              leading: Icon(icon,
                  color: danger ? AppColors.error : AppColors.accent),
              title: Text(title,
                  style: GoogleFonts.poppins(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: danger ? AppColors.error : AppColors.textPrimary)),
              subtitle: Text(subtitle,
                  style: GoogleFonts.poppins(
                      fontSize: 12, color: AppColors.textSecondary)),
              onTap: () => Navigator.of(sheet).pop(key),
            );
        return SafeArea(
          child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_placed.isNotEmpty)
                item('saveLayout', Icons.save_outlined, 'Save AR session',
                    'Save to your account so it comes back in the same spot'),
              if (_openedSession?.id.isNotEmpty == true)
                item('shareLayout', Icons.share_outlined,
                    'Share "${_openedSession!.name}"',
                    'Send a link with the layout, finishes and sizes'),
              if (_sessionToRestore != null)
                item('cancelLoad', Icons.close, 'Stop restoring',
                    'Go back to placing items one by one'),
              item('loadLayout', Icons.folder_open, 'My AR sessions',
                  'Open a saved session in this room'),
              item('photo', Icons.add_a_photo_outlined, 'Save photo',
                  'Keep a picture of this view'),
              item('photos', Icons.collections_outlined, 'My AR photos',
                  'See, share or delete your saved pictures'),
              if (widget.design != null)
                item('shape', Icons.crop_free, 'Use room shape',
                    'Send the scanned walls to the room planner'),
              item('tips', Icons.help_outline, 'Scanning guide',
                  'Show how to scan the floor and walls again'),
              !_overlayVisible
                  ? item('areas', Icons.layers_outlined, 'Show detected areas',
                      'Green floor and blue walls the camera has found')
                  : item('areas', Icons.layers_clear_outlined,
                      'Hide detected areas',
                      'See your room and furniture without the tint'),
              if (_placed.isNotEmpty)
                item('clear', Icons.delete_sweep_outlined, 'Remove all items',
                    'Take every placed piece out of the view',
                    danger: true),
              const SizedBox(height: 8),
            ],
          )),
        );
      },
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'saveLayout':
        await _saveSession();
      case 'shareLayout':
        final opened = _openedSession;
        if (opened != null) await _shareSession(opened);
      case 'loadLayout':
        await _openSessions();
      case 'cancelLoad':
        _stopRestoring();
      case 'photo':
        await _savePreview();
      case 'photos':
        context.push('/ar-previews');
      case 'shape':
        _useRoomShape();
      case 'tips':
        _startGuide();
      case 'areas':
        setState(() => _overlayShown = !_overlayVisible);
      case 'clear':
        await _clearAll();
    }
  }



  // ── Saved AR sessions (account) ──

  ProviderContainer get _container =>
      ProviderScope.containerOf(context, listen: false);

  String? get _accountUid {
    final user = _container.read(currentUserProvider);
    return user == null || user.isGuest ? null : user.uid;
  }

  Future<double?> _cameraYaw() async {
    final camera = await _session?.getCameraPose();
    if (camera == null) return null;
    final axis = camera.getColumn(2);
    return math.atan2(axis.x, axis.z);
  }

  static Matrix4 _yawOnly(Matrix4 m) {
    final z = m.getColumn(2);
    return Matrix4.translation(m.getTranslation())
      ..rotateY(math.atan2(z.x, z.z));
  }

  static WallLine? _wallLineOf(PlaneQuad q, Matrix4 toLocal) {
    final pts = [
      for (final c in planeQuadCorners(q)) toLocal.transform3(Vector3.copy(c)),
    ];
    if (pts.length < 2) return null;
    var best = 0.0;
    WallLine? line;
    for (var i = 0; i < pts.length; i++) {
      for (var j = i + 1; j < pts.length; j++) {
        final d = math.pow(pts[i].x - pts[j].x, 2) + math.pow(pts[i].z - pts[j].z, 2);
        if (d > best) {
          best = d.toDouble();
          line = WallLine(pts[i].x, pts[i].z, pts[j].x, pts[j].z);
        }
      }
    }
    return line;
  }

  Future<List<int>?> _sessionThumb() async {
    try {
      final bytes = await _session?.snapshotBytes().timeout(const Duration(seconds: 3));
      if (bytes == null || bytes.isEmpty) return null;
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 360);
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      final out = data?.buffer.asUint8List();
      return out != null && out.length < 600000 ? out : null;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _askSessionName() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _SessionNameDialog(),
    );
    if (name == null) return null;
    return name.isEmpty ? 'AR session' : name;
  }

  Future<String?> _hostOrigin(Matrix4 origin) async {
    final anchors = _anchors;
    if (anchors == null) return null;
    final anchor = ARPlaneAnchor(transformation: origin);
    if (await anchors.addAnchor(anchor) != true) return null;
    try {
      const labels = ['not enough detail yet', 'good enough', 'great'];
      final until = DateTime.now().add(const Duration(seconds: 25));
      var quality = -1;
      while (mounted && DateTime.now().isBefore(until)) {
        quality = await anchors.anchorMapQuality(anchor);
        if (quality >= 1) break;
        _showMessage(
            'Walk slowly around the first item so the spot can be found again '
            '(${quality < 0 ? 'checking' : labels[quality]}).',
            color: AppColors.primaryLight,
            duration: const Duration(seconds: 2));
        await Future<void>.delayed(const Duration(milliseconds: 900));
      }
      _showMessage('Saving the spot online…',
          color: AppColors.primaryLight, duration: const Duration(seconds: 8));
      return await anchors
          .hostAnchorForDays(anchor, days: 365)
          .timeout(const Duration(seconds: 45));
    } catch (e) {
      BootTrace.log('ar-screen: cloud anchor host failed: $e');
      return null;
    } finally {
      await anchors.removeAnchor(anchor);
    }
  }

  Future<void> _saveSession() async {
    if (_busy || _placed.isEmpty) return;
    final uid = _accountUid;
    if (uid == null) {
      _showMessage('Sign in to save AR sessions to your account.', color: AppColors.primaryLight);
      return;
    }
    final opened = _openedSession;
    String? overwriteId;
    String? name;
    if (opened != null) {
      final choice = await showDialog<String>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Save layout'),
          content: Text('You opened "${opened.name}". Update it, or keep it '
              'and save this as a new layout?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Cancel')),
            TextButton(
                onPressed: () => Navigator.pop(dialog, 'new'),
                child: const Text('Save as new')),
            FilledButton(
                onPressed: () => Navigator.pop(dialog, 'update'),
                child: Text('Update "${opened.name}"')),
          ],
        ),
      );
      if (choice == null || !mounted) return;
      if (choice == 'update') {
        overwriteId = opened.id;
        name = opened.name;
      }
    }
    name ??= await _askSessionName();
    if (name == null || !mounted) return;
    _busy = true;
    try {
      final firstPose = await _objects?.worldPose(_placed.first.node.name);
      final cameraYaw = await _cameraYaw();
      if (firstPose == null || cameraYaw == null) {
        throw StateError('tracking');
      }
      final origin = _yawOnly(firstPose);
      BootTrace.log('ar-screen: save origin=${_v3(origin.getTranslation())} '
          'cam=${_lastCameraPos == null ? 'n/a' : _v3(_lastCameraPos!)}');
      final toLocal = Matrix4.inverted(origin);
      final items = <ArSavedItem>[];
      final planeIds = <String>{};
      for (final item in List.of(_placed)) {
        final world = await _objects?.worldPose(item.node.name);
        if (world == null) continue;
        final position = Vector3.zero(), scale = Vector3.zero();
        final rotation = Quaternion.identity();
        world.decompose(position, rotation, scale);
        final rel = toLocal * Matrix4.compose(position, rotation, Vector3.all(1));
        final node = item.node.toMap()..remove('name');
        final data = Map<String, dynamic>.from(node['data'] as Map? ?? const {})
          ..remove('planeId')
          ..remove('sourcePlaneId')
          ..remove('sourcePlaneSession');
        node['data'] = data;
        if (item.source['k'] != 'lib') node.remove('uri');
        final plane = await _objects?.supportPlane(item.node.name) ??
            item.node.data?['planeId'];
        if (plane != null) planeIds.add(plane.toString());
        final fp = item.footprint;
        items.add(ArSavedItem(
          label: item.label,
          source: item.source.isEmpty ? {'k': 'lib'} : item.source,
          node: node,
          pose: (rel as Matrix4).storage.toList(),
          planeId: plane?.toString(),
          finish: fp == null ? null : [fp.kind.name, fp.widthM, fp.heightM],
        ));
      }
      if (items.isEmpty) throw StateError('no items');
      final walls = [
        for (final q in _wallZoneQuads)
          if (_wallLineOf(q, toLocal) case final w? when w.length >= 0.4) w,
      ];
      final floorY = _currentLiveFloorY;
      final thumb = await _sessionThumb();
      final cloudId = await _hostOrigin(origin);
      final z = origin.getColumn(2);
      final session = ArSavedSession(
        id: '',
        name: name,
        createdAt: DateTime.now(),
        items: items,
        walls: walls,
        planeIds: planeIds.toList(),
        cloudAnchorId: cloudId,
        cloudAnchorExpiresAt:
            cloudId == null ? null : DateTime.now().add(const Duration(days: 365)),
        originAboveFloorM:
            floorY == null ? null : origin.getTranslation().y - floorY,
        preview: thumb,
        cameraYawOffset: math.atan2(z.x, z.z) - cameraYaw,
      );
      final savedId =
          await ArSessionStore(uid).save(session, overwriteId: overwriteId);
      _openedSession = session.withId(savedId);
      if (!mounted) return;
      _showMessage(
          cloudId != null
              ? 'Saved. Open it here again and it comes back in the same spot.'
              : walls.length >= 2
                  ? 'Saved. It will line up with the walls when you open it here again.'
                  : 'Saved. Scan the walls next time, or tap the floor to place it.',
          color: AppColors.success,
          duration: const Duration(seconds: 5));
    } catch (e) {
      BootTrace.log('ar-screen: save session failed: $e');
      if (mounted) {
        _showMessage('Could not save this AR session. Keep the camera tracking and try again.');
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _openSessions() async {
    final uid = _accountUid;
    if (uid == null) {
      _showMessage('Sign in to see your saved AR sessions.', color: AppColors.primaryLight);
      return;
    }
    final store = ArSessionStore(uid);
    List<ArSavedSession> sessions;
    try {
      sessions = await store.list();
    } catch (_) {
      if (mounted) _showMessage('Could not load your AR sessions. Check your connection.');
      return;
    }
    if (!mounted) return;
    if (sessions.isEmpty) {
      _showMessage('No saved AR sessions yet. Place items, then use Save AR session.', color: AppColors.primaryLight);
      return;
    }
    final picked = await showModalBottomSheet<ArSavedSession>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.7),
          child: StatefulBuilder(
            builder: (_, refresh) => ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text('My AR sessions',
                      style: GoogleFonts.poppins(fontSize: 16, fontWeight: FontWeight.w600)),
                ),
                for (final s in sessions)
                  ListTile(
                    leading: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox(
                        width: 56,
                        height: 56,
                        child: s.preview == null
                            ? ColoredBox(
                                color: AppColors.border,
                                child: const Icon(Icons.view_in_ar_outlined))
                            : Image.memory(Uint8List.fromList(s.preview!), fit: BoxFit.cover),
                      ),
                    ),
                    title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                        '${s.items.length} item${s.items.length == 1 ? '' : 's'} · '
                        '${s.createdAt.toLocal().toString().substring(0, 16)}\n'
                        '${s.cloudAnchorLive ? 'Finds the spot automatically' : s.walls.length >= 2 ? 'Lines up with the walls' : 'Tap the floor to place'}',
                        style: GoogleFonts.poppins(fontSize: 12)),
                    isThreeLine: true,
                    onTap: () => Navigator.pop(sheet, s),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Share',
                          icon: const Icon(Icons.share_outlined),
                          onPressed: () => _shareSession(s),
                        ),
                        IconButton(
                          tooltip: 'Delete',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            try {
                              await store.delete(s.id);
                              refresh(() => sessions.remove(s));
                            } catch (_) {}
                          },
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (picked != null && mounted) _beginRestore(picked);
  }

  bool _sharing = false;

  Future<void> _shareSession(ArSavedSession s) async {
    if (_sharing) return;
    _sharing = true;
    _showMessage('Creating a share link…', color: AppColors.primaryLight);
    try {
      List<Product> products = const [];
      if (s.items.any((i) => i.source['k'] == 'product')) {
        try {
          products = await _container.read(marketplaceProductsProvider.future);
        } catch (_) {}
      }
      final url = await ArSessionShareClient().createLink(s,
          productOf: (id) => products.where((p) => p.id == id).firstOrNull);
      await SharePlus.instance.share(ShareParams(
        text: 'See my AR room layout "${s.name}" — every piece, colour and '
            'size, and open it in AR: $url',
        subject: s.name,
      ));
    } catch (e) {
      if (mounted) {
        _showMessage(
            userMessage(e,
                fallback: 'Could not create a share link. Please try again.'),
            color: AppColors.warning);
      }
    } finally {
      _sharing = false;
    }
  }

  void _beginRestore(ArSavedSession s) {
    _stopRestoring();
    setState(() => _sessionToRestore = s);
    _showMessage(
        s.id.isEmpty
            ? 'Scan the floor, then tap where you want "${s.name}" to appear.'
            : s.cloudAnchorLive
            ? 'Point the camera at where you saved "${s.name}" and move slowly…'
            : 'Scan the walls, or tap the floor where the first item was.',
        color: AppColors.primaryLight,
        duration: const Duration(seconds: 6));
    if (s.cloudAnchorLive) {
      _anchors
          ?.resolveAnchorPose(s.cloudAnchorId!)
          .timeout(const Duration(seconds: 90))
          .then((pose) {
        if (!mounted || !identical(_sessionToRestore, s)) return;
        final resolved = Matrix4.fromList(pose);
        if (resolved.getTranslation().length2 < 1e-8) {
          throw StateError('resolved pose is the session origin');
        }
        _restoreSession(s, _yawOnly(resolved), 'Cloud Anchor');
      }).catchError((Object e) {
        BootTrace.log('ar-screen: cloud anchor resolve failed: $e');
        if (mounted && identical(_sessionToRestore, s)) {
          _showMessage(
              'Could not find the saved spot automatically. Scan the walls or tap the floor where the first item was.',
              color: AppColors.warning,
              duration: const Duration(seconds: 6));
        }
      });
    }
    if (s.walls.length >= 2) {
      _restoreShapeTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
        if (!mounted || !identical(_sessionToRestore, s) || _busy) return;
        final live = [
          for (final q in _wallZoneQuads)
            if (_wallLineOf(q, Matrix4.identity()) case final w? when w.length >= 0.4) w,
        ];
        final floorY = _currentLiveFloorY;
        if (live.length < 2 || floorY == null) return;
        final m = matchRoomShape(s.walls, live);
        if (m == null) return;
        final origin = Matrix4.translation(
            Vector3(m.pose.x, floorY + (s.originAboveFloorM ?? 0), m.pose.z))
          ..rotateY(-m.pose.yaw);
        _restoreSession(s, origin, 'the room shape');
      });
    }
  }

  void _stopRestoring() {
    _restoreShapeTimer?.cancel();
    _restoreShapeTimer = null;
    if (_sessionToRestore != null && mounted) {
      setState(() => _sessionToRestore = null);
    }
  }

  Future<Matrix4?> _tapOrigin(ARHitTestResult hit) async {
    final yaw = await _cameraYaw();
    if (yaw == null) {
      _showMessage('Keep the camera tracking and tap again.', color: AppColors.primaryLight);
      return null;
    }
    final offset = _sessionToRestore?.cameraYawOffset ?? 0;
    return Matrix4.translation(hit.worldTransform.getTranslation())
      ..rotateY(yaw + offset);
  }

  Future<File?> _sessionModelFile(
      Map<String, dynamic> src, Map<String, File?> productFiles) async {
    switch (src['k']) {
      case 'product':
        final id = src['id']?.toString() ?? '';
        if (productFiles.containsKey(id)) return productFiles[id];
        File? file;
        try {
          final products = await _container.read(marketplaceProductsProvider.future);
          final product = products.where((p) => p.id == id).firstOrNull;
          if (product != null) {
            final resolver = ModelGlbResolver();
            try {
              file = (await resolver.resolveProductGlb(product)).file;
            } finally {
              resolver.dispose();
            }
          }
        } catch (_) {}
        return productFiles[id] = file;
      case 'floor':
        final finish = FloorFinish(
          type: FloorFinishType.values.byName(src['type'] as String),
          colorArgb: (src['color'] as num).toInt(),
          sizeM: (src['size'] as num).toDouble(),
        );
        return File(await saveGlbToAppDocuments(generateFloorGlb(finish: finish),
            fileName: 'session_floor_${DateTime.now().microsecondsSinceEpoch}.glb'));
      case 'wall':
        final bytes = generateWallGlb(
          widthM: (src['w'] as num).toDouble(),
          heightM: (src['h'] as num).toDouble(),
          finish: WallFinish(
            type: WallFinishType.values.byName(src['type'] as String),
            colorArgb: (src['color'] as num).toInt(),
          ),
        );
        return File(await saveGlbToAppDocuments(bytes,
            fileName: 'session_wall_${DateTime.now().microsecondsSinceEpoch}.glb'));
    }
    return null;
  }

  Future<void> _restoreSession(ArSavedSession s, Matrix4 origin, String via) async {
    if (!identical(_sessionToRestore, s) || _busy) return;
    _busy = true;
    _restoreShapeTimer?.cancel();
    _restoreShapeTimer = null;
    setState(() => _sessionToRestore = null);
    final added = <_PlacedItem>[];
    var missing = 0;
    final productFiles = <String, File?>{};
    try {
      for (final row in s.items) {
        try {
          final map = row.node;
          var uri = map['uri'] as String?;
          if (row.source['k'] != 'lib') {
            final file = await _sessionModelFile(row.source, productFiles);
            uri = file == null ? null : Uri.file(file.path).toString();
          }
          if (uri == null) {
            missing++;
            continue;
          }
          final transform = origin * Matrix4.fromList(row.pose) as Matrix4;
          final data = Map<String, dynamic>.from(map['data'] as Map? ?? const {});
          if (row.finish case [final kind, final w, final h]) {
            data.addAll({'finishKind': kind, 'finishWidth': w, 'finishHeight': h});
          }
          final node = ARNode(
            type: NodeType.values[(map['type'] as num).toInt()],
            uri: uri,
            transformation: Matrix4.fromList(
                [for (final v in map['transformation'] as List) (v as num).toDouble()]),
            data: data,
          );
          final anchor = ARPlaneAnchor(transformation: transform);
          BootTrace.log('ar-screen: restore ${row.label} via $via '
              'at=${_v3(transform.getTranslation())} '
              'origin=${_v3(origin.getTranslation())} cam=${_lastCameraPos == null ? 'n/a' : _v3(_lastCameraPos!)}');
          if (await _anchors?.addAnchor(anchor) != true) {
            missing++;
            continue;
          }
          if (await _objects?.addNode(node, planeAnchor: anchor) != true) {
            await _anchors?.removeAnchor(anchor);
            missing++;
            continue;
          }
          final f = row.finish;
          added.add(_PlacedItem(
            row.label,
            node,
            anchor,
            source: row.source,
            footprint: f == null
                ? null
                : FinishFootprint.fromTransform(
                    FinishKind.values.byName(f[0] as String),
                    transform,
                    widthM: (f[1] as num).toDouble(),
                    heightM: (f[2] as num).toDouble(),
                  ),
          ));
        } catch (e) {
          BootTrace.log('ar-screen: restore item failed: $e');
          missing++;
        }
      }
      if (!mounted) return;
      setState(() {
        _placed.addAll(added);
        _sessionWasLive = true;
        if (added.isNotEmpty && s.id.isNotEmpty) _openedSession = s;
      });
      _showMessage(
          added.isEmpty
              ? 'Could not place this session. Try again.'
              : 'Restored ${added.length} item${added.length == 1 ? '' : 's'} using $via'
                  '${missing > 0 ? ' ($missing could not load)' : ''}.',
          color: added.isEmpty ? AppColors.warning : AppColors.success,
          duration: const Duration(seconds: 5));
    } finally {
      _busy = false;
    }
  }

  Future<void> _savePreview() async {
    final session = _session;
    if (session == null || _savingPreview) return;
    final store = ProviderScope.containerOf(context, listen: false)
        .read(arPreviewStoreProvider);
    setState(() => _savingPreview = true);
    try {
      final bytes = await session.snapshotBytes();
      final label = _placed.isEmpty
          ? (widget.title.trim().isEmpty ? 'AR preview' : widget.title.trim())
          : '${widget.title.trim()} · ${_placed.length} '
              '${_placed.length == 1 ? 'item' : 'items'}';
      await store.save(bytes, label: label);
      if (!mounted) return;
      showAppSnackbar(context, 'Preview saved',
          actionLabel: 'View',
          onAction: () => context.push('/ar-previews'));
    } catch (e) {
      if (mounted) {
        showAppSnackbar(context,
            userMessage(e, fallback: 'Could not save this preview.'),
            isError: true);
      }
    } finally {
      if (mounted) setState(() => _savingPreview = false);
    }
  }

  Widget _buildFinishRow({
    required String label,
    required List<Widget> children,
    Widget? trailing,
  }) {
    final style = GoogleFonts.poppins(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      color: Colors.white54,
      letterSpacing: 0.4,
    );
    final content = SizedBox(
      height: 32,
      child: Row(
        children: [
          SizedBox(width: 50, child: Text(label, style: style, maxLines: 1, softWrap: false)),
          const SizedBox(width: 6),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: children,
              ),
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 6), trailing],
        ],
      ),
    );
    return content;
  }

  Widget _buildChoiceChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 32,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.accent
                : Colors.white.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? AppColors.accentLight : Colors.white24,
            ),
          ),
          child: Text(
            label,
            style: GoogleFonts.poppins(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSwatch(
    FinishColor color, {
    required String name,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final circle = Semantics(
      button: true,
      selected: selected,
      label: '$name color',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? AppColors.accentLight : Colors.white38,
              width: selected ? 2 : 1,
            ),
          ),
          child: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Color(color.argb),
              border: Border.all(color: Colors.black26),
            ),
          ),
        ),
      ),
    );
    return Tooltip(message: name, child: circle);
  }

  String get _hintText {
    if (_arError != null) return 'AR is unavailable — see message above.';
    if (_roomMode) {
      if (!_planesFound) {
        return 'Move your phone slowly to find the floor and walls.';
      }
      return 'Tap the floor or a wall to add a tile. Tap a placed tile to '
          'turn or remove it.';
    }
    final entry = _selectedEntry;
    final name = entry?.name ?? 'furniture';
    if (entry != null && !entry.placeable) {
      final p = entry.product;
      if (p != null && p.hasError) {
        return 'This product’s 3D model is not ready — tap its slot for '
            'details.';
      }
      if (p != null && _productGenerating) {
        return 'Generating 3D model… $_generationElapsed — this product '
            'places only once its model is ready.';
      }
      return 'Preparing the true-size 3D model — keep moving your phone, '
          'then tap to place once it is ready';
    }
    final placement = entry?.isProduct == true
        ? PlacementType.floor
        : entry?.item?.placement ?? PlacementType.floor;
    final surfaceHint = placement == PlacementType.wall
        ? 'a wall'
        : 'the floor';
    if (!_planesFound) {
      return 'Move your phone slowly to detect surfaces, then tap '
          '$surfaceHint to place $name';
    }
    if (_placed.isEmpty) {
      return 'Tap $surfaceHint to place $name';
    }
    return 'Tap to place $name • Drag to move • '
        'Tap a model, then use the ↺ ↻ buttons above to turn it';
  }
}

class _SourceBadge extends StatelessWidget {
  const _SourceBadge({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final ai = text == 'AI';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: ai ? AppColors.secondaryAccent : AppColors.primaryLight,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: GoogleFonts.poppins(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: Colors.white),
      ),
    );
  }
}

class _MoreButton extends StatelessWidget {
  const _MoreButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'More AR options',
      child: InkWell(
        key: const Key('ar-more'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white24),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.more_horiz, size: 18, color: Colors.white),
              const SizedBox(width: 4),
              Text('More',
                  style: GoogleFonts.poppins(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Colors.white)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SessionNameDialog extends StatefulWidget {
  const _SessionNameDialog();

  @override
  State<_SessionNameDialog> createState() => _SessionNameDialogState();
}

class _SessionNameDialogState extends State<_SessionNameDialog> {
  final _ctrl = TextEditingController(
      text: 'AR session ${DateTime.now().toLocal().toString().substring(0, 16)}');

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Save AR session'),
        content: TextField(
          controller: _ctrl,
          autofocus: true,
          maxLength: 60,
          decoration: const InputDecoration(labelText: 'Name'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, _ctrl.text.trim()), child: const Text('Save')),
        ],
      );
}
