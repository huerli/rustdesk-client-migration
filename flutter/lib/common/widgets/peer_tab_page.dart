import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/address_book.dart';
import 'package:flutter_hbb/common/widgets/client_palette.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/mobile/widgets/account_devices.dart';
import 'package:flutter_hbb/common/widgets/my_group.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/common/widgets/peer_card.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/popup_menu.dart';
import 'package:flutter_hbb/desktop/widgets/account_devices.dart';
import 'package:flutter_hbb/models/ab_model.dart';
import 'package:flutter_hbb/models/account_devices.dart';
import 'package:flutter_hbb/models/peer_model.dart';

import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:pull_down_button/pull_down_button.dart';

import '../../common.dart';
import '../../models/platform_model.dart';

enum _DesktopWorkspaceTab {
  overview,
  group,
  lan,
  recent,
  fav,
}

class PeerTabPage extends StatefulWidget {
  const PeerTabPage({Key? key}) : super(key: key);
  @override
  State<PeerTabPage> createState() => _PeerTabPageState();
}

class _TabEntry {
  final Widget widget;
  final Function({dynamic hint})? load;
  _TabEntry(this.widget, [this.load]);
}

EdgeInsets? _menuPadding() {
  return (isDesktop || isWebDesktop) ? kDesktopMenuPadding : null;
}

class _PeerTabPageState extends State<PeerTabPage>
    with SingleTickerProviderStateMixin {
  final List<_TabEntry> entries = [
    _TabEntry(RecentPeersView(
      menuPadding: _menuPadding(),
    )),
    _TabEntry(FavoritePeersView(
      menuPadding: _menuPadding(),
    )),
    _TabEntry(DiscoveredPeersView(
      menuPadding: _menuPadding(),
    )),
    _TabEntry(
        AddressBook(
          menuPadding: _menuPadding(),
        ),
        ({dynamic hint}) => gFFI.abModel.pullAb(
            force: hint == null ? ForcePullAb.listAndCurrent : null,
            quiet: false)),
    _TabEntry(
      isDesktop ? const AccountDevices() : MyGroup(menuPadding: _menuPadding()),
      isDesktop || isAndroid
          ? null
          : ({dynamic hint}) => gFFI.groupModel.pull(force: hint == null),
    ),
  ];
  RelativeRect? mobileTabContextMenuPos;
  bool _byGroup = false;

  final isOptVisiableFixed = isOptionFixed(kOptionPeerTabVisible);
  final ScrollController _overviewScrollController = ScrollController();
  _DesktopWorkspaceTab _desktopTab = _DesktopWorkspaceTab.overview;
  String _lastQueriedOverviewSignature = '';
  String _selectedGroup = '';

  _PeerTabPageState() {
    _loadLocalOptions();
  }

  @override
  void initState() {
    super.initState();
    if (isDesktop || isWebDesktop) {
      if (gFFI.peerTabModel.isEnabled[PeerTabIndex.lan.index]) {
        bind.mainLoadLanPeers();
      }
      bind.mainLoadFavPeers();
      bind.mainLoadRecentPeers();
      gFFI.recentPeersModel.addListener(_onOverviewRecentUpdated);
    }
  }

  @override
  void dispose() {
    if (isDesktop || isWebDesktop) {
      gFFI.recentPeersModel.removeListener(_onOverviewRecentUpdated);
    }
    _overviewScrollController.dispose();
    super.dispose();
  }

  void _rescanOverview() {
    bind.mainLoadRecentPeers();
    refreshLanPeers();
  }

  void _onOverviewRecentUpdated() {
    if (_desktopTab != _DesktopWorkspaceTab.overview) return;
    if (gFFI.recentPeersModel.event != UpdateEvent.load) return;
    final ids = gFFI.recentPeersModel.peers
        .take(100)
        .map((e) => e.id)
        .toList(growable: false);
    if (ids.isEmpty) return;
    final sig = ids.join(',');
    if (sig != _lastQueriedOverviewSignature) {
      _lastQueriedOverviewSignature = sig;
      bind.queryOnlines(ids: ids);
    }
  }

  void _loadLocalOptions() {
    final uiType = bind.getLocalFlutterOption(k: kOptionPeerCardUiType);
    if (uiType != '') {
      final parsed = int.tryParse(uiType) ?? 0;
      peerCardUiType.value = parsed == 0
          ? PeerUiType.grid
          : parsed == 1
              ? PeerUiType.tile
              : PeerUiType.list;
    }
    hideAbTagsPanel.value =
        bind.mainGetLocalOption(key: kOptionHideAbTagsPanel) == 'Y';
  }

  Future<void> handleTabSelection(int tabIndex) async {
    if (tabIndex < entries.length) {
      if (tabIndex != gFFI.peerTabModel.currentTab) {
        gFFI.peerTabModel.setCurrentTabCachedPeers([]);
      }
      gFFI.peerTabModel.setCurrentTab(tabIndex);
      entries[tabIndex].load?.call(hint: false);
    }
  }

  void _selectDesktopTab(_DesktopWorkspaceTab tab) {
    if (_desktopTab == tab) return;
    setState(() {
      _selectedGroup = '';
      _desktopTab = tab;
    });
    if (tab == _DesktopWorkspaceTab.overview) {
      gFFI.peerTabModel.setMultiSelectionMode(false);
      if (gFFI.peerTabModel.isEnabled[PeerTabIndex.lan.index]) {
        bind.mainLoadLanPeers();
      }
      bind.mainLoadFavPeers();
      bind.mainLoadRecentPeers();
    } else if (tab == _DesktopWorkspaceTab.lan) {
      handleTabSelection(PeerTabIndex.lan.index);
    } else if (tab == _DesktopWorkspaceTab.group) {
      handleTabSelection(PeerTabIndex.group.index);
    } else if (tab == _DesktopWorkspaceTab.recent) {
      handleTabSelection(PeerTabIndex.recent.index);
    } else if (tab == _DesktopWorkspaceTab.fav) {
      handleTabSelection(PeerTabIndex.fav.index);
    }
  }

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider(
        create: (_) => PeerFavorites(),
        child: _buildWorkspace(context),
      );

  Widget _buildWorkspace(BuildContext context) {
    if (isAndroid) return _androidWorkspace(context);
    if (isDesktop || isWebDesktop) {
      return _buildDesktopWorkspace(context);
    }
    final model = Provider.of<PeerTabModel>(context);
    Widget selectionWrap(Widget widget) {
      return model.multiSelectionMode ? createMultiSelectionBar(model) : widget;
    }

    return Column(
      textBaseline: TextBaseline.ideographic,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Obx(() => SizedBox(
              height: 32,
              child: Container(
                padding: stateGlobal.isPortrait.isTrue
                    ? const EdgeInsets.symmetric(horizontal: 2)
                    : null,
                child: selectionWrap(Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                        child: visibleContextMenuListener(
                            _createSwitchBar(context))),
                    if (stateGlobal.isPortrait.isTrue)
                      ..._portraitRightActions(context)
                    else
                      ..._landscapeRightActions(context)
                  ],
                )),
              ),
            ).paddingOnly(right: stateGlobal.isPortrait.isTrue ? 0 : 12)),
        _createPeersView(),
      ],
    );
  }

  Widget _androidWorkspace(BuildContext context) {
    final model = context.watch<PeerTabModel>();
    final p = ClientPalette.of(context);
    final visible = model.visibleEnabledOrderedIndexs;
    final account = model.currentTab == PeerTabIndex.group.index;
    const names = [
      'Recent',
      'Favorites',
      'Discovered',
      'Address book',
      'Account devices'
    ];
    Widget tab(int index, {bool grouped = false}) {
      final current =
          model.currentTab == index && (!account || grouped == _byGroup);
      return Builder(
          builder: (context) => Semantics(
                selected: current,
                button: true,
                child: InkWell(
                  onTap: () {
                    if (grouped != _byGroup) setState(() => _byGroup = grouped);
                    handleTabSelection(index);
                    Scrollable.ensureVisible(context,
                        duration: const Duration(milliseconds: 180),
                        alignment: .45);
                  },
                  child: Container(
                    alignment: Alignment.center,
                    constraints: const BoxConstraints(minWidth: 48),
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    decoration: BoxDecoration(
                        border: Border(
                            bottom: BorderSide(
                                width: 2,
                                color: current
                                    ? p.primaryFg
                                    : Colors.transparent))),
                    child: Text(
                        translate(grouped ? 'Device groups' : names[index]),
                        maxLines: 1,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight:
                                current ? FontWeight.w700 : FontWeight.w500,
                            color: current ? p.primaryFg : p.label)),
                  ),
                ),
              ));
    }

    return Column(children: [
      Container(
        height: 47,
        decoration:
            BoxDecoration(border: Border(bottom: BorderSide(color: p.border))),
        child: model.multiSelectionMode
            ? createMultiSelectionBar(model)
            : Row(children: [
                Expanded(
                    child: ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  scrollDirection: Axis.horizontal,
                  onReorder: model.reorder,
                  itemCount: visible.length,
                  itemBuilder: (context, i) {
                    final index = visible[i];
                    return ReorderableDelayedDragStartListener(
                      key: ValueKey(index),
                      index: i,
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        if (index == PeerTabIndex.group.index)
                          tab(index, grouped: true),
                        tab(index),
                      ]),
                    );
                  },
                )),
                if (!account && model.currentTab != PeerTabIndex.recent.index)
                  const PeerSortDropdown(),
                Builder(
                    builder: (context) => IconButton(
                          icon: Icon(Icons.tune_rounded,
                              size: 19, color: p.muted),
                          tooltip: translate('Customize tabs'),
                          onPressed: () {
                            final anchor =
                                context.findRenderObject() as RenderBox;
                            final overlay = Overlay.of(context)
                                .context
                                .findRenderObject() as RenderBox;
                            final below = anchor.localToGlobal(
                                Offset(0, anchor.size.height),
                                ancestor: overlay);
                            mobileTabContextMenuPos = RelativeRect.fromRect(
                                below & Size.zero, Offset.zero & overlay.size);
                            mobileShowTabVisibilityMenu();
                          },
                        )),
              ]),
      ),
      if (account && visible.contains(model.currentTab))
        Expanded(child: MobileAccountDevices(byGroup: _byGroup))
      else
        _createPeersView(),
    ]);
  }

  /// Account records carry per-device permissions. Prefer those records over
  /// LAN and recent duplicates, even when the latter are stored as IPs.
  List<Peer> _overviewPeers(
      List<AccountPeer> account, List<Peer> lan, List<Peer> recent) {
    final merged = <String, Peer>{};
    final addresses = <String>{};
    for (final p in account) {
      merged[normalizePeerId(p.id)] = p;
    }
    for (final p in lan) {
      final key = normalizePeerId(p.id);
      final existing = merged[key];
      merged[key] = existing == null ? p : peerWithLanStatus(existing, [p]);
      addresses.addAll(p.lanAddresses);
    }
    for (final p in recent) {
      final key = normalizePeerId(p.id);
      if (key.isNotEmpty && !addresses.contains(key)) {
        merged.putIfAbsent(key, () => p);
      }
    }
    final result = <Peer>[];
    for (final online in [true, false]) {
      for (final p in merged.values) {
        if (p.online == online) result.add(p);
      }
    }
    return result;
  }

  Widget _buildDesktopWorkspace(BuildContext context) {
    final model = context.watch<PeerTabModel>();
    final p = ClientPalette.of(context);
    final overview = _desktopTab == _DesktopWorkspaceTab.overview;
    final showLan = model.isEnabled[PeerTabIndex.lan.index];
    final showAccount = model.isEnabled[PeerTabIndex.group.index];
    return ColoredBox(
        color: p.canvas,
        child: LayoutBuilder(builder: (context, space) {
          final hPad = space.maxWidth < 500 ? 12.0 : 16.0;
          return ListenableBuilder(
            listenable: Listenable.merge([
              gFFI.lanPeersModel,
              gFFI.recentPeersModel,
              if (showAccount) gFFI.groupModel.peersModel,
              gFFI.favoritePeersModel
            ]),
            builder: (context, _) => Obx(() {
              final loggedIn = gFFI.userModel.userName.isNotEmpty;
              final account = showAccount && loggedIn
                  ? gFFI.groupModel.accountPeers
                  : <AccountPeer>[];
              final recent = gFFI.recentPeersModel.peers;
              final lan = showLan ? gFFI.lanPeersModel.peers : <Peer>[];
              final all = _overviewPeers(account, lan, recent);
              final groups = all
                  .expand((d) => d.tags.whereType<String>())
                  .where((s) => s.isNotEmpty)
                  .toSet()
                  .toList()
                ..sort();
              final group =
                  groups.contains(_selectedGroup) ? _selectedGroup : '';
              final query = peerSearchText.value.trim();
              final matches = peerSearchFilter(query);
              final filtered = overview
                  ? all
                      .where((d) =>
                          (group.isEmpty || d.tags.contains(group)) &&
                          matches(d))
                      .toList()
                  : <Peer>[];
              final counts = <_DesktopWorkspaceTab, int>{
                _DesktopWorkspaceTab.overview: all.length,
                if (showAccount && loggedIn)
                  _DesktopWorkspaceTab.group: account.length,
                if (showLan) _DesktopWorkspaceTab.lan: lan.length,
                _DesktopWorkspaceTab.recent: recent.length,
                _DesktopWorkspaceTab.fav: gFFI.favoritePeersModel.peers.length,
              };
              final child = overview
                  ? _buildDesktopOverview(
                      context,
                      filtered,
                      lan.map((p) => normalizePeerId(p.id)).toSet(),
                      query.isNotEmpty || group.isNotEmpty,
                      showLan)
                  : entries[switch (_desktopTab) {
                      _DesktopWorkspaceTab.group => PeerTabIndex.group.index,
                      _DesktopWorkspaceTab.lan => PeerTabIndex.lan.index,
                      _DesktopWorkspaceTab.recent => PeerTabIndex.recent.index,
                      _ => PeerTabIndex.fav.index,
                    }]
                      .widget;
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (model.multiSelectionMode && !overview)
                      Padding(
                          padding: EdgeInsets.symmetric(
                              horizontal: hPad, vertical: 10),
                          child: SizedBox(
                              height: 34,
                              child: createMultiSelectionBar(model)))
                    else
                      _buildDesktopToolbar(context, model, hPad, counts,
                          filtered, groups, group),
                    if (overview &&
                        showAccount &&
                        loggedIn &&
                        gFFI.groupModel.groupLoadError.isNotEmpty)
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: hPad),
                        child: Row(children: [
                          Icon(Icons.cloud_off_rounded,
                              color: p.warningFg, size: 16),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Text(gFFI.groupModel.groupLoadError.value,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color: p.warningFg, fontSize: 13))),
                          TextButton(
                              onPressed: gFFI.groupModel.groupLoading.value
                                  ? null
                                  : () => gFFI.groupModel.pull(),
                              child: Text(translate('Retry'))),
                        ]),
                      ),
                    Expanded(
                        child: Padding(
                            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
                            child: child)),
                  ]);
            }),
          );
        }));
  }

  Widget _buildDesktopToolbar(
      BuildContext context,
      PeerTabModel model,
      double pad,
      Map<_DesktopWorkspaceTab, int> counts,
      List<Peer> filtered,
      List<String> groups,
      String group) {
    final p = ClientPalette.of(context);
    final overview = _desktopTab == _DesktopWorkspaceTab.overview;
    final showLan = model.isEnabled[PeerTabIndex.lan.index];
    Widget tab(_DesktopWorkspaceTab value, String key) {
      final active = _desktopTab == value;
      final count = counts[value];
      final title = translate(key);
      final withCount =
          count != null && (value == _DesktopWorkspaceTab.lan || count > 0);
      return Semantics(
        selected: active,
        child: Material(
          color: active ? p.elevatedControl : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
            side: active ? BorderSide(color: p.border) : BorderSide.none,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => _selectDesktopTab(value),
            child: Container(
              height: 30,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(title,
                    maxLines: 1,
                    style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: active ? p.brand : p.label)),
                if (withCount) ...[
                  const SizedBox(width: 5),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                        color: active ? p.primaryBg : p.border,
                        borderRadius: BorderRadius.circular(10)),
                    child: Text('$count',
                        style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: active ? p.primaryFg : p.label)),
                  ),
                ],
              ]),
            ),
          ),
        ),
      );
    }

    Widget picker() => PopupMenuButton<String>(
          initialValue: group,
          tooltip: translate('Device groups'),
          onSelected: (s) => setState(() => _selectedGroup = s),
          itemBuilder: (_) => [
            for (final item in ['', ...groups])
              CheckedPopupMenuItem<String>(
                  checked: item == group,
                  value: item,
                  child: Text(item.isEmpty ? translate('All groups') : item,
                      maxLines: 1, overflow: TextOverflow.ellipsis))
          ],
          child: Container(
              height: 32,
              constraints: const BoxConstraints(maxWidth: 145),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: p.strongBorder)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(
                    child: Text(group.isEmpty ? translate('All groups') : group,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, color: p.body))),
                const SizedBox(width: 6),
                Icon(Icons.expand_more_rounded, size: 16, color: p.label),
              ])),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: EdgeInsets.symmetric(horizontal: pad),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: p.trackSurface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.border),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                tab(_DesktopWorkspaceTab.overview, 'Home overview'),
                if (model.isEnabled[PeerTabIndex.group.index])
                  tab(_DesktopWorkspaceTab.group, 'Account devices'),
                if (showLan) tab(_DesktopWorkspaceTab.lan, 'Discovered'),
                tab(_DesktopWorkspaceTab.recent, 'Recent sessions'),
                tab(_DesktopWorkspaceTab.fav, 'Favorites'),
              ]),
            ),
          ),
        ),
      ),
      Padding(
          padding: EdgeInsets.symmetric(horizontal: pad, vertical: 8),
          child: LayoutBuilder(builder: (context, bounds) {
            final wide = bounds.maxWidth >= 630;
            final compact = bounds.maxWidth < 440;
            final online = filtered.where((p) => p.online).length;
            return Row(children: [
              Expanded(
                  child: Row(children: [
                const Expanded(child: _DesktopPeerSearchField(expand: true)),
                if (overview && groups.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  if (compact)
                    SizedBox(width: 48, child: picker())
                  else
                    picker(),
                ],
              ])),
              if (overview && wide) ...[
                const SizedBox(width: 10),
                Text(
                    [
                      "${translate('Total')} ${filtered.length}",
                      "${translate('Online')} $online",
                    ].join(' · '),
                    style: TextStyle(fontSize: 12, color: p.muted)),
              ],
              if (!overview && model.currentTabCachedPeers.isNotEmpty)
                _createMultiSelection(),
              if (!overview && _desktopTab != _DesktopWorkspaceTab.recent)
                const PeerSortDropdown(),
              const SizedBox(width: 8),
              _buildDesktopViewModeSwitcher(context),
            ]);
          })),
    ]);
  }

  Widget _buildDesktopViewModeSwitcher(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final segBg =
        isDark ? const Color(0xFF12161E) : const Color(0xFFF3F6FA);
    final borderColor =
        isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
    final mutedColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final fixed = isOptionFixed(kOptionPeerCardUiType);

    Widget btn(PeerUiType type, IconData icon, String tip) {
      return Obx(() {
        final active = peerCardUiType.value == type;
        return Tooltip(
          message: translate(tip),
          child: InkWell(
            borderRadius: BorderRadius.circular(5),
            hoverColor: isDark
                ? Colors.white.withOpacity(0.06)
                : const Color(0x120F172A),
            highlightColor: Colors.transparent,
            splashColor: Colors.transparent,
            onTap: fixed
                ? null
                : () async {
                    peerCardUiType.value = type;
                    await bind.setLocalFlutterOption(
                      k: kOptionPeerCardUiType,
                      v: type.index.toString(),
                    );
                  },
            child: Container(
              width: 26,
              height: 25,
              decoration: BoxDecoration(
                color: active ? theme.cardColor : Colors.transparent,
                borderRadius: BorderRadius.circular(5),
              ),
              alignment: Alignment.center,
              child: Icon(
                icon,
                size: 15,
                color: active ? primary : mutedColor,
              ),
            ),
          ),
        );
      });
    }

    return Container(
      height: 31,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: segBg,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          btn(PeerUiType.grid, Icons.grid_view_rounded, 'Big tiles'),
          btn(PeerUiType.tile, Icons.view_agenda_rounded, 'Small tiles'),
          btn(PeerUiType.list, Icons.view_list_rounded, 'List'),
        ],
      ),
    );
  }

  Widget _buildDesktopOverview(BuildContext context, List<Peer> devices,
      Set<String> lanIds, bool filtering, bool showLan) {
    final p = ClientPalette.of(context);
    final ui = peerCardUiType.value;
    final local = <Peer>[];
    final remote = <Peer>[];
    for (final peer in devices) {
      final nearby = showLan && lanIds.contains(normalizePeerId(peer.id));
      (nearby ? local : remote).add(peer);
    }
    final onlineLanCount = local.where((peer) => peer.online).length;
    final discovering = gFFI.lanPeersModel.discovering;
    final pillBg = onlineLanCount > 0
        ? (p.dark ? const Color(0x1F10B981) : const Color(0xFFF0FDF4))
        : (p.dark ? const Color(0xFF1E2533) : const Color(0xFFF1F5F9));
    final pillBorder = onlineLanCount > 0
        ? (p.dark ? const Color(0x3834D399) : const Color(0xFFBBF7D0))
        : (p.dark ? const Color(0xFF2E384D) : const Color(0xFFE2E8F0));
    final pillFg = onlineLanCount > 0
        ? (p.dark ? const Color(0xFF34D399) : const Color(0xFF15803D))
        : p.muted;
    final pillDotColor =
        onlineLanCount > 0 ? const Color(0xFF10B981) : const Color(0xFF94A3B8);

    return LayoutBuilder(builder: (context, space) {
      const gap = 10.0;
      final cols = ui == PeerUiType.list
          ? 1
          : ((space.maxWidth + gap) / (peerCardMinWidth + gap))
              .floor()
              .clamp(1, 100)
              .toInt();
      final layout = SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        mainAxisSpacing: gap,
        crossAxisSpacing: gap,
        mainAxisExtent: peerCardHeight(context, ui),
      );
      Widget cards(List<Peer> peers, {bool nearby = false}) {
        return SliverGrid(
          gridDelegate: layout,
          delegate: SliverChildBuilderDelegate((context, i) {
            final peer = peers[i];
            final key = ValueKey(peer.id);
            if (peer is AccountPeer) {
              return AccountPeerCard(key: key, peer: peer);
            }
            if (nearby) {
              return DiscoveredPeerCard(
                  key: key, peer: peer, menuPadding: _menuPadding());
            }
            return RecentPeerCard(
                key: key, peer: peer, menuPadding: _menuPadding());
          }, childCount: peers.length),
        );
      }

      return CustomScrollView(controller: _overviewScrollController, slivers: [
        if (showLan) ...[
          SliverToBoxAdapter(
              child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: LayoutBuilder(
                    builder: (context, headerConstraints) {
                      final compactScan = headerConstraints.maxWidth < 360;
                      final hideOnlinePill = headerConstraints.maxWidth < 250;
                      final titleText = Text(
                        translate('LAN negotiated devices'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: p.title,
                        ),
                      );
                      final onlinePill = Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: pillBg,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: pillBorder, width: 1),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: pillDotColor,
                              ),
                            ),
                            const SizedBox(width: 5),
                            Text(
                              '$onlineLanCount ${translate("Online")}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: pillFg,
                              ),
                            ),
                          ],
                        ),
                      );
                      return Row(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Icon(
                                  Icons.wifi_tethering_rounded,
                                  size: 15,
                                  color: p.brand,
                                ),
                                const SizedBox(width: 6),
                                Flexible(child: titleText),
                                if (!hideOnlinePill) ...[
                                  const SizedBox(width: 8),
                                  onlinePill,
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          _ScanLanButton(
                            discovering: gFFI.lanPeersModel.discovering,
                            label: translate('Scan LAN'),
                            iconOnly: compactScan,
                            onTap: _rescanOverview,
                          ),
                        ],
                      );
                    },
                  ))),
          if (local.isNotEmpty)
            cards(local, nearby: true)
          else
            SliverToBoxAdapter(
                child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
              decoration: BoxDecoration(
                color: p.subtleSurface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.border),
              ),
              child: Text(
                translate(discovering
                    ? 'Searching for LAN devices...'
                    : filtering
                        ? 'No matching devices'
                        : 'No devices found on this LAN'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: p.muted),
              ),
            )),
        ],
        if (remote.isNotEmpty) ...[
          if (showLan)
            SliverToBoxAdapter(
                child: Padding(
              padding: const EdgeInsets.only(top: 16, bottom: 8),
              child: Text(translate('Recent and remote devices'),
                  style: TextStyle(
                      fontSize: 13,
                      color: p.title,
                      fontWeight: FontWeight.w700)),
            )),
          cards(remote),
        ] else if (local.isEmpty && (!filtering || !showLan))
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 24),
              child: Text(
                  translate(
                      filtering ? 'No matching devices' : 'empty_recent_tip'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: p.muted)),
            ),
          ),
      ]);
    });
  }

  Widget _createSwitchBar(BuildContext context) {
    final model = Provider.of<PeerTabModel>(context);
    var counter = -1;
    return ReorderableListView(
        buildDefaultDragHandles: false,
        onReorder: model.reorder,
        scrollDirection: Axis.horizontal,
        physics: NeverScrollableScrollPhysics(),
        children: model.visibleEnabledOrderedIndexs.map((t) {
          final selected = model.currentTab == t;
          final theme = Theme.of(context);
          final primary = theme.colorScheme.primary;
          final color = isDesktop
              ? (selected
                  ? MyTheme.tabbar(context).selectedTextColor
                  : MyTheme.tabbar(context).unSelectedTextColor)
              : selected
              ? primary
              : theme.textTheme.titleLarge?.color?.withOpacity(0.5);
          final hover = false.obs;
          final hoverDeco = BoxDecoration(
              color: isDesktop
                  ? theme.colorScheme.background
                  : theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(isDesktop ? 6 : 8));
          final selectedDeco = isDesktop
              ? BoxDecoration(
                  border: Border(bottom: BorderSide(width: 2, color: color!)))
              : BoxDecoration(
                  color: primary.withOpacity(0.1),
                  border: Border.all(color: primary.withOpacity(0.22)),
                  borderRadius: BorderRadius.circular(8));
          counter += 1;
          return ReorderableDragStartListener(
              key: ValueKey(t),
              index: counter,
              child: Obx(() => Tooltip(
                    preferBelow: false,
                    message: model.tabTooltip(t),
                    onTriggered: isMobile ? mobileShowTabVisibilityMenu : null,
                    child: InkWell(
                      child: Container(
                        height: isDesktop ? null : 30,
                        margin: isDesktop
                            ? const EdgeInsets.symmetric(horizontal: 4)
                            : const EdgeInsets.only(right: 6),
                        padding: EdgeInsets.symmetric(horizontal: isDesktop ? 4 : 9),
                        decoration: hover.value
                            ? (selected ? selectedDeco : hoverDeco)
                            : (selected ? selectedDeco : null),
                        child: Icon(model.tabIcon(t),
                            color: color, size: isDesktop ? null : 18),
                      ),
                      onTap: isOptionFixed(kOptionPeerTabIndex)
                          ? null
                          : () async {
                              await handleTabSelection(t);
                              await bind.setLocalFlutterOption(
                                  k: kOptionPeerTabIndex, v: t.toString());
                            },
                      onHover: (value) => hover.value = value,
                    ),
                  )));
        }).toList());
  }

  Widget _createPeersView() {
    final model = Provider.of<PeerTabModel>(context);
    Widget child;
    if (model.visibleEnabledOrderedIndexs.isEmpty) {
      child = visibleContextMenuListener(Row(
        children: [Expanded(child: InkWell())],
      ));
    } else {
      if (model.visibleEnabledOrderedIndexs.contains(model.currentTab)) {
        child = entries[model.currentTab].widget;
      } else {
        debugPrint("should not happen! currentTab not in visibleIndexs");
        Future.delayed(Duration.zero, () {
          model.setCurrentTab(model.visibleEnabledOrderedIndexs[0]);
        });
        child = entries[0].widget;
      }
    }
    return Expanded(
        child: isAndroid
            ? child
            : child.marginSymmetric(
                vertical: (isDesktop || isWebDesktop) ? 12.0 : 6.0));
  }

  Widget _lanRefresh() {
    final peers = gFFI.lanPeersModel;
    return ListenableBuilder(
      listenable: peers,
      builder: (context, _) => Tooltip(
        message: translate(peers.discovering
            ? 'Searching for LAN devices...'
            : 'Find LAN devices'),
        child: SizedBox(
          width: 28,
          height: 26,
          child: peers.discovering
              ? const Center(
                  child: SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : RefreshWidget(
                  onPressed: refreshLanPeers,
                  child: Icon(Icons.refresh,
                      size: 18,
                      color: Theme.of(context).textTheme.titleLarge?.color),
                ),
        ),
      ),
    );
  }

  Widget _createPeerViewTypeSwitch(BuildContext context) {
    return PeerViewDropdown();
  }

  Widget _createMultiSelection() {
    final textColor = Theme.of(context).textTheme.titleLarge?.color;
    final model = Provider.of<PeerTabModel>(context);
    return _hoverAction(
      toolTip: translate('Select'),
      context: context,
      onTap: () {
        model.setMultiSelectionMode(true);
        if (isMobile && Navigator.canPop(context)) {
          Navigator.pop(context);
        }
      },
      child: SvgPicture.asset(
        "assets/checkbox-outline.svg",
        width: 18,
        height: 18,
        colorFilter: svgColor(textColor),
      ),
    );
  }

  void mobileShowTabVisibilityMenu() {
    final model = gFFI.peerTabModel;
    final items = List<PopupMenuItem>.empty(growable: true);
    for (int i = 0; i < PeerTabModel.maxTabCount; i++) {
      if (!model.isEnabled[i]) continue;
      items.add(PopupMenuItem(
        height: kMinInteractiveDimension * 0.8,
        onTap: isOptVisiableFixed
            ? null
            : () => model.setTabVisible(i, !model.isVisibleEnabled[i]),
        enabled: !isOptVisiableFixed,
        child: Row(
          children: [
            Checkbox(
                value: model.isVisibleEnabled[i],
                onChanged: isOptVisiableFixed
                    ? null
                    : (_) {
                        model.setTabVisible(i, !model.isVisibleEnabled[i]);
                        if (Navigator.canPop(context)) {
                          Navigator.pop(context);
                        }
                      }),
            Expanded(
                child: Text(isAndroid && i == PeerTabIndex.group.index
                    ? translate('Account devices')
                    : model.tabTooltip(i))),
          ],
        ),
      ));
    }
    if (isAndroid && model.currentTabCachedPeers.isNotEmpty) {
      items.add(PopupMenuItem(
        onTap: () => model.setMultiSelectionMode(true),
        child: Row(children: [
          const Padding(
              padding: EdgeInsets.all(12),
              child: Icon(Icons.checklist_rounded)),
          Expanded(child: Text(translate('Select'))),
        ]),
      ));
    }
    if (mobileTabContextMenuPos != null) {
      showMenu(
          context: context, position: mobileTabContextMenuPos!, items: items);
    }
  }

  Widget visibleContextMenuListener(Widget child) {
    return GestureDetector(
      onLongPressDown: (e) {
        final x = e.globalPosition.dx;
        final y = e.globalPosition.dy;
        mobileTabContextMenuPos = RelativeRect.fromLTRB(x, y, x, y);
      },
      onLongPressUp: () {
        mobileShowTabVisibilityMenu();
      },
      child: child,
    );
  }

  Widget createMultiSelectionBar(PeerTabModel model) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Offstage(
          offstage: model.selectedPeers.isEmpty,
          child: Row(
            children: [
              deleteSelection(),
              addSelectionToFav(),
            ],
          ),
        ),
        Row(
          children: [
            selectionCount(model.selectedPeers.length),
            selectAll(model),
            closeSelection(),
          ],
        )
      ],
    );
  }

  Widget deleteSelection() {
    final model = Provider.of<PeerTabModel>(context);
    if (model.currentTab == PeerTabIndex.group.index) {
      return Offstage();
    }
    return _hoverAction(
        context: context,
        toolTip: translate('Delete'),
        onTap: () {
          onSubmit() async {
            final peers = model.selectedPeers;
            switch (model.currentTab) {
              case 0:
                for (var p in peers) {
                  await bind.mainRemovePeer(id: p.id);
                }
                bind.mainLoadRecentPeers();
                break;
              case 1:
                final ok = await PeerFavorites.update(
                    peers.map((p) => p.id), false);
                if (!ok) return;
                break;
              case 2:
                for (var p in peers) {
                  await bind.mainRemoveDiscovered(id: p.id);
                }
                bind.mainLoadLanPeers();
                break;
              case 3:
                await gFFI.abModel.deletePeers(peers.map((p) => p.id).toList());
                break;
              default:
                break;
            }
            gFFI.peerTabModel.setMultiSelectionMode(false);
            if (model.currentTab != 3) showToast(translate('Successful'));
          }

          deleteConfirmDialog(onSubmit, translate('Delete'));
        },
        child: Icon(Icons.delete, color: Colors.red));
  }

  Widget addSelectionToFav() {
    final model = Provider.of<PeerTabModel>(context);
    return Offstage(
      offstage:
          model.currentTab != PeerTabIndex.recent.index, // show based on recent
      child: _hoverAction(
        context: context,
        toolTip: translate('Add to Favorites'),
        onTap: () async {
          final peers = model.selectedPeers;
          final ok = await PeerFavorites.update(
              peers.map((p) => p.id), true);
          if (!ok) return;
          model.setMultiSelectionMode(false);
          showToast(translate('Successful'));
        },
        child: Icon(PeerTabModel.icons[PeerTabIndex.fav.index]),
      ).marginOnly(left: !(isDesktop || isWebDesktop) ? 11 : 6),
    );
  }

  Widget selectionCount(int count) {
    return Align(
      alignment: Alignment.center,
      child: Text('$count ${translate('Selected')}'),
    );
  }

  Widget selectAll(PeerTabModel model) {
    return Offstage(
      offstage:
          model.selectedPeers.length >= model.currentTabCachedPeers.length,
      child: _hoverAction(
        context: context,
        toolTip: translate('Select All'),
        onTap: () {
          model.selectAll();
        },
        child: const Icon(Icons.select_all),
      ).marginOnly(left: 6),
    );
  }

  Widget closeSelection() {
    final model = Provider.of<PeerTabModel>(context);
    return _hoverAction(
            context: context,
            toolTip: translate('Close'),
            onTap: () {
              model.setMultiSelectionMode(false);
            },
            child: const Icon(Icons.clear))
        .marginOnly(left: 6);
  }

  List<Widget> _landscapeRightActions(BuildContext context) {
    final model = Provider.of<PeerTabModel>(context);
    return [
      const PeerSearchBar().marginOnly(right: 13),
      if (isDesktop && model.currentTab == PeerTabIndex.lan.index)
        _lanRefresh(),
      Offstage(
        offstage: model.currentTabCachedPeers.isEmpty,
        child: _createMultiSelection(),
      ),
      _createPeerViewTypeSwitch(context),
      Offstage(
        offstage: model.currentTab == PeerTabIndex.recent.index,
        child: const PeerSortDropdown(),
      ),
    ];
  }

  List<Widget> _portraitRightActions(BuildContext context) {
    final model = Provider.of<PeerTabModel>(context);
    final screenWidth = MediaQuery.of(context).size.width;
    final leftIconSize = Theme.of(context).iconTheme.size ?? 24;
    final leftActionsSize =
        (leftIconSize + (4 + 4) * 2) * model.visibleEnabledOrderedIndexs.length;
    final availableWidth = screenWidth - 10 * 2 - leftActionsSize - 2 * 2;
    final searchWidth = 120;
    final otherActionWidth = 18 + 10;

    dropDown(List<Widget> menus) {
      final padding = 6.0;
      final textColor = Theme.of(context).textTheme.titleLarge?.color;
      return PullDownButton(
        buttonBuilder:
            (BuildContext context, Future<void> Function() showMenu) {
          return _hoverAction(
            context: context,
            toolTip: translate('More'),
            child: SvgPicture.asset(
              "assets/chevron_up_chevron_down.svg",
              width: 18,
              height: 18,
              colorFilter: svgColor(textColor),
            ),
            onTap: showMenu,
          );
        },
        routeTheme: PullDownMenuRouteTheme(
            width: menus.length * (otherActionWidth + padding * 2) * 1.0),
        itemBuilder: (context) => [
          PullDownMenuEntryImpl(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: menus
                  .map((e) =>
                      Material(child: e.paddingSymmetric(horizontal: padding)))
                  .toList(),
            ),
          )
        ],
      );
    }

    List<Widget> actions = [
      const PeerSearchBar(),
    ];
    final List<Widget> dynamicActions = [
      if (model.currentTabCachedPeers.isNotEmpty) _createMultiSelection(),
      if (model.currentTab != PeerTabIndex.recent.index)
        const PeerSortDropdown(),
    ];
    final rightWidth = availableWidth -
        searchWidth -
        (actions.length == 2 ? otherActionWidth : 0);
    final availablePositions = rightWidth ~/ otherActionWidth;

    if (availablePositions < dynamicActions.length &&
        dynamicActions.length > 1) {
      if (availablePositions < 2) {
        actions.addAll([
          dropDown(dynamicActions),
        ]);
      } else {
        actions.addAll([
          ...dynamicActions.sublist(0, availablePositions - 1),
          dropDown(dynamicActions.sublist(availablePositions - 1)),
        ]);
      }
    } else {
      actions.addAll(dynamicActions);
    }
    return actions;
  }
}

class _DesktopPeerSearchField extends StatefulWidget {
  final bool expand;

  const _DesktopPeerSearchField({this.expand = false});

  @override
  State<_DesktopPeerSearchField> createState() =>
      _DesktopPeerSearchFieldState();
}

class _DesktopPeerSearchFieldState extends State<_DesktopPeerSearchField> {
  final FocusNode _focusNode = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (mounted) {
      setState(() {
        _focused = _focusNode.hasFocus;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final borderColor =
        isDark ? const Color(0xFF374258) : const Color(0xFFCBD5E1);
    final fillColor = _focused
        ? theme.cardColor
        : (isDark ? const Color(0xFF11151D) : const Color(0xFFFFFFFF));

    final baseBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: BorderSide(color: borderColor, width: 1),
    );
    final focusedBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: BorderSide(color: primary, width: 1.5),
    );

    return SizedBox(
      width: widget.expand ? null : 184,
      height: 31,
      child: Obx(() {
        final hasText = peerSearchText.value.isNotEmpty;
        return TextField(
          controller: peerSearchTextController,
          focusNode: _focusNode,
          onChanged: (searchText) {
            peerSearchText.value = searchText;
          },
          textAlignVertical: TextAlignVertical.center,
          maxLines: 1,
          style: const TextStyle(fontSize: 12.5),
          decoration: InputDecoration(
            filled: true,
            fillColor: fillColor,
            isDense: true,
            hintText: translate('Search devices...'),
            hintStyle: TextStyle(fontSize: 12.5, color: theme.hintColor),
            contentPadding: const EdgeInsets.symmetric(vertical: 7),
            prefixIcon: Icon(
              Icons.search_rounded,
              size: 15,
              color: theme.hintColor,
            ),
            prefixIconConstraints: const BoxConstraints(
              minWidth: 28,
              minHeight: 31,
            ),
            suffixIcon: hasText
                ? InkWell(
                    onTap: () {
                      peerSearchTextController.clear();
                      peerSearchText.value = '';
                    },
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: theme.hintColor,
                    ),
                  )
                : null,
            suffixIconConstraints: const BoxConstraints(
              minWidth: 26,
              minHeight: 31,
            ),
            border: baseBorder,
            enabledBorder: baseBorder,
            focusedBorder: focusedBorder,
          ),
        ).workaroundFreezeLinuxMint();
      }),
    );
  }
}

class PeerSearchBar extends StatefulWidget {
  const PeerSearchBar({Key? key}) : super(key: key);

  @override
  State<StatefulWidget> createState() => _PeerSearchBarState();
}

class _PeerSearchBarState extends State<PeerSearchBar> {
  var drawer = false;
  final FocusNode _focusNode = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (!mounted) return;
    setState(() {
      _focused = _focusNode.hasFocus;
    });
    if (_focusNode.hasFocus) {
      peerSearchTextController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: peerSearchTextController.value.text.length);
    }
  }

  @override
  Widget build(BuildContext context) {
    return drawer
        ? _buildSearchBar()
        : _hoverAction(
            context: context,
            toolTip: translate('Search'),
            padding: const EdgeInsets.only(right: 2),
            onTap: () {
              setState(() {
                drawer = true;
              });
            },
            child: Icon(
              Icons.search_rounded,
              color: Theme.of(context).hintColor,
            ));
  }

  Widget _buildSearchBar() {
    return Obx(() => Container(
          width: stateGlobal.isPortrait.isTrue ? 120 : 140,
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.background,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Icon(
                      Icons.search_rounded,
                      color: Theme.of(context).hintColor,
                    ).marginSymmetric(horizontal: 4),
                    Expanded(
                      child: TextField(
                        autofocus: true,
                        controller: peerSearchTextController,
                        onChanged: (searchText) {
                          peerSearchText.value = searchText;
                        },
                        focusNode: _focusNode,
                        textAlign: TextAlign.start,
                        maxLines: 1,
                        cursorColor: Theme.of(context)
                            .textTheme
                            .titleLarge
                            ?.color
                            ?.withOpacity(0.5),
                        cursorHeight: 18,
                        cursorWidth: 1,
                        style: const TextStyle(fontSize: 14),
                        decoration: InputDecoration(
                          contentPadding:
                              const EdgeInsets.symmetric(vertical: 6),
                          hintText:
                              _focused ? null : translate("Search ID"),
                          hintStyle: TextStyle(
                              fontSize: 14, color: Theme.of(context).hintColor),
                          border: InputBorder.none,
                          isDense: true,
                        ),
                      ).workaroundFreezeLinuxMint(),
                    ),
                    IconButton(
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 2),
                      onPressed: () {
                        setState(() {
                          peerSearchTextController.clear();
                          peerSearchText.value = "";
                          drawer = false;
                        });
                      },
                      icon: Tooltip(
                          message: translate('Close'),
                          child: Icon(
                            Icons.close,
                            color: Theme.of(context).hintColor,
                          )),
                    ),
                  ],
                ),
              )
            ],
          ),
        ));
  }
}

class PeerViewDropdown extends StatefulWidget {
  const PeerViewDropdown({super.key});

  @override
  State<PeerViewDropdown> createState() => _PeerViewDropdownState();
}

class _PeerViewDropdownState extends State<PeerViewDropdown> {
  @override
  Widget build(BuildContext context) {
    final List<PeerUiType> types = [
      PeerUiType.grid,
      PeerUiType.tile,
      PeerUiType.list
    ];
    final style = TextStyle(
        color: Theme.of(context).textTheme.titleLarge?.color,
        fontSize: MenuConfig.fontSize,
        fontWeight: FontWeight.normal);
    List<PopupMenuEntry> items = List.empty(growable: true);
    items.add(PopupMenuItem(
        height: 36,
        enabled: false,
        child: Text(translate("Change view"), style: style)));
    for (var e in PeerUiType.values) {
      items.add(PopupMenuItem(
          height: 36,
          child: Obx(() => Center(
                child: SizedBox(
                  height: 36,
                  child: getRadio<PeerUiType>(
                      Tooltip(
                          message: translate(types.indexOf(e) == 0
                              ? 'Big tiles'
                              : types.indexOf(e) == 1
                                  ? 'Small tiles'
                                  : 'List'),
                          child: Icon(
                            e == PeerUiType.grid
                                ? Icons.grid_view_rounded
                                : e == PeerUiType.list
                                    ? Icons.view_list_rounded
                                    : Icons.view_agenda_rounded,
                            size: 18,
                          )),
                      e,
                      peerCardUiType.value,
                      dense: true,
                      isOptionFixed(kOptionPeerCardUiType)
                          ? null
                          : (PeerUiType? v) async {
                              if (v != null) {
                                peerCardUiType.value = v;
                                setState(() {});
                                await bind.setLocalFlutterOption(
                                  k: kOptionPeerCardUiType,
                                  v: peerCardUiType.value.index.toString(),
                                );
                                if (Navigator.canPop(context)) {
                                  Navigator.pop(context);
                                }
                              }
                            }),
                ),
              ))));
    }

    var menuPos = RelativeRect.fromLTRB(0, 0, 0, 0);
    return _hoverAction(
        context: context,
        toolTip: translate('Change view'),
        child: Icon(
          peerCardUiType.value == PeerUiType.grid
              ? Icons.grid_view_rounded
              : peerCardUiType.value == PeerUiType.list
                  ? Icons.view_list_rounded
                  : Icons.view_agenda_rounded,
          size: 18,
        ),
        onTapDown: (details) {
          final x = details.globalPosition.dx;
          final y = details.globalPosition.dy;
          menuPos = RelativeRect.fromLTRB(x, y, x, y);
        },
        onTap: () => showMenu(
              context: context,
              position: menuPos,
              items: items,
              elevation: 8,
            ));
  }
}

class PeerSortDropdown extends StatefulWidget {
  const PeerSortDropdown({super.key});

  @override
  State<PeerSortDropdown> createState() => _PeerSortDropdownState();
}

class _PeerSortDropdownState extends State<PeerSortDropdown> {
  _PeerSortDropdownState() {
    if (!PeerSortType.values.contains(peerSort.value)) {
      _loadLocalOptions();
    }
  }

  void _loadLocalOptions() {
    peerSort.value = PeerSortType.remoteId;
    bind.setLocalFlutterOption(
      k: kOptionPeerSorting,
      v: peerSort.value,
    );
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
        color: Theme.of(context).textTheme.titleLarge?.color,
        fontSize: MenuConfig.fontSize,
        fontWeight: FontWeight.normal);
    List<PopupMenuEntry> items = List.empty(growable: true);
    items.add(PopupMenuItem(
        height: 36,
        enabled: false,
        child: Text(translate("Sort by"), style: style)));
    for (var e in PeerSortType.values) {
      items.add(PopupMenuItem(
          height: 36,
          child: Obx(() => Center(
                child: SizedBox(
                  height: 36,
                  child: getRadio(
                      Text(translate(e), style: style), e, peerSort.value,
                      dense: true, (String? v) async {
                    if (v != null) {
                      peerSort.value = v;
                      await bind.setLocalFlutterOption(
                        k: kOptionPeerSorting,
                        v: peerSort.value,
                      );
                    }
                  }),
                ),
              ))));
    }

    var menuPos = RelativeRect.fromLTRB(0, 0, 0, 0);
    return _hoverAction(
      context: context,
      toolTip: translate('Sort by'),
      child: Icon(
        Icons.sort_rounded,
        size: 18,
      ),
      onTapDown: (details) {
        final x = details.globalPosition.dx;
        final y = details.globalPosition.dy;
        menuPos = RelativeRect.fromLTRB(x, y, x, y);
      },
      onTap: () => showMenu(
        context: context,
        position: menuPos,
        items: items,
        elevation: 8,
      ),
    );
  }
}

class RefreshWidget extends StatefulWidget {
  final VoidCallback onPressed;
  final Widget child;
  final RxBool? spinning;
  const RefreshWidget(
      {super.key, required this.onPressed, required this.child, this.spinning});

  @override
  State<RefreshWidget> createState() => RefreshWidgetState();
}

class RefreshWidgetState extends State<RefreshWidget> {
  double turns = 0.0;
  bool hover = false;

  @override
  void initState() {
    super.initState();
    widget.spinning?.listen((v) {
      if (v && mounted) {
        setState(() {
          turns += 1;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final deco = BoxDecoration(
      color: Theme.of(context).colorScheme.background,
      borderRadius: BorderRadius.circular(6),
    );
    return AnimatedRotation(
        turns: turns,
        duration: const Duration(milliseconds: 200),
        onEnd: () {
          if (widget.spinning?.value == true && mounted) {
            setState(() => turns += 1.0);
          }
        },
        child: Container(
          padding: EdgeInsets.all(4.0),
          margin: EdgeInsets.symmetric(horizontal: 1),
          decoration: hover ? deco : null,
          child: InkWell(
              onTap: () {
                if (mounted) setState(() => turns += 1.0);
                widget.onPressed();
              },
              onHover: (value) {
                if (mounted) {
                  setState(() {
                    hover = value;
                  });
                }
              },
              child: widget.child),
        ));
  }
}

Widget _hoverAction(
    {required BuildContext context,
    required Widget child,
    required Function() onTap,
    required String toolTip,
    GestureTapDownCallback? onTapDown,
    RxBool? hoverableWhenfalse,
    EdgeInsetsGeometry padding = const EdgeInsets.all(4.0)}) {
  final hover = false.obs;
  final deco = BoxDecoration(
    color: Theme.of(context).colorScheme.background,
    borderRadius: BorderRadius.circular(6),
  );
  return Tooltip(
    message: toolTip,
    child: Obx(
      () => Container(
          margin: EdgeInsets.symmetric(horizontal: 1),
          decoration:
              (hover.value || hoverableWhenfalse?.value == false) ? deco : null,
          child: InkWell(
              onHover: (value) => hover.value = value,
              onTap: onTap,
              onTapDown: onTapDown,
              child: Container(padding: padding, child: child))),
    ),
  );
}

class _ScanLanButton extends StatefulWidget {
  final bool discovering;
  final String label;
  final bool iconOnly;
  final VoidCallback onTap;

  const _ScanLanButton({
    required this.discovering,
    required this.label,
    this.iconOnly = false,
    required this.onTap,
  });

  @override
  State<_ScanLanButton> createState() => _ScanLanButtonState();
}

class _ScanLanButtonState extends State<_ScanLanButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeHover = _hover && !widget.discovering;
    final Color bg;
    final Color border;
    final Color fg;
    final Color iconColor;

    if (isDark) {
      bg = activeHover ? const Color(0xFF283244) : const Color(0xFF1E2533);
      border =
          activeHover ? const Color(0xFF3E4C66) : const Color(0xFF2E384D);
      fg = activeHover ? Colors.white : const Color(0xFFCBD5E1);
      iconColor =
          activeHover ? const Color(0xFF60A5FA) : const Color(0xFF94A3B8);
    } else {
      bg = activeHover ? const Color(0xFFEEF2F7) : Colors.white;
      border =
          activeHover ? const Color(0xFFCBD5E1) : const Color(0xFFE2E8F0);
      fg = activeHover ? const Color(0xFF0F172A) : const Color(0xFF334155);
      iconColor =
          activeHover ? const Color(0xFF1D4ED8) : const Color(0xFF475569);
    }

    final iconWidget = widget.discovering
        ? const SizedBox.square(
            dimension: 12,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Icon(
            Icons.refresh_rounded,
            size: 13.5,
            color: iconColor,
          );

    final button = MouseRegion(
      cursor: widget.discovering
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      onEnter: (_) {
        if (!_hover) {
          setState(() => _hover = true);
        }
      },
      onExit: (_) {
        if (_hover) {
          setState(() => _hover = false);
        }
      },
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          hoverColor: Colors.transparent,
          highlightColor: Colors.transparent,
          splashColor: Colors.transparent,
          onTap: widget.discovering ? null : widget.onTap,
          child: SizedBox(
            width: widget.iconOnly ? 26 : null,
            height: 26,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: widget.iconOnly
                  ? EdgeInsets.zero
                  : const EdgeInsets.symmetric(horizontal: 9),
              alignment: widget.iconOnly ? Alignment.center : null,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: border, width: 1),
              ),
              child: widget.iconOnly
                  ? iconWidget
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        iconWidget,
                        const SizedBox(width: 5),
                        Text(
                          widget.label,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color:
                                widget.discovering ? fg.withOpacity(0.6) : fg,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );

    if (widget.iconOnly) {
      return Tooltip(
        message: widget.label,
        child: button,
      );
    }
    return button;
  }
}

class PullDownMenuEntryImpl extends StatelessWidget
    implements PullDownMenuEntry {
  final Widget child;
  const PullDownMenuEntryImpl({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return child;
  }
}
