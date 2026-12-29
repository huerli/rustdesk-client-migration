import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/client_palette.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_home_page.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:window_manager/window_manager.dart';
// import 'package:flutter/services.dart';

import '../../common/shared_state.dart';

class DesktopTabPage extends StatefulWidget {
  const DesktopTabPage({Key? key}) : super(key: key);

  @override
  State<DesktopTabPage> createState() => _DesktopTabPageState();

  static void onAddSetting(
      {SettingsTabKey initialPage = SettingsTabKey.general}) {
    try {
      DesktopTabController tabController = Get.find<DesktopTabController>();
      final hasSettingsTab = tabController.state.value.tabs
          .any((tab) => tab.key == kTabLabelSettingPage);
      if (hasSettingsTab) {
        tabController.jumpToByKey(kTabLabelSettingPage);
      } else if (!bind.isDisableSettings()) {
        tabController.add(TabInfo(
            key: kTabLabelSettingPage,
            label: kTabLabelSettingPage,
            selectedIcon: Icons.settings_rounded,
            unselectedIcon: Icons.settings_outlined,
            closable: true,
            page: DesktopSettingPage(
              key: const ValueKey(kTabLabelSettingPage),
              initialTabkey: initialPage,
            )));
      }
    } catch (e) {
      debugPrintStack(label: '$e');
    }
  }
}

class _DesktopTabPageState extends State<DesktopTabPage> {
  final tabController = DesktopTabController(tabType: DesktopTabType.main);

  final _connectionFocus = FocusNode(debugLabel: 'Remote ID');

  void _newConnection() {
    final state = tabController.state.value;
    if (state.selected == 0) {
      _connectionFocus.requestFocus();
      return;
    }
    tabController.jumpTo(0, onShown: () {
      if (mounted && state.selected == 0) _connectionFocus.requestFocus();
    });
  }

  _DesktopTabPageState() {
    RemoteCountState.init();
    Get.put<DesktopTabController>(tabController);
    final tabState = tabController.state.value;
    tabState.tabs.add(TabInfo(
        key: kTabLabelHomePage,
        label: kTabLabelHomePage,
        selectedIcon: Icons.home_rounded,
        unselectedIcon: Icons.home_outlined,
        closable: false,
        page: DesktopHomePage(
          connectionFocus: _connectionFocus,
          key: const ValueKey(kTabLabelHomePage),
        )));
    tabState.scrollController.itemCount = tabState.tabs.length;
    tabState.selected = 0;
    if (bind.isIncomingOnly()) {
      tabController.onSelected = (key) {
        if (key == kTabLabelHomePage) {
          windowManager.setSize(getIncomingOnlyHomeSize());
          setResizable(false);
        } else {
          windowManager.setSize(getIncomingOnlySettingsSize());
          setResizable(true);
        }
      };
    }
  }

  @override
  void initState() {
    super.initState();
    // HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  /*
  bool _handleKeyEvent(KeyEvent event) {
    if (!mouseIn && event is KeyDownEvent) {
      print('key down: ${event.logicalKey}');
      shouldBeBlocked(_block, canBeBlocked);
    }
    return false; // allow it to propagate
  }
  */

  @override
  void dispose() {
    // HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    _connectionFocus.dispose();
    Get.delete<DesktopTabController>();

    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final tabWidget = Scaffold(
      backgroundColor: p.subtleSurface,
      body: DesktopTab(
        controller: tabController,
        afterTabs: bind.isIncomingOnly()
            ? null
            : ActionIcon(
                message: 'New Connection',
                icon: Icons.add_rounded,
                iconSize: 17,
                onTap: _newConnection,
                isClose: false,
              ),
        tail: bind.isDisableSettings() || bind.isIncomingOnly()
            ? null
            : Row(mainAxisSize: MainAxisSize.min, children: [
                ActionIcon(
                    message: 'Settings',
                    icon: Icons.settings_outlined,
                    iconSize: 16,
                    isClose: false,
                    onTap: DesktopTabPage.onAddSetting),
                VerticalDivider(
                    color: p.border, width: 12, indent: 6, endIndent: 6),
              ]),
      ),
    );
    return isMacOS || kUseCompatibleUiMode
        ? tabWidget
        : Obx(
            () => DragToResizeArea(
              resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
              enableResizeEdges: windowManagerEnableResizeEdges,
              child: tabWidget,
            ),
          );
  }
}
