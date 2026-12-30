import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/pages/server_page.dart';
import 'package:flutter_hbb/mobile/pages/settings_page.dart';
import 'package:flutter_hbb/web/settings_page.dart';
import 'package:get/get.dart';
import '../../common.dart';
import '../../common/widgets/chat_page.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/peers_view.dart';
import '../../models/chat_model.dart';
import '../../models/platform_model.dart';
import '../../models/state_model.dart';
import '../models/android_update.dart';
import 'connection_page.dart';

abstract class PageShape extends Widget {
  final String title = "";
  final Widget icon = Icon(null);
  final List<Widget> appBarActions = [];
}

class HomePage extends StatefulWidget {
  static final homeKey = GlobalKey<HomePageState>();

  HomePage() : super(key: homeKey);

  @override
  HomePageState createState() => HomePageState();
}

class HomePageState extends State<HomePage> {
  var _selectedIndex = 0;
  int get selectedIndex => _selectedIndex;
  final List<PageShape> _pages = [];
  int _chatPageTabIndex = -1;
  bool _searchPeers = false;
  bool _chatDetail = false;
  bool _chatSearch = false;
  String _filter = '';
  bool get isChatConversationVisible => isChatPageCurrentTab && _chatDetail;

  void openConversation(MessageKey key) {
    if (_chatPageTabIndex < 0 || !mounted) return;
    gFFI.chatModel.hideChatIconOverlay();
    gFFI.chatModel.hideChatWindowOverlay();
    gFFI.chatModel.changeCurrentKey(key);
    setState(() {
      _chatSearch = false;
      _filter = '';
      _chatDetail = true;
      _selectedIndex = _chatPageTabIndex;
    });
  }

  void _leaveConversation() {
    FocusScope.of(context).unfocus();
    _chatDetail = false;
    _chatSearch = false;
    _filter = '';
  }

  void _closeSearch() {
    _searchPeers = false;
    peerSearchTextController.clear();
    peerSearchText.value = '';
  }

  Widget _search(ClientPalette p) => TextField(
        controller: peerSearchTextController,
        onChanged: (text) => peerSearchText.value = text,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.search,
        style: TextStyle(color: p.title, fontSize: 15),
        decoration: InputDecoration(
          prefixIcon: Icon(Icons.search_rounded, color: p.muted, size: 20),
          hintText: translate('Search devices...'),
          isDense: true,
          filled: true,
          fillColor: p.subtleSurface,
          contentPadding: const EdgeInsets.symmetric(vertical: 11),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide.none,
          ),
        ),
      );

  Widget _navIcon(PageShape page, ClientPalette p, {bool active = false}) {
    Widget icon = page.icon;
    if (page is SettingsPage && !bind.isCustomClient()) {
      icon = AnimatedBuilder(
        animation: androidUpdate,
        builder: (context, _) => Badge(
          isLabelVisible: androidUpdate.showBadge,
          backgroundColor: p.dangerSolid,
          child: page.icon,
        ),
      );
    }
    if (page is ServerPage) {
      icon = AnimatedBuilder(
        animation: gFFI.serverModel,
        builder: (context, _) => Stack(clipBehavior: Clip.none, children: [
          page.icon,
          if (gFFI.serverModel.isStart)
            PositionedDirectional(
                end: -5,
                top: -1,
                child: Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: p.successFg,
                    border: Border.all(color: p.surface, width: 1.5),
                  ),
                )),
        ]),
      );
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 3),
      alignment: Alignment.center,
      width: 52,
      height: 28,
      decoration: BoxDecoration(
        color: active ? p.primaryBg : null,
        borderRadius: BorderRadius.circular(16),
      ),
      child: icon,
    );
  }

  bool get isChatPageCurrentTab => isAndroid
      ? _selectedIndex == _chatPageTabIndex
      : false; // change this when ios have chat page

  void refreshPages() {
    setState(() {
      initPages();
    });
  }

  @override
  void initState() {
    super.initState();
    initPages();
  }

  void initPages() {
    _pages.clear();
    _chatPageTabIndex = -1;
    if (!bind.isIncomingOnly()) {
      _pages.add(ConnectionPage(
        appBarActions: [],
      ));
    }
    if (isAndroid && !bind.isOutgoingOnly()) {
      _chatPageTabIndex = _pages.length;
      _pages.addAll([ChatPage(type: ChatPageType.mobileMain), ServerPage()]);
    }
    _pages.add(SettingsPage());
    if (_selectedIndex >= _pages.length) _selectedIndex = 0;
    if (!isChatPageCurrentTab) {
      _chatDetail = false;
      _chatSearch = false;
      _filter = '';
    }
    if (_searchPeers && _pages[_selectedIndex] is! ConnectionPage) {
      _closeSearch();
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _pages[_selectedIndex];
    final connection = isAndroid && page is ConnectionPage;
    final inbox = isChatPageCurrentTab && !_chatDetail;
    final searching = connection && _searchPeers;
    final p = ClientPalette.of(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    // A landscape IME can leave less than one row below the app bar.
    final compactHeader = ((connection && !searching) ||
            isChatConversationVisible) &&
        keyboard > 0 &&
        MediaQuery.sizeOf(context).height -
                keyboard -
                MediaQuery.viewPaddingOf(context).top <
            kToolbarHeight + 88;
    return PopScope(
        canPop: _selectedIndex == 0 &&
            !searching &&
            !(isChatPageCurrentTab && (_chatDetail || _chatSearch)),
        onPopInvokedWithResult: (popped, _) {
          if (!popped &&
              mounted &&
              isChatPageCurrentTab &&
              (_chatDetail || _chatSearch)) {
            setState(_leaveConversation);
          } else if (!popped && mounted && searching) {
            setState(_closeSearch);
          } else if (!popped && mounted && _selectedIndex != 0) {
            setState(() => _selectedIndex = 0);
          }
        },
        child: Scaffold(
          appBar: AppBar(
            toolbarHeight: compactHeader ? 0 : null,
            centerTitle: !isAndroid,
            backgroundColor: isAndroid ? p.surface : null,
            surfaceTintColor: isAndroid ? Colors.transparent : null,
            foregroundColor: isAndroid ? p.title : null,
            elevation: 0,
            leading: isChatConversationVisible && !compactHeader
                ? BackButton(onPressed: () => setState(_leaveConversation))
                : null,
            title: compactHeader
                ? null
                : searching
                    ? _search(p)
                    : inbox && _chatSearch
                        ? TextField(
                            autofocus: true,
                            onChanged: (v) => setState(() => _filter = v),
                            decoration: InputDecoration(
                                hintText: translate('Search conversations'),
                                border: InputBorder.none))
                        : appTitle(),
            actions: [
              if (connection && !compactHeader) ...[
                IconButton(
                  tooltip: translate(searching ? 'Close' : 'Search'),
                  onPressed: () => setState(() {
                    if (searching) {
                      _closeSearch();
                    } else {
                      _searchPeers = true;
                    }
                  }),
                  icon: Icon(
                      searching ? Icons.close_rounded : Icons.search_rounded),
                ),
                if (!searching && !bind.isDisableSettings()) ScanButton(),
              ],
              if (inbox) ...[
                if (!_chatSearch)
                  Obx(() => TextButton(
                      onPressed: gFFI.chatModel.mobileUnreadSum.value == 0
                          ? null
                          : () {
                              for (final client in gFFI.serverModel.clients) {
                                client.unreadChatMessageCount.value = 0;
                              }
                              gFFI.chatModel.mobileUpdateUnreadSum();
                            },
                      child: Text(translate('Mark all as read')))),
                IconButton(
                    tooltip: translate(_chatSearch ? 'Close' : 'Search'),
                    onPressed: () => setState(() {
                          _chatSearch = !_chatSearch;
                          _filter = '';
                        }),
                    icon: Icon(_chatSearch
                        ? Icons.close_rounded
                        : Icons.search_rounded)),
              ] else if (!compactHeader)
                ...page.appBarActions,
            ],
          ),
          bottomNavigationBar: BottomNavigationBar(
            key: navigationBarKey,
            items: _pages
                .map((item) => BottomNavigationBarItem(
                    icon: isAndroid ? _navIcon(item, p) : item.icon,
                    activeIcon:
                        isAndroid ? _navIcon(item, p, active: true) : null,
                    label: item.title))
                .toList(),
            currentIndex: _selectedIndex,
            type: BottomNavigationBarType.fixed,
            elevation: isAndroid ? 0 : null,
            backgroundColor: isAndroid ? p.surface : null,
            selectedFontSize: isAndroid ? 11 : 14,
            unselectedFontSize: isAndroid ? 11 : 12,
            iconSize: isAndroid ? 22 : 24,
            selectedItemColor: isAndroid ? p.primaryFg : MyTheme.accent,
            unselectedItemColor: isAndroid ? p.muted : MyTheme.darkGray,
            onTap: (index) => setState(() {
              // close chat overlay when go chat page
              if (_selectedIndex != index) {
                if (_searchPeers) _closeSearch();
                if (isChatPageCurrentTab) _leaveConversation();
                _selectedIndex = index;
                if (isChatPageCurrentTab) {
                  gFFI.chatModel.hideChatIconOverlay();
                  gFFI.chatModel.hideChatWindowOverlay();
                }
              }
            }),
          ),
          body: inbox
              ? MobileConversationList(
                  filter: _filter, onOpen: openConversation)
              : searching
                  ? ConnectionPage(
                      appBarActions: page.appBarActions, searchOnly: true)
                  : page,
        ));
  }

  Widget appTitle() {
    final currentUser = gFFI.chatModel.currentUser;
    final currentKey = gFFI.chatModel.currentKey;
    if (isChatConversationVisible &&
        currentUser != null &&
        currentKey.peerId.isNotEmpty) {
      final connected = gFFI.serverModel.clients
          .any((e) => e.id == currentKey.connId && !e.disconnected);
      final peer = "${currentUser.firstName}   ${currentUser.id}";
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Tooltip(
            message: currentKey.isOut
                ? translate('Outgoing connection')
                : translate('Incoming connection'),
            child: Icon(
              currentKey.isOut
                  ? Icons.call_made_rounded
                  : Icons.call_received_rounded,
            ),
          ),
          Expanded(
            child: Center(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Tooltip(
                      message: peer,
                      child: Text(peer,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  if (connected)
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color.fromARGB(255, 133, 246, 199)),
                    ).marginSymmetric(horizontal: 2),
                ],
              ),
            ),
          ),
        ],
      );
    }
    return Text(
        isAndroid ? _pages[_selectedIndex].title : bind.mainGetAppNameSync(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis);
  }
}

class WebHomePage extends StatelessWidget {
  final connectionPage =
      ConnectionPage(appBarActions: <Widget>[const WebSettingsPage()]);

  @override
  Widget build(BuildContext context) {
    stateGlobal.isInMainPage = true;
    handleUnilink(context);
    return Scaffold(
      // backgroundColor: MyTheme.grayBg,
      appBar: AppBar(
        centerTitle: true,
        title: Text("${bind.mainGetAppNameSync()} (Preview)"),
        actions: connectionPage.appBarActions,
      ),
      body: connectionPage,
    );
  }

  handleUnilink(BuildContext context) {
    if (webInitialLink.isEmpty) {
      return;
    }
    final link = webInitialLink;
    webInitialLink = '';
    final splitter = ["/#/", "/#", "#/", "#"];
    var fakelink = '';
    for (var s in splitter) {
      if (link.contains(s)) {
        var list = link.split(s);
        if (list.length < 2 || list[1].isEmpty) {
          return;
        }
        list.removeAt(0);
        fakelink = "rustdesk://${list.join(s)}";
        break;
      }
    }
    if (fakelink.isEmpty) {
      return;
    }
    final uri = Uri.tryParse(fakelink);
    if (uri == null) {
      return;
    }
    final args = urlLinkToCmdArgs(uri);
    if (args == null || args.isEmpty) {
      return;
    }
    bool isFileTransfer = false;
    bool isViewCamera = false;
    bool isTerminal = false;
    String? id;
    String? password;
    var loginMethod = '';
    for (int i = 0; i < args.length; i++) {
      switch (args[i]) {
        case '--connect':
        case '--play':
          id = args[i + 1];
          i++;
          break;
        case '--file-transfer':
          isFileTransfer = true;
          id = args[i + 1];
          i++;
          break;
        case '--view-camera':
          isViewCamera = true;
          id = args[i + 1];
          i++;
          break;
        case '--terminal':
          isTerminal = true;
          id = args[i + 1];
          i++;
          break;
        case '--terminal-admin':
          setEnvTerminalAdmin();
          isTerminal = true;
          id = args[i + 1];
          i++;
          break;
        case '--password':
          password = args[i + 1];
          i++;
          break;
        case '--request-approval':
          loginMethod = 'request-approval';
          break;
        default:
          break;
      }
    }
    if (id != null) {
      connect(context, id,
          isFileTransfer: isFileTransfer,
          isViewCamera: isViewCamera,
          isTerminal: isTerminal,
          loginMethod: loginMethod,
          password: password);
    }
  }
}
