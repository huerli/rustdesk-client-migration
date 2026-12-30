import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:get/get.dart' show Obx;

import '../../common.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/toolbar.dart';
import '../../consts.dart';
import '../../models/chat_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import 'android_session_menu.dart';
import 'android_session_settings.dart';

enum _Section { main, controls, display, gestures, chat, mobile }

/// Return the action to the page, after the modal route has relinquished focus.
/// The mobile client can reuse a session ID. Check the owner, peer and rights
/// again before dispatching a command selected on a previous frame.
Future<VoidCallback?> showAndroidSessionActions(
  BuildContext context, {
  required String id,
  required FFI ffi,
  required List<TTextMenu> mobileActions,
  required VoidCallback onChat,
  required bool startOnDisplay,
  ValueChanged<bool>? onTouchModeChange,
  List<TTextMenu> Function()? extraDisplay,
}) async {
  final model = ffi.ffiModel;
  final peer = ffi.id;
  final peerInfo = model.pi;
  final sessionId = ffi.sessionId;
  final type = ffi.connType;
  final rights = Map.of(model.permissions);
  final viewOnly = model.viewOnly;
  bool current() =>
      context.mounted &&
      !ffi.closed &&
      ffi.id == peer &&
      ffi.sessionId == sessionId &&
      identical(model.pi, peerInfo) &&
      ffi.connType == type &&
      ffi.ffiModel == model &&
      model.viewOnly == viewOnly &&
      mapEquals(model.permissions, rights);

  final canDisplay =
      bind.mainGetBuildinOption(key: kOptionHideToolbarDisplaySettings) != 'Y';
  if (!current() || (startOnDisplay && !canDisplay)) return null;
  final controls =
      startOnDisplay ? <TTextMenu>[] : toolbarControls(context, id, ffi);
  final action = await showDialog<VoidCallback>(
    context: context,
    useRootNavigator: false,
    barrierColor: const Color(0x3809122A),
    builder: (_) => _SessionActions(
      id: id,
      ffi: ffi,
      model: model,
      current: current,
      controls: controls,
      mobileActions: mobileActions,
      canDisplay: canDisplay,
      startOnDisplay: startOnDisplay,
      extraDisplay: extraDisplay,
      onTouchModeChange: onTouchModeChange,
      onChat: onChat,
    ),
  );
  return current() ? action : null;
}

class _SessionActions extends StatefulWidget {
  const _SessionActions({
    required this.id,
    required this.ffi,
    required this.model,
    required this.current,
    required this.controls,
    required this.mobileActions,
    required this.canDisplay,
    required this.startOnDisplay,
    required this.extraDisplay,
    required this.onTouchModeChange,
    required this.onChat,
  });

  final String id;
  final FFI ffi;
  final FfiModel model;
  final bool Function() current;
  final List<TTextMenu> controls;
  final List<TTextMenu> mobileActions;
  final bool canDisplay;
  final bool startOnDisplay;
  final List<TTextMenu> Function()? extraDisplay;
  final ValueChanged<bool>? onTouchModeChange;
  final VoidCallback onChat;

  @override
  State<_SessionActions> createState() => _SessionActionsState();
}

class _SessionActionsState extends State<_SessionActions> {
  String? _quality;
  bool _saving = false;
  bool _closing = false;
  bool get _active => mounted && !_closing && widget.current();

  @override
  void initState() {
    super.initState();
    widget.model.addListener(_onSessionChanged);
    if (widget.startOnDisplay) _section = _Section.display;
    if (widget.canDisplay) unawaited(_readQuality());
  }

  @override
  void dispose() {
    widget.model.removeListener(_onSessionChanged);
    super.dispose();
  }

  bool _invalidated = false;
  bool _dismissPending = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The menu can be covered by a system prompt. Pop it when it becomes
    // current again, without dismissing that prompt or losing the route result.
    if (ModalRoute.of(context)?.isCurrent == true && _invalidated) {
      _dismissWhenCurrent();
    }
  }

  void _onSessionChanged() {
    if (widget.current() || _closing) return;
    _closing = true;
    _invalidated = true;
    _dismissWhenCurrent();
  }

  void _dismissWhenCurrent() {
    if (_dismissPending) return;
    _dismissPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _dismissPending = false;
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _select(VoidCallback? action) {
    if (!_active || ModalRoute.of(context)?.isCurrent != true) return;
    _closing = true;
    Navigator.of(context).pop(action);
  }

  Future<void> _readQuality() async {
    try {
      final value =
          await bind.sessionGetImageQuality(sessionId: widget.ffi.sessionId);
      if (_active) setState(() => _quality = value ?? '');
    } catch (e) {
      // Display settings and the rest of the controls remain usable.
      debugPrint('Cannot read session image quality: $e');
    }
  }

  Future<void> _save(FutureOr<void> Function() update) async {
    if (!_active || _saving) return;
    setState(() => _saving = true);
    try {
      await update();
    } catch (e) {
      debugPrint('Cannot change session option: $e');
      if (_active) showToast(translate('Failed'));
    } finally {
      if (_active) setState(() => _saving = false);
    }
  }

  Widget _qualityBar(String value) {
    final options = imageQualityChoices(widget.id, widget.ffi, value);
    final p = ClientPalette.of(context);
    final label = Text(translate('Image Quality'),
        style: TextStyle(color: p.label, fontSize: 13));
    final chips = SessionMenuGroup(
      columns: options.length,
      minWidth: 68,
      spacing: 4,
      children: [
        for (final option in options)
          SessionMenuButton(
            tile: true,
            selected: option.value == value,
            onPressed: _saving || option.onChanged == null
                ? null
                : () {
                    if (option.value == kRemoteImageQualityCustom) {
                      _select(() => option.onChanged!(option.value));
                    } else if (option.value != value) {
                      _save(() async {
                        await option.onChanged!(option.value);
                        if (_active) _quality = option.value;
                      });
                    }
                  },
            child: switch (option.value) {
              kRemoteImageQualityBest => Text(translate('High quality')),
              kRemoteImageQualityLow => Text(translate('Fast')),
              _ => option.child,
            },
          ),
      ],
    );
    return Padding(
      padding: EdgeInsets.symmetric(
          vertical: MediaQuery.sizeOf(context).height <= 340 ? 3 : 7),
      child: LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 340 ||
            MediaQuery.textScalerOf(context).scale(13) > 15) {
          return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [label, const SizedBox(height: 4), chips]);
        }
        return Row(children: [
          ConstrainedBox(
              constraints: BoxConstraints(maxWidth: box.maxWidth * .21),
              child: label),
          const SizedBox(width: 8),
          Expanded(child: chips),
        ]);
      }),
    );
  }

  Widget _command(TTextMenu item) {
    final danger = item.actionId == kShortcutActionRestartRemote ||
        item.actionId == kShortcutActionShutdownRemote;
    final icon = switch (item.command) {
      ToolbarCommand.elevation => Icons.admin_panel_settings_outlined,
      ToolbarCommand.osPassword => Icons.key_rounded,
      ToolbarCommand.waylandKeyboard => Icons.keyboard_outlined,
      ToolbarCommand.note => Icons.edit_note_rounded,
      ToolbarCommand.fingerprint => Icons.fingerprint,
      null => switch (item.actionId) {
          kShortcutActionSendClipboardKeystrokes => Icons.content_paste_rounded,
          kShortcutActionResetCanvas => Icons.center_focus_strong_rounded,
          kShortcutActionSendCtrlAltDel => Icons.keyboard_command_key_rounded,
          kShortcutActionInsertLock => Icons.lock_outline_rounded,
          kShortcutActionToggleBlockInput => Icons.do_not_touch_outlined,
          kShortcutActionRefresh => Icons.refresh_rounded,
          kShortcutActionRestartRemote => Icons.restart_alt_rounded,
          kShortcutActionShutdownRemote => Icons.power_settings_new_rounded,
          kShortcutActionToggleRecording => widget.ffi.recordingModel.start
              ? Icons.stop_circle_outlined
              : Icons.videocam_outlined,
          _ => Icons.tune_rounded,
        },
    };
    return SessionMenuButton(
      icon: icon,
      danger: danger,
      onPressed: item.onPressed == null ? null : () => _select(item.onPressed),
      trailing: item.command == ToolbarCommand.osPassword
          ? IconButton(
              tooltip: translate('Edit'),
              color: ClientPalette.of(context).primaryFg,
              icon: const Icon(Icons.edit_outlined, size: 19),
              onPressed: () {
                final ffi = widget.ffi;
                _select(() => handleOsPasswordEditIcon(ffi));
              },
            )
          : item.trailingIcon,
      child: item.child,
    );
  }

  _Section _section = _Section.main;
  bool _checkingVoice = false;

  void _open(_Section section) {
    if (!_active) return;
    setState(() => _section = section);
  }

  Future<void> _chat() async {
    if (_checkingVoice || !_active) return;
    _checkingVoice = true;
    try {
      final voice = await widget.ffi
          .invokeMethod('get_value', 'KEY_IS_SUPPORT_VOICE_CALL');
      if (!_active ||
          _section != _Section.main ||
          ModalRoute.of(context)?.isCurrent != true) return;
      if (voice != true ||
          (!_inCall &&
              bind.mainGetBuildinOption(key: kOptionHideToolbarVoiceCall) ==
                  'Y')) {
        _select(widget.onChat);
      } else {
        _open(_Section.chat);
      }
    } catch (e) {
      debugPrint('Cannot check voice support: $e');
      if (_active && _section == _Section.main) _select(widget.onChat);
    } finally {
      _checkingVoice = false;
    }
  }

  bool get _inCall {
    final status = widget.ffi.chatModel.voiceCallStatus.value;
    return status == VoiceCallStatus.waitingForResponse ||
        status == VoiceCallStatus.connected;
  }

  Widget _chatChoices() => Obx(() {
        final calling = _inCall;
        final sessionId = widget.ffi.sessionId;
        return SessionMenuGroup(minWidth: 116, children: [
          SessionMenuButton(
            tile: true,
            icon: Icons.chat_bubble_outline_rounded,
            onPressed: () => _select(widget.onChat),
            child: Text(translate('Text chat')),
          ),
          if (calling ||
              bind.mainGetBuildinOption(key: kOptionHideToolbarVoiceCall) !=
                  'Y')
            SessionMenuButton(
              tile: true,
              danger: calling,
              icon: calling ? Icons.call_end_rounded : Icons.call_outlined,
              onPressed: () {
                if (calling != _inCall) return;
                _select(calling
                    ? () => bind.sessionCloseVoiceCall(sessionId: sessionId)
                    : () => bind.sessionRequestVoiceCall(sessionId: sessionId));
              },
              child:
                  Text(translate(calling ? 'Stop voice call' : 'Voice call')),
            ),
        ]);
      });

  Widget _phoneKeys(Iterable<TTextMenu> buttons) {
    return SessionMenuGroup(columns: 3, minWidth: 82, children: [
      for (final item in buttons)
        SessionMenuButton(
            tile: true,
            onPressed:
                item.onPressed == null ? null : () => _select(item.onPressed),
            child: item.child),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    if (!_active) return const SizedBox.shrink();
    final model = widget.model;
    final control = !model.viewOnly && model.keyboard;
    final quick = <Widget>[];
    final other = <Widget>[];
    final power = <Widget>[];
    TTextMenu? note;
    for (final entry in widget.controls) {
      if (entry.divider) continue;
      final id = entry.actionId;
      final kind = entry.command;
      if (!control &&
          (kind == ToolbarCommand.osPassword ||
              kind == ToolbarCommand.elevation ||
              id == kShortcutActionSendClipboardKeystrokes ||
              id == kShortcutActionToggleBlockInput)) continue;
      if (kind == ToolbarCommand.note) {
        note = entry;
      } else if (kind == ToolbarCommand.osPassword ||
          id == kShortcutActionSendClipboardKeystrokes ||
          id == kShortcutActionResetCanvas) {
        quick.add(_command(entry));
      } else if (id == kShortcutActionRestartRemote ||
          id == kShortcutActionShutdownRemote) {
        power.add(_command(entry));
      } else {
        other.add(_command(entry));
      }
    }

    final phone = control && widget.mobileActions.isNotEmpty;
    final camera = widget.ffi.connType == ConnType.viewCamera;
    Widget shortcut(String label, IconData icon, VoidCallback callback) =>
        SessionMenuButton(
            tile: true,
            icon: icon,
            onPressed: callback,
            child: Text(translate(label)));
    Widget next(String label, IconData icon, _Section section) =>
        SessionMenuButton(
          icon: icon,
          suffix: const Icon(Icons.chevron_right_rounded, size: 18),
          onPressed: () => _open(section),
          child: Text(translate(label)),
        );

    final shortcuts = [
      if (widget.canDisplay)
        shortcut('Display', Icons.desktop_windows_outlined,
            () => _open(_Section.display)),
      if (control && widget.onTouchModeChange != null)
        shortcut('Gestures', Icons.touch_app_outlined,
            () => _open(_Section.gestures)),
      shortcut('Chat', Icons.chat_bubble_outline_rounded, _chat),
      if (note != null)
        shortcut(
            'Note', Icons.edit_note_rounded, () => _select(note?.onPressed)),
    ];
    if (camera) {
      quick.addAll(other);
      if (phone) {
        quick.add(next(
            'Mobile Actions', Icons.phone_android_outlined, _Section.mobile));
      }
    } else if (other.isNotEmpty || power.isNotEmpty || phone) {
      quick.add(next('System actions', Icons.tune_rounded, _Section.controls));
    }
    final media = MediaQuery.sizeOf(context);
    final title = switch (_section) {
      _Section.main => camera ? 'Camera actions' : 'More options',
      _Section.controls => 'System actions',
      _Section.display => 'Display',
      _Section.gestures => 'Gestures and virtual mouse',
      _Section.chat => 'Chat',
      _Section.mobile => 'Mobile Actions',
    };
    void back() => _open(_section == _Section.mobile && !camera
        ? _Section.controls
        : _Section.main);
    final divider = Divider(height: 6, color: ClientPalette.of(context).border);
    return AndroidSessionMenu(
      title: translate(title),
      badge: _section == _Section.main && model.viewOnly
          ? translate('View only')
          : null,
      onBack: _section == _Section.main || widget.startOnDisplay ? null : back,
      children: switch (_section) {
        _Section.main => [
            SessionMenuGroup(
                columns: shortcuts.length, minWidth: 73, children: shortcuts),
            if (_quality != null) _qualityBar(_quality!),
            if (phone) _phoneKeys(widget.mobileActions.take(3)),
            if (quick.isNotEmpty) ...[
              divider,
              SessionMenuGroup(
                  columns: media.width > media.height ? 2 : 1, children: quick),
            ],
          ],
        _Section.controls => [
            if (phone)
              next('Mobile Actions', Icons.phone_android_outlined,
                  _Section.mobile),
            ...other,
            if (power.isNotEmpty) ...[divider, ...power],
          ],
        _Section.mobile => [_phoneKeys(widget.mobileActions)],
        _Section.chat => [_chatChoices()],
        _Section.gestures => [
            SessionGestureSettings(
                ffi: widget.ffi,
                onMode: widget.onTouchModeChange!,
                current: widget.current),
          ],
        _Section.display => [
            SessionDisplaySettings(
              ffi: widget.ffi,
              id: widget.id,
              current: widget.current,
              onSelect: _select,
              quality: _quality == null ? null : _qualityBar(_quality!),
              extraActions: widget.extraDisplay,
            ),
          ],
      },
    );
  }
}
