import 'dart:async';

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../common/widgets/login.dart';
import '../../common/widgets/peers_view.dart';
import '../../models/account_devices.dart';
import '../../models/platform_model.dart';
import '../../utils/http_service.dart';
import 'account_ownership.dart';
import 'device_dialogs.dart';

class AccountDevices extends StatelessWidget {
  const AccountDevices({super.key});

  @override
  Widget build(BuildContext context) => Obx(() {
        final username = gFFI.userModel.userName.value;
        if (username.isEmpty) {
          return Center(
              child: FilledButton.icon(
                  onPressed: loginDialog,
                  icon: const Icon(Icons.person_outline),
                  label: const Text('登录后管理设备')));
        }
        if (!isInHomePage()) return const SizedBox.shrink();
        return _DeviceList(key: ValueKey(username));
      });
}

class _DeviceList extends StatefulWidget {
  const _DeviceList({super.key});

  @override
  State<_DeviceList> createState() => _DeviceListState();
}

class _DeviceListState extends State<_DeviceList> with WindowListener {
  final model = gFFI.groupModel;
  final visible = <String>{};
  String relation = '';
  String tag = '';
  Timer? timer;
  bool checking = false;
  int ticks = 0;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _start();
    });
  }

  void _start() {
    if (timer != null) return;
    ticks = 0;
    if (!model.groupLoading.value) model.pull();
    timer = Timer.periodic(const Duration(seconds: 6), (_) => _tick());
  }

  void _stop() {
    timer?.cancel();
    timer = null;
  }

  @override
  void onWindowFocus() => _start();
  @override
  void onWindowBlur() => _stop();
  @override
  void onWindowMinimize() => _stop();
  @override
  void onWindowRestore() => _start();

  Future<void> _tick() async {
    if (checking || accountToken.isEmpty || !isInHomePage()) return;
    checking = true;
    try {
      if (visible.isNotEmpty) bind.queryOnlines(ids: visible.toList());
      ticks++;
      if (ticks % 5 != 0 || model.groupLoading.value) return;
      final snapshot = await localOwnership.refresh();
      if (!mounted || timer == null) return;
      final rev = snapshot?['device_list_rev'];
      if (rev == null ||
          model.deviceRevision == null ||
          rev > model.deviceRevision!) {
        await model.pull();
      } else {
        setState(() {});
      }
    } finally {
      checking = false;
    }
  }

  @override
  void dispose() {
    _stop();
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        final query = peerSearchText.value.trim().toLowerCase();
        final all = model.peers.whereType<AccountPeer>().toList();
        final tags = all
            .expand((d) => d.tags.whereType<String>())
            .toSet()
            .toList()
          ..sort();
        final selectedTag = tags.contains(tag) ? tag : '';
        final devices = all
            .where((d) =>
                (relation.isEmpty || (relation == '我的设备') == d.mine) &&
                (selectedTag.isEmpty || d.tags.contains(selectedTag)) &&
                [
                  d.id,
                  d.alias,
                  d.hostname,
                  '@${d.owner}',
                  ...d.tags.whereType<String>()
                ].any((s) => s.toLowerCase().contains(query)))
            .toList();
        final busy = model.groupLoading.value;
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(
                    child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(children: [
                          for (final filter in ['', '我的设备', '共享给我'])
                            Padding(
                                padding: const EdgeInsets.only(right: 5),
                                child: ChoiceChip(
                                    label: Text(filter.isEmpty ? '全部' : filter),
                                    visualDensity: VisualDensity.compact,
                                    showCheckmark: false,
                                    selected: relation == filter,
                                    onSelected: (_) =>
                                        setState(() => relation = filter))),
                          if (tags.isNotEmpty)
                            PopupMenuButton<String>(
                                tooltip: '按标签筛选',
                                onSelected: (value) =>
                                    setState(() => tag = value),
                                itemBuilder: (_) => [
                                      for (final t in ['', ...tags])
                                        CheckedPopupMenuItem(
                                            value: t,
                                            checked: selectedTag == t,
                                            child: Text(t.isEmpty ? '全部标签' : t))
                                    ],
                                child: Chip(
                                    avatar: const Icon(Icons.sell_outlined,
                                        size: 14),
                                    label: Text(selectedTag.isEmpty
                                        ? '标签'
                                        : selectedTag))),
                        ]))),
                TextButton.icon(
                    onPressed: () => deviceDialog(context),
                    icon: const Icon(Icons.add, size: 17),
                    label: const Text('添加/部署设备')),
                IconButton(
                    tooltip: '刷新',
                    onPressed: busy ? null : () => model.pull(),
                    icon: const Icon(Icons.refresh, size: 18)),
              ]),
              if (busy) const LinearProgressIndicator(minHeight: 2),
              if (model.groupLoadError.isNotEmpty)
                Text(model.groupLoadError.value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              Expanded(
                  child: devices.isEmpty
                      ? Center(
                          child: Text(busy
                              ? '正在加载设备…'
                              : all.isEmpty
                                  ? '暂无设备，可在账户设置中绑定本机'
                                  : '没有匹配的设备'))
                      : ListenableBuilder(
                          listenable: model.peersModel,
                          builder: (context, _) => ListView.builder(
                              itemCount: devices.length,
                              itemBuilder: (_, index) {
                                final peer = devices[index];
                                return VisibilityDetector(
                                    key: ValueKey((this, peer.id)),
                                    onVisibilityChanged: (info) {
                                      if (!mounted) return;
                                      if (info.visibleFraction > 0) {
                                        visible.add(peer.id);
                                      } else {
                                        visible.remove(peer.id);
                                      }
                                    },
                                    child: _DeviceRow(peer: peer));
                              }))),
            ]);
      });
}

class _DeviceRow extends StatelessWidget {
  final AccountPeer peer;
  const _DeviceRow({required this.peer});

  Future<void> _action(BuildContext context, String action) async {
    final token = accountToken;
    if (peer.mine && action == '解绑') {
      if (!await confirmAccountAction(
          context, '远程解绑', '解除设备 ${peer.id} 的绑定并撤销它的全部共享？')) return;
      try {
        await deviceRequest('${peer.path}/binding',
            method: HttpMethod.delete, token: token);
        await gFFI.groupModel.pull();
        if (peer.id == localOwnership.id.value) await localOwnership.refresh();
      } catch (e) {
        BotToast.showText(text: '解绑失败 · $e');
      }
    } else if (peer.mine && (action == '编辑' || action == '共享')) {
      await deviceDialog(context, peer: peer, edit: action == '编辑');
    } else {
      final scope = int.tryParse(action);
      if (scope == null || !peer.permits(scope)) return;
      connect(context, peer.id,
          isFileTransfer: scope == 4,
          isTerminal: scope == 8,
          isTcpTunneling: scope == 16);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final menu = <PopupMenuEntry<String>>[
      for (final bit in [1, 4, 8, 16])
        PopupMenuItem(
            value: '$bit',
            enabled: peer.permits(bit),
            child: Text(bit == 1 ? '远程桌面' : scopeNames[bit]!)),
      if (peer.mine) ...[
        const PopupMenuDivider(),
        const PopupMenuItem(value: '编辑', child: Text('修改别名与标签')),
        const PopupMenuItem(value: '共享', child: Text('共享设置')),
        const PopupMenuItem(value: '解绑', child: Text('远程解绑')),
      ],
    ];
    final description = [
      peer.id,
      if (peer.alias.isNotEmpty) peer.hostname,
      peer.platform,
      ...peer.tags.map((t) => '#$t')
    ].where((s) => s.isNotEmpty).join(' · ');
    return Card(
      elevation: 0,
      margin: const EdgeInsets.symmetric(vertical: 4),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: theme.dividerColor)),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onDoubleTap: peer.permits(1) ? () => _action(context, '1') : null,
        onSecondaryTapDown: (details) async {
          final overlay =
              Overlay.of(context).context.findRenderObject() as RenderBox;
          final offset = overlay.globalToLocal(details.globalPosition);
          final action = await showMenu<String>(
              context: context,
              position: RelativeRect.fromRect(
                  offset & Size.zero, Offset.zero & overlay.size),
              items: menu);
          if (action != null && context.mounted) _action(context, action);
        },
        child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
            child: Row(children: [
              Tooltip(
                  message: peer.online ? '在线' : '离线',
                  child: Icon(Icons.circle,
                      color: peer.online
                          ? const Color(0xff20ae73)
                          : theme.disabledColor,
                      size: 10)),
              const SizedBox(width: 10),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(
                        peer.alias.isNotEmpty
                            ? peer.alias
                            : peer.hostname.isNotEmpty
                                ? peer.hostname
                                : peer.id,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    Text(description, style: theme.textTheme.bodySmall),
                    if (!peer.mine)
                      Text(
                          '@${peer.owner}  ·  ${scopeLabel(peer.scopes)}  ·  ${expiryLabel(peer.expires)}',
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: theme.colorScheme.primary)),
                    if (!peer.enabled)
                      Text('免密直连已关闭', style: theme.textTheme.bodySmall),
                  ])),
              IconButton(
                  tooltip: '远程桌面',
                  onPressed:
                      peer.permits(1) ? () => _action(context, '1') : null,
                  icon: const Icon(Icons.desktop_windows_outlined, size: 19)),
              PopupMenuButton<String>(
                  itemBuilder: (_) => menu,
                  onSelected: (action) => _action(context, action),
                  tooltip: '设备操作'),
            ])),
      ),
    );
  }
}
