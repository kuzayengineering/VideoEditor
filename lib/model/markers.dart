/// A marker on a clip: a moment in the clip's own file (so it stays on the
/// same frame or beat when the clip is trimmed or moved), with an optional
/// name (used as the chapter title on export).
class ClipMarker {
  const ClipMarker(this.sourceUs, {this.name = ''});

  /// Where it is in the clip's file.
  final int sourceUs;
  final String name;

  ClipMarker copyWith({int? sourceUs, String? name}) =>
      ClipMarker(sourceUs ?? this.sourceUs, name: name ?? this.name);

  Map<String, Object?> toJson() => {
    't': sourceUs,
    if (name.isNotEmpty) 'name': name,
  };

  static List<ClipMarker> listFromJson(Object? json) => [
    if (json is List)
      for (final m in json)
        if (m is Map && m['t'] is num)
          ClipMarker((m['t'] as num).toInt(), name: m['name'] as String? ?? ''),
  ]..sort((a, b) => a.sourceUs.compareTo(b.sourceUs));

  @override
  bool operator ==(Object other) =>
      other is ClipMarker && other.sourceUs == sourceUs && other.name == name;

  @override
  int get hashCode => Object.hash(sourceUs, name);
}
