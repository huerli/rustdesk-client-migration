import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/client_palette.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';

import 'tabbar_widget.dart';

/// Commands shared by desktop session windows. Use each tab's normal close
/// handler so confirmation, audit and cleanup always follow the original path.
class DesktopSessionHeader extends StatelessWidget {
  final DesktopTabController controller;
  final String tabKey;
  final String peerId;
  final String title;
  final IconData icon;
  final List<Widget> actions;
  const DesktopSessionHeader({
    super.key,
    required this.controller,
    required this.tabKey,
    required this.peerId,
    required this.title,
    required this.icon,
    this.actions = const [],
  });

  void _disconnect() {
    final tabs = controller.state.value.tabs;
    final index = tabs.indexWhere((tab) => tab.key == tabKey);
    if (index < 0 || !tabs[index].closable) return;
    final close = tabs[index].onTabCloseButton;
    if (close != null) {
      close();
    } else {
      controller.remove(index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    return Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
            color: p.trackSurface,
            border: Border(bottom: BorderSide(color: p.border))),
        child: LayoutBuilder(builder: (context, bounds) {
          final wide = bounds.maxWidth >= 720 &&
              MediaQuery.textScalerOf(context).scale(12) < 16;
          return Row(children: [
            if (isDesktop) ...[
              Tooltip(
                  message: translate('Back to home'),
                  child: InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => rustDeskWinManager.call(
                          WindowType.Main, kWindowMainWindowOnTop, ''),
                      child: Container(
                          height: 24,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: p.border)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.arrow_back_ios_new_rounded,
                                color: p.label, size: 12),
                            if (wide) ...[
                              const SizedBox(width: 6),
                              ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(maxWidth: 108),
                                  child: Text(translate('Back to home'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 12, color: p.body))),
                            ],
                          ])))),
              const SizedBox(width: 9),
            ],
            Icon(icon, size: 16, color: p.primaryFg),
            const SizedBox(width: 7),
            Expanded(
                child: Tooltip(
                    message: peerId,
                    child: Text.rich(
                        TextSpan(children: [
                          TextSpan(
                              text: translate(title),
                              style: TextStyle(
                                  fontWeight: FontWeight.w600, color: p.title)),
                          TextSpan(
                              text: '   $peerId',
                              style: TextStyle(
                                  color: p.muted,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ])),
                        ]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12)))),
            if (actions.isNotEmpty)
              ConstrainedBox(
                  constraints: BoxConstraints(
                      maxWidth: bounds.maxWidth * (wide ? .35 : .44)),
                  child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      primary: false,
                      child: Row(
                          mainAxisSize: MainAxisSize.min, children: actions))),
            const SizedBox(width: 8),
            Tooltip(
                message: translate('Disconnect'),
                child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        foregroundColor: p.danger,
                        minimumSize: const Size(30, 30),
                        padding: const EdgeInsets.symmetric(horizontal: 9),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        side: BorderSide.none,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(7))),
                    onPressed: _disconnect,
                    child: wide
                        ? ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 96),
                            child: Text(translate('Disconnect'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 12, fontWeight: FontWeight.w600)))
                        : const Icon(Icons.power_settings_new_rounded,
                            size: 15))),
          ]);
        }));
  }
}
