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
import '../../common/widgets/peer_tab_page.dart';
import '../../common/widgets/autocomplete.dart';
import '../../models/platform_model.dart';
import '../../desktop/widgets/material_mod_popup_menu.dart' as mod_menu;

class OnlineStatusWidget extends StatefulWidget {
  const OnlineStatusWidget({
    Key? key,
    this.onSvcStatusChanged,
    this.compact = false,
  }) : super(key: key);

  final VoidCallback? onSvcStatusChanged;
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

  @override
  Widget build(BuildContext context) {
    final isIncomingOnly = bind.isIncomingOnly();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final secondaryColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);

    Widget startServiceWidget() => Offstage(
          offstage: !_svcStopped.value,
          child: InkWell(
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
          ).marginOnly(left: widget.compact ? 6 : em),
        );

    Widget statusDot() {
      final color = _dotColor();
      return Container(
        height: 8,
        width: 8,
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
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            statusDot(),
            const SizedBox(width: 8),
            Expanded(
              child: _buildConnStatusMsg(color: secondaryColor),
            ),
            if (!isIncomingOnly) startServiceWidget(),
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
                  ).marginOnly(top: 4.0, left: widget.compact ? 10.0 : 22.0),
              ],
            )
          : basicWidget()),
    ).paddingOnly(right: isIncomingOnly && !widget.compact ? 8 : 0);
  }

  Widget _buildConnStatusMsg({Color? color}) {
    widget.onSvcStatusChanged?.call();
    return Text(
      _svcStopped.value
          ? translate("Service is not running")
          : stateGlobal.svcStatus.value == SvcStatus.connecting
              ? translate("connecting_status")
              : stateGlobal.svcStatus.value == SvcStatus.notReady
                  ? translate("not_ready_status")
                  : translate('Ready'),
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
  const ConnectionPage({Key? key}) : super(key: key);

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

/// State for the connection page.
class _ConnectionPageState extends State<ConnectionPage>
    with SingleTickerProviderStateMixin, WindowListener {
  /// Controller for the id input bar.
  final _idController = IDTextEditingController();

  final RxBool _idInputFocused = false.obs;
  final FocusNode _idFocusNode = FocusNode();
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
    _idFocusNode.dispose();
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

  /// UI for the horizontal single-row Quick Connect bar.
  Widget _buildRemoteIDTextField(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final borderColor =
        isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
    final inputBorderColor =
        isDark ? const Color(0xFF374258) : const Color(0xFFCBD5E1);
    final inputBgColor =
        isDark ? const Color(0xFF11151D) : const Color(0xFFF4F7FB);
    final titleColor =
        isDark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: theme.cardColor,
        border: Border(bottom: BorderSide(color: borderColor, width: 1)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            Icons.desktop_windows_rounded,
            size: 18,
            color: primary,
          ),
          const SizedBox(width: 8),
          Text(
            translate('Control Remote Desktop'),
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: titleColor,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: SizedBox(
              height: 36,
              child: RawAutocomplete<Peer>(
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
                  final baseBorder = OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: inputBorderColor, width: 1),
                  );
                  final focusedBorder = OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: primary, width: 1.5),
                  );
                  return ValueListenableBuilder<TextEditingValue>(
                    valueListenable: fieldTextEditingController,
                    builder: (context, value, _) {
                      return Obx(() => TextField(
                            autocorrect: false,
                            enableSuggestions: false,
                            keyboardType: TextInputType.visiblePassword,
                            focusNode: fieldFocusNode,
                            textAlignVertical: TextAlignVertical.center,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: titleColor,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                            maxLines: 1,
                            cursorColor: primary,
                            decoration: InputDecoration(
                              filled: true,
                              fillColor: _idInputFocused.value
                                  ? theme.cardColor
                                  : inputBgColor,
                              isDense: true,
                              counterText: '',
                              hintText: _idInputFocused.value
                                  ? null
                                  : translate('Enter Remote ID'),
                              hintStyle: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: theme.hintColor,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              border: baseBorder,
                              enabledBorder: baseBorder,
                              focusedBorder: focusedBorder,
                              suffixIcon: value.text.isNotEmpty
                                  ? IconButton(
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                        minWidth: 30,
                                        minHeight: 30,
                                      ),
                                      splashRadius: 14,
                                      tooltip: translate('Clear'),
                                      icon: Icon(
                                        Icons.close_rounded,
                                        size: 16,
                                        color: theme.hintColor,
                                      ),
                                      onPressed: () {
                                        setState(() {
                                          _idController.id = '';
                                          fieldTextEditingController.clear();
                                        });
                                      },
                                    )
                                  : null,
                            ),
                            controller: fieldTextEditingController,
                            inputFormatters: [IDTextInputFormatter()],
                            onChanged: (v) {
                              _idController.id = v;
                            },
                            onSubmitted: (_) {
                              onConnect();
                            },
                          ).workaroundFreezeLinuxMint());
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
                    AutocompleteOnSelected<Peer> onSelected,
                    Iterable<Peer> options) {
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
                      margin: const EdgeInsets.only(top: 4),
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
                              maxWidth: 380,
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
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            height: 36,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 36,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: primary,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      minimumSize: const Size(0, 36),
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.only(
                          topLeft: Radius.circular(8),
                          bottomLeft: Radius.circular(8),
                        ),
                      ),
                    ),
                    onPressed: () {
                      onConnect();
                    },
                    child: Text(
                      translate("Connect"),
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                Container(
                  width: 1,
                  height: 36,
                  color: primary,
                  child: Center(
                    child: Container(
                      width: 1,
                      height: 20,
                      color: Colors.white24,
                    ),
                  ),
                ),
                Builder(
                  builder: (btnContext) {
                    var offset = Offset.zero;
                    return Material(
                      color: primary,
                      borderRadius: const BorderRadius.only(
                        topRight: Radius.circular(8),
                        bottomRight: Radius.circular(8),
                      ),
                      child: InkWell(
                        borderRadius: const BorderRadius.only(
                          topRight: Radius.circular(8),
                          bottomRight: Radius.circular(8),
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
                          await mod_menu
                              .showMenu(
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
                                          childBuilder: (TextStyle? style) =>
                                              Text(
                                            translate(e.$1),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: style,
                                          ),
                                          proc: () => e.$3(),
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 10),
                                          dismissOnClicked: true,
                                        ))
                                .followedBy([
                                  MenuEntryDivider<String>(),
                                  _requestApprovalMenu(context),
                                ])
                                .map((e) => e.build(
                                    context,
                                    const MenuConfig(
                                        commonColor:
                                            CustomPopupMenuTheme.commonColor,
                                        height: CustomPopupMenuTheme.height,
                                        dividerHeight: CustomPopupMenuTheme
                                            .dividerHeight)))
                                .expand((i) => i)
                                .toList(),
                          )
                              .then((_) {
                            _menuOpen.value = false;
                          });
                        },
                        child: SizedBox(
                          width: 32,
                          height: 36,
                          child: Center(
                            child: Obx(() => Transform.rotate(
                                  angle: _menuOpen.value ? pi : 0,
                                  child: const Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    size: 18,
                                    color: Colors.white,
                                  ),
                                )),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
