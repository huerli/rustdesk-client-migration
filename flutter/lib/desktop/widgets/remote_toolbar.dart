import 'dart:convert';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/audio_input.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/display.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:debounce_throttle/debounce_throttle.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:window_size/window_size.dart' as window_size;

import '../../common.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../common/shared_state.dart';
import './popup_menu.dart';
import './kb_layout_type_chooser.dart';
import 'package:flutter_hbb/utils/scale.dart';
import 'package:flutter_hbb/common/widgets/custom_scale_base.dart';
import 'package:flutter_hbb/common/widgets/client_palette.dart';

enum _ToolbarEdge { top, right, bottom, left }

_ToolbarEdge _parseToolbarEdge(String? s) {
  switch (s) {
    case 'right':
      return _ToolbarEdge.right;
    case 'bottom':
      return _ToolbarEdge.bottom;
    case 'left':
      return _ToolbarEdge.left;
    default:
      return _ToolbarEdge.top;
  }
}

String _toolbarEdgeToString(_ToolbarEdge e) {
  switch (e) {
    case _ToolbarEdge.top:
      return 'top';
    case _ToolbarEdge.right:
      return 'right';
    case _ToolbarEdge.bottom:
      return 'bottom';
    case _ToolbarEdge.left:
      return 'left';
  }
}

bool _isHorizontalEdge(_ToolbarEdge e) =>
    e == _ToolbarEdge.top || e == _ToolbarEdge.bottom;

const _legacyRemoteMenubarDragX = 'remote-menubar-drag-x';

double _clampToolbarFraction(double fraction, double left, double right) {
  if (fraction < left) fraction = left;
  if (fraction > right) fraction = right;
  return fraction;
}

Size _toolbarSizeForEdge(_ToolbarEdge edge, Size? measured) {
  final isHorizontal = _isHorizontalEdge(edge);
  final fallback = isHorizontal ? const Size(360, 40) : const Size(40, 360);
  final size = measured ?? fallback;
  final long = size.longestSide;
  final short = size.shortestSide;
  return Size(isHorizontal ? long : short, isHorizontal ? short : long);
}

Offset _toolbarOffsetForEdge({
  required _ToolbarEdge edge,
  required double fraction,
  required Size parentSize,
  required Size toolbarSize,
}) {
  final xTravel = parentSize.width - toolbarSize.width;
  final yTravel = parentSize.height - toolbarSize.height;
  switch (edge) {
    case _ToolbarEdge.top:
      return Offset(xTravel * fraction, 0);
    case _ToolbarEdge.bottom:
      return Offset(xTravel * fraction, yTravel);
    case _ToolbarEdge.left:
      return Offset(0, yTravel * fraction);
    case _ToolbarEdge.right:
      return Offset(xTravel, yTravel * fraction);
  }
}

double _fractionForAlignedDrag({
  required double cursor,
  required double grabOffset,
  required double parentExtent,
  required double toolbarExtent,
  required double left,
  required double right,
}) {
  final travelExtent = parentExtent - toolbarExtent;
  if (travelExtent <= 0) {
    return _clampToolbarFraction(0.5, left, right);
  }
  return _clampToolbarFraction(
      (cursor - grabOffset) / travelExtent, left, right);
}

({double left, double right}) _fractionBoundsForEdge(
  _ToolbarEdge edge,
  double left,
  double right,
) {
  return _isHorizontalEdge(edge)
      ? (left: left, right: right)
      : (left: 0, right: 1);
}

String _toolbarRawFraction({
  required bool multiEdgeEnabled,
  required _ToolbarEdge edge,
  required String? savedFraction,
  required String? legacyFraction,
}) {
  if (!multiEdgeEnabled) {
    return (legacyFraction != null && legacyFraction.isNotEmpty)
        ? legacyFraction
        : '0.5';
  }
  if (savedFraction != null && savedFraction.isNotEmpty) {
    return savedFraction;
  }
  if (edge == _ToolbarEdge.top &&
      legacyFraction != null &&
      legacyFraction.isNotEmpty) {
    return legacyFraction;
  }
  return '0.5';
}

// Returns the alignment for the wrapper Align that positions the entire
// toolbar against the given edge at the given fraction along that edge.
// Alignment uses [-1, 1] coordinates (0 = center).
Alignment _alignmentForEdge(_ToolbarEdge edge, double fraction) {
  final f = fraction * 2 - 1;
  switch (edge) {
    case _ToolbarEdge.top:
      return Alignment(f, -1);
    case _ToolbarEdge.bottom:
      return Alignment(f, 1);
    case _ToolbarEdge.left:
      return Alignment(-1, f);
    case _ToolbarEdge.right:
      return Alignment(1, f);
  }
}

// The collapsed mini pill sits flush against the docked edge with rounded
// interior corners facing away from the edge.
BorderRadius _collapseHandleBorderRadius(_ToolbarEdge edge) {
  const r = Radius.circular(9);
  switch (edge) {
    case _ToolbarEdge.top:
      return const BorderRadius.vertical(bottom: r);
    case _ToolbarEdge.bottom:
      return const BorderRadius.vertical(top: r);
    case _ToolbarEdge.left:
      return const BorderRadius.horizontal(right: r);
    case _ToolbarEdge.right:
      return const BorderRadius.horizontal(left: r);
  }
}

EdgeInsets _expandedEdgeMargin(_ToolbarEdge edge) {
  switch (edge) {
    case _ToolbarEdge.top:
      return const EdgeInsets.only(top: 8);
    case _ToolbarEdge.bottom:
      return const EdgeInsets.only(bottom: 8);
    case _ToolbarEdge.left:
      return const EdgeInsets.only(left: 8);
    case _ToolbarEdge.right:
      return const EdgeInsets.only(right: 8);
  }
}

IconData _toolbarCollapseIcon(_ToolbarEdge edge, bool isCollapsed) {
  switch (edge) {
    case _ToolbarEdge.top:
      return isCollapsed ? Icons.expand_more : Icons.expand_less;
    case _ToolbarEdge.bottom:
      return isCollapsed ? Icons.expand_less : Icons.expand_more;
    case _ToolbarEdge.left:
      return isCollapsed ? Icons.chevron_right : Icons.chevron_left;
    case _ToolbarEdge.right:
      return isCollapsed ? Icons.chevron_left : Icons.chevron_right;
  }
}

class _ToolbarDockingOptions {
  _ToolbarDockingOptions({
    required this.edge,
    required this.fraction,
    required this.multiEdgeEnabled,
  });

  _ToolbarEdge edge;
  double fraction;
  bool multiEdgeEnabled;
}

final _toolbarDockingOptionsBySession = <String, _ToolbarDockingOptions>{};

String _toolbarDockingCacheKey(SessionID sessionId) => sessionId.toString();

_ToolbarDockingOptions? _cachedToolbarDockingOptions(SessionID sessionId) =>
    _toolbarDockingOptionsBySession[_toolbarDockingCacheKey(sessionId)];

void _cacheToolbarDockingOptions({
  required SessionID sessionId,
  required _ToolbarEdge edge,
  required double fraction,
  required bool multiEdgeEnabled,
}) {
  final key = _toolbarDockingCacheKey(sessionId);
  final cached = _toolbarDockingOptionsBySession[key];
  if (cached == null) {
    _toolbarDockingOptionsBySession[key] = _ToolbarDockingOptions(
      edge: edge,
      fraction: fraction,
      multiEdgeEnabled: multiEdgeEnabled,
    );
    return;
  }
  cached.edge = edge;
  cached.fraction = fraction;
  cached.multiEdgeEnabled = multiEdgeEnabled;
}

class ToolbarState {
  late RxBool _pin;

  RxBool collapse = false.obs;
  RxBool hide = false.obs;

  // Track initialization state to prevent flickering
  final RxBool initialized = false.obs;
  bool _isInitializing = false;

  ToolbarState() {
    _pin = RxBool(false);
    final s = bind.getLocalFlutterOption(k: kOptionRemoteMenubarState);
    if (s.isEmpty) {
      return;
    }

    try {
      final m = jsonDecode(s);
      if (m != null) {
        _pin = RxBool(m['pin'] ?? false);
      }
    } catch (e) {
      debugPrint('Failed to decode toolbar state ${e.toString()}');
    }
  }

  bool get pin => _pin.value;

  /// Initialize all toolbar states from session options.
  /// This should be called once when the toolbar is first created.
  Future<void> init(SessionID sessionId) async {
    if (initialized.value || _isInitializing) return;
    _isInitializing = true;

    try {
      // Load both states in parallel for better performance
      final results = await Future.wait([
        bind.sessionGetToggleOption(
            sessionId: sessionId, arg: kOptionCollapseToolbar),
        bind.sessionGetToggleOption(
            sessionId: sessionId, arg: kOptionHideToolbar),
      ]);

      collapse.value = results[0] ?? false;
      hide.value = results[1] ?? false;
    } finally {
      _isInitializing = false;
      initialized.value = true;
    }
  }

  switchCollapse(SessionID sessionId) async {
    bind.sessionToggleOption(
        sessionId: sessionId, value: kOptionCollapseToolbar);
    collapse.value = !collapse.value;
  }

  // Switch hide state for entire toolbar visibility
  switchHide(SessionID sessionId) async {
    bind.sessionToggleOption(sessionId: sessionId, value: kOptionHideToolbar);
    hide.value = !hide.value;
  }

  switchPin() async {
    _pin.value = !_pin.value;
    // Save every time changed, as this func will not be called frequently
    await _savePin();
  }

  setPin(bool v) async {
    if (_pin.value != v) {
      _pin.value = v;
      // Save every time changed, as this func will not be called frequently
      await _savePin();
    }
  }

  _savePin() async {
    bind.setLocalFlutterOption(
        k: kOptionRemoteMenubarState, v: jsonEncode({'pin': _pin.value}));
  }
}

enum _ToolbarButtonTone {
  normal,
  active,
  dangerActive,
  close,
}

class _ToolbarLayoutScope extends InheritedWidget {
  final bool isHorizontal;

  const _ToolbarLayoutScope({
    required this.isHorizontal,
    required super.child,
  });

  static bool isHorizontalOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_ToolbarLayoutScope>()
            ?.isHorizontal ??
        true;
  }

  @override
  bool updateShouldNotify(_ToolbarLayoutScope oldWidget) =>
      isHorizontal != oldWidget.isHorizontal;
}

class _ToolbarTheme {
  static const double buttonSize = 30;
  static const double iconSize = 21;
  static const double buttonAxisMargin = 1.5;
  static const double iconRadius = 7.0;

  static const double menuBorderRadius = 10.0;
  static const EdgeInsets menuPadding =
      EdgeInsets.symmetric(horizontal: 5, vertical: 6);
  static const double menuButtonBorderRadius = 6.0;

  static bool isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;

  static Color surfaceColor(BuildContext context) =>
      isDark(context) ? const Color(0xF5181E29) : const Color(0xFAFFFFFF);
  static Color borderColor(BuildContext context) =>
      isDark(context) ? const Color(0xFF2B3547) : const Color(0xFFE2E8F0);
  static Color toolbarDividerColor(BuildContext context) =>
      isDark(context) ? const Color(0xFF2B3547) : const Color(0xFFE2E8F0);

  static Color dividerColor(BuildContext context) =>
      isDark(context) ? const Color(0xFF262F40) : const Color(0xFFEAEFF5);

  static Color shadowColor(BuildContext context) =>
      isDark(context) ? const Color(0x73000000) : const Color(0x260F172A);

  static double toolbarElevation(BuildContext context) =>
      isDark(context) ? 8.0 : 6.0;

  static Color mutedIconColor(BuildContext context) =>
      isDark(context) ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

  static ({Color bg, Color fg}) buttonColors(
    BuildContext context,
    _ToolbarButtonTone tone, {
    required bool hovered,
  }) {
    final dark = isDark(context);
    switch (tone) {
      case _ToolbarButtonTone.normal:
        if (hovered) {
          return (
            bg: dark ? const Color(0xFF263043) : const Color(0xFFF1F5F9),
            fg: dark ? Colors.white : const Color(0xFF0F172A),
          );
        }
        return (
          bg: Colors.transparent,
          fg: dark ? const Color(0xFFCBD5E1) : const Color(0xFF334155),
        );
      case _ToolbarButtonTone.active:
        if (hovered) {
          return (
            bg: dark ? const Color(0x4D2563EB) : const Color(0xFFDBEAFE),
            fg: dark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8),
          );
        }
        return (
          bg: dark ? const Color(0x332563EB) : const Color(0xFFEFF6FF),
          fg: dark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB),
        );
      case _ToolbarButtonTone.dangerActive:
        if (hovered) {
          return (
            bg: dark ? const Color(0x4DEF4444) : const Color(0xFFFEE2E2),
            fg: dark ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C),
          );
        }
        return (
          bg: dark ? const Color(0x33EF4444) : const Color(0xFFFEF2F2),
          fg: dark ? const Color(0xFFF87171) : const Color(0xFFDC2626),
        );
      case _ToolbarButtonTone.close:
        if (hovered) {
          return (
            bg: dark ? const Color(0x33EF4444) : const Color(0xFFFEF2F2),
            fg: dark ? const Color(0xFFFCA5A5) : const Color(0xFFBE123C),
          );
        }
        return (
          bg: Colors.transparent,
          fg: dark ? const Color(0xFFF87171) : const Color(0xFFE11D48),
        );
    }
  }

  static MenuStyle defaultMenuStyle(BuildContext context) {
    final p = ClientPalette.of(context);
    final dark = p.dark;
    final size = MediaQuery.sizeOf(context);
    final width = (size.width - 16).clamp(0.0, 280.0).toDouble();
    return MenuStyle(
      minimumSize:
          WidgetStatePropertyAll(Size(width.clamp(0, 200).toDouble(), 0)),
      maximumSize: WidgetStatePropertyAll(Size(width, size.height * .7)),
      backgroundColor: WidgetStatePropertyAll(p.surface),
      surfaceTintColor: const MaterialStatePropertyAll(Colors.transparent),
      elevation: MaterialStatePropertyAll(dark ? 10.0 : 8.0),
      shadowColor: MaterialStatePropertyAll(
          dark ? const Color(0x73000000) : const Color(0x220F172A)),
      side: MaterialStatePropertyAll(BorderSide(
        width: 1,
        color: p.strongBorder,
      )),
      shape: MaterialStatePropertyAll(RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(_ToolbarTheme.menuBorderRadius))),
      padding: const MaterialStatePropertyAll(_ToolbarTheme.menuPadding),
    );
  }

  static final defaultMenuButtonStyle = ButtonStyle(
    minimumSize: const MaterialStatePropertyAll(Size.zero),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    backgroundColor: const MaterialStatePropertyAll(Colors.transparent),
    padding: const MaterialStatePropertyAll(EdgeInsets.zero),
    overlayColor: const MaterialStatePropertyAll(Colors.transparent),
    shape: const MaterialStatePropertyAll(RoundedRectangleBorder()),
  );

  static Widget borderWrapper(
      BuildContext context, Widget child, BorderRadius borderRadius) {
    return Container(
      decoration: BoxDecoration(
        border: Border.all(
          color: borderColor(context),
          width: 1,
        ),
        borderRadius: borderRadius,
      ),
      child: child,
    );
  }
}

typedef DismissFunc = void Function();

class RemoteMenuEntry {
  static MenuEntryButton<String> insertLock(
    SessionID sessionId,
    EdgeInsets? padding, {
    DismissFunc? dismissFunc,
    DismissCallback? dismissCallback,
  }) {
    return MenuEntryButton<String>(
      childBuilder: (TextStyle? style) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.lock_outline_rounded,
            size: 15,
            color: style?.color?.withOpacity(0.75),
          ),
          const SizedBox(width: 8),
          Text(
            translate('Insert Lock'),
            style: style,
          ),
        ],
      ),
      proc: () {
        bind.sessionLockScreen(sessionId: sessionId);
        if (dismissFunc != null) {
          dismissFunc();
        }
      },
      padding: padding,
      dismissOnClicked: true,
      dismissCallback: dismissCallback,
    );
  }

  static insertCtrlAltDel(
    SessionID sessionId,
    EdgeInsets? padding, {
    DismissFunc? dismissFunc,
    DismissCallback? dismissCallback,
  }) {
    return MenuEntryButton<String>(
      childBuilder: (TextStyle? style) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.keyboard_command_key_rounded,
            size: 15,
            color: style?.color?.withOpacity(0.75),
          ),
          const SizedBox(width: 8),
          Text(
            translate("Insert Ctrl + Alt + Del"),
            style: style,
          ),
        ],
      ),
      proc: () {
        bind.sessionCtrlAltDel(sessionId: sessionId);
        if (dismissFunc != null) {
          dismissFunc();
        }
      },
      padding: padding,
      dismissOnClicked: true,
      dismissCallback: dismissCallback,
    );
  }
}

class RemoteToolbar extends StatefulWidget {
  final String id;
  final FFI ffi;
  final ToolbarState state;
  final Function(int, Function(bool)) onEnterOrLeaveImageSetter;
  final Function(int) onEnterOrLeaveImageCleaner;
  final Function(VoidCallback) setRemoteState;

  RemoteToolbar({
    Key? key,
    required this.id,
    required this.ffi,
    required this.state,
    required this.onEnterOrLeaveImageSetter,
    required this.onEnterOrLeaveImageCleaner,
    required this.setRemoteState,
  }) : super(key: key);

  @override
  State<RemoteToolbar> createState() => _RemoteToolbarState();
}

class _RemoteToolbarState extends State<RemoteToolbar> {
  late Debouncer<int> _debouncerHide;
  bool _isCursorOverImage = false;
  final _fraction = 0.5.obs;
  final _edge = _ToolbarEdge.top.obs;
  final _dragging = false.obs;
  // Live drag preview: where the toolbar would dock if the user dropped now.
  final _previewEdge = Rxn<_ToolbarEdge>();
  final _previewFraction = Rxn<double>();
  // Measured size of the live toolbar, so the preview ghost matches reality
  // (collapsed handle vs expanded toolbar). Updated after every layout pass.
  final _toolbarSize = Rxn<Size>();
  final _toolbarKey = GlobalKey(debugLabel: 'remote_toolbar_root');
  // When false (default), the toolbar stays on the top edge and the drag
  // handle just slides it horizontally — preserving long-standing UX while
  // still fixing the bug where dragging only moved the handle. When true,
  // the user has opted into multi-edge docking with nearest-edge snap.
  // Kept in sync after settings-triggered rebuilds.
  final _multiEdgeEnabled = false.obs;
  final _dockingOptionsInitialized = false.obs;
  bool _pendingDockingOptionSync = false;
  int _dockingOptionSyncSerial = 0;
  int _dragEpoch = 0;

  int get windowId => stateGlobal.windowId;

  void _setFullscreen(bool v) {
    stateGlobal.setFullscreen(v);
    // stateGlobal.fullscreen is RxBool now, no need to call setState.
    // setState(() {});
  }

  RxBool get collapse => widget.state.collapse;
  RxBool get hide => widget.state.hide;
  bool get pin => widget.state.pin;

  PeerInfo get pi => widget.ffi.ffiModel.pi;
  FfiModel get ffiModel => widget.ffi.ffiModel;

  triggerAutoHide() => _debouncerHide.value = _debouncerHide.value + 1;

  void _minimize() async =>
      await WindowController.fromWindowId(windowId).minimize();

  Future<void> _syncDockingOptions({required bool force}) async {
    final syncSerial = ++_dockingOptionSyncSerial;
    if (_dragging.isTrue) {
      _deferDockingOptionsSync();
      return;
    }
    final dragEpoch = _dragEpoch;

    // Use the canonical helper so the option's documented default semantics
    // apply (allow-* prefix => default false). Keeping it raw-string would
    // diverge from how _OptionCheckBox displays the same key.
    final multiEdgeEnabled =
        mainGetLocalBoolOptionSync(kOptionAllowMultiEdgeToolbarDock);
    final cached = _cachedToolbarDockingOptions(widget.ffi.sessionId);
    if (cached == null && pi.isSet.isFalse) {
      return;
    }
    final hadDockingOptions = cached != null;
    final wasMultiEdgeEnabled =
        cached?.multiEdgeEnabled ?? _multiEdgeEnabled.value;
    if (!force &&
        hadDockingOptions &&
        wasMultiEdgeEnabled == multiEdgeEnabled) {
      _pendingDockingOptionSync = false;
      return;
    }

    final savedFraction = await bind.sessionGetOption(
        sessionId: widget.ffi.sessionId, arg: kOptionRemoteMenubarFraction);
    // Backward compat: legacy horizontal-only position.
    final legacyFraction = await bind.sessionGetOption(
        sessionId: widget.ffi.sessionId, arg: _legacyRemoteMenubarDragX);
    if (!mounted || syncSerial != _dockingOptionSyncSerial) return;

    var nextEdge = _edge.value;
    var savedFractionForNextEdge = savedFraction;
    var keepCurrentPosition = false;
    if (!multiEdgeEnabled) {
      nextEdge = _ToolbarEdge.top;
    } else if (force || wasMultiEdgeEnabled || cached == null) {
      final edgeStr = await bind.sessionGetOption(
          sessionId: widget.ffi.sessionId, arg: kOptionRemoteMenubarEdge);
      if (!mounted || syncSerial != _dockingOptionSyncSerial) return;
      nextEdge = _parseToolbarEdge(edgeStr);
    } else {
      // The setting changed from top-only to multi-edge while this toolbar is
      // already visible. Keep its current position instead of jumping to the
      // last saved multi-edge dock.
      nextEdge = cached.edge;
      savedFractionForNextEdge = cached.fraction.toString();
      keepCurrentPosition = true;
    }

    final rawFraction = _toolbarRawFraction(
      multiEdgeEnabled: multiEdgeEnabled,
      edge: nextEdge,
      savedFraction: savedFractionForNextEdge,
      legacyFraction: legacyFraction,
    );
    // Clamp to the saved drag-bound contract so a corrupted or out-of-range
    // saved value can't bypass it until the user drags again.
    final dragLeft = double.tryParse(
            bind.mainGetLocalOption(key: kOptionRemoteMenubarDragLeft)) ??
        0.0;
    final dragRight = double.tryParse(
            bind.mainGetLocalOption(key: kOptionRemoteMenubarDragRight)) ??
        1.0;
    final fractionBounds =
        _fractionBoundsForEdge(nextEdge, dragLeft, dragRight);
    final nextFraction = (double.tryParse(rawFraction) ?? 0.5)
        .clamp(fractionBounds.left, fractionBounds.right)
        .toDouble();
    if (!mounted || syncSerial != _dockingOptionSyncSerial) return;
    if (_dragging.isTrue || dragEpoch != _dragEpoch) {
      _deferDockingOptionsSync();
      return;
    }
    _edge.value = nextEdge;
    _fraction.value = nextFraction;
    _multiEdgeEnabled.value = multiEdgeEnabled;
    _dockingOptionsInitialized.value = true;
    _cacheToolbarDockingOptions(
      sessionId: widget.ffi.sessionId,
      edge: nextEdge,
      fraction: nextFraction,
      multiEdgeEnabled: multiEdgeEnabled,
    );
    _pendingDockingOptionSync = false;
    if (!multiEdgeEnabled || keepCurrentPosition) {
      bind.sessionPeerOption(
        sessionId: widget.ffi.sessionId,
        name: kOptionRemoteMenubarEdge,
        value: _toolbarEdgeToString(nextEdge),
      );
      bind.sessionPeerOption(
        sessionId: widget.ffi.sessionId,
        name: kOptionRemoteMenubarFraction,
        value: nextFraction.toString(),
      );
    }
  }

  void _deferDockingOptionsSync() {
    _pendingDockingOptionSync = true;
    if (_dragging.isFalse) {
      _syncDockingOptionsAfterDragIfNeeded();
    }
  }

  void _markToolbarDragEpoch() {
    ++_dragEpoch;
  }

  void _syncDockingOptionsAfterDragIfNeeded() {
    if (!_pendingDockingOptionSync) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _syncDockingOptions(force: false);
    });
  }

  @override
  initState() {
    super.initState();

    final cached = _cachedToolbarDockingOptions(widget.ffi.sessionId);
    final multiEdgeEnabled =
        mainGetLocalBoolOptionSync(kOptionAllowMultiEdgeToolbarDock);
    final shouldResetToTop =
        cached != null && cached.multiEdgeEnabled && !multiEdgeEnabled;
    if (cached != null && !shouldResetToTop) {
      _edge.value = cached.edge;
      _fraction.value = cached.fraction;
      _multiEdgeEnabled.value = multiEdgeEnabled;
      _dockingOptionsInitialized.value = true;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _syncDockingOptions(force: cached == null || shouldResetToTop);
      // Initialize toolbar states (collapse, hide) from session options
      widget.state.init(widget.ffi.sessionId);
    });

    _debouncerHide = Debouncer<int>(
      Duration(milliseconds: 5000),
      onChanged: _debouncerHideProc,
      initialValue: 0,
    );

    widget.onEnterOrLeaveImageSetter(identityHashCode(this), (enter) {
      if (enter) {
        triggerAutoHide();
        _isCursorOverImage = true;
      } else {
        _isCursorOverImage = false;
      }
    });
  }

  @override
  void didUpdateWidget(covariant RemoteToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _syncDockingOptions(force: false);
    });
  }

  _debouncerHideProc(int v) {
    if (!mounted) return;
    if (!pin && collapse.isFalse && _isCursorOverImage && _dragging.isFalse) {
      collapse.value = true;
    }
  }

  @override
  dispose() {
    ++_dockingOptionSyncSerial;
    _debouncerHide.cancel();
    widget.onEnterOrLeaveImageCleaner(identityHashCode(this));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      // Wait for initialization to complete to prevent flickering
      if (!widget.state.initialized.value ||
          !_dockingOptionsInitialized.value) {
        return const SizedBox.shrink();
      }
      // If toolbar is hidden, return empty widget
      if (hide.value) {
        return const SizedBox.shrink();
      }
      final edge = _edge.value;
      final isHorizontal = _isHorizontalEdge(edge);

      // Measure the live toolbar after every layout so the preview ghost can
      // match its actual footprint (collapsed handle vs expanded toolbar).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_dragging.isTrue) return;
        final ro = _toolbarKey.currentContext?.findRenderObject();
        if (ro is RenderBox && ro.hasSize) {
          final s = ro.size;
          if (_toolbarSize.value != s) _toolbarSize.value = s;
        }
      });

      final toolbar = Align(
        alignment: _alignmentForEdge(edge, _fraction.value),
        child: Obx(() {
          if (collapse.isFalse && _dragging.isFalse) {
            triggerAutoHide();
          }
          return Offstage(
            offstage: _dragging.isTrue,
            child: Padding(
              padding: collapse.isFalse
                  ? _expandedEdgeMargin(edge)
                  : EdgeInsets.zero,
              child: KeyedSubtree(
                key: _toolbarKey,
                child: collapse.isFalse
                    ? _buildToolbar(context, edge, isHorizontal)
                    : _buildCollapsedMiniPill(context, edge, isHorizontal),
              ),
            ),
          );
        }),
      );

      // Always return the Stack — even when not dragging — so the toolbar's
      // position in the Element tree stays stable. Wrapping/unwrapping it
      // mid-drag was killing the Draggable's gesture state.
      return Stack(
        fit: StackFit.expand,
        children: [
          IgnorePointer(
            child: Obx(() {
              final pe = _previewEdge.value;
              final pf = _previewFraction.value;
              if (!_dragging.isTrue || pe == null || pf == null) {
                return const SizedBox.shrink();
              }
              return _buildDragPreview(context, pe, pf, _toolbarSize.value);
            }),
          ),
          toolbar,
        ],
      );
    });
  }

  Widget _buildDragPreview(BuildContext context, _ToolbarEdge edge,
      double fraction, Size? measured) {
    final color = Theme.of(context).colorScheme.primary;
    // Use the measured live toolbar size so collapsed vs expanded looks
    // right. The current orientation may differ from the preview orientation
    // (e.g. dragging a top-docked toolbar toward the left edge), so swap the
    // long/short axes when previewing a different orientation.
    final previewSize = _toolbarSizeForEdge(edge, measured);
    final isExpanded = collapse.isFalse;
    return Align(
      alignment: _alignmentForEdge(edge, fraction),
      child: Padding(
        padding: isExpanded ? _expandedEdgeMargin(edge) : EdgeInsets.zero,
        child: Container(
          width: previewSize.width,
          height: previewSize.height,
          decoration: BoxDecoration(
            color: color.withOpacity(0.10),
            borderRadius: isExpanded
                ? BorderRadius.circular(11)
                : _collapseHandleBorderRadius(edge),
            border: Border.all(color: color.withOpacity(0.55), width: 1.5),
          ),
        ),
      ),
    );
  }

  Widget _buildDragGrip({
    required bool isHorizontal,
    required double width,
    required double height,
    required double iconSize,
    required double borderRadius,
  }) {
    return _ToolbarDragGrip(
      sessionId: widget.ffi.sessionId,
      dragging: _dragging,
      fraction: _fraction,
      edge: _edge,
      previewEdge: _previewEdge,
      previewFraction: _previewFraction,
      toolbarSize: _toolbarSize,
      markDragEpoch: _markToolbarDragEpoch,
      syncDockingOptionsAfterDragIfNeeded: _syncDockingOptionsAfterDragIfNeeded,
      isHorizontal: isHorizontal,
      multiEdgeEnabled: _multiEdgeEnabled.value,
      width: width,
      height: height,
      iconSize: iconSize,
      borderRadius: borderRadius,
    );
  }

  Widget _buildToolbarSeparator(BuildContext context, bool isHorizontal) {
    return Padding(
      padding: isHorizontal
          ? const EdgeInsets.symmetric(horizontal: 4)
          : const EdgeInsets.symmetric(vertical: 4),
      child: Container(
        width: isHorizontal ? 1 : 16,
        height: isHorizontal ? 16 : 1,
        color: _ToolbarTheme.toolbarDividerColor(context),
      ),
    );
  }

  Widget _buildCollapsedMiniPill(
      BuildContext context, _ToolbarEdge edge, bool isHorizontal) {
    final borderRadius = _collapseHandleBorderRadius(edge);
    final axis = isHorizontal ? Axis.horizontal : Axis.vertical;
    final itemGap =
        isHorizontal ? const SizedBox(width: 2) : const SizedBox(height: 2);
    final btnSize =
        isHorizontal ? const Size(22, 20) : const Size(20, 22);
    final isFullscreen = stateGlobal.fullscreen;

    return Material(
      elevation: _ToolbarTheme.isDark(context) ? 6.0 : 4.0,
      shadowColor: _ToolbarTheme.shadowColor(context),
      surfaceTintColor: Colors.transparent,
      color: _ToolbarTheme.surfaceColor(context),
      borderRadius: borderRadius,
      child: Container(
        padding: isHorizontal
            ? const EdgeInsets.symmetric(horizontal: 6, vertical: 2)
            : const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        decoration: BoxDecoration(
          border: Border.all(
            color: _ToolbarTheme.borderColor(context),
            width: 1,
          ),
          borderRadius: borderRadius,
        ),
        child: Flex(
          direction: axis,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _buildDragGrip(
              isHorizontal: isHorizontal,
              width: isHorizontal ? 18 : 20,
              height: isHorizontal ? 20 : 18,
              iconSize: 15,
              borderRadius: 5,
            ),
            Obx(() {
              final privacyModeState = PrivacyModeState.find(widget.id);
              final canSwitch = pi.displaysCount.value > 1 &&
                  (privacyModeState.isEmpty ||
                      allowDisplaySwitchInPrivacyMode(
                          pi, privacyModeState.value));
              if (!canSwitch) {
                return const SizedBox.shrink();
              }
              return Flex(
                direction: axis,
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  itemGap,
                  _CollapsedMonitorBadge(
                    id: widget.id,
                    ffi: widget.ffi,
                    isHorizontal: isHorizontal,
                  ),
                ],
              );
            }),
            itemGap,
            Obx(() => _CompactPillIconButton(
                  size: btnSize,
                  tooltip:
                      isFullscreen.isTrue ? 'Exit Fullscreen' : 'Fullscreen',
                  tone: isFullscreen.isTrue
                      ? _ToolbarButtonTone.active
                      : _ToolbarButtonTone.normal,
                  icon: isFullscreen.isTrue
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  iconSize: 15,
                  onPressed: () => _setFullscreen(!isFullscreen.value),
                )),
            if (!isMacOS && !isWebDesktop)
              Obx(() {
                if (isFullscreen.isFalse) {
                  return const SizedBox.shrink();
                }
                return Flex(
                  direction: axis,
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    itemGap,
                    _CompactPillIconButton(
                      size: btnSize,
                      tooltip: 'Minimize',
                      icon: Icons.remove_rounded,
                      iconSize: 15,
                      onPressed: _minimize,
                    ),
                  ],
                );
              }),
            itemGap,
            _CompactPillIconButton(
              size: btnSize,
              tooltip: 'Show Toolbar',
              icon: _toolbarCollapseIcon(edge, true),
              iconSize: 16,
              onPressed: () =>
                  widget.state.switchCollapse(widget.ffi.sessionId),
            ),
            if (isWebDesktop) ...[
              itemGap,
              _CompactPillIconButton(
                size: btnSize,
                tooltip: 'Close',
                tone: _ToolbarButtonTone.close,
                icon: Icons.close_rounded,
                iconSize: 15,
                onPressed: () async {
                  if (await showConnEndAuditDialogCloseCanceled(
                      ffi: widget.ffi)) {
                    return;
                  }
                  closeConnection(id: widget.id);
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildToolbar(
      BuildContext context, _ToolbarEdge edge, bool isHorizontal) {
    final innerAxis = isHorizontal ? Axis.horizontal : Axis.vertical;
    final List<Widget> toolbarItems = [];

    // 1) Compact drag grip
    toolbarItems.add(_buildDragGrip(
      isHorizontal: isHorizontal,
      width: isHorizontal ? 20 : 28,
      height: isHorizontal ? 28 : 20,
      iconSize: 15,
      borderRadius: 6,
    ));

    // 2) Subtle separator
    toolbarItems.add(_buildToolbarSeparator(context, isHorizontal));

    final displayEnabled =
        bind.mainGetBuildinOption(key: kOptionHideToolbarDisplaySettings) !=
            'Y';
    if (displayEnabled) {
      final canvas = widget.ffi.canvasModel;
      toolbarItems.add(ListenableBuilder(
          listenable: canvas,
          builder: (context, _) {
            final fit = canvas.viewStyle.style == kRemoteViewStyleAdaptive;
            return _IconMenuButton(
              icon: const Icon(Icons.fit_screen_outlined, size: 17),
              tooltip: 'Scale adaptive',
              label: 'Fit to window',
              tone: fit ? _ToolbarButtonTone.active : _ToolbarButtonTone.normal,
              onPressed: () async {
                await bind.sessionSetViewStyle(
                    sessionId: widget.ffi.sessionId,
                    value: kRemoteViewStyleAdaptive);
                if (mounted) await canvas.updateViewStyle();
              },
            );
          }));
    }

    // 3) Equal-height multi-monitor segmented group + trailing separator
    toolbarItems.add(Obx(() {
      final privacyModeState = PrivacyModeState.find(widget.id);
      if ((privacyModeState.isEmpty ||
              allowDisplaySwitchInPrivacyMode(pi, privacyModeState.value)) &&
          pi.displaysCount.value > 1) {
        return Flex(
          direction: innerAxis,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _MonitorSegmentedControl(
              id: widget.id,
              ffi: widget.ffi,
              isHorizontal: isHorizontal,
            ),
            _buildToolbarSeparator(context, isHorizontal),
          ],
        );
      }
      return const SizedBox.shrink();
    }));

    // 4) Core session controls
    if (!isWebDesktop) {
      toolbarItems.add(_MobileActionMenu(ffi: widget.ffi));
    }
    toolbarItems
        .add(_ControlMenu(id: widget.id, ffi: widget.ffi, state: widget.state));
    if (displayEnabled) {
      toolbarItems.add(_DisplayMenu(
        id: widget.id,
        ffi: widget.ffi,
        state: widget.state,
        setFullscreen: _setFullscreen,
      ));
    }
    // Do not show keyboard for camera connection type.
    if (widget.ffi.connType == ConnType.defaultConn &&
        bind.mainGetBuildinOption(key: kOptionHideToolbarKeyboardSettings) !=
            'Y') {
      toolbarItems.add(_KeyboardMenu(id: widget.id, ffi: widget.ffi));
    }
    toolbarItems.add(_ChatMenu(id: widget.id, ffi: widget.ffi));
    if (!isWeb) {
      toolbarItems.add(_VoiceCallMenu(id: widget.id, ffi: widget.ffi));
    }
    if (!isWeb) {
      toolbarItems.add(_RecordMenu());
    }

    // 5) Subtle separator
    toolbarItems.add(_buildToolbarSeparator(context, isHorizontal));

    // 6) Integrated window / pin / collapse controls
    toolbarItems.add(Obx(() {
      final isFullscreen = stateGlobal.fullscreen;
      return _IconMenuButton(
        tooltip: isFullscreen.isTrue ? 'Exit Fullscreen' : 'Fullscreen',
        tone: isFullscreen.isTrue
            ? _ToolbarButtonTone.active
            : _ToolbarButtonTone.normal,
        icon: Icon(
          isFullscreen.isTrue
              ? Icons.fullscreen_exit_rounded
              : Icons.fullscreen_rounded,
          size: 18,
        ),
        onPressed: () => _setFullscreen(!isFullscreen.value),
      );
    }));
    if (!isMacOS && !isWebDesktop) {
      toolbarItems.add(Obx(() {
        if (stateGlobal.fullscreen.isFalse) {
          return const SizedBox.shrink();
        }
        return _IconMenuButton(
          tooltip: 'Minimize',
          icon: const Icon(Icons.remove_rounded, size: 18),
          onPressed: _minimize,
        );
      }));
    }
    toolbarItems.add(_PinMenu(state: widget.state));
    toolbarItems.add(_IconMenuButton(
      tooltip: 'Hide Toolbar',
      icon: Icon(_toolbarCollapseIcon(edge, false), size: 18),
      onPressed: () => widget.state.switchCollapse(widget.ffi.sessionId),
    ));

    // 7) Subtle separator
    toolbarItems.add(_buildToolbarSeparator(context, isHorizontal));

    // 8) Close session button
    toolbarItems.add(_CloseMenu(id: widget.id, ffi: widget.ffi));

    const toolbarBorderRadius = BorderRadius.all(Radius.circular(11.0));
    return Material(
      elevation: _ToolbarTheme.toolbarElevation(context),
      shadowColor: _ToolbarTheme.shadowColor(context),
      surfaceTintColor: Colors.transparent,
      borderRadius: toolbarBorderRadius,
      color: _ToolbarTheme.surfaceColor(context),
      child: SingleChildScrollView(
        scrollDirection: innerAxis,
        child: Theme(
          data: themeData(context),
          child: _ToolbarLayoutScope(
            isHorizontal: isHorizontal,
            child: _ToolbarTheme.borderWrapper(
              context,
              Padding(
                padding: isHorizontal
                    ? const EdgeInsets.symmetric(horizontal: 6, vertical: 4)
                    : const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: Flex(
                  direction: innerAxis,
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: toolbarItems,
                ),
              ),
              toolbarBorderRadius,
            ),
          ),
        ),
      ),
    );
  }

  ThemeData themeData(BuildContext context) {
    final p = ClientPalette.of(context);
    return Theme.of(context).copyWith(
      menuButtonTheme: MenuButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(164, 31)),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          side: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.focused)
                  ? BorderSide(width: 2, color: p.primaryFg)
                  : BorderSide.none),
          padding: const MaterialStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 10, vertical: 0)),
          shape: MaterialStatePropertyAll(RoundedRectangleBorder(
              borderRadius:
                  BorderRadius.circular(_ToolbarTheme.menuButtonBorderRadius))),
          textStyle: const MaterialStatePropertyAll(
            TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
          ),
          foregroundColor: MaterialStateProperty.resolveWith((states) {
            if (states.contains(MaterialState.disabled)) {
              return const Color(0xFF94A3B8);
            }
            return p.title;
          }),
          backgroundColor: MaterialStateProperty.resolveWith((states) {
            if (!states.contains(MaterialState.disabled) &&
                (states.contains(MaterialState.hovered) ||
                    states.contains(MaterialState.focused) ||
                    states.contains(MaterialState.pressed))) {
              return p.controlHover;
            }
            return Colors.transparent;
          }),
          overlayColor: const MaterialStatePropertyAll(Colors.transparent),
        ),
      ),
      dividerTheme: DividerThemeData(
        space: 9,
        thickness: 1,
        indent: 6,
        endIndent: 6,
        color: _ToolbarTheme.dividerColor(context),
      ),
      menuBarTheme: const MenuBarThemeData(
        style: MenuStyle(
          padding: MaterialStatePropertyAll(EdgeInsets.zero),
          elevation: MaterialStatePropertyAll(0),
          backgroundColor: MaterialStatePropertyAll(Colors.transparent),
          surfaceTintColor: MaterialStatePropertyAll(Colors.transparent),
          shape: MaterialStatePropertyAll(BeveledRectangleBorder()),
        ),
      ),
    );
  }
}

class _PinMenu extends StatelessWidget {
  final ToolbarState state;
  const _PinMenu({Key? key, required this.state}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Obx(
      () => _IconMenuButton(
        assetName: state.pin ? "assets/pinned.svg" : "assets/unpinned.svg",
        tooltip: state.pin ? 'Unpin Toolbar' : 'Pin Toolbar',
        onPressed: state.switchPin,
        tone: state.pin
            ? _ToolbarButtonTone.active
            : _ToolbarButtonTone.normal,
      ),
    );
  }
}

class _MobileActionMenu extends StatelessWidget {
  final FFI ffi;
  const _MobileActionMenu({Key? key, required this.ffi}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final manager = ffi.dialogManager;
    return ListenableBuilder(
      listenable: ffi.ffiModel,
      builder: (context, _) {
        if (!ffi.ffiModel.canNavigateAndroid) return const SizedBox.shrink();
        return Obx(() => _IconMenuButton(
              assetName: 'assets/actions_mobile.svg',
              tooltip: 'Mobile Actions',
              onPressed: () => manager.setMobileActionsOverlayVisible(
                  !manager.mobileActionsOverlayVisible.value),
              tone: manager.mobileActionsOverlayVisible.isTrue
                  ? _ToolbarButtonTone.active
                  : _ToolbarButtonTone.normal,
            ));
      },
    );
  }
}

class _MonitorCycle {
  final String id;
  final FFI ffi;
  const _MonitorCycle(this.id, this.ffi);

  PeerInfo get _pi => ffi.ffiModel.pi;
  int get total => _pi.displays.length;
  int get _current => CurrentDisplayState.find(id).value;
  bool get _inRange => _current >= 0 && _current < total;

  String get label => _inRange ? '${_current + 1}' : '*';
  String get tooltip => '${translate('Switch display')} ($label/$total)';

  void next() {
    final t = total;
    if (t < 2) return;
    final from = _inRange ? _current : -1;
    final target = (from + 1) % t;
    final isChooseDisplayToOpenInNewWindow = _pi.isSupportMultiDisplay &&
        bind.sessionGetDisplaysAsIndividualWindows(sessionId: ffi.sessionId) ==
            'Y';
    if (isChooseDisplayToOpenInNewWindow) {
      openMonitorInNewTabOrWindow(target, ffi.id, _pi);
    } else {
      openMonitorInTheSameTab(target, ffi, _pi, updateCursorPos: false);
    }
  }
}

class _MonitorSegmentedControl extends StatelessWidget {
  final String id;
  final FFI ffi;
  final bool isHorizontal;

  const _MonitorSegmentedControl({
    Key? key,
    required this.id,
    required this.ffi,
    required this.isHorizontal,
  }) : super(key: key);

  bool get supportIndividualWindows =>
      !isWeb && ffi.ffiModel.pi.isSupportMultiDisplay;

  void _selectDisplay(int i, {required bool fromMenu}) {
    final pi = ffi.ffiModel.pi;
    final display = CurrentDisplayState.find(id);
    if (display.value == i) return;
    final isChooseDisplayToOpenInNewWindow = pi.isSupportMultiDisplay &&
        bind.sessionGetDisplaysAsIndividualWindows(sessionId: ffi.sessionId) ==
            'Y';
    if (isChooseDisplayToOpenInNewWindow) {
      openMonitorInNewTabOrWindow(i, ffi.id, pi);
    } else {
      openMonitorInTheSameTab(i, ffi, pi, updateCursorPos: fromMenu);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = _ToolbarTheme.isDark(context);
    final pi = ffi.ffiModel.pi;
    final cycle = _MonitorCycle(id, ffi);
    final axis = isHorizontal ? Axis.horizontal : Axis.vertical;
    final gap =
        isHorizontal ? const SizedBox(width: 2) : const SizedBox(height: 2);

    return Obx(() {
      final count = pi.displays.length;
      if (count < 2) return const SizedBox.shrink();
      final currentDisplay = CurrentDisplayState.find(id).value;
      final isAllActive = currentDisplay == kAllDisplayValue;
      final compactMany = count > 4;
      final showChevron = supportIndividualWindows || compactMany;

      final children = <Widget>[];
      if (!compactMany) {
        for (int i = 0; i < count; i++) {
          if (i > 0) children.add(gap);
          children.add(_MonitorSegmentPill(
            label: '${i + 1}',
            tooltip: translate('#{${i + 1}} monitor'),
            isSelected: currentDisplay == i,
            isAllSelected: isAllActive,
            isHorizontal: isHorizontal,
            onPressed: () => _selectDisplay(i, fromMenu: false),
          ));
        }
      } else {
        children.add(_MonitorSegmentPill(
          label: '${cycle.label}/$count',
          tooltip: cycle.tooltip,
          isSelected: !isAllActive,
          isAllSelected: isAllActive,
          isHorizontal: isHorizontal,
          wide: true,
          onPressed: cycle.next,
        ));
      }

      if (showChevron) {
        children.add(gap);
        children.add(_MonitorOptionsSubmenuButton(
          id: id,
          ffi: ffi,
          isHorizontal: isHorizontal,
          showIndividualDisplays: compactMany,
          supportIndividualWindows: supportIndividualWindows,
          onSelectDisplay: (i) => _selectDisplay(i, fromMenu: true),
        ));
      }

      return Container(
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF232C3D) : const Color(0xFFF1F5F9),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Flex(
          direction: axis,
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: children,
        ),
      );
    });
  }
}

class _MonitorSegmentPill extends StatefulWidget {
  final String label;
  final String tooltip;
  final bool isSelected;
  final bool isAllSelected;
  final bool isHorizontal;
  final bool wide;
  final VoidCallback onPressed;

  const _MonitorSegmentPill({
    Key? key,
    required this.label,
    required this.tooltip,
    required this.isSelected,
    required this.isAllSelected,
    required this.isHorizontal,
    this.wide = false,
    required this.onPressed,
  }) : super(key: key);

  @override
  State<_MonitorSegmentPill> createState() => _MonitorSegmentPillState();
}

class _MonitorSegmentPillState extends State<_MonitorSegmentPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = _ToolbarTheme.isDark(context);
    final Color bg;
    final Color fg;
    if (widget.isSelected) {
      bg = _hovered ? const Color(0xFF1D4ED8) : const Color(0xFF2563EB);
      fg = Colors.white;
    } else if (widget.isAllSelected) {
      bg = _hovered
          ? (isDark ? const Color(0x4D2563EB) : const Color(0xFFBFDBFE))
          : (isDark ? const Color(0x332563EB) : const Color(0xFFDBEAFE));
      fg = isDark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8);
    } else {
      bg = _hovered
          ? (isDark ? const Color(0xFF2E3A50) : const Color(0xFFE2E8F0))
          : Colors.transparent;
      fg = _hovered
          ? (isDark ? Colors.white : const Color(0xFF0F172A))
          : _ToolbarTheme.mutedIconColor(context);
    }

    final constraints = widget.isHorizontal
        ? BoxConstraints(
            minWidth: widget.wide ? 36 : 24,
            minHeight: 24,
            maxHeight: 24,
          )
        : BoxConstraints(
            minWidth: 24,
            maxWidth: 24,
            minHeight: widget.wide ? 28 : 24,
          );

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (mounted) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (mounted) setState(() => _hovered = false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            constraints: constraints,
            padding: widget.wide
                ? (widget.isHorizontal
                    ? const EdgeInsets.symmetric(horizontal: 6)
                    : const EdgeInsets.symmetric(vertical: 3, horizontal: 2))
                : const EdgeInsets.symmetric(horizontal: 4),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(5),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                widget.label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  height: 1,
                  color: fg,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MonitorOptionsSubmenuButton extends StatefulWidget {
  final String id;
  final FFI ffi;
  final bool isHorizontal;
  final bool showIndividualDisplays;
  final bool supportIndividualWindows;
  final ValueChanged<int> onSelectDisplay;

  const _MonitorOptionsSubmenuButton({
    Key? key,
    required this.id,
    required this.ffi,
    required this.isHorizontal,
    required this.showIndividualDisplays,
    required this.supportIndividualWindows,
    required this.onSelectDisplay,
  }) : super(key: key);

  @override
  State<_MonitorOptionsSubmenuButton> createState() =>
      _MonitorOptionsSubmenuButtonState();
}

class _MonitorOptionsSubmenuButtonState
    extends State<_MonitorOptionsSubmenuButton> {
  bool _hovered = false;
  bool _isOpen = false;

  List<Widget> _buildMenuChildren() {
    final pi = widget.ffi.ffiModel.pi;
    final currentDisplay = CurrentDisplayState.find(widget.id).value;
    final items = <Widget>[];

    if (widget.showIndividualDisplays) {
      for (int i = 0; i < pi.displays.length; i++) {
        items.add(RdoMenuButton<int>(
          value: i,
          groupValue: currentDisplay,
          onChanged: (_) => widget.onSelectDisplay(i),
          ffi: widget.ffi,
          child: Text(translate('#{${i + 1}} monitor')),
        ));
      }
    }

    if (widget.supportIndividualWindows && pi.displays.length > 1) {
      items.add(RdoMenuButton<int>(
        value: kAllDisplayValue,
        groupValue: currentDisplay,
        onChanged: (_) => widget.onSelectDisplay(kAllDisplayValue),
        ffi: widget.ffi,
        child: Text(translate('All monitors')),
      ));
      items.add(const Divider());
      final asIndividual = bind.sessionGetDisplaysAsIndividualWindows(
              sessionId: widget.ffi.sessionId) ==
          'Y';
      items.add(CkbMenuButton(
        value: asIndividual,
        onChanged: (value) async {
          if (value == null) return;
          await bind.sessionSetDisplaysAsIndividualWindows(
            sessionId: widget.ffi.sessionId,
            value: value ? 'Y' : 'N',
          );
        },
        ffi: widget.ffi,
        child: Text(translate('Show displays as individual windows')),
      ));
    }

    return items
        .map((e) => _buildPointerTrackWidget(e, widget.ffi))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = _ToolbarTheme.isDark(context);
    final double width = widget.isHorizontal ? 20 : 24;
    final double height = widget.isHorizontal ? 24 : 20;
    final Color bg;
    final Color fg;
    if (_isOpen) {
      bg = isDark ? const Color(0x332563EB) : const Color(0xFFDBEAFE);
      fg = isDark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8);
    } else if (_hovered) {
      bg = isDark ? const Color(0xFF2E3A50) : const Color(0xFFE2E8F0);
      fg = isDark ? Colors.white : const Color(0xFF0F172A);
    } else {
      bg = Colors.transparent;
      fg = _ToolbarTheme.mutedIconColor(context);
    }

    return MenuBar(
      children: [
        SizedBox(
          width: width,
          height: height,
          child: SubmenuButton(
            menuStyle: _ToolbarTheme.defaultMenuStyle(context),
            style: _ToolbarTheme.defaultMenuButtonStyle,
            onOpen: () {
              if (mounted) setState(() => _isOpen = true);
            },
            onClose: () {
              if (mounted) setState(() => _isOpen = false);
            },
            onHover: (value) {
              if (mounted) setState(() => _hovered = value);
            },
            menuChildren: _buildMenuChildren(),
            child: Tooltip(
              message: translate('Select Monitor'),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: width,
                height: height,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 15,
                  color: fg,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ControlMenu extends StatelessWidget {
  final String id;
  final FFI ffi;
  final ToolbarState state;
  _ControlMenu(
      {Key? key, required this.id, required this.ffi, required this.state})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return _IconSubmenuButton(
        tooltip: 'Control Actions',
        svg: "assets/actions.svg",
        tone: _ToolbarButtonTone.normal,
        ffi: ffi,
        menuChildrenGetter: (_) => toolbarControls(context, id, ffi).map((e) {
              if (e.divider) {
                return Divider();
              } else {
                final hint = e.actionId == null
                    ? null
                    : ShortcutDisplay.formatFor(e.actionId!);
                final child = hint == null
                    ? e.child
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(child: e.child),
                          Flexible(
                            child: Padding(
                              padding: const EdgeInsets.only(left: 16),
                              child: Text(
                                hint,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(
                                      color: Theme.of(context).hintColor,
                                    ),
                              ),
                            ),
                          ),
                        ],
                      );
                return MenuButton(
                    child: child,
                    onPressed: e.onPressed,
                    ffi: ffi,
                    trailingIcon: e.trailingIcon);
              }
            }).toList());
  }
}

class ScreenAdjustor {
  final String id;
  final FFI ffi;
  final VoidCallback cbExitFullscreen;
  window_size.Screen? _screen;
  Size? _waylandMaximizedWorkAreaSize;
  Rect? _waylandWorkAreaScreenFrame;
  double? _waylandWorkAreaScaleFactor;
  Rect? _x11WorkArea;
  Rect? _x11WorkAreaScreenFrame;
  double? _x11WorkAreaScaleFactor;

  ScreenAdjustor({
    required this.id,
    required this.ffi,
    required this.cbExitFullscreen,
  });

  bool get isFullscreen => stateGlobal.fullscreen.isTrue;
  int get windowId => stateGlobal.windowId;

  Future<bool?> isWindowMaximized() async {
    try {
      return await WindowController.fromWindowId(windowId).isMaximized();
    } catch (_) {
      // The delayed resolution callback may run after the window is disposed.
      return null;
    }
  }

  adjustWindow(BuildContext context) {
    return futureBuilder(
        future: isWindowCanBeAdjusted(context),
        hasData: (data) {
          final visible = data as bool;
          if (!visible) return Offstage();
          return Column(
            children: [
              MenuButton(
                  leadingIcon: Icon(
                    Icons.fit_screen_rounded,
                    size: 15,
                    color: _ToolbarTheme.mutedIconColor(context),
                  ),
                  child: Text(translate('Adjust Window')),
                  onPressed: () => doAdjustWindow(context),
                  ffi: ffi),
              Divider(),
            ],
          );
        });
  }

  // Linux screen and work-area coordinates can use different units or become
  // unreliable across Wayland/X11 state changes, so normalize reported frames
  // and cache usable work-area measurements before sizing the window.

  Future<void> _updateLinuxWorkAreaCache({
    required window_size.Screen screen,
    required Rect wndRect,
    required bool isWayland,
    required bool isX11,
    required bool forMenu,
  }) async {
    if (isWayland &&
        (_waylandWorkAreaScreenFrame != screen.frame ||
            _waylandWorkAreaScaleFactor != screen.scaleFactor)) {
      _waylandMaximizedWorkAreaSize = null;
      _waylandWorkAreaScreenFrame = screen.frame;
      _waylandWorkAreaScaleFactor = screen.scaleFactor;
    }
    if (isWayland &&
        forMenu &&
        !isFullscreen &&
        await isWindowMaximized() == true) {
      _waylandMaximizedWorkAreaSize = wndRect.size;
    }
    if (isX11 &&
        (_x11WorkAreaScreenFrame != screen.frame ||
            _x11WorkAreaScaleFactor != screen.scaleFactor)) {
      _x11WorkArea = null;
      _x11WorkAreaScreenFrame = screen.frame;
      _x11WorkAreaScaleFactor = screen.scaleFactor;
    }
    if (isX11 && forMenu && !isFullscreen) {
      _x11WorkArea = screen.visibleFrame;
    }
  }

  Future<Rect?> _getEffectiveScreenFrame({
    required window_size.Screen screen,
    required bool isWayland,
    required bool isX11,
    required bool forMenu,
  }) async {
    Rect frameRect = screen.visibleFrame;
    if (isMacOS && forMenu && isFullscreen) {
      List<double>? workArea;
      try {
        workArea = await kMacOSPermChannel
            .invokeListMethod<double>('getMacOSWorkAreaSize');
      } catch (_) {
        return null;
      }
      if (workArea == null || workArea.length != 2) {
        return null;
      }
      frameRect = Rect.fromLTWH(
        frameRect.left,
        frameRect.top,
        workArea[0] < frameRect.width ? workArea[0] : frameRect.width,
        workArea[1] < frameRect.height ? workArea[1] : frameRect.height,
      );
    }
    final x11WorkArea = _x11WorkArea;
    if (isX11 &&
        forMenu &&
        isFullscreen &&
        x11WorkArea != null &&
        (x11WorkArea.width < frameRect.width ||
            x11WorkArea.height < frameRect.height)) {
      frameRect = x11WorkArea;
    }
    final screenScale = screen.scaleFactor;
    if (isWayland && screenScale > 1.01) {
      String monitorLayoutMode;
      try {
        monitorLayoutMode =
            await bind.mainGetCommon(key: 'gnome-monitor-layout-mode');
      } catch (_) {
        monitorLayoutMode = '';
      }
      if (monitorLayoutMode == 'physical') {
        frameRect = Rect.fromLTRB(
          frameRect.left / screenScale,
          frameRect.top / screenScale,
          frameRect.right / screenScale,
          frameRect.bottom / screenScale,
        );
      }
    }
    return frameRect;
  }

  Future<Rect?> _getAdjustedWindowFrame(Size mediaSize,
      {bool forMenu = false}) async {
    final screen = _screen;
    if (screen != null) {
      // Windows window frames use physical pixels while Flutter view sizes are
      // logical. macOS and Linux window frames use the same units as Flutter.
      double scale = isWindows ? screen.scaleFactor : 1.0;
      final Rect wndRect;
      try {
        wndRect = await WindowController.fromWindowId(windowId).getFrame();
      } catch (e) {
        debugPrint("Failed to get frame of window $windowId, it may be hidden");
        return null;
      }
      // On Windows, wndRect is GetWindowRect while mediaSize is GetClientRect.
      // https://stackoverflow.com/a/7561083
      double magicWidth =
          wndRect.right - wndRect.left - mediaSize.width * scale;
      double magicHeight =
          wndRect.bottom - wndRect.top - mediaSize.height * scale;
      final canvasModel = ffi.canvasModel;
      // canvasModel.scale is the rendered scale and already applies kIgnoreDpi.
      // Use it instead of the remote source resolution.
      final isWayland = isLinux && bind.mainCurrentIsWayland();
      final isX11 = isLinux && !isWayland;
      await _updateLinuxWorkAreaCache(
        screen: screen,
        wndRect: wndRect,
        isWayland: isWayland,
        isX11: isX11,
        forMenu: forMenu,
      );
      if (isWindows && forMenu && isFullscreen) {
        // desktop_multi_window's hidden title bar keeps 8 physical pixels on
        // each horizontal edge and at the bottom, plus up to 1px at the top.
        // Fullscreen removes these in WM_NCCALCSIZE, so predict the restored
        // frame's worst-case padding when deciding whether to show the menu.
        magicWidth = 16.0;
        magicHeight = 9.0;
      }
      double horizontalEdges;
      double verticalEdges;
      if (forMenu && (isLinux || ((isMacOS || isWindows) && isFullscreen))) {
        // Linux Adjust Window unmaximizes; macOS and Windows exit fullscreen
        // before resizing. Predict the restored normal-window edges when
        // deciding whether to show the menu item.
        final resizePadding = isLinux && !kUseCompatibleUiMode
            ? kDragToResizeAreaPaddingSize
            : 0.0;
        final windowEdge = kWindowBorderWidth + resizePadding;
        horizontalEdges = windowEdge * 2;
        verticalEdges = kDesktopRemoteTabBarHeight + windowEdge * 2;
      } else {
        horizontalEdges = CanvasModel.leftToEdge + CanvasModel.rightToEdge;
        verticalEdges = CanvasModel.topToEdge + CanvasModel.bottomToEdge;
      }
      final width = (canvasModel.getDisplayWidth() * canvasModel.scale +
                  horizontalEdges) *
              scale +
          magicWidth;
      final height =
          (canvasModel.getDisplayHeight() * canvasModel.scale + verticalEdges) *
                  scale +
              magicHeight;
      double left = wndRect.left + (wndRect.width - width) / 2;
      double top = wndRect.top + (wndRect.height - height) / 2;

      final frameRect = await _getEffectiveScreenFrame(
        screen: screen,
        isWayland: isWayland,
        isX11: isX11,
        forMenu: forMenu,
      );
      if (frameRect == null) {
        return null;
      }
      var availableSize = frameRect.size;
      if (isWayland && forMenu && _waylandMaximizedWorkAreaSize != null) {
        final cachedSize = _waylandMaximizedWorkAreaSize!;
        availableSize = Size(
          cachedSize.width < availableSize.width
              ? cachedSize.width
              : availableSize.width,
          cachedSize.height < availableSize.height
              ? cachedSize.height
              : availableSize.height,
        );
      }
      // A window frame cannot be smaller than its client area. Tolerate small
      // floating-point differences; larger negative values mean the native
      // frame and Flutter view metrics are not synchronized.
      if (magicWidth < -0.1 || magicHeight < -0.1) {
        return null;
      }
      // Reject implausibly small targets to avoid hiding the window.
      if (width < 300 || height < 300) {
        return null;
      }
      // The remote size may change after the menu is built. Reject targets
      // that exceed the available area.
      final exceedsScreen =
          width > availableSize.width || height > availableSize.height;
      if (exceedsScreen) {
        return null;
      }
      if (left < frameRect.left) {
        left = frameRect.left;
      }
      if (top < frameRect.top) {
        top = frameRect.top;
      }
      if ((left + width) > frameRect.right) {
        left = frameRect.right - width;
      }
      if ((top + height) > frameRect.bottom) {
        top = frameRect.bottom - height;
      }
      return Rect.fromLTWH(left, top, width, height);
    }
    return null;
  }

  doAdjustWindow([BuildContext? context]) async {
    // A resolution change is adjusted after a delay, when the menu context may
    // already be disposed. Each desktop_multi_window window has its own engine,
    // so that engine's first view is the current window.
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (context == null && views.isEmpty) {
      return;
    }
    final view = context != null ? View.of(context) : views.first;
    await updateScreen();
    if (_screen != null) {
      final wc = WindowController.fromWindowId(windowId);
      final wasFullscreen = isFullscreen;
      cbExitFullscreen();
      if (wasFullscreen) {
        // Wait for the native fullscreen exit to update the window frame.
        await Future.delayed(Duration(milliseconds: 700));
        await updateScreen();
      }
      if (isLinux) {
        final isMaximized = await isWindowMaximized();
        if (isMaximized == null) {
          return;
        }
        if (isMaximized == true) {
          // setFrame may be ignored while the native window is maximized.
          try {
            await wc.unmaximize();
          } catch (_) {
            return;
          }
          // onWindowUnmaximize updates the look if the compositor restores
          // the window; Hyprland keeps a tiled window maximized.
          // Wait for the window manager and Flutter view metrics to reflect
          // the restored window before calculating and setting its frame.
          await Future.delayed(Duration(milliseconds: 300));
          await updateScreen();
        }
      }
      final mediaSize = MediaQueryData.fromView(view).size;
      final frame = await _getAdjustedWindowFrame(mediaSize);
      if (frame == null) {
        return;
      }
      try {
        await wc.setFrame(frame);
      } catch (_) {
        return;
      }
      if (!isLinux) stateGlobal.setMaximized(false);
    }
  }

  updateScreen() async {
    _screen = await _getCurrentScreen();
  }

  Future<window_size.Screen?> _getCurrentScreen() async {
    try {
      return (await window_size.getWindowInfo()).screen;
    } catch (e) {
      debugPrint('Failed to get current window screen: $e');
      return null;
    }
  }

  Future<bool> isWindowCanBeAdjusted([BuildContext? context]) async {
    if (isWeb) {
      return false;
    }
    // Capture the view before awaiting because the menu context may be disposed.
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (context == null && views.isEmpty) {
      return false;
    }
    final view = context != null ? View.of(context) : views.first;
    final mediaSize = MediaQueryData.fromView(view).size;
    final viewStyle =
        await bind.sessionGetViewStyle(sessionId: ffi.sessionId) ?? '';
    if (viewStyle != kRemoteViewStyleOriginal) {
      return false;
    }
    final remoteCount = RemoteCountState.find().value;
    if (remoteCount != 1) {
      return false;
    }
    await updateScreen();
    if (_screen == null) {
      return false;
    }
    return await _getAdjustedWindowFrame(mediaSize, forMenu: true) != null;
  }
}

class _DisplayMenu extends StatefulWidget {
  final String id;
  final FFI ffi;
  final ToolbarState state;
  final Function(bool) setFullscreen;
  const _DisplayMenu(
      {required this.id,
      required this.ffi,
      required this.state,
      required this.setFullscreen});

  @override
  State<_DisplayMenu> createState() => _DisplayMenuState();
}

class _DisplayMenuState extends State<_DisplayMenu> {
  final RxInt _customPercent = 100.obs;
  late final ScreenAdjustor _screenAdjustor = ScreenAdjustor(
    id: widget.id,
    ffi: widget.ffi,
    cbExitFullscreen: () => widget.setFullscreen(false),
  );

  int get windowId => stateGlobal.windowId;
  Map<String, bool> get perms => widget.ffi.ffiModel.permissions;
  PeerInfo get pi => widget.ffi.ffiModel.pi;
  FfiModel get ffiModel => widget.ffi.ffiModel;
  FFI get ffi => widget.ffi;
  String get id => widget.id;

  @override
  void initState() {
    super.initState();
    // Initialize custom percent from stored option once
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        final v = await getSessionCustomScalePercent(widget.ffi.sessionId);
        if (!mounted) return;
        if (_customPercent.value != v) {
          _customPercent.value = v;
        }
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    menuChildrenGetter(_IconSubmenuButtonState state) {
      final menuChildren = <Widget>[
        _screenAdjustor.adjustWindow(context),
        viewStyle(customPercent: _customPercent),
        scrollStyle(state, colorScheme),
        imageQuality(),
        codec(),
        if (ffi.connType == ConnType.defaultConn)
          _ResolutionsMenu(
            id: widget.id,
            ffi: widget.ffi,
            screenAdjustor: _screenAdjustor,
          ),
        if (showVirtualDisplayMenu(ffi) && ffi.connType == ConnType.defaultConn)
          _SubmenuButton(
            ffi: widget.ffi,
            leadingIconData: Icons.monitor_rounded,
            menuChildren: getVirtualDisplayMenuChildren(ffi, id, null),
            child: Text(translate("Virtual display")),
          ),
        if (ffi.connType == ConnType.defaultConn) cursorToggles(),
        Divider(),
        toggles(),
      ];
      // privacy mode
      final privacyModeState = PrivacyModeState.find(id);
      if (ffi.connType == ConnType.defaultConn &&
          (pi.features.privacyMode || privacyModeState.isNotEmpty) &&
          (ffiModel.keyboard || privacyModeState.isNotEmpty)) {
        final privacyModeList =
            toolbarPrivacyMode(privacyModeState, context, id, ffi);
        if (privacyModeList.length == 1) {
          menuChildren.add(CkbMenuButton(
              value: privacyModeList[0].value,
              onChanged: privacyModeList[0].onChanged,
              child: privacyModeList[0].child,
              ffi: ffi));
        } else if (privacyModeList.length > 1) {
          menuChildren.addAll([
            Divider(),
            _SubmenuButton(
                ffi: widget.ffi,
                leadingIconData: Icons.visibility_off_outlined,
                child: Text(translate('Privacy mode')),
                menuChildren: privacyModeList
                    .map((e) => CkbMenuButton(
                        value: e.value,
                        onChanged: e.onChanged,
                        child: e.child,
                        ffi: ffi))
                    .toList()),
          ]);
        }
      }
      return menuChildren;
    }

    return _IconSubmenuButton(
      tooltip: 'Display Settings',
      label: 'Image Quality',
      svg: "assets/display.svg",
      ffi: widget.ffi,
      tone: _ToolbarButtonTone.normal,
      menuChildrenGetter: menuChildrenGetter,
    );
  }

  viewStyle({required RxInt customPercent}) {
    return futureBuilder(
        future: toolbarViewStyle(context, widget.id, widget.ffi),
        hasData: (data) {
          final v = data as List<TRadioMenu<String>>;
          final bool isCustomSelected = v.isNotEmpty
              ? v.first.groupValue == kRemoteViewStyleCustom
              : false;
          return Column(children: [
            ...v.map((e) {
              final isCustom = e.value == kRemoteViewStyleCustom;
              final child =
                  isCustom ? Text(translate('Scale custom')) : e.child;
              // Whether the current selection is already custom
              final bool isGroupCustomSelected =
                  e.groupValue == kRemoteViewStyleCustom;
              // Keep menu open when switching INTO custom so the slider is visible immediately
              final bool keepOpenForThisItem =
                  isCustom && !isGroupCustomSelected;
              return RdoMenuButton<String>(
                  value: e.value,
                  groupValue: e.groupValue,
                  onChanged: (value) {
                    // Perform the original change
                    e.onChanged?.call(value);
                    // Only force a rebuild when we keep the menu open to reveal the slider
                    if (keepOpenForThisItem) {
                      setState(() {});
                    }
                  },
                  child: child,
                  ffi: ffi,
                  // When entering custom, keep submenu open to show the slider controls
                  closeOnActivate: !keepOpenForThisItem);
            }).toList(),
            // Only show a divider when custom is NOT selected
            if (!isCustomSelected) Divider(),
            _customControlsIfCustomSelected(
                onChanged: (v) => customPercent.value = v),
          ]);
        });
  }

  Widget _customControlsIfCustomSelected({ValueChanged<int>? onChanged}) {
    return futureBuilder(future: () async {
      final current = await bind.sessionGetViewStyle(sessionId: ffi.sessionId);
      return current == kRemoteViewStyleCustom;
    }(), hasData: (data) {
      final isCustom = data as bool;
      return AnimatedSwitcher(
        duration: Duration(milliseconds: 220),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        child: isCustom
            ? _CustomScaleMenuControls(ffi: ffi, onChanged: onChanged)
            : SizedBox.shrink(),
      );
    });
  }

  scrollStyle(_IconSubmenuButtonState state, ColorScheme colorScheme) {
    return futureBuilder(future: () async {
      final viewStyle =
          await bind.sessionGetViewStyle(sessionId: ffi.sessionId) ?? '';
      final visible = viewStyle == kRemoteViewStyleOriginal ||
          viewStyle == kRemoteViewStyleCustom;
      final scrollStyle =
          await bind.sessionGetScrollStyle(sessionId: ffi.sessionId) ?? '';
      final edgeScrollEdgeThickness = await bind
          .sessionGetEdgeScrollEdgeThickness(sessionId: ffi.sessionId);
      return {
        'visible': visible,
        'scrollStyle': scrollStyle,
        'edgeScrollEdgeThickness': edgeScrollEdgeThickness,
      };
    }(), hasData: (data) {
      final visible = data['visible'] as bool;
      if (!visible) return Offstage();
      final groupValue = data['scrollStyle'] as String;
      final edgeScrollEdgeThickness = data['edgeScrollEdgeThickness'] as int;

      onChangeScrollStyle(String? value) async {
        if (value == null) return;
        await bind.sessionSetScrollStyle(
            sessionId: ffi.sessionId, value: value);
        widget.ffi.canvasModel.updateScrollStyle();
        state.setState(() {});
      }

      onChangeEdgeScrollEdgeThickness(double? value) async {
        if (value == null) return;
        final newThickness = value.round();
        await bind.sessionSetEdgeScrollEdgeThickness(
            sessionId: ffi.sessionId, value: newThickness);
        widget.ffi.canvasModel.updateEdgeScrollEdgeThickness(newThickness);
        state.setState(() {});
      }

      return Obx(() => Column(children: [
            RdoMenuButton<String>(
              child: Text(translate('ScrollAuto')),
              value: kRemoteScrollStyleAuto,
              groupValue: groupValue,
              onChanged: widget.ffi.canvasModel.imageOverflow.value
                  ? (value) => onChangeScrollStyle(value)
                  : null,
              closeOnActivate: groupValue != kRemoteScrollStyleEdge,
              ffi: widget.ffi,
            ),
            RdoMenuButton<String>(
              child: Text(translate('Scrollbar')),
              value: kRemoteScrollStyleBar,
              groupValue: groupValue,
              onChanged: widget.ffi.canvasModel.imageOverflow.value
                  ? (value) => onChangeScrollStyle(value)
                  : null,
              closeOnActivate: groupValue != kRemoteScrollStyleEdge,
              ffi: widget.ffi,
            ),
            if (!isWeb) ...[
              RdoMenuButton<String>(
                child: Text(translate('ScrollEdge')),
                value: kRemoteScrollStyleEdge,
                groupValue: groupValue,
                closeOnActivate: false,
                onChanged: widget.ffi.canvasModel.imageOverflow.value
                    ? (value) => onChangeScrollStyle(value)
                    : null,
                ffi: widget.ffi,
              ),
              Offstage(
                  offstage: groupValue != kRemoteScrollStyleEdge,
                  child: EdgeThicknessControl(
                    value: edgeScrollEdgeThickness.toDouble(),
                    onChanged: onChangeEdgeScrollEdgeThickness,
                    colorScheme: colorScheme,
                  )),
            ],
            Divider(),
          ]));
    });
  }

  imageQuality() {
    return futureBuilder(
        future: toolbarImageQuality(context, widget.id, widget.ffi),
        hasData: (data) {
          final v = data as List<TRadioMenu<String>>;
          return _SubmenuButton(
            ffi: widget.ffi,
            leadingIconData: Icons.tune_rounded,
            child: Text(translate('Image Quality')),
            menuChildren: v
                .map((e) => RdoMenuButton<String>(
                    value: e.value,
                    groupValue: e.groupValue,
                    onChanged: e.onChanged,
                    child: e.child,
                    ffi: ffi))
                .toList(),
          );
        });
  }

  codec() {
    return futureBuilder(
        future: toolbarCodec(context, id, ffi),
        hasData: (data) {
          final v = data as List<TRadioMenu<String>>;
          if (v.isEmpty) return Offstage();

          return _SubmenuButton(
              ffi: widget.ffi,
              leadingIconData: Icons.memory_rounded,
              child: Text(translate('Codec')),
              menuChildren: v
                  .map((e) => RdoMenuButton(
                      value: e.value,
                      groupValue: e.groupValue,
                      onChanged: e.onChanged,
                      child: e.child,
                      ffi: ffi))
                  .toList());
        });
  }

  cursorToggles() {
    return futureBuilder(
        future: toolbarCursor(context, id, ffi),
        hasData: (data) {
          final v = data as List<TToggleMenu>;
          if (v.isEmpty) return Offstage();
          return Column(children: [
            Divider(),
            ...v
                .map((e) => CkbMenuButton(
                    value: e.value,
                    onChanged: e.onChanged,
                    child: e.child,
                    ffi: ffi))
                .toList(),
          ]);
        });
  }

  toggles() {
    return futureBuilder(
        future: toolbarDisplayToggle(context, id, ffi),
        hasData: (data) {
          final v = data as List<TToggleMenu>;
          if (v.isEmpty) return Offstage();
          return Column(
              children: v
                  .map((e) => CkbMenuButton(
                      value: e.value,
                      onChanged: e.onChanged,
                      child: e.child,
                      ffi: ffi))
                  .toList());
        });
  }
}

class _CustomScaleMenuControls extends StatefulWidget {
  final FFI ffi;
  final ValueChanged<int>? onChanged;
  const _CustomScaleMenuControls({Key? key, required this.ffi, this.onChanged})
      : super(key: key);

  @override
  State<_CustomScaleMenuControls> createState() =>
      _CustomScaleMenuControlsState();
}

class _CustomScaleMenuControlsState
    extends CustomScaleControls<_CustomScaleMenuControls> {
  @override
  FFI get ffi => widget.ffi;

  @override
  ValueChanged<int>? get onScaleChanged => widget.onChanged;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    const smallBtnConstraints = BoxConstraints(minWidth: 28, minHeight: 28);

    final sliderControl = Semantics(
      label: translate('Custom scale slider'),
      value: '$scaleValue%',
      child: SliderTheme(
        data: SliderTheme.of(context).copyWith(
          activeTrackColor: colorScheme.primary,
          thumbColor: colorScheme.primary,
          overlayColor: colorScheme.primary.withOpacity(0.1),
          showValueIndicator: ShowValueIndicator.never,
          thumbShape: _RectValueThumbShape(
            min: CustomScaleControls.minPercent.toDouble(),
            max: CustomScaleControls.maxPercent.toDouble(),
            width: 52,
            height: 24,
            radius: 4,
            displayValueForNormalized: (t) => mapPosToPercent(t),
          ),
        ),
        child: Slider(
          value: scalePos,
          min: 0.0,
          max: 1.0,
          // Use a wide range of divisions (calculated as (CustomScaleControls.maxPercent - CustomScaleControls.minPercent)) to provide ~1% precision increments.
          // This allows users to set precise scale values. Lower values would require more fine-tuning via the +/- buttons, which is undesirable for big ranges.
          divisions:
              (CustomScaleControls.maxPercent - CustomScaleControls.minPercent)
                  .round(),
          onChanged: onSliderChanged,
        ),
      ),
    );

    return Column(children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12.0),
        child: Row(children: [
          Tooltip(
            message: translate('Decrease'),
            child: IconButton(
              iconSize: 16,
              padding: EdgeInsets.all(1),
              constraints: smallBtnConstraints,
              icon: const Icon(Icons.remove),
              onPressed: () => nudgeScale(-1),
            ),
          ),
          Expanded(child: sliderControl),
          Tooltip(
            message: translate('Increase'),
            child: IconButton(
              iconSize: 16,
              padding: EdgeInsets.all(1),
              constraints: smallBtnConstraints,
              icon: const Icon(Icons.add),
              onPressed: () => nudgeScale(1),
            ),
          ),
        ]),
      ),
      Divider(),
    ]);
  }
}

// Lightweight rectangular thumb that paints the current percentage.
// Stateless and uses only SliderTheme colors; avoids allocations beyond a TextPainter per frame.
class _RectValueThumbShape extends SliderComponentShape {
  final double min;
  final double max;
  final double width;
  final double height;
  final double radius;
  final String unit;
  // Optional mapper to compute display value from normalized position [0,1]
  // If null, falls back to linear interpolation between min and max.
  final int Function(double normalized)? displayValueForNormalized;

  const _RectValueThumbShape({
    required this.min,
    required this.max,
    required this.width,
    required this.height,
    required this.radius,
    this.displayValueForNormalized,
    this.unit = '%',
  });

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) {
    return Size(width, height);
  }

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final Canvas canvas = context.canvas;

    // Resolve color based on enabled/disabled animation, with safe fallbacks.
    final ColorTween colorTween = ColorTween(
      begin: sliderTheme.disabledThumbColor,
      end: sliderTheme.thumbColor,
    );
    final Color? evaluatedColor = colorTween.evaluate(enableAnimation);
    final Color? thumbColor = sliderTheme.thumbColor;
    final Color fillColor = evaluatedColor ?? thumbColor ?? Colors.blueAccent;

    final RRect rrect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: center, width: width, height: height),
      Radius.circular(radius),
    );
    final Paint paint = Paint()..color = fillColor;
    canvas.drawRRect(rrect, paint);

    // Compute displayed value from normalized slider value.
    final int displayValue = displayValueForNormalized != null
        ? displayValueForNormalized!(value)
        : (min + value * (max - min)).round();
    final TextSpan span = TextSpan(
      text: '$displayValue$unit',
      style: const TextStyle(
        color: Colors.white,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
    );
    final TextPainter tp = TextPainter(
      text: span,
      textAlign: TextAlign.center,
      textDirection: textDirection,
    );
    tp.layout(maxWidth: width - 4);
    tp.paint(
        canvas, Offset(center.dx - tp.width / 2, center.dy - tp.height / 2));
  }
}

class _ResolutionsMenu extends StatefulWidget {
  final String id;
  final FFI ffi;
  final ScreenAdjustor screenAdjustor;

  _ResolutionsMenu({
    Key? key,
    required this.id,
    required this.ffi,
    required this.screenAdjustor,
  }) : super(key: key);

  @override
  State<_ResolutionsMenu> createState() => _ResolutionsMenuState();
}

const double _kCustomResolutionEditingWidth = 42;
const _kCustomResolutionValue = 'custom';

class _ResolutionsMenuState extends State<_ResolutionsMenu> {
  String _groupValue = '';
  Resolution? _localResolution;

  TextEditingController? _customWidth;
  TextEditingController? _customHeight;

  TextEditingController get _customWidthController => _customWidth ??=
      TextEditingController(text: rect?.width.toInt().toString() ?? '');
  TextEditingController get _customHeightController => _customHeight ??=
      TextEditingController(text: rect?.height.toInt().toString() ?? '');

  FFI get ffi => widget.ffi;
  PeerInfo get pi => widget.ffi.ffiModel.pi;
  FfiModel get ffiModel => widget.ffi.ffiModel;
  Rect? get rect => scaledRect();
  List<Resolution> get resolutions => pi.resolutions;
  bool get isWayland => bind.mainCurrentIsWayland();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _getLocalResolutionWayland();
    });
  }

  @override
  void dispose() {
    _customWidth?.dispose();
    _customHeight?.dispose();
    super.dispose();
  }

  Rect? scaledRect() {
    final scale = pi.scaleOfDisplay(pi.currentDisplay);
    final rect = ffiModel.rect;
    if (rect == null) {
      return null;
    }
    return Rect.fromLTWH(
      rect.left,
      rect.top,
      rect.width / scale,
      rect.height / scale,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isVirtualDisplay = ffiModel.isVirtualDisplayResolution;
    final visible = ffiModel.keyboard &&
        (isVirtualDisplay || resolutions.length > 1) &&
        pi.currentDisplay != kAllDisplayValue;
    if (!visible) return Offstage();
    final showOriginalBtn =
        ffiModel.isOriginalResolutionSet && !ffiModel.isOriginalResolution;
    final showFitLocalBtn = !_isRemoteResolutionFitLocal();
    _setGroupValue();
    return _SubmenuButton(
      ffi: widget.ffi,
      leadingIconData: Icons.aspect_ratio_rounded,
      menuChildren: <Widget>[
            _OriginalResolutionMenuButton(context, showOriginalBtn),
            _FitLocalResolutionMenuButton(context, showFitLocalBtn),
            _customResolutionMenuButton(context, isVirtualDisplay),
            _menuDivider(showOriginalBtn, showFitLocalBtn, isVirtualDisplay),
          ] +
          _supportedResolutionMenuButtons(),
      child: Text(translate("Resolution")),
    );
  }

  _setGroupValue() {
    if (pi.currentDisplay == kAllDisplayValue) {
      return;
    }
    final lastGroupValue =
        stateGlobal.getLastResolutionGroupValue(widget.id, pi.currentDisplay);
    if (lastGroupValue == _kCustomResolutionValue) {
      _groupValue = _kCustomResolutionValue;
    } else {
      _groupValue =
          '${(rect?.width ?? 0).toInt()}x${(rect?.height ?? 0).toInt()}';
    }
  }

  _menuDivider(
      bool showOriginalBtn, bool showFitLocalBtn, bool isVirtualDisplay) {
    return Offstage(
      offstage: !(showOriginalBtn || showFitLocalBtn || isVirtualDisplay),
      child: Divider(),
    );
  }

  Future<void> _getLocalResolutionWayland() async {
    if (!isWayland) return _getLocalResolution();
    try {
      final window = await window_size.getWindowInfo();
      final screen = window.screen;
      if (screen != null && mounted) {
        setState(() {
          _localResolution = Resolution(
            screen.frame.width.toInt(),
            screen.frame.height.toInt(),
          );
        });
      }
    } catch (e) {
      debugPrint('Failed to get local resolution on Wayland: $e');
    }
  }

  _getLocalResolution() {
    _localResolution = null;
    final String mainDisplay = bind.mainGetMainDisplay();
    if (mainDisplay.isNotEmpty) {
      try {
        final display = json.decode(mainDisplay);
        if (display['w'] != null && display['h'] != null) {
          _localResolution = Resolution(display['w'], display['h']);
          if (isWeb) {
            if (display['scaleFactor'] != null) {
              _localResolution = Resolution(
                (display['w'] / display['scaleFactor']).toInt(),
                (display['h'] / display['scaleFactor']).toInt(),
              );
            }
          }
        }
      } catch (e) {
        debugPrint('Failed to decode $mainDisplay, $e');
      }
    }
  }

  // This widget has been unmounted, so the State no longer has a context
  _onChanged(String? value) async {
    if (pi.currentDisplay == kAllDisplayValue) {
      return;
    }
    stateGlobal.setLastResolutionGroupValue(
        widget.id, pi.currentDisplay, value);
    if (value == null) return;

    int? w;
    int? h;
    if (value == _kCustomResolutionValue) {
      w = int.tryParse(_customWidthController.text);
      h = int.tryParse(_customHeightController.text);
    } else {
      final list = value.split('x');
      if (list.length == 2) {
        w = int.tryParse(list[0]);
        h = int.tryParse(list[1]);
      }
    }

    if (w != null && h != null) {
      if (w != rect?.width.toInt() || h != rect?.height.toInt()) {
        await _changeResolution(w, h);
      }
    }
  }

  _changeResolution(int w, int h) async {
    if (pi.currentDisplay == kAllDisplayValue) {
      return;
    }
    await bind.sessionChangeResolution(
      sessionId: ffi.sessionId,
      display: pi.currentDisplay,
      width: w,
      height: h,
    );
    Future.delayed(Duration(seconds: 3), () async {
      final rect = ffiModel.rect;
      if (rect == null) {
        return;
      }
      if (w == rect.width.toInt() && h == rect.height.toInt()) {
        if (!await widget.screenAdjustor.isWindowCanBeAdjusted()) {
          return;
        }
        if (widget.screenAdjustor.isFullscreen) {
          return;
        }
        if ((await widget.screenAdjustor.isWindowMaximized()) == false) {
          // This delayed callback can outlive the menu State, so its context
          // is unsafe.
          widget.screenAdjustor.doAdjustWindow();
        }
      }
    });
  }

  Widget _OriginalResolutionMenuButton(
      BuildContext context, bool showOriginalBtn) {
    final display = pi.tryGetDisplayIfNotAllDisplay();
    if (display == null) {
      return Offstage();
    }
    if (!resolutions.any((e) =>
        e.width == display.originalWidth &&
        e.height == display.originalHeight)) {
      return Offstage();
    }
    return Offstage(
      offstage: !showOriginalBtn,
      child: MenuButton(
        leadingIcon: const SizedBox(width: 15),
        onPressed: () =>
            _changeResolution(display.originalWidth, display.originalHeight),
        ffi: widget.ffi,
        child: Text(
            '${translate('resolution_original_tip')} ${display.originalWidth}x${display.originalHeight}'),
      ),
    );
  }

  Widget _FitLocalResolutionMenuButton(
      BuildContext context, bool showFitLocalBtn) {
    return Offstage(
      offstage: !showFitLocalBtn,
      child: MenuButton(
        leadingIcon: const SizedBox(width: 15),
        onPressed: () {
          final resolution = _getBestFitResolution();
          if (resolution != null) {
            _changeResolution(resolution.width, resolution.height);
          }
        },
        ffi: widget.ffi,
        child: Text(
            '${translate('resolution_fit_local_tip')} ${_localResolution?.width ?? 0}x${_localResolution?.height ?? 0}'),
      ),
    );
  }

  Widget _customResolutionMenuButton(BuildContext context, isVirtualDisplay) {
    return Offstage(
      offstage: !isVirtualDisplay,
      child: RdoMenuButton(
        value: _kCustomResolutionValue,
        groupValue: _groupValue,
        onChanged: (String? value) => _onChanged(value),
        ffi: widget.ffi,
        child: Row(
          children: [
            Text('${translate('resolution_custom_tip')} '),
            SizedBox(
              width: _kCustomResolutionEditingWidth,
              child: _resolutionInput(_customWidthController),
            ),
            Text(' x '),
            SizedBox(
              width: _kCustomResolutionEditingWidth,
              child: _resolutionInput(_customHeightController),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resolutionInput(TextEditingController controller) {
    return TextField(
      decoration: InputDecoration(
        border: InputBorder.none,
        isDense: true,
        contentPadding: EdgeInsets.fromLTRB(3, 3, 3, 3),
      ),
      keyboardType: TextInputType.number,
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(4),
        FilteringTextInputFormatter.allow(RegExp(r'[0-9]')),
      ],
      controller: controller,
    ).workaroundFreezeLinuxMint();
  }

  List<Widget> _supportedResolutionMenuButtons() => resolutions
      .map((e) => RdoMenuButton(
          value: '${e.width}x${e.height}',
          groupValue: _groupValue,
          onChanged: (String? value) => _onChanged(value),
          ffi: widget.ffi,
          child: Text('${e.width}x${e.height}')))
      .toList();

  Resolution? _getBestFitResolution() {
    if (_localResolution == null) {
      return null;
    }

    if (ffiModel.isVirtualDisplayResolution) {
      return _localResolution!;
    }

    for (final r in resolutions) {
      if (r.width == _localResolution!.width &&
          r.height == _localResolution!.height) {
        return r;
      }
    }

    return null;
  }

  bool _isRemoteResolutionFitLocal() {
    if (_localResolution == null) {
      return true;
    }
    final bestFitResolution = _getBestFitResolution();
    if (bestFitResolution == null) {
      return true;
    }
    return bestFitResolution.width == rect?.width.toInt() &&
        bestFitResolution.height == rect?.height.toInt();
  }
}

class _KeyboardMenu extends StatelessWidget {
  final String id;
  final FFI ffi;
  _KeyboardMenu({
    Key? key,
    required this.id,
    required this.ffi,
  }) : super(key: key);

  PeerInfo get pi => ffi.ffiModel.pi;

  @override
  Widget build(BuildContext context) {
    var ffiModel = Provider.of<FfiModel>(context);
    if (!ffiModel.keyboard) return Offstage();
    toolbarToggles() {
      final toggles = toolbarKeyboardToggles(ffi)
          .map((e) => CkbMenuButton(
              value: e.value,
              onChanged: e.onChanged,
              child: e.child,
              ffi: ffi) as Widget)
          .toList();
      if (toggles.isNotEmpty) {
        toggles.add(Divider());
      }
      return toggles;
    }

    return _IconSubmenuButton(
        tooltip: 'Keyboard Settings',
        label: 'Keyboard',
        svg: "assets/keyboard_mouse.svg",
        ffi: ffi,
        tone: _ToolbarButtonTone.normal,
        menuChildrenGetter: (_) => [
              keyboardMode(),
              localKeyboardType(context),
              inputSource(),
              Divider(),
              viewMode(),
              if ([kPeerPlatformWindows, kPeerPlatformMacOS, kPeerPlatformLinux]
                  .contains(pi.platform))
                showMyCursor(),
              Divider(),
              ...toolbarToggles(),
              ...mouseSpeed(context),
              ...mobileActions(),
            ]);
  }

  mouseSpeed(BuildContext context) {
    final speedWidgets = [];
    final sessionId = ffi.sessionId;
    if (isDesktop) {
      if (ffi.ffiModel.keyboard) {
        final enabled = !ffi.ffiModel.viewOnly;
        final trackpad = MenuButton(
          leadingIcon: Icon(
            Icons.speed_rounded,
            size: 15,
            color: _ToolbarTheme.mutedIconColor(context),
          ),
          child: Text(translate('Trackpad speed')),
          onPressed: enabled ? () => trackpadSpeedDialog(sessionId, ffi) : null,
          ffi: ffi,
        );
        speedWidgets.add(trackpad);
      }
    }
    return speedWidgets;
  }

  keyboardMode() {
    return futureBuilder(future: () async {
      return await bind.sessionGetKeyboardMode(sessionId: ffi.sessionId) ??
          kKeyLegacyMode;
    }(), hasData: (data) {
      final groupValue = data as String;
      List<InputModeMenu> modes = [
        InputModeMenu(key: kKeyLegacyMode, menu: 'Legacy mode'),
        InputModeMenu(key: kKeyMapMode, menu: 'Map mode'),
        InputModeMenu(key: kKeyTranslateMode, menu: 'Translate mode'),
      ];
      List<RdoMenuButton> list = [];
      final enabled = !ffi.ffiModel.viewOnly;
      onChanged(String? value) async {
        if (value == null) return;
        await bind.sessionSetKeyboardMode(
            sessionId: ffi.sessionId, value: value);
        await ffi.inputModel.updateKeyboardMode();
      }

      // If use flutter to grab keys, we can only use one mode.
      // Map mode and Legacy mode, at least one of them is supported.
      String? modeOnly;
      // Keep both map and legacy mode on web at the moment.
      // TODO: Remove legacy mode after web supports translate mode on web.
      if (isInputSourceFlutter && isDesktop) {
        if (bind.sessionIsKeyboardModeSupported(
            sessionId: ffi.sessionId, mode: kKeyMapMode)) {
          modeOnly = kKeyMapMode;
        } else if (bind.sessionIsKeyboardModeSupported(
            sessionId: ffi.sessionId, mode: kKeyLegacyMode)) {
          modeOnly = kKeyLegacyMode;
        }
      }

      for (InputModeMenu mode in modes) {
        if (modeOnly != null && mode.key != modeOnly) {
          continue;
        } else if (!bind.sessionIsKeyboardModeSupported(
            sessionId: ffi.sessionId, mode: mode.key)) {
          continue;
        }

        if (pi.isWayland && mode.key != kKeyMapMode) {
          continue;
        }

        final text = translate(mode.menu);
        list.add(RdoMenuButton<String>(
          child: Text(text),
          value: mode.key,
          groupValue: groupValue,
          onChanged: enabled ? onChanged : null,
          ffi: ffi,
        ));
      }
      return Column(children: list);
    });
  }

  localKeyboardType(BuildContext context) {
    final localPlatform = getLocalPlatformForKBLayoutType(pi.platform);
    final visible = localPlatform != '';
    if (!visible) return Offstage();
    final enabled = !ffi.ffiModel.viewOnly;
    final muted = _ToolbarTheme.mutedIconColor(context);
    return Column(
      children: [
        Divider(),
        MenuButton(
          leadingIcon: Icon(Icons.keyboard_outlined, size: 15, color: muted),
          child: Text(
              '${translate('Local keyboard type')}: ${KBLayoutType.value}'),
          trailingIcon: Icon(Icons.settings_outlined, size: 15, color: muted),
          ffi: ffi,
          onPressed: enabled
              ? () => showKBLayoutTypeChooser(localPlatform, ffi.dialogManager)
              : null,
        )
      ],
    );
  }

  inputSource() {
    final supportedInputSource = bind.mainSupportedInputSource();
    if (supportedInputSource.isEmpty) return Offstage();
    late final List<dynamic> supportedInputSourceList;
    try {
      supportedInputSourceList = jsonDecode(supportedInputSource);
    } catch (e) {
      debugPrint('Failed to decode $supportedInputSource, $e');
      return;
    }
    if (supportedInputSourceList.length < 2) return Offstage();
    final inputSource = stateGlobal.getInputSource();
    final enabled = !ffi.ffiModel.viewOnly;
    final children = <Widget>[Divider()];
    children.addAll(supportedInputSourceList.map((e) {
      final d = e as List<dynamic>;
      return RdoMenuButton<String>(
        child: Text(translate(d[1] as String)),
        value: d[0] as String,
        groupValue: inputSource,
        onChanged: enabled
            ? (v) async {
                if (v != null) {
                  await stateGlobal.setInputSource(ffi.sessionId, v);
                  // Release native input; see the macOS trade-offs in RemotePage.
                  if (isMacOS) ffi.inputModel.enterOrLeave(false);
                  await ffi.ffiModel.checkDesktopKeyboardMode();
                  await ffi.inputModel.updateKeyboardMode();
                }
              }
            : null,
        ffi: ffi,
      );
    }));
    return Column(children: children);
  }

  viewMode() {
    final ffiModel = ffi.ffiModel;
    final enabled = versionCmp(pi.version, '1.2.0') >= 0 && ffiModel.keyboard;
    return CkbMenuButton(
        value: ffiModel.viewOnly,
        onChanged: enabled
            ? (value) async {
                if (value == null) return;
                await bind.sessionToggleOption(
                    sessionId: ffi.sessionId, value: kOptionToggleViewOnly);
                final viewOnly = await bind.sessionGetToggleOption(
                    sessionId: ffi.sessionId, arg: kOptionToggleViewOnly);
                ffiModel.setViewOnly(id, viewOnly ?? value);
                final showMyCursor = await bind.sessionGetToggleOption(
                    sessionId: ffi.sessionId, arg: kOptionToggleShowMyCursor);
                ffiModel.setShowMyCursor(showMyCursor ?? value);
              }
            : null,
        ffi: ffi,
        child: Text(translate('View Mode')));
  }

  showMyCursor() {
    final ffiModel = ffi.ffiModel;
    return CkbMenuButton(
            value: ffiModel.showMyCursor,
            onChanged: (value) async {
              if (value == null) return;
              await bind.sessionToggleOption(
                  sessionId: ffi.sessionId, value: kOptionToggleShowMyCursor);
              final showMyCursor = await bind.sessionGetToggleOption(
                      sessionId: ffi.sessionId,
                      arg: kOptionToggleShowMyCursor) ??
                  value;
              ffiModel.setShowMyCursor(showMyCursor);

              // Also set view only if showMyCursor is enabled and viewOnly is not enabled.
              if (showMyCursor && !ffiModel.viewOnly) {
                await bind.sessionToggleOption(
                    sessionId: ffi.sessionId, value: kOptionToggleViewOnly);
                final viewOnly = await bind.sessionGetToggleOption(
                    sessionId: ffi.sessionId, arg: kOptionToggleViewOnly);
                ffiModel.setViewOnly(id, viewOnly ?? value);
              }
            },
            ffi: ffi,
            child: Text(translate('Show my cursor')))
        .paddingOnly(left: 18.0);
  }

  mobileActions() {
    if (pi.platform != kPeerPlatformAndroid) return [];
    final enabled = versionCmp(pi.version, '1.2.7') >= 0;
    if (!enabled) return [];
    return [
      Divider(),
      MenuButton(
          child: Text(translate('Back')),
          onPressed: () => ffi.inputModel.onMobileBack(),
          ffi: ffi),
      MenuButton(
          child: Text(translate('Home')),
          onPressed: () => ffi.inputModel.onMobileHome(),
          ffi: ffi),
      MenuButton(
          child: Text(translate('Apps')),
          onPressed: () => ffi.inputModel.onMobileApps(),
          ffi: ffi),
      MenuButton(
          child: Text(translate('Volume up')),
          onPressed: () => ffi.inputModel.onMobileVolumeUp(),
          ffi: ffi),
      MenuButton(
          child: Text(translate('Volume down')),
          onPressed: () => ffi.inputModel.onMobileVolumeDown(),
          ffi: ffi),
      MenuButton(
          child: Text(translate('Power')),
          onPressed: () => ffi.inputModel.onMobilePower(),
          ffi: ffi),
    ];
  }
}

class _ChatMenu extends StatefulWidget {
  final String id;
  final FFI ffi;
  _ChatMenu({
    Key? key,
    required this.id,
    required this.ffi,
  }) : super(key: key);

  @override
  State<_ChatMenu> createState() => _ChatMenuState();
}

class _ChatMenuState extends State<_ChatMenu> {
  // Using in StatelessWidget got `Looking up a deactivated widget's ancestor is unsafe`.
  final chatButtonKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    if (isWeb ||
        bind.mainGetBuildinOption(key: kOptionHideToolbarVoiceCall) == 'Y') {
      return buildTextChatButton();
    } else {
      return _IconSubmenuButton(
          tooltip: 'Chat',
          label: 'Chat',
          key: chatButtonKey,
          svg: 'assets/chat.svg',
          ffi: widget.ffi,
          tone: _ToolbarButtonTone.normal,
          menuChildrenGetter: (_) => [textChat(), voiceCall()]);
    }
  }

  buildTextChatButton() {
    return _IconMenuButton(
      assetName: 'assets/message_24dp_5F6368.svg',
      tooltip: 'Text chat',
      label: 'Chat',
      key: chatButtonKey,
      onPressed: _textChatOnPressed,
      tone: _ToolbarButtonTone.normal,
    );
  }

  textChat() {
    return MenuButton(
        child: Text(translate('Text chat')),
        ffi: widget.ffi,
        onPressed: _textChatOnPressed);
  }

  _textChatOnPressed() {
    final viewport = MediaQuery.sizeOf(context);
    final initPos = Offset(
        (viewport.width - 302).clamp(0.0, viewport.width).toDouble(), 50);
    widget.ffi.chatModel
        .changeCurrentKey(MessageKey(widget.ffi.id, ChatModel.clientModeID));
    widget.ffi.chatModel.toggleChatOverlay(chatInitPos: initPos);
  }

  voiceCall() {
    return MenuButton(
      child: Text(translate('Voice call')),
      ffi: widget.ffi,
      onPressed: () =>
          bind.sessionRequestVoiceCall(sessionId: widget.ffi.sessionId),
    );
  }
}

class _VoiceCallMenu extends StatelessWidget {
  final String id;
  final FFI ffi;
  _VoiceCallMenu({
    Key? key,
    required this.id,
    required this.ffi,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    menuChildrenGetter(_IconSubmenuButtonState state) {
      final audioInput = AudioInput(
        builder: (devices, currentDevice, setDevice) {
          return Column(
            children: devices
                .map((d) => RdoMenuButton<String>(
                      child: Container(
                        child: Text(
                          d,
                          overflow: TextOverflow.ellipsis,
                        ),
                        constraints: BoxConstraints(maxWidth: 250),
                      ),
                      value: d,
                      groupValue: currentDevice,
                      onChanged: (v) {
                        if (v != null) setDevice(v);
                      },
                      ffi: ffi,
                    ))
                .toList(),
          );
        },
        isCm: false,
        isVoiceCall: true,
      );
      return [
        audioInput,
        Divider(),
        MenuButton(
          child: Text(translate('Stop voice call')),
          onPressed: () => bind.sessionCloseVoiceCall(sessionId: ffi.sessionId),
          ffi: ffi,
        ),
      ];
    }

    return Obx(
      () {
        switch (ffi.chatModel.voiceCallStatus.value) {
          case VoiceCallStatus.waitingForResponse:
            return buildCallWaiting(context);
          case VoiceCallStatus.connected:
            return _IconSubmenuButton(
              tooltip: 'Voice call',
              svg: 'assets/voice_call.svg',
              tone: _ToolbarButtonTone.active,
              menuChildrenGetter: menuChildrenGetter,
              ffi: ffi,
            );
          default:
            return Offstage();
        }
      },
    );
  }

  Widget buildCallWaiting(BuildContext context) {
    return _IconMenuButton(
      assetName: "assets/call_wait.svg",
      tooltip: "Waiting",
      onPressed: () => bind.sessionCloseVoiceCall(sessionId: ffi.sessionId),
      tone: _ToolbarButtonTone.dangerActive,
    );
  }
}

class _RecordMenu extends StatelessWidget {
  const _RecordMenu({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    var ffi = Provider.of<FfiModel>(context);
    var recordingModel = Provider.of<RecordingModel>(context);
    final hideRecordingButton =
        bind.mainGetLocalOption(key: kOptionHideRecordingButton) == 'Y';
    final visible = !hideRecordingButton &&
        (recordingModel.start || ffi.permissions['recording'] != false);
    if (!visible) return Offstage();
    return _IconMenuButton(
      assetName: 'assets/rec.svg',
      tooltip: recordingModel.start
          ? 'Stop session recording'
          : 'Start session recording',
      onPressed: () => recordingModel.toggle(),
      tone: recordingModel.start
          ? _ToolbarButtonTone.dangerActive
          : _ToolbarButtonTone.normal,
    );
  }
}

class _CloseMenu extends StatelessWidget {
  final String id;
  final FFI ffi;
  const _CloseMenu({Key? key, required this.id, required this.ffi})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return _IconMenuButton(
      icon: const Icon(Icons.power_settings_new_rounded, size: 17),
      tooltip: 'Disconnect',
      label: 'Disconnect',
      onPressed: () async {
        if (await showConnEndAuditDialogCloseCanceled(ffi: ffi)) {
          return;
        }
        closeConnection(id: id);
      },
      tone: _ToolbarButtonTone.close,
    );
  }
}

// Keep vertical and narrow bars compact without removing tooltips or actions.
Widget _toolbarButtonContent(
    BuildContext context, Widget icon, String? label, Color fg, Color bg) {
  final showLabel = label != null &&
      _ToolbarLayoutScope.isHorizontalOf(context) &&
      MediaQuery.sizeOf(context).width >= 880 &&
      MediaQuery.textScalerOf(context).scale(12) <= 15;
  return AnimatedContainer(
    duration: const Duration(milliseconds: 120),
    constraints: const BoxConstraints(minWidth: _ToolbarTheme.buttonSize),
    height: _ToolbarTheme.buttonSize,
    padding:
        showLabel ? const EdgeInsets.symmetric(horizontal: 5) : EdgeInsets.zero,
    decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(_ToolbarTheme.iconRadius),
        color: bg),
    child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          icon,
          if (showLabel) ...[
            const SizedBox(width: 4),
            ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 78),
                child: Text(translate(label),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w500, color: fg))),
          ]
        ]),
  );
}

class _IconMenuButton extends StatefulWidget {
  final String? assetName;
  final Widget? icon;
  final String tooltip;
  final String? label;
  final _ToolbarButtonTone tone;
  final VoidCallback? onPressed;
  const _IconMenuButton({
    Key? key,
    this.assetName,
    this.icon,
    required this.tooltip,
    this.label,
    this.tone = _ToolbarButtonTone.normal,
    required this.onPressed,
  }) : super(key: key);

  @override
  State<_IconMenuButton> createState() => _IconMenuButtonState();
}

class _IconMenuButtonState extends State<_IconMenuButton> {
  bool hover = false;

  @override
  Widget build(BuildContext context) {
    assert(widget.assetName != null || widget.icon != null);
    final colors = _ToolbarTheme.buttonColors(
      context,
      widget.tone,
      hovered: hover,
    );
    final Widget icon;
    if (widget.icon != null) {
      icon = IconTheme.merge(
        data: IconThemeData(color: colors.fg, size: 18),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: widget.icon!,
        ),
      );
    } else {
      icon = Center(
        widthFactor: 1,
        heightFactor: 1,
        child: SvgPicture.asset(
          widget.assetName!,
          colorFilter: ColorFilter.mode(colors.fg, BlendMode.srcIn),
          width: _ToolbarTheme.iconSize,
          height: _ToolbarTheme.iconSize,
        ),
      );
    }
    final content = _toolbarButtonContent(
        context, icon, widget.label, colors.fg, colors.bg);
    final isHorizontal = _ToolbarLayoutScope.isHorizontalOf(context);
    final defaultHMargin = isHorizontal ? _ToolbarTheme.buttonAxisMargin : 0.0;
    final defaultVMargin = isHorizontal ? 0.0 : _ToolbarTheme.buttonAxisMargin;
    final button = SizedBox(
      height: _ToolbarTheme.buttonSize,
      child: MenuItemButton(
        style: _ToolbarTheme.defaultMenuButtonStyle,
        onHover: (value) {
          if (mounted) {
            setState(() {
              hover = value;
            });
          }
        },
        onPressed: widget.onPressed,
        child: widget.tooltip.isEmpty
            ? content
            : Tooltip(
                message: translate(widget.tooltip),
                child: content,
              ),
      ),
    ).marginSymmetric(
      horizontal: defaultHMargin,
      vertical: defaultVMargin,
    );
    return MenuBar(children: [button]);
  }
}

class _IconSubmenuButton extends StatefulWidget {
  final String tooltip;
  final String? label;
  final String svg;
  final _ToolbarButtonTone tone;
  final List<Widget> Function(_IconSubmenuButtonState state) menuChildrenGetter;
  final FFI? ffi;

  _IconSubmenuButton({
    Key? key,
    required this.svg,
    required this.tooltip,
    this.label,
    this.tone = _ToolbarButtonTone.normal,
    required this.menuChildrenGetter,
    this.ffi,
  }) : super(key: key);

  @override
  State<_IconSubmenuButton> createState() => _IconSubmenuButtonState();
}

class _IconSubmenuButtonState extends State<_IconSubmenuButton> {
  final _menu = MenuController();
  bool hover = false;
  bool _isOpen = false;

  // Moving across the remote canvas can return focus to its keyboard
  // handler while a submenu is still visible. Keep Escape local to the menu.
  KeyEventResult _dismissMenu(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !mounted ||
        !_isOpen ||
        ModalRoute.of(context)?.isCurrent == false) {
      return KeyEventResult.ignored;
    }
    _menu.close();
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_dismissMenu);
    super.dispose();
  }

  @override // discard @protected
  void setState(VoidCallback fn) {
    super.setState(fn);
  }

  @override
  Widget build(BuildContext context) {
    final effectiveTone = (_isOpen && widget.tone == _ToolbarButtonTone.normal)
        ? _ToolbarButtonTone.active
        : widget.tone;
    final colors = _ToolbarTheme.buttonColors(
      context,
      effectiveTone,
      hovered: hover,
    );
    final icon = Center(
      widthFactor: 1,
      heightFactor: 1,
      child: SvgPicture.asset(
        widget.svg,
        colorFilter: ColorFilter.mode(colors.fg, BlendMode.srcIn),
        width: _ToolbarTheme.iconSize,
        height: _ToolbarTheme.iconSize,
      ),
    );
    final content = _toolbarButtonContent(
        context, icon, widget.label, colors.fg, colors.bg);
    final button = SizedBox(
        height: _ToolbarTheme.buttonSize,
        child: SubmenuButton(
            controller: _menu,
            menuStyle: _ToolbarTheme.defaultMenuStyle(context),
            style: _ToolbarTheme.defaultMenuButtonStyle,
            onOpen: () {
              if (!mounted || _isOpen) return;
              FocusManager.instance.addEarlyKeyEventHandler(_dismissMenu);
              setState(() => _isOpen = true);
            },
            onClose: () {
              FocusManager.instance.removeEarlyKeyEventHandler(_dismissMenu);
              if (mounted) setState(() => _isOpen = false);
            },
            onHover: (value) {
              if (mounted) {
                setState(() {
                  hover = value;
                });
              }
            },
            child: Tooltip(
              message: translate(widget.tooltip),
              child: content,
            ),
            menuChildren: widget
                .menuChildrenGetter(this)
                .map((e) => _buildPointerTrackWidget(e, widget.ffi))
                .toList()));
    final isHorizontal = _ToolbarLayoutScope.isHorizontalOf(context);
    return MenuBar(children: [
      button.marginSymmetric(
          horizontal: isHorizontal ? _ToolbarTheme.buttonAxisMargin : 0.0,
          vertical: isHorizontal ? 0.0 : _ToolbarTheme.buttonAxisMargin)
    ]);
  }
}

class _SubmenuButton extends StatelessWidget {
  final List<Widget> menuChildren;
  final Widget? child;
  final IconData? leadingIconData;
  final FFI ffi;
  const _SubmenuButton({
    Key? key,
    required this.menuChildren,
    required this.child,
    required this.ffi,
    this.leadingIconData,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final muted = _ToolbarTheme.mutedIconColor(context);
    return SubmenuButton(
      key: key,
      leadingIcon: leadingIconData != null
          ? Icon(leadingIconData, size: 15, color: muted)
          : const SizedBox(width: 15),
      child: child,
      menuChildren:
          menuChildren.map((e) => _buildPointerTrackWidget(e, ffi)).toList(),
      menuStyle: _ToolbarTheme.defaultMenuStyle(context),
    );
  }
}

class MenuButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final Widget? leadingIcon;
  final Widget? trailingIcon;
  final Widget? child;
  final FFI? ffi;
  MenuButton(
      {Key? key,
      this.onPressed,
      this.leadingIcon,
      this.trailingIcon,
      required this.child,
      this.ffi})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return MenuItemButton(
        key: key,
        onPressed: onPressed != null
            ? () {
                if (ffi != null) {
                  _menuDismissCallback(ffi!);
                }
                onPressed?.call();
              }
            : null,
        leadingIcon: leadingIcon,
        trailingIcon: trailingIcon,
        child: child);
  }
}

class CkbMenuButton extends StatelessWidget {
  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final Widget? child;
  final FFI? ffi;
  const CkbMenuButton(
      {Key? key,
      required this.value,
      required this.onChanged,
      required this.child,
      this.ffi})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final isDark = _ToolbarTheme.isDark(context);
    final checked = value == true;
    final enabled = onChanged != null;
    final indicator = checked
        ? Container(
            width: 15,
            height: 15,
            decoration: BoxDecoration(
              color:
                  enabled ? ClientPalette.of(context).brand : const Color(0xFF94A3B8),
              borderRadius: BorderRadius.circular(4),
            ),
            alignment: Alignment.center,
            child: const Icon(
              Icons.check_rounded,
              size: 11.5,
              color: Colors.white,
            ),
          )
        : Container(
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

    return MenuItemButton(
      key: key,
      leadingIcon: indicator,
      child: child,
      onPressed: onChanged != null
          ? () {
              if (ffi != null) {
                _menuDismissCallback(ffi!);
              }
              onChanged?.call(!(value ?? false));
            }
          : null,
    );
  }
}

class RdoMenuButton<T> extends StatelessWidget {
  final T value;
  final T? groupValue;
  final ValueChanged<T?>? onChanged;
  final Widget? child;
  final FFI? ffi;
  // When true, submenu will be dismissed on activate; when false, it stays open.
  final bool closeOnActivate;
  const RdoMenuButton({
    Key? key,
    required this.value,
    required this.groupValue,
    required this.child,
    this.ffi,
    this.onChanged,
    this.closeOnActivate = true,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final isDark = _ToolbarTheme.isDark(context);
    final selected = value == groupValue;
    final enabled = onChanged != null;
    final indicator = selected
        ? Container(
            width: 15,
            height: 15,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color:
                  enabled ? ClientPalette.of(context).brand : const Color(0xFF94A3B8),
            ),
            alignment: Alignment.center,
            child: Container(
              width: 5.5,
              height: 5.5,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white,
              ),
            ),
          )
        : Container(
            width: 15,
            height: 15,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: isDark
                    ? const Color(0xFF475569)
                    : const Color(0xFFCBD5E1),
                width: 1.3,
              ),
            ),
          );

    final label = selected && enabled && child != null
        ? DefaultTextStyle.merge(
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color:
                  isDark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8),
            ),
            child: child!,
          )
        : child;

    return MenuItemButton(
      key: key,
      leadingIcon: indicator,
      closeOnActivate: closeOnActivate,
      child: label,
      onPressed: onChanged != null
          ? () {
              if (ffi != null && closeOnActivate) {
                _menuDismissCallback(ffi!);
              }
              onChanged?.call(value);
            }
          : null,
    );
  }
}

class _ToolbarDragGrip extends StatefulWidget {
  final SessionID sessionId;
  final RxDouble fraction;
  final Rx<_ToolbarEdge> edge;
  final Rxn<_ToolbarEdge> previewEdge;
  final Rxn<double> previewFraction;
  final Rxn<Size> toolbarSize;
  final VoidCallback markDragEpoch;
  final VoidCallback syncDockingOptionsAfterDragIfNeeded;
  final bool isHorizontal;
  // Whether multi-edge docking is enabled for this session (toggled in
  // Settings -> Other). When false, the drag handle slides the toolbar
  // horizontally on the top edge and never switches edges.
  final bool multiEdgeEnabled;
  final RxBool dragging;
  final double width;
  final double height;
  final double iconSize;
  final double borderRadius;

  const _ToolbarDragGrip({
    Key? key,
    required this.sessionId,
    required this.fraction,
    required this.edge,
    required this.previewEdge,
    required this.previewFraction,
    required this.toolbarSize,
    required this.markDragEpoch,
    required this.syncDockingOptionsAfterDragIfNeeded,
    required this.isHorizontal,
    required this.multiEdgeEnabled,
    required this.dragging,
    required this.width,
    required this.height,
    required this.iconSize,
    required this.borderRadius,
  }) : super(key: key);

  @override
  State<_ToolbarDragGrip> createState() => _ToolbarDragGripState();
}

class _ToolbarDragGripState extends State<_ToolbarDragGrip> {
  double left = 0.0;
  double right = 1.0;
  bool _hovered = false;
  Offset? _lastPointerDown;
  Offset? _dragGrabOffset;
  double? _dragLongAxisGrabOffset;
  Size? _dragToolbarSize;

  @override
  void initState() {
    super.initState();

    final confLeft = double.tryParse(
        bind.mainGetLocalOption(key: kOptionRemoteMenubarDragLeft));
    if (confLeft == null) {
      bind.mainSetLocalOption(
          key: kOptionRemoteMenubarDragLeft, value: left.toString());
    } else {
      left = confLeft;
    }
    final confRight = double.tryParse(
        bind.mainGetLocalOption(key: kOptionRemoteMenubarDragRight));
    if (confRight == null) {
      bind.mainSetLocalOption(
          key: kOptionRemoteMenubarDragRight, value: right.toString());
    } else {
      right = confRight;
    }
  }

  // Bias applied to the currently-previewed edge so a drag hovering between
  // two edges doesn't flicker. Only relevant when multi-edge is enabled.
  static const double _switchHysteresisPx = 50.0;

  _ToolbarEdge _nearestToolbarEdge(Offset cursor, Size mediaSize) {
    if (!widget.multiEdgeEnabled) return widget.edge.value;

    double rawDist(_ToolbarEdge e) {
      switch (e) {
        case _ToolbarEdge.top:
          return cursor.dy;
        case _ToolbarEdge.bottom:
          return mediaSize.height - cursor.dy;
        case _ToolbarEdge.left:
          return cursor.dx;
        case _ToolbarEdge.right:
          return mediaSize.width - cursor.dx;
      }
    }

    final previewed = widget.previewEdge.value;
    var winner = widget.edge.value;
    var best = double.infinity;
    for (final e in _ToolbarEdge.values) {
      final biased =
          e == previewed ? rawDist(e) - _switchHysteresisPx : rawDist(e);
      if (biased < best) {
        best = biased;
        winner = e;
      }
    }
    return winner;
  }

  void _ensureDragGrabOffset(Offset cursor) {
    if (_dragGrabOffset != null) return;
    final mediaSize = MediaQueryData.fromView(View.of(context)).size;
    final toolbarSize =
        _toolbarSizeForEdge(widget.edge.value, widget.toolbarSize.value);
    _dragToolbarSize = toolbarSize;
    final toolbarOffset = _toolbarOffsetForEdge(
      edge: widget.edge.value,
      fraction: widget.fraction.value,
      parentSize: mediaSize,
      toolbarSize: toolbarSize,
    );
    _dragGrabOffset = cursor - toolbarOffset;
    _dragLongAxisGrabOffset = _isHorizontalEdge(widget.edge.value)
        ? _dragGrabOffset?.dx
        : _dragGrabOffset?.dy;
  }

  double _dragGrabOffsetForEdge(_ToolbarEdge edge, Size toolbarSize) {
    final offset = _dragLongAxisGrabOffset ?? 0;
    final extent =
        _isHorizontalEdge(edge) ? toolbarSize.width : toolbarSize.height;
    return _clampToolbarFraction(offset, 0, extent);
  }

  void _updatePreview(Offset cursor) {
    _ensureDragGrabOffset(cursor);
    final mediaSize = MediaQueryData.fromView(View.of(context)).size;
    final winner = _nearestToolbarEdge(cursor, mediaSize);
    widget.previewEdge.value = winner;

    final toolbarSize = _toolbarSizeForEdge(winner, _dragToolbarSize);
    final grabOffset = _dragGrabOffsetForEdge(winner, toolbarSize);
    final double frac;
    if (winner == _ToolbarEdge.top || winner == _ToolbarEdge.bottom) {
      frac = _fractionForAlignedDrag(
        cursor: cursor.dx,
        grabOffset: grabOffset,
        parentExtent: mediaSize.width,
        toolbarExtent: toolbarSize.width,
        left: left,
        right: right,
      );
    } else {
      final fractionBounds = _fractionBoundsForEdge(winner, left, right);
      frac = _fractionForAlignedDrag(
        cursor: cursor.dy,
        grabOffset: grabOffset,
        parentExtent: mediaSize.height,
        toolbarExtent: toolbarSize.height,
        left: fractionBounds.left,
        right: fractionBounds.right,
      );
    }
    widget.previewFraction.value = frac;
  }

  void _resetDragTracking() {
    _lastPointerDown = null;
    _dragGrabOffset = null;
    _dragLongAxisGrabOffset = null;
    _dragToolbarSize = null;
  }

  void _commitPreview() {
    final newEdge = widget.previewEdge.value;
    final frac = widget.previewFraction.value;
    widget.previewEdge.value = null;
    widget.previewFraction.value = null;
    widget.dragging.value = false;
    widget.markDragEpoch();
    _resetDragTracking();
    widget.syncDockingOptionsAfterDragIfNeeded();
    if (newEdge == null || frac == null) return;
    widget.edge.value = newEdge;
    widget.fraction.value = frac;
    _cacheToolbarDockingOptions(
      sessionId: widget.sessionId,
      edge: newEdge,
      fraction: frac,
      multiEdgeEnabled: widget.multiEdgeEnabled,
    );
    bind.sessionPeerOption(
      sessionId: widget.sessionId,
      name: kOptionRemoteMenubarEdge,
      value: _toolbarEdgeToString(newEdge),
    );
    bind.sessionPeerOption(
      sessionId: widget.sessionId,
      name: kOptionRemoteMenubarFraction,
      value: frac.toString(),
    );
    if (widget.multiEdgeEnabled) {
      return;
    }
    bind.sessionPeerOption(
      sessionId: widget.sessionId,
      name: _legacyRemoteMenubarDragX,
      value: frac.toString(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = _ToolbarTheme.isDark(context);
    final iconColor = _ToolbarTheme.mutedIconColor(context);
    final hoverBg = isDark ? const Color(0xFF263043) : const Color(0xFFF1F5F9);
    final primaryColor = Theme.of(context).colorScheme.primary;
    final gripIcon =
        widget.isHorizontal ? Icons.drag_indicator : Icons.drag_handle;

    return Listener(
      onPointerDown: (event) => _lastPointerDown = event.position,
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        onEnter: (_) {
          if (mounted) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (mounted) setState(() => _hovered = false);
        },
        child: Draggable<int>(
          data: 0,
          // When multi-edge docking is off the toolbar stays on the top edge,
          // so lock the feedback to horizontal motion — otherwise the handle
          // floats away from the top while dragging and the toolbar looks
          // unmoored. When multi-edge is on we need 2D drag for snap-to-edge.
          axis: widget.multiEdgeEnabled ? null : Axis.horizontal,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: widget.width,
            height: widget.height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hovered ? hoverBg : Colors.transparent,
              borderRadius: BorderRadius.circular(widget.borderRadius),
            ),
            child: Icon(
              gripIcon,
              size: widget.iconSize,
              color: iconColor,
            ),
          ),
          feedback: Material(
            color: Colors.transparent,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: _ToolbarTheme.surfaceColor(context),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: primaryColor,
                  width: 1.2,
                ),
              ),
              child: Icon(
                gripIcon,
                size: 16,
                color: primaryColor,
              ),
            ),
          ),
          onDragStarted: () {
            widget.markDragEpoch();
            final pointerDown = _lastPointerDown;
            if (pointerDown != null) {
              _ensureDragGrabOffset(pointerDown);
            }
            widget.dragging.value = true;
            // Seed the preview at the current docked edge/fraction so something
            // shows the instant the drag begins, before the first onDragUpdate.
            widget.previewEdge.value = widget.edge.value;
            widget.previewFraction.value = widget.fraction.value;
          },
          onDragUpdate: (details) {
            _updatePreview(details.globalPosition);
          },
          onDragEnd: (_) => _commitPreview(),
        ),
      ),
    );
  }
}

class _CompactPillIconButton extends StatefulWidget {
  final Size size;
  final String tooltip;
  final IconData icon;
  final double iconSize;
  final _ToolbarButtonTone tone;
  final VoidCallback onPressed;

  const _CompactPillIconButton({
    Key? key,
    required this.size,
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    this.tone = _ToolbarButtonTone.normal,
    required this.onPressed,
  }) : super(key: key);

  @override
  State<_CompactPillIconButton> createState() => _CompactPillIconButtonState();
}

class _CompactPillIconButtonState extends State<_CompactPillIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = _ToolbarTheme.buttonColors(
      context,
      widget.tone,
      hovered: _hovered,
    );
    final fg = (widget.tone == _ToolbarButtonTone.normal && !_hovered)
        ? _ToolbarTheme.mutedIconColor(context)
        : colors.fg;

    return Tooltip(
      message: translate(widget.tooltip),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (mounted) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (mounted) setState(() => _hovered = false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: widget.size.width,
            height: widget.size.height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.bg,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: fg,
            ),
          ),
        ),
      ),
    );
  }
}

class _CollapsedMonitorBadge extends StatefulWidget {
  final String id;
  final FFI ffi;
  final bool isHorizontal;

  const _CollapsedMonitorBadge({
    Key? key,
    required this.id,
    required this.ffi,
    required this.isHorizontal,
  }) : super(key: key);

  @override
  State<_CollapsedMonitorBadge> createState() => _CollapsedMonitorBadgeState();
}

class _CollapsedMonitorBadgeState extends State<_CollapsedMonitorBadge> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final isDark = _ToolbarTheme.isDark(context);
    final cycle = _MonitorCycle(widget.id, widget.ffi);
    final fg = isDark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB);
    final bg = _hovered
        ? (isDark ? const Color(0x402563EB) : const Color(0xFFDBEAFE))
        : (isDark ? const Color(0x262563EB) : const Color(0xFFEFF6FF));

    return Obx(() {
      if (cycle.total < 2) return const SizedBox.shrink();
      final text = '${cycle.label}/${cycle.total}';

      return Tooltip(
        message: cycle.tooltip,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) {
            if (mounted) setState(() => _hovered = true);
          },
          onExit: (_) {
            if (mounted) setState(() => _hovered = false);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: cycle.next,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              constraints: widget.isHorizontal
                  ? const BoxConstraints(minHeight: 20, maxHeight: 20)
                  : const BoxConstraints(
                      minWidth: 20, maxWidth: 20, minHeight: 20),
              padding: widget.isHorizontal
                  ? const EdgeInsets.symmetric(horizontal: 6)
                  : const EdgeInsets.symmetric(vertical: 3, horizontal: 2),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(5),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  text,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    height: 1,
                    color: fg,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    });
  }
}

class InputModeMenu {
  final String key;
  final String menu;

  InputModeMenu({required this.key, required this.menu});
}

_menuDismissCallback(FFI ffi) => ffi.inputModel.refreshMousePos();

Widget _buildPointerTrackWidget(Widget child, FFI? ffi) {
  return Listener(
    onPointerHover: (PointerHoverEvent e) => {
      if (ffi != null) {ffi.inputModel.lastMousePos = e.position}
    },
    child: MouseRegion(
      child: child,
    ),
  );
}

class EdgeThicknessControl extends StatelessWidget {
  final double value;
  final ValueChanged<double>? onChanged;
  final ColorScheme? colorScheme;

  const EdgeThicknessControl({
    Key? key,
    required this.value,
    this.onChanged,
    this.colorScheme,
  }) : super(key: key);

  static const double kMin = 20;
  static const double kMax = 150;

  @override
  Widget build(BuildContext context) {
    final colorScheme = this.colorScheme ?? Theme.of(context).colorScheme;

    final slider = SliderTheme(
      data: SliderTheme.of(context).copyWith(
        activeTrackColor: colorScheme.primary,
        thumbColor: colorScheme.primary,
        overlayColor: colorScheme.primary.withOpacity(0.1),
        showValueIndicator: ShowValueIndicator.never,
        thumbShape: _RectValueThumbShape(
          min: EdgeThicknessControl.kMin,
          max: EdgeThicknessControl.kMax,
          width: 52,
          height: 24,
          radius: 4,
          unit: 'px',
        ),
      ),
      child: Semantics(
        value: value.toInt().toString(),
        child: Slider(
          value: value,
          min: EdgeThicknessControl.kMin,
          max: EdgeThicknessControl.kMax,
          divisions:
              (EdgeThicknessControl.kMax - EdgeThicknessControl.kMin).round(),
          semanticFormatterCallback: (double newValue) =>
              "${newValue.round()}px",
          onChanged: onChanged,
        ),
      ),
    );

    return slider;
  }
}
