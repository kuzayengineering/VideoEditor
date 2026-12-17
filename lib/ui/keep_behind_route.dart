import 'package:flutter/material.dart';

/// A full-screen page that leaves the page below it in place underneath
/// (just covered), instead of taking it away.
///
/// Used for pages opened over the editor: taking the editor away removes
/// its Android video preview, which makes Flutter switch its drawing
/// surface, and on some phones (PowerVR graphics, e.g. Pixel 10) that
/// switch can wait on the graphics chip long enough for Android to report
/// the app as not responding.
class KeepBehindRoute<T> extends MaterialPageRoute<T> {
  KeepBehindRoute({required super.builder, super.fullscreenDialog});

  @override
  bool get opaque => false;
}
