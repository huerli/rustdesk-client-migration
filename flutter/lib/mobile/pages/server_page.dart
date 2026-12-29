import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/mobile/widgets/dialog.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../common.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/dialog.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';
import '../../models/server_model.dart';
import '../../utils/android_documents.dart';
import 'home_page.dart';

class ServerPage extends StatefulWidget implements PageShape {
  @override
  final title = translate("Share screen");

  @override
  final icon = const Icon(Icons.mobile_screen_share);

  @override
  final appBarActions = (!bind.isDisableSettings() &&
          bind.mainGetBuildinOption(key: kOptionHideSecuritySetting) != 'Y')
      ? [_DropDownAction()]
      : [];

  ServerPage({Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() => _ServerPageState();
}

class _DropDownAction extends StatelessWidget {
  _DropDownAction();

  // should only have one action
  final actions = [
    PopupMenuButton<String>(
        tooltip: translate('Security'),
        icon: const Icon(Icons.shield_outlined),
        itemBuilder: (context) {
          listTile(String text, bool checked) {
            return ListTile(
                title: Text(translate(text)),
                trailing: Icon(
                  Icons.check,
                  color: checked ? null : Colors.transparent,
                ));
          }

          final approveMode = gFFI.serverModel.approveMode;
          final verificationMethod = gFFI.serverModel.verificationMethod;
          final showPasswordOption = approveMode != 'click';
          final isApproveModeFixed = isOptionFixed(kOptionApproveMode);
          final isNumericOneTimePasswordFixed =
              isOptionFixed(kOptionAllowNumericOneTimePassword);
          final isAllowNumericOneTimePassword =
              gFFI.serverModel.allowNumericOneTimePassword;
          return [
            if (!isChangeIdDisabled())
              PopupMenuItem(
                enabled: gFFI.serverModel.connectStatus > 0,
                value: "changeID",
                child: Text(translate("Change ID")),
              ),
            if (!isChangeIdDisabled()) const PopupMenuDivider(),
            PopupMenuItem(
              value: 'AcceptSessionsViaPassword',
              child: listTile(
                  'Accept sessions via password', approveMode == 'password'),
              enabled: !isApproveModeFixed,
            ),
            PopupMenuItem(
              value: 'AcceptSessionsViaClick',
              child:
                  listTile('Accept sessions via click', approveMode == 'click'),
              enabled: !isApproveModeFixed,
            ),
            PopupMenuItem(
              value: "AcceptSessionsViaBoth",
              child: listTile("Accept sessions via both",
                  approveMode != 'password' && approveMode != 'click'),
              enabled: !isApproveModeFixed,
            ),
            if (showPasswordOption) const PopupMenuDivider(),
            if (showPasswordOption &&
                verificationMethod != kUseTemporaryPassword &&
                !isChangePermanentPasswordDisabled())
              PopupMenuItem(
                value: "setPermanentPassword",
                child: Text(translate("Set permanent password")),
              ),
            if (showPasswordOption &&
                verificationMethod != kUsePermanentPassword)
              PopupMenuItem(
                value: "setTemporaryPasswordLength",
                child: Text(translate("One-time password length")),
              ),
            if (showPasswordOption &&
                verificationMethod != kUsePermanentPassword)
              PopupMenuItem(
                value: "allowNumericOneTimePassword",
                child: listTile(translate("Numeric one-time password"),
                    isAllowNumericOneTimePassword),
                enabled: !isNumericOneTimePasswordFixed,
              ),
            if (showPasswordOption) const PopupMenuDivider(),
            if (showPasswordOption)
              PopupMenuItem(
                value: kUseTemporaryPassword,
                child: listTile('Use one-time password',
                    verificationMethod == kUseTemporaryPassword),
              ),
            if (showPasswordOption)
              PopupMenuItem(
                value: kUsePermanentPassword,
                child: listTile('Use permanent password',
                    verificationMethod == kUsePermanentPassword),
              ),
            if (showPasswordOption)
              PopupMenuItem(
                value: kUseBothPasswords,
                child: listTile(
                    'Use both passwords',
                    verificationMethod != kUseTemporaryPassword &&
                        verificationMethod != kUsePermanentPassword),
              ),
          ];
        },
        onSelected: (value) async {
          if (value == "changeID") {
            changeIdDialog();
          } else if (value == "setPermanentPassword") {
            setPasswordDialog();
          } else if (value == "setTemporaryPasswordLength") {
            setTemporaryPasswordLengthDialog(gFFI.dialogManager);
          } else if (value == "allowNumericOneTimePassword") {
            gFFI.serverModel.switchAllowNumericOneTimePassword();
            gFFI.serverModel.updatePasswordModel();
          } else if (value == kUsePermanentPassword ||
              value == kUseTemporaryPassword ||
              value == kUseBothPasswords) {
            callback() {
              bind.mainSetOption(key: kOptionVerificationMethod, value: value);
              gFFI.serverModel.updatePasswordModel();
            }

            if (value == kUsePermanentPassword &&
                (await bind.mainGetCommon(key: "permanent-password-set")) !=
                    "true") {
              if (isChangePermanentPasswordDisabled()) {
                callback();
                return;
              }
              setPasswordDialog(notEmptyCallback: callback);
            } else {
              callback();
            }
          } else if (value.startsWith("AcceptSessionsVia")) {
            value = value.substring("AcceptSessionsVia".length);
            if (value == "Password") {
              gFFI.serverModel.setApproveMode('password');
            } else if (value == "Click") {
              gFFI.serverModel.setApproveMode('click');
            } else {
              gFFI.serverModel.setApproveMode(defaultOptionApproveMode);
            }
          }
        })
  ];

  @override
  Widget build(BuildContext context) {
    return actions[0];
  }
}

class _ServerPageState extends State<ServerPage> with WidgetsBindingObserver {
  Timer? _updateTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    checkService();
    _updateTimer = periodic_immediate(const Duration(seconds: 3), () async {
      await gFFI.serverModel.fetchID();
    });
    gFFI.serverModel.checkAndroidPermission();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updateTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      checkService();
      gFFI.serverModel.checkAndroidPermission();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
        value: gFFI.serverModel,
        child: Consumer<ServerModel>(
            builder: (context, serverModel, child) => SingleChildScrollView(
                  primary: false,
                  child: Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.start,
                      children: [
                        buildPresetPasswordWarningMobile(),
                        const _SharingStatus(),
                        const ConnectionManager(),
                        const PermissionChecker(),
                        SizedBox.fromSize(size: const Size(0, 15.0)),
                      ],
                    ),
                  ),
                )));
  }
}

void checkService() async {
  gFFI.invokeMethod("check_service");
}

class _SharingStatus extends StatelessWidget {
  const _SharingStatus();

  @override
  Widget build(BuildContext context) {
    final model = context.watch<ServerModel>();
    final running = model.isStart;
    final hideStop =
        bind.mainGetBuildinOption(key: kOptionHideStopService) == 'Y';
    final p = ClientPalette.of(context);
    final active =
        model.clients.where((c) => c.authorized && !c.disconnected).length;

    void toggle() {
      if (!running &&
          gFFI.userModel.userName.value.isEmpty &&
          bind.mainGetLocalOption(key: 'show-scam-warning') != 'N') {
        showScamWarning(context, model);
      } else {
        model.toggleService();
      }
    }

    final status = model.connectStatus;
    final ready = running && status > 0;
    final state = !running
        ? 'Service is not running'
        : status < 0
            ? 'not_ready_status'
            : status == 0
                ? 'connecting_status'
                : active > 0
                    ? 'Connected'
                    : 'Waiting for a connection';
    final mode = model.approveMode == 'click'
        ? 'Manual approval'
        : model.approveMode == 'password'
            ? 'Password only'
            : 'Password or approval';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
              color: p.subtleSurface,
              border: Border.all(color: p.border),
              borderRadius: BorderRadius.circular(16)),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                      color: ready
                          ? p.successFg
                          : running
                              ? p.warningFg
                              : p.muted,
                      shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Expanded(
                  flex: 3,
                  child: Text(
                      [translate(state), if (running && active > 0) '$active']
                          .join(' · '),
                      style: TextStyle(
                          fontSize: 14,
                          color: p.title,
                          fontWeight: FontWeight.w600))),
              const SizedBox(width: 8),
              Flexible(
                  flex: 2,
                  child: Text(translate(mode),
                      textAlign: TextAlign.end,
                      style: TextStyle(fontSize: 12, color: p.muted))),
            ]),
            Divider(color: p.border, height: 26),
            if (running)
              ServerInfo(model: model)
            else
              Text(translate('android_service_will_start_tip'),
                  style: TextStyle(fontSize: 14, color: p.body, height: 1.45)),
            if (!running || !hideStop) ...[
              const SizedBox(height: 13),
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                  backgroundColor: running ? p.dangerBg : p.brand,
                  foregroundColor: running ? p.danger : Colors.white,
                  side: running ? BorderSide(color: p.dangerBorder) : null,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: toggle,
                child: Text(translate(running
                    ? 'Stop sharing service'
                    : 'Start sharing service')),
              ),
            ],
          ]),
        ),
        const SizedBox(height: 12),
        const SharingCaution(),
      ]),
    );
  }
}

class SharingCaution extends StatelessWidget {
  final bool incoming;
  const SharingCaution({super.key, this.incoming = false});

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: p.warningBg,
          border: Border.all(color: p.warningBorder),
          borderRadius: BorderRadius.circular(11)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.gpp_maybe_outlined, size: 17, color: p.warningFg),
        const SizedBox(width: 8),
        Expanded(
            child: Text(
                translate(incoming
                    ? 'Only accept requests from people you trust.'
                    : 'Never share your ID or password with strangers. Beware of fake support calls.'),
                style:
                    TextStyle(fontSize: 13, height: 1.5, color: p.warningFg))),
      ]),
    );
  }
}

class ScamWarningDialog extends StatefulWidget {
  final ServerModel serverModel;

  ScamWarningDialog({required this.serverModel});

  @override
  ScamWarningDialogState createState() => ScamWarningDialogState();
}

class ScamWarningDialogState extends State<ScamWarningDialog> {
  int _countdown = bind.isCustomClient() ? 0 : 12;
  bool show_warning = false;
  late Timer _timer;
  late ServerModel _serverModel;

  @override
  void initState() {
    super.initState();
    _serverModel = widget.serverModel;
    startCountdown();
  }

  void startCountdown() {
    const oneSecond = Duration(seconds: 1);
    _timer = Timer.periodic(oneSecond, (timer) {
      setState(() {
        _countdown--;
        if (_countdown <= 0) {
          timer.cancel();
        }
      });
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isButtonLocked = _countdown > 0;

    final p = ClientPalette.of(context);
    return AlertDialog(
      scrollable: true,
      icon: Icon(Icons.gpp_maybe_rounded, color: p.warningFg, size: 32),
      title: Text(translate('scam_title'),
          style: TextStyle(
              color: p.danger, fontSize: 19, fontWeight: FontWeight.bold)),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text([translate('scam_text1'), translate('scam_text2')].join('\n\n'),
            style: TextStyle(fontSize: 15, color: p.body, height: 1.45)),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(translate("Don't show again"),
              style: const TextStyle(fontSize: 14)),
          controlAffinity: ListTileControlAffinity.leading,
          value: show_warning,
          onChanged: (value) => setState(() => show_warning = value ?? false),
        ),
      ]),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(translate('Decline')),
        ),
        FilledButton(
          onPressed: isButtonLocked
              ? null
              : () {
                  Navigator.of(context).pop();
                  _serverModel.toggleService();
                  if (show_warning) {
                    bind.mainSetLocalOption(
                        key: "show-scam-warning", value: "N");
                  }
                },
          child: Text([
            translate('I Agree'),
            if (isButtonLocked) '($_countdown s)'
          ].join(' ')),
        ),
      ],
    );
  }
}

class ServerInfo extends StatefulWidget {
  ServerInfo({super.key, required ServerModel model})
      : password = model.approveMode != 'click' &&
                model.verificationMethod != kUsePermanentPassword
            ? model.serverPasswd.text
            : null;

  final String? password;

  @override
  State<ServerInfo> createState() => _ServerInfoState();
}

class _ServerInfoState extends State<ServerInfo> with WidgetsBindingObserver {
  bool _revealed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didUpdateWidget(ServerInfo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.password != oldWidget.password) _revealed = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_revealed && state != AppLifecycleState.resumed) {
      setState(() => _revealed = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final model = context.watch<ServerModel>();
    final p = ClientPalette.of(context);

    Widget field(String title, String value, {bool password = false}) {
      final copyable = value.trim().isNotEmpty &&
          value != '-' &&
          value != translate('Generating ...');
      final style = TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: 1,
          fontFeatures: const [FontFeature.tabularFigures()],
          color: password ? p.title : p.primaryFg);
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(translate(title), style: Theme.of(context).textTheme.bodySmall),
        Row(children: [
          Expanded(
            child: password
                ? FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(!copyable || _revealed ? value : '••••••',
                        style: style),
                  )
                : SelectableText(value, style: style),
          ),
          if (password) ...[
            Semantics(
              toggled: _revealed,
              child: IconButton(
                tooltip:
                    translate(_revealed ? 'Hide password' : 'Show password'),
                icon: Icon(_revealed
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined),
                onPressed: copyable
                    ? () => setState(() => _revealed = !_revealed)
                    : null,
              ),
            ),
            IconButton(
              tooltip: translate('Refresh random password'),
              icon: const Icon(Icons.refresh),
              onPressed: () {
                setState(() => _revealed = false);
                bind.mainUpdateTemporaryPassword();
              },
            ),
          ],
          IconButton(
            tooltip: '${translate("Copy to clipboard")} · ${translate(title)}',
            icon: const Icon(Icons.copy_outlined),
            onPressed: !copyable
                ? null
                : () async {
                    await Clipboard.setData(ClipboardData(text: value.trim()));
                    if (context.mounted) showToast(translate('Copied'));
                  },
          ),
        ]),
      ]);
    }

    return IconButtonTheme(
      data: IconButtonThemeData(
          style: IconButton.styleFrom(
              foregroundColor: p.label,
              iconSize: 19,
              padding: EdgeInsets.zero,
              minimumSize: const Size(42, 44))),
      child: Column(children: [
        field('ID', model.serverId.text),
        if (widget.password != null) ...[
          Divider(height: 16, color: p.border),
          field('One-time Password', widget.password!, password: true),
        ],
      ]),
    );
  }
}

class PermissionChecker extends StatefulWidget {
  const PermissionChecker({Key? key}) : super(key: key);

  @override
  State<PermissionChecker> createState() => _PermissionCheckerState();
}

class _PermissionCheckerState extends State<PermissionChecker> {
  static const _folderOptionIndent = 16.0;

  Future<void> _selectFolder() async {
    try {
      final workspace = await gFFI.dialogManager.show<bool>(
          (_, close, __) => CustomAlertDialog(
                title: Text(translate('Change Path')),
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  ListTile(
                    title: Text(translate('RustDesk storage')),
                    onTap: () => close(true),
                  ),
                  ListTile(
                    title: Text('${translate('Other folders')}…'),
                    onTap: () => close(false),
                  ),
                ]),
              ),
          backDismiss: true,
          clickMaskDismiss: true);
      if (workspace == null) return;
      if (workspace) {
        showToast(await AndroidDocuments.workspace(share: true));
        await bind.setLocalFlutterOption(
            k: 'android-file-transfer-folder-setup', v: 'Y');
        return;
      }
      final selected = await AndroidDocuments.selectFolder(share: true);
      if (selected != null) {
        await bind.setLocalFlutterOption(
            k: 'android-file-transfer-folder-setup', v: 'Y');
        showToast(AndroidDocuments.displayPath(selected['path'] as String));
      }
    } catch (error) {
      showToast(error.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final serverModel = Provider.of<ServerModel>(context);
    final hasAudioPermission = androidVersion >= 30;
    final optional = [
      serverModel.fileOk,
      if (hasAudioPermission) serverModel.audioOk,
      serverModel.clipboardOk,
    ];
    final enabled = optional.where((value) => value).length;
    final allowPermChangeInAcceptWindow = option2bool(
        kOptionEnablePermChangeInAcceptWindow,
        bind.mainGetBuildinOption(
          key: kOptionEnablePermChangeInAcceptWindow,
        ));
    final permissionChangeLocked = isAndroid &&
        serverModel.clients.any((c) => !c.disconnected) &&
        !allowPermChangeInAcceptWindow;
    final p = ClientPalette.of(context);
    final ready = serverModel.mediaOk && serverModel.inputOk;
    Widget core(IconData icon, String title, String hint, bool on,
        [VoidCallback? toggle]) {
      return Semantics(
          toggled: on,
          button: toggle != null,
          child: InkWell(
            onTap: toggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 13),
              child: Row(children: [
                Icon(icon, color: p.label, size: 21),
                const SizedBox(width: 14),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(translate(title),
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: p.title)),
                      const SizedBox(height: 3),
                      Text(translate(hint),
                          style: TextStyle(fontSize: 13, color: p.muted)),
                    ])),
                const SizedBox(width: 8),
                Container(
                  decoration: BoxDecoration(
                      color: on ? p.successBg : p.trackSurface,
                      borderRadius: BorderRadius.circular(6)),
                  padding:
                      const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                  child: Text(translate(on ? 'On' : 'Off'),
                      style: TextStyle(
                          fontSize: 12,
                          color: on ? p.successFg : p.label,
                          fontWeight: FontWeight.w600)),
                ),
              ]),
            ),
          ));
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Divider(height: 25, thickness: 8, color: p.subtleSurface),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Column(children: [
          Row(children: [
            Expanded(
                child: Text(translate('Core permissions'),
                    style: TextStyle(color: p.label, fontSize: 13))),
            if (ready)
              Text(translate('Ready'),
                  style: TextStyle(color: p.successFg, fontSize: 13)),
          ]),
          core(Icons.present_to_all_rounded, 'Screen Capture',
              'Share your screen with approved devices', serverModel.mediaOk),
          Divider(height: 1, color: p.border, indent: 35),
          core(
              Icons.touch_app_outlined,
              'Input Control',
              'Allow remote taps and swipes',
              serverModel.inputOk,
              serverModel.toggleInput),
        ]),
      ),
      Divider(height: 12, thickness: 8, color: p.subtleSurface),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(
              [translate('More permissions'), '$enabled/${optional.length}']
                  .join(' · '),
              style: TextStyle(color: p.label, fontSize: 14)),
          children: [
            PermissionRow(
              translate("Transfer file"),
              serverModel.fileOk,
              serverModel.toggleFile,
              enabled: !permissionChangeLocked,
            ),
            if (isAndroid &&
                !bind.isDisableSettings() &&
                !bind.isOutgoingOnly() &&
                bind.mainGetBuildinOption(key: kOptionHideSecuritySetting) !=
                    'Y')
              ListTile(
                dense: true,
                contentPadding: const EdgeInsetsDirectional.only(
                    start: _folderOptionIndent),
                title: Text(translate('Change Path')),
                trailing: const Icon(Icons.chevron_right),
                enabled: !permissionChangeLocked,
                onTap: _selectFolder,
              ),
            hasAudioPermission
                ? PermissionRow(translate("Audio Capture"), serverModel.audioOk,
                    serverModel.toggleAudio,
                    enabled: !permissionChangeLocked)
                : Row(children: [
                    Icon(Icons.info_outline).marginOnly(right: 15),
                    Expanded(
                        child: Text(
                      translate("android_version_audio_tip"),
                      style: const TextStyle(color: MyTheme.darkGray),
                    ))
                  ]),
            PermissionRow(
              translate("Enable clipboard"),
              serverModel.clipboardOk,
              serverModel.toggleClipboard,
              enabled: !permissionChangeLocked,
            ),
          ],
        ),
      ),
    ]);
  }
}

class PermissionRow extends StatelessWidget {
  const PermissionRow(this.name, this.isOk, this.onPressed,
      {Key? key, this.enabled = true})
      : super(key: key);

  final String name;
  final bool isOk;
  final VoidCallback onPressed;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
        contentPadding: EdgeInsets.all(0),
        title: Text(name),
        value: isOk,
        onChanged: enabled
            ? (bool value) {
                onPressed();
              }
            : null);
  }
}

/// A request can only narrow capabilities already available to this connection.
/// Permission changes are sent before accepting, never when toggling or declining.
class AndroidConnectionRequest extends StatefulWidget {
  final ServerModel model;
  final Client client;
  final VoidCallback close;
  const AndroidConnectionRequest(
      {super.key,
      required this.model,
      required this.client,
      required this.close});

  @override
  State<AndroidConnectionRequest> createState() =>
      _AndroidConnectionRequestState();
}

class _AndroidConnectionRequestState extends State<AndroidConnectionRequest> {
  final _declined = <String>{};
  bool _busy = false;
  bool _failed = false;

  Client get client => widget.client;
  ServerModel get model => widget.model;
  bool get _live =>
      mounted &&
      !client.disconnected &&
      !client.authorized &&
      model.clients.any((c) => identical(client, c));
  bool get _accept => _live && model.approveMode != 'password';
  bool get _editable => option2bool(kOptionEnablePermChangeInAcceptWindow,
      bind.mainGetBuildinOption(key: kOptionEnablePermChangeInAcceptWindow));
  bool get _remote => client.type_() == ClientType.remote;

  void _reject() {
    if (_busy) return;
    if (_live) model.sendLoginResponse(client, false);
    widget.close();
  }

  Future<void> _approve() async {
    if (_busy || !_accept) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      for (final name in _declined) {
        if (!_accept) return;
        if (!_editable) throw StateError('Permission policy changed');
        await bind.cmSwitchPermission(
            connId: client.id, name: name, enabled: false);
        if (!_accept) return;
        if (name == 'keyboard') client.keyboard = false;
        if (name == 'clipboard') client.clipboard = false;
        if (name == 'file') client.file = false;
      }
      if (!_accept) return;
      model.sendLoginResponse(client, true);
      widget.close();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _permission(String key, String title, bool enabled) {
    final canChange = enabled && _editable && !_busy && _accept;
    return CheckboxListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(translate(title), style: const TextStyle(fontSize: 14)),
      value: enabled && !_declined.contains(key),
      onChanged: !canChange
          ? null
          : (v) => setState(() {
                if (v == true) {
                  _declined.remove(key);
                } else {
                  _declined.add(key);
                }
              }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final title = client.isFileTransfer
        ? 'Transfer file'
        : client.isViewCamera
            ? 'View camera'
            : client.isTerminal
                ? 'Terminal'
                : 'Remote control request';
    return ListenableBuilder(
        listenable: model,
        builder: (context, _) => CustomAlertDialog(
              title: Row(children: [
                Expanded(
                    child: Text(translate(title),
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 17,
                            color: p.title))),
                IconButton(
                    tooltip: translate('Close'),
                    onPressed: _busy ? null : widget.close,
                    icon: const Icon(Icons.close_rounded, size: 20)),
              ]),
              content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ClientInfo(client),
                    const SizedBox(height: 6),
                    const SharingCaution(incoming: true),
                    if (_remote) ...[
                      const SizedBox(height: 8),
                      _permission('keyboard', 'Input Control',
                          client.keyboard && model.inputOk),
                      _permission('clipboard', 'Enable clipboard',
                          client.clipboard && model.clipboardOk),
                      _permission('file', 'Enable file copy and paste',
                          client.file && model.fileOk),
                    ],
                    if (_failed)
                      Text(translate('Failed'),
                          style: TextStyle(color: p.danger)),
                  ]),
              actions: [
                OutlinedButton(
                    style: OutlinedButton.styleFrom(
                        foregroundColor: p.danger,
                        side: BorderSide(color: p.dangerBorder)),
                    onPressed: _busy ? null : _reject,
                    child: Text(translate('Decline'))),
                if (_accept)
                  FilledButton(
                      onPressed: _busy ? null : _approve,
                      child: Text(translate('Accept'))),
              ],
              onCancel: _reject,
            ));
  }
}

class ConnectionManager extends StatefulWidget {
  const ConnectionManager({Key? key}) : super(key: key);

  @override
  State<ConnectionManager> createState() => _ConnectionManagerState();
}

class _ConnectionManagerState extends State<ConnectionManager> {
  final _firstCard = GlobalKey();
  int? _firstId;

  @override
  Widget build(BuildContext context) {
    final serverModel = Provider.of<ServerModel>(context);
    final clients = [
      ...serverModel.clients.reversed
          .where((client) => !client.authorized && !client.disconnected),
      ...serverModel.clients.reversed
          .where((client) => client.authorized && !client.disconnected),
    ];
    final first = clients.isEmpty ? null : clients.first.id;
    if (first != null && first != _firstId) {
      // Reveal the request, not the permissions at the end of the page.
      // On a tall screen the status and the whole card fit together.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final card = _firstCard.currentContext;
        if (!mounted || first != _firstId || card == null) return;
        Scrollable.ensureVisible(card,
            alignment: 1, duration: const Duration(milliseconds: 200));
      });
    }
    _firstId = first;
    return Column(
        children: clients
            .map((client) => PaddingCard(
                key: client.id == first ? _firstCard : ValueKey(client.id),
                title: translate(
                    client.isFileTransfer ? "Transfer file" : "Share screen"),
                titleIcon: client.isFileTransfer
                    ? Icon(Icons.folder_outlined)
                    : Icon(Icons.mobile_screen_share),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(child: ClientInfo(client)),
                          if (!client.isFileTransfer && client.authorized)
                            IconButton(
                                tooltip: translate('Chat'),
                                onPressed: () {
                                  HomePage.homeKey.currentState
                                      ?.openConversation(
                                          MessageKey(client.peerId, client.id));
                                },
                                icon: unreadTopRightBuilder(
                                    client.unreadChatMessageCount))
                        ],
                      ),
                      client.authorized
                          ? const SizedBox.shrink()
                          : Text(
                              translate("android_new_connection_tip"),
                              style: Theme.of(context).textTheme.bodyMedium,
                            ).marginOnly(bottom: 5),
                      client.authorized
                          ? _buildDisconnectButton(context, serverModel, client)
                          : _buildNewConnectionHint(serverModel, client),
                      if (client.incomingVoiceCall && !client.inVoiceCall)
                        ..._buildNewVoiceCallHint(context, serverModel, client),
                    ])))
            .toList());
  }

  Widget _buildDisconnectButton(
      BuildContext context, ServerModel model, Client client) {
    final disconnectButton = ElevatedButton.icon(
      style: ElevatedButton.styleFrom(
        backgroundColor: Theme.of(context).colorScheme.error,
        foregroundColor: Theme.of(context).colorScheme.onError,
      ),
      icon: const Icon(Icons.close),
      onPressed: () async {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(translate('Are you sure to close the connection?')),
            content: Text('${client.name}\n${client.peerId}'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(translate('Cancel')),
              ),
              TextButton(
                style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error),
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(translate('Disconnect')),
              ),
            ],
          ),
        );
        if (confirmed != true ||
            !context.mounted ||
            client.disconnected ||
            !model.clients.any((c) => identical(c, client))) return;
        bind.cmCloseConnection(connId: client.id);
        gFFI.invokeMethod("cancel_notification", client.id);
      },
      label: Text(translate("Disconnect")),
    );
    final buttons = [disconnectButton];
    if (client.inVoiceCall) {
      buttons.insert(
        0,
        ElevatedButton.icon(
          style:
              ButtonStyle(backgroundColor: WidgetStatePropertyAll(Colors.red)),
          icon: const Icon(Icons.phone),
          label: Text(translate("Stop")),
          onPressed: () {
            bind.cmCloseVoiceCall(id: client.id);
            gFFI.invokeMethod("cancel_notification", client.id);
          },
        ),
      );
    }

    if (buttons.length == 1) {
      return Container(
        alignment: Alignment.centerRight,
        child: disconnectButton,
      );
    } else {
      return Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 8,
        runSpacing: 6,
        children: buttons,
      );
    }
  }

  Widget _buildNewConnectionHint(ServerModel serverModel, Client client) {
    return Wrap(alignment: WrapAlignment.end, spacing: 12, children: [
      TextButton(
          child: Text(translate("Dismiss")),
          onPressed: () {
            if (!client.disconnected &&
                !client.authorized &&
                serverModel.clients.contains(client)) {
              serverModel.sendLoginResponse(client, false);
            }
          }),
      if (serverModel.approveMode != 'password')
        ElevatedButton.icon(
            icon: const Icon(Icons.check),
            label: Text(translate("Review request")),
            onPressed: () {
              if (!client.disconnected &&
                  !client.authorized &&
                  serverModel.clients.contains(client)) {
                serverModel.showLoginDialog(client);
              }
            }),
    ]);
  }

  List<Widget> _buildNewVoiceCallHint(
      BuildContext context, ServerModel serverModel, Client client) {
    return [
      Text(
        translate("android_new_voice_call_tip"),
        style: Theme.of(context).textTheme.bodyMedium,
      ).marginOnly(bottom: 5),
      Wrap(alignment: WrapAlignment.end, spacing: 12, children: [
        TextButton(
            child: Text(translate("Dismiss")),
            onPressed: () {
              serverModel.handleVoiceCall(client, false);
            }),
        if (serverModel.approveMode != 'password')
          ElevatedButton.icon(
              icon: const Icon(Icons.check),
              label: Text(translate("Accept")),
              onPressed: () {
                serverModel.handleVoiceCall(client, true);
              }),
      ])
    ];
  }
}

class PaddingCard extends StatelessWidget {
  const PaddingCard({Key? key, required this.child, this.title, this.titleIcon})
      : super(key: key);

  final String? title;
  final Icon? titleIcon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final children = [child];
    if (title != null) {
      children.insert(
          0,
          Padding(
              padding: const EdgeInsets.fromLTRB(0, 5, 0, 8),
              child: Row(
                children: [
                  titleIcon?.marginOnly(right: 10) ?? const SizedBox.shrink(),
                  Expanded(
                    child: Text(title!,
                        style: Theme.of(context)
                            .textTheme
                            .titleLarge
                            ?.merge(TextStyle(fontWeight: FontWeight.bold))),
                  )
                ],
              )));
    }
    return SizedBox(
        width: double.maxFinite,
        child: Card(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(15),
            side: BorderSide(color: ClientPalette.of(context).border),
          ),
          color: ClientPalette.of(context).surface,
          elevation: 0,
          margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Padding(
            padding:
                const EdgeInsets.symmetric(vertical: 15.0, horizontal: 20.0),
            child: Column(
              children: children,
            ),
          ),
        ));
  }
}

class ClientInfo extends StatelessWidget {
  final Client client;
  ClientInfo(this.client);

  @override
  Widget build(BuildContext context) {
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(children: [
          Row(
            children: [
              Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: _buildAvatar(context)),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(client.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: ClientPalette.of(context).title)),
                    const SizedBox(height: 4),
                    Text(client.peerId,
                        style: Theme.of(context).textTheme.bodyMedium)
                  ]))
            ],
          ),
        ]));
  }

  Widget _buildAvatar(BuildContext context) {
    final fallback = CircleAvatar(
      backgroundColor: str2color(client.name,
          Theme.of(context).brightness == Brightness.light ? 255 : 150),
      child: Text(client.name.isNotEmpty ? client.name.characters.first : '?'),
    );
    return buildAvatarWidget(
          avatar: client.avatar,
          size: 40,
          fallback: fallback,
        ) ??
        fallback;
  }
}

void androidChannelInit() {
  gFFI.setMethodCallHandler((method, arguments) {
    debugPrint("flutter got android msg,$method,$arguments");
    try {
      switch (method) {
        case "start_capture":
          {
            gFFI.dialogManager.dismissAll();
            gFFI.serverModel.updateClientState();
            break;
          }
        case "on_state_changed":
          {
            var name = arguments["name"] as String;
            var value = arguments["value"] as String == "true";
            debugPrint("from jvm:on_state_changed,$name:$value");
            gFFI.serverModel.changeStatue(name, value);
            break;
          }
        case "on_android_permission_result":
          {
            var type = arguments["type"] as String;
            var result = arguments["result"] as bool;
            AndroidPermissionManager.complete(type, result);
            break;
          }
        case "on_media_projection_canceled":
          {
            gFFI.serverModel.stopService();
            break;
          }
        case "msgbox":
          {
            var type = arguments["type"] as String;
            var title = arguments["title"] as String;
            var text = arguments["text"] as String;
            var link = (arguments["link"] ?? '') as String;
            msgBox(gFFI.sessionId, type, title, text, link, gFFI.dialogManager);
            break;
          }
        case "stop_service":
          {
            print(
                "stop_service by kotlin, isStart:${gFFI.serverModel.isStart}");
            if (gFFI.serverModel.isStart) {
              gFFI.serverModel.stopService();
            }
            break;
          }
      }
    } catch (e) {
      debugPrintStack(label: "MethodCallHandler err:$e");
    }
    return "";
  });
}

void showScamWarning(BuildContext context, ServerModel serverModel) {
  showDialog(
    context: context,
    builder: (BuildContext context) {
      return ScamWarningDialog(serverModel: serverModel);
    },
  );
}
