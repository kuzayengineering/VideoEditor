import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// The app's own preferences (Settings screen), saved on the device.
class AppSettings extends ChangeNotifier {
  AppSettings._();

  static final AppSettings instance = AppSettings._();

  /// Shades of gray only, so the interface never tints how the video's
  /// colours look or nudges colour choices. Off: the usual teal accents.
  bool get neutralColors => _neutralColors;
  bool _neutralColors = false;
  set neutralColors(bool value) {
    if (value == _neutralColors) return;
    _neutralColors = value;
    notifyListeners();
    _save();
  }

  /// How solid a new text starts (0.1–1); 0.8 unless changed.
  double get textOpacity => _textOpacity;
  double _textOpacity = 0.8;
  set textOpacity(double value) {
    final v = value.clamp(0.1, 1.0).toDouble();
    if (v == _textOpacity) return;
    _textOpacity = v;
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _save);
  }

  /// The preview plays small copies of the videos, so dragging the
  /// timeline keeps up (the export uses the originals). On unless changed.
  bool get smoothPreview => _smoothPreview;
  bool _smoothPreview = true;
  set smoothPreview(bool value) {
    if (value == _smoothPreview) return;
    _smoothPreview = value;
    notifyListeners();
    _save();
  }

  /// The folder (e.g. "DCIM/Camera") the video browser last added from; it
  /// opens there next time.
  String get lastVideoFolder => _lastVideoFolder;
  String _lastVideoFolder = '';
  set lastVideoFolder(String value) {
    if (value == _lastVideoFolder) return;
    _lastVideoFolder = value;
    _save();
  }

  /// Each project's timeline zoom (pixels per second), by project id, so
  /// a project opens zoomed as it was left.
  final Map<String, double> _zooms = {};

  double? timelineZoomOf(String projectId) => _zooms[projectId];

  void setTimelineZoom(String projectId, double pixelsPerSecond) {
    if (_zooms[projectId] == pixelsPerSecond) return;
    _zooms[projectId] = pixelsPerSecond;
    // Pinching changes it many times a second: save once it settles.
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _save);
  }

  void forgetProject(String projectId) {
    if (_zooms.remove(projectId) != null) _save();
  }

  Timer? _saveTimer;
  File? _file;

  Future<void> load() async {
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File('${dir.path}${Platform.pathSeparator}settings.json');
      if (await _file!.exists()) {
        final json = jsonDecode(await _file!.readAsString()) as Map;
        _neutralColors = json['neutralColors'] as bool? ?? false;
        _smoothPreview = json['smoothPreview'] as bool? ?? true;
        _lastVideoFolder = json['lastVideoFolder'] as String? ?? '';
        _textOpacity = ((json['textOpacity'] as num?)?.toDouble() ?? 0.8).clamp(
          0.1,
          1.0,
        );
        final zooms = json['timelineZoom'];
        if (zooms is Map) {
          for (final e in zooms.entries) {
            final v = e.value;
            if (e.key is String && v is num) {
              _zooms[e.key as String] = v.toDouble();
            }
          }
        }
      }
    } catch (_) {
      // Defaults.
    }
  }

  Future<void> _save() async {
    final f = _file;
    if (f == null) return;
    try {
      await f.writeAsString(
        jsonEncode({
          'neutralColors': _neutralColors,
          'textOpacity': _textOpacity,
          'smoothPreview': _smoothPreview,
          'lastVideoFolder': _lastVideoFolder,
          'timelineZoom': _zooms,
        }),
      );
    } catch (_) {}
  }
}
