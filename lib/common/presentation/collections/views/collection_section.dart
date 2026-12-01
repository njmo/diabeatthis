import 'package:flutter/material.dart';

/// Shared layout for a collection and the actions supplied by its data source.
class CollectionSection extends StatelessWidget {
  const CollectionSection({super.key, this.action, required this.child});

  CollectionSection.create({
    super.key,
    required this.child,
    required String label,
    required bool permitted,
    required VoidCallback? onCreate,
  }) : action = permitted
           ? CollectionCreateAction(label: label, onCreate: onCreate)
           : null;

  final Widget? action;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (action case final action?)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: action,
          ),
        Expanded(child: child),
      ],
    );
  }
}

class CollectionCreateAction extends StatelessWidget {
  const CollectionCreateAction({
    super.key,
    required this.label,
    required this.onCreate,
  });

  final String label;
  final VoidCallback? onCreate;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    icon: const Icon(Icons.add),
    label: Text(label),
    onPressed: onCreate,
  );
}
