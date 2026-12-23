import 'dart:async';

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common.dart';
import '../../models/account_devices.dart';
import '../../utils/http_service.dart';
import 'account_ownership.dart';

const scopeNames = {1: '观看', 2: '控制', 4: '文件传输', 8: '终端', 16: '端口转发'};

String scopeLabel(int bits) => scopeNames.entries
    .where((e) => (bits & e.key) != 0)
    .map((e) => e.value)
    .join(' / ');

String expiryLabel(int? expiry) {
  if (expiry == null) return '长期';
  final until = DateTime.fromMillisecondsSinceEpoch(expiry * 1000);
  final left = until.difference(DateTime.now());
  if (left.isNegative) return '已过期';
  final remaining = left.inHours >= 24
      ? '${left.inDays} 天'
      : left.inHours > 0
          ? '${left.inHours} 小时'
          : '${(left.inSeconds / 60).ceil()} 分钟';
  return '剩余 $remaining · ${until.toString().substring(0, 16)} 到期';
}

Future<void> unbindAccountDevice(BuildContext context, AccountPeer peer) async {
  final token = accountToken;
  if (!peer.mine ||
      !await confirmAccountAction(
          context, '远程解绑', '解除设备 ${peer.id} 的绑定并撤销它的全部共享？')) return;
  try {
    await deviceRequest('${peer.path}/binding',
        method: HttpMethod.delete, token: token);
    await gFFI.groupModel.pull();
    await localOwnership.refresh();
  } catch (e) {
    BotToast.showText(text: '解绑失败 · $e');
  }
}

Future<void> deviceDialog(BuildContext context,
        {AccountPeer? peer, bool edit = false}) =>
    showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _Manager(peer: peer, edit: edit));

class _Manager extends StatefulWidget {
  final AccountPeer? peer;
  final bool edit;
  const _Manager({this.peer, required this.edit});

  @override
  State<_Manager> createState() => _ManagerState();
}

class _ManagerState extends State<_Manager> {
  late final StreamSubscription<String> accountChanges;
  final token = accountToken;
  bool get deploy => widget.peer == null;
  String get path => deploy
      ? 'enroll-tokens'
      : widget.edit
          ? widget.peer!.path
          : '${widget.peer!.path}/grants';
  late final name =
      TextEditingController(text: widget.edit ? widget.peer!.alias : '');
  late final tags = TextEditingController(text: widget.peer?.tags.join(', '));
  final limit = TextEditingController(text: '10');
  List<DeviceJson> records = [];
  DeviceJson? issued;
  int scopes = 1;
  int hours = 1;
  bool busy = false;
  String error = '';

  @override
  void initState() {
    super.initState();
    accountChanges = gFFI.userModel.userName.listen((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) {
        Navigator.of(context).removeRoute(route);
      }
    });
    if (!widget.edit) _request();
  }

  @override
  void dispose() {
    accountChanges.cancel();
    name.dispose();
    tags.dispose();
    limit.dispose();
    super.dispose();
  }

  Future<void> _request(
      {DeviceJson? body, String? remove, bool unbind = false}) async {
    if (busy || !mounted) return;
    setState(() {
      busy = true;
      error = '';
    });
    try {
      if (body != null || remove != null) {
        final result = await deviceRequest(
            remove == null
                ? path
                : '$path/${Uri.encodeComponent(remove)}${unbind ? '?unbind_devices=true' : ''}',
            token: token,
            body: body,
            method: remove != null
                ? HttpMethod.delete
                : widget.edit
                    ? HttpMethod.patch
                    : HttpMethod.post);
        if (!deploy || unbind) gFFI.groupModel.pull();
        if (unbind) localOwnership.refresh();
        if (!mounted) return;
        if (widget.edit) {
          Navigator.pop(context);
          return;
        }
        if (deploy) {
          if (remove == null) {
            issued = result;
          } else if (issued?['id'] == remove) {
            issued = null;
          }
        } else if (body != null) {
          name.clear();
        }
      }
      final response = await deviceRequest(path, token: token);
      records = (response['data'] as List).cast<DeviceJson>();
    } catch (e) {
      error = '操作失败 · $e';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _remove(DeviceJson row) async {
    var unbind = row['revoked_at'] != null;
    final ok = await confirmAccountAction(
      context,
      deploy
          ? unbind
              ? '批量解绑'
              : '吊销凭证'
          : '撤回共享',
      deploy
          ? '凭证 ${row['token_prefix']}… 将无法再用于部署。'
          : '撤回 @${row['grantee_username']} 的设备访问权限？',
      extra: !deploy
          ? null
          : StatefulBuilder(
              builder: (_, update) => CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('同时解绑该凭证关联的全部设备'),
                  value: unbind,
                  onChanged: row['revoked_at'] != null
                      ? null
                      : (v) => update(() => unbind = v == true))),
    );
    if (ok) await _request(remove: row['id'], unbind: unbind);
  }

  Widget _copy(String value, String label) => Row(children: [
        Expanded(
            child: SelectableText(value,
                style: const TextStyle(fontFamily: 'monospace'))),
        IconButton(
            tooltip: label,
            icon: const Icon(Icons.copy_outlined, size: 18),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: value));
              BotToast.showText(text: '已复制');
            }),
      ]);

  List<Widget> _deployment() => [
        const Text('短码仅限一次绑定。批量令牌有效期为 30 天，可设置部署台数。'),
        const SizedBox(height: 10),
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton(
                  onPressed: busy
                      ? null
                      : () => _request(
                          body: {'kind': 'one_time_code', 'ttl_seconds': 900}),
                  child: const Text('生成 15 分钟短码')),
              SizedBox(
                  width: 90,
                  child: TextField(
                      controller: limit,
                      enabled: !busy,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(5)
                      ],
                      decoration: const InputDecoration(
                          labelText: '部署台数', isDense: true))),
              OutlinedButton(
                  onPressed: busy
                      ? null
                      : () {
                          final count = int.tryParse(limit.text) ?? 0;
                          if (count < 1) {
                            setState(() => error = '请输入部署台数');
                            return;
                          }
                          _request(body: {
                            'kind': 'deploy_token',
                            'max_uses': count,
                            'ttl_seconds': 2592000
                          });
                        },
                  child: const Text('生成批量令牌')),
            ]),
        if (issued != null) ...[
          const Divider(),
          const Text(
              '明文仅在本次生成后显示，请保密。可在目标设备登录窗切换「部署码 / Key 接入」输入 API 地址与凭证，或以管理员身份运行下方命令。'),
          if (localOwnership.api.value.isNotEmpty &&
              !isPublicApiServer(localOwnership.api.value))
            _copy(localOwnership.api.value, '复制 API 服务器地址'),
          _copy(issued!['token'], '复制凭证'),
          _copy(
              localOwnership.api.value.isNotEmpty &&
                      !isPublicApiServer(localOwnership.api.value)
                  ? "rustdesk --assign --api-server ${localOwnership.api.value} --token ${issued!['token']}"
                  : "rustdesk --assign --token ${issued!['token']}",
              '复制部署命令'),
        ],
      ];

  List<Widget> _sharing() => [
        TextField(
            controller: name,
            enabled: !busy,
            autofocus: true,
            decoration: const InputDecoration(labelText: '目标用户名')),
        const SizedBox(height: 10),
        Wrap(spacing: 6, children: [
          for (final e in scopeNames.entries)
            FilterChip(
                label: Text(e.value),
                selected: (scopes & e.key) != 0,
                onSelected: busy
                    ? null
                    : (value) => setState(() {
                          scopes = value ? scopes | e.key : scopes & ~e.key;
                          if (e.key == 2 && value) scopes |= 1;
                          if (e.key == 1 && !value) scopes &= ~2;
                        })),
        ]),
        Wrap(
            spacing: 18,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<int>(
                  value: hours,
                  items: [
                    for (final e in const {
                      1: '1 小时',
                      24: '24 小时',
                      168: '7 天',
                      0: '长期'
                    }.entries)
                      DropdownMenuItem(value: e.key, child: Text(e.value)),
                  ],
                  onChanged: busy ? null : (h) => setState(() => hours = h!)),
              FilledButton(
                  onPressed: busy || scopes == 0
                      ? null
                      : () {
                          final user =
                              name.text.trim().replaceFirst(RegExp(r'^@'), '');
                          if (user.isEmpty) {
                            setState(() => error = '请输入目标用户名');
                            return;
                          }
                          _request(body: {
                            'grantee_username': user,
                            'allowed_scopes': scopes,
                            if (hours > 0) 'ttl_seconds': hours * 3600
                          });
                        },
                  child: const Text('添加或更新共享')),
            ]),
      ];

  @override
  Widget build(BuildContext context) => AlertDialog(
        shape: accountDialogShape(context),
        title: Text(deploy
            ? '添加/部署设备'
            : '${widget.edit ? '修改别名与标签' : '共享设置'} · ${widget.peer!.id}'),
        scrollable: true,
        content: SizedBox(
            width: 510,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.edit) ...[
                  TextField(
                      controller: name,
                      autofocus: true,
                      enabled: !busy,
                      decoration: const InputDecoration(labelText: '设备别名')),
                  TextField(
                      controller: tags,
                      enabled: !busy,
                      decoration:
                          const InputDecoration(labelText: '标签（用逗号分隔）')),
                ] else ...[
                  if (deploy) ..._deployment() else ..._sharing(),
                  const Divider(),
                  Text(deploy ? '部署凭证' : '已共享给',
                      style: Theme.of(context).textTheme.titleSmall),
                  if (!busy && records.isEmpty && error.isEmpty)
                    const Text('暂无记录'),
                  for (final row in records)
                    ListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(deploy
                            ? "${row['token_prefix']}… · 已用 ${row['used_count']} / ${row['max_uses'] == 0 ? '不限' : row['max_uses']}"
                            : "@${row['grantee_username']} · ${scopeLabel(row['allowed_scopes'])}"),
                        subtitle: Text(row['revoked_at'] != null
                            ? '已吊销'
                            : expiryLabel(row['expires_at'])),
                        trailing: TextButton(
                            onPressed: busy ? null : () => _remove(row),
                            child: Text(deploy
                                ? row['revoked_at'] == null
                                    ? '吊销'
                                    : '批量解绑'
                                : '撤回'))),
                ],
                if (busy) const LinearProgressIndicator(),
                if (error.isNotEmpty)
                  Text(error,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
              ],
            )),
        actions: [
          if (!widget.edit && error.isNotEmpty)
            TextButton(
                onPressed: busy ? null : () => _request(),
                child: const Text('刷新列表')),
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('关闭')),
          if (widget.edit)
            FilledButton(
                onPressed: busy
                    ? null
                    : () => _request(body: {
                          'alias': name.text.trim(),
                          'tags': tags.text
                              .split(RegExp('[,，]'))
                              .map((s) => s.trim())
                              .where((s) => s.isNotEmpty)
                              .toSet()
                              .toList(),
                        }),
                child: const Text('保存')),
        ],
      );
}
