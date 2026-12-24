import 'dart:async';

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../models/account_devices.dart';
import '../../utils/http_service.dart';
import 'account_ownership.dart';
import 'account_ui_kit.dart';

const scopeNames = {1: '观看', 2: '控制', 4: '文件传输', 8: '终端', 16: '端口转发'};

String scopeLabel(int bits) => scopeNames.entries
    .where((e) => (bits & e.key) != 0)
    .map((e) => e.value)
    .join(' / ');

List<String> scopeTags(int bits) => scopeNames.entries
    .where((e) => (bits & e.key) != 0)
    .map((e) => e.value)
    .toList();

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
        context,
        '远程解绑',
        '解除设备 ${formatID(peer.id)} 的绑定并撤销它的全部共享？',
        destructive: true,
      )) return;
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
      destructive: true,
      extra: !deploy
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 12),
              child: StatefulBuilder(
                builder: (_, update) => DesktopCheckboxRow(
                  value: unbind,
                  label: '同时解绑该凭证关联的全部设备',
                  onChanged: row['revoked_at'] != null
                      ? null
                      : (v) => update(() => unbind = v),
                ),
              ),
            ),
    );
    if (ok) await _request(remove: row['id'], unbind: unbind);
  }

  void _submitShare() {
    if (busy || scopes == 0) return;
    final user = name.text.trim().replaceFirst(RegExp(r'^@'), '');
    if (user.isEmpty) {
      setState(() => error = '请输入目标用户名');
      return;
    }
    _request(body: {
      'grantee_username': user,
      'allowed_scopes': scopes,
      if (hours > 0) 'ttl_seconds': hours * 3600
    });
  }

  void _submitEdit() {
    if (busy) return;
    _request(body: {
      'alias': name.text.trim(),
      'tags': tags.text
          .split(RegExp('[,，]'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toSet()
          .toList(),
    });
  }

  Widget _buildSectionCard(BuildContext context, {required Widget child}) {
    final p = DesktopUiPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.subtleSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.border, width: 1),
      ),
      child: child,
    );
  }

  List<Widget> _deployment(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final api = localOwnership.api.value;
    final showSelfHostedApi = api.isNotEmpty && !isPublicApiServer(api);

    return [
      _buildSectionCard(
        context,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '一次性短码',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: p.title,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '15 分钟有效 · 仅限单台设备绑定一次',
                        style: TextStyle(fontSize: 11.5, color: p.muted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                DesktopButton(
                  label: '生成短码',
                  icon: Icons.bolt_rounded,
                  variant: DesktopButtonVariant.primary,
                  onPressed: busy
                      ? null
                      : () => _request(
                          body: {'kind': 'one_time_code', 'ttl_seconds': 900}),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Divider(height: 1, color: p.border),
            ),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '批量部署令牌',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: p.title,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '30 天有效 · 按台数限额批量绑定',
                        style: TextStyle(fontSize: 11.5, color: p.muted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 74,
                  height: 32,
                  child: TextField(
                    controller: limit,
                    enabled: !busy,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: p.title,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(5)
                    ],
                    decoration: desktopInputDecoration(
                      context,
                      hintText: '台数',
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 7),
                    ),
                  ).workaroundFreezeLinuxMint(),
                ),
                const SizedBox(width: 8),
                DesktopButton(
                  label: '生成批量令牌',
                  icon: Icons.vpn_key_outlined,
                  variant: DesktopButtonVariant.softPrimary,
                  onPressed: busy
                      ? null
                      : () {
                          final count = int.tryParse(limit.text) ?? 0;
                          if (count < 1) {
                            setState(() => error = '请输入大于 0 的部署台数');
                            return;
                          }
                          _request(body: {
                            'kind': 'deploy_token',
                            'max_uses': count,
                            'ttl_seconds': 2592000
                          });
                        },
                ),
              ],
            ),
          ],
        ),
      ),
      if (issued != null) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: p.primaryBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: p.primaryBorder, width: 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.key_rounded, size: 15, color: p.primaryFg),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '明文凭证仅在本次生成后显示，请妥善保存',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: p.primaryFg,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '可在目标设备登录窗切换「部署码 / Key 接入」输入 API 地址与凭证，或以管理员身份运行下方命令。',
                style: TextStyle(fontSize: 11.5, color: p.body, height: 1.4),
              ),
              const SizedBox(height: 10),
              if (showSelfHostedApi) ...[
                DesktopCopyField(
                  label: 'API 服务器地址',
                  value: api,
                  copyTooltip: '复制 API 服务器地址',
                ),
                const SizedBox(height: 8),
              ],
              DesktopCopyField(
                label: '部署凭证 / Key',
                value: '${issued!['token']}',
                copyTooltip: '复制凭证',
              ),
              const SizedBox(height: 8),
              DesktopCopyField(
                label: '命令行部署',
                value: showSelfHostedApi
                    ? "rustdesk --assign --api-server $api --token ${issued!['token']}"
                    : "rustdesk --assign --token ${issued!['token']}",
                copyTooltip: '复制部署命令',
              ),
            ],
          ),
        ),
      ],
    ];
  }

  List<Widget> _sharing(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    return [
      _buildSectionCard(
        context,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const DesktopFieldLabel('目标用户名'),
            TextField(
              controller: name,
              enabled: !busy,
              autofocus: true,
              style: TextStyle(fontSize: 13, color: p.title),
              onSubmitted: (_) => _submitShare(),
              decoration: desktopInputDecoration(
                context,
                hintText: '输入要共享给的用户名（不含 @ 也可）',
                prefixIcon: Icon(Icons.alternate_email_rounded,
                    size: 15, color: p.muted),
              ),
            ).workaroundFreezeLinuxMint(),
            const SizedBox(height: 12),
            const DesktopFieldLabel('授予权限'),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in scopeNames.entries)
                  DesktopToggleChip(
                    label: e.value,
                    selected: (scopes & e.key) != 0,
                    onSelected: busy
                        ? null
                        : (value) => setState(() {
                              scopes = value ? scopes | e.key : scopes & ~e.key;
                              if (e.key == 2 && value) scopes |= 1;
                              if (e.key == 1 && !value) scopes &= ~2;
                            }),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const DesktopFieldLabel('共享有效期'),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                DesktopSegmentedTabs<int>(
                  value: hours,
                  enabled: !busy,
                  options: const [
                    DesktopSegmentOption(1, '1 小时'),
                    DesktopSegmentOption(24, '24 小时'),
                    DesktopSegmentOption(168, '7 天'),
                    DesktopSegmentOption(0, '长期'),
                  ],
                  onChanged: (h) => setState(() => hours = h),
                ),
                DesktopButton(
                  label: '添加或更新共享',
                  icon: Icons.person_add_alt_1_rounded,
                  variant: DesktopButtonVariant.primary,
                  onPressed: busy || scopes == 0 ? null : _submitShare,
                ),
              ],
            ),
          ],
        ),
      ),
    ];
  }

  Widget _buildRecordList(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        Row(
          children: [
            Text(
              deploy ? '已生成的部署凭证' : '已共享给',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: p.title,
              ),
            ),
            const SizedBox(width: 7),
            DesktopBadge(text: '${records.length}'),
          ],
        ),
        const SizedBox(height: 8),
        if (!busy && records.isEmpty && error.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 22),
            decoration: BoxDecoration(
              color: p.subtleSurface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.border, width: 1),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  deploy
                      ? Icons.vpn_key_outlined
                      : Icons.people_outline_rounded,
                  size: 22,
                  color: p.muted,
                ),
                const SizedBox(height: 6),
                Text(
                  deploy ? '暂无部署凭证' : '暂无共享记录',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: p.body,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  deploy
                      ? '生成一次性短码或批量令牌后，记录将显示在这里'
                      : '添加用户后，对方即可在账户设备列表中访问此设备',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11.5, color: p.muted),
                ),
              ],
            ),
          )
        else if (records.isNotEmpty)
          Container(
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: p.border, width: 1),
            ),
            child: Column(
              children: [
                for (int i = 0; i < records.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: p.border),
                  _buildRecordItem(context, records[i]),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildRecordItem(BuildContext context, DeviceJson row) {
    final p = DesktopUiPalette.of(context);
    final revoked = row['revoked_at'] != null;
    final expiresAt = row['expires_at'] as int?;
    final expired = expiresAt != null &&
        expiresAt * 1000 <= DateTime.now().millisecondsSinceEpoch;

    if (deploy) {
      final used = row['used_count'] ?? 0;
      final maxUses = row['max_uses'] ?? 0;
      final statusTone = revoked
          ? DesktopBadgeTone.danger
          : expired
              ? DesktopBadgeTone.warning
              : DesktopBadgeTone.success;
      final statusText = revoked
          ? '已吊销'
          : expired
              ? '已过期'
              : '有效';
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: p.recessedSurface,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: p.border, width: 1),
              ),
              alignment: Alignment.center,
              child: Icon(Icons.key_outlined, size: 15, color: p.muted),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        "${row['token_prefix']}…",
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'Consolas',
                          color: p.title,
                        ),
                      ),
                      DesktopBadge(
                        text: statusText,
                        tone: statusTone,
                      ),
                      DesktopBadge(
                        text: "已用 $used / ${maxUses == 0 ? '不限' : maxUses}",
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    revoked ? '凭证已吊销，不可继续绑定' : expiryLabel(expiresAt),
                    style: TextStyle(fontSize: 11.5, color: p.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            DesktopButton(
              label: revoked ? '批量解绑' : '吊销',
              height: 28,
              variant: DesktopButtonVariant.dangerOutline,
              onPressed: busy ? null : () => _remove(row),
            ),
          ],
        ),
      );
    }

    final scopesInt = (row['allowed_scopes'] as int?) ?? 0;
    final tagList = scopeTags(scopesInt);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: p.primaryBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.primaryBorder, width: 1),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.person_outline_rounded,
                size: 16, color: p.primaryFg),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 5,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      "@${row['grantee_username']}",
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: p.title,
                      ),
                    ),
                    for (final s in tagList)
                      DesktopBadge(text: s, tone: DesktopBadgeTone.primary),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  revoked ? '已吊销' : expiryLabel(expiresAt),
                  style: TextStyle(fontSize: 11.5, color: p.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          DesktopButton(
            label: '撤回',
            height: 28,
            variant: DesktopButtonVariant.dangerOutline,
            onPressed: busy ? null : () => _remove(row),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = DesktopUiPalette.of(context);
    final dialogIcon = deploy
        ? Icons.devices_other_rounded
        : widget.edit
            ? Icons.sell_outlined
            : Icons.share_outlined;
    final dialogTitle = deploy
        ? '添加/部署设备'
        : widget.edit
            ? '修改别名与标签'
            : '共享设置';
    final dialogSubtitle = deploy
        ? '生成短码或批量令牌，将新设备接入当前账户'
        : widget.edit
            ? '自定义设备展示名称与分组标签'
            : '向同服务器其他账户授予临时或长期访问权限';

    return DesktopDialogShell(
      icon: dialogIcon,
      title: dialogTitle,
      subtitle: dialogSubtitle,
      badgeText: widget.peer == null ? null : formatID(widget.peer!.id),
      badgeMonospace: true,
      width: widget.edit ? 440 : 540,
      loading: busy,
      onClose: () => Navigator.pop(context),
      leadingFooter: !widget.edit && error.isNotEmpty
          ? DesktopButton(
              label: '刷新列表',
              icon: Icons.refresh_rounded,
              variant: DesktopButtonVariant.secondary,
              onPressed: busy ? null : () => _request(),
            )
          : null,
      actions: [
        DesktopButton(
          label: widget.edit ? '取消' : '关闭',
          variant: DesktopButtonVariant.secondary,
          onPressed: () => Navigator.pop(context),
        ),
        if (widget.edit)
          DesktopButton(
            label: '保存',
            icon: Icons.check_rounded,
            variant: DesktopButtonVariant.primary,
            onPressed: busy ? null : _submitEdit,
          ),
      ],
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.edit) ...[
            const DesktopFieldLabel('设备别名'),
            TextField(
              controller: name,
              autofocus: true,
              enabled: !busy,
              style: TextStyle(fontSize: 13, color: p.title),
              onSubmitted: (_) => _submitEdit(),
              decoration: desktopInputDecoration(
                context,
                hintText: '留空则默认显示主机名',
              ),
            ).workaroundFreezeLinuxMint(),
            const SizedBox(height: 12),
            const DesktopFieldLabel('设备标签'),
            TextField(
              controller: tags,
              enabled: !busy,
              style: TextStyle(fontSize: 13, color: p.title),
              onSubmitted: (_) => _submitEdit(),
              decoration: desktopInputDecoration(
                context,
                hintText: '多个标签用逗号分隔，例如：办公, 机房',
              ),
            ).workaroundFreezeLinuxMint(),
            const SizedBox(height: 6),
            Text(
              '支持中英文逗号分隔，可在账户设备列表按标签快速筛选。',
              style: TextStyle(fontSize: 11.5, color: p.muted),
            ),
          ] else ...[
            if (deploy) ..._deployment(context) else ..._sharing(context),
            _buildRecordList(context),
          ],
          if (error.isNotEmpty) ...[
            const SizedBox(height: 12),
            DesktopErrorBanner(message: error),
          ],
        ],
      ),
    );
  }
}
