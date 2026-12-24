import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shared Slate desktop palette & controls matching desktop_home_page,
/// desktop_setting_page, peer_card, and account_devices.
class DesktopUiPalette {
  final bool dark;
  const DesktopUiPalette(this.dark);

  factory DesktopUiPalette.of(BuildContext context) =>
      DesktopUiPalette(Theme.of(context).brightness == Brightness.dark);

  static const Color accent = Color(0xFF2563EB);
  static const Color accentHover = Color(0xFF1D4ED8);

  Color get surface => dark ? const Color(0xFF181E29) : Colors.white;
  Color get subtleSurface =>
      dark ? const Color(0xFF131822) : const Color(0xFFF8FAFC);
  Color get recessedSurface =>
      dark ? const Color(0xFF11151D) : const Color(0xFFF4F7FB);
  Color get trackSurface =>
      dark ? const Color(0xFF12161E) : const Color(0xFFF3F6FA);
  Color get elevatedControl =>
      dark ? const Color(0xFF1E2533) : Colors.white;
  Color get controlHover =>
      dark ? const Color(0xFF263042) : const Color(0xFFEEF2F7);

  Color get border =>
      dark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
  Color get strongBorder =>
      dark ? const Color(0xFF374258) : const Color(0xFFCBD5E1);

  Color get title =>
      dark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
  Color get body =>
      dark ? const Color(0xFFCBD5E1) : const Color(0xFF334155);
  Color get label =>
      dark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
  Color get muted =>
      dark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

  Color get primaryBg =>
      dark ? const Color(0x2E2563EB) : const Color(0xFFEFF6FF);
  Color get primaryBorder =>
      dark ? const Color(0x663B82F6) : const Color(0xFFBFDBFE);
  Color get primaryFg =>
      dark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8);

  Color get successBg =>
      dark ? const Color(0x2410B981) : const Color(0xFFECFDF5);
  Color get successBorder =>
      dark ? const Color(0x4734D399) : const Color(0xFFA7F3D0);
  Color get successFg =>
      dark ? const Color(0xFF34D399) : const Color(0xFF059669);

  Color get warningBg =>
      dark ? const Color(0x24F59E0B) : const Color(0xFFFFFBEB);
  Color get warningBorder =>
      dark ? const Color(0x4DFBBF24) : const Color(0xFFFDE68A);
  Color get warningFg =>
      dark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);

  Color get danger =>
      dark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
  Color get dangerSolid =>
      dark ? const Color(0xFFDC2626) : const Color(0xFFDC2626);
  Color get dangerBg =>
      dark ? const Color(0x26DC2626) : const Color(0xFFFEF2F2);
  Color get dangerBorder =>
      dark ? const Color(0x55F87171) : const Color(0xFFFECACA);
}

enum DesktopBadgeTone { neutral, primary, success, warning, danger }

class DesktopBadge extends StatelessWidget {
  final String text;
  final DesktopBadgeTone tone;
  final bool showDot;
  final bool monospace;
  final IconData? icon;

  const DesktopBadge({
    super.key,
    required this.text,
    this.tone = DesktopBadgeTone.neutral,
    this.showDot = false,
    this.monospace = false,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final Color bg;
    final Color border;
    final Color fg;
    switch (tone) {
      case DesktopBadgeTone.primary:
        bg = p.primaryBg;
        border = p.primaryBorder;
        fg = p.primaryFg;
        break;
      case DesktopBadgeTone.success:
        bg = p.successBg;
        border = p.successBorder;
        fg = p.successFg;
        break;
      case DesktopBadgeTone.warning:
        bg = p.warningBg;
        border = p.warningBorder;
        fg = p.warningFg;
        break;
      case DesktopBadgeTone.danger:
        bg = p.dangerBg;
        border = p.dangerBorder;
        fg = p.danger;
        break;
      case DesktopBadgeTone.neutral:
        bg = p.dark ? const Color(0xFF1E2533) : const Color(0xFFF1F5F9);
        border = p.dark ? const Color(0xFF2E384D) : const Color(0xFFE2E8F0);
        fg = p.muted;
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(shape: BoxShape.circle, color: fg),
            ),
            const SizedBox(width: 5),
          ],
          if (icon != null) ...[
            Icon(icon, size: 11.5, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: fg,
              fontFamily: monospace ? 'Consolas' : null,
              fontFeatures:
                  monospace ? const [FontFeature.tabularFigures()] : null,
            ),
          ),
        ],
      ),
    );
  }
}

enum DesktopButtonVariant { primary, softPrimary, secondary, danger, dangerOutline, ghost }

class DesktopButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final DesktopButtonVariant variant;
  final double height;
  final bool expand;
  final String? tooltip;

  const DesktopButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.variant = DesktopButtonVariant.secondary,
    this.height = 32,
    this.expand = false,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final disabled = onPressed == null;

    final Color bg;
    final Color fg;
    final Color? borderColor;

    switch (variant) {
      case DesktopButtonVariant.primary:
        bg = disabled
            ? DesktopUiPalette.accent.withOpacity(0.45)
            : DesktopUiPalette.accent;
        fg = Colors.white;
        borderColor = null;
        break;
      case DesktopButtonVariant.softPrimary:
        bg = p.primaryBg;
        fg = disabled ? p.primaryFg.withOpacity(0.5) : p.primaryFg;
        borderColor = p.primaryBorder;
        break;
      case DesktopButtonVariant.danger:
        bg = disabled ? p.dangerSolid.withOpacity(0.45) : p.dangerSolid;
        fg = Colors.white;
        borderColor = null;
        break;
      case DesktopButtonVariant.dangerOutline:
        bg = p.elevatedControl;
        fg = disabled ? p.danger.withOpacity(0.45) : p.danger;
        borderColor = p.danger.withOpacity(disabled ? 0.25 : 0.5);
        break;
      case DesktopButtonVariant.ghost:
        bg = Colors.transparent;
        fg = disabled ? p.muted.withOpacity(0.5) : p.body;
        borderColor = null;
        break;
      case DesktopButtonVariant.secondary:
        bg = p.elevatedControl;
        fg = disabled ? p.muted.withOpacity(0.55) : p.title;
        borderColor = p.strongBorder;
        break;
    }

    final child = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 14.5, color: fg),
          const SizedBox(width: 5),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: fg,
            ),
          ),
        ),
      ],
    );

    final style = ButtonStyle(
      elevation: const WidgetStatePropertyAll(0),
      shadowColor: const WidgetStatePropertyAll(Colors.transparent),
      minimumSize: WidgetStatePropertyAll(Size(0, height)),
      maximumSize: WidgetStatePropertyAll(Size(double.infinity, height)),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 12)),
      backgroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.hovered) && !disabled) {
          switch (variant) {
            case DesktopButtonVariant.primary:
              return DesktopUiPalette.accentHover;
            case DesktopButtonVariant.softPrimary:
              return p.dark
                  ? const Color(0x472563EB)
                  : const Color(0xFFDBEAFE);
            case DesktopButtonVariant.danger:
              return const Color(0xFFB91C1C);
            case DesktopButtonVariant.dangerOutline:
              return p.dangerBg;
            case DesktopButtonVariant.ghost:
            case DesktopButtonVariant.secondary:
              return p.controlHover;
          }
        }
        return bg;
      }),
      foregroundColor: WidgetStatePropertyAll(fg),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(7),
          side: borderColor == null
              ? BorderSide.none
              : BorderSide(color: borderColor, width: 1),
        ),
      ),
    );

    Widget btn = SizedBox(
      height: height,
      width: expand ? double.infinity : null,
      child: TextButton(
        onPressed: onPressed,
        style: style,
        child: child,
      ),
    );

    if (tooltip != null && tooltip!.isNotEmpty) {
      btn = Tooltip(message: tooltip!, child: btn);
    }
    return btn;
  }
}

class DesktopFieldLabel extends StatelessWidget {
  final String text;
  final Widget? trailing;

  const DesktopFieldLabel(this.text, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: p.label,
              ),
            ),
          ),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

InputDecoration desktopInputDecoration(
  BuildContext context, {
  String? hintText,
  String? errorText,
  Widget? prefixIcon,
  Widget? suffixIcon,
  EdgeInsetsGeometry? contentPadding,
}) {
  final p = DesktopUiPalette.of(context);
  final hasError = errorText != null && errorText.isNotEmpty;
  return InputDecoration(
    isDense: true,
    filled: true,
    fillColor: p.recessedSurface,
    hintText: hintText,
    hintStyle: TextStyle(fontSize: 12.5, color: p.muted.withOpacity(0.8)),
    errorText: hasError ? errorText : null,
    errorMaxLines: 3,
    errorStyle: TextStyle(fontSize: 11.5, color: p.danger, height: 1.3),
    prefixIcon: prefixIcon,
    prefixIconConstraints: prefixIcon != null
        ? const BoxConstraints(minWidth: 34, minHeight: 34)
        : null,
    suffixIcon: suffixIcon,
    suffixIconConstraints: suffixIcon != null
        ? const BoxConstraints(minWidth: 34, minHeight: 34)
        : null,
    contentPadding: contentPadding ??
        const EdgeInsets.symmetric(horizontal: 11, vertical: 9.5),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: BorderSide(color: p.strongBorder, width: 1),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: BorderSide(color: p.strongBorder, width: 1),
    ),
    disabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: BorderSide(color: p.border, width: 1),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: const BorderSide(color: DesktopUiPalette.accent, width: 1.3),
    ),
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: BorderSide(color: p.danger, width: 1),
    ),
    focusedErrorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: BorderSide(color: p.danger, width: 1.3),
    ),
  );
}

class DesktopSegmentOption<T> {
  final T value;
  final String label;
  final IconData? icon;

  const DesktopSegmentOption(this.value, this.label, {this.icon});
}

class DesktopSegmentedTabs<T> extends StatelessWidget {
  final List<DesktopSegmentOption<T>> options;
  final T value;
  final ValueChanged<T>? onChanged;
  final bool expand;
  final bool enabled;

  const DesktopSegmentedTabs({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.expand = false,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final interactive = enabled && onChanged != null;

    Widget buildItem(DesktopSegmentOption<T> opt) {
      final active = opt.value == value;
      final fg = active
          ? (interactive ? p.primaryFg : p.primaryFg.withOpacity(0.55))
          : (interactive ? p.label : p.muted.withOpacity(0.5));
      final item = MouseRegion(
        cursor: interactive
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: interactive && !active ? () => onChanged!(opt.value) : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
            decoration: BoxDecoration(
              color: active ? p.surface : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              boxShadow: active
                  ? [
                      BoxShadow(
                        color: Colors.black.withOpacity(p.dark ? 0.25 : 0.07),
                        blurRadius: 3,
                        offset: const Offset(0, 1),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (opt.icon != null) ...[
                  Icon(opt.icon, size: 13.5, color: fg),
                  const SizedBox(width: 5),
                ],
                Flexible(
                  child: Text(
                    opt.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return expand ? Expanded(child: item) : item;
    }

    return Container(
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: p.trackSurface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.border, width: 1),
      ),
      child: expand
          ? Row(children: [for (final opt in options) buildItem(opt)])
          : Wrap(
              spacing: 2,
              runSpacing: 2,
              children: [for (final opt in options) buildItem(opt)],
            ),
    );
  }
}

class DesktopToggleChip extends StatelessWidget {
  final String label;
  final bool selected;
  final ValueChanged<bool>? onSelected;

  const DesktopToggleChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final enabled = onSelected != null;
    final bg = selected ? p.primaryBg : p.elevatedControl;
    final border = selected ? p.primaryBorder : p.strongBorder;
    final fg = selected
        ? (enabled ? p.primaryFg : p.primaryFg.withOpacity(0.55))
        : (enabled ? p.body : p.muted.withOpacity(0.55));

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          hoverColor: Colors.transparent,
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          onTap: enabled ? () => onSelected!(!selected) : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: border, width: 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected) ...[
                  Icon(Icons.check_rounded, size: 13.5, color: fg),
                  const SizedBox(width: 4),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class DesktopCopyField extends StatelessWidget {
  final String label;
  final String value;
  final String copyTooltip;

  const DesktopCopyField({
    super.key,
    required this.label,
    required this.value,
    this.copyTooltip = '复制',
  });

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: p.recessedSurface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: p.muted,
                  ),
                ),
              ),
              if (value.isNotEmpty)
                Tooltip(
                  message: copyTooltip,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(5),
                    onTap: () async {
                      await Clipboard.setData(ClipboardData(text: value));
                      BotToast.showText(text: '已复制');
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.content_copy_rounded,
                              size: 12.5, color: p.primaryFg),
                          const SizedBox(width: 4),
                          Text(
                            '复制',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: p.primaryFg,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          SelectableText(
            value,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              fontFamily: 'Consolas',
              color: p.title,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }
}

class DesktopCleanSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const DesktopCleanSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final enabled = onChanged != null;
    return SizedBox(
      height: 26,
      child: Transform.scale(
        scale: 0.82,
        alignment: Alignment.centerRight,
        child: Switch(
          value: value,
          onChanged: onChanged,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          thumbColor: WidgetStateProperty.resolveWith((states) {
            if (!enabled) {
              return p.dark
                  ? const Color(0xFF64748B)
                  : const Color(0xFFF1F5F9);
            }
            return Colors.white;
          }),
          trackColor: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            if (!enabled) {
              return selected
                  ? DesktopUiPalette.accent.withOpacity(0.4)
                  : p.border;
            }
            return selected ? DesktopUiPalette.accent : p.strongBorder;
          }),
        ),
      ),
    );
  }
}

class DesktopCheckboxRow extends StatelessWidget {
  final bool value;
  final String label;
  final String? subtitle;
  final ValueChanged<bool>? onChanged;

  const DesktopCheckboxRow({
    super.key,
    required this.value,
    required this.label,
    this.subtitle,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final enabled = onChanged != null;
    return Material(
      color: p.subtleSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: p.border, width: 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        hoverColor: DesktopUiPalette.accent.withOpacity(0.05),
        onTap: enabled ? () => onChanged!(!value) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: Checkbox(
                  value: value,
                  onChanged: enabled ? (v) => onChanged!(v == true) : null,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: enabled ? p.title : p.muted,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: TextStyle(fontSize: 11.5, color: p.muted),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DesktopErrorBanner extends StatelessWidget {
  final String message;

  const DesktopErrorBanner({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: p.dangerBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.dangerBorder, width: 1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.error_outline_rounded, size: 15, color: p.danger),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: SelectableText(
              message,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: p.danger,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class DesktopDialogShell extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final String? badgeText;
  final bool badgeMonospace;
  final bool destructiveHeader;
  final double width;
  final Widget body;
  final List<Widget>? actions;
  final Widget? leadingFooter;
  final bool loading;
  final VoidCallback? onClose;

  const DesktopDialogShell({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.badgeText,
    this.badgeMonospace = false,
    this.destructiveHeader = false,
    this.width = 500,
    required this.body,
    this.actions,
    this.leadingFooter,
    this.loading = false,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final closeAction = onClose ?? () => Navigator.of(context).maybePop();
    final iconBg = destructiveHeader ? p.dangerBg : p.primaryBg;
    final iconBorder = destructiveHeader ? p.dangerBorder : p.primaryBorder;
    final iconFg = destructiveHeader ? p.danger : p.primaryFg;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): closeAction,
      },
      child: Focus(
        autofocus: true,
        child: Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: width,
              maxHeight: MediaQuery.sizeOf(context).height * 0.86,
            ),
            child: Container(
              width: width,
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: p.border, width: 1),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(p.dark ? 0.45 : 0.14),
                    blurRadius: 28,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                clipBehavior: Clip.antiAlias,
                child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.fromLTRB(18, 14, 12, 13),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: p.border, width: 1),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: iconBg,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: iconBorder, width: 1),
                          ),
                          alignment: Alignment.center,
                          child: Icon(icon, size: 16, color: iconFg),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w700,
                                        color: p.title,
                                      ),
                                    ),
                                  ),
                                  if (badgeText != null &&
                                      badgeText!.isNotEmpty) ...[
                                    const SizedBox(width: 8),
                                    DesktopBadge(
                                      text: badgeText!,
                                      monospace: badgeMonospace,
                                    ),
                                  ],
                                ],
                              ),
                              if (subtitle != null &&
                                  subtitle!.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  subtitle!,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: p.muted,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        _DialogCloseButton(onTap: closeAction),
                      ],
                    ),
                  ),
                  if (loading)
                    const LinearProgressIndicator(
                      minHeight: 2,
                      backgroundColor: Colors.transparent,
                      valueColor:
                          AlwaysStoppedAnimation<Color>(DesktopUiPalette.accent),
                    ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 15, 18, 16),
                      child: body,
                    ),
                  ),
                  if ((actions != null && actions!.isNotEmpty) ||
                      leadingFooter != null)
                    Container(
                      padding: const EdgeInsets.fromLTRB(18, 11, 18, 12),
                      decoration: BoxDecoration(
                        color: p.subtleSurface,
                        border: Border(
                          top: BorderSide(color: p.border, width: 1),
                        ),
                      ),
                      child: Row(
                        children: [
                          if (leadingFooter != null) leadingFooter!,
                          const Spacer(),
                          if (actions != null)
                            for (int i = 0; i < actions!.length; i++) ...[
                              if (i > 0) const SizedBox(width: 8),
                              actions![i],
                            ],
                        ],
                      ),
                    ),
                ],
              ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DialogCloseButton extends StatefulWidget {
  final VoidCallback onTap;
  const _DialogCloseButton({required this.onTap});

  @override
  State<_DialogCloseButton> createState() => _DialogCloseButtonState();
}

class _DialogCloseButtonState extends State<_DialogCloseButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: _hover ? p.controlHover : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          alignment: Alignment.center,
          child: Icon(
            Icons.close_rounded,
            size: 16,
            color: _hover ? p.title : p.muted,
          ),
        ),
      ),
    );
  }
}
