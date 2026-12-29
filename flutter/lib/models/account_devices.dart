import 'dart:convert';

import 'package:get/get.dart';

import '../common.dart';
import '../utils/http_service.dart';
import 'peer_model.dart';
import 'platform_model.dart';

typedef DeviceJson = Map<String, dynamic>;

class AccountPeer extends Peer {
  final String owner;
  final bool mine;
  final bool enabled;
  final int scopes;
  final int? expires;

  AccountPeer(DeviceJson data)
      : owner = data['owner_name'] ?? '',
        mine = data['relation'] == 'owner',
        enabled = data['allow_account_conn'] == true,
        scopes = data['allowed_scopes'] ?? 0,
        expires = data['expires_at'],
        super.fromJson({...data, 'id': data['peer_id']}) {
    online = data['online'] == true;
  }

  AccountPeer.copy(AccountPeer other)
      : owner = other.owner,
        mine = other.mine,
        enabled = other.enabled,
        scopes = other.scopes,
        expires = other.expires,
        super.fromJson(other.toJson()) {
    online = other.online;
    ipAddresses = other.ipAddresses;
    tags = other.tags.toList();
  }

  String get path => 'devices/${Uri.encodeComponent(id)}';
  bool permits(int scope) =>
      (scopes & scope) != 0 &&
      (expires == null ||
          expires! * 1000 > DateTime.now().millisecondsSinceEpoch);
}

String get accountToken => bind.mainGetLocalOption(key: 'access_token');

String normalizePeerId(String id) {
  var cleaned = id.replaceAll(RegExp(r'\s'), '');
  if (cleaned.endsWith('/r') || cleaned.endsWith(r'\r')) {
    cleaned = cleaned.substring(0, cleaned.length - 2);
  }
  return cleaned;
}

String currentLocalPeerId() {
  final fromOwnership = normalizePeerId(localOwnership.id.value);
  if (fromOwnership.isNotEmpty) return fromOwnership;
  final fromServer = normalizePeerId(gFFI.serverModel.serverId.text);
  final placeholder = normalizePeerId(translate('Generating ...'));
  if (fromServer.isNotEmpty && fromServer != placeholder) {
    return fromServer;
  }
  return '';
}

bool isLocalPeerId(String peerId) {
  final target = normalizePeerId(peerId);
  if (target.isEmpty) return false;
  final local = currentLocalPeerId();
  return local.isNotEmpty && target == local;
}

String trimTrailingSlash(String url) =>
    url.trim().replaceFirst(RegExp(r'/+$'), '');

bool isPublicApiServer(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return true;
  final uri = Uri.tryParse(trimmed);
  final host = uri?.host.toLowerCase() ?? '';
  return host.isEmpty || host == 'rustdesk.com' || host.endsWith('.rustdesk.com');
}

Future<DeviceJson?> fetchClientServerConfig(
    String apiServer, String token) async {
  final api = trimTrailingSlash(apiServer);
  if (api.isEmpty || isPublicApiServer(api) || token.trim().isEmpty) {
    return null;
  }
  try {
    final response = await HttpService()
        .sendRequest(
          Uri.parse('$api/api/client-config'),
          HttpMethod.post,
          headers: {
            'Authorization': 'Bearer ${token.trim()}',
            'Content-Type': 'application/json',
          },
          body: '{}',
        )
        .timeout(const Duration(seconds: 5));
    if (response.statusCode != 200) return null;
    final data = jsonDecode(decode_http_response(response));
    if (data is Map) {
      return Map<String, dynamic>.from(data);
    }
  } catch (_) {}
  return null;
}

class DeviceListDenied implements Exception {
  const DeviceListDenied();
}

// Rust's pending HTTP responses are indexed by URL, including for PATCH/DELETE.
Future<void> _pending = Future.value();
Future<DeviceJson> deviceRequest(String path,
    {HttpMethod method = HttpMethod.get,
    DeviceJson? body,
    required String token}) {
  final request = _pending.then((_) async {
    final server = await bind.mainGetApiServer();
    if (token.isEmpty || token != accountToken) throw '请重新登录';
    final response = await HttpService().sendRequest(
        Uri.parse('$server/api/$path'), method,
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json'
        },
        body: body == null ? null : jsonEncode(body));
    if (token != accountToken) throw '登录账户已更改';
    if (response.statusCode == 401) {
      await gFFI.userModel.reset(resetOther: true);
      throw '登录已过期';
    }
    if (path == 'devices' && response.statusCode == 403) {
      throw const DeviceListDenied();
    }
    final data = jsonDecode(decode_http_response(response)) as DeviceJson;
    if (response.statusCode ~/ 100 != 2 || data['error'] != null) {
      throw data['error'] ?? 'HTTP ${response.statusCode}';
    }
    return data;
  });
  _pending = request.then<void>((_) {}, onError: (Object _) {});
  return request;
}

class LocalOwnership {
  final snapshot = Rxn<DeviceJson>();
  final busy = false.obs;
  final api = ''.obs;
  final id = ''.obs;
  final serverConfigVersion = 0.obs;
  int _generation = 0;

  Future<DeviceJson?> refresh() async {
    final generation = ++_generation;
    try {
      final server = await bind.mainGetApiServer();
      final peerId = await bind.mainGetMyId();
      if (generation == _generation) {
        api.value = server;
        id.value = peerId;
      }
      final data = jsonDecode(await bind.mainGetOption(key: 'account-state'))
          as DeviceJson;
      if (generation == _generation) snapshot.value = data;
      return data;
    } catch (_) {
      if (generation == _generation) snapshot.value = null;
      return null;
    }
  }

  Future<DeviceJson> action(DeviceJson request) async {
    if (busy.value) throw '正在更新本机归属';
    busy.value = true;
    try {
      await bind.mainSetLocalOption(
          key: 'account-action', value: jsonEncode(request));
      final result =
          jsonDecode(bind.mainGetLocalOption(key: 'account-action-result'))
              as DeviceJson;
      if (result['server_config'] is Map) {
        final cfg = Map<String, dynamic>.from(result['server_config']);
        final nextApi = (cfg['api_server'] ?? '').toString().trim();
        if (nextApi.isNotEmpty) {
          api.value = nextApi;
        }
        serverConfigVersion.value++;
      }
      if (result['accepted'] == true &&
          request['action'] != 'apply-server-config') {
        ++_generation;
        snapshot.value = {
          'bound_owner_id': result['owner_id'] ?? '',
          'bound_owner_name': result['owner_name'] ?? '',
          'allow_account_conn': result['allow_account_conn'] == true,
          'bind_epoch': result['bind_epoch'] ?? snapshot.value?['bind_epoch'],
        };
      }
      return result;
    } finally {
      busy.value = false;
    }
  }
}

final localOwnership = LocalOwnership();
