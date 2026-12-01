import 'package:flutter/material.dart';

import '../../../common/l10n/language.dart';
import '../../../common/widgets/responsive_bottom_sheet.dart';

const _accent = Color(0xFF0EA5E9);

Future<T?> showFamilyRequestForm<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool requireExplicitClose = false,
}) {
  final base = Theme.of(context);
  final dark = base.brightness == Brightness.dark;
  final background = dark ? const Color(0xFF0F172A) : const Color(0xFFF6F8FA);
  final field = dark ? const Color(0xFF1E293B) : Colors.white;
  final foreground = dark ? const Color(0xFFF1F5F9) : const Color(0xFF27313D);
  final muted = dark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(16),
    borderSide: BorderSide.none,
  );
  final theme = base.copyWith(
    colorScheme: base.colorScheme.copyWith(
      primary: _accent,
      onPrimary: Colors.white,
      surface: background,
      onSurface: foreground,
      onSurfaceVariant: muted,
      surfaceContainerHighest: field,
    ),
    textTheme: base.textTheme
        .apply(bodyColor: foreground, displayColor: foreground)
        .copyWith(
          bodyLarge: base.textTheme.bodyLarge?.copyWith(
            color: foreground,
            fontSize: 14,
          ),
          bodyMedium: base.textTheme.bodyMedium?.copyWith(
            color: foreground,
            fontSize: 14,
          ),
        ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: field,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(
        borderSide: const BorderSide(color: _accent),
      ),
      errorBorder: border.copyWith(
        borderSide: BorderSide(color: base.colorScheme.error),
      ),
      labelStyle: TextStyle(color: muted, fontSize: 13),
      hintStyle: TextStyle(color: muted, fontSize: 14),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: _accent,
        foregroundColor: Colors.white,
        minimumSize: const Size(double.infinity, 44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: foreground,
        backgroundColor: field,
        minimumSize: const Size(0, 44),
        side: BorderSide(color: muted.withValues(alpha: .2)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
    ),
  );
  return showFamilyRequestSheet(
    context,
    contentTheme: theme,
    requireExplicitClose: requireExplicitClose,
    builder: builder,
  );
}

Future<T?> showFamilyRequestSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool requireExplicitClose = false,
  ThemeData? contentTheme,
}) => showResponsiveBottomSheet<T>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  useRootNavigator: requireExplicitClose,
  isDismissible: !requireExplicitClose,
  enableDrag: !requireExplicitClose,
  showDragHandle: contentTheme == null ? null : false,
  backgroundColor: contentTheme?.colorScheme.surface ?? Colors.transparent,
  shape: contentTheme == null
      ? null
      : const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
  clipBehavior: contentTheme == null ? null : Clip.antiAlias,
  contentTheme: contentTheme,
  builder: builder,
);

class FamilyRequestFormHeader extends StatelessWidget {
  const FamilyRequestFormHeader({
    super.key,
    required this.title,
    required this.icon,
    this.subtitle,
    this.canClose = true,
  });
  final String title;
  final IconData icon;
  final String? subtitle;
  final bool canClose;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 4, bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: _accent.withValues(alpha: .1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: _accent, size: 18),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            IconButton(
              tooltip: context.lang.familyChatCloseForm,
              onPressed: canClose ? () => Navigator.pop(context) : null,
              icon: const Icon(Icons.close, size: 20),
            ),
          ],
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 6),
          Text(
            subtitle!,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 13,
              height: 1.4,
            ),
          ),
        ],
      ],
    ),
  );
}
