import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/client_palette.dart';
import 'package:flutter_hbb/common/widgets/audio_input.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/page_body.dart';
import 'package:flutter_hbb/common/widgets/setting_widgets.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_keyboard_shortcuts_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_tab_page.dart';
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart'
    show DesktopTabController;
import 'package:flutter_hbb/desktop/widgets/update_progress.dart';
import 'package:flutter_hbb/desktop/widgets/account_ownership.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/account_devices.dart';
import 'package:flutter_hbb/models/printer_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/models/shortcut_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

const double _kSidebarWidth = 214;
const double _kCompactBreakpoint = 680;
const double _kContentMaxWidth = 800;
const String _kSettingPageControllerTag = 'settingPageController';
const String _kSettingPageTabKeyTag = 'settingPageTabKey';
const String _kSettingPageClearSearchTag = 'settingPageClearSearch';

class _TabInfo {
  final SettingsTabKey key;
  final String label;
  final IconData unselected;
  final IconData selected;
  const _TabInfo(this.key, this.label, this.unselected, this.selected);
}

class _SettingCardSpec {
  final SettingsTabKey tab;
  final String titleKey;
  final List<String> keywords;
  final Widget Function(BuildContext context) builder;

  const _SettingCardSpec({
    required this.tab,
    required this.titleKey,
    required this.keywords,
    required this.builder,
  });

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (titleKey.toLowerCase().contains(q)) return true;
    if (translate(titleKey).toLowerCase().contains(q)) return true;
    for (final kw in keywords) {
      if (kw.toLowerCase().contains(q)) return true;
      final tr = translate(kw);
      if (tr != kw && tr.toLowerCase().contains(q)) return true;
    }
    return false;
  }
}

enum SettingsTabKey {
  general,
  safety,
  network,
  display,
  account,
  printer,
  about,
}

class DesktopSettingPage extends StatefulWidget {
  final SettingsTabKey initialTabkey;
  static SettingsTabKey? _pendingTabKey;
  static final List<SettingsTabKey> tabKeys = [
    if (bind.mainGetBuildinOption(key: kOptionHideGeneralSetting) != 'Y')
      SettingsTabKey.general,
    if (!isWeb &&
        !bind.isOutgoingOnly() &&
        !bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideSecuritySetting) != 'Y')
      SettingsTabKey.safety,
    if (!bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideNetworkSetting) != 'Y')
      SettingsTabKey.network,
    if (!bind.isIncomingOnly()) SettingsTabKey.display,
    if (isDesktop && !bind.isDisableAccount()) SettingsTabKey.account,
    if (isWindows &&
        !bind.isDisableSettings() &&
        bind.mainGetBuildinOption(key: kOptionHideRemotePrinterSetting) != 'Y')
      SettingsTabKey.printer,
    SettingsTabKey.about,
  ];

  DesktopSettingPage({Key? key, required this.initialTabkey}) : super(key: key);

  @override
  State<DesktopSettingPage> createState() => _DesktopSettingPageState();

  static void switch2page(SettingsTabKey page) {
    try {
      final int index = tabKeys.indexOf(page);
      if (index == -1) {
        return;
      }
      _pendingTabKey = page;
      DesktopTabPage.onAddSetting(initialPage: page);
      if (Get.isRegistered<PageController>(tag: _kSettingPageControllerTag) &&
          Get.isRegistered<Rx<SettingsTabKey>>(tag: _kSettingPageTabKeyTag)) {
        _pendingTabKey = null;
        if (Get.isRegistered<VoidCallback>(tag: _kSettingPageClearSearchTag)) {
          Get.find<VoidCallback>(tag: _kSettingPageClearSearchTag).call();
        }
        final PageController controller =
            Get.find<PageController>(tag: _kSettingPageControllerTag);
        final Rx<SettingsTabKey> selected =
            Get.find<Rx<SettingsTabKey>>(tag: _kSettingPageTabKeyTag);
        selected.value = page;
        if (controller.hasClients) {
          controller.jumpToPage(index);
        } else {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (Get.isRegistered<PageController>(
                    tag: _kSettingPageControllerTag) &&
                identical(
                    Get.find<PageController>(tag: _kSettingPageControllerTag),
                    controller) &&
                controller.hasClients) {
              controller.jumpToPage(index);
            }
          });
        }
      }
    } catch (e) {
      debugPrintStack(label: '$e');
    }
  }
}

class _DesktopSettingPageState extends State<DesktopSettingPage>
    with
        TickerProviderStateMixin,
        AutomaticKeepAliveClientMixin,
        WidgetsBindingObserver {
  late final PageController controller;
  late final Rx<SettingsTabKey> selectedTab;

  final GlobalKey _contentStackKey = GlobalKey();
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _sidebarScrollController = ScrollController();
  final ScrollController _compactNavScrollController = ScrollController();
  final ScrollController _searchScrollController = ScrollController();

  final RxBool _block = false.obs;
  final RxBool _canBeBlocked = false.obs;
  final RxBool _securityLocked = (!isWeb && bind.mainIsInstalled()).obs;
  final RxBool _networkLocked = (!isWeb && bind.mainIsInstalled()).obs;

  String _searchQuery = '';
  Timer? _videoConnTimer;

  @override
  bool get wantKeepAlive => true;

  void _clearSearch() {
    if (_searchController.text.isNotEmpty || _searchQuery.isNotEmpty) {
      _searchController.clear();
      if (mounted) {
        setState(() => _searchQuery = '');
      } else {
        _searchQuery = '';
      }
    }
  }

  void _onPageChanged() {
    if (controller.hasClients && controller.page != null) {
      final int page = controller.page!.round();
      if (page >= 0 && page < DesktopSettingPage.tabKeys.length) {
        if (DesktopSettingPage.tabKeys[page] == SettingsTabKey.account &&
            selectedTab.value != SettingsTabKey.account) {
          localOwnership.refresh();
        }
        selectedTab.value = DesktopSettingPage.tabKeys[page];
      }
    }
  }

  @override
  void initState() {
    super.initState();
    final initialKey =
        DesktopSettingPage._pendingTabKey ?? widget.initialTabkey;
    DesktopSettingPage._pendingTabKey = null;
    var initialIndex = DesktopSettingPage.tabKeys.indexOf(initialKey);
    if (initialIndex == -1) {
      initialIndex = 0;
    }
    selectedTab = DesktopSettingPage.tabKeys[initialIndex].obs;
    if (selectedTab.value == SettingsTabKey.account) localOwnership.refresh();
    controller = PageController(initialPage: initialIndex);
    controller.addListener(_onPageChanged);

    Get.put<Rx<SettingsTabKey>>(selectedTab, tag: _kSettingPageTabKeyTag);
    Get.put<PageController>(controller, tag: _kSettingPageControllerTag);
    Get.put<VoidCallback>(_clearSearch, tag: _kSettingPageClearSearchTag);

    WidgetsBinding.instance.addObserver(this);
    _videoConnTimer =
        periodic_immediate(const Duration(milliseconds: 1000), () async {
      if (!mounted) {
        return;
      }
      final blocked = await canBeBlocked();
      if (!mounted) {
        return;
      }
      _canBeBlocked.value = blocked;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      shouldBeBlocked(_block, canBeBlocked);
    }
  }

  @override
  void dispose() {
    _videoConnTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    controller.removeListener(_onPageChanged);
    Get.delete<VoidCallback>(tag: _kSettingPageClearSearchTag);
    Get.delete<PageController>(tag: _kSettingPageControllerTag);
    Get.delete<Rx<SettingsTabKey>>(tag: _kSettingPageTabKeyTag);
    controller.dispose();
    _searchController.dispose();
    _sidebarScrollController.dispose();
    _compactNavScrollController.dispose();
    _searchScrollController.dispose();
    super.dispose();
  }

  List<_TabInfo> _settingTabs() {
    final List<_TabInfo> settingTabs = <_TabInfo>[];
    for (final tab in DesktopSettingPage.tabKeys) {
      switch (tab) {
        case SettingsTabKey.general:
          settingTabs.add(const _TabInfo(SettingsTabKey.general, 'General',
              Icons.grid_view_outlined, Icons.grid_view_rounded));
          break;
        case SettingsTabKey.safety:
          settingTabs.add(const _TabInfo(SettingsTabKey.safety, 'Security',
              Icons.shield_outlined, Icons.shield));
          break;
        case SettingsTabKey.network:
          settingTabs.add(const _TabInfo(SettingsTabKey.network, 'Network',
              Icons.language_rounded, Icons.language_rounded));
          break;
        case SettingsTabKey.display:
          settingTabs.add(const _TabInfo(SettingsTabKey.display, 'Display',
              Icons.desktop_windows_outlined, Icons.desktop_windows));
          break;
        case SettingsTabKey.account:
          settingTabs.add(const _TabInfo(SettingsTabKey.account, 'Account',
              Icons.person_outline, Icons.person));
          break;
        case SettingsTabKey.printer:
          settingTabs.add(const _TabInfo(SettingsTabKey.printer, 'Printer',
              Icons.print_outlined, Icons.print));
          break;
        case SettingsTabKey.about:
          settingTabs.add(const _TabInfo(SettingsTabKey.about, 'About',
              Icons.info_outline_rounded, Icons.info));
          break;
      }
    }
    return settingTabs;
  }

  List<_SettingCardSpec> _buildCardSpecs() {
    final specs = <_SettingCardSpec>[];
    final enabledTabs = DesktopSettingPage.tabKeys.toSet();

    if (enabledTabs.contains(SettingsTabKey.general)) {
      specs.addAll([
        _SettingCardSpec(
          tab: SettingsTabKey.general,
          titleKey: 'Appearance and language',
          keywords: const [
            'Theme',
            'Light',
            'Dark',
            'Follow System',
            'Language',
            'theme',
            'language',
            'dark',
            'light',
          ],
          builder: (_) => const _GeneralAppearanceCard(),
        ),
        _SettingCardSpec(
          tab: SettingsTabKey.general,
          titleKey: 'Window and service',
          keywords: const [
            'Service',
            'Start',
            'Stop',
            'Open connection in new tab',
            'Confirm before closing multiple tabs',
            'Check for software update on startup',
            'Auto update',
            'Enable Unicode input',
            'allow-remote-toolbar-docking-any-edge',
            'Sync clipboard between sessions',
            'keep-awake-during-outgoing-sessions-label',
            'Show monitor switch button on the main toolbar',
            'Show on the minimized toolbar',
            'Remove wallpaper during incoming sessions',
            'service',
            'tab',
            'update',
            'unicode',
            'toolbar',
            'clipboard',
            'wallpaper',
          ],
          builder: (_) => const _GeneralWindowServiceCard(),
        ),
        if (!bind.isIncomingOnly())
          _SettingCardSpec(
            tab: SettingsTabKey.general,
            titleKey: 'Keyboard shortcuts',
            keywords: const [
              'Enable keyboard shortcuts in remote session',
              'Pass-through to remote',
              'Configure shortcuts...',
              'shortcut',
              'hotkey',
              'keyboard',
            ],
            builder: (_) => const _GeneralShortcutsCard(),
          ),
        if (!isWeb)
          _SettingCardSpec(
            tab: SettingsTabKey.general,
            titleKey: 'Recording',
            keywords: const [
              'Audio Input Device',
              'Automatically record incoming sessions',
              'Automatically record outgoing sessions',
              'Directory',
              'audio',
              'mic',
              'record',
              'video',
            ],
            builder: (_) => const _GeneralAudioRecordCard(),
          ),
      ]);
    }

    if (enabledTabs.contains(SettingsTabKey.safety)) {
      specs.addAll([
        _SettingCardSpec(
          tab: SettingsTabKey.safety,
          titleKey: 'Incoming session and verification',
          keywords: const [
            'Hide connection management window',
            'Connection approval',
            'Accept sessions via password',
            'Accept sessions via click',
            'Accept sessions via both',
            'Password',
            'Use one-time password',
            'Use permanent password',
            'Use both passwords',
            'Set permanent password',
            'One-time password length',
            'Numeric one-time password',
            'hide cm',
            'cm',
            'password',
            'otp',
            'verification',
          ],
          builder: (_) => _SafetyIncomingCard(lockedRx: _securityLocked),
        ),
        _SettingCardSpec(
          tab: SettingsTabKey.safety,
          titleKey: 'LAN discovery and direct access',
          keywords: const [
            'LAN discovery',
            'Enable LAN discovery',
            'Enable direct IP access',
            'Port',
            'Use IP Whitelisting',
            'Use ID whitelisting',
            'auto_disconnect_option_tip',
            'Timeout in minutes',
            'keep-awake-during-incoming-sessions-label',
            'Enable RDP session sharing',
            'allow-only-conn-window-open-tip',
            'Unlock with PIN',
            'enable-2fa-title',
            'Telegram bot',
            'Enable trusted devices',
            'Change ID',
            'lan',
            '21118',
            'direct',
            'ip',
            'whitelist',
            'pin',
            '2fa',
            'totp',
            'rdp',
          ],
          builder: (_) => _SafetyLanDirectCard(lockedRx: _securityLocked),
        ),
        _SettingCardSpec(
          tab: SettingsTabKey.safety,
          titleKey: 'Permissions',
          keywords: const [
            'Full Access',
            'Screen Share',
            'Custom',
            'Enable keyboard/mouse',
            'Enable remote printer',
            'Enable clipboard',
            'Enable file transfer',
            'Enable audio',
            'Enable camera',
            'Enable terminal',
            'Enable TCP tunneling',
            'Enable remote restart',
            'Enable remote shutdown',
            'Enable recording session',
            'Enable blocking user input',
            'Enable privacy mode',
            'Enable remote configuration modification',
            'permission',
            'clipboard',
            'file',
            'audio',
            'camera',
            'terminal',
            'tunnel',
            'privacy',
          ],
          builder: (_) => _SafetyPermissionsCard(lockedRx: _securityLocked),
        ),
      ]);
    }

    if (enabledTabs.contains(SettingsTabKey.network)) {
      final hideServer =
          bind.mainGetBuildinOption(key: kOptionHideServerSetting) == 'Y';
      if (!hideServer) {
        specs.add(
          _SettingCardSpec(
            tab: SettingsTabKey.network,
            titleKey: 'ID/Relay Server',
            keywords: const [
              'ID Server',
              'Relay Server',
              'API Server',
              'Key',
              'Import server config',
              'Export Server Config',
              'hbbs',
              'hbbr',
              'server',
              'relay',
              'api',
              'key',
            ],
            builder: (_) => _NetworkServerCard(lockedRx: _networkLocked),
          ),
        );
      }
      specs.add(
        _SettingCardSpec(
          tab: SettingsTabKey.network,
          titleKey: 'TUN bypass and P2P',
          keywords: const [
            'Automatically bypass TUN',
            'Enable UDP hole punching',
            'Enable TCP hole punching',
            'Enable IPv6 P2P connection',
            'Enable WebRTC P2P connection',
            'Relay fallback delay in seconds',
            'Reuse one connection for port forwarding',
            'Use WebSocket',
            'Allow insecure TLS fallback',
            'Disable UDP',
            'Socks5/Http(s) Proxy',
            'tun',
            'clash',
            'mihomo',
            'udp',
            'tcp',
            'ipv6',
            'p2p',
            'webrtc',
            'websocket',
            'tls',
            'proxy',
            'socks5',
          ],
          builder: (_) => _NetworkTunP2pCard(lockedRx: _networkLocked),
        ),
      );
    }

    if (enabledTabs.contains(SettingsTabKey.display)) {
      specs.addAll([
        _SettingCardSpec(
          tab: SettingsTabKey.display,
          titleKey: 'Hardware codec and rendering',
          keywords: const [
            'Enable hardware codec',
            'Default Codec',
            'Capture screen using DirectX',
            'Use texture rendering',
            'Use D3D rendering',
            'Adaptive bitrate',
            'Always use software rendering',
            'hwcodec',
            'h265',
            'h264',
            'av1',
            'vp9',
            'vp8',
            'vram',
            'd3d',
            'directx',
            'abr',
            'codec',
            'gpu',
          ],
          builder: (_) => const _DisplayHwCodecCard(),
        ),
        if (!isWeb && isLinux)
          _SettingCardSpec(
            tab: SettingsTabKey.display,
            titleKey: 'Wayland',
            keywords: const [
              'Use DRM screen capture',
              'Clear Wayland screen selection',
              'wayland',
              'drm',
              'x11',
            ],
            builder: (_) => const WaylandCard(),
          ),
        _SettingCardSpec(
          tab: SettingsTabKey.display,
          titleKey: 'Display and session defaults',
          keywords: const [
            'Default View Style',
            'Scale original',
            'Scale adaptive',
            'Default Image Quality',
            'Good image quality',
            'Balanced',
            'Optimize reaction time',
            'Default Scroll Style',
            'Keyboard mode',
            'Default trackpad speed',
            'Privacy mode',
            'Show quality monitor',
            'Show remote cursor',
            'Enable file copy and paste',
            'True color (4:4:4)',
            'i444',
            'fps',
            'bitrate',
            'quality',
            'cursor',
            'trackpad',
          ],
          builder: (_) => const _DisplayDefaultsCard(),
        ),
      ]);
    }

    if (enabledTabs.contains(SettingsTabKey.printer)) {
      specs.addAll([
        _SettingCardSpec(
          tab: SettingsTabKey.printer,
          titleKey: 'Outgoing Print Jobs',
          keywords: const ['Printer', 'printer', 'print', 'driver'],
          builder: (_) => const _PrinterOutgoingCard(),
        ),
        _SettingCardSpec(
          tab: SettingsTabKey.printer,
          titleKey: 'Incoming Print Jobs',
          keywords: const [
            'Dismiss',
            'use-the-default-printer-tip',
            'use-the-selected-printer-tip',
            'auto-print-tip',
            'printer',
            'print',
          ],
          builder: (_) => const _PrinterIncomingCard(),
        ),
      ]);
    }

    if (enabledTabs.contains(SettingsTabKey.about)) {
      specs.add(
        _SettingCardSpec(
          tab: SettingsTabKey.about,
          titleKey: 'About',
          keywords: const [
            'RustDesk',
            'Version',
            'Build Date',
            'Fingerprint',
            'ID',
            'Log directory',
            'Config directory',
            'Check for updates',
            'about',
            'version',
            'fingerprint',
            'log',
            'config',
            'update',
          ],
          builder: (_) => const _AboutCard(),
        ),
      );
    }

    return specs;
  }

  List<Widget> _buildTabPages() {
    final children = <Widget>[];
    for (final tab in DesktopSettingPage.tabKeys) {
      switch (tab) {
        case SettingsTabKey.general:
          children.add(_SettingsTabScrollView(
            title: translate('General'),
            description:
                translate('Adjust appearance, language and startup behavior.'),
            children: [
              const _GeneralAppearanceCard(),
              const _GeneralWindowServiceCard(),
              if (!bind.isIncomingOnly()) const _GeneralShortcutsCard(),
              if (!isWeb) const _GeneralAudioRecordCard(),
            ],
          ));
          break;
        case SettingsTabKey.safety:
          children.add(_SettingsTabScrollView(
            title: translate('Security'),
            description: translate(
                'Choose how others can connect and what they can do.'),
            children: [
              if (!isWeb && bind.mainIsInstalled())
                Obx(() => _UnlockBanner(
                      locked: _securityLocked.value,
                      unlockLabel: translate('Unlock Security Settings'),
                      unlockedLabel: translate('Security'),
                      onUnlock: () => _securityLocked.value = false,
                      onLock: () => _securityLocked.value = true,
                    )),
              _SafetyIncomingCard(lockedRx: _securityLocked),
              _SafetyLanDirectCard(lockedRx: _securityLocked),
              _SafetyPermissionsCard(lockedRx: _securityLocked),
            ],
          ));
          break;
        case SettingsTabKey.network:
          final hideServer =
              bind.mainGetBuildinOption(key: kOptionHideServerSetting) == 'Y';
          children.add(_SettingsTabScrollView(
            title: translate('Network'),
            description:
                translate('Manage your connection and network preferences.'),
            children: [
              if (!isWeb && bind.mainIsInstalled())
                Obx(() => _UnlockBanner(
                      locked: _networkLocked.value,
                      unlockLabel: translate('Unlock Network Settings'),
                      unlockedLabel: translate('Network'),
                      onUnlock: () => _networkLocked.value = false,
                      onLock: () => _networkLocked.value = true,
                    )),
              if (!hideServer) _NetworkServerCard(lockedRx: _networkLocked),
              _NetworkTunP2pCard(lockedRx: _networkLocked),
            ],
          ));
          break;
        case SettingsTabKey.display:
          children.add(_SettingsTabScrollView(
            title: translate('Display'),
            description: translate(
                'Choose display quality and defaults for remote sessions.'),
            children: [
              const _DisplayHwCodecCard(),
              if (!isWeb && isLinux) const WaylandCard(),
              const _DisplayDefaultsCard(),
            ],
          ));
          break;
        case SettingsTabKey.account:
          children.add(_SettingsTabScrollView(
            title: translate('Account'),
            description: translate(
                'Signing in does not change ownership of this device.'),
            children: [
              _GroupCard(
                  icon: Icons.person_outline,
                  title: translate('Controller account'),
                  children: const [_SettingsPanel(child: ControllerAccount())]),
              _GroupCard(
                  icon: Icons.devices_outlined,
                  title: translate('Ownership and access'),
                  children: const [_SettingsPanel(child: LocalAccount())]),
            ],
          ));
          break;
        case SettingsTabKey.printer:
          children.add(_SettingsTabScrollView(
            title: translate('Printer'),
            description: translate(
                'Select a printer and how to handle remote print jobs.'),
            children: const [
              _PrinterOutgoingCard(),
              _PrinterIncomingCard(),
            ],
          ));
          break;
        case SettingsTabKey.about:
          children.add(_SettingsTabScrollView(
            title: translate('About'),
            description:
                translate('View version information and diagnostic files.'),
            children: const [
              _AboutCard(),
            ],
          ));
          break;
      }
    }
    return children;
  }

  Widget _buildBlock({required Widget child}) {
    return Obx(() {
      final videoConnBlock =
          _canBeBlocked.value && stateGlobal.videoConnCount > 0;
      return Stack(children: [
        buildRemoteBlock(
          block: _block,
          mask: false,
          use: canBeBlocked,
          child: preventMouseKeyBuilder(
            child: child,
            block: videoConnBlock,
          ),
        ),
        if (videoConnBlock)
          Container(
            color: Colors.black.withOpacity(0.5),
          ),
      ]);
    });
  }

  Widget _buildSearchField(BuildContext context, {required double height}) {
    final theme = Theme.of(context);
    final p = ClientPalette.of(context);
    final strongBorderColor = p.strongBorder;
    final textSec = p.label;

    return SizedBox(
      height: height,
      child: TextField(
        controller: _searchController,
        onChanged: (value) {
          setState(() => _searchQuery = value);
        },
        style: TextStyle(
          fontSize: 12.5,
          color: theme.colorScheme.onSurface,
        ),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: theme.cardColor,
          hintText: translate('Search settings...'),
          hintStyle: TextStyle(
            fontSize: 12.5,
            color: p.muted,
          ),
          contentPadding: const EdgeInsets.symmetric(vertical: 0),
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 16,
            color: p.muted,
          ),
          prefixIconConstraints: BoxConstraints(
            minWidth: 32,
            minHeight: height,
          ),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 15,
                    color: textSec,
                  ),
                  onPressed: _clearSearch,
                )
              : null,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: strongBorderColor, width: 1),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: strongBorderColor, width: 1),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: p.primaryFg, width: 1.2),
          ),
        ),
      ).workaroundFreezeLinuxMint(),
    );
  }

  Widget _buildSidebar(BuildContext context) {
    final theme = Theme.of(context);
    final p = ClientPalette.of(context);
    final sidebarBg = p.subtleSurface;
    final textSec = p.label;
    final tabs = _settingTabs();

    return Container(
      width: _kSidebarWidth,
      decoration: BoxDecoration(
        color: sidebarBg,
        border: Border(
          right: BorderSide(color: theme.dividerColor, width: 1),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isWeb && Navigator.canPop(context))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      if (Navigator.canPop(context)) {
                        Navigator.pop(context);
                      }
                    },
                  ),
                  Text(
                    translate('Settings'),
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          if (isDesktop) ...[
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                alignment: AlignmentDirectional.centerStart,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                visualDensity: VisualDensity.compact,
                foregroundColor: p.label,
                side: BorderSide(color: p.border),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () {
                if (Get.isRegistered<DesktopTabController>()) {
                  Get.find<DesktopTabController>()
                      .jumpToByKey(kTabLabelHomePage);
                }
              },
              icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 12),
              label: Text(translate('Back to home'),
                  style: const TextStyle(fontSize: 12.5)),
            ),
            const SizedBox(height: 12),
          ],
          _buildSearchField(context, height: 32),
          const SizedBox(height: 10),
          Expanded(
            child: ListView.separated(
              controller: _sidebarScrollController,
              itemCount: tabs.length,
              separatorBuilder: (_, __) => const SizedBox(height: 3),
              itemBuilder: (context, idx) {
                final tab = tabs[idx];
                return Obx(() {
                  final currentTab = selectedTab.value;
                  final active =
                      _searchQuery.trim().isEmpty && currentTab == tab.key;
                  return Material(
                    color: active ? p.primaryBg : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      hoverColor: const Color(0xFF94A3B8).withOpacity(0.10),
                      onTap: () {
                        final index =
                            DesktopSettingPage.tabKeys.indexOf(tab.key);
                        if (index == -1) return;
                        _clearSearch();
                        selectedTab.value = tab.key;
                        if (controller.hasClients) {
                          controller.jumpToPage(index);
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 9),
                        child: Row(
                          children: [
                            Icon(
                              active ? tab.selected : tab.unselected,
                              size: 16,
                              color: active ? p.primaryFg : textSec,
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Text(
                                translate(tab.label),
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: active
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: active ? p.primaryFg : textSec,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                });
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactNavPill(
    _TabInfo tab, {
    required bool active,
    required Color activeBg,
    required Color activeFg,
    required Color activeBorder,
    required Color textSec,
  }) {
    return Material(
      color: active ? activeBg : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: active ? activeBorder : Colors.transparent,
          width: 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        hoverColor: const Color(0xFF94A3B8).withOpacity(0.10),
        onTap: () {
          final index = DesktopSettingPage.tabKeys.indexOf(tab.key);
          if (index == -1) return;
          _clearSearch();
          selectedTab.value = tab.key;
          if (controller.hasClients) {
            controller.jumpToPage(index);
          }
        },
        child: SizedBox(
          height: 30,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  active ? tab.selected : tab.unselected,
                  size: 14.5,
                  color: active ? activeFg : textSec,
                ),
                const SizedBox(width: 6),
                Text(
                  translate(tab.label),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: active ? activeFg : textSec,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompactTopNav(BuildContext context) {
    final theme = Theme.of(context);
    final p = ClientPalette.of(context);
    final navBg = p.subtleSurface;
    final bottomBorderColor = p.border;
    final textSec = p.label;
    final activeBg = p.primaryBg;
    final activeFg = p.primaryFg;
    final activeBorder = p.primaryBorder;
    final tabs = _settingTabs();
    final searching = _searchQuery.trim().isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        color: navBg,
        border: Border(
          bottom: BorderSide(color: bottomBorderColor, width: 1),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isWeb && Navigator.canPop(context))
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      if (Navigator.canPop(context)) {
                        Navigator.pop(context);
                      }
                    },
                  ),
                  Text(
                    translate('Settings'),
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          _buildSearchField(context, height: 33),
          const SizedBox(height: 8),
          SingleChildScrollView(
            controller: _compactNavScrollController,
            scrollDirection: Axis.horizontal,
            child: Obx(() {
              final currentTab = selectedTab.value;
              return Row(
                children: [
                  for (int i = 0; i < tabs.length; i++) ...[
                    _buildCompactNavPill(
                      tabs[i],
                      active: !searching && currentTab == tabs[i].key,
                      activeBg: activeBg,
                      activeFg: activeFg,
                      activeBorder: activeBorder,
                      textSec: textSec,
                    ),
                    if (i != tabs.length - 1) const SizedBox(width: 6),
                  ],
                ],
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchResults(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final horizontalPadding =
        MediaQuery.sizeOf(context).width < _kCompactBreakpoint ? 14.0 : 28.0;
    final query = _searchQuery.trim();
    final matched =
        _buildCardSpecs().where((spec) => spec.matches(query)).toList();
    final hasSafety = matched.any((s) => s.tab == SettingsTabKey.safety);
    final hasNetwork = matched.any((s) => s.tab == SettingsTabKey.network);

    return SingleChildScrollView(
      controller: _searchScrollController,
      padding:
          EdgeInsets.fromLTRB(horizontalPadding, 18, horizontalPadding, 24),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _kContentMaxWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${translate('Search')}: $query',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  _CompactButton(
                    label: translate('Clear'),
                    icon: Icons.close_rounded,
                    onPressed: _clearSearch,
                  ),
                ],
              ),
              const SizedBox(height: 13),
              if (hasSafety && !isWeb && bind.mainIsInstalled()) ...[
                Obx(() => _UnlockBanner(
                      locked: _securityLocked.value,
                      unlockLabel: translate('Unlock Security Settings'),
                      unlockedLabel: translate('Security'),
                      onUnlock: () => _securityLocked.value = false,
                      onLock: () => _securityLocked.value = true,
                    )),
                const SizedBox(height: 12),
              ],
              if (hasNetwork && !isWeb && bind.mainIsInstalled()) ...[
                Obx(() => _UnlockBanner(
                      locked: _networkLocked.value,
                      unlockLabel: translate('Unlock Network Settings'),
                      unlockedLabel: translate('Network'),
                      onUnlock: () => _networkLocked.value = false,
                      onLock: () => _networkLocked.value = true,
                    )),
                const SizedBox(height: 12),
              ],
              if (matched.isEmpty)
                _GroupCard(
                  icon: Icons.search_off_rounded,
                  title: translate('Search'),
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      child: Center(
                        child: Text(
                          translate('Empty'),
                          style: TextStyle(
                            fontSize: 13,
                            color: isDark
                                ? const Color(0xFF94A3B8)
                                : const Color(0xFF64748B),
                          ),
                        ),
                      ),
                    ),
                  ],
                )
              else
                ...matched.map(
                  (spec) => Padding(
                    padding: const EdgeInsets.only(bottom: 13),
                    child: spec.builder(context),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final contentBg = ClientPalette.of(context).surface;
    final searching = _searchQuery.trim().isNotEmpty;

    final contentPane = Container(
      key: _contentStackKey,
      color: contentBg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: searching,
            child: PageView(
              controller: controller,
              physics: const NeverScrollableScrollPhysics(),
              children: _buildTabPages(),
            ),
          ),
          if (searching) _buildSearchResults(context),
        ],
      ),
    );

    return Scaffold(
      backgroundColor: contentBg,
      body: _buildBlock(
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= _kCompactBreakpoint) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildSidebar(context),
                  Expanded(child: contentPane),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildCompactTopNav(context),
                Expanded(child: contentPane),
              ],
            );
          },
        ),
      ),
    );
  }
}

//#region Reusable Clean Building Blocks

class _SettingsPanel extends StatelessWidget {
  final Widget child;
  const _SettingsPanel({required this.child});
  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.border),
          color: p.subtleSurface),
      child: child,
    );
  }
}

class _SettingsTabScrollView extends StatefulWidget {
  final String description;
  final String title;
  final List<Widget> children;

  const _SettingsTabScrollView({
    required this.description,
    required this.title,
    required this.children,
  });

  @override
  State<_SettingsTabScrollView> createState() => _SettingsTabScrollViewState();
}

class _SettingsTabScrollViewState extends State<_SettingsTabScrollView>
    with AutomaticKeepAliveClientMixin {
  final ScrollController _scrollController = ScrollController();

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final horizontalPadding =
        MediaQuery.sizeOf(context).width < _kCompactBreakpoint ? 14.0 : 28.0;
    return SingleChildScrollView(
      controller: _scrollController,
      padding:
          EdgeInsets.fromLTRB(horizontalPadding, 18, horizontalPadding, 24),
      child: Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _kContentMaxWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.title,
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(widget.description,
                  style: TextStyle(
                      color: ClientPalette.of(context).muted,
                      fontSize: 13,
                      height: 1.5)),
              const SizedBox(height: 20),
              for (int i = 0; i < widget.children.length; i++) ...[
                widget.children[i],
                if (i != widget.children.length - 1) const SizedBox(height: 13),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _GroupCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final Widget? titleBadge;
  final Widget? trailing;
  final List<Widget> children;
  final bool locked;

  const _GroupCard({
    required this.icon,
    required this.title,
    this.titleBadge,
    this.trailing,
    required this.children,
    this.locked = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = ClientPalette.of(context);
    return Container(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: p.border)),
      ),
      padding: const EdgeInsets.only(top: 17, bottom: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: p.primaryFg),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                  if (titleBadge != null) ...[
                    const SizedBox(width: 8),
                    titleBadge!,
                  ],
                ],
              ),
              if (trailing != null)
                locked
                    ? Opacity(
                        opacity: 0.55,
                        child: preventMouseKeyBuilder(
                          block: true,
                          child: trailing!,
                        ),
                      )
                    : trailing!,
            ],
          ),
          if (children.isNotEmpty) ...[
            const SizedBox(height: 14),
            locked
                ? Opacity(
                    opacity: 0.55,
                    child: preventMouseKeyBuilder(
                      block: true,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: children,
                      ),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: children,
                  ),
          ],
        ],
      ),
    );
  }
}

class _SegmentOption<T> {
  final T value;
  final String label;
  const _SegmentOption(this.value, this.label);
}

class _SegmentedControl<T> extends StatelessWidget {
  final List<_SegmentOption<T>> options;
  final T value;
  final ValueChanged<T>? onChanged;
  final bool enabled;

  const _SegmentedControl({
    required this.options,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final trackBg = isDark ? const Color(0xFF12161E) : const Color(0xFFF3F6FA);
    final borderColor =
        isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
    final inactiveColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
    final interactive = enabled && onChanged != null;
    final selectedColor = ClientPalette(isDark).primaryFg;

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: trackBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Wrap(
        spacing: 2,
        runSpacing: 2,
        children: options.map((opt) {
          final selected = opt.value == value;
          return MouseRegion(
            cursor: interactive
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            child: GestureDetector(
              onTap:
                  interactive && !selected ? () => onChanged!(opt.value) : null,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                decoration: BoxDecoration(
                  color: selected ? theme.cardColor : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                  boxShadow: selected
                      ? [
                          BoxShadow(
                            color:
                                Colors.black.withOpacity(isDark ? 0.25 : 0.08),
                            blurRadius: 2,
                            offset: const Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: Text(
                  opt.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: selected
                        ? (interactive
                            ? selectedColor
                            : selectedColor.withOpacity(0.55))
                        : (interactive
                            ? inactiveColor
                            : inactiveColor.withOpacity(0.5)),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

class _SettingRow extends StatelessWidget {
  final String title;
  final Widget? titleBadge;
  final String? tipKey;
  final String? tooltipText;
  final Widget trailing;
  final bool showTopBorder;
  final bool enabled;
  final bool wrap;

  const _SettingRow({
    required this.title,
    this.titleBadge,
    this.tipKey,
    this.tooltipText,
    required this.trailing,
    this.showTopBorder = true,
    this.enabled = true,
    this.wrap = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dividerColor = ClientPalette.of(context).border;
    final titleColor = enabled
        ? theme.colorScheme.onSurface
        : disabledTextColor(context, false);

    final titleRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: titleColor,
            ),
          ),
        ),
        if (titleBadge != null) ...[
          const SizedBox(width: 8),
          titleBadge!,
        ],
        if (tipKey != null) InfoTooltipIcon(tipKey: tipKey!),
        if (tooltipText != null)
          Tooltip(
            message: tooltipText!,
            waitDuration: const Duration(milliseconds: 250),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Icon(
                Icons.help_outline,
                size: 16,
                color: theme.hintColor,
              ),
            ),
          ),
      ],
    );

    return Container(
      constraints: const BoxConstraints(minHeight: 38),
      padding: EdgeInsets.only(top: showTopBorder ? 10 : 0, bottom: 2),
      margin: EdgeInsets.only(top: showTopBorder ? 8 : 0),
      decoration: showTopBorder
          ? BoxDecoration(
              border: Border(
                top: BorderSide(color: dividerColor, width: 1),
              ),
            )
          : null,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isSwitchTrailing = trailing is _CleanSwitch;
          if (!isSwitchTrailing && constraints.maxWidth < 360) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                titleRow,
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: trailing,
                ),
              ],
            );
          }
          final useWrap =
              wrap || (!isSwitchTrailing && constraints.maxWidth < 420);
          if (useWrap) {
            return Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                titleRow,
                trailing,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: titleRow),
              const SizedBox(width: 12),
              trailing,
            ],
          );
        },
      ),
    );
  }
}

class _CleanSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const _CleanSwitch({
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = ClientPalette(isDark).brand;
    final enabled = onChanged != null;
    return SizedBox(
      height: 26,
      child: Transform.scale(
        scale: 0.82,
        alignment: Alignment.centerRight,
        child: Switch(
          value: value,
          onChanged: onChanged,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          thumbColor: MaterialStateProperty.resolveWith((states) {
            if (!enabled) {
              return isDark ? const Color(0xFF64748B) : const Color(0xFFF1F5F9);
            }
            return Colors.white;
          }),
          trackColor: MaterialStateProperty.resolveWith((states) {
            final selected = states.contains(MaterialState.selected);
            if (!enabled) {
              return selected
                  ? accent.withOpacity(0.4)
                  : (isDark
                      ? const Color(0xFF283040)
                      : const Color(0xFFE2E8F0));
            }
            return selected
                ? accent
                : (isDark ? const Color(0xFF374258) : const Color(0xFFCBD5E1));
          }),
        ),
      ),
    );
  }
}

class _SwitchCell extends StatelessWidget {
  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? tipKey;
  final String? tooltipText;

  const _SwitchCell({
    required this.label,
    required this.value,
    required this.onChanged,
    this.tipKey,
    this.tooltipText,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final fill = isDark ? const Color(0xFF11151D) : const Color(0xFFF4F7FB);
    final border = isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
    final enabled = onChanged != null;

    return Material(
      color: fill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: border, width: 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        hoverColor: ClientPalette(isDark).primaryFg.withOpacity(0.05),
        onTap: enabled ? () => onChanged!(!value) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: enabled
                              ? theme.colorScheme.onSurface
                              : disabledTextColor(context, false),
                        ),
                      ),
                    ),
                    if (tipKey != null) InfoTooltipIcon(tipKey: tipKey!),
                    if (tooltipText != null)
                      Tooltip(
                        message: tooltipText!,
                        waitDuration: const Duration(milliseconds: 250),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Icon(
                            Icons.help_outline,
                            size: 15,
                            color: theme.hintColor,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              _CleanSwitch(value: value, onChanged: onChanged),
            ],
          ),
        ),
      ),
    );
  }
}

class _OptionSwitchCell extends StatefulWidget {
  final String labelKey;
  final String optionKey;
  final bool isServer;
  final bool enabled;
  final bool? fakeValue;
  final String? tipKey;
  final String? tooltipText;
  final bool Function()? optGetter;
  final Future<void> Function(String, bool)? optSetter;
  final ValueChanged<bool>? onUpdated;

  const _OptionSwitchCell({
    required this.labelKey,
    required this.optionKey,
    this.isServer = true,
    this.enabled = true,
    this.fakeValue,
    this.tipKey,
    this.tooltipText,
    this.optGetter,
    this.optSetter,
    this.onUpdated,
  });

  @override
  State<_OptionSwitchCell> createState() => _OptionSwitchCellState();
}

class _OptionSwitchCellState extends State<_OptionSwitchCell> {
  bool _readValue() {
    if (widget.fakeValue != null) {
      return widget.fakeValue!;
    }
    if (widget.optGetter != null) {
      return widget.optGetter!();
    }
    return widget.isServer
        ? mainGetBoolOptionSync(widget.optionKey)
        : mainGetLocalBoolOptionSync(widget.optionKey);
  }

  @override
  Widget build(BuildContext context) {
    final isOptFixed = isOptionFixed(widget.optionKey);
    final canEdit = widget.enabled && !isOptFixed && widget.fakeValue == null;
    final current = _readValue();

    return _SwitchCell(
      label: translate(widget.labelKey),
      value: current,
      tipKey: widget.tipKey,
      tooltipText: widget.tooltipText,
      onChanged: canEdit
          ? (next) async {
              final setter = widget.optSetter ??
                  (widget.isServer
                      ? mainSetBoolOption
                      : mainSetLocalBoolOption);
              await setter(widget.optionKey, next);
              final after = _readValue();
              if (mounted) {
                setState(() {});
              }
              widget.onUpdated?.call(after);
            }
          : null,
    );
  }
}

class _SwitchMatrix extends StatelessWidget {
  final List<Widget> cells;
  final bool showTopBorder;

  const _SwitchMatrix({
    required this.cells,
    this.showTopBorder = false,
  });

  @override
  Widget build(BuildContext context) {
    if (cells.isEmpty) return const SizedBox.shrink();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dividerColor =
        isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);

    return Container(
      padding: EdgeInsets.only(top: showTopBorder ? 11 : 0),
      margin: EdgeInsets.only(top: showTopBorder ? 9 : 0),
      decoration: showTopBorder
          ? BoxDecoration(
              border: Border(top: BorderSide(color: dividerColor, width: 1)),
            )
          : null,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final twoCol = constraints.maxWidth >= 480;
          if (!twoCol) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (int i = 0; i < cells.length; i++) ...[
                  cells[i],
                  if (i != cells.length - 1) const SizedBox(height: 8),
                ],
              ],
            );
          }

          final rows = <Widget>[];
          for (int i = 0; i < cells.length; i += 2) {
            rows.add(
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: cells[i]),
                    const SizedBox(width: 8),
                    Expanded(
                      child: i + 1 < cells.length
                          ? cells[i + 1]
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            );
            if (i + 2 < cells.length) {
              rows.add(const SizedBox(height: 8));
            }
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rows,
          );
        },
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final bool isOk;
  final String text;

  const _StatusPill({required this.isOk, required this.text});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = isOk
        ? (isDark ? const Color(0xFF34D399) : const Color(0xFF059669))
        : (isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309));
    final bg = isOk
        ? (isDark ? const Color(0x2410B981) : const Color(0xFFECFDF5))
        : (isDark ? const Color(0x24F59E0B) : const Color(0xFFFFFBEB));
    final border = isOk
        ? (isDark ? const Color(0x4734D399) : const Color(0xFFA7F3D0))
        : (isDark ? const Color(0x4DFBBF24) : const Color(0xFFFDE68A));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border, width: 1),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}

class _CompactButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool primary;
  final bool danger;
  final String? tooltip;

  const _CompactButton({
    required this.label,
    this.icon,
    required this.onPressed,
    this.primary = false,
    this.danger = false,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final strongBorder =
        isDark ? const Color(0xFF374258) : const Color(0xFFCBD5E1);
    final dangerColor =
        isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626);

    final Widget btn;
    if (primary) {
      btn = SizedBox(
        height: 30,
        child: ElevatedButton(
          onPressed: onPressed,
          style: ElevatedButton.styleFrom(
            backgroundColor: danger ? dangerColor : ClientPalette(isDark).brand,
            foregroundColor: Colors.white,
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(7),
            ),
            textStyle:
                const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 14),
                const SizedBox(width: 5),
              ],
              Text(label),
            ],
          ),
        ),
      );
    } else {
      btn = SizedBox(
        height: 30,
        child: OutlinedButton(
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            backgroundColor: theme.cardColor,
            foregroundColor: danger ? dangerColor : theme.colorScheme.onSurface,
            side: BorderSide(
              color: danger ? dangerColor.withOpacity(0.55) : strongBorder,
              width: 1,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 11),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(7),
            ),
            textStyle:
                const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 14),
                const SizedBox(width: 5),
              ],
              Text(label),
            ],
          ),
        ),
      );
    }

    if (tooltip != null && tooltip!.isNotEmpty) {
      return Tooltip(message: tooltip!, child: btn);
    }
    return btn;
  }
}

class _UnlockBanner extends StatelessWidget {
  final bool locked;
  final String unlockLabel;
  final String unlockedLabel;
  final VoidCallback onUnlock;
  final VoidCallback onLock;

  const _UnlockBanner({
    required this.locked,
    required this.unlockLabel,
    required this.unlockedLabel,
    required this.onUnlock,
    required this.onLock,
  });

  Future<void> _handleUnlock() async {
    final unlockPin = bind.mainGetUnlockPin();
    if (unlockPin.isEmpty || isUnlockPinDisabled()) {
      final checked = await callMainCheckSuperUserPermission();
      if (checked) {
        onUnlock();
      }
    } else {
      checkUnlockPinDialog(unlockPin, onUnlock);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final fg = locked
        ? (isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309))
        : (isDark ? const Color(0xFF34D399) : const Color(0xFF059669));
    final bg = locked
        ? (isDark ? const Color(0x24F59E0B) : const Color(0xFFFFFBEB))
        : (isDark ? const Color(0x2410B981) : const Color(0xFFECFDF5));
    final border = locked
        ? (isDark ? const Color(0x4DFBBF24) : const Color(0xFFFDE68A))
        : (isDark ? const Color(0x4734D399) : const Color(0xFFA7F3D0));

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: border, width: 1),
      ),
      child: Row(
        children: [
          Icon(
            locked ? Icons.lock_outline_rounded : Icons.lock_open_rounded,
            size: 16,
            color: fg,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              locked ? unlockLabel : unlockedLabel,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            height: 27,
            child: OutlinedButton(
              onPressed: locked ? _handleUnlock : onLock,
              style: OutlinedButton.styleFrom(
                backgroundColor: theme.cardColor,
                foregroundColor: fg,
                side: BorderSide(color: fg.withOpacity(0.7), width: 1),
                padding: const EdgeInsets.symmetric(horizontal: 11),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
                textStyle:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              child: Text(locked ? unlockLabel : translate('Lock')),
            ),
          ),
        ],
      ),
    );
  }
}

InputDecoration _compactInputDecoration(
  BuildContext context, {
  String? hintText,
  String? errorText,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final fill = isDark ? const Color(0xFF11151D) : const Color(0xFFF4F7FB);
  final borderColor =
      isDark ? const Color(0xFF374258) : const Color(0xFFCBD5E1);
  return InputDecoration(
    isDense: true,
    filled: true,
    fillColor: fill,
    hintText: hintText,
    errorText: (errorText != null && errorText.isNotEmpty) ? errorText : null,
    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: BorderSide(color: borderColor, width: 1),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: BorderSide(color: borderColor, width: 1),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(7),
      borderSide: BorderSide(color: ClientPalette(isDark).primaryFg, width: 1.2),
    ),
  );
}

//#endregion

//#region Tab 1: General Cards

class _GeneralAppearanceCard extends StatefulWidget {
  const _GeneralAppearanceCard();

  @override
  State<_GeneralAppearanceCard> createState() => _GeneralAppearanceCardState();
}

class _GeneralAppearanceCardState extends State<_GeneralAppearanceCard> {
  late final Future<String> _langsFuture;

  @override
  void initState() {
    super.initState();
    _langsFuture = bind.mainGetLangs();
  }

  @override
  Widget build(BuildContext context) {
    final currentTheme = MyTheme.getThemeModePreference().toShortString();
    final isThemeFixed = isOptionFixed(kCommConfKeyTheme);

    return _GroupCard(
      icon: Icons.palette_outlined,
      title: translate('Appearance and language'),
      children: [
        _SettingRow(
          title: translate('Theme'),
          showTopBorder: false,
          enabled: !isThemeFixed,
          wrap: true,
          trailing: _SegmentedControl<String>(
            value: currentTheme,
            enabled: !isThemeFixed,
            options: [
              _SegmentOption('light', translate('Light')),
              _SegmentOption('dark', translate('Dark')),
              _SegmentOption('system', translate('Follow System')),
            ],
            onChanged: isThemeFixed
                ? null
                : (value) async {
                    await MyTheme.changeDarkMode(
                        MyTheme.themeModeFromString(value));
                    if (mounted) setState(() {});
                  },
          ),
        ),
        _SettingRow(
          title: translate('Language'),
          trailing: SizedBox(
            width: 220,
            child: futureBuilder(
              future: _langsFuture,
              hasData: (data) {
                final List<dynamic> langsList = jsonDecode(data as String);
                final Map<String, String> langsMap = {
                  for (var v in langsList) v[0]: v[1]
                };
                final keys = <String>[defaultOptionLang, ...langsMap.keys];
                final values = <String>[
                  translate('Default'),
                  ...langsMap.values
                ];
                String currentKey =
                    bind.mainGetLocalOption(key: kCommConfKeyLang);
                if (!keys.contains(currentKey)) {
                  currentKey = defaultOptionLang;
                }
                final isOptFixed = isOptionFixed(kCommConfKeyLang);
                return ComboBox(
                  keys: keys,
                  values: values,
                  initialKey: currentKey,
                  enabled: !isOptFixed,
                  onChanged: (key) async {
                    await bind.mainSetLocalOption(
                        key: kCommConfKeyLang, value: key);
                    if (isWeb) reloadCurrentWindow();
                    if (!isWeb) reloadAllWindows();
                    if (!isWeb) bind.mainChangeLanguage(lang: key);
                  },
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _GeneralWindowServiceCard extends StatefulWidget {
  const _GeneralWindowServiceCard();

  @override
  State<_GeneralWindowServiceCard> createState() =>
      _GeneralWindowServiceCardState();
}

class _GeneralWindowServiceCardState extends State<_GeneralWindowServiceCard> {
  final RxBool _serviceStop =
      isWeb ? RxBool(false) : Get.find<RxBool>(tag: 'stop-service');
  final RxBool _serviceBtnEnabled = true.obs;
  Timer? _serviceBtnTimer;
  Future<bool>? _supportRemoveWallpaperFuture;

  @override
  void initState() {
    super.initState();
    if (!isWeb && !bind.isOutgoingOnly()) {
      _supportRemoveWallpaperFuture = bind.mainSupportRemoveWallpaper();
    }
  }

  @override
  void dispose() {
    _serviceBtnTimer?.cancel();
    super.dispose();
  }

  Widget _buildServiceRow() {
    if (isWeb || isLinux || bind.isOutgoingOnly()) {
      return const SizedBox.shrink();
    }
    final hideStopService =
        bind.mainGetBuildinOption(key: kOptionHideStopService) == 'Y';

    return Obx(() {
      if (hideStopService && !_serviceStop.value) {
        return const SizedBox.shrink();
      }
      final stopped = _serviceStop.value;
      return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _SettingsPanel(
            child: _SettingRow(
              title: translate('Service'),
              showTopBorder: false,
              titleBadge: _StatusPill(
                isOk: !stopped,
                text: stopped ? translate('Stop') : translate('Ready'),
              ),
              trailing: _CompactButton(
                label: translate(stopped ? 'Start' : 'Stop'),
                icon: stopped
                    ? Icons.play_arrow_rounded
                    : Icons.stop_circle_outlined,
                onPressed: _serviceBtnEnabled.value
                    ? () async {
                        _serviceBtnEnabled.value = false;
                        await start_service(stopped);
                        _serviceBtnTimer?.cancel();
                        _serviceBtnTimer =
                            Timer(const Duration(seconds: 1), () {
                          if (mounted) {
                            _serviceBtnEnabled.value = true;
                          }
                        });
                      }
                    : null,
              ),
            ),
          ));
    });
  }

  Widget _buildWallpaperRow() {
    if (_supportRemoveWallpaperFuture == null) {
      return const SizedBox.shrink();
    }
    return futureBuilder(
      future: _supportRemoveWallpaperFuture!,
      hasData: (data) {
        if (data is! bool || !data) {
          return const SizedBox.shrink();
        }
        final value = mainGetBoolOptionSync(kOptionAllowRemoveWallpaper);
        final isFixed = isOptionFixed(kOptionAllowRemoveWallpaper);
        return _SettingRow(
          title: translate('Remove wallpaper during incoming sessions'),
          showTopBorder: true,
          enabled: !isFixed,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (value) ...[
                _CountDownButton(
                  text: 'Test',
                  second: 5,
                  onPressed: () {
                    bind.mainTestWallpaper(second: 5);
                  },
                ),
                const SizedBox(width: 8),
              ],
              _CleanSwitch(
                value: value,
                onChanged: isFixed
                    ? null
                    : (v) async {
                        await mainSetBoolOption(kOptionAllowRemoveWallpaper, v);
                        if (mounted) setState(() {});
                      },
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final incomingOnly = bind.isIncomingOnly();
    final showAutoUpdate = (isWindows && bind.mainIsInstalled()) ||
        (isMacOS &&
            bind.mainIsInstalled() &&
            bind.mainIsInstalledDaemon(prompt: false) &&
            !bind.isCustomClient());

    final cells = <Widget>[
      if (!isWeb && !incomingOnly)
        const _OptionSwitchCell(
          labelKey: 'Open connection in new tab',
          optionKey: kOptionOpenNewConnInTabs,
          isServer: false,
        ),
      if (!isWeb && !incomingOnly)
        const _OptionSwitchCell(
          labelKey: 'Confirm before closing multiple tabs',
          optionKey: kOptionEnableConfirmClosingTabs,
          isServer: false,
        ),
      if (!isWeb && !bind.isCustomClient())
        const _OptionSwitchCell(
          labelKey: 'Check for software update on startup',
          optionKey: kOptionEnableCheckUpdate,
          isServer: false,
        ),
      if (showAutoUpdate)
        const _OptionSwitchCell(
          labelKey: 'Auto update',
          optionKey: kOptionAllowAutoUpdate,
          isServer: true,
        ),
      if (!isWeb && isWindows && !incomingOnly)
        const _OptionSwitchCell(
          labelKey: 'Enable Unicode input',
          optionKey: kOptionAllowUnicodeInput,
          isServer: false,
          tipKey: 'unicode-input-tip',
        ),
      if (!incomingOnly)
        _OptionSwitchCell(
          labelKey: 'allow-remote-toolbar-docking-any-edge',
          optionKey: kOptionAllowMultiEdgeToolbarDock,
          isServer: false,
          onUpdated: (_) => reloadAllWindows(),
        ),
      if (!isWeb && !incomingOnly)
        const _OptionSwitchCell(
          labelKey: 'Sync clipboard between sessions',
          optionKey: kOptionAllowSyncClipboardBetweenSessions,
          isServer: false,
          tipKey: 'sync-clipboard-between-sessions-tip',
        ),
      if (!incomingOnly)
        const _OptionSwitchCell(
          labelKey: 'keep-awake-during-outgoing-sessions-label',
          optionKey: kOptionKeepAwakeDuringOutgoingSessions,
          isServer: false,
        ),
      _OptionSwitchCell(
        labelKey: 'Show monitor switch button on the main toolbar',
        optionKey: kOptionAllowMonitorSwitchMainToolbar,
        isServer: false,
        onUpdated: (enabled) async {
          if (!enabled) {
            await mainSetLocalBoolOption(
                kOptionAllowMonitorSwitchMinToolbar, false);
          }
          if (mounted) setState(() {});
          reloadAllWindows();
        },
      ),
      if (mainGetLocalBoolOptionSync(kOptionAllowMonitorSwitchMainToolbar))
        _OptionSwitchCell(
          labelKey: 'Show on the minimized toolbar',
          optionKey: kOptionAllowMonitorSwitchMinToolbar,
          isServer: false,
          onUpdated: (_) => reloadAllWindows(),
        ),
    ];

    return _GroupCard(
      icon: Icons.web_asset_outlined,
      title: translate('Window and service'),
      children: [
        _buildServiceRow(),
        _SwitchMatrix(cells: cells),
        _buildWallpaperRow(),
      ],
    );
  }
}

class _GeneralShortcutsCard extends StatefulWidget {
  const _GeneralShortcutsCard();

  @override
  State<_GeneralShortcutsCard> createState() => _GeneralShortcutsCardState();
}

class _GeneralShortcutsCardState extends State<_GeneralShortcutsCard> {
  @override
  Widget build(BuildContext context) {
    final enabled = ShortcutModel.isEnabled();
    final isFixed = isOptionFixed(kShortcutLocalConfigKey);

    return _GroupCard(
      icon: Icons.keyboard_outlined,
      title: translate('Keyboard shortcuts'),
      children: [
        _SettingRow(
          title: translate('Enable keyboard shortcuts in remote session'),
          showTopBorder: false,
          enabled: !isFixed,
          trailing: _CleanSwitch(
            value: enabled,
            onChanged: isFixed
                ? null
                : (v) async {
                    await ShortcutModel.setEnabled(v);
                    if (mounted) setState(() {});
                  },
          ),
        ),
        if (enabled) ...[
          _SettingRow(
            title: translate('Pass-through to remote'),
            tipKey: 'shortcut-passthrough-tip',
            enabled: !isFixed,
            trailing: _CleanSwitch(
              value: ShortcutModel.isPassThrough(),
              onChanged: isFixed
                  ? null
                  : (v) async {
                      await ShortcutModel.setPassThrough(v);
                      if (mounted) setState(() {});
                    },
            ),
          ),
          _SettingRow(
            title: translate('Configure shortcuts...'),
            trailing: _CompactButton(
              label: translate('Configure'),
              icon: Icons.tune_rounded,
              onPressed: () {
                Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => const DesktopKeyboardShortcutsPage(),
                ));
              },
            ),
          ),
        ],
      ],
    );
  }
}

class _GeneralAudioRecordCard extends StatefulWidget {
  const _GeneralAudioRecordCard();

  @override
  State<_GeneralAudioRecordCard> createState() =>
      _GeneralAudioRecordCardState();
}

class _GeneralAudioRecordCardState extends State<_GeneralAudioRecordCard> {
  late Future<Map<String, dynamic>> _recordDirsFuture;

  @override
  void initState() {
    super.initState();
    _recordDirsFuture = _loadRecordDirs();
  }

  Future<Map<String, dynamic>> _loadRecordDirs() async {
    final showRootDir = isWindows && bind.mainIsInstalled();
    final userDir = bind.mainVideoSaveDirectory(root: false);
    final rootDir = showRootDir ? bind.mainVideoSaveDirectory(root: true) : '';
    final userDirExists = await Directory(userDir).exists();
    final rootDirExists =
        showRootDir ? await Directory(rootDir).exists() : false;
    return {
      'showRootDir': showRootDir,
      'user_dir': userDir,
      'root_dir': rootDir,
      'user_dir_exists': userDirExists,
      'root_dir_exists': rootDirExists,
    };
  }

  @override
  Widget build(BuildContext context) {
    final outgoingOnly = bind.isOutgoingOnly();
    final incomingOnly = bind.isIncomingOnly();
    final linkColor = ClientPalette.of(context).primaryFg;
    final title = outgoingOnly
        ? translate('Recording')
        : '${translate('Audio Input Device')} / ${translate('Recording')}';

    final recordSwitches = <Widget>[
      if (!outgoingOnly)
        const _OptionSwitchCell(
          labelKey: 'Automatically record incoming sessions',
          optionKey: kOptionAllowAutoRecordIncoming,
          isServer: true,
        ),
      if (!incomingOnly)
        const _OptionSwitchCell(
          labelKey: 'Automatically record outgoing sessions',
          optionKey: kOptionAllowAutoRecordOutgoing,
          isServer: false,
        ),
    ];

    return _GroupCard(
      icon: Icons.videocam_outlined,
      title: title,
      children: [
        if (!outgoingOnly)
          AudioInput(
            isCm: false,
            isVoiceCall: false,
            builder: (devices, currentDevice, setDevice) {
              return _SettingRow(
                title: translate('Audio Input Device'),
                showTopBorder: false,
                trailing: SizedBox(
                  width: 240,
                  child: ComboBox(
                    keys: devices,
                    values: devices,
                    initialKey: currentDevice,
                    onChanged: (key) async {
                      setDevice(key);
                      if (mounted) setState(() {});
                    },
                  ),
                ),
              );
            },
          ),
        _SwitchMatrix(
          cells: recordSwitches,
          showTopBorder: !outgoingOnly,
        ),
        futureBuilder(
          future: _recordDirsFuture,
          hasData: (data) {
            final map = data as Map<String, dynamic>;
            final showRootDir = map['showRootDir'] as bool;
            final userDir = map['user_dir'] as String;
            final rootDir = map['root_dir'] as String;
            final userDirExists = map['user_dir_exists'] as bool;
            final rootDirExists = map['root_dir_exists'] as bool;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showRootDir && !outgoingOnly)
                  _SettingRow(
                    title: translate(incomingOnly ? 'Directory' : 'Incoming'),
                    wrap: true,
                    trailing: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 460),
                      child: GestureDetector(
                        onTap: rootDirExists
                            ? () => launchUrl(Uri.file(rootDir))
                            : null,
                        child: Text(
                          rootDir,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: rootDirExists ? linkColor : null,
                            decoration:
                                rootDirExists ? TextDecoration.underline : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (!(showRootDir && incomingOnly))
                  _SettingRow(
                    title: translate((showRootDir && !outgoingOnly)
                        ? 'Outgoing'
                        : 'Directory'),
                    wrap: true,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 360),
                            child: GestureDetector(
                              onTap: userDirExists
                                  ? () => launchUrl(Uri.file(userDir))
                                  : null,
                              child: Text(
                                userDir,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: userDirExists ? linkColor : null,
                                  decoration: userDirExists
                                      ? TextDecoration.underline
                                      : null,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        _CompactButton(
                          label: translate('Change'),
                          icon: Icons.folder_open_rounded,
                          onPressed: isOptionFixed(kOptionVideoSaveDirectory)
                              ? null
                              : () async {
                                  String? initialDirectory;
                                  if (await Directory.fromUri(
                                          Uri.directory(userDir))
                                      .exists()) {
                                    initialDirectory = userDir;
                                  }
                                  final selectedDirectory = await FilePicker
                                      .platform
                                      .getDirectoryPath(
                                          initialDirectory: initialDirectory);
                                  if (selectedDirectory != null) {
                                    await bind.mainSetLocalOption(
                                        key: kOptionVideoSaveDirectory,
                                        value: selectedDirectory);
                                    if (mounted) {
                                      setState(() {
                                        _recordDirsFuture = _loadRecordDirs();
                                      });
                                    }
                                  }
                                },
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

//#endregion

//#region Tab 2: Security Cards

class _SafetyIncomingCard extends StatefulWidget {
  final RxBool lockedRx;
  const _SafetyIncomingCard({required this.lockedRx});

  @override
  State<_SafetyIncomingCard> createState() => _SafetyIncomingCardState();
}

class _SafetyIncomingCardState extends State<_SafetyIncomingCard> {
  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final locked = widget.lockedRx.value;
      return ChangeNotifierProvider.value(
        value: gFFI.serverModel,
        child: Consumer<ServerModel>(
          builder: (context, model, _) {
            final hideCm = bind.mainGetOptionSync(key: 'allow-hide-cm') == 'Y';
            final hideCmFixed = isOptionFixed('allow-hide-cm');

            final modeKeys = ['password', defaultOptionApproveMode, 'click'];
            var modeCurrent = model.approveMode;
            if (!modeKeys.contains(modeCurrent)) {
              modeCurrent = defaultOptionApproveMode;
            }
            final isApproveModeFixed = isOptionFixed(kOptionApproveMode);
            final usePassword = model.approveMode != 'click';
            final tmpEnabled =
                model.verificationMethod != kUsePermanentPassword;
            final permEnabled =
                model.verificationMethod != kUseTemporaryPassword;
            final isOptFixedNumOtp =
                isOptionFixed(kOptionAllowNumericOneTimePassword);
            final isNumOtpChangeable =
                !isOptFixedNumOtp && tmpEnabled && !locked;

            return _GroupCard(
              icon: Icons.shield_outlined,
              title: translate('Incoming session and verification'),
              locked: locked,
              children: [
                _SettingRow(
                  title: translate('Hide connection management window'),
                  showTopBorder: false,
                  enabled: !locked && !hideCmFixed,
                  trailing: _CleanSwitch(
                    value: hideCm,
                    onChanged: !locked && !hideCmFixed
                        ? (v) async {
                            await bind.mainSetOption(
                                key: 'allow-hide-cm', value: v ? 'Y' : 'N');
                            gFFI.serverModel.hideCm = v;
                            if (mounted) setState(() {});
                          }
                        : null,
                  ),
                ),
                _SettingRow(
                  title: translate('Connection approval'),
                  enabled: !locked && !isApproveModeFixed,
                  wrap: true,
                  trailing: _SegmentedControl<String>(
                    value: modeCurrent,
                    enabled: !locked && !isApproveModeFixed,
                    options: [
                      _SegmentOption('password',
                          translate('Accept sessions via password')),
                      _SegmentOption(defaultOptionApproveMode,
                          translate('Accept sessions via both')),
                      _SegmentOption(
                          'click', translate('Accept sessions via click')),
                    ],
                    onChanged: !locked && !isApproveModeFixed
                        ? (key) => model.setApproveMode(key)
                        : null,
                  ),
                ),
                if (usePassword)
                  _SettingRow(
                    title: translate('Password'),
                    enabled: !locked,
                    wrap: true,
                    trailing: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      alignment: WrapAlignment.end,
                      children: [
                        _SegmentedControl<String>(
                          value: model.verificationMethod,
                          enabled: !locked,
                          options: [
                            _SegmentOption(kUsePermanentPassword,
                                translate('Use permanent password')),
                            _SegmentOption(kUseBothPasswords,
                                translate('Use both passwords')),
                            _SegmentOption(kUseTemporaryPassword,
                                translate('Use one-time password')),
                          ],
                          onChanged: locked
                              ? null
                              : (method) async {
                                  Future<void> callback() async {
                                    await model.setVerificationMethod(method);
                                    await model.updatePasswordModel();
                                  }

                                  if (method == kUsePermanentPassword &&
                                      (await bind.mainGetCommon(
                                              key: 'permanent-password-set')) !=
                                          'true') {
                                    if (isChangePermanentPasswordDisabled()) {
                                      await callback();
                                      return;
                                    }
                                    setPasswordDialog(
                                        notEmptyCallback: callback);
                                  } else {
                                    await callback();
                                  }
                                },
                        ),
                        if (!isChangePermanentPasswordDisabled())
                          _CompactButton(
                            label: translate('Set permanent password'),
                            primary: true,
                            onPressed: permEnabled && !locked
                                ? () => setPasswordDialog()
                                : null,
                          ),
                      ],
                    ),
                  ),
                if (usePassword && tmpEnabled) ...[
                  _SettingRow(
                    title: translate('One-time password length'),
                    enabled: !locked && tmpEnabled,
                    wrap: true,
                    trailing: _SegmentedControl<String>(
                      value: model.temporaryPasswordLength,
                      enabled: !locked && tmpEnabled,
                      options: const [
                        _SegmentOption('6', '6'),
                        _SegmentOption('8', '8'),
                        _SegmentOption('10', '10'),
                      ],
                      onChanged: !locked && tmpEnabled
                          ? (value) async {
                              await model.setTemporaryPasswordLength(value);
                              await model.updatePasswordModel();
                            }
                          : null,
                    ),
                  ),
                  _SettingRow(
                    title: translate('Numeric one-time password'),
                    enabled: isNumOtpChangeable,
                    trailing: _CleanSwitch(
                      value: model.allowNumericOneTimePassword,
                      onChanged: isNumOtpChangeable
                          ? (_) => model.switchAllowNumericOneTimePassword()
                          : null,
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      );
    });
  }
}

class _SafetyLanDirectCard extends StatefulWidget {
  final RxBool lockedRx;
  const _SafetyLanDirectCard({required this.lockedRx});

  @override
  State<_SafetyLanDirectCard> createState() => _SafetyLanDirectCardState();
}

class _SafetyLanDirectCardState extends State<_SafetyLanDirectCard> {
  final TextEditingController _directPortCtrl = TextEditingController();
  final TextEditingController _autoDisconnectCtrl = TextEditingController();

  String _savedDirectPort = '';
  String _savedAutoDisconnect = '';

  @override
  void initState() {
    super.initState();
    _savedDirectPort = bind.mainGetOptionSync(key: kOptionDirectAccessPort);
    _directPortCtrl.text = _savedDirectPort;
    _savedAutoDisconnect =
        bind.mainGetOptionSync(key: kOptionAutoDisconnectTimeout);
    _autoDisconnectCtrl.text = _savedAutoDisconnect;
  }

  @override
  void dispose() {
    _directPortCtrl.dispose();
    _autoDisconnectCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final locked = widget.lockedRx.value;
      final enabled = !locked;
      final lanDiscovery = mainGetBoolOptionSync('enable-lan-discovery');
      final lanFixed = isOptionFixed('enable-lan-discovery');

      final directIpOn = option2bool(kOptionDirectServer,
          bind.mainGetOptionSync(key: kOptionDirectServer));
      final directIpFixed = isOptionFixed(kOptionDirectServer);
      final directPortFixed = isOptionFixed(kOptionDirectAccessPort);
      final directPortDirty = _directPortCtrl.text != _savedDirectPort;

      final autoDisconnectOn = option2bool(kOptionAllowAutoDisconnect,
          bind.mainGetOptionSync(key: kOptionAllowAutoDisconnect));
      final autoDisconnectFixed = isOptionFixed(kOptionAllowAutoDisconnect);
      final autoDisconnectTimeoutFixed =
          isOptionFixed(kOptionAutoDisconnectTimeout);
      final autoDisconnectDirty =
          _autoDisconnectCtrl.text != _savedAutoDisconnect;

      final hasIpWhitelist = whitelistNotEmpty();
      final hasIdWhitelist = idWhitelistNotEmpty();
      final has2fa = bind.mainHasValid2FaSync();
      final hasBot = bind.mainHasValidBotSync();
      final trustedDevicesOn =
          mainGetBoolOptionSync(kOptionEnableTrustedDevices);
      final unlockPin = bind.mainGetUnlockPin();

      final securityCells = <Widget>[
        _OptionSwitchCell(
          labelKey: 'keep-awake-during-incoming-sessions-label',
          optionKey: kOptionKeepAwakeDuringIncomingSessions,
          isServer: true,
          enabled: enabled,
        ),
        if (isWindows && bind.mainIsInstalled())
          _SwitchCell(
            label: translate('Enable RDP session sharing'),
            value: bind.mainIsShareRdp(),
            onChanged: enabled
                ? (v) async {
                    await bind.mainSetShareRdp(enable: v);
                    if (mounted) setState(() {});
                  }
                : null,
          ),
        if (bind.mainIsInstalled())
          _OptionSwitchCell(
            labelKey: 'allow-only-conn-window-open-tip',
            optionKey: 'allow-only-conn-window-open',
            isServer: true,
            enabled: enabled,
          ),
      ];

      return _GroupCard(
        icon: Icons.wifi_tethering_outlined,
        title: translate('LAN discovery and direct access'),
        locked: locked,
        children: [
          _SettingRow(
            title: translate('LAN discovery'),
            showTopBorder: false,
            enabled: enabled && !lanFixed,
            trailing: _CleanSwitch(
              value: lanDiscovery,
              onChanged: enabled && !lanFixed
                  ? (v) async {
                      await mainSetBoolOption('enable-lan-discovery', v);
                      if (mounted) setState(() {});
                    }
                  : null,
            ),
          ),
          _SettingRow(
            title: translate('Enable direct IP access'),
            enabled: enabled && !directIpFixed,
            wrap: true,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (directIpOn) ...[
                  SizedBox(
                    width: 86,
                    child: TextField(
                      controller: _directPortCtrl,
                      enabled: enabled && !directPortFixed,
                      textAlign: TextAlign.center,
                      onChanged: (_) => setState(() {}),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(
                            r'^([0-9]|[1-9]\d|[1-9]\d{2}|[1-9]\d{3}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5])$')),
                      ],
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontFamily: 'Consolas',
                      ),
                      decoration: _compactInputDecoration(
                        context,
                        hintText: '21118',
                      ),
                    ).workaroundFreezeLinuxMint(),
                  ),
                  if (directPortDirty) ...[
                    const SizedBox(width: 6),
                    _CompactButton(
                      label: translate('Apply'),
                      primary: true,
                      onPressed: enabled && !directPortFixed
                          ? () async {
                              final v = _directPortCtrl.text;
                              await bind.mainSetOption(
                                  key: kOptionDirectAccessPort, value: v);
                              if (mounted) {
                                setState(() => _savedDirectPort = v);
                              }
                            }
                          : null,
                    ),
                  ],
                  const SizedBox(width: 8),
                ],
                _CleanSwitch(
                  value: directIpOn,
                  onChanged: enabled && !directIpFixed
                      ? (v) async {
                          await mainSetBoolOption(kOptionDirectServer, v);
                          if (mounted) {
                            _savedDirectPort = bind.mainGetOptionSync(
                                key: kOptionDirectAccessPort);
                            _directPortCtrl.text = _savedDirectPort;
                            setState(() {});
                          }
                        }
                      : null,
                ),
              ],
            ),
          ),
          _SettingRow(
            title: translate('Use IP Whitelisting'),
            tipKey: 'whitelist_tip',
            enabled: enabled && !isOptionFixed(kOptionWhitelist),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasIpWhitelist) ...[
                  const Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: Color(0xFFF59E0B),
                  ),
                  const SizedBox(width: 6),
                ],
                _CompactButton(
                  label: translate('Configure'),
                  onPressed: enabled && !isOptionFixed(kOptionWhitelist)
                      ? () => changeWhiteList(callback: () {
                            if (mounted) setState(() {});
                          })
                      : null,
                ),
              ],
            ),
          ),
          _SettingRow(
            title: translate('Use ID whitelisting'),
            tipKey: 'id_whitelist_tip',
            enabled: enabled && !isOptionFixed(kOptionIdWhitelist),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasIdWhitelist) ...[
                  const Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: Color(0xFFF59E0B),
                  ),
                  const SizedBox(width: 6),
                ],
                _CompactButton(
                  label: translate('Configure'),
                  onPressed: enabled && !isOptionFixed(kOptionIdWhitelist)
                      ? () => changeIdWhiteList(callback: () {
                            if (mounted) setState(() {});
                          })
                      : null,
                ),
              ],
            ),
          ),
          _SettingRow(
            title: translate('auto_disconnect_option_tip'),
            enabled: enabled && !autoDisconnectFixed,
            wrap: true,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (autoDisconnectOn) ...[
                  SizedBox(
                    width: 78,
                    child: TextField(
                      controller: _autoDisconnectCtrl,
                      enabled: enabled && !autoDisconnectTimeoutFixed,
                      textAlign: TextAlign.center,
                      onChanged: (_) => setState(() {}),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(
                            r'^([0-9]|[1-9]\d|[1-9]\d{2}|[1-9]\d{3}|[1-5]\d{4}|6[0-4]\d{3}|65[0-4]\d{2}|655[0-2]\d|6553[0-5])$')),
                      ],
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontFamily: 'Consolas',
                      ),
                      decoration: _compactInputDecoration(
                        context,
                        hintText: '10',
                      ),
                    ).workaroundFreezeLinuxMint(),
                  ),
                  if (autoDisconnectDirty) ...[
                    const SizedBox(width: 6),
                    _CompactButton(
                      label: translate('Apply'),
                      primary: true,
                      onPressed: enabled && !autoDisconnectTimeoutFixed
                          ? () async {
                              final v = _autoDisconnectCtrl.text;
                              await bind.mainSetOption(
                                  key: kOptionAutoDisconnectTimeout, value: v);
                              if (mounted) {
                                setState(() => _savedAutoDisconnect = v);
                              }
                            }
                          : null,
                    ),
                  ],
                  const SizedBox(width: 8),
                ],
                _CleanSwitch(
                  value: autoDisconnectOn,
                  onChanged: enabled && !autoDisconnectFixed
                      ? (v) async {
                          await mainSetBoolOption(
                              kOptionAllowAutoDisconnect, v);
                          if (mounted) {
                            _savedAutoDisconnect = bind.mainGetOptionSync(
                                key: kOptionAutoDisconnectTimeout);
                            _autoDisconnectCtrl.text = _savedAutoDisconnect;
                            setState(() {});
                          }
                        }
                      : null,
                ),
              ],
            ),
          ),
          _SwitchMatrix(cells: securityCells, showTopBorder: true),
          if (bind.mainIsInstalled() && !isUnlockPinDisabled())
            _SettingRow(
              title: translate('Unlock with PIN'),
              enabled: enabled && !isOptionFixed(kOptionWhitelist),
              trailing: _CleanSwitch(
                value: unlockPin.isNotEmpty,
                onChanged: enabled && !isOptionFixed(kOptionWhitelist)
                    ? (_) {
                        changeUnlockPinDialog(unlockPin, () {
                          if (mounted) setState(() {});
                        });
                      }
                    : null,
              ),
            ),
          _SettingRow(
            title: translate('enable-2fa-title'),
            enabled: enabled,
            trailing: _CleanSwitch(
              value: has2fa,
              onChanged: enabled
                  ? (checked) {
                      if (!checked) {
                        CommonConfirmDialog(gFFI.dialogManager,
                            translate('cancel-2fa-confirm-tip'), () {
                          change2fa(callback: () {
                            if (mounted) setState(() {});
                          });
                        });
                      } else {
                        change2fa(callback: () {
                          if (mounted) setState(() {});
                        });
                      }
                    }
                  : null,
            ),
          ),
          if (has2fa) ...[
            _SettingRow(
              title: translate('Telegram bot'),
              tipKey: 'enable-bot-tip',
              enabled: enabled,
              trailing: _CleanSwitch(
                value: hasBot,
                onChanged: enabled
                    ? (checked) {
                        if (!checked) {
                          CommonConfirmDialog(gFFI.dialogManager,
                              translate('cancel-bot-confirm-tip'), () {
                            changeBot(callback: () {
                              if (mounted) setState(() {});
                            });
                          });
                        } else {
                          changeBot(callback: () {
                            if (mounted) setState(() {});
                          });
                        }
                      }
                    : null,
              ),
            ),
            _SettingRow(
              title: translate('Enable trusted devices'),
              tipKey: 'enable-trusted-devices-tip',
              enabled: enabled && !isOptionFixed(kOptionEnableTrustedDevices),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (trustedDevicesOn) ...[
                    _CompactButton(
                      label: translate('Manage trusted devices'),
                      onPressed:
                          enabled ? () => manageTrustedDeviceDialog() : null,
                    ),
                    const SizedBox(width: 8),
                  ],
                  _CleanSwitch(
                    value: trustedDevicesOn,
                    onChanged:
                        enabled && !isOptionFixed(kOptionEnableTrustedDevices)
                            ? (v) async {
                                try {
                                  await mainSetBoolOption(
                                      kOptionEnableTrustedDevices, v);
                                } catch (error) {
                                  showToast(error.toString());
                                }
                                if (mounted) setState(() {});
                              }
                            : null,
                  ),
                ],
              ),
            ),
            if (trustedDevicesOn)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: trustedDeviceExpiration(
                  enabled: enabled,
                  onChanged: () {
                    if (mounted) setState(() {});
                  },
                ),
              ),
          ],
          if (!isChangeIdDisabled())
            ChangeNotifierProvider.value(
              value: gFFI.serverModel,
              child: Consumer<ServerModel>(
                builder: (context, model, _) {
                  return _SettingRow(
                    title: translate('ID'),
                    enabled: enabled && model.connectStatus > 0,
                    trailing: _CompactButton(
                      label: translate('Change ID'),
                      onPressed: enabled && model.connectStatus > 0
                          ? changeIdDialog
                          : null,
                    ),
                  );
                },
              ),
            ),
        ],
      );
    });
  }
}

class _SafetyPermissionsCard extends StatefulWidget {
  final RxBool lockedRx;
  const _SafetyPermissionsCard({required this.lockedRx});

  @override
  State<_SafetyPermissionsCard> createState() => _SafetyPermissionsCardState();
}

class _SafetyPermissionsCardState extends State<_SafetyPermissionsCard> {
  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final locked = widget.lockedRx.value;
      final enabled = !locked;
      final accessMode = bind.mainGetOptionSync(key: kOptionAccessMode);
      final String modeKey;
      final bool? fakeValue;
      if (accessMode == 'full') {
        modeKey = 'full';
        fakeValue = true;
      } else if (accessMode == 'view') {
        modeKey = 'view';
        fakeValue = false;
      } else {
        modeKey = defaultOptionAccessMode;
        fakeValue = null;
      }
      final modeFixed = isOptionFixed(kOptionAccessMode);

      final cells = <Widget>[
        _OptionSwitchCell(
          labelKey: 'Enable keyboard/mouse',
          optionKey: kOptionEnableKeyboard,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable clipboard',
          optionKey: kOptionEnableClipboard,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable file transfer',
          optionKey: kOptionEnableFileTransfer,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable audio',
          optionKey: kOptionEnableAudio,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable camera',
          optionKey: kOptionEnableCamera,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable terminal',
          optionKey: kOptionEnableTerminal,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable TCP tunneling',
          optionKey: kOptionEnableTunnel,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable remote restart',
          optionKey: kOptionEnableRemoteRestart,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable remote shutdown',
          optionKey: kOptionEnableRemoteShutdown,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable recording session',
          optionKey: kOptionEnableRecordSession,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        if (isWindows)
          _OptionSwitchCell(
            labelKey: 'Enable blocking user input',
            optionKey: kOptionEnableBlockInput,
            enabled: enabled,
            fakeValue: fakeValue,
          ),
        if (bind.mainSupportedPrivacyModeImpls() != '[]')
          _OptionSwitchCell(
            labelKey: 'Enable privacy mode',
            optionKey: kOptionEnablePrivacyMode,
            enabled: enabled,
            fakeValue: fakeValue,
          ),
        _OptionSwitchCell(
          labelKey: 'Enable remote configuration modification',
          optionKey: kOptionAllowRemoteConfigModification,
          enabled: enabled,
          fakeValue: fakeValue,
        ),
        if (isWindows)
          _OptionSwitchCell(
            labelKey: 'Enable remote printer',
            optionKey: kOptionEnableRemotePrinter,
            enabled: enabled,
            fakeValue: fakeValue,
          ),
      ];

      return _GroupCard(
        icon: Icons.tune_rounded,
        title: translate('Permissions'),
        locked: locked,
        trailing: _SegmentedControl<String>(
          value: modeKey,
          enabled: enabled && !modeFixed,
          options: [
            _SegmentOption('full', translate('Full Access')),
            _SegmentOption('view', translate('Screen Share')),
            _SegmentOption(defaultOptionAccessMode, translate('Custom')),
          ],
          onChanged: enabled && !modeFixed
              ? (mode) async {
                  await bind.mainSetOption(key: kOptionAccessMode, value: mode);
                  if (mounted) setState(() {});
                }
              : null,
        ),
        children: [
          _SwitchMatrix(cells: cells),
        ],
      );
    });
  }
}

//#endregion

//#region Tab 3: Network Cards

final RxInt _networkServerConfigEpoch = 0.obs;

class _NetworkServerCard extends StatefulWidget {
  final RxBool lockedRx;
  const _NetworkServerCard({required this.lockedRx});

  @override
  State<_NetworkServerCard> createState() => _NetworkServerCardState();
}

class _NetworkServerCardState extends State<_NetworkServerCard> {
  final TextEditingController _idServerCtrl = TextEditingController();
  final TextEditingController _relayServerCtrl = TextEditingController();
  final TextEditingController _apiServerCtrl = TextEditingController();
  final TextEditingController _keyCtrl = TextEditingController();

  final RxString _idErr = ''.obs;
  final RxString _relayErr = ''.obs;
  final RxString _apiErr = ''.obs;
  bool _saving = false;
  Worker? _serverConfigWorker;

  @override
  void initState() {
    super.initState();
    _loadOptions();
    _serverConfigWorker = ever(localOwnership.serverConfigVersion, (_) {
      _networkServerConfigEpoch.value++;
      _loadOptions();
    });
  }

  Future<void> _loadOptions() async {
    try {
      final raw = await bind.mainGetOptions();
      if (!mounted) return;
      final options = jsonDecode(raw) as Map<String, dynamic>;
      final cfg = ServerConfig.fromOptions(options);
      _idServerCtrl.text = cfg.idServer;
      _relayServerCtrl.text = cfg.relayServer;
      _apiServerCtrl.text = cfg.apiServer;
      _keyCtrl.text = cfg.key;
    } catch (e) {
      debugPrint('Failed to load server options: $e');
    }
  }

  @override
  void dispose() {
    _serverConfigWorker?.dispose();
    _idServerCtrl.dispose();
    _relayServerCtrl.dispose();
    _apiServerCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  List<TextEditingController> get _controllers => [
        _idServerCtrl,
        _relayServerCtrl,
        _apiServerCtrl,
        _keyCtrl,
      ];

  List<RxString> get _errMsgs => [_idErr, _relayErr, _apiErr];

  Future<void> _onImport() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    importConfig(_controllers, _errMsgs, data?.text);
    Future.delayed(const Duration(milliseconds: 500), () {
      if (mounted) {
        _networkServerConfigEpoch.value++;
      }
    });
  }

  void _onExport() {
    final text = ServerConfig(
      idServer: _idServerCtrl.text.trim(),
      relayServer: _relayServerCtrl.text.trim(),
      apiServer: _apiServerCtrl.text.trim(),
      key: _keyCtrl.text.trim(),
    ).encode();
    Clipboard.setData(ClipboardData(text: text));
    showToast(translate('Export server configuration successfully'));
  }

  Future<void> _onApply() async {
    if (_saving) return;
    _idErr.value = '';
    _relayErr.value = '';
    _apiErr.value = '';
    setState(() => _saving = true);
    final ok = await setServerConfig(
      _controllers,
      _errMsgs,
      ServerConfig(
        idServer: _idServerCtrl.text.trim(),
        relayServer: _relayServerCtrl.text.trim(),
        apiServer: _apiServerCtrl.text.trim(),
        key: _keyCtrl.text.trim(),
      ),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      _networkServerConfigEpoch.value++;
      await localOwnership.refresh();
      showToast(translate('Successful'));
    } else if (_apiErr.value.isNotEmpty) {
      showToast(_apiErr.value);
    } else {
      showToast(translate('Failed'));
    }
  }

  Widget _buildFieldLabel(BuildContext context, String label) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final locked = widget.lockedRx.value;
      final isReady = stateGlobal.svcStatus.value == SvcStatus.ready;

      return _GroupCard(
        icon: Icons.dns_outlined,
        title: translate('ID/Relay Server'),
        locked: locked,
        titleBadge: _StatusPill(
          isOk: isReady,
          text: isReady ? translate('Ready') : translate('not_ready_status'),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _CompactButton(
              label: translate('Paste'),
              icon: Icons.content_paste_rounded,
              tooltip: translate('Import server config'),
              onPressed: locked ? null : _onImport,
            ),
            const SizedBox(width: 6),
            _CompactButton(
              label: translate('Export'),
              icon: Icons.content_copy_rounded,
              tooltip: translate('Export Server Config'),
              onPressed: locked ? null : _onExport,
            ),
          ],
        ),
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final twoCol = constraints.maxWidth >= 460 && !isIOS && !isWeb;
              final idField = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildFieldLabel(context, translate('ID Server')),
                  Obx(() => TextField(
                        controller: _idServerCtrl,
                        enabled: !locked && !_saving,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontFamily: 'Consolas',
                        ),
                        decoration: _compactInputDecoration(
                          context,
                          errorText: _idErr.value,
                        ),
                      ).workaroundFreezeLinuxMint()),
                ],
              );
              final relayField = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildFieldLabel(context, translate('Relay Server')),
                  Obx(() => TextField(
                        controller: _relayServerCtrl,
                        enabled: !locked && !_saving,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontFamily: 'Consolas',
                        ),
                        decoration: _compactInputDecoration(
                          context,
                          hintText: translate(
                              'Optional, leave blank for ID-only P2P'),
                          errorText: _relayErr.value,
                        ),
                      ).workaroundFreezeLinuxMint()),
                ],
              );

              if (twoCol) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: idField),
                    const SizedBox(width: 10),
                    Expanded(child: relayField),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  idField,
                  if (!isIOS && !isWeb) ...[
                    const SizedBox(height: 10),
                    relayField,
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: 10),
          _buildFieldLabel(context, translate('API Server')),
          Obx(() => TextField(
                controller: _apiServerCtrl,
                enabled: !locked && !_saving,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontFamily: 'Consolas',
                ),
                decoration: _compactInputDecoration(
                  context,
                  hintText: 'http://服务器:21114 或 https://域名（登录后自动下发 ID 服务器与 Key）',
                  errorText: _apiErr.value,
                ),
              ).workaroundFreezeLinuxMint()),
          const SizedBox(height: 10),
          _buildFieldLabel(context, 'Key'),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: TextField(
                  controller: _keyCtrl,
                  enabled: !locked && !_saving,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontFamily: 'Consolas',
                  ),
                  decoration: _compactInputDecoration(context),
                ).workaroundFreezeLinuxMint(),
              ),
              const SizedBox(width: 8),
              _CompactButton(
                label: translate('Apply'),
                primary: true,
                onPressed: locked || _saving ? null : _onApply,
              ),
            ],
          ),
          if (_saving)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
        ],
      );
    });
  }
}

class _NetworkTunP2pCard extends StatefulWidget {
  final RxBool lockedRx;
  const _NetworkTunP2pCard({required this.lockedRx});

  @override
  State<_NetworkTunP2pCard> createState() => _NetworkTunP2pCardState();
}

class _NetworkTunP2pCardState extends State<_NetworkTunP2pCard> {
  final TextEditingController _relayFallbackCtrl = TextEditingController();
  String _savedRelayFallback = '';
  Future<bool>? _isUsingPublicServerFuture;
  int _observedServerEpoch = -1;

  @override
  void initState() {
    super.initState();
    _savedRelayFallback =
        bind.mainGetLocalOption(key: kOptionRelayFallbackDelay);
    _relayFallbackCtrl.text = _savedRelayFallback;
    _observedServerEpoch = _networkServerConfigEpoch.value;
    if (!isWeb) {
      _isUsingPublicServerFuture = bind.mainIsUsingPublicServer();
    }
  }

  @override
  void dispose() {
    _relayFallbackCtrl.dispose();
    super.dispose();
  }

  Widget _buildContent(BuildContext context, bool locked, bool isPublicServer) {
    final incomingOnly = bind.isIncomingOnly();
    final outgoingOnly = bind.isOutgoingOnly();
    final hideProxy =
        isWeb || bind.mainGetBuildinOption(key: kOptionHideProxySetting) == 'Y';
    final hideWebSocket = isWeb ||
        bind.mainGetBuildinOption(key: kOptionHideWebSocketSetting) == 'Y';

    final webrtcEnabled =
        !incomingOnly && mainGetLocalBoolOptionSync(kOptionEnableWebrtc);
    final relayAvailable =
        isWeb || bind.mainGetCommonSync(key: 'relay-available') != 'false';
    final relayDelayFixed = isOptionFixed(kOptionRelayFallbackDelay);
    final typedRelay = _relayFallbackCtrl.text.trim();
    final relayDirty = typedRelay != _savedRelayFallback.trim();
    final relayValid =
        !typedRelay.endsWith('.') && double.tryParse(typedRelay) != 0;

    final cells = <Widget>[
      if (!isWeb && (isWindows || isLinux || isMacOS))
        _OptionSwitchCell(
          labelKey: 'Automatically bypass TUN',
          optionKey: kOptionEnableTunBypass,
          isServer: true,
          enabled: !locked,
          tipKey: 'tun-bypass-tip',
        ),
      if (!isWeb && !incomingOnly) ...[
        _OptionSwitchCell(
          labelKey: 'Enable UDP hole punching',
          optionKey: kOptionEnableUdpPunch,
          isServer: false,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable symmetric NAT hole punching',
          optionKey: kOptionEnableIpv4SymPunch,
          isServer: false,
          tipKey: 'ipv4-sym-punch-tip',
        ),
        _OptionSwitchCell(
          labelKey: 'Enable TCP hole punching',
          optionKey: kOptionEnableTcpPunch,
          isServer: false,
        ),
        _OptionSwitchCell(
          labelKey: 'Enable IPv6 P2P connection',
          optionKey: kOptionEnableIpv6Punch,
          isServer: false,
        ),
      ],
      if (!incomingOnly)
        _OptionSwitchCell(
          labelKey: 'Enable WebRTC P2P connection',
          optionKey: kOptionEnableWebrtc,
          isServer: false,
          onUpdated: (_) {
            if (mounted) setState(() {});
          },
        ),
      if (!isWeb && !incomingOnly)
        const _OptionSwitchCell(
          labelKey: 'Reuse one connection for port forwarding',
          optionKey: kOptionEnablePortForwardMux,
          isServer: false,
          tipKey: 'port-forward-mux-tip',
        ),
      if (!hideWebSocket)
        _OptionSwitchCell(
          labelKey: 'Use WebSocket',
          optionKey: kOptionAllowWebSocket,
          isServer: true,
          enabled: !locked,
          tooltipText:
              '${translate('websocket_tip')}\n\n${translate('server-oss-not-support-tip')}',
        ),
      if (!isWeb && !isPublicServer) ...[
        _OptionSwitchCell(
          labelKey: 'Allow insecure TLS fallback',
          optionKey: kOptionAllowInsecureTLSFallback,
          isServer: true,
          enabled: !locked,
          tipKey: 'allow-insecure-tls-fallback-tip',
        ),
        if (!outgoingOnly)
          _OptionSwitchCell(
            labelKey: 'Disable UDP',
            optionKey: kOptionDisableUdp,
            isServer: true,
            enabled: !locked,
            optGetter: () =>
                bind.mainGetOptionSync(key: kOptionDisableUdp) == 'Y',
            optSetter: (k, v) async =>
                await bind.mainSetOption(key: k, value: v ? 'Y' : 'N'),
            tooltipText:
                '${translate('disable-udp-tip')}\n\n${translate('server-oss-not-support-tip')}',
          ),
      ],
    ];

    return _GroupCard(
      icon: Icons.bolt_rounded,
      title: translate('TUN bypass and P2P'),
      children: [
        _SwitchMatrix(cells: cells),
        if (webrtcEnabled && relayAvailable)
          _SettingRow(
            title: translate('Relay fallback delay in seconds'),
            tipKey: 'relay-fallback-delay-tip',
            enabled: !relayDelayFixed,
            wrap: true,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 82,
                  child: TextField(
                    controller: _relayFallbackCtrl,
                    enabled: !relayDelayFixed,
                    textAlign: TextAlign.center,
                    onChanged: (_) => setState(() {}),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                          RegExp(r'^([0-9]|[1-9][0-9])(\.[0-9]?)?$')),
                    ],
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontFamily: 'Consolas',
                    ),
                    decoration: _compactInputDecoration(
                      context,
                      hintText: '2.5',
                    ),
                  ).workaroundFreezeLinuxMint(),
                ),
                if (relayDirty) ...[
                  const SizedBox(width: 6),
                  _CompactButton(
                    label: translate('Apply'),
                    primary: true,
                    onPressed: !relayDelayFixed && relayValid
                        ? () async {
                            final v = _relayFallbackCtrl.text.trim();
                            await bind.mainSetLocalOption(
                                key: kOptionRelayFallbackDelay, value: v);
                            if (_relayFallbackCtrl.text != v) {
                              _relayFallbackCtrl.text = v;
                            }
                            if (mounted) {
                              setState(() => _savedRelayFallback = v);
                            }
                          }
                        : null,
                  ),
                ],
              ],
            ),
          ),
        if (!hideProxy)
          _SettingRow(
            title: translate('Socks5/Http(s) Proxy'),
            enabled: !locked,
            trailing: _CompactButton(
              label: translate('Configure'),
              icon: Icons.lan_outlined,
              onPressed: locked ? null : changeSocks5Proxy,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final locked = widget.lockedRx.value;
      final epoch = _networkServerConfigEpoch.value;
      if (!isWeb && epoch != _observedServerEpoch) {
        _observedServerEpoch = epoch;
        _isUsingPublicServerFuture = bind.mainIsUsingPublicServer();
      }
      if (_isUsingPublicServerFuture == null) {
        return _buildContent(context, locked, true);
      }
      return FutureBuilder<bool>(
        future: _isUsingPublicServerFuture,
        builder: (context, snapshot) {
          final isPublic = snapshot.data ?? true;
          return _buildContent(context, locked, isPublic);
        },
      );
    });
  }
}

//#endregion

//#region Tab 4: Display Cards

bool shouldShowKeyboardModeSetting() {
  if (isWeb) return true;
  final supportedInputSources = bind.mainSupportedInputSource();
  if (supportedInputSources.isEmpty) return false;
  try {
    final sources = jsonDecode(supportedInputSources);
    return sources is List &&
        sources.any((source) =>
            source is List &&
            source.isNotEmpty &&
            source.first != 'Input source 2');
  } on FormatException catch (e) {
    debugPrint('Failed to decode supported input sources: $e');
    return false;
  }
}

class _DisplayHwCodecCard extends StatefulWidget {
  const _DisplayHwCodecCard();

  @override
  State<_DisplayHwCodecCard> createState() => _DisplayHwCodecCardState();
}

class _DisplayHwCodecCardState extends State<_DisplayHwCodecCard> {
  List<_SegmentOption<String>> _codecOptions() {
    final opts = <_SegmentOption<String>>[
      _SegmentOption('auto', translate('Auto')),
    ];
    try {
      final Map codecsJson = jsonDecode(bind.mainSupportedHwdecodings());
      if (codecsJson['h265'] == true) {
        opts.add(const _SegmentOption('h265', 'H265'));
      }
      if (codecsJson['h264'] == true) {
        opts.add(const _SegmentOption('h264', 'H264'));
      }
    } catch (e) {
      debugPrint('failed to parse supported hwdecodings, err=$e');
    }
    opts.addAll(const [
      _SegmentOption('av1', 'AV1'),
      _SegmentOption('vp9', 'VP9'),
      _SegmentOption('vp8', 'VP8'),
    ]);
    return opts;
  }

  @override
  Widget build(BuildContext context) {
    final hasHw = !isWeb && (bind.mainHasHwcodec() || bind.mainHasVram());
    final outgoingOnly = bind.isOutgoingOnly();
    final hwEnabled = mainGetBoolOptionSync(kOptionEnableHwcodec);
    final hwFixed = isOptionFixed(kOptionEnableHwcodec);
    final codecVal = bind.mainGetUserDefaultOption(key: kOptionCodecPreference);
    final codecFixed = isOptionFixed(kOptionCodecPreference);

    final pipelineCells = <Widget>[
      if (!isWeb && isWindows && !outgoingOnly)
        const _OptionSwitchCell(
          labelKey: 'Capture screen using DirectX',
          optionKey: kOptionDirectxCapture,
          isServer: true,
        ),
      if (!isWeb)
        _OptionSwitchCell(
          labelKey: 'Use texture rendering',
          optionKey: kOptionTextureRender,
          optGetter: bind.mainGetUseTextureRender,
          optSetter: (k, v) async =>
              await bind.mainSetLocalOption(key: k, value: v ? 'Y' : 'N'),
          tipKey: 'texture_render_tip',
        ),
      if (!isWeb && isWindows)
        const _OptionSwitchCell(
          labelKey: 'Use D3D rendering',
          optionKey: kOptionD3DRender,
          isServer: false,
          tipKey: 'd3d_render_tip',
        ),
      if (!isWeb && !outgoingOnly)
        const _OptionSwitchCell(
          labelKey: 'Adaptive bitrate',
          optionKey: kOptionEnableAbr,
          isServer: true,
        ),
      if (!isWeb && isLinux)
        const _OptionSwitchCell(
          labelKey: 'Always use software rendering',
          optionKey: kOptionAllowAlwaysSoftwareRender,
          isServer: true,
          tipKey: 'software_render_tip',
        ),
    ];

    return _GroupCard(
      icon: Icons.bolt_rounded,
      title: translate('Hardware codec and rendering'),
      children: [
        if (hasHw)
          _SettingRow(
            title: translate('Enable hardware codec'),
            showTopBorder: false,
            enabled: !hwFixed,
            trailing: _CleanSwitch(
              value: hwEnabled,
              onChanged: hwFixed
                  ? null
                  : (v) async {
                      await mainSetBoolOption(kOptionEnableHwcodec, v);
                      if (v) {
                        bind.mainCheckHwcodec();
                      }
                      if (mounted) setState(() {});
                    },
            ),
          ),
        _SettingRow(
          title: translate('Default Codec'),
          showTopBorder: hasHw,
          enabled: !codecFixed,
          wrap: true,
          trailing: _SegmentedControl<String>(
            value: codecVal.isEmpty ? 'auto' : codecVal,
            enabled: !codecFixed,
            options: _codecOptions(),
            onChanged: codecFixed
                ? null
                : (v) async {
                    await bind.mainSetUserDefaultOption(
                        key: kOptionCodecPreference, value: v);
                    if (mounted) setState(() {});
                  },
          ),
        ),
        _SwitchMatrix(cells: pipelineCells, showTopBorder: true),
      ],
    );
  }
}

class _DisplayDefaultsCard extends StatefulWidget {
  const _DisplayDefaultsCard();

  @override
  State<_DisplayDefaultsCard> createState() => _DisplayDefaultsCardState();
}

class _DisplayDefaultsCardState extends State<_DisplayDefaultsCard> {
  late final SimpleWrapper<int> _trackpadSpeed;

  @override
  void initState() {
    super.initState();
    final initSpeed =
        int.tryParse(bind.mainGetUserDefaultOption(key: kKeyTrackpadSpeed)) ??
            kDefaultTrackpadSpeed;
    _trackpadSpeed = SimpleWrapper<int>(initSpeed);
  }

  Widget _buildPrivacyModeRow() {
    if (isWeb) return const SizedBox.shrink();
    final supported = bind.mainSupportedPrivacyModeImpls();
    late final List<dynamic> impls;
    try {
      impls = jsonDecode(supported);
    } catch (e) {
      debugPrint('failed to parse supported privacy mode impls, err=$e');
      return const SizedBox.shrink();
    }
    if (impls.length < 2) {
      return const SizedBox.shrink();
    }
    const key = 'privacy-mode-impl-key';
    String current = bind.mainGetOptionSync(key: key);
    if (current.isEmpty) {
      current = bind.mainDefaultPrivacyModeImpl();
    }
    return _SettingRow(
      title: translate('Privacy mode'),
      wrap: true,
      trailing: _SegmentedControl<String>(
        value: current,
        options: impls.map((impl) {
          final d = impl as List<dynamic>;
          return _SegmentOption<String>(
              d[0] as String, translate(d[1] as String));
        }).toList(),
        onChanged: (v) async {
          await bind.mainSetOption(key: key, value: v);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final viewStyle = bind.mainGetUserDefaultOption(key: kOptionViewStyle);
    final viewStyleFixed = isOptionFixed(kOptionViewStyle);

    final imageQuality =
        bind.mainGetUserDefaultOption(key: kOptionImageQuality);
    final imageQualityFixed = isOptionFixed(kOptionImageQuality);

    final scrollStyle = bind.mainGetUserDefaultOption(key: kOptionScrollStyle);
    final scrollStyleFixed = isOptionFixed(kOptionScrollStyle);

    final keyboardMode =
        bind.mainGetUserDefaultOption(key: kOptionKeyboardMode);
    final keyboardModeFixed = isOptionFixed(kOptionKeyboardMode);

    final edgeThickness = (double.tryParse(bind.mainGetUserDefaultOption(
                key: kOptionEdgeScrollEdgeThickness)) ??
            100.0)
        .clamp(EdgeThicknessControl.kMin, EdgeThicknessControl.kMax);

    final otherCells = otherDefaultSettings().map((e) {
      final label = e.$1;
      final key = e.$2;
      final value = getOtherDefaultSettingOption(key) == 'Y';
      final readOnly = isOtherDefaultSettingReadOnly(key);
      return _SwitchCell(
        label: translate(label),
        value: value,
        onChanged: readOnly
            ? null
            : (b) async {
                await setOtherDefaultSettingOption(
                  key,
                  b
                      ? 'Y'
                      : (key == kOptionEnableFileCopyPaste
                          ? 'N'
                          : defaultOptionNo),
                );
                if (mounted) setState(() {});
              },
      );
    }).toList();

    return _GroupCard(
      icon: Icons.monitor_outlined,
      title: translate('Display and session defaults'),
      children: [
        _SettingRow(
          title: translate('Default View Style'),
          showTopBorder: false,
          enabled: !viewStyleFixed,
          wrap: true,
          trailing: _SegmentedControl<String>(
            value: viewStyle,
            enabled: !viewStyleFixed,
            options: [
              _SegmentOption(
                  kRemoteViewStyleAdaptive, translate('Scale adaptive')),
              _SegmentOption(
                  kRemoteViewStyleOriginal, translate('Scale original')),
            ],
            onChanged: viewStyleFixed
                ? null
                : (v) async {
                    await bind.mainSetUserDefaultOption(
                        key: kOptionViewStyle, value: v);
                    if (mounted) setState(() {});
                  },
          ),
        ),
        _SettingRow(
          title: translate('Default Image Quality'),
          enabled: !imageQualityFixed,
          wrap: true,
          trailing: _SegmentedControl<String>(
            value: imageQuality,
            enabled: !imageQualityFixed,
            options: [
              _SegmentOption(
                  kRemoteImageQualityBest, translate('Good image quality')),
              _SegmentOption(
                  kRemoteImageQualityBalanced, translate('Balanced')),
              _SegmentOption(
                  kRemoteImageQualityLow, translate('Optimize reaction time')),
              _SegmentOption(kRemoteImageQualityCustom, translate('Custom')),
            ],
            onChanged: imageQualityFixed
                ? null
                : (v) async {
                    await bind.mainSetUserDefaultOption(
                        key: kOptionImageQuality, value: v);
                    if (mounted) setState(() {});
                  },
          ),
        ),
        if (imageQuality == kRemoteImageQualityCustom)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: customImageQualitySetting(),
          ),
        _SettingRow(
          title: translate('Default Scroll Style'),
          enabled: !scrollStyleFixed,
          wrap: true,
          trailing: _SegmentedControl<String>(
            value: scrollStyle,
            enabled: !scrollStyleFixed,
            options: [
              _SegmentOption(kRemoteScrollStyleAuto, translate('ScrollAuto')),
              _SegmentOption(kRemoteScrollStyleBar, translate('Scrollbar')),
              if (!isWeb)
                _SegmentOption(kRemoteScrollStyleEdge, translate('ScrollEdge')),
            ],
            onChanged: scrollStyleFixed
                ? null
                : (v) async {
                    await bind.mainSetUserDefaultOption(
                        key: kOptionScrollStyle, value: v);
                    if (mounted) setState(() {});
                  },
          ),
        ),
        if (!isWeb && scrollStyle == kRemoteScrollStyleEdge)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: EdgeThicknessControl(
              value: edgeThickness,
              onChanged: isOptionFixed(kOptionEdgeScrollEdgeThickness)
                  ? null
                  : (v) async {
                      await bind.mainSetUserDefaultOption(
                        key: kOptionEdgeScrollEdgeThickness,
                        value: v.round().toString(),
                      );
                      if (mounted) setState(() {});
                    },
            ),
          ),
        if (shouldShowKeyboardModeSetting())
          _SettingRow(
            title: translate('Keyboard mode'),
            enabled: !keyboardModeFixed,
            wrap: true,
            trailing: _SegmentedControl<String>(
              value: keyboardMode,
              enabled: !keyboardModeFixed,
              options: [
                _SegmentOption(kKeyMapMode, translate('Map mode')),
                _SegmentOption(kKeyTranslateMode, translate('Translate mode')),
                _SegmentOption(kKeyLegacyMode, translate('Legacy mode')),
              ],
              onChanged: keyboardModeFixed
                  ? null
                  : (v) async {
                      await bind.mainSetUserDefaultOption(
                          key: kOptionKeyboardMode, value: v);
                      if (mounted) setState(() {});
                    },
            ),
          ),
        if (isDesktop)
          _SettingRow(
            title: translate('Default trackpad speed'),
            wrap: true,
            trailing: SizedBox(
              width: 300,
              child: TrackpadSpeedWidget(
                value: _trackpadSpeed,
                onDebouncer: (v) {
                  bind.mainSetUserDefaultOption(
                      key: kKeyTrackpadSpeed, value: v.toString());
                },
              ),
            ),
          ),
        _buildPrivacyModeRow(),
        _SwitchMatrix(cells: otherCells, showTopBorder: true),
      ],
    );
  }
}

class WaylandCard extends StatefulWidget {
  const WaylandCard({Key? key}) : super(key: key);

  @override
  State<WaylandCard> createState() => _WaylandCardState();
}

class _WaylandCardState extends State<WaylandCard> {
  final restoreTokenKey = 'wayland-restore-token';
  static const _kClearShortcutsInhibitorEventKey =
      'clear-gnome-shortcuts-inhibitor-permission-res';
  final _clearShortcutsInhibitorFailedMsg = ''.obs;
  final showResetInhibitorPermission = false;
  late Future<String> _restoreTokenFuture;

  @override
  void initState() {
    super.initState();
    _restoreTokenFuture = bind.mainHandleWaylandScreencastRestoreToken(
        key: restoreTokenKey, value: 'get');
    if (showResetInhibitorPermission) {
      platformFFI.registerEventHandler(
          _kClearShortcutsInhibitorEventKey, _kClearShortcutsInhibitorEventKey,
          (evt) async {
        if (!mounted) return;
        if (evt['success'] == true) {
          setState(() {});
        } else {
          _clearShortcutsInhibitorFailedMsg.value =
              evt['msg'] as String? ?? 'Unknown error';
        }
      });
    }
  }

  @override
  void dispose() {
    if (showResetInhibitorPermission) {
      platformFFI.unregisterEventHandler(
          _kClearShortcutsInhibitorEventKey, _kClearShortcutsInhibitorEventKey);
    }
    super.dispose();
  }

  Widget _buildClearScreenSelection(BuildContext context, bool showTopBorder) {
    Future<void> onConfirm() async {
      final msg = await bind.mainHandleWaylandScreencastRestoreToken(
          key: restoreTokenKey, value: 'clear');
      gFFI.dialogManager.dismissAll();
      if (msg.isNotEmpty) {
        msgBox(gFFI.sessionId, 'custom-nocancel', 'Error', msg, '',
            gFFI.dialogManager);
      } else if (mounted) {
        setState(() {
          _restoreTokenFuture = bind.mainHandleWaylandScreencastRestoreToken(
              key: restoreTokenKey, value: 'get');
        });
      }
    }

    void showConfirmMsgBox() => msgBoxCommon(
          gFFI.dialogManager,
          'Confirmation',
          Text(translate('confirm_clear_Wayland_screen_selection_tip')),
          [
            dialogButton('Cancel',
                isOutline: true,
                onPressed: () => gFFI.dialogManager.dismissAll()),
            dialogButton('Clear', isDanger: true, onPressed: onConfirm),
          ],
        );

    return _SettingRow(
      title: translate('Clear Wayland screen selection'),
      tipKey: 'clear_Wayland_screen_selection_tip',
      showTopBorder: showTopBorder,
      trailing: _CompactButton(
        label: translate('Clear'),
        danger: true,
        primary: true,
        onPressed: showConfirmMsgBox,
      ),
    );
  }

  Widget _buildClearShortcutsInhibitorPermission(
      BuildContext context, bool showTopBorder) {
    void onConfirm() {
      _clearShortcutsInhibitorFailedMsg.value = '';
      bind.mainSetCommon(
          key: 'clear-gnome-shortcuts-inhibitor-permission', value: '');
      gFFI.dialogManager.dismissAll();
    }

    void showConfirmMsgBox() => msgBoxCommon(
          gFFI.dialogManager,
          'Confirmation',
          Text(translate('confirm-clear-shortcuts-inhibitor-permission-tip')),
          [
            dialogButton('Cancel',
                isOutline: true,
                onPressed: () => gFFI.dialogManager.dismissAll()),
            dialogButton('Clear', isDanger: true, onPressed: onConfirm),
          ],
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Obx(() => _clearShortcutsInhibitorFailedMsg.value.isEmpty
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _clearShortcutsInhibitorFailedMsg.value,
                  style: const TextStyle(fontSize: 12, color: Colors.red),
                ),
              )),
        _SettingRow(
          title: translate('Reset keyboard shortcuts permission'),
          tipKey: 'clear-shortcuts-inhibitor-permission-tip',
          showTopBorder: showTopBorder,
          trailing: _CompactButton(
            label: translate('Clear'),
            danger: true,
            primary: true,
            onPressed: showConfirmMsgBox,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return futureBuilder(
      future: _restoreTokenFuture,
      hasData: (data) {
        final restoreToken = data as String;
        final showDrm = isLinux &&
            bind.mainIsInstalled() &&
            !bind.isOutgoingOnly() &&
            !bind.isDisableSettings() &&
            bind.mainGetCommonSync(key: 'is-drm-capture-supported') == 'true';
        final hasShortcutsPermission = showResetInhibitorPermission &&
            bind.mainGetCommonSync(
                    key: 'has-gnome-shortcuts-inhibitor-permission') ==
                'true';

        final children = <Widget>[
          if (showDrm)
            _SettingRow(
              title: translate('Use DRM screen capture'),
              tipKey: 'drm-capture-tip',
              showTopBorder: false,
              enabled: !isOptionFixed(kOptionAllowDrmCapture),
              trailing: _CleanSwitch(
                value: mainGetBoolOptionSync(kOptionAllowDrmCapture),
                onChanged: isOptionFixed(kOptionAllowDrmCapture)
                    ? null
                    : (v) async {
                        await mainSetBoolOption(kOptionAllowDrmCapture, v);
                        if (mounted) setState(() {});
                      },
              ),
            ),
          if (restoreToken.isNotEmpty)
            _buildClearScreenSelection(context, showDrm),
          if (hasShortcutsPermission)
            _buildClearShortcutsInhibitorPermission(
                context, showDrm || restoreToken.isNotEmpty),
        ];

        if (children.isEmpty) {
          return const SizedBox.shrink();
        }
        return _GroupCard(
          icon: Icons.layers_outlined,
          title: translate('Wayland'),
          children: children,
        );
      },
    );
  }
}

//#endregion

//#region Tab 5: Printer Cards

class _PrinterOutgoingCard extends StatefulWidget {
  const _PrinterOutgoingCard();

  @override
  State<_PrinterOutgoingCard> createState() => _PrinterOutgoingCardState();
}

class _PrinterOutgoingCardState extends State<_PrinterOutgoingCard> {
  static const String _kInstallPrinterEvent = 'install-printer-res';
  String _failedMsg = '';

  @override
  void initState() {
    super.initState();
    platformFFI.registerEventHandler(
      _kInstallPrinterEvent,
      _kInstallPrinterEvent,
      (evt) async {
        if (!mounted) return;
        if (evt['success'] == true) {
          setState(() => _failedMsg = '');
        } else {
          setState(() => _failedMsg = (evt['msg'] as String?) ?? '');
        }
      },
      replace: true,
    );
  }

  @override
  void dispose() {
    platformFFI.unregisterEventHandler(
      _kInstallPrinterEvent,
      _kInstallPrinterEvent,
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isSupportPrinterDriver =
        bind.mainGetCommonSync(key: 'is-support-printer-driver') == 'true';
    final installed = bind.mainIsInstalled();
    final isPrinterInstalled =
        bind.mainGetCommonSync(key: 'is-printer-installed') == 'true';

    final children = <Widget>[];
    if (!isSupportPrinterDriver) {
      children.add(Text(
        translate('printer-os-requirement-tip'),
        style: const TextStyle(fontSize: 13),
      ));
    } else if (!installed) {
      children.add(Text(
        translate('printer-requires-installed-{$appName}-client-tip'),
        style: const TextStyle(fontSize: 13),
      ));
    } else if (!isPrinterInstalled) {
      children.add(Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_failedMsg.isEmpty)
            Text(
              translate('printer-{$appName}-not-installed-tip'),
              style: const TextStyle(fontSize: 13),
            )
          else
            Text(
              _failedMsg,
              style: const TextStyle(fontSize: 13, color: Colors.red),
            ),
          const SizedBox(height: 10),
          _CompactButton(
            label: translate('Install {$appName} Printer'),
            primary: true,
            onPressed: () {
              setState(() => _failedMsg = '');
              bind.mainSetCommon(key: 'install-printer', value: '');
            },
          ),
        ],
      ));
    } else {
      children.add(Row(
        children: [
          _StatusPill(isOk: true, text: translate('Ready')),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              translate('printer-{$appName}-ready-tip'),
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ],
      ));
    }

    return _GroupCard(
      icon: Icons.print_outlined,
      title: translate('Outgoing Print Jobs'),
      children: children,
    );
  }
}

class _PrinterIncomingCard extends StatefulWidget {
  const _PrinterIncomingCard();

  @override
  State<_PrinterIncomingCard> createState() => _PrinterIncomingCardState();
}

class _PrinterIncomingCardState extends State<_PrinterIncomingCard> {
  @override
  Widget build(BuildContext context) {
    final printerOptions = PrinterOptions.load();
    final autoPrintEnabled =
        printerOptions.action != kValuePrinterIncomingJobDismiss;
    final autoPrintFixed = isOptionFixed(kKeyPrinterAllowAutoPrint);

    return _GroupCard(
      icon: Icons.inbox_outlined,
      title: translate('Incoming Print Jobs'),
      children: [
        _SettingRow(
          title: translate('Printer'),
          showTopBorder: false,
          wrap: true,
          trailing: _SegmentedControl<String>(
            value: printerOptions.action,
            options: [
              _SegmentOption(
                  kValuePrinterIncomingJobDismiss, translate('Dismiss')),
              _SegmentOption(kValuePrinterIncomingJobDefault,
                  translate('use-the-default-printer-tip')),
              _SegmentOption(kValuePrinterIncomingJobSelected,
                  translate('use-the-selected-printer-tip')),
            ],
            onChanged: (value) async {
              await bind.mainSetLocalOption(
                  key: kKeyPrinterIncomingJobAction, value: value);
              if (mounted) setState(() {});
            },
          ),
        ),
        if (printerOptions.printerNames.isNotEmpty)
          _SettingRow(
            title: translate('use-the-selected-printer-tip'),
            enabled: printerOptions.action == kValuePrinterIncomingJobSelected,
            trailing: SizedBox(
              width: 240,
              child: ComboBox(
                initialKey: printerOptions.printerName,
                keys: printerOptions.printerNames,
                values: printerOptions.printerNames,
                enabled:
                    printerOptions.action == kValuePrinterIncomingJobSelected,
                onChanged: (value) async {
                  await bind.mainSetLocalOption(
                      key: kKeyPrinterSelected, value: value);
                  if (mounted) setState(() {});
                },
              ),
            ),
          ),
        _SettingRow(
          title: translate('auto-print-tip'),
          enabled: autoPrintEnabled && !autoPrintFixed,
          trailing: _CleanSwitch(
            value: mainGetLocalBoolOptionSync(kKeyPrinterAllowAutoPrint),
            onChanged: autoPrintEnabled && !autoPrintFixed
                ? (v) async {
                    await mainSetLocalBoolOption(kKeyPrinterAllowAutoPrint, v);
                    if (mounted) setState(() {});
                  }
                : null,
          ),
        ),
      ],
    );
  }
}

//#endregion

//#region Tab 6: About Card

class _AboutCard extends StatefulWidget {
  const _AboutCard();

  @override
  State<_AboutCard> createState() => _AboutCardState();
}

class _AboutCardState extends State<_AboutCard> {
  late final Future<Map<String, String>> _aboutFuture;

  @override
  void initState() {
    super.initState();
    _aboutFuture = _loadAbout();
  }

  Future<Map<String, String>> _loadAbout() async {
    final version = await bind.mainGetVersion();
    final buildDate = await bind.mainGetBuildDate();
    final fingerprint = await bind.mainGetFingerprint();
    final myId = await bind.mainGetMyId();
    return {
      'version': version,
      'buildDate': buildDate,
      'fingerprint': fingerprint,
      'myId': myId,
    };
  }

  Future<void> _openDirectoryCommon(String commonKey) async {
    final dir = await bind.mainGetCommon(key: commonKey);
    if (dir.isNotEmpty && await Directory(dir).exists()) {
      await launchUrl(Uri.directory(dir));
    }
  }

  Widget _kvBox(
    BuildContext context, {
    required String label,
    required String value,
    bool copyable = false,
  }) {
    final linkColor = ClientPalette.of(context).primaryFg;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final fill = isDark ? const Color(0xFF11151D) : const Color(0xFFF4F7FB);
    final border = isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
    final sec = isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: sec,
                  ),
                ),
              ),
              if (copyable && value.isNotEmpty)
                InkWell(
                  borderRadius: BorderRadius.circular(5),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: value));
                    showToast(translate('Copied'));
                  },
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.content_copy_rounded,
                            size: 13, color: linkColor),
                        const SizedBox(width: 4),
                        Text(
                          translate('Copy'),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: linkColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          SelectionArea(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                fontFamily: 'Consolas',
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final showUpdater = !isWeb &&
        (isWindows || isLinux || isMacOS) &&
        !bind.isCustomClient() &&
        bind.mainGetCommonSync(key: 'toolbox-updater') == 'true';

    return futureBuilder(
      future: _aboutFuture,
      hasData: (data) {
        final map = data as Map<String, String>;
        final version = map['version'] ?? '';
        final buildDate = map['buildDate'] ?? '';
        final fingerprint = map['fingerprint'] ?? '';
        final myId = map['myId'] ?? '';

        return _GroupCard(
          icon: Icons.info_outline_rounded,
          title: 'RustDesk',
          trailing: showUpdater ? const ToolboxUpdateButton() : null,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 520;
                final topBoxes = [
                  _kvBox(context, label: translate('Version'), value: version),
                  _kvBox(context,
                      label: translate('Build Date'), value: buildDate),
                  _kvBox(context,
                      label: translate('ID'), value: myId, copyable: true),
                ];
                if (wide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: topBoxes[0]),
                      const SizedBox(width: 10),
                      Expanded(child: topBoxes[1]),
                      const SizedBox(width: 10),
                      Expanded(child: topBoxes[2]),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    topBoxes[0],
                    const SizedBox(height: 8),
                    topBoxes[1],
                    const SizedBox(height: 8),
                    topBoxes[2],
                  ],
                );
              },
            ),
            if (!isWeb) ...[
              const SizedBox(height: 10),
              _kvBox(
                context,
                label: translate('Fingerprint'),
                value: fingerprint,
                copyable: true,
              ),
              _SettingRow(
                title: translate('Directory'),
                wrap: true,
                trailing: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _CompactButton(
                      label: translate('Log directory'),
                      icon: Icons.description_outlined,
                      onPressed: () => _openDirectoryCommon('app-log-dir'),
                    ),
                    _CompactButton(
                      label: translate('Config directory'),
                      icon: Icons.folder_outlined,
                      onPressed: () => _openDirectoryCommon('app-config-dir'),
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

//#endregion

//#region Shared Helpers & Dialogs

class _CountDownButton extends StatefulWidget {
  const _CountDownButton({
    Key? key,
    required this.text,
    required this.second,
    required this.onPressed,
  }) : super(key: key);

  final String text;
  final VoidCallback? onPressed;
  final int second;

  @override
  State<_CountDownButton> createState() => _CountDownButtonState();
}

class _CountDownButtonState extends State<_CountDownButton> {
  bool _isButtonDisabled = false;
  late int _countdownSeconds = widget.second;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _startCountdownTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_countdownSeconds <= 0) {
        setState(() {
          _isButtonDisabled = false;
        });
        timer.cancel();
      } else {
        setState(() {
          _countdownSeconds--;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return _CompactButton(
      label:
          _isButtonDisabled ? '$_countdownSeconds s' : translate(widget.text),
      onPressed: _isButtonDisabled
          ? null
          : () {
              widget.onPressed?.call();
              setState(() {
                _isButtonDisabled = true;
                _countdownSeconds = widget.second;
              });
              _startCountdownTimer();
            },
    );
  }
}

void changeSocks5Proxy() async {
  final socks = await bind.mainGetSocks();
  String proxy = '';
  String proxyMsg = '';
  String username = '';
  String password = '';
  if (socks.length == 3) {
    proxy = socks[0];
    username = socks[1];
    password = socks[2];
  }
  final proxyController = TextEditingController(text: proxy);
  final userController = TextEditingController(text: username);
  final pwdController = TextEditingController(text: password);
  final RxBool obscure = true.obs;

  const String optionProxyUrl = 'proxy-url';
  final isOptFixed = isOptionFixed(optionProxyUrl);
  var isInProgress = false;

  try {
    await gFFI.dialogManager.show((setState, close, context) {
      Future<void> submit() async {
        setState(() {
          proxyMsg = '';
          isInProgress = true;
        });

        proxy = proxyController.text.trim();
        username = userController.text.trim();
        password = pwdController.text.trim();

        if (proxy.isNotEmpty) {
          String domainPort = proxy;
          if (domainPort.contains('://')) {
            domainPort = domainPort.split('://')[1];
          }
          proxyMsg = translate(await bind.mainTestIfValidServer(
              server: domainPort, testWithProxy: false));
          if (proxyMsg.isNotEmpty) {
            setState(() {
              isInProgress = false;
            });
            return;
          }
        }
        await bind.mainSetSocks(
            proxy: proxy, username: username, password: password);
        close();
      }

      return CustomAlertDialog(
        title: Text(translate('Socks5/Http(s) Proxy')),
        content: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 500),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (!isMobile)
                    ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 140),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(translate('Server')).marginOnly(right: 4),
                            Tooltip(
                              waitDuration: Duration.zero,
                              message: translate('default_proxy_tip'),
                              child: Icon(
                                Icons.help_outline_outlined,
                                size: 16,
                                color: Theme.of(context)
                                    .textTheme
                                    .titleLarge
                                    ?.color
                                    ?.withOpacity(0.5),
                              ),
                            ),
                          ],
                        ),
                      ).marginOnly(right: 10),
                    ),
                  Expanded(
                    child: TextField(
                      decoration: InputDecoration(
                        errorText: proxyMsg.isNotEmpty ? proxyMsg : null,
                        labelText: isMobile ? translate('Server') : null,
                        helperText:
                            isMobile ? translate('default_proxy_tip') : null,
                        helperMaxLines: isMobile ? 3 : null,
                      ),
                      controller: proxyController,
                      autofocus: true,
                      enabled: !isOptFixed,
                    ).workaroundFreezeLinuxMint(),
                  ),
                ],
              ).marginOnly(bottom: 8),
              Row(
                children: [
                  if (!isMobile)
                    ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 140),
                      child: Text(
                        '${translate('Username')}:',
                        textAlign: TextAlign.right,
                      ).marginOnly(right: 10),
                    ),
                  Expanded(
                    child: TextField(
                      controller: userController,
                      decoration: InputDecoration(
                        labelText: isMobile ? translate('Username') : null,
                      ),
                      enabled: !isOptFixed,
                    ).workaroundFreezeLinuxMint(),
                  ),
                ],
              ).marginOnly(bottom: 8),
              Row(
                children: [
                  if (!isMobile)
                    ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 140),
                      child: Text(
                        '${translate('Password')}:',
                        textAlign: TextAlign.right,
                      ).marginOnly(right: 10),
                    ),
                  Expanded(
                    child: Obx(() => TextField(
                          obscureText: obscure.value,
                          decoration: InputDecoration(
                            labelText: isMobile ? translate('Password') : null,
                            suffixIcon: IconButton(
                              onPressed: () => obscure.value = !obscure.value,
                              icon: Icon(
                                obscure.value
                                    ? Icons.visibility_off
                                    : Icons.visibility,
                              ),
                            ),
                          ),
                          controller: pwdController,
                          enabled: !isOptFixed,
                          maxLength: bind.mainMaxEncryptLen(),
                        ).workaroundFreezeLinuxMint()),
                  ),
                ],
              ),
              if (isInProgress)
                const LinearProgressIndicator().marginOnly(top: 8),
            ],
          ),
        ),
        actions: [
          dialogButton('Cancel', onPressed: close, isOutline: true),
          if (!isOptFixed) dialogButton('OK', onPressed: submit),
        ],
        onSubmit: submit,
        onCancel: close,
      );
    });
  } finally {
    proxyController.dispose();
    userController.dispose();
    pwdController.dispose();
  }
}

//#endregion
