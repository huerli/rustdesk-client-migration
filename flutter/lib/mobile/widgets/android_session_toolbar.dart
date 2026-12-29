import 'package:flutter/material.dart';

import '../../common.dart';

enum SessionOrientation {
  system('Follow System', Icons.screen_rotation_outlined),
  landscape('Landscape', Icons.stay_current_landscape_rounded),
  portrait('Portrait', Icons.stay_current_portrait_rounded);

  const SessionOrientation(this.label, this.icon);
  final String label;
  final IconData icon;
}

Future<SessionOrientation?> showSessionOrientationSheet(
    BuildContext context, SessionOrientation current) {
  return showModalBottomSheet<SessionOrientation>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => LayoutBuilder(builder: (context, bounds) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final compact = bounds.maxWidth >= 500 &&
          bounds.maxWidth > bounds.maxHeight &&
          MediaQuery.textScalerOf(context).scale(14) < 19;

      Widget option(SessionOrientation mode) {
        final selected = mode == current;
        final color = selected ? colors.primary : colors.onSurface;
        final title = translate(mode.label);
        final detail = mode == SessionOrientation.system
            ? translate('Use system rotation settings')
            : translate('Ignore rotation lock');
        return Semantics(
          checked: selected,
          inMutuallyExclusiveGroup: true,
          child: Material(
            color: selected
                ? colors.primary.withOpacity(0.10)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => Navigator.pop(context, mode),
              child: Container(
                constraints: const BoxConstraints(minHeight: 52),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(children: [
                  Icon(mode.icon, color: color, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            style: theme.textTheme.titleSmall
                                ?.copyWith(color: color)),
                        if (!compact)
                          Text(detail, style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
                  Icon(
                      selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: color,
                      size: 20),
                ]),
              ),
            ),
          ),
        );
      }

      return SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 10,
                  children: [
                    Text(translate('Screen orientation'),
                        style: theme.textTheme.titleMedium),
                    Text(translate('This session only. Landscape by default.'),
                        style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              if (compact)
                Row(children: [
                  for (final mode in SessionOrientation.values)
                    Expanded(child: option(mode)),
                ])
              else
                for (final mode in SessionOrientation.values) option(mode),
            ],
          ),
        ),
      );
    }),
  );
}

/// Keep disconnect and collapse reachable even on a narrow split-screen.
class AndroidSessionToolbar extends StatelessWidget {
  const AndroidSessionToolbar({
    super.key,
    required this.touchMode,
    required this.orientation,
    required this.onOrientation,
    required this.onKeyboard,
    required this.onMode,
    required this.onMobileActions,
    required this.onDisplay,
    required this.onChat,
    required this.onMore,
    required this.onHide,
    required this.onDisconnect,
  });

  final bool touchMode;
  final SessionOrientation orientation;
  final VoidCallback onOrientation;
  final VoidCallback? onKeyboard;
  final VoidCallback? onMode;
  final VoidCallback? onMobileActions;
  final VoidCallback? onDisplay;
  final VoidCallback onChat;
  final VoidCallback onMore;
  final VoidCallback? onHide;
  final VoidCallback onDisconnect;

  static double heightOf(BuildContext context) =>
      (34 + MediaQuery.textScalerOf(context).scale(11) * 2.4)
          .clamp(60.0, 114.0)
          .toDouble();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget action(IconData icon, String key, VoidCallback? onTap,
        {bool danger = false, bool active = false, String? hint}) {
      final label = translate(key);
      final color = onTap == null
          ? Theme.of(context).disabledColor
          : danger
              ? scheme.error
              : active
                  ? scheme.primary
                  : scheme.onSurface;
      return Tooltip(
        message: hint ?? label,
        excludeFromSemantics: true,
        child: Semantics(
          button: true,
          enabled: onTap != null,
          value: hint,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 22, color: color),
                  const SizedBox(height: 4),
                  Flexible(
                    child: Text(label,
                        maxLines: 2,
                        textAlign: TextAlign.center,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyle(fontSize: 11, height: 1.2, color: color)),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final actions = [
      action(Icons.screen_rotation_outlined, 'Orientation', onOrientation,
          active: orientation != SessionOrientation.system,
          hint: translate(orientation.label)),
      if (onKeyboard != null)
        action(Icons.keyboard_outlined, 'Keyboard', onKeyboard)
      else
        action(Icons.visibility_outlined, 'View Mode', onDisplay),
      if (onMode != null)
        action(touchMode ? Icons.touch_app_outlined : Icons.mouse_outlined,
            touchMode ? 'Touch mode' : 'Mouse mode', onMode),
      if (onMobileActions != null)
        action(Icons.build_outlined, 'Mobile Actions', onMobileActions),
      if (onDisplay != null)
        action(Icons.desktop_windows_outlined, 'Display', onDisplay),
      action(Icons.chat_bubble_outline_rounded, 'Chat', onChat),
      action(Icons.more_horiz, 'More', onMore),
    ];
    return Material(
      color: scheme.surface,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: heightOf(context),
          child: LayoutBuilder(builder: (context, bounds) {
            // Give longer labels space without taking the two pinned actions
            // off screen. Leave at least one whole scrollable action visible.
            final width = ((bounds.maxWidth - 24) / (actions.length + 2))
                .clamp(48.0, 120.0)
                .toDouble();
            final maxPinned =
                ((bounds.maxWidth - 48) / 2).clamp(width, 144.0).toDouble();
            Widget slot(Widget child, {bool pinned = false}) => ConstrainedBox(
                  constraints: BoxConstraints(
                      minWidth: width, maxWidth: pinned ? maxPinned : 160),
                  child: child,
                );
            return Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: actions.map(slot).toList(),
                    ),
                  ),
                ),
                slot(action(Icons.expand_more, 'Hide Toolbar', onHide),
                    pinned: true),
                slot(
                    action(Icons.power_settings_new, 'Disconnect', onDisconnect,
                        danger: true),
                    pinned: true),
              ],
            );
          }),
        ),
      ),
    );
  }
}
