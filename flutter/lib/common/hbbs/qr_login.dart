import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

const defaultLoginServer = 'https://huerli.cn';
const qrLoginPrefix = 'rustdesk-login=';

// Only suggest the new origin for a fresh login. Existing sessions must keep
// using the API that issued their token, including on startup and logout.
String suggestLoginServer(String current,
    {required String configuredApi,
    required String idServer,
    required bool signedIn}) {
  if (signedIn || configuredApi.isNotEmpty || current.isEmpty) return current;
  if (idServer.isEmpty && current == 'https://admin.rustdesk.com') {
    return defaultLoginServer;
  }
  for (final host in const ['huerli.cn', '64.81.112.231']) {
    if ((idServer == host || idServer == '$host:21116') &&
        current == 'http://$host:21114') {
      return defaultLoginServer;
    }
  }
  return current;
}

class QrLoginError implements Exception {
  final String message;
  final int status;
  const QrLoginError(this.message, [this.status = 0]);
}

class QrServerMismatch extends QrLoginError {
  final String computer;
  final String phone;
  const QrServerMismatch(this.computer, this.phone)
      : super('The computer and phone use different login servers');
}

const _invalid = QrLoginError('Invalid QR login request');
const _expired = QrLoginError('QR login request expired', 410);
const _unavailable = QrLoginError('QR login is unavailable on this server');
final _secret = RegExp(r'^[A-Za-z0-9_-]{43}$');
final _digits = RegExp(r'^[0-9]{4}$');

String _field(Map<String, dynamic> value, String key, RegExp format) {
  final s = value[key];
  if (s is! String || !format.hasMatch(s)) throw _invalid;
  return s;
}

int _lifetime(Map<String, dynamic> value) {
  final seconds = value['expires_in'];
  if (seconds is! int || seconds > 120) throw _invalid;
  if (seconds < 1) throw _expired;
  return seconds;
}

Duration _pollInterval(Object? seconds) {
  if (seconds is! int) throw _invalid;
  return Duration(seconds: seconds.clamp(2, 10).toInt());
}

String _deviceField(Map<String, dynamic> data, String key) {
  final device = data['deviceInfo'];
  if (device is! Map<String, dynamic>) throw _invalid;
  final field = device[key];
  if (field is! String) throw _invalid;
  return field;
}

class DesktopLoginCode {
  final String _request;
  final String _deviceCode;
  final String code;
  final int seconds;
  final Duration interval;
  final QrLoginServer server;

  DesktopLoginCode._(this.server, Map<String, dynamic> data)
      : _request = _field(data, 'request_id', _secret),
        _deviceCode = _field(data, 'device_code', _secret),
        code = _field(data, 'code', _digits),
        seconds = _lifetime(data),
        interval = _pollInterval(data['interval']) {
    if (_request == _deviceCode) throw _invalid;
  }

  // The device code is private to the computer and never leaves it in a QR.
  String get payload => '${qrLoginPrefix}1|${server.origin}|$_request';

  Future<Map<String, dynamic>> poll() => server._post('poll', {
        'request_id': _request,
        'device_code': _deviceCode,
      });

  Future<void> cancel() async {
    await server._post('cancel', {
      'request_id': _request,
      'device_code': _deviceCode,
    });
  }
}

class PhoneLoginRequest {
  final String _request;
  final String code;
  final String name;
  final String system;
  final int seconds;
  final QrLoginServer server;

  PhoneLoginRequest._(this.server, this._request, Map<String, dynamic> data)
      : code = _field(data, 'code', _digits),
        seconds = _lifetime(data),
        name = _deviceField(data, 'name'),
        system = const {
              'windows': 'Windows',
              'linux': 'Linux',
              'macos': 'macOS'
            }[_deviceField(data, 'os')] ??
            (throw _invalid) {
    if (name.trim().isEmpty ||
        name.length > 192 ||
        name.contains(
            RegExp(r'[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]'))) {
      throw _invalid;
    }
  }

  Future<void> answer(String token, {required bool approve}) async {
    final data = await server._post(
        approve ? 'confirm' : 'reject',
        {
          'request_id': _request,
          if (approve) 'code': code,
        },
        token: token);
    if (data['ok'] != true) throw _invalid;
  }
}

class QrLoginServer {
  final String origin;
  const QrLoginServer._(this.origin);

  static bool supports(String setting) {
    try {
      QrLoginServer(setting);
      return true;
    } on QrLoginError {
      return false;
    }
  }

  factory QrLoginServer(String setting) {
    final raw = setting.trim().replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(raw);
    // Plain HTTP is confined to loopback for a local hbbs.
    if (uri == null ||
        raw.length > 255 ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.path.isNotEmpty ||
        uri.hasFragment ||
        uri.hasQuery ||
        raw.contains(RegExp(r'[\s\\@%|]')) ||
        (uri.scheme != 'https' &&
            !(uri.scheme == 'http' &&
                (uri.host == '127.0.0.1' || uri.host == '::1'))) ||
        uri.port < 1 ||
        uri.port > 65535) {
      throw const QrLoginError('Use an HTTPS server for QR login');
    }
    return QrLoginServer._(uri.origin);
  }

  Future<DesktopLoginCode> create(
      String peerId, Map<String, dynamic> info) async {
    final response = await _post('create', {
      'id': peerId,
      'deviceInfo': {'name': info['name'], 'os': info['os']},
    });
    return DesktopLoginCode._(this, response);
  }

  Future<PhoneLoginRequest> scan(String payload, String token) async {
    final parts = payload.split('|');
    if (parts.length != 3 ||
        parts.first != '${qrLoginPrefix}1' ||
        !_secret.hasMatch(parts.last)) {
      throw _invalid;
    }
    // Never use a scanned URL as a request destination.
    if (parts[1] != origin) {
      final computer = QrLoginServer(parts[1]).origin;
      if (parts[1] != computer) throw _invalid;
      throw QrServerMismatch(computer, origin);
    }
    final data = await _post('scan', {'request_id': parts.last}, token: token);
    return PhoneLoginRequest._(this, parts.last, data);
  }

  Future<void> revoke(String token) async {
    await _post('logout', {}, token: token);
  }

  Future<Map<String, dynamic>> _post(String action, Map<String, dynamic> body,
      {String? token}) async {
    final path = action == 'logout' ? 'logout' : 'login/qr/$action';
    final request = http.Request('POST', Uri.parse('$origin/api/$path'))
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json; charset=utf-8'
      ..body = jsonEncode(body);
    if (token != null) {
      if (token.isEmpty) {
        throw const QrLoginError('Sign in on your phone and scan again');
      }
      request.headers['Authorization'] = 'Bearer $token';
    }
    // Bound the entire request, including reading the body. A client per call
    // lets a timeout close the underlying socket without affecting another tab.
    final client = http.Client();
    Future<Map<String, dynamic>> send() async {
      final response = await client.send(request);
      switch (response.statusCode) {
        case 200:
          break;
        case 401:
        case 403:
          throw const QrLoginError('Sign in on your phone and scan again', 401);
        case 409:
        case 410:
          throw _expired;
        case 429:
          throw const QrLoginError('Try again later', 429);
        default:
          throw _unavailable;
      }
      final bytes = <int>[];
      await for (final part in response.stream) {
        if (bytes.length + part.length > 65536) throw _invalid;
        bytes.addAll(part);
      }
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, dynamic>) throw _invalid;
      return json;
    }

    try {
      return await send().timeout(const Duration(seconds: 10));
    } on QrLoginError {
      rethrow;
    } catch (_) {
      throw _unavailable;
    } finally {
      client.close();
    }
  }
}
