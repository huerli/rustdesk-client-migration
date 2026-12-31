import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';

enum UpdateStage {
  idle,
  checking,
  current,
  unavailable,
  available,
  downloading,
  verifying,
  ready,
  session,
  permission,
  denied,
  installing,
  installed,
  cancelled,
  checkError,
  downloadError,
  invalid,
  expired,
  installError,
  permissionError,
}

/// One owner for the update across tabs and bottom sheets. Only a live
/// download subscribes to progress. A dismissed sheet owns no timers or jobs.
final androidUpdate = AndroidUpdateController();

class AndroidUpdateController extends ChangeNotifier {
  static const _progress = 'android_app_download';
  UpdateStage _stage = UpdateStage.idle;
  UpdateStage get stage => _stage;
  bool _dismissed = false;
  bool _observed = false;
  bool _cancelling = false;
  bool _requesting = false;
  bool get cancelling => _cancelling;
  bool get requesting => _requesting;
  bool allowed = false;
  String latest = '';
  String arch = '';
  String notes = '';
  String detail = '';
  int received = 0;
  int total = 0;

  bool get isTransfer =>
      stage == UpdateStage.downloading || stage == UpdateStage.verifying;

  bool get showBadge =>
      !_dismissed &&
      !const {
        UpdateStage.idle,
        UpdateStage.current,
        UpdateStage.unavailable,
        UpdateStage.checking,
        UpdateStage.checkError,
        UpdateStage.installed,
      }.contains(stage);

  bool get canDismiss => stage == UpdateStage.available;

  void dismiss() {
    _dismissed = true;
    notifyListeners();
  }

  void _show(UpdateStage value) {
    _stage = value;
    notifyListeners();
  }

  Future<Map<String, dynamic>> _call(String command, [String? arg]) async {
    try {
      final result =
          await gFFI.invokeMethodWithResult<String>('app_update_$command', arg);
      if (result != null) return jsonDecode(result) as Map<String, dynamic>;
    } catch (e) {
      debugPrint('Android update $command failed: $e');
    }
    return {'status': 'error'};
  }

  Future<void> initialize() async {
    if (!isAndroid || bind.isCustomClient()) return;
    final state = await _call('state');
    allowed = state['allowed'] == true;
    notifyListeners();
    if (stage != UpdateStage.idle) return;
    if (mainGetLocalBoolOptionSync(kOptionEnableCheckUpdate) &&
        state['busy'] == false) {
      await check(automatic: true);
    } else {
      await _call('cleanup');
    }
  }

  void openManual() {
    _observed = true;
    if (const {
          UpdateStage.idle,
          UpdateStage.current,
          UpdateStage.unavailable,
          UpdateStage.checkError,
          UpdateStage.expired,
          UpdateStage.installed,
          UpdateStage.available,
        }.contains(stage) &&
        !_requesting) {
      unawaited(check());
    }
  }

  Future<void> check({bool automatic = false}) async {
    if (isTransfer ||
        stage == UpdateStage.installing ||
        stage == UpdateStage.checking ||
        _requesting) return;
    _observed = !automatic;
    _dismissed = false;
    detail = '';
    _show(UpdateStage.checking);
    final data = await _call('check');
    if (_cancelling || data['status'] == 'cancelled') {
      _cancelling = false;
      _show(UpdateStage.idle);
      return;
    }
    latest = data['latest_version'] as String? ?? '';
    arch = (data['arch'] as String? ?? '').toUpperCase();
    final size = data['size'];
    total = size is int && size > 0 ? size : 0;
    notes = (data['notes'] as String? ?? '').trim();
    detail = (data['detail'] as String? ?? '').trim();
    switch (data['status']) {
      case 'available':
        _show(UpdateStage.available);
        break;
      case 'up-to-date':
        _show(UpdateStage.current);
        break;
      case 'no_release':
        _show(UpdateStage.unavailable);
        break;
      default:
        _show(_observed ? UpdateStage.checkError : UpdateStage.idle);
    }
  }

  Future<void> cancel() async {
    if (_cancelling ||
        (stage != UpdateStage.checking && stage != UpdateStage.downloading)) {
      return;
    }
    _cancelling = true;
    notifyListeners();
    try {
      await gFFI.invokeMethod('app_update_cancel');
    } catch (e) {
      debugPrint('Android update cancellation failed: $e');
    }
  }

  Future<void> download() async {
    if (_requesting ||
        !const {
          UpdateStage.available,
          UpdateStage.downloadError,
          UpdateStage.invalid,
        }.contains(stage)) return;
    received = 0;
    detail = '';
    _dismissed = false;
    _show(UpdateStage.downloading);
    platformFFI.registerEventHandler(_progress, _progress, (event) async {
      if (event['version'] != latest || _cancelling || !isTransfer) return;
      final bytes = (event['current'] as num?)?.toInt();
      final size = (event['total'] as num?)?.toInt();
      if (size != null && size > 0) total = size;
      if (bytes != null) received = bytes;
      if (event['verified'] == true || (total > 0 && received >= total)) {
        _show(UpdateStage.verifying);
      } else {
        notifyListeners();
      }
    }, replace: true);
    late final Map<String, dynamic> data;
    try {
      data = await _call('download', latest);
    } finally {
      platformFFI.unregisterEventHandler(_progress, _progress);
    }
    if (_cancelling || data['status'] == 'cancelled') {
      _cancelling = false;
      _show(UpdateStage.available);
      return;
    }
    detail = (data['detail'] as String? ?? '').trim();
    switch (data['status']) {
      case 'ready':
        total = (data['size'] as num?)?.toInt() ?? total;
        received = total;
        _show(UpdateStage.ready);
        break;
      case 'changed':
        _show(UpdateStage.expired);
        break;
      case 'invalid':
        _show(UpdateStage.invalid);
        break;
      default:
        _show(UpdateStage.downloadError);
    }
  }

  Future<void> install() async {
    if (_requesting ||
        !const {
          UpdateStage.ready,
          UpdateStage.session,
          UpdateStage.cancelled,
          UpdateStage.installError,
          UpdateStage.permission,
          UpdateStage.denied,
          UpdateStage.permissionError,
        }.contains(stage)) return;
    detail = '';
    _show(UpdateStage.installing);
    final data = await _call('install', latest);
    detail = (data['detail'] as String? ?? '').trim();
    if (data['status'] == 'permission') allowed = false;
    _show(const {
          'installed': UpdateStage.installed,
          'session': UpdateStage.session,
          'permission': UpdateStage.permission,
          'cancelled': UpdateStage.cancelled,
          'invalid': UpdateStage.invalid,
          'changed': UpdateStage.expired,
        }[data['status']] ??
        UpdateStage.installError);
  }

  Future<void> permission({bool continueInstall = false}) async {
    if (_requesting ||
        isTransfer ||
        stage == UpdateStage.checking ||
        stage == UpdateStage.installing) return;
    _requesting = true;
    notifyListeners();
    final data = await _call(continueInstall ? 'allow' : 'manage');
    _requesting = false;
    allowed = data['status'] == 'allowed';
    if (continueInstall) {
      if (allowed) {
        await install();
      } else {
        _show(data['status'] == 'denied'
            ? UpdateStage.denied
            : UpdateStage.permissionError);
      }
    } else {
      notifyListeners();
    }
  }
}
