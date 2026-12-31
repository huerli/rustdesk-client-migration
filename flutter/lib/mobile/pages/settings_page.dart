import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/setting_widgets.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:settings_ui/settings_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../common.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/dialog.dart';
import '../../common/widgets/login.dart';
import '../../consts.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../models/android_update.dart';
import '../widgets/android_update.dart';
import '../widgets/deploy_dialog.dart';
import '../../models/shortcut_model.dart';
import '../widgets/dialog.dart';
import '../widgets/android_remote_controls.dart';
import '../widgets/android_session_menu.dart';
import 'home_page.dart';
import 'mobile_keyboard_shortcuts_page.dart';
import 'scan_page.dart';

class SettingsPage extends StatefulWidget implements PageShape {
  @override
  final title = translate("Settings");

  @override
  final icon = Icon(Icons.settings);

  @override
  final appBarActions = bind.isDisableSettings() ? [] : [ScanButton()];

  @override
  State<SettingsPage> createState() => _SettingsState();
}

const url = 'https://huerli.cn/downloads/';
const _portalDisplayHost = 'huerli.cn/downloads';

enum KeepScreenOn {
  never,
  duringControlled,
  serviceOn,
}

String _keepScreenOnToOption(KeepScreenOn value) {
  switch (value) {
    case KeepScreenOn.never:
      return 'never';
    case KeepScreenOn.duringControlled:
      return 'during-controlled';
    case KeepScreenOn.serviceOn:
      return 'service-on';
  }
}

KeepScreenOn optionToKeepScreenOn(String value) {
  switch (value) {
    case 'never':
      return KeepScreenOn.never;
    case 'service-on':
      return KeepScreenOn.serviceOn;
    default:
      return KeepScreenOn.duringControlled;
  }
}

class _SettingsState extends State<SettingsPage> with WidgetsBindingObserver {
  final _hasIgnoreBattery =
      false; //androidVersion >= 26; // remove because not work on every device
  var _ignoreBatteryOpt = false;
  var _enableStartOnBoot = false;
  var _checkUpdateOnStartup = false;
  var _showTerminalExtraKeys = false;
  var _floatingWindowDisabled = false;
  var _keepScreenOn = KeepScreenOn.duringControlled; // relay on floating window
  var _enableAbr = false;
  var _denyLANDiscovery = false;
  var _onlyWhiteList = false;
  var _onlyIdWhiteList = false;
  var _enableDirectIPAccess = false;
  var _enableRecordSession = false;
  var _enableHardwareCodec = false;
  var _allowWebSocket = false;
  var _autoRecordIncomingSession = false;
  var _autoRecordOutgoingSession = false;
  var _allowAutoDisconnect = false;
  var _localIP = "";
  var _directAccessPort = "";
  var _fingerprint = "";
  var _buildDate = "";
  var _myId = "";
  var _autoDisconnectTimeout = "";
  var _hideServer = false;
  var _hideProxy = false;
  var _hideNetwork = false;
  var _hideWebSocket = false;
  var _enableTrustedDevices = false;
  var _enableTcpPunch = false;
  var _enableUdpPunch = false;
  var _allowFirewallFriendlyPunch = false;
  var _allowInsecureTlsFallback = false;
  var _disableUdp = false;
  var _enableIpv6Punch = false;
  var _enableWebrtc = false;
  var _isUsingPublicServer = false;
  var _allowAskForNoteAtEndOfConnection = false;
  var _preventSleepWhileConnected = true;

  // System permission prompts and login can outlive this settings page.
  void _updateIfMounted(VoidCallback update) {
    if (mounted) setState(update);
  }

  _SettingsState() {
    _enableAbr = option2bool(
        kOptionEnableAbr, bind.mainGetOptionSync(key: kOptionEnableAbr));
    _denyLANDiscovery = !option2bool(kOptionEnableLanDiscovery,
        bind.mainGetOptionSync(key: kOptionEnableLanDiscovery));
    _onlyWhiteList = whitelistNotEmpty();
    _onlyIdWhiteList = idWhitelistNotEmpty();
    _enableDirectIPAccess = option2bool(
        kOptionDirectServer, bind.mainGetOptionSync(key: kOptionDirectServer));
    _enableRecordSession = option2bool(kOptionEnableRecordSession,
        bind.mainGetOptionSync(key: kOptionEnableRecordSession));
    _enableHardwareCodec = option2bool(kOptionEnableHwcodec,
        bind.mainGetOptionSync(key: kOptionEnableHwcodec));
    _allowWebSocket = mainGetBoolOptionSync(kOptionAllowWebSocket);
    _allowInsecureTlsFallback =
        mainGetBoolOptionSync(kOptionAllowInsecureTLSFallback);
    _disableUdp = bind.mainGetOptionSync(key: kOptionDisableUdp) == 'Y';
    _autoRecordIncomingSession = option2bool(kOptionAllowAutoRecordIncoming,
        bind.mainGetOptionSync(key: kOptionAllowAutoRecordIncoming));
    _autoRecordOutgoingSession = option2bool(kOptionAllowAutoRecordOutgoing,
        bind.mainGetLocalOption(key: kOptionAllowAutoRecordOutgoing));
    _localIP = bind.mainGetOptionSync(key: 'local-ip-addr');
    _directAccessPort = bind.mainGetOptionSync(key: kOptionDirectAccessPort);
    _allowAutoDisconnect = option2bool(kOptionAllowAutoDisconnect,
        bind.mainGetOptionSync(key: kOptionAllowAutoDisconnect));
    _autoDisconnectTimeout =
        bind.mainGetOptionSync(key: kOptionAutoDisconnectTimeout);
    _hideServer =
        bind.mainGetBuildinOption(key: kOptionHideServerSetting) == 'Y';
    _hideProxy = bind.mainGetBuildinOption(key: kOptionHideProxySetting) == 'Y';
    _hideNetwork =
        bind.mainGetBuildinOption(key: kOptionHideNetworkSetting) == 'Y';
    _hideWebSocket =
        bind.mainGetBuildinOption(key: kOptionHideWebSocketSetting) == 'Y' ||
            isWeb;
    _enableTrustedDevices = mainGetBoolOptionSync(kOptionEnableTrustedDevices);
    _enableTcpPunch = mainGetLocalBoolOptionSync(kOptionEnableTcpPunch);
    _enableUdpPunch = mainGetLocalBoolOptionSync(kOptionEnableUdpPunch);
    _allowFirewallFriendlyPunch =
        mainGetBoolOptionSync(kOptionAllowFirewallFriendlyPunch);
    _enableIpv6Punch = mainGetLocalBoolOptionSync(kOptionEnableIpv6Punch);
    _enableWebrtc = mainGetLocalBoolOptionSync(kOptionEnableWebrtc);
    _allowAskForNoteAtEndOfConnection =
        mainGetLocalBoolOptionSync(kOptionAllowAskForNoteAtEndOfConnection);
    _preventSleepWhileConnected =
        mainGetLocalBoolOptionSync(kOptionKeepAwakeDuringOutgoingSessions);
    _showTerminalExtraKeys =
        mainGetLocalBoolOptionSync(kOptionEnableShowTerminalExtraKeys);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      var update = false;

      if (_hasIgnoreBattery) {
        if (await checkAndUpdateIgnoreBatteryStatus()) {
          update = true;
        }
      }

      if (await checkAndUpdateStartOnBoot()) {
        update = true;
      }

      // start on boot depends on ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS and SYSTEM_ALERT_WINDOW
      var enableStartOnBoot =
          await gFFI.invokeMethod(AndroidChannel.kGetStartOnBootOpt);
      if (enableStartOnBoot) {
        if (!await canStartOnBoot()) {
          enableStartOnBoot = false;
          gFFI.invokeMethod(AndroidChannel.kSetStartOnBootOpt, false);
        }
      }

      if (enableStartOnBoot != _enableStartOnBoot) {
        update = true;
        _enableStartOnBoot = enableStartOnBoot;
      }

      var checkUpdateOnStartup =
          mainGetLocalBoolOptionSync(kOptionEnableCheckUpdate);
      if (checkUpdateOnStartup != _checkUpdateOnStartup) {
        update = true;
        _checkUpdateOnStartup = checkUpdateOnStartup;
      }

      var floatingWindowDisabled =
          bind.mainGetLocalOption(key: kOptionDisableFloatingWindow) == "Y" ||
              !await AndroidPermissionManager.check(kSystemAlertWindow);
      if (floatingWindowDisabled != _floatingWindowDisabled) {
        update = true;
        _floatingWindowDisabled = floatingWindowDisabled;
      }

      final keepScreenOn = _floatingWindowDisabled
          ? KeepScreenOn.never
          : optionToKeepScreenOn(
              bind.mainGetLocalOption(key: kOptionKeepScreenOn));
      if (keepScreenOn != _keepScreenOn) {
        update = true;
        _keepScreenOn = keepScreenOn;
      }

      final fingerprint = await bind.mainGetFingerprint();
      if (_fingerprint != fingerprint) {
        update = true;
        _fingerprint = fingerprint;
      }

      final buildDate = await bind.mainGetBuildDate();
      if (_buildDate != buildDate) {
        update = true;
        _buildDate = buildDate;
      }

      final myId = await bind.mainGetMyId();
      if (_myId != myId) {
        update = true;
        _myId = myId;
      }

      final isUsingPublicServer = await bind.mainIsUsingPublicServer();
      if (_isUsingPublicServer != isUsingPublicServer) {
        update = true;
        _isUsingPublicServer = isUsingPublicServer;
      }

      if (update) {
        _updateIfMounted(() {});
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      () async {
        final ibs = await checkAndUpdateIgnoreBatteryStatus();
        final sob = await checkAndUpdateStartOnBoot();
        if (ibs || sob) {
          _updateIfMounted(() {});
        }
      }();
    }
  }

  Future<bool> checkAndUpdateIgnoreBatteryStatus() async {
    final res = await AndroidPermissionManager.check(
        kRequestIgnoreBatteryOptimizations);
    if (_ignoreBatteryOpt != res) {
      _ignoreBatteryOpt = res;
      return true;
    } else {
      return false;
    }
  }

  Future<bool> checkAndUpdateStartOnBoot() async {
    if (!await canStartOnBoot() && _enableStartOnBoot) {
      _enableStartOnBoot = false;
      debugPrint(
          "checkAndUpdateStartOnBoot and set _enableStartOnBoot -> false");
      gFFI.invokeMethod(AndroidChannel.kSetStartOnBootOpt, false);
      return true;
    } else {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    Provider.of<FfiModel>(context);
    final outgoingOnly = bind.isOutgoingOnly();
    final incomingOnly = bind.isIncomingOnly();
    final customClientSection = CustomSettingsSection(
        child: Column(
      children: [
        if (bind.isCustomClient())
          Align(
            alignment: Alignment.center,
            child: loadPowered(context),
          ),
        Align(
          alignment: Alignment.center,
          child: loadLogo(),
        )
      ],
    ));
    final List<AbstractSettingsTile> enhancementsTiles = [];
    final enable2fa = bind.mainHasValid2FaSync();
    final List<AbstractSettingsTile> tfaTiles = [
      SettingsTile.switchTile(
        title: Text(translate('enable-2fa-title')),
        initialValue: enable2fa,
        onToggle: (v) async {
          update() async {
            _updateIfMounted(() {});
          }

          if (v == false) {
            CommonConfirmDialog(
                gFFI.dialogManager, translate('cancel-2fa-confirm-tip'), () {
              change2fa(callback: update);
            });
          } else {
            change2fa(callback: update);
          }
        },
      ),
      if (enable2fa)
        SettingsTile.switchTile(
          title: Text(translate('Telegram bot')),
          initialValue: bind.mainHasValidBotSync(),
          onToggle: (v) async {
            update() async {
              _updateIfMounted(() {});
            }

            if (v == false) {
              CommonConfirmDialog(
                  gFFI.dialogManager, translate('cancel-bot-confirm-tip'), () {
                changeBot(callback: update);
              });
            } else {
              changeBot(callback: update);
            }
          },
        ),
      if (enable2fa)
        SettingsTile.switchTile(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(translate('Enable trusted devices')),
              Text('* ${translate('enable-trusted-devices-tip')}',
                  style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
          initialValue: _enableTrustedDevices,
          onToggle: isOptionFixed(kOptionEnableTrustedDevices)
              ? null
              : (v) async {
                  try {
                    await mainSetBoolOption(kOptionEnableTrustedDevices, v);
                    _updateIfMounted(() {
                      _enableTrustedDevices = v;
                    });
                  } catch (error) {
                    showToast(error.toString());
                  }
                },
        ),
      if (enable2fa && _enableTrustedDevices)
        SettingsTile(
          title: Text(translate('Trust duration (days)')),
          trailing: trustedDeviceExpiration(
            enabled: true,
            showLabel: false,
            onChanged: () {
              if (mounted) setState(() {});
            },
          ),
        ),
      if (enable2fa && _enableTrustedDevices)
        SettingsTile(
            title: Text(translate('Manage trusted devices')),
            trailing: Icon(Icons.arrow_forward_ios),
            onPressed: (context) {
              Navigator.push(context, MaterialPageRoute(builder: (context) {
                return _ManageTrustedDevices();
              }));
            })
    ];
    final List<AbstractSettingsTile> shareScreenTiles = [
      SettingsTile.switchTile(
        title: Text(translate('Deny LAN discovery')),
        initialValue: _denyLANDiscovery,
        onToggle: isOptionFixed(kOptionEnableLanDiscovery)
            ? null
            : (v) async {
                await bind.mainSetOption(
                    key: kOptionEnableLanDiscovery,
                    value: bool2option(kOptionEnableLanDiscovery, !v));
                final newValue = !option2bool(kOptionEnableLanDiscovery,
                    await bind.mainGetOption(key: kOptionEnableLanDiscovery));
                _updateIfMounted(() {
                  _denyLANDiscovery = newValue;
                });
              },
      ),
      SettingsTile.switchTile(
        title: Row(children: [
          Expanded(child: Text(translate('Use IP Whitelisting'))),
          Offstage(
                  offstage: !_onlyWhiteList,
                  child: const Icon(Icons.warning_amber_rounded,
                      color: Color.fromARGB(255, 255, 204, 0)))
              .marginOnly(left: 5)
        ]),
        initialValue: _onlyWhiteList,
        onToggle: (_) async {
          update() async {
            final onlyWhiteList = whitelistNotEmpty();
            if (onlyWhiteList != _onlyWhiteList) {
              _updateIfMounted(() {
                _onlyWhiteList = onlyWhiteList;
              });
            }
          }

          changeWhiteList(callback: update);
        },
      ),
      SettingsTile.switchTile(
        title: Row(children: [
          Expanded(child: Text(translate('Use ID whitelisting'))),
          Offstage(
                  offstage: !_onlyIdWhiteList,
                  child: const Icon(Icons.warning_amber_rounded,
                      color: Color.fromARGB(255, 255, 204, 0)))
              .marginOnly(left: 5)
        ]),
        initialValue: _onlyIdWhiteList,
        onToggle: (_) async {
          update() async {
            final onlyIdWhiteList = idWhitelistNotEmpty();
            if (onlyIdWhiteList != _onlyIdWhiteList) {
              _updateIfMounted(() {
                _onlyIdWhiteList = onlyIdWhiteList;
              });
            }
          }

          changeIdWhiteList(callback: update);
        },
      ),
      SettingsTile.switchTile(
        title: Text(translate('Adaptive bitrate')),
        initialValue: _enableAbr,
        onToggle: isOptionFixed(kOptionEnableAbr)
            ? null
            : (v) async {
                await mainSetBoolOption(kOptionEnableAbr, v);
                final newValue = await mainGetBoolOption(kOptionEnableAbr);
                _updateIfMounted(() {
                  _enableAbr = newValue;
                });
              },
      ),
      SettingsTile.switchTile(
        title: Text(translate('Enable recording session')),
        initialValue: _enableRecordSession,
        onToggle: isOptionFixed(kOptionEnableRecordSession)
            ? null
            : (v) async {
                await mainSetBoolOption(kOptionEnableRecordSession, v);
                final newValue =
                    await mainGetBoolOption(kOptionEnableRecordSession);
                _updateIfMounted(() {
                  _enableRecordSession = newValue;
                });
              },
      ),
      SettingsTile.switchTile(
        title: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(translate("Direct IP Access")),
                    Offstage(
                        offstage: !_enableDirectIPAccess,
                        child: Text(
                          '${translate("Local Address")}: $_localIP${_directAccessPort.isEmpty ? "" : ":$_directAccessPort"}',
                          style: Theme.of(context).textTheme.bodySmall,
                        )),
                  ])),
              Offstage(
                  offstage: !_enableDirectIPAccess,
                  child: IconButton(
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.edit,
                        size: 20,
                      ),
                      onPressed: isOptionFixed(kOptionDirectAccessPort)
                          ? null
                          : () async {
                              final port = await changeDirectAccessPort(
                                  _localIP, _directAccessPort);
                              _updateIfMounted(() {
                                _directAccessPort = port;
                              });
                            }))
            ]),
        initialValue: _enableDirectIPAccess,
        onToggle: isOptionFixed(kOptionDirectServer)
            ? null
            : (_) async {
                _enableDirectIPAccess = !_enableDirectIPAccess;
                String value =
                    bool2option(kOptionDirectServer, _enableDirectIPAccess);
                await bind.mainSetOption(
                    key: kOptionDirectServer, value: value);
                _updateIfMounted(() {});
              },
      ),
      SettingsTile.switchTile(
        title: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text(translate("auto_disconnect_option_tip")),
                    Offstage(
                        offstage: !_allowAutoDisconnect,
                        child: Text(
                          '${_autoDisconnectTimeout.isEmpty ? '10' : _autoDisconnectTimeout} min',
                          style: Theme.of(context).textTheme.bodySmall,
                        )),
                  ])),
              Offstage(
                  offstage: !_allowAutoDisconnect,
                  child: IconButton(
                      padding: EdgeInsets.zero,
                      icon: Icon(
                        Icons.edit,
                        size: 20,
                      ),
                      onPressed: isOptionFixed(kOptionAutoDisconnectTimeout)
                          ? null
                          : () async {
                              final timeout = await changeAutoDisconnectTimeout(
                                  _autoDisconnectTimeout);
                              _updateIfMounted(() {
                                _autoDisconnectTimeout = timeout;
                              });
                            }))
            ]),
        initialValue: _allowAutoDisconnect,
        onToggle: isOptionFixed(kOptionAllowAutoDisconnect)
            ? null
            : (_) async {
                _allowAutoDisconnect = !_allowAutoDisconnect;
                String value = bool2option(
                    kOptionAllowAutoDisconnect, _allowAutoDisconnect);
                await bind.mainSetOption(
                    key: kOptionAllowAutoDisconnect, value: value);
                _updateIfMounted(() {});
              },
      )
    ];
    if (_hasIgnoreBattery) {
      enhancementsTiles.insert(
          0,
          SettingsTile.switchTile(
              initialValue: _ignoreBatteryOpt,
              title: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(translate('Keep RustDesk background service')),
                    Text('* ${translate('Ignore Battery Optimizations')}',
                        style: Theme.of(context).textTheme.bodySmall),
                  ]),
              onToggle: (v) async {
                if (v) {
                  await AndroidPermissionManager.request(
                      kRequestIgnoreBatteryOptimizations);
                } else {
                  final res = await gFFI.dialogManager.show<bool>(
                      (setState, close, context) => CustomAlertDialog(
                            title: Text(translate("Open System Setting")),
                            content: Text(translate(
                                "android_open_battery_optimizations_tip")),
                            actions: [
                              dialogButton("Cancel",
                                  onPressed: () => close(), isOutline: true),
                              dialogButton(
                                "Open System Setting",
                                onPressed: () => close(true),
                              ),
                            ],
                          ));
                  if (res == true) {
                    AndroidPermissionManager.startAction(
                        kActionApplicationDetailsSettings);
                  }
                }
              }));
    }
    enhancementsTiles.add(SettingsTile.switchTile(
        initialValue: _enableStartOnBoot,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(translate('Start on boot')),
          Text(
              '* ${translate('Start the screen sharing service on boot, requires special permissions')}',
              style: Theme.of(context).textTheme.bodySmall),
        ]),
        onToggle: (toValue) async {
          if (toValue) {
            // 1. request kIgnoreBatteryOptimizations
            if (!await AndroidPermissionManager.check(
                kRequestIgnoreBatteryOptimizations)) {
              if (!await AndroidPermissionManager.request(
                  kRequestIgnoreBatteryOptimizations)) {
                return;
              }
            }

            // 2. request kSystemAlertWindow
            if (!await AndroidPermissionManager.check(kSystemAlertWindow)) {
              if (!await AndroidPermissionManager.request(kSystemAlertWindow)) {
                return;
              }
            }

            // (Optional) 3. request input permission
          }
          _updateIfMounted(() => _enableStartOnBoot = toValue);

          gFFI.invokeMethod(AndroidChannel.kSetStartOnBootOpt, toValue);
        }));

    if (!bind.isCustomClient()) {
      enhancementsTiles.add(
        SettingsTile.switchTile(
          initialValue: _checkUpdateOnStartup,
          title:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(translate('Check for software update on startup')),
          ]),
          onToggle: (bool toValue) async {
            await mainSetLocalBoolOption(kOptionEnableCheckUpdate, toValue);
            _updateIfMounted(() => _checkUpdateOnStartup = toValue);
          },
        ),
      );
    }

    enhancementsTiles.add(
      SettingsTile.switchTile(
        initialValue: _showTerminalExtraKeys,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(translate('Show terminal extra keys')),
        ]),
        onToggle: (bool v) async {
          await mainSetLocalBoolOption(kOptionEnableShowTerminalExtraKeys, v);
          final newValue =
              mainGetLocalBoolOptionSync(kOptionEnableShowTerminalExtraKeys);
          _updateIfMounted(() {
            _showTerminalExtraKeys = newValue;
          });
        },
      ),
    );

    onFloatingWindowChanged(bool toValue) async {
      if (toValue) {
        if (!await AndroidPermissionManager.check(kSystemAlertWindow)) {
          if (!await AndroidPermissionManager.request(kSystemAlertWindow)) {
            return;
          }
        }
      }
      final disable = !toValue;
      bind.mainSetLocalOption(
          key: kOptionDisableFloatingWindow,
          value: disable ? 'Y' : defaultOptionNo);
      _updateIfMounted(() => _floatingWindowDisabled = disable);
      gFFI.serverModel.androidUpdatekeepScreenOn();
    }

    enhancementsTiles.add(SettingsTile.switchTile(
        initialValue: !_floatingWindowDisabled,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(translate('Floating window')),
          Text('* ${translate('floating_window_tip')}',
              style: Theme.of(context).textTheme.bodySmall),
        ]),
        onToggle: bind.mainIsOptionFixed(key: kOptionDisableFloatingWindow)
            ? null
            : onFloatingWindowChanged));

    enhancementsTiles.add(_getPopupDialogRadioEntry(
      title: 'Keep screen on',
      list: [
        _RadioEntry('Never', _keepScreenOnToOption(KeepScreenOn.never)),
        _RadioEntry('During controlled',
            _keepScreenOnToOption(KeepScreenOn.duringControlled)),
        _RadioEntry('During service is on',
            _keepScreenOnToOption(KeepScreenOn.serviceOn)),
      ],
      getter: () => _keepScreenOnToOption(_floatingWindowDisabled
          ? KeepScreenOn.never
          : optionToKeepScreenOn(
              bind.mainGetLocalOption(key: kOptionKeepScreenOn))),
      asyncSetter: isOptionFixed(kOptionKeepScreenOn) || _floatingWindowDisabled
          ? null
          : (value) async {
              await bind.mainSetLocalOption(
                  key: kOptionKeepScreenOn, value: value);
              _updateIfMounted(() => _keepScreenOn = optionToKeepScreenOn(value));
              gFFI.serverModel.androidUpdatekeepScreenOn();
            },
    ));

    final disabledSettings = bind.isDisableSettings();
    final hideSecuritySettings =
        bind.mainGetBuildinOption(key: kOptionHideSecuritySetting) == 'Y';
    final settings = _ClientSettings(
      sections: [
        if (!isAndroid || bind.isCustomClient()) customClientSection,
        if (!bind.isDisableAccount() && isAndroid)
          CustomSettingsSection(
              child: _AccountSection(
            allowScan: !disabledSettings,
            showServer: !disabledSettings && !_hideServer && !_hideNetwork,
          )),
        if (!bind.isDisableAccount() && !isAndroid)
          SettingsSection(
            title: Text(translate('Account')),
            tiles: [
              SettingsTile(
                title: Obx(() => Text(gFFI.userModel.userName.value.isEmpty
                    ? translate('Login')
                    : '${translate('Logout')} (${gFFI.userModel.accountLabelWithHandle})')),
                leading: Obx(() {
                  final avatar = bind.mainResolveAvatarUrl(
                      avatar: gFFI.userModel.avatar.value);
                  return buildAvatarWidget(
                        avatar: avatar,
                        size: 28,
                        borderRadius: null,
                        fallback: Icon(Icons.person),
                      ) ??
                      Icon(Icons.person);
                }),
                onPressed: (context) {
                  if (gFFI.userModel.userName.value.isEmpty) {
                    loginDialog();
                  } else {
                    logOutConfirmDialog();
                  }
                },
              ),
            ],
          ),
        SettingsSection(
            key: const ValueKey('network'),
            title: Text(translate('Network and deployment')),
            tiles: [
              if (!disabledSettings && !_hideNetwork && !_hideServer)
                SettingsTile(
                    title: Text(translate('ID/Relay Server')),
                    description: isAndroid
                        ? Text(
                            bind
                                    .mainGetOptionSync(
                                        key: 'custom-rendezvous-server')
                                    .trim()
                                    .isEmpty
                                ? translate('Default')
                                : bind.mainGetOptionSync(
                                    key: 'custom-rendezvous-server'),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1)
                        : null,
                    leading: const Icon(Icons.dns_outlined),
                    onPressed: (context) {
                      showServerSettings(gFFI.dialogManager, (callback) async {
                        _isUsingPublicServer =
                            await bind.mainIsUsingPublicServer();
                        if (mounted) setState(callback);
                      });
                    }),
              if (!_hideNetwork && !_hideProxy)
                SettingsTile(
                    title: Text(translate('Socks5/Http(s) Proxy')),
                    leading: const Icon(Icons.language_outlined),
                    onPressed: (context) {
                      changeSocks5Proxy();
                    }),
              if (isAndroid && !bind.isOutgoingOnly())
                SettingsTile(
                    title: Text(translate('Deploy')),
                    leading: const Icon(Icons.dashboard_outlined),
                    description:
                        Text(translate('Deployment and configuration')),
                    onPressed: (context) {
                      showDeployDialog();
                    }),
              if (!disabledSettings && !_hideNetwork && !_hideWebSocket)
                SettingsTile.switchTile(
                  title: Text(translate('Use WebSocket')),
                  initialValue: _allowWebSocket,
                  onToggle: isOptionFixed(kOptionAllowWebSocket)
                      ? null
                      : (v) async {
                          await mainSetBoolOption(kOptionAllowWebSocket, v);
                          final newValue =
                              await mainGetBoolOption(kOptionAllowWebSocket);
                          _updateIfMounted(() {
                            _allowWebSocket = newValue;
                          });
                        },
                ),
              if (!_isUsingPublicServer)
                SettingsTile.switchTile(
                  title: Text(translate('Allow insecure TLS fallback')),
                  initialValue: _allowInsecureTlsFallback,
                  onToggle: isOptionFixed(kOptionAllowInsecureTLSFallback)
                      ? null
                      : (v) async {
                          await mainSetBoolOption(
                              kOptionAllowInsecureTLSFallback, v);
                          final newValue = mainGetBoolOptionSync(
                              kOptionAllowInsecureTLSFallback);
                          _updateIfMounted(() {
                            _allowInsecureTlsFallback = newValue;
                          });
                        },
                ),
              if (isAndroid && !outgoingOnly && !_isUsingPublicServer)
                SettingsTile.switchTile(
                  title: Text(translate('Disable UDP')),
                  initialValue: _disableUdp,
                  onToggle: isOptionFixed(kOptionDisableUdp)
                      ? null
                      : (v) async {
                          await bind.mainSetOption(
                              key: kOptionDisableUdp, value: v ? 'Y' : 'N');
                          final newValue =
                              bind.mainGetOptionSync(key: kOptionDisableUdp) ==
                                  'Y';
                          _updateIfMounted(() {
                            _disableUdp = newValue;
                          });
                        },
                ),
              if (!incomingOnly)
                SettingsTile.switchTile(
                  title: Text(translate('Enable TCP hole punching')),
                  initialValue: _enableTcpPunch,
                  onToggle: isOptionFixed(kOptionEnableTcpPunch)
                      ? null
                      : (v) async {
                          await mainSetLocalBoolOption(
                              kOptionEnableTcpPunch, v);
                          final newValue =
                              mainGetLocalBoolOptionSync(kOptionEnableTcpPunch);
                          _updateIfMounted(() {
                            _enableTcpPunch = newValue;
                          });
                        },
                ),
              if (!incomingOnly)
                SettingsTile.switchTile(
                  title: Text(translate('Enable UDP hole punching')),
                  initialValue: _enableUdpPunch,
                  onToggle: isOptionFixed(kOptionEnableUdpPunch)
                      ? null
                      : (v) async {
                          await mainSetLocalBoolOption(
                              kOptionEnableUdpPunch, v);
                          final newValue =
                              mainGetLocalBoolOptionSync(kOptionEnableUdpPunch);
                          _updateIfMounted(() {
                            _enableUdpPunch = newValue;
                          });
                        },
                ),
              if (!isWeb)
                SettingsTile.switchTile(
                  title: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(translate('Firewall-friendly P2P mode')),
                      Text(
                        translate('firewall-friendly-p2p-tip'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                  initialValue: _allowFirewallFriendlyPunch,
                  onToggle: isOptionFixed(kOptionAllowFirewallFriendlyPunch)
                      ? null
                      : (v) async {
                          await mainSetBoolOption(
                              kOptionAllowFirewallFriendlyPunch, v);
                          final newValue = mainGetBoolOptionSync(
                              kOptionAllowFirewallFriendlyPunch);
                          _updateIfMounted(() {
                            _allowFirewallFriendlyPunch = newValue;
                          });
                        },
                ),
              if (!incomingOnly)
                SettingsTile.switchTile(
                  title: Text(translate('Enable IPv6 P2P connection')),
                  initialValue: _enableIpv6Punch,
                  onToggle: isOptionFixed(kOptionEnableIpv6Punch)
                      ? null
                      : (v) async {
                          await mainSetLocalBoolOption(
                              kOptionEnableIpv6Punch, v);
                          final newValue = mainGetLocalBoolOptionSync(
                              kOptionEnableIpv6Punch);
                          _updateIfMounted(() {
                            _enableIpv6Punch = newValue;
                          });
                        },
                ),
              if (!incomingOnly)
                SettingsTile.switchTile(
                  title: Text(translate('Enable WebRTC P2P connection')),
                  initialValue: _enableWebrtc,
                  onToggle: isOptionFixed(kOptionEnableWebrtc)
                      ? null
                      : (v) async {
                          await mainSetLocalBoolOption(kOptionEnableWebrtc, v);
                          final newValue =
                              mainGetLocalBoolOptionSync(kOptionEnableWebrtc);
                          _updateIfMounted(() {
                            _enableWebrtc = newValue;
                          });
                        },
                ),
            ]),
        SettingsSection(
            key: const ValueKey('interface'),
            title: Text(translate('Appearance and input')),
            tiles: [
              SettingsTile(
                  title: Text(translate('Language')),
                  leading: Icon(Icons.translate),
                  onPressed: (context) {
                    showLanguageSettings(gFFI.dialogManager);
                  }),
              SettingsTile(
                title: Text(translate(
                    Theme.of(context).brightness == Brightness.light
                        ? 'Light Theme'
                        : 'Dark Theme')),
                leading: Icon(Theme.of(context).brightness == Brightness.light
                    ? Icons.dark_mode
                    : Icons.light_mode),
                onPressed: (context) {
                  showThemeSettings(gFFI.dialogManager);
                },
              ),
              if (isAndroid && !incomingOnly)
                SettingsTile.navigation(
                  leading: const Icon(Icons.touch_app_outlined),
                  title: Text(translate('Remote touch controls')),
                  description: ValueListenableBuilder<double>(
                    valueListenable: AndroidRemotePrefs.touchpadSpeed,
                    builder: (_, speed, __) => Text(
                        '${translate('Touchpad pointer speed')} ${AndroidRemotePrefs.formatSpeed(speed)}'),
                  ),
                  trailing: const Icon(Icons.arrow_forward_ios),
                  onPressed: (context) {
                    AndroidRemotePrefs.ensureLoaded();
                    showDialog<void>(
                      context: context,
                      builder: (ctx) => AndroidSessionMenu(
                        title: translate('Remote touch controls'),
                        session: false,
                        children: [
                          const SizedBox(height: 4),
                          const AndroidTouchpadSpeedControl(compact: true),
                          const SizedBox(height: 4),
                          ValueListenableBuilder<bool>(
                            valueListenable:
                                AndroidRemotePrefs.canvasOverscroll,
                            builder: (_, overscroll, __) =>
                                SwitchListTile.adaptive(
                              contentPadding:
                                  const EdgeInsetsDirectional.only(
                                      start: 7, end: 4),
                              visualDensity: VisualDensity.compact,
                              dense: true,
                              title: Text(
                                translate('Allow edge margin when zoomed'),
                                style: const TextStyle(fontSize: 13),
                              ),
                              value: overscroll,
                              onChanged: AndroidRemotePrefs.setCanvasOverscroll,
                            ),
                          ),
                          ValueListenableBuilder<bool>(
                            valueListenable:
                                AndroidRemotePrefs.edgeHandleAutoDim,
                            builder: (_, autoDim, __) =>
                                SwitchListTile.adaptive(
                              contentPadding:
                                  const EdgeInsetsDirectional.only(
                                      start: 7, end: 4),
                              visualDensity: VisualDensity.compact,
                              dense: true,
                              title: Text(
                                translate('Auto-dim collapsed toolbar handle'),
                                style: const TextStyle(fontSize: 13),
                              ),
                              value: autoDim,
                              onChanged:
                                  AndroidRemotePrefs.setEdgeHandleAutoDim,
                            ),
                          ),
                          const SizedBox(height: 6),
                          SessionMenuButton(
                            icon: Icons.bolt_rounded,
                            suffix:
                                const Icon(Icons.chevron_right_rounded, size: 18),
                            onPressed: () => showAndroidQuickShortcutEditor(
                                ctx,
                                mac: false),
                            child: Text(translate('Customize shortcuts')),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              if (!disabledSettings)
                SettingsTile.navigation(
                  leading: Icon(Icons.keyboard_outlined),
                  title: Text(translate('Keyboard shortcuts')),
                  description: Text(ShortcutModel.isEnabled()
                      ? translate('On')
                      : translate('Off')),
                  trailing: Icon(Icons.arrow_forward_ios),
                  onPressed: (context) {
                    Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const MobileKeyboardShortcutsPage(),
                        )).then((_) {
                      if (mounted) setState(() {});
                    });
                  },
                ),
              if (!bind.isDisableAccount())
                SettingsTile.switchTile(
                  title: Text(translate('note-at-conn-end-tip')),
                  initialValue: _allowAskForNoteAtEndOfConnection,
                  onToggle: (v) async {
                    if (v && !gFFI.userModel.isLogin) {
                      final res = await loginDialog();
                      if (res != true) return;
                    }
                    await mainSetLocalBoolOption(
                        kOptionAllowAskForNoteAtEndOfConnection, v);
                    final newValue = mainGetLocalBoolOptionSync(
                        kOptionAllowAskForNoteAtEndOfConnection);
                    _updateIfMounted(() {
                      _allowAskForNoteAtEndOfConnection = newValue;
                    });
                  },
                ),
              if (!incomingOnly)
                SettingsTile.switchTile(
                  title: Text(
                      translate('keep-awake-during-outgoing-sessions-label')),
                  initialValue: _preventSleepWhileConnected,
                  onToggle: (v) async {
                    await mainSetLocalBoolOption(
                        kOptionKeepAwakeDuringOutgoingSessions, v);
                    _updateIfMounted(() {
                      _preventSleepWhileConnected = v;
                    });
                  },
                ),
            ]),
        if (isAndroid)
          SettingsSection(
              key: const ValueKey('codec'),
              title: Text(translate('Hardware Codec')),
              tiles: [
                SettingsTile.switchTile(
                  title: Text(translate('Enable hardware codec')),
                  initialValue: _enableHardwareCodec,
                  onToggle: isOptionFixed(kOptionEnableHwcodec)
                      ? null
                      : (v) async {
                          await mainSetBoolOption(kOptionEnableHwcodec, v);
                          final newValue =
                              await mainGetBoolOption(kOptionEnableHwcodec);
                          _updateIfMounted(() {
                            _enableHardwareCodec = newValue;
                          });
                        },
                ),
              ]),
        if (isAndroid)
          SettingsSection(
            key: const ValueKey('recording'),
            title: Text(translate("Recording")),
            tiles: [
              if (!outgoingOnly)
                SettingsTile.switchTile(
                  title:
                      Text(translate('Automatically record incoming sessions')),
                  initialValue: _autoRecordIncomingSession,
                  onToggle: isOptionFixed(kOptionAllowAutoRecordIncoming)
                      ? null
                      : (v) async {
                          await bind.mainSetOption(
                              key: kOptionAllowAutoRecordIncoming,
                              value: bool2option(
                                  kOptionAllowAutoRecordIncoming, v));
                          final newValue = option2bool(
                              kOptionAllowAutoRecordIncoming,
                              await bind.mainGetOption(
                                  key: kOptionAllowAutoRecordIncoming));
                          _updateIfMounted(() {
                            _autoRecordIncomingSession = newValue;
                          });
                        },
                ),
              if (!incomingOnly)
                SettingsTile.switchTile(
                  title:
                      Text(translate('Automatically record outgoing sessions')),
                  initialValue: _autoRecordOutgoingSession,
                  onToggle: isOptionFixed(kOptionAllowAutoRecordOutgoing)
                      ? null
                      : (v) async {
                          await bind.mainSetLocalOption(
                              key: kOptionAllowAutoRecordOutgoing,
                              value: bool2option(
                                  kOptionAllowAutoRecordOutgoing, v));
                          final newValue = option2bool(
                              kOptionAllowAutoRecordOutgoing,
                              bind.mainGetLocalOption(
                                  key: kOptionAllowAutoRecordOutgoing));
                          _updateIfMounted(() {
                            _autoRecordOutgoingSession = newValue;
                          });
                        },
                ),
              SettingsTile(
                title: Text(translate("Directory")),
                description: Text(bind.mainVideoSaveDirectory(root: false)),
              ),
            ],
          ),
        if (isAndroid &&
            !disabledSettings &&
            !outgoingOnly &&
            !hideSecuritySettings)
          SettingsSection(
              key: const ValueKey('two-factor'),
              title: Text(translate('Two-factor authentication')),
              tiles: tfaTiles),
        if (isAndroid &&
            !disabledSettings &&
            !outgoingOnly &&
            !hideSecuritySettings)
          SettingsSection(
            key: const ValueKey('security'),
            title: Text(translate('Security and control')),
            tiles: shareScreenTiles,
          ),
        if (!bind.isIncomingOnly()) defaultDisplaySection(),
        if (isAndroid &&
            !disabledSettings &&
            !outgoingOnly &&
            !hideSecuritySettings)
          SettingsSection(
            key: const ValueKey('extra'),
            title: Text(translate("Enhancements")),
            tiles: enhancementsTiles,
          ),
        SettingsSection(
          key: const ValueKey("about"),
          title: Text(translate("About")),
          tiles: [
            SettingsTile(
                onPressed: (context) async {
                  await launchUrl(Uri.parse(url));
                },
                title: Text('${translate('Version')}: $version'),
                value: Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(_portalDisplayHost,
                      style: TextStyle(
                        decoration: TextDecoration.underline,
                      )),
                ),
                leading: Icon(Icons.info)),
            SettingsTile(
                title: Text(translate("Build Date")),
                value: Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(_buildDate),
                ),
                leading: Icon(Icons.query_builder)),
            if (isAndroid && !bind.isCustomClient()) ...[
              SettingsTile(
                title: Text(translate('Check for updates')),
                leading: const Icon(Icons.system_update_alt_rounded),
                value: const AndroidUpdateStatus(),
                onPressed: (context) => showAndroidUpdate(context, manual: true),
              ),
              if (androidVersion >= 26)
                SettingsTile(
                  title: Text(translate('App installation permission')),
                  leading: const Icon(Icons.verified_user_outlined),
                  value: const AndroidUpdateStatus(permission: true),
                  onPressed: (_) => androidUpdate.permission(),
                ),
            ],
            if (isAndroid)
              SettingsTile(
                  onPressed: (context) => onCopyFingerprint(_fingerprint),
                  title: Text(translate("Fingerprint")),
                  value: Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(_fingerprint),
                  ),
                  leading: Icon(Icons.fingerprint)),
            SettingsTile(
                onPressed: (context) => onCopyId(_myId),
                title: Text(translate("ID")),
                value: Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(_myId),
                ),
                leading: Icon(Icons.perm_identity)),
          ],
        ),
      ],
    );
    return settings;
  }

  Future<bool> canStartOnBoot() async {
    // start on boot depends on ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS and SYSTEM_ALERT_WINDOW
    if (_hasIgnoreBattery && !_ignoreBatteryOpt) {
      return false;
    }
    if (!await AndroidPermissionManager.check(kSystemAlertWindow)) {
      return false;
    }
    return true;
  }

  defaultDisplaySection() {
    return SettingsSection(
      key: const ValueKey("display"),
      title: Text(translate("Display Settings")),
      tiles: [
        SettingsTile(
            title: Text(translate('Display Settings')),
            leading: Icon(Icons.desktop_windows_outlined),
            trailing: Icon(Icons.arrow_forward_ios),
            onPressed: (context) {
              Navigator.push(context, MaterialPageRoute(builder: (context) {
                return _DisplayPage();
              }));
            })
      ],
    );
  }
}

void showLanguageSettings(OverlayDialogManager dialogManager) async {
  try {
    final langs = json.decode(await bind.mainGetLangs()) as List<dynamic>;
    var lang = bind.mainGetLocalOption(key: kCommConfKeyLang);
    dialogManager.show((setState, close, context) {
      setLang(v) async {
        if (lang != v) {
          setState(() {
            lang = v;
          });
          await bind.mainSetLocalOption(key: kCommConfKeyLang, value: v);
          HomePage.homeKey.currentState?.refreshPages();
          Future.delayed(Duration(milliseconds: 200), close);
        }
      }

      final isOptFixed = isOptionFixed(kCommConfKeyLang);
      return CustomAlertDialog(
        content: Column(
          children: [
                getRadio(Text(translate('Default')), defaultOptionLang, lang,
                    isOptFixed ? null : setLang),
                Divider(color: MyTheme.border),
              ] +
              langs.map((e) {
                final key = e[0] as String;
                final name = e[1] as String;
                return getRadio(Text(translate(name)), key, lang,
                    isOptFixed ? null : setLang);
              }).toList(),
        ),
      );
    }, backDismiss: true, clickMaskDismiss: true);
  } catch (e) {
    //
  }
}

void showThemeSettings(OverlayDialogManager dialogManager) async {
  var themeMode = MyTheme.getThemeModePreference();

  dialogManager.show((setState, close, context) {
    setTheme(v) {
      if (themeMode != v) {
        setState(() {
          themeMode = v;
        });
        MyTheme.changeDarkMode(themeMode);
        Future.delayed(Duration(milliseconds: 200), close);
      }
    }

    final isOptFixed = isOptionFixed(kCommConfKeyTheme);
    return CustomAlertDialog(
      content: Column(children: [
        getRadio(Text(translate('Light')), ThemeMode.light, themeMode,
            isOptFixed ? null : setTheme),
        getRadio(Text(translate('Dark')), ThemeMode.dark, themeMode,
            isOptFixed ? null : setTheme),
        getRadio(Text(translate('Follow System')), ThemeMode.system, themeMode,
            isOptFixed ? null : setTheme)
      ]),
    );
  }, backDismiss: true, clickMaskDismiss: true);
}

void showAbout(OverlayDialogManager dialogManager) {
  dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text(translate('About RustDesk')),
      content: Wrap(direction: Axis.vertical, spacing: 12, children: [
        Text('Version: $version'),
        InkWell(
            onTap: () async {
              await launchUrl(Uri.parse(url));
            },
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(_portalDisplayHost,
                  style: TextStyle(
                    decoration: TextDecoration.underline,
                  )),
            )),
      ]),
      actions: [],
    );
  }, clickMaskDismiss: true, backDismiss: true);
}

/// Keep the existing conditional settings and callbacks as the single source of
/// truth. The Android list groups high-frequency tasks above advanced switches.
class _ClientSettings extends StatelessWidget {
  final List<AbstractSettingsSection> sections;
  const _ClientSettings({required this.sections});

  @override
  Widget build(BuildContext context) {
    if (!isAndroid) return SettingsList(sections: sections);
    final p = ClientPalette.of(context);
    const order = [
      'network',
      'security',
      'display',
      'interface',
      'codec',
      'two-factor',
      'recording',
      'extra',
      'about'
    ];
    const icons = <String, IconData>{
      'network': Icons.lan_outlined,
      'security': Icons.shield_outlined,
      'display': Icons.desktop_windows_outlined,
      'interface': Icons.palette_outlined,
      'two-factor': Icons.phonelink_lock_outlined,
      'codec': Icons.memory_outlined,
      'extra': Icons.tune_rounded,
      'about': Icons.info_outline_rounded,
      'recording': Icons.video_settings_outlined,
    };
    final groups = sections.whereType<SettingsSection>().toList();
    String name(SettingsSection section) => section.key is ValueKey<String>
        ? (section.key as ValueKey<String>).value
        : '';
    if (groups.every((s) => order.contains(name(s)))) {
      groups.sort(
          (a, b) => order.indexOf(name(a)).compareTo(order.indexOf(name(b))));
    }

    Widget tile(AbstractSettingsTile item) {
      if (item is! SettingsTile) return item;
      final toggled = item.initialValue;
      final enabled =
          item.enabled && (toggled == null || item.onToggle != null);
      return InkWell(
        onTap: !enabled
            ? null
            : toggled != null
                ? () => item.onToggle?.call(!toggled)
                : item.onPressed == null
                    ? null
                    : () => item.onPressed!(context),
        child: Container(
          constraints: const BoxConstraints(minHeight: 62),
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 18),
          child: Row(children: [
            if (item.leading != null) ...[
              IconTheme(
                  data: IconThemeData(size: 20, color: p.label),
                  child: item.leading!),
              const SizedBox(width: 16),
            ],
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                  DefaultTextStyle(
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: enabled ? p.title : p.muted),
                      child: item.title),
                  if (item.description != null || item.value != null)
                    Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: DefaultTextStyle(
                            style: TextStyle(fontSize: 13, color: p.muted),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (item.description != null)
                                    item.description!,
                                  if (item.value != null) item.value!
                                ]))),
                ])),
            if (item.trailing != null)
              IconTheme(
                  data: IconThemeData(size: 17, color: p.muted),
                  child: item.trailing!),
            if (toggled != null)
              Switch(
                  value: toggled,
                  activeColor: item.activeSwitchColor ?? p.brand,
                  onChanged: !enabled ? null : (v) => item.onToggle!.call(v))
            else if (item.onPressed != null && item.trailing == null)
              Icon(Icons.chevron_right_rounded, size: 20, color: p.muted),
          ]),
        ),
      );
    }

    List<Widget> rows(List<AbstractSettingsTile> list) => [
          for (int i = 0; i < list.length; i++) ...[
            if (i > 0)
              Divider(
                  height: 1,
                  color: p.border,
                  indent: list[i] is SettingsTile &&
                          (list[i] as SettingsTile).leading != null
                      ? 54
                      : 18,
                  endIndent: 18),
            tile(list[i]),
          ],
        ];
    Widget heading(Widget label) => Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 2),
          child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: DefaultTextStyle(
                  style: TextStyle(
                      color: p.muted,
                      fontSize: 13,
                      fontWeight: FontWeight.w600),
                  child: label)),
        );
    Widget expand(String key, Widget title, List<AbstractSettingsTile> tiles) =>
        ExpansionTile(
            key: PageStorageKey('mobile-$key'),
            title: title,
            textColor: p.primaryFg,
            collapsedTextColor: p.title,
            iconColor: p.primaryFg,
            collapsedIconColor: p.muted,
            tilePadding: const EdgeInsets.symmetric(horizontal: 18),
            leading: Icon(icons[key] ?? Icons.tune_rounded, size: 20),
            shape: const Border(),
            collapsedShape: const Border(),
            children: rows(tiles));
    List<Widget> group(SettingsSection section) {
      final key = name(section);
      final data = section.tiles;
      if (data.isEmpty) return [];
      final title = section.title;
      if (key == 'network') {
        final firstSwitch =
            data.indexWhere((e) => e is SettingsTile && e.initialValue != null);
        return [
          if (title != null) heading(title),
          ...rows(firstSwitch == -1 ? data : data.sublist(0, firstSwitch)),
          if (firstSwitch >= 0)
            expand('network', Text(translate('Advanced network settings')),
                data.sublist(firstSwitch)),
        ];
      }
      if (key == 'display') return rows(data);
      if (title != null &&
          const ['security', 'two-factor', 'extra', 'recording', 'about']
              .contains(key)) {
        return [expand(key, title, data)];
      }
      return [if (title != null) heading(title), ...rows(data)];
    }

    return Material(
        color: p.surface,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            for (final section in sections.whereType<CustomSettingsSection>())
              section.child,
            for (final section in groups)
              if (section.tiles.isNotEmpty) ...[
                if (name(section) != 'display')
                  Divider(height: 10, thickness: 8, color: p.subtleSurface),
                ...group(section),
              ],
          ],
        ));
  }
}

class _AccountSection extends StatelessWidget {
  const _AccountSection({required this.allowScan, required this.showServer});

  final bool allowScan;
  final bool showServer;

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final user = gFFI.userModel;
    return Material(
      color: p.surface,
      child: Obx(() {
        final signedIn = user.isLogin;
        final name = signedIn
            ? user.accountLabelWithHandle
            : translate('Sign in to your account');
        final avatar = signedIn
            ? buildAvatarWidget(
                avatar: bind.mainResolveAvatarUrl(avatar: user.avatar.value),
                size: 48,
                borderRadius: 24,
                fallback: _initial(p, name))
            : null;
        return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                onTap: () => signedIn ? logOutConfirmDialog() : loginDialog(),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 16, 14),
                  child: Row(children: [
                    avatar ?? _initial(p, signedIn ? name : ''),
                    const SizedBox(width: 13),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Wrap(
                              spacing: 7,
                              runSpacing: 3,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        color: p.title,
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600)),
                                if (signedIn)
                                  Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.circle,
                                            size: 7, color: p.successFg),
                                        const SizedBox(width: 4),
                                        Flexible(
                                            child: Text(translate('Signed in'),
                                                style: TextStyle(
                                                    color: p.successFg,
                                                    fontSize: 12))),
                                      ]),
                              ]),
                          if (signedIn && showServer)
                            FutureBuilder<String>(
                                future: bind.mainGetApiServer(),
                                builder: (context, snapshot) {
                                  final url = Uri.tryParse(snapshot.data ?? '');
                                  if (url == null ||
                                      !url.hasAuthority ||
                                      (url.scheme != 'http' &&
                                          url.scheme != 'https')) {
                                    return const SizedBox.shrink();
                                  }
                                  return Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Text(url.origin,
                                          textDirection: TextDirection.ltr,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                              color: p.muted,
                                              fontSize: 12,
                                              fontFamily: 'monospace')));
                                }),
                          if (!signedIn && allowScan)
                            Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                    translate('Sign in on your phone first'),
                                    style: TextStyle(
                                        color: p.muted, fontSize: 13))),
                        ])),
                    const SizedBox(width: 6),
                    if (signedIn)
                      Tooltip(
                          message: translate('Logout'),
                          child: Icon(Icons.logout_rounded,
                              color: p.muted, size: 20))
                    else
                      Icon(Icons.chevron_right_rounded, color: p.muted),
                  ]),
                ),
              ),
              if (allowScan)
                Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                    child: Material(
                      color: p.primaryBg,
                      clipBehavior: Clip.antiAlias,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(color: p.primaryBorder)),
                      child: InkWell(
                        onTap: () {
                          if (user.isLogin) {
                            openScanner(context);
                          } else {
                            loginDialog();
                          }
                        },
                        child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 13),
                            child: Row(children: [
                              Container(
                                  width: 38,
                                  height: 38,
                                  decoration: BoxDecoration(
                                      color: ClientPalette.accent,
                                      borderRadius: BorderRadius.circular(11)),
                                  child: const Icon(Icons.qr_code_scanner,
                                      color: Colors.white, size: 22)),
                              const SizedBox(width: 12),
                              Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                    Text(
                                        translate(
                                            'Scan to sign in on a computer'),
                                        style: TextStyle(
                                            fontSize: 15,
                                            color: p.title,
                                            fontWeight: FontWeight.w600)),
                                    const SizedBox(height: 3),
                                    Text(
                                        translate(signedIn
                                            ? 'Scan the QR code on your computer'
                                            : 'Sign in on your phone and scan again'),
                                        style: TextStyle(
                                            fontSize: 12,
                                            height: 1.45,
                                            color: p.label)),
                                  ])),
                              Icon(Icons.chevron_right_rounded,
                                  size: 19, color: p.primaryFg),
                            ])),
                      ),
                    )),
            ]);
      }),
    );
  }

  Widget _initial(ClientPalette p, String name) {
    final empty = name.trim().isEmpty;
    return CircleAvatar(
        radius: 24,
        backgroundColor: empty ? p.recessedSurface : ClientPalette.accent,
        child: empty
            ? Icon(Icons.person_outline, color: p.label)
            : Text(name.trim().characters.first.toUpperCase(),
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: 18)));
  }
}

class ScanButton extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: const Icon(Icons.qr_code_scanner),
      color: isAndroid ? ClientPalette.of(context).primaryFg : null,
      tooltip: translate('Scan QR code'),
      onPressed: () => openScanner(context),
    );
  }
}

class _DisplayPage extends StatefulWidget {
  const _DisplayPage();

  @override
  State<_DisplayPage> createState() => __DisplayPageState();
}

class __DisplayPageState extends State<_DisplayPage> {
  @override
  Widget build(BuildContext context) {
    final Map codecsJson = jsonDecode(bind.mainSupportedHwdecodings());
    final h264 = codecsJson['h264'] ?? false;
    final h265 = codecsJson['h265'] ?? false;
    var codecList = [
      _RadioEntry('Auto', 'auto'),
      _RadioEntry('VP8', 'vp8'),
      _RadioEntry('VP9', 'vp9'),
      _RadioEntry('AV1', 'av1'),
      if (h264) _RadioEntry('H264', 'h264'),
      if (h265) _RadioEntry('H265', 'h265')
    ];
    RxBool showCustomImageQuality = false.obs;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
            onPressed: () => Navigator.pop(context),
            icon: Icon(Icons.arrow_back_ios)),
        title: Text(translate('Display Settings')),
        centerTitle: true,
      ),
      body: _ClientSettings(sections: [
        SettingsSection(
          tiles: [
            _getPopupDialogRadioEntry(
              title: 'Default View Style',
              list: [
                _RadioEntry('Scale original', kRemoteViewStyleOriginal),
                _RadioEntry('Scale adaptive', kRemoteViewStyleAdaptive)
              ],
              getter: () =>
                  bind.mainGetUserDefaultOption(key: kOptionViewStyle),
              asyncSetter: isOptionFixed(kOptionViewStyle)
                  ? null
                  : (value) async {
                      await bind.mainSetUserDefaultOption(
                          key: kOptionViewStyle, value: value);
                    },
            ),
            _getPopupDialogRadioEntry(
              title: 'Default Image Quality',
              list: [
                _RadioEntry('Good image quality', kRemoteImageQualityBest),
                _RadioEntry('Balanced', kRemoteImageQualityBalanced),
                _RadioEntry('Optimize reaction time', kRemoteImageQualityLow),
                _RadioEntry('Custom', kRemoteImageQualityCustom),
              ],
              getter: () {
                final v =
                    bind.mainGetUserDefaultOption(key: kOptionImageQuality);
                showCustomImageQuality.value = v == kRemoteImageQualityCustom;
                return v;
              },
              asyncSetter: isOptionFixed(kOptionImageQuality)
                  ? null
                  : (value) async {
                      await bind.mainSetUserDefaultOption(
                          key: kOptionImageQuality, value: value);
                      showCustomImageQuality.value =
                          value == kRemoteImageQualityCustom;
                    },
              tail: customImageQualitySetting(),
              showTail: showCustomImageQuality,
              notCloseValue: kRemoteImageQualityCustom,
            ),
            _getPopupDialogRadioEntry(
              title: 'Default Codec',
              list: codecList,
              getter: () =>
                  bind.mainGetUserDefaultOption(key: kOptionCodecPreference),
              asyncSetter: isOptionFixed(kOptionCodecPreference)
                  ? null
                  : (value) async {
                      await bind.mainSetUserDefaultOption(
                          key: kOptionCodecPreference, value: value);
                    },
            ),
          ],
        ),
        SettingsSection(
          title: Text(translate('Other Default Options')),
          tiles:
              otherDefaultSettings().map((e) => otherRow(e.$1, e.$2)).toList(),
        ),
      ]),
    );
  }

  SettingsTile otherRow(String label, String key) {
    final value = getOtherDefaultSettingOption(key) == 'Y';
    final isOptFixed = isOtherDefaultSettingReadOnly(key);
    return SettingsTile.switchTile(
      initialValue: value,
      title: Text(translate(label)),
      onToggle: isOptFixed
          ? null
          : (b) async {
              await setOtherDefaultSettingOption(
                key,
                b ? 'Y' : defaultOptionNo,
              );
              if (mounted) setState(() {});
            },
    );
  }
}

class _ManageTrustedDevices extends StatefulWidget {
  const _ManageTrustedDevices();

  @override
  State<_ManageTrustedDevices> createState() => __ManageTrustedDevicesState();
}

class __ManageTrustedDevicesState extends State<_ManageTrustedDevices> {
  RxList<TrustedDevice> trustedDevices = RxList.empty(growable: true);
  RxList<Uint8List> selectedDevices = RxList.empty();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(translate('Manage trusted devices')),
        centerTitle: true,
        actions: [
          Obx(() => IconButton(
              icon: Icon(Icons.delete, color: Colors.white),
              onPressed: selectedDevices.isEmpty
                  ? null
                  : () {
                      confrimDeleteTrustedDevicesDialog(
                          trustedDevices, selectedDevices);
                    }))
        ],
      ),
      body: FutureBuilder(
          future: TrustedDevice.get(),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(child: Text('Error: ${snapshot.error}'));
            }
            final devices = snapshot.data as List<TrustedDevice>;
            trustedDevices = devices.obs;
            return trustedDevicesTable(trustedDevices, selectedDevices);
          }),
    );
  }
}

class _RadioEntry {
  final String label;
  final String value;
  _RadioEntry(this.label, this.value);
}

typedef _RadioEntryGetter = String Function();
typedef _RadioEntrySetter = Future<void> Function(String);

SettingsTile _getPopupDialogRadioEntry({
  required String title,
  required List<_RadioEntry> list,
  required _RadioEntryGetter getter,
  required _RadioEntrySetter? asyncSetter,
  Widget? tail,
  RxBool? showTail,
  String? notCloseValue,
}) {
  RxString groupValue = ''.obs;
  RxString valueText = ''.obs;

  init() {
    groupValue.value = getter();
    final e = list.firstWhereOrNull((e) => e.value == groupValue.value);
    if (e != null) {
      valueText.value = e.label;
    }
  }

  init();

  void showDialog() async {
    gFFI.dialogManager.show((setState, close, context) {
      final onChanged = asyncSetter == null
          ? null
          : (String? value) async {
              if (value == null) return;
              await asyncSetter(value);
              init();
              if (value != notCloseValue) {
                close();
              }
            };

      return CustomAlertDialog(
          content: Obx(
        () => Column(children: [
          ...list
              .map((e) => getRadio(Text(translate(e.label)), e.value,
                  groupValue.value, onChanged))
              .toList(),
          Offstage(
            offstage:
                !(tail != null && showTail != null && showTail.value == true),
            child: tail,
          ),
        ]),
      ));
    }, backDismiss: true, clickMaskDismiss: true);
  }

  return SettingsTile(
    title: Text(translate(title)),
    onPressed: asyncSetter == null ? null : (context) => showDialog(),
    value: Padding(
      padding: EdgeInsets.symmetric(vertical: 8),
      child: Obx(() => Text(translate(valueText.value))),
    ),
  );
}
