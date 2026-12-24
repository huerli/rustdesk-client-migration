import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/account_ui_kit.dart';
import 'package:flutter_hbb/generated_bridge.dart'
    if (dart.library.html) 'package:flutter_hbb/web/bridge.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:uuid/uuid.dart';

const String _kRemoteUpdateOptionKey = 'toolbox-remote-update';
const Duration _kCheckTimeout = Duration(seconds: 25);
const Duration _kReconnectInitialDelay = Duration(seconds: 6);
const Duration _kReconnectInterval = Duration(seconds: 5);
const Duration _kReconnectProbeTimeout = Duration(seconds: 4);
const Duration _kReconnectMaxWait = Duration(seconds: 95);

Future<void> showSessionRemoteUpdateDialog(FFI ffi, String peerId) {
  final pi = ffi.ffiModel.pi;
  final displayName = _formatPeerDisplayName(
    peerId: peerId,
    hostname: pi.hostname,
    username: pi.username,
  );
  return ffi.dialogManager.show<void>(
    (setState, close, context) => _RemoteUpdateDialog(
      mode: _RemoteUpdateMode.activeSession,
      peerId: peerId,
      connectTarget: peerId,
      peerDisplayName: displayName,
      initialPlatform: pi.platform,
      activeFfi: ffi,
      onClose: close,
    ),
    clickMaskDismiss: false,
    backDismiss: false,
  );
}

Future<void> showHeadlessRemoteUpdateDialog({
  required String id,
  required String connectTarget,
  required String peerName,
  required OverlayDialogManager dialogManager,
  String platform = '',
  String password = '',
  bool isSharedPassword = false,
}) {
  return dialogManager.show<void>(
    (setState, close, context) => _RemoteUpdateDialog(
      mode: _RemoteUpdateMode.headless,
      peerId: id,
      connectTarget: connectTarget,
      peerDisplayName: peerName.isNotEmpty ? peerName : formatID(id),
      initialPlatform: platform,
      initialPassword: password,
      isSharedPassword: isSharedPassword,
      onClose: close,
    ),
    clickMaskDismiss: false,
    backDismiss: false,
  );
}

String _formatPeerDisplayName({
  required String peerId,
  String alias = '',
  String hostname = '',
  String username = '',
}) {
  if (alias.isNotEmpty) return alias;
  if (hostname.isNotEmpty) return hostname;
  if (username.isNotEmpty) return username;
  return formatID(peerId);
}

enum _RemoteUpdateMode { activeSession, headless }

enum _RemoteUpdateStage {
  connecting,
  passwordRequired,
  waitingAccept,
  unsupported,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  installing,
  waitingReconnect,
  completed,
  cancelled,
  error,
}

class _RemoteUpdateDialog extends StatefulWidget {
  final _RemoteUpdateMode mode;
  final String peerId;
  final String connectTarget;
  final String peerDisplayName;
  final String initialPlatform;
  final FFI? activeFfi;
  final String initialPassword;
  final bool isSharedPassword;
  final VoidCallback onClose;

  const _RemoteUpdateDialog({
    required this.mode,
    required this.peerId,
    required this.connectTarget,
    required this.peerDisplayName,
    required this.initialPlatform,
    this.activeFfi,
    this.initialPassword = '',
    this.isSharedPassword = false,
    required this.onClose,
  });

  @override
  State<_RemoteUpdateDialog> createState() => _RemoteUpdateDialogState();
}

class _RemoteUpdateDialogState extends State<_RemoteUpdateDialog> {
  _RemoteUpdateStage _stage = _RemoteUpdateStage.connecting;
  String _platform = '';
  String _currentVersion = '';
  String _latestVersion = '';
  String _notes = '';
  String _message = '';
  int _downloadedBytes = 0;
  int _totalBytes = 0;
  int _percent = 0;
  int _speedBps = 0;

  // Active session listener registration
  bool _sessionListenerAttached = false;

  // Headless session state
  SessionID? _headlessSessionId;
  StreamSubscription<EventToUI>? _headlessSub;
  final Map<String, bool> _headlessPerms = {};
  final TextEditingController _passwordController = TextEditingController();
  bool _rememberPassword = false;
  bool _obscurePassword = true;
  String _passwordError = '';
  String _enteredPassword = '';
  bool _closingExpected = false;

  // Timers
  Timer? _checkTimeoutTimer;
  Timer? _reconnectTimer;
  Timer? _reconnectProbeTimer;
  Timer? _elapsedTicker;
  DateTime? _reconnectStartAt;
  int _reconnectElapsedSec = 0;
  bool _probeInFlight = false;
  SessionID? _probeSessionId;
  StreamSubscription<EventToUI>? _probeSub;

  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _platform = widget.initialPlatform;
    if (widget.mode == _RemoteUpdateMode.activeSession) {
      _startActiveSessionFlow();
    } else {
      _startHeadlessFlow();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelTimers();
    if (_sessionListenerAttached && widget.activeFfi != null) {
      widget.activeFfi!.ffiModel.removeRemoteUpdateListener(_onRemoteUpdate);
      _sessionListenerAttached = false;
    }
    _closeHeadlessSession();
    _closeProbeSession();
    _enteredPassword = '';
    _passwordController.dispose();
    super.dispose();
  }

  void _cancelTimers() {
    _checkTimeoutTimer?.cancel();
    _checkTimeoutTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectProbeTimer?.cancel();
    _reconnectProbeTimer = null;
    _elapsedTicker?.cancel();
    _elapsedTicker = null;
  }

  void _setStage(_RemoteUpdateStage stage, {String? message}) {
    if (_disposed || !mounted) return;
    setState(() {
      _stage = stage;
      if (message != null) {
        _message = message;
      }
    });
  }

  // ---------- Active Session Mode ----------

  void _startActiveSessionFlow() {
    final ffi = widget.activeFfi;
    if (ffi == null) {
      _setStage(_RemoteUpdateStage.error, message: '会话不可用');
      return;
    }
    final pi = ffi.ffiModel.pi;
    _platform = pi.platform;
    _currentVersion = pi.version;

    final unsupportedMsg = _checkPeerCapability(
      platform: pi.platform,
      version: pi.version,
      restartAllowed: ffi.ffiModel.permissions['restart'] != false,
      supportsRemoteUpdate: pi.supportsRemoteUpdate,
      unsupportedReason: pi.remoteUpdateUnsupportedReason,
    );
    if (unsupportedMsg != null) {
      _stage = _RemoteUpdateStage.unsupported;
      _message = unsupportedMsg;
      return;
    }

    if (!_sessionListenerAttached) {
      ffi.ffiModel.addRemoteUpdateListener(_onRemoteUpdate);
      _sessionListenerAttached = true;
    }
    _stage = _RemoteUpdateStage.checking;
    _message = '';
    _sendCommand(ffi.sessionId, 'check');
    _armCheckTimeout();
  }

  // ---------- Headless Home-Page Mode ----------

  Future<void> _startHeadlessFlow() async {
    _cancelTimers();
    _closeHeadlessSession();
    _headlessPerms.clear();
    _passwordError = '';
    _closingExpected = false;
    _setStage(_RemoteUpdateStage.connecting, message: '正在连接远端设备并检测升级能力…');

    var target = widget.connectTarget.replaceAll(' ', '');
    if (target.isEmpty) {
      target = widget.peerId.replaceAll(' ', '');
    }
    if (target.isEmpty) {
      _setStage(_RemoteUpdateStage.error, message: '设备 ID 无效');
      return;
    }

    final rawTarget = target;
    target = await bind.mainHandleRelayId(id: target);
    if (_disposed) return;
    final forceRelay = target != rawTarget;

    final sessionId = const Uuid().v4obj();
    final effectivePassword =
        _enteredPassword.isNotEmpty ? _enteredPassword : widget.initialPassword;
    final addRes = bind.sessionAddSync(
      sessionId: sessionId,
      id: target,
      isFileTransfer: false,
      isViewCamera: false,
      isPortForward: false,
      isRdp: false,
      isTerminal: false,
      switchUuid: '',
      forceRelay: forceRelay,
      password: effectivePassword,
      isSharedPassword:
          _enteredPassword.isEmpty && widget.isSharedPassword,
      connToken: null,
      loginMethod: '',
    );
    if (addRes.isNotEmpty) {
      _setStage(_RemoteUpdateStage.error, message: addRes);
      return;
    }

    _headlessSessionId = sessionId;
    final stream = bind.sessionStart(sessionId: sessionId, id: target);
    _headlessSub = stream.listen(
      (message) => _onHeadlessEvent(sessionId, message),
      onError: (_) {
        if (!_disposed && !_closingExpected && _isHeadlessActive()) {
          _setStage(_RemoteUpdateStage.error, message: '与远端设备的连接已中断');
        }
      },
      onDone: () {
        if (!_disposed && !_closingExpected && _isHeadlessActive()) {
          _setStage(_RemoteUpdateStage.error, message: '与远端设备的连接已关闭');
        }
      },
    );
  }

  bool _isHeadlessActive() {
    return _stage != _RemoteUpdateStage.waitingReconnect &&
        _stage != _RemoteUpdateStage.completed &&
        _stage != _RemoteUpdateStage.unsupported &&
        _stage != _RemoteUpdateStage.upToDate &&
        _stage != _RemoteUpdateStage.cancelled &&
        _stage != _RemoteUpdateStage.error;
  }

  void _closeHeadlessSession() {
    _closingExpected = true;
    final sub = _headlessSub;
    _headlessSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final sid = _headlessSessionId;
    _headlessSessionId = null;
    if (sid != null) {
      unawaited(bind.sessionClose(sessionId: sid));
    }
  }

  Future<void> _onHeadlessEvent(SessionID sessionId, EventToUI message) async {
    if (_disposed || _headlessSessionId != sessionId) return;
    if (message is! EventToUI_Event) return;
    if (message.field0 == 'close') {
      if (!_closingExpected && _isHeadlessActive()) {
        _setStage(_RemoteUpdateStage.error, message: '远端连接已断开');
      }
      return;
    }
    Map<String, dynamic>? evt;
    try {
      final decoded = json.decode(message.field0);
      if (decoded is Map<String, dynamic>) {
        evt = decoded;
      }
    } catch (_) {
      return;
    }
    if (evt == null) return;
    final name = evt['name'];
    if (name == 'permission') {
      evt.forEach((k, v) {
        if (k == 'name' || k.isEmpty) return;
        _headlessPerms[k] = v == 'true';
      });
    } else if (name == 'peer_info') {
      final platform = (evt['platform'] ?? '').toString();
      final version = (evt['version'] ?? '').toString();
      Map<String, dynamic> additions = const {};
      final rawAdditions = evt['platform_additions'];
      if (rawAdditions is String && rawAdditions.isNotEmpty) {
        try {
          final decoded = json.decode(rawAdditions);
          if (decoded is Map<String, dynamic>) {
            additions = decoded;
          }
        } catch (_) {}
      } else if (rawAdditions is Map<String, dynamic>) {
        additions = rawAdditions;
      }
      _platform = platform.isNotEmpty ? platform : _platform;
      _currentVersion = version;
      final bool? supports = additions.containsKey('toolbox_remote_update')
          ? additions['toolbox_remote_update'] == true
          : null;
      final reason =
          (additions['toolbox_remote_update_reason'] ?? '').toString();

      final unsupportedMsg = _checkPeerCapability(
        platform: _platform,
        version: _currentVersion,
        restartAllowed: _headlessPerms['restart'] != false,
        supportsRemoteUpdate: supports,
        unsupportedReason: reason,
      );
      if (unsupportedMsg != null) {
        _closeHeadlessSession();
        _setStage(_RemoteUpdateStage.unsupported, message: unsupportedMsg);
        return;
      }
      _setStage(_RemoteUpdateStage.checking, message: '');
      _sendCommand(sessionId, 'check');
      _armCheckTimeout();
    } else if (name == 'remote_update') {
      final raw = evt['data'];
      if (raw is String && raw.isNotEmpty) {
        try {
          final parsed = json.decode(raw);
          if (parsed is Map<String, dynamic>) {
            _onRemoteUpdate(parsed);
          }
        } catch (_) {}
      }
    } else if (name == 'msgbox') {
      if (_stage == _RemoteUpdateStage.waitingReconnect ||
          _stage == _RemoteUpdateStage.completed) {
        return;
      }
      final type = (evt['type'] ?? 'error').toString();
      final title = (evt['title'] ?? '').toString();
      final text = (evt['text'] ?? '').toString();
      if (text == kMsgboxTextWaitingForImage ||
          type == 'restarting' ||
          type == 'restarting-show') {
        return;
      }
      if (type == 'input-password') {
        final remember =
            await bind.sessionGetRemember(sessionId: sessionId) ?? false;
        if (_disposed || _headlessSessionId != sessionId) return;
        setState(() {
          _rememberPassword = remember;
          _passwordError = '';
          _stage = _RemoteUpdateStage.passwordRequired;
        });
      } else if (type == 're-input-password') {
        final remember =
            await bind.sessionGetRemember(sessionId: sessionId) ?? false;
        if (_disposed || _headlessSessionId != sessionId) return;
        _passwordController.clear();
        _enteredPassword = '';
        setState(() {
          _rememberPassword = remember;
          _passwordError =
              text.isNotEmpty ? translate(text) : '访问密码错误，请重新输入';
          _stage = _RemoteUpdateStage.passwordRequired;
        });
      } else if (type == 'wait-remote-accept-nook') {
        _setStage(
          _RemoteUpdateStage.waitingAccept,
          message: text.isNotEmpty ? translate(text) : '正在等待远端同意连接…',
        );
      } else {
        _closeHeadlessSession();
        final detail =
            text.isNotEmpty ? translate(text) : translate(title);
        _setStage(
          _RemoteUpdateStage.error,
          message: detail.isNotEmpty ? detail : '无法连接远端设备',
        );
      }
    }
  }

  void _submitPassword() {
    final sid = _headlessSessionId;
    if (sid == null) return;
    final pw = _passwordController.text.trim();
    if (pw.isEmpty) {
      setState(() => _passwordError = '请输入远端访问密码');
      return;
    }
    _enteredPassword = pw;
    _passwordError = '';
    gFFI.login('', '', sid, pw, _rememberPassword);
    _setStage(_RemoteUpdateStage.connecting, message: '正在验证身份并检测升级能力…');
  }

  // ---------- Shared Protocol Logic ----------

  String? _checkPeerCapability({
    required String platform,
    required String version,
    required bool restartAllowed,
    required bool? supportsRemoteUpdate,
    required String unsupportedReason,
  }) {
    if (platform != kPeerPlatformWindows && platform != kPeerPlatformLinux) {
      return '远端系统（${platform.isEmpty ? "未知" : platform}）暂不支持远程静默升级，目前仅支持 Windows MSI 与 Linux DEB 服务安装版。';
    }
    if (!restartAllowed) {
      return '远端未允许远程重启/升级权限，或当前共享权限不足（需具备完全控制权限）。';
    }
    if (supportsRemoteUpdate == null) {
      final verLabel = version.isNotEmpty ? '（当前 v$version）' : '';
      return '远端客户端版本较旧$verLabel，尚未支持远程静默升级。请先在远端手动升级到最新版本一次，之后即可直接远程升级。';
    }
    if (!supportsRemoteUpdate) {
      return unsupportedReason.isNotEmpty
          ? unsupportedReason
          : '远端当前运行环境暂不支持远程静默升级。';
    }
    return null;
  }

  SessionID? get _activeSessionId =>
      widget.mode == _RemoteUpdateMode.activeSession
          ? widget.activeFfi?.sessionId
          : _headlessSessionId;

  void _sendCommand(SessionID sessionId, String action) {
    bind.sessionPeerOption(
      sessionId: sessionId,
      name: _kRemoteUpdateOptionKey,
      value: jsonEncode({'action': action}),
    );
  }

  void _armCheckTimeout() {
    _checkTimeoutTimer?.cancel();
    _checkTimeoutTimer = Timer(_kCheckTimeout, () {
      if (_disposed || _stage != _RemoteUpdateStage.checking) return;
      _setStage(
        _RemoteUpdateStage.error,
        message: '等待远端检查更新超时，请确认远端可访问更新服务器后重试。',
      );
    });
  }

  void _onRemoteUpdate(Map<String, dynamic> payload) {
    if (_disposed || !mounted) return;
    final phase = (payload['phase'] ?? '').toString();
    _checkTimeoutTimer?.cancel();
    _checkTimeoutTimer = null;

    switch (phase) {
      case 'checking':
        _setStage(_RemoteUpdateStage.checking, message: '');
        _armCheckTimeout();
        break;
      case 'available':
        setState(() {
          _currentVersion =
              (payload['current_version'] ?? _currentVersion).toString();
          _latestVersion = (payload['latest_version'] ?? '').toString();
          _notes = (payload['notes'] ?? '').toString().trim();
          _message = '';
          _stage = _RemoteUpdateStage.available;
        });
        break;
      case 'up_to_date':
        setState(() {
          _currentVersion =
              (payload['current_version'] ?? _currentVersion).toString();
          _latestVersion =
              (payload['latest_version'] ?? _currentVersion).toString();
          _message = '';
          _stage = _RemoteUpdateStage.upToDate;
        });
        if (widget.mode == _RemoteUpdateMode.headless) {
          _closeHeadlessSession();
        }
        break;
      case 'downloading':
        setState(() {
          final ver = (payload['version'] ?? '').toString();
          if (ver.isNotEmpty) _latestVersion = ver;
          _downloadedBytes = _asInt(payload['current']);
          _totalBytes = _asInt(payload['total']);
          _percent = _asInt(payload['percent']).clamp(0, 100);
          _speedBps = _asInt(payload['speed_bps']);
          _stage = _RemoteUpdateStage.downloading;
        });
        break;
      case 'verifying':
        setState(() {
          final ver = (payload['version'] ?? '').toString();
          if (ver.isNotEmpty) _latestVersion = ver;
          _stage = _RemoteUpdateStage.verifying;
        });
        break;
      case 'installing':
        final ver = (payload['version'] ?? _latestVersion).toString();
        final msg = (payload['message'] ?? '').toString();
        setState(() {
          if (ver.isNotEmpty) _latestVersion = ver;
          _message = msg.isNotEmpty
              ? msg
              : '安装包校验通过，远端正在静默安装并重启服务…';
          _stage = widget.mode == _RemoteUpdateMode.headless
              ? _RemoteUpdateStage.waitingReconnect
              : _RemoteUpdateStage.installing;
        });
        if (widget.mode == _RemoteUpdateMode.headless) {
          _closeHeadlessSession();
          _startReconnectPolling();
        }
        break;
      case 'cancelled':
        setState(() {
          _message = (payload['message'] ?? '已取消远程升级').toString();
          _stage = _RemoteUpdateStage.cancelled;
        });
        break;
      case 'error':
        setState(() {
          _message = (payload['message'] ?? '远程升级失败').toString();
          _stage = _RemoteUpdateStage.error;
        });
        break;
    }
  }

  void _triggerInstall() {
    final sid = _activeSessionId;
    if (sid == null) {
      _setStage(_RemoteUpdateStage.error, message: '远端会话已断开，请重试');
      return;
    }
    setState(() {
      _downloadedBytes = 0;
      _totalBytes = 0;
      _percent = 0;
      _speedBps = 0;
      _message = '';
      _stage = _RemoteUpdateStage.downloading;
    });
    _sendCommand(sid, 'install');
  }

  void _triggerCancelDownload() {
    final sid = _activeSessionId;
    if (sid != null) {
      _sendCommand(sid, 'cancel');
    }
  }

  void _retryFlow() {
    if (widget.mode == _RemoteUpdateMode.activeSession) {
      _startActiveSessionFlow();
      if (mounted) setState(() {});
    } else {
      _startHeadlessFlow();
    }
  }

  void _handleClosePressed() {
    if (_stage == _RemoteUpdateStage.downloading ||
        _stage == _RemoteUpdateStage.checking) {
      final sid = _activeSessionId;
      if (sid != null) {
        _sendCommand(sid, 'cancel');
      }
    }
    widget.onClose();
  }

  // ---------- Headless Post-Install Reconnect Polling ----------

  void _startReconnectPolling() {
    _cancelTimers();
    _reconnectStartAt = DateTime.now();
    _reconnectElapsedSec = 0;
    _elapsedTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !mounted || _reconnectStartAt == null) return;
      final elapsed = DateTime.now().difference(_reconnectStartAt!).inSeconds;
      if (elapsed >= _kReconnectMaxWait.inSeconds) {
        _cancelTimers();
        _closeProbeSession();
        _setStage(
          _RemoteUpdateStage.installing,
          message:
              '升级任务已下发到远端。暂未在等待窗口内检测到自动回连，远端可能仍在完成安装或重启服务，请稍后重新连接确认版本。',
        );
        return;
      }
      setState(() => _reconnectElapsedSec = elapsed);
    });
    _reconnectTimer = Timer(_kReconnectInitialDelay, () {
      if (_disposed || _stage != _RemoteUpdateStage.waitingReconnect) return;
      _runReconnectProbe();
      _reconnectTimer = Timer.periodic(_kReconnectInterval, (_) {
        if (_disposed || _stage != _RemoteUpdateStage.waitingReconnect) return;
        _runReconnectProbe();
      });
    });
  }

  void _closeProbeSession() {
    _reconnectProbeTimer?.cancel();
    _reconnectProbeTimer = null;
    final sub = _probeSub;
    _probeSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final sid = _probeSessionId;
    _probeSessionId = null;
    if (sid != null) {
      unawaited(bind.sessionClose(sessionId: sid));
    }
    _probeInFlight = false;
  }

  Future<void> _runReconnectProbe() async {
    if (_disposed || _probeInFlight) return;
    _probeInFlight = true;

    var target = widget.connectTarget.replaceAll(' ', '');
    if (target.isEmpty) target = widget.peerId.replaceAll(' ', '');
    final rawTarget = target;
    target = await bind.mainHandleRelayId(id: target);
    if (_disposed || _stage != _RemoteUpdateStage.waitingReconnect) {
      _probeInFlight = false;
      return;
    }
    final forceRelay = target != rawTarget;
    final sid = const Uuid().v4obj();
    final effectivePassword =
        _enteredPassword.isNotEmpty ? _enteredPassword : widget.initialPassword;
    final addRes = bind.sessionAddSync(
      sessionId: sid,
      id: target,
      isFileTransfer: false,
      isViewCamera: false,
      isPortForward: false,
      isRdp: false,
      isTerminal: false,
      switchUuid: '',
      forceRelay: forceRelay,
      password: effectivePassword,
      isSharedPassword:
          _enteredPassword.isEmpty && widget.isSharedPassword,
      connToken: null,
      loginMethod: '',
    );
    if (addRes.isNotEmpty) {
      _probeInFlight = false;
      return;
    }

    _probeSessionId = sid;
    _reconnectProbeTimer?.cancel();
    _reconnectProbeTimer = Timer(_kReconnectProbeTimeout, () {
      if (_probeSessionId == sid) {
        _closeProbeSession();
      }
    });

    final stream = bind.sessionStart(sessionId: sid, id: target);
    _probeSub = stream.listen(
      (message) {
        if (_disposed || _probeSessionId != sid) return;
        if (message is! EventToUI_Event) return;
        if (message.field0 == 'close') {
          _closeProbeSession();
          return;
        }
        Map<String, dynamic>? evt;
        try {
          final decoded = json.decode(message.field0);
          if (decoded is Map<String, dynamic>) evt = decoded;
        } catch (_) {
          return;
        }
        if (evt == null) return;
        final name = evt['name'];
        if (name == 'peer_info') {
          final newVer = (evt['version'] ?? '').toString();
          _closeProbeSession();
          final reachedTarget = newVer.isNotEmpty &&
              ((_latestVersion.isNotEmpty &&
                      versionCmp(newVer, _latestVersion) >= 0) ||
                  (_currentVersion.isNotEmpty && newVer != _currentVersion));
          if (reachedTarget) {
            _cancelTimers();
            if (!_disposed && mounted) {
              setState(() {
                _latestVersion = newVer;
                _stage = _RemoteUpdateStage.completed;
              });
            }
          }
        } else if (name == 'msgbox') {
          final type = (evt['type'] ?? '').toString();
          if (type != 'restarting' &&
              type != 'restarting-show' &&
              (evt['text'] ?? '').toString() != kMsgboxTextWaitingForImage) {
            _closeProbeSession();
          }
        }
      },
      onError: (_) => _closeProbeSession(),
      onDone: () => _closeProbeSession(),
    );
  }

  // ---------- UI Helpers ----------

  static int _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    double val = bytes.toDouble();
    int idx = 0;
    while (val >= 1024 && idx < units.length - 1) {
      val /= 1024;
      idx++;
    }
    return '${val.toStringAsFixed(idx == 0 ? 0 : 1)} ${units[idx]}';
  }

  String _platformLabel() {
    if (_platform == kPeerPlatformWindows) return 'Windows MSI';
    if (_platform == kPeerPlatformLinux) return 'Linux DEB';
    if (_platform.isNotEmpty) return _platform;
    return '远端设备';
  }

  bool get _isBusyStage =>
      _stage == _RemoteUpdateStage.connecting ||
      _stage == _RemoteUpdateStage.checking ||
      _stage == _RemoteUpdateStage.verifying ||
      _stage == _RemoteUpdateStage.waitingReconnect;

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final subtitleParts = <String>[
      widget.peerDisplayName,
      if (_platform.isNotEmpty) _platformLabel(),
      if (_currentVersion.isNotEmpty) 'v$_currentVersion',
    ];
    return DesktopDialogShell(
      icon: Icons.system_update_alt_rounded,
      title: '远程升级被控端',
      subtitle: subtitleParts.join(' · '),
      badgeText: formatID(widget.peerId),
      badgeMonospace: true,
      width: 480,
      loading: _isBusyStage,
      onClose: _handleClosePressed,
      body: _buildBody(context, p),
      actions: _buildActions(),
    );
  }

  Widget _buildBody(BuildContext context, DesktopUiPalette p) {
    switch (_stage) {
      case _RemoteUpdateStage.connecting:
      case _RemoteUpdateStage.checking:
        return _buildStatusCard(
          p,
          icon: Icons.sync_rounded,
          tone: DesktopBadgeTone.primary,
          title: _stage == _RemoteUpdateStage.connecting
              ? '正在连接远端设备'
              : '正在检查远端可用更新',
          description: _message.isNotEmpty
              ? _message
              : '已建立安全连接，正在从官方更新源查询最新版本信息…',
        );

      case _RemoteUpdateStage.waitingAccept:
        return _buildStatusCard(
          p,
          icon: Icons.hourglass_top_rounded,
          tone: DesktopBadgeTone.warning,
          title: '等待远端确认连接',
          description: _message.isNotEmpty ? _message : '请在远端设备上同意连接请求。',
        );

      case _RemoteUpdateStage.passwordRequired:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '连接该远端设备以检查和执行远程升级前，需要验证访问密码。',
              style: TextStyle(fontSize: 12.5, color: p.body, height: 1.45),
            ),
            const SizedBox(height: 12),
            const DesktopFieldLabel('访问密码'),
            TextField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              autofocus: true,
              onSubmitted: (_) => _submitPassword(),
              style: TextStyle(fontSize: 13, color: p.title),
              decoration: desktopInputDecoration(
                context,
                hintText: '输入远端访问密码',
                prefixIcon: Icon(Icons.lock_outline_rounded,
                    size: 16, color: p.muted),
                suffixIcon: IconButton(
                  splashRadius: 16,
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 16,
                    color: p.muted,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
            ),
            const SizedBox(height: 10),
            DesktopCheckboxRow(
              value: _rememberPassword,
              label: '记住此设备密码',
              onChanged: (v) => setState(() => _rememberPassword = v),
            ),
            if (_passwordError.isNotEmpty) ...[
              const SizedBox(height: 10),
              DesktopErrorBanner(message: _passwordError),
            ],
          ],
        );

      case _RemoteUpdateStage.unsupported:
        return _buildStatusCard(
          p,
          icon: Icons.info_outline_rounded,
          tone: DesktopBadgeTone.warning,
          title: '当前远端暂不支持远程静默升级',
          description: _message,
        );

      case _RemoteUpdateStage.upToDate:
        return _buildStatusCard(
          p,
          icon: Icons.check_circle_outline_rounded,
          tone: DesktopBadgeTone.success,
          title: '远端已是最新版本',
          description: _currentVersion.isNotEmpty
              ? '远端当前运行 v$_currentVersion，无需升级。'
              : '远端客户端已是最新版本。',
        );

      case _RemoteUpdateStage.available:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.subtleSurface,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: p.border, width: 1),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '发现可用新版本',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: p.title,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (_currentVersion.isNotEmpty)
                              DesktopBadge(
                                text: 'v$_currentVersion',
                                tone: DesktopBadgeTone.neutral,
                                monospace: true,
                              ),
                            if (_currentVersion.isNotEmpty)
                              Icon(Icons.arrow_forward_rounded,
                                  size: 13, color: p.muted),
                            DesktopBadge(
                              text: 'v$_latestVersion',
                              tone: DesktopBadgeTone.primary,
                              monospace: true,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              const DesktopFieldLabel('版本更新说明'),
              Container(
                constraints: const BoxConstraints(maxHeight: 170),
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: p.recessedSurface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: p.border, width: 1),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _notes,
                    style: TextStyle(
                      fontSize: 12,
                      color: p.body,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: p.warningBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: p.warningBorder, width: 1),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(Icons.info_outline_rounded,
                        size: 14.5, color: p.warningFg),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '升级期间远端将直接从官方服务器下载并校验 SHA-256，安装完成后服务会自动重启并短暂断开连接。',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: p.warningFg,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );

      case _RemoteUpdateStage.downloading:
        final determinate = _totalBytes > 0;
        final progressValue = determinate
            ? (_downloadedBytes / _totalBytes).clamp(0.0, 1.0)
            : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _latestVersion.isNotEmpty
                        ? '远端正在下载 v$_latestVersion 安装包…'
                        : '远端正在下载安装包…',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: p.title,
                    ),
                  ),
                ),
                if (determinate)
                  DesktopBadge(
                    text: '$_percent%',
                    tone: DesktopBadgeTone.primary,
                    monospace: true,
                  ),
              ],
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                minHeight: 7,
                value: progressValue,
                backgroundColor: p.trackSurface,
                valueColor: const AlwaysStoppedAnimation<Color>(
                    DesktopUiPalette.accent),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    determinate
                        ? '${_formatBytes(_downloadedBytes)} / ${_formatBytes(_totalBytes)}'
                        : '正在建立下载连接…',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: p.muted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (_speedBps > 0)
                  Text(
                    '${_formatBytes(_speedBps)}/s',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: p.label,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
          ],
        );

      case _RemoteUpdateStage.verifying:
        return _buildStatusCard(
          p,
          icon: Icons.verified_user_outlined,
          tone: DesktopBadgeTone.primary,
          title: '正在校验安装包完整性',
          description: '远端正在核验安装包大小与 SHA-256 摘要，验证通过后将自动开始静默安装…',
        );

      case _RemoteUpdateStage.installing:
        return _buildStatusCard(
          p,
          icon: Icons.rocket_launch_outlined,
          tone: DesktopBadgeTone.primary,
          title: '远端正在静默安装并重启服务',
          description: _message.isNotEmpty
              ? _message
              : '安装包校验通过，远端正在执行静默更新。当前远程会话将短暂断开，并在服务重启后自动重连。',
        );

      case _RemoteUpdateStage.waitingReconnect:
        return _buildStatusCard(
          p,
          icon: Icons.autorenew_rounded,
          tone: DesktopBadgeTone.primary,
          title: '远端正在安装 v$_latestVersion 并重启服务',
          description:
              '安装包已通过 SHA-256 校验并启动后台静默安装，正在等待远端恢复在线（已等待 ${_reconnectElapsedSec}s）…\n您可以直接关闭此窗口，远端会在后台自行完成更新。',
        );

      case _RemoteUpdateStage.completed:
        return _buildStatusCard(
          p,
          icon: Icons.check_circle_rounded,
          tone: DesktopBadgeTone.success,
          title: '远端升级完成',
          description: _currentVersion.isNotEmpty && _latestVersion.isNotEmpty
              ? '远端服务已重启并恢复在线，版本已从 v$_currentVersion 升级至 v$_latestVersion。'
              : '远端客户端已完成升级并恢复在线。',
        );

      case _RemoteUpdateStage.cancelled:
        return _buildStatusCard(
          p,
          icon: Icons.cancel_outlined,
          tone: DesktopBadgeTone.neutral,
          title: '已取消远程升级',
          description: _message.isNotEmpty ? _message : '远端升级已中止，未修改远端当前安装。',
        );

      case _RemoteUpdateStage.error:
        return DesktopErrorBanner(
          message: _message.isNotEmpty ? _message : '远程升级过程中发生错误',
        );
    }
  }

  Widget _buildStatusCard(
    DesktopUiPalette p, {
    required IconData icon,
    required DesktopBadgeTone tone,
    required String title,
    required String description,
  }) {
    final Color bg;
    final Color border;
    final Color fg;
    switch (tone) {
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
      case DesktopBadgeTone.primary:
        bg = p.primaryBg;
        border = p.primaryBorder;
        fg = p.primaryFg;
        break;
      case DesktopBadgeTone.neutral:
        bg = p.subtleSurface;
        border = p.border;
        fg = p.label;
        break;
    }

    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: border, width: 1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 18, color: fg),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: p.title,
                  ),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  description,
                  style: TextStyle(
                    fontSize: 12,
                    color: p.body,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildActions() {
    switch (_stage) {
      case _RemoteUpdateStage.connecting:
      case _RemoteUpdateStage.checking:
      case _RemoteUpdateStage.waitingAccept:
        return [
          DesktopButton(
            label: '取消',
            onPressed: _handleClosePressed,
            variant: DesktopButtonVariant.secondary,
          ),
        ];

      case _RemoteUpdateStage.passwordRequired:
        return [
          DesktopButton(
            label: '取消',
            onPressed: _handleClosePressed,
            variant: DesktopButtonVariant.secondary,
          ),
          DesktopButton(
            label: '连接并检查',
            icon: Icons.arrow_forward_rounded,
            onPressed: _submitPassword,
            variant: DesktopButtonVariant.primary,
          ),
        ];

      case _RemoteUpdateStage.available:
        return [
          DesktopButton(
            label: '稍后再说',
            onPressed: _handleClosePressed,
            variant: DesktopButtonVariant.secondary,
          ),
          DesktopButton(
            label: '立即远程升级',
            icon: Icons.download_rounded,
            onPressed: _triggerInstall,
            variant: DesktopButtonVariant.primary,
          ),
        ];

      case _RemoteUpdateStage.downloading:
        return [
          DesktopButton(
            label: '取消下载',
            onPressed: _triggerCancelDownload,
            variant: DesktopButtonVariant.dangerOutline,
          ),
        ];

      case _RemoteUpdateStage.verifying:
        return [
          const DesktopButton(
            label: '正在校验…',
            onPressed: null,
            variant: DesktopButtonVariant.secondary,
          ),
        ];

      case _RemoteUpdateStage.waitingReconnect:
        return [
          DesktopButton(
            label: '后台完成并关闭',
            onPressed: _handleClosePressed,
            variant: DesktopButtonVariant.secondary,
          ),
        ];

      case _RemoteUpdateStage.cancelled:
      case _RemoteUpdateStage.error:
        return [
          DesktopButton(
            label: '关闭',
            onPressed: _handleClosePressed,
            variant: DesktopButtonVariant.secondary,
          ),
          DesktopButton(
            label: '重试',
            icon: Icons.refresh_rounded,
            onPressed: _retryFlow,
            variant: DesktopButtonVariant.primary,
          ),
        ];

      case _RemoteUpdateStage.unsupported:
      case _RemoteUpdateStage.upToDate:
      case _RemoteUpdateStage.installing:
      case _RemoteUpdateStage.completed:
        return [
          DesktopButton(
            label: '关闭',
            onPressed: _handleClosePressed,
            variant: DesktopButtonVariant.primary,
          ),
        ];
    }
  }
}
