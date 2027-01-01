import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/client_palette.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/video_timing.dart';
import 'android_remote_keyboard.dart';
import 'android_session_menu.dart';

const String kAndroidTouchpadSpeedOption = 'android-touchpad-speed';
const String kAndroidCanvasOverscrollOption = 'android-canvas-overscroll';
const String kAndroidEdgeHandleAutoDimOption = 'android-edge-handle-auto-dim';
const String kAndroidQuickShortcutsOption = 'android-quick-shortcuts';
const String kAndroidSessionHudOption = 'android-session-hud';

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
  static final ValueNotifier<bool> showSessionHud = ValueNotifier<bool>(true);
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
      final rawHud =
          bind.getLocalFlutterOption(k: kAndroidSessionHudOption).trim();
      if (rawHud.isNotEmpty) {
        showSessionHud.value = rawHud != 'N';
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

  static void setShowSessionHud(bool enabled) {
    ensureLoaded();
    if (showSessionHud.value == enabled) return;
    showSessionHud.value = enabled;
    try {
      bind.setLocalFlutterOption(
          k: kAndroidSessionHudOption, v: enabled ? 'Y' : 'N');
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
        return Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 700),
            height: 34,
            margin: const EdgeInsets.fromLTRB(6, 3, 6, 0),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: ClientPalette.sessionBar.withOpacity(0.90),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: scheme.strongBorder),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x55000000),
                  blurRadius: 10,
                  offset: Offset(0, 3),
                ),
              ],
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
      left: false,
      right: false,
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

/// UU-style translucent live telemetry HUD anchored at the top-left of Android
/// remote sessions. Tapping toggles between the full telemetry stack and a
/// single-line compact pill.
class AndroidSessionHud extends StatefulWidget {
  const AndroidSessionHud({
    super.key,
    required this.ffi,
    required this.peerId,
    required this.connectedDuration,
  });

  final FFI ffi;
  final String peerId;
  final Duration Function() connectedDuration;

  @override
  State<AndroidSessionHud> createState() => _AndroidSessionHudState();
}

class _AndroidSessionHudState extends State<AndroidSessionHud> {
  Timer? _clockTimer;
  bool _compact = false;
  int? _lastFrameMs;

  @override
  void initState() {
    super.initState();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    super.dispose();
  }

  double? _rttMs(QualityMonitorData data) {
    if ((data.rttUs ?? 0) > 0) return data.rttUs! / 1000.0;
    final ms = int.tryParse(data.delay ?? '');
    return ms != null && ms > 0 ? ms.toDouble() : null;
  }

  Color _dotColor(double? rtt) {
    if (rtt == null || rtt < 60) return const Color(0xFF4ADE80);
    if (rtt < 150) return const Color(0xFFFBBF24);
    return const Color(0xFFF87171);
  }

  Color _rttTextColor(double? rtt) {
    if (rtt == null || rtt < 60) return const Color(0xFF86EFAC);
    if (rtt < 150) return const Color(0xFFFDE68A);
    return const Color(0xFFFCA5A5);
  }

  String _transportLabel() {
    final ffiModel = widget.ffi.ffiModel;
    final raw = ffiModel.cachedPeerData.streamType.trim();
    final direct = ffiModel.direct;
    if (raw.startsWith('WebRTC')) {
      return direct == false ? 'WebRTC TURN' : 'WebRTC P2P';
    }
    if (raw == 'WebSocket') return 'WS Relay';
    if (raw == 'Relay') return 'TCP Relay';
    if (raw == 'UDP') return direct == false ? 'UDP Relay' : 'UDP P2P';
    if (raw == 'TCP') return direct == false ? 'TCP Relay' : 'TCP P2P';
    if (raw.isNotEmpty) {
      if (direct == true) return '$raw P2P';
      if (direct == false) return '$raw Relay';
      return raw;
    }
    if (direct == true) return 'P2P';
    if (direct == false) return 'Relay';
    return '—';
  }

  String _rateLabel(String? speed) {
    if (speed == null || speed.isEmpty) return '0.0 Kbps';
    final match = RegExp(r'([0-9]+(?:\.[0-9]+)?)\s*([kKmMgG]?B/s)').firstMatch(speed);
    if (match == null) return speed;
    final val = double.tryParse(match.group(1) ?? '');
    final unit = (match.group(2) ?? '').toLowerCase();
    if (val == null) return speed;
    double kbps;
    if (unit == 'mb/s') {
      kbps = val * 1024.0 * 8.0;
    } else if (unit == 'gb/s') {
      kbps = val * 1024.0 * 1024.0 * 8.0;
    } else if (unit == 'b/s') {
      kbps = val * 8.0 / 1024.0;
    } else {
      kbps = val * 8.0;
    }
    if (kbps >= 1000.0) {
      return '${(kbps / 1000.0).toStringAsFixed(2)} Mbps';
    }
    return '${kbps.toStringAsFixed(1)} Kbps';
  }

  int? _primaryFps(QualityMonitorData data) {
    final raw = data.fps?.trim();
    if (raw == null || raw.isEmpty) return null;
    final first = raw.split(RegExp(r'\s+')).first;
    return int.tryParse(first);
  }

  VideoTiming? _activeTiming(QualityMonitorModel model) {
    final samples = model.visibleTimings.values.whereType<VideoTiming>().toList();
    if (samples.isEmpty) return null;
    return samples.reduce((a, b) => a.queue >= b.queue ? a : b);
  }

  int? _frameMs(VideoTiming? sample) {
    if (sample == null) return _lastFrameMs;
    final totalUs = (sample.capture ?? 0) +
        (sample.encode ?? 0) +
        sample.queue +
        sample.decode +
        (sample.submit ?? 0);
    if (totalUs <= 0) return _lastFrameMs;
    final ms = (totalUs / 1000.0).round().clamp(1, 99999);
    _lastFrameMs = ms;
    return ms;
  }

  double _dropPercent(int? fps, VideoTiming? sample) {
    final skipped = sample?.skipped ?? 0;
    if (skipped <= 0) return 0.0;
    final delivered = fps ?? 0;
    final total = delivered + skipped;
    if (total <= 0) return 0.0;
    return (skipped * 100.0) / total;
  }

  String _resolutionLabel() {
    final displays = widget.ffi.ffiModel.pi.getCurDisplays();
    if (displays.isEmpty) return '—';
    final d = displays.first;
    final h = d.height;
    final w = d.width;
    if (h <= 0 || w <= 0) return '—';
    if (h >= 2160) return '4K';
    if (h == 1440) return '1440P';
    if (h == 1080) return '1080P';
    if (h == 900) return '900P';
    if (h == 720) return '720P';
    return '${h}P';
  }

  @override
  Widget build(BuildContext context) {
    final quality = widget.ffi.qualityMonitorModel;
    final ffiModel = widget.ffi.ffiModel;
    return ListenableBuilder(
      listenable: Listenable.merge([quality, ffiModel]),
      builder: (context, _) {
        final data = quality.data;
        final pi = ffiModel.pi;
        final baseName = pi.hostname.isNotEmpty
            ? pi.hostname
            : formatID(widget.peerId);
        final peerName = (pi.displays.length > 1 && pi.currentDisplay >= 0)
            ? '$baseName · #${pi.currentDisplay + 1}'
            : baseName;
        final duration = widget.connectedDuration();
        if (duration == Duration.zero) {
          _lastFrameMs = null;
        }
        final rtt = _rttMs(data);
        final dotColor = _dotColor(rtt);
        final rttColor = _rttTextColor(rtt);
        final fps = _primaryFps(data);
        final timing = _activeTiming(quality);
        final frameMs = _frameMs(timing);
        final dropPct = _dropPercent(fps, timing);
        final codec = data.codecFormat?.trim().toUpperCase() ?? '';
        final res = _resolutionLabel();

        const monoStyle = TextStyle(
          color: Color(0xFFF1F5F9),
          fontSize: 11.5,
          height: 1.38,
          fontFamily: 'monospace',
          fontFeatures: [FontFeature.tabularFigures()],
        );

        return Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => setState(() => _compact = !_compact),
            borderRadius: BorderRadius.circular(_compact ? 999 : 8),
            child: Ink(
              padding: _compact
                  ? const EdgeInsets.symmetric(horizontal: 9, vertical: 5)
                  : const EdgeInsets.fromLTRB(9, 6, 9, 7),
              decoration: BoxDecoration(
                color: const Color(0xB8181D26),
                borderRadius: BorderRadius.circular(_compact ? 999 : 8),
                border: Border.all(color: const Color(0x26FFFFFF)),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x40000000),
                    blurRadius: 10,
                    offset: Offset(0, 3),
                  ),
                ],
              ),
              child: _compact
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: dotColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 110),
                          child: Text(
                            peerName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFFF1F5F9),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const Text(
                          ' · ',
                          style: TextStyle(color: Color(0x55FFFFFF), fontSize: 11.5),
                        ),
                        Text(
                          rtt != null ? '${rtt.round()}ms' : '—',
                          style: monoStyle.copyWith(color: rttColor, height: 1.1),
                        ),
                        const Text(
                          ' · ',
                          style: TextStyle(color: Color(0x55FFFFFF), fontSize: 11.5),
                        ),
                        Text(
                          '${fps ?? 0}fps',
                          style: monoStyle.copyWith(height: 1.1),
                        ),
                      ],
                    )
                  : ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 106, maxWidth: 148),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  color: dotColor,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  peerName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFFE2E8F0),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    height: 1.2,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Container(
                            height: 1,
                            margin: const EdgeInsets.symmetric(vertical: 4),
                            color: const Color(0x1FFFFFFF),
                          ),
                          Text(formatDurationToTime(duration), style: monoStyle),
                          Text(_transportLabel(), style: monoStyle),
                          Text('${fps ?? 0} fps', style: monoStyle),
                          Text(_rateLabel(data.speed), style: monoStyle),
                          Text(
                            rtt != null ? '${rtt.round()} ms' : '— ms',
                            style: monoStyle.copyWith(color: rttColor),
                          ),
                          Text(
                            frameMs != null ? '$frameMs ms frm.' : '— ms frm.',
                            style: monoStyle,
                          ),
                          Text(
                            '${dropPct.toStringAsFixed(1)}% drop',
                            style: monoStyle.copyWith(
                              color: dropPct > 0.5
                                  ? const Color(0xFFFDE68A)
                                  : const Color(0xFFCBD5E1),
                            ),
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(res, style: monoStyle),
                              if (codec.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 4, vertical: 0.5),
                                  decoration: BoxDecoration(
                                    color: const Color(0x403B82F6),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                  child: Text(
                                    codec,
                                    style: const TextStyle(
                                      color: Color(0xFF93C5FD),
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w700,
                                      height: 1.2,
                                    ),
                                  ),
                                ),
                              ],
                            ],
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
}

/// Compact modal picker for switching between remote monitors on Android.
Future<int?> showAndroidDisplayPicker(
  BuildContext context, {
  required PeerInfo pi,
  required int currentDisplay,
}) {
  return showDialog<int>(
    context: context,
    useRootNavigator: false,
    barrierColor: const Color(0x3809122A),
    builder: (ctx) {
      final p = ClientPalette.of(ctx);
      return AndroidSessionMenu(
        title: translate('Switch display'),
        children: [
          for (var i = 0; i < pi.displays.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            SessionMenuButton(
              icon: Icons.desktop_windows_outlined,
              selected: i == currentDisplay,
              suffix: i == currentDisplay
                  ? Icon(Icons.check_rounded, size: 18, color: p.primaryFg)
                  : null,
              onPressed: () => Navigator.of(ctx).pop(i),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      pi.primaryDisplay == i
                          ? '${translate('Display')} ${i + 1} (${translate('Primary')})'
                          : '${translate('Display')} ${i + 1}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (pi.displays[i].width > 0 && pi.displays[i].height > 0)
                    Text(
                      '${pi.displays[i].width}×${pi.displays[i].height}',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: p.muted,
                        fontFamily: 'monospace',
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      );
    },
  );
}
