import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/widgets/client_palette.dart';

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
    this.quickShortcutsOpen = false,
    this.onQuickShortcuts,
    this.displayCount = 1,
    this.currentDisplay = 0,
    this.onSwitchDisplay,
    this.onLongPressSwitchDisplay,
    required this.onMode,
    required this.onMobileActions,
    required this.onDisplay,
    required this.onFit,
    required this.onMore,
    required this.onHide,
    required this.onDisconnect,
  });

  final bool touchMode;
  final SessionOrientation orientation;
  final VoidCallback onOrientation;
  final VoidCallback? onKeyboard;
  final bool quickShortcutsOpen;
  final VoidCallback? onQuickShortcuts;
  final int displayCount;
  final int currentDisplay;
  final VoidCallback? onSwitchDisplay;
  final VoidCallback? onLongPressSwitchDisplay;
  final VoidCallback? onMode;
  final VoidCallback? onMobileActions;
  final VoidCallback? onDisplay;
  final VoidCallback? onFit;
  final VoidCallback onMore;
  final VoidCallback? onHide;
  final VoidCallback onDisconnect;

  static double heightOf(BuildContext context) =>
      (34 + MediaQuery.textScalerOf(context).scale(11) * 2.4)
          .clamp(60.0, 114.0)
          .toDouble();

  @override
  Widget build(BuildContext context) {
    const scheme = ClientPalette(true);
    Widget action(IconData icon, String key, VoidCallback? onTap,
        {bool danger = false,
        bool active = false,
        String? hint,
        String? rawLabel,
        VoidCallback? onLongPress}) {
      final label = rawLabel ?? translate(key);
      final color = onTap == null
          ? scheme.label
          : danger
              ? scheme.danger
              : active
                  ? scheme.primaryFg
                  : scheme.title;
      return Tooltip(
        message: hint ?? label,
        excludeFromSemantics: true,
        child: Semantics(
          button: true,
          enabled: onTap != null,
          value: hint,
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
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
      if (onKeyboard != null)
        action(Icons.keyboard_outlined, 'Keyboard', onKeyboard),
      if (onQuickShortcuts != null)
        action(Icons.bolt_rounded, 'Shortcuts', onQuickShortcuts,
            active: quickShortcutsOpen, hint: translate('Quick shortcuts')),
      if (onMode != null)
        action(touchMode ? Icons.touch_app_outlined : Icons.mouse_outlined,
            touchMode ? 'Touch' : 'Mouse', onMode,
            hint: translate(touchMode ? 'Touch mode' : 'Mouse mode')),
      if (onMobileActions != null)
        action(Icons.phone_android_rounded, 'Mobile Actions', onMobileActions),
      if (onSwitchDisplay != null && displayCount > 1)
        action(
          Icons.desktop_windows_outlined,
          'Switch screen',
          onSwitchDisplay,
          onLongPress: onLongPressSwitchDisplay,
          active: true,
          rawLabel:
              '${translate('Switch screen')} ${(currentDisplay >= 0 ? currentDisplay : 0) + 1}/$displayCount',
          hint: translate('Switch display'),
        ),
      if (onFit != null)
        action(Icons.fit_screen_outlined, 'Fit', onFit,
            hint: translate('Scale adaptive')),
      if (onKeyboard == null && onDisplay != null && onSwitchDisplay == null)
        action(Icons.desktop_windows_outlined, 'Display', onDisplay),
      action(orientation.icon, orientation.label, onOrientation,
          hint: translate('Screen orientation'),
          active: orientation != SessionOrientation.system),
      action(Icons.more_horiz, 'More', onMore),
    ];
    return SafeArea(
      top: false,
      left: false,
      right: false,
      child: SizedBox(
        height: heightOf(context),
        child: Center(
            child: Container(
          constraints: const BoxConstraints(maxWidth: 700),
          padding: const EdgeInsets.symmetric(horizontal: 4),
          margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
              color: ClientPalette.sessionBar.withOpacity(0.90),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: scheme.strongBorder),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x66000000),
                  blurRadius: 14,
                  offset: Offset(0, 4),
                ),
              ]),
          child: Material(
                type: MaterialType.transparency,
                child: LayoutBuilder(builder: (context, bounds) {
                  final pin = (bounds.maxWidth / 3).clamp(0.0, 48.0).toDouble();
                  final labelSize = MediaQuery.textScalerOf(context).scale(11);
                  final ideal = labelSize <= 13 ? 48.0 : labelSize * 4.2;
                  final width = ((bounds.maxWidth - pin) / (actions.length + 1))
                      .clamp(ideal.clamp(48.0, 104.0), 120.0)
                      .toDouble();
                  return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                            child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final item in actions)
                                  SizedBox(width: width, child: item),
                              ]),
                        )),
                        SizedBox(
                            width: width.clamp(pin, bounds.maxWidth * .4),
                            child: action(Icons.power_settings_new,
                                width < 58 ? 'End' : 'Disconnect', onDisconnect,
                                hint: translate('Disconnect'), danger: true)),
                        IconButton(
                            icon:
                                const Icon(Icons.expand_more_rounded, size: 20),
                            constraints: BoxConstraints.tightFor(width: pin),
                            padding: EdgeInsets.zero,
                            color: scheme.muted,
                            disabledColor: scheme.label,
                            tooltip: translate('Hide Toolbar'),
                            onPressed: onHide),
                      ]);
                }),
              ),
            )),
      ),
    );
  }
}

/// In-session labels are never input targets. Pointer coordinates remain in
/// the original canvas, including while the keyboard or toolbar is animated.
class SessionLabel extends StatelessWidget {
  final String text;
  final bool connected;
  const SessionLabel(this.text, {super.key, this.connected = false});

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
              color: const Color(0xd9141c2b),
              border: Border.all(color: Colors.white12),
              borderRadius: BorderRadius.circular(9)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (connected) ...[
                const Icon(Icons.circle, size: 8, color: Color(0xff4ade80)),
                const SizedBox(width: 7),
              ],
              Flexible(
                  child: Text(text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w500))),
            ]),
          ),
        ),
      );
}

class SessionAppBar extends StatelessWidget implements PreferredSizeWidget {
  final String title;
  final String device;
  final VoidCallback onClose;
  final List<Widget> actions;
  final bool dark;

  const SessionAppBar(
      {super.key,
      required this.title,
      required this.device,
      required this.onClose,
      this.actions = const [],
      this.dark = true});

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final p = dark ? const ClientPalette(true) : ClientPalette.of(context);
    return AppBar(
      centerTitle: false,
      titleSpacing: 0,
      elevation: 0,
      backgroundColor: p.surface,
      foregroundColor: p.title,
      surfaceTintColor: Colors.transparent,
      leading: BackButton(onPressed: onClose),
      title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(translate(title),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 16, fontWeight: FontWeight.w600, color: p.title)),
        if (MediaQuery.textScalerOf(context).scale(12) < 17)
          Text(device,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: p.muted)),
      ]),
      actions: actions,
      bottom: PreferredSize(
          preferredSize: Size.zero,
          child: Divider(color: p.strongBorder, height: 1)),
    );
  }
}
