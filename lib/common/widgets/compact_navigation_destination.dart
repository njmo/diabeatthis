import 'package:flutter/material.dart';

/// A compact destination that reveals its label only while selected.
class CompactNavigationDestination extends StatelessWidget {
  const CompactNavigationDestination({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = selected
        ? colors.onPrimaryContainer
        : colors.onSurfaceVariant;
    final style = (Theme.of(context).textTheme.labelMedium ?? const TextStyle())
        .copyWith(color: color, fontSize: 12.5, fontWeight: FontWeight.w400);
    return Semantics(
      label: label,
      selected: selected,
      button: true,
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
        message: label,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(22),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: LayoutBuilder(
              builder: (context, constraints) {
                const iconSize = 22.0;
                const gap = 6.0;
                const padding = 8.0;
                var showLabel = false;
                if (selected) {
                  final measure = TextPainter(
                    text: TextSpan(text: label, style: style),
                    textDirection: Directionality.of(context),
                    textScaler: MediaQuery.textScalerOf(context),
                    maxLines: 1,
                  )..layout();
                  showLabel =
                      measure.width.ceil() + iconSize + gap + 2 * padding <=
                          constraints.maxWidth &&
                      measure.height + 2 * padding <= constraints.maxHeight;
                  measure.dispose();
                }
                return Center(
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: showLabel ? padding : 0,
                      vertical: padding,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? colors.primaryContainer
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        SizedBox(
                          width: showLabel
                              ? iconSize
                              : constraints.maxWidth.clamp(0, 38).toDouble(),
                          child: Icon(icon, color: color, size: iconSize),
                        ),
                        if (showLabel) ...[
                          const SizedBox(width: gap),
                          Text(
                            label,
                            style: style,
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
