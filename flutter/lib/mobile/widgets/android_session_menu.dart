import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../common/widgets/client_palette.dart';

/// The header stays still while the list scrolls. A separate storage key per
/// level restores the parent's position when returning from a sub-menu.
class AndroidSessionMenu extends StatelessWidget {
  const AndroidSessionMenu({
    super.key,
    required this.title,
    required this.children,
    this.onBack,
    this.session = true,
    this.badge,
  });

  final String title;
  final List<Widget> children;
  final VoidCallback? onBack;
  final bool session;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final size = MediaQuery.sizeOf(context);
    final portrait = size.width <= size.height;
    final compact = size.height <= 340;
    final inset = MediaQuery.viewInsetsOf(context);
    final bar = (34 + MediaQuery.textScalerOf(context).scale(11) * 2.4)
        .clamp(60.0, 114.0)
        .toDouble();
    final reserve =
        session && !portrait && size.height - inset.vertical > bar + 156;
    final edge =
        session ? (size.width * .065).clamp(10.0, 60.0).toDouble() : 12.0;
    final radius = portrait
        ? const BorderRadius.vertical(top: Radius.circular(20))
        : BorderRadius.circular(16);
    final maxHeight = portrait
        ? size.height * .73
        : math.min(session ? 312.0 : 480.0, size.height - 12);
    final header = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragEnd: portrait
          ? (e) {
              if ((e.primaryVelocity ?? 0) > 180) Navigator.of(context).pop();
            }
          : null,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (portrait)
          Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(top: 8),
              decoration: BoxDecoration(
                  color: p.strongBorder,
                  borderRadius: BorderRadius.circular(4))),
        Padding(
          padding: EdgeInsetsDirectional.only(
              start: onBack == null ? 16 : 2, end: 4),
          child: Row(children: [
            if (onBack != null) BackButton(onPressed: onBack, color: p.label),
            Expanded(
              child: Semantics(
                header: true,
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: p.title)),
              ),
            ),
            if (badge != null && size.width > 300)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                    color: p.primaryBg, borderRadius: BorderRadius.circular(7)),
                child: Text(badge!,
                    style: TextStyle(color: p.primaryFg, fontSize: 12)),
              ),
            IconButton(
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              style: IconButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              onPressed: () => Navigator.of(context).pop(),
              icon: Icon(Icons.close_rounded, color: p.label),
            ),
          ]),
        ),
      ]),
    );
    return PopScope(
      canPop: onBack == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) onBack?.call();
      },
      child: Dialog(
        alignment:
            portrait ? Alignment.bottomCenter : AlignmentDirectional.bottomEnd,
        insetPadding: portrait
            ? EdgeInsets.zero
            : EdgeInsetsDirectional.fromSTEB(10, 6, edge, reserve ? bar + 6 : 8)
                .resolve(Directionality.of(context)),
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 10,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: p.strongBorder),
        ),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: portrait ? double.infinity : (session ? 418 : 346),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: math.max(0.0, maxHeight)),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              header,
              Flexible(
                child: Scrollbar(
                  child: SingleChildScrollView(
                    key: PageStorageKey<String>(title),
                    padding: EdgeInsets.fromLTRB(12, 0, 12, compact ? 4 : 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: children,
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Let long labels take another line, and use fewer columns for large text.
/// Each group has its own width budget and keeps the original reading order.
class SessionMenuGroup extends StatelessWidget {
  const SessionMenuGroup({
    super.key,
    required this.children,
    this.columns = 2,
    this.minWidth = 148,
    this.spacing = 6,
  });

  final List<Widget> children;
  final int columns;
  final double minWidth;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(builder: (context, bounds) {
      final factor =
          math.max(1.0, MediaQuery.textScalerOf(context).scale(13) / 13);
      final fit =
          ((bounds.maxWidth + spacing) / (minWidth * factor + spacing)).floor();
      final count =
          math.max(1, math.min(fit, math.min(columns, children.length)));
      final width = (bounds.maxWidth - (count - 1) * spacing) / count;
      return Wrap(
        spacing: spacing,
        runSpacing: 2,
        children: [
          for (final child in children) SizedBox(width: width, child: child)
        ],
      );
    });
  }
}

class SessionMenuButton extends StatelessWidget {
  const SessionMenuButton({
    super.key,
    required this.child,
    required this.onPressed,
    this.icon,
    this.trailing,
    this.suffix,
    this.danger = false,
    this.tile = false,
    this.selected,
  });

  final Widget child;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Widget? trailing;
  final Widget? suffix;
  final bool danger;
  final bool tile;
  final bool? selected;

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final active = selected == true;
    final color = danger
        ? p.danger
        : active
            ? p.primaryFg
            : p.title;
    final label = DefaultTextStyle.merge(
      style: TextStyle(
          fontSize: 13,
          fontWeight: active ? FontWeight.w600 : FontWeight.w500,
          height: 1.35,
          color: color),
      textAlign: tile ? TextAlign.center : TextAlign.start,
      child: child,
    );
    final radius = BorderRadius.circular(10);
    final button = Material(
      color: active
          ? p.primaryBg
          : tile
              ? p.subtleSurface
              : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: active ? BorderSide(color: p.primaryBorder) : BorderSide.none,
      ),
      child: InkWell(
        onTap: onPressed,
        borderRadius: radius,
        child: Container(
          alignment: Alignment.center,
          constraints: const BoxConstraints(minHeight: 44),
          padding: EdgeInsets.symmetric(horizontal: tile ? 4 : 6, vertical: 5),
          child: tile
              ? Column(mainAxisSize: MainAxisSize.min, children: [
                  if (icon != null) ...[
                    Icon(icon,
                        size: 21, color: danger ? p.danger : p.primaryFg),
                    const SizedBox(height: 4),
                  ],
                  label,
                ])
              : Row(children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18, color: danger ? p.danger : p.label),
                    const SizedBox(width: 8),
                  ],
                  Expanded(child: label),
                  if (suffix != null) suffix!,
                ]),
        ),
      ),
    );
    final target = Semantics(
      button: true,
      selected: selected,
      enabled: onPressed != null,
      child: Opacity(opacity: onPressed == null ? .5 : 1, child: button),
    );
    // A trailing pencil is an independent hit target (edit vs enter password).
    return trailing == null
        ? target
        : Row(children: [Expanded(child: target), trailing!]);
  }
}
