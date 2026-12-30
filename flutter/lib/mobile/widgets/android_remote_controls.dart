import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/widgets/client_palette.dart';
import '../../models/platform_model.dart';
import 'android_remote_keyboard.dart';
import 'android_session_menu.dart';

const String kAndroidTouchpadSpeedOption = 'android-touchpad-speed';
const String kAndroidCanvasOverscrollOption = 'android-canvas-overscroll';
const String kAndroidEdgeHandleAutoDimOption = 'android-edge-handle-auto-dim';
const String kAndroidQuickShortcutsOption = 'android-quick-shortcuts';

class AndroidQuickShortcut {
  const AndroidQuickShortcut({
    required this.name,
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
    this.command = false,
  });

  final String name;
  final bool ctrl;
  final bool alt;
  final bool shift;
  final bool command;

  String get id =>
      '${ctrl ? 'c' : ''}${alt ? 'a' : ''}${shift ? 's' : ''}${command ? 'm' : ''}:$name';

  RemoteKeyStroke toStroke() => (
        name: name,
        ctrl: ctrl,
        alt: alt,
        shift: shift,
        command: command,
      );

  String displayLabel({bool mac = false}) {
    final parts = <String>[
      if (ctrl) 'Ctrl',
      if (alt) (mac ? 'Opt' : 'Alt'),
      if (shift) 'Shift',
      if (command) (mac ? 'Cmd' : 'Win'),
      keyDisplayName(name),
    ];
    return parts.join('+');
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        if (ctrl) 'ctrl': true,
        if (alt) 'alt': true,
        if (shift) 'shift': true,
        if (command) 'command': true,
      };

  static AndroidQuickShortcut? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    if (name is! String || name.isEmpty) return null;
    return AndroidQuickShortcut(
      name: name,
      ctrl: raw['ctrl'] == true,
      alt: raw['alt'] == true,
      shift: raw['shift'] == true,
      command: raw['command'] == true,
    );
  }

  static const List<AndroidQuickShortcut> defaults = [
    AndroidQuickShortcut(name: 'VK_ESCAPE'),
    AndroidQuickShortcut(name: 'VK_TAB'),
    AndroidQuickShortcut(name: 'c', ctrl: true),
    AndroidQuickShortcut(name: 'v', ctrl: true),
    AndroidQuickShortcut(name: 'VK_TAB', alt: true),
    AndroidQuickShortcut(name: 'd', command: true),
    AndroidQuickShortcut(name: 'VK_ESCAPE', ctrl: true, shift: true),
    AndroidQuickShortcut(name: 'l', command: true),
  ];

  static const List<(String code, String label)> availableKeys = [
    ('VK_ESCAPE', 'Esc'),
    ('VK_TAB', 'Tab'),
    ('VK_RETURN', 'Enter'),
    ('VK_SPACE', 'Space'),
    ('VK_BACK', 'Backspace'),
    ('VK_DELETE', 'Del'),
    ('VK_HOME', 'Home'),
    ('VK_END', 'End'),
    ('VK_PRIOR', 'PgUp'),
    ('VK_NEXT', 'PgDn'),
    ('VK_LEFT', '←'),
    ('VK_UP', '↑'),
    ('VK_DOWN', '↓'),
    ('VK_RIGHT', '→'),
    ('a', 'A'),
    ('c', 'C'),
    ('d', 'D'),
    ('e', 'E'),
    ('f', 'F'),
    ('l', 'L'),
    ('r', 'R'),
    ('s', 'S'),
    ('t', 'T'),
    ('v', 'V'),
    ('w', 'W'),
    ('x', 'X'),
    ('y', 'Y'),
    ('z', 'Z'),
    ('VK_F1', 'F1'),
    ('VK_F2', 'F2'),
    ('VK_F3', 'F3'),
    ('VK_F4', 'F4'),
    ('VK_F5', 'F5'),
    ('VK_F6', 'F6'),
    ('VK_F7', 'F7'),
    ('VK_F8', 'F8'),
    ('VK_F9', 'F9'),
    ('VK_F10', 'F10'),
    ('VK_F11', 'F11'),
    ('VK_F12', 'F12'),
  ];

  static String keyDisplayName(String code) {
    for (final entry in availableKeys) {
      if (entry.$1 == code) return entry.$2;
    }
    return code.length == 1 ? code.toUpperCase() : code;
  }
}

class AndroidRemotePrefs {
  AndroidRemotePrefs._();

  static const double minTouchpadSpeed = 0.5;
  static const double maxTouchpadSpeed = 4.0;
  static const List<double> speedPresets = [0.5, 0.75, 1.0, 1.5, 2.0, 3.0, 4.0];

  static final ValueNotifier<double> touchpadSpeed = ValueNotifier<double>(1.0);
  static final ValueNotifier<bool> canvasOverscroll = ValueNotifier<bool>(true);
  static final ValueNotifier<bool> edgeHandleAutoDim =
      ValueNotifier<bool>(true);
  static final ValueNotifier<List<AndroidQuickShortcut>> quickShortcuts =
      ValueNotifier<List<AndroidQuickShortcut>>(
          List<AndroidQuickShortcut>.from(AndroidQuickShortcut.defaults));

  static bool _loaded = false;

  static void ensureLoaded() {
    if (_loaded) return;
    _loaded = true;
    try {
      final rawSpeed =
          bind.getLocalFlutterOption(k: kAndroidTouchpadSpeedOption).trim();
      final parsedSpeed = double.tryParse(rawSpeed);
      if (parsedSpeed != null && parsedSpeed.isFinite) {
        touchpadSpeed.value =
            parsedSpeed.clamp(minTouchpadSpeed, maxTouchpadSpeed).toDouble();
      }
      final rawOverscroll =
          bind.getLocalFlutterOption(k: kAndroidCanvasOverscrollOption).trim();
      if (rawOverscroll.isNotEmpty) {
        canvasOverscroll.value = rawOverscroll != 'N';
      }
      final rawAutoDim =
          bind.getLocalFlutterOption(k: kAndroidEdgeHandleAutoDimOption).trim();
      if (rawAutoDim.isNotEmpty) {
        edgeHandleAutoDim.value = rawAutoDim != 'N';
      }
      final rawShortcuts =
          bind.getLocalFlutterOption(k: kAndroidQuickShortcutsOption).trim();
      if (rawShortcuts.isNotEmpty) {
        final decoded = jsonDecode(rawShortcuts);
        if (decoded is List) {
          final parsed = decoded
              .map(AndroidQuickShortcut.fromJson)
              .whereType<AndroidQuickShortcut>()
              .toList();
          if (parsed.isNotEmpty) {
            quickShortcuts.value = parsed;
          }
        }
      }
    } catch (e) {
      debugPrint('Failed to load Android remote prefs: $e');
    }
  }

  static void setTouchpadSpeed(double value) {
    ensureLoaded();
    final next = value.clamp(minTouchpadSpeed, maxTouchpadSpeed).toDouble();
    final rounded = (next * 20).round() / 20.0;
    if ((touchpadSpeed.value - rounded).abs() < 0.001) return;
    touchpadSpeed.value = rounded;
    try {
      bind.setLocalFlutterOption(
          k: kAndroidTouchpadSpeedOption, v: rounded.toStringAsFixed(2));
    } catch (_) {}
  }

  static void setCanvasOverscroll(bool enabled) {
    ensureLoaded();
    if (canvasOverscroll.value == enabled) return;
    canvasOverscroll.value = enabled;
    try {
      bind.setLocalFlutterOption(
          k: kAndroidCanvasOverscrollOption, v: enabled ? 'Y' : 'N');
    } catch (_) {}
  }

  static void setEdgeHandleAutoDim(bool enabled) {
    ensureLoaded();
    if (edgeHandleAutoDim.value == enabled) return;
    edgeHandleAutoDim.value = enabled;
    try {
      bind.setLocalFlutterOption(
          k: kAndroidEdgeHandleAutoDimOption, v: enabled ? 'Y' : 'N');
    } catch (_) {}
  }

  static void setQuickShortcuts(List<AndroidQuickShortcut> items) {
    ensureLoaded();
    final next = List<AndroidQuickShortcut>.from(items);
    quickShortcuts.value = next;
    try {
      bind.setLocalFlutterOption(
        k: kAndroidQuickShortcutsOption,
        v: jsonEncode(next.map((e) => e.toJson()).toList()),
      );
    } catch (_) {}
  }

  static void resetQuickShortcuts() {
    setQuickShortcuts(AndroidQuickShortcut.defaults);
  }

  static String formatSpeed(double speed) {
    final s = speed.toStringAsFixed(2);
    if (s.endsWith('0')) {
      return '${speed.toStringAsFixed(1)}×';
    }
    return '$s×';
  }
}

/// Compact 34dp quick shortcut strip docked directly above AndroidSessionToolbar.
/// Only rendered when the user toggles the toolbar shortcut button ON (zero occlusion when OFF).
class AndroidQuickShortcutStrip extends StatelessWidget {
  const AndroidQuickShortcutStrip({
    super.key,
    required this.mac,
    required this.onSend,
    required this.onEdit,
    required this.onClose,
  });

  final bool mac;
  final void Function(RemoteKeyStroke stroke, String label) onSend;
  final VoidCallback onEdit;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    AndroidRemotePrefs.ensureLoaded();
    const scheme = ClientPalette(true);
    return ValueListenableBuilder<List<AndroidQuickShortcut>>(
      valueListenable: AndroidRemotePrefs.quickShortcuts,
      builder: (context, items, _) {
        return ColoredBox(
          color: const Color(0xff0a0f18),
          child: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 700),
              height: 34,
              margin: const EdgeInsets.fromLTRB(6, 3, 6, 0),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                color: ClientPalette.sessionBar,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: scheme.strongBorder),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Row(
                  children: [
                    Expanded(
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 5),
                        itemBuilder: (context, i) {
                          final item = items[i];
                          final label = item.displayLabel(mac: mac);
                          return Center(
                            child: InkWell(
                              onTap: () => onSend(item.toStroke(), label),
                              borderRadius: BorderRadius.circular(7),
                              child: Container(
                                height: 24,
                                alignment: Alignment.center,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 9),
                                decoration: BoxDecoration(
                                  color: scheme.elevatedControl,
                                  borderRadius: BorderRadius.circular(7),
                                  border: Border.all(color: scheme.border),
                                ),
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: scheme.title,
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(width: 4),
                    _stripIconButton(
                      icon: Icons.add_rounded,
                      tooltip: translate('Customize shortcuts'),
                      color: scheme.title,
                      onTap: onEdit,
                    ),
                    const SizedBox(width: 2),
                    _stripIconButton(
                      icon: Icons.close_rounded,
                      tooltip: translate('Close'),
                      color: scheme.muted,
                      onTap: onClose,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _stripIconButton({
    required IconData icon,
    required String tooltip,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: SizedBox(
          width: 26,
          height: 26,
          child: Icon(icon, size: 16, color: color),
        ),
      ),
    );
  }
}

Future<void> showAndroidQuickShortcutEditor(
  BuildContext context, {
  required bool mac,
}) async {
  AndroidRemotePrefs.ensureLoaded();
  await showDialog<void>(
    context: context,
    builder: (ctx) => _AndroidQuickShortcutEditorDialog(mac: mac),
  );
}

class _AndroidQuickShortcutEditorDialog extends StatefulWidget {
  const _AndroidQuickShortcutEditorDialog({required this.mac});
  final bool mac;

  @override
  State<_AndroidQuickShortcutEditorDialog> createState() =>
      _AndroidQuickShortcutEditorDialogState();
}

class _AndroidQuickShortcutEditorDialogState
    extends State<_AndroidQuickShortcutEditorDialog> {
  bool _ctrl = true;
  bool _alt = false;
  bool _shift = false;
  bool _command = false;
  String _selectedKey = 's';

  void _addShortcut() {
    final next = AndroidQuickShortcut(
      name: _selectedKey,
      ctrl: _ctrl,
      alt: _alt,
      shift: _shift,
      command: _command,
    );
    final current =
        List<AndroidQuickShortcut>.from(AndroidRemotePrefs.quickShortcuts.value);
    if (current.any((e) => e.id == next.id)) {
      showToast(translate('Already exists'));
      return;
    }
    current.add(next);
    AndroidRemotePrefs.setQuickShortcuts(current);
  }

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final metaLabel = widget.mac ? 'Cmd' : 'Win';
    final altLabel = widget.mac ? 'Opt' : 'Alt';

    Widget modChip(String label, bool selected, ValueChanged<bool> onChanged) {
      return FilterChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        onSelected: onChanged,
        visualDensity: VisualDensity.compact,
        selectedColor: p.primaryBg,
        checkmarkColor: p.primaryFg,
        side: BorderSide(color: selected ? p.primaryBorder : p.strongBorder),
      );
    }

    return AndroidSessionMenu(
      title: translate('Customize shortcuts'),
      children: [
        ValueListenableBuilder<List<AndroidQuickShortcut>>(
          valueListenable: AndroidRemotePrefs.quickShortcuts,
          builder: (context, items, _) {
            return Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < items.length; i++)
                  InputChip(
                    label: Text(
                      items[i].displayLabel(mac: widget.mac),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: p.title,
                      ),
                    ),
                    backgroundColor: p.subtleSurface,
                    side: BorderSide(color: p.strongBorder),
                    deleteIconColor: p.muted,
                    onDeleted: items.length <= 1
                        ? null
                        : () {
                            final next =
                                List<AndroidQuickShortcut>.from(items)
                                  ..removeAt(i);
                            AndroidRemotePrefs.setQuickShortcuts(next);
                          },
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        Divider(height: 1, color: p.border),
        const SizedBox(height: 10),
        Text(
          translate('Add custom shortcut'),
          style: TextStyle(
              fontSize: 12.5, fontWeight: FontWeight.w600, color: p.title),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            modChip('Ctrl', _ctrl, (v) => setState(() => _ctrl = v)),
            modChip(altLabel, _alt, (v) => setState(() => _alt = v)),
            modChip('Shift', _shift, (v) => setState(() => _shift = v)),
            modChip(metaLabel, _command, (v) => setState(() => _command = v)),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                value: _selectedKey,
                isDense: true,
                decoration: InputDecoration(
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                items: [
                  for (final entry in AndroidQuickShortcut.availableKeys)
                    DropdownMenuItem(
                      value: entry.$1,
                      child: Text(entry.$2, style: const TextStyle(fontSize: 13)),
                    ),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _selectedKey = v);
                },
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _addShortcut,
              icon: const Icon(Icons.add_rounded, size: 16),
              label: Text(translate('Add')),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton(
            onPressed: () {
              AndroidRemotePrefs.resetQuickShortcuts();
              showToast(translate('Successful'));
            },
            child: Text(translate('Reset to default')),
          ),
        ),
      ],
    );
  }
}

/// Slim right-edge docked handle shown when the Android session toolbar is collapsed.
/// Vertically draggable to avoid covering remote controls, and auto-dims after 3s idle.
class AndroidEdgeToolbarHandle extends StatefulWidget {
  const AndroidEdgeToolbarHandle({
    super.key,
    required this.onExpand,
  });

  final VoidCallback onExpand;

  @override
  State<AndroidEdgeToolbarHandle> createState() =>
      _AndroidEdgeToolbarHandleState();
}

class _AndroidEdgeToolbarHandleState extends State<AndroidEdgeToolbarHandle> {
  static const Duration _idleDuration = Duration(seconds: 3);
  Timer? _idleTimer;
  bool _dimmed = false;
  double _yFraction = 0.5;

  @override
  void initState() {
    super.initState();
    AndroidRemotePrefs.ensureLoaded();
    AndroidRemotePrefs.edgeHandleAutoDim.addListener(_onAutoDimChanged);
    _scheduleDim();
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    AndroidRemotePrefs.edgeHandleAutoDim.removeListener(_onAutoDimChanged);
    super.dispose();
  }

  void _onAutoDimChanged() {
    if (!mounted) return;
    if (!AndroidRemotePrefs.edgeHandleAutoDim.value) {
      _idleTimer?.cancel();
      if (_dimmed) setState(() => _dimmed = false);
    } else {
      _scheduleDim();
    }
  }

  void _scheduleDim() {
    _idleTimer?.cancel();
    if (!AndroidRemotePrefs.edgeHandleAutoDim.value) return;
    _idleTimer = Timer(_idleDuration, () {
      if (mounted && AndroidRemotePrefs.edgeHandleAutoDim.value) {
        setState(() => _dimmed = true);
      }
    });
  }

  void _wake() {
    if (_dimmed) setState(() => _dimmed = false);
    _scheduleDim();
  }

  @override
  Widget build(BuildContext context) {
    const double handleWidth = 20;
    const double handleHeight = 54;
    return SafeArea(
      child: LayoutBuilder(
        builder: (context, bounds) {
          final usable = (bounds.maxHeight - handleHeight).clamp(0.0, double.infinity);
          final top = usable * _yFraction;
          return Stack(
            children: [
              Positioned(
                right: 0,
                top: top,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 280),
                  opacity: _dimmed ? 0.28 : 0.94,
                  child: Tooltip(
                    message: translate('Show Toolbar'),
                    child: Semantics(
                      button: true,
                      label: translate('Show Toolbar'),
                      child: GestureDetector(
                        onTap: () {
                          _wake();
                          widget.onExpand();
                        },
                        onVerticalDragStart: (_) => _wake(),
                        onVerticalDragUpdate: (details) {
                          if (usable <= 0) return;
                          setState(() {
                            _yFraction = ((top + details.delta.dy) / usable)
                                .clamp(0.12, 0.88);
                          });
                        },
                        onVerticalDragEnd: (_) => _scheduleDim(),
                        child: Container(
                          width: handleWidth,
                          height: handleHeight,
                          decoration: const BoxDecoration(
                            color: ClientPalette.sessionBar,
                            borderRadius: BorderRadius.horizontal(
                              left: Radius.circular(10),
                            ),
                            border: Border(
                              left: BorderSide(color: Color(0x40FFFFFF)),
                              top: BorderSide(color: Color(0x40FFFFFF)),
                              bottom: BorderSide(color: Color(0x40FFFFFF)),
                            ),
                          ),
                          alignment: Alignment.center,
                          child: const Icon(
                            Icons.chevron_left_rounded,
                            size: 16,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Reusable touchpad pointer speed selector for both in-session settings and Settings page.
class AndroidTouchpadSpeedControl extends StatelessWidget {
  const AndroidTouchpadSpeedControl({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    AndroidRemotePrefs.ensureLoaded();
    final p = ClientPalette.of(context);
    return ValueListenableBuilder<double>(
      valueListenable: AndroidRemotePrefs.touchpadSpeed,
      builder: (context, speed, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      translate('Touchpad pointer speed'),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: p.title,
                      ),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: p.primaryBg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: p.primaryBorder),
                    ),
                    child: Text(
                      AndroidRemotePrefs.formatSpeed(speed),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: p.primaryFg,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Slider(
              min: AndroidRemotePrefs.minTouchpadSpeed,
              max: AndroidRemotePrefs.maxTouchpadSpeed,
              divisions: 14,
              value: speed
                  .clamp(AndroidRemotePrefs.minTouchpadSpeed,
                      AndroidRemotePrefs.maxTouchpadSpeed)
                  .toDouble(),
              label: AndroidRemotePrefs.formatSpeed(speed),
              onChanged: AndroidRemotePrefs.setTouchpadSpeed,
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 0),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final preset in AndroidRemotePrefs.speedPresets)
                    ChoiceChip(
                      label: Text(
                        AndroidRemotePrefs.formatSpeed(preset),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: (speed - preset).abs() < 0.01
                              ? p.primaryFg
                              : p.body,
                        ),
                      ),
                      selected: (speed - preset).abs() < 0.01,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      selectedColor: p.primaryBg,
                      side: BorderSide(
                        color: (speed - preset).abs() < 0.01
                            ? p.primaryBorder
                            : p.strongBorder,
                      ),
                      onSelected: (_) =>
                          AndroidRemotePrefs.setTouchpadSpeed(preset),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
