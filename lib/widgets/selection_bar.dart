import 'package:flutter/material.dart';

import '../l10n.dart';

/// "✕  3 selected   Select all   [action]" bar used while picking several items.
class SelectionBar extends StatelessWidget {
  const SelectionBar({super.key, required this.count, required this.onClose, required this.onSelectAll, required this.actions});
  final int count;
  final VoidCallback onClose;
  final VoidCallback onSelectAll;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 0),
      child: Row(
        children: [
          IconButton(icon: const Icon(Icons.close), onPressed: onClose),
          Text(t('n_selected').replaceFirst('{n}', '$count'), style: Theme.of(context).textTheme.titleMedium),
          const Spacer(),
          TextButton(onPressed: onSelectAll, child: Text(t('select_all'))),
          ...actions,
        ],
      ),
    );
  }
}
