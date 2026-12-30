import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/animated_rotation_widget.dart';
import 'package:flutter_hbb/common/widgets/custom_password.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/connection_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_tab_page.dart';
import 'package:flutter_hbb/desktop/widgets/update_progress.dart';
import 'package:flutter_hbb/desktop/widgets/account_ownership.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';
import 'package:window_size/window_size.dart' as window_size;

class DesktopHomePage extends StatefulWidget {
  final FocusNode connectionFocus;
  const DesktopHomePage({super.key, required this.connectionFocus});

  @override
  State<DesktopHomePage> createState() => _DesktopHomePageState();
}

const borderColor = Color(0xFF2F65BA);

class _DesktopHomePageState extends State<DesktopHomePage>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver, WindowListener {
  final _leftPaneScrollController = ScrollController();

  @override
  bool get wantKeepAlive => true;
  var systemError = '';
  StreamSubscription? _uniLinksSubscription;
  var svcStopped = false.obs;
  var watchIsCanScreenRecording = false;
  var watchIsProcessTrust = false;
  var watchIsInputMonitoring = false;
  var watchIsCanRecordAudio = false;
  Timer? _updateTimer;
  Timer? _recentRefresh;
  bool isCardClosed = false;
  String _localLanIp = '';
  String _localHostname = '';
  bool _hideCm = false;
  bool _revealOtp = false;
  bool _permanentPassword = false;
  void _hideOtp() {
    if (mounted && _revealOtp) setState(() => _revealOtp = false);
  }

  bool _lanDiscoveryEnabled = true;
  bool _narrowLocalExpanded = false;
  bool _isNarrowLayout = false;
  bool _wasInHomePage = true;
  static const String _networkStateEventKey = 'network_state_changed';
  static const String _networkStateHandlerName = 'desktop_home_page';

  final RxBool _block = false.obs;

  final GlobalKey _childKey = GlobalKey();
  final GlobalKey _rightPaneKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isIncomingOnly = bind.isIncomingOnly();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final dividerColor =
        isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
    if (isIncomingOnly) {
      _isNarrowLayout = false;
      return _buildBlock(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            buildLeftPane(context),
          ],
        ),
      );
    }
    return _buildBlock(
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 680) {
            _isNarrowLayout = false;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                buildLeftPane(
                  context,
                  sidebarWidth: constraints.maxWidth < 860 ? 202.0 : 216.0,
                ),
                VerticalDivider(width: 1, color: dividerColor),
                Expanded(child: buildRightPane(context)),
              ],
            );
          }
          _isNarrowLayout = true;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildNarrowTopBar(context, constraints.maxWidth),
              Expanded(child: buildRightPane(context)),
            ],
          );
        },
      ),
    );
  }

  Widget _buildBlock({required Widget child}) {
    return buildRemoteBlock(
        block: _block, mask: true, use: canBeBlocked, child: child);
  }

  String _firstLanIp(String raw) {
    for (final part in raw.split(',')) {
      final trimmed = part.trim();
      if (trimmed.isNotEmpty) {
        return trimmed;
      }
    }
    return '';
  }

  Future<void> _refreshLocalLanIp({bool discoverOnChange = false}) async {
    try {
      final raw = await bind.mainGetCommon(key: 'local-lan-ips');
      final first = _firstLanIp(raw);
      if (mounted && first != _localLanIp) {
        setState(() {
          _localLanIp = first;
        });
        if (discoverOnChange && !bind.isIncomingOnly()) {
          bind.mainDiscover();
        }
      }
    } catch (_) {}
  }

  Widget buildLeftPane(BuildContext context, {double? sidebarWidth}) {
    final isIncomingOnly = bind.isIncomingOnly();
    final isOutgoingOnly = bind.isOutgoingOnly();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final sidebarBg =
        isDark ? const Color(0xFF12161E) : const Color(0xFFF3F6FA);
    final borderColor =
        isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
    final hasUpdater = !isWeb &&
        (isWindows || isLinux || isMacOS) &&
        !bind.isCustomClient() &&
        bind.mainGetCommonSync(key: 'toolbox-updater') == 'true';

    final topChildren = <Widget>[
      if (!isOutgoingOnly) buildPresetPasswordWarning(),
      if (bind.isCustomClient())
        Align(
          alignment: Alignment.center,
          child: loadPowered(context),
        ),
      Align(
        alignment: Alignment.center,
        child: loadLogo(),
      ),
      buildTip(context),
      if (DesktopSettingPage.tabKeys.contains(SettingsTabKey.account))
        AccountEntry(
            open: bind.isDisableSettings()
                ? null
                : () =>
                    DesktopSettingPage.switch2page(SettingsTabKey.account)),
      if (!isOutgoingOnly) ...[
        const SizedBox(height: 8),
        _buildLocalDesktopCard(context),
        buildActiveSessionPill(context),
        Padding(
          padding: const EdgeInsets.only(top: 9),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.verified_user_outlined,
                size: 14, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 5),
            Expanded(
                child: Text(
                    translate('Only accept requests from people you trust.'),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(fontSize: 11.5, height: 1.4))),
          ]),
        ),
      ],
      Obx(() {
        final card = buildHelpCards(stateGlobal.updateUrl.value);
        if (isIncomingOnly && isInHomePage()) {
          _scheduleWindowSize();
        }
        return card;
      }),
    ];

    Widget buildOnlineStatus() => OnlineStatusWidget(
          compact: true,
          onOpenNetwork: !bind.isDisableSettings() &&
                  DesktopSettingPage.tabKeys.contains(SettingsTabKey.network)
              ? () => DesktopSettingPage.switch2page(SettingsTabKey.network)
              : null,
          onSvcStatusChanged: isIncomingOnly
              ? () {
                  if (isInHomePage()) {
                    _scheduleWindowSize();
                  }
                }
              : null,
        );

    Widget buildFooter() {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: sidebarBg,
          border: Border(top: BorderSide(color: borderColor, width: 1)),
        ),
        child: Obx(() {
          final stopped = svcStopped.value;
          if (isOutgoingOnly) {
            return SizedBox(
              height: 28,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (!bind.isDisableSettings())
                    _SidebarIconButton(
                      icon: Icons.settings_outlined,
                      size: 18,
                      tooltip: translate('Settings'),
                      onTap: () {
                        if (DesktopSettingPage.tabKeys.isNotEmpty) {
                          DesktopSettingPage.switch2page(
                              DesktopSettingPage.tabKeys[0]);
                        }
                      },
                    ),
                  const Spacer(),
                  if (hasUpdater) const ToolboxUpdateButton(compact: true),
                ],
              ),
            );
          }
          if (hasUpdater && !stopped) {
            return SizedBox(
              height: 28,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: buildOnlineStatus()),
                  const SizedBox(width: 8),
                  const ToolboxUpdateButton(compact: true),
                ],
              ),
            );
          }
          if (hasUpdater && stopped) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                buildOnlineStatus(),
                const SizedBox(height: 8),
                const SizedBox(
                  width: double.infinity,
                  child: ToolboxUpdateButton(compact: true),
                ),
              ],
            );
          }
          return ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 28),
            child: Align(
              alignment: Alignment.centerLeft,
              child: buildOnlineStatus(),
            ),
          );
        }),
      );
    }

    if (isIncomingOnly) {
      topChildren.add(const SizedBox(height: 12));
      topChildren.add(buildFooter());
    }

    return ChangeNotifierProvider.value(
      value: gFFI.serverModel,
      child: Container(
        width: sidebarWidth ?? (isIncomingOnly ? 280.0 : 216.0),
        color: sidebarBg,
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                controller: _leftPaneScrollController,
                padding: isIncomingOnly
                    ? const EdgeInsets.fromLTRB(12, 12, 12, 8)
                    : const EdgeInsets.fromLTRB(12, 12, 12, 10),
                child: Column(
                  key: _childKey,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: topChildren,
                ),
              ),
            ),
            if (!isIncomingOnly) buildFooter(),
          ],
        ),
      ),
    );
  }

  Timer? _resizeDelay;
  void _scheduleWindowSize() {
    _resizeDelay?.cancel();
    _resizeDelay = Timer(const Duration(milliseconds: 300), () {
      if (mounted && isInHomePage()) _updateWindowSize();
    });
  }

    Widget _buildNarrowTopBar(BuildContext context, double maxWidth) {
    final isOutgoingOnly = bind.isOutgoingOnly();
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final sidebarBg =
        isDark ? const Color(0xFF12161E) : const Color(0xFFF3F6FA);
    final dividerColor =
        isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);
    final titleColor =
        isDark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
    final hasUpdater = !isWeb &&
        (isWindows || isLinux || isMacOS) &&
        !bind.isCustomClient() &&
        bind.mainGetCommonSync(key: 'toolbox-updater') == 'true';

    return ChangeNotifierProvider.value(
      value: gFFI.serverModel,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: sidebarBg,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Obx(() {
                  final stopped = svcStopped.value;
                  final status = stateGlobal.svcStatus.value;
                  final Color dotColor;
                  final String statusText;
                  if (stopped) {
                    dotColor = kColorWarn;
                    statusText = translate('Service is not running');
                  } else if (status == SvcStatus.connecting) {
                    dotColor = kColorWarn;
                    statusText = translate('connecting_status');
                  } else if (status == SvcStatus.ready) {
                    dotColor = const Color(0xFF10B981);
                    statusText = translate('Ready');
                  } else {
                    dotColor = const Color(0xFFEF4444);
                    statusText = translate('not_ready_status');
                  }
                  return Tooltip(
                    message: statusText,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: dotColor,
                        boxShadow: status == SvcStatus.ready && !stopped
                            ? [
                                BoxShadow(
                                  color: dotColor.withOpacity(0.24),
                                  spreadRadius: 2.5,
                                ),
                              ]
                            : null,
                      ),
                    ),
                  );
                }),
                const SizedBox(width: 7),
                if (!isOutgoingOnly) ...[
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: primary.withOpacity(isDark ? 0.18 : 0.10),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      translate('ID'),
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: isDark ? const Color(0xFF93C5FD) : primary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: gFFI.serverModel.serverId,
                      builder: (context, value, _) {
                        void copyId() {
                          final idText = value.text;
                          if (_canCopy(idText)) {
                            Clipboard.setData(ClipboardData(text: idText));
                            showToast(translate('Copied'));
                          }
                        }

                        return MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: copyId,
                            child: Tooltip(
                              message: translate('Copy to clipboard'),
                              child: Text(
                                value.text,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.3,
                                  color: titleColor,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures()
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ] else
                  Expanded(
                    child: Text(
                      translate('Your Desktop'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: titleColor,
                      ),
                    ),
                  ),
                if (!isOutgoingOnly)
                  Obx(() => svcStopped.value
                      ? Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: _NarrowBarPillButton(
                            label: translate('Start service'),
                            accent: true,
                            onTap: () async {
                              await start_service(true);
                            },
                          ),
                        )
                      : const SizedBox.shrink()),
                if (hasUpdater)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ToolboxUpdateButton(
                      compact: true,
                      iconOnly: maxWidth < 480,
                    ),
                  ),
                if (!isOutgoingOnly)
                  _NarrowBarPillButton(
                    icon: _narrowLocalExpanded
                        ? Icons.expand_less_rounded
                        : Icons.tune_rounded,
                    label: maxWidth >= 420 ? translate('Your Desktop') : null,
                    tooltip: translate('Your Desktop'),
                    active: _narrowLocalExpanded,
                    onTap: () {
                      setState(() {
                        _narrowLocalExpanded = !_narrowLocalExpanded;
                      });
                    },
                  )
                else if (!bind.isDisableSettings())
                  _SidebarIconButton(
                    icon: Icons.settings_outlined,
                    size: 18,
                    tooltip: translate('Settings'),
                    onTap: () {
                      if (DesktopSettingPage.tabKeys.isNotEmpty) {
                        DesktopSettingPage.switch2page(
                            DesktopSettingPage.tabKeys[0]);
                      }
                    },
                  ),
              ],
            ),
          ),
          if (_narrowLocalExpanded && !isOutgoingOnly)
            Container(
              color: sidebarBg,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildLocalDesktopCard(context),
                      if (DesktopSettingPage.tabKeys
                          .contains(SettingsTabKey.account))
                        AccountEntry(
                            open: bind.isDisableSettings()
                                ? null
                                : () => DesktopSettingPage.switch2page(
                                    SettingsTabKey.account)),
                      buildActiveSessionPill(context),
                    ],
                  ),
                ),
              ),
            ),
          Divider(height: 1, thickness: 1, color: dividerColor),
        ],
      ),
    );
  }

  buildRightPane(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      color: isDark ? const Color(0xFF0F141D) : const Color(0xFFF6F8FB),
      child: ConnectionPage(
          key: _rightPaneKey, connectionFocus: widget.connectionFocus),
    );
  }

  Widget _buildLocalDesktopCard(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cardBorderColor =
        isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0);

    return Container(
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cardBorderColor, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildIdSection(context),
          Divider(height: 1, thickness: 1, color: cardBorderColor),
          _buildSecuritySection(context),
          Divider(height: 1, thickness: 1, color: cardBorderColor),
          _buildLanSection(context),
        ],
      ),
    );
  }

  bool _canCopy(String value) =>
      value.trim().isNotEmpty &&
      value != '-' &&
      value != translate('Generating ...');

  Widget _buildIdSection(BuildContext context) {
    final model = gFFI.serverModel;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor =
        isDark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
    final mutedColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

    void copyId() {
      final idText = model.serverId.text;
      if (_canCopy(idText)) {
        Clipboard.setData(ClipboardData(text: idText));
        showToast(translate("Copied"));
      }
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  translate("ID"),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: mutedColor,
                  ),
                ),
              ),
              _SidebarIconButton(
                icon: Icons.copy_rounded,
                size: 13.5,
                boxed: true,
                tooltip: translate('Copy to clipboard'),
                onTap: copyId,
              ),
              if (!bind.isDisableSettings()) ...[
                const SizedBox(width: 4),
                _SidebarIconButton(
                  icon: Icons.more_horiz_rounded,
                  size: 15,
                  boxed: true,
                  tooltip: translate('Settings'),
                  onTap: DesktopTabPage.onAddSetting,
                ),
              ],
            ],
          ),
          const SizedBox(height: 4),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: model.serverId,
            builder: (context, value, _) {
              return MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: copyId,
                  onDoubleTap: copyId,
                  child: Tooltip(
                    message: translate('Copy to clipboard'),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        value.text,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                          color: textColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSecuritySection(BuildContext context) {
    return Consumer<ServerModel>(
      builder: (context, model, child) {
        final theme = Theme.of(context);
        final isDark = theme.brightness == Brightness.dark;
        final primary = theme.colorScheme.primary;
        final textColor =
            isDark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
        final mutedColor =
            isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
        final slatePillBg =
            isDark ? const Color(0xFF1E2636) : const Color(0xFFF1F5F9);
        final slatePillBorder =
            isDark ? const Color(0xFF2E3A50) : const Color(0xFFE2E8F0);
        final slatePillFg =
            isDark ? const Color(0xFFCBD5E1) : const Color(0xFF475569);

        final showOneTime = model.approveMode != 'click' &&
            model.verificationMethod != kUsePermanentPassword;
        final hideCm = _hideCm;
        final canEdit = !bind.isDisableSettings() &&
            DesktopSettingPage.tabKeys.contains(SettingsTabKey.safety);
        final permanent = _permanentPassword &&
            model.verificationMethod != kUseTemporaryPassword &&
            model.approveMode != 'click';
        final approval = translate(model.approveMode == 'click'
            ? 'Manual approval'
            : model.approveMode == 'password'
                ? 'Password only'
                : 'Password or approval');
        final summary = [
          approval,
          [translate('Permanent password'), translate(permanent ? 'On' : 'Off')]
              .join(' · '),
        ].join('\n');

        void copyOtp() {
          if (showOneTime && _canCopy(model.serverPasswd.text)) {
            Clipboard.setData(ClipboardData(text: model.serverPasswd.text));
            showToast(translate("Copied"));
          }
        }

        Widget buildPill({
          required String text,
          required Color bg,
          required Color fg,
          Color? border,
          IconData? icon,
        }) {
          return Container(
            constraints: const BoxConstraints(minHeight: 25),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(6),
              border:
                  border != null ? Border.all(color: border, width: 1) : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 11.5, color: fg),
                  const SizedBox(width: 4),
                ],
                Flexible(
                  child: Text(
                    text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        if (!showOneTime) {
          final modeLabel = model.approveMode == 'click'
              ? approval
              : translate('Permanent password');
          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        translate("Security"),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: mutedColor,
                        ),
                      ),
                    ),
                    if (canEdit) ...[
                      const SizedBox(width: 4),
                      _SidebarIconButton(
                        icon: Icons.edit_outlined,
                        size: 13.5,
                        boxed: true,
                        tooltip: translate('Security settings'),
                        onTap: () => DesktopSettingPage.switch2page(
                            SettingsTabKey.safety),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                Tooltip(
                  message: summary,
                  child: buildPill(
                    icon: Icons.lock_outline_rounded,
                    text: modeLabel,
                    bg: primary.withOpacity(isDark ? 0.18 : 0.08),
                    fg: isDark ? const Color(0xFF93C5FD) : primary,
                    border: primary.withOpacity(isDark ? 0.40 : 0.22),
                  ),
                ),
                if (hideCm) ...[
                  const SizedBox(height: 6),
                  buildPill(
                    text: translate('CM hidden'),
                    bg: slatePillBg,
                    fg: slatePillFg,
                    border: slatePillBorder,
                  ),
                ],
              ],
            ),
          );
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      translate("One-time Password"),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: mutedColor,
                      ),
                    ),
                  ),
                  if (canEdit) ...[
                    const SizedBox(width: 4),
                    _SidebarIconButton(
                      icon: Icons.edit_outlined,
                      size: 13.5,
                      boxed: true,
                      tooltip: translate('Security settings'),
                      onTap: () =>
                          DesktopSettingPage.switch2page(SettingsTabKey.safety),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: model.serverPasswd,
                      builder: (context, value, _) {
                        return MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: copyOtp,
                            onDoubleTap: copyOtp,
                            child: Tooltip(
                              message: translate('Copy to clipboard'),
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    !_revealOtp && _canCopy(value.text)
                                        ? '••••••'
                                        : value.text,
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontSize: 16.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.6,
                                      color: textColor,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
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
                  const SizedBox(width: 6),
                  _SidebarIconButton(
                    icon: Icons.copy_rounded,
                    size: 13.5,
                    boxed: true,
                    tooltip: translate('Copy to clipboard'),
                    onTap: copyOtp,
                  ),
                  const SizedBox(width: 4),
                  AnimatedRotationWidget(
                    onPressed: () {
                      _hideOtp();
                      bind.mainUpdateTemporaryPassword();
                    },
                    child: Tooltip(
                      message: translate('Refresh Password'),
                      child: Container(
                        width: 25,
                        height: 25,
                        decoration: BoxDecoration(
                          color: isDark
                              ? const Color(0xFF1B2230)
                              : const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: isDark
                                ? const Color(0xFF283040)
                                : const Color(0xFFE2E8F0),
                            width: 1,
                          ),
                        ),
                        child: Center(
                          child: Icon(
                            Icons.refresh_rounded,
                            color: mutedColor,
                            size: 14.5,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(children: [
                Expanded(
                    child: Tooltip(
                  message: summary,
                  child: Text(approval,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: mutedColor, fontSize: 11.5)),
                )),
                _SidebarIconButton(
                  icon: _revealOtp
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 14,
                  boxed: true,
                  tooltip:
                      translate(_revealOtp ? 'Hide password' : 'Show password'),
                  onTap: () {
                    if (_canCopy(model.serverPasswd.text)) {
                      setState(() => _revealOtp = !_revealOtp);
                    }
                  },
                ),
              ]),
              if (hideCm) ...[
                const SizedBox(height: 6),
                buildPill(
                  text: translate('CM hidden'),
                  bg: slatePillBg,
                  fg: slatePillFg,
                  border: slatePillBorder,
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildLanSection(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final enabled = _lanDiscoveryEnabled;
    final iconColor = enabled
        ? primary
        : (isDark ? const Color(0xFF64748B) : const Color(0xFF94A3B8));
    final titleColor =
        isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155);
    final statusColor = enabled
        ? (isDark ? const Color(0xFFCBD5E1) : const Color(0xFF334155))
        : (isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B));
    final dotColor = enabled
        ? const Color(0xFF10B981)
        : (isDark ? const Color(0xFF64748B) : const Color(0xFF94A3B8));
    final ipColor = isDark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.wifi_tethering_rounded,
                size: 13.5,
                color: iconColor,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  translate('LAN discovery'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: titleColor,
                  ),
                ),
              ),
              Row(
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
                  const SizedBox(width: 4),
                  Text(
                    translate(enabled ? 'On' : 'Off'),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: statusColor,
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (_localLanIp.isNotEmpty) ...[
            const SizedBox(height: 5),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _localLanIp,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: ipColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                _SidebarIconButton(
                  icon: Icons.copy_rounded,
                  size: 13,
                  boxed: true,
                  tooltip: translate('Copy IP address'),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: _localLanIp));
                    showToast(translate('Copied'));
                  },
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget buildActiveSessionPill(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    return Obx(() {
      final count = stateGlobal.videoConnCount.value;
      if (count <= 0) {
        return const SizedBox.shrink();
      }
      final label = translate('{$count} sessions');
      return Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: primary.withOpacity(isDark ? 0.16 : 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: primary.withOpacity(0.55), width: 1),
        ),
        child: Row(
          children: [
            Icon(Icons.cast_connected_rounded, size: 15, color: primary),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: isDark ? const Color(0xFF93C5FD) : primary,
                ),
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget buildTip(BuildContext context) {
    final isOutgoingOnly = bind.isOutgoingOnly();
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final titleColor =
        isDark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
    final mutedColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);

    if (isOutgoingOnly) {
      return Text(
        translate("outgoing_only_desk_tip"),
        overflow: TextOverflow.clip,
        style: theme.textTheme.bodySmall,
      );
    }

    return Row(
      children: [
        Text(
          translate("Your Desktop"),
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: titleColor,
          ),
        ),
        if (_localHostname.isNotEmpty) ...[
          const SizedBox(width: 8),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: Tooltip(
                message: _localHostname,
                child: Text(
                  _localHostname,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: mutedColor,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget buildHelpCards(String updateUrl) {
    if (isWindows &&
        !bind.isDisableInstallation() &&
        bind.mainIsInstalled() &&
        !bind.isOutgoingOnly() &&
        !mainGetBoolOptionSync(kOptionStopService) &&
        !bind.mainIsInstalledDaemon(prompt: false)) {
      return buildInstallCard("", "install_daemon_tip", "Install", () async {
        await rustDeskWinManager.closeAllSubWindows();
        await start_service(true);
      });
    }
    if (!bind.isCustomClient() &&
        updateUrl.isNotEmpty &&
        !isToolboxUpdate(updateUrl) &&
        !isCardClosed &&
        bind.mainUriPrefixSync().contains('rustdesk')) {
      final isToUpdate = (isWindows || isMacOS) && bind.mainIsInstalled();
      String btnText = isToUpdate ? 'Update' : 'Download';
      GestureTapCallback onPressed = () async {
        final Uri url = Uri.parse('https://rustdesk.com/download');
        await launchUrl(url);
      };
      if (isToUpdate) {
        onPressed = () {
          handleUpdate(updateUrl);
        };
      }
      return buildInstallCard(
          "Status",
          "${translate("new-version-of-{${bind.mainGetAppNameSync()}}-tip")} (${bind.mainGetNewVersion()}).",
          btnText,
          onPressed,
          closeButton: true,
          help: isToUpdate ? 'Changelog' : null,
          link: isToUpdate
              ? 'https://github.com/rustdesk/rustdesk/releases/tag/${bind.mainGetNewVersion()}'
              : null);
    }
    if (systemError.isNotEmpty) {
      return buildInstallCard("", systemError, "", () {});
    }

    if (isWindows && !bind.isDisableInstallation()) {
      if (!bind.mainIsInstalled()) {
        return buildInstallCard(
            "", bind.isOutgoingOnly() ? "" : "install_tip", "Install",
            () async {
          await rustDeskWinManager.closeAllSubWindows();
          bind.mainGotoInstall();
        });
      } else if (bind.mainIsInstalledLowerVersion()) {
        return buildInstallCard(
            "Status", "Your installation is lower version.", "Click to upgrade",
            () async {
          await rustDeskWinManager.closeAllSubWindows();
          bind.mainUpdateMe();
        });
      }
    } else if (isMacOS) {
      final isOutgoingOnly = bind.isOutgoingOnly();
      if (!(isOutgoingOnly || bind.mainIsCanScreenRecording(prompt: false))) {
        return buildInstallCard("Permissions", "config_screen", "Configure",
            () async {
          bind.mainIsCanScreenRecording(prompt: true);
          // macOS shows the request prompt only once per app, so later
          // presses would do nothing without opening the settings pane.
          launchUrl(Uri.parse(
              'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture'));
          watchIsCanScreenRecording = true;
        }, help: 'Help', link: translate("doc_mac_permission"));
      } else if (!isOutgoingOnly && !bind.mainIsProcessTrusted(prompt: false)) {
        return buildInstallCard("Permissions", "config_acc", "Configure",
            () async {
          bind.mainIsProcessTrusted(prompt: true);
          watchIsProcessTrust = true;
        }, help: 'Help', link: translate("doc_mac_permission"));
      } else if (!bind.mainIsCanInputMonitoring(prompt: false)) {
        return buildInstallCard("Permissions", "config_input", "Configure",
            () async {
          bind.mainIsCanInputMonitoring(prompt: true);
          watchIsInputMonitoring = true;
        }, help: 'Help', link: translate("doc_mac_permission"));
      } else if (!isOutgoingOnly &&
          !svcStopped.value &&
          bind.mainIsInstalled() &&
          !bind.mainIsInstalledDaemon(prompt: false)) {
        return buildInstallCard("", "install_daemon_tip", "Install", () async {
          bind.mainIsInstalledDaemon(prompt: true);
        });
      }
      //// Disable microphone configuration for macOS. We will request the permission when needed.
      // else if ((await osxCanRecordAudio() !=
      //     PermissionAuthorizeType.authorized)) {
      //   return buildInstallCard("Permissions", "config_microphone", "Configure",
      //       () async {
      //     osxRequestAudio();
      //     watchIsCanRecordAudio = true;
      //   });
      // }
    } else if (isLinux) {
      if (bind.isOutgoingOnly()) {
        return Container();
      }
      final LinuxCards = <Widget>[];
      final drmSupported = bind.mainIsInstalled() &&
          bind.mainGetCommonSync(key: 'is-drm-capture-supported') == 'true';
      if (drmSupported && mainGetBoolOptionSync(kOptionAllowDrmCapture)) {
        // DRM capture reaches the session and the login screen: no warning.
      } else if (drmSupported &&
          !isOptionFixed(kOptionAllowDrmCapture) &&
          !bind.isDisableSettings()) {
        final currentIsWayland = bind.mainCurrentIsWayland();
        if (currentIsWayland || bind.mainIsLoginWayland()) {
          LinuxCards.add(buildInstallCard(
              "Warning",
              currentIsWayland ? "wayland-drm-tip" : "login-wayland-drm-tip",
              "Enable", () async {
            await mainSetBoolOption(kOptionAllowDrmCapture, true);
            setState(() {});
          },
              marginTop: LinuxCards.isEmpty ? 20.0 : 5.0,
              help: 'Help',
              link: currentIsWayland
                  ? 'https://rustdesk.com/docs/en/client/linux/#x11-required'
                  : 'https://rustdesk.com/docs/en/client/linux/#login-screen'));
        }
      } else if (bind.mainCurrentIsWayland()) {
        LinuxCards.add(buildInstallCard(
            "Warning", "wayland_experiment_tip", "", () async {},
            marginTop: LinuxCards.isEmpty ? 20.0 : 5.0,
            help: 'Help',
            link: 'https://rustdesk.com/docs/en/client/linux/#x11-required'));
      } else if (bind.mainIsLoginWayland()) {
        LinuxCards.add(buildInstallCard("Warning",
            "Login screen using Wayland is not supported", "", () async {},
            marginTop: LinuxCards.isEmpty ? 20.0 : 5.0,
            help: 'Help',
            link: 'https://rustdesk.com/docs/en/client/linux/#login-screen'));
      }
      if (LinuxCards.isNotEmpty) {
        return Column(
          children: LinuxCards,
        );
      }
    }
    if (bind.isIncomingOnly()) {
      final quitButtonText =
          bind.mainGetBuildinOption(key: kOptionQuitButtonText).trim();
      return Align(
        alignment: Alignment.centerRight,
        child: OutlinedButton(
          onPressed: () {
            SystemNavigator.pop(); // Close the application
            // https://github.com/flutter/flutter/issues/66631
            if (isWindows) {
              exit(0);
            }
          },
          child:
              Text(quitButtonText.isEmpty ? translate('Quit') : quitButtonText),
        ),
      ).marginAll(14);
    }
    return Container();
  }

  Widget buildInstallCard(String title, String content, String btnText,
      GestureTapCallback onPressed,
      {double marginTop = 10.0,
      String? help,
      String? link,
      bool? closeButton,
      String? closeOption}) {
    if (bind.mainGetBuildinOption(key: kOptionHideHelpCards) == 'Y' &&
        content != 'install_daemon_tip') {
      return const SizedBox();
    }
    void closeCard() async {
      if (closeOption != null) {
        await bind.mainSetLocalOption(key: closeOption, value: 'N');
        if (bind.mainGetLocalOption(key: closeOption) == 'N') {
          setState(() {
            isCardClosed = true;
          });
        }
      } else {
        setState(() {
          isCardClosed = true;
        });
      }
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardBg = isDark ? const Color(0xFF172030) : const Color(0xFFF8FAFC);
    final cardBorder =
        isDark ? const Color(0xFF2B3B55) : const Color(0xFFDBEAFE);
    final titleColor =
        isDark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A);
    final bodyColor =
        isDark ? const Color(0xFFCBD5E1) : const Color(0xFF475569);
    final accentColor =
        isDark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB);

    return Container(
      margin: EdgeInsets.fromLTRB(
          0, marginTop, 0, bind.isIncomingOnly() ? marginTop : 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cardBorder, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title.isNotEmpty || closeButton == true)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Icon(Icons.info_outline_rounded,
                      size: 14, color: accentColor),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title.isNotEmpty ? translate(title) : '',
                      style: TextStyle(
                        color: titleColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                  if (closeButton == true)
                    _SidebarIconButton(
                      icon: Icons.close_rounded,
                      size: 14,
                      tooltip: translate('Close'),
                      onTap: closeCard,
                    ),
                ],
              ),
            ),
          if (content.isNotEmpty)
            Text(
              translate(content),
              style: TextStyle(
                height: 1.4,
                color: bodyColor,
                fontSize: 12,
              ),
            ),
          if (btnText.isNotEmpty) ...[
            const SizedBox(height: 10),
            SizedBox(
              height: 30,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF2563EB),
                  foregroundColor: Colors.white,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                  ),
                ),
                onPressed: onPressed,
                child: Text(
                  translate(btnText),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
          if (help != null && link != null) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () async => await launchUrl(Uri.parse(link)),
                  child: Text(
                    translate(help),
                    style: TextStyle(
                      color: accentColor,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    try {
      _localHostname = bind.mainGetCommonSync(key: 'local-hostname').trim();
      _localLanIp = _firstLanIp(bind.mainGetCommonSync(key: 'local-lan-ips'));
      _hideCm = bind.mainGetOptionSync(key: 'allow-hide-cm') == 'Y';
      _lanDiscoveryEnabled = mainGetBoolOptionSync(kOptionEnableLanDiscovery);
    } catch (_) {}
    _refreshLocalLanIp();
    if (!bind.isIncomingOnly()) {
      bind.mainLoadLanPeers();
    }
    platformFFI.registerEventHandler(
        _networkStateEventKey, _networkStateHandlerName, (_) async {
      await _refreshLocalLanIp(discoverOnChange: true);
      if (!bind.isIncomingOnly()) {
        bind.mainDiscover();
      }
    });
    windowManager.addListener(this);
    gFFI.serverModel.serverPasswd.addListener(_hideOtp);
    _permanentPassword =
        bind.mainGetCommonSync(key: 'permanent-password-set') == 'true';
    _updateTimer = periodic_immediate(const Duration(seconds: 1), () async {
      await gFFI.serverModel.fetchID();
      final tick = _updateTimer?.tick ?? 0;
      final inHome = isInHomePage();
      if (!mounted) return;
      if (!inHome) _hideOtp();
      final enteredHome = inHome && !_wasInHomePage;
      _wasInHomePage = inHome;
      if (enteredHome) _scheduleRecentRefresh();
      if (tick == 1 || tick % 3 == 0 || enteredHome) {
        final permanent =
            bind.mainGetCommonSync(key: 'permanent-password-set') == 'true';
        if (_permanentPassword != permanent) {
          setState(() => _permanentPassword = permanent);
        }
        await _refreshLocalLanIp(discoverOnChange: true);
      }
      final nextHideCm = bind.mainGetOptionSync(key: 'allow-hide-cm') == 'Y';
      final nextLanDiscovery = mainGetBoolOptionSync(kOptionEnableLanDiscovery);
      if (mounted &&
          (nextHideCm != _hideCm || nextLanDiscovery != _lanDiscoveryEnabled)) {
        setState(() {
          _hideCm = nextHideCm;
          _lanDiscoveryEnabled = nextLanDiscovery;
        });
      }
      if (!bind.isIncomingOnly() &&
          inHome &&
          (tick == 1 || tick % 10 == 0 || enteredHome)) {
        bind.mainDiscover();
      }
      final error = await bind.mainGetError();
      if (mounted && systemError != error) {
        systemError = error;
        setState(() {});
      }
      final v = await mainGetBoolOption(kOptionStopService);
      if (mounted && v != svcStopped.value) {
        svcStopped.value = v;
        setState(() {});
      }
      if (_isNarrowLayout && !bind.isOutgoingOnly()) {
        try {
          final status = jsonDecode(await bind.mainGetConnectStatus())
              as Map<String, dynamic>;
          final statusNum = status['status_num'] as int;
          if (statusNum == 0) {
            stateGlobal.svcStatus.value = SvcStatus.connecting;
          } else if (statusNum == 1) {
            stateGlobal.svcStatus.value = SvcStatus.ready;
          } else {
            stateGlobal.svcStatus.value = SvcStatus.notReady;
          }
          try {
            stateGlobal.videoConnCount.value =
                status['video_conn_count'] as int;
          } catch (_) {}
        } catch (_) {}
      }
      if (watchIsCanScreenRecording) {
        if (bind.mainIsCanScreenRecording(prompt: false)) {
          watchIsCanScreenRecording = false;
          if (mounted) setState(() {});
        }
      }
      if (watchIsProcessTrust) {
        if (bind.mainIsProcessTrusted(prompt: false)) {
          watchIsProcessTrust = false;
          if (mounted) setState(() {});
        }
      }
      if (watchIsInputMonitoring) {
        if (bind.mainIsCanInputMonitoring(prompt: false)) {
          watchIsInputMonitoring = false;
          if (mounted) setState(() {});
        }
      }
      if (watchIsCanRecordAudio) {
        if (isMacOS) {
          Future.microtask(() async {
            if ((await osxCanRecordAudio() ==
                PermissionAuthorizeType.authorized)) {
              watchIsCanRecordAudio = false;
              if (mounted) setState(() {});
            }
          });
        } else {
          watchIsCanRecordAudio = false;
          if (mounted) setState(() {});
        }
      }
    });
    Get.put<RxBool>(svcStopped, tag: 'stop-service');
    rustDeskWinManager.registerActiveWindowListener(onActiveWindowChanged);

    screenToMap(window_size.Screen screen) => {
          'frame': {
            'l': screen.frame.left,
            't': screen.frame.top,
            'r': screen.frame.right,
            'b': screen.frame.bottom,
          },
          'visibleFrame': {
            'l': screen.visibleFrame.left,
            't': screen.visibleFrame.top,
            'r': screen.visibleFrame.right,
            'b': screen.visibleFrame.bottom,
          },
          'scaleFactor': screen.scaleFactor,
        };

    bool isChattyMethod(String methodName) {
      switch (methodName) {
        case kWindowBumpMouse:
          return true;
      }

      return false;
    }

    rustDeskWinManager.setMethodHandler((call, fromWindowId) async {
      if (!isChattyMethod(call.method)) {
        debugPrint(
            "[Main] call ${call.method} with args ${call.arguments} from window $fromWindowId");
      }
      if (call.method == kWindowMainWindowOnTop) {
        windowOnTop(null);
        _scheduleRecentRefresh();
      } else if (call.method == kWindowRefreshCurrentUser) {
        gFFI.userModel.refreshCurrentUser();
      } else if (call.method == kWindowGetScreenList) {
        return jsonEncode(
            (await window_size.getScreenList()).map(screenToMap).toList());
      } else if (call.method == kWindowActionRebuild) {
        reloadCurrentWindow();
      } else if (call.method == kWindowEventShow) {
        await rustDeskWinManager.registerActiveWindow(call.arguments["id"]);
      } else if (call.method == kWindowEventHide) {
        await rustDeskWinManager.unregisterActiveWindow(call.arguments['id']);
        _scheduleRecentRefresh();
      } else if (call.method == kWindowConnect) {
        await connectMainDesktop(
          call.arguments['id'],
          isFileTransfer: call.arguments['isFileTransfer'],
          isViewCamera: call.arguments['isViewCamera'],
          isTerminal: call.arguments['isTerminal'],
          isTcpTunneling: call.arguments['isTcpTunneling'],
          isRDP: call.arguments['isRDP'],
          password: call.arguments['password'],
          forceRelay: call.arguments['forceRelay'],
          connToken: call.arguments['connToken'],
          loginMethod: call.arguments['loginMethod'] ?? '',
        );
      } else if (call.method == kWindowBumpMouse) {
        return RdPlatformChannel.instance
            .bumpMouse(dx: call.arguments['dx'], dy: call.arguments['dy']);
      } else if (call.method == kWindowEventMoveTabToNewWindow) {
        final args = call.arguments.split(',');
        int? windowId;
        try {
          windowId = int.parse(args[0]);
        } catch (e) {
          debugPrint("Failed to parse window id '${call.arguments}': $e");
        }
        WindowType? windowType;
        try {
          windowType = WindowType.values.byName(args[3]);
        } catch (e) {
          debugPrint("Failed to parse window type '${call.arguments}': $e");
        }
        if (windowId != null && windowType != null) {
          await rustDeskWinManager.moveTabToNewWindow(
              windowId, args[1], args[2], windowType);
        }
      } else if (call.method == kWindowEventOpenMonitorSession) {
        final args = jsonDecode(call.arguments);
        final windowId = args['window_id'] as int;
        final peerId = args['peer_id'] as String;
        final display = args['display'] as int;
        final displayCount = args['display_count'] as int;
        final windowType = args['window_type'] as int;
        final screenRect = parseParamScreenRect(args);
        await rustDeskWinManager.openMonitorSession(
            windowId, peerId, display, displayCount, screenRect, windowType);
      } else if (call.method == kWindowEventRemoteWindowCoords) {
        final windowId = int.tryParse(call.arguments);
        if (windowId != null) {
          return jsonEncode(
              await rustDeskWinManager.getOtherRemoteWindowCoords(windowId));
        }
      }
    });
    _uniLinksSubscription = listenUniLinks();

    if (bind.isIncomingOnly()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _updateWindowSize();
      });
    }
    WidgetsBinding.instance.addObserver(this);
  }

  _updateWindowSize() {
    RenderObject? renderObject = _childKey.currentContext?.findRenderObject();
    if (renderObject == null) {
      return;
    }
    if (renderObject is RenderBox) {
      final size = renderObject.size;
      if (size != imcomingOnlyHomeSize) {
        imcomingOnlyHomeSize = size;
        windowManager.setSize(getIncomingOnlyHomeSize());
      }
    }
  }

  @override
  void dispose() {
    platformFFI.unregisterEventHandler(
        _networkStateEventKey, _networkStateHandlerName);
    _uniLinksSubscription?.cancel();
    gFFI.serverModel.serverPasswd.removeListener(_hideOtp);
    windowManager.removeListener(this);
    _recentRefresh?.cancel();
    _resizeDelay?.cancel();
    _leftPaneScrollController.dispose();
    rustDeskWinManager.unregisterActiveWindowListener(onActiveWindowChanged);
    Get.delete<RxBool>(tag: 'stop-service');
    _updateTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Session windows and external launches can write recent peers in
  // another process. Coalesce hide, focus and resume on the way back.
  void _scheduleRecentRefresh() {
    if (!mounted || bind.isIncomingOnly()) return;
    _recentRefresh?.cancel();
    _recentRefresh = Timer(const Duration(milliseconds: 180), () {
      if (mounted && isInHomePage()) bind.mainLoadRecentPeers();
    });
  }

  @override
  void onWindowFocus() => _scheduleRecentRefresh();

  @override
  void onWindowBlur() => _hideOtp();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state != AppLifecycleState.resumed) _hideOtp();
    if (state == AppLifecycleState.resumed) {
      shouldBeBlocked(_block, canBeBlocked);
      _refreshLocalLanIp(discoverOnChange: true);
      if (!bind.isIncomingOnly() && isInHomePage()) {
        _scheduleRecentRefresh();
        bind.mainDiscover();
      }
    }
  }
}

class _NarrowBarPillButton extends StatefulWidget {
  final IconData? icon;
  final String? label;
  final String? tooltip;
  final bool accent;
  final bool active;
  final VoidCallback onTap;

  const _NarrowBarPillButton({
    this.icon,
    this.label,
    this.tooltip,
    this.accent = false,
    this.active = false,
    required this.onTap,
  });

  @override
  State<_NarrowBarPillButton> createState() => _NarrowBarPillButtonState();
}

class _NarrowBarPillButtonState extends State<_NarrowBarPillButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final Color bg;
    final Color border;
    final Color fg;

    if (widget.accent || widget.active) {
      if (isDark) {
        bg = _hover ? const Color(0x472563EB) : const Color(0x332563EB);
        border = const Color(0x663B82F6);
        fg = const Color(0xFF93C5FD);
      } else {
        bg = _hover ? const Color(0xFFDBEAFE) : const Color(0xFFEFF6FF);
        border = const Color(0xFFBFDBFE);
        fg = const Color(0xFF1D4ED8);
      }
    } else {
      if (isDark) {
        bg = _hover ? const Color(0xFF252E3F) : const Color(0xFF181E29);
        border = _hover ? const Color(0xFF3B4963) : const Color(0xFF283040);
        fg = _hover ? Colors.white : const Color(0xFFCBD5E1);
      } else {
        bg = _hover ? const Color(0xFFEEF2F7) : Colors.white;
        border = _hover ? const Color(0xFFCBD5E1) : const Color(0xFFE2E8F0);
        fg = _hover ? const Color(0xFF0F172A) : const Color(0xFF334155);
      }
    }

    final hasLabel = widget.label != null && widget.label!.isNotEmpty;
    final button = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Container(
        height: 28,
        width: !hasLabel ? 28 : null,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: border, width: 1),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          child: InkWell(
            borderRadius: BorderRadius.circular(7),
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashColor: Colors.transparent,
            onTap: widget.onTap,
            child: !hasLabel
                ? Center(
                    child: Icon(widget.icon, size: 14, color: fg),
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (widget.icon != null) ...[
                          Icon(widget.icon, size: 14, color: fg),
                          const SizedBox(width: 4),
                        ],
                        Text(
                          widget.label!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: fg,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      return Tooltip(message: widget.tooltip!, child: button);
    }
    return button;
  }
}

class _SidebarIconButton extends StatefulWidget {
  final IconData icon;
  final double size;
  final String tooltip;
  final VoidCallback onTap;
  final bool boxed;

  const _SidebarIconButton({
    required this.icon,
    required this.size,
    required this.tooltip,
    required this.onTap,
    this.boxed = false,
  });

  @override
  State<_SidebarIconButton> createState() => _SidebarIconButtonState();
}

class _SidebarIconButtonState extends State<_SidebarIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    final mutedColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
    final dim = widget.boxed ? 25.0 : 24.0;
    final bgColor = widget.boxed
        ? (_hover
            ? (isDark ? const Color(0xFF263144) : const Color(0xFFEEF2F7))
            : (isDark ? const Color(0xFF1B2230) : const Color(0xFFF8FAFC)))
        : (_hover ? primary.withOpacity(0.12) : Colors.transparent);
    final borderColor = widget.boxed
        ? (_hover
            ? (isDark ? const Color(0xFF394760) : const Color(0xFFCBD5E1))
            : (isDark ? const Color(0xFF283040) : const Color(0xFFE2E8F0)))
        : null;
    final iconColor = _hover
        ? (widget.boxed
            ? (isDark ? const Color(0xFFF1F5F9) : const Color(0xFF0F172A))
            : primary)
        : mutedColor;

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Container(
          width: dim,
          height: dim,
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(6),
            border: borderColor != null
                ? Border.all(color: borderColor, width: 1)
                : null,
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
              child: Center(
                child: Icon(
                  widget.icon,
                  size: widget.size,
                  color: iconColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void setPasswordDialog({VoidCallback? notEmptyCallback}) async {
  final p0 = TextEditingController(text: "");
  final p1 = TextEditingController(text: "");
  var errMsg0 = "";
  var errMsg1 = "";
  final localPasswordSet =
      (await bind.mainGetCommon(key: "local-permanent-password-set")) == "true";
  final permanentPasswordSet =
      (await bind.mainGetCommon(key: "permanent-password-set")) == "true";
  final presetPassword = permanentPasswordSet && !localPasswordSet;
  var canSubmit = false;
  final RxString rxPass = "".obs;
  final rules = [
    DigitValidationRule(),
    UppercaseValidationRule(),
    LowercaseValidationRule(),
    // SpecialCharacterValidationRule(),
    MinCharactersValidationRule(8),
  ];
  final maxLength = bind.mainMaxEncryptLen();
  final statusTip = localPasswordSet
      ? translate('password-hidden-tip')
      : (presetPassword ? translate('preset-password-in-use-tip') : '');
  final showStatusTipOnMobile =
      statusTip.isNotEmpty && !isDesktop && !isWebDesktop;

  gFFI.dialogManager.show((setState, close, context) {
    updateCanSubmit() {
      canSubmit = p0.text.trim().isNotEmpty || p1.text.trim().isNotEmpty;
    }

    submit() async {
      if (!canSubmit) {
        return;
      }
      setState(() {
        errMsg0 = "";
        errMsg1 = "";
      });
      final pass = p0.text.trim();
      if (pass.isNotEmpty) {
        final Iterable violations = rules.where((r) => !r.validate(pass));
        if (violations.isNotEmpty) {
          setState(() {
            errMsg0 =
                '${translate('Prompt')}: ${violations.map((r) => r.name).join(', ')}';
          });
          return;
        }
      }
      if (p1.text.trim() != pass) {
        setState(() {
          errMsg1 =
              '${translate('Prompt')}: ${translate("The confirmation is not identical.")}';
        });
        return;
      }
      final ok = await bind.mainSetPermanentPasswordWithResult(password: pass);
      if (!ok) {
        setState(() {
          errMsg0 = '${translate('Prompt')}: ${translate("Failed")}';
        });
        return;
      }
      if (pass.isNotEmpty) {
        notEmptyCallback?.call();
      }
      close();
    }

    final cancelButton = dialogButton(
      "Cancel",
      icon: (isDesktop || isWebDesktop) ? null : Icon(Icons.close_rounded),
      onPressed: close,
      isOutline: true,
    );
    final removeButton = dialogButton(
      "Remove",
      icon: (isDesktop || isWebDesktop)
          ? null
          : Icon(Icons.delete_outline_rounded),
      isDangerOutline: isDesktop || isWebDesktop,
      onPressed: () async {
        setState(() {
          errMsg0 = "";
          errMsg1 = "";
        });
        final ok =
            await bind.mainSetPermanentPasswordWithResult(password: "");
        if (!ok) {
          setState(() {
            errMsg0 = '${translate('Prompt')}: ${translate("Failed")}';
          });
          return;
        }
        close();
      },
      buttonStyle: (isDesktop || isWebDesktop)
          ? null
          : const ButtonStyle(
              backgroundColor: WidgetStatePropertyAll(Colors.red),
            ),
    );
    final okButton = dialogButton(
      "OK",
      icon: (isDesktop || isWebDesktop) ? null : Icon(Icons.done_rounded),
      onPressed: canSubmit ? submit : null,
    );

    return CustomAlertDialog(
      headerIcon: (isDesktop || isWebDesktop) ? Icons.lock_outline_rounded : null,
      dialogWidth: (isDesktop || isWebDesktop) ? 460 : null,
      title: (isDesktop || isWebDesktop)
          ? Text(translate("Set Password"))
          : Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.key, color: MyTheme.accent),
                Text(translate("Set Password")).paddingOnly(left: 10),
              ],
            ),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: (isDesktop || isWebDesktop) ? 0 : 500,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: showStatusTipOnMobile ? 0.0 : 6.0,
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    obscureText: true,
                    decoration: InputDecoration(
                        labelText: translate('Password'),
                        errorText: errMsg0.isNotEmpty ? errMsg0 : null),
                    controller: p0,
                    autofocus: true,
                    onChanged: (value) {
                      rxPass.value = value.trim();
                      setState(() {
                        errMsg0 = '';
                        updateCanSubmit();
                      });
                    },
                    maxLength: maxLength,
                  ).workaroundFreezeLinuxMint(),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(child: PasswordStrengthIndicator(password: rxPass)),
              ],
            ).marginOnly(top: 2, bottom: showStatusTipOnMobile ? 2 : 8),
            SizedBox(
              height: showStatusTipOnMobile ? 0.0 : 8.0,
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    obscureText: true,
                    decoration: InputDecoration(
                        labelText: translate('Confirmation'),
                        errorText: errMsg1.isNotEmpty ? errMsg1 : null),
                    controller: p1,
                    onChanged: (value) {
                      setState(() {
                        errMsg1 = '';
                        updateCanSubmit();
                      });
                    },
                    maxLength: maxLength,
                  ).workaroundFreezeLinuxMint(),
                ),
              ],
            ),
            if (statusTip.isNotEmpty)
              Row(
                children: [
                  Icon(Icons.info, color: Colors.amber, size: 18)
                      .marginOnly(right: 6),
                  Expanded(
                      child: Text(
                    statusTip,
                    style: const TextStyle(fontSize: 13, height: 1.1),
                  ))
                ],
              ).marginOnly(top: 6, bottom: 2),
            SizedBox(
              height: showStatusTipOnMobile ? 0.0 : 8.0,
            ),
            Obx(() => Wrap(
                  runSpacing: showStatusTipOnMobile ? 2.0 : 8.0,
                  spacing: 4,
                  children: rules.map((e) {
                    var checked = e.validate(rxPass.value.trim());
                    return Chip(
                        label: Text(
                          e.name,
                          style: TextStyle(
                              color: checked
                                  ? const Color(0xFF0A9471)
                                  : Color.fromARGB(255, 198, 86, 157)),
                        ),
                        backgroundColor: checked
                            ? const Color(0xFFD0F7ED)
                            : Color.fromARGB(255, 247, 205, 232));
                  }).toList(),
                ))
          ],
        ),
      ),
      leadingActions: (isDesktop || isWebDesktop) && localPasswordSet
          ? [removeButton]
          : null,
      actions: (() {
        if (!isDesktop && !isWebDesktop && localPasswordSet) {
          return [
            Align(
              alignment: Alignment.centerRight,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    cancelButton,
                    const SizedBox(width: 4),
                    removeButton,
                    const SizedBox(width: 4),
                    okButton,
                  ],
                ),
              ),
            ),
          ];
        }
        return [
          cancelButton,
          if (!(isDesktop || isWebDesktop) && localPasswordSet) removeButton,
          okButton,
        ];
      })(),
      onSubmit: canSubmit ? submit : null,
      onCancel: close,
    );
  });
}
