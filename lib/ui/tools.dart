import 'package:flutter/material.dart';

/// A button in the bottom tool bar.
///
/// [stage] is the plan stage (see docs/PLAN.md) in which the tool starts
/// working. Tools from later stages are shown dimmed so the layout can be
/// judged now; tapping them explains when they arrive.
class EditorTool {
  const EditorTool(
    this.label,
    this.icon, {
    required this.stage,
    this.onTap,
    this.active = false,
  });

  final String label;
  final IconData icon;
  final int stage;
  final VoidCallback? onTap;

  /// True when this tool's effect is switched on for the selected clip;
  /// the button is then tinted so it is easy to spot.
  final bool active;

  EditorTool withActive(bool value) => value == active
      ? this
      : EditorTool(label, icon, stage: stage, onTap: onTap, active: value);

  bool get available => onTap != null;
}

/// Horizontally scrolling row of tool buttons.
class ToolBar extends StatelessWidget {
  const ToolBar({super.key, required this.tools, this.memoryKey});

  final List<EditorTool> tools;

  /// Remembers how far the row was scrolled under this name (e.g. one per
  /// kind of clip), so it is where it was after a menu closes or another
  /// clip of the same kind is picked.
  final String? memoryKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 76,
      child: ListView.separated(
        key: memoryKey == null ? null : PageStorageKey('tools-$memoryKey'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        itemCount: tools.length,
        separatorBuilder: (_, _) => const SizedBox(width: 2),
        itemBuilder: (context, i) {
          final tool = tools[i];
          final color = !tool.available
              ? scheme.onSurface.withValues(alpha: 0.38)
              : tool.active
              ? scheme.primary
              : scheme.onSurface;
          return Tooltip(
            message: tool.available
                ? (tool.active ? '${tool.label} (on)' : tool.label)
                : '${tool.label} — arrives in Stage ${tool.stage}',
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap:
                  tool.onTap ??
                  () {
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        SnackBar(
                          content: Text(
                            '${tool.label} arrives in Stage ${tool.stage} of the plan.',
                          ),
                          duration: const Duration(seconds: 2),
                        ),
                      );
                  },
              child: Ink(
                width: 68,
                decoration: tool.active
                    ? BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: scheme.primary.withValues(alpha: 0.5),
                        ),
                      )
                    : null,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(tool.icon, color: color, size: 24),
                    const SizedBox(height: 6),
                    Text(
                      tool.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall
                          ?.copyWith(color: color),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
