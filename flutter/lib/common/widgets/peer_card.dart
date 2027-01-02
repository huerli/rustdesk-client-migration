import 'dart:math' as math;

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/client_palette.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../desktop/widgets/device_dialogs.dart';
import '../../desktop/widgets/remote_update_dialog.dart';
import '../../models/account_devices.dart';
import '../../models/peer_model.dart';
import '../../models/platform_model.dart';
import '../../desktop/widgets/material_mod_popup_menu.dart' as mod_menu;
import '../../desktop/widgets/popup_menu.dart';

typedef PopupMenuEntryBuilder = Future<List<mod_menu.PopupMenuEntry<String>>>
    Function(BuildContext);

enum PeerUiType { grid, tile, list }

final peerCardUiType = PeerUiType.grid.obs;

const peerCardMinWidth = 248.0;
double peerCardHeight(BuildContext context, PeerUiType type) {
  final text = MediaQuery.textScalerOf(context).scale(14);
  final extra = math.max(0.0, text - 14) * 2.6;
  if (isDesktop || isWebDesktop) {
    return (type == PeerUiType.grid ? 136.0 : 58.0) + extra;
  }
  return (type == PeerUiType.grid
          ? 150
          : type == PeerUiType.list
              ? 58
              : 60) +
      extra;
}

Widget buildResponsivePeerCollection({
  required List<Peer> peers,
  required PeerUiType uiType,
  required Widget Function(Peer) cardBuilder,
}) {
  const gap = 10.0;
  return LayoutBuilder(builder: (context, constraints) {
    final width = constraints.maxWidth;
    final cols = uiType == PeerUiType.list
        ? 1
        : math.max(1, ((width + gap) / (peerCardMinWidth + gap)).floor());
    final cell = ((width - gap * (cols - 1)) / cols).floorToDouble();
    final height = peerCardHeight(context, uiType);
    return Wrap(
        spacing: gap,
        runSpacing: uiType == PeerUiType.list ? 8 : gap,
        children: [
          for (final peer in peers)
            SizedBox(width: cell, height: height, child: cardBuilder(peer)),
        ]);
  });
}

/// Favorite IDs live in the native store. Share one read across the whole
/// collection, even when rows are recycled or the display mode changes.
class PeerFavorites extends ChangeNotifier {
  Set<String> _ids = {};
  int _revision = 0;
  bool _closed = false;
  static Future<void> _tail = Future.value();

  PeerFavorites() {
    gFFI.favoritePeersModel.addListener(_refresh);
    _refresh();
  }

  bool contains(String id) => _ids.contains(id);
  void _refresh() async {
    final revision = ++_revision;
    try {
      final ids = await bind.mainGetFav();
      if (_closed || revision != _revision) return;
      _ids = ids.toSet();
      notifyListeners();
    } catch (_) {
      // A native read can be interrupted while a window is closing.
    }
  }

  // Serialize changes to avoid losing a fast second tap on another device.
  static Future<bool> update(Iterable<String> ids, bool? selected) {
    final changes = ids.toList(growable: false);
    final result = _tail.then((_) async {
      final favorites = (await bind.mainGetFav()).toList();
      for (final id in changes) {
        if (selected ?? !favorites.contains(id)) {
          if (!favorites.contains(id) && !isLocalPeerId(id)) favorites.add(id);
        } else {
          favorites.remove(id);
        }
      }
      await bind.mainStoreFav(favs: favorites);
      await bind.mainLoadFavPeers();
      return true;
    }).catchError((Object e) {
      showToast(translate('Failed'));
      return false;
    });
    _tail = result.then<void>((_) {});
    return result;
  }

  @override
  void dispose() {
    _closed = true;
    gFFI.favoritePeersModel.removeListener(_refresh);
    super.dispose();
  }
}

bool? hideUsernameOnCard;

Peer peerWithLanStatus(Peer peer, Iterable<Peer> lanPeers) {
  final normId = peer.id.replaceAll(' ', '');
  final trimmedId = peer.id.trim();
  for (final lan in lanPeers) {
    if (!lan.online) continue;
    final lanNormId = lan.id.replaceAll(' ', '');
    final lanIps = lan.ipAddresses.isNotEmpty
        ? lan.ipAddresses
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    if (lanNormId == normId || lanIps.contains(trimmedId)) {
      final copy =
          peer is AccountPeer ? AccountPeer.copy(peer) : Peer.copy(peer);
      copy.online = true;
      if (lan.ipAddresses.isNotEmpty) {
        copy.ipAddresses = lan.ipAddresses;
      }
      return copy;
    }
  }
  return peer;
}

class _PeerCard extends StatefulWidget {
  final Peer peer;
  final PeerTabIndex tab;
  final Function(BuildContext, String) connect;
  final PopupMenuEntryBuilder popupMenuEntryBuilder;

  const _PeerCard(
      {required this.peer,
      required this.tab,
      required this.connect,
      required this.popupMenuEntryBuilder,
      Key? key})
      : super(key: key);

  @override
  _PeerCardState createState() => _PeerCardState();
}

/// State for the connection page.
class _PeerCardState extends State<_PeerCard>
    with AutomaticKeepAliveClientMixin {
  var _menuPos = RelativeRect.fill;
  final double _tileRadius = 5;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Obx(() => stateGlobal.isPortrait.isTrue || isAndroid
        ? _buildPortrait()
        : _buildLandscape());
  }

  Widget gestureDetector({required Widget child}) {
    final PeerTabModel peerTabModel = Provider.of(context);
    final peer = super.widget.peer;
    return Obx(() {
      final isSelf = isLocalPeerId(peer.id);
      return GestureDetector(
          // Web card actions have their own semantics; preserve pointer double-clicks.
          excludeFromSemantics: isWebDesktop,
          onSecondaryTapUp:
              peer is AccountPeer && !peerTabModel.multiSelectionMode
                  ? (details) {
                      final position = details.globalPosition;
                      _menuPos = RelativeRect.fromLTRB(
                          position.dx, position.dy, position.dx, position.dy);
                      _showPeerMenu(peer.id);
                    }
                  : null,
          onDoubleTap: (peerTabModel.multiSelectionMode || isSelf)
              ? null
              : () => widget.connect(context, _primaryConnectTarget(peer)),
          onTap: () {
            if (peerTabModel.multiSelectionMode) {
              peerTabModel.select(peer);
            } else {
              if (isMobile) {
                if (!isSelf) {
                  widget.connect(context, peer.id);
                }
              } else {
                peerTabModel.select(peer);
              }
            }
          },
          onLongPress: () => peerTabModel.select(peer),
          child: child);
    });
  }

  Widget _androidRow(Peer peer) {
    final p = ClientPalette.of(context);
    final active = peer.online;
    final status = active ? p.successFg : p.muted;
    final self = isLocalPeerId(peer.id);
    final name = _peerTitle(peer);
    final id = formatID(peer.id);
    final detail = _peerSubtitle(peer);
    final extra = [
      if (detail != id && detail != name) detail,
      if (peer.lanAddresses.isNotEmpty) peer.lanAddresses.first,
      if (_showNote(peer)) peer.note,
      if (peer.tags.isNotEmpty) peer.tags.join(' · '),
    ].where((s) => s.isNotEmpty).join(' · ');
    return gestureDetector(
      child: Container(
        constraints: const BoxConstraints(minHeight: 70),
        decoration:
            BoxDecoration(border: Border(bottom: BorderSide(color: p.border))),
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(children: [
          Stack(clipBehavior: Clip.none, children: [
            _buildPlatformAvatar(peer, size: 43, iconSize: 21),
            Positioned(
                bottom: -1,
                right: -1,
                child: Container(
                    width: 11,
                    height: 11,
                    decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: status,
                        border: Border.all(color: p.surface, width: 2)))),
          ]),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: p.title)),
              const SizedBox(height: 3),
              Text.rich(
                  TextSpan(children: [
                    if (name != id)
                      TextSpan(
                          text: '$id  ·  ',
                          style: TextStyle(color: p.label, fontFeatures: const [
                            FontFeature.tabularFigures()
                          ])),
                    TextSpan(
                        text: translate(self
                            ? 'This device'
                            : active
                                ? 'Online'
                                : 'Offline'),
                        style: TextStyle(color: status)),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12)),
              if (extra.isNotEmpty)
                Text(extra,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: p.muted)),
            ],
          )),
          checkBoxOrActionMorePortrait(peer),
        ]),
      ),
    );
  }

  Widget _buildPortrait() {
    if (isAndroid) return _androidRow(widget.peer);
    final peer = super.widget.peer;
    return Card(
        margin: const EdgeInsets.symmetric(horizontal: 2),
        child: gestureDetector(
          child: Container(
              padding: const EdgeInsets.only(left: 12, top: 8, bottom: 8),
              child: _buildPeerTile(context, peer)),
        ));
  }

  Widget _buildLandscape() {
    final peer = super.widget.peer;
    Widget buildCard(Peer displayPeer) =>
        Obx(() => peerCardUiType.value == PeerUiType.grid
            ? _buildPeerCard(context, displayPeer)
            : _buildDesktopTileOrList(context, displayPeer));
    final useLanStatus = isDesktop &&
        (widget.tab.index < PeerTabIndex.lan.index ||
            widget.tab == PeerTabIndex.group) &&
        Provider.of<PeerTabModel>(context).isEnabled[PeerTabIndex.lan.index];
    return MouseRegion(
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
      child: gestureDetector(
          child: useLanStatus
              ? ListenableBuilder(
                  listenable: gFFI.lanPeersModel,
                  builder: (context, _) => buildCard(
                      peerWithLanStatus(peer, gFFI.lanPeersModel.peers)),
                )
              : buildCard(peer)),
    );
  }

  bool _showNote(Peer peer) {
    return peerTabShowNote(widget.tab) && peer.note.isNotEmpty;
  }

  bool get _desktopLan => isDesktop && widget.tab == PeerTabIndex.lan;

  String _connectLabel(Peer peer) => translate(
      _desktopLan && peer.lanAddresses.isNotEmpty ? 'Direct connect' : 'Connect');

  String _primaryConnectTarget(Peer peer) {
    if (_desktopLan && peer.online && peer.lanAddresses.isNotEmpty) {
      return peer.lanAddresses.first;
    }
    return peer.id;
  }

  String _firstIp(Peer peer) {
    if (peer.ipAddresses.isEmpty) return '';
    for (final part in peer.ipAddresses.split(',')) {
      final trimmed = part.trim();
      if (trimmed.isNotEmpty) {
        return trimmed;
      }
    }
    return '';
  }

  Color _platformBadgeColor(String platform) {
    if (platform == kPeerPlatformWindows) {
      return const Color(0xFF2563EB);
    }
    if (platform == kPeerPlatformLinux) {
      return const Color(0xFF475569);
    }
    if (platform == kPeerPlatformMacOS) {
      return const Color(0xFF334155);
    }
    if (platform == kPeerPlatformAndroid) {
      return const Color(0xFF059669);
    }
    return const Color(0xFF64748B);
  }

  ({String? asset, Color bg, Color border, Color fg}) _platformAvatarStyle(
      String platform, bool isDark) {
    if (platform == kPeerPlatformWindows) {
      return (
        asset: 'win',
        bg: isDark ? const Color(0x293B82F6) : const Color(0xFFEFF6FF),
        border: isDark ? const Color(0x473B82F6) : const Color(0xFFDBEAFE),
        fg: isDark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB),
      );
    }
    if (platform == kPeerPlatformLinux) {
      return (
        asset: 'linux',
        bg: isDark ? const Color(0xFF222A38) : const Color(0xFFF1F5F9),
        border: isDark ? const Color(0xFF313C50) : const Color(0xFFE2E8F0),
        fg: isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155),
      );
    }
    if (platform == kPeerPlatformMacOS) {
      return (
        asset: 'mac',
        bg: isDark ? const Color(0xFF222A38) : const Color(0xFFF1F5F9),
        border: isDark ? const Color(0xFF313C50) : const Color(0xFFE2E8F0),
        fg: isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B),
      );
    }
    if (platform == kPeerPlatformAndroid) {
      return (
        asset: 'android',
        bg: isDark ? const Color(0x2610B981) : const Color(0xFFECFDF5),
        border: isDark ? const Color(0x4710B981) : const Color(0xFFD1FAE5),
        fg: isDark ? const Color(0xFF34D399) : const Color(0xFF059669),
      );
    }
    return (
      asset: null,
      bg: isDark ? const Color(0xFF222A38) : const Color(0xFFF1F5F9),
      border: isDark ? const Color(0xFF313C50) : const Color(0xFFE2E8F0),
      fg: isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
    );
  }

  Widget _buildPlatformAvatar(Peer peer,
      {double size = 36, double iconSize = 20}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final style = _platformAvatarStyle(peer.platform, isDark);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: style.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: style.border, width: 1),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          style.asset == null
              ? Icon(Icons.computer_rounded, size: iconSize, color: style.fg)
              : SvgPicture.asset(
                  'assets/${style.asset}.svg',
                  width: iconSize,
                  height: iconSize,
                  colorFilter: ColorFilter.mode(style.fg, BlendMode.srcIn),
                ),
          if (_shouldBuildPasswordIcon(peer))
            Positioned(
              top: isAndroid ? 1 : null,
              bottom: isAndroid ? null : 1,
              right: 1,
              child: Container(
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF0F172A) : Colors.white,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: style.border, width: 0.8),
                ),
                child: Icon(Icons.vpn_key_rounded, size: 8.5, color: style.fg),
              ),
            ),
        ],
      ),
    );
  }

  String _peerTitle(Peer peer) {
    if (peer.alias.isNotEmpty) return peer.alias;
    if (peer.hostname.isNotEmpty) return peer.hostname;
    return formatID(peer.id);
  }

  String _subtitleTooltip(Peer peer, String subtitle) =>
      peer is AccountPeer && !peer.mine
          ? '$subtitle · ${expiryLabel(peer.expires)}'
          : subtitle;

  String _peerSubtitle(Peer peer) {
    if (peer is AccountPeer && (!peer.mine || !peer.enabled)) {
      return [
        if (!peer.mine) '@${peer.owner} · ${scopeLabel(peer.scopes)}',
        if (!peer.enabled) '免密已关',
      ].join(' · ');
    }
    hideUsernameOnCard ??=
        bind.mainGetBuildinOption(key: kHideUsernameOnCard) == 'Y';
    final name = hideUsernameOnCard == true
        ? peer.hostname
        : '${peer.username}${peer.username.isNotEmpty && peer.hostname.isNotEmpty ? '@' : ''}${peer.hostname}';
    return name.isNotEmpty ? name : formatID(peer.id);
  }

  Widget _lanAddress(Peer peer, TextStyle? style) {
    final addresses = peer.lanAddresses;
    return Tooltip(
      message: addresses.join('\n'),
      child: Text(
        addresses.join(' · '),
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget makeChild(bool isPortrait, Peer peer) {
    final name = hideUsernameOnCard == true
        ? peer.hostname
        : '${peer.username}${peer.username.isNotEmpty && peer.hostname.isNotEmpty ? '@' : ''}${peer.hostname}';
    final greyStyle = TextStyle(
        fontSize: 11,
        color: Theme.of(context).textTheme.titleLarge?.color?.withOpacity(0.6));
    final showNote = _showNote(peer);

    return Row(
      mainAxisSize: MainAxisSize.max,
      children: [
        Container(
            decoration: BoxDecoration(
              color: _platformBadgeColor(peer.platform),
              borderRadius: isPortrait
                  ? BorderRadius.circular(_tileRadius)
                  : BorderRadius.only(
                      topLeft: Radius.circular(_tileRadius),
                      bottomLeft: Radius.circular(_tileRadius),
                    ),
            ),
            alignment: Alignment.center,
            width: isPortrait ? 50 : 42,
            height: isPortrait ? 50 : null,
            child: Stack(
              children: [
                getPlatformImage(peer.platform, size: isPortrait ? 30 : 24)
                    .paddingAll(6),
                if (_shouldBuildPasswordIcon(peer))
                  const Positioned(
                    top: 1,
                    left: 1,
                    child: Icon(Icons.key, size: 8, color: Colors.white),
                  ),
              ],
            )),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.background,
              borderRadius: BorderRadius.only(
                topRight: Radius.circular(_tileRadius),
                bottomRight: Radius.circular(_tileRadius),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      Row(children: [
                        getOnline(isPortrait ? 4 : 8, peer.online,
                            lan: _desktopLan),
                        Expanded(
                            child: Text(
                          peer.alias.isEmpty ? formatID(peer.id) : peer.alias,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall,
                        )),
                      ]).marginOnly(top: isPortrait ? 0 : 2),
                      Row(
                        children: [
                          Flexible(
                            child: Tooltip(
                              message: name,
                              waitDuration: const Duration(seconds: 1),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  name,
                                  style: isPortrait ? null : greyStyle,
                                  textAlign: TextAlign.start,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ),
                          if (_desktopLan && peer.lanAddresses.isNotEmpty)
                            Flexible(
                              child: _lanAddress(peer, greyStyle)
                                  .paddingOnly(left: 4),
                            ),
                          if (showNote)
                            Expanded(
                              child: Tooltip(
                                message: peer.note,
                                waitDuration: const Duration(seconds: 1),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    peer.note,
                                    style: isPortrait ? null : greyStyle,
                                    textAlign: TextAlign.start,
                                    overflow: TextOverflow.ellipsis,
                                  ).marginOnly(
                                      left: peerCardUiType.value ==
                                              PeerUiType.list
                                          ? 32
                                          : 4),
                                ),
                              ),
                            )
                        ],
                      ),
                    ],
                  ).marginOnly(top: 2),
                ),
                isPortrait
                    ? checkBoxOrActionMorePortrait(peer)
                    : checkBoxOrActionMoreLandscape(peer, isTile: true),
              ],
            ).paddingOnly(left: 10.0, top: 3.0),
          ),
        )
      ],
    );
  }

  Widget _buildPeerTile(BuildContext context, Peer peer) {
    hideUsernameOnCard ??=
        bind.mainGetBuildinOption(key: kHideUsernameOnCard) == 'Y';
    final colors = _frontN(peer.tags, 25)
        .map((e) => gFFI.abModel.getCurrentAbTagColor(e))
        .toList();
    return Tooltip(
      message: !(isDesktop || isWebDesktop)
          ? ''
          : peer.tags.isNotEmpty
              ? '${translate('Tags')}: ${peer.tags.join(', ')}'
              : '',
      child: Stack(children: [
        makeChild(true, peer),
        if (colors.isNotEmpty)
          Positioned(
            top: 2,
            right: 20,
            child: CustomPaint(
              painter: TagPainter(radius: 3, colors: colors),
            ),
          )
      ]),
    );
  }

  Widget _buildLanIpInline(Peer peer, String firstIp, bool isDark,
      {double fontSize = 11.5}) {
    final ipColor = peer.online
        ? (isDark ? const Color(0xFFE2E8F0) : const Color(0xFF1E293B))
        : (isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B));
    final pillBg =
        isDark ? const Color(0x2E2563EB) : const Color(0xFFEFF6FF);
    final pillFg =
        isDark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () {
          Clipboard.setData(ClipboardData(text: firstIp));
          showToast(translate('Copied'));
        },
        child: Tooltip(
          message: '${translate('Copy IP address')}: $firstIp',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (peer.online) ...[
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
                  decoration: BoxDecoration(
                    color: pillBg,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    'LAN',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: pillFg,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: Text(
                  firstIp,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: fontSize,
                    fontWeight: FontWeight.w600,
                    color: ipColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFileTransferIconButton(Peer peer, {double height = 28}) {
    return _PeerIconActionButton(
      tooltip: translate('Transfer file'),
      icon: Icons.folder_open_rounded,
      height: height,
      onTap: () => connectInPeerTab(
        context,
        peer,
        widget.tab,
        targetId: _primaryConnectTarget(peer),
        isFileTransfer: true,
      ),
    );
  }

  Widget _buildTerminalIconButton(Peer peer, {double height = 28}) {
    return _PeerIconActionButton(
      tooltip: translate('Terminal'),
      icon: Icons.terminal_rounded,
      height: height,
      onTap: () => connectInPeerTab(
        context,
        peer,
        widget.tab,
        targetId: _primaryConnectTarget(peer),
        isTerminal: true,
      ),
    );
  }

  Widget _buildSelfBadge(bool isDark) {
    final bg = isDark ? const Color(0x2E2563EB) : const Color(0xFFEFF6FF);
    final border = isDark ? const Color(0x663B82F6) : const Color(0xFFBFDBFE);
    final fg = isDark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: border, width: 1),
      ),
      child: Text(
        '本机',
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }

  Widget _buildSelfDeviceIndicator(bool isDark, {double height = 30}) {
    final bg = isDark ? const Color(0xFF131822) : const Color(0xFFF8FAFC);
    final border = isDark ? const Color(0xFF283142) : const Color(0xFFE2E8F0);
    final fg = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    return Tooltip(
      message: '当前设备不能连接自身',
      child: Container(
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: border, width: 1),
        ),
        alignment: Alignment.center,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.laptop_windows_rounded, size: 13, color: fg),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                '当前设备',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDesktopTileOrList(BuildContext context, Peer peer) {
    final p = ClientPalette.of(context);
    final isDark = p.dark;
    final model = context.watch<PeerTabModel>();
    final multiple = model.multiSelectionMode;
    final selected = multiple && model.isPeerSelected(peer.id);

    final isSelf = isLocalPeerId(peer.id);
    final isList = peerCardUiType.value == PeerUiType.list;
    final firstIp = _firstIp(peer);
    final active = peer.online;
    final direct = !isSelf && active && (_desktopLan || firstIp.isNotEmpty);
    final dotColor = active ? p.successFg : p.muted;
    final title = _peerTitle(peer);
    final subtitle = _peerSubtitle(peer);
    final id = formatID(peer.id);
    final idMatchesIp =
        firstIp.isNotEmpty && (peer.id.trim() == firstIp || id.trim() == firstIp);
    final hasSubtitle =
        subtitle.isNotEmpty && subtitle != title && subtitle != id;
    final canConnect = peer is! AccountPeer || peer.permits(1);
    final canTransfer = peer is! AccountPeer || peer.permits(4);
    final canTerminal = !isSelf &&
        !isTerminalMenuHidden() &&
        peer.platform != kPeerPlatformAndroid &&
        (peer is! AccountPeer || peer.permits(8));
    final canWake = _desktopLan && !active;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
      decoration: BoxDecoration(
        color: selected ? p.primaryBg : p.surface,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: selected || (_hover && direct)
              ? p.brand
              : _hover
                  ? p.strongBorder
                  : direct
                      ? p.primaryBorder
                      : p.border,
          width: 1,
        ),
        boxShadow: _hover
            ? [
                BoxShadow(
                  color: Colors.black.withOpacity(isDark ? 0.22 : 0.07),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ]
            : (isDark
                ? null
                : const [
                    BoxShadow(
                      color: Color(0x060F172A),
                      blurRadius: 4,
                      offset: Offset(0, 1),
                    ),
                  ]),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final compactList = isList && w < 420;
          final narrowList = isList && w < 320;
          final hideListActions = multiple || (isList && w < 250);
          final showTerminalBtn = canTerminal && w >= 420;
          final showTopSubtitle = isList && !compactList && hasSubtitle;

          return Row(
            children: [
              _buildPlatformAvatar(peer, size: 34, iconSize: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Tooltip(
                  message: [
                    title,
                    id,
                    if (firstIp.isNotEmpty && !idMatchesIp) firstIp,
                    if (hasSubtitle) _subtitleTooltip(peer, subtitle),
                    if (_showNote(peer)) peer.note,
                  ].join(' · '),
                  waitDuration: const Duration(milliseconds: 600),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: dotColor,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: p.title,
                              ),
                            ),
                          ),
                          if (isSelf) ...[
                            const SizedBox(width: 6),
                            _buildSelfBadge(isDark),
                          ],
                          if (_shouldBuildPasswordIcon(peer)) ...[
                            const SizedBox(width: 4),
                            Icon(Icons.vpn_key_rounded,
                                size: 11.5, color: p.muted),
                          ],
                          if (showTopSubtitle) ...[
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: p.muted,
                                ),
                              ),
                            ),
                          ] else if (peer is AccountPeer &&
                              hasSubtitle &&
                              (!peer.mine || !peer.enabled)) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: p.muted,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          if (idMatchesIp)
                            Flexible(
                              child: _buildLanIpInline(
                                peer,
                                firstIp,
                                isDark,
                                fontSize: 11.5,
                              ),
                            )
                          else if (firstIp.isNotEmpty) ...[
                            Text(
                              id,
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: p.body,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: _buildLanIpInline(
                                peer,
                                firstIp,
                                isDark,
                                fontSize: 11,
                              ),
                            ),
                          ] else
                            Flexible(
                              child: Text(
                                id,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: p.body,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ),
                              ),
                            ),
                          if (!showTopSubtitle &&
                              hasSubtitle &&
                              (firstIp.isEmpty || w >= 340)) ...[
                            Text(
                              ' · ',
                              style: TextStyle(fontSize: 11, color: p.muted),
                            ),
                            Expanded(
                              child: Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: p.muted,
                                ),
                              ),
                            ),
                          ] else if (_showNote(peer) &&
                              (firstIp.isEmpty || w >= 340)) ...[
                            Text(
                              ' · ',
                              style: TextStyle(fontSize: 11, color: p.muted),
                            ),
                            Expanded(
                              child: Text(
                                peer.note,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: p.muted,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (isList && !hideListActions) ...[
                const SizedBox(width: 10),
                if (isSelf)
                  _buildSelfDeviceIndicator(isDark, height: 28)
                else if (canWake) ...[
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: narrowList ? 84 : double.infinity,
                    ),
                    child: _PeerActionButton(
                      label: 'WOL',
                      height: 28,
                      isPrimary: false,
                      onTap: () {
                        bind.mainWol(id: peer.id);
                        showToast(translate('Successful'));
                      },
                    ),
                  ),
                  if (!narrowList && canConnect) ...[
                    const SizedBox(width: 6),
                    _PeerActionButton(
                      label: translate('Connect'),
                      icon: Icons.desktop_windows_rounded,
                      height: 28,
                      isPrimary: false,
                      onTap: () => widget.connect(context, peer.id),
                    ),
                  ],
                ] else ...[
                  if (canTransfer && (!narrowList || !canConnect)) ...[
                    _buildFileTransferIconButton(peer, height: 28),
                    if (showTerminalBtn || canConnect) const SizedBox(width: 6),
                  ],
                  if (showTerminalBtn) ...[
                    _buildTerminalIconButton(peer, height: 28),
                    if (canConnect) const SizedBox(width: 6),
                  ],
                  if (canConnect)
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: narrowList ? 92 : double.infinity,
                      ),
                      child: _PeerActionButton(
                        label: _connectLabel(peer),
                        icon: narrowList ? null : Icons.desktop_windows_rounded,
                        height: 28,
                        isPrimary: active,
                        onTap: () =>
                            widget.connect(context, _primaryConnectTarget(peer)),
                      ),
                    ),
                ],
                const SizedBox(width: 6),
              ],
              checkBoxOrActionMoreLandscape(peer, isTile: true),
            ],
          );
        },
      ),
    );
  }

  Widget _buildPeerCard(BuildContext context, Peer peer) {
    final p = ClientPalette.of(context);
    final self = isLocalPeerId(peer.id);
    final model = context.watch<PeerTabModel>();
    final multiple = model.multiSelectionMode;
    final selected = multiple && model.isPeerSelected(peer.id);
    final firstIp = _firstIp(peer);
    final name = _peerTitle(peer);
    final formattedId = formatID(peer.id);
    final idMatchesIp = firstIp.isNotEmpty &&
        (peer.id.trim() == firstIp || formattedId.trim() == firstIp);
    final subtitle = _peerSubtitle(peer);
    final tags =
        peer.tags.whereType<String>().where((s) => s.isNotEmpty).toList();
    final metaParts = <String>[
      if (subtitle.isNotEmpty &&
          subtitle != formattedId &&
          (subtitle != name || _showNote(peer) || peer.platform.isEmpty))
        subtitle,
      if (_showNote(peer)) peer.note,
    ];
    if (metaParts.isEmpty && peer.platform.isNotEmpty) {
      metaParts.add(peer.platform);
    }
    final metaText = metaParts.join(' · ');
    final tooltipText = {
      name,
      formattedId,
      if (firstIp.isNotEmpty) firstIp,
      if (subtitle.isNotEmpty && subtitle != name && subtitle != formattedId)
        _subtitleTooltip(peer, subtitle),
      if (_showNote(peer)) peer.note,
      ...tags,
    }.join(' · ');
    final active = peer.online;
    final canConnect = peer is! AccountPeer || peer.permits(1);
    final canTransfer = peer is! AccountPeer || peer.permits(4);
    final canTerminal = !self &&
        !isTerminalMenuHidden() &&
        peer.platform != kPeerPlatformAndroid &&
        (peer is! AccountPeer || peer.permits(8));
    final canWake = _desktopLan && !active;
    final hasActions =
        self || canConnect || canTransfer || canTerminal || canWake;
    final direct = !self && active && (_desktopLan || firstIp.isNotEmpty);

    Widget actions(double maxWidth) {
      final showTerminal = !canWake && canTerminal && maxWidth >= 220;
      final hasLeadingAction = canWake || canTransfer || showTerminal;
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (self)
              _buildSelfDeviceIndicator(p.dark, height: 28)
            else ...[
              if (canWake)
                _PeerActionButton(
                  label: 'WOL',
                  height: 28,
                  isPrimary: false,
                  onTap: () {
                    bind.mainWol(id: peer.id);
                    showToast(translate('Successful'));
                  },
                )
              else ...[
                if (canTransfer) _buildFileTransferIconButton(peer, height: 28),
                if (showTerminal) ...[
                  if (canTransfer) const SizedBox(width: 6),
                  _buildTerminalIconButton(peer, height: 28),
                ],
              ],
              if (canConnect) ...[
                if (hasLeadingAction) const SizedBox(width: 6),
                _PeerActionButton(
                  label: _connectLabel(peer),
                  height: 28,
                  isPrimary: true,
                  onTap: () =>
                      widget.connect(context, _primaryConnectTarget(peer)),
                ),
              ],
            ],
          ],
        ),
      );
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: selected ? p.primaryBg : p.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: selected || (_hover && direct)
              ? p.brand
              : _hover
                  ? p.strongBorder
                  : direct
                      ? p.primaryBorder
                      : p.border,
        ),
        boxShadow: _hover
            ? [
                BoxShadow(
                    color: Colors.black.withOpacity(p.dark ? .18 : .06),
                    blurRadius: 10,
                    offset: const Offset(0, 3))
              ]
            : null,
      ),
      child: LayoutBuilder(builder: (context, bounds) {
        final narrow = bounds.maxWidth < 190;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Tier 1: Header (Avatar + Title + ID / inline LAN IP + More menu)
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (bounds.maxWidth >= 160) ...[
                  _buildPlatformAvatar(peer, size: 36, iconSize: 19),
                  const SizedBox(width: 9),
                ],
                Expanded(
                  child: Tooltip(
                    message: tooltipText,
                    waitDuration: const Duration(milliseconds: 600),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                                style: TextStyle(
                                  color: p.title,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            if (self && !narrow) ...[
                              const SizedBox(width: 5),
                              _buildSelfBadge(p.dark),
                            ],
                            if (_shouldBuildPasswordIcon(peer) && !narrow) ...[
                              const SizedBox(width: 4),
                              Icon(Icons.vpn_key_rounded,
                                  size: 11.5, color: p.muted),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: [
                            if (idMatchesIp)
                              Expanded(
                                child: _buildLanIpInline(
                                  peer,
                                  firstIp,
                                  p.dark,
                                  fontSize: 11.5,
                                ),
                              )
                            else if (firstIp.isNotEmpty &&
                                bounds.maxWidth >= 220) ...[
                              Text(
                                formattedId,
                                maxLines: 1,
                                style: TextStyle(
                                  color: p.body,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: _buildLanIpInline(
                                  peer,
                                  firstIp,
                                  p.dark,
                                  fontSize: 11,
                                ),
                              ),
                            ] else
                              Expanded(
                                child: Text(
                                  formattedId,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: p.body,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures()
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                checkBoxOrActionMoreLandscape(peer, isTile: false),
              ],
            ),
            // Tier 2: Dedicated full-width metadata line (username@hostname / note + trailing tag badge)
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: metaText.isNotEmpty ? tooltipText : '',
                        waitDuration: const Duration(milliseconds: 600),
                        child: Text(
                          metaText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: p.muted,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                    ),
                    if (tags.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Tooltip(
                        message: tags.join(' · '),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: _accountTagColor(tags.first)
                                .withOpacity(p.dark ? 0.18 : 0.12),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: _accountTagColor(tags.first)
                                  .withOpacity(p.dark ? 0.36 : 0.28),
                              width: 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.circle,
                                  size: 6, color: _accountTagColor(tags.first)),
                              const SizedBox(width: 4),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 72),
                                child: Text(
                                  tags.length == 1
                                      ? tags.first
                                      : '${tags.first} +${tags.length - 1}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: p.body,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            // Tier 3: Divider + crisp status & action footer
            Divider(color: p.border, height: 1),
            const SizedBox(height: 8),
            Row(
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: active ? p.successFg : p.muted,
                  ),
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    translate(active ? 'Online' : 'Offline'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: active ? p.successFg : p.muted,
                    ),
                  ),
                ),
                if (!multiple && hasActions) ...[
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth:
                          math.max(0, bounds.maxWidth - (narrow ? 24 : 52)),
                    ),
                    child: actions(bounds.maxWidth),
                  ),
                ],
              ],
            ),
          ],
        );
      }),
    );
  }

  Color _accountTagColor(String tag) {
    for (final book in gFFI.abModel.addressbooks.values) {
      if (!book.isPersonal()) continue;
      final color = book.tagColors[tag];
      if (color != null) return Color(color);
    }
    final hue = tag.runes.fold<int>(0, (h, r) => (31 * h + r) % 360);
    return HSLColor.fromAHSL(1, hue.toDouble(), .58, .62).toColor();
  }

  List _frontN<T>(List list, int n) {
    if (list.length <= n) {
      return list;
    } else {
      return list.sublist(0, n);
    }
  }

  Widget checkBoxOrActionMorePortrait(Peer peer) {
    final PeerTabModel peerTabModel = Provider.of(context);
    final selected = peerTabModel.isPeerSelected(peer.id);
    if (peerTabModel.multiSelectionMode) {
      final checkbox = Padding(
        padding: const EdgeInsets.all(12),
        child: selected
            ? Icon(
                Icons.check_box,
                color: MyTheme.accent,
              )
            : Icon(Icons.check_box_outline_blank),
      );
      return isWebDesktop
          ? Semantics(
              container: true,
              label: formatID(peer.id),
              checked: selected,
              onTap: () => peerTabModel.select(peer),
              child: checkbox)
          : checkbox;
    } else {
      if (isWebDesktop) return _actionMoreWeb(peer);
      return InkWell(
          child: SizedBox.square(
            dimension: isAndroid ? 44 : 48,
            child: Icon(Icons.more_vert,
                size: isAndroid ? 20 : 24,
                color: ClientPalette.of(context).muted,
                semanticLabel: translate('More')),
          ),
          onTapDown: (e) {
            final x = e.globalPosition.dx;
            final y = e.globalPosition.dy;
            _menuPos = RelativeRect.fromLTRB(x, y, x, y);
          },
          onTap: () {
            _showPeerMenu(peer.id);
          });
    }
  }

  Widget checkBoxOrActionMoreLandscape(Peer peer, {required bool isTile}) {
    final PeerTabModel peerTabModel = Provider.of(context);
    final selected = peerTabModel.isPeerSelected(peer.id);
    if (peerTabModel.multiSelectionMode) {
      final icon = selected
          ? Icon(
              Icons.check_box,
              color: MyTheme.accent,
            )
          : Icon(Icons.check_box_outline_blank);
      final checkbox = isWebDesktop
          ? Semantics(
              container: true,
              label: formatID(peer.id),
              checked: selected,
              onTap: () => peerTabModel.select(peer),
              child: icon)
          : icon;
      bool last = peerTabModel.isShiftDown && peer.id == peerTabModel.lastId;
      double right = isTile ? 4 : 0;
      if (last) {
        return Container(
          decoration: BoxDecoration(
              border: Border.all(color: MyTheme.accent, width: 1)),
          child: checkbox,
        ).marginOnly(right: right);
      } else {
        return checkbox.marginOnly(right: right);
      }
    } else {
      return isWebDesktop || peer is AccountPeer
          ? _actionMoreWeb(peer)
          : _actionMore(peer);
    }
  }

  Widget _actionMore(Peer peer) => Listener(
      onPointerDown: (e) {
        final x = e.position.dx;
        final y = e.position.dy;
        _menuPos = RelativeRect.fromLTRB(x, y, x, y);
      },
      onPointerUp: (_) => _showPeerMenu(peer.id),
      child: build_more(context));

  Widget _actionMoreWeb(Peer peer) => Semantics(
      container: true,
      button: true,
      label: translate('More'),
      child: Builder(
          builder: (context) => build_more(context, onTap: () {
                final box = context.findRenderObject() as RenderBox;
                final position =
                    box.localToGlobal(box.size.center(Offset.zero));
                _menuPos = RelativeRect.fromLTRB(
                    position.dx, position.dy, position.dx, position.dy);
                _showPeerMenu(peer.id);
              })));

  bool _shouldBuildPasswordIcon(Peer peer) {
    if (gFFI.peerTabModel.currentTab != PeerTabIndex.ab.index) return false;
    if (gFFI.abModel.current.isPersonal()) return false;
    return peer.password.isNotEmpty;
  }

  /// Show the peer menu and handle user's choice.
  /// User might remove the peer or send a file to the peer.
  void _showPeerMenu(String id) async {
    final items = await widget.popupMenuEntryBuilder(context);
    if (!mounted || widget.peer.id != id || items.isEmpty) return;
    await mod_menu.showMenu(
      context: context,
      position: _menuPos,
      semanticLabel: widget.peer.alias.isEmpty ? formatID(id) : widget.peer.alias,
      constraints: const BoxConstraints(minWidth: 240, maxWidth: 280),
      items: items,
    );
  }

  @override
  bool get wantKeepAlive => true;
}

abstract class BasePeerCard extends StatelessWidget {
  final Peer peer;
  final PeerTabIndex tab;
  final EdgeInsets? menuPadding;

  BasePeerCard(
      {required this.peer, required this.tab, this.menuPadding, Key? key})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return _PeerCard(
      peer: peer,
      tab: tab,
      connect: (BuildContext context, String id) =>
          connectInPeerTab(context, peer, tab, targetId: id),
      popupMenuEntryBuilder: _buildPopupMenuEntry,
    );
  }

  Future<List<mod_menu.PopupMenuEntry<String>>> _buildPopupMenuEntry(
          BuildContext context) async =>
      (await _buildMenuItems(context))
          .map((e) => e.build(
              context,
              MenuConfig(
                  commonColor: CustomPopupMenuTheme.commonColor,
                  height: isAndroid ? 44 : CustomPopupMenuTheme.height,
                  dividerHeight: CustomPopupMenuTheme.dividerHeight)))
          .expand((i) => i)
          .toList();

  @protected
  Future<List<MenuEntryBase<String>>> _buildMenuItems(BuildContext context);

  @protected
  Future<List<MenuEntryBase<String>>> _buildConnectionMenuItems(
      BuildContext context) async {
    if (isLocalPeerId(peer.id)) {
      return [];
    }
    final List<MenuEntryBase<String>> menuItems = [
      _connectAction(context),
      _transferFileAction(context),
      if (!isViewCameraMenuHidden()) _viewCameraAction(context),
      if (!isTerminalMenuHidden()) _terminalAction(context),
    ];

    if (peer.platform == kPeerPlatformWindows && !isTerminalMenuHidden()) {
      menuItems.add(_terminalRunAsAdminAction(context));
    }

    if (isDesktop &&
        peer.platform != kPeerPlatformAndroid &&
        !isTcpTunnelingMenuHidden()) {
      menuItems.add(_tcpTunnelingAction(context));
    }
    if (isWindows &&
        peer.platform == kPeerPlatformWindows &&
        !isTcpTunnelingMenuHidden()) {
      menuItems.add(_rdpAction(context, peer.id));
    }
    if (peer.platform.isEmpty ||
        peer.platform == kPeerPlatformLinux ||
        peer.platform == kPeerPlatformWindows ||
        peer.platform == kPeerPlatformMacOS) {
      menuItems.add(MenuEntryDivider<String>());
      if (_supportsRemoteUpdateMenu(peer)) {
        menuItems.add(_remoteUpdateAction(context));
      }
      menuItems.add(_powerAction(
        context,
        title: 'Restart remote device',
        prompt: 'Are you sure you want to restart',
        powerAction: 'restart',
      ));
      menuItems.add(_powerAction(
        context,
        title: 'Shutdown remote device',
        prompt: 'Are you sure you want to shutdown',
        powerAction: 'shutdown',
      ));
    }
    menuItems.add(MenuEntryDivider<String>());
    menuItems.add(_requestApprovalAction(context));
    // menuItems.add(await _openNewConnInOptAction(peer.id));
    if (!isWeb && bind.mainGetCommonSync(key: 'relay-available') != 'false') {
      menuItems.add(await _forceAlwaysRelayAction(peer.id));
    }
    return menuItems;
  }

  @protected
  Widget _buildMenuItemRow(
    BuildContext context,
    IconData icon,
    String text, {
    TextStyle? style,
    Color? color,
    Color? iconColor,
    Widget? trailing,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final defaultIconColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final effectiveIconColor = iconColor ?? color ?? defaultIconColor;
    final effectiveTextStyle =
        color != null ? style?.copyWith(color: color) : style;
    return Row(
      children: [
        Icon(icon, size: isAndroid ? 20 : 16, color: effectiveIconColor),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            text,
            maxLines: isAndroid ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: effectiveTextStyle,
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          trailing,
        ],
      ],
    );
  }

  MenuEntryButton<String> _connectCommonAction(
    BuildContext context,
    String title, {
    IconData icon = Icons.desktop_windows_rounded,
    bool isFileTransfer = false,
    bool isViewCamera = false,
    bool isTcpTunneling = false,
    bool isRDP = false,
    bool isTerminal = false,
    bool isTerminalRunAsAdmin = false,
    String loginMethod = '',
  }) {
    return MenuEntryButton<String>(
      childBuilder: (TextStyle? style) =>
          _buildMenuItemRow(context, icon, title, style: style),
      proc: () {
        if (isTerminalRunAsAdmin &&
            (peer is! AccountPeer || (peer as AccountPeer).permits(8))) {
          setEnvTerminalAdmin();
        }
        connectInPeerTab(
          context,
          peer,
          tab,
          isFileTransfer: isFileTransfer,
          isViewCamera: isViewCamera,
          isTcpTunneling: isTcpTunneling,
          isRDP: isRDP,
          isTerminal: isTerminal || isTerminalRunAsAdmin,
          loginMethod: loginMethod,
        );
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  MenuEntryBase<String> _requestApprovalAction(BuildContext context) {
    MenuEntryButton<String> action(
      String title, {
      required IconData icon,
      bool isFileTransfer = false,
      bool isViewCamera = false,
      bool isTcpTunneling = false,
      bool isRDP = false,
      bool isTerminal = false,
      bool isTerminalRunAsAdmin = false,
    }) =>
        _connectCommonAction(
          context,
          translate(title),
          icon: icon,
          isFileTransfer: isFileTransfer,
          isViewCamera: isViewCamera,
          isTcpTunneling: isTcpTunneling,
          isRDP: isRDP,
          isTerminal: isTerminal,
          isTerminalRunAsAdmin: isTerminalRunAsAdmin,
          loginMethod: 'request-approval',
        );

    return MenuEntrySubMenu<String>(
      text: translate('Request approval'),
      icon: Icons.verified_user_outlined,
      dismissParentOnCanceled: true,
      arrowScale: 1.0,
      padding: menuPadding,
      entries: [
        action('Connect', icon: Icons.desktop_windows_rounded),
        action('Transfer file',
            icon: Icons.folder_open_rounded, isFileTransfer: true),
        if (!isViewCameraMenuHidden())
          action('View camera',
              icon: Icons.videocam_outlined, isViewCamera: true),
        if (!isTerminalMenuHidden())
          action('Terminal', icon: Icons.terminal_rounded, isTerminal: true),
        if (peer.platform == kPeerPlatformWindows && !isTerminalMenuHidden())
          action('Terminal (Run as administrator)',
              icon: Icons.admin_panel_settings_outlined,
              isTerminalRunAsAdmin: true),
        if (isDesktop &&
            peer.platform != kPeerPlatformAndroid &&
            !isTcpTunnelingMenuHidden())
          action('TCP tunneling',
              icon: Icons.swap_horiz_rounded, isTcpTunneling: true),
        if (isWindows &&
            peer.platform == kPeerPlatformWindows &&
            !isTcpTunnelingMenuHidden())
          action('RDP', icon: Icons.connected_tv_rounded, isRDP: true),
      ],
    );
  }

  @protected
  MenuEntryBase<String> _connectAction(BuildContext context) {
    return _connectCommonAction(
      context,
      translate('Connect'),
      icon: Icons.desktop_windows_rounded,
    );
  }

  @protected
  MenuEntryBase<String> _transferFileAction(BuildContext context) {
    return _connectCommonAction(
      context,
      translate('Transfer file'),
      icon: Icons.folder_open_rounded,
      isFileTransfer: true,
    );
  }

  @protected
  MenuEntryBase<String> _viewCameraAction(BuildContext context) {
    return _connectCommonAction(
      context,
      translate('View camera'),
      icon: Icons.videocam_outlined,
      isViewCamera: true,
    );
  }

  @protected
  MenuEntryBase<String> _terminalAction(BuildContext context) {
    return _connectCommonAction(
      context,
      translate('Terminal'),
      icon: Icons.terminal_rounded,
      isTerminal: true,
    );
  }

  @protected
  MenuEntryBase<String> _terminalRunAsAdminAction(BuildContext context) {
    return _connectCommonAction(
      context,
      translate('Terminal (Run as administrator)'),
      icon: Icons.admin_panel_settings_outlined,
      isTerminalRunAsAdmin: true,
    );
  }

  @protected
  MenuEntryBase<String> _tcpTunnelingAction(BuildContext context) {
    return _connectCommonAction(
      context,
      translate('TCP tunneling'),
      icon: Icons.swap_horiz_rounded,
      isTcpTunneling: true,
    );
  }

  @protected
  MenuEntryBase<String> _rdpAction(BuildContext context, String id) {
    return MenuEntryButton<String>(
      childBuilder: (TextStyle? style) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final mutedColor =
            isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
        final hoverBg =
            isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0);
        return _buildMenuItemRow(
          context,
          Icons.connected_tv_rounded,
          translate('RDP'),
          style: style,
          trailing: Tooltip(
            message: translate('RDP Settings'),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: BorderRadius.circular(5),
                hoverColor: hoverBg,
                splashColor: Colors.transparent,
                highlightColor: Colors.transparent,
                onTap: () {
                  if (Navigator.canPop(context)) {
                    Navigator.pop(context);
                  }
                  _rdpDialog(id);
                },
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: Center(
                    child: Icon(
                      Icons.tune_rounded,
                      size: 14,
                      color: mutedColor,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      proc: () {
        connectInPeerTab(context, peer, tab, isRDP: true);
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  bool _supportsRemoteUpdateMenu(Peer p) =>
      isDesktop &&
      !isLocalPeerId(p.id) &&
      (p.platform.isEmpty ||
          p.platform == kPeerPlatformWindows ||
          p.platform == kPeerPlatformLinux);

  MenuEntryBase<String> _remoteUpdateAction(BuildContext context) {
    return MenuEntryButton<String>(
      childBuilder: (TextStyle? style) => _buildMenuItemRow(
        context,
        Icons.system_update_alt_rounded,
        '升级远端客户端',
        style: style,
      ),
      proc: () {
        var password = '';
        var isSharedPassword = false;
        if (tab == PeerTabIndex.ab && !gFFI.abModel.current.isPersonal()) {
          if (peer.password.isNotEmpty) {
            password = peer.password;
            isSharedPassword = true;
          } else {
            final abPassword = gFFI.abModel.getdefaultSharedPassword();
            if (abPassword != null) {
              password = abPassword;
              isSharedPassword = true;
            }
          }
        }
        final connectTarget = (tab == PeerTabIndex.lan &&
                peer.online &&
                peer.lanAddresses.isNotEmpty)
            ? peer.lanAddresses.first
            : peer.id;
        final peerName = peer.alias.isNotEmpty
            ? peer.alias
            : (peer.hostname.isNotEmpty ? peer.hostname : formatID(peer.id));
        showHeadlessRemoteUpdateDialog(
          id: peer.id,
          connectTarget: connectTarget,
          peerName: peerName,
          platform: peer.platform,
          password: password,
          isSharedPassword: isSharedPassword,
          dialogManager: gFFI.dialogManager,
        );
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  MenuEntryBase<String> _powerAction(
    BuildContext context, {
    required String title,
    required String prompt,
    required String powerAction,
  }) {
    final icon = powerAction == 'restart'
        ? Icons.restart_alt_rounded
        : Icons.power_settings_new_rounded;
    return MenuEntryButton<String>(
      isDestructive: true,
      childBuilder: (TextStyle? style) => _buildMenuItemRow(
          context, icon, translate(title), style: style, iconColor: style?.color),
      proc: () async {
        final confirmed = await showConfirmRemotePowerAction(
          title: title,
          prompt: prompt,
          username: peer.username,
          hostname: peer.hostname,
          id: peer.id,
          dialogManager: gFFI.dialogManager,
        );
        if (confirmed == true) {
          var password = '';
          var isSharedPassword = false;
          if (tab == PeerTabIndex.ab && !gFFI.abModel.current.isPersonal()) {
            if (peer.password.isNotEmpty) {
              password = peer.password;
              isSharedPassword = true;
            } else {
              final abPassword = gFFI.abModel.getdefaultSharedPassword();
              if (abPassword != null) {
                password = abPassword;
                isSharedPassword = true;
              }
            }
          }
          await runHeadlessRemotePowerAction(
            id: peer.id,
            powerAction: powerAction,
            dialogManager: gFFI.dialogManager,
            password: password,
            isSharedPassword: isSharedPassword,
          );
        }
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  @protected
  MenuEntryBase<String> _wolAction(String id) {
    return MenuEntryButton<String>(
      icon: Icons.settings_power_rounded,
      childBuilder: (TextStyle? style) => Text(
        translate('WOL'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () {
        bind.mainWol(id: id);
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  /// Only available on Windows.
  @protected
  MenuEntryBase<String> _createShortCutAction(String id) {
    return MenuEntryButton<String>(
      icon: Icons.shortcut_rounded,
      childBuilder: (TextStyle? style) => Text(
        translate('Create desktop shortcut'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () {
        bind.mainCreateShortcut(id: id);
        showToast(translate('Successful'));
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  Future<MenuEntryBase<String>> _openNewConnInAction(
      String id, String label, String key) async {
    return MenuEntrySwitch<String>(
      switchType: SwitchType.scheckbox,
      text: translate(label),
      getter: () async => mainGetPeerBoolOptionSync(id, key),
      setter: (bool v) async {
        await bind.mainSetPeerOption(
            id: id, key: key, value: bool2option(key, v));
        showToast(translate('Successful'));
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  _openInTabsAction(String id) async =>
      await _openNewConnInAction(id, 'Open in New Tab', kOptionOpenInTabs);

  _openInWindowsAction(String id) async => await _openNewConnInAction(
      id, 'Open in new window', kOptionOpenInWindows);

  // ignore: unused_element
  _openNewConnInOptAction(String id) async =>
      mainGetLocalBoolOptionSync(kOptionOpenNewConnInTabs)
          ? await _openInWindowsAction(id)
          : await _openInTabsAction(id);

  @protected
  Future<bool> _isForceAlwaysRelay(String id) async {
    return option2bool(kOptionForceAlwaysRelay,
        (await bind.mainGetPeerOption(id: id, key: kOptionForceAlwaysRelay)));
  }

  @protected
  Future<MenuEntryBase<String>> _forceAlwaysRelayAction(String id) async {
    return MenuEntrySwitch<String>(
      switchType: SwitchType.scheckbox,
      icon: Icons.alt_route_rounded,
      text: translate('Always connect via relay'),
      getter: () async {
        return await _isForceAlwaysRelay(id);
      },
      setter: (bool v) async {
        await bind.mainSetPeerOption(
            id: id,
            key: kOptionForceAlwaysRelay,
            value: bool2option(kOptionForceAlwaysRelay, v));
        showToast(translate('Successful'));
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  @protected
  MenuEntryBase<String> _renameAction(String id) {
    return MenuEntryButton<String>(
      icon: Icons.drive_file_rename_outline_rounded,
      childBuilder: (TextStyle? style) => Text(
        translate('Rename'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () async {
        String oldName = await _getAlias(id);
        renameDialog(
            oldName: oldName,
            onSubmit: (String newName) async {
              if (newName != oldName) {
                if (tab == PeerTabIndex.ab) {
                  await gFFI.abModel.changeAlias(id: id, alias: newName);
                  await bind.mainSetPeerAlias(id: id, alias: newName);
                } else {
                  await bind.mainSetPeerAlias(id: id, alias: newName);
                  showToast(translate('Successful'));
                  _update();
                }
              }
            });
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  @protected
  MenuEntryBase<String> _removeAction(String id) {
    return MenuEntryButton<String>(
      isDestructive: true,
      icon: Icons.delete_outline_rounded,
      childBuilder: (TextStyle? style) => Text(
        translate('Delete'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () {
        onSubmit() async {
          switch (tab) {
            case PeerTabIndex.recent:
              await bind.mainRemovePeer(id: id);
              bind.mainLoadRecentPeers();
              break;
            case PeerTabIndex.fav:
              final favs = (await bind.mainGetFav()).toList();
              if (favs.remove(id)) {
                await bind.mainStoreFav(favs: favs);
                bind.mainLoadFavPeers();
              }
              break;
            case PeerTabIndex.lan:
              await bind.mainRemoveDiscovered(id: id);
              bind.mainLoadLanPeers();
              break;
            case PeerTabIndex.ab:
              await gFFI.abModel.deletePeers([id]);
              break;
            case PeerTabIndex.group:
              break;
          }
          if (tab != PeerTabIndex.ab) {
            showToast(translate('Successful'));
          }
        }

        deleteConfirmDialog(onSubmit,
            '${translate('Delete')} "${peer.alias.isEmpty ? formatID(peer.id) : peer.alias}"?');
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  @protected
  MenuEntryBase<String> _unrememberPasswordAction(String id) {
    return MenuEntryButton<String>(
      icon: Icons.key_off_outlined,
      childBuilder: (TextStyle? style) => Text(
        translate('Forget Password'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () async {
        bool succ = await gFFI.abModel.changePersonalHashPassword(id, '');
        await bind.mainForgetPassword(id: id);
        if (succ) {
          showToast(translate('Successful'));
        } else {
          if (tab.index == PeerTabIndex.ab.index) {
            BotToast.showText(
                contentColor: Colors.red, text: translate("Failed"));
          }
        }
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  @protected
  MenuEntryBase<String> _addFavAction(String id) {
    return MenuEntryButton<String>(
      icon: Icons.star_outline_rounded,
      childBuilder: (TextStyle? style) => Text(
        translate('Add to Favorites'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () {
        PeerFavorites.update([id], true);
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  @protected
  MenuEntryBase<String> _rmFavAction(
      String id, Future<void> Function() reloadFunc) {
    return MenuEntryButton<String>(
      leading: const Icon(
        Icons.star_rounded,
        size: 15,
        color: Color(0xFFF59E0B),
      ),
      childBuilder: (TextStyle? style) => Text(
        translate('Remove from Favorites'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () async {
        if (await PeerFavorites.update([id], false)) await reloadFunc();
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  @protected
  MenuEntryBase<String> _addToAb(Peer peer) {
    return MenuEntryButton<String>(
      icon: Icons.contacts_outlined,
      childBuilder: (TextStyle? style) => Text(
        translate('Add to address book'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () {
        () async {
          addPeersToAbDialog([Peer.copy(peer)]);
        }();
      },
      padding: menuPadding,
      dismissOnClicked: true,
    );
  }

  @protected
  Future<String> _getAlias(String id) async =>
      await bind.mainGetPeerOption(id: id, key: 'alias');

  @protected
  void _update();
}

class RecentPeerCard extends BasePeerCard {
  RecentPeerCard({required Peer peer, EdgeInsets? menuPadding, Key? key})
      : super(
            peer: peer,
            tab: PeerTabIndex.recent,
            menuPadding: menuPadding,
            key: key);

  @override
  Future<List<MenuEntryBase<String>>> _buildMenuItems(
      BuildContext context) async {
    final isSelf = isLocalPeerId(peer.id);

    final menuItems = await _buildConnectionMenuItems(context);
    if (menuItems.isNotEmpty) {
      menuItems.add(MenuEntryDivider());
    }
    if (isWindows && !isSelf) {
      menuItems.add(_createShortCutAction(peer.id));
    }
    if (isMobile || isDesktop || isWebDesktop) {
      menuItems.add(_renameAction(peer.id));
    }
    if (await bind.mainPeerHasPassword(id: peer.id)) {
      menuItems.add(_unrememberPasswordAction(peer.id));
    }

    menuItems.add(MenuEntryDivider());
    menuItems.add(_removeAction(peer.id));
    return menuItems;
  }

  @protected
  @override
  void _update() => bind.mainLoadRecentPeers();
}

class FavoritePeerCard extends BasePeerCard {
  FavoritePeerCard({required Peer peer, EdgeInsets? menuPadding, Key? key})
      : super(
            peer: peer,
            tab: PeerTabIndex.fav,
            menuPadding: menuPadding,
            key: key);

  @override
  Future<List<MenuEntryBase<String>>> _buildMenuItems(
      BuildContext context) async {
    final isSelf = isLocalPeerId(peer.id);
    final menuItems = await _buildConnectionMenuItems(context);
    if (menuItems.isNotEmpty) {
      menuItems.add(MenuEntryDivider());
    }
    if (isWindows && !isSelf) {
      menuItems.add(_createShortCutAction(peer.id));
    }
    if (isMobile || isDesktop || isWebDesktop) {
      menuItems.add(_renameAction(peer.id));
    }
    if (await bind.mainPeerHasPassword(id: peer.id)) {
      menuItems.add(_unrememberPasswordAction(peer.id));
    }
    menuItems.add(_rmFavAction(peer.id, () async {}));

    menuItems.add(MenuEntryDivider());
    menuItems.add(_removeAction(peer.id));
    return menuItems;
  }

  @protected
  @override
  void _update() => bind.mainLoadFavPeers();
}

class DiscoveredPeerCard extends BasePeerCard {
  DiscoveredPeerCard({required Peer peer, EdgeInsets? menuPadding, Key? key})
      : super(
            peer: peer,
            tab: PeerTabIndex.lan,
            menuPadding: menuPadding,
            key: key);

  @override
  Future<List<MenuEntryBase<String>>> _buildMenuItems(
      BuildContext context) async {
    final isSelf = isLocalPeerId(peer.id);

    final menuItems = await _buildConnectionMenuItems(context);
    if (!isSelf &&
        isDesktop &&
        peer.online &&
        peer.lanAddresses.isNotEmpty &&
        menuItems.isNotEmpty) {
      final isDark = Theme.of(context).brightness == Brightness.dark;
      menuItems.insert(
        1,
        MenuEntryButton<String>(
          childBuilder: (TextStyle? style) => _buildMenuItemRow(
            context,
            Icons.bolt_rounded,
            translate('Connect via LAN IP'),
            style: style,
            iconColor:
                isDark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB),
          ),
          proc: () => connect(context, peer.lanAddresses.first),
          padding: menuPadding,
          dismissOnClicked: true,
        ),
      );
    }
    if (menuItems.isNotEmpty) {
      menuItems.add(MenuEntryDivider());
    }
    if (isDesktop && peer.lanAddresses.isNotEmpty) {
      menuItems.add(MenuEntryButton<String>(
        childBuilder: (TextStyle? style) => _buildMenuItemRow(
          context,
          Icons.copy_rounded,
          translate('Copy IP address'),
          style: style,
        ),
        proc: () async {
          await Clipboard.setData(
              ClipboardData(text: peer.lanAddresses.join('\n')));
          showToast(translate('Copied'));
        },
        padding: menuPadding,
        dismissOnClicked: true,
      ));
    }
    if (!isSelf) {
      menuItems.add(_wolAction(peer.id));
    }
    if (isWindows && !isSelf) {
      menuItems.add(_createShortCutAction(peer.id));
    }

    menuItems.add(MenuEntryDivider());
    menuItems.add(_removeAction(peer.id));
    return menuItems;
  }

  @protected
  @override
  void _update() => bind.mainLoadLanPeers();
}

class AddressBookPeerCard extends BasePeerCard {
  AddressBookPeerCard({required Peer peer, EdgeInsets? menuPadding, Key? key})
      : super(
            peer: peer,
            tab: PeerTabIndex.ab,
            menuPadding: menuPadding,
            key: key);

  @override
  Future<List<MenuEntryBase<String>>> _buildMenuItems(
      BuildContext context) async {
    final isSelf = isLocalPeerId(peer.id);
    final menuItems = await _buildConnectionMenuItems(context);
    if (menuItems.isNotEmpty) {
      menuItems.add(MenuEntryDivider());
    }
    if (isWindows && !isSelf) {
      menuItems.add(_createShortCutAction(peer.id));
    }
    if (gFFI.abModel.current.canWrite()) {
      if (isMobile || isDesktop || isWebDesktop) {
        menuItems.add(_renameAction(peer.id));
      }
      if (gFFI.abModel.current.isPersonal() && peer.hash.isNotEmpty) {
        menuItems.add(_unrememberPasswordAction(peer.id));
      }
      if (!gFFI.abModel.current.isPersonal()) {
        menuItems.add(_changeSharedAbPassword());
      }
      if (gFFI.abModel.currentAbTags.isNotEmpty) {
        menuItems.add(_editTagAction(peer.id));
      }
      menuItems.add(_editNoteAction(peer.id));
    }
    final addressbooks = gFFI.abModel.addressBooksCanWrite();
    if (gFFI.peerTabModel.currentTab == PeerTabIndex.ab.index) {
      addressbooks.remove(gFFI.abModel.currentName.value);
    }
    if (addressbooks.isNotEmpty) {
      menuItems.add(_addToAb(peer));
    }
    menuItems.add(_existIn());
    if (gFFI.abModel.current.canWrite()) {
      menuItems.add(MenuEntryDivider());
      menuItems.add(_removeAction(peer.id));
    }
    return menuItems;
  }

  // address book does not need to update
  @protected
  @override
  void _update() =>
      {}; //gFFI.abModel.pullAb(force: ForcePullAb.current, quiet: true);

  @protected
  MenuEntryBase<String> _editTagAction(String id) {
    return MenuEntryButton<String>(
      icon: Icons.label_outline_rounded,
      childBuilder: (TextStyle? style) => Text(
        translate('Edit Tag'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () {
        editAbTagDialog(gFFI.abModel.getPeerTags(id), (selectedTag) async {
          await gFFI.abModel.changeTagForPeers([id], selectedTag);
        });
      },
      padding: super.menuPadding,
      dismissOnClicked: true,
    );
  }

  @protected
  MenuEntryBase<String> _editNoteAction(String id) {
    return MenuEntryButton<String>(
      icon: Icons.sticky_note_2_outlined,
      childBuilder: (TextStyle? style) => Text(
        translate('Edit note'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () {
        editAbPeerNoteDialog(id);
      },
      padding: super.menuPadding,
      dismissOnClicked: true,
    );
  }

  @protected
  @override
  Future<String> _getAlias(String id) async =>
      gFFI.abModel.find(id)?.alias ?? '';

  MenuEntryBase<String> _changeSharedAbPassword() {
    return MenuEntryButton<String>(
      icon: Icons.password_rounded,
      childBuilder: (TextStyle? style) => Text(
        translate(
            peer.password.isEmpty ? 'Set shared password' : 'Change Password'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () {
        setSharedAbPasswordDialog(gFFI.abModel.currentName.value, peer);
      },
      padding: super.menuPadding,
      dismissOnClicked: true,
    );
  }

  MenuEntryBase<String> _existIn() {
    final names = gFFI.abModel.idExistIn(peer.id);
    final text = names.join(', ');
    return MenuEntryButton<String>(
      icon: Icons.info_outline_rounded,
      childBuilder: (TextStyle? style) => Text(
        translate('Exist in'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
      proc: () {
        gFFI.dialogManager.show((setState, close, context) {
          return CustomAlertDialog(
            title: Text(translate('Exist in')),
            content: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [Text(text)]),
            actions: [
              dialogButton(
                "OK",
                icon: Icon(Icons.done_rounded),
                onPressed: close,
              ),
            ],
            onSubmit: close,
            onCancel: close,
          );
        });
      },
      padding: super.menuPadding,
      dismissOnClicked: true,
    );
  }
}

class AccountPeerCard extends BasePeerCard {
  AccountPeerCard({required AccountPeer peer, super.key})
      : super(
            peer: peer,
            tab: PeerTabIndex.group,
            menuPadding: kDesktopMenuPadding);

  @override
  Future<List<MenuEntryBase<String>>> _buildMenuItems(
      BuildContext context) async {
    final device = peer as AccountPeer;
    final isSelf = isLocalPeerId(device.id);
    if (!context.mounted) return [];
    final windows = device.platform == kPeerPlatformWindows;
    final items = isSelf
        ? <MenuEntryBase<String>>[]
        : <MenuEntryBase<String>>[
            if (device.permits(1)) _connectAction(context),
            if (device.permits(4)) _transferFileAction(context),
            if (device.permits(8) && !isTerminalMenuHidden()) ...[
              _terminalAction(context),
              if (isDesktop && windows) _terminalRunAsAdminAction(context),
            ],
            if (isDesktop &&
                device.permits(16) &&
                !isTcpTunnelingMenuHidden()) ...[
              if (device.platform != kPeerPlatformAndroid)
                _tcpTunnelingAction(context),
              if (isWindows && windows) _rdpAction(context, device.id),
            ],
            if (device.permits(2) && _supportsRemoteUpdateMenu(device))
              _remoteUpdateAction(context),
          ];
    MenuEntryButton<String> manage(
            String title, IconData icon, VoidCallback action,
            {bool destructive = false}) =>
        MenuEntryButton<String>(
          childBuilder: (style) => _buildMenuItemRow(context, icon, title,
              style: style, iconColor: destructive ? style?.color : null),
          isDestructive: destructive,
          padding: menuPadding,
          dismissOnClicked: true,
          proc: () {
            if (context.mounted) action();
          },
        );
    final hasManage = isDesktop && device.mine;
    final showShortcut = isWindows && !isSelf;
    final menu = <MenuEntryBase<String>>[
      ...items,
      if (items.isNotEmpty && (hasManage || showShortcut))
        MenuEntryDivider<String>(),
      if (hasManage) ...[
        manage('修改别名与标签', Icons.sell_outlined,
            () => deviceDialog(context, peer: device, edit: true)),
        manage('共享设置', Icons.share_outlined,
            () => deviceDialog(context, peer: device)),
        manage('远程解绑', Icons.link_off_rounded,
            () => unbindAccountDevice(context, device),
            destructive: true),
        if (showShortcut) MenuEntryDivider<String>(),
      ],
      if (showShortcut) _createShortCutAction(device.id),
    ];
    if (menu.isEmpty) {
      menu.add(manage('复制设备 ID', Icons.copy_rounded, () async {
        await Clipboard.setData(ClipboardData(text: device.id));
        showToast(translate('Copied'));
      }));
    }
    return menu;
  }

  @override
  void _update() => gFFI.groupModel.pull();
}

class MyGroupPeerCard extends BasePeerCard {
  MyGroupPeerCard({required Peer peer, EdgeInsets? menuPadding, Key? key})
      : super(
            peer: peer,
            tab: PeerTabIndex.group,
            menuPadding: menuPadding,
            key: key);

  @override
  Future<List<MenuEntryBase<String>>> _buildMenuItems(
      BuildContext context) async {
    final isSelf = isLocalPeerId(peer.id);
    final menuItems = await _buildConnectionMenuItems(context);
    if (menuItems.isNotEmpty &&
        ((isWindows && !isSelf) || gFFI.userModel.userName.isNotEmpty)) {
      menuItems.add(MenuEntryDivider());
    }
    if (isWindows && !isSelf) {
      menuItems.add(_createShortCutAction(peer.id));
    }
    // menuItems.add(MenuEntryDivider());
    // menuItems.add(_renameAction(peer.id));
    // if (await bind.mainPeerHasPassword(id: peer.id)) {
    //   menuItems.add(_unrememberPasswordAction(peer.id));
    // }
    if (gFFI.userModel.userName.isNotEmpty) {
      menuItems.add(_addToAb(peer));
    }
    return menuItems;
  }

  @protected
  @override
  void _update() => gFFI.groupModel.pull();
}

void _rdpDialog(String id) async {
  final maxLength = bind.mainMaxEncryptLen();
  final port = await bind.mainGetPeerOption(id: id, key: 'rdp_port');
  final username = await bind.mainGetPeerOption(id: id, key: 'rdp_username');
  final password = await bind.mainGetPeerOption(id: id, key: 'rdp_password');
  final portController = TextEditingController(text: port);
  final userController = TextEditingController(text: username);
  final passwordController = TextEditingController(text: password);
  RxBool secure = true.obs;

  gFFI.dialogManager.show((setState, close, context) {
    submit() async {
      String port = portController.text.trim();
      String username = userController.text;
      String password = passwordController.text;
      await bind.mainSetPeerOption(id: id, key: 'rdp_port', value: port);
      await bind.mainSetPeerOption(
          id: id, key: 'rdp_username', value: username);
      await bind.mainSetPeerOption(
          id: id, key: 'rdp_password', value: password);
      showToast(translate('Successful'));
      close();
    }

    return CustomAlertDialog(
      title: Text(translate('RDP Settings')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 500),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                isDesktop
                    ? ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 140),
                        child: Text(
                          "${translate('Port')}:",
                          textAlign: TextAlign.right,
                        ).marginOnly(right: 10))
                    : SizedBox.shrink(),
                Expanded(
                  child: TextField(
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(
                          r'^([0-9]|[1-9]\d|[1-9]\d{2}|[1-9]\d{3}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5])$'))
                    ],
                    decoration: InputDecoration(
                        labelText: isDesktop ? null : translate('Port'),
                        hintText: '3389'),
                    controller: portController,
                    autofocus: true,
                  ).workaroundFreezeLinuxMint(),
                ),
              ],
            ).marginOnly(bottom: isDesktop ? 8 : 0),
            Obx(() => Row(
                  children: [
                    stateGlobal.isPortrait.isFalse
                        ? ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 140),
                            child: Text(
                              "${translate('Username')}:",
                              textAlign: TextAlign.right,
                            ).marginOnly(right: 10))
                        : SizedBox.shrink(),
                    Expanded(
                      child: TextField(
                        decoration: InputDecoration(
                            labelText:
                                isDesktop ? null : translate('Username')),
                        controller: userController,
                      ).workaroundFreezeLinuxMint(),
                    ),
                  ],
                ).marginOnly(bottom: stateGlobal.isPortrait.isFalse ? 8 : 0)),
            Obx(() => Row(
                  children: [
                    stateGlobal.isPortrait.isFalse
                        ? ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 140),
                            child: Text(
                              "${translate('Password')}:",
                              textAlign: TextAlign.right,
                            ).marginOnly(right: 10))
                        : SizedBox.shrink(),
                    Expanded(
                      child: Obx(() => TextField(
                            obscureText: secure.value,
                            maxLength: maxLength,
                            decoration: InputDecoration(
                                labelText:
                                    isDesktop ? null : translate('Password'),
                                suffixIcon: IconButton(
                                    onPressed: () =>
                                        secure.value = !secure.value,
                                    icon: Icon(secure.value
                                        ? Icons.visibility_off
                                        : Icons.visibility))),
                            controller: passwordController,
                          ).workaroundFreezeLinuxMint()),
                    ),
                  ],
                ))
          ],
        ),
      ),
      actions: [
        dialogButton("Cancel", onPressed: close, isOutline: true),
        dialogButton("OK", onPressed: submit),
      ],
      onSubmit: submit,
      onCancel: close,
    );
  }).whenComplete(() {
    portController.dispose();
    userController.dispose();
    passwordController.dispose();
  });
}

Widget getOnline(double rightPadding, bool online, {bool lan = false}) {
  return Tooltip(
      message: translate(online ? 'Online' : 'Offline'),
      waitDuration: const Duration(seconds: 1),
      child: Padding(
          padding: EdgeInsets.fromLTRB(0, 4, rightPadding, 4),
          child: CircleAvatar(
              radius: 3,
              backgroundColor: online
                  ? Colors.green
                  : lan
                      ? Colors.grey
                      : kColorWarn)));
}

Widget build_more(BuildContext context,
    {bool invert = false, VoidCallback? onTap}) {
  final button = _MoreActionButton(invert: invert, onTap: onTap);
  if (onTap == null) return button;
  // Serial taps preserve cancellation without waiting for the card's double tap.
  return RawGestureDetector(
      excludeFromSemantics: true,
      gestures: {
        SerialTapGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<SerialTapGestureRecognizer>(
                () => SerialTapGestureRecognizer(
                    allowedButtonsFilter: (buttons) =>
                        buttons == kPrimaryButton),
                (recognizer) => recognizer.onSerialTapUp = (_) => onTap()),
      },
      child: button);
}

class _PeerActionButton extends StatefulWidget {
  final String label;
  final VoidCallback onTap;
  final bool isPrimary;
  final double height;
  final IconData? icon;

  const _PeerActionButton({
    required this.label,
    required this.onTap,
    required this.isPrimary,
    this.height = 30,
    this.icon,
  });

  @override
  State<_PeerActionButton> createState() => _PeerActionButtonState();
}

class _PeerActionButtonState extends State<_PeerActionButton> {
  bool _btnHover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color bg;
    final Color border;
    final Color fg;

    if (widget.isPrimary) {
      if (isDark) {
        bg = _btnHover ? const Color(0xFF2563EB) : const Color(0x2E2563EB);
        border = _btnHover ? const Color(0xFF3B82F6) : const Color(0x663B82F6);
        fg = _btnHover ? Colors.white : const Color(0xFF93C5FD);
      } else {
        bg = _btnHover ? const Color(0xFF2563EB) : const Color(0xFFEFF6FF);
        border = _btnHover ? const Color(0xFF2563EB) : const Color(0xFFBFDBFE);
        fg = _btnHover ? Colors.white : const Color(0xFF1D4ED8);
      }
    } else {
      if (isDark) {
        bg = _btnHover ? const Color(0xFF283244) : const Color(0xFF1E2533);
        border = _btnHover ? const Color(0xFF3E4C66) : const Color(0xFF2E384D);
        fg = _btnHover ? Colors.white : const Color(0xFFCBD5E1);
      } else {
        bg = _btnHover ? const Color(0xFFEEF2F7) : const Color(0xFFF8FAFC);
        border = _btnHover ? const Color(0xFFCBD5E1) : const Color(0xFFE2E8F0);
        fg = _btnHover ? const Color(0xFF0F172A) : const Color(0xFF334155);
      }
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (!_btnHover) {
          setState(() => _btnHover = true);
        }
      },
      onExit: (_) {
        if (_btnHover) {
          setState(() => _btnHover = false);
        }
      },
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          hoverColor: Colors.transparent,
          highlightColor: Colors.transparent,
          splashColor: Colors.transparent,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: widget.height,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: border, width: 1),
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.icon != null) ...[
                  Icon(widget.icon, size: 12.5, color: fg),
                  const SizedBox(width: 4.5),
                ],
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PeerIconActionButton extends StatefulWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  final double height;

  const _PeerIconActionButton({
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.height = 30,
  });

  @override
  State<_PeerIconActionButton> createState() => _PeerIconActionButtonState();
}

class _PeerIconActionButtonState extends State<_PeerIconActionButton> {
  bool _btnHover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color bg;
    final Color border;
    final Color iconColor;

    if (isDark) {
      bg = _btnHover ? const Color(0xFF283244) : const Color(0xFF1E2533);
      border = _btnHover ? const Color(0xFF3E4C66) : const Color(0xFF2E384D);
      iconColor = _btnHover ? Colors.white : const Color(0xFFCBD5E1);
    } else {
      bg = _btnHover ? const Color(0xFFEFF6FF) : const Color(0xFFF8FAFC);
      border = _btnHover ? const Color(0xFFBFDBFE) : const Color(0xFFE2E8F0);
      iconColor = _btnHover ? const Color(0xFF1D4ED8) : const Color(0xFF475569);
    }

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (!_btnHover) {
            setState(() => _btnHover = true);
          }
        },
        onExit: (_) {
          if (_btnHover) {
            setState(() => _btnHover = false);
          }
        },
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(7),
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashColor: Colors.transparent,
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: widget.height,
              height: widget.height,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: border, width: 1),
              ),
              alignment: Alignment.center,
              child: Icon(
                widget.icon,
                size: 14,
                color: iconColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MoreActionButton extends StatefulWidget {
  final bool invert;
  final VoidCallback? onTap;

  const _MoreActionButton({required this.invert, this.onTap});

  @override
  State<_MoreActionButton> createState() => _MoreActionButtonState();
}

class _MoreActionButtonState extends State<_MoreActionButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final mutedColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          hoverColor: Colors.transparent,
          highlightColor: Colors.transparent,
          splashColor: Colors.transparent,
          onTap: widget.onTap ?? () {},
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              color: _hover ? primary.withOpacity(0.12) : Colors.transparent,
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.more_vert_rounded,
              size: 16,
              color: _hover ? primary : mutedColor,
            ),
          ),
        ),
      ),
    );
  }
}

class TagPainter extends CustomPainter {
  final double radius;
  late final List<Color> colors;

  TagPainter({required this.radius, required List<Color> colors}) {
    this.colors = colors.reversed.toList();
  }

  @override
  void paint(Canvas canvas, Size size) {
    double x = 0;
    double y = radius;
    for (int i = 0; i < colors.length; i++) {
      Paint paint = Paint();
      paint.color = colors[i];
      x -= radius + 1;
      if (i == colors.length - 1) {
        canvas.drawCircle(Offset(x, y), radius, paint);
      } else {
        Path path = Path();
        path.addArc(Rect.fromCircle(center: Offset(x, y), radius: radius),
            math.pi * 4 / 3, math.pi * 4 / 3);
        path.addArc(
            Rect.fromCircle(center: Offset(x - radius, y), radius: radius),
            math.pi * 5 / 3,
            math.pi * 2 / 3);
        path.fillType = PathFillType.evenOdd;
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) {
    return true;
  }
}

void connectInPeerTab(BuildContext context, Peer peer, PeerTabIndex tab,
    {String? targetId,
    bool isFileTransfer = false,
    bool isViewCamera = false,
    bool isTcpTunneling = false,
    bool isRDP = false,
    bool isTerminal = false,
    String loginMethod = ''}) async {
  if (isLocalPeerId(peer.id) ||
      (targetId != null && isLocalPeerId(targetId))) {
    BotToast.showText(text: '当前设备不能连接自身');
    return;
  }
  if (peer is AccountPeer) {
    final scope = isFileTransfer
        ? 4
        : isTerminal
            ? 8
            : (isTcpTunneling || isRDP)
                ? 16
                : 1;
    if (!peer.permits(scope)) {
      final channels = [
        if (peer.permits(4)) '文件传输',
        if (peer.permits(8) && !isTerminalMenuHidden()) '终端',
        if (isDesktop && peer.permits(16) && !isTcpTunnelingMenuHidden())
          'TCP 隧道',
      ];
      BotToast.showText(
          text: channels.isEmpty
              ? '没有此连接权限或共享已过期'
              : '没有此连接权限，请从更多菜单选择${channels.join('、')}');
      return;
    }
  }
  var password = '';
  bool isSharedPassword = false;
  if (tab == PeerTabIndex.ab) {
    // If recent peer's alias is empty, set it to ab's alias
    // Because the platform is not set, it may not take effect, but it is more important not to display if the connection is not successful
    if (peer.alias.isNotEmpty &&
        (await bind.mainGetPeerOption(id: peer.id, key: "alias")).isEmpty) {
      await bind.mainSetPeerAlias(
        id: peer.id,
        alias: peer.alias,
      );
    }
    if (!gFFI.abModel.current.isPersonal()) {
      if (peer.password.isNotEmpty) {
        password = peer.password;
        isSharedPassword = true;
      }
      if (password.isEmpty) {
        final abPassword = gFFI.abModel.getdefaultSharedPassword();
        if (abPassword != null) {
          password = abPassword;
          isSharedPassword = true;
        }
      }
    }
  }
  connect(context, targetId ?? peer.id,
      loginMethod: loginMethod,
      password: password,
      isSharedPassword: isSharedPassword,
      isFileTransfer: isFileTransfer,
      isTerminal: isTerminal,
      isViewCamera: isViewCamera,
      isTcpTunneling: isTcpTunneling,
      isRDP: isRDP);
}
