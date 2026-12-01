import 'package:flutter/material.dart';

class AnalysisErrorNotice extends StatelessWidget {
  final String message;
  final Widget? action;

  const AnalysisErrorNotice({super.key, required this.message, this.action});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, color: colors.onErrorContainer, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onErrorContainer,
                  ),
                ),
                if (action case final button?)
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: button,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
