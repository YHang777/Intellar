import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../../../core/constants/app_colors.dart';
import '../../data/room_fit.dart' show kMinRoomSideCm, kMaxRoomSideCm;

typedef RoomSizeApply = String? Function(double widthCm, double depthCm, String? shape);

class RoomSizeBar extends StatefulWidget {
  const RoomSizeBar({
    super.key,
    required this.widthCm,
    required this.depthCm,
    required this.onApply,
    required this.onClose,
    this.shapes,
    this.shape,
    this.stepCm = 10,
    this.debounce = const Duration(milliseconds: 350),
  });

  final double widthCm;
  final double depthCm;
  final RoomSizeApply onApply;
  final VoidCallback onClose;
  final List<String>? shapes;
  final String? shape;
  final double stepCm;
  final Duration debounce;

  @override
  State<RoomSizeBar> createState() => _RoomSizeBarState();
}

class _RoomSizeBarState extends State<RoomSizeBar> {
  late double _w = widget.widthCm;
  late double _d = widget.depthCm;
  late String? _shape = widget.shape;
  String? _error;
  Timer? _pending;
  Timer? _repeat;

  @override
  void didUpdateWidget(RoomSizeBar old) {
    super.didUpdateWidget(old);
    if (_pending == null && (old.widthCm != widget.widthCm || old.depthCm != widget.depthCm)) {
      _w = widget.widthCm;
      _d = widget.depthCm;
    }
  }

  @override
  void dispose() {
    _pending?.cancel();
    _repeat?.cancel();
    super.dispose();
  }

  void _schedule({bool now = false}) {
    _pending?.cancel();
    void run() {
      _pending = null;
      final error = widget.onApply(_w, _d, _shape);
      if (!mounted) return;
      setState(() {
        _error = error;
        if (error != null) {
          _w = widget.widthCm;
          _d = widget.depthCm;
          _shape = widget.shape;
        }
      });
    }

    if (now) {
      run();
    } else {
      _pending = Timer(widget.debounce, run);
    }
  }

  void _nudge(bool width, double delta) {
    setState(() {
      _error = null;
      final v = ((width ? _w : _d) + delta).clamp(kMinRoomSideCm.toDouble(), kMaxRoomSideCm.toDouble());
      if (width) {
        _w = v;
      } else {
        _d = v;
      }
    });
    _schedule();
  }

  Future<void> _type(bool width) async {
    final value = await showDialog<double>(
      context: context,
      builder: (_) => _SideDialog(
        title: width ? 'Room width' : 'Room depth',
        initial: (width ? _w : _d).round(),
      ),
    );
    if (value == null || !mounted) return;
    if (value < kMinRoomSideCm || value > kMaxRoomSideCm) {
      setState(() => _error = 'Use $kMinRoomSideCm to $kMaxRoomSideCm cm.');
      return;
    }
    setState(() {
      _error = null;
      if (width) {
        _w = value;
      } else {
        _d = value;
      }
    });
    _schedule(now: true);
  }

  Widget _stepper(String label, bool width) {
    final value = width ? _w : _d;
    Widget btn(IconData icon, double delta, String key) => GestureDetector(
          key: Key('room-size-$key'),
          onTap: () => _nudge(width, delta),
          onLongPressStart: (_) {
            _repeat?.cancel();
            _repeat = Timer.periodic(const Duration(milliseconds: 90), (_) => _nudge(width, delta));
          },
          onLongPressEnd: (_) => _repeat?.cancel(),
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(color: AppColors.background, borderRadius: BorderRadius.circular(17)),
            child: Icon(icon, size: 18, color: AppColors.textPrimary),
          ),
        );
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: GoogleFonts.poppins(fontSize: 11, color: AppColors.textSecondary)),
          const SizedBox(height: 2),
          Row(children: [
            btn(Icons.remove, -widget.stepCm, '${width ? 'w' : 'd'}-minus'),
            Expanded(
              child: InkWell(
                key: Key('room-size-${width ? 'w' : 'd'}-value'),
                onTap: () => _type(width),
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('${value.round()} cm',
                        textAlign: TextAlign.center,
                        style: GoogleFonts.poppins(fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
                  ),
                ),
              ),
            ),
            btn(Icons.add, widget.stepCm, '${width ? 'w' : 'd'}-plus'),
          ]),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shapes = widget.shapes;
    return Material(
      color: AppColors.surface,
      elevation: 6,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 6, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              const Icon(Icons.straighten, size: 18, color: AppColors.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text('Room size  ·  ${(_w * _d / 10000).toStringAsFixed(1)} m²',
                    style: GoogleFonts.poppins(fontSize: 13, fontWeight: FontWeight.w600)),
              ),
              IconButton(
                key: const Key('room-size-close'),
                tooltip: 'Done',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.check),
                onPressed: () {
                  if (_pending != null) _schedule(now: true);
                  widget.onClose();
                },
              ),
            ]),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Row(children: [
                _stepper('Width', true),
                const SizedBox(width: 12),
                _stepper('Depth', false),
              ]),
            ),
            if (shapes != null && shapes.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 6, children: [
                for (final s in shapes)
                  ChoiceChip(
                    key: Key('room-shape-$s'),
                    label: Text(s),
                    selected: _shape == s,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) {
                      setState(() {
                        _shape = s;
                        _error = null;
                      });
                      _schedule(now: true);
                    },
                  ),
              ]),
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, right: 8),
                child: Text(_error!, style: GoogleFonts.poppins(fontSize: 12, color: AppColors.error)),
              ),
          ],
        ),
      ),
    );
  }
}

class _SideDialog extends StatefulWidget {
  const _SideDialog({required this.title, required this.initial});
  final String title;
  final int initial;

  @override
  State<_SideDialog> createState() => _SideDialogState();
}

class _SideDialogState extends State<_SideDialog> {
  late final _ctrl = TextEditingController(text: '${widget.initial}');

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: TextField(
          controller: _ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
          decoration: InputDecoration(suffixText: 'cm', helperText: '$kMinRoomSideCm to $kMaxRoomSideCm cm'),
          onSubmitted: (v) => Navigator.pop(context, double.tryParse(v)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, double.tryParse(_ctrl.text)), child: const Text('Apply')),
        ],
      );
}
