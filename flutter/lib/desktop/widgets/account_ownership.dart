import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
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
          '解除本机绑定',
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
  if (name.isEmpty) return '未登录';
  return display.isEmpty || display == name ? '@$name' : '@$name · $display';
}

String get _ownership {
  final state = localOwnership.snapshot.value;
  if (state == null) return '归属未知';
  if (state['bound_owner_id'] == '') return '未绑定账户';
  return '已归属 @${state['bound_owner_name']}';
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
    final theme = Theme.of(context);
    final p = DesktopUiPalette.of(context);
    return Container(
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
          color: theme.cardColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.border)),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () {
          localOwnership.refresh();
          widget.open();
        },
        child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            child: Row(children: [
              Icon(Icons.account_circle_outlined,
                  size: 20, color: DesktopUiPalette.accent),
              const SizedBox(width: 8),
              Expanded(
                  child: Obx(() => Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('控制端 · $_identity',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color: p.title,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13)),
                            const SizedBox(height: 3),
                            Text('本机 · $_ownership',
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall
                                    ?.copyWith(color: p.muted)),
                          ]))),
              Icon(Icons.chevron_right, size: 16, color: p.muted),
            ])),
      ),
    );
  }
}

class ControllerAccount extends StatelessWidget {
  const ControllerAccount({super.key});
  @override
  Widget build(BuildContext context) => Obx(() {
        final p = DesktopUiPalette.of(context);
        final loggedIn = gFFI.userModel.isLogin;
        final api = localOwnership.api.value.trim();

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
                    DesktopBadge(
                      text: loggedIn ? '已登录' : '未登录',
                      tone: loggedIn
                          ? DesktopBadgeTone.success
                          : DesktopBadgeTone.neutral,
                      showDot: loggedIn,
                    ),
                  ],
                ),
                if (loggedIn)
                  DesktopButton(
                    label: '退出登录',
                    icon: Icons.logout_rounded,
                    height: 30,
                    variant: DesktopButtonVariant.dangerOutline,
                    onPressed:
                        localOwnership.busy.value ? null : logOutConfirmDialog,
                  )
                else
                  DesktopButton(
                    label: '登录账户',
                    icon: Icons.login_rounded,
                    height: 30,
                    variant: DesktopButtonVariant.primary,
                    onPressed: () => loginDialog(),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            DesktopCopyField(
              label: 'API 服务器',
              value: api.isEmpty ? '未配置' : api,
              copyTooltip: '复制 API 服务器地址',
            ),
            const SizedBox(height: 8),
            Text(
              '切换或退出控制端账户不会解除本机被控归属绑定。',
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
                      '归属状态',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: p.muted,
                      ),
                    ),
                  ),
                  DesktopBadge(
                    text: bound ? '已绑定' : (state == null ? '未知' : '未绑定'),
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
                  label: '本机 ID',
                  value: idText,
                  copyTooltip: '复制本机 ID',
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
                                '允许同账户和获授权账户免密直连',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: mine ? p.title : p.muted,
                                ),
                              ),
                              if (!mine) ...[
                                const SizedBox(height: 2),
                                Text(
                                  '请登录归属账户 @${state['bound_owner_name']} 以更改此设置',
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
                    label: bound ? '将本机转移至 @$user' : '将本机绑定至当前账户',
                    icon: Icons.link_rounded,
                    height: 30,
                    variant: DesktopButtonVariant.primary,
                    onPressed: busy ? null : () => changeOwnership(context),
                  ),
                if (!bound)
                  DesktopButton(
                    label: '部署码 / Key 接入',
                    icon: Icons.vpn_key_outlined,
                    height: 30,
                    variant: DesktopButtonVariant.softPrimary,
                    onPressed: busy
                        ? null
                        : () => loginDialog(initialEnrollMode: true),
                  ),
                if (bound)
                  DesktopButton(
                    label: '解除本机绑定',
                    icon: Icons.link_off_rounded,
                    height: 30,
                    variant: DesktopButtonVariant.dangerOutline,
                    onPressed: busy
                        ? null
                        : () => changeOwnership(context, unbind: true),
                  ),
                DesktopButton(
                  label: '刷新归属',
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
