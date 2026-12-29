import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../common/hbbs/login_server.dart';
import '../../common/hbbs/qr_login.dart';
import '../../consts.dart';
import '../../models/platform_model.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/login.dart';
import '../../models/account_devices.dart';
import '../../utils/http_service.dart';
import 'account_ui_kit.dart';

RoundedRectangleBorder accountDialogShape(BuildContext context) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(12),
    side: BorderSide(
        color: dark ? const Color(0xFF283040) : const Color(0xFFE2E8F0)),
  );
}

Future<bool> confirmAccountAction(
  BuildContext context,
  String title,
  String details, {
  Widget? extra,
  bool destructive = false,
}) async {
  return await showDialog<bool>(
        context: context,
        builder: (context) {
          final p = DesktopUiPalette.of(context);
          return DesktopDialogShell(
            icon: destructive
                ? Icons.warning_amber_rounded
                : Icons.help_outline_rounded,
            title: title,
            destructiveHeader: destructive,
            width: 420,
            onClose: () => Navigator.pop(context, false),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  details,
                  style: TextStyle(
                    fontSize: 13,
                    color: p.body,
                    height: 1.5,
                  ),
                ),
                if (extra != null) extra,
              ],
            ),
            actions: [
              DesktopButton(
                label: '取消',
                variant: DesktopButtonVariant.secondary,
                onPressed: () => Navigator.pop(context, false),
              ),
              DesktopButton(
                label: title,
                variant: destructive
                    ? DesktopButtonVariant.danger
                    : DesktopButtonVariant.primary,
                onPressed: () => Navigator.pop(context, true),
              ),
            ],
          );
        },
      ) ==
      true;
}

Future<void> changeOwnership(BuildContext context,
    {bool unbind = false, bool waitForRegistration = false}) async {
  final token = accountToken;
  final user = gFFI.userModel.userName.value;
  final model = localOwnership;
  try {
    if (unbind &&
        !await confirmAccountAction(
          context,
          translate('Unlink this computer'),
          '本机将从原账户及共享列表中移除，当前控制端登录状态不变。',
          destructive: true,
        )) return;
    if (!unbind && (token.isEmpty || token != accountToken)) return;
    final request = <String, dynamic>{
      'action': unbind ? 'unbind-self' : 'bind-self',
      if (!unbind && waitForRegistration) 'wait_for_registration': true,
    };
    var result = await model.action(request);
    if (!unbind && result['error'] == 'device_already_owned') {
      if (!context.mounted ||
          !await confirmAccountAction(
            context,
            '转移归属',
            '将本机从 @${result['owner_hint']} 转移至 @$user？原账户的共享权限将被撤销。',
            destructive: true,
          )) return;
      if (token != accountToken || user != gFFI.userModel.userName.value) {
        return;
      }
      result = await model.action({...request, 'force_transfer': true});
    }
    if (result['accepted'] != true) throw result['error'] ?? '服务未确认操作';
    BotToast.showText(text: unbind ? '本机已解绑' : '本机已归属 @$user');
    await gFFI.groupModel.pull();
  } catch (e) {
    BotToast.showText(text: '本机归属更新失败 · $e');
  }
}

Future<void> _setAccess(bool allow) async {
  final model = localOwnership;
  final state = model.snapshot.value;
  if (model.busy.value || state == null || model.id.isEmpty) return;
  model.busy.value = true;
  try {
    final result = await deviceRequest(
        'devices/${Uri.encodeComponent(model.id.value)}',
        token: accountToken,
        method: HttpMethod.patch,
        body: {'allow_account_conn': allow});
    if (result['owner_id'] == state['bound_owner_id']) {
      model.snapshot.value = {
        ...state,
        'allow_account_conn': result['allow_account_conn']
      };
    }
    await gFFI.groupModel.pull();
  } catch (e) {
    BotToast.showText(text: '免密设置更新失败 · $e');
  } finally {
    model.busy.value = false;
  }
}

String get _identity {
  final user = gFFI.userModel;
  final name = user.userName.value;
  final display = user.displayName.value;
  if (name.isEmpty) return translate('Not signed in');
  return display.isEmpty || display == name ? '@$name' : '@$name · $display';
}

String get _ownership {
  final state = localOwnership.snapshot.value;
  if (state == null) return translate('Ownership unknown');
  if (state['bound_owner_id'] == '') {
    return translate('Not linked to an account');
  }
  return [translate('Owner'), "@${state['bound_owner_name']}"].join(' ');
}

String get displayedLoginServer {
  localOwnership.serverConfigVersion.value;
  final server = localOwnership.api.value;
  if (server.isEmpty) return '';
  return LoginServer.fromCurrent(server).suggested;
}

class AccountEntry extends StatefulWidget {
  final VoidCallback open;
  const AccountEntry({super.key, required this.open});

  @override
  State<AccountEntry> createState() => _AccountEntryState();
}

class _AccountEntryState extends State<AccountEntry>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    localOwnership.refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) localOwnership.refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    void openSettings() {
      localOwnership.refresh();
      widget.open();
    }

    return Obx(() {
      final user = gFFI.userModel;
      final loggedIn = user.isLogin;
      final name =
          loggedIn ? user.accountLabelWithHandle : translate('Not signed in');
      final server = displayedLoginServer;
      final endpoint = Uri.tryParse(server);
      final label = endpoint?.host.isNotEmpty == true ? endpoint!.host : server;
      final canScan =
          bind.mainGetBuildinOption(key: kOptionHideAccountPasswordLogin) !=
                  'Y' &&
              !isPublicApiServer(server) &&
              QrLoginServer.supports(server);
      final avatar = CircleAvatar(
          radius: 17,
          backgroundColor: loggedIn ? p.brand : p.trackSurface,
          foregroundColor: loggedIn ? Colors.white : p.muted,
          child: loggedIn && name.isNotEmpty
              ? Text(name.characters.first.toUpperCase(),
                  style: const TextStyle(fontSize: 15))
              : const Icon(Icons.person_outline, size: 19));
      final image = loggedIn
          ? buildAvatarWidget(
              avatar: bind.mainResolveAvatarUrl(avatar: user.avatar.value),
              size: 34,
              borderRadius: 17,
              fallback: avatar)
          : null;
      return Material(
          color: Colors.transparent,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            InkWell(
              onTap: loggedIn ? openSettings : () => loginDialog(),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    image ?? avatar,
                    const SizedBox(width: 10),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Row(children: [
                            Flexible(
                                child: Text(name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        color: p.title,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 14))),
                            if (loggedIn)
                              Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: Icon(Icons.circle,
                                      size: 7, color: p.successFg)),
                          ]),
                          if (label.isNotEmpty)
                            Tooltip(
                                message: server,
                                child: Text(label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        color: p.muted, fontSize: 12))),
                        ])),
                    IconButton(
                        tooltip: translate('Account'),
                        icon: Icon(Icons.settings_outlined,
                            size: 16, color: p.label),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                            width: 30, height: 30),
                        onPressed: openSettings),
                  ])),
            ),
            const SizedBox(height: 5),
            Row(children: [
              Text(translate('This device'),
                  style: TextStyle(color: p.muted, fontSize: 12)),
              const SizedBox(width: 8),
              Expanded(
                  child: Tooltip(
                      message: _ownership,
                      child: Text(_ownership,
                          maxLines: 1,
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: p.body, fontSize: 12)))),
            ]),
            const SizedBox(height: 4),
            Row(children: [
              if (!loggedIn)
                Flexible(
                    child: TextButton(
                        style: TextButton.styleFrom(
                            foregroundColor: p.primaryFg,
                            minimumSize: const Size(0, 30),
                            padding: const EdgeInsets.symmetric(horizontal: 3)),
                        onPressed: () => loginDialog(),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(
                              canScan
                                  ? Icons.qr_code_rounded
                                  : Icons.login_rounded,
                              size: 15),
                          const SizedBox(width: 5),
                          Flexible(
                              child: Text(
                                  translate(canScan ? 'QR login' : 'Login'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12))),
                        ]))),
              if (!loggedIn) const SizedBox(width: 6),
              Expanded(
                  child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: TextButton(
                          style: TextButton.styleFrom(
                              foregroundColor: p.label,
                              minimumSize: const Size(0, 30),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 2)),
                          onPressed: openSettings,
                          child: Text(translate('Ownership and access'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12))))),
            ]),
          ]));
    });
  }
}

class ControllerAccount extends StatelessWidget {
  const ControllerAccount({super.key});
  @override
  Widget build(BuildContext context) => Obx(() {
        final p = DesktopUiPalette.of(context);
        final loggedIn = gFFI.userModel.isLogin;
        final api = displayedLoginServer;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _identity,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: p.title,
                      ),
                    ),
                    if (loggedIn)
                      DesktopBadge(
                        text: translate('Signed in'),
                        tone: DesktopBadgeTone.success,
                        showDot: true,
                      ),
                  ],
                ),
                if (loggedIn)
                  DesktopButton(
                    label: translate('Logout'),
                    icon: Icons.logout_rounded,
                    height: 30,
                    variant: DesktopButtonVariant.dangerOutline,
                    onPressed:
                        localOwnership.busy.value ? null : logOutConfirmDialog,
                  )
                else
                  DesktopButton(
                    label: translate('Login'),
                    icon: Icons.login_rounded,
                    height: 30,
                    variant: DesktopButtonVariant.primary,
                    onPressed: () => loginDialog(),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            DesktopCopyField(
              label: translate(loggedIn ? 'API Server' : 'Login server'),
              value: api.isEmpty ? translate('Not configured') : api,
              copyTooltip: translate('Copy server address'),
            ),
            const SizedBox(height: 8),
            Text(
              translate(
                  'Switching accounts or signing out does not unlink this computer.'),
              style: TextStyle(fontSize: 12, color: p.muted),
            ),
          ],
        );
      });
}

class LocalAccount extends StatelessWidget {
  const LocalAccount({super.key});
  @override
  Widget build(BuildContext context) => Obx(() {
        final p = DesktopUiPalette.of(context);
        final model = localOwnership;
        final state = model.snapshot.value;
        final bound = state != null && state['bound_owner_id'] != '';
        final user = gFFI.userModel.userName.value;
        final mine =
            bound && user.isNotEmpty && state['bound_owner_name'] == user;
        final busy = model.busy.value;
        final idText = model.id.value.isEmpty ? '-' : formatID(model.id.value);

        Widget statusBox = Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            color: p.recessedSurface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: p.border, width: 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      translate('Ownership'),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: p.muted,
                      ),
                    ),
                  ),
                  DesktopBadge(
                    text: bound
                        ? translate('Linked')
                        : (state == null
                            ? translate('Unknown')
                            : translate('Not linked')),
                    tone: bound
                        ? DesktopBadgeTone.success
                        : DesktopBadgeTone.neutral,
                    showDot: bound,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      bound ? '@${state['bound_owner_name']}' : _ownership,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: p.title,
                      ),
                    ),
                  ),
                  if (bound && state['bind_epoch'] != null) ...[
                    const SizedBox(width: 6),
                    DesktopBadge(
                      text: "v${state['bind_epoch']}",
                      monospace: true,
                    ),
                  ],
                ],
              ),
            ],
          ),
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final idBox = DesktopCopyField(
                  label: translate('Local ID'),
                  value: idText,
                  copyTooltip: translate('Copy local ID'),
                );
                if (constraints.maxWidth >= 460) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: idBox),
                      const SizedBox(width: 10),
                      Expanded(child: statusBox),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    idBox,
                    const SizedBox(height: 8),
                    statusBox,
                  ],
                );
              },
            ),
            if (bound) ...[
              const SizedBox(height: 10),
              Material(
                color: p.recessedSurface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                  side: BorderSide(color: p.border, width: 1),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  hoverColor: DesktopUiPalette.accent.withOpacity(0.05),
                  onTap: mine && !busy
                      ? () => _setAccess(!(state['allow_account_conn'] == true))
                      : null,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                translate(
                                    'Allow passwordless connections from the owner and authorized accounts'),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: mine ? p.title : p.muted,
                                ),
                              ),
                              if (!mine) ...[
                                const SizedBox(height: 2),
                                Text(
                                  [
                                    translate(
                                        'Sign in as the owner to change this setting.'),
                                    "@${state['bound_owner_name']}"
                                  ].join(' '),
                                  style:
                                      TextStyle(fontSize: 11.5, color: p.muted),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        DesktopCleanSwitch(
                          value: state['allow_account_conn'] == true,
                          onChanged: mine && !busy ? _setAccess : null,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (state != null && user.isNotEmpty && !mine)
                  DesktopButton(
                    label: bound
                        ? [translate('Transfer this computer to'), "@$user"]
                            .join(' ')
                        : translate('Link this computer to my account'),
                    icon: Icons.link_rounded,
                    height: 30,
                    variant: DesktopButtonVariant.primary,
                    onPressed: busy ? null : () => changeOwnership(context),
                  ),
                if (!bound)
                  DesktopButton(
                    label: translate('Deployment code / Key'),
                    icon: Icons.vpn_key_outlined,
                    height: 30,
                    variant: DesktopButtonVariant.softPrimary,
                    onPressed: busy
                        ? null
                        : () => loginDialog(initialEnrollMode: true),
                  ),
                if (bound)
                  DesktopButton(
                    label: translate('Unlink this computer'),
                    icon: Icons.link_off_rounded,
                    height: 30,
                    variant: DesktopButtonVariant.dangerOutline,
                    onPressed: busy
                        ? null
                        : () => changeOwnership(context, unbind: true),
                  ),
                DesktopButton(
                  label: translate('Refresh ownership'),
                  icon: Icons.refresh_rounded,
                  height: 30,
                  variant: DesktopButtonVariant.secondary,
                  onPressed: busy ? null : model.refresh,
                ),
              ],
            ),
          ],
        );
      });
}
