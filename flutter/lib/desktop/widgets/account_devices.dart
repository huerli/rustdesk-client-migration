import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../common/widgets/login.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/peer_card.dart';
import '../../common/widgets/peers_view.dart';
import '../../models/account_devices.dart';
import '../../models/peer_model.dart';
import '../../models/peer_tab_model.dart';
import '../../models/platform_model.dart';
import 'account_ui_kit.dart';
import 'device_dialogs.dart';

class AccountDevices extends StatelessWidget {
  const AccountDevices({super.key});

  @override
  Widget build(BuildContext context) => Obx(() {
        final username = gFFI.userModel.userName.value;
        if (username.isEmpty) {
          gFFI.peerTabModel.setCurrentTabCachedPeers([]);
          return _emptyPanel(context, '登录后管理设备', login: true);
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
  final scroll = ScrollController();
  int focusRevision = 0;
  String relation = '';
  String tag = '';
  Timer? timer;
  bool checking = false;
  int ticks = 0;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _checkFocus();
  }

  Future<void> _checkFocus() async {
    final revision = ++focusRevision;
    if (await windowManager.isFocused() &&
        mounted &&
        revision == focusRevision) {
      _start();
    }
  }

  void _start() {
    ++focusRevision;
    if (timer != null) return;
    ticks = 0;
    if (!model.groupLoading.value) model.pull();
    timer = Timer.periodic(const Duration(seconds: 6), (_) => _tick());
  }

  void _stop() {
    ++focusRevision;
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
  void onWindowRestore() => _checkFocus();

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
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([model.peersModel, gFFI.lanPeersModel]),
      builder: (context, _) => Obx(() => _buildDevices(context)));

  Widget _buildDevices(BuildContext context) {
    final query = peerSearchText.value.trim().toLowerCase();
    final all = model.peers.whereType<AccountPeer>().toList();
    final tags = all
        .expand((d) => d.tags.whereType<String>())
        .where((t) => t.isNotEmpty)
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
              formatID(d.id),
              d.alias,
              d.hostname,
              d.username,
              '@${d.owner}',
              ...d.tags.whereType<String>()
            ].any((s) => s.toLowerCase().contains(query)))
        .toList();
    final online = {
      for (final d in devices)
        if (d.online ||
            (gFFI.peerTabModel.isEnabled[PeerTabIndex.lan.index] &&
                peerWithLanStatus(d, gFFI.lanPeersModel.peers).online))
          d.id,
    };
    final sort = peerSort.value;
    devices.sort((a, b) {
      int order = 0;
      switch (sort) {
        case PeerSortType.remoteHost:
          order = a.hostname.toLowerCase().compareTo(b.hostname.toLowerCase());
          break;
        case PeerSortType.username:
          order = a.username.toLowerCase().compareTo(b.username.toLowerCase());
          break;
        case PeerSortType.status:
          if (online.contains(a.id) != online.contains(b.id)) {
            return online.contains(a.id) ? -1 : 1;
          }
          break;
      }
      if (order != 0) return order;
      final left = int.tryParse(a.id);
      final right = int.tryParse(b.id);
      if (left == null && right != null) return 1;
      if (left != null && right == null) return -1;
      return left != null && right != null
          ? left.compareTo(right)
          : a.id.compareTo(b.id);
    });
    visible.retainAll(devices.map((peer) => peer.id));
    gFFI.peerTabModel.setCurrentTabCachedPeers(devices);
    final busy = model.groupLoading.value;
    final uiType = peerCardUiType.value;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _toolbar(context, tags, selectedTag, online.length, busy),
      const SizedBox(height: 10),
      if (model.groupLoadError.isNotEmpty)
        Text(model.groupLoadError.value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Theme.of(context).colorScheme.error)),
      Expanded(
          child: devices.isEmpty
              ? _emptyPanel(
                  context,
                  busy
                      ? '正在加载设备…'
                      : all.isEmpty
                          ? '暂无设备，可在账户设置中绑定本机'
                          : '没有匹配的设备')
              : SingleChildScrollView(
                  controller: scroll,
                  child: buildResponsivePeerCollection(
                    peers: devices,
                    uiType: uiType,
                    cardBuilder: (Peer peer) => VisibilityDetector(
                      key: ValueKey((this, peer.id)),
                      onVisibilityChanged: (info) {
                        if (!mounted) return;
                        if (info.visibleFraction > 0) {
                          visible.add(peer.id);
                        } else {
                          visible.remove(peer.id);
                        }
                      },
                      child: AccountPeerCard(peer: peer as AccountPeer),
                    ),
                  ))),
    ]);
  }

  Widget _toolbar(BuildContext context, List<String> tags, String selectedTag,
      int online, bool busy) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final border = dark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
    final muted = dark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
    Widget segment(String name) {
      final active = relation == name;
      return InkWell(
        onTap: () => setState(() => relation = name),
        borderRadius: BorderRadius.circular(6),
        child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
                color: active ? theme.cardColor : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                boxShadow: active
                    ? [
                        BoxShadow(
                            color: Colors.black.withOpacity(dark ? .25 : .06),
                            blurRadius: 3,
                            offset: const Offset(0, 1))
                      ]
                    : null),
            child: Text(name.isEmpty ? '全部' : name,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: active ? primary : muted))),
      );
    }

    final tagColor = selectedTag.isEmpty ? muted : primary;
    return Wrap(
        spacing: 8,
        runSpacing: 6,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                    padding: const EdgeInsets.all(2.5),
                    decoration: BoxDecoration(
                        color: dark
                            ? const Color(0xFF12161E)
                            : const Color(0xFFF3F6FA),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: border)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      for (final name in ['', '我的设备', '共享给我']) segment(name),
                    ])),
                if (tags.isNotEmpty)
                  PopupMenuButton<String>(
                      tooltip: '按标签筛选',
                      position: PopupMenuPosition.under,
                      onSelected: (value) => setState(() => tag = value),
                      itemBuilder: (_) => [
                            for (final t in ['', ...tags])
                              CheckedPopupMenuItem(
                                  value: t,
                                  checked: selectedTag == t,
                                  height: 32,
                                  child: Text(t.isEmpty ? '全部标签' : t,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis))
                          ],
                      child: Container(
                          height: 28,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          decoration: BoxDecoration(
                              color: theme.cardColor,
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(
                                  color:
                                      selectedTag.isEmpty ? border : primary)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.sell_outlined,
                                size: 14, color: tagColor),
                            const SizedBox(width: 5),
                            ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 105),
                                child: Text(
                                    selectedTag.isEmpty ? '标签' : selectedTag,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: tagColor))),
                            Icon(Icons.keyboard_arrow_down,
                                size: 15, color: tagColor),
                          ]))),
                _onlinePill(online, dark),
              ]),
          Row(mainAxisSize: MainAxisSize.min, children: [
            OutlinedButton.icon(
              onPressed: () => deviceDialog(context),
              icon: const Icon(Icons.add, size: 15),
              label: const Text('添加/部署设备'),
              style: OutlinedButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(7)),
                  textStyle: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700),
                  side: BorderSide(
                      color: dark
                          ? const Color(0x663B82F6)
                          : const Color(0xFFBFDBFE)),
                  foregroundColor:
                      dark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8),
                  backgroundColor:
                      dark ? const Color(0x2E2563EB) : const Color(0xFFEFF6FF)),
            ),
            const SizedBox(width: 6),
            SizedBox.square(
                dimension: 28,
                child: IconButton(
                    tooltip: '刷新',
                    padding: EdgeInsets.zero,
                    onPressed: busy ? null : () => model.pull(),
                    style: IconButton.styleFrom(
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(7)),
                        side: BorderSide(color: border),
                        foregroundColor: muted,
                        backgroundColor: dark
                            ? const Color(0xFF1E2533)
                            : const Color(0xFFF8FAFC)),
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 13,
                            child: CircularProgressIndicator(strokeWidth: 1.8))
                        : const Icon(Icons.refresh, size: 16))),
          ]),
        ]);
  }
}

Widget _onlinePill(int count, bool dark) {
  final active = count > 0;
  return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
          color: active
              ? (dark ? const Color(0x1F10B981) : const Color(0xFFF0FDF4))
              : (dark ? const Color(0xFF1E2533) : const Color(0xFFF1F5F9)),
          border: Border.all(
              color: active
                  ? (dark ? const Color(0x3834D399) : const Color(0xFFBBF7D0))
                  : (dark ? const Color(0xFF2E384D) : const Color(0xFFE2E8F0))),
          borderRadius: BorderRadius.circular(999)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.circle,
            size: 6,
            color: active ? const Color(0xFF10B981) : const Color(0xFF94A3B8)),
        const SizedBox(width: 5),
        Text('$count 在线',
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: active
                    ? (dark ? const Color(0xFF34D399) : const Color(0xFF15803D))
                    : (dark
                        ? const Color(0xFF94A3B8)
                        : const Color(0xFF64748B)))),
      ]));
}

Widget _emptyPanel(BuildContext context, String message, {bool login = false}) {
  final p = DesktopUiPalette.of(context);
  return Container(
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
          color: p.subtleSurface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.border)),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: p.primaryBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: p.primaryBorder),
          ),
          alignment: Alignment.center,
          child: Icon(
            login ? Icons.person_outline_rounded : Icons.devices_outlined,
            size: 22,
            color: p.primaryFg,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          message,
          style: TextStyle(
            color: p.title,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (login) ...[
          const SizedBox(height: 4),
          Text(
            '支持通过账户密码或自建 API 分配的部署码 / Key 快速接入',
            style: TextStyle(color: p.muted, fontSize: 12),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              DesktopButton(
                label: '登录账户',
                icon: Icons.login_rounded,
                variant: DesktopButtonVariant.primary,
                onPressed: () => loginDialog(),
              ),
              DesktopButton(
                label: '部署码 / Key 接入',
                icon: Icons.vpn_key_outlined,
                variant: DesktopButtonVariant.softPrimary,
                onPressed: () => loginDialog(initialEnrollMode: true),
              ),
            ],
          ),
        ],
      ]));
}
