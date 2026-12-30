import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart' show Obx;

import '../../common.dart';
import '../../common/shared_state.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/toolbar.dart';
import '../../consts.dart';
import '../../models/model.dart';
import 'android_remote_controls.dart';
import 'android_session_menu.dart';
import 'custom_scale_widget.dart';
import 'dialog.dart';

/// The compact controls consume the same permission-filtered choices as the
/// full display menu. In particular "Mute" and "Disable clipboard" have the
/// opposite polarity from the two positive switches in this panel.
class SessionDisplaySettings extends StatefulWidget {
  const SessionDisplaySettings({
    super.key,
    required this.ffi,
    required this.id,
    required this.current,
    required this.onSelect,
    required this.quality,
    required this.extraActions,
  });

  final FFI ffi;
  final String id;
  final bool Function() current;
  final ValueChanged<VoidCallback?> onSelect;
  final Widget? quality;
  final List<TTextMenu> Function()? extraActions;

  @override
  State<SessionDisplaySettings> createState() => _SessionDisplaySettingsState();
}

class _SessionDisplaySettingsState extends State<SessionDisplaySettings> {
  late final _model = widget.ffi.ffiModel;
  late final _remote = widget.ffi.connType == ConnType.defaultConn;
  List<TRadioMenu<String>> _scales = [];
  List<TRadioMenu<String>> _codecs = [];
  List<TToggleMenu> _toggles = [];
  final _selected = <TToggleMenu, bool>{};
  String _scale = '', _codec = '';
  bool _busy = false, _loading = true, _failed = false;

  bool get _active => mounted && widget.current();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ffi = widget.ffi;
    final id = widget.id;
    try {
      final (scales, codecs, cursor, toggles) = await (
        toolbarViewStyle(context, id, ffi),
        toolbarCodec(context, id, ffi),
        _remote
            ? toolbarCursor(context, id, ffi)
            : Future.value(<TToggleMenu>[]),
        toolbarDisplayToggle(context, id, ffi),
      ).wait;
      if (!_active) return;
      setState(() {
        _scales = scales;
        _codecs = codecs;
        _scale = scales.isEmpty ? '' : scales.first.groupValue;
        _codec = codecs.isEmpty ? '' : codecs.first.groupValue;
        _toggles = [
          if (_remote)
            TToggleMenu(
              child: Text(translate('Lock canvas')),
              value: ffi.canvasModel.locked,
              onChanged: (v) => ffi.canvasModel.setLocked(v == true),
            ),
          ...cursor,
          ...toggles,
        ];
        _loading = false;
        _failed = false;
      });
    } catch (e) {
      debugPrint('Cannot load session display options: $e');
      if (_active) {
        setState(() {
          _failed = true;
          _loading = false;
        });
      }
    }
  }

  Future<void> _change(FutureOr<void> Function() apply) async {
    if (_busy || !_active) return;
    setState(() => _busy = true);
    try {
      await apply();
    } catch (e) {
      debugPrint('Cannot change session display option: $e');
      if (_active) showToast(translate('Failed'));
    } finally {
      if (_active) setState(() => _busy = false);
    }
  }

  Widget _choices(List<TRadioMenu<String>> items, String selected,
      ValueChanged<String> save) {
    return SessionMenuGroup(
      columns: items.length <= 3 ? items.length : 4,
      minWidth: 78,
      children: [
        for (final option in items)
          SessionMenuButton(
            tile: true,
            selected: selected == option.value,
            onPressed: _busy || option.onChanged == null
                ? null
                : () {
                    if (selected == option.value) return;
                    _change(() async {
                      await option.onChanged!(option.value);
                      if (_active) save(option.value);
                    });
                  },
            child: option.child,
          ),
      ],
    );
  }

  Widget _toggle(TToggleMenu option) {
    final positive = switch (option.actionId) {
      kShortcutActionToggleMute => 'Enable audio',
      kShortcutActionToggleDisableClipboard => 'Enable clipboard',
      _ => null,
    };
    final value = _selected[option] ?? option.value;
    return _optionSwitch(
      positive == null ? option.child : Text(translate(positive)),
      positive == null ? value : !value,
      _busy || option.onChanged == null
          ? null
          : (v) => _change(() async {
                final raw = positive == null ? v : !v;
                await option.onChanged!(raw);
                if (_active) _selected[option] = raw;
              }),
    );
  }

  Widget _privacy() {
    final state = PrivacyModeState.find(widget.id);
    return Obx(() {
      final active = state.value.isNotEmpty;
      if (!_active ||
          (!active && (!_model.pi.features.privacyMode || !_model.keyboard))) {
        return const SizedBox.shrink();
      }
      final items = toolbarPrivacyMode(state, context, widget.id, widget.ffi);
      if (items.isEmpty) return const SizedBox.shrink();
      if (items.length > 1) {
        final manager = widget.ffi.dialogManager;
        return SessionMenuButton(
          icon: Icons.privacy_tip_outlined,
          selected: active,
          suffix: const Icon(Icons.chevron_right_rounded, size: 18),
          onPressed: () => widget
              .onSelect(() => setPrivacyModeDialog(manager, items, state)),
          child: Text(translate('Privacy mode')),
        );
      }
      final item = items.single;
      return _optionSwitch(
          item.child,
          item.value,
          item.onChanged == null
              ? null
              : (value) => widget.onSelect(() => item.onChanged!(value)));
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_active) return const SizedBox.shrink();
    final p = ClientPalette.of(context);
    final pi = _model.pi;
    final privacy = PrivacyModeState.find(widget.id);
    final image = _model.getConnectionImageText();
    final ffi = widget.ffi;
    Widget label(String text) => Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(5, 10, 5, 5),
          child: Text(translate(text),
              style: TextStyle(fontSize: 12, color: p.label)),
        );
    if (_loading) {
      return const Padding(
          padding: EdgeInsets.all(22),
          child: Center(child: CircularProgressIndicator()));
    }
    if (_failed) {
      return SessionMenuButton(
        icon: Icons.refresh_rounded,
        onPressed: () {
          setState(() => _loading = true);
          _load();
        },
        child: Text(translate('Retry')),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (pi.displays.length > 1 &&
            pi.currentDisplay != kAllDisplayValue &&
            (!_remote ||
                privacy.value.isEmpty ||
                allowDisplaySwitchInPrivacyMode(pi, privacy.value))) ...[
          label('Switch display'),
          SessionMenuGroup(columns: pi.displays.length <= 3 ? pi.displays.length : 4, minWidth: 72, children: [
            for (var i = 0; i < pi.displays.length; i++)
              SessionMenuButton(
                tile: true,
                selected: i == pi.currentDisplay,
                onPressed: () {
                  if (i == pi.currentDisplay || !_active) return;
                  widget.onSelect(() {
                    if (i < pi.displays.length &&
                        (!_remote ||
                            privacy.value.isEmpty ||
                            allowDisplaySwitchInPrivacyMode(
                                pi, privacy.value))) {
                      openMonitorInTheSameTab(i, ffi, pi);
                    }
                  });
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${translate('Display')} ${i + 1}'),
                    if (pi.displays[i].width > 0 && pi.displays[i].height > 0)
                      Text(
                        '${pi.displays[i].width}×${pi.displays[i].height}',
                        style: TextStyle(
                          fontSize: 10,
                          color: p.muted,
                          fontFamily: 'monospace',
                        ),
                      ),
                  ],
                ),
              ),
          ]),
          const SizedBox(height: 6),
        ],
        if (_scales.isNotEmpty) _choices(_scales, _scale, (v) => _scale = v),
        if (_remote && _scale == kRemoteViewStyleCustom)
          MobileCustomScaleControls(ffi: ffi),
        if (widget.quality != null) widget.quality!,
        if (_codecs.isNotEmpty) ...[
          label('Codec'),
          _choices(_codecs, _codec, (v) => _codec = v),
        ],
        for (final item in widget.extraActions?.call() ?? <TTextMenu>[])
          SessionMenuButton(
            icon: Icons.desktop_windows_outlined,
            suffix: const Icon(Icons.chevron_right_rounded, size: 18),
            onPressed: item.onPressed == null
                ? null
                : () => widget.onSelect(item.onPressed),
            child: item.child,
          ),
        Divider(color: p.border),
        if (_remote)
          ValueListenableBuilder<bool>(
            valueListenable: AndroidRemotePrefs.showSessionHud,
            builder: (context, showHud, _) => _optionSwitch(
              Text(translate('Show connection status')),
              showHud,
              (v) => AndroidRemotePrefs.setShowSessionHud(v),
            ),
          ),
        for (final item in _toggles)
          if (item.actionId == kShortcutActionToggleShowRemoteCursor)
            Obx(() {
              final show = ShowRemoteCursorState.find(widget.id).value;
              final locked = ShowRemoteCursorLockState.find(widget.id).value;
              return _optionSwitch(
                  item.child,
                  show,
                  _busy || locked || _model.viewOnly
                      ? null
                      : (v) => _change(() async {
                            final cursor =
                                toolbarRemoteCursorToggle(widget.id, ffi);
                            await cursor?.onChanged?.call(v);
                          }));
            })
          else
            _toggle(item),
        if (_remote) _privacy(),
        if (image != null)
          Padding(padding: const EdgeInsets.only(top: 8), child: image),
      ],
    );
  }
}

Widget _optionSwitch(Widget label, bool value, ValueChanged<bool>? onChanged) =>
    SwitchListTile.adaptive(
      contentPadding: const EdgeInsetsDirectional.only(start: 7, end: 4),
      visualDensity: VisualDensity.compact,
      dense: true,
      title: DefaultTextStyle.merge(
          style: const TextStyle(fontSize: 13), child: label),
      value: value,
      onChanged: onChanged,
    );

class SessionGestureSettings extends StatefulWidget {
  const SessionGestureSettings({
    super.key,
    required this.ffi,
    required this.onMode,
    required this.current,
  });

  final FFI ffi;
  final ValueChanged<bool> onMode;
  final bool Function() current;

  @override
  State<SessionGestureSettings> createState() => _SessionGestureSettingsState();
}

class _SessionGestureSettingsState extends State<SessionGestureSettings> {
  bool _busy = false;

  Future<void> _toggle({required bool joystick}) async {
    if (_busy || !widget.current()) return;
    setState(() => _busy = true);
    final mouse = widget.ffi.ffiModel.virtualMouseMode;
    try {
      if (joystick) {
        await mouse.toggleVirtualJoystick();
      } else {
        await mouse.toggleVirtualMouse();
      }
      if (widget.current() &&
          (!mouse.showVirtualMouse || !mouse.showVirtualJoystick)) {
        widget.ffi.inputModel.setRelativeMouseMode(false);
      }
    } catch (e) {
      debugPrint('Cannot change virtual mouse: $e');
      if (mounted && widget.current()) showToast(translate('Failed'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.ffi.ffiModel;
    final mouse = model.virtualMouseMode;
    final touch = model.touchMode;
    final input = widget.ffi.inputModel;
    final p = ClientPalette.of(context);
    final hints = [
      ('One-Finger Tap', 'Left Mouse'),
      ('One-Long Tap', 'Right Mouse'),
      (touch ? 'One-Finger Move' : 'Double Tap & Move', 'Mouse Drag'),
      ('Three-Finger vertically', 'Mouse Wheel'),
      ('Two-Finger Move', 'Canvas Move'),
      ('Pinch to Zoom', 'Canvas Zoom'),
    ];
    if (isAndroid) AndroidRemotePrefs.ensureLoaded();
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SessionMenuGroup(minWidth: 110, children: [
        for (final value in [false, true])
          SessionMenuButton(
            tile: true,
            icon: value ? Icons.touch_app_outlined : Icons.mouse_outlined,
            selected: value == touch,
            onPressed: () {
              if (!widget.current() || value == touch) return;
              setState(() => widget.onMode(value));
            },
            child: Text(translate(value ? 'Touch mode' : 'Mouse mode')),
          ),
      ]),
      if (isAndroid) ...[
        const SizedBox(height: 8),
        const AndroidTouchpadSpeedControl(compact: true),
        const SizedBox(height: 4),
        ValueListenableBuilder<bool>(
          valueListenable: AndroidRemotePrefs.canvasOverscroll,
          builder: (context, overscroll, _) => _optionSwitch(
            Text(translate('Allow edge margin when zoomed')),
            overscroll,
            (v) {
              AndroidRemotePrefs.setCanvasOverscroll(v);
              widget.ffi.canvasModel.panX(0);
            },
          ),
        ),
        ListenableBuilder(
          listenable: widget.ffi.canvasModel,
          builder: (context, _) => _optionSwitch(
            Text(translate('Lock canvas')),
            widget.ffi.canvasModel.locked,
            (v) => widget.ffi.canvasModel.setLocked(v),
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: AndroidRemotePrefs.edgeHandleAutoDim,
          builder: (context, autoDim, _) => _optionSwitch(
            Text(translate('Auto-dim collapsed toolbar handle')),
            autoDim,
            AndroidRemotePrefs.setEdgeHandleAutoDim,
          ),
        ),
      ],
      _optionSwitch(
          Text(translate('Show virtual mouse')),
          mouse.showVirtualMouse,
          _busy ? null : (_) => _toggle(joystick: false)),
      if (mouse.showVirtualMouse && touch) ...[
        Text(translate('Virtual mouse size')),
        Slider(
          min: .8,
          max: 1.8,
          divisions: 10,
          value: mouse.virtualMouseScale.clamp(.8, 1.8).toDouble(),
          label: '${(mouse.virtualMouseScale * 100).round()}%',
          onChanged: (v) {
            if (widget.current()) setState(() => mouse.setVirtualMouseScale(v));
          },
        ),
      ],
      if (mouse.showVirtualMouse && !touch) ...[
        _optionSwitch(
            Text(translate('Show virtual joystick')),
            mouse.showVirtualJoystick,
            _busy ? null : (_) => _toggle(joystick: true)),
        if (mouse.showVirtualJoystick)
          Obx(() => _optionSwitch(Text(translate('Relative mouse mode')),
                  input.relativeMouseMode.value, (value) {
                if (widget.current()) input.setRelativeMouseMode(value);
              })),
      ],
      Divider(height: 8, color: p.border),
      for (final pair in hints)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 9),
          child: Row(children: [
            Expanded(
                child: Text(translate(pair.$1),
                    style: TextStyle(fontSize: 13, color: p.label))),
            const SizedBox(width: 10),
            Expanded(
                child: Text(translate(pair.$2),
                    textAlign: TextAlign.end,
                    style: TextStyle(fontSize: 13, color: p.title))),
          ]),
        ),
    ]);
  }
}
