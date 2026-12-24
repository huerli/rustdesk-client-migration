import 'dart:async';
import 'dart:convert';

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/hbbs/hbbs.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/user_model.dart';
import 'package:flutter_hbb/models/account_devices.dart';
import 'package:flutter_hbb/desktop/widgets/account_ownership.dart';
import 'package:flutter_hbb/desktop/widgets/account_ui_kit.dart';
import 'package:get/get.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../common.dart';
import '../../consts.dart';
import './dialog.dart';
import './oidc_auth_status.dart';

const kOpSvgList = [
  'github',
  'gitlab',
  'google',
  'apple',
  'okta',
  'facebook',
  'azure',
  'auth0',
  'microsoft'
];
const _requestingAccountAuth = 'Requesting account auth';
const _waitingAccountAuth = 'Waiting account auth';

class _OidcProviderBranding {
  final String label;
  final String iconKey;

  const _OidcProviderBranding({
    required this.label,
    required this.iconKey,
  });
}

_OidcProviderBranding _oidcProviderBranding(String op) {
  switch (op.toLowerCase()) {
    case 'azure':
      return _OidcProviderBranding(
        label: 'Microsoft',
        iconKey: 'microsoft',
      );
    default:
      return _OidcProviderBranding(
        label: {
              'github': 'GitHub',
              'gitlab': 'GitLab',
            }[op.toLowerCase()] ??
            toCapitalized(op),
        iconKey: op.toLowerCase(),
      );
  }
}

class _IconOP extends StatelessWidget {
  final String op;
  final String? icon;
  final EdgeInsets margin;
  const _IconOP(
      {Key? key,
      required this.op,
      required this.icon,
      this.margin = const EdgeInsets.symmetric(horizontal: 4.0)})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final svgFile =
        kOpSvgList.contains(op.toLowerCase()) ? op.toLowerCase() : 'default';
    return Container(
      margin: margin,
      child: icon == null
          ? SvgPicture.asset(
              'assets/auth-$svgFile.svg',
              width: 20,
            )
          : SvgPicture.string(
              icon!,
              width: 20,
            ),
    );
  }
}

class ButtonOP extends StatelessWidget {
  final String op;
  final RxString curOP;
  final String? icon;
  final Color primaryColor;
  final double height;
  final Function() onTap;
  final bool Function() canStartAuth;

  const ButtonOP({
    Key? key,
    required this.op,
    required this.curOP,
    required this.icon,
    required this.primaryColor,
    required this.height,
    required this.onTap,
    required this.canStartAuth,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final branding = _oidcProviderBranding(op);
    final buttonLabel = translate("Continue with {${branding.label}}");
    return Row(children: [
      Container(
        height: height,
        width: 200,
        child: Obx(() => ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: primaryColor,
            ).copyWith(elevation: ButtonStyleButton.allOrNull(0.0)),
            onPressed:
                curOP.value == 'rustdesk' || !canStartAuth() ? null : onTap,
            child: Row(
              children: [
                SizedBox(
                  width: 30,
                  child: _IconOP(
                    op: branding.iconKey,
                    icon: icon,
                    margin: EdgeInsets.only(right: 5),
                  ),
                ),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Center(child: Text(buttonLabel)),
                  ),
                ),
              ],
            ))),
      ),
    ]);
  }
}

class ConfigOP {
  final String op;
  final String? icon;
  ConfigOP({required this.op, required this.icon});
}

class _OidcAuthController {
  final RxString curOP = ''.obs;
  Future<void> _pendingOperation = Future<void>.value();
  int _authAttempt = 0;
  bool _closed = false;
  final _cancelInProgress = false.obs;

  bool _isCurrent(int authAttempt, String op) {
    return !_closed && authAttempt == _authAttempt && curOP.value == op;
  }

  Future<bool> start(String op) {
    if (!canStart()) {
      return Future<bool>.value(false);
    }
    final authAttempt = ++_authAttempt;
    curOP.value = op;
    // Web auth must start during the original user gesture so popups are allowed.
    if (isWeb) {
      return _startWeb(authAttempt, op);
    }
    final completer = Completer<bool>();
    _pendingOperation = _pendingOperation.then((_) async {
      if (!_isCurrent(authAttempt, op)) {
        completer.complete(false);
        return;
      }
      try {
        await bind.mainAccountAuthCancel();
        if (!_isCurrent(authAttempt, op)) {
          completer.complete(false);
          return;
        }
        await bind.mainAccountAuth(op: op, rememberMe: true);
        completer.complete(_isCurrent(authAttempt, op));
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<bool> _startWeb(int authAttempt, String op) async {
    await bind.mainAccountAuth(op: op, rememberMe: true);
    return _isCurrent(authAttempt, op);
  }

  bool canStart() {
    return !_closed && !_cancelInProgress.value;
  }

  Future<bool> cancelCurrent(String op) {
    if (!canStart() || curOP.value != op) {
      return Future<bool>.value(false);
    }
    final authAttempt = ++_authAttempt;
    final completer = Completer<bool>();
    _cancelInProgress.value = true;
    _pendingOperation = _pendingOperation.then((_) async {
      try {
        await bind.mainAccountAuthCancel();
        completer.complete(_isCurrent(authAttempt, op));
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        _cancelInProgress.value = false;
      }
    });
    return completer.future;
  }

  Future<void> _cancelBackend() async {
    try {
      await bind.mainAccountAuthCancel();
    } catch (error, stackTrace) {
      debugPrint('Failed to cancel account authentication $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }
    final hasActiveOidcAuth =
        curOP.value.isNotEmpty && curOP.value != 'rustdesk';
    _closed = true;
    _authAttempt++;
    curOP.value = '';
    if (hasActiveOidcAuth) {
      await _cancelBackend();
    }
    await _pendingOperation;
    if (hasActiveOidcAuth) {
      await _cancelBackend();
    }
  }
}

class WidgetOP extends StatefulWidget {
  final ConfigOP config;
  final RxString curOP;
  final Function(Map<String, dynamic>) cbLogin;
  final Future<bool> Function(String) startAuth;
  final Future<bool> Function(String) cancelAuth;
  final bool Function() canStartAuth;
  const WidgetOP({
    Key? key,
    required this.config,
    required this.curOP,
    required this.cbLogin,
    required this.startAuth,
    required this.cancelAuth,
    required this.canStartAuth,
  }) : super(key: key);

  @override
  State<StatefulWidget> createState() {
    return _WidgetOPState();
  }
}

class _WidgetOPState extends State<WidgetOP> {
  Timer? _updateTimer;
  bool _isAuthStatusQueryInFlight = false;
  int _authAttempt = 0;
  String _stateMsg = '';
  String _failedMsg = '';
  String _url = '';

  @override
  void dispose() {
    super.dispose();
    _updateTimer?.cancel();
  }

  _beginQueryState(int authAttempt) {
    _updateTimer?.cancel();
    unawaited(_runAuthStatusQuery(() => _updateState(authAttempt)));
    _updateTimer = Timer.periodic(Duration(seconds: 1), (timer) {
      unawaited(_runAuthStatusQuery(() => _updateState(authAttempt)));
    });
  }

  Future<void> _runAuthStatusQuery(Future<void> Function() query) async {
    if (_isAuthStatusQueryInFlight) {
      return;
    }
    _isAuthStatusQueryInFlight = true;
    try {
      await query();
    } finally {
      _isAuthStatusQueryInFlight = false;
    }
  }

  Future<void> _launchAuthUrl(String url) async {
    try {
      final launched = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        debugPrint('Failed to open OIDC authentication URL');
      }
    } catch (error, stackTrace) {
      debugPrint(
          'Failed to open OIDC authentication URL (${error.runtimeType})');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  Future<void> _copyAuthUrl(String url) async {
    try {
      await Clipboard.setData(ClipboardData(text: url));
      showToast(
        translate('Copied'),
      );
    } catch (error, stackTrace) {
      debugPrint(
          'Failed to copy OIDC authentication URL (${error.runtimeType})');
      debugPrintStack(stackTrace: stackTrace);
      showToast(translate('Failed'));
    }
  }

  void _runCurrentAuthUrlAction(
    int authAttempt,
    String authUrl,
    Future<void> Function(String) action,
  ) {
    if (!mounted ||
        authAttempt != _authAttempt ||
        widget.curOP.value != widget.config.op ||
        authUrl.isEmpty ||
        _url != authUrl) {
      return;
    }
    unawaited(action(authUrl));
  }

  void _invalidateAuthAttempt() {
    _authAttempt++;
    _url = '';
  }

  bool _isCurrentAuthAttempt(int authAttempt) {
    return mounted &&
        authAttempt == _authAttempt &&
        widget.curOP.value == widget.config.op;
  }

  Future<void> _handleAuthFailure(
    int authAttempt,
    Object error,
    String operation,
  ) async {
    debugPrint('Failed to $operation $error');
    if (!_isCurrentAuthAttempt(authAttempt)) {
      return;
    }
    _updateTimer?.cancel();
    setState(() => _failedMsg = 'Failed');
    try {
      final canceled = await widget.cancelAuth(widget.config.op);
      if (!canceled || !_isCurrentAuthAttempt(authAttempt)) {
        return;
      }
    } catch (cancelError, stackTrace) {
      debugPrint('Failed to cancel account authentication $cancelError');
      debugPrintStack(stackTrace: stackTrace);
      return;
    }
    setState(() {
      _invalidateAuthAttempt();
      widget.curOP.value = '';
    });
  }

  Future<void> _updateState(int authAttempt) {
    if (!mounted ||
        authAttempt != _authAttempt ||
        widget.curOP.value != widget.config.op) {
      _updateTimer?.cancel();
      return Future<void>.value();
    }
    return bind.mainAccountAuthResult().then<void>((result) {
      if (!mounted ||
          authAttempt != _authAttempt ||
          widget.curOP.value != widget.config.op ||
          result.isEmpty) {
        return;
      }
      final resultMap = jsonDecode(result);
      if (resultMap == null) {
        return;
      }
      final String backendStateMsg = resultMap['state_msg'];
      String failedMsg = resultMap['failed_msg'];
      final String? url = resultMap['url'];
      final stateMsg = backendStateMsg == _requestingAccountAuth &&
              (url == null || url.isEmpty)
          ? _waitingAccountAuth
          : backendStateMsg;
      final bool urlLaunched = (resultMap['url_launched'] as bool?) ?? false;
      final authBody = resultMap['auth_body'];
      if (authBody != null) {
        _updateTimer?.cancel();
        _invalidateAuthAttempt();
        widget.curOP.value = '';
        widget.cbLogin(authBody as Map<String, dynamic>);
        return;
      }
      final stateChanged = _stateMsg != stateMsg || _failedMsg != failedMsg;
      final newUrl = _url.isEmpty && url != null && url.isNotEmpty ? url : null;
      if (!stateChanged && newUrl == null) {
        return;
      }
      setState(() {
        _stateMsg = stateMsg;
        _failedMsg = failedMsg;
        if (newUrl != null) {
          _url = newUrl;
        }
        if (failedMsg.isNotEmpty) {
          _invalidateAuthAttempt();
          widget.curOP.value = '';
          _updateTimer?.cancel();
        }
      });
      if (newUrl != null && failedMsg.isEmpty && !urlLaunched) {
        unawaited(_launchAuthUrl(newUrl));
      }
    }).catchError(
      (e) => _handleAuthFailure(
        authAttempt,
        e,
        'query account authentication',
      ),
    );
  }

  int _resetState() {
    _updateTimer?.cancel();
    setState(() {
      _invalidateAuthAttempt();
      _stateMsg = _waitingAccountAuth;
      _failedMsg = '';
    });
    return _authAttempt;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ButtonOP(
          op: widget.config.op,
          curOP: widget.curOP,
          icon: widget.config.icon,
          primaryColor: str2color(widget.config.op, 0x7f),
          height: 36,
          canStartAuth: widget.canStartAuth,
          onTap: () async {
            if (!widget.canStartAuth()) {
              return;
            }
            final authAttempt = _resetState();
            try {
              final started = await widget.startAuth(widget.config.op);
              if (!started) {
                return;
              }
            } catch (e) {
              await _handleAuthFailure(
                authAttempt,
                e,
                'start account authentication',
              );
              return;
            }
            if (!mounted ||
                authAttempt != _authAttempt ||
                widget.curOP.value != widget.config.op) {
              return;
            }
            _beginQueryState(authAttempt);
          },
        ),
        Obx(() {
          if (widget.curOP.isNotEmpty &&
              widget.curOP.value != widget.config.op) {
            _failedMsg = '';
          }
          final authAttempt = _authAttempt;
          final authUrl = _url;
          return Offstage(
            offstage:
                _failedMsg.isEmpty && widget.curOP.value != widget.config.op,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (_stateMsg.isNotEmpty && _failedMsg.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8.0),
                    child: OidcAuthStatus(
                      message: translate(_stateMsg),
                      browserFallbackPrompt: translate(
                        "Browser didn't open? Use the url below to sign in.",
                      ),
                      authUrl: authUrl,
                      copyLabel: translate('Copy to clipboard'),
                      onCopy: authUrl.isEmpty
                          ? null
                          : () => _runCurrentAuthUrlAction(
                                authAttempt,
                                authUrl,
                                _copyAuthUrl,
                              ),
                    ),
                  ),
                if (_failedMsg.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8.0),
                    child: Builder(builder: (context) {
                      final errorColor = Theme.of(context).colorScheme.error;
                      final bgColor = Theme.of(context)
                          .colorScheme
                          .errorContainer
                          .withOpacity(0.3);
                      return Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8.0, vertical: 6.0),
                        decoration: BoxDecoration(
                          color: bgColor,
                          borderRadius: BorderRadius.circular(4.0),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.error_outline,
                                color: errorColor, size: 16),
                            const SizedBox(width: 6),
                            Flexible(
                              child: SelectableText(
                                translate(_failedMsg),
                                style:
                                    DefaultTextStyle.of(context).style.copyWith(
                                          fontSize: 13,
                                          color: errorColor,
                                        ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ),
              ],
            ),
          );
        }),
      ],
    );
  }
}

class LoginWidgetOP extends StatelessWidget {
  final List<ConfigOP> ops;
  final RxString curOP;
  final Function(Map<String, dynamic>) cbLogin;
  final Future<bool> Function(String) startAuth;
  final Future<bool> Function(String) cancelAuth;
  final bool Function() canStartAuth;

  LoginWidgetOP({
    Key? key,
    required this.ops,
    required this.curOP,
    required this.cbLogin,
    required this.startAuth,
    required this.cancelAuth,
    required this.canStartAuth,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    var children = ops
        .map((op) => [
              WidgetOP(
                config: op,
                curOP: curOP,
                cbLogin: cbLogin,
                startAuth: startAuth,
                cancelAuth: cancelAuth,
                canStartAuth: canStartAuth,
              ),
              const Divider(
                indent: 5,
                endIndent: 5,
              )
            ])
        .expand((i) => i)
        .toList();
    if (children.isNotEmpty) {
      children.removeLast();
    }
    return SingleChildScrollView(
        child: Container(
            width: 200,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: children,
            )));
  }
}

class LoginWidgetUserPass extends StatelessWidget {
  final TextEditingController username;
  final TextEditingController pass;
  final String? usernameMsg;
  final String? passMsg;
  final bool isInProgress;
  final RxString curOP;
  final Function() onLogin;
  final FocusNode? userFocusNode;
  const LoginWidgetUserPass({
    Key? key,
    this.userFocusNode,
    required this.username,
    required this.pass,
    required this.usernameMsg,
    required this.passMsg,
    required this.isInProgress,
    required this.curOP,
    required this.onLogin,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Padding(
        padding: EdgeInsets.all(0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const SizedBox(height: 8.0),
            DialogTextField(
                title: translate(DialogTextField.kUsernameTitle),
                controller: username,
                focusNode: userFocusNode,
                prefixIcon: DialogTextField.kUsernameIcon,
                errorText: usernameMsg),
            PasswordWidget(
              controller: pass,
              autoFocus: false,
              reRequestFocus: true,
              errorText: passMsg,
            ),
            // NOT use Offstage to wrap LinearProgressIndicator
            if (isInProgress) const LinearProgressIndicator(),
            const SizedBox(height: 12.0),
            FittedBox(
                child:
                    Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Container(
                height: 38,
                width: 200,
                child: Obx(() => ElevatedButton(
                      child: Text(
                        translate('Login'),
                        style: TextStyle(fontSize: 16),
                      ),
                      onPressed: curOP.value.isEmpty && !isInProgress
                          ? () {
                              onLogin();
                            }
                          : null,
                    )),
              ),
            ])),
          ],
        ));
  }
}

const kAuthReqTypeOidc = 'oidc/';

Future<bool?>? _activeLoginDialog;

// call this directly
Future<bool?> loginDialog({bool initialEnrollMode = false}) {
  final activeDialog = _activeLoginDialog;
  if (activeDialog != null) {
    return activeDialog;
  }
  final dialog = _openLoginDialogOnce(initialEnrollMode: initialEnrollMode);
  _activeLoginDialog = dialog;
  return dialog;
}

Future<bool?> _openLoginDialogOnce({bool initialEnrollMode = false}) async {
  try {
    return await _openLoginDialog(initialEnrollMode: initialEnrollMode);
  } finally {
    _activeLoginDialog = null;
  }
}

String _formatAccountActionError(Object err) {
  final msg = err.toString().trim();
  switch (msg) {
    case 'invalid_credentials':
      return '部署码 / Key 无效、已过期或已达使用上限';
    case 'rate_limited':
      return '尝试过于频繁，请稍后重试';
    case 'device_already_owned':
      return '该设备已归属其他账户';
    default:
      return msg;
  }
}

Future<bool?> _openLoginDialog({bool initialEnrollMode = false}) async {
  final ownership = isDesktop ? await localOwnership.refresh() : null;
  final currentApiRaw = isDesktop ? await bind.mainGetApiServer() : '';
  final initialSelfHostedApi =
      !isPublicApiServer(currentApiRaw) ? trimTrailingSlash(currentApiRaw) : '';
  final initiallyBound =
      ownership != null && (ownership['bound_owner_id'] ?? '') != '';
  var bindAfterLogin = isDesktop && !initiallyBound;
  final hideAccountPasswordLogin =
      bind.mainGetBuildinOption(key: kOptionHideAccountPasswordLogin) == 'Y';
  final canEnrollWithKey = isDesktop && !hideAccountPasswordLogin;
  var enrollMode = canEnrollWithKey && initialEnrollMode;
  final apiServerCtrl = TextEditingController(text: initialSelfHostedApi);
  final enrollTokenCtrl = TextEditingController();
  var username =
      TextEditingController(text: UserModel.getLocalUserInfo()?['name'] ?? '');
  var password = TextEditingController();
  final userFocusNode = FocusNode();
  Timer? focusTimer;
  if (!hideAccountPasswordLogin && !enrollMode && initialSelfHostedApi.isNotEmpty) {
    userFocusNode.requestFocus();
    focusTimer = Timer(const Duration(milliseconds: 100), userFocusNode.requestFocus);
  }

  String? apiServerMsg;
  String? enrollTokenMsg;
  String? usernameMsg;
  String? passwordMsg;
  var passwordVisible = false;
  var isInProgress = false;
  var provisionedServerChanged = false;
  var enrolledWithKey = false;
  final oidcAuth = _OidcAuthController();
  final curOP = oidcAuth.curOP;
  // Track hover state for the close icon (mobile / non-desktop fallback)
  bool isCloseHovered = false;

  final loginOptions = [].obs;
  final loginOptionsError = Rxn<Object>();
  final loginOptionsInProgress = hideAccountPasswordLogin.obs;
  fetchLoginOptions() async {
    loginOptionsInProgress.value = true;
    try {
      final apiOverride = trimTrailingSlash(apiServerCtrl.text);
      loginOptions.value = await UserModel.queryOidcLoginOptions(
          apiServer: apiOverride.isNotEmpty ? apiOverride : null);
      loginOptionsError.value = null;
    } catch (e) {
      debugPrint("queryOidcLoginOptions failed: $e");
      loginOptionsError.value = e;
    } finally {
      loginOptionsInProgress.value = false;
    }
  }

  if (hideAccountPasswordLogin || !isDesktop || initialSelfHostedApi.isNotEmpty) {
    Future.delayed(Duration.zero, fetchLoginOptions);
  }

  var listening = false;
  final res = await gFFI.dialogManager.show<bool>((setState, close, context) {
    if (!listening) {
      listening = true;
      apiServerCtrl.addListener(() {
        if (apiServerMsg != null) setState(() => apiServerMsg = null);
      });
      enrollTokenCtrl.addListener(() {
        if (enrollTokenMsg != null) setState(() => enrollTokenMsg = null);
      });
      username.addListener(() {
        if (usernameMsg != null) setState(() => usernameMsg = null);
      });
      password.addListener(() {
        if (passwordMsg != null) setState(() => passwordMsg = null);
      });
    }

    onDialogCancel() {
      isInProgress = false;
      close(false);
    }

    String? resolveApiInput({required bool requiredSelfHosted}) {
      final raw = trimTrailingSlash(apiServerCtrl.text);
      if (raw.isEmpty) {
        if (requiredSelfHosted) {
          setState(() => apiServerMsg = '请输入 API 服务器地址（如 https://域名 或 http://IP:21114）');
          return null;
        }
        return '';
      }
      if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
        setState(() => apiServerMsg = 'API 服务器须以 http:// 或 https:// 开头');
        return null;
      }
      final uri = Uri.tryParse(raw);
      if (uri == null || uri.host.isEmpty) {
        setState(() => apiServerMsg = 'API 服务器地址格式无效');
        return null;
      }
      if (requiredSelfHosted && isPublicApiServer(raw)) {
        setState(() => apiServerMsg = '请填写自建 API 服务器地址');
        return null;
      }
      return raw;
    }

    Future<void> applyServerConfigAfterAuth(
        String effectiveApi, String accessToken, Map<String, dynamic>? cfg) async {
      if (!isDesktop || effectiveApi.isEmpty || isPublicApiServer(effectiveApi)) {
        return;
      }
      var serverCfg = cfg;
      if (serverCfg == null ||
          (serverCfg['id_server'] ?? '').toString().trim().isEmpty ||
          (serverCfg['key'] ?? '').toString().trim().isEmpty) {
        serverCfg = await fetchClientServerConfig(effectiveApi, accessToken);
      }
      final idServer = (serverCfg?['id_server'] ?? '').toString().trim();
      final relayServer = (serverCfg?['relay_server'] ?? '').toString().trim();
      final key = (serverCfg?['key'] ?? '').toString().trim();
      final result = await localOwnership.action({
        'action': 'apply-server-config',
        'api_server': effectiveApi,
        'id_server': idServer,
        'relay_server': relayServer,
        'key': key,
      });
      if (result['accepted'] != true) {
        throw result['error'] ?? '下发服务器配置失败';
      }
      if (result['changed'] == true) {
        provisionedServerChanged = true;
      }
    }

    handleLoginResponse(LoginResponse resp, bool storeIfAccessToken,
        void Function([dynamic])? close,
        {String? apiServerOverride}) async {
      switch (resp.type) {
        case HttpType.kAuthResTypeToken:
          if (resp.access_token != null) {
            final effectiveApi = (apiServerOverride != null &&
                    apiServerOverride.isNotEmpty)
                ? apiServerOverride
                : await bind.mainGetApiServer();
            try {
              await applyServerConfigAfterAuth(
                  effectiveApi, resp.access_token!, resp.server_config);
            } catch (e) {
              debugPrint('applyServerConfigAfterAuth failed: $e');
              BotToast.showText(text: '已登录，但同步服务器配置失败 · $e');
            }
            if (storeIfAccessToken) {
              await bind.mainSetLocalOption(
                  key: 'access_token', value: resp.access_token!);
              await bind.mainSetLocalOption(
                  key: 'user_info', value: jsonEncode(resp.user ?? {}));
            }
            if (close != null) {
              close(true);
            }
            return;
          }
          break;
        case HttpType.kAuthResTypeEmailCheck:
          bool? isEmailVerification;
          if (resp.tfa_type == null ||
              resp.tfa_type == HttpType.kAuthResTypeEmailCheck) {
            isEmailVerification = true;
          } else if (resp.tfa_type == HttpType.kAuthResTypeTfaCheck) {
            isEmailVerification = false;
          } else {
            passwordMsg = "Failed, bad tfa type from server";
          }
          if (isEmailVerification != null) {
            if (isMobile) {
              if (close != null) close(null);
              verificationCodeDialog(
                  resp.user, resp.secret, isEmailVerification,
                  apiServer: apiServerOverride);
            } else {
              setState(() => isInProgress = false);
              // Workaround for web, close the dialog first, then show the verification code dialog.
              // Otherwise, the text field will keep selecting the text and we can't input the code.
              // Not sure why this happens.
              if (isWeb && close != null) close(null);
              final res = await verificationCodeDialog(
                  resp.user, resp.secret, isEmailVerification,
                  apiServer: apiServerOverride);
              if (res == true) {
                if (!isWeb && close != null) close(true);
                return;
              }
            }
          }
          break;
        default:
          passwordMsg = "Failed, bad response from server";
          break;
      }
    }

    onLogin() async {
      if (curOP.value.isNotEmpty || isInProgress) {
        return;
      }
      final targetApi = isDesktop
          ? resolveApiInput(requiredSelfHosted: false)
          : '';
      if (targetApi == null) {
        return;
      }
      // validate
      if (username.text.isEmpty) {
        setState(() => usernameMsg = translate('Username missed'));
        return;
      }
      if (password.text.isEmpty) {
        setState(() => passwordMsg = translate('Password missed'));
        return;
      }
      curOP.value = 'rustdesk';
      setState(() => isInProgress = true);
      try {
        final resp = await gFFI.userModel.login(
            LoginRequest(
                username: username.text,
                password: password.text,
                id: await bind.mainGetMyId(),
                uuid: await bind.mainGetUuid(),
                autoLogin: true,
                type: HttpType.kAuthReqTypeAccount),
            apiServer: targetApi.isNotEmpty ? targetApi : null);
        await handleLoginResponse(resp, true, close,
            apiServerOverride: targetApi.isNotEmpty ? targetApi : null);
      } on RequestException catch (err) {
        passwordMsg = translate(err.cause);
      } catch (err) {
        passwordMsg = "Unknown Error: $err";
      }
      curOP.value = '';
      setState(() => isInProgress = false);
    }

    onEnroll() async {
      if (curOP.value.isNotEmpty || isInProgress) {
        return;
      }
      final targetApi = resolveApiInput(requiredSelfHosted: true);
      if (targetApi == null) {
        return;
      }
      final rawToken = enrollTokenCtrl.text.trim();
      if (rawToken.isEmpty) {
        setState(() => enrollTokenMsg = '请输入 API 服务器分配的部署码或 Key');
        return;
      }
      setState(() {
        isInProgress = true;
        enrollTokenMsg = null;
      });
      try {
        final result = await localOwnership.action({
          'action': 'enroll-token',
          'api_server': targetApi,
          'token': rawToken,
        });
        if (result['accepted'] != true) {
          enrollTokenMsg =
              _formatAccountActionError(result['error'] ?? '接入失败');
        } else {
          enrolledWithKey = true;
          final ownerName = (result['owner_name'] ?? '').toString();
          BotToast.showText(
              text: ownerName.isNotEmpty
                  ? '已获取服务器配置并绑定至 @$ownerName'
                  : '已获取服务器配置并完成本机绑定');
          close(true);
          return;
        }
      } catch (err) {
        enrollTokenMsg = _formatAccountActionError(err);
      }
      setState(() => isInProgress = false);
    }

    thirdAuthWidget() => Obx(() {
          final error = loginOptionsError.value;
          final inProgress = loginOptionsInProgress.value;
          if (error != null) {
            return Column(
              children: [
                const SizedBox(height: 8.0),
                // NOT use Offstage to wrap LinearProgressIndicator
                if (inProgress) const LinearProgressIndicator(),
                if (!inProgress && error is! RequestException)
                  Text(
                    translate('network_error_tip'),
                    style: const TextStyle(fontSize: 12),
                    textAlign: TextAlign.center,
                  ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.primary,
                  ),
                  onPressed: inProgress ? null : fetchLoginOptions,
                  child: Text(translate('Retry')),
                ),
                if (!inProgress)
                  SelectableText(
                    error.toString(),
                    style: const TextStyle(fontSize: 11, color: Colors.red),
                    textAlign: TextAlign.center,
                  ),
              ],
            );
          }
          if (hideAccountPasswordLogin && loginOptions.isEmpty) {
            return Column(children: [
              if (inProgress)
                const LinearProgressIndicator()
              else
                Text(translate('username-login-disabled-oidc-unavailable')),
            ]);
          }
          return Offstage(
            offstage: loginOptions.isEmpty,
            child: Column(
              children: [
                const SizedBox(
                  height: 8.0,
                ),
                if (!hideAccountPasswordLogin)
                  Center(
                      child: Text(
                    translate('or'),
                    style: TextStyle(fontSize: 16),
                  )),
                const SizedBox(
                  height: 8.0,
                ),
                LoginWidgetOP(
                  ops: loginOptions
                      .map((e) => ConfigOP(op: e['name'], icon: e['icon']))
                      .toList(),
                  curOP: curOP,
                  startAuth: oidcAuth.start,
                  cancelAuth: oidcAuth.cancelCurrent,
                  canStartAuth: oidcAuth.canStart,
                  cbLogin: (Map<String, dynamic> authBody) async {
                    LoginResponse? resp;
                    try {
                      // access_token is already stored in the rust side.
                      resp =
                          gFFI.userModel.getLoginResponseFromAuthBody(authBody);
                    } catch (e) {
                      debugPrint(
                          'Failed to parse oidc login body: "$authBody"');
                    }
                    close(true);

                    if (resp != null) {
                      handleLoginResponse(resp, false, null);
                    }
                  },
                ),
              ],
            ),
          );
        });

    final title = Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          translate('Login'),
        ).marginOnly(top: MyTheme.dialogPadding),
        MouseRegion(
          onEnter: (_) => setState(() => isCloseHovered = true),
          onExit: (_) => setState(() => isCloseHovered = false),
          child: InkWell(
            child: Icon(
              Icons.close,
              size: 25,
              // No need to handle the branch of null.
              // Because we can ensure the color is not null when debug.
              color: isCloseHovered
                  ? Colors.white
                  : Theme.of(context)
                      .textTheme
                      .titleLarge
                      ?.color
                      ?.withOpacity(0.55),
            ),
            onTap: onDialogCancel,
            hoverColor: Colors.red,
            borderRadius: BorderRadius.circular(5),
          ),
        ).marginOnly(top: 10, right: 15),
      ],
    );
    final titlePadding = EdgeInsets.fromLTRB(MyTheme.dialogPadding, 0, 0, 0);

    final apiChanged = isDesktop &&
        trimTrailingSlash(apiServerCtrl.text).isNotEmpty &&
        trimTrailingSlash(apiServerCtrl.text) != initialSelfHostedApi;
    final offerBinding = isDesktop && (!initiallyBound || apiChanged);

    if (isDesktop) {
      final p = DesktopUiPalette.of(context);
      return DesktopDialogShell(
        icon: enrollMode ? Icons.vpn_key_outlined : Icons.person_outline_rounded,
        title: enrollMode ? '部署码 / Key 接入' : translate('Login'),
        subtitle: enrollMode
            ? '通过 API 服务器分配的短码或批量令牌自动配置并绑定本机'
            : '登录账户以同步设备列表，或自动获取自建服务器配置',
        width: 430,
        loading: isInProgress,
        onClose: onDialogCancel,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (canEnrollWithKey) ...[
              DesktopSegmentedTabs<bool>(
                value: enrollMode,
                expand: true,
                enabled: !isInProgress,
                options: const [
                  DesktopSegmentOption(
                    false,
                    '账户登录',
                    icon: Icons.person_outline_rounded,
                  ),
                  DesktopSegmentOption(
                    true,
                    '部署码 / Key 接入',
                    icon: Icons.vpn_key_outlined,
                  ),
                ],
                onChanged: (next) => setState(() => enrollMode = next),
              ),
              const SizedBox(height: 14),
            ],
            DesktopFieldLabel(translate('API Server')),
            TextField(
              controller: apiServerCtrl,
              enabled: !isInProgress,
              style: TextStyle(
                fontSize: 12.5,
                fontFamily: 'Consolas',
                color: p.title,
              ),
              decoration: desktopInputDecoration(
                context,
                hintText: 'http://服务器:21114 或 https://域名',
                errorText: apiServerMsg,
                prefixIcon:
                    Icon(Icons.cloud_outlined, size: 16, color: p.muted),
              ),
            ).workaroundFreezeLinuxMint(),
            const SizedBox(height: 11),
            if (enrollMode) ...[
              const DesktopFieldLabel('部署码 / Key'),
              TextField(
                controller: enrollTokenCtrl,
                enabled: !isInProgress,
                autofocus: initialSelfHostedApi.isNotEmpty,
                style: TextStyle(
                  fontSize: 12.5,
                  fontFamily: 'Consolas',
                  color: p.title,
                ),
                onSubmitted: (_) => onEnroll(),
                decoration: desktopInputDecoration(
                  context,
                  hintText: 'RD-XXXX-XXXX 或 rdt_...',
                  errorText: enrollTokenMsg,
                  prefixIcon:
                      Icon(Icons.vpn_key_outlined, size: 16, color: p.muted),
                ),
              ).workaroundFreezeLinuxMint(),
              const SizedBox(height: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                decoration: BoxDecoration(
                  color: p.primaryBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: p.primaryBorder, width: 1),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(Icons.info_outline_rounded,
                          size: 14.5, color: p.primaryFg),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        '接入后将自动从 API 服务器获取 ID 服务器与公钥，并完成本机归属绑定。',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: p.body,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              DesktopButton(
                label: '接入并绑定',
                icon: Icons.check_circle_outline_rounded,
                variant: DesktopButtonVariant.primary,
                height: 36,
                expand: true,
                onPressed: isInProgress ? null : onEnroll,
              ),
            ] else ...[
              if (!hideAccountPasswordLogin) ...[
                DesktopFieldLabel(translate(DialogTextField.kUsernameTitle)),
                TextField(
                  controller: username,
                  focusNode: userFocusNode,
                  enabled: !isInProgress,
                  style: TextStyle(fontSize: 13, color: p.title),
                  onSubmitted: (_) => onLogin(),
                  decoration: desktopInputDecoration(
                    context,
                    hintText: translate(DialogTextField.kUsernameTitle),
                    errorText: usernameMsg,
                    prefixIcon: Icon(Icons.account_circle_outlined,
                        size: 16, color: p.muted),
                  ),
                ).workaroundFreezeLinuxMint(),
                const SizedBox(height: 11),
                DesktopFieldLabel(translate(DialogTextField.kPasswordTitle)),
                TextField(
                  controller: password,
                  enabled: !isInProgress,
                  obscureText: !passwordVisible,
                  style: TextStyle(fontSize: 13, color: p.title),
                  onSubmitted: (_) => onLogin(),
                  decoration: desktopInputDecoration(
                    context,
                    hintText: translate('Enter your password'),
                    errorText: passwordMsg,
                    prefixIcon:
                        Icon(Icons.lock_outline_rounded, size: 16, color: p.muted),
                    suffixIcon: IconButton(
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      icon: Icon(
                        passwordVisible
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 16,
                        color: p.muted,
                      ),
                      onPressed: () =>
                          setState(() => passwordVisible = !passwordVisible),
                    ),
                  ),
                ).workaroundFreezeLinuxMint(),
                if (offerBinding) ...[
                  const SizedBox(height: 11),
                  DesktopCheckboxRow(
                    value: bindAfterLogin,
                    label: '登录后同时将本机绑定到该账户',
                    onChanged: isInProgress
                        ? null
                        : (value) => setState(() => bindAfterLogin = value),
                  ),
                ],
                const SizedBox(height: 14),
                Obx(() => DesktopButton(
                      label: translate('Login'),
                      icon: Icons.login_rounded,
                      variant: DesktopButtonVariant.primary,
                      height: 36,
                      expand: true,
                      onPressed: curOP.value.isEmpty && !isInProgress
                          ? onLogin
                          : null,
                    )),
              ],
              thirdAuthWidget(),
            ],
          ],
        ),
      );
    }

    return CustomAlertDialog(
      title: title,
      titlePadding: titlePadding,
      contentBoxConstraints: BoxConstraints(minWidth: 400),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (canEnrollWithKey) ...[
            const SizedBox(height: 8.0),
            Row(
              children: [
                Expanded(
                  child: ChoiceChip(
                    label: const Center(child: Text('账户登录')),
                    selected: !enrollMode,
                    onSelected: isInProgress
                        ? null
                        : (_) => setState(() => enrollMode = false),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ChoiceChip(
                    label: const Center(child: Text('部署码 / Key 接入')),
                    selected: enrollMode,
                    onSelected: isInProgress
                        ? null
                        : (_) => setState(() => enrollMode = true),
                  ),
                ),
              ],
            ),
          ],
          if (isDesktop) ...[
            const SizedBox(height: 8.0),
            DialogTextField(
              title: translate('API Server'),
              controller: apiServerCtrl,
              prefixIcon: const Icon(Icons.cloud_outlined),
              hintText: 'http://服务器:21114 或 https://域名',
              errorText: apiServerMsg,
            ),
          ] else
            const SizedBox(height: 8.0),
          if (enrollMode) ...[
            DialogTextField(
              title: '部署码 / Key',
              controller: enrollTokenCtrl,
              prefixIcon: const Icon(Icons.vpn_key_outlined),
              hintText: 'RD-XXXX-XXXX 或 rdt_...',
              errorText: enrollTokenMsg,
            ),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '将自动从 API 服务器获取 ID 服务器与公钥，并绑定本机到对应账户。',
                style: TextStyle(fontSize: 12),
              ),
            ),
            if (isInProgress) ...[
              const SizedBox(height: 8.0),
              const LinearProgressIndicator(),
            ],
            const SizedBox(height: 12.0),
            FittedBox(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox(
                    height: 38,
                    width: 200,
                    child: ElevatedButton(
                      onPressed: isInProgress ? null : onEnroll,
                      child: const Text(
                        '接入并绑定',
                        style: TextStyle(fontSize: 16),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            if (!hideAccountPasswordLogin)
              LoginWidgetUserPass(
                username: username,
                pass: password,
                usernameMsg: usernameMsg,
                passMsg: passwordMsg,
                isInProgress: isInProgress,
                curOP: curOP,
                onLogin: onLogin,
                userFocusNode: userFocusNode,
              ),
            if (offerBinding)
              CheckboxListTile(
                value: bindAfterLogin,
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: isInProgress
                    ? null
                    : (value) =>
                        setState(() => bindAfterLogin = value == true),
                title: const Text('登录后同时将本机绑定到该账户'),
              ),
            thirdAuthWidget(),
          ],
        ],
      ),
      onCancel: onDialogCancel,
      onSubmit: hideAccountPasswordLogin
          ? null
          : (enrollMode ? onEnroll : onLogin),
    );
  }).whenComplete(() async {
    focusTimer?.cancel();
    await oidcAuth.close();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      apiServerCtrl.dispose();
      enrollTokenCtrl.dispose();
      username.dispose();
      password.dispose();
      userFocusNode.dispose();
    });
  });

  if (res == true &&
      !enrolledWithKey &&
      bindAfterLogin &&
      gFFI.userModel.isLogin &&
      Get.context != null) {
    await changeOwnership(Get.context!,
        waitForRegistration: provisionedServerChanged ||
            initialSelfHostedApi.isEmpty);
  }
  if (res == true) {
    await localOwnership.refresh();
  }
  if (res != null && !enrolledWithKey) {
    await UserModel.updateOtherModels();
  }

  return res;
}

Future<bool?> verificationCodeDialog(
    UserPayload? user, String? secret, bool isEmailVerification,
    {String? apiServer}) async {
  var autoLogin = true;
  var isInProgress = false;
  String? errorText;

  final code = TextEditingController();
  final emailCtrl = TextEditingController(text: user?.email ?? '');

  final res = await gFFI.dialogManager.show<bool>((setState, close, context) {
    void onVerify() async {
      setState(() => isInProgress = true);

      try {
        final resp = await gFFI.userModel.login(
            LoginRequest(
                verificationCode: code.text,
                tfaCode: isEmailVerification ? null : code.text,
                secret: secret,
                username: user?.name,
                id: await bind.mainGetMyId(),
                uuid: await bind.mainGetUuid(),
                autoLogin: autoLogin,
                type: HttpType.kAuthReqTypeEmailCode),
            apiServer: apiServer);

        switch (resp.type) {
          case HttpType.kAuthResTypeToken:
            if (resp.access_token != null) {
              if (isDesktop &&
                  apiServer != null &&
                  apiServer.isNotEmpty &&
                  !isPublicApiServer(apiServer)) {
                final cfg = resp.server_config ??
                    await fetchClientServerConfig(
                        apiServer, resp.access_token!);
                try {
                  await localOwnership.action({
                    'action': 'apply-server-config',
                    'api_server': apiServer,
                    'id_server': (cfg?['id_server'] ?? '').toString().trim(),
                    'relay_server':
                        (cfg?['relay_server'] ?? '').toString().trim(),
                    'key': (cfg?['key'] ?? '').toString().trim(),
                  });
                } catch (e) {
                  debugPrint('apply-server-config after 2fa failed: $e');
                }
              }
              await bind.mainSetLocalOption(
                  key: 'access_token', value: resp.access_token!);
              close(true);
              return;
            }
            break;
          default:
            errorText = "Failed, bad response from server";
            break;
        }
      } on RequestException catch (err) {
        errorText = translate(err.cause);
      } catch (err) {
        errorText = "Unknown Error: $err";
      }

      setState(() => isInProgress = false);
    }

    final codeField = isEmailVerification
        ? DialogEmailCodeField(
            controller: code,
            errorText: errorText,
            readyCallback: onVerify,
            onChanged: () => errorText = null,
          )
        : Dialog2FaField(
            controller: code,
            errorText: errorText,
            readyCallback: onVerify,
            onChanged: () => errorText = null,
          );

    getOnSubmit() => codeField.isReady ? onVerify : null;

    return CustomAlertDialog(
        title: Text(translate("Verification code")),
        contentBoxConstraints: BoxConstraints(maxWidth: 300),
        content: Column(
          children: [
            Offstage(
                offstage: !isEmailVerification || user?.email == null,
                child: TextField(
                  decoration: InputDecoration(
                      labelText: "Email", prefixIcon: Icon(Icons.email)),
                  readOnly: true,
                  controller: emailCtrl,
                ).workaroundFreezeLinuxMint()),
            isEmailVerification ? const SizedBox(height: 8) : const Offstage(),
            codeField,
            /*
            CheckboxListTile(
              contentPadding: const EdgeInsets.all(0),
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              title: Row(children: [
                Expanded(child: Text(translate("Trust this device")))
              ]),
              value: trustThisDevice,
              onChanged: (v) {
                if (v == null) return;
                setState(() => trustThisDevice = !trustThisDevice);
              },
            ),
            */
            // NOT use Offstage to wrap LinearProgressIndicator
            if (isInProgress) const LinearProgressIndicator(),
          ],
        ),
        onCancel: close,
        onSubmit: getOnSubmit(),
        actions: [
          dialogButton("Cancel", onPressed: close, isOutline: true),
          dialogButton("Verify", onPressed: getOnSubmit()),
        ]);
  }).whenComplete(() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      code.dispose();
      emailCtrl.dispose();
    });
  });
  // For verification code, desktop update other models in login dialog, mobile need to close login dialog first,
  // otherwise the soft keyboard will jump out on each key press, so mobile update in verification code dialog.
  if (isMobile && res == true) {
    await UserModel.updateOtherModels();
  }

  return res;
}

void logOutConfirmDialog() {
  gFFI.dialogManager.show((setState, close, context) {
    submit() {
      close();
      gFFI.userModel.logOut();
    }

    if (isDesktop) {
      final p = DesktopUiPalette.of(context);
      return DesktopDialogShell(
        icon: Icons.logout_rounded,
        title: translate('Logout'),
        destructiveHeader: true,
        width: 400,
        onClose: close,
        body: Text(
          translate('logout_tip'),
          style: TextStyle(fontSize: 13, color: p.body, height: 1.5),
        ),
        actions: [
          DesktopButton(
            label: translate('Cancel'),
            variant: DesktopButtonVariant.secondary,
            onPressed: close,
          ),
          DesktopButton(
            label: translate('OK'),
            variant: DesktopButtonVariant.danger,
            onPressed: submit,
          ),
        ],
      );
    }

    return CustomAlertDialog(
      content: Text(translate("logout_tip")),
      actions: [
        dialogButton(translate("Cancel"), onPressed: close, isOutline: true),
        dialogButton(translate("OK"), onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  });
}
