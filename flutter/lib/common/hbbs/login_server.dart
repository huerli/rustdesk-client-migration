import 'dart:convert';

import '../../common.dart';
import '../../consts.dart';
import '../../models/account_devices.dart';
import '../../models/platform_model.dart';
import 'hbbs.dart';
import 'qr_login.dart';

/// Keep the proposed login server separate from the active API until the new
/// login succeeds. Opening or cancelling a dialog must not change networking.
class LoginServer {
  final String current;
  final String suggested;

  const LoginServer._(this.current, this.suggested);

  static Future<LoginServer> load() async {
    return fromCurrent(await bind.mainGetApiServer());
  }

  /// Present the same proposed endpoint in settings and in a fresh login.
  /// Viewing it does not update any configured server or redirect a session.
  static LoginServer fromCurrent(String raw) {
    final current = trimTrailingSlash(raw);
    if ((!isDesktop && !isAndroid) ||
        bind.isDisableAccount() ||
        bind.mainGetBuildinOption(key: kOptionHideAccountPasswordLogin) ==
            'Y') {
      return LoginServer._(current, current);
    }
    final suggested = suggestLoginServer(current,
        configuredApi: bind.mainGetOptionSync(key: 'api-server').trim(),
        idServer:
            bind.mainGetOptionSync(key: 'custom-rendezvous-server').trim(),
        signedIn: accountToken.isNotEmpty);
    return LoginServer._(current, suggested);
  }

  /// Apply the account service's public connection settings without binding
  /// this peer. Existing manual network settings on the same service win.
  Future<bool> prepare(String api, LoginResponse response) async {
    if (!isDesktop && !isAndroid) return false;
    api = trimTrailingSlash(api);
    final active = trimTrailingSlash(await bind.mainGetApiServer());
    if (active != api && (active != current || accountToken.isNotEmpty)) {
      throw const QrLoginError(
          'The login server changed. Please sign in again.');
    }
    if (isPublicApiServer(api)) {
      if (api != active) {
        throw const QrLoginError('Could not save the login server');
      }
      return false;
    }
    if (isAndroid && active == api) return false;

    final cfg = response.server_config ??
        await fetchClientServerConfig(api, response.access_token!);
    final old = ServerConfig.fromOptions(jsonDecode(bind.mainGetOptionsSync()));
    final keep = api == suggested || api == active;
    String choose(String value, String key) {
      if (keep && value.isNotEmpty) return value;
      final field = cfg?[key];
      if (field == null) return '';
      if (field is! String) {
        throw const QrLoginError('Could not save the login server');
      }
      return field.trim();
    }

    final id = choose(old.idServer, 'id_server');
    final relay = choose(old.relayServer, 'relay_server');
    final key = choose(old.key, 'key');
    if (active == api &&
        old.idServer == id &&
        old.relayServer == relay &&
        old.key == key) return false;

    var changed = true;
    if (isDesktop) {
      final result = await localOwnership.action({
        'action': 'apply-server-config',
        'api_server': api,
        'id_server': id,
        'relay_server': relay,
        'key': key,
      });
      if (result['accepted'] != true) {
        throw const QrLoginError('Could not save the login server');
      }
      changed = result['changed'] == true;
    } else {
      bool validKey(String key) {
        try {
          return base64Decode(key).length == 32;
        } on FormatException {
          return false;
        }
      }

      if (id.isEmpty ||
          id.contains(RegExp(r'[\s/@?#\\]')) ||
          relay.contains(RegExp(r'[\s/@?#\\]')) ||
          !validKey(key)) {
        throw const QrLoginError('Could not save the login server');
      }
      // Only fill empty fields. Do not rewrite Android permission options.
      if (old.key != key) await bind.mainSetOption(key: 'key', value: key);
      if (old.relayServer != relay) {
        await bind.mainSetOption(key: 'relay-server', value: relay);
      }
      if (old.idServer != id) {
        await bind.mainSetOption(key: 'custom-rendezvous-server', value: id);
      }
      await bind.mainSetOption(key: 'api-server', value: api);
    }
    if (trimTrailingSlash(await bind.mainGetApiServer()) != api) {
      throw const QrLoginError('Could not save the login server');
    }
    return changed;
  }
}
