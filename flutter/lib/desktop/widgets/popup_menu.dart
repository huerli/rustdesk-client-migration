import 'dart:async';
import 'dart:core';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/client_palette.dart';
import 'package:flutter/rendering.dart' show RenderListBody;
import 'package:get/get.dart';

import '../../common.dart';
import './material_mod_popup_menu.dart' as mod_menu;

// https://stackoverflow.com/questions/68318314/flutter-popup-menu-inside-popup-menu
class PopupMenuChildrenItem<T> extends mod_menu.PopupMenuEntry<T> {
  const PopupMenuChildrenItem({
    key,
    this.height = kMinInteractiveDimension,
    this.padding,
    this.enabled,
    this.textStyle,
    this.onTap,
    this.dismissParentOnCanceled = false,
    this.useButtonLayout = false,
    this.position = mod_menu.PopupMenuPosition.overSide,
    this.offset = Offset.zero,
    required this.itemBuilder,
    required this.child,
  }) : super(key: key);

  final mod_menu.PopupMenuPosition position;
  final Offset offset;
  final TextStyle? textStyle;
  final EdgeInsets? padding;
  final RxBool? enabled;
  final void Function()? onTap;
  final bool dismissParentOnCanceled;
  final bool useButtonLayout;
  final List<mod_menu.PopupMenuEntry<T>> Function(BuildContext) itemBuilder;
  final Widget child;

  @override
  final double height;

  @override
  bool represents(T? value) => false;

  @override
  MyPopupMenuItemState<T, PopupMenuChildrenItem<T>> createState() =>
      MyPopupMenuItemState<T, PopupMenuChildrenItem<T>>(enabled?.value);
}

class MyPopupMenuItemState<T, W extends PopupMenuChildrenItem<T>>
    extends State<W> {
  RxBool enabled = true.obs;

  MyPopupMenuItemState(bool? e) {
    if (e != null) {
      enabled.value = e;
    }
  }

  @protected
  void handleTap(T value) {
    widget.onTap?.call();
    Navigator.pop<T>(context, value);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final PopupMenuThemeData popupMenuTheme = PopupMenuTheme.of(context);
    TextStyle style = widget.textStyle ??
        popupMenuTheme.textStyle ??
        theme.textTheme.titleMedium!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Obx(() => mod_menu.PopupMenuButton<T>(
              enabled: enabled.value,
              position: widget.position,
              offset: widget.offset,
              onSelected: handleTap,
              onCanceled: widget.dismissParentOnCanceled
                  ? () {
                      if (ModalRoute.of(context)?.isCurrent == true) {
                        Navigator.pop(context);
                      }
                    }
                  : null,
              itemBuilder: widget.itemBuilder,
              padding: EdgeInsets.zero,
              child: Builder(builder: (context) {
                final child = AnimatedDefaultTextStyle(
                  style: style,
                  duration: kThemeChangeDuration,
                  child: Container(
                    alignment: AlignmentDirectional.centerStart,
                    constraints: BoxConstraints(
                        minHeight: widget.height, maxHeight: widget.height),
                    padding: widget.useButtonLayout
                        ? EdgeInsets.zero
                        : (widget.padding ??
                            const EdgeInsets.symmetric(horizontal: 10)),
                    child: widget.child,
                  ),
                );
                if (!widget.useButtonLayout) return child;
                final onPressed = enabled.value
                    ? () => context
                        .findAncestorStateOfType<
                            mod_menu.PopupMenuButtonState<T>>()
                        ?.showButtonMenu()
                    : null;
                // The popup trigger owns keyboard focus; retain the menu button sizing.
                return ExcludeFocus(
                  child: TextButton(
                    onPressed: onPressed,
                    style: _desktopMenuPillStyle(
                      context,
                      height: widget.height,
                      padding: widget.padding,
                    ),
                    child: child,
                  ),
                );
              }),
            )),
      ),
    );
  }
}

ButtonStyle _desktopMenuPillStyle(
  BuildContext context, {
  required double height,
  EdgeInsets? padding,
  bool isDestructive = false,
  bool isOpen = false,
}) {
  final p = ClientPalette.of(context);
  return ButtonStyle(
    alignment: AlignmentDirectional.centerStart,
    minimumSize:
        WidgetStatePropertyAll(Size(0, isAndroid && height < 44 ? 44 : height)),
    visualDensity: VisualDensity.standard,
    side: WidgetStateProperty.resolveWith((states) => states
            .contains(WidgetState.focused)
        ? BorderSide(color: isDestructive ? p.danger : p.primaryFg, width: 2)
        : BorderSide.none),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    padding: MaterialStatePropertyAll(
      padding ?? const EdgeInsets.symmetric(horizontal: 10),
    ),
    shape: MaterialStatePropertyAll(
      RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(isDesktop ? 6 : 9)),
    ),
    overlayColor: const MaterialStatePropertyAll(Colors.transparent),
    splashFactory: NoSplash.splashFactory,
    backgroundColor: MaterialStateProperty.resolveWith((states) {
      if (states.contains(MaterialState.disabled)) {
        return Colors.transparent;
      }
      if (isOpen) {
        return p.primaryBg;
      }
      if (states.contains(MaterialState.hovered) ||
          states.contains(MaterialState.focused) ||
          states.contains(MaterialState.pressed)) {
        if (isDestructive) {
          return p.dangerBg;
        }
        return p.controlHover;
      }
      return Colors.transparent;
    }),
  );
}

class MenuConfig {
  // adapt to the screen height
  static const fontSize = 13.0;
  static const midPadding = 10.0;
  static const iconScale = 0.8;
  static const iconWidth = 12.0;
  static const iconHeight = 12.0;

  final double height;
  final double dividerHeight;
  final double? boxWidth;
  final Color commonColor;

  const MenuConfig(
      {required this.commonColor,
      this.height = kMinInteractiveDimension,
      this.dividerHeight = 16.0,
      this.boxWidth});
}

typedef DismissCallback = Function();

abstract class MenuEntryBase<T> {
  bool dismissOnClicked;
  DismissCallback? dismissCallback;
  RxBool? enabled;

  MenuEntryBase({
    this.dismissOnClicked = false,
    this.enabled,
    this.dismissCallback,
  });
  List<mod_menu.PopupMenuEntry<T>> build(BuildContext context, MenuConfig conf);

  TextStyle enabledStyle(BuildContext context) {
    return TextStyle(
      color: ClientPalette.of(context).title,
      fontSize: isAndroid ? 14 : MenuConfig.fontSize,
      fontWeight: FontWeight.w500,
    );
  }

  TextStyle disabledStyle() => const TextStyle(
        color: Color(0xFF94A3B8),
        fontSize: MenuConfig.fontSize,
        fontWeight: FontWeight.w500,
      );
}

class MenuEntryDivider<T> extends MenuEntryBase<T> {
  @override
  List<mod_menu.PopupMenuEntry<T>> build(
      BuildContext context, MenuConfig conf) {
    return [
      mod_menu.PopupMenuDivider(
        height: conf.dividerHeight,
      )
    ];
  }
}

class MenuEntryRadioOption {
  String text;
  String value;
  bool dismissOnClicked;
  RxBool? enabled;
  DismissCallback? dismissCallback;

  MenuEntryRadioOption({
    required this.text,
    required this.value,
    this.dismissOnClicked = false,
    this.enabled,
    this.dismissCallback,
  });
}

typedef RadioOptionsGetter = List<MenuEntryRadioOption> Function();
typedef RadioCurOptionGetter = Future<String> Function();
typedef RadioOptionSetter = Future<void> Function(
    String oldValue, String newValue);

class MenuEntryRadioUtils<T> {}

class MenuEntryRadios<T> extends MenuEntryBase<T> {
  final String text;
  final RadioOptionsGetter optionsGetter;
  final RadioCurOptionGetter curOptionGetter;
  final RadioOptionSetter optionSetter;
  final RxString _curOption = "".obs;
  final EdgeInsets? padding;

  MenuEntryRadios({
    required this.text,
    required this.optionsGetter,
    required this.curOptionGetter,
    required this.optionSetter,
    this.padding,
    dismissOnClicked = false,
    dismissCallback,
    RxBool? enabled,
  }) : super(
          dismissOnClicked: dismissOnClicked,
          enabled: enabled,
          dismissCallback: dismissCallback,
        ) {
    () async {
      _curOption.value = await curOptionGetter();
    }();
  }

  List<MenuEntryRadioOption> get options => optionsGetter();
  RxString get curOption => _curOption;
  setOption(String option) async {
    await optionSetter(_curOption.value, option);
    if (_curOption.value != option) {
      final opt = await curOptionGetter();
      if (_curOption.value != opt) {
        _curOption.value = opt;
      }
    }
  }

  mod_menu.PopupMenuEntry<T> _buildMenuItem(
      BuildContext context, MenuConfig conf, MenuEntryRadioOption opt) {
    Widget getTextChild() {
      final enabledTextChild = Text(
        opt.text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: enabledStyle(context),
      );
      final disabledTextChild = Text(
        opt.text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: disabledStyle(),
      );
      if (opt.enabled == null) {
        return enabledTextChild;
      } else {
        return Obx(
            () => opt.enabled!.isTrue ? enabledTextChild : disabledTextChild);
      }
    }

    final child = Container(
      alignment: AlignmentDirectional.centerStart,
      child: Row(
        children: [
          Expanded(child: getTextChild()),
          const SizedBox(width: 12),
          Obx(() {
            final isSelected = opt.value == curOption.value;
            final isOptEnabled = opt.enabled?.value ?? true;
            return isSelected
                ? Icon(
                    Icons.check_rounded,
                    size: 16,
                    color: isOptEnabled
                        ? const Color(0xFF2563EB)
                        : disabledStyle().color,
                  )
                : const SizedBox(width: 16);
          }),
        ],
      ),
    );
    onPressed() {
      if (opt.dismissOnClicked && Navigator.canPop(context)) {
        if (!_SubmenuScope.dismiss(context)) Navigator.pop(context);
        if (opt.dismissCallback != null) {
          opt.dismissCallback!();
        }
      }
      setOption(opt.value);
    }

    final style = _desktopMenuPillStyle(
      context,
      height: conf.height,
      padding: padding,
    );

    return _MenuEntryButtonItem<T>(
      height: conf.height + 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        child: SizedBox(
          width: conf.boxWidth,
          child: opt.enabled == null
              ? TextButton(
                  style: style,
                  onPressed: onPressed,
                  child: child,
                )
              : Obx(() => TextButton(
                    style: style,
                    onPressed: opt.enabled!.isTrue ? onPressed : null,
                    child: child,
                  )),
        ),
      ),
    );
  }

  @override
  List<mod_menu.PopupMenuEntry<T>> build(
      BuildContext context, MenuConfig conf) {
    return options.map((opt) => _buildMenuItem(context, conf, opt)).toList();
  }
}

class MenuEntrySubRadios<T> extends MenuEntryBase<T> {
  final String text;
  final RadioOptionsGetter optionsGetter;
  final RadioCurOptionGetter curOptionGetter;
  final RadioOptionSetter optionSetter;
  final RxString _curOption = "".obs;
  final EdgeInsets? padding;

  MenuEntrySubRadios({
    required this.text,
    required this.optionsGetter,
    required this.curOptionGetter,
    required this.optionSetter,
    this.padding,
    dismissOnClicked = false,
    RxBool? enabled,
  }) : super(
          dismissOnClicked: dismissOnClicked,
          enabled: enabled,
        ) {
    () async {
      _curOption.value = await curOptionGetter();
    }();
  }

  List<MenuEntryRadioOption> get options => optionsGetter();
  RxString get curOption => _curOption;
  setOption(String option) async {
    await optionSetter(_curOption.value, option);
    if (_curOption.value != option) {
      final opt = await curOptionGetter();
      if (_curOption.value != opt) {
        _curOption.value = opt;
      }
    }
  }

  mod_menu.PopupMenuEntry<T> _buildSecondMenu(
      BuildContext context, MenuConfig conf, MenuEntryRadioOption opt) {
    return _MenuEntryButtonItem<T>(
      height: conf.height + 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        child: SizedBox(
          width: conf.boxWidth,
          child: TextButton(
            style: _desktopMenuPillStyle(
              context,
              height: conf.height,
              padding: padding,
            ),
            child: Container(
              alignment: AlignmentDirectional.centerStart,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      opt.text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: enabledStyle(context),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Obx(() => opt.value == curOption.value
                      ? const Icon(
                          Icons.check_rounded,
                          size: 16,
                          color: Color(0xFF2563EB),
                        )
                      : const SizedBox(width: 16)),
                ],
              ),
            ),
            onPressed: () {
              if (opt.dismissOnClicked && Navigator.canPop(context)) {
                if (!_SubmenuScope.dismiss(context)) Navigator.pop(context);
                if (opt.dismissCallback != null) {
                  opt.dismissCallback!();
                }
              }
              setOption(opt.value);
            },
          ),
        ),
      ),
    );
  }

  @override
  List<mod_menu.PopupMenuEntry<T>> build(
      BuildContext context, MenuConfig conf) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mutedIconColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    return [
      PopupMenuChildrenItem(
        enabled: super.enabled,
        padding: padding,
        height: conf.height,
        itemBuilder: (BuildContext context) =>
            options.map((opt) => _buildSecondMenu(context, conf, opt)).toList(),
        child: Row(children: [
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: enabledStyle(context),
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            Icons.chevron_right_rounded,
            size: 16,
            color: mutedIconColor,
          ),
        ]),
      )
    ];
  }
}

enum SwitchType {
  sswitch,
  scheckbox,
}

typedef SwitchGetter = Future<bool> Function();
typedef SwitchSetter = Future<void> Function(bool);

abstract class MenuEntrySwitchBase<T> extends MenuEntryBase<T> {
  final SwitchType switchType;
  final String text;
  final IconData? icon;
  final EdgeInsets? padding;
  Rx<TextStyle>? textStyle;

  MenuEntrySwitchBase({
    required this.switchType,
    required this.text,
    required dismissOnClicked,
    this.icon,
    this.textStyle,
    this.padding,
    RxBool? enabled,
    dismissCallback,
  }) : super(
          dismissOnClicked: dismissOnClicked,
          enabled: enabled,
          dismissCallback: dismissCallback,
        );

  bool get isEnabled => enabled?.value ?? true;

  RxBool get curOption;
  Future<void> setOption(bool? option);

  tryPop(BuildContext context) {
    if (dismissOnClicked && Navigator.canPop(context)) {
      if (!_SubmenuScope.dismiss(context)) Navigator.pop(context);
      super.dismissCallback?.call();
    }
  }

  @override
  List<mod_menu.PopupMenuEntry<T>> build(
      BuildContext context, MenuConfig conf) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mutedIconColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

    Widget buildLabel() {
      if (textStyle != null) {
        return Obx(() => Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textStyle!.value,
            ));
      }
      if (enabled != null) {
        return Obx(() => Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: enabled!.value ? enabledStyle(context) : disabledStyle(),
            ));
      }
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: enabledStyle(context),
      );
    }

    Widget buildRow(bool rowEnabled) {
      return Container(
        alignment: AlignmentDirectional.centerStart,
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: 15,
                color: rowEnabled ? mutedIconColor : disabledStyle().color,
              ),
              const SizedBox(width: 9),
            ],
            Expanded(child: buildLabel()),
            const SizedBox(width: 12),
            Obx(() {
              if (switchType == SwitchType.sswitch) {
                return Transform.scale(
                  scale: 0.72,
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    height: conf.height,
                    child: Switch(
                      value: curOption.value,
                      onChanged: rowEnabled
                          ? (v) {
                              tryPop(context);
                              setOption(v);
                            }
                          : null,
                    ),
                  ),
                );
              }
              final checked = curOption.value;
              if (checked) {
                return Container(
                  width: 15,
                  height: 15,
                  decoration: BoxDecoration(
                    color: rowEnabled
                        ? const Color(0xFF2563EB)
                        : (isDark
                            ? const Color(0xFF334155)
                            : const Color(0xFFCBD5E1)),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  alignment: Alignment.center,
                  child: const Icon(
                    Icons.check_rounded,
                    size: 11.5,
                    color: Colors.white,
                  ),
                );
              }
              return Container(
                width: 15,
                height: 15,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: isDark
                        ? const Color(0xFF475569)
                        : const Color(0xFFCBD5E1),
                    width: 1.3,
                  ),
                ),
              );
            }),
          ],
        ),
      );
    }

    Widget buildButton(bool rowEnabled) {
      return TextButton(
        style: _desktopMenuPillStyle(
          context,
          height: conf.height,
          padding: padding,
        ),
        onPressed: rowEnabled
            ? () {
                tryPop(context);
                setOption(!curOption.value);
              }
            : null,
        child: buildRow(rowEnabled),
      );
    }

    return [
      _MenuEntryButtonItem<T>(
        height: conf.height + 2,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          child: SizedBox(
            width: conf.boxWidth,
            child: enabled != null
                ? Obx(() => buildButton(enabled!.value))
                : buildButton(true),
          ),
        ),
      )
    ];
  }
}

class MenuEntrySwitch<T> extends MenuEntrySwitchBase<T> {
  final SwitchGetter getter;
  final SwitchSetter setter;
  final RxBool _curOption = false.obs;

  MenuEntrySwitch({
    required SwitchType switchType,
    required String text,
    required this.getter,
    required this.setter,
    IconData? icon,
    Rx<TextStyle>? textStyle,
    EdgeInsets? padding,
    dismissOnClicked = false,
    RxBool? enabled,
    dismissCallback,
  }) : super(
          switchType: switchType,
          text: text,
          icon: icon,
          textStyle: textStyle,
          padding: padding,
          dismissOnClicked: dismissOnClicked,
          enabled: enabled,
          dismissCallback: dismissCallback,
        ) {
    () async {
      _curOption.value = await getter();
    }();
  }

  @override
  RxBool get curOption => _curOption;
  @override
  setOption(bool? option) async {
    if (option != null) {
      await setter(option);
      final opt = await getter();
      if (_curOption.value != opt) {
        _curOption.value = opt;
      }
    }
  }
}

// Compatible with MenuEntrySwitch, it uses value instead of getter
class MenuEntrySwitchSync<T> extends MenuEntrySwitchBase<T> {
  final SwitchSetter setter;
  final RxBool _curOption = false.obs;

  MenuEntrySwitchSync({
    required SwitchType switchType,
    required String text,
    required bool currentValue,
    required this.setter,
    IconData? icon,
    Rx<TextStyle>? textStyle,
    EdgeInsets? padding,
    dismissOnClicked = false,
    RxBool? enabled,
    dismissCallback,
  }) : super(
          switchType: switchType,
          text: text,
          icon: icon,
          textStyle: textStyle,
          padding: padding,
          dismissOnClicked: dismissOnClicked,
          enabled: enabled,
          dismissCallback: dismissCallback,
        ) {
    _curOption.value = currentValue;
  }

  @override
  RxBool get curOption => _curOption;
  @override
  setOption(bool? option) async {
    if (option != null) {
      await setter(option);
      // Notice: no ensure with getter, best used on menus that are destroyed on click
      if (_curOption.value != option) {
        _curOption.value = option;
      }
    }
  }
}

typedef Switch2Getter = RxBool Function();
typedef Switch2Setter = Future<void> Function(bool);

class MenuEntrySwitch2<T> extends MenuEntrySwitchBase<T> {
  final Switch2Getter getter;
  final SwitchSetter setter;

  MenuEntrySwitch2({
    required SwitchType switchType,
    required String text,
    required this.getter,
    required this.setter,
    IconData? icon,
    Rx<TextStyle>? textStyle,
    EdgeInsets? padding,
    dismissOnClicked = false,
    RxBool? enabled,
    dismissCallback,
  }) : super(
          switchType: switchType,
          text: text,
          icon: icon,
          textStyle: textStyle,
          padding: padding,
          dismissOnClicked: dismissOnClicked,
          enabled: enabled,
          dismissCallback: dismissCallback,
        );

  @override
  RxBool get curOption => getter();
  @override
  setOption(bool? option) async {
    if (option != null) {
      await setter(option);
    }
  }
}

class MenuEntrySubMenu<T> extends MenuEntryBase<T> {
  final String text;
  final IconData? icon;
  final List<MenuEntryBase<T>> entries;
  final EdgeInsets? padding;
  final bool dismissParentOnCanceled;
  final double arrowScale;

  MenuEntrySubMenu({
    required this.text,
    required this.entries,
    this.icon,
    this.padding,
    this.dismissParentOnCanceled = false,
    this.arrowScale = MenuConfig.iconScale,
    RxBool? enabled,
  }) : super(enabled: enabled);

  @override
  List<mod_menu.PopupMenuEntry<T>> build(
      BuildContext context, MenuConfig conf) {
    super.enabled ??= true.obs;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mutedIconColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    return [
      _PopupSubMenuItem<T>(
        title: text,
        enabled: super.enabled!,
        rowHeight: conf.height,
        padding: padding ?? const EdgeInsets.symmetric(horizontal: 10),
        dismissParentOnCanceled: dismissParentOnCanceled,
        entries: entries,
        config: conf,
        child: Row(children: [
          if (icon != null) ...[
            Obx(() => Icon(
                  icon,
                  size: 15,
                  color: super.enabled!.value
                      ? mutedIconColor
                      : disabledStyle().color,
                )),
            const SizedBox(width: 9),
          ],
          Expanded(
            child: Obx(() => Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: super.enabled!.value
                      ? enabledStyle(context)
                      : disabledStyle(),
                )),
          ),
          const SizedBox(width: 8),
          Obx(() => Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: super.enabled!.value
                    ? mutedIconColor
                    : disabledStyle().color,
              )),
        ]),
      )
    ];
  }
}

class _PopupSubMenuItem<T> extends mod_menu.PopupMenuEntry<T> {
  const _PopupSubMenuItem({
    required this.title,
    required this.rowHeight,
    required this.padding,
    required this.child,
    required this.entries,
    required this.config,
    required this.enabled,
    required this.dismissParentOnCanceled,
  });

  final String title;
  final double rowHeight;
  @override
  double get height => rowHeight + 2;
  final EdgeInsets padding;
  final Widget child;
  final RxBool enabled;
  final bool dismissParentOnCanceled;
  final List<MenuEntryBase<T>> entries;
  final MenuConfig config;

  @override
  bool represents(T? value) => false;

  @override
  State<_PopupSubMenuItem<T>> createState() => _PopupSubMenuItemState<T>();
}

class _PopupSubMenuItemState<T> extends State<_PopupSubMenuItem<T>> {
  Timer? _hoverTimer;
  final _submenuController = OverlayPortalController();
  final _triggerFocus = FocusNode();
  ScrollPosition? _parentScroll;
  bool get _submenuOpen => _submenuController.isShowing;

  @override
  void dispose() {
    _hoverTimer?.cancel();
    _parentScroll?.removeListener(_closeSubmenu);
    _triggerFocus.dispose();
    super.dispose();
  }

  void _hoverTrigger(bool hovered) {
    if (isAndroid || _submenuOpen || !widget.enabled.value) return;
    _hoverTimer?.cancel();
    if (hovered) {
      _hoverTimer = Timer(const Duration(milliseconds: 150), _openSubmenu);
    }
  }

  void _openSubmenu() {
    _hoverTimer?.cancel();
    if (!mounted ||
        !widget.enabled.value ||
        widget.entries.isEmpty ||
        _submenuOpen ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (isAndroid &&
        mod_menu.pushMobileSubmenu(context, widget.title, (context) => [
          for (final entry in widget.entries) ...entry.build(context, widget.config),
        ])) {
      return;
    }
    _parentScroll = Scrollable.maybeOf(context)?.position;
    _parentScroll?.addListener(_closeSubmenu);
    setState(_submenuController.show);
  }

  void _closeSubmenu() {
    _hoverTimer?.cancel();
    _parentScroll?.removeListener(_closeSubmenu);
    _parentScroll = null;
    if (mounted && _submenuOpen) setState(_submenuController.hide);
  }

  void _returnToTrigger() {
    _closeSubmenu();
    if (mounted) _triggerFocus.requestFocus();
  }

  void _dismissSubmenu() {
    _closeSubmenu();
    if (widget.dismissParentOnCanceled &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context);
    }
  }

  Widget _buildSubmenu(BuildContext overlayContext) {
    final button = context.findRenderObject();
    final overlay = Overlay.of(context).context.findRenderObject();
    if (button is! RenderBox || overlay is! RenderBox) {
      return const SizedBox.shrink();
    }
    final anchor =
        button.localToGlobal(Offset.zero, ancestor: overlay) & button.size;
    final parentMenu = Scrollable.maybeOf(context)?.context.findRenderObject();
    final parentItems =
        context.findAncestorRenderObjectOfType<RenderListBody>();
    final parentBounds = parentMenu is RenderBox && parentItems != null
        ? (parentMenu.localToGlobal(Offset.zero, ancestor: overlay) &
                parentMenu.size)
            .intersect(
                parentItems.localToGlobal(Offset.zero, ancestor: overlay) &
                    parentItems.size)
        : Rect.zero;
    return Stack(children: [
      Positioned.fill(
          child: MouseRegion(
        opaque: false,
        hitTestBehavior: HitTestBehavior.translucent,
        onExit: (_) => _hoverTimer?.cancel(),
        onHover: (event) {
          final position = overlay.globalToLocal(event.position);
          if (parentBounds.contains(position) && !anchor.contains(position)) {
            // Allow crossing parent rows on the way to the submenu.
            if (_hoverTimer?.isActive != true) {
              _hoverTimer =
                  Timer(const Duration(milliseconds: 150), _closeSubmenu);
            }
          } else {
            _hoverTimer?.cancel();
          }
        },
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            final position = overlay.globalToLocal(event.position);
            if (parentBounds.contains(position) && !anchor.contains(position)) {
              _closeSubmenu();
            }
          },
          child: const SizedBox.expand(),
        ),
      )),
      if (!widget.dismissParentOnCanceled)
        Positioned.fill(
            child: ClipPath(
          clipper: _OutsideParentMenuClipper(parentBounds),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _closeSubmenu,
          ),
        )),
      _SubmenuScope(
        onDismiss: _dismissSubmenu,
        child: Actions(
          actions: {
            DismissIntent: CallbackAction<DismissIntent>(onInvoke: (_) {
              _returnToTrigger();
              return null;
            }),
          },
          child: FocusScope(
            child: Focus(
              autofocus: true,
              skipTraversal: true,
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                  _returnToTrigger();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Builder(
                  builder: (context) => mod_menu.PopupMenuOverlay<T>(
                        anchor: anchor,
                        items: widget.entries
                            .expand(
                                (entry) => entry.build(context, widget.config))
                            .toList(),
                      )),
            ),
          ),
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final trigger = Obx(() => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          child: MouseRegion(
            onEnter: (_) => _hoverTrigger(true),
            onExit: (_) => _hoverTrigger(false),
            child: TextButton(
              focusNode: _triggerFocus,
              onPressed: widget.enabled.value ? _openSubmenu : null,
              style: _desktopMenuPillStyle(
                context,
                height: widget.rowHeight,
                padding: widget.padding,
                isOpen: _submenuOpen,
              ),
              child: Container(
                alignment: AlignmentDirectional.centerStart,
                child: widget.child,
              ),
            ),
          ),
        ));
    return OverlayPortal(
      controller: _submenuController,
      overlayChildBuilder: _buildSubmenu,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowRight): _openSubmenu,
        },
        child: trigger,
      ),
    );
  }
}

class _SubmenuScope extends InheritedWidget {
  const _SubmenuScope({required this.onDismiss, required super.child});

  final VoidCallback onDismiss;

  static bool dismiss(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<_SubmenuScope>();
    if (scope == null || ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    scope.onDismiss();
    return true;
  }

  @override
  bool updateShouldNotify(_SubmenuScope oldWidget) => false;
}

class _OutsideParentMenuClipper extends CustomClipper<Path> {
  const _OutsideParentMenuClipper(this.parentBounds);

  final Rect parentBounds;

  @override
  Path getClip(Size size) => Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(Offset.zero & size)
    ..addRect(parentBounds);

  @override
  bool shouldReclip(_OutsideParentMenuClipper oldClipper) =>
      parentBounds != oldClipper.parentBounds;
}

class MenuEntryButton<T> extends MenuEntryBase<T> {
  final Widget Function(TextStyle? style) childBuilder;
  Function() proc;
  final EdgeInsets? padding;
  final bool isDestructive;
  final Widget? leading;
  final IconData? icon;

  MenuEntryButton({
    required this.childBuilder,
    required this.proc,
    this.padding,
    this.isDestructive = false,
    this.leading,
    this.icon,
    dismissOnClicked = false,
    RxBool? enabled,
    dismissCallback,
  }) : super(
          dismissOnClicked: dismissOnClicked,
          enabled: enabled,
          dismissCallback: dismissCallback,
        );

  Widget _buildChild(BuildContext context, MenuConfig conf) {
    super.enabled ??= true.obs;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final destructiveColor =
        isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626);
    final mutedIconColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    return Obx(() {
      final isEnabled = super.enabled!.value;
      final baseStyle = isEnabled
          ? (isDestructive
              ? enabledStyle(context).copyWith(color: destructiveColor)
              : enabledStyle(context))
          : disabledStyle();
      final content = childBuilder(baseStyle);
      final Widget body;
      if (leading != null || icon != null) {
        body = Row(
          children: [
            leading ??
                Icon(
                  icon,
                  size: 15,
                  color: !isEnabled
                      ? disabledStyle().color
                      : (isDestructive ? destructiveColor : mutedIconColor),
                ),
            const SizedBox(width: 9),
            Expanded(child: content),
          ],
        );
      } else {
        body = content;
      }
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        child: SizedBox(
          width: conf.boxWidth,
          child: TextButton(
            style: _desktopMenuPillStyle(
              context,
              height: conf.height,
              padding: padding,
              isDestructive: isDestructive,
            ),
            onPressed: isEnabled
                ? () {
                    if (super.dismissOnClicked && Navigator.canPop(context)) {
                      if (!_SubmenuScope.dismiss(context)) {
                        Navigator.pop(context);
                      }
                      if (super.dismissCallback != null) {
                        super.dismissCallback!();
                      }
                    }
                    proc();
                  }
                : null,
            child: Container(
              alignment: AlignmentDirectional.centerStart,
              child: body,
            ),
          ),
        ),
      );
    });
  }

  @override
  List<mod_menu.PopupMenuEntry<T>> build(
      BuildContext context, MenuConfig conf) {
    return [
      _MenuEntryButtonItem<T>(
        padding: EdgeInsets.zero,
        height: conf.height + 2,
        mouseCursor: MouseCursor.defer,
        child: _buildChild(context, conf),
      )
    ];
  }
}

class _MenuEntryButtonItem<T> extends mod_menu.PopupMenuItem<T> {
  const _MenuEntryButtonItem({
    super.padding = EdgeInsets.zero,
    required super.height,
    super.mouseCursor = MouseCursor.defer,
    required super.child,
  });

  @override
  _MenuEntryButtonItemState<T> createState() => _MenuEntryButtonItemState<T>();
}

class _MenuEntryButtonItemState<T>
    extends mod_menu.PopupMenuItemState<T, _MenuEntryButtonItem<T>> {
  @override
  Widget build(BuildContext context) {
    return buildChild() ?? const SizedBox.shrink();
  }
}

class CustomPopupMenuTheme {
  static const Color commonColor = MyTheme.accent;
  // Interactive pill row height inside 5px horizontal / 1px vertical inset
  static double get height => isDesktop ? 30 : 36;
  static const double dividerHeight = 9.0;
}
