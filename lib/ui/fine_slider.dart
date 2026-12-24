import 'dart:async';

import 'package:flutter/material.dart';

/// A slider with − and + buttons for fine tuning: each tap moves it by one
/// on a 0–100 scale (the value × 100), and holding a button keeps it going.
/// The number shows on the right.
///
/// [onChanged] is called for every change and [onChangeEnd] once the drag,
/// tap or hold is over (so each tap is one undo step).
class FineSlider extends StatefulWidget {
  const FineSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.onChangeEnd,
    this.min = 0,
    this.max = 1,
    this.snap,
  });

  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;

  /// Adjusts a dragged value (such as snapping to the middle); taps on the
  /// buttons aren't snapped.
  final double Function(double)? snap;

  @override
  State<FineSlider> createState() => _FineSliderState();
}

class _FineSliderState extends State<FineSlider> {
  static const _step = 0.01;
  Timer? _repeat;
  late double _value = widget.value;

  @override
  void didUpdateWidget(FineSlider old) {
    super.didUpdateWidget(old);
    if (_repeat == null) _value = widget.value;
  }

  @override
  void dispose() {
    _repeat?.cancel();
    super.dispose();
  }

  double _clamp(double v) => v.clamp(widget.min, widget.max).toDouble();

  /// One step (−1 or +1); false at the end of the range.
  bool _nudge(int direction) {
    // Whole steps, so taps land on round numbers.
    final next = _clamp(((_value / _step).round() + direction) * _step);
    if ((next - _value).abs() < 1e-9) return false;
    _value = next;
    widget.onChanged(next);
    return true;
  }

  void _tap(int direction) {
    if (_nudge(direction)) widget.onChangeEnd?.call(_value);
  }

  void _holdStart(int direction) {
    _repeat?.cancel();
    var ticks = 0;
    _repeat = Timer.periodic(const Duration(milliseconds: 80), (t) {
      ticks++;
      // Faster the longer it's held.
      final steps = ticks > 25 ? 3 : 1;
      for (var i = 0; i < steps; i++) {
        if (!_nudge(direction)) {
          _holdEnd();
          return;
        }
      }
    });
  }

  void _holdEnd() {
    if (_repeat == null) return;
    _repeat?.cancel();
    _repeat = null;
    widget.onChangeEnd?.call(_value);
  }

  Widget _button(IconData icon, int direction) {
    final enabled = direction < 0
        ? widget.value > widget.min + 1e-9
        : widget.value < widget.max - 1e-9;
    return GestureDetector(
      onLongPressStart: enabled ? (_) => _holdStart(direction) : null,
      onLongPressEnd: (_) => _holdEnd(),
      onLongPressCancel: _holdEnd,
      child: IconButton(
        visualDensity: VisualDensity.compact,
        icon: Icon(icon, size: 20),
        onPressed: enabled ? () => _tap(direction) : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = (widget.value * 100).round();
    return Row(
      children: [
        _button(Icons.remove, -1),
        Expanded(
          child: Slider(
            min: widget.min,
            max: widget.max,
            value: _clamp(widget.value),
            onChanged: (v) {
              final s = widget.snap?.call(v) ?? v;
              _value = s;
              widget.onChanged(s);
            },
            onChangeEnd: widget.onChangeEnd,
          ),
        ),
        _button(Icons.add, 1),
        SizedBox(
          width: 36,
          child: Text(
            '$shown',
            textAlign: TextAlign.end,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ),
      ],
    );
  }
}
