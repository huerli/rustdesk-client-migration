// main window right pane

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/popup_menu.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';
import 'package:flutter_hbb/models/peer_model.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/peer_tab_page.dart';
import '../../common/widgets/autocomplete.dart';
import '../../models/platform_model.dart';
import '../../desktop/widgets/material_mod_popup_menu.dart' as mod_menu;

class OnlineStatusWidget extends StatefulWidget {
  const OnlineStatusWidget({
    Key? key,
    this.onSvcStatusChanged,
    this.onOpenNetwork,
    this.compact = false,
  }) : super(key: key);

  final VoidCallback? onSvcStatusChanged;
  final VoidCallback? onOpenNetwork;
  final bool compact;

  @override
  State<OnlineStatusWidget> createState() => _OnlineStatusWidgetState();
}

/// State for the connection page.
class _OnlineStatusWidgetState extends State<OnlineStatusWidget> {
  final _svcStopped = Get.find<RxBool>(tag: 'stop-service');
  Timer? _updateTimer;

  double get em => widget.compact ? 12.0 : 14.0;
  double? get height =>
      (widget.compact || bind.isIncomingOnly()) ? null : em * 3;

  @override
  void initState() {
    super.initState();
    _updateTimer = periodic_immediate(const Duration(seconds: 1), () async {
      await updateStatus();
    });
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    super.dispose();
  }

  Color _dotColor() {
    if (_svcStopped.value ||
        stateGlobal.svcStatus.value == SvcStatus.connecting) {
      return kColorWarn;
    }
    if (stateGlobal.svcStatus.value == SvcStatus.ready) {
      return const Color(0xFF10B981);
    }
    return const Color(0xFFEF4444);
  }

  String _statusText() {
    if (_svcStopped.value) {
      return translate("Service is not running");
    }
    if (stateGlobal.svcStatus.value == SvcStatus.connecting) {
      return translate("connecting_status");
    }
    if (stateGlobal.svcStatus.value == SvcStatus.notReady) {
      return translate("not_ready_status");
    }
    return translate('Ready');
  }

  @override
  Widget build(BuildContext context) {
    final isIncomingOnly = bind.isIncomingOnly();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final secondaryColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
    final compactTextColor =
        isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155);

    Widget startServiceWidget() {
      if (!_svcStopped.value) {
        return const SizedBox.shrink();
      }
      if (widget.compact) {
        return Padding(
          padding: EdgeInsets.only(left: isIncomingOnly ? 0 : 8),
          child: _StartServicePillButton(
            onTap: () async {
              await start_service(true);
            },
          ),
        );
      }
      return InkWell(
        onTap: () async {
          await start_service(true);
        },
        child: Text(
          translate("Start service"),
          style: TextStyle(
            decoration: TextDecoration.underline,
            fontSize: em,
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      ).marginOnly(left: em);
    }

    Widget statusDot() {
      final color = _dotColor();
      final dotSize = widget.compact ? 7.5 : 8.0;
      return Container(
        height: dotSize,
        width: dotSize,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color,
          boxShadow: stateGlobal.svcStatus.value == SvcStatus.ready &&
                  !_svcStopped.value
              ? [
                  BoxShadow(
                    color: color.withOpacity(0.24),
                    spreadRadius: 2.5,
                  ),
                ]
              : null,
        ),
      );
    }

    Widget basicWidget() {
      if (widget.compact) {
        widget.onSvcStatusChanged?.call();
        final statusText = _statusText();
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            statusDot(),
            const SizedBox(width: 7),
            Expanded(
              child: Tooltip(
                message: widget.onOpenNetwork == null
                    ? statusText
                    : [statusText, translate('Network')].join(' · '),
                waitDuration: const Duration(milliseconds: 600),
                child: InkWell(
                  onTap: widget.onOpenNetwork,
                  borderRadius: BorderRadius.circular(4),
                  child: Text(
                    statusText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: compactTextColor,
                    ),
                  ),
                ),
              ),
            ),
            if (!isIncomingOnly && _svcStopped.value) startServiceWidget(),
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          statusDot().marginSymmetric(horizontal: em),
          SizedBox(
            width: isIncomingOnly ? 226 : null,
            child: _buildConnStatusMsg(color: secondaryColor),
          ),
          if (!isIncomingOnly) startServiceWidget(),
        ],
      );
    }

    return SizedBox(
      height: height,
      child: Obx(() => isIncomingOnly
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                basicWidget(),
                if (_svcStopped.value)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: startServiceWidget(),
                  ).marginOnly(top: 6.0, left: widget.compact ? 0.0 : 22.0),
              ],
            )
          : basicWidget()),
    ).paddingOnly(right: isIncomingOnly && !widget.compact ? 8 : 0);
  }

  Widget _buildConnStatusMsg({Color? color}) {
    widget.onSvcStatusChanged?.call();
    return Text(
      _statusText(),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: em,
        fontWeight: FontWeight.w500,
        color: color,
      ),
    );
  }

  Future<void> updateStatus() async {
    try {
      final status =
          jsonDecode(await bind.mainGetConnectStatus()) as Map<String, dynamic>;
      final statusNum = status['status_num'] as int;
      if (statusNum == 0) {
        stateGlobal.svcStatus.value = SvcStatus.connecting;
      } else if (statusNum == -1) {
        stateGlobal.svcStatus.value = SvcStatus.notReady;
      } else if (statusNum == 1) {
        stateGlobal.svcStatus.value = SvcStatus.ready;
      } else {
        stateGlobal.svcStatus.value = SvcStatus.notReady;
      }
      try {
        stateGlobal.videoConnCount.value = status['video_conn_count'] as int;
      } catch (_) {}
    } catch (_) {}
  }
}

/// Connection page for connecting to a remote peer.
class ConnectionPage extends StatefulWidget {
  final FocusNode connectionFocus;
  const ConnectionPage({super.key, required this.connectionFocus});

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

/// State for the connection page.
class _ConnectionPageState extends State<ConnectionPage>
    with SingleTickerProviderStateMixin, WindowListener {
  /// Controller for the id input bar.
  final _idController = IDTextEditingController();

  final RxBool _idInputFocused = false.obs;
  FocusNode get _idFocusNode => widget.connectionFocus;
  final TextEditingController _idEditingController = TextEditingController();

  String selectedConnectionType = 'Connect';

  bool isWindowMinimized = false;

  final AllPeersLoader _allPeersLoader = AllPeersLoader();

  // https://github.com/flutter/flutter/issues/157244
  Iterable<Peer> _autocompleteOpts = [];

  final _menuOpen = false.obs;

  @override
  void initState() {
    super.initState();
    _allPeersLoader.init(setState);
    _idFocusNode.addListener(onFocusChanged);
    if (_idController.text.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final lastRemoteId = await bind.mainGetLastRemoteId();
        if (!mounted ||
            _idFocusNode.hasFocus ||
            _idController.text.isNotEmpty) {
          return;
        }
        if (lastRemoteId != _idController.id) {
          setState(() {
            _idController.id = lastRemoteId;
          });
        }
      });
    }
    Get.put<TextEditingController>(_idEditingController);
    Get.put<IDTextEditingController>(_idController);
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    _idController.dispose();
    windowManager.removeListener(this);
    _allPeersLoader.clear();
    _idFocusNode.removeListener(onFocusChanged);
    _idEditingController.dispose();
    if (Get.isRegistered<IDTextEditingController>()) {
      Get.delete<IDTextEditingController>();
    }
    if (Get.isRegistered<TextEditingController>()) {
      Get.delete<TextEditingController>();
    }
    super.dispose();
  }

  @override
  void onWindowEvent(String eventName) {
    super.onWindowEvent(eventName);
    if (eventName == 'minimize') {
      isWindowMinimized = true;
    } else if (eventName == 'maximize' || eventName == 'restore') {
      if (isWindowMinimized && isWindows) {
        // windows can't update when minimized.
        Get.forceAppUpdate();
      }
      isWindowMinimized = false;
    }
  }

  @override
  void onWindowEnterFullScreen() {
    // Remove edge border by setting the value to zero.
    stateGlobal.resizeEdgeSize.value = 0;
  }

  @override
  void onWindowLeaveFullScreen() {
    // Restore edge border to default edge size.
    stateGlobal.resizeEdgeSize.value = stateGlobal.isMaximized.isTrue
        ? kMaximizeEdgeSize
        : windowResizeEdgeSize;
  }

  @override
  void onWindowClose() {
    super.onWindowClose();
    bind.mainOnMainWindowClose();
  }

  void onFocusChanged() {
    _idInputFocused.value = _idFocusNode.hasFocus;
    if (_idFocusNode.hasFocus) {
      if (_allPeersLoader.needLoad) {
        _allPeersLoader.getAllPeers();
      }

      final textLength = _idEditingController.value.text.length;
      // Select all to facilitate removing text, just following the behavior of address input of chrome.
      _idEditingController.selection =
          TextSelection(baseOffset: 0, extentOffset: textLength);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _buildRemoteIDTextField(context),
        const SizedBox(height: 10),
        const Expanded(child: PeerTabPage()),
      ],
    );
  }

  /// Callback for the connect button.
  /// Connects to the selected peer.
  void onConnect(
      {bool isFileTransfer = false,
      bool isViewCamera = false,
      bool isTerminal = false,
      bool isTcpTunneling = false}) {
    var id = _idController.id;
    if (id.trim().isEmpty) {
      _idFocusNode.requestFocus();
      return;
    }
    connect(context, id,
        isFileTransfer: isFileTransfer,
        isViewCamera: isViewCamera,
        isTerminal: isTerminal,
        isTcpTunneling: isTcpTunneling);
  }

  MenuEntrySubMenu<String> _requestApprovalMenu(BuildContext context) {
    MenuEntryButton<String> action(
      String title,
      IconData icon, {
      bool isFileTransfer = false,
      bool isViewCamera = false,
      bool isTerminal = false,
      bool isTcpTunneling = false,
    }) =>
        MenuEntryButton<String>(
          icon: icon,
          childBuilder: (style) => Text(
            translate(title),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
          proc: () => connect(context, _idController.id,
              loginMethod: 'request-approval',
              isFileTransfer: isFileTransfer,
              isViewCamera: isViewCamera,
              isTerminal: isTerminal,
              isTcpTunneling: isTcpTunneling),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          dismissOnClicked: true,
        );

    return MenuEntrySubMenu<String>(
      text: translate('Request approval'),
      icon: Icons.verified_user_outlined,
      dismissParentOnCanceled: true,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      arrowScale: MenuConfig.iconScale,
      entries: [
        action('Connect', Icons.desktop_windows_rounded),
        action('Transfer file', Icons.folder_open_rounded,
            isFileTransfer: true),
        if (!isViewCameraMenuHidden())
          action('View camera', Icons.videocam_outlined, isViewCamera: true),
        if (!isTerminalMenuHidden())
          action('Terminal', Icons.terminal_rounded, isTerminal: true),
        if (isDesktop && !isTcpTunnelingMenuHidden())
          action('TCP tunneling', Icons.swap_horiz_rounded,
              isTcpTunneling: true),
      ],
    );
  }

  /// UI for the responsive Quick Connect bar.
  Widget _buildRemoteIDTextField(BuildContext context) {
    final theme = Theme.of(context);
    final p = ClientPalette.of(context);
    final isDark = p.dark;
    final primary = theme.colorScheme.primary;
    final borderColor = p.strongBorder;
    final titleColor = p.title;

    return LayoutBuilder(
      builder: (context, constraints) {
        final hPad = constraints.maxWidth < 500 ? 12.0 : 16.0;
        final showLabel = constraints.maxWidth >= 560;
        final stackButtons = constraints.maxWidth < 310;
        final optionsMaxWidth =
            min(380.0, max(180.0, constraints.maxWidth - hPad * 2));

        final autocompleteField = RawAutocomplete<Peer>(
          optionsBuilder: (TextEditingValue textEditingValue) {
            if (textEditingValue.text == '') {
              _autocompleteOpts = const Iterable<Peer>.empty();
            } else if (_allPeersLoader.peers.isEmpty &&
                !_allPeersLoader.isPeersLoaded) {
              Peer emptyPeer = Peer(
                id: '',
                username: '',
                hostname: '',
                alias: '',
                platform: '',
                tags: [],
                hash: '',
                password: '',
                forceAlwaysRelay: false,
                rdpPort: '',
                rdpUsername: '',
                loginName: '',
                device_group_name: '',
                note: '',
              );
              _autocompleteOpts = [emptyPeer];
            } else {
              String textWithoutSpaces =
                  textEditingValue.text.replaceAll(" ", "");
              if (int.tryParse(textWithoutSpaces) != null) {
                textEditingValue = TextEditingValue(
                  text: textWithoutSpaces,
                  selection: textEditingValue.selection,
                );
              }
              String textToFind = textEditingValue.text.toLowerCase();
              _autocompleteOpts = _allPeersLoader.peers
                  .where((peer) =>
                      peer.id.toLowerCase().contains(textToFind) ||
                      peer.username.toLowerCase().contains(textToFind) ||
                      peer.hostname.toLowerCase().contains(textToFind) ||
                      peer.alias.toLowerCase().contains(textToFind))
                  .toList();
              _allPeersLoader.queryOnlines(_autocompleteOpts);
            }
            return _autocompleteOpts;
          },
          focusNode: _idFocusNode,
          textEditingController: _idEditingController,
          fieldViewBuilder: (
            BuildContext context,
            TextEditingController fieldTextEditingController,
            FocusNode fieldFocusNode,
            VoidCallback onFieldSubmitted,
          ) {
            updateTextAndPreserveSelection(
                fieldTextEditingController, _idController.text);
            return ValueListenableBuilder<TextEditingValue>(
              valueListenable: fieldTextEditingController,
              builder: (context, value, _) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: TextField(
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.visiblePassword,
                        focusNode: fieldFocusNode,
                        textAlignVertical: TextAlignVertical.center,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: titleColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                        maxLines: 1,
                        cursorColor: primary,
                        decoration: InputDecoration(
                          filled: false,
                          fillColor: Colors.transparent,
                          hoverColor: Colors.transparent,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          isDense: true,
                          counterText: '',
                          hintText: translate('Enter Remote ID'),
                          hintStyle: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: theme.hintColor,
                          ),
                          contentPadding: EdgeInsets.symmetric(
                            vertical: stackButtons ? 6 : 8,
                          ),
                        ),
                        controller: fieldTextEditingController,
                        inputFormatters: [IDTextInputFormatter()],
                        onChanged: (v) {
                          _idController.id = v;
                        },
                        onSubmitted: (_) {
                          onConnect();
                        },
                      ).workaroundFreezeLinuxMint(),
                    ),
                    if (value.text.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: SizedBox(
                          width: 26,
                          height: 26,
                          child: Material(
                            color: Colors.transparent,
                            borderRadius: BorderRadius.circular(6),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(6),
                              hoverColor: p.controlHover,
                              onTap: () {
                                setState(() {
                                  _idController.id = '';
                                  fieldTextEditingController.clear();
                                });
                              },
                              child: Tooltip(
                                message: translate('Clear'),
                                child: Center(
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 14.5,
                                    color: p.muted,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            );
          },
          onSelected: (option) {
            setState(() {
              _idController.id = option.id;
              FocusScope.of(context).unfocus();
            });
          },
          optionsViewBuilder: (BuildContext context,
              AutocompleteOnSelected<Peer> onSelected, Iterable<Peer> options) {
            options = _autocompleteOpts;
            double maxHeight = options.length * 50;
            if (options.length == 1) {
              maxHeight = 52;
            } else if (options.length == 3) {
              maxHeight = 146;
            } else if (options.length == 4) {
              maxHeight = 193;
            }
            maxHeight = maxHeight.clamp(0, 200);

            return Align(
              alignment: Alignment.topLeft,
              child: Container(
                margin: const EdgeInsets.only(top: 8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.22),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Material(
                    elevation: 4,
                    color: theme.cardColor,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: maxHeight,
                        maxWidth: optionsMaxWidth,
                      ),
                      child: _allPeersLoader.peers.isEmpty &&
                              !_allPeersLoader.isPeersLoaded
                          ? const SizedBox(
                              height: 80,
                              child: Center(
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: ListView(
                                children: options
                                    .map((peer) => AutocompletePeerTile(
                                        onSelect: () => onSelected(peer),
                                        peer: peer))
                                    .toList(),
                              ),
                            ),
                    ),
                  ),
                ),
              ),
            );
          },
        );

        Widget buildSplitConnectButton({
          required bool expandPrimary,
          required double buttonHeight,
          EdgeInsetsGeometry margin = EdgeInsets.zero,
        }) {
          const radius = 7.0;
          final connectButton = InkWell(
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(radius),
              bottomLeft: Radius.circular(radius),
            ),
            hoverColor: Colors.black.withOpacity(0.10),
            highlightColor: Colors.black.withOpacity(0.14),
            splashColor: Colors.white.withOpacity(0.16),
            onTap: () {
              onConnect();
            },
            child: Container(
              height: buttonHeight,
              padding: const EdgeInsets.symmetric(horizontal: 13),
              alignment: Alignment.center,
              child: Text(
                translate("Connect"),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          );

          return Padding(
            padding: margin,
            child: Material(
              color: isDark ? DesktopPalette.accent : primary,
              borderRadius: BorderRadius.circular(radius),
              clipBehavior: Clip.antiAlias,
              child: SizedBox(
                height: buttonHeight,
                child: Row(
                  mainAxisSize:
                      expandPrimary ? MainAxisSize.max : MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (expandPrimary)
                      Expanded(child: connectButton)
                    else
                      connectButton,
                    Container(
                      width: 1,
                      height: buttonHeight - 12,
                      color: Colors.white24,
                    ),
                    Builder(
                      builder: (btnContext) {
                        var offset = Offset.zero;
                        return InkWell(
                          borderRadius: const BorderRadius.only(
                            topRight: Radius.circular(radius),
                            bottomRight: Radius.circular(radius),
                          ),
                          hoverColor: Colors.black.withOpacity(0.10),
                          highlightColor: Colors.black.withOpacity(0.14),
                          splashColor: Colors.white.withOpacity(0.16),
                          onTapDown: (e) {
                            offset = e.globalPosition;
                          },
                          onTap: () async {
                            _menuOpen.value = true;
                            double x = offset.dx;
                            double y = offset.dy;
                            final renderBox =
                                btnContext.findRenderObject() as RenderBox?;
                            if (renderBox != null) {
                              final bottomRight = renderBox.localToGlobal(
                                Offset(renderBox.size.width,
                                    renderBox.size.height + 4),
                              );
                              x = bottomRight.dx;
                              y = bottomRight.dy;
                            }
                            try {
                              await mod_menu.showMenu(
                                context: context,
                                position: RelativeRect.fromLTRB(x, y, x, y),
                                constraints: const BoxConstraints(
                                  minWidth: 188,
                                  maxWidth: 260,
                                ),
                                items: [
                                  (
                                    'Transfer file',
                                    Icons.folder_open_rounded,
                                    () => onConnect(isFileTransfer: true)
                                  ),
                                  if (!isViewCameraMenuHidden())
                                    (
                                      'View camera',
                                      Icons.videocam_outlined,
                                      () => onConnect(isViewCamera: true)
                                    ),
                                  if (!isTerminalMenuHidden())
                                    (
                                      'Terminal',
                                      Icons.terminal_rounded,
                                      () => onConnect(isTerminal: true)
                                    ),
                                  if (isDesktop && !isTcpTunnelingMenuHidden())
                                    (
                                      'TCP tunneling',
                                      Icons.swap_horiz_rounded,
                                      () => onConnect(isTcpTunneling: true)
                                    ),
                                ]
                                    .map<MenuEntryBase<String>>(
                                        (e) => MenuEntryButton<String>(
                                              icon: e.$2,
                                              childBuilder:
                                                  (TextStyle? style) => Text(
                                                translate(e.$1),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: style,
                                              ),
                                              proc: () => e.$3(),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 10),
                                              dismissOnClicked: true,
                                            ))
                                    .followedBy([
                                      MenuEntryDivider<String>(),
                                      _requestApprovalMenu(context),
                                    ])
                                    .map((e) => e.build(
                                        context,
                                        MenuConfig(
                                            commonColor: CustomPopupMenuTheme
                                                .commonColor,
                                            height: CustomPopupMenuTheme.height,
                                            dividerHeight: CustomPopupMenuTheme
                                                .dividerHeight)))
                                    .expand((i) => i)
                                    .toList(),
                              );
                            } finally {
                              _menuOpen.value = false;
                            }
                          },
                          child: SizedBox(
                            width: 28,
                            height: buttonHeight,
                            child: Center(
                              child: Obx(() => Transform.rotate(
                                    angle: _menuOpen.value ? pi : 0,
                                    child: const Icon(
                                      Icons.keyboard_arrow_down_rounded,
                                      size: 17,
                                      color: Colors.white,
                                    ),
                                  )),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        Widget buildInputCard({
          required double height,
          required Widget child,
        }) {
          return Obx(() {
            final focused = _idInputFocused.value;
            return AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              height: height,
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: focused ? p.brand : borderColor,
                  width: focused ? 1.5 : 1,
                ),
                boxShadow: focused
                    ? [
                        BoxShadow(
                          color: p.brand.withOpacity(isDark ? 0.22 : 0.14),
                          blurRadius: 0,
                          spreadRadius: 2,
                        ),
                      ]
                    : (isDark
                        ? null
                        : const [
                            BoxShadow(
                              color: Color(0x0A0F172A),
                              blurRadius: 6,
                              offset: Offset(0, 1),
                            ),
                          ]),
              ),
              child: child,
            );
          });
        }

        final leadingPrefix = GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => _idFocusNode.requestFocus(),
          child: Container(
            height: stackButtons ? 26 : 30,
            margin: EdgeInsets.only(
              left: stackButtons ? 5 : 5,
              right: showLabel ? 10 : 8,
            ),
            padding: EdgeInsets.symmetric(horizontal: showLabel ? 9 : 7),
            decoration: BoxDecoration(
              color: p.primaryBg,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: p.primaryBorder, width: 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  Icons.desktop_windows_rounded,
                  size: 14.5,
                  color: p.primaryFg,
                ),
                if (showLabel) ...[
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 180),
                    child: Text(
                      translate('Control Remote Desktop'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: p.primaryFg,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );

        return Padding(
          padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 0),
          child: stackButtons
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    buildInputCard(
                      height: 36,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          leadingPrefix,
                          Expanded(child: autocompleteField),
                          const SizedBox(width: 4),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    buildSplitConnectButton(
                      expandPrimary: true,
                      buttonHeight: 34,
                    ),
                  ],
                )
              : buildInputCard(
                  height: 42,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      leadingPrefix,
                      Expanded(child: autocompleteField),
                      const SizedBox(width: 4),
                      buildSplitConnectButton(
                        expandPrimary: false,
                        buttonHeight: 32,
                        margin: const EdgeInsets.only(right: 5),
                      ),
                    ],
                  ),
                ),
        );
      },
    );
  }
}

class _StartServicePillButton extends StatefulWidget {
  const _StartServicePillButton({required this.onTap});

  final VoidCallback onTap;

  @override
  State<_StartServicePillButton> createState() =>
      _StartServicePillButtonState();
}

class _StartServicePillButtonState extends State<_StartServicePillButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark
        ? (_hover ? const Color(0x472563EB) : const Color(0x332563EB))
        : (_hover ? const Color(0xFFDBEAFE) : const Color(0xFFEFF6FF));
    final border = isDark ? const Color(0x663B82F6) : const Color(0xFFBFDBFE);
    final fg = isDark ? const Color(0xFF93C5FD) : const Color(0xFF1D4ED8);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Container(
        height: 24,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: border, width: 1),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashColor: Colors.transparent,
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Center(
                child: Text(
                  translate("Start service"),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
