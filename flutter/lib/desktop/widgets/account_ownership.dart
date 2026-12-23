import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../common/widgets/login.dart';
import '../../models/account_devices.dart';
import '../../utils/http_service.dart';

RoundedRectangleBorder accountDialogShape(BuildContext context) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(12),
    side: BorderSide(
        color: dark ? const Color(0xFF283040) : const Color(0xFFE2E8F0)),
  );
}

Future<bool> confirmAccountAction(
    BuildContext context, String title, String details,
    {Widget? extra}) async {
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          shape: accountDialogShape(context),
          title: Text(title),
          content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(details), if (extra != null) extra]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(title)),
          ],
        ),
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
            context, '解除本机绑定', '本机将从原账户及共享列表中移除，登录状态不变。')) return;
    if (!unbind && (token.isEmpty || token != accountToken)) return;
    final request = <String, dynamic>{
      'action': unbind ? 'unbind-self' : 'bind-self',
      if (!unbind && waitForRegistration) 'wait_for_registration': true,
    };
    var result = await model.action(request);
    if (!unbind && result['error'] == 'device_already_owned') {
      if (!context.mounted ||
          !await confirmAccountAction(context, '转移归属',
              '将本机从 @${result['owner_hint']} 转移至 @$user？原账户的共享权限将被撤销。')) return;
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
    final dark = theme.brightness == Brightness.dark;
    final muted = dark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    return Container(
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
          color: theme.cardColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color: dark ? const Color(0xFF283040) : const Color(0xFFE2E8F0))),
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
                  size: 20, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 8),
              Expanded(
                  child: Obx(() => Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('控制端 · $_identity',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color: dark
                                        ? const Color(0xFFF1F5F9)
                                        : const Color(0xFF0F172A),
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13)),
                            const SizedBox(height: 3),
                            Text('本机 · $_ownership',
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall
                                    ?.copyWith(color: muted)),
                          ]))),
              Icon(Icons.chevron_right, size: 16, color: muted),
            ])),
      ),
    );
  }
}

class ControllerAccount extends StatelessWidget {
  const ControllerAccount({super.key});
  @override
  Widget build(BuildContext context) => Obx(() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_identity, style: Theme.of(context).textTheme.titleMedium),
          Text('API · ${localOwnership.api.value}'),
          const Text('切换或退出控制端账户不会解除本机绑定。'),
          const SizedBox(height: 8),
          if (gFFI.userModel.isLogin)
            OutlinedButton(
                onPressed:
                    localOwnership.busy.value ? null : logOutConfirmDialog,
                child: const Text('退出登录'))
          else
            FilledButton(
                onPressed: () => loginDialog(), child: const Text('登录')),
        ],
      ));
}

class LocalAccount extends StatelessWidget {
  const LocalAccount({super.key});
  @override
  Widget build(BuildContext context) => Obx(() {
        final model = localOwnership;
        final state = model.snapshot.value;
        final bound = state != null && state['bound_owner_id'] != '';
        final user = gFFI.userModel.userName.value;
        final mine =
            bound && user.isNotEmpty && state['bound_owner_name'] == user;
        final busy = model.busy.value;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('本机 ID · ${model.id.value}'),
          Text(bound ? '$_ownership · v${state['bind_epoch']}' : _ownership,
              style: Theme.of(context).textTheme.titleMedium),
          if (bound) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('允许同账户和获授权账户免密直连'),
              subtitle: mine ? null : const Text('请登录归属账户以更改此设置'),
              value: state['allow_account_conn'] == true,
              onChanged: mine && !busy ? _setAccess : null,
            ),
          ],
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            if (state != null && user.isNotEmpty && !mine)
              FilledButton(
                  onPressed: busy ? null : () => changeOwnership(context),
                  child: Text(bound ? '将本机转移至 @$user' : '将本机绑定至当前账户')),
            if (!bound)
              OutlinedButton(
                  onPressed:
                      busy ? null : () => loginDialog(initialEnrollMode: true),
                  child: const Text('部署码 / Key 接入')),
            if (bound)
              OutlinedButton(
                  onPressed: busy
                      ? null
                      : () => changeOwnership(context, unbind: true),
                  child: const Text('解除本机绑定')),
            TextButton.icon(
                onPressed: busy ? null : model.refresh,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('刷新归属')),
          ]),
        ]);
      });
}
