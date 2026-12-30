// Controlled-side window, from the status badge to full session management.

import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/audio_input.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/desktop/widgets/windows_cm_window_position.dart';
import 'package:flutter_hbb/main.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/cm_file_model.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:get/get.dart';
import 'package:percent_indicator/linear_percent_indicator.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/chat_page.dart';
import '../../common/widgets/client_palette.dart';
import '../widgets/material_mod_popup_menu.dart' as mod_menu;
import '../../models/file_model.dart';
import '../../models/platform_model.dart';
import '../../models/server_model.dart';

part 'macos_cm_card.dart';

/// Set only by this window's own close control, and only once the user has confirmed. Any other
/// way the window can go - a session logout closing every window, the window manager, a native
/// title-bar button this app does not draw - leaves it false, which is the honest answer:
/// nothing in that close says who asked for it. It lives at file scope because the control that
/// sets it (`ConnectionManagerState`) and the handler that reads it (`_DesktopServerPageState`)
/// are different widgets.
const MethodChannel _kLinuxHostChannel =
    MethodChannel('org.rustdesk.rustdesk/host');

bool get _macCm => isMacOS && gFFI.serverModel.cmDockedInTopBar;
bool get _supportsCmStatusBar => isLinux || isWindows || _macCm;

Future<void> _startCmWindowDragging() async {
  markCmWindowMovedByUser();
  if (isLinux) {
    try {
      final ok = await _kLinuxHostChannel.invokeMethod<bool>('startDragging');
      if (ok == true) return;
    } catch (e) {
      debugPrint('Linux host startDragging failed, falling back: $e');
    }
  }
  await windowManager.startDragging();
}

bool _cmClosedByOperator = false;

class _CmPalette extends DesktopPalette {
  _CmPalette(BuildContext context)
      : super(Theme.of(context).brightness == Brightness.dark);
  factory _CmPalette.of(BuildContext context) => _CmPalette(context);
  bool get isDark => dark;
  Color get cardBg => surface;
  Color get surfaceBg => subtleSurface;
  Color get hoverBg => controlHover;
  Color get borderStrong => strongBorder;
  Color get textPrimary => title;
  Color get textSecondary => muted;
  Color get brandBlue => dark ? const Color(0xFF3B82F6) : DesktopPalette.accent;
  Color get brandBlueHover =>
      dark ? DesktopPalette.accent : DesktopPalette.accentHover;
  Color get brandSoftBg => primaryBg;
  Color get brandSoftBorder => primaryBorder;
  Color get connectedGreen => successFg;
  Color get connectedGreenHalo => successFg.withOpacity(0.20);
  Color get pendingAmber => warningFg;
  Color get pendingSoftBg => warningBg;
  Color get pendingSoftBorder => warningBorder;
  Color get dangerRed => danger;
  Color get dangerSoftBg => dangerBg;
  Color get dangerSoftBorder => dangerBorder;
  Color get dangerHoverBg => danger.withOpacity(0.14);
}

class _PermissionItem {
  final String key;
  final IconData icon;
  final String label;
  final bool enabled;
  final ValueChanged<bool> setEnabled;

  const _PermissionItem({
    required this.key,
    required this.icon,
    required this.label,
    required this.enabled,
    required this.setEnabled,
  });
}

// The connection manager runs separately from the home page, which
// normally refreshes serverId. Read once when the wide header is mounted.
class _CmLocalId extends StatefulWidget {
  final Color color;

  const _CmLocalId({required this.color});

  @override
  State<_CmLocalId> createState() => _CmLocalIdState();
}

class _CmLocalIdState extends State<_CmLocalId> {
  final _id = bind.cmGetConfig(name: 'id');

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
        future: _id,
        builder: (context, snapshot) {
          final id = snapshot.data?.trim() ?? '';
          if (id.isEmpty) return const SizedBox.shrink();
          return Text(
            '${translate('Local ID')}  ${formatID(id)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: widget.color),
          );
        },
      );
}

class DesktopServerPage extends StatefulWidget {
  const DesktopServerPage({Key? key}) : super(key: key);

  @override
  State<DesktopServerPage> createState() => _DesktopServerPageState();
}

class _DesktopServerPageState extends State<DesktopServerPage>
    with WindowListener, AutomaticKeepAliveClientMixin {
  final tabController = gFFI.serverModel.tabController;

  _DesktopServerPageState() {
    gFFI.ffiModel.updateEventListener(gFFI.sessionId, "");
    Get.put<DesktopTabController>(tabController);
    tabController.onRemoved = (_, id) {
      onRemoveId(id);
    };
  }

  @override
  void initState() {
    windowManager.addListener(this);
    super.initState();
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowClose() {
    if (_supportsCmStatusBar) {
      _kLinuxHostChannel.invokeMethod('clearCmStatusBar').catchError((_) {});
    }
    // Other platforms keep the old behaviour exactly: the ambiguity this guards against is a
    // Linux session logout, which closes every window in the session.
    final byOperator = _cmClosedByOperator || !isLinux;
    Future.wait([
      gFFI.serverModel.closeAll(byOperator: byOperator),
      gFFI.close(),
    ]).then((_) {
      if (isMacOS) {
        RdPlatformChannel.instance.terminate();
      } else {
        windowManager.setPreventClose(false);
        windowManager.close();
      }
    });
    super.onWindowClose();
  }

  void onRemoveId(String id) {
    if (tabController.state.value.tabs.isEmpty) {
      windowManager.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: gFFI.serverModel),
        ChangeNotifierProvider.value(value: gFFI.chatModel),
      ],
      child: Consumer<ServerModel>(
        builder: (context, serverModel, child) {
          final palette = _CmPalette.of(context);
          final body = ScrollConfiguration(
            behavior:
                ScrollConfiguration.of(context).copyWith(scrollbars: false),
            child: Scaffold(
              backgroundColor: palette.cardBg,
              body: ConnectionManager(),
            ),
          );
          if (_macCm) return body;
          return isLinux
              ? buildVirtualWindowFrame(context, body)
              : workaroundWindowBorder(
                  context,
                  Container(
                    decoration: BoxDecoration(
                      color: palette.cardBg,
                      border: Border.all(color: palette.border),
                    ),
                    child: body,
                  ),
                );
        },
      ),
    );
  }

  @override
  bool get wantKeepAlive => true;
}

class ConnectionManager extends StatefulWidget {
  @override
  State<StatefulWidget> createState() => ConnectionManagerState();
}

class ConnectionManagerState extends State<ConnectionManager>
    with WidgetsBindingObserver {
  final RxBool _controlPageBlock = false.obs;
  final RxBool _sidePageBlock = false.obs;

  final Map<int, DateTime> _connectedSince = {};
  Timer? _elapsedTimer;

  bool _cardExpanded = false;
  bool _permsExpanded = false;
  static const double _warningHeight = 54;
  final _restricting = <int>{};
  bool _suppressNextBadgeTap = false;
  Size? _lastRequestedWindowSize;
  Timer? _verifyRequestSize;
  int? _lastSyncedClientId;
  bool _topBarPushInFlight = false;
  bool _topBarPushPending = false;
  Worker? _tabSelectionWorker;

  final ScrollController _sessionStripScrollController = ScrollController();
  final ScrollController _cardScrollController = ScrollController();
  final ScrollController _permsScrollController = ScrollController();

  late final bool _supportsPrivacyMode;
  late final bool _canModifyPermission;
  late final bool _hideElevateInAcceptWindow;

  void _onTabSelected(String clientIdStr) {
    final clientId = int.tryParse(clientIdStr);
    if (clientId == null) return;
    final client =
        gFFI.serverModel.clients.firstWhereOrNull((e) => e.id == clientId);
    if (client == null) return;
    gFFI.chatModel.changeCurrentKey(MessageKey(client.peerId, client.id));
    if (!_macCm && client.unreadChatMessageCount.value > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        client.unreadChatMessageCount.value = 0;
        gFFI.chatModel.showChatPage(MessageKey(client.peerId, client.id));
        if (_supportsCmStatusBar) {
          _pushLinuxTopBarState();
        }
      });
    }
    windowManager.setTitle(getWindowNameWithId(client.peerId));
    gFFI.cmFileModel.updateCurrentClientId(client.id);
    _lastSyncedClientId = client.id;
  }

  @override
  void initState() {
    super.initState();
    _supportsPrivacyMode = bind.mainSupportedPrivacyModeImpls() != '[]';
    _canModifyPermission =
        bind.mainGetBuildinOption(key: kOptionEnablePermChangeInAcceptWindow) !=
            'N';
    _hideElevateInAcceptWindow = bind.mainGetBuildinOption(
            key: kOptionHideElevateButtonInAcceptWindow) ==
        'Y';

    gFFI.serverModel.tabController.onSelected = _onTabSelected;
    gFFI.chatModel.isConnManager = true;
    gFFI.serverModel.updateClientState();
    WidgetsBinding.instance.addObserver(this);

    if (_supportsCmStatusBar) {
      _kLinuxHostChannel.setMethodCallHandler(_handleLinuxHostChannelCall);
      gFFI.serverModel.addListener(_onModelChangedForTopBar);
      gFFI.chatModel.addListener(_onModelChangedForTopBar);
      _tabSelectionWorker = ever(
        gFFI.serverModel.tabController.state,
        (_) => _pushLinuxTopBarState(),
      );
      _pushLinuxTopBarState();
    }

    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final hasAuthorizedActive =
          gFFI.serverModel.clients.any((c) => c.authorized && !c.disconnected);
      if (hasAuthorizedActive) {
        if (_supportsCmStatusBar) {
          _pushLinuxTopBarState();
        }
        if (!_supportsCmStatusBar ||
            (_macCm
                ? gFFI.serverModel.cmTopBarCardVisible
                : gFFI.serverModel.shouldShowCmWindow)) {
          setState(() {});
        }
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      if (!allowRemoteCMModification()) {
        shouldBeBlocked(_controlPageBlock, null);
        shouldBeBlocked(_sidePageBlock, null);
      }
    }
  }

  @override
  void dispose() {
    _verifyRequestSize?.cancel();
    if (_supportsCmStatusBar) {
      _kLinuxHostChannel.setMethodCallHandler(null);
      gFFI.serverModel.removeListener(_onModelChangedForTopBar);
      gFFI.chatModel.removeListener(_onModelChangedForTopBar);
      _tabSelectionWorker?.dispose();
      _tabSelectionWorker = null;
      _kLinuxHostChannel.invokeMethod('clearCmStatusBar').catchError((_) {});
    }
    if (gFFI.serverModel.tabController.onSelected == _onTabSelected) {
      gFFI.serverModel.tabController.onSelected = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _sessionStripScrollController.dispose();
    _cardScrollController.dispose();
    _permsScrollController.dispose();
    _controlPageBlock.close();
    _sidePageBlock.close();
    super.dispose();
  }

  void _syncElapsedTimers(List<Client> clients) {
    final currentIds = <int>{};
    for (final client in clients) {
      currentIds.add(client.id);
      if (client.authorized && !client.disconnected) {
        _connectedSince.putIfAbsent(client.id, () => DateTime.now());
      }
    }
    _connectedSince.removeWhere((id, _) => !currentIds.contains(id));
  }

  String _formatElapsed(Client client) {
    final since = _connectedSince[client.id];
    if (since == null) return '00:00:00';
    final elapsed = DateTime.now().difference(since);
    return formatDurationToTime(elapsed.isNegative ? Duration.zero : elapsed);
  }

  Client? _resolveActiveClient(ServerModel serverModel) {
    final clients = serverModel.clients;
    if (clients.isEmpty) return null;
    final tabState = serverModel.tabController.state.value;
    if (tabState.tabs.isNotEmpty &&
        tabState.selected >= 0 &&
        tabState.selected < tabState.tabs.length) {
      final selectedKey = tabState.tabs[tabState.selected].key;
      final matched =
          clients.firstWhereOrNull((c) => c.id.toString() == selectedKey);
      if (matched != null && (!_macCm || !matched.disconnected)) return matched;
    }
    if (_macCm) {
      return clients
              .firstWhereOrNull((c) => !c.disconnected && !c.authorized) ??
          clients.firstWhereOrNull((c) => !c.disconnected);
    }
    return clients.firstWhereOrNull((c) => !c.authorized && !c.disconnected) ??
        clients.firstWhereOrNull((c) => c.incomingVoiceCall) ??
        clients.first;
  }

  bool _supportsPermissions(Client client) {
    final type = client.type_();
    return type == ClientType.remote || type == ClientType.camera;
  }

  List<_PermissionItem> _buildPermissionItems(Client client) {
    if (client.type_() == ClientType.camera) {
      return [
        _PermissionItem(
          key: 'audio',
          icon: Icons.volume_up_rounded,
          label: translate('Enable audio'),
          enabled: client.audio,
          setEnabled: (v) => client.audio = v,
        ),
        _PermissionItem(
          key: 'recording',
          icon: Icons.videocam_rounded,
          label: translate('Enable recording session'),
          enabled: client.recording,
          setEnabled: (v) => client.recording = v,
        ),
      ];
    }
    return [
      _PermissionItem(
        key: 'keyboard',
        icon: Icons.keyboard_rounded,
        label: translate('Enable keyboard/mouse'),
        enabled: client.keyboard,
        setEnabled: (v) => client.keyboard = v,
      ),
      _PermissionItem(
        key: 'clipboard',
        icon: Icons.content_paste_rounded,
        label: translate('Enable clipboard'),
        enabled: client.clipboard,
        setEnabled: (v) => client.clipboard = v,
      ),
      _PermissionItem(
        key: 'audio',
        icon: Icons.volume_up_rounded,
        label: translate('Enable audio'),
        enabled: client.audio,
        setEnabled: (v) => client.audio = v,
      ),
      _PermissionItem(
        key: 'file',
        icon: Icons.insert_drive_file_outlined,
        label: translate('Enable file copy and paste'),
        enabled: client.file,
        setEnabled: (v) => client.file = v,
      ),
      _PermissionItem(
        key: 'restart',
        icon: Icons.restart_alt_rounded,
        label: translate('Enable remote restart'),
        enabled: client.restart,
        setEnabled: (v) => client.restart = v,
      ),
      _PermissionItem(
        key: 'shutdown',
        icon: Icons.power_settings_new_rounded,
        label: translate('Enable remote shutdown'),
        enabled: client.shutdown,
        setEnabled: (v) => client.shutdown = v,
      ),
      _PermissionItem(
        key: 'recording',
        icon: Icons.videocam_rounded,
        label: translate('Enable recording session'),
        enabled: client.recording,
        setEnabled: (v) => client.recording = v,
      ),
      if (isWindows)
        _PermissionItem(
          key: 'block_input',
          icon: Icons.block_rounded,
          label: translate('Enable blocking user input'),
          enabled: client.blockInput,
          setEnabled: (v) => client.blockInput = v,
        ),
      if (_supportsPrivacyMode)
        _PermissionItem(
          key: 'privacy_mode',
          icon: Icons.visibility_off_outlined,
          label: translate('Enable privacy mode'),
          enabled: client.privacyMode,
          setEnabled: (v) => client.privacyMode = v,
        ),
    ];
  }

  double _computePermsPanelHeight(int itemCount) {
    if (itemCount <= 0) return 0.0;
    final rows = (itemCount + 1) ~/ 2;
    return 1.0 + 8.0 + 20.0 + 6.0 + rows * 30.0 + (rows - 1) * 5.0 + 8.0;
  }

  double _computeContextualStripHeight(
    Client client,
    ServerModel serverModel,
    bool canElevate,
  ) {
    if (!client.authorized || client.disconnected) return 0.0;
    if (client.incomingVoiceCall) return 38.0;
    if (client.inVoiceCall) return 38.0;
    final showElevation = canElevate &&
        serverModel.showElevation &&
        client.type_() == ClientType.remote;
    if (client.fromSwitch || showElevation) return 36.0;
    return 0.0;
  }

  double _computeBottomBarHeight(Client client) {
    if (!client.authorized && !client.disconnected) return 66.0;
    return 42.0;
  }

  void _onModelChangedForTopBar() {
    if (!mounted || !_supportsCmStatusBar) return;
    _pushLinuxTopBarState();
  }

  String _truncateTopBarName(String raw) {
    final trimmed = raw.trim();
    final runes = trimmed.runes.toList();
    if (runes.length <= 16) return trimmed;
    return '${String.fromCharCodes(runes.take(15))}…';
  }

  Size _computeExpandedCardSize({
    required Client activeClient,
    required ServerModel serverModel,
    required List<_PermissionItem> permItems,
    required bool showPermsPanel,
    required bool showSessionStrip,
    required bool canElevate,
  }) {
    double height = isWindows ? 8.0 : 3.0;
    if (showSessionStrip) {
      height += 30.0;
    }
    height += 46.0;
    if (!activeClient.authorized && !activeClient.disconnected) {
      height += _warningHeight;
    }
    if (showPermsPanel) {
      height += _computePermsPanelHeight(permItems.length);
    }
    height += _computeContextualStripHeight(
      activeClient,
      serverModel,
      canElevate,
    );
    height += _computeBottomBarHeight(activeClient);
    return Size(
      kConnectionManagerWindowSizeClosedChat.width,
      height,
    );
  }

  Future<void> _expandFromTopBar() async {
    if (!mounted) return;
    final serverModel = gFFI.serverModel;
    final activeClient = _resolveActiveClient(serverModel);
    if (activeClient != null) {
      final supportsPerms = _supportsPermissions(activeClient);
      final permItems = supportsPerms
          ? _buildPermissionItems(activeClient)
          : const <_PermissionItem>[];
      final showPermsPanel =
          _permsExpanded && supportsPerms && !activeClient.disconnected;
      final canElevate = bind.cmCanElevate();
      final targetSize = gFFI.chatModel.isShowCMSidePage
          ? kConnectionManagerWindowSizeOpenChat
          : _computeExpandedCardSize(
              activeClient: activeClient,
              serverModel: serverModel,
              permItems: permItems,
              showPermsPanel: showPermsPanel,
              showSessionStrip: serverModel.clients.length > 1,
              canElevate: canElevate,
            );
      currentCmTargetWindowSize = targetSize;
      if (targetSize.width < kConnectionManagerWindowSizeOpenChat.width) {
        lastClosedChatCmWindowSize = targetSize;
      }
      _lastRequestedWindowSize = null;
    }
    setState(() {
      _cardExpanded = true;
    });
    serverModel.setCmTopBarCardVisible(true);
    await showCmWindow(forceRestore: true);
    _pushLinuxTopBarState();
  }

  Future<void> _collapseToTopBar() async {
    if (!mounted) return;
    gFFI.chatModel.closeCMSidePageSilently();
    setState(() {
      _cardExpanded = false;
      _permsExpanded = false;
    });
    gFFI.serverModel.setCmTopBarCardVisible(false);
    await hideCmWindow();
    _pushLinuxTopBarState();
  }

  Future<void> _openChatFromTopBar(Client client) async {
    if (!mounted) return;
    currentCmTargetWindowSize = kConnectionManagerWindowSizeOpenChat;
    _lastRequestedWindowSize = null;
    setState(() {
      _cardExpanded = true;
    });
    gFFI.serverModel.setCmTopBarCardVisible(true);
    if (client.type_() == ClientType.file) {
      if (!gFFI.chatModel.isShowCMSidePage) {
        await gFFI.chatModel.toggleCMFilePage();
      }
    } else {
      await gFFI.chatModel.showChatPage(MessageKey(client.peerId, client.id));
    }
    await showCmWindow(forceRestore: true);
    _pushLinuxTopBarState();
  }

  Future<dynamic> _handleLinuxHostChannelCall(MethodCall call) async {
    if (!mounted) return null;
    if (call.method == 'onCmStatusBarAvailabilityChanged') {
      final available = call.arguments == true;
      final serverModel = gFFI.serverModel;
      serverModel.setCmDockedInTopBar(available);
      if (isLinux) {
        setCmWindowTopRightAnchor(available);
      }
      if (available) {
        if (!serverModel.shouldShowCmWindow) {
          await hideCmWindow();
        }
        _pushLinuxTopBarState();
      } else {
        if (serverModel.clients.isNotEmpty && serverModel.shouldShowCmWindow) {
          await showCmWindow(forceRestore: false);
        }
      }
      return null;
    }
    if (call.method == 'onCmStatusBarAction') {
      final args = call.arguments;
      final action = args is Map ? args['action']?.toString() ?? '' : '';
      if (action.isEmpty) return null;
      _handleTopBarAction(action);
      return null;
    }
    return null;
  }

  void _handleTopBarAction(String action) {
    final serverModel = gFFI.serverModel;
    final clients = serverModel.clients;
    final activeClient = _resolveActiveClient(serverModel);
    if (clients.isEmpty || activeClient == null) return;

    final hasPendingAttention = clients.any(
      (c) => (!c.authorized && !c.disconnected) || c.incomingVoiceCall,
    );

    if (_macCm && (action == 'toggle_card' || action == 'collapse_card')) {
      if (serverModel.cmTopBarCardVisible) {
        serverModel.setCmTopBarCardVisible(false);
        gFFI.chatModel.closeCMSidePageSilently();
      } else if (action == 'toggle_card') {
        checkClickTime(activeClient.id, () {
          if (mounted && serverModel.clients.contains(activeClient)) {
            serverModel.setCmTopBarCardVisible(true);
          }
        });
      }
      return;
    }

    if (action == 'toggle_card') {
      checkClickTime(activeClient.id, () {
        if (!mounted) return;
        if (serverModel.shouldShowCmWindow && !hasPendingAttention) {
          _collapseToTopBar();
        } else {
          _expandFromTopBar();
        }
      });
      return;
    }

    if (action == 'open_chat') {
      checkClickTime(activeClient.id, () {
        if (!mounted) return;
        _openChatFromTopBar(activeClient);
      });
      return;
    }

    if (action.startsWith('select_session:')) {
      final targetId = int.tryParse(action.substring('select_session:'.length));
      if (targetId == null) return;
      final idx = clients.indexWhere((c) => c.id == targetId);
      if (idx < 0) return;
      checkClickTime(targetId, () {
        if (!mounted) return;
        _selectSession(serverModel, idx, clients[idx]);
        _pushLinuxTopBarState();
      });
      return;
    }

    if (action.startsWith('toggle_perm:')) {
      if (!_canModifyPermission) return;
      final rest = action.substring('toggle_perm:'.length);
      final sep = rest.indexOf(':');
      if (sep <= 0) return;
      final targetId = int.tryParse(rest.substring(0, sep));
      final permKey = rest.substring(sep + 1);
      if (targetId == null || permKey.isEmpty) return;
      final client = clients.firstWhereOrNull((c) => c.id == targetId);
      if (client == null ||
          client.disconnected ||
          _restricting.contains(client.id)) return;
      final permItem = _buildPermissionItems(client)
          .firstWhereOrNull((item) => item.key == permKey);
      if (permItem == null) return;
      checkClickTime(client.id, () {
        if (!mounted ||
            !serverModel.clients.contains(client) ||
            client.disconnected ||
            _restricting.contains(client.id) ||
            (_macCm &&
                (!serverModel.cmTopBarCardVisible ||
                    _resolveActiveClient(serverModel) != client))) return;
        final next = !permItem.enabled;
        bind.cmSwitchPermission(
          connId: client.id,
          name: permItem.key,
          enabled: next,
        );
        setState(() {
          permItem.setEnabled(next);
        });
        _pushLinuxTopBarState();
      });
      return;
    }

    if (action.startsWith('disconnect:')) {
      final targetId = int.tryParse(action.substring('disconnect:'.length));
      if (targetId == null) return;
      checkClickTime(targetId, () {
        bind.cmCloseConnection(connId: targetId);
      });
      return;
    }

    if (action.startsWith('remove_disconnected:')) {
      final targetId =
          int.tryParse(action.substring('remove_disconnected:'.length));
      if (targetId == null) return;
      checkClickTime(targetId, () async {
        await bind.cmRemoveDisconnectedConnection(connId: targetId);
        if (await bind.cmGetClientsLength() == 0) {
          windowManager.close();
        }
      });
      return;
    }

    if (action == 'disconnect_all') {
      checkClickTime(activeClient.id, () async {
        _cmClosedByOperator = true;
        await serverModel.closeAll(byOperator: true);
        windowManager.close();
      });
    }
  }

  Map<String, dynamic> _buildLinuxTopBarPayload() {
    final serverModel = gFFI.serverModel;
    final clients = serverModel.clients;
    _syncElapsedTimers(clients);
    final activeClient = _resolveActiveClient(serverModel);
    if (clients.isEmpty || activeClient == null) {
      return {
        'visible': false,
        'label': '',
        'icon': 'disconnected',
        'menu': const <Map<String, dynamic>>[],
      };
    }

    final hasPendingAuth = clients.any((c) => !c.authorized && !c.disconnected);
    final hasIncomingVoice = clients.any((c) => c.incomingVoiceCall);
    final hasPendingAttention = hasPendingAuth || hasIncomingVoice;
    final visible = !serverModel.hideCm || hasPendingAttention;

    var totalUnread = 0;
    for (final c in clients) {
      totalUnread += c.unreadChatMessageCount.value;
    }

    final String iconKind;
    if (hasPendingAuth) {
      iconKind = 'pending';
    } else if (hasIncomingVoice || activeClient.inVoiceCall) {
      iconKind = 'voice';
    } else if (activeClient.disconnected) {
      iconKind = 'disconnected';
    } else if (totalUnread > 0) {
      iconKind = 'connected_unread';
    } else {
      iconKind = 'connected';
    }

    final displayName =
        activeClient.name.isNotEmpty ? activeClient.name : activeClient.peerId;
    final shortName = _truncateTopBarName(displayName);
    final extraSuffix = clients.length > 1 ? ' +${clients.length - 1}' : '';
    final String statusText;
    if (hasPendingAuth) {
      statusText = translate('Waiting').replaceAll(RegExp(r'\.{2,}$'), '');
    } else if (hasIncomingVoice) {
      statusText = translate('Voice call');
    } else if (activeClient.disconnected) {
      statusText = translate('Disconnected');
    } else {
      statusText = _formatElapsed(activeClient);
    }
    final label = '$shortName$extraSuffix  $statusText';

    final menu = <Map<String, dynamic>>[];
    final typeBadge = _clientTypeBadgeText(activeClient);
    final headerText = typeBadge != null
        ? '$displayName · ${activeClient.peerId} ($typeBadge)'
        : '$displayName · ${activeClient.peerId}';
    menu.add({
      'id': 1,
      'action': '',
      'label': headerText,
      'type': 'standard',
      'enabled': false,
      'toggleType': '',
      'toggleState': -1,
    });

    if (clients.length > 1) {
      menu.add({
        'id': 2,
        'action': '',
        'label': '',
        'type': 'separator',
        'enabled': true,
        'toggleType': '',
        'toggleState': -1,
      });
      for (var i = 0; i < clients.length; i++) {
        final c = clients[i];
        final cName = c.name.isNotEmpty ? c.name : c.peerId;
        menu.add({
          'id': 100 + i,
          'action': 'select_session:${c.id}',
          'label': '$cName (${c.peerId})',
          'type': 'standard',
          'enabled': true,
          'toggleType': 'radio',
          'toggleState': c.id == activeClient.id ? 1 : 0,
        });
      }
    }

    menu.add({
      'id': 9,
      'action': '',
      'label': '',
      'type': 'separator',
      'enabled': true,
      'toggleType': '',
      'toggleState': -1,
    });

    final cardShown = serverModel.shouldShowCmWindow;
    menu.add({
      'id': 10,
      'action': 'toggle_card',
      'label': cardShown && !hasPendingAttention
          ? translate('Minimize')
          : translate('Open panel'),
      'type': 'standard',
      'enabled': true,
      'toggleType': '',
      'toggleState': -1,
    });

    final clientType = activeClient.type_();
    final showChatOrFileBtn = activeClient.authorized &&
        !activeClient.disconnected &&
        (clientType == ClientType.remote ||
            clientType == ClientType.file ||
            clientType == ClientType.camera);
    if (showChatOrFileBtn) {
      final baseChatLabel = clientType == ClientType.file
          ? translate('Transfer file')
          : translate('Chat');
      final unread = activeClient.unreadChatMessageCount.value;
      menu.add({
        'id': 11,
        'action': 'open_chat',
        'label': unread > 0 ? '$baseChatLabel ($unread)' : baseChatLabel,
        'type': 'standard',
        'enabled': true,
        'toggleType': '',
        'toggleState': -1,
      });
    }

    final supportsPerms = _supportsPermissions(activeClient);
    if (supportsPerms && !activeClient.disconnected) {
      final permItems = _buildPermissionItems(activeClient);
      if (permItems.isNotEmpty) {
        final enabledCount = permItems.where((p) => p.enabled).length;
        menu.add({
          'id': 12,
          'action': '',
          'label': '',
          'type': 'separator',
          'enabled': true,
          'toggleType': '',
          'toggleState': -1,
        });
        menu.add({
          'id': 20,
          'action': '',
          'label':
              '${translate('Permissions')} ($enabledCount/${permItems.length})',
          'type': 'submenu',
          'enabled': true,
          'toggleType': '',
          'toggleState': -1,
          'children': [
            for (var i = 0; i < permItems.length; i++)
              {
                'id': 200 + i,
                'action': 'toggle_perm:${activeClient.id}:${permItems[i].key}',
                'label': permItems[i].label,
                'type': 'standard',
                'enabled': _canModifyPermission &&
                    !_restricting.contains(activeClient.id),
                'toggleType': 'checkmark',
                'toggleState': permItems[i].enabled ? 1 : 0,
              },
          ],
        });
      }
    }

    menu.add({
      'id': 29,
      'action': '',
      'label': '',
      'type': 'separator',
      'enabled': true,
      'toggleType': '',
      'toggleState': -1,
    });

    if (activeClient.disconnected) {
      menu.add({
        'id': 30,
        'action': 'remove_disconnected:${activeClient.id}',
        'label': translate('Close'),
        'type': 'standard',
        'enabled': true,
        'toggleType': '',
        'toggleState': -1,
      });
    } else {
      menu.add({
        'id': 30,
        'action': 'disconnect:${activeClient.id}',
        'label': translate('Disconnect'),
        'type': 'standard',
        'enabled': true,
        'toggleType': '',
        'toggleState': -1,
      });
    }

    if (clients.length > 1) {
      final allLabel = translate('Disconnect all devices?')
          .replaceAll(RegExp(r'[？?]\s*$'), '');
      menu.add({
        'id': 31,
        'action': 'disconnect_all',
        'label': allLabel,
        'type': 'standard',
        'enabled': true,
        'toggleType': '',
        'toggleState': -1,
      });
    }

    return {
      'visible': visible,
      'label': label,
      'icon': iconKind,
      'menu': menu,
    };
  }

  void _pushLinuxTopBarState() {
    if (!_supportsCmStatusBar || !mounted) return;
    if (_topBarPushInFlight) {
      _topBarPushPending = true;
      return;
    }
    _topBarPushInFlight = true;
    final payload = _macCm ? _macStatusPayload() : _buildLinuxTopBarPayload();
    _kLinuxHostChannel
        .invokeMethod('updateCmStatusBar', payload)
        .catchError((e) {
      debugPrint('updateCmStatusBar failed: $e');
      return null;
    }).whenComplete(() {
      _topBarPushInFlight = false;
      if (_topBarPushPending && mounted) {
        _topBarPushPending = false;
        _pushLinuxTopBarState();
      }
    });
  }

  void _scheduleWindowResizeIfNeeded(Size targetSize) {
    if (_lastRequestedWindowSize == targetSize) return;
    _lastRequestedWindowSize = targetSize;
    _verifyRequestSize?.cancel();
    final requested = targetSize;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _lastRequestedWindowSize != requested) return;
      await applyCmWindowBounds(requested);
      if (!mounted ||
          _lastRequestedWindowSize != requested ||
          (!isLinux && !isWindows) ||
          requested.height < 150) return;
      // A late initial badge resize must not hide the approval controls.
      // Check the mapped view once, and only while a request is still pending.
      _verifyRequestSize?.cancel();
      _verifyRequestSize = Timer(const Duration(milliseconds: 450), () {
        if (!mounted ||
            _lastRequestedWindowSize != requested ||
            !gFFI.serverModel.clients
                .any((c) => !c.authorized && !c.disconnected)) return;
        final view = View.of(context);
        final size = view.physicalSize / view.devicePixelRatio;
        if (size.height + 1 < requested.height ||
            size.width + 1 < requested.width) {
          applyCmWindowBounds(requested);
        }
      });
    });
  }

  void _syncActiveClientMetadata(Client? activeClient) {
    if (activeClient == null) {
      _lastSyncedClientId = null;
      if (_cardExpanded || _permsExpanded) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || gFFI.serverModel.clients.isNotEmpty) return;
          setState(() {
            _cardExpanded = false;
            _permsExpanded = false;
          });
        });
      }
      return;
    }
    if (_lastSyncedClientId == activeClient.id) return;
    _lastSyncedClientId = activeClient.id;
    _permsExpanded =
        !activeClient.authorized && _supportsPermissions(activeClient);
    final client = activeClient;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      gFFI.chatModel.changeCurrentKey(MessageKey(client.peerId, client.id));
      gFFI.cmFileModel.updateCurrentClientId(client.id);
      windowManager.setTitle(getWindowNameWithId(client.peerId));
    });
  }

  void _selectSession(ServerModel serverModel, int clientIndex, Client client) {
    final tabs = serverModel.tabController.state.value.tabs;
    final tabIdx = tabs.indexWhere((t) => t.key == client.id.toString());
    if (tabIdx >= 0) {
      serverModel.tabController.jumpTo(tabIdx);
    } else if (clientIndex >= 0 && clientIndex < tabs.length) {
      serverModel.tabController.jumpTo(clientIndex);
    }
    gFFI.chatModel.changeCurrentKey(MessageKey(client.peerId, client.id));
    gFFI.cmFileModel.updateCurrentClientId(client.id);
    windowManager.setTitle(getWindowNameWithId(client.peerId));
    _lastSyncedClientId = client.id;
    if (mounted) {
      setState(() {});
    }
  }

  Widget _wrapControlSecurity(Widget child) {
    if (allowRemoteCMModification()) return child;
    return buildRemoteBlock(
      child: _buildKeyEventBlock(child),
      block: _controlPageBlock,
      mask: false,
    );
  }

  Widget _buildKeyEventBlock(Widget child) {
    return ExcludeFocus(excluding: true, child: child);
  }

  Widget buildSidePage(Client? activeClient) {
    if (activeClient == null) {
      return const Offstage();
    }
    if (activeClient.type_() == ClientType.file) {
      return _FileTransferLogPage();
    }
    return ChatPage(type: ChatPageType.desktopCM);
  }

  @override
  Widget build(BuildContext context) {
    final serverModel = Provider.of<ServerModel>(context);
    final chatModel = Provider.of<ChatModel>(context);
    final palette = _CmPalette.of(context);

    void pointerHandler(PointerEvent e) {
      if (serverModel.cmHiddenTimer != null) {
        serverModel.cmHiddenTimer!.cancel();
        serverModel.cmHiddenTimer = null;
        debugPrint("CM hidden timer has been canceled");
      }
    }

    return Obx(() {
      // Read tabController.state.value unconditionally so Obx tracks tab switches.
      final _ = serverModel.tabController.state.value.selected;
      final clients = serverModel.clients;
      _syncElapsedTimers(clients);

      final activeClient = _resolveActiveClient(serverModel);
      _syncActiveClientMetadata(activeClient);

      if (_macCm) {
        if (activeClient == null) return const SizedBox.shrink();
        return _macCard(context, palette, serverModel, activeClient);
      }

      if (clients.isEmpty || activeClient == null) {
        _scheduleWindowResizeIfNeeded(kCmBadgeWindowSize);
        return _buildWaitingPill(palette);
      }

      final hasPendingAttention = clients.any(
        (c) => (!c.authorized && !c.disconnected) || c.incomingVoiceCall,
      );
      final isChatOpen = chatModel.isShowCMSidePage;
      final showAsCollapsedBadge = !serverModel.cmDockedInTopBar &&
          !_cardExpanded &&
          !isChatOpen &&
          !hasPendingAttention &&
          activeClient.authorized &&
          !activeClient.disconnected;

      final supportsPerms = _supportsPermissions(activeClient);
      final permItems = supportsPerms
          ? _buildPermissionItems(activeClient)
          : const <_PermissionItem>[];
      final showPermsPanel =
          _permsExpanded && supportsPerms && !activeClient.disconnected;
      final canElevate = bind.cmCanElevate();
      final showSessionStrip = clients.length > 1;

      late final Size targetWindowSize;
      if (showAsCollapsedBadge) {
        targetWindowSize =
            clients.length > 1 ? kCmBadgeMultiWindowSize : kCmBadgeWindowSize;
      } else if (isChatOpen) {
        targetWindowSize = kConnectionManagerWindowSizeOpenChat;
      } else {
        targetWindowSize = _computeExpandedCardSize(
          activeClient: activeClient,
          serverModel: serverModel,
          permItems: permItems,
          showPermsPanel: showPermsPanel,
          showSessionStrip: showSessionStrip,
          canElevate: canElevate,
        );
      }

      if (!serverModel.cmDockedInTopBar || serverModel.shouldShowCmWindow) {
        _scheduleWindowResizeIfNeeded(targetWindowSize);
      } else {
        currentCmTargetWindowSize = targetWindowSize;
        if (targetWindowSize.width <
            kConnectionManagerWindowSizeOpenChat.width) {
          lastClosedChatCmWindowSize = targetWindowSize;
        }
      }

      return Listener(
        onPointerDown: pointerHandler,
        onPointerMove: pointerHandler,
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (showAsCollapsedBadge) {
              final badgeHeight = max(constraints.maxHeight, 38.0);
              final badge = _buildCollapsedBadge(
                palette: palette,
                serverModel: serverModel,
                client: activeClient,
                height: badgeHeight,
              );
              final secured = _wrapControlSecurity(badge);
              return ClipRect(
                child: OverflowBox(
                  alignment: Alignment.centerLeft,
                  minWidth: 0,
                  maxWidth: max(constraints.maxWidth, 160.0),
                  minHeight: badgeHeight,
                  maxHeight: badgeHeight,
                  child: SizedBox(
                    width: constraints.maxWidth > 0
                        ? constraints.maxWidth
                        : targetWindowSize.width - 2.0,
                    height: badgeHeight,
                    child: _CmDragHandle(
                      onPointerDown: () {
                        _suppressNextBadgeTap = false;
                      },
                      onDragStart: () {
                        _suppressNextBadgeTap = true;
                      },
                      child: secured,
                    ),
                  ),
                ),
              );
            }

            if (isChatOpen) {
              final chatRow = _buildChatExpandedLayout(
                context: context,
                palette: palette,
                serverModel: serverModel,
                chatModel: chatModel,
                activeClient: activeClient,
                permItems: permItems,
                supportsPerms: supportsPerms,
                showPermsPanel: showPermsPanel,
                showSessionStrip: showSessionStrip,
                hasPendingAttention: hasPendingAttention,
                canElevate: canElevate,
                availableWidth: constraints.maxWidth >= 460.0
                    ? constraints.maxWidth
                    : kConnectionManagerWindowSizeOpenChat.width - 2.0,
              );
              if (constraints.maxWidth < 460.0 ||
                  constraints.maxHeight < 200.0) {
                return ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: kConnectionManagerWindowSizeOpenChat.width - 2.0,
                    maxWidth: kConnectionManagerWindowSizeOpenChat.width - 2.0,
                    minHeight:
                        kConnectionManagerWindowSizeOpenChat.height - 2.0,
                    maxHeight:
                        kConnectionManagerWindowSizeOpenChat.height - 2.0,
                    child: chatRow,
                  ),
                );
              }
              return chatRow;
            }

            final cardContent = ClipRect(
              child: SingleChildScrollView(
                controller: _cardScrollController,
                physics: const ClampingScrollPhysics(),
                child: _buildExpandedCardColumn(
                  context: context,
                  palette: palette,
                  serverModel: serverModel,
                  activeClient: activeClient,
                  permItems: permItems,
                  supportsPerms: supportsPerms,
                  showPermsPanel: showPermsPanel,
                  showSessionStrip: showSessionStrip,
                  hasPendingAttention: hasPendingAttention,
                  isChatOpen: false,
                  canElevate: canElevate,
                  fillHeight: false,
                ),
              ),
            );

            if (constraints.maxWidth < 260.0) {
              final targetInnerWidth =
                  kConnectionManagerWindowSizeClosedChat.width - 2.0;
              return ClipRect(
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: targetInnerWidth,
                  maxWidth: targetInnerWidth,
                  minHeight: 0,
                  maxHeight:
                      max(constraints.maxHeight, targetWindowSize.height),
                  child: cardContent,
                ),
              );
            }

            return cardContent;
          },
        ),
      );
    });
  }

  Widget _buildWaitingPill(_CmPalette palette) {
    return ClipRect(
      child: Container(
        height: 38.0,
        color: palette.cardBg,
        padding: const EdgeInsets.only(left: 11, right: 6),
        child: Row(
          children: [
            Expanded(
              child: _CmDragHandle(
                child: Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: palette.textSecondary,
                          width: 1.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${translate("Waiting")}...',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            _CmIconButton(
              size: 24,
              borderRadius: 6,
              icon: Icons.close_rounded,
              iconSize: 14,
              iconColor: palette.textSecondary,
              hoverIconColor: palette.textPrimary,
              bgColor: Colors.transparent,
              hoverBgColor: palette.hoverBg,
              onTap: () => handleWindowCloseButton(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCollapsedBadge({
    required _CmPalette palette,
    required ServerModel serverModel,
    required Client client,
    double height = 38.0,
  }) {
    final displayName = client.name.isNotEmpty ? client.name : client.peerId;
    final extraCount = serverModel.clients.length - 1;
    final elapsedText = _formatElapsed(client);

    return _CmCollapsedBadgeSurface(
      palette: palette,
      onTap: () {
        if (_suppressNextBadgeTap) {
          _suppressNextBadgeTap = false;
          return;
        }
        checkClickTime(client.id, () {
          if (mounted) {
            setState(() {
              _cardExpanded = true;
            });
          }
        });
      },
      builder: (context, hovered) {
        return Container(
          height: height,
          padding: const EdgeInsets.only(left: 11, right: 6),
          color: hovered ? palette.surfaceBg : palette.cardBg,
          child: Row(
            children: [
              Container(
                width: 11,
                height: 11,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: palette.connectedGreenHalo,
                ),
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: palette.connectedGreen,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              if (extraCount > 0)
                Container(
                  margin: const EdgeInsets.only(left: 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: palette.surfaceBg,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: palette.border),
                  ),
                  child: Text(
                    '+$extraCount',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: palette.textSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              const SizedBox(width: 6),
              Text(
                elapsedText,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: palette.textSecondary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              Obx(() {
                var totalUnread = 0;
                for (final c in serverModel.clients) {
                  totalUnread += c.unreadChatMessageCount.value;
                }
                if (totalUnread <= 0) return const SizedBox.shrink();
                return Container(
                  width: 6,
                  height: 6,
                  margin: const EdgeInsets.only(left: 5),
                  decoration: BoxDecoration(
                    color: palette.dangerRed,
                    shape: BoxShape.circle,
                  ),
                );
              }),
              const SizedBox(width: 6),
              AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hovered ? palette.hoverBg : palette.surfaceBg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: hovered ? palette.borderStrong : palette.border,
                  ),
                ),
                child: Icon(
                  Icons.keyboard_arrow_up_rounded,
                  size: 15,
                  color: hovered ? palette.textPrimary : palette.textSecondary,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildChatExpandedLayout({
    required BuildContext context,
    required _CmPalette palette,
    required ServerModel serverModel,
    required ChatModel chatModel,
    required Client activeClient,
    required List<_PermissionItem> permItems,
    required bool supportsPerms,
    required bool showPermsPanel,
    required bool showSessionStrip,
    required bool hasPendingAttention,
    required bool canElevate,
    required double availableWidth,
  }) {
    final sideWidth = min(275.0, max(200.0, availableWidth - 280.0));
    final wide = availableWidth >= 760;
    final files = activeClient.type_() == ClientType.file;
    final supportsSide = files ||
        activeClient.type_() == ClientType.remote ||
        activeClient.type_() == ClientType.camera;
    final sidePage =
        supportsSide && activeClient.authorized
            ? buildSidePage(activeClient)
            : Center(
                child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(
                      activeClient.disconnected
                          ? Icons.link_off_rounded
                          : Icons.lock_outline_rounded,
                      size: 24,
                      color: palette.muted),
                  const SizedBox(height: 10),
                  Text(
                      translate(activeClient.disconnected
                          ? 'Disconnected'
                          : !supportsSide
                              ? 'This session does not support chat.'
                              : files
                                  ? 'Transfer history will appear after approval.'
                                  : 'Chat is available after approval.'),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, color: palette.label)),
                ]),
              ));
    final securedSidePage = allowRemoteCMModification()
        ? sidePage
        : buildRemoteBlock(
            child: sidePage,
            block: _sidePageBlock,
            mask: true,
          );

    final controlColumn = _buildExpandedCardColumn(
      context: context,
      palette: palette,
      serverModel: serverModel,
      activeClient: activeClient,
      permItems: permItems,
      supportsPerms: supportsPerms,
      showPermsPanel: showPermsPanel,
      showSessionStrip: showSessionStrip,
      hasPendingAttention: hasPendingAttention,
      isChatOpen: true,
      canElevate: canElevate,
      fillHeight: true,
      wide: wide,
    );

    final workspace = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: controlColumn),
        Container(
          width: sideWidth,
          decoration: BoxDecoration(
            color: palette.surfaceBg,
            border: Border(
              left: BorderSide(color: palette.border),
            ),
          ),
          child: !wide
              ? securedSidePage
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                      decoration: BoxDecoration(
                          border: Border(
                              bottom: BorderSide(color: palette.border))),
                      child: Text(
                          translate(
                              files ? 'Transfer history' : 'Session chat'),
                          style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              color: palette.title)),
                    ),
                    Expanded(child: securedSidePage),
                  ],
                ),
        ),
      ],
    );
    if (!wide) return workspace;

    final pending = !activeClient.disconnected && !activeClient.authorized;
    final status = activeClient.disconnected
        ? 'Disconnected'
        : pending
            ? 'Waiting for approval'
            : 'Connected';
    final tint = activeClient.disconnected
        ? palette.label
        : pending
            ? palette.warningFg
            : palette.successFg;
    return Column(children: [
      _CmDragHandle(
          child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
            color: palette.surface,
            border: Border(bottom: BorderSide(color: palette.border))),
        child: Row(children: [
          Icon(Icons.shield_outlined, color: palette.primaryFg, size: 18),
          const SizedBox(width: 8),
          Text(translate('Connection manager'),
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: palette.title)),
          const SizedBox(width: 16),
          Expanded(child: _CmLocalId(color: palette.muted)),
          Icon(Icons.circle, size: 7, color: tint),
          const SizedBox(width: 6),
          ConstrainedBox(
              constraints: BoxConstraints(maxWidth: availableWidth * .34),
              child: Text(translate(status),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w600, color: tint))),
        ]),
      )),
      Expanded(child: workspace),
    ]);
  }

  Widget _buildExpandedCardColumn({
    required BuildContext context,
    required _CmPalette palette,
    required ServerModel serverModel,
    required Client activeClient,
    required List<_PermissionItem> permItems,
    required bool supportsPerms,
    required bool showPermsPanel,
    required bool showSessionStrip,
    required bool hasPendingAttention,
    required bool isChatOpen,
    required bool canElevate,
    required bool fillHeight,
    bool wide = false,
  }) {
    final sessionStrip = showSessionStrip
        ? _buildSessionStrip(
            palette: palette,
            serverModel: serverModel,
            activeClient: activeClient,
          )
        : null;

    final identityRow = _buildIdentityRow(
      palette: palette,
      client: activeClient,
      isChatOpen: isChatOpen,
      canCollapse: activeClient.authorized &&
          !activeClient.disconnected &&
          !hasPendingAttention,
    );

    final permsPanel =
        (showPermsPanel || wide && supportsPerms && !activeClient.disconnected)
            ? _buildPermissionsPanel(
                wide: wide,
                palette: palette,
                client: activeClient,
                items: permItems,
              )
            : null;

    final contextualStrip = _buildContextualStrip(
      context: context,
      palette: palette,
      serverModel: serverModel,
      client: activeClient,
      canElevate: canElevate,
    );

    final warning = !activeClient.authorized && !activeClient.disconnected
        ? _buildTrustWarning(palette)
        : null;
    final bottomBar = _buildBottomActionBar(
      palette: palette,
      serverModel: serverModel,
      client: activeClient,
      permItems: permItems,
      supportsPerms: supportsPerms && !wide,
      isChatOpen: isChatOpen,
      canElevate: canElevate,
    );

    if (wide) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (sessionStrip != null) _wrapControlSecurity(sessionStrip),
        Expanded(
            child: SingleChildScrollView(
                controller: _permsScrollController,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                            color: palette.warningBg,
                            border: Border.all(color: palette.warningBorder),
                            borderRadius: BorderRadius.circular(10)),
                        child: Row(children: [
                          Icon(Icons.shield_outlined,
                              size: 17, color: palette.warningFg),
                          const SizedBox(width: 9),
                          Expanded(
                              child: Text(
                                  translate(
                                      'Only accept requests from people you trust.'),
                                  style: TextStyle(
                                      fontSize: 13,
                                      color: palette.warningFg,
                                      height: 1.45))),
                        ]),
                      ),
                      const SizedBox(height: 14),
                      Container(
                        decoration: BoxDecoration(
                            color: palette.surface,
                            border: Border.all(color: palette.border),
                            borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 5, vertical: 8),
                        child: Column(children: [
                          identityRow,
                          if (permsPanel != null)
                            _wrapControlSecurity(permsPanel),
                        ]),
                      ),
                    ]))),
        if (contextualStrip != null) _wrapControlSecurity(contextualStrip),
        _wrapControlSecurity(bottomBar),
      ]);
    }
    if (fillHeight) {
      return Container(
        color: palette.cardBg,
        child: Column(
          mainAxisSize: MainAxisSize.max,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (sessionStrip != null) _wrapControlSecurity(sessionStrip),
            if (warning != null) warning,
            identityRow,
            Expanded(
              child: permsPanel != null
                  ? _wrapControlSecurity(
                      SingleChildScrollView(
                        controller: _permsScrollController,
                        physics: const ClampingScrollPhysics(),
                        child: permsPanel,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            if (contextualStrip != null) _wrapControlSecurity(contextualStrip),
            _wrapControlSecurity(bottomBar),
          ],
        ),
      );
    }

    return Container(
      color: palette.cardBg,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (sessionStrip != null) _wrapControlSecurity(sessionStrip),
          if (warning != null) warning,
          identityRow,
          if (permsPanel != null) _wrapControlSecurity(permsPanel),
          if (contextualStrip != null) _wrapControlSecurity(contextualStrip),
          _wrapControlSecurity(bottomBar),
        ],
      ),
    );
  }

  Widget _buildTrustWarning(_CmPalette p) {
    final warning = translate('Only accept requests from people you trust.');
    return Tooltip(
        message: warning,
        child: SizedBox(
            height: _warningHeight,
            child: Container(
                margin: const EdgeInsets.fromLTRB(9, 6, 9, 2),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                    color: p.warningBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.warningBorder)),
                child: Row(children: [
                  Icon(Icons.shield_outlined, size: 15, color: p.warningFg),
                  const SizedBox(width: 7),
                  Expanded(
                      child: Text(warning,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: p.warningFg)))
                ]))));
  }

  Widget _buildSessionStrip({
    required _CmPalette palette,
    required ServerModel serverModel,
    required Client activeClient,
  }) {
    final clients = serverModel.clients;
    return Container(
      height: 30.0,
      decoration: BoxDecoration(
        color: palette.surfaceBg,
        border: Border(
          bottom: BorderSide(color: palette.border),
        ),
      ),
      child: ListView.separated(
        controller: _sessionStripScrollController,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        itemCount: clients.length,
        separatorBuilder: (_, __) => const SizedBox(width: 5),
        itemBuilder: (context, index) {
          final client = clients[index];
          final isSelected = client.id == activeClient.id;
          final label = client.name.isNotEmpty ? client.name : client.peerId;
          final Color dotColor;
          if (!client.authorized && !client.disconnected) {
            dotColor = palette.pendingAmber;
          } else if (client.incomingVoiceCall) {
            dotColor = palette.brandBlue;
          } else if (client.disconnected) {
            dotColor = palette.textSecondary;
          } else {
            dotColor = palette.connectedGreen;
          }

          return _CmHoverButton(
            height: 23,
            padding: const EdgeInsets.symmetric(horizontal: 7),
            borderRadius: 6,
            bgColor: isSelected ? palette.brandSoftBg : palette.cardBg,
            hoverBgColor: isSelected ? palette.brandSoftBg : palette.hoverBg,
            borderColor: isSelected ? palette.brandSoftBorder : palette.border,
            hoverBorderColor:
                isSelected ? palette.brandBlue : palette.borderStrong,
            onTap: () {
              checkClickTime(client.id, () {
                _selectSession(serverModel, index, client);
              });
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: dotColor,
                  ),
                ),
                const SizedBox(width: 5),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 96),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight:
                          isSelected ? FontWeight.w600 : FontWeight.w500,
                      color: isSelected
                          ? palette.brandBlue
                          : palette.textSecondary,
                    ),
                  ),
                ),
                Obx(() {
                  if (client.unreadChatMessageCount.value <= 0) {
                    return const SizedBox.shrink();
                  }
                  return Container(
                    width: 5,
                    height: 5,
                    margin: const EdgeInsets.only(left: 4),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: palette.dangerRed,
                    ),
                  );
                }),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildIdentityRow({
    required _CmPalette palette,
    required Client client,
    required bool isChatOpen,
    required bool canCollapse,
  }) {
    final displayName = client.name.isNotEmpty ? client.name : client.peerId;
    final typeLabel = _clientTypeBadgeText(client);

    return SizedBox(
      height: 46.0,
      child: Padding(
        padding: const EdgeInsets.only(left: 10, right: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: _CmDragHandle(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    _buildClientAvatar(palette, client),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  'ID ${client.peerId}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: palette.textSecondary,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                    height: 1.15,
                                  ),
                                ),
                              ),
                              if (typeLabel != null) ...[
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.surfaceBg,
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(color: palette.border),
                                    ),
                                    child: Text(
                                      typeLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w500,
                                        color: palette.textSecondary,
                                        height: 1.1,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 4),
            _wrapControlSecurity(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isChatOpen ||
                      !client.disconnected &&
                          (client.type_() == ClientType.remote ||
                              client.type_() == ClientType.camera ||
                              client.type_() == ClientType.file))
                    _CmIconButton(
                      size: 26,
                      borderRadius: 6,
                      icon: isChatOpen
                          ? Icons.close_fullscreen_rounded
                          : Icons.open_in_full_rounded,
                      iconSize: 15,
                      iconColor: palette.primaryFg,
                      hoverIconColor: palette.primaryFg,
                      bgColor: Colors.transparent,
                      hoverBgColor: palette.primaryBg,
                      tooltip: translate(
                          isChatOpen ? 'Compact view' : 'Connection manager'),
                      onTap: () => checkClickTime(client.id, () {
                        if (!mounted ||
                            _resolveActiveClient(gFFI.serverModel) != client ||
                            isChatOpen != gFFI.chatModel.isShowCMSidePage) {
                          return;
                        }
                        gFFI.chatModel.toggleCMSidePage();
                      }),
                    ),
                  if (canCollapse) ...[
                    _CmIconButton(
                      size: 26,
                      borderRadius: 6,
                      icon: gFFI.serverModel.cmDockedInTopBar && !isWindows
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      iconSize: 16,
                      iconColor: palette.textSecondary,
                      hoverIconColor: palette.textPrimary,
                      bgColor: Colors.transparent,
                      hoverBgColor: palette.hoverBg,
                      tooltip: gFFI.serverModel.cmDockedInTopBar
                          ? translate('Minimize')
                          : null,
                      onTap: () {
                        checkClickTime(client.id, () {
                          if (gFFI.serverModel.cmDockedInTopBar) {
                            _collapseToTopBar();
                            return;
                          }
                          if (isChatOpen && gFFI.chatModel.isShowCMSidePage) {
                            gFFI.chatModel.toggleCMSidePage();
                          }
                          if (mounted) {
                            setState(() {
                              _cardExpanded = false;
                              _permsExpanded = false;
                            });
                          }
                        });
                      },
                    ),
                    if (!gFFI.serverModel.cmDockedInTopBar)
                      const SizedBox(width: 2),
                  ],
                  if (!gFFI.serverModel.cmDockedInTopBar || !canCollapse)
                    _CmIconButton(
                      size: 26,
                      borderRadius: 6,
                      icon: Icons.remove_rounded,
                      iconSize: 15,
                      iconColor: palette.textSecondary,
                      hoverIconColor: palette.textPrimary,
                      bgColor: Colors.transparent,
                      hoverBgColor: palette.hoverBg,
                      tooltip: translate('Minimize'),
                      onTap: () {
                        checkClickTime(client.id, () {
                          windowManager.minimize();
                        });
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String? _clientTypeBadgeText(Client client) {
    switch (client.type_()) {
      case ClientType.terminal:
        return translate('Terminal');
      case ClientType.file:
        return translate('Transfer file');
      case ClientType.camera:
        return translate('View camera');
      case ClientType.portForward:
        return 'Port Forward: ${client.portForward}';
      case ClientType.remote:
        return null;
    }
  }

  Widget _buildClientAvatar(_CmPalette palette, Client client) {
    final fallback = _buildInitialAvatar(palette, client);
    return buildAvatarWidget(
          avatar: client.avatar,
          size: 28,
          borderRadius: 7,
          fallback: fallback,
        ) ??
        fallback;
  }

  Widget _buildInitialAvatar(_CmPalette palette, Client client) {
    final Color bg;
    final Color border;
    final Color fg;
    if (client.disconnected) {
      bg = palette.surfaceBg;
      border = palette.border;
      fg = palette.textSecondary;
    } else if (!client.authorized) {
      bg = palette.pendingSoftBg;
      border = palette.pendingSoftBorder;
      fg = palette.pendingAmber;
    } else {
      bg = palette.brandSoftBg;
      border = palette.brandSoftBorder;
      fg = palette.brandBlue;
    }

    final initialSource = client.name.isNotEmpty
        ? client.name
        : (client.peerId.isNotEmpty ? client.peerId : '?');
    final initial = initialSource[0].toUpperCase();

    return Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: border),
      ),
      child: Text(
        initial,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }

  // Keep the same authorization and local-click checks as the regular actions.
  // Complete every permission change before answering a pending request.
  Future<void> _limitToViewing(Client client, bool accept) async {
    final model = gFFI.serverModel;
    bool current() =>
        mounted &&
        !client.disconnected &&
        model.clients.contains(client) &&
        _resolveActiveClient(model) == client &&
        client.type_() == ClientType.remote &&
        client.authorized != accept &&
        (!accept || model.approveMode != 'password');
    if (!_canModifyPermission ||
        !current() ||
        _restricting.contains(client.id)) {
      return;
    }
    setState(() => _restricting.add(client.id));
    if (_supportsCmStatusBar) _pushLinuxTopBarState();
    try {
      for (final item in _buildPermissionItems(client)) {
        if (!current()) return;
        if (bind.mainGetBuildinOption(
                key: kOptionEnablePermChangeInAcceptWindow) ==
            'N') {
          throw StateError('Permission policy changed');
        }
        await bind.cmSwitchPermission(
            connId: client.id, name: item.key, enabled: false);
        item.setEnabled(false);
      }
      if (!current()) return;
      if (accept) {
        model.sendLoginResponse(client, true);
        if (model.cmDockedInTopBar) model.setCmTopBarCardVisible(false);
        _cardExpanded = false;
        _permsExpanded = false;
      }
    } catch (e) {
      if (current()) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content:
                Text(translate('Unable to update permissions. Try again.'))));
      }
    } finally {
      _restricting.remove(client.id);
      if (mounted) {
        setState(() {});
        if (_supportsCmStatusBar) _pushLinuxTopBarState();
      }
    }
  }

  Widget _buildPermissionsPanel({
    required _CmPalette palette,
    required Client client,
    required List<_PermissionItem> items,
    bool wide = false,
  }) {
    final enabledCount = items.where((item) => item.enabled).length;
    final rows = (items.length + 1) ~/ 2;
    final pending = !client.authorized;
    final canLimit = _canModifyPermission &&
        client.type_() == ClientType.remote &&
        (pending
            ? gFFI.serverModel.approveMode != 'password'
            : enabledCount > 0);
    final limiting = _restricting.contains(client.id);

    return Container(
      decoration: BoxDecoration(
        color: palette.cardBg,
        border: Border(
          top: BorderSide(color: palette.border),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: wide ? 32.0 : 20.0,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    translate('Permissions'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: wide ? 13 : 11.5,
                      fontWeight: FontWeight.w600,
                      color: palette.textSecondary,
                    ),
                  ),
                ),
                if (canLimit) ...[
                  Flexible(
                      flex: 2,
                      child: _CmHoverButton(
                        height: wide ? 30 : 20,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        borderRadius: 5,
                        bgColor: palette.primaryBg,
                        hoverBgColor: palette.primaryBorder,
                        enabled: !limiting,
                        onTap: limiting
                            ? null
                            : () => checkClickTime(client.id,
                                () => _limitToViewing(client, pending)),
                        child: Text(
                            translate(pending
                                ? 'Allow viewing only'
                                : 'Pause all control'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: palette.primaryFg,
                                fontSize: wide ? 12 : 11,
                                fontWeight: FontWeight.w600)),
                      )),
                  const SizedBox(width: 8),
                ],
                Text(
                  '$enabledCount/${items.length}',
                  style: TextStyle(
                    fontSize: wide ? 12 : 11,
                    fontWeight: FontWeight.w600,
                    color: enabledCount > 0
                        ? palette.primaryFg
                        : palette.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6.0),
          for (var r = 0; r < rows; r++) ...[
            if (r > 0) const SizedBox(height: 5.0),
            SizedBox(
              height: wide ? 48.0 : 30.0,
              child: Row(
                children: [
                  Expanded(
                    child: _buildPermissionChip(
                      wide: wide,
                      palette: palette,
                      client: client,
                      item: items[r * 2],
                    ),
                  ),
                  const SizedBox(width: 5.0),
                  Expanded(
                    child: (r * 2 + 1 < items.length)
                        ? _buildPermissionChip(
                            wide: wide,
                            palette: palette,
                            client: client,
                            item: items[r * 2 + 1],
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPermissionChip({
    required _CmPalette palette,
    required Client client,
    required _PermissionItem item,
    required bool wide,
  }) {
    final canModify = _canModifyPermission && !_restricting.contains(client.id);
    final label = switch (item.key) {
      'keyboard' => translate('Keyboard/mouse'),
      'clipboard' => translate('Clipboard'),
      'audio' => translate('Audio'),
      'file' => translate('File clipboard'),
      'restart' => translate('Remote restart'),
      'shutdown' => translate('Remote shutdown'),
      'recording' => translate('Recording'),
      'block_input' => translate('Block user input'),
      'privacy_mode' => translate('Privacy mode'),
      _ => item.label,
    };
    final fgColor = item.enabled ? palette.textPrimary : palette.label;
    final bgColor = palette.surfaceBg;
    final hoverBgColor = palette.hoverBg;
    final borderColor = palette.border;
    final hoverBorderColor =
        item.enabled ? palette.primaryBorder : palette.borderStrong;

    return Tooltip(
      message: '${item.label}: ${item.enabled ? "ON" : "OFF"}',
      waitDuration: const Duration(milliseconds: 350),
      child: Opacity(
        opacity: canModify ? 1.0 : 0.65,
        child: _CmHoverButton(
          height: wide ? 48.0 : 30.0,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          borderRadius: 6,
          bgColor: bgColor,
          hoverBgColor: hoverBgColor,
          borderColor: borderColor,
          hoverBorderColor: hoverBorderColor,
          enabled: canModify,
          onTap: canModify
              ? () {
                  checkClickTime(client.id, () {
                    if (!mounted ||
                        client.disconnected ||
                        _restricting.contains(client.id) ||
                        !gFFI.serverModel.clients.contains(client)) return;
                    final next = !item.enabled;
                    bind.cmSwitchPermission(
                      connId: client.id,
                      name: item.key,
                      enabled: next,
                    );
                    if (mounted) {
                      setState(() {
                        item.setEnabled(next);
                      });
                      if (_supportsCmStatusBar) {
                        _pushLinuxTopBarState();
                      }
                    }
                  });
                }
              : null,
          child: Row(
            children: [
              Icon(
                item.icon,
                size: wide ? 17 : 13.5,
                color: fgColor,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: wide
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                            Text(label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: fgColor)),
                            Text(item.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 11.5, color: palette.muted)),
                          ])
                    : Text(
                        label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.1,
                          fontWeight:
                              item.enabled ? FontWeight.w600 : FontWeight.w500,
                          color: fgColor,
                        ),
                      ),
              ),
              const SizedBox(width: 4),
              AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                alignment: item.enabled
                    ? AlignmentDirectional.centerEnd
                    : AlignmentDirectional.centerStart,
                width: 23,
                height: 14,
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                    color:
                        item.enabled ? palette.brandBlue : palette.strongBorder,
                    borderRadius: BorderRadius.circular(8)),
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                      color: Colors.white, shape: BoxShape.circle),
                  child: SizedBox.square(dimension: 10),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget? _buildContextualStrip({
    required BuildContext context,
    required _CmPalette palette,
    required ServerModel serverModel,
    required Client client,
    required bool canElevate,
  }) {
    if (!client.authorized || client.disconnected) return null;

    if (client.incomingVoiceCall) {
      return Container(
        height: 38.0,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: palette.brandSoftBg,
          border: Border(
            top: BorderSide(color: palette.brandSoftBorder),
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.ring_volume_rounded,
              size: 15,
              color: palette.brandBlue,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                translate('Voice call'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: palette.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 6),
            _CmHoverButton(
              height: 25,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              borderRadius: 6,
              bgColor: palette.brandBlue,
              hoverBgColor: palette.brandBlueHover,
              onTap: () {
                checkClickTime(client.id, () {
                  bind.cmHandleIncomingVoiceCall(id: client.id, accept: true);
                });
              },
              child: Text(
                translate('Accept'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(width: 5),
            _CmHoverButton(
              height: 25,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              borderRadius: 6,
              bgColor: palette.dangerSoftBg,
              hoverBgColor: palette.dangerHoverBg,
              borderColor: palette.dangerSoftBorder,
              hoverBorderColor: palette.dangerRed,
              onTap: () {
                checkClickTime(client.id, () {
                  bind.cmHandleIncomingVoiceCall(id: client.id, accept: false);
                });
              },
              child: Text(
                translate('Dismiss'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: palette.dangerRed,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (client.inVoiceCall) {
      return Container(
        height: 38.0,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: palette.surfaceBg,
          border: Border(
            top: BorderSide(color: palette.border),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: _CmHoverButton(
                height: 26,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                borderRadius: 6,
                bgColor: palette.brandSoftBg,
                hoverBgColor: palette.brandSoftBg,
                borderColor: palette.brandSoftBorder,
                hoverBorderColor: palette.brandBlue,
                onTapDown: (details) {
                  checkClickTime(client.id, () {
                    _showAudioInputMenu(context, details, client);
                  });
                },
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.mic_rounded,
                      size: 13.5,
                      color: palette.brandBlue,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        translate('Audio input'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: palette.brandBlue,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _CmHoverButton(
                height: 26,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                borderRadius: 6,
                bgColor: palette.dangerSoftBg,
                hoverBgColor: palette.dangerHoverBg,
                borderColor: palette.dangerSoftBorder,
                hoverBorderColor: palette.dangerRed,
                onTap: () {
                  checkClickTime(client.id, () {
                    bind.cmCloseVoiceCall(id: client.id);
                  });
                },
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.call_end_rounded,
                      size: 13.5,
                      color: palette.dangerRed,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        translate('Stop voice call'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: palette.dangerRed,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    final showElevation = canElevate &&
        serverModel.showElevation &&
        client.type_() == ClientType.remote;
    if (client.fromSwitch || showElevation) {
      return Container(
        height: 36.0,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: palette.surfaceBg,
          border: Border(
            top: BorderSide(color: palette.border),
          ),
        ),
        child: Row(
          children: [
            if (client.fromSwitch)
              Expanded(
                child: _CmHoverButton(
                  height: 24,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  borderRadius: 6,
                  bgColor: palette.brandSoftBg,
                  hoverBgColor: palette.brandSoftBg,
                  borderColor: palette.brandSoftBorder,
                  hoverBorderColor: palette.brandBlue,
                  onTap: () {
                    checkClickTime(client.id, () {
                      bind.cmSwitchBack(connId: client.id);
                    });
                  },
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.swap_horiz_rounded,
                        size: 13.5,
                        color: palette.brandBlue,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          translate('Switch Sides'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: palette.brandBlue,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (client.fromSwitch && showElevation) const SizedBox(width: 6),
            if (showElevation)
              Expanded(
                child: _CmHoverButton(
                  height: 24,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  borderRadius: 6,
                  bgColor: palette.brandSoftBg,
                  hoverBgColor: palette.brandSoftBg,
                  borderColor: palette.brandSoftBorder,
                  hoverBorderColor: palette.brandBlue,
                  onTap: () {
                    checkClickTime(client.id, () {
                      serverModel.setShowElevation(false);
                      bind.cmElevatePortable(connId: client.id);
                    });
                  },
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.security_rounded,
                        size: 13,
                        color: palette.brandBlue,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          translate('Elevate'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: palette.brandBlue,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return null;
  }

  Widget _buildBottomActionBar({
    required _CmPalette palette,
    required ServerModel serverModel,
    required Client client,
    required List<_PermissionItem> permItems,
    required bool supportsPerms,
    required bool isChatOpen,
    required bool canElevate,
  }) {
    // Case A: Unauthorized incoming request.
    if (!client.authorized && !client.disconnected) {
      final showAccept = serverModel.approveMode != 'password' &&
          !_restricting.contains(client.id);
      final showElevate = showAccept &&
          canElevate &&
          serverModel.showElevation &&
          client.type_() == ClientType.remote &&
          !_hideElevateInAcceptWindow;

      return Container(
        height: 66.0,
        padding: const EdgeInsets.fromLTRB(10, 5, 10, 6),
        decoration: BoxDecoration(
          color: palette.surfaceBg,
          border: Border(
            top: BorderSide(color: palette.border),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            SizedBox(
              height: 20.0,
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: palette.pendingAmber,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      translate('Request access to your device'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                  if (supportsPerms) ...[
                    const SizedBox(width: 6),
                    _CmHoverButton(
                      height: 20,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      borderRadius: 5,
                      bgColor:
                          _permsExpanded ? palette.brandSoftBg : palette.cardBg,
                      hoverBgColor: _permsExpanded
                          ? palette.brandSoftBg
                          : palette.hoverBg,
                      borderColor: _permsExpanded
                          ? palette.brandSoftBorder
                          : palette.border,
                      hoverBorderColor: _permsExpanded
                          ? palette.brandBlue
                          : palette.borderStrong,
                      onTap: () {
                        checkClickTime(client.id, () {
                          if (mounted) {
                            setState(() {
                              _permsExpanded = !_permsExpanded;
                            });
                          }
                        });
                      },
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            translate('Permissions'),
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: _permsExpanded
                                  ? palette.brandBlue
                                  : palette.textSecondary,
                            ),
                          ),
                          const SizedBox(width: 2),
                          Icon(
                            _permsExpanded
                                ? Icons.keyboard_arrow_up_rounded
                                : Icons.keyboard_arrow_down_rounded,
                            size: 13,
                            color: _permsExpanded
                                ? palette.brandBlue
                                : palette.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(
              height: 30.0,
              child: Row(
                children: [
                  Expanded(
                    child: _CmHoverButton(
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      borderRadius: 7,
                      bgColor: palette.dangerSoftBg,
                      hoverBgColor: palette.dangerHoverBg,
                      borderColor: palette.dangerSoftBorder,
                      hoverBorderColor: palette.danger,
                      onTap: () {
                        checkClickTime(client.id, () {
                          bind.cmCloseConnection(connId: client.id);
                        });
                      },
                      child: Text(
                        translate('Decline'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: palette.danger,
                        ),
                      ),
                    ),
                  ),
                  if (showAccept) ...[
                    const SizedBox(width: 6),
                    Expanded(
                      child: _CmHoverButton(
                        height: 30,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        borderRadius: 7,
                        bgColor: palette.brandBlue,
                        hoverBgColor: palette.brandBlueHover,
                        onTap: () {
                          checkClickTime(client.id, () {
                            if (!mounted ||
                                _restricting.contains(client.id) ||
                                client.disconnected ||
                                client.authorized ||
                                serverModel.approveMode == 'password' ||
                                _resolveActiveClient(serverModel) != client) {
                              return;
                            }
                            serverModel.sendLoginResponse(client, true);
                            if (serverModel.cmDockedInTopBar) {
                              serverModel.setCmTopBarCardVisible(false);
                            }
                            if (mounted) {
                              setState(() {
                                _cardExpanded = false;
                                _permsExpanded = false;
                              });
                            }
                          });
                        },
                        child: Text(
                          translate('Accept'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (showElevate) ...[
                    const SizedBox(width: 6),
                    Expanded(
                      child: Tooltip(
                        message: translate('accept_and_elevate_btn_tooltip'),
                        waitDuration: const Duration(milliseconds: 350),
                        child: _CmHoverButton(
                          height: 30,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          borderRadius: 7,
                          bgColor: palette.connectedGreen,
                          hoverBgColor:
                              palette.connectedGreen.withOpacity(0.88),
                          onTap: () {
                            checkClickTime(client.id, () {
                              if (!mounted ||
                                  _restricting.contains(client.id) ||
                                  client.disconnected ||
                                  client.authorized ||
                                  serverModel.approveMode == 'password' ||
                                  _resolveActiveClient(serverModel) != client) {
                                return;
                              }
                              serverModel.sendLoginResponse(client, true);
                              serverModel.setShowElevation(false);
                              bind.cmElevatePortable(connId: client.id);
                              if (serverModel.cmDockedInTopBar) {
                                serverModel.setCmTopBarCardVisible(false);
                              }
                              if (mounted) {
                                setState(() {
                                  _cardExpanded = false;
                                  _permsExpanded = false;
                                });
                              }
                            });
                          },
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(
                                Icons.security_rounded,
                                size: 12.5,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 3),
                              Flexible(
                                child: Text(
                                  translate('Elevate'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    // Case B: Disconnected.
    if (client.disconnected) {
      return Container(
        height: 42.0,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: palette.surfaceBg,
          border: Border(
            top: BorderSide(color: palette.border),
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: palette.textSecondary,
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                translate('Disconnected'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: palette.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            _CmHoverButton(
              height: 28,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              borderRadius: 7,
              bgColor: palette.brandBlue,
              hoverBgColor: palette.brandBlueHover,
              onTap: () {
                checkClickTime(client.id, () async {
                  await bind.cmRemoveDisconnectedConnection(connId: client.id);
                  if (await bind.cmGetClientsLength() == 0) {
                    windowManager.close();
                  }
                });
              },
              child: Text(
                translate('Close'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Case C: Authorized & Connected.
    final clientType = client.type_();
    final showChatOrFileBtn = clientType == ClientType.remote ||
        clientType == ClientType.file ||
        clientType == ClientType.camera;
    final enabledPermsCount = permItems.where((p) => p.enabled).length;

    return Container(
      height: 42.0,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: palette.surfaceBg,
        border: Border(
          top: BorderSide(color: palette.border),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: palette.connectedGreen,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            _formatElapsed(client),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: palette.textSecondary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (showChatOrFileBtn)
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      _CmIconButton(
                        size: 28,
                        borderRadius: 7,
                        icon: clientType == ClientType.file
                            ? Icons.swap_vert_rounded
                            : Icons.chat_bubble_outline_rounded,
                        iconSize: 14.5,
                        iconColor: isChatOpen
                            ? palette.primaryFg
                            : palette.textSecondary,
                        hoverIconColor: isChatOpen
                            ? palette.primaryFg
                            : palette.textPrimary,
                        bgColor:
                            isChatOpen ? palette.brandSoftBg : palette.cardBg,
                        hoverBgColor:
                            isChatOpen ? palette.brandSoftBg : palette.hoverBg,
                        borderColor: isChatOpen
                            ? palette.brandSoftBorder
                            : palette.border,
                        hoverBorderColor: isChatOpen
                            ? palette.primaryFg
                            : palette.borderStrong,
                        tooltip: clientType == ClientType.file
                            ? translate('Transfer file')
                            : translate('Chat'),
                        onTap: () {
                          checkClickTime(client.id, () {
                            if (clientType == ClientType.file) {
                              gFFI.chatModel.toggleCMFilePage();
                            } else {
                              gFFI.chatModel.toggleCMChatPage(
                                MessageKey(client.peerId, client.id),
                              );
                            }
                          });
                        },
                      ),
                      Positioned(
                        top: 3,
                        right: 3,
                        child: Obx(() {
                          if (client.unreadChatMessageCount.value <= 0) {
                            return const SizedBox.shrink();
                          }
                          return IgnorePointer(
                            child: Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: palette.dangerRed,
                                shape: BoxShape.circle,
                              ),
                            ),
                          );
                        }),
                      ),
                    ],
                  ),
                if (showChatOrFileBtn && supportsPerms)
                  const SizedBox(width: 5),
                if (supportsPerms)
                  Flexible(
                    child: _CmHoverButton(
                      height: 28,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      borderRadius: 7,
                      bgColor:
                          _permsExpanded ? palette.brandSoftBg : palette.cardBg,
                      hoverBgColor: _permsExpanded
                          ? palette.brandSoftBg
                          : palette.hoverBg,
                      borderColor: _permsExpanded
                          ? palette.brandSoftBorder
                          : palette.border,
                      hoverBorderColor: _permsExpanded
                          ? palette.primaryFg
                          : palette.borderStrong,
                      onTap: () {
                        checkClickTime(client.id, () {
                          if (mounted) {
                            setState(() {
                              _permsExpanded = !_permsExpanded;
                            });
                          }
                        });
                      },
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.shield_outlined,
                            size: 13,
                            color: _permsExpanded
                                ? palette.primaryFg
                                : palette.textSecondary,
                          ),
                          const SizedBox(width: 3),
                          Flexible(
                            child: Text(
                              translate('Permissions'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: _permsExpanded
                                    ? palette.primaryFg
                                    : palette.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 3),
                          Text(
                            '$enabledPermsCount',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: _permsExpanded
                                  ? palette.primaryFg
                                  : palette.textSecondary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(width: 5),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 92),
                  child: _CmHoverButton(
                    height: 28,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    borderRadius: 7,
                    bgColor: palette.dangerSolid,
                    hoverBgColor: palette.dangerSolid.withOpacity(.9),
                    borderColor: palette.dangerSoftBorder,
                    hoverBorderColor: palette.dangerRed,
                    onTap: () {
                      checkClickTime(client.id, () {
                        bind.cmCloseConnection(connId: client.id);
                      });
                    },
                    child: Text(
                      translate('Disconnect'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showAudioInputMenu(
    BuildContext context,
    TapDownDetails details,
    Client client,
  ) async {
    final devicesInfo = await AudioInput.getDevicesInfo(true, true);
    if (!mounted || !context.mounted) return;
    final List<String> devices = devicesInfo['devices'] as List<String>;
    if (devices.isEmpty) {
      msgBox(
        gFFI.sessionId,
        'custom-nocancel-info',
        'Prompt',
        'no_audio_input_device_tip',
        '',
        gFFI.dialogManager,
      );
      return;
    }

    final String currentDevice = devicesInfo['current'] as String;
    final x = details.globalPosition.dx;
    final y = details.globalPosition.dy;
    final position = RelativeRect.fromLTRB(x, y, x, y);
    final p = ClientPalette.of(context);
    final choice = await mod_menu.showMenu<String>(
      context: context,
      position: position,
      constraints: const BoxConstraints(minWidth: 240, maxWidth: 280),
      items: [
        for (final device in devices)
          mod_menu.PopupMenuItem<String>(
            value: device,
            height: 36,
            child: Row(children: [
              Icon(device == currentDevice ? Icons.check_rounded : Icons.mic_none_rounded,
                  size: 17, color: device == currentDevice ? p.primaryFg : p.muted),
              const SizedBox(width: 10),
              Expanded(child: Text(device, overflow: TextOverflow.ellipsis, maxLines: 2,
                  style: TextStyle(fontSize: 13, color: device == currentDevice ? p.primaryFg : p.title))),
            ]),
          ),
      ],
    );
    if (mounted && context.mounted && choice != null &&
        choice != currentDevice && !client.disconnected) {
      AudioInput.setDevice(choice, true, true);
    }
  }

  Future<bool> handleWindowCloseButton() async {
    final tabController = gFFI.serverModel.tabController;
    final connLength = tabController.length;
    if (connLength <= 1) {
      _cmClosedByOperator = true;
      windowManager.close();
      return true;
    } else {
      final bool res;
      if (!option2bool(
        kOptionEnableConfirmClosingTabs,
        bind.mainGetLocalOption(key: kOptionEnableConfirmClosingTabs),
      )) {
        res = true;
      } else {
        res = await closeConfirmDialog();
      }
      if (res) {
        // After the dialog, never before it: an external close while it is open must not
        // inherit an intent the user had not expressed yet.
        _cmClosedByOperator = true;
        windowManager.close();
      }
      return res;
    }
  }
}

/// Preserved for `server_model.dart` `_addTab` tab registration compatibility.
/// `ConnectionManager` renders the active client directly using Layout C.
Widget buildConnectionCard(Client client) {
  return SizedBox.shrink(key: ValueKey(client.id));
}

class _CmDragHandle extends StatefulWidget {
  final VoidCallback? onPointerDown;
  final VoidCallback? onDragStart;
  final Widget child;

  const _CmDragHandle({
    this.onPointerDown,
    this.onDragStart,
    required this.child,
  });

  @override
  State<_CmDragHandle> createState() => _CmDragHandleState();
}

class _CmDragHandleState extends State<_CmDragHandle> {
  static const double _kDragThreshold = 4.0;
  Offset? _downPosition;
  bool _dragStarted = false;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (event.buttons == kPrimaryMouseButton) {
          _downPosition = event.position;
          _dragStarted = false;
          widget.onPointerDown?.call();
        }
      },
      onPointerMove: (event) {
        final down = _downPosition;
        if (down == null || _dragStarted) return;
        if ((event.buttons & kPrimaryMouseButton) == 0) {
          _downPosition = null;
          return;
        }
        if ((event.position - down).distance >= _kDragThreshold) {
          _dragStarted = true;
          widget.onDragStart?.call();
          _startCmWindowDragging();
        }
      },
      onPointerUp: (_) {
        _downPosition = null;
        _dragStarted = false;
      },
      onPointerCancel: (_) {
        _downPosition = null;
        _dragStarted = false;
      },
      child: widget.child,
    );
  }
}

class _CmCollapsedBadgeSurface extends StatefulWidget {
  final _CmPalette palette;
  final VoidCallback onTap;
  final Widget Function(BuildContext context, bool hovered) builder;

  const _CmCollapsedBadgeSurface({
    required this.palette,
    required this.onTap,
    required this.builder,
  });

  @override
  State<_CmCollapsedBadgeSurface> createState() =>
      _CmCollapsedBadgeSurfaceState();
}

class _CmCollapsedBadgeSurfaceState extends State<_CmCollapsedBadgeSurface> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: widget.builder(context, _hovered),
      ),
    );
  }
}

class _CmHoverButton extends StatefulWidget {
  final double height;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final Color bgColor;
  final Color hoverBgColor;
  final Color? borderColor;
  final Color? hoverBorderColor;
  final bool enabled;
  final VoidCallback? onTap;
  final GestureTapDownCallback? onTapDown;
  final Widget child;

  const _CmHoverButton({
    required this.height,
    required this.padding,
    required this.borderRadius,
    required this.bgColor,
    required this.hoverBgColor,
    this.borderColor,
    this.hoverBorderColor,
    this.enabled = true,
    this.onTap,
    this.onTapDown,
    required this.child,
  });

  @override
  State<_CmHoverButton> createState() => _CmHoverButtonState();
}

class _CmHoverButtonState extends State<_CmHoverButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final activeBorder = _hovered && widget.enabled
        ? (widget.hoverBorderColor ?? widget.borderColor)
        : widget.borderColor;

    return MouseRegion(
      cursor:
          widget.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) {
        if (widget.enabled && !_hovered) {
          setState(() => _hovered = true);
        }
      },
      onExit: (_) {
        if (_hovered) {
          setState(() => _hovered = false);
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled ? widget.onTap : null,
        onTapDown: widget.enabled ? widget.onTapDown : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          height: widget.height,
          padding: widget.padding,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _hovered && widget.enabled
                ? widget.hoverBgColor
                : widget.bgColor,
            borderRadius: BorderRadius.circular(widget.borderRadius),
            border:
                activeBorder != null ? Border.all(color: activeBorder) : null,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

class _CmIconButton extends StatefulWidget {
  final double size;
  final double borderRadius;
  final IconData icon;
  final double iconSize;
  final Color iconColor;
  final Color hoverIconColor;
  final Color bgColor;
  final Color hoverBgColor;
  final Color? borderColor;
  final Color? hoverBorderColor;
  final String? tooltip;
  final VoidCallback onTap;

  const _CmIconButton({
    required this.size,
    required this.borderRadius,
    required this.icon,
    required this.iconSize,
    required this.iconColor,
    required this.hoverIconColor,
    required this.bgColor,
    required this.hoverBgColor,
    this.borderColor,
    this.hoverBorderColor,
    this.tooltip,
    required this.onTap,
  });

  @override
  State<_CmIconButton> createState() => _CmIconButtonState();
}

class _CmIconButtonState extends State<_CmIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final activeBorder = _hovered
        ? (widget.hoverBorderColor ?? widget.borderColor)
        : widget.borderColor;

    final btn = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: widget.size,
          height: widget.size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _hovered ? widget.hoverBgColor : widget.bgColor,
            borderRadius: BorderRadius.circular(widget.borderRadius),
            border:
                activeBorder != null ? Border.all(color: activeBorder) : null,
          ),
          child: Icon(
            widget.icon,
            size: widget.iconSize,
            color: _hovered ? widget.hoverIconColor : widget.iconColor,
          ),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      return Tooltip(
        message: widget.tooltip!,
        waitDuration: const Duration(milliseconds: 400),
        child: btn,
      );
    }
    return btn;
  }
}

void checkClickTime(int id, Function() callback) async {
  if (allowRemoteCMModification()) {
    callback();
    return;
  }
  var clickCallbackTime = DateTime.now().millisecondsSinceEpoch;
  await bind.cmCheckClickTime(connId: id);
  Timer(const Duration(milliseconds: 120), () async {
    var d = clickCallbackTime - await bind.cmGetClickTime();
    if (d > 120) callback();
  });
}

bool allowRemoteCMModification() {
  return option2bool(
    kOptionAllowRemoteCmModification,
    bind.mainGetLocalOption(key: kOptionAllowRemoteCmModification),
  );
}

class _FileTransferLogPage extends StatefulWidget {
  _FileTransferLogPage({Key? key}) : super(key: key);

  @override
  State<_FileTransferLogPage> createState() => __FileTransferLogPageState();
}

class __FileTransferLogPageState extends State<_FileTransferLogPage> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return statusList();
  }

  Widget generateCard(_CmPalette palette, Widget child) {
    return Container(
      decoration: BoxDecoration(
        color: palette.cardBg,
        borderRadius: BorderRadius.circular(8.0),
        border: Border.all(color: palette.border),
      ),
      child: child,
    );
  }

  Widget iconLabel(_CmPalette palette, CmFileLog item) {
    switch (item.action) {
      case CmFileAction.none:
        return const SizedBox.shrink();
      case CmFileAction.localToRemote:
      case CmFileAction.remoteToLocal:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Transform.rotate(
              angle: item.action == CmFileAction.remoteToLocal ? 0 : pi,
              child: SvgPicture.asset(
                "assets/arrow.svg",
                colorFilter: svgColor(palette.textSecondary),
              ),
            ),
            Text(
              item.action == CmFileAction.remoteToLocal
                  ? translate('Send')
                  : translate('Receive'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: palette.textSecondary),
            ),
          ],
        );
      case CmFileAction.remove:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.delete_outline_rounded, color: palette.textSecondary),
            Text(
              translate('Delete'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: palette.textSecondary),
            ),
          ],
        );
      case CmFileAction.createDir:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.create_new_folder_outlined,
                color: palette.textSecondary),
            Text(
              translate('Create Folder'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: palette.textSecondary),
            ),
          ],
        );
      case CmFileAction.rename:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.drive_file_move_outlined, color: palette.textSecondary),
            Text(
              translate('Rename'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: palette.textSecondary),
            ),
          ],
        );
    }
  }

  Widget statusList() {
    final palette = _CmPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(10.0),
      child: Obx(() {
        final jobTable = gFFI.cmFileModel.currentJobTable;
        if (jobTable.isEmpty) {
          return generateCard(
            palette,
            Center(
              child: Padding(
                padding: const EdgeInsets.all(12.0),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SvgPicture.asset(
                      "assets/transfer.svg",
                      colorFilter: svgColor(palette.textSecondary),
                      height: 36,
                    ).paddingOnly(bottom: 10),
                    Text(
                      translate("No transfers in progress"),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return ListView.builder(
          controller: _scrollController,
          itemCount: jobTable.length,
          itemBuilder: (BuildContext context, int index) {
            final item = jobTable[index];
            final progress = item.totalSize > 0
                ? (item.finishedSize / item.totalSize).clamp(0.0, 1.0)
                : 0.0;
            return Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: generateCard(
                palette,
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 8,
                    horizontal: 10,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 48,
                        child: iconLabel(palette, item),
                      ),
                      const SizedBox(width: 10.0),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.fileName,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: palette.textPrimary,
                              ),
                            ).paddingOnly(bottom: 4),
                            if (item.totalSize > 0)
                              Text(
                                '${translate("Total")} ${readableFileSize(item.totalSize.toDouble())}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: palette.textSecondary,
                                ),
                              ),
                            if (item.totalSize > 0 &&
                                item.state == JobState.inProgress)
                              Text(
                                '${translate("Speed")} ${readableFileSize(item.speed)}/s',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: palette.textSecondary,
                                ),
                              ),
                            if (item.isTransfer() &&
                                item.state != JobState.inProgress)
                              Text(
                                translate(item.display()),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: palette.textSecondary,
                                ),
                              ),
                            if (item.totalSize > 0 &&
                                item.state == JobState.inProgress)
                              LinearPercentIndicator(
                                padding: const EdgeInsets.only(right: 6),
                                animateFromLastPercent: true,
                                center: Text(
                                  '${(progress * 100).toStringAsFixed(0)}%',
                                  style: const TextStyle(
                                    fontSize: 10,
                                    color: Colors.white,
                                  ),
                                ),
                                barRadius: const Radius.circular(8),
                                percent: progress,
                                progressColor: palette.brandBlue,
                                backgroundColor: palette.hoverBg,
                                lineHeight: kDesktopFileTransferRowHeight,
                              ).paddingSymmetric(vertical: 8),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      }),
    );
  }
}
