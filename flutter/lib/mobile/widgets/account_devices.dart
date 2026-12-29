import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/login.dart';
import '../../common/widgets/peer_card.dart';
import '../../common/widgets/peers_view.dart';

/// Uses the same authenticated device list and scope checks as the desktop.
class MobileAccountDevices extends StatelessWidget {
  final bool byGroup;
  const MobileAccountDevices({super.key, required this.byGroup});

  @override
  Widget build(BuildContext context) => Obx(() {
        final user = gFFI.userModel.userName.value;
        if (user.isEmpty) {
          gFFI.peerTabModel.setCurrentTabCachedPeers([]);
          return _status(context, 'Sign in to view devices',
              action: 'Login', onPressed: () => loginDialog());
        }
        return _Devices(key: ValueKey(user), byGroup: byGroup);
      });
}

class _Devices extends StatefulWidget {
  final bool byGroup;
  const _Devices({super.key, required this.byGroup});

  @override
  State<_Devices> createState() => _DevicesState();
}

class _DevicesState extends State<_Devices> with WidgetsBindingObserver {
  final model = gFFI.groupModel;
  String? _tag;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    if (mounted && !model.groupLoading.value) await model.pull();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Obx(() {
        final p = ClientPalette.of(context);
        final all = model.accountPeers;
        final busy = model.groupLoading.value;
        final error = model.groupLoadError.isNotEmpty;
        final matches = peerSearchFilter(peerSearchText.value);
        if (all.isEmpty) {
          gFFI.peerTabModel.setCurrentTabCachedPeers([]);
          if (busy) return const Center(child: CircularProgressIndicator());
          return _status(
              context, error ? 'Unable to load devices' : 'No devices yet',
              action: error ? 'Retry' : 'Refresh devices', onPressed: _refresh);
        }
        final tags = all
            .expand((peer) => peer.tags.whereType<String>())
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
        final ungrouped = all.any((peer) => peer.tags.isEmpty);
        final tag =
            widget.byGroup && (tags.contains(_tag) || _tag == '' && ungrouped)
                ? _tag
                : null;
        final devices = all
            .where((peer) =>
                (tag == null ||
                    (tag.isEmpty
                        ? peer.tags.isEmpty
                        : peer.tags.contains(tag))) &&
                matches(peer))
            .toList()
          ..sort((a, b) => a.online == b.online
              ? a.getId().compareTo(b.getId())
              : a.online
                  ? -1
                  : 1);
        gFFI.peerTabModel.setCurrentTabCachedPeers(devices);
        Widget chip(String? value, String text) => Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: ChoiceChip(
                selected: value == tag,
                showCheckmark: false,
                selectedColor: p.primaryBg,
                backgroundColor: p.surface,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
                side: BorderSide(
                    color: value == tag ? p.primaryBorder : p.border),
                label: Text(text,
                    style: TextStyle(
                        fontSize: 13,
                        color: value == tag ? p.primaryFg : p.body)),
                onSelected: (_) => setState(() => _tag = value),
              ),
            );
        return RefreshIndicator(
          onRefresh: _refresh,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (busy)
                const SliverToBoxAdapter(
                    child: LinearProgressIndicator(minHeight: 2)),
              if (error && !busy)
                SliverToBoxAdapter(
                    child: Center(
                        child: TextButton.icon(
                            onPressed: _refresh,
                            icon: const Icon(Icons.refresh_rounded, size: 18),
                            label: Text([
                              translate('Unable to load devices'),
                              translate('Retry')
                            ].join(' · '))))),
              if (widget.byGroup)
                SliverToBoxAdapter(
                    child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: [
                    chip(null, translate('All groups')),
                    for (final t in tags) chip(t, t),
                    if (ungrouped) chip('', translate('Ungrouped')),
                  ]),
                )),
              if (devices.isEmpty)
                SliverToBoxAdapter(
                    child: _status(context, 'No matching devices')),
              SliverList(
                  delegate: SliverChildBuilderDelegate(
                (context, i) => AccountPeerCard(
                    key: ValueKey(devices[i].id), peer: devices[i]),
                childCount: devices.length,
              )),
            ],
          ),
        );
      });
}

Widget _status(BuildContext context, String text,
    {String? action, VoidCallback? onPressed}) {
  final p = ClientPalette.of(context);
  return Center(
      child: SingleChildScrollView(
          child: Padding(
    padding: const EdgeInsets.symmetric(vertical: 20),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.devices_rounded, color: p.muted, size: 34),
      const SizedBox(height: 10),
      Text(translate(text),
          textAlign: TextAlign.center, style: TextStyle(color: p.label)),
      if (action != null)
        TextButton(onPressed: onPressed, child: Text(translate(action))),
    ]),
  )));
}
