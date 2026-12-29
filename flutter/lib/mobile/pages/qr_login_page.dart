import 'dart:async';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/hbbs/qr_login.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/login.dart';
import '../../models/account_devices.dart';
import '../../models/platform_model.dart';
import '../widgets/account_ui.dart';

class QrLoginPage extends StatefulWidget {
  const QrLoginPage(this.payload, {super.key});
  final String payload;

  @override
  State<QrLoginPage> createState() => _QrLoginPageState();
}

class _QrLoginPageState extends State<QrLoginPage> {
  PhoneLoginRequest? _request;
  String _token = '';
  String? _error;
  QrServerMismatch? _mismatch;
  bool? _decision;
  bool _sending = false;
  bool _needsLogin = false;
  Timer? _expiry;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  @override
  void dispose() {
    _expiry?.cancel();
    super.dispose();
  }

  Future<QrLoginServer> _currentServer() async {
    final api = await bind.mainGetApiServer();
    if (_token.isEmpty ||
        accountToken != _token ||
        !gFFI.userModel.isLogin ||
        bind.isDisableAccount()) {
      throw const QrLoginError('Sign in on your phone and scan again', 401);
    }
    return QrLoginServer(api);
  }

  void _fail(Object error) {
    if (!mounted) return;
    _expiry?.cancel();
    setState(() {
      _sending = false;
      if (error is QrServerMismatch) _mismatch = error;
      _needsLogin = error is QrLoginError &&
          error.status == 401 &&
          accountToken.isEmpty &&
          !bind.isDisableAccount();
      _error = error is QrLoginError
          ? error.message
          : 'QR login is unavailable on this server';
    });
  }

  Future<void> _scan() async {
    try {
      _token = accountToken;
      final server = await _currentServer();
      if (!mounted) return;
      final request = await server.scan(widget.payload, _token);
      if (!mounted) return;
      setState(() => _request = request);
      _expiry = Timer(Duration(seconds: request.seconds),
          () => _fail(const QrLoginError('QR login request expired')));
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _answer(bool approve) async {
    final request = _request;
    if (request == null || _sending || _decision != null || _error != null) {
      return;
    }
    setState(() => _sending = true);
    try {
      final server = await _currentServer();
      if (!mounted || _error != null) return;
      if (server.origin != request.server.origin) {
        throw const QrLoginError(
            'The login server changed. Please sign in again.');
      }
      _expiry?.cancel();
      await request.answer(_token, approve: approve);
      if (mounted) {
        setState(() {
          _sending = false;
          _decision = approve;
        });
      }
    } catch (e) {
      _fail(e);
    }
  }

  Widget _result(ClientPalette p) {
    final accepted = _decision == true;
    final mismatch = _mismatch;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Icon(accepted ? Icons.check_circle_outline : Icons.info_outline,
          size: 50, color: accepted ? p.successFg : p.warningFg),
      const SizedBox(height: 16),
      Text(
          translate(_error ??
              (accepted
                  ? 'Login approved. Check your computer.'
                  : 'Login declined on the phone')),
          style: TextStyle(
              color: p.title,
              fontSize: 17,
              fontWeight: FontWeight.w600,
              height: 1.4),
          textAlign: TextAlign.center),
      if (mismatch != null) ...[
        const SizedBox(height: 16),
        _detail(p, 'Computer', mismatch.computer),
        Divider(height: 1, color: p.border),
        _detail(p, 'Phone', mismatch.phone),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final request = _request;
    final p = ClientPalette.of(context);
    final finished = _error != null || _decision != null;
    return PopScope(
      canPop: !_sending,
      child: AccountActionPage(
        title: translate('QR login'),
        actions: finished
            ? [
                AccountAction(translate(_needsLogin ? 'Login' : 'Done'),
                    onPressed: () {
                  Navigator.of(context).pop();
                  if (_needsLogin) loginDialog();
                }),
              ]
            : request == null
                ? const []
                : [
                    if (_sending) const LinearProgressIndicator(),
                    AccountAction(translate('Confirm login'),
                        onPressed: _sending ? null : () => _answer(true)),
                    const SizedBox(height: 4),
                    TextButton(
                        onPressed: _sending ? null : () => _answer(false),
                        style: TextButton.styleFrom(
                            foregroundColor: p.danger,
                            minimumSize: const Size(0, 48)),
                        child: Text(translate('Decline this login'))),
                  ],
        child: finished
            ? _result(p)
            : request == null
                ? const CircularProgressIndicator()
                : _details(p, request),
      ),
    );
  }

  bool get _compact => MediaQuery.sizeOf(context).height < 740;

  Widget _details(ClientPalette p, PhoneLoginRequest request) {
    final compact = _compact;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Stack(clipBehavior: Clip.none, children: [
        Icon(Icons.desktop_windows_outlined,
            size: compact ? 32 : 42, color: p.label),
        Positioned(
            right: -6,
            bottom: 1,
            child: CircleAvatar(
              backgroundColor: p.surface,
              radius: 12,
              child: Icon(Icons.check_circle_outline,
                  size: 21, color: p.primaryFg),
            )),
      ]),
      SizedBox(height: compact ? 6 : 10),
      Text(translate('Confirm computer login'),
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 19, fontWeight: FontWeight.w700, color: p.title)),
      SizedBox(height: compact ? 3 : 6),
      Text(translate('Check the four digits on your computer'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, height: 1.5, color: p.muted)),
      Container(
        width: double.infinity,
        margin: EdgeInsets.symmetric(vertical: compact ? 9 : 16),
        padding:
            EdgeInsets.symmetric(horizontal: 16, vertical: compact ? 7 : 12),
        decoration: BoxDecoration(
            color: p.recessedSurface, borderRadius: BorderRadius.circular(14)),
        child: Column(children: [
          Text(translate('Verification digits'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: p.label)),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(request.code,
                textDirection: TextDirection.ltr,
                semanticsLabel: request.code.split('').join(' '),
                style: TextStyle(
                    fontSize: 38,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    letterSpacing: 7,
                    color: p.primaryFg,
                    height: 1.15)),
          ),
        ]),
      ),
      _detail(p, 'Login device', request.name),
      Divider(height: 1, color: p.border),
      _detail(p, 'Operating system', request.system),
      Divider(height: 1, color: p.border),
      _detail(p, 'Login account', gFFI.userModel.accountLabelWithHandle),
      Divider(height: 1, color: p.border),
      _detail(p, 'Server', request.server.origin),
      Container(
        padding: EdgeInsets.all(compact ? 9 : 12),
        margin: EdgeInsets.only(top: compact ? 7 : 12),
        decoration: BoxDecoration(
            color: p.recessedSurface, borderRadius: BorderRadius.circular(12)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.shield_outlined, size: 16, color: p.warningFg),
          const SizedBox(width: 8),
          Expanded(
              child: Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: translate('Only approve your own request.'),
                        style: TextStyle(
                            fontWeight: FontWeight.w600, color: p.title)),
                    const TextSpan(text: ' '),
                    TextSpan(
                        text: translate(
                            'Reject unfamiliar requests. This only signs you in, without linking the device or starting remote control.')),
                  ]),
                  style: TextStyle(fontSize: 12, height: 1.55, color: p.body))),
        ]),
      ),
    ]);
  }

  Widget _detail(ClientPalette p, String label, String value) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: _compact ? 6 : 11),
      child: Row(children: [
        Flexible(
            flex: 2,
            fit: FlexFit.tight,
            child: Text(translate(label),
                style: TextStyle(fontSize: 13, color: p.muted))),
        const SizedBox(width: 10),
        Expanded(
            flex: 4,
            child: Text(value,
                textAlign: TextAlign.end,
                textDirection: TextDirection.ltr,
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: p.title))),
      ]),
    );
  }
}
