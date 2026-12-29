import 'dart:async';
import 'dart:convert';

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/hbbs/hbbs.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/common/hbbs/login_server.dart';
import 'package:flutter_hbb/common/hbbs/qr_login.dart';
import 'package:flutter_hbb/desktop/widgets/qr_login.dart';
import 'package:flutter_hbb/models/user_model.dart';
import 'package:flutter_hbb/models/account_devices.dart';
import 'package:flutter_hbb/desktop/widgets/account_ownership.dart';
import 'package:flutter_hbb/desktop/widgets/account_ui_kit.dart';
import 'package:get/get.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../mobile/widgets/account_ui.dart';
import './dialog.dart';
import './login_panel.dart';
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
  final message = switch (err.toString().trim()) {
    'invalid_credentials' ||
    'Missing credential' =>
      'Invalid, expired, or fully used deployment code or key.',
    'rate_limited' => 'Too many attempts. Try again later.',
    'device_already_owned' =>
      'This computer already belongs to another account.',
    'Device public key not registered on hbbs yet' =>
      'This computer is still registering. Try again shortly.',
    _ => 'Enrollment failed. Check the server and try again.',
  };
  return translate(message);
}

String _accountError(RequestException error, {bool verifying = false}) {
  if (error.statusCode == 429 || error.cause == 'rate_limited') {
    return translate('Too many attempts. Try again later.');
  }
  if (error.statusCode == 401 || error.cause == 'invalid_credentials') {
    return translate(verifying
        ? 'The verification code is incorrect or has expired'
        : 'Wrong credentials');
  }
  final message = error.cause.trim();
  if (message.isEmpty ||
      message.length > 120 ||
      message.contains(
          RegExp(r'[\r\n<>]|://|Exception|StackTrace', caseSensitive: false))) {
    return translate('Login Error');
  }
  return translate(message);
}

enum _LoginTab { qr, account, enroll }

Future<bool?> _openLoginDialog({bool initialEnrollMode = false}) async {
  final ownership = isDesktop ? await localOwnership.refresh() : null;
  final loginServer = await LoginServer.load();
  final initialSelfHostedApi =
      !isPublicApiServer(loginServer.suggested) ? loginServer.suggested : '';
  final initiallyBound =
      ownership != null && (ownership['bound_owner_id'] ?? '') != '';
  var bindAfterLogin = isDesktop && !initiallyBound;
  final hideAccountPasswordLogin =
      bind.mainGetBuildinOption(key: kOptionHideAccountPasswordLogin) == 'Y';
  final canEnrollWithKey = isDesktop && !hideAccountPasswordLogin;
  var tab = _LoginTab.account;
  if (canEnrollWithKey) {
    if (initialEnrollMode) {
      tab = _LoginTab.enroll;
    } else if (QrLoginServer.supports(initialSelfHostedApi)) {
      tab = _LoginTab.qr;
    }
  }
  final apiServerCtrl = TextEditingController(text: initialSelfHostedApi);
  final enrollTokenCtrl = TextEditingController();
  var username =
      TextEditingController(text: UserModel.getLocalUserInfo()?['name'] ?? '');
  var password = TextEditingController();
  final userFocusNode = FocusNode();
  Timer? focusTimer;
  if (!isAndroid &&
      !hideAccountPasswordLogin &&
      tab == _LoginTab.account &&
      initialSelfHostedApi.isNotEmpty) {
    userFocusNode.requestFocus();
    focusTimer =
        Timer(const Duration(milliseconds: 100), userFocusNode.requestFocus);
  }

  String? apiServerMsg;
  String? enrollTokenMsg;
  String? usernameMsg;
  String? passwordMsg;
  var passwordVisible = false;
  var isInProgress = false;
  var provisionedServerChanged = false;
  var enrolledWithKey = false;
  var signedInWithQr = false;
  var editingServer = false;
  var previousServer = initialSelfHostedApi;
  Timer? successTimer;
  var closed = false;
  var savingLogin = false;
  final initialToken = accountToken;
  final oidcAuth = _OidcAuthController();
  final curOP = oidcAuth.curOP;
  // Track hover state for the close icon (mobile / non-desktop fallback)
  bool isCloseHovered = false;

  final loginOptions = [].obs;
  final loginOptionsFailed = false.obs;
  final loginRequestFailed = false.obs;
  final loginOptionsInProgress = hideAccountPasswordLogin.obs;
  var optionsGeneration = 0;
  Future<void> fetchLoginOptions() async {
    if (closed) return;
    final generation = ++optionsGeneration;
    loginOptionsInProgress.value = true;
    try {
      final apiOverride = trimTrailingSlash(apiServerCtrl.text);
      final options = await UserModel.queryOidcLoginOptions(
          apiServer: apiOverride.isNotEmpty ? apiOverride : null);
      if (closed || generation != optionsGeneration) return;
      loginOptions.value = options;
      loginOptionsFailed.value = false;
    } catch (_) {
      if (closed || generation != optionsGeneration) return;
      loginOptions.clear();
      loginOptionsFailed.value = true;
    } finally {
      if (!closed && generation == optionsGeneration) {
        loginOptionsInProgress.value = false;
      }
    }
  }

  if (tab == _LoginTab.account &&
      (hideAccountPasswordLogin ||
          !isDesktop ||
          initialSelfHostedApi.isNotEmpty)) {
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

    void cancelServerEdit() {
      apiServerCtrl.text = previousServer;
      setState(() {
        apiServerMsg = null;
        editingServer = false;
      });
      if (tab == _LoginTab.account) unawaited(fetchLoginOptions());
    }

    void onDialogCancel() {
      if (closed || savingLogin || (tab != _LoginTab.account && isInProgress)) {
        return;
      }
      if (editingServer) {
        cancelServerEdit();
        return;
      }
      closed = true;
      isInProgress = false;
      close(signedInWithQr);
    }

    String? resolveApiInput({required bool requiredSelfHosted}) {
      final raw = trimTrailingSlash(apiServerCtrl.text);
      if (raw.isEmpty) {
        if (requiredSelfHosted ||
            initialSelfHostedApi.isNotEmpty ||
            editingServer) {
          setState(
              () => apiServerMsg = translate('Enter the API server address.'));
          return null;
        }
        return '';
      }
      if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
        setState(() => apiServerMsg =
            translate('The address must start with http:// or https://.'));
        return null;
      }
      final uri = Uri.tryParse(raw);
      if (uri == null ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment) {
        setState(() => apiServerMsg = translate('Invalid API server address.'));
        return null;
      }
      if (isPublicApiServer(raw) &&
          (requiredSelfHosted || raw != loginServer.current)) {
        setState(() => apiServerMsg =
            translate('Enter your self-hosted API server address.'));
        return null;
      }
      return raw;
    }

    handleLoginResponse(LoginResponse resp, bool storeIfAccessToken,
        void Function([dynamic])? close,
        {String? apiServerOverride}) async {
      switch (resp.type) {
        case HttpType.kAuthResTypeToken:
          if (resp.access_token != null) {
            final effectiveApi =
                (apiServerOverride != null && apiServerOverride.isNotEmpty)
                    ? apiServerOverride
                    : await bind.mainGetApiServer();
            if (storeIfAccessToken) {
              if (closed) return;
              savingLogin = true;
              try {
                provisionedServerChanged =
                    await loginServer.prepare(effectiveApi, resp);
                if (closed) return;
                await gFFI.userModel.storeLogin(resp);
              } finally {
                savingLogin = false;
              }
            } else {
              try {
                await loginServer.prepare(effectiveApi, resp);
              } catch (_) {
                BotToast.showText(
                    text: translate('Could not save the login server'));
              }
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
            passwordMsg = translate('Invalid response from the login server.');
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
          passwordMsg = translate('Invalid response from the login server.');
          break;
      }
    }

    Future<void> onLogin() async {
      if (closed ||
          editingServer ||
          tab != _LoginTab.account ||
          curOP.value.isNotEmpty ||
          isInProgress) {
        return;
      }
      final targetApi = isDesktop
          ? resolveApiInput(requiredSelfHosted: false)
          : (isAndroid ? initialSelfHostedApi : '');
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
      loginRequestFailed.value = false;
      setState(() {
        isInProgress = true;
        passwordMsg = null;
      });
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
        if (closed) return;
        await handleLoginResponse(resp, true, close,
            apiServerOverride: targetApi.isNotEmpty ? targetApi : null);
      } on RequestException catch (err) {
        if (closed) return;
        if (err.statusCode >= 500) {
          loginRequestFailed.value = true;
        } else {
          passwordMsg = _accountError(err);
        }
      } on QrLoginError catch (err) {
        passwordMsg = translate(err.message);
      } catch (_) {
        if (!closed) loginRequestFailed.value = true;
      } finally {
        if (!closed) {
          curOP.value = '';
          setState(() => isInProgress = false);
        }
      }
    }

    Future<void> onEnroll() async {
      if (closed ||
          editingServer ||
          tab != _LoginTab.enroll ||
          curOP.value.isNotEmpty ||
          isInProgress) {
        return;
      }
      final targetApi = resolveApiInput(requiredSelfHosted: true);
      if (targetApi == null) {
        return;
      }
      final rawToken = enrollTokenCtrl.text.trim();
      if (rawToken.isEmpty) {
        setState(() =>
            enrollTokenMsg = translate('Enter a deployment code or key.'));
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
        if (closed) return;
        if (result['accepted'] != true) {
          final message = _formatAccountActionError(result['error'] ?? '');
          enrollTokenMsg = result['server_config'] is Map
              ? "${translate('Server settings applied. This computer was not linked.')} $message"
              : message;
        } else {
          enrolledWithKey = true;
          final ownerName = (result['owner_name'] ?? '').toString();
          final message =
              translate('Server settings applied and computer linked.');
          BotToast.showText(
              text: ownerName.isEmpty ? message : '$message @$ownerName');
          close(true);
          return;
        }
      } catch (err) {
        enrollTokenMsg = _formatAccountActionError(err);
      }
      if (!closed) setState(() => isInProgress = false);
    }

    Widget networkNotice() => Obx(() {
          final inProgress = loginOptionsInProgress.value;
          if (loginRequestFailed.value || loginOptionsFailed.value) {
            return LoginNetworkNotice(
                retry: isInProgress || inProgress || curOP.value.isNotEmpty
                    ? null
                    : loginRequestFailed.value
                        ? onLogin
                        : fetchLoginOptions);
          }
          return const SizedBox.shrink();
        });

    Widget thirdAuthWidget() => Obx(() {
          final inProgress = loginOptionsInProgress.value;
          if (loginOptionsFailed.value) return const SizedBox.shrink();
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
                      debugPrint('Failed to parse OIDC login response');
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

    final apiChanged = isDesktop &&
        trimTrailingSlash(apiServerCtrl.text).isNotEmpty &&
        trimTrailingSlash(apiServerCtrl.text) != initialSelfHostedApi;
    final offerBinding = isDesktop && (!initiallyBound || apiChanged);

    if (isDesktop || isAndroid) {
      final p = DesktopUiPalette.of(context);
      final currentApi = trimTrailingSlash(apiServerCtrl.text);

      void changeTab(int index) {
        if (isInProgress ||
            editingServer ||
            signedInWithQr ||
            closed ||
            curOP.value.isNotEmpty) return;
        final next = _LoginTab.values[index];
        setState(() {
          tab = next;
          passwordVisible = false;
          apiServerMsg = null;
        });
        if (next == _LoginTab.account) {
          unawaited(fetchLoginOptions());
          userFocusNode.requestFocus();
        }
      }

      void editServer() {
        if (isInProgress || closed || curOP.value.isNotEmpty) return;
        // Remove DesktopQrLogin first so it cancels the old challenge.
        ++optionsGeneration;
        previousServer = currentApi;
        setState(() {
          editingServer = true;
          passwordVisible = false;
          apiServerMsg = null;
        });
      }

      void saveServer() {
        final selected =
            resolveApiInput(requiredSelfHosted: tab != _LoginTab.account);
        if (selected == null) return;
        apiServerCtrl.text = selected;
        if (selected != previousServer) {
          // Credentials entered for one host must not follow a server edit.
          password.clear();
          enrollTokenCtrl.clear();
          loginOptions.clear();
          loginOptionsFailed.value = false;
          loginRequestFailed.value = false;
        }
        setState(() {
          editingServer = false;
          apiServerMsg = null;
          passwordMsg = null;
          enrollTokenMsg = null;
        });
        if (tab == _LoginTab.account) unawaited(fetchLoginOptions());
      }

      Future<void> finishQrLogin(LoginResponse response) async {
        if (closed ||
            tab != _LoginTab.qr ||
            editingServer ||
            accountToken != initialToken ||
            currentApi != trimTrailingSlash(apiServerCtrl.text)) {
          throw const QrLoginError('QR login request expired');
        }
        setState(() => isInProgress = true);
        try {
          await loginServer.prepare(currentApi, response);
          if (closed || accountToken != initialToken) {
            throw const QrLoginError('QR login request expired');
          }
          await gFFI.userModel.storeLogin(response);
          if (closed) return;
          setState(() {
            signedInWithQr = true;
            isInProgress = false;
          });
          successTimer = Timer(const Duration(seconds: 2), onDialogCancel);
        } catch (_) {
          if (!closed) setState(() => isInProgress = false);
          rethrow;
        }
      }

      Widget form(List<Widget> children) => ConstrainedBox(
          constraints: BoxConstraints(maxWidth: isDesktop ? 348 : 390),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children));

      Widget serverEditor() => form([
            DesktopFieldLabel(translate('API Server')),
            TextField(
              controller: apiServerCtrl,
              autofocus: true,
              autocorrect: false,
              textDirection: TextDirection.ltr,
              onSubmitted: (_) => saveServer(),
              style: TextStyle(
                  fontSize: 13, fontFamily: 'monospace', color: p.title),
              decoration: desktopInputDecoration(context,
                  hintText: defaultLoginServer, errorText: apiServerMsg),
            ).workaroundFreezeLinuxMint(),
            const SizedBox(height: 9),
            Text(
                translate(tab == _LoginTab.enroll
                    ? 'Enrollment applies the server settings before linking this computer.'
                    : 'The server will be saved after a successful login.'),
                style: TextStyle(fontSize: 12, height: 1.5, color: p.muted)),
            const SizedBox(height: 20),
            Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  DesktopButton(
                      label: translate('Restore default'),
                      onPressed: () => apiServerCtrl.text = defaultLoginServer,
                      variant: DesktopButtonVariant.ghost,
                      height: 36),
                  DesktopButton(
                      label: translate('Cancel'),
                      onPressed: cancelServerEdit,
                      height: 36),
                  DesktopButton(
                      label: translate('Save'),
                      onPressed: saveServer,
                      variant: DesktopButtonVariant.primary,
                      height: 36),
                ]),
          ]);

      Widget deploymentForm() => form([
            DesktopFieldLabel(translate('Deployment code / Key')),
            TextField(
              controller: enrollTokenCtrl,
              enabled: !isInProgress,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              obscureText: true,
              style: TextStyle(
                  fontSize: 13, fontFamily: 'monospace', color: p.title),
              onSubmitted: (_) => onEnroll(),
              decoration: desktopInputDecoration(context,
                  hintText: 'RD-XXXX-XXXX / rdt_…', errorText: enrollTokenMsg),
            ).workaroundFreezeLinuxMint(),
            const SizedBox(height: 15),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.check_box_rounded, size: 18, color: p.muted),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(
                      translate(
                          'Enrollment applies the server settings and links this computer to the account.'),
                      style:
                          TextStyle(fontSize: 13, height: 1.5, color: p.body))),
            ]),
            const SizedBox(height: 20),
            DesktopButton(
                label: translate('Enroll and link'),
                height: 38,
                variant: DesktopButtonVariant.primary,
                expand: true,
                onPressed: isInProgress ? null : onEnroll),
          ]);

      Widget accountForm() => form([
            if (!hideAccountPasswordLogin) ...[
              LoginCredentials(
                username: username,
                password: password,
                userFocus: userFocusNode,
                enabled: !isInProgress,
                visible: passwordVisible,
                usernameError: usernameMsg,
                passwordError: passwordMsg,
                onToggle: () =>
                    setState(() => passwordVisible = !passwordVisible),
                onSubmit: onLogin,
              ),
              if (offerBinding) ...[
                const SizedBox(height: 12),
                DesktopCheckboxRow(
                  value: bindAfterLogin,
                  label: translate('Sign in and link this computer'),
                  subtitle:
                      translate('Add this computer to your account devices.'),
                  onChanged: isInProgress
                      ? null
                      : (value) => setState(() => bindAfterLogin = value),
                ),
              ],
            ],
            networkNotice(),
            if (!hideAccountPasswordLogin) ...[
              const SizedBox(height: 14),
              Obx(() {
                final submit =
                    curOP.value.isEmpty && !isInProgress ? onLogin : null;
                return isDesktop
                    ? DesktopButton(
                        label: translate('Login'),
                        variant: DesktopButtonVariant.primary,
                        height: 38,
                        expand: true,
                        onPressed: submit)
                    : AccountAction(translate('Login'), onPressed: submit);
              }),
            ],
            thirdAuthWidget(),
          ]);

      Widget success() => Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.check_circle_outline, size: 48, color: p.successFg),
            const SizedBox(height: 14),
            Text(translate('QR login complete'),
                style: TextStyle(
                    fontSize: 19, fontWeight: FontWeight.w700, color: p.title)),
            const SizedBox(height: 8),
            Text(gFFI.userModel.accountLabelWithHandle,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: p.body)),
            const SizedBox(height: 10),
            Text(
                translate(
                    'Only signs you in. Does not link this device or start remote control.'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: p.muted)),
            const SizedBox(height: 20),
            DesktopButton(
                label: translate('Done'),
                onPressed: onDialogCancel,
                variant: DesktopButtonVariant.primary,
                height: 36),
          ]);

      final methods = canEnrollWithKey && !signedInWithQr;
      return LoginPanel(
        server: currentApi.isEmpty ? loginServer.current : currentApi,
        onClose: onDialogCancel,
        busy: isInProgress,
        editing: editingServer,
        onEdit: methods ? editServer : null,
        labels: methods
            ? [
                translate('QR login'),
                translate('Account login'),
                translate('Deployment code / Key')
              ]
            : const [],
        selected: tab.index,
        onSelect: isInProgress ? null : changeTab,
        child: signedInWithQr
            ? success()
            : editingServer
                ? serverEditor()
                : tab == _LoginTab.qr
                    ? DesktopQrLogin(
                        key: ValueKey(currentApi),
                        api: currentApi,
                        onLogin: finishQrLogin,
                        onCancel: onDialogCancel)
                    : tab == _LoginTab.enroll
                        ? deploymentForm()
                        : accountForm(),
      );
    }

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

    return CustomAlertDialog(
      title: title,
      titlePadding: titlePadding,
      contentBoxConstraints: BoxConstraints(minWidth: 400),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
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
          networkNotice(),
          thirdAuthWidget(),
        ],
      ),
      onCancel: onDialogCancel,
      onSubmit: hideAccountPasswordLogin ? null : onLogin,
    );
  }).whenComplete(() async {
    closed = true;
    focusTimer?.cancel();
    successTimer?.cancel();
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
      !signedInWithQr &&
      bindAfterLogin &&
      gFFI.userModel.isLogin &&
      Get.context != null) {
    await changeOwnership(Get.context!,
        waitForRegistration:
            provisionedServerChanged || initialSelfHostedApi.isEmpty);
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
  var closed = false;
  var saving = false;
  final server = await LoginServer.load();
  String? errorText;

  final code = TextEditingController();
  final emailCtrl = TextEditingController(text: user?.email ?? '');

  final res = await gFFI.dialogManager.show<bool>((setState, close, context) {
    void cancel() {
      if (!saving && !closed) close();
    }

    void onVerify() async {
      if (closed || isInProgress) return;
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

        if (closed) return;
        switch (resp.type) {
          case HttpType.kAuthResTypeToken:
            if (resp.access_token != null) {
              saving = true;
              await server.prepare(apiServer ?? server.current, resp);
              await gFFI.userModel.storeLogin(resp);
              close(true);
              return;
            }
            break;
          default:
            errorText = translate('Invalid response from the login server.');
            break;
        }
      } on QrLoginError catch (err) {
        errorText = translate(err.message);
      } on RequestException catch (err) {
        errorText = _accountError(err, verifying: true);
      } catch (_) {
        errorText = translate(
            'Cannot reach the login server. Check your network and try again.');
      } finally {
        saving = false;
        if (!closed) setState(() => isInProgress = false);
      }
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

    getOnSubmit() => !isInProgress && codeField.isReady ? onVerify : null;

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
        onCancel: cancel,
        onSubmit: getOnSubmit(),
        actions: [
          dialogButton("Cancel", onPressed: cancel, isOutline: true),
          dialogButton("Verify", onPressed: getOnSubmit()),
        ]);
  }).whenComplete(() {
    closed = true;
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
