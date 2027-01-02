import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../common/widgets/login.dart';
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
          return LayoutBuilder(
            builder: (context, space) {
              final hPad = space.maxWidth < 500 ? 12.0 : 16.0;
              return Padding(
                padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 14),
                child: _emptyPanel(
                    context, translate('Sign in to view devices'),
                    login: true),
              );
            },
          );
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
  bool? relation;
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
    final matches = peerSearchFilter(peerSearchText.value);
    final all = model.accountPeers;
    final tags = all
        .expand((d) => d.tags.whereType<String>())
        .where((t) => t.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    final selectedTag = tags.contains(tag) ? tag : '';
    final devices = all
        .where((d) =>
            (relation == null || relation == d.mine) &&
            (selectedTag.isEmpty || d.tags.contains(selectedTag)) &&
            matches(d))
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
    return LayoutBuilder(builder: (context, space) {
      final hPad = space.maxWidth < 500 ? 12.0 : 16.0;
      final rightPad = hPad + 4.0;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: hPad),
          child: _toolbar(context, tags, selectedTag, online.length, busy),
        ),
        const SizedBox(height: 10),
        if (model.groupLoadError.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 6),
            child: Text(model.groupLoadError.value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        Expanded(
            child: devices.isEmpty
                ? Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 14),
                    child: _emptyPanel(
                        context,
                        translate(busy
                            ? 'Loading devices...'
                            : all.isEmpty
                                ? 'No devices yet. Link this computer in your account settings.'
                                : 'No matching devices')),
                  )
                : SingleChildScrollView(
                    controller: scroll,
                    padding: EdgeInsets.fromLTRB(hPad, 2, rightPad, 14),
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
    });
  }

  Widget _toolbar(BuildContext context, List<String> tags, String selectedTag,
      int online, bool busy) {
    final p = DesktopUiPalette.of(context);
    Widget segment(bool? value, String title) {
      final active = relation == value;
      return Semantics(
        button: true,
        selected: active,
        child: Material(
          color: active ? p.elevatedControl : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          child: InkWell(
            onTap: () => setState(() => relation = value),
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Text(translate(title),
                  style: TextStyle(
                      color: active ? p.primaryFg : p.label,
                      fontSize: 12,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500)),
            ),
          ),
        ),
      );
    }

    final tagColor = selectedTag.isEmpty ? p.label : p.primaryFg;
    return LayoutBuilder(builder: (context, space) {
      final compact = space.maxWidth < 640 ||
          MediaQuery.textScalerOf(context).scale(12) > 15;
      return Row(children: [
        Expanded(
            child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                  color: p.trackSurface,
                  border: Border.all(color: p.border),
                  borderRadius: BorderRadius.circular(8)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                segment(null, 'All'),
                segment(true, 'My devices'),
                segment(false, 'Shared with me'),
              ]),
            ),
            if (tags.isNotEmpty) ...[
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                tooltip: translate('Filter by tag'),
                position: PopupMenuPosition.under,
                onSelected: (value) => setState(() => tag = value),
                itemBuilder: (_) => [
                  for (final t in ['', ...tags])
                    CheckedPopupMenuItem(
                        value: t,
                        checked: selectedTag == t,
                        height: 30,
                        child: Text(t.isEmpty ? translate('All tags') : t,
                            maxLines: 1, overflow: TextOverflow.ellipsis))
                ],
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                      color: selectedTag.isEmpty ? p.surface : p.primaryBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                          color: selectedTag.isEmpty
                              ? p.border
                              : p.primaryBorder)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.sell_outlined, size: 14, color: tagColor),
                    const SizedBox(width: 5),
                    ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 106),
                        child: Text(
                            selectedTag.isEmpty
                                ? translate('Tags')
                                : selectedTag,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: tagColor))),
                    Icon(Icons.keyboard_arrow_down_rounded,
                        size: 16, color: tagColor),
                  ]),
                ),
              ),
            ],
            const SizedBox(width: 10),
            DesktopBadge(
                text: [online.toString(), translate('Online')].join(' '),
                showDot: true,
                tone: online > 0
                    ? DesktopBadgeTone.success
                    : DesktopBadgeTone.neutral),
          ]),
        )),
        const SizedBox(width: 6),
        if (compact)
          IconButton(
              tooltip: translate('Add or deploy device'),
              onPressed: () => deviceDialog(context),
              icon: Icon(Icons.add_rounded, size: 20, color: p.primaryFg))
        else
          DesktopButton(
              label: translate('Add or deploy device'),
              icon: Icons.add_rounded,
              variant: DesktopButtonVariant.softPrimary,
              onPressed: () => deviceDialog(context)),
        const SizedBox(width: 4),
        SizedBox.square(
          dimension: 32,
          child: IconButton(
              tooltip: translate('Refresh devices'),
              padding: EdgeInsets.zero,
              onPressed: busy ? null : () => model.pull(),
              icon: busy
                  ? const SizedBox.square(
                      dimension: 15,
                      child: CircularProgressIndicator(strokeWidth: 1.8))
                  : Icon(Icons.refresh_rounded, size: 18, color: p.label)),
        ),
      ]);
    });
  }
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
      child: SingleChildScrollView(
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
          textAlign: TextAlign.center,
          style: TextStyle(
            color: p.title,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (login) ...[
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              DesktopButton(
                label: translate('Sign in to your account'),
                icon: Icons.login_rounded,
                variant: DesktopButtonVariant.primary,
                onPressed: () => loginDialog(),
              ),
              DesktopButton(
                label: translate('Deployment code / Key'),
                icon: Icons.vpn_key_outlined,
                variant: DesktopButtonVariant.softPrimary,
                onPressed: () => loginDialog(initialEnrollMode: true),
              ),
            ],
          ),
        ],
      ])));
}
