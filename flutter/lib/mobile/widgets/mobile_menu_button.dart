import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/widgets/client_palette.dart';
import 'android_session_menu.dart';

/// Shared action list for the file, sharing and conversation toolbars.
/// Keep the selected value typed and capture it when the menu is opened.
class MobileChoice<T> {
  const MobileChoice(
    this.value,
    this.label, {
    this.icon,
    this.child,
    this.selected,
    this.enabled = true,
    this.danger = false,
    this.newGroup = false,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Widget? child;
  final bool? selected;
  final bool enabled;
  final bool danger;
  final bool newGroup;
}

class MobileMenuButton<T extends Object> extends StatelessWidget {
  const MobileMenuButton({
    super.key,
    required this.title,
    required this.icon,
    required this.items,
    required this.onSelected,
    this.tooltip,
  });

  final String title;
  final String? tooltip;
  final Widget icon;
  final List<MobileChoice<T>> Function() items;
  final ValueChanged<T> onSelected;

  Future<void> _open(BuildContext context) async {
    final choices = items();
    final selected = await showDialog<T>(
      context: context,
      useRootNavigator: false,
      builder: (dialog) {
        final p = ClientPalette.of(dialog);
        return AndroidSessionMenu(
          title: title,
          session: false,
          children: [
            if (choices.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 22),
                child: Text(translate('No results'),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: p.muted)),
              ),
            for (final item in choices) ...[
              if (item.newGroup && !identical(item, choices.first))
                Divider(height: 12, color: p.border),
              SessionMenuButton(
                icon: item.icon,
                selected: item.selected,
                danger: item.danger,
                suffix: item.selected == true
                    ? Icon(Icons.check_rounded, size: 19, color: p.primaryFg)
                    : null,
                onPressed: item.enabled
                    ? () {
                        if (ModalRoute.of(dialog)?.isCurrent == true) {
                          Navigator.of(dialog).pop(item.value);
                        }
                      }
                    : null,
                child: item.child ?? Text(item.label),
              ),
            ],
          ],
        );
      },
    );
    if (context.mounted && selected != null) onSelected(selected);
  }

  @override
  Widget build(BuildContext context) {
    if (isAndroid) {
      return IconButton(
          tooltip: tooltip ?? title,
          icon: icon,
          onPressed: () => _open(context));
    }
    return PopupMenuButton<T>(
      icon: icon,
      tooltip: tooltip ?? title,
      itemBuilder: (_) => [
        for (final item in items()) ...[
          if (item.newGroup) const PopupMenuDivider(),
          PopupMenuItem<T>(
            value: item.value,
            enabled: item.enabled,
            child: item.child ??
                Row(children: [
                  if (item.icon != null) ...[
                    Icon(item.icon),
                    const SizedBox(width: 6)
                  ],
                  Expanded(child: Text(item.label)),
                  if (item.selected == true) const Icon(Icons.check),
                ]),
          ),
        ],
      ],
      onSelected: onSelected,
    );
  }
}
