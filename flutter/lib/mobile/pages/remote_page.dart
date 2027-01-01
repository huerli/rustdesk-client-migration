import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/android_remote_controls.dart';
import 'package:flutter_hbb/mobile/widgets/android_remote_keyboard.dart';
import 'package:flutter_hbb/mobile/widgets/android_session_actions.dart';
import 'package:flutter_hbb/mobile/widgets/android_session_toolbar.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse_widgets.dart';
import 'package:flutter_hbb/mobile/widgets/gesture_help.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:flutter_svg/svg.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../common.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/overlay.dart';
import '../../common/widgets/dialog.dart';
import '../../common/widgets/remote_input.dart';
import '../../models/input_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/shortcut_model.dart';
import '../../utils/image.dart';
import '../widgets/dialog.dart';
import '../widgets/custom_scale_widget.dart';

final initText = '1' * 1024;

// Workaround for Android (default input method, Microsoft SwiftKey keyboard) when using physical keyboard.
// When connecting a physical keyboard, `KeyEvent.physicalKey.usbHidUsage` are wrong is using Microsoft SwiftKey keyboard.
// https://github.com/flutter/flutter/issues/159384
// https://github.com/flutter/flutter/issues/159383
void _disableAndroidSoftKeyboard({bool? isKeyboardVisible}) {
  if (isAndroid) {
    if (isKeyboardVisible != true) {
      // `enable_soft_keyboard` will be set to `true` when clicking the keyboard icon, in `openKeyboard()`.
      gFFI.invokeMethod("enable_soft_keyboard", false);
    }
  }
}

bool handleMobileLocalKeyEvent(KeyEvent event,
    {required bool remoteFocused, required InputModel inputModel}) {
  if (event is KeyUpEvent && inputModel.isViewOnly) {
    // View-only skips normal modifier cleanup; stale physical keys would
    // otherwise look like touch selections in the input helper.
    inputModel.handleKeyUpEventModifiers(event);
  }
  if (!remoteFocused &&
      event is KeyUpEvent &&
      const [
        PhysicalKeyboardKey.controlLeft,
        PhysicalKeyboardKey.controlRight,
        PhysicalKeyboardKey.altLeft,
        PhysicalKeyboardKey.altRight,
        PhysicalKeyboardKey.shiftLeft,
        PhysicalKeyboardKey.shiftRight,
        PhysicalKeyboardKey.metaLeft,
        PhysicalKeyboardKey.metaRight,
      ].contains(event.physicalKey)) {
    // Local UI may consume key-ups while the remote input path still owns
    // the modifiers pressed before focus moved.
    inputModel.handleKeyEvent(event);
  }
  return false;
}

class RemotePage extends StatefulWidget {
  RemotePage(
      {Key? key,
      required this.id,
      this.loginMethod = '',
      this.password,
      this.isSharedPassword,
      this.forceRelay})
      : super(key: key);

  final String id;
  final String loginMethod;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;

  @override
  State<RemotePage> createState() => _RemotePageState(id);
}

class _RemotePageState extends State<RemotePage> with WidgetsBindingObserver {
  Timer? _timer;
  Timer? _orientationTimer;
  Timer? _keyboardLayoutTimer;
  bool _keyboardChanging = false;
  final _androidViewportKey = GlobalKey();

  Size? get _androidViewportSize {
    final box = _androidViewportKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return null;
    return box.size;
  }

  Timer? _orientationCheck;
  int _orientationRequest = 0;
  final _connectedTime = Stopwatch();
  SessionOrientation _sessionOrientation = SessionOrientation.landscape;
  bool _showBar = !isWebDesktop;
  bool _showQuickShortcuts = false;
  bool _showGestureHelp = false;
  bool _showQwerty = false;
  bool _restoreActions = false;
  String _value = '';
  Orientation? _currentOrientation;
  final _uniqueKey = UniqueKey();
  Timer? _iosKeyboardWorkaroundTimer;

  final _blockableOverlayState = BlockableOverlayState();

  final keyboardVisibilityController = KeyboardVisibilityController();
  late final StreamSubscription<bool> keyboardSubscription;
  final FocusNode _mobileFocusNode = FocusNode();
  final FocusNode _physicalFocusNode = FocusNode();
  var _showEdit = false; // use soft keyboard

  Worker? _waylandKeyboardGateWorker;
  bool _waylandKeyboardGateInitialized = false;

  InputModel get inputModel => gFFI.inputModel;
  SessionID get sessionId => gFFI.sessionId;

  final TextEditingController _textController =
      TextEditingController(text: initText);

  _RemotePageState(String id) {
    initSharedStates(id);
    gFFI.chatModel.voiceCallStatus.value = VoiceCallStatus.notStarted;
    gFFI.dialogManager.loadMobileActionsOverlayVisible();
  }

  @override
  void initState() {
    super.initState();
    if (isAndroid) {
      AndroidRemotePrefs.ensureLoaded();
      unawaited(_setOrientation(_sessionOrientation));
    }
    gFFI.ffiModel.updateEventListener(sessionId, widget.id);
    gFFI.start(
      widget.id,
      loginMethod: widget.loginMethod,
      password: widget.password,
      isSharedPassword: widget.isSharedPassword,
      forceRelay: widget.forceRelay,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _enterImmersive();
      gFFI.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    WakelockManager.enable(_uniqueKey);
    _physicalFocusNode.requestFocus();
    if (isAndroid) gFFI.ffiModel.addListener(_onInputRightsChanged);
    HardwareKeyboard.instance.addHandler(_handleLocalKeyEvent);
    gFFI.inputModel.listenToMouse(true);
    gFFI.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    keyboardSubscription =
        keyboardVisibilityController.onChange.listen(onSoftKeyboardChanged);
    gFFI.chatModel
        .changeCurrentKey(MessageKey(widget.id, ChatModel.clientModeID));
    _blockableOverlayState.applyFfi(gFFI);
    gFFI.imageModel.addCallbackOnFirstImage((String peerId) {
      if (!mounted) return;
      if (!_connectedTime.isRunning) {
        _connectedTime.start();
      }
      gFFI.recordingModel
          .updateStatus(bind.sessionGetIsRecording(sessionId: gFFI.sessionId));
      if (gFFI.recordingModel.start) {
        showToast(translate('Automatically record outgoing sessions'));
      }
      _disableAndroidSoftKeyboard(
          isKeyboardVisible: keyboardVisibilityController.isVisible);
      // Seed shortcut action callbacks once the session is ready, so that
      // global keyboard shortcuts work even if the user never opens the
      // toolbar menu. The returned list is intentionally discarded — the
      // side effect of registering callbacks (inside toolbarControls) is
      // what we want here.
      toolbarControls(context, widget.id, gFFI);
      // Mobile has no DesktopTabController, so tab-switch shortcuts will
      // log a no-handler debug line if a user binds one.
      registerSessionShortcutActions(gFFI);
      _registerMobileChatShortcut();
      registerToolbarShortcuts(context, widget.id, gFFI);
    });
    WidgetsBinding.instance.addObserver(this);

    inputModel.keyboardInputAllowed = true;

    // Wayland sessions may use clipboard-based text input on the controlled side.
    // Require explicit user confirmation before allowing soft-keyboard and
    // clipboard-assisted text input. Physical keyboard events are not gated here.
    _waylandKeyboardGateWorker = ever(gFFI.ffiModel.pi.isSet, (bool isSet) {
      if (isSet) {
        _initWaylandKeyboardGateIfNeeded();
      }
    });
    if (gFFI.ffiModel.pi.isSet.value) {
      _initWaylandKeyboardGateIfNeeded();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _orientationTimer?.cancel();
    _keyboardLayoutTimer?.cancel();
    _orientationCheck?.cancel();
    _connectedTime.stop();
    if (isAndroid) unawaited(_requestOrientation(SessionOrientation.system));
    _iosKeyboardWorkaroundTimer?.cancel();
    unawaited(keyboardSubscription.cancel());
    if (isAndroid) gFFI.ffiModel.removeListener(_onInputRightsChanged);
    _textController.dispose();
    HardwareKeyboard.instance.removeHandler(_handleLocalKeyEvent);
    WidgetsBinding.instance.removeObserver(this);
    // Close before a platform await can suspend teardown in the background.
    // The mobile FFI is reused by the next session, so only close it once.
    unawaited(bind.sessionClose(sessionId: sessionId));
    gFFI.dialogManager.hideMobileActionsOverlay(store: false);
    gFFI.inputModel.listenToMouse(false);
    gFFI.imageModel.disposeImage();
    gFFI.cursorModel.disposeImages();
    unawaited(gFFI.invokeMethod("enable_soft_keyboard", true));
    _mobileFocusNode.dispose();
    _physicalFocusNode.dispose();
    clearWaylandKeyboardPromptSuppressedForConnection(sessionId.toString());
    _waylandKeyboardGateWorker?.dispose();
    inputModel.keyboardInputAllowed = true;
    unawaited(_closeSessionModel());
    WakelockManager.disable(_uniqueKey);
    removeSharedStates(widget.id);
    gFFI.chatModel.onVoiceCallClosed("End connection");
    super.dispose();
  }

  Future<void> _closeSessionModel() async {
    await gFFI.close(closeSession: false);
    if (!gFFI.closed) return;
    gFFI.dialogManager.dismissAll();
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
        overlays: SystemUiOverlay.values);
  }

  void _enterImmersive() {
    if (isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (isAndroid) _enterImmersive();
      trySyncClipboard();
    } else if (_showQwerty) {
      _closeQwerty();
    }
  }

  // For client side
  // When switching from other app to this app, try to sync clipboard.
  void trySyncClipboard() {
    gFFI.invokeMethod("try_sync_clipboard");
  }

  bool _shouldGateKeyboardForWayland() {
    if (!(isAndroid || isIOS)) return false;
    final pi = gFFI.ffiModel.pi;
    return pi.platform == kPeerPlatformLinux && pi.isWayland;
  }

  void _initWaylandKeyboardGateIfNeeded() {
    if (!mounted) return;
    if (_waylandKeyboardGateInitialized) return;
    if (!_shouldGateKeyboardForWayland()) return;

    _waylandKeyboardGateInitialized = true;

    final allowWaylandKeyboard =
        mainGetPeerBoolOptionSync(widget.id, kPeerOptionAllowWaylandKeyboard);
    if (!shouldShowWaylandKeyboardPrompt(
      connectionId: sessionId.toString(),
      isWaylandPeer: _shouldGateKeyboardForWayland(),
      allowWaylandKeyboardRemembered: allowWaylandKeyboard,
    )) {
      inputModel.keyboardInputAllowed = true;
      return;
    }

    inputModel.keyboardInputAllowed = false;

    // Ensure soft keyboard is not active before user confirms.
    if (_showQwerty) _closeQwerty();
    _showEdit = false;
    gFFI.invokeMethod("enable_soft_keyboard", false);
    _mobileFocusNode.unfocus();
    _physicalFocusNode.requestFocus();
    setState(() {});
  }

  // to-do: It should be better to use transparent color instead of the bgColor.
  // But for now, the transparent color will cause the canvas to be white.
  // I'm sure that the white color is caused by the Overlay widget in BlockableOverlay.
  // But I don't know why and how to fix it.
  Widget emptyOverlay(Color bgColor) => BlockableOverlay(
        /// the Overlay key will be set with _blockableOverlayState in BlockableOverlay
        /// see override build() in [BlockableOverlay]
        state: _blockableOverlayState,
        underlying: Container(
          color: bgColor,
        ),
      );

  @override
  void didChangeMetrics() {
    if (!mounted || !isAndroid) return;
    if (View.of(context).viewInsets.bottom > 0) {
      _keyboardChanging = true;
      _keyboardLayoutTimer?.cancel();
      _orientationTimer?.cancel();
    } else if (_keyboardChanging) {
      _restoreAndroidLayout();
    }
  }

  // The last layout can precede the IME inset reaching zero. In that case
  // LayoutBuilder may not run again, so read the laid-out canvas directly.
  void _restoreAndroidLayout() {
    _keyboardLayoutTimer?.cancel();
    _keyboardLayoutTimer = Timer(const Duration(milliseconds: 280), () {
      if (!mounted || View.of(context).viewInsets.bottom > 0) return;
      _keyboardChanging = false;
      final size = _androidViewportSize;
      if (size == null || size.isEmpty || !size.isFinite) return;
      final orientation = size.width > size.height
          ? Orientation.landscape
          : Orientation.portrait;
      if (_currentOrientation != orientation ||
          gFFI.canvasModel.androidViewport != size) {
        _currentOrientation = orientation;
        gFFI.dialogManager.resetMobileActionsOverlay(ffi: gFFI);
      }
      gFFI.canvasModel.androidViewport = size;
      gFFI.canvasModel.updateViewStyle();
    });
  }

  void onSoftKeyboardChanged(bool visible) {
    if (!mounted) return;
    if (isAndroid) {
      _keyboardChanging = true;
      _orientationTimer?.cancel();
      _keyboardLayoutTimer?.cancel();
      // Floating keyboards can signal visibility without reserving space.
      if (!visible || View.of(context).viewInsets.bottom == 0) {
        _restoreAndroidLayout();
      }
    }
    if (!visible) {
      if (isAndroid && _showEdit && !gFFI.chatModel.softKeyboardRequested.value) {
        _timer?.cancel();
        _showEdit = false;
        _mobileFocusNode.unfocus();
        _physicalFocusNode.requestFocus();
      }
      _enterImmersive();
      // [pi.version.isNotEmpty] -> check ready or not, avoid login without soft-keyboard
      if (gFFI.chatModel.chatWindowOverlayEntry == null &&
          gFFI.ffiModel.pi.version.isNotEmpty) {
        gFFI.invokeMethod("enable_soft_keyboard", false);
      }

      // Workaround for iOS: physical keyboard input fails after virtual keyboard is hidden
      // https://github.com/flutter/flutter/issues/39900
      // https://github.com/rustdesk/rustdesk/discussions/11843#discussioncomment-13499698 - Virtual keyboard issue
      if (isIOS) {
        _iosKeyboardWorkaroundTimer?.cancel();
        _iosKeyboardWorkaroundTimer = Timer(Duration(milliseconds: 100), () {
          if (!mounted || gFFI.chatModel.inputNode.hasFocus) return;
          _physicalFocusNode.unfocus();
          _iosKeyboardWorkaroundTimer = Timer(Duration(milliseconds: 50), () {
            if (!mounted || gFFI.chatModel.inputNode.hasFocus) return;
            _physicalFocusNode.requestFocus();
          });
        });
      }
    } else {
      _iosKeyboardWorkaroundTimer?.cancel();
      _iosKeyboardWorkaroundTimer = null;
      _timer?.cancel();
      _timer = Timer(kMobileDelaySoftKeyboardFocus, () {
        if (!mounted || _showQwerty) return;
        if (!isAndroid) {
          SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
              overlays: SystemUiOverlay.values);
        } else {
          _enterImmersive();
        }
        if (isAndroid && (!_showEdit || !_canType ||
            gFFI.chatModel.softKeyboardRequested.value)) return;
        _mobileFocusNode.requestFocus();
      });
    }
    // update for Scaffold
    setState(() {});
  }

  void _handleIOSSoftKeyboardInput(String newValue) {
    var oldValue = _value;
    _value = newValue;
    var i = newValue.length - 1;
    for (; i >= 0 && newValue[i] != '1'; --i) {}
    var j = oldValue.length - 1;
    for (; j >= 0 && oldValue[j] != '1'; --j) {}
    if (i < j) j = i;
    var subNewValue = newValue.substring(j + 1);
    var subOldValue = oldValue.substring(j + 1);

    // get common prefix of subNewValue and subOldValue
    var common = 0;
    for (;
        common < subOldValue.length &&
            common < subNewValue.length &&
            subNewValue[common] == subOldValue[common];
        ++common) {}

    // get newStr from subNewValue
    var newStr = "";
    if (subNewValue.length > common) {
      newStr = subNewValue.substring(common);
    }

    // Set the value to the old value and early return if is still composing. (1 && 2)
    // 1. The composing range is valid
    // 2. The new string is shorter than the composing range.
    if (_textController.value.isComposingRangeValid) {
      final composingLength = _textController.value.composing.end -
          _textController.value.composing.start;
      if (composingLength > newStr.length) {
        _value = oldValue;
        return;
      }
    }

    // Delete the different part in the old value.
    for (i = 0; i < subOldValue.length - common; ++i) {
      inputModel.inputKey('VK_BACK');
    }

    // Input the new string.
    if (newStr.length > 1) {
      bind.sessionInputString(sessionId: sessionId, value: newStr);
    } else {
      inputChar(newStr);
    }
  }

  void _handleNonIOSSoftKeyboardInput(String newValue) {
    var oldValue = _value;
    _value = newValue;
    if (oldValue.isNotEmpty &&
        newValue.isNotEmpty &&
        oldValue[0] == '1' &&
        newValue[0] != '1') {
      // clipboard
      oldValue = '';
    }
    // This length-only diff assumes the IME appends at the end. If an IME
    // leaves the caret inside paired punctuation, later insertions can replay
    // the closing symbol: "()" -> "(a)" sends ")" instead of "a". This is a
    // client text-diff issue, independent of the host keyboard layout.
    if (newValue.length == oldValue.length) {
      // ?
    } else if (newValue.length < oldValue.length) {
      final char = 'VK_BACK';
      inputModel.inputKey(char);
    } else {
      final content = newValue.substring(oldValue.length);
      if (content.length > 1) {
        if (oldValue != '' &&
            content.length == 2 &&
            (content == '""' ||
                content == '()' ||
                content == '[]' ||
                content == '<>' ||
                content == "{}" ||
                content == '”“' ||
                content == '《》' ||
                content == '（）' ||
                content == '【】')) {
          // can not only input content[0], because when input ], [ are also auo insert, which cause ] never be input
          inputModel.inputString(content);
          _openKeyboardUnlocked();
          return;
        }
        inputModel.inputString(content);
      } else {
        inputChar(content);
      }
    }
  }

  // handle mobile virtual keyboard
  void handleSoftKeyboardInput(String newValue) {
    if (!inputModel.keyboardInputAllowed ||
        (isAndroid && (!_showEdit || !_canType || _showQwerty ||
            gFFI.chatModel.softKeyboardRequested.value))) {
      return;
    }
    if (isIOS) {
      _handleIOSSoftKeyboardInput(newValue);
    } else {
      _handleNonIOSSoftKeyboardInput(newValue);
    }
  }

  void inputChar(String char) {
    if (!inputModel.keyboardInputAllowed) {
      return;
    }
    if (char == '\n') {
      char = 'VK_RETURN';
    } else if (char == ' ') {
      char = 'VK_SPACE';
    }
    inputModel.inputKey(char);
  }

  bool get _canType {
    final model = gFFI.ffiModel;
    return mounted && !gFFI.closed && model.keyboard && !model.viewOnly &&
        model.pi.isSet.isTrue && !model.waitForFirstImage.value;
  }

  void _onInputRightsChanged() {
    if (!mounted || (!_showEdit && !_showQwerty) || _canType) return;
    _timer?.cancel();
    if (_showEdit) {
      _mobileFocusNode.unfocus();
      gFFI.invokeMethod('enable_soft_keyboard', false);
    }
    setState(() {
      _showEdit = false;
      _showQwerty = false;
      _restoreActions = false;
    });
  }

  void _hideSystemKeyboard() {
    _timer?.cancel();
    setState(() => _showEdit = false);
    _mobileFocusNode.unfocus();
    _physicalFocusNode.requestFocus();
    gFFI.invokeMethod('enable_soft_keyboard', false);
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
  }

  void _openQwerty() {
    if (!_canType || !inputModel.keyboardInputAllowed ||
        gFFI.chatModel.softKeyboardRequested.value) return;
    _hideSystemKeyboard();
    gFFI.cursorModel.keyHelpToolsVisibilityChanged(null, false);
    final manager = gFFI.dialogManager;
    _restoreActions = gFFI.ffiModel.canNavigateAndroid &&
        manager.mobileActionsOverlayVisible.value;
    if (_restoreActions) manager.hideMobileActionsOverlay(store: false);
    // The input method can leave a modifier selected on the helper row.
    // Preserve the ones that are still physically pressed.
    final hardware = HardwareKeyboard.instance;
    inputModel.ctrl = hardware.isControlPressed;
    inputModel.alt = hardware.isAltPressed;
    inputModel.shift = hardware.isShiftPressed;
    inputModel.command = hardware.isMetaPressed;
    setState(() => _showQwerty = true);
  }

  void _closeQwerty({bool openSystem = false}) {
    if (!mounted || !_showQwerty) return;
    setState(() => _showQwerty = false);
    if (_restoreActions && _canType && gFFI.ffiModel.canNavigateAndroid) {
      gFFI.dialogManager.showMobileActionsOverlay(ffi: gFFI);
    }
    _restoreActions = false;
    if (openSystem && _canType) openKeyboard();
  }

  void _sendPanelKey(RemoteKeyStroke stroke) {
    if (!_showQwerty) return;
    _sendRemoteKeyStroke(stroke);
  }

  void _sendRemoteKeyStroke(RemoteKeyStroke stroke) {
    if (!_canType || !inputModel.keyboardInputAllowed ||
        gFFI.chatModel.softKeyboardRequested.value ||
        ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    inputModel.inputPanelKey(stroke.name, alt: stroke.alt, ctrl: stroke.ctrl,
        shift: stroke.shift, command: stroke.command);
  }

  void _sendQuickShortcut(RemoteKeyStroke stroke, String label) {
    if (!_canType || !inputModel.keyboardInputAllowed ||
        gFFI.chatModel.softKeyboardRequested.value ||
        ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    _sendRemoteKeyStroke(stroke);
    showToast(label);
  }

  void openKeyboard() {
    if (isAndroid && !_canType) return;
    final allowWaylandKeyboard =
        mainGetPeerBoolOptionSync(widget.id, kPeerOptionAllowWaylandKeyboard);
    if (shouldShowWaylandKeyboardPrompt(
      connectionId: sessionId.toString(),
      isWaylandPeer: _shouldGateKeyboardForWayland(),
      allowWaylandKeyboardRemembered: allowWaylandKeyboard,
    )) {
      inputModel.keyboardInputAllowed = false;
      showWaylandKeyboardInputWarningDialog(
        id: widget.id,
        connectionId: sessionId.toString(),
        ffi: gFFI,
        onEnable: () async {
          _openKeyboardUnlocked();
        },
      );
      return;
    }
    _openKeyboardUnlocked();
  }

  void _openKeyboardUnlocked() {
    if (!mounted || (isAndroid && (!_canType || _showQwerty ||
        gFFI.chatModel.softKeyboardRequested.value))) return;
    inputModel.keyboardInputAllowed = true;
    gFFI.invokeMethod("enable_soft_keyboard", true);
    // destroy first, so that our _value trick can work
    _value = initText;
    _textController.text = _value;
    setState(() => _showEdit = false);
    _timer?.cancel();
    _timer = Timer(kMobileDelaySoftKeyboard, () {
      // show now, and sleep a while to requestFocus to
      // make sure edit ready, so that keyboard won't show/hide/show/hide happen
      if (!mounted || (isAndroid && (!_canType || _showQwerty ||
          !inputModel.keyboardInputAllowed || gFFI.chatModel.softKeyboardRequested.value))) return;
      setState(() => _showEdit = true);
      _timer?.cancel();
      _timer = Timer(kMobileDelaySoftKeyboardFocus, () {
        if (!mounted || !_showEdit || _showQwerty || (isAndroid && (!_canType ||
            !inputModel.keyboardInputAllowed || gFFI.chatModel.softKeyboardRequested.value))) return;
        if (!isAndroid) {
          SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
              overlays: SystemUiOverlay.values);
        } else {
          _enterImmersive();
        }
        _mobileFocusNode.requestFocus();
      });
    });
  }

  Widget _bottomWidget() => _showGestureHelp
      ? getGestureHelp()
      : (_showBar && gFFI.ffiModel.pi.displays.isNotEmpty
          ? getBottomAppBar()
          : Offstage());

  @override
  Widget build(BuildContext context) {
    // A physical or floating IME can be active with zero bottom inset.
    final keyboardIsVisible =
        _showEdit && (isAndroid || keyboardVisibilityController.isVisible);
    final showAndroidEdgeHandle = isAndroid &&
        !_showBar &&
        !_showQwerty &&
        !keyboardIsVisible &&
        !_showGestureHelp;
    final showActionButton = !showAndroidEdgeHandle &&
        !_showQwerty &&
        !(isAndroid && keyboardIsVisible) &&
        (!_showBar || keyboardIsVisible || _showGestureHelp);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_showQwerty) {
          _closeQwerty();
          return;
        }
        if (isAndroid && _showEdit) {
          _hideSystemKeyboard();
          return;
        }
        if (isAndroid && _showGestureHelp) {
          setState(() => _showGestureHelp = false);
          return;
        }
        clientClose(sessionId, gFFI, peerId: widget.id);
      },
      child: Scaffold(
        backgroundColor: isAndroid ? ClientPalette.session : null,
        // workaround for https://github.com/rustdesk/rustdesk/issues/3131
        floatingActionButtonLocation: keyboardIsVisible
            ? FABLocation(FloatingActionButtonLocation.endFloat, 0, -35)
            : null,
        floatingActionButton: !showActionButton
            ? null
            : FloatingActionButton(
                tooltip: translate(keyboardIsVisible || _showGestureHelp
                    ? 'Close'
                    : 'Show Toolbar'),
                mini: !keyboardIsVisible,
                child: Icon(
                  (keyboardIsVisible || _showGestureHelp)
                      ? Icons.expand_more
                      : Icons.expand_less,
                  color: Colors.white,
                ),
                backgroundColor: MyTheme.accent,
                onPressed: () {
                  setState(() {
                    if (keyboardIsVisible) {
                      _showEdit = false;
                      gFFI.invokeMethod("enable_soft_keyboard", false);
                      _mobileFocusNode.unfocus();
                      _physicalFocusNode.requestFocus();
                    } else if (_showGestureHelp) {
                      _showGestureHelp = false;
                    } else {
                      _showBar = !_showBar;
                    }
                  });
                }),
        bottomNavigationBar: Obx(() => Stack(
              alignment: Alignment.bottomCenter,
              children: [
                gFFI.ffiModel.pi.isSet.isTrue &&
                        gFFI.ffiModel.waitForFirstImage.isTrue
                    ? emptyOverlay(MyTheme.canvasColor)
                    : () {
                        if (!_showQwerty) gFFI.ffiModel.tryShowAndroidActionsOverlay();
                        return Offstage();
                      }(),
                if (_showQwerty && _canType)
                  AndroidRemoteKeyboard(
                    onKey: _sendPanelKey,
                    onSystemKeyboard: () => _closeQwerty(openSystem: true),
                    onClose: _closeQwerty,
                    translate: translate,
                    mac: gFFI.ffiModel.pi.platform == kPeerPlatformMacOS,
                  )
                else if (!isAndroid)
                  _bottomWidget(),
                gFFI.ffiModel.pi.isSet.isFalse
                    ? emptyOverlay(MyTheme.canvasColor)
                    : Offstage(),
              ],
            )),
        body: Stack(fit: StackFit.expand, children: [
          Obx(
            // Keep the canvas mounted and rebuild its input field even when
            // the IME doesn't resize the window. Overlay.initialEntries alone
            // is only evaluated on the first build.
            () => getRawPointerAndKeyBody(Overlay.wrap(
                child: Builder(builder: (context) {
                  final isAndroidLandscape = isAndroid &&
                      MediaQuery.orientationOf(context) ==
                          Orientation.landscape;
                  return Container(
                    color: kColorCanvas,
                    child: isWebDesktop
                        ? getBodyForDesktopWithListener()
                        : SafeArea(
                            top: !isAndroidLandscape,
                            bottom: !isAndroid,
                            left: !isAndroidLandscape,
                            right: !isAndroidLandscape,
                            child: LayoutBuilder(builder: (ctx, bounds) {
                              final orientation =
                                  bounds.maxWidth > bounds.maxHeight
                                      ? Orientation.landscape
                                      : Orientation.portrait;
                              final viewport = bounds.biggest;
                              final stable = !isAndroid ||
                                  (View.of(ctx).viewInsets.bottom == 0 &&
                                      viewport.isFinite &&
                                      !viewport.isEmpty);
                              final resized = isAndroid &&
                                  stable &&
                                  !_keyboardChanging &&
                                  gFFI.canvasModel.androidViewport != viewport;
                              if (resized) {
                                gFFI.canvasModel.androidViewport = viewport;
                              }
                              if (stable &&
                                  !_keyboardChanging &&
                                  (_currentOrientation != orientation ||
                                      resized)) {
                                _currentOrientation = orientation;
                                _orientationTimer?.cancel();
                                _orientationTimer = Timer(
                                    const Duration(milliseconds: 200), () {
                                  if (!mounted || _keyboardChanging) return;
                                  gFFI.dialogManager
                                      .resetMobileActionsOverlay(ffi: gFFI);
                                  gFFI.canvasModel.updateViewStyle();
                                });
                              }
                              return Container(
                                key: isAndroid ? _androidViewportKey : null,
                                color: MyTheme.canvasColor,
                                child: withKeyHelpTools(
                                    inputModel.isPhysicalMouse.value
                                        ? getBodyForMobile()
                                        : RawTouchGestureDetectorRegion(
                                            child: getBodyForMobile(),
                                            ffi: gFFI,
                                          )),
                              );
                            }),
                          ),
                  );
                }),
            )),
          ),
          if (showAndroidEdgeHandle)
            AndroidEdgeToolbarHandle(
              onExpand: () => setState(() => _showBar = true),
            ),
          if (isAndroid && !_showQwerty && !_showEdit)
            Obx(() {
              if (gFFI.ffiModel.pi.isSet.isFalse ||
                  gFFI.ffiModel.waitForFirstImage.isTrue ||
                  gFFI.ffiModel.pi.displays.isEmpty) {
                return const SizedBox.shrink();
              }
              if (!_showGestureHelp && !_showBar) {
                return const SizedBox.shrink();
              }
              return Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: _bottomWidget(),
              );
            }),
          if (isAndroid && !_showGestureHelp && !keyboardIsVisible && !_showQwerty)
            ValueListenableBuilder<bool>(
              valueListenable: AndroidRemotePrefs.showSessionHud,
              builder: (context, showHud, _) {
                if (!showHud) return const SizedBox.shrink();
                return Obx(() {
                  final model = gFFI.ffiModel;
                  if (model.waitForFirstImage.isTrue || !model.pi.isSet.value) {
                    return const SizedBox.shrink();
                  }
                  final pad = MediaQuery.paddingOf(context);
                  return Positioned(
                    top: pad.top + 10,
                    left: pad.left + 10,
                    child: AndroidSessionHud(
                      ffi: gFFI,
                      peerId: widget.id,
                      connectedDuration: () => _connectedTime.elapsed,
                    ),
                  );
                });
              },
            ),
        ]),
      ),
    );
  }

  bool _handleLocalKeyEvent(KeyEvent event) => handleMobileLocalKeyEvent(event,
      remoteFocused: _physicalFocusNode.hasPrimaryFocus,
      inputModel: inputModel);

  Widget getRawPointerAndKeyBody(Widget child) {
    final ffiModel = Provider.of<FfiModel>(context);
    return RawPointerMouseRegion(
      cursor: ffiModel.keyboard ? SystemMouseCursors.none : MouseCursor.defer,
      inputModel: inputModel,
      // Disable RawKeyFocusScope before the connecting is established.
      // The "Delete" key on the soft keyboard may be grabbed when inputting the password dialog.
      child: gFFI.ffiModel.pi.isSet.isTrue
          ? RawKeyFocusScope(
              focusNode: _physicalFocusNode,
              inputModel: inputModel,
              child: child)
          : child,
    );
  }

  bool get _canChangeInputMode {
    final model = gFFI.ffiModel;
    return !model.viewOnly &&
        model.keyboard &&
        !model.isPeerAndroid &&
        bind.mainGetBuildinOption(key: kOptionHideToolbarKeyboardSettings) !=
            'Y';
  }

  void _chooseInputMode(bool touch) {
    final model = gFFI.ffiModel;
    if (!mounted ||
        (isAndroid && !_canChangeInputMode) ||
        model.touchMode == touch) return;
    if (touch) gFFI.inputModel.setRelativeMouseMode(false);
    model.toggleTouchMode();
    bind.mainSetLocalOption(
        key: kOptionTouchMode, value: model.touchMode ? 'Y' : 'N');
  }

  Widget getBottomAppBar() {
    final ffiModel = Provider.of<FfiModel>(context);
    if (isAndroid) {
      final input = !ffiModel.viewOnly && ffiModel.keyboard;
      final canQuickShortcut = input && !ffiModel.isPeerAndroid;
      final showDisplay =
          bind.mainGetBuildinOption(key: kOptionHideToolbarDisplaySettings) !=
              'Y';
      final isMacPeer = ffiModel.pi.platform == kPeerPlatformMacOS;
      final pi = ffiModel.pi;
      final privacy = PrivacyModeState.find(widget.id);
      final canSwitchDisplay = showDisplay &&
          pi.displays.length > 1 &&
          pi.currentDisplay != kAllDisplayValue &&
          (privacy.value.isEmpty ||
              allowDisplaySwitchInPrivacyMode(pi, privacy.value));
      final toolbar = AndroidSessionToolbar(
        touchMode: ffiModel.touchMode,
        orientation: _sessionOrientation,
        onOrientation: _chooseOrientation,
        onKeyboard: input ? openKeyboard : null,
        quickShortcutsOpen: _showQuickShortcuts && canQuickShortcut,
        onQuickShortcuts: canQuickShortcut
            ? () => setState(() => _showQuickShortcuts = !_showQuickShortcuts)
            : null,
        displayCount: pi.displays.length,
        currentDisplay: pi.currentDisplay,
        onSwitchDisplay: canSwitchDisplay
            ? () {
                if (pi.displays.length == 2) {
                  final next = pi.currentDisplay == 0 ? 1 : 0;
                  _switchToDisplay(next);
                } else {
                  unawaited(_chooseDisplay());
                }
              }
            : null,
        onLongPressSwitchDisplay:
            canSwitchDisplay ? () => unawaited(_chooseDisplay()) : null,
        onMode: _canChangeInputMode
            ? () => _chooseInputMode(!ffiModel.touchMode)
            : null,
        onMobileActions: input && ffiModel.isPeerAndroid
            ? () => gFFI.dialogManager.toggleMobileActionsOverlay(ffi: gFFI)
            : null,
        onDisplay: showDisplay
            ? () {
                setState(() => _showEdit = false);
                showActions(widget.id, display: true);
              }
            : null,
        onFit: !showDisplay
            ? null
            : () async {
                final current = sessionId;
                await bind.sessionSetViewStyle(
                    sessionId: current, value: kRemoteViewStyleAdaptive);
                if (!mounted || sessionId != current) return;
                final layout = _androidViewportSize;
                if (!_keyboardChanging &&
                    layout != null &&
                    !layout.isEmpty &&
                    layout.isFinite &&
                    View.of(context).viewInsets.bottom == 0) {
                  gFFI.canvasModel.androidViewport = layout;
                }
                await gFFI.canvasModel.updateViewStyle();
                if (mounted && sessionId == current) gFFI.canvasModel.reset();
              },
        onMore: () {
          setState(() => _showEdit = false);
          showActions(widget.id);
        },
        onHide: ffiModel.waitForFirstImage.isTrue
            ? null
            : () => setState(() => _showBar = false),
        onDisconnect: () => clientClose(sessionId, gFFI, peerId: widget.id),
      );
      if (!_showQuickShortcuts || !canQuickShortcut) return toolbar;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AndroidQuickShortcutStrip(
            mac: isMacPeer,
            onSend: _sendQuickShortcut,
            onEdit: () => showAndroidQuickShortcutEditor(
              context,
              mac: isMacPeer,
            ),
            onClose: () => setState(() => _showQuickShortcuts = false),
          ),
          toolbar,
        ],
      );
    }
    return BottomAppBar(
      elevation: 10,
      color: MyTheme.accent,
      child: Row(
        mainAxisSize: MainAxisSize.max,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Row(
              children: <Widget>[
                    IconButton(
                      color: Colors.white,
                      icon: Icon(Icons.clear),
                      onPressed: () {
                        clientClose(sessionId, gFFI);
                      },
                    ),
                    if (bind.mainGetBuildinOption(
                            key: kOptionHideToolbarDisplaySettings) !=
                        'Y')
                      IconButton(
                        color: Colors.white,
                        icon: Icon(Icons.tv),
                        onPressed: () {
                          setState(() => _showEdit = false);
                          showOptions(context, widget.id, gFFI.dialogManager);
                        },
                      )
                  ] +
                  (isWebDesktop || ffiModel.viewOnly || !ffiModel.keyboard
                      ? []
                      : gFFI.ffiModel.isPeerAndroid
                          ? [
                              IconButton(
                                  color: Colors.white,
                                  icon: Icon(Icons.keyboard),
                                  onPressed: openKeyboard),
                              IconButton(
                                color: Colors.white,
                                icon: const Icon(Icons.build),
                                onPressed: () => gFFI.dialogManager
                                    .toggleMobileActionsOverlay(ffi: gFFI),
                              )
                            ]
                          : [
                              IconButton(
                                  color: Colors.white,
                                  icon: Icon(Icons.keyboard),
                                  onPressed: openKeyboard),
                              if (bind.mainGetBuildinOption(
                                      key:
                                          kOptionHideToolbarKeyboardSettings) !=
                                  'Y')
                                IconButton(
                                  color: Colors.white,
                                  icon: Icon(gFFI.ffiModel.touchMode
                                      ? Icons.touch_app
                                      : Icons.mouse),
                                  onPressed: () => setState(() =>
                                      _showGestureHelp = !_showGestureHelp),
                                ),
                            ]) +
                  (isWeb
                      ? []
                      : <Widget>[
                          futureBuilder(
                              future: gFFI.invokeMethod(
                                  "get_value", "KEY_IS_SUPPORT_VOICE_CALL"),
                              hasData: (isSupportVoiceCall) => IconButton(
                                    color: Colors.white,
                                    icon: isAndroid && isSupportVoiceCall
                                        ? SvgPicture.asset('assets/chat.svg',
                                            colorFilter: ColorFilter.mode(
                                                Colors.white, BlendMode.srcIn))
                                        : Icon(Icons.message),
                                    onPressed: () =>
                                        isAndroid && isSupportVoiceCall
                                            ? showChatOptions(widget.id)
                                            : onPressedTextChat(widget.id),
                                  ))
                        ]) +
                  [
                    IconButton(
                      color: Colors.white,
                      icon: Icon(Icons.more_vert),
                      onPressed: () {
                        setState(() => _showEdit = false);
                        showActions(widget.id);
                      },
                    ),
                  ]),
          Obx(() => IconButton(
                color: Colors.white,
                icon: Icon(Icons.expand_more),
                onPressed: gFFI.ffiModel.waitForFirstImage.isTrue
                    ? null
                    : () {
                        setState(() => _showBar = !_showBar);
                      },
              )),
        ],
      ),
    );
  }

  bool get showCursorPaint =>
      !gFFI.ffiModel.isPeerAndroid &&
      !gFFI.canvasModel.cursorEmbedded &&
      !gFFI.inputModel.relativeMouseMode.value;

  // The key bar sits above the canvas, outside its gesture region: a touch on the bar must not
  // also reach the canvas recognizers, which would send it to the remote as a mouse event.
  // The cursor and the touch-mode virtual mouse stay above the bar, as they were inside the canvas
  // stack. The mouse-mode virtual mouse stays inside the region: see getBodyForMobile.
  Widget withKeyHelpTools(Widget body) => Stack(children: [
        Positioned.fill(child: body),
        Obx(() {
          final chatKeyboardRequested =
              gFFI.chatModel.softKeyboardRequested.value;
          if (_showQwerty) return const SizedBox.shrink();
          final active = isAndroid && _showEdit && !chatKeyboardRequested;
          return KeyHelpTools(
              onQwerty: active ? _openQwerty : null,
              onHide: active ? _hideSystemKeyboard : null,
              keyboardIsVisible: isAndroid
                  ? active
                  : keyboardVisibilityController.isVisible &&
                      (_showEdit || chatKeyboardRequested),
              showGestureHelp: _showGestureHelp);
        }),
        if (showCursorPaint) CursorPaint(widget.id),
        if (gFFI.ffiModel.touchMode)
          FloatingMouse(
            ffi: gFFI,
          ),
      ]);

  Widget getBodyForMobile() {
    return Container(
        color: MyTheme.canvasColor,
        child: Stack(children: () {
          final paints = [
            ImagePaint(ffiModel: gFFI.ffiModel),
            Positioned(
              top: 10,
              right: 10,
              child: QualityMonitor(gFFI.qualityMonitorModel),
            ),
            SizedBox(
              width: 0,
              height: 0,
              child: !_showEdit
                  ? Container()
                  : TextFormField(
                      textInputAction: TextInputAction.newline,
                      autocorrect: false,
                      // Flutter 3.16.9 Android.
                      // `enableSuggestions` causes secure keyboard to be shown.
                      // https://github.com/flutter/flutter/issues/139143
                      // https://github.com/flutter/flutter/issues/146540
                      // enableSuggestions: false,
                      autofocus: true,
                      focusNode: _mobileFocusNode,
                      maxLines: null,
                      controller: _textController,
                      // trick way to make backspace work always
                      keyboardType: TextInputType.multiline,
                      // `onChanged` may be called depending on the input method if this widget is wrapped in
                      // `Focus(onKeyEvent: ..., child: ...)`
                      // For `Backspace` button in the soft keyboard:
                      // en/fr input method:
                      //      1. The button will not trigger `onKeyEvent` if the text field is not empty.
                      //      2. The button will trigger `onKeyEvent` if the text field is empty.
                      // ko/zh/ja input method: the button will trigger `onKeyEvent`
                      //                     and the event will not popup if `KeyEventResult.handled` is returned.
                      onChanged: handleSoftKeyboardInput,
                    ).workaroundFreezeLinuxMint(),
            ),
          ];
          // Holding a virtual button while another finger drags needs both pointers in the canvas
          // recognizers (isSpecialHoldDragActive), so these stay inside the gesture region.
          if (!gFFI.ffiModel.touchMode) {
            paints.add(FloatingMouseWidgets(
              ffi: gFFI,
            ));
          }
          return paints;
        }()));
  }

  Widget getBodyForDesktopWithListener() {
    final ffiModel = Provider.of<FfiModel>(context);
    var paints = <Widget>[ImagePaint(ffiModel: ffiModel)];
    if (showCursorPaint) {
      final cursor = bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'show-remote-cursor');
      if (ffiModel.keyboard || cursor) {
        paints.add(CursorPaint(widget.id));
      }
    }
    return Container(
        color: MyTheme.canvasColor, child: Stack(children: paints));
  }

  List<TTextMenu> _getMobileActionMenus() {
    if (gFFI.ffiModel.pi.platform != kPeerPlatformAndroid ||
        !gFFI.ffiModel.keyboard) {
      return [];
    }
    final enabled = versionCmp(gFFI.ffiModel.pi.version, '1.2.7') >= 0;
    if (!enabled) return [];
    return [
      TTextMenu(
        child: Text(translate('Back')),
        onPressed: () => gFFI.inputModel.onMobileBack(),
      ),
      TTextMenu(
        child: Text(translate('Home')),
        onPressed: () => gFFI.inputModel.onMobileHome(),
      ),
      TTextMenu(
        child: Text(translate('Apps')),
        onPressed: () => gFFI.inputModel.onMobileApps(),
      ),
      TTextMenu(
        child: Text(translate('Volume up')),
        onPressed: () => gFFI.inputModel.onMobileVolumeUp(),
      ),
      TTextMenu(
        child: Text(translate('Volume down')),
        onPressed: () => gFFI.inputModel.onMobileVolumeDown(),
      ),
      TTextMenu(
        child: Text(translate('Power')),
        onPressed: () => gFFI.inputModel.onMobilePower(),
      ),
    ];
  }

  Future<bool> _requestOrientation(SessionOrientation mode) async {
    try {
      return await gFFI.invokeMethod('set_session_orientation', mode.name);
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> _setOrientation(SessionOrientation mode) async {
    final request = ++_orientationRequest;
    _orientationCheck?.cancel();
    if (mode != _sessionOrientation) {
      setState(() => _sessionOrientation = mode);
    }
    final accepted = await _requestOrientation(mode);
    if (!mounted || request != _orientationRequest) return;

    void unavailable() {
      setState(() => _sessionOrientation = SessionOrientation.system);
      unawaited(_requestOrientation(SessionOrientation.system));
      showToast(translate('Screen rotation is unavailable in this window'));
    }

    if (!accepted) {
      unavailable();
    } else if (mode != SessionOrientation.system) {
      // Multi-window requests are rejected by the Activity. On phones, a
      // delayed Flutter frame must never undo a successful rotation.
      final display = View.of(context).display;
      if (display.size.shortestSide / display.devicePixelRatio < 600) return;

      // Large displays may silently ignore the request. Wait for layout and
      // check the actual window, including any space occupied by the IME.
      _orientationCheck = Timer(const Duration(milliseconds: 1600), () async {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || request != _orientationRequest) return;
        final size = View.of(context).physicalSize;
        if (size.isEmpty) return;
        final horizontal = size.width > size.height;
        if (horizontal != (mode == SessionOrientation.landscape)) unavailable();
      });
    }
  }

  Future<void> _chooseOrientation() async {
    final mode = await _showToolbarPopup(
        () => showSessionOrientationSheet(context, _sessionOrientation));
    if (mounted && !gFFI.closed && mode != null) {
      await _setOrientation(mode);
    }
  }

  void _switchToDisplay(int index) {
    final pi = gFFI.ffiModel.pi;
    if (index < 0 || index >= pi.displays.length || index == pi.currentDisplay) {
      return;
    }
    final privacy = PrivacyModeState.find(widget.id);
    if (privacy.value.isNotEmpty &&
        !allowDisplaySwitchInPrivacyMode(pi, privacy.value)) {
      return;
    }
    openMonitorInTheSameTab(index, gFFI, pi);
    showToast('${translate('Display')} ${index + 1}/${pi.displays.length}');
  }

  Future<void> _chooseDisplay() async {
    final pi = gFFI.ffiModel.pi;
    if (pi.displays.length <= 1) return;
    final picked = await _showToolbarPopup(
      () => showAndroidDisplayPicker(
        context,
        pi: pi,
        currentDisplay: pi.currentDisplay,
      ),
    );
    if (mounted && !gFFI.closed && picked != null) {
      _switchToDisplay(picked);
    }
  }

  Future<int?> _showToolbarMenu(List<PopupMenuEntry<int>> items) =>
      _showToolbarPopup(() {
        final height = MediaQuery.sizeOf(context).height;
        return showMenu<int>(
          context: context,
          position: RelativeRect.fromLTRB(120, height, 120, height),
          items: items,
          elevation: 8,
        );
      });

  Future<T?> _showToolbarPopup<T>(Future<T?> Function() open) async {
    final manager = gFFI.dialogManager;
    final model = gFFI.ffiModel;
    // The draggable Android navigation buttons live above popup routes.
    // Keep taps on a menu from reaching Home/Back on the remote phone.
    final restore = isAndroid &&
        model.isPeerAndroid &&
        model.keyboard &&
        !model.viewOnly &&
        manager.mobileActionsOverlayVisible.value;
    if (restore) manager.hideMobileActionsOverlay(store: false);
    try {
      return await open();
    } finally {
      if (restore &&
          mounted &&
          !gFFI.closed &&
          model.keyboard &&
          !model.viewOnly) {
        manager.showMobileActionsOverlay(ffi: gFFI);
      }
    }
  }

  void showActions(String id, {bool display = false}) async {
    final mobileActionMenus = _getMobileActionMenus();
    if (isAndroid) {
      final action = await _showToolbarPopup(() => showAndroidSessionActions(
        context,
        id: id,
        ffi: gFFI,
        mobileActions: mobileActionMenus,
        onChat: () => onPressedTextChat(id),
        startOnDisplay: display,
        onTouchModeChange: _canChangeInputMode ? _chooseInputMode : null,
        extraDisplay: () => [
          getResolutionMenu(gFFI, id),
          getVirtualDisplayMenu(gFFI, id),
        ].whereType<TTextMenu>().toList(),
      ));
      if (mounted && !gFFI.closed) action?.call();
      return;
    }

    final menus = toolbarControls(context, id, gFFI);
    final all = [...mobileActionMenus, ...menus];
    if (all.isEmpty) return;
    final more = <PopupMenuEntry<int>>[
      for (var i = 0; i < all.length; i++) ...[
        if (i > 0 && i == mobileActionMenus.length) const PopupMenuDivider(),
        PopupMenuItem<int>(value: i, child: all[i].getChild()),
      ],
    ];
    final index = await _showToolbarMenu(more);
    if (mounted && index != null && index >= 0 && index < all.length) {
      all[index].onPressed?.call();
    }
  }

  void _registerMobileChatShortcut() {
    if (!isMobile) return;
    gFFI.shortcutModel.register(kShortcutActionToggleChat,
        () => onPressedTextChat(widget.id, requestSoftKeyboard: false));
  }

  onPressedTextChat(String id, {bool requestSoftKeyboard = true}) {
    if (gFFI.chatModel.chatWindowOverlayEntry == null) {
      setState(() => _showEdit = false);
    }
    gFFI.chatModel.changeCurrentKey(MessageKey(id, ChatModel.clientModeID));
    gFFI.chatModel.toggleChatOverlay(requestSoftKeyboard: requestSoftKeyboard);
  }

  showChatOptions(String id) async {
    onPressVoiceCall() => bind.sessionRequestVoiceCall(sessionId: sessionId);
    onPressEndVoiceCall() => bind.sessionCloseVoiceCall(sessionId: sessionId);

    makeTextMenu(String label, Widget icon, VoidCallback onPressed,
            {TextStyle? labelStyle}) =>
        TTextMenu(
          child: Text(translate(label), style: labelStyle),
          trailingIcon: Transform.scale(
            scale: (isDesktop || isWebDesktop) ? 0.8 : 1,
            child: IgnorePointer(
              child: IconButton(
                onPressed: null,
                icon: icon,
              ),
            ),
          ),
          onPressed: onPressed,
        );

    final isInVoice = [
      VoiceCallStatus.waitingForResponse,
      VoiceCallStatus.connected
    ].contains(gFFI.chatModel.voiceCallStatus.value);
    if (!isInVoice &&
        bind.mainGetBuildinOption(key: kOptionHideToolbarVoiceCall) == 'Y') {
      onPressedTextChat(id);
      return;
    }
    final menus = [
      makeTextMenu('Text chat', Icon(Icons.message, color: MyTheme.accent),
          () => onPressedTextChat(widget.id)),
      isInVoice
          ? makeTextMenu(
              'End voice call',
              SvgPicture.asset(
                'assets/call_wait.svg',
                colorFilter:
                    ColorFilter.mode(Colors.redAccent, BlendMode.srcIn),
              ),
              onPressEndVoiceCall,
              labelStyle: TextStyle(color: Colors.redAccent))
          : makeTextMenu(
              'Voice call',
              SvgPicture.asset(
                'assets/call_wait.svg',
                colorFilter: ColorFilter.mode(MyTheme.accent, BlendMode.srcIn),
              ),
              onPressVoiceCall),
    ];

    final menuItems = menus
        .asMap()
        .entries
        .map((e) => PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
        .toList();
    Future.delayed(Duration.zero, () async {
      if (!mounted) return;
      final index = await _showToolbarMenu(menuItems);
      if (mounted && index != null && index < menus.length) {
        menus[index].onPressed?.call();
      }
    });
  }

  /// aka changeTouchMode
  BottomAppBar getGestureHelp() {
    return BottomAppBar(
        child: SingleChildScrollView(
            primary: false,
            padding: EdgeInsets.symmetric(vertical: 10),
            child: GestureHelp(
              touchMode: gFFI.ffiModel.touchMode,
              onTouchModeChange: _chooseInputMode,
              virtualMouseMode: gFFI.ffiModel.virtualMouseMode,
              inputModel: gFFI.inputModel,
            )));
  }

  // * Currently mobile does not enable map mode
  // void changePhysicalKeyboardInputMode() async {
  //   var current = await bind.sessionGetKeyboardMode(id: widget.id) ?? "legacy";
  //   gFFI.dialogManager.show((setState, close) {
  //     void setMode(String? v) async {
  //       await bind.sessionSetKeyboardMode(id: widget.id, value: v ?? "");
  //       setState(() => current = v ?? '');
  //       Future.delayed(Duration(milliseconds: 300), close);
  //     }
  //
  //     return CustomAlertDialog(
  //         title: Text(translate('Physical Keyboard Input Mode')),
  //         content: Column(mainAxisSize: MainAxisSize.min, children: [
  //           getRadio('Legacy mode', 'legacy', current, setMode),
  //           getRadio('Map mode', 'map', current, setMode),
  //         ]));
  //   }, clickMaskDismiss: true);
  // }
}

class KeyHelpTools extends StatefulWidget {
  final bool keyboardIsVisible;
  final bool showGestureHelp;
  final VoidCallback? onQwerty;
  final VoidCallback? onHide;

  /// need to show by external request, etc [keyboardIsVisible] or [changeTouchMode]
  bool get requestShow => keyboardIsVisible || showGestureHelp;

  KeyHelpTools(
      {required this.keyboardIsVisible,
      required this.showGestureHelp,
      this.onQwerty,
      this.onHide});

  @override
  State<KeyHelpTools> createState() => _KeyHelpToolsState();
}

class _KeyHelpToolsState extends State<KeyHelpTools> {
  static const Duration _handleIdleDuration = Duration(seconds: 3);
  bool _more = !isAndroid;
  var _fn = false;
  var _pin = false;
  bool _expanded = false;
  double _handleYFraction = 0.5;
  bool _handleDimmed = false;
  Timer? _dimTimer;
  final _keyboardVisibilityController = KeyboardVisibilityController();
  final _key = GlobalKey();
  Timer? _boundsTimer;

  @override
  void initState() {
    super.initState();
    if (isAndroid) {
      AndroidRemotePrefs.ensureLoaded();
      AndroidRemotePrefs.edgeHandleAutoDim.addListener(_onAutoDimChanged);
      _scheduleHandleDim();
    }
  }

  @override
  void didUpdateWidget(covariant KeyHelpTools oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!isAndroid) return;
    if (!widget.requestShow && oldWidget.requestShow && !_pin) {
      _expanded = false;
      _fn = false;
      _more = false;
    } else if (widget.requestShow && !oldWidget.requestShow) {
      _wakeHandle();
    }
  }

  @override
  void dispose() {
    _boundsTimer?.cancel();
    _dimTimer?.cancel();
    if (isAndroid) {
      AndroidRemotePrefs.edgeHandleAutoDim.removeListener(_onAutoDimChanged);
    }
    super.dispose();
  }

  void _onAutoDimChanged() {
    if (!mounted) return;
    if (!AndroidRemotePrefs.edgeHandleAutoDim.value) {
      _dimTimer?.cancel();
      if (_handleDimmed) setState(() => _handleDimmed = false);
    } else {
      _scheduleHandleDim();
    }
  }

  void _scheduleHandleDim() {
    _dimTimer?.cancel();
    if (!isAndroid || !AndroidRemotePrefs.edgeHandleAutoDim.value) return;
    _dimTimer = Timer(_handleIdleDuration, () {
      if (mounted &&
          AndroidRemotePrefs.edgeHandleAutoDim.value &&
          !_expanded) {
        setState(() => _handleDimmed = true);
      }
    });
  }

  void _wakeHandle() {
    if (_handleDimmed) setState(() => _handleDimmed = false);
    _scheduleHandleDim();
  }

  bool get _androidInputReady =>
      inputModel.keyboardInputAllowed &&
      inputModel.keyboardPerm &&
      !inputModel.isViewOnly;

  InputModel get inputModel => gFFI.inputModel;

  Widget wrap(String text, void Function() onPressed,
      {bool? active, IconData? icon}) {
    return TextButton(
        style: TextButton.styleFrom(
          minimumSize: isAndroid ? const Size(44, 44) : Size.zero,
          padding: EdgeInsets.symmetric(vertical: 10, horizontal: 9.75),
          //adds padding inside the button
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          //limits the touch area to the button area
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(5.0),
          ),
          backgroundColor: active == true ? MyTheme.accent80 : null,
        ),
        child: icon != null
            ? Icon(icon, size: 14, color: Colors.white)
            : Text(translate(text),
                style: TextStyle(color: Colors.white, fontSize: 11)),
        onPressed: () {
          if (isAndroid && !_androidInputReady) return;
          onPressed();
        });
  }

  void _sendAndroidDrawerKey(VoidCallback action, {bool autoCollapse = true}) {
    if (!_androidInputReady) return;
    action();
    if (autoCollapse && !_pin && mounted) {
      setState(() {
        _expanded = false;
        _fn = false;
      });
      _scheduleHandleDim();
    }
  }

  Widget _androidDrawerKey(
    String label,
    VoidCallback onTap, {
    bool active = false,
    bool accent = false,
    bool danger = false,
    IconData? icon,
  }) {
    final bg = active
        ? MyTheme.accent
        : danger
            ? const Color(0x38EF4444)
            : accent
                ? const Color(0x333B82F6)
                : const Color(0x18FFFFFF);
    final fg = active
        ? Colors.white
        : danger
            ? const Color(0xFFFCA5A5)
            : accent
                ? const Color(0xFF9FC5FF)
                : Colors.white;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: onTap,
        child: Container(
          height: 30,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: icon != null
              ? Icon(icon, size: 16, color: fg)
              : FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: TextStyle(
                      color: fg,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _androidGridRow(List<Widget> children) => Row(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(width: 5),
            Expanded(child: children[i]),
          ],
        ],
      );

  Widget _androidFloatingHelper(bool isMac, bool isWin, bool isLinux) {
    final modBadges = <String>[
      if (inputModel.ctrl) 'C',
      if (inputModel.alt) 'A',
      if (inputModel.shift) 'S',
      if (inputModel.command) (isMac ? '⌘' : 'W'),
    ];
    final hasMod = modBadges.isNotEmpty;
    const double handleWidth = 18;
    const double handleHeight = 58;

    return LayoutBuilder(builder: (context, bounds) {
      final usable =
          (bounds.maxHeight - handleHeight).clamp(0.0, double.infinity);
      final top = usable * _handleYFraction;

      if (!_expanded) {
        return SizedBox.expand(
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: top,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 260),
                  opacity: (!hasMod && _handleDimmed) ? 0.30 : 0.94,
                  child: Tooltip(
                    message: translate('Keyboard'),
                    child: GestureDetector(
                      onTap: () {
                        _dimTimer?.cancel();
                        setState(() {
                          _handleDimmed = false;
                          _expanded = true;
                        });
                      },
                      onVerticalDragStart: (_) => _wakeHandle(),
                      onVerticalDragUpdate: (details) {
                        if (usable <= 0) return;
                        setState(() {
                          _handleYFraction = ((top + details.delta.dy) / usable)
                              .clamp(0.12, 0.88);
                        });
                      },
                      onVerticalDragEnd: (_) => _scheduleHandleDim(),
                      child: Container(
                        key: _key,
                        width: handleWidth,
                        height: handleHeight,
                        decoration: BoxDecoration(
                          color: hasMod
                              ? MyTheme.accent
                              : ClientPalette.sessionBar.withOpacity(0.88),
                          borderRadius: const BorderRadius.horizontal(
                            right: Radius.circular(9),
                          ),
                          border: Border(
                            right: BorderSide(
                                color: hasMod
                                    ? const Color(0x999FC5FF)
                                    : const Color(0x45FFFFFF)),
                            top: BorderSide(
                                color: hasMod
                                    ? const Color(0x999FC5FF)
                                    : const Color(0x45FFFFFF)),
                            bottom: BorderSide(
                                color: hasMod
                                    ? const Color(0x999FC5FF)
                                    : const Color(0x45FFFFFF)),
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x55000000),
                              blurRadius: 8,
                              offset: Offset(2, 2),
                            ),
                          ],
                        ),
                        alignment: Alignment.center,
                        child: hasMod
                            ? Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  for (final ch in modBadges)
                                    Text(
                                      ch,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w700,
                                        height: 1.05,
                                      ),
                                    ),
                                ],
                              )
                            : const Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.keyboard_outlined,
                                      size: 12, color: Color(0xFF9FC5FF)),
                                  SizedBox(height: 2),
                                  Icon(Icons.chevron_right_rounded,
                                      size: 13, color: Colors.white),
                                ],
                              ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      }

      final drawerWidth =
          math.min(232.0, math.max(180.0, bounds.maxWidth - 16.0));
      final alignY = (_handleYFraction * 2 - 1).clamp(-0.85, 0.85).toDouble();
      final metaLabel = isMac ? 'Cmd' : 'Win';

      Widget headerIcon(IconData icon, String tip, VoidCallback onTap,
          {bool active = false}) {
        return Tooltip(
          message: tip,
          child: Material(
            color: active ? MyTheme.accent : const Color(0x18FFFFFF),
            borderRadius: BorderRadius.circular(7),
            child: InkWell(
              borderRadius: BorderRadius.circular(7),
              onTap: onTap,
              child: SizedBox(
                width: 28,
                height: 26,
                child: Icon(icon, size: 15, color: Colors.white),
              ),
            ),
          ),
        );
      }

      return SizedBox.expand(
        child: Align(
          alignment: Alignment(-1, alignY),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: drawerWidth,
              maxHeight: math.max(120.0, bounds.maxHeight - 16.0),
            ),
            child: Material(
              key: _key,
              color: ClientPalette.sessionBar.withOpacity(0.94),
              elevation: 8,
              shadowColor: const Color(0x88000000),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(13),
                side: const BorderSide(color: Color(0x40FFFFFF)),
              ),
              clipBehavior: Clip.antiAlias,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        if (widget.onQwerty != null)
                          Expanded(
                            child: _androidDrawerKey(
                              translate('26 keys'),
                              () {
                                setState(() {
                                  _expanded = false;
                                  _fn = false;
                                });
                                widget.onQwerty?.call();
                              },
                              accent: true,
                            ),
                          )
                        else
                          const Spacer(),
                        const SizedBox(width: 6),
                        headerIcon(
                          Icons.push_pin_rounded,
                          'Pin',
                          () => setState(() => _pin = !_pin),
                          active: _pin,
                        ),
                        const SizedBox(width: 5),
                        headerIcon(
                          Icons.close_rounded,
                          translate('Close'),
                          () {
                            setState(() {
                              _expanded = false;
                              _fn = false;
                            });
                            _scheduleHandleDim();
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    _androidGridRow([
                      _androidDrawerKey(
                        'Ctrl',
                        () => _sendAndroidDrawerKey(
                          () => setState(
                              () => inputModel.ctrl = !inputModel.ctrl),
                          autoCollapse: false,
                        ),
                        active: inputModel.ctrl,
                      ),
                      _androidDrawerKey(
                        'Alt',
                        () => _sendAndroidDrawerKey(
                          () =>
                              setState(() => inputModel.alt = !inputModel.alt),
                          autoCollapse: false,
                        ),
                        active: inputModel.alt,
                      ),
                      _androidDrawerKey(
                        'Shift',
                        () => _sendAndroidDrawerKey(
                          () => setState(
                              () => inputModel.shift = !inputModel.shift),
                          autoCollapse: false,
                        ),
                        active: inputModel.shift,
                      ),
                      _androidDrawerKey(
                        metaLabel,
                        () => _sendAndroidDrawerKey(
                          () => setState(
                              () => inputModel.command = !inputModel.command),
                          autoCollapse: false,
                        ),
                        active: inputModel.command,
                      ),
                    ]),
                    const SizedBox(height: 6),
                    if (!_fn) ...[
                      _androidGridRow([
                        _androidDrawerKey(
                          'Esc',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_ESCAPE')),
                        ),
                        _androidDrawerKey(
                          'Tab',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_TAB')),
                        ),
                        _androidDrawerKey(
                          'Del',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_DELETE')),
                        ),
                        _androidDrawerKey(
                          'Enter',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_ENTER')),
                        ),
                      ]),
                      const SizedBox(height: 5),
                      _androidGridRow([
                        _androidDrawerKey(
                          '←',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_LEFT'),
                              autoCollapse: false),
                          icon: Icons.keyboard_arrow_left_rounded,
                        ),
                        _androidDrawerKey(
                          '↑',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_UP'),
                              autoCollapse: false),
                          icon: Icons.keyboard_arrow_up_rounded,
                        ),
                        _androidDrawerKey(
                          '↓',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_DOWN'),
                              autoCollapse: false),
                          icon: Icons.keyboard_arrow_down_rounded,
                        ),
                        _androidDrawerKey(
                          '→',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_RIGHT'),
                              autoCollapse: false),
                          icon: Icons.keyboard_arrow_right_rounded,
                        ),
                      ]),
                      const SizedBox(height: 5),
                      _androidGridRow([
                        _androidDrawerKey(
                          isMac ? 'Cmd+C' : 'Ctrl+C',
                          () => _sendAndroidDrawerKey(
                              () => sendPrompt(isMac, 'VK_C')),
                        ),
                        _androidDrawerKey(
                          isMac ? 'Cmd+V' : 'Ctrl+V',
                          () => _sendAndroidDrawerKey(
                              () => sendPrompt(isMac, 'VK_V')),
                        ),
                        _androidDrawerKey(
                          'Fn',
                          () => setState(() => _fn = true),
                          accent: true,
                        ),
                        if (widget.onHide != null)
                          _androidDrawerKey(
                            translate('Hide keyboard'),
                            () {
                              setState(() {
                                _expanded = false;
                                _fn = false;
                              });
                              widget.onHide?.call();
                            },
                            danger: true,
                            icon: Icons.keyboard_hide_rounded,
                          )
                        else
                          _androidDrawerKey(
                            isMac ? 'Cmd+S' : 'Ctrl+S',
                            () => _sendAndroidDrawerKey(
                                () => sendPrompt(isMac, 'VK_S')),
                          ),
                      ]),
                    ] else ...[
                      for (var row = 0; row < 3; row++) ...[
                        if (row > 0) const SizedBox(height: 5),
                        _androidGridRow([
                          for (var col = 1; col <= 4; col++)
                            _androidDrawerKey(
                              'F${row * 4 + col}',
                              () => _sendAndroidDrawerKey(() => inputModel
                                  .inputKey('VK_F${row * 4 + col}')),
                            ),
                        ]),
                      ],
                      const SizedBox(height: 5),
                      _androidGridRow([
                        _androidDrawerKey(
                          'Home',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_HOME')),
                        ),
                        _androidDrawerKey(
                          'End',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_END')),
                        ),
                        _androidDrawerKey(
                          'PgUp',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_PRIOR')),
                        ),
                        _androidDrawerKey(
                          'PgDn',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_NEXT')),
                        ),
                      ]),
                      const SizedBox(height: 5),
                      _androidGridRow([
                        _androidDrawerKey(
                          'Ins',
                          () => _sendAndroidDrawerKey(
                              () => inputModel.inputKey('VK_INSERT')),
                        ),
                        _androidDrawerKey(
                          (isWin || isLinux) ? 'PrtScr' : 'Menu',
                          () => _sendAndroidDrawerKey(() => inputModel.inputKey(
                              (isWin || isLinux) ? 'VK_SNAPSHOT' : 'Apps')),
                        ),
                        _androidDrawerKey(
                          isMac ? 'Cmd+S' : 'Ctrl+S',
                          () => _sendAndroidDrawerKey(
                              () => sendPrompt(isMac, 'VK_S')),
                        ),
                        _androidDrawerKey(
                          translate('Back'),
                          () => setState(() => _fn = false),
                          accent: true,
                        ),
                      ]),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      );
    });
  }

  _updateRect() {
    RenderObject? renderObject = _key.currentContext?.findRenderObject();
    if (renderObject == null) {
      return;
    }
    if (renderObject is RenderBox) {
      final size = renderObject.size;
      Offset pos = renderObject.localToGlobal(Offset.zero);
      gFFI.cursorModel.keyHelpToolsVisibilityChanged(
          Rect.fromLTWH(pos.dx, pos.dy, size.width, size.height),
          widget.keyboardIsVisible);
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = HardwareKeyboard.instance;
    // Keep touch selections visible without physical modifiers opening the bar.
    final hasTouchModifier = (inputModel.ctrl && !keyboard.isControlPressed) ||
        (inputModel.alt && !keyboard.isAltPressed) ||
        (inputModel.shift && !keyboard.isShiftPressed) ||
        (inputModel.command && !keyboard.isMetaPressed);
    if (!_pin && !hasTouchModifier && !widget.requestShow) {
      _boundsTimer?.cancel();
      gFFI.cursorModel
          .keyHelpToolsVisibilityChanged(null, widget.keyboardIsVisible);
      return Offstage();
    }
    final pi = gFFI.ffiModel.pi;
    final isMac = pi.platform == kPeerPlatformMacOS;
    final isWin = pi.platform == kPeerPlatformWindows;
    final isLinux = pi.platform == kPeerPlatformLinux;
    if (isAndroid) {
      _boundsTimer?.cancel();
      _boundsTimer = Timer(const Duration(milliseconds: 500), _updateRect);
      return _androidFloatingHelper(isMac, isWin, isLinux);
    }
    final size = MediaQuery.of(context).size;
    final modifiers = <Widget>[
      wrap('Ctrl ', () {
        setState(() => inputModel.ctrl = !inputModel.ctrl);
      }, active: inputModel.ctrl),
      wrap(' Alt ', () {
        setState(() => inputModel.alt = !inputModel.alt);
      }, active: inputModel.alt),
      wrap('Shift', () {
        setState(() => inputModel.shift = !inputModel.shift);
      }, active: inputModel.shift),
      wrap(isMac ? ' Cmd ' : ' Win ', () {
        setState(() => inputModel.command = !inputModel.command);
      }, active: inputModel.command),
    ];
    final keys = <Widget>[
      wrap(
          ' Fn ',
          () => setState(
                () {
                  _fn = !_fn;
                  if (_fn) {
                    _more = false;
                  }
                },
              ),
          active: _fn),
      wrap(
          '',
          () => setState(
                () => _pin = !_pin,
              ),
          active: _pin,
          icon: Icons.push_pin),
      wrap(
          ' ... ',
          () => setState(
                () {
                  _more = !_more;
                  if (_more) {
                    _fn = false;
                  }
                },
              ),
          active: _more),
    ];
    final fn = <Widget>[
      SizedBox(width: 9999),
    ];
    for (var i = 1; i <= 12; ++i) {
      final name = 'F$i';
      fn.add(wrap(name, () {
        inputModel.inputKey('VK_$name');
      }));
    }
    final more = <Widget>[
      SizedBox(width: 9999),
      wrap('Esc', () {
        inputModel.inputKey('VK_ESCAPE');
      }),
      wrap('Tab', () {
        inputModel.inputKey('VK_TAB');
      }),
      wrap('Home', () {
        inputModel.inputKey('VK_HOME');
      }),
      wrap('End', () {
        inputModel.inputKey('VK_END');
      }),
      wrap('Ins', () {
        inputModel.inputKey('VK_INSERT');
      }),
      wrap('Del', () {
        inputModel.inputKey('VK_DELETE');
      }),
      wrap('PgUp', () {
        inputModel.inputKey('VK_PRIOR');
      }),
      wrap('PgDn', () {
        inputModel.inputKey('VK_NEXT');
      }),
      // to-do: support PrtScr on Mac
      if (isWin || isLinux)
        wrap('PrtScr', () {
          inputModel.inputKey('VK_SNAPSHOT');
        }),
      if (isWin || isLinux)
        wrap('ScrollLock', () {
          inputModel.inputKey('VK_SCROLL');
        }),
      if (isWin || isLinux)
        wrap('Pause', () {
          inputModel.inputKey('VK_PAUSE');
        }),
      if (isWin || isLinux)
        // Maybe it's better to call it "Menu"
        // https://en.wikipedia.org/wiki/Menu_key
        wrap('Menu', () {
          inputModel.inputKey('Apps');
        }),
      wrap('Enter', () {
        inputModel.inputKey('VK_ENTER');
      }),
      SizedBox(width: 9999),
      wrap('', () {
        inputModel.inputKey('VK_LEFT');
      }, icon: Icons.keyboard_arrow_left),
      wrap('', () {
        inputModel.inputKey('VK_UP');
      }, icon: Icons.keyboard_arrow_up),
      wrap('', () {
        inputModel.inputKey('VK_DOWN');
      }, icon: Icons.keyboard_arrow_down),
      wrap('', () {
        inputModel.inputKey('VK_RIGHT');
      }, icon: Icons.keyboard_arrow_right),
      wrap(isMac ? 'Cmd+C' : 'Ctrl+C', () {
        sendPrompt(isMac, 'VK_C');
      }),
      wrap(isMac ? 'Cmd+V' : 'Ctrl+V', () {
        sendPrompt(isMac, 'VK_V');
      }),
      wrap(isMac ? 'Cmd+S' : 'Ctrl+S', () {
        sendPrompt(isMac, 'VK_S');
      }),
    ];
    final space = size.width > 320 ? 4.0 : 2.0;
    // Let the keyboard animation settle before measuring the visible toolbar.
    _boundsTimer?.cancel();
    _boundsTimer = Timer(const Duration(milliseconds: 500), _updateRect);
    return Container(
        key: _key,
        color: Color(0xAA000000),
        padding: EdgeInsets.only(
            top: _keyboardVisibilityController.isVisible ? 24 : 4, bottom: 8),
        child: Wrap(
          spacing: space,
          runSpacing: space,
          children: <Widget>[SizedBox(width: 9999)] +
              modifiers +
              keys +
              (_fn ? fn : []) +
              (_more ? more : []),
        ));
  }
}

class ImagePaint extends StatelessWidget {
  final FfiModel ffiModel;
  ImagePaint({Key? key, required this.ffiModel}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<ImageModel>(context);
    final c = Provider.of<CanvasModel>(context);
    var s = c.scale;
    if (ffiModel.isPeerLinux) {
      final displays = ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty) {
        s = s / displays[0].scale;
      }
    }
    final adjust = c.getAdjustY();
    return CustomPaint(
      painter: ImagePainter(
          image: m.image, x: c.x / s, y: (c.y + adjust) / s, scale: s),
    );
  }
}

class CursorPaint extends StatelessWidget {
  late final String id;
  CursorPaint(this.id);

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<CursorModel>(context);
    final c = Provider.of<CanvasModel>(context);
    final ffiModel = Provider.of<FfiModel>(context);
    final s = c.scale;
    double hotx = m.hotx;
    double hoty = m.hoty;
    var image = m.image;
    if (image == null) {
      if (preDefaultCursor.image != null) {
        image = preDefaultCursor.image;
        hotx = preDefaultCursor.image!.width / 2;
        hoty = preDefaultCursor.image!.height / 2;
      }
    }
    if (preForbiddenCursor.image != null &&
        !ffiModel.viewOnly &&
        !ffiModel.keyboard &&
        !ShowRemoteCursorState.find(id).value) {
      image = preForbiddenCursor.image;
      hotx = preForbiddenCursor.image!.width / 2;
      hoty = preForbiddenCursor.image!.height / 2;
    }
    if (image == null) {
      return Offstage();
    }

    final minSize = 12.0;
    double mins =
        minSize / (image.width > image.height ? image.width : image.height);
    double factor = 1.0;
    if (s < mins) {
      factor = s / mins;
    }
    final s2 = s < mins ? mins : s;
    final adjust = c.getAdjustY();
    return CustomPaint(
      painter: ImagePainter(
          image: image,
          x: (m.x - hotx) * factor + c.x / s2,
          y: (m.y - hoty) * factor + (c.y + adjust) / s2,
          scale: s2),
    );
  }
}

void showOptions(
    BuildContext context, String id, OverlayDialogManager dialogManager) async {
  var displays = <Widget>[];
  final pi = gFFI.ffiModel.pi;
  final image = gFFI.ffiModel.getConnectionImageText();
  if (image != null) {
    displays.add(Padding(padding: const EdgeInsets.only(top: 8), child: image));
  }
  final privacyModeState = PrivacyModeState.find(id);
  if (pi.displays.length > 1 &&
      pi.currentDisplay != kAllDisplayValue &&
      (privacyModeState.isEmpty ||
          allowDisplaySwitchInPrivacyMode(pi, privacyModeState.value))) {
    final cur = pi.currentDisplay;
    final children = <Widget>[];
    final isDarkTheme = MyTheme.currentThemeMode() == ThemeMode.dark;
    final numColorSelected = Colors.white;
    final numColorUnselected = isDarkTheme ? Colors.grey : Colors.black87;
    // We can't use `Theme.of(context).primaryColor` here, the color is:
    // - light theme: 0xff2196f3 (Colors.blue)
    // - dark theme: 0xff212121 (the canvas color?)
    final numBgSelected =
        Theme.of(context).colorScheme.primary.withOpacity(0.6);
    for (var i = 0; i < pi.displays.length; ++i) {
      children.add(InkWell(
          onTap: () {
            if (i == cur) return;
            openMonitorInTheSameTab(i, gFFI, pi);
            gFFI.dialogManager.dismissAll();
          },
          child: Ink(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  border: Border.all(color: Theme.of(context).hintColor),
                  borderRadius: BorderRadius.circular(2),
                  color: i == cur ? numBgSelected : null),
              child: Center(
                  child: Text((i + 1).toString(),
                      style: TextStyle(
                          color:
                              i == cur ? numColorSelected : numColorUnselected,
                          fontWeight: FontWeight.bold))))));
    }
    displays.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: children,
        )));
  }
  if (displays.isNotEmpty) {
    displays.add(const Divider(color: MyTheme.border));
  }

  List<TRadioMenu<String>> viewStyleRadios =
      await toolbarViewStyle(context, id, gFFI);
  List<TRadioMenu<String>> imageQualityRadios =
      await toolbarImageQuality(context, id, gFFI);
  List<TRadioMenu<String>> codecRadios = await toolbarCodec(context, id, gFFI);
  List<TToggleMenu> cursorToggles = await toolbarCursor(context, id, gFFI);
  List<TToggleMenu> displayToggles =
      await toolbarDisplayToggle(context, id, gFFI);
  if (isMobile) {
    displayToggles.insert(
        0,
        TToggleMenu(
            child: Text(translate('Lock canvas')),
            value: gFFI.canvasModel.locked,
            onChanged: (value) => gFFI.canvasModel.setLocked(value == true)));
  }

  List<TToggleMenu> privacyModeList = [];
  if ((gFFI.ffiModel.pi.features.privacyMode && gFFI.ffiModel.keyboard) ||
      privacyModeState.isNotEmpty) {
    privacyModeList = toolbarPrivacyMode(privacyModeState, context, id, gFFI);
    if (privacyModeList.length == 1) {
      displayToggles.add(privacyModeList[0]);
    }
  }

  dialogManager.show((setState, close, context) {
    var viewStyle =
        (viewStyleRadios.isNotEmpty ? viewStyleRadios[0].groupValue : '').obs;
    var imageQuality =
        (imageQualityRadios.isNotEmpty ? imageQualityRadios[0].groupValue : '')
            .obs;
    var codec = (codecRadios.isNotEmpty ? codecRadios[0].groupValue : '').obs;
    final radios = [
      for (var e in viewStyleRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            viewStyle.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) viewStyle.value = v;
                  }
                : null)),
      // Show custom scale controls when custom view style is selected
      Obx(() => viewStyle.value == kRemoteViewStyleCustom
          ? MobileCustomScaleControls(ffi: gFFI)
          : const SizedBox.shrink()),
      const Divider(color: MyTheme.border),
      for (var e in imageQualityRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            imageQuality.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) imageQuality.value = v;
                  }
                : null)),
      const Divider(color: MyTheme.border),
      for (var e in codecRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            codec.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) codec.value = v;
                  }
                : null)),
      if (codecRadios.isNotEmpty) const Divider(color: MyTheme.border),
    ];
    final rxCursorToggleValues = cursorToggles.map((e) => e.value.obs).toList();
    final cursorTogglesList = cursorToggles
        .asMap()
        .entries
        .map((e) => Obx(() => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            value: rxCursorToggleValues[e.key].value,
            onChanged: e.value.onChanged != null
                ? (v) {
                    e.value.onChanged?.call(v);
                    if (v != null) rxCursorToggleValues[e.key].value = v;
                  }
                : null,
            title: e.value.child)))
        .toList();

    final rxToggleValues = displayToggles.map((e) => e.value.obs).toList();
    final displayTogglesList = displayToggles
        .asMap()
        .entries
        .map((e) => Obx(() => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            value: rxToggleValues[e.key].value,
            onChanged: e.value.onChanged != null
                ? (v) {
                    e.value.onChanged?.call(v);
                    if (v != null) rxToggleValues[e.key].value = v;
                  }
                : null,
            title: e.value.child)))
        .toList();
    final toggles = [
      ...cursorTogglesList,
      if (cursorToggles.isNotEmpty) const Divider(color: MyTheme.border),
      ...displayTogglesList,
    ];

    Widget privacyModeWidget = Offstage();
    if (privacyModeList.length > 1) {
      privacyModeWidget = ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: Text(translate('Privacy mode')),
        onTap: () => setPrivacyModeDialog(
            dialogManager, privacyModeList, privacyModeState),
      );
    }

    var popupDialogMenus = List<Widget>.empty(growable: true);
    final resolution = getResolutionMenu(gFFI, id);
    if (resolution != null) {
      popupDialogMenus.add(ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: resolution.child,
        onTap: () {
          close();
          resolution.onPressed?.call();
        },
      ));
    }
    final virtualDisplayMenu = getVirtualDisplayMenu(gFFI, id);
    if (virtualDisplayMenu != null) {
      popupDialogMenus.add(ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: virtualDisplayMenu.child,
        onTap: () {
          close();
          virtualDisplayMenu.onPressed?.call();
        },
      ));
    }
    if (popupDialogMenus.isNotEmpty) {
      popupDialogMenus.add(const Divider(color: MyTheme.border));
    }

    return CustomAlertDialog(
      content: Column(
          mainAxisSize: MainAxisSize.min,
          children: displays +
              radios +
              popupDialogMenus +
              toggles +
              [privacyModeWidget]),
    );
  }, clickMaskDismiss: true, backDismiss: true).then((value) {
    _disableAndroidSoftKeyboard();
  });
}

TTextMenu? getVirtualDisplayMenu(FFI ffi, String id) {
  if (!showVirtualDisplayMenu(ffi)) {
    return null;
  }
  return TTextMenu(
    child: Text(translate("Virtual display")),
    onPressed: () {
      ffi.dialogManager.show((setState, close, context) {
        final children = getVirtualDisplayMenuChildren(ffi, id, close);
        return CustomAlertDialog(
          title: Text(translate('Virtual display')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      }, clickMaskDismiss: true, backDismiss: true).then((value) {
        _disableAndroidSoftKeyboard();
      });
    },
  );
}

TTextMenu? getResolutionMenu(FFI ffi, String id) {
  final ffiModel = ffi.ffiModel;
  final pi = ffiModel.pi;
  final resolutions = pi.resolutions;
  final display = pi.tryGetDisplayIfNotAllDisplay(display: pi.currentDisplay);

  final visible =
      ffiModel.keyboard && (resolutions.length > 1) && display != null;
  if (!visible) return null;

  return TTextMenu(
    child: Text(translate("Resolution")),
    onPressed: () {
      ffi.dialogManager.show((setState, close, context) {
        final children = resolutions
            .map((e) => getRadio<String>(
                  Text('${e.width}x${e.height}'),
                  '${e.width}x${e.height}',
                  '${display.width}x${display.height}',
                  (value) {
                    close();
                    bind.sessionChangeResolution(
                      sessionId: ffi.sessionId,
                      display: pi.currentDisplay,
                      width: e.width,
                      height: e.height,
                    );
                  },
                ))
            .toList();
        return CustomAlertDialog(
          title: Text(translate('Resolution')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      }, clickMaskDismiss: true, backDismiss: true).then((value) {
        _disableAndroidSoftKeyboard();
      });
    },
  );
}

void sendPrompt(bool isMac, String key) {
  final old = isMac ? gFFI.inputModel.command : gFFI.inputModel.ctrl;
  if (isMac) {
    gFFI.inputModel.command = true;
  } else {
    gFFI.inputModel.ctrl = true;
  }
  gFFI.inputModel.inputKey(key);
  if (isMac) {
    gFFI.inputModel.command = old;
  } else {
    gFFI.inputModel.ctrl = old;
  }
}

class FABLocation extends FloatingActionButtonLocation {
  FloatingActionButtonLocation location;
  double offsetX;
  double offsetY;
  FABLocation(this.location, this.offsetX, this.offsetY);

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry scaffoldGeometry) {
    final offset = location.getOffset(scaffoldGeometry);
    return Offset(offset.dx + offsetX, offset.dy + offsetY);
  }
}
