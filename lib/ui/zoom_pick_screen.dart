import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../model/project.dart';
import 'preview_view.dart';

/// Choose where the custom zoom ends up: a box with the video's own shape
/// over the clip's last frame. Drag inside to move it, drag a corner (or
/// pinch) to change how far it zooms.
class ZoomPickScreen extends StatefulWidget {
  const ZoomPickScreen({
    super.key,
    required this.project,
    required this.placement,
    required this.frame,
    required this.initial,
  });

  final Project project;

  /// The clip that zooms in.
  final ClipPlacement placement;

  /// A picture of its last frame, or null.
  final File? frame;
  final ZoomSpec initial;

  @override
  State<ZoomPickScreen> createState() => _ZoomPickScreenState();
}

class _ZoomPickScreenState extends State<ZoomPickScreen> {
  late ZoomSpec _zoom = widget.initial.normalized();

  /// The corner being dragged (0 top left, 1 top right, 2 bottom left,
  /// 3 bottom right), or null when moving / pinching.
  int? _corner;
  ZoomSpec? _atStart;
  Offset _startFocal = Offset.zero;

  int? _cornerAt(Offset p, Size s) {
    final r = _rectOn(s);
    final corners = [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight];
    for (var i = 0; i < 4; i++) {
      if ((corners[i] - p).distance < 32) return i;
    }
    return null;
  }

  Rect _rectOn(Size s) => Rect.fromLTWH(
    _zoom.left * s.width,
    _zoom.top * s.height,
    _zoom.size * s.width,
    _zoom.size * s.height,
  );

  void _update(ScaleUpdateDetails d, Size s) {
    final start = _atStart ?? _zoom;
    final corner = _corner;
    if (corner != null && d.pointerCount == 1) {
      // Resize from the opposite corner, keeping the shape.
      final r = _rectOn(s);
      final fixed = switch (corner) {
        0 => r.bottomRight,
        1 => r.bottomLeft,
        2 => r.topRight,
        _ => r.topLeft,
      };
      final p = d.localFocalPoint;
      final w = (p.dx - fixed.dx).abs() / s.width;
      final h = (p.dy - fixed.dy).abs() / s.height;
      var size = math.max(w, h).clamp(ZoomSpec.minSize, 1.0);
      final fx = fixed.dx / s.width, fy = fixed.dy / s.height;
      final left = corner == 0 || corner == 2 ? fx - size : fx;
      final top = corner == 0 || corner == 1 ? fy - size : fy;
      // Not past the picture's edges.
      if (left < 0 || top < 0 || left + size > 1 || top + size > 1) {
        size = math.min(size, corner == 0 || corner == 2 ? fx : 1 - fx);
        size = math.min(size, corner == 0 || corner == 1 ? fy : 1 - fy);
      }
      setState(() {
        _zoom = _zoom
            .copyWith(
              left: corner == 0 || corner == 2 ? fx - size : fx,
              top: corner == 0 || corner == 1 ? fy - size : fy,
              size: size,
            )
            .normalized();
      });
      return;
    }
    // Move with the finger (and pinch to zoom more or less), from where
    // the gesture started.
    final size = (start.size / d.scale).clamp(ZoomSpec.minSize, 1.0);
    final moved = d.localFocalPoint - _startFocal;
    final cx = start.left + start.size / 2 + moved.dx / s.width;
    final cy = start.top + start.size / 2 + moved.dy / s.height;
    setState(() {
      _zoom = start
          .copyWith(left: cx - size / 2, top: cy - size / 2, size: size)
          .normalized();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final frame = widget.frame;
    final picture = frame == null
        ? const ColoredBox(color: Color(0xFF2A2A2A))
        : Image.file(frame, fit: BoxFit.fill, gaplessPlayback: true);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: const Text('Zoom'),
        actions: [
          TextButton(
            onPressed: () => setState(
              () =>
                  _zoom = const ZoomSpec().copyWith(matchNext: _zoom.matchNext),
            ),
            child: const Text('Reset'),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton(
              onPressed: () => Navigator.pop(context, _zoom),
              child: const Text('Apply'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Center(
                  child: AspectRatio(
                    aspectRatio: widget.project.canvas.value,
                    child: LayoutBuilder(
                      builder: (context, box) {
                        final size = box.biggest;
                        return GestureDetector(
                          onScaleStart: (d) {
                            _corner = d.pointerCount == 1
                                ? _cornerAt(d.localFocalPoint, size)
                                : null;
                            _atStart = _zoom;
                            _startFocal = d.localFocalPoint;
                          },
                          onScaleUpdate: (d) => _update(d, size),
                          onScaleEnd: (_) {
                            _corner = null;
                            _atStart = null;
                          },
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              ClipRect(
                                child: LookStill(
                                  project: widget.project,
                                  placement: widget.placement,
                                  picture: picture,
                                ),
                              ),
                              CustomPaint(
                                painter: _ZoomPainter(
                                  _rectOn(size),
                                  theme.colorScheme.primary,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
              child: Text(
                'The clip zooms in to the box (${(1 / _zoom.size).toStringAsFixed(1)}×). '
                'Drag it to move it; drag a corner or pinch to zoom more or less.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: Colors.white70,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ZoomPainter extends CustomPainter {
  _ZoomPainter(this.rect, this.color);

  final Rect rect;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(Offset.zero & size),
        Path()..addRect(rect),
      ),
      Paint()..color = Colors.black.withValues(alpha: 0.6),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    final corner = Paint()
      ..color = color
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    const len = 18.0;
    for (final (p, dx, dy) in [
      (rect.topLeft, 1.0, 1.0),
      (rect.topRight, -1.0, 1.0),
      (rect.bottomLeft, 1.0, -1.0),
      (rect.bottomRight, -1.0, -1.0),
    ]) {
      canvas.drawLine(p, p + Offset(dx * len, 0), corner);
      canvas.drawLine(p, p + Offset(0, dy * len), corner);
    }
  }

  @override
  bool shouldRepaint(_ZoomPainter old) =>
      old.rect != rect || old.color != color;
}
