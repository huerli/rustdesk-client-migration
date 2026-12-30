import 'package:flutter/material.dart';

import 'client_palette.dart';

/// A shared heading for secondary dialogs on phones and desktop.
class ClientDialogTitle extends StatelessWidget {
  const ClientDialogTitle({
    super.key,
    required this.icon,
    required this.title,
    this.danger = false,
    this.subtitle,
  });

  final IconData icon;
  final Widget title;
  final bool danger;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    return Row(children: [
      Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: danger ? p.dangerBg : p.primaryBg,
          border: Border.all(color: danger ? p.dangerBorder : p.primaryBorder),
          borderRadius: BorderRadius.circular(11),
        ),
        child: Icon(icon, size: 20, color: danger ? p.danger : p.primaryFg),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DefaultTextStyle.merge(
              style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w700, color: p.title),
              child: title,
            ),
            if (subtitle?.isNotEmpty == true)
              Text(subtitle!, style: TextStyle(fontSize: 12, color: p.muted)),
          ],
        ),
      ),
    ]);
  }
}

/// Keep the subject of a confirmation separate from the action and warning.
class ClientDialogTarget extends StatelessWidget {
  const ClientDialogTarget({
    super.key,
    required this.name,
    this.detail,
    this.icon = Icons.devices_rounded,
  });

  final String name;
  final String? detail;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final desktop = p is DesktopPalette;
    return Container(
      padding: desktop
          ? const EdgeInsets.symmetric(horizontal: 10, vertical: 7)
          : const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: p.subtleSurface,
        border: Border.all(color: p.border),
        borderRadius: BorderRadius.circular(desktop ? 7 : 11),
      ),
      child: Row(children: [
        Icon(icon, size: desktop ? 16 : 20, color: p.muted),
        const SizedBox(width: 10),
        Expanded(
            child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (name.isNotEmpty)
              Text(name,
                  style: TextStyle(
                      color: p.title,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
            if (detail?.isNotEmpty == true)
              Text(detail!,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(color: p.label, fontSize: 13)),
          ],
        )),
      ]),
    );
  }
}
