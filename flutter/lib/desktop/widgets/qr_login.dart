import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../common.dart';
import '../../common/hbbs/hbbs.dart';
import '../../common/hbbs/qr_login.dart';
import '../../models/platform_model.dart';
import 'account_ui_kit.dart';

/// One instance per visible QR tab and API origin. Switching tabs or editing
/// the server removes the widget, invalidating this generation of callbacks.
class DesktopQrLogin extends StatefulWidget {
  const DesktopQrLogin({
    super.key,
    required this.api,
    required this.onLogin,
    required this.onCancel,
  });

  final String api;
  final Future<void> Function(LoginResponse) onLogin;
  final VoidCallback onCancel;

  @override
  State<DesktopQrLogin> createState() => _DesktopQrLoginState();
}

class _DesktopQrLoginState extends State<DesktopQrLogin> {
  DesktopLoginCode? _request;
  Timer? _timer;
  Timer? _poll;
  int _generation = 0;
  int _seconds = 0;
  bool _scanned = false;
  String? _failure;
  String _device = '';

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  Future<void> _discard(DesktopLoginCode request, [String? lateToken]) async {
    try {
      if (lateToken != null && lateToken.isNotEmpty) {
        await request.server.revoke(lateToken);
      } else {
        await request.cancel();
      }
    } catch (_) {
      // Cancellation is best effort. An unredeemed request expires on hbbs.
      debugPrint('QR login cleanup did not complete');
    }
  }

  void _stop({bool cancel = true}) {
    _generation++;
    _timer?.cancel();
    _poll?.cancel();
    final request = _request;
    _request = null;
    if (cancel && request != null) unawaited(_discard(request));
  }

  void _fail(Object error, {bool cancel = true}) {
    _stop(cancel: cancel);
    setState(() {
      _failure = error is QrLoginError
          ? error.message
          : 'QR login is unavailable on this server';
    });
  }

  Future<void> _start() async {
    _stop();
    final generation = _generation;
    setState(() {
      _failure = null;
      _scanned = false;
    });
    try {
      final server = QrLoginServer(widget.api);
      final device =
          jsonDecode(bind.mainGetLoginDeviceInfo()) as Map<String, dynamic>;
      final id = await bind.mainGetMyId();
      if (generation != _generation) return;
      final elapsed = Stopwatch()..start();
      final request = await server.create(id, device);
      if (generation != _generation) {
        unawaited(_discard(request));
        return;
      }
      setState(() {
        _request = request;
        _seconds = request.seconds;
        final system = const {
          'windows': 'Windows',
          'linux': 'Linux',
          'macos': 'macOS'
        }[device['os']];
        _device = system == null
            ? device['name'] as String
            : "${device['name']} · $system";
      });
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        final remaining = request.seconds - elapsed.elapsed.inSeconds;
        if (remaining <= 0) {
          _fail(const QrLoginError('QR login request expired'));
        } else {
          setState(() => _seconds = remaining);
        }
      });
      _schedule(request, generation);
    } catch (e) {
      if (generation == _generation) _fail(e);
    }
  }

  void _schedule(DesktopLoginCode request, int generation) {
    // Schedule the next request only once its predecessor has completed.
    _poll = Timer(request.interval, () async {
      String? token;
      try {
        final data = await request.poll();
        token = data['access_token'] as String?;
        if (generation != _generation) {
          if (token != null) unawaited(_discard(request, token));
          return;
        }
        if (token != null) {
          final response = LoginResponse.fromJson(data);
          if (response.type != HttpType.kAuthResTypeToken ||
              token.isEmpty ||
              (response.user?.name ?? '').trim().isEmpty) {
            throw const QrLoginError('Invalid QR login request');
          }
          _timer?.cancel();
          _request = null;
          setState(() {});
          await widget.onLogin(response);
          return;
        }

        switch (data['state']) {
          case 'scanned':
            if (!_scanned) setState(() => _scanned = true);
            break;
          case 'pending':
            break;
          case 'denied':
            _fail(const QrLoginError('Login declined on the phone'),
                cancel: false);
            return;
          default:
            throw const QrLoginError('Invalid QR login request');
        }
        _schedule(request, generation);
      } catch (e) {
        if (token != null) unawaited(_discard(request, token));
        if (generation != _generation) return;
        if (e is QrLoginError && e.status == 429) {
          _schedule(request, generation);
        } else {
          _fail(e, cancel: e is! QrLoginError || e.status != 410);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final request = _request;
    final failure = _failure;
    if (failure != null) {
      return Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration:
              BoxDecoration(shape: BoxShape.circle, color: p.recessedSurface),
          child: Icon(
              failure == 'QR login request expired'
                  ? Icons.timer_off_outlined
                  : Icons.qr_code_2_rounded,
              size: 36,
              color: p.muted),
        ),
        const SizedBox(height: 15),
        Text(translate(failure),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, height: 1.5, color: p.title)),
        const SizedBox(height: 16),
        DesktopButton(
            label: translate('Refresh QR code'),
            icon: Icons.refresh,
            height: 36,
            variant: DesktopButtonVariant.primary,
            onPressed: _start),
      ]);
    }
    if (request == null) {
      return const Center(
          child: SizedBox.square(
              dimension: 28,
              child: CircularProgressIndicator(strokeWidth: 2.5)));
    }
    final time =
        '${(_seconds ~/ 60).toString().padLeft(2, '0')}:${(_seconds % 60).toString().padLeft(2, '0')}';
    final code = _scanned
        ? _verification(p, request.code, time)
        : _image(p, request.payload, time);
    final guide = _instructions(p, request);
    return LayoutBuilder(builder: (context, size) {
      if (size.maxWidth < 425) {
        return Column(mainAxisSize: MainAxisSize.min, children: [
          code,
          const SizedBox(height: 18),
          guide,
        ]);
      }
      return Row(children: [
        SizedBox(width: 200, child: code),
        const SizedBox(width: 28),
        Expanded(child: guide),
      ]);
    });
  }

  Widget _verification(DesktopUiPalette p, String code, String time) {
    return Container(
      width: 200,
      constraints: const BoxConstraints(minHeight: 196),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: p.recessedSurface,
          border: Border.all(color: p.border),
          borderRadius: BorderRadius.circular(14)),
      child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(translate('Verification digits'),
                textAlign: TextAlign.center,
                style: TextStyle(color: p.muted, fontSize: 13)),
            const SizedBox(height: 4),
            FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(code,
                    textDirection: TextDirection.ltr,
                    semanticsLabel: code.split('').join(' '),
                    style: TextStyle(
                        fontSize: 38,
                        color: p.primaryFg,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        letterSpacing: 6))),
            const SizedBox(height: 6),
            _timerLabel(p, time),
          ]),
    );
  }

  Widget _timerLabel(DesktopUiPalette p, String time) {
    return Text('${translate("Time left")} $time',
        textDirection: TextDirection.ltr,
        style: TextStyle(
            color: p.muted,
            fontSize: 12,
            fontFeatures: const [FontFeature.tabularFigures()]));
  }

  Widget _image(DesktopUiPalette p, String data, String time) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      RepaintBoundary(
          child: Container(
        decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: p.border),
            borderRadius: BorderRadius.circular(14),
            boxShadow: const [
              BoxShadow(
                  color: Color(0x0A0F172A),
                  blurRadius: 10,
                  offset: Offset(0, 2))
            ]),
        clipBehavior: Clip.antiAlias,
        child: QrImageView(
            data: data,
            version: QrVersions.auto,
            size: 194,
            semanticsLabel: translate('QR login'),
            padding: const EdgeInsets.all(19),
            backgroundColor: Colors.white),
      )),
      const SizedBox(height: 7),
      Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _timerLabel(p, time),
            TextButton.icon(
                onPressed: _start,
                style: TextButton.styleFrom(
                    foregroundColor: p.primaryFg,
                    minimumSize: const Size(0, 30),
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                icon: const Icon(Icons.refresh_rounded, size: 15),
                label: Text(translate('New code'),
                    style: const TextStyle(fontSize: 12))),
          ]),
    ]);
  }

  Widget _instructions(DesktopUiPalette p, DesktopLoginCode request) {
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!_scanned) ...[
            Row(children: [
              Icon(Icons.desktop_windows_outlined, size: 34, color: p.label),
              Icon(Icons.swap_horiz_rounded, size: 16, color: p.primaryFg),
              Icon(Icons.phone_android_outlined, size: 28, color: p.primaryFg),
            ]),
            const SizedBox(height: 14),
          ],
          Text(
              translate(_scanned
                  ? 'Waiting for phone approval'
                  : 'Scan with your phone'),
              style: TextStyle(
                  fontSize: 19, fontWeight: FontWeight.w700, color: p.title)),
          const SizedBox(height: 8),
          Text(
              translate(_scanned
                  ? 'Check both numbers and confirm on your phone'
                  : 'Open Settings in RustDesk on your signed-in Android phone. Scan this code and compare the digits.'),
              style: TextStyle(fontSize: 13, height: 1.6, color: p.body)),
          if (_scanned) ...[
            const SizedBox(height: 12),
            Divider(color: p.border, height: 1),
            _dataRow(p, 'Login device', _device),
            _dataRow(p, 'Server', request.server.origin),
            const SizedBox(height: 14),
            Wrap(spacing: 8, runSpacing: 6, children: [
              DesktopButton(
                  label: translate('Cancel'),
                  onPressed: widget.onCancel,
                  height: 36),
              DesktopButton(
                  label: translate('New code'),
                  height: 36,
                  variant: DesktopButtonVariant.softPrimary,
                  onPressed: _start),
            ]),
          ] else ...[
            Divider(color: p.border, height: 32),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.verified_user_outlined, size: 15, color: p.primaryFg),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(
                      translate(
                          'Only signs you in. Does not link this device or start remote control.'),
                      style: TextStyle(
                          fontSize: 12, height: 1.6, color: p.muted))),
            ]),
          ]
        ]);
  }

  Widget _dataRow(DesktopUiPalette p, String key, String value) {
    return Column(children: [
      Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            Flexible(
                flex: 2,
                child: Text(translate(key),
                    style: TextStyle(fontSize: 12, color: p.muted))),
            const SizedBox(width: 8),
            Expanded(
                flex: 5,
                child: Text(value,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.end,
                    style: TextStyle(fontSize: 12, color: p.title))),
          ])),
      Divider(color: p.border, height: 1),
    ]);
  }
}
