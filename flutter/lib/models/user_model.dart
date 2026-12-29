import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common/hbbs/hbbs.dart';
import 'package:flutter_hbb/models/ab_model.dart';
import 'package:get/get.dart';

import '../common.dart';
import '../utils/http_service.dart' as http;
import 'model.dart';
import 'platform_model.dart';

class UserModel {
  final RxString userName = ''.obs;
  final RxString displayName = ''.obs;
  final RxString avatar = ''.obs;
  final RxBool isAdmin = false.obs;
  final RxString networkError = ''.obs;
  // True when networkError carries a server-reported error rather than a
  // connectivity failure; netWorkErrorWidget hides the network tip then.
  final RxBool networkErrorFromServer = false.obs;
  bool get isLogin => userName.isNotEmpty;
  String get displayNameOrUserName =>
      displayName.value.trim().isEmpty ? userName.value : displayName.value;
  String get accountLabelWithHandle {
    final username = userName.value.trim();
    if (username.isEmpty) {
      return '';
    }
    final preferred = displayName.value.trim();
    if (preferred.isEmpty || preferred == username) {
      return username;
    }
    return '$preferred (@$username)';
  }

  WeakReference<FFI> parent;

  UserModel(this.parent) {
    userName.listen((p0) {
      // When user name becomes empty, show login button
      // When user name becomes non-empty:
      //  For _updateLocalUserInfo, network error will be set later
      //  For login success, should clear network error
      networkError.value = '';
    });
  }

  int _accountVersion = 0;
  String? _refreshingToken;
  bool _refreshAgain = false;

  String get _token => bind.mainGetLocalOption(key: 'access_token');

  void refreshCurrentUser() async {
    if (bind.isDisableAccount()) return;
    final token = _token;
    // Native HTTP responses are indexed by URL. Finish the pending request
    // before querying the same endpoint for a different account.
    if (_refreshingToken != null) {
      if (_refreshingToken != token) _refreshAgain = true;
      return;
    }
    networkError.value = '';
    networkErrorFromServer.value = false;
    if (token.isEmpty) {
      await updateOtherModels();
      return;
    }
    _refreshingToken = token;
    final version = _accountVersion;
    bool current() => version == _accountVersion && token == _token;
    try {
      _updateLocalUserInfo();
      final url = await bind.mainGetApiServer();
      final body = {
        'id': await bind.mainGetMyId(),
        'uuid': await bind.mainGetUuid()
      };
      if (!current()) return;
      final response = await http.post(Uri.parse('$url/api/currentUser'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token'
          },
          body: json.encode(body));
      if (!current()) return;
      final status = response.statusCode;
      if (status == 401 || status == 400) {
        await reset(resetOther: status == 401);
        return;
      }
      final data = json.decode(decode_http_response(response));
      final error = data['error'];
      if (error != null) {
        // The only failure known to come from the server itself, so the
        // check-your-network tip does not apply. Flag before the message is
        // set in the catch below so rebuilds read a consistent pair.
        networkErrorFromServer.value = true;
        throw error;
      }

      final user = UserPayload.fromJson(data);
      await _parseAndUpdateUser(user);
    } catch (e) {
      if (!current()) return;
      debugPrint('Failed to refreshCurrentUser: $e');
      // Surface failures in the address book / group tabs, which offer a
      // retry. Anything not flagged above -- transport errors, non-JSON or
      // unexpected-schema bodies (e.g. a filter's block page) -- keeps the
      // check-your-network tip.
      if (networkError.value.isEmpty) {
        networkError.value = e.toString();
      }
    } finally {
      _refreshingToken = null;
      if (_refreshAgain) {
        _refreshAgain = false;
        refreshCurrentUser();
      } else if (current()) {
        await updateOtherModels();
      }
    }
  }

  static Map<String, dynamic>? getLocalUserInfo() {
    final userInfo = bind.mainGetLocalOption(key: 'user_info');
    if (userInfo == '') {
      return null;
    }
    try {
      return json.decode(userInfo);
    } catch (e) {
      debugPrint('Failed to get local user info "$userInfo": $e');
    }
    return null;
  }

  _updateLocalUserInfo() {
    final userInfo = getLocalUserInfo();
    if (userInfo != null) {
      userName.value = (userInfo['name'] ?? '').toString();
      displayName.value = (userInfo['display_name'] ?? '').toString();
      avatar.value = (userInfo['avatar'] ?? '').toString();
    }
  }

  Future<void> reset({bool resetOther = false}) async {
    final version = ++_accountVersion;
    await bind.mainSetLocalOption(key: 'access_token', value: '');
    if (version != _accountVersion || _token.isNotEmpty) return;
    await bind.mainSetLocalOption(key: 'user_info', value: '');
    if (version != _accountVersion || _token.isNotEmpty) return;
    isAdmin.value = false;
    userName.value = '';
    displayName.value = '';
    avatar.value = '';
    if (resetOther) {
      await gFFI.groupModel.reset();
      if (version == _accountVersion && _token.isEmpty) {
        await gFFI.abModel.reset();
      }
    }
  }

  Future<void> _parseAndUpdateUser(UserPayload user) async {
    userName.value = user.name;
    displayName.value = user.displayName;
    avatar.value = user.avatar;
    isAdmin.value = user.isAdmin;
    await bind.mainSetLocalOption(key: 'user_info', value: jsonEncode(user));
    if (isWeb) {
      // ugly here, tmp solution
      await bind.mainSetLocalOption(
          key: 'verifier', value: user.verifier ?? '');
    }
  }

  // update ab and group status
  static Future<void> updateOtherModels() async {
    await Future.wait([
      gFFI.abModel.pullAb(force: ForcePullAb.listAndCurrent, quiet: false),
      gFFI.groupModel.pull()
    ]);
  }

  Future<void> logOut({String? apiServer}) async {
    final token = _token;
    final version = _accountVersion;
    bool current() => version == _accountVersion && token == _token;
    final tag = gFFI.dialogManager.showLoading(translate('Waiting'));
    try {
      final url = apiServer ?? await bind.mainGetApiServer();
      if (!current()) return;
      final authHeaders = getHttpHeaders();
      authHeaders['Content-Type'] = "application/json";
      await http
          .post(Uri.parse('$url/api/logout'),
              body: jsonEncode({
                'id': await bind.mainGetMyId(),
                'uuid': await bind.mainGetUuid(),
              }),
              headers: authHeaders)
          .timeout(Duration(seconds: 2));
    } catch (e) {
      debugPrint("request /api/logout failed: err=$e");
    } finally {
      try {
        if (current()) await reset(resetOther: true);
      } finally {
        gFFI.dialogManager.dismissByTag(tag);
      }
    }
  }

  /// throw [RequestException]
  Future<LoginResponse> login(LoginRequest loginRequest,
      {String? apiServer}) async {
    final override = (apiServer ?? '').trim().replaceFirst(RegExp(r'/+$'), '');
    final url = override.isNotEmpty ? override : await bind.mainGetApiServer();
    final resp = await http.post(Uri.parse('$url/api/login'),
        body: jsonEncode(loginRequest.toJson()));

    final Map<String, dynamic> body;
    try {
      body = jsonDecode(decode_http_response(resp));
    } catch (e) {
      debugPrint("Failed to decode login response");
      if (resp.statusCode == 401 || resp.statusCode == 403) {
        throw RequestException(resp.statusCode, 'Wrong credentials');
      }
      rethrow;
    }
    if (resp.statusCode != 200) {
      throw RequestException(resp.statusCode, body['error'] ?? '');
    }
    if (body['error'] != null) {
      throw RequestException(0, body['error']);
    }

    // Wait for the login dialog to verify and persist the API origin before
    // publishing this account to the device list or other observers.
    return LoginResponse.fromJson(body);
  }

  Future<void> storeLogin(LoginResponse response) async {
    final token = response.access_token;
    if (response.type != HttpType.kAuthResTypeToken ||
        token == null ||
        token.isEmpty) {
      throw const FormatException('Invalid login response');
    }
    final version = ++_accountVersion;
    await bind.mainSetLocalOption(key: 'access_token', value: token);
    if (version != _accountVersion || token != _token) return;
    final user = response.user;
    if (user != null) {
      await _parseAndUpdateUser(user);
    } else {
      refreshCurrentUser();
    }
  }

  LoginResponse getLoginResponseFromAuthBody(Map<String, dynamic> body) {
    final LoginResponse loginResponse;
    try {
      loginResponse = LoginResponse.fromJson(body);
    } catch (e) {
      debugPrint("login: jsonDecode LoginResponse failed: ${e.toString()}");
      rethrow;
    }

    final isLogInDone = loginResponse.type == HttpType.kAuthResTypeToken &&
        loginResponse.access_token != null;
    if (isLogInDone && loginResponse.user != null) {
      ++_accountVersion;
      unawaited(_parseAndUpdateUser(loginResponse.user!));
    }

    return loginResponse;
  }

  /// Throws on network failures, non-success responses, and invalid response
  /// data. Returns an empty list when no API server is configured or a
  /// successful response contains no third-party login options.
  static Future<List<dynamic>> queryOidcLoginOptions(
      {String? apiServer}) async {
    final override = (apiServer ?? '').trim().replaceFirst(RegExp(r'/+$'), '');
    final url = override.isNotEmpty ? override : await bind.mainGetApiServer();
    if (url.trim().isEmpty) return [];
    final resp = await http.get(Uri.parse('$url/api/login-options'));
    const successStatusCodeStart = 200;
    const successStatusCodeEnd = 300;
    if (resp.statusCode < successStatusCodeStart ||
        resp.statusCode >= successStatusCodeEnd) {
      throw RequestException(
          resp.statusCode, resp.reasonPhrase ?? 'Request failed');
    }
    final List<String> ops = [];
    for (final item in jsonDecode(resp.body)) {
      ops.add(item as String);
    }
    for (final item in ops) {
      if (item.startsWith('common-oidc/')) {
        return jsonDecode(item.substring('common-oidc/'.length));
      }
    }
    return ops
        .where((item) => item.startsWith('oidc/'))
        .map((item) => {'name': item.substring('oidc/'.length)})
        .toList();
  }
}
