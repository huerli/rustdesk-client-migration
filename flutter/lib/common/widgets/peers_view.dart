import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/ab_model.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../models/account_devices.dart';
import '../../models/peer_model.dart';
import '../../models/platform_model.dart';
import 'client_palette.dart';
import 'peer_card.dart';

typedef PeerFilter = bool Function(Peer peer);
typedef PeerCardBuilder = Widget Function(Peer peer);

/// Build the predicate once per query, including IDs pasted with spacing.
PeerFilter peerSearchFilter(String text, {bool includeNotes = true}) {
  final query = text.trim().toLowerCase();
  if (query.isEmpty) return (_) => true;
  final whitespace = RegExp(r'\s');
  final compact = query.replaceAll(whitespace, '');
  bool matches(String value) => value.toLowerCase().contains(query);
  return (peer) =>
      peer.id.replaceAll(whitespace, '').toLowerCase().contains(compact) ||
      matches(peer.hostname) ||
      matches(peer.username) ||
      matches(peer.alias) ||
      matches(peer.ipAddresses) ||
      (includeNotes && matches(peer.note)) ||
      (peer is AccountPeer && matches("@${peer.owner}")) ||
      peer.tags.whereType<String>().any(matches);
}

class PeerSortType {
  static const String remoteId = 'Remote ID';
  static const String remoteHost = 'Remote Host';
  static const String username = 'Username';
  static const String status = 'Status';

  static List<String> values = [
    PeerSortType.remoteId,
    PeerSortType.remoteHost,
    PeerSortType.username,
    PeerSortType.status
  ];
}

class LoadEvent {
  static const String recent = 'load_recent_peers';
  static const String favorite = 'load_fav_peers';
  static const String lan = 'load_lan_peers';
  static const String addressBook = 'load_address_book_peers';
  static const String group = 'load_group_peers';
}

class PeersModelName {
  static const String recent = 'recent peer';
  static const String favorite = 'fav peer';
  static const String lan = 'discovered peer';
  static const String addressBook = 'address book peer';
  static const String group = 'group peer';
}

/// for peer search text, global obs value
final peerSearchText = "".obs;

Future<void> refreshLanPeers() =>
    bind.mainSetCommon(key: 'refresh-lan-peers', value: '');

/// for peer sort, global obs value
RxString? _peerSort;
RxString get peerSort {
  _peerSort ??= bind.getLocalFlutterOption(k: kOptionPeerSorting).obs;
  return _peerSort!;
}

final peerSearchTextController =
    TextEditingController(text: peerSearchText.value);

class _PeersView extends StatefulWidget {
  final Peers peers;
  final PeerFilter? peerFilter;
  final PeerCardBuilder peerCardBuilder;
  final PeerTabIndex peerTabIndex;

  const _PeersView(
      {required this.peers,
      required this.peerCardBuilder,
      required this.peerTabIndex,
      this.peerFilter,
      Key? key})
      : super(key: key);

  @override
  _PeersViewState createState() => _PeersViewState();
}

/// State for the peer widget.
class _PeersViewState extends State<_PeersView>
    with WindowListener, WidgetsBindingObserver {
  static const int _maxQueryCount = 3;
  static const _emptyMessages = {
    LoadEvent.recent: 'No recent connections',
    LoadEvent.favorite: 'No favorites yet',
    LoadEvent.lan: 'No devices found on this LAN',
    LoadEvent.addressBook: 'empty_address_book_tip',
  };
  final space = (isDesktop || isWebDesktop) ? 12.0 : 8.0;
  final _curPeers = <String>{};
  var _lastChangeTime = DateTime.now();
  var _lastQueryPeers = <String>{};
  var _lastQueryTime = DateTime.now();
  var _lastWindowRestoreTime = DateTime.now();
  var _queryCount = 0;
  Timer? _onlineTimer;
  bool _loadPending = true;
  bool _isActive = true;

  final _scrollController = ScrollController();

  bool get _desktopLan => isDesktop && widget.peerTabIndex == PeerTabIndex.lan;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    WidgetsBinding.instance.addObserver(this);
    widget.peers.addListener(_onPeersChanged);
    if (_desktopLan) {
      // LAN availability is determined by peer replies, not the ID server.
      bind.mainDiscover();
    } else {
      _startCheckOnlines();
    }
  }

  // Refresh visible IDs once per load, even when the same IDs were loaded
  // again. Sorting or rebuilding a card is not a fresh model load.
  void _onPeersChanged() {
    if (widget.peers.event == UpdateEvent.load) _loadPending = true;
  }

  @override
  void didUpdateWidget(_PeersView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.peers == oldWidget.peers) return;
    oldWidget.peers.removeListener(_onPeersChanged);
    widget.peers.addListener(_onPeersChanged);
    _curPeers.clear();
    _loadPending = true;
  }

  @override
  void dispose() {
    widget.peers.removeListener(_onPeersChanged);
    windowManager.removeListener(this);
    WidgetsBinding.instance.removeObserver(this);
    _onlineTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void onWindowFocus() {
    _queryCount = 0;
    _isActive = true;
  }

  @override
  void onWindowBlur() {
    // We need this comparison because window restore (on Windows) also triggers `onWindowBlur()`.
    // Maybe it's a bug of the window manager, but the source code seems to be correct.
    //
    // Although `onWindowRestore()` is called after `onWindowBlur()` in my test,
    // we need the following comparison to ensure that `_isActive` is true in the end.
    if (isWindows &&
        DateTime.now().difference(_lastWindowRestoreTime) <
            const Duration(milliseconds: 300)) {
      return;
    }
    _queryCount = _maxQueryCount;
    _isActive = false;
  }

  @override
  void onWindowRestore() {
    // Window restore (on MacOS and Linux) also triggers `onWindowFocus()`.
    // But on Windows, it triggers `onWindowBlur()`, maybe it's a bug of the window manager.
    if (!isWindows) return;
    _queryCount = 0;
    _isActive = true;
    _lastWindowRestoreTime = DateTime.now();
  }

  @override
  void onWindowMinimize() {
    // Window minimize also triggers `onWindowBlur()`.
  }

  // This function is required for mobile.
  // `onWindowFocus` works fine for desktop.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (isDesktop || isWebDesktop) return;
    if (state == AppLifecycleState.resumed) {
      _isActive = true;
      _queryCount = 0;
    } else if (state == AppLifecycleState.inactive) {
      _isActive = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // We should avoid too many rebuilds. MacOS(m1, 14.6.1) on Flutter 3.19.6.
    // Continuous rebuilds of `ChangeNotifierProvider` will cause memory leak.
    // Simple demo can reproduce this issue.
    return ChangeNotifierProvider<Peers>.value(
      value: widget.peers,
      child: Consumer<Peers>(builder: (context, peers, child) {
        if (peers.peers.isEmpty) {
          _curPeers.clear();
          gFFI.peerTabModel.setCurrentTabCachedPeers([]);
          return _emptyList(peers);
        } else {
          return _buildPeersView(peers);
        }
      }),
    );
  }

  Widget _emptyList(Peers model, {bool filtering = false}) {
    final p = ClientPalette.of(context);
    final icon = filtering
        ? Icons.search_off_rounded
        : switch (model.loadEvent) {
            LoadEvent.recent => Icons.history_rounded,
            LoadEvent.favorite => Icons.star_border_rounded,
            LoadEvent.lan => Icons.wifi_tethering_rounded,
            _ => Icons.devices_rounded,
          };
    final searching = _desktopLan && model.discovering;
    final label = filtering
        ? 'No matching devices'
        : searching
            ? 'Searching for LAN devices...'
            : _emptyMessages[model.loadEvent] ?? 'Empty';
    return Center(
        child: SingleChildScrollView(
            padding: const EdgeInsets.all(14),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, color: p.muted, size: 36),
              const SizedBox(height: 10),
              Text(translate(label),
                  style: TextStyle(color: p.label, fontSize: 13),
                  textAlign: TextAlign.center),
              if (_desktopLan && !filtering) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                    onPressed: searching ? null : refreshLanPeers,
                    icon: searching
                        ? const SizedBox.square(
                            dimension: 13,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.refresh_rounded, size: 16),
                    label: Text(translate('Scan LAN'))),
              ]
            ])));
  }

  onVisibilityChanged(VisibilityInfo info) {
    if (!mounted) return;
    final peerId = _peerId((info.key as ValueKey).value);
    if (info.visibleFraction > 0.00001) {
      _curPeers.add(peerId);
    } else {
      _curPeers.remove(peerId);
    }
    _lastChangeTime = DateTime.now();
  }

  String _cardId(String id) => widget.peers.name + id;
  String _peerId(String cardId) => cardId.replaceAll(widget.peers.name, '');

  Widget _buildPeersView(Peers model) {
    return Obx(() {
      var peers = _matchPeers(
          peerSearchText.value, peerSort.value, model.peers.toList());
      if (peers.length > 1000) peers = peers.sublist(0, 1000);
      gFFI.peerTabModel.setCurrentTabCachedPeers(peers);
      if (peers.isEmpty) {
        _curPeers.clear();
        return _emptyList(model, filtering: true);
      }
      Widget buildOnePeer(Peer peer, bool isPortrait, PeerUiType uiType) {
        final visibilityChild = VisibilityDetector(
          key: ValueKey(_cardId(peer.id)),
          onVisibilityChanged: onVisibilityChanged,
          child: widget.peerCardBuilder(peer),
        );
        // `Provider.of<PeerTabModel>(context)` will causes infinete loop.
        // Because `gFFI.peerTabModel.setCurrentTabCachedPeers(peers)` will trigger `notifyListeners()`.
        //
        // No need to listen the currentTab change event.
        // Because the currentTab change event will trigger the peers change event,
        // and the peers change event will trigger _buildPeersView().
        if (isPortrait) {
          return Container(child: visibilityChild);
        }
        if (uiType == PeerUiType.list) {
          return SizedBox(
              height: peerCardHeight(context, uiType), child: visibilityChild);
        }
        return visibilityChild;
      }

      // We should avoid too many rebuilds. Win10(Some machines) on Flutter 3.19.6.
      // Continuous rebuilds of `ListView.builder` will cause memory leak.
      // Simple demo can reproduce this issue.
      final Widget child = Obx(() {
        final uiType = peerCardUiType.value;
        if (stateGlobal.isPortrait.isTrue || isAndroid) {
          return ListView.builder(
            itemCount: peers.length,
            itemBuilder: (BuildContext context, int index) {
              if (isAndroid) {
                return buildOnePeer(peers[index], true, uiType);
              }
              return buildOnePeer(peers[index], true, uiType).marginOnly(
                  top: index == 0 ? 0 : space / 2, bottom: space / 2);
            },
          );
        }
        return LayoutBuilder(
          builder: (context, constraints) {
            final hPad = constraints.maxWidth < 500 ? 12.0 : 16.0;
            final rightPad = hPad + 4.0;
            final viewPadding = EdgeInsets.fromLTRB(hPad, 2, rightPad, 14);
            if (uiType == PeerUiType.list) {
              return ListView.builder(
                controller: _scrollController,
                padding: viewPadding,
                itemCount: peers.length,
                itemBuilder: (BuildContext context, int index) {
                  return Padding(
                    padding: EdgeInsets.only(
                      top: index == 0 ? 0 : 4,
                      bottom: 4,
                    ),
                    child: buildOnePeer(peers[index], false, uiType),
                  );
                },
              );
            }
            const double spacing = 10.0;
            const double minCardWidth = peerCardMinWidth;
            final cardHeight = peerCardHeight(context, uiType);
            final maxWidth =
                math.max(120.0, constraints.maxWidth - hPad - rightPad);
            final cols = math.max(
              1,
              ((maxWidth + spacing) / (minCardWidth + spacing)).floor(),
            );
            return GridView.builder(
              controller: _scrollController,
              padding: viewPadding,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                mainAxisSpacing: spacing,
                crossAxisSpacing: spacing,
                mainAxisExtent: cardHeight,
              ),
              itemCount: peers.length,
              itemBuilder: (BuildContext context, int index) {
                return buildOnePeer(peers[index], false, uiType);
              },
            );
          },
        );
      });

      return child;
    });
  }

  bool get _canQuery =>
      mounted &&
      _isActive &&
      !(isWeb && !(stateGlobal.isWebVisible && stateGlobal.isInMainPage)) &&
      !((isAndroid || isIOS) && !stateGlobal.isInMainPage);

  Future<void> _startCheckOnlines() async {
    final usingPublicServer = await bind.mainIsUsingPublicServer();
    if (!mounted) return;
    final interval = Duration(seconds: usingPublicServer ? 20 : 6);
    _onlineTimer?.cancel();
    _onlineTimer = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (!_canQuery) return;
      final now = DateTime.now();
      if (_loadPending && _curPeers.isNotEmpty) {
        _loadPending = false;
        _queryOnlines(true);
      } else if (!setEquals(_curPeers, _lastQueryPeers)) {
        if (now.difference(_lastChangeTime) > const Duration(seconds: 1)) {
          _queryOnlines(false);
        }
      } else if (_curPeers.isNotEmpty &&
          (_queryCount < _maxQueryCount || !usingPublicServer) &&
          now.difference(_lastQueryTime) >= interval) {
        bind.queryOnlines(ids: _curPeers.toList(growable: false));
        _lastQueryTime = now;
        _queryCount++;
      }
    });
  }

  void _queryOnlines(bool isLoadEvent) {
    if (!_canQuery) return;
    if (_curPeers.isNotEmpty) {
      bind.queryOnlines(ids: _curPeers.toList(growable: false));
      _queryCount = 0;
    }
    _lastQueryPeers = {..._curPeers};
    _lastQueryTime = DateTime.now();
    if (isLoadEvent) _lastChangeTime = _lastQueryTime;
  }

  List<Peer> _matchPeers(String searchText, String sortedBy, List<Peer> peers) {
    if (_desktopLan) {
      if (sortedBy == PeerSortType.status) sortedBy = PeerSortType.remoteId;
    }
    if (widget.peerFilter != null) {
      peers = peers.where((peer) => widget.peerFilter!(peer)).toList();
    }

    // fallback to id sorting
    if (!PeerSortType.values.contains(sortedBy)) {
      sortedBy = PeerSortType.remoteId;
      bind.setLocalFlutterOption(
        k: kOptionPeerSorting,
        v: sortedBy,
      );
    }

    if (widget.peers.loadEvent != LoadEvent.recent) {
      switch (sortedBy) {
        case PeerSortType.remoteId:
          peers.sort((p1, p2) => p1.getId().compareTo(p2.getId()));
          break;
        case PeerSortType.remoteHost:
          peers.sort((p1, p2) =>
              p1.hostname.toLowerCase().compareTo(p2.hostname.toLowerCase()));
          break;
        case PeerSortType.username:
          peers.sort((p1, p2) =>
              p1.username.toLowerCase().compareTo(p2.username.toLowerCase()));
          break;
        case PeerSortType.status:
          peers.sort((p1, p2) => p1.online == p2.online
              ? 0
              : p1.online
                  ? -1
                  : 1);
          break;
      }
    }

    if (_desktopLan) {
      peers = [
        ...peers.where((peer) => peer.online),
        ...peers.where((peer) => !peer.online),
      ];
    }

    if (searchText.trim().isEmpty) return peers;
    final filter = peerSearchFilter(searchText,
        includeNotes: peerTabShowNote(widget.peerTabIndex));
    return peers.where(filter).toList();
  }
}

abstract class BasePeersView extends StatelessWidget {
  final PeerTabIndex peerTabIndex;
  final PeerFilter? peerFilter;
  final PeerCardBuilder peerCardBuilder;

  const BasePeersView({
    Key? key,
    required this.peerTabIndex,
    this.peerFilter,
    required this.peerCardBuilder,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    Peers peers;
    switch (peerTabIndex) {
      case PeerTabIndex.recent:
        peers = gFFI.recentPeersModel;
        break;
      case PeerTabIndex.fav:
        peers = gFFI.favoritePeersModel;
        break;
      case PeerTabIndex.lan:
        peers = gFFI.lanPeersModel;
        break;
      case PeerTabIndex.ab:
        peers = gFFI.abModel.peersModel;
        break;
      case PeerTabIndex.group:
        peers = gFFI.groupModel.peersModel;
        break;
    }
    return _PeersView(
        peers: peers,
        peerFilter: peerFilter,
        peerCardBuilder: peerCardBuilder,
        peerTabIndex: peerTabIndex);
  }
}

class RecentPeersView extends BasePeersView {
  RecentPeersView(
      {Key? key, EdgeInsets? menuPadding, ScrollController? scrollController})
      : super(
          key: key,
          peerTabIndex: PeerTabIndex.recent,
          peerCardBuilder: (Peer peer) => RecentPeerCard(
            peer: peer,
            menuPadding: menuPadding,
          ),
        );

  @override
  Widget build(BuildContext context) {
    final widget = super.build(context);
    bind.mainLoadRecentPeers();
    return widget;
  }
}

class FavoritePeersView extends BasePeersView {
  FavoritePeersView(
      {Key? key, EdgeInsets? menuPadding, ScrollController? scrollController})
      : super(
          key: key,
          peerTabIndex: PeerTabIndex.fav,
          peerCardBuilder: (Peer peer) => FavoritePeerCard(
            peer: peer,
            menuPadding: menuPadding,
          ),
        );

  @override
  Widget build(BuildContext context) {
    final widget = super.build(context);
    bind.mainLoadFavPeers();
    return widget;
  }
}

class DiscoveredPeersView extends BasePeersView {
  DiscoveredPeersView(
      {Key? key, EdgeInsets? menuPadding, ScrollController? scrollController})
      : super(
          key: key,
          peerTabIndex: PeerTabIndex.lan,
          peerCardBuilder: (Peer peer) => DiscoveredPeerCard(
            peer: peer,
            menuPadding: menuPadding,
          ),
        );

  @override
  Widget build(BuildContext context) {
    final widget = super.build(context);
    if (!isDesktop) {
      bind.mainLoadLanPeers();
      bind.mainDiscover();
    }
    return widget;
  }
}

class AddressBookPeersView extends BasePeersView {
  AddressBookPeersView(
      {Key? key, EdgeInsets? menuPadding, ScrollController? scrollController})
      : super(
          key: key,
          peerTabIndex: PeerTabIndex.ab,
          peerFilter: (Peer peer) =>
              _hitTag(gFFI.abModel.selectedTags, peer.tags),
          peerCardBuilder: (Peer peer) => AddressBookPeerCard(
            peer: peer,
            menuPadding: menuPadding,
          ),
        );

  static bool _hitTag(List<dynamic> selectedTags, List<dynamic> idents) {
    if (selectedTags.isEmpty) {
      return true;
    }
    // The result of a no-tag union with normal tags, still allows normal tags to perform union or intersection operations.
    final selectedNormalTags =
        selectedTags.where((tag) => tag != kUntagged).toList();
    if (selectedTags.contains(kUntagged)) {
      if (idents.isEmpty) return true;
      if (selectedNormalTags.isEmpty) return false;
    }
    if (gFFI.abModel.filterByIntersection.value) {
      for (final tag in selectedNormalTags) {
        if (!idents.contains(tag)) {
          return false;
        }
      }
      return true;
    } else {
      for (final tag in selectedNormalTags) {
        if (idents.contains(tag)) {
          return true;
        }
      }
      return false;
    }
  }
}

class MyGroupPeerView extends BasePeersView {
  MyGroupPeerView(
      {Key? key, EdgeInsets? menuPadding, ScrollController? scrollController})
      : super(
          key: key,
          peerTabIndex: PeerTabIndex.group,
          peerFilter: filter,
          peerCardBuilder: (Peer peer) => MyGroupPeerCard(
            peer: peer,
            menuPadding: menuPadding,
          ),
        );

  static bool filter(Peer peer) {
    final model = gFFI.groupModel;
    if (model.searchAccessibleItemNameText.isNotEmpty) {
      final text = model.searchAccessibleItemNameText.value.toLowerCase();
      final searchPeersOfUser = model.users.any((user) =>
          user.name == peer.loginName &&
          (user.name.toLowerCase().contains(text) ||
              user.displayNameOrName.toLowerCase().contains(text)));
      final searchPeersOfDeviceGroup =
          peer.device_group_name.toLowerCase().contains(text) &&
              model.deviceGroups.any((g) => g.name == peer.device_group_name);
      if (!searchPeersOfUser && !searchPeersOfDeviceGroup) {
        return false;
      }
    }
    if (model.selectedAccessibleItemName.isNotEmpty) {
      if (model.isSelectedDeviceGroup.value) {
        if (model.selectedAccessibleItemName.value != peer.device_group_name) {
          return false;
        }
      } else {
        if (model.selectedAccessibleItemName.value != peer.loginName) {
          return false;
        }
      }
    }
    return true;
  }
}
