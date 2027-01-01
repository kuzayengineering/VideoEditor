import 'dart:math' as math;

import 'audio_fx.dart';
import 'color_grade.dart';
import 'face_lock.dart';
import 'markers.dart';
import 'media_info.dart';
import 'text_spec.dart';

export 'audio_fx.dart';
export 'color_grade.dart';
export 'face_lock.dart';
export 'markers.dart';
export 'media_info.dart';
export 'text_spec.dart';

/// What a clip holds.
enum ClipKind { video, audio, text }

/// Part of the picture to keep, as fractions of the (rotated) frame:
/// 0,0 is the top-left corner and 1,1 the bottom-right.
class CropRect {
  const CropRect(this.left, this.top, this.right, this.bottom);

  static const full = CropRect(0, 0, 1, 1);

  final double left;
  final double top;
  final double right;
  final double bottom;

  double get width => right - left;
  double get height => bottom - top;
  bool get isFull =>
      left <= 0.0005 && top <= 0.0005 && right >= 0.9995 && bottom >= 0.9995;

  /// Keeps the rectangle inside the frame and at least 5 % in each direction.
  CropRect normalized() {
    const minSize = 0.05;
    final l = left.clamp(0.0, 1.0 - minSize);
    final t = top.clamp(0.0, 1.0 - minSize);
    final r = right.clamp(l + minSize, 1.0);
    final b = bottom.clamp(t + minSize, 1.0);
    return CropRect(l, t, r, b);
  }

  @override
  bool operator ==(Object other) =>
      other is CropRect &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  List<double> toJson() => [left, top, right, bottom];

  factory CropRect.fromJson(Object? json) {
    if (json is! List || json.length != 4) return full;
    final v = [for (final x in json) (x as num).toDouble()];
    return CropRect(v[0], v[1], v[2], v[3]).normalized();
  }
}

/// A reversed copy of part of a source file, made when "Reverse" is turned on
/// (a video can't be decoded backwards on the fly, so a copy is prepared).
class ReverseProxy {
  const ReverseProxy(this.path, this.sourceInUs, this.sourceOutUs);

  final String path;

  /// The part of the original that the copy covers.
  final int sourceInUs;
  final int sourceOutUs;

  bool covers(int inUs, int outUs) =>
      inUs >= sourceInUs - 1000 && outUs <= sourceOutUs + 1000;

  /// Where original moment [sourceUs] is found inside the reversed copy.
  int proxyTimeOf(int sourceUs) => sourceOutUs - sourceUs;

  Map<String, Object?> toJson() => {
    'path': path,
    'inUs': sourceInUs,
    'outUs': sourceOutUs,
  };

  static ReverseProxy? fromJson(Object? json) {
    if (json is! Map) return null;
    return ReverseProxy(
      json['path'] as String,
      (json['inUs'] as num).toInt(),
      (json['outUs'] as num).toInt(),
    );
  }
}

/// How one clip changes into the next.
/// The groups the transition picker shows as tabs.
enum TransitionGroup {
  basic('Basic'),
  slide('Slide'),
  wipe('Wipe'),
  shape('Shape'),
  threeD('3D'),
  light('Light'),
  warp('Warp'),
  glitch('Glitch');

  const TransitionGroup(this.label);
  final String label;
}

/// How one clip changes into the next.
///
/// [ffmpegName] is FFmpeg's name for it (the xfade filter, Windows); [code]
/// picks the same picture on Android (TransitionBlender.kt draws it with the
/// same maths). "Through black/white" are done differently on both: each
/// clip fades to the colour and back, so the middle is a solid colour.
enum TransitionKind {
  fade('Crossfade', 'fade', 1, TransitionGroup.basic),
  fadeBlack('Through black', 'fadeblack', 0, TransitionGroup.basic),
  fadeWhite('Through white', 'fadewhite', 0, TransitionGroup.basic),
  dissolve('Dissolve', 'dissolve', 2, TransitionGroup.basic),
  pixelize('Pixelate', 'pixelize', 3, TransitionGroup.basic),
  zoom('Zoom in', 'zoomin', 4, TransitionGroup.basic),

  /// A punch-in: the outgoing clip zooms in to a chosen part of the picture
  /// (over as long as the user likes) and the next clip starts there. No
  /// overlap: the clips meet at a plain cut. See [ZoomSpec].
  zoomCut('Custom zoom', 'fade', 200, TransitionGroup.basic),

  slideLeft('Slide left', 'slideleft', 10, TransitionGroup.slide),
  slideRight('Slide right', 'slideright', 11, TransitionGroup.slide),
  slideUp('Slide up', 'slideup', 12, TransitionGroup.slide),
  slideDown('Slide down', 'slidedown', 13, TransitionGroup.slide),
  coverLeft('Cover left', 'coverleft', 14, TransitionGroup.slide),
  coverRight('Cover right', 'coverright', 15, TransitionGroup.slide),
  coverUp('Cover up', 'coverup', 16, TransitionGroup.slide),
  coverDown('Cover down', 'coverdown', 17, TransitionGroup.slide),
  revealLeft('Reveal left', 'revealleft', 18, TransitionGroup.slide),
  revealRight('Reveal right', 'revealright', 19, TransitionGroup.slide),
  revealUp('Reveal up', 'revealup', 20, TransitionGroup.slide),
  revealDown('Reveal down', 'revealdown', 21, TransitionGroup.slide),

  wipeLeft('Wipe left', 'wipeleft', 30, TransitionGroup.wipe),
  wipeRight('Wipe right', 'wiperight', 31, TransitionGroup.wipe),
  wipeUp('Wipe up', 'wipeup', 32, TransitionGroup.wipe),
  wipeDown('Wipe down', 'wipedown', 33, TransitionGroup.wipe),
  softLeft('Soft wipe left', 'smoothleft', 34, TransitionGroup.wipe),
  softRight('Soft wipe right', 'smoothright', 35, TransitionGroup.wipe),
  softUp('Soft wipe up', 'smoothup', 36, TransitionGroup.wipe),
  softDown('Soft wipe down', 'smoothdown', 37, TransitionGroup.wipe),
  cornerTopLeft('Corner ↖', 'wipetl', 38, TransitionGroup.wipe),
  cornerTopRight('Corner ↗', 'wipetr', 39, TransitionGroup.wipe),
  cornerBottomLeft('Corner ↙', 'wipebl', 40, TransitionGroup.wipe),
  cornerBottomRight('Corner ↘', 'wipebr', 41, TransitionGroup.wipe),
  clock('Clock', 'radial', 42, TransitionGroup.wipe),

  circleOpen('Circle open', 'circleopen', 50, TransitionGroup.shape),
  circleClose('Circle close', 'circleclose', 51, TransitionGroup.shape),
  iris('Iris', 'circlecrop', 52, TransitionGroup.shape),
  box('Box', 'rectcrop', 53, TransitionGroup.shape),
  doorsOpen('Doors open', 'vertopen', 54, TransitionGroup.shape),
  doorsClose('Doors close', 'vertclose', 55, TransitionGroup.shape),
  splitOpen('Split open', 'horzopen', 56, TransitionGroup.shape),
  splitClose('Split close', 'horzclose', 57, TransitionGroup.shape),

  // gl-transitions begin (made by tool/gen_gl_transitions.py)
  glFadeGrayscale('Fade to gray', 'fade', 100, TransitionGroup.basic, gl: true),
  glColorPhase('Color phase', 'fade', 101, TransitionGroup.basic, gl: true),
  glPerlinDissolve(
    'Soft dissolve',
    'dissolve',
    102,
    TransitionGroup.basic,
    gl: true,
  ),
  glMorph('Morph', 'fade', 103, TransitionGroup.basic, gl: true),
  glDefocusBlur('Blur', 'fade', 104, TransitionGroup.basic, gl: true),
  glCrossZoom('Cross zoom', 'zoomin', 105, TransitionGroup.basic, gl: true),
  glSimpleZoomOut('Zoom out', 'fade', 106, TransitionGroup.basic, gl: true),
  glZoomInOut('Zoom in-out', 'zoomin', 107, TransitionGroup.basic, gl: true),
  glDreamy('Dreamy', 'fade', 108, TransitionGroup.basic, gl: true),
  glWhipPan('Whip pan', 'slideleft', 109, TransitionGroup.slide, gl: true),
  glDirectionalScaled(
    'Push zoom',
    'slideleft',
    110,
    TransitionGroup.slide,
    gl: true,
  ),
  glStretchSlide('Stretch', 'slideleft', 111, TransitionGroup.slide, gl: true),
  glBounce('Bounce', 'slidedown', 112, TransitionGroup.slide, gl: true),
  glSplitSlideInOutHorizontal(
    'Split slide',
    'horzopen',
    113,
    TransitionGroup.slide,
    gl: true,
  ),
  glComb('Comb', 'slideleft', 114, TransitionGroup.slide, gl: true),
  glCardSwipe('Card swipe', 'slideleft', 115, TransitionGroup.slide, gl: true),
  glParallaxPush('Parallax', 'slideleft', 116, TransitionGroup.slide, gl: true),
  glLensPush('Lens push', 'slideleft', 117, TransitionGroup.slide, gl: true),
  glWindowBlinds('Blinds', 'fade', 118, TransitionGroup.wipe, gl: true),
  glSquaresWipe('Squares', 'wipeleft', 119, TransitionGroup.wipe, gl: true),
  glBandWipe('Bands', 'wipeleft', 120, TransitionGroup.wipe, gl: true),
  glCurvedWipe('Curved', 'wipeleft', 121, TransitionGroup.wipe, gl: true),
  glBrushWipe('Brush', 'wipeleft', 122, TransitionGroup.wipe, gl: true),
  glWedgeWipe('Wedge', 'radial', 123, TransitionGroup.wipe, gl: true),
  glRandomSquares(
    'Random squares',
    'dissolve',
    124,
    TransitionGroup.wipe,
    gl: true,
  ),
  glWaveWipe('Wave', 'wipeleft', 125, TransitionGroup.wipe, gl: true),
  glInkBleed('Ink', 'fade', 126, TransitionGroup.wipe, gl: true),
  glSplatterWipe('Splatter', 'fade', 127, TransitionGroup.wipe, gl: true),
  glSpiralBlockWipe(
    'Spiral blocks',
    'wipeleft',
    128,
    TransitionGroup.wipe,
    gl: true,
  ),
  glHeartWipe('Heart', 'circleopen', 129, TransitionGroup.shape, gl: true),
  glStarWipe('Star', 'circleopen', 130, TransitionGroup.shape, gl: true),
  glDiamondWipe('Diamond', 'circleopen', 131, TransitionGroup.shape, gl: true),
  glKeyholeWipe('Keyhole', 'circleopen', 132, TransitionGroup.shape, gl: true),
  glApertureWipe(
    'Aperture',
    'circleopen',
    133,
    TransitionGroup.shape,
    gl: true,
  ),
  glPlusWipe('Plus', 'circleopen', 134, TransitionGroup.shape, gl: true),
  glFlowerWipe('Flower', 'circleopen', 135, TransitionGroup.shape, gl: true),
  glPinwheel('Pinwheel', 'radial', 136, TransitionGroup.shape, gl: true),
  glArrowWipe('Arrow', 'wipeleft', 137, TransitionGroup.shape, gl: true),
  glHexagonalize('Hexagons', 'pixelize', 138, TransitionGroup.shape, gl: true),
  glZoomInCircles(
    'Circles',
    'circleopen',
    139,
    TransitionGroup.shape,
    gl: true,
  ),
  glPolkaDotsCurtain(
    'Polka dots',
    'dissolve',
    140,
    TransitionGroup.shape,
    gl: true,
  ),
  glCube('Cube', 'slideleft', 141, TransitionGroup.threeD, gl: true),
  glDoorway('Doorway', 'vertopen', 142, TransitionGroup.threeD, gl: true),
  glBookFlip('Page flip', 'slideleft', 143, TransitionGroup.threeD, gl: true),
  glSwap('Swap', 'slideleft', 144, TransitionGroup.threeD, gl: true),
  glTumble('Tumble', 'fade', 145, TransitionGroup.threeD, gl: true),
  glCurtains('Curtains', 'vertopen', 146, TransitionGroup.threeD, gl: true),
  glGridFlip('Grid flip', 'fade', 147, TransitionGroup.threeD, gl: true),
  glSphere('Sphere', 'fade', 148, TransitionGroup.threeD, gl: true),
  glAccordion('Accordion', 'slideleft', 149, TransitionGroup.threeD, gl: true),
  glPrisms('Prisms', 'fade', 150, TransitionGroup.threeD, gl: true),
  glSimpleFlip('Flip', 'fade', 151, TransitionGroup.threeD, gl: true),
  glFallOver('Fall over', 'slidedown', 152, TransitionGroup.threeD, gl: true),
  glGallery('Gallery', 'slideleft', 153, TransitionGroup.threeD, gl: true),
  glFilmBurn('Film burn', 'fadewhite', 154, TransitionGroup.light, gl: true),
  glOverexposure(
    'Overexposure',
    'fadewhite',
    155,
    TransitionGroup.light,
    gl: true,
  ),
  glFlashFade('Flash', 'fadewhite', 156, TransitionGroup.light, gl: true),
  glLensFlare('Lens flare', 'fadewhite', 157, TransitionGroup.light, gl: true),
  glLightRays('Light rays', 'fadewhite', 158, TransitionGroup.light, gl: true),
  glBloomDissolve('Glow', 'fadewhite', 159, TransitionGroup.light, gl: true),
  glLightStreaks(
    'Light streaks',
    'fadewhite',
    160,
    TransitionGroup.light,
    gl: true,
  ),
  glLightWipe('Light wipe', 'wipeleft', 161, TransitionGroup.light, gl: true),
  glBurnThrough('Burn', 'fade', 162, TransitionGroup.light, gl: true),
  glFlameWipe('Flame', 'wipeleft', 163, TransitionGroup.light, gl: true),
  glGlintDissolve('Glints', 'fade', 164, TransitionGroup.light, gl: true),
  glBokehDissolve('Bokeh', 'fade', 165, TransitionGroup.light, gl: true),
  glWarpSpeed('Warp speed', 'zoomin', 166, TransitionGroup.light, gl: true),
  glRipple('Ripple', 'fade', 167, TransitionGroup.warp, gl: true),
  glWaterDrop('Water drop', 'fade', 168, TransitionGroup.warp, gl: true),
  glSwirl('Swirl', 'fade', 169, TransitionGroup.warp, gl: true),
  glKaleidoscope('Kaleidoscope', 'fade', 170, TransitionGroup.warp, gl: true),
  glFlyEye('Fly eye', 'fade', 171, TransitionGroup.warp, gl: true),
  glFisheye('Fisheye', 'fade', 172, TransitionGroup.warp, gl: true),
  glCrossWarp('Cross warp', 'fade', 173, TransitionGroup.warp, gl: true),
  glDirectionalWarp(
    'Warp wipe',
    'wipeleft',
    174,
    TransitionGroup.warp,
    gl: true,
  ),
  glButterflyWaveScrawler('Wavy', 'fade', 175, TransitionGroup.warp, gl: true),
  glTunnel('Tunnel', 'zoomin', 176, TransitionGroup.warp, gl: true),
  glRevolve('Revolve', 'fade', 177, TransitionGroup.warp, gl: true),
  glGravityLens('Black hole', 'fade', 178, TransitionGroup.warp, gl: true),
  glHeatHaze('Heat haze', 'fade', 179, TransitionGroup.warp, gl: true),
  glDreamyZoom('Dreamy zoom', 'zoomin', 180, TransitionGroup.warp, gl: true),
  glGlitchMemories('Glitch', 'fade', 181, TransitionGroup.glitch, gl: true),
  glGlitchDisplace('Displace', 'fade', 182, TransitionGroup.glitch, gl: true),
  glGlitchFlicker('Flicker', 'fade', 183, TransitionGroup.glitch, gl: true),
  glVhsTracking('VHS', 'fade', 184, TransitionGroup.glitch, gl: true),
  glTvLostSignal('Lost signal', 'fade', 185, TransitionGroup.glitch, gl: true),
  glTvStatic('Static', 'fade', 186, TransitionGroup.glitch, gl: true),
  glTvTurnOff('TV off', 'fadeblack', 187, TransitionGroup.glitch, gl: true),
  glStripDatamoshGlitch(
    'Datamosh',
    'fade',
    188,
    TransitionGroup.glitch,
    gl: true,
  ),
  glCameraShake('Shake', 'fade', 189, TransitionGroup.glitch, gl: true),
  glHologram('Hologram', 'fade', 190, TransitionGroup.glitch, gl: true),
  glHorizontalHold('Rolling', 'fade', 191, TransitionGroup.glitch, gl: true),
  glPixelStretch(
    'Pixel stretch',
    'fade',
    192,
    TransitionGroup.glitch,
    gl: true,
  ),
  glDoomMelt('Melt', 'fade', 193, TransitionGroup.glitch, gl: true),
  glEyeBlink('Eye blink', 'fadeblack', 194, TransitionGroup.basic, gl: true);

  // gl-transitions end

  const TransitionKind(
    this.label,
    this.ffmpegName,
    this.code,
    this.group, {
    this.gl = false,
  });
  final String label;

  /// FFmpeg's name for it (the xfade filter).
  final String ffmpegName;

  /// Android's number for it (0: a dip through a colour, not a blend).
  final int code;
  final TransitionGroup group;

  /// One of the gl-transitions collection (MIT licence): drawn by its own
  /// shader on Android, with a picture strip for the picker; on Windows the
  /// export uses [ffmpegName], the closest built-in FFmpeg transition.
  final bool gl;

  /// The gl-transitions name (its picker strip is `assets/transitions/NAME.webp`).
  String get glName => name.substring(2);

  /// Each clip fades to a solid colour and back, instead of the two clips
  /// being mixed.
  bool get isDip => code == 0;

  /// The custom zoom (see [ZoomSpec]): not a mix of two clips.
  bool get isZoomCut => this == TransitionKind.zoomCut;

  /// Usable before the first clip or after the last (fades from or to a
  /// colour).
  bool get suitsEnds => isDip;

  /// The solid colour a dip passes through (ARGB).
  int get dipColor =>
      this == TransitionKind.fadeWhite ? 0xFFFFFFFF : 0xFF000000;
}

/// Where the custom zoom ends up: a part of the picture with the canvas's
/// own shape. [left] and [top] are fractions of the canvas, [size] the
/// part's width (and height) as a fraction of the canvas's: 0.5 is a 2×
/// zoom. With [matchNext] the next clip plays zoomed in the same way all
/// through; otherwise it starts at full size.
class ZoomSpec {
  const ZoomSpec({
    this.left = 0.25,
    this.top = 0.25,
    this.size = 0.5,
    this.matchNext = true,
  });

  final double left;
  final double top;
  final double size;
  final bool matchNext;

  static const full = ZoomSpec(left: 0, top: 0, size: 1, matchNext: false);

  /// The tightest zoom allowed (10×).
  static const minSize = 0.1;

  bool get isFull => size >= 0.9995;

  /// Kept inside the canvas.
  ZoomSpec normalized() {
    final s = size.clamp(minSize, 1.0);
    return ZoomSpec(
      left: left.clamp(0.0, 1.0 - s),
      top: top.clamp(0.0, 1.0 - s),
      size: s,
      matchNext: matchNext,
    );
  }

  ZoomSpec copyWith({
    double? left,
    double? top,
    double? size,
    bool? matchNext,
  }) => ZoomSpec(
    left: left ?? this.left,
    top: top ?? this.top,
    size: size ?? this.size,
    matchNext: matchNext ?? this.matchNext,
  );

  /// Part of the way ([t], 0–1) from [a] to [b].
  static ZoomSpec lerp(ZoomSpec a, ZoomSpec b, double t) => ZoomSpec(
    left: a.left + (b.left - a.left) * t,
    top: a.top + (b.top - a.top) * t,
    size: a.size + (b.size - a.size) * t,
    matchNext: b.matchNext,
  );

  @override
  bool operator ==(Object other) =>
      other is ZoomSpec &&
      other.left == left &&
      other.top == top &&
      other.size == size &&
      other.matchNext == matchNext;

  @override
  int get hashCode => Object.hash(left, top, size, matchNext);

  Map<String, Object?> toJson() => {
    'left': left,
    'top': top,
    'size': size,
    'matchNext': matchNext,
  };

  static ZoomSpec? fromJson(Object? json) {
    if (json is! Map) return null;
    double d(String k, double v) => (json[k] as num?)?.toDouble() ?? v;
    return ZoomSpec(
      left: d('left', 0.25),
      top: d('top', 0.25),
      size: d('size', 0.5),
      matchNext: json['matchNext'] as bool? ?? true,
    ).normalized();
  }
}

/// A transition into the next clip. Clips overlap by [durationUs] while it
/// plays, so the video gets that much shorter (as in most phone editors).
/// The custom zoom ([TransitionKind.zoomCut]) is different: no overlap, and
/// [durationUs] is how long the zoom in takes (up to the whole clip).
/// Before the first clip and after the last, a transition is a fade from or
/// to a colour (see [Project.opening]).
class TransitionSpec {
  const TransitionSpec(this.kind, {this.durationUs = 500000, this.zoom});

  final TransitionKind kind;
  final int durationUs;

  /// Where the custom zoom ends up (only for [TransitionKind.zoomCut]).
  final ZoomSpec? zoom;

  static const maxUs = 3000000;

  /// The custom zoom's target, or the default one.
  ZoomSpec get zoomOrDefault => zoom ?? const ZoomSpec();

  TransitionSpec copyWith({
    TransitionKind? kind,
    int? durationUs,
    ZoomSpec? zoom,
  }) => TransitionSpec(
    kind ?? this.kind,
    durationUs: durationUs ?? this.durationUs,
    zoom: zoom ?? this.zoom,
  );

  @override
  bool operator ==(Object other) =>
      other is TransitionSpec &&
      other.kind == kind &&
      other.durationUs == durationUs &&
      other.zoom == zoom;

  @override
  int get hashCode => Object.hash(kind, durationUs, zoom);

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'durationUs': durationUs,
    if (zoom != null) 'zoom': zoom!.toJson(),
  };

  static TransitionSpec? fromJson(Object? json) {
    if (json is! Map) return null;
    final kind = TransitionKind.values.asNameMap()[json['kind']];
    if (kind == null) return null;
    return TransitionSpec(
      kind,
      durationUs: (json['durationUs'] as num?)?.toInt() ?? 500000,
      zoom: ZoomSpec.fromJson(json['zoom']),
    );
  }
}

/// Where a picture-in-picture video sits on the canvas.
/// How a picture-in-picture clip mixes with the picture below it.
/// Screen and Add suit effects on a black background (fire, sparks, light
/// leaks): black disappears. Multiply suits ones on white (dust, scratches).
enum PipBlend {
  normal('Normal', 'Covers what is below'),
  screen('Screen', 'Brightens: black disappears (fire, light leaks)'),
  add('Add', 'Adds light: stronger glow than Screen'),
  multiply('Multiply', 'Darkens: white disappears (dust, scratches)'),
  lighten('Lighten', 'Keeps the brighter of the two'),
  darken('Darken', 'Keeps the darker of the two');

  const PipBlend(this.label, this.description);
  final String label;
  final String description;

  /// The picture's colour that leaves the one below unchanged.
  bool get neutralIsWhite => this == multiply || this == darken;
}

/// A new eye (iris) colour.
class EyeColor {
  const EyeColor({this.color = 0, this.strength = 0.7, this.brighten = 0});

  /// ARGB; 0: keep the eyes' own color.
  final int color;
  final double strength;

  /// 0–1: brighter eyes overall (whites and iris), color kept.
  final double brighten;

  bool get isActive => (color != 0 && strength > 0) || brighten > 0;

  EyeColor copyWith({int? color, double? strength, double? brighten}) =>
      EyeColor(
        color: color ?? this.color,
        strength: strength ?? this.strength,
        brighten: brighten ?? this.brighten,
      );

  @override
  bool operator ==(Object other) =>
      other is EyeColor &&
      other.color == color &&
      other.strength == strength &&
      other.brighten == brighten;

  @override
  int get hashCode => Object.hash(color, strength, brighten);

  Map<String, Object?> toJson() => {
    'color': color,
    'strength': strength,
    if (brighten > 0) 'brighten': brighten,
  };

  static EyeColor? fromJson(Object? json) {
    if (json is! Map) return null;
    return EyeColor(
      color: (json['color'] as num?)?.toInt() ?? 0,
      strength: ((json['strength'] as num?)?.toDouble() ?? 0.7).clamp(0.0, 1.0),
      brighten: ((json['brighten'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
    );
  }
}

/// The fabric of an [Outfit].
enum OutfitPattern {
  solid('Plain'),
  plaid('Plaid'),
  stripes('Stripes');

  const OutfitPattern(this.label);
  final String label;
}

/// Tight-fitting clothes painted on bare skin (each colour 0: none).
class Outfit {
  const Outfit({
    this.shirt = 0,
    this.gloves = 0,
    this.socks = 0,
    this.stockings = 0,
    this.sleeves = 2,
    this.stockingTop = 0.35,
    this.sheer = 0,
    this.pattern = OutfitPattern.solid,
  });

  /// Plain, plaid or striped fabric.
  final OutfitPattern pattern;

  final int shirt;
  final int gloves;
  final int socks;
  final int stockings;

  /// Shirt sleeves: 0 none, 1 short, 2 long.
  final int sleeves;

  /// Where stockings end, as a share of the thigh from the hip (small:
  /// higher).
  final double stockingTop;

  /// 0 solid … 0.9 sheer (skin shows through).
  final double sheer;

  bool get isActive =>
      shirt != 0 || gloves != 0 || socks != 0 || stockings != 0;

  /// In the order the phone's effect takes them.
  List<int> get colors => [shirt, gloves, socks, stockings];

  Outfit copyWith({
    int? shirt,
    int? gloves,
    int? socks,
    int? stockings,
    int? sleeves,
    double? stockingTop,
    double? sheer,
    OutfitPattern? pattern,
  }) => Outfit(
    shirt: shirt ?? this.shirt,
    gloves: gloves ?? this.gloves,
    socks: socks ?? this.socks,
    stockings: stockings ?? this.stockings,
    sleeves: sleeves ?? this.sleeves,
    stockingTop: stockingTop ?? this.stockingTop,
    sheer: sheer ?? this.sheer,
    pattern: pattern ?? this.pattern,
  );

  @override
  bool operator ==(Object other) =>
      other is Outfit &&
      other.shirt == shirt &&
      other.gloves == gloves &&
      other.socks == socks &&
      other.stockings == stockings &&
      other.sleeves == sleeves &&
      other.stockingTop == stockingTop &&
      other.sheer == sheer &&
      other.pattern == pattern;

  @override
  int get hashCode => Object.hash(
    shirt,
    gloves,
    socks,
    stockings,
    sleeves,
    stockingTop,
    sheer,
    pattern,
  );

  Map<String, Object?> toJson() => {
    if (shirt != 0) 'shirt': shirt,
    if (gloves != 0) 'gloves': gloves,
    if (socks != 0) 'socks': socks,
    if (stockings != 0) 'stockings': stockings,
    'sleeves': sleeves,
    'stockingTop': stockingTop,
    'sheer': sheer,
    if (pattern != OutfitPattern.solid) 'pattern': pattern.name,
  };

  static Outfit? fromJson(Object? json) {
    if (json is! Map) return null;
    int c(String k) => (json[k] as num?)?.toInt() ?? 0;
    return Outfit(
      shirt: c('shirt'),
      gloves: c('gloves'),
      socks: c('socks'),
      stockings: c('stockings'),
      sleeves: ((json['sleeves'] as num?)?.toInt() ?? 2).clamp(0, 2),
      stockingTop: ((json['stockingTop'] as num?)?.toDouble() ?? 0.35).clamp(
        0.0,
        1.0,
      ),
      sheer: ((json['sheer'] as num?)?.toDouble() ?? 0).clamp(0.0, 0.9),
      pattern:
          OutfitPattern.values.asNameMap()[json['pattern']] ??
          OutfitPattern.solid,
    );
  }
}

/// New colours for parts of the people in a clip (0: left as filmed).
class PartColors {
  const PartColors({
    this.hair = 0,
    this.skin = 0,
    this.clothes = 0,
    this.strength = 0.8,
  });

  final int hair;
  final int skin;
  final int clothes;

  /// How much of the new colour (0–1).
  final double strength;

  bool get isActive => (hair != 0 || skin != 0 || clothes != 0) && strength > 0;

  /// In the order the phone's effect takes them.
  List<int> get colors => [hair, skin, clothes];

  PartColors copyWith({int? hair, int? skin, int? clothes, double? strength}) =>
      PartColors(
        hair: hair ?? this.hair,
        skin: skin ?? this.skin,
        clothes: clothes ?? this.clothes,
        strength: strength ?? this.strength,
      );

  @override
  bool operator ==(Object other) =>
      other is PartColors &&
      other.hair == hair &&
      other.skin == skin &&
      other.clothes == clothes &&
      other.strength == strength;

  @override
  int get hashCode => Object.hash(hair, skin, clothes, strength);

  Map<String, Object?> toJson() => {
    if (hair != 0) 'hair': hair,
    if (skin != 0) 'skin': skin,
    if (clothes != 0) 'clothes': clothes,
    'strength': strength,
  };

  static PartColors? fromJson(Object? json) {
    if (json is! Map) return null;
    int c(String k) => (json[k] as num?)?.toInt() ?? 0;
    return PartColors(
      hair: c('hair'),
      skin: c('skin'),
      clothes: c('clothes'),
      strength: ((json['strength'] as num?)?.toDouble() ?? 0.8).clamp(0.0, 1.0),
    );
  }
}

class PipLayout {
  const PipLayout({
    this.x = 0.72,
    this.y = 0.3,
    this.size = 0.4,
    this.angle = 0,
    this.blend = PipBlend.normal,
    this.cutout = false,
  });

  /// How it mixes with the picture below.
  final PipBlend blend;

  /// The background behind people is removed (person cutout).
  final bool cutout;

  /// Centre of the picture, as fractions of the canvas (0,0 top left).
  final double x;
  final double y;

  /// Width of the picture as a fraction of the canvas width.
  final double size;

  /// Turned clockwise, in degrees.
  final double angle;

  static const minSize = 0.05;
  static const maxSize = 4.0;

  PipLayout copyWith({
    double? x,
    double? y,
    double? size,
    double? angle,
    PipBlend? blend,
    bool? cutout,
  }) => PipLayout(
    x: (x ?? this.x).clamp(-0.5, 1.5),
    y: (y ?? this.y).clamp(-0.5, 1.5),
    size: (size ?? this.size).clamp(minSize, maxSize),
    angle: angle ?? this.angle,
    blend: blend ?? this.blend,
    cutout: cutout ?? this.cutout,
  );

  @override
  bool operator ==(Object other) =>
      other is PipLayout &&
      other.x == x &&
      other.y == y &&
      other.size == size &&
      other.angle == angle &&
      other.blend == blend &&
      other.cutout == cutout;

  @override
  int get hashCode => Object.hash(x, y, size, angle, blend, cutout);

  Map<String, Object?> toJson() => {
    'x': x,
    'y': y,
    'size': size,
    if (angle != 0) 'angle': angle,
    if (blend != PipBlend.normal) 'blend': blend.name,
    if (cutout) 'cutout': true,
  };

  static PipLayout? fromJson(Object? json) {
    if (json is! Map) return null;
    return PipLayout(
      x: (json['x'] as num?)?.toDouble() ?? 0.72,
      y: (json['y'] as num?)?.toDouble() ?? 0.3,
      size: ((json['size'] as num?)?.toDouble() ?? 0.4).clamp(minSize, maxSize),
      angle: (json['angle'] as num?)?.toDouble() ?? 0,
      blend: PipBlend.values.asNameMap()[json['blend']] ?? PipBlend.normal,
      cutout: json['cutout'] as bool? ?? false,
    );
  }
}

/// One piece of media placed on the timeline.
///
/// A clip never changes the original file. It just says "use this part of
/// that file": from [sourceInUs] to [sourceOutUs], played at [speed], with
/// these adjustments.
/// The video frame a clip off the main track starts on: main clip [clipId]
/// at moment [sourceUs] of its file [source].
class ClipAnchor {
  const ClipAnchor(this.clipId, this.source, this.sourceUs);

  final int clipId;
  final String source;
  final int sourceUs;

  @override
  bool operator ==(Object other) =>
      other is ClipAnchor &&
      other.clipId == clipId &&
      other.source == source &&
      other.sourceUs == sourceUs;

  @override
  int get hashCode => Object.hash(clipId, source, sourceUs);

  Map<String, Object?> toJson() => {
    'clip': clipId,
    'source': source,
    'at': sourceUs,
  };

  static ClipAnchor? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['clip'], src = json['source'], at = json['at'];
    if (id is! num || src is! String || at is! num) return null;
    return ClipAnchor(id.toInt(), src, at.toInt());
  }
}

class Clip {
  const Clip({
    required this.id,
    required this.kind,
    required this.name,
    required this.sourceDurationUs,
    required this.sourceInUs,
    required this.sourceOutUs,
    this.sourcePath,
    this.startUs = 0,
    this.speed = 1.0,
    this.colorValue = 0xFF607D8B,
    this.media,
    this.rotation = 0,
    this.flipH = false,
    this.flipV = false,
    this.crop = CropRect.full,
    this.fillFrom,
    this.opacity = 1.0,
    this.reversed = false,
    this.cutout = false,
    this.partColors,
    this.eyeColor,
    this.outfit,
    this.faceLock,
    this.reverseProxy,
    this.volume = 1.0,
    this.fadeInUs = 0,
    this.fadeOutUs = 0,
    this.text,
    this.transition,
    this.pip,
    this.grade,
    this.audioFx,
    this.anchor,
    this.smoothSlowMo = false,
    this.markers = const [],
  });

  /// Markers on this clip (in its file's time, sorted), including any
  /// outside the trimmed part (they show again if it is lengthened).
  final List<ClipMarker> markers;

  /// The markers inside the trimmed part, with where each falls from the
  /// clip's start on the timeline.
  List<(ClipMarker, int)> get visibleMarkers => [
    for (final m in markers)
      // (A marker on a cut belongs to the piece that starts there.)
      if (reversed
          ? m.sourceUs > sourceInUs && m.sourceUs <= sourceOutUs
          : m.sourceUs >= sourceInUs && m.sourceUs < sourceOutUs)
        (
          m,
          ((reversed ? sourceOutUs - m.sourceUs : m.sourceUs - sourceInUs) /
                  speed)
              .round(),
        ),
  ]..sort((a, b) => a.$2.compareTo(b.$2));

  /// Slowed down: new in-between frames are made when exporting, so slow
  /// motion plays smoothly instead of showing each frame for longer.
  final bool smoothSlowMo;

  /// True when [smoothSlowMo] applies (the clip is slowed down).
  bool get smoothsSlowMo => smoothSlowMo && speed < 0.99;

  /// For clips off the main track (sound, text, picture-in-picture): the
  /// video frame they start on, so they move with it when the main video
  /// is edited.
  final ClipAnchor? anchor;

  /// Sound effects: equalizer, pitch, delay, reverb.
  final AudioFx? audioFx;

  /// The sound effects, or null when there are none.
  AudioFx? get activeAudioFx {
    final f = audioFx;
    return f == null || f.isNeutral ? null : f;
  }

  /// Filter: a ready-made look and/or brightness, contrast and so on.
  final ColorGrade? grade;

  /// The filter's combined changes, or null when it changes nothing.
  GradeParams? get gradeParams {
    final g = grade;
    if (g == null || g.isNeutral) return null;
    return g.params;
  }

  /// Set for picture-in-picture clips (on an overlay track): where the
  /// picture sits on top of the main video.
  final PipLayout? pip;

  static const minSpeed = 0.25;

  /// Up to 200 % (doubling the loudness).
  static const maxVolume = 2.0;
  static const maxSpeed = 4.0;

  /// Unique within a project.
  final int id;
  final ClipKind kind;

  /// Display name shown on the timeline.
  final String name;

  /// Where the media lives: a file path on Windows, a `content://` address
  /// on Android. `null` for the colored placeholder clips in the demo.
  final String? sourcePath;

  /// Facts about the source file. `null` for placeholder clips.
  final MediaInfo? media;

  /// True for real media (as opposed to demo placeholders).
  bool get isMedia => sourcePath != null && media != null;

  /// Full length of the original media file.
  final int sourceDurationUs;

  /// Where in the original file this clip starts and ends.
  final int sourceInUs;
  final int sourceOutUs;

  /// Position on the timeline. Only used on free-placement tracks (audio).
  /// Clips on the main video track sit end-to-end automatically.
  final int startUs;

  /// Playback speed: 1.0 is normal, 0.5 is half speed, 2.0 is double.
  final double speed;

  /// Placeholder color (ARGB) used until real thumbnails exist.
  final int colorValue;

  /// Quarter turns clockwise (0–3).
  final int rotation;

  /// Mirrored left↔right / upside down.
  final bool flipH;
  final bool flipV;

  /// Part of the (rotated, mirrored) picture to keep.
  final CropRect crop;

  /// Set while the clip fills the whole frame ("Fill frame"): the crop it
  /// had before, which [crop] trims further to the frame's shape. "Fit
  /// frame" goes back to it.
  final CropRect? fillFrom;

  bool get fills => fillFrom != null;

  /// True when the picture already has the frame's shape (no bars, nothing
  /// cut off).
  bool matchesShape(double canvasAspect) {
    final d = displaySize;
    if (d.width <= 0 || d.height <= 0) return true;
    return ((d.width / d.height) / canvasAspect - 1).abs() < 0.005;
  }

  /// Fills a frame of shape [canvasAspect] (width / height): the middle of
  /// the picture, cut to that shape.
  Clip filled(double canvasAspect) {
    final m = media;
    if (m == null) return this;
    final base = fillFrom ?? crop;
    final w = (rotation.isOdd ? m.height : m.width) * base.width;
    final h = (rotation.isOdd ? m.width : m.height) * base.height;
    if (w <= 0 || h <= 0) return this;
    var r = base;
    if (w / h > canvasAspect) {
      final keep = base.width * (h * canvasAspect / w);
      final l = base.left + (base.width - keep) / 2;
      r = CropRect(l, base.top, l + keep, base.bottom);
    } else {
      final keep = base.height * (w / canvasAspect / h);
      final t = base.top + (base.height - keep) / 2;
      r = CropRect(base.left, t, base.right, t + keep);
    }
    return copyWith(crop: r, fillFrom: base);
  }

  /// Back to showing the whole picture inside the frame.
  Clip fitted() =>
      fillFrom == null ? this : copyWith(crop: fillFrom, clearFill: true);

  /// 1.0 is fully visible; lower lets the background show through.
  final double opacity;

  /// Where in this clip (timeline time from its start) its file's moment
  /// [sourceUs] shows, or null if that moment isn't part of the clip.
  int? offsetOfSource(int sourceUs) {
    if (sourceUs < sourceInUs || sourceUs > sourceOutUs) return null;
    final s = reversed ? sourceOutUs - sourceUs : sourceUs - sourceInUs;
    return (s / speed).round().clamp(0, durationUs);
  }

  /// Text clips can be any length (up to an hour).
  static const textSourceUs = 3600 * 1000000;

  /// A new text clip.
  factory Clip.text(
    TextSpec spec, {
    required int startUs,
    int durationUs = 3000000,
  }) => Clip(
    id: 0,
    kind: ClipKind.text,
    name: spec.text,
    sourceDurationUs: textSourceUs,
    sourceInUs: 0,
    sourceOutUs: durationUs,
    startUs: startUs,
    colorValue: 0xFF7B1FA2,
    text: spec,
  );

  /// Plays backwards.
  final bool reversed;

  /// Person cutout on a main-video clip: everything but the people is
  /// replaced with the project's background colour. (Picture-in-picture
  /// clips have their own, see [PipLayout.cutout].)
  final bool cutout;

  /// New colours for hair, skin or clothes (null: none).
  final PartColors? partColors;

  /// A new eye colour (null: none).
  final EyeColor? eyeColor;

  /// Tight-fitting clothes on bare skin (null: none).
  final Outfit? outfit;

  /// Face lock on a main-video clip (null: none).
  final FaceLock? faceLock;

  /// The face lock, when it is set up and on.
  FaceLock? get activeFaceLock =>
      (faceLock?.isActive ?? false) ? faceLock : null;

  /// How this clip turns, mirrors and crops its picture (for face lock).
  FaceFrame get faceFrame => FaceFrame(
    rotation: rotation,
    flipH: flipH,
    flipV: flipV,
    cropWidth: crop.width,
    cropHeight: crop.height,
  );

  /// Face lock's moving window over this clip from [fromUs] to [toUs]
  /// (timeline time into the clip; times given from [fromUs]), one step
  /// every [stepUs] (more when it would be over [maxSteps]), or null
  /// without face lock. x and y are the window's middle (fractions of the
  /// turned and cropped picture); the window is 1/zoom of it each way.
  ({List<int> t, List<double> x, List<double> y, double zoom})? facePath({
    int fromUs = 0,
    int? toUs,
    int stepUs = 1000000 ~/ 30,
    int maxSteps = 4000,
  }) {
    final lock = activeFaceLock;
    if (lock == null) return null;
    final frame = faceFrame;
    final zoom = faceZoomOf(lock, frame);
    final end = math.max(fromUs, toUs ?? durationUs);
    final step = math.max(stepUs, ((end - fromUs) / maxSteps).ceil());
    final t = <int>[], x = <double>[], y = <double>[];
    for (var u = fromUs; ; u += step) {
      final at = math.min(u, end);
      final w = faceWindowAt(lock, frame, zoom, sourceTimeAt(at));
      t.add(at - fromUs);
      x.add(w.x);
      y.add(w.y);
      if (at >= end) break;
    }
    return (t: t, x: x, y: y, zoom: zoom);
  }

  /// The prepared backwards copy, once made.
  final ReverseProxy? reverseProxy;

  /// Loudness: 1.0 is as recorded, 0 is silent, 2.0 is twice as loud.
  final double volume;

  /// How long the sound takes to rise from silence at the start / fall to
  /// silence at the end (timeline time).
  final int fadeInUs;
  final int fadeOutUs;

  /// For text clips: what it says and how it looks.
  final TextSpec? text;

  /// Main-track clips: how this clip changes into the next one (null = a
  /// plain cut).
  final TransitionSpec? transition;

  /// Length of the used part of the original file.
  int get sourceLengthUs => sourceOutUs - sourceInUs;

  /// How long the clip lasts on the timeline (after speed is applied).
  int get durationUs => (sourceLengthUs / speed).round();

  int get endUs => startUs + durationUs;

  /// True when any picture adjustment is applied.
  bool get hasLook =>
      rotation != 0 ||
      flipH ||
      flipV ||
      !crop.isFull ||
      opacity < 0.999 ||
      cutout ||
      (partColors?.isActive ?? false) ||
      (eyeColor?.isActive ?? false) ||
      (outfit?.isActive ?? false) ||
      activeFaceLock != null ||
      gradeParams != null;

  /// True when the reversed copy is ready for the current in/out points.
  bool get reverseReady =>
      reversed && (reverseProxy?.covers(sourceInUs, sourceOutUs) ?? false);

  /// The picture size after rotation and crop (before fitting into the
  /// canvas).
  ({double width, double height}) get displaySize {
    final m = media;
    if (m == null) return (width: 16, height: 9);
    final w = (rotation.isOdd ? m.height : m.width).toDouble();
    final h = (rotation.isOdd ? m.width : m.height).toDouble();
    return (width: w * crop.width, height: h * crop.height);
  }

  /// Fades can't be longer than the clip together.
  ({int fadeIn, int fadeOut}) get effectiveFades {
    final d = durationUs;
    var fi = fadeInUs.clamp(0, d);
    var fo = fadeOutUs.clamp(0, d);
    if (fi + fo > d) {
      final scale = d / (fi + fo);
      fi = (fi * scale).floor();
      fo = (fo * scale).floor();
    }
    return (fadeIn: fi, fadeOut: fo);
  }

  /// Loudness [offsetUs] into the clip, including fades (0.0–2.0).
  double gainAt(int offsetUs) =>
      (volume * fadeAt(offsetUs)).clamp(0.0, maxVolume);

  /// How far the fades have turned the sound down [offsetUs] into the
  /// clip (0.0–1.0), leaving the volume out.
  double fadeAt(int offsetUs) {
    final f = effectiveFades;
    var g = 1.0;
    if (f.fadeIn > 0 && offsetUs < f.fadeIn) g *= offsetUs / f.fadeIn;
    final fromEnd = durationUs - offsetUs;
    if (f.fadeOut > 0 && fromEnd < f.fadeOut) g *= fromEnd / f.fadeOut;
    return g.clamp(0.0, 1.0);
  }

  /// The same clip with [headUs] cut off its start and [tailUs] off its end
  /// (timeline time; speed and reverse are taken into account).
  Clip trimmedBy({int headUs = 0, int tailUs = 0}) {
    final h = (headUs * speed).round(), t = (tailUs * speed).round();
    if (h == 0 && t == 0) return this;
    return reversed
        ? copyWith(sourceOutUs: sourceOutUs - h, sourceInUs: sourceInUs + t)
        : copyWith(sourceInUs: sourceInUs + h, sourceOutUs: sourceOutUs - t);
  }

  /// Which moment of the original file is showing [offsetUs] into the clip
  /// (accounts for speed and reverse).
  int sourceTimeAt(int offsetUs) {
    final s = (offsetUs * speed).round();
    return reversed ? sourceOutUs - s : sourceInUs + s;
  }

  Clip copyWith({
    int? id,
    String? name,
    int? sourceInUs,
    int? sourceOutUs,
    int? startUs,
    double? speed,
    int? colorValue,
    int? rotation,
    bool? flipH,
    bool? flipV,
    CropRect? crop,
    CropRect? fillFrom,
    bool clearFill = false,
    double? opacity,
    bool? reversed,
    bool? cutout,
    PartColors? partColors,
    bool clearPartColors = false,
    EyeColor? eyeColor,
    bool clearEyeColor = false,
    Outfit? outfit,
    bool clearOutfit = false,
    FaceLock? faceLock,
    bool clearFaceLock = false,
    ReverseProxy? reverseProxy,
    bool clearReverseProxy = false,
    double? volume,
    int? fadeInUs,
    int? fadeOutUs,
    ClipKind? kind,
    String? sourcePath,
    TextSpec? text,
    TransitionSpec? transition,
    bool clearTransition = false,
    PipLayout? pip,
    bool clearPip = false,
    ColorGrade? grade,
    bool clearGrade = false,
    AudioFx? audioFx,
    ClipAnchor? anchor,
    bool clearAnchor = false,
    bool? smoothSlowMo,
    List<ClipMarker>? markers,
    int? sourceDurationUs,
    MediaInfo? media,
  }) {
    return Clip(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      sourcePath: sourcePath ?? this.sourcePath,
      sourceDurationUs: sourceDurationUs ?? this.sourceDurationUs,
      sourceInUs: sourceInUs ?? this.sourceInUs,
      sourceOutUs: sourceOutUs ?? this.sourceOutUs,
      startUs: startUs ?? this.startUs,
      speed: speed ?? this.speed,
      colorValue: colorValue ?? this.colorValue,
      media: media ?? this.media,
      rotation: (rotation ?? this.rotation) % 4,
      flipH: flipH ?? this.flipH,
      flipV: flipV ?? this.flipV,
      crop: crop ?? this.crop,
      fillFrom: clearFill ? null : (fillFrom ?? this.fillFrom),
      opacity: opacity ?? this.opacity,
      reversed: reversed ?? this.reversed,
      cutout: cutout ?? this.cutout,
      partColors: clearPartColors ? null : (partColors ?? this.partColors),
      eyeColor: clearEyeColor ? null : (eyeColor ?? this.eyeColor),
      outfit: clearOutfit ? null : (outfit ?? this.outfit),
      faceLock: clearFaceLock ? null : (faceLock ?? this.faceLock),
      reverseProxy: clearReverseProxy
          ? null
          : (reverseProxy ?? this.reverseProxy),
      volume: volume ?? this.volume,
      fadeInUs: fadeInUs ?? this.fadeInUs,
      fadeOutUs: fadeOutUs ?? this.fadeOutUs,
      text: text ?? this.text,
      transition: clearTransition ? null : (transition ?? this.transition),
      pip: clearPip ? null : (pip ?? this.pip),
      grade: clearGrade ? null : (grade ?? this.grade),
      audioFx: audioFx ?? this.audioFx,
      anchor: clearAnchor ? null : (anchor ?? this.anchor),
      smoothSlowMo: smoothSlowMo ?? this.smoothSlowMo,
      markers: markers ?? this.markers,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    'name': name,
    'sourcePath': sourcePath,
    'sourceDurationUs': sourceDurationUs,
    'sourceInUs': sourceInUs,
    'sourceOutUs': sourceOutUs,
    'startUs': startUs,
    'speed': speed,
    'colorValue': colorValue,
    if (media != null) 'media': media!.toJson(),
    if (rotation != 0) 'rotation': rotation,
    if (flipH) 'flipH': true,
    if (flipV) 'flipV': true,
    if (!crop.isFull) 'crop': crop.toJson(),
    if (fillFrom != null) 'fillFrom': fillFrom!.toJson(),
    if (opacity < 1) 'opacity': opacity,
    if (reversed) 'reversed': true,
    if (cutout) 'cutout': true,
    if (partColors?.isActive ?? false) 'partColors': partColors!.toJson(),
    if (eyeColor?.isActive ?? false) 'eyeColor': eyeColor!.toJson(),
    if (outfit?.isActive ?? false) 'outfit': outfit!.toJson(),
    if (faceLock != null) 'faceLock': faceLock!.toJson(),
    if (reverseProxy != null) 'reverseProxy': reverseProxy!.toJson(),
    if (volume != 1) 'volume': volume,
    if (fadeInUs > 0) 'fadeInUs': fadeInUs,
    if (fadeOutUs > 0) 'fadeOutUs': fadeOutUs,
    if (text != null) 'text': text!.toJson(),
    if (transition != null) 'transition': transition!.toJson(),
    if (pip != null) 'pip': pip!.toJson(),
    if (grade != null && !grade!.isNeutral) 'grade': grade!.toJson(),
    if (audioFx != null && !audioFx!.isNeutral) 'audioFx': audioFx!.toJson(),
    if (anchor != null) 'anchor': anchor!.toJson(),
    if (smoothSlowMo) 'smooth': true,
    if (markers.isNotEmpty) 'markers': [for (final m in markers) m.toJson()],
  };

  factory Clip.fromJson(Map<String, Object?> json) {
    final sourceDuration = (json['sourceDurationUs'] as num).toInt();
    final sourceIn = (json['sourceInUs'] as num).toInt();
    final sourceOut = (json['sourceOutUs'] as num).toInt();
    return Clip(
      id: (json['id'] as num).toInt(),
      kind: ClipKind.values.byName(json['kind'] as String),
      name: json['name'] as String,
      sourcePath: json['sourcePath'] as String?,
      sourceDurationUs: sourceDuration,
      sourceInUs: math.max(0, sourceIn),
      sourceOutUs: math.min(sourceDuration, sourceOut),
      startUs: (json['startUs'] as num?)?.toInt() ?? 0,
      speed: ((json['speed'] as num?)?.toDouble() ?? 1.0).clamp(
        minSpeed,
        maxSpeed,
      ),
      colorValue: (json['colorValue'] as num?)?.toInt() ?? 0xFF607D8B,
      media: json['media'] == null
          ? null
          : MediaInfo.fromJson((json['media'] as Map).cast<String, Object?>()),
      rotation: ((json['rotation'] as num?)?.toInt() ?? 0) % 4,
      flipH: json['flipH'] as bool? ?? false,
      flipV: json['flipV'] as bool? ?? false,
      crop: CropRect.fromJson(json['crop']),
      fillFrom: json['fillFrom'] == null
          ? null
          : CropRect.fromJson(json['fillFrom']),
      opacity: ((json['opacity'] as num?)?.toDouble() ?? 1.0).clamp(0.0, 1.0),
      reversed: json['reversed'] as bool? ?? false,
      cutout: json['cutout'] as bool? ?? false,
      partColors: PartColors.fromJson(json['partColors']),
      eyeColor: EyeColor.fromJson(json['eyeColor']),
      outfit: Outfit.fromJson(json['outfit']),
      faceLock: FaceLock.fromJson(json['faceLock']),
      reverseProxy: ReverseProxy.fromJson(json['reverseProxy']),
      volume: ((json['volume'] as num?)?.toDouble() ?? 1.0).clamp(
        0.0,
        maxVolume,
      ),
      fadeInUs: (json['fadeInUs'] as num?)?.toInt() ?? 0,
      fadeOutUs: (json['fadeOutUs'] as num?)?.toInt() ?? 0,
      text: json['text'] is Map
          ? TextSpec.fromJson((json['text'] as Map).cast<String, Object?>())
          : null,
      transition: TransitionSpec.fromJson(json['transition']),
      pip: PipLayout.fromJson(json['pip']),
      grade: ColorGrade.fromJson(json['grade']),
      audioFx: AudioFx.fromJson(json['audioFx']),
      anchor: ClipAnchor.fromJson(json['anchor']),
      smoothSlowMo: json['smooth'] as bool? ?? false,
      markers: ClipMarker.listFromJson(json['markers']),
    );
  }
}
