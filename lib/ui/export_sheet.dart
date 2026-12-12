import 'package:flutter/material.dart';

import '../engine/media_engine.dart';
import '../model/export_settings.dart';
import '../model/project.dart';
import '../model/text_date.dart';
import 'editor_controller.dart';

/// Export settings: resolution, frame rate, quality, HDR/SDR, format, folder.
/// Returns true if the user pressed "Export video".
Future<bool> showExportSheet(
  BuildContext context,
  EditorController c,
  MediaEngine engine,
) async {
  final go = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => _ExportSheet(controller: c, engine: engine),
  );
  return go ?? false;
}

class _ExportSheet extends StatefulWidget {
  const _ExportSheet({required this.controller, required this.engine});

  final EditorController controller;
  final MediaEngine engine;

  @override
  State<_ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<_ExportSheet> {
  late ExportSettings s = widget.controller.exportSettings;

  /// When the first clip was recorded (read from the file if the project
  /// was made before the app kept this).
  DateTime? _firstClipDate;

  /// A date in an opening text overlay ("December 10, 2026"), used when the
  /// first clip's file has no recording date.
  late final (DateTime, String)? _textDate = openingTextDate(
    widget.controller.project,
  );

  /// The recording date, else the opening text's date.
  DateTime? get _sourceDate => _firstClipDate ?? _textDate?.$1;

  @override
  void initState() {
    super.initState();
    final first = widget.controller.project.mainTrack.clips
        .where((c) => c.isMedia)
        .firstOrNull;
    _firstClipDate = first?.media?.createdAt;
    if (first != null &&
        _firstClipDate == null &&
        widget.engine.supportsMedia) {
      widget.engine.probe(first.sourcePath!).then((info) {
        if (mounted && info.createdAt != null) {
          setState(() => _firstClipDate = info.createdAt);
        }
      }, onError: (Object _) {});
    }
  }

  Future<void> _pickDate() async {
    final start = (s.customDate ?? _sourceDate ?? DateTime.now()).toLocal();
    final day = await showDatePicker(
      context: context,
      initialDate: start,
      firstDate: DateTime(1970),
      lastDate: DateTime(2100),
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(start),
    );
    if (!mounted) return;
    final t = time ?? TimeOfDay.fromDateTime(start);
    _update(
      s.copyWith(
        date: ExportDate.custom,
        customDate: DateTime(day.year, day.month, day.day, t.hour, t.minute),
      ),
    );
  }

  static String _describeDate(DateTime d) {
    final l = d.toLocal();
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final hour = l.hour % 12 == 0 ? 12 : l.hour % 12;
    final minute = l.minute.toString().padLeft(2, '0');
    return '${l.day} ${months[l.month - 1]} ${l.year}, '
        '$hour:$minute ${l.hour < 12 ? 'AM' : 'PM'}';
  }

  void _update(ExportSettings next) {
    setState(() => s = next);
    widget.controller.exportSettings = next;
  }

  @override
  Widget build(BuildContext context) {
    final project = widget.controller.project;
    final canvas = project.canvas;
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurface.withValues(alpha: 0.6);

    Widget section(String title, Widget child, {String? note}) => Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          child,
          if (note != null) ...[
            const SizedBox(height: 6),
            Text(
              note,
              style: theme.textTheme.bodySmall?.copyWith(color: muted),
            ),
          ],
        ],
      ),
    );

    Widget chips<T>(
      List<T> values,
      T selected,
      String Function(T) label,
      void Function(T) onSelect, {
      bool Function(T)? enabled,
    }) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final v in values)
          ChoiceChip(
            label: Text(label(v)),
            selected: v == selected,
            onSelected: (enabled?.call(v) ?? true) ? (_) => onSelect(v) : null,
          ),
      ],
    );

    return SafeArea(
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        builder: (context, scroll) => ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          children: [
            Text('Export', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              s.summary(canvas),
              style: theme.textTheme.bodyMedium?.copyWith(color: muted),
            ),
            const SizedBox(height: 20),
            section(
              'Resolution',
              chips(
                ExportResolution.values,
                s.resolution,
                (r) => r.label,
                (r) => _update(s.copyWith(resolution: r)),
              ),
            ),
            section(
              'Frame rate',
              chips(
                ExportSettings.frameRates,
                s.frameRate,
                (f) => '${f.toStringAsFixed(0)} fps',
                (f) => _update(s.copyWith(frameRate: f)),
              ),
              note: s.frameRate > project.frameRate
                  ? 'Higher than the project (${project.frameRate.round()} fps). '
                        'Frames will be repeated unless slow-motion smoothing is on.'
                  : null,
            ),
            section(
              'Color',
              chips(
                DynamicRange.values,
                s.dynamicRange,
                (d) => d.label,
                (d) => _update(s.copyWith(dynamicRange: d)),
              ),
              note: s.dynamicRange.description,
            ),
            section(
              'Quality',
              chips(
                ExportQuality.values,
                s.quality,
                (q) => q.label,
                (q) => _update(s.copyWith(quality: q)),
              ),
              note:
                  '${s.quality == ExportQuality.original ? 'Matches your '
                            'original videos (adjusted for size and frame '
                            'rate). ' : ''}'
                  'Variable bit rate: about '
                  '${formatBitrate(s.videoBitrateFor(canvas, project: project))} '
                  'on average, up to '
                  '${formatBitrate(s.peakBitrateFor(canvas, project: project))} '
                  'in busy scenes.',
            ),
            section(
              'Format',
              chips(
                VideoCodec.values,
                s.codec,
                (v) => v.label,
                (v) => _update(s.copyWith(codec: v)),
                enabled: (v) => v.supports(s.dynamicRange),
              ),
              note: s.dynamicRange.isHdr
                  ? 'HDR needs HEVC. H.264 is available for SDR exports.'
                  : 'H.264 plays on almost anything; HEVC gives smaller files.',
            ),
            section(
              'Date and time',
              chips(
                ExportDate.values,
                s.date,
                (d) => d.label,
                (d) => d == ExportDate.custom
                    ? _pickDate()
                    : _update(s.copyWith(date: d)),
              ),
              note: switch (s.date) {
                ExportDate.firstClip =>
                  _firstClipDate != null
                      ? 'Recorded ${_describeDate(_firstClipDate!)}. Galleries '
                            'sort the video by this date.'
                      : _textDate != null
                      ? 'The first clip has no recording date, so the date '
                            'in the text "${_textDate.$2}" is used: '
                            '${_describeDate(_textDate.$1)}. Galleries sort '
                            'the video by this date.'
                      : 'The first clip has no recording date, so the export '
                            'time is used.',
                ExportDate.now => 'The moment the export starts.',
                ExportDate.none =>
                  'No date taken is written into the file. Galleries '
                      'usually sort it by when it was saved instead.',
                ExportDate.custom =>
                  '${_describeDate(s.resolveDate())} · tap "Choose…" to change.',
              },
            ),
            section(
              'Location',
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Keep where it was filmed'),
                value: s.keepLocation,
                onChanged: (v) => _update(s.copyWith(keepLocation: v)),
              ),
              note: s.keepLocation
                  ? 'The first clip\'s map location is saved in the video '
                        '(if it has one), so galleries can show it on a map.'
                  : 'No location is saved in the video.',
            ),
            if (widget.controller.project.chapters.isNotEmpty)
              section(
                'Chapters',
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Save markers as chapters'),
                  value: s.chapters,
                  onChanged: (v) => _update(s.copyWith(chapters: v)),
                ),
                note: s.chapters
                    ? 'The main video\'s ${widget.controller.project.chapters.length} '
                          'markers become chapters players can jump between '
                          '(e.g. VLC). Name markers in the Markers panel to '
                          'title them.'
                    : 'No chapters are saved.',
              ),
            section(
              'Save to',
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.folder_outlined),
                title: Text(widget.engine.describeFolder(s.outputFolder)),
                subtitle: Text(
                  s.outputFolder == null
                      ? 'Default folder · tap to choose another'
                      : 'Tap to choose another folder',
                ),
                trailing: s.outputFolder == null
                    ? const Icon(Icons.chevron_right)
                    : IconButton(
                        tooltip: 'Use the default folder',
                        icon: const Icon(Icons.restart_alt),
                        onPressed: () => _update(s.copyWith(resetFolder: true)),
                      ),
                onTap: widget.engine.supportsMedia
                    ? () async {
                        final folder = await widget.engine.pickOutputFolder();
                        if (folder != null && mounted) {
                          _update(s.copyWith(outputFolder: folder));
                        }
                      }
                    : null,
              ),
            ),
            Row(
              children: [
                Icon(Icons.save_outlined, size: 18, color: muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Estimated size: about '
                    '${formatBytes(s.estimatedBytes(canvas, project.durationUs, project: project))}',
                    style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
              ),
              icon: const Icon(Icons.file_upload_outlined),
              label: const Text('Export video'),
              onPressed: () async {
                if (!project.hasMedia) {
                  showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('Nothing to export'),
                      content: const Text(
                        'This project has only demo placeholder clips. '
                        'Add your own videos with "Add media" first.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('OK'),
                        ),
                      ],
                    ),
                  );
                  return;
                }
                // Where the first clip was filmed (if wanted and known).
                String? location;
                final first = project.mainTrack.clips
                    .where((c) => c.isMedia)
                    .firstOrNull;
                if (s.keepLocation && first != null) {
                  location = await widget.engine.locationOf(first.sourcePath!);
                }
                if (!context.mounted) return;
                _update(
                  s.copyWith(
                    creationTime: s.resolveDate(firstClipDate: _sourceDate),
                    location: location,
                    clearLocation: location == null,
                  ),
                );
                Navigator.pop(context, true);
              },
            ),
          ],
        ),
      ),
    );
  }
}
