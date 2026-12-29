import 'dart:async';

import 'package:auto_size_text_field/auto_size_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/widgets/connection_page_title.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_hbb/models/peer_model.dart';

import '../../common.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/peer_tab_page.dart';
import '../../common/widgets/autocomplete.dart';
import '../../consts.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import 'home_page.dart';

/// Connection page for connecting to a remote peer.
class ConnectionPage extends StatefulWidget implements PageShape {
  ConnectionPage(
      {Key? key, required this.appBarActions, this.searchOnly = false})
      : super(key: key);
  final bool searchOnly;

  @override
  final icon = const Icon(Icons.desktop_windows_outlined);

  @override
  final title = translate("Connection");

  @override
  final List<Widget> appBarActions;

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

/// State for the connection page.
class _ConnectionPageState extends State<ConnectionPage> {
  /// Controller for the id input bar.
  final _idController = IDTextEditingController();
  final RxBool _idEmpty = true.obs;

  final FocusNode _idFocusNode = FocusNode();
  final TextEditingController _idEditingController = TextEditingController();

  final AllPeersLoader _allPeersLoader = AllPeersLoader();

  StreamSubscription? _uniLinksSubscription;

  // https://github.com/flutter/flutter/issues/157244
  Iterable<Peer> _autocompleteOpts = [];

  _ConnectionPageState() {
    if (!isWeb) _uniLinksSubscription = listenUniLinks();
    _idController.addListener(() {
      _idEmpty.value =
          isAndroid ? _idController.id.isEmpty : _idController.text.isEmpty;
    });
    Get.put<IDTextEditingController>(_idController);
  }

  @override
  void initState() {
    super.initState();
    _allPeersLoader.init(setState);
    _idFocusNode.addListener(onFocusChanged);
    if (_idController.text.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final lastRemoteId = await bind.mainGetLastRemoteId();
        if (!mounted ||
            _idController.text.isNotEmpty ||
            _idFocusNode.hasFocus) {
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
  }

  @override
  Widget build(BuildContext context) {
    Provider.of<FfiModel>(context);
    return LayoutBuilder(builder: (context, bounds) {
      final shortEditor = isAndroid &&
          !widget.searchOnly &&
          bounds.maxHeight < 140 &&
          View.of(context).viewInsets.bottom > 0;
      return CustomScrollView(
        slivers: [
          SliverList(
              delegate: SliverChildListDelegate([
            if (!widget.searchOnly && !bind.isCustomClient() && !isIOS)
              Offstage(
                offstage: shortEditor,
                child: Obx(() => _buildUpdateUI(stateGlobal.updateUrl.value)),
              ),
            if (!widget.searchOnly) _buildRemoteIDTextField(bounds.maxHeight),
          ])),
          if (isAndroid)
            // Hiding only the tabs leaves a scrollable sliver. The selection
            // handles can then push the ID label behind the status bar.
            SliverOffstage(
              offstage: shortEditor,
              sliver: SliverFillRemaining(
                child: LayoutBuilder(
                  builder: (context, space) => Offstage(
                    offstage: space.maxHeight < 48,
                    child: PeerTabPage(),
                  ),
                ),
              ),
            )
          else
            SliverFillRemaining(child: PeerTabPage()),
        ],
      );
    }).marginOnly(
        top: 2, left: isAndroid ? 16 : 10, right: isAndroid ? 16 : 10);
  }

  /// Callback for the connect button.
  /// Connects to the selected peer.
  void onConnect([_ConnectMode? mode]) {
    var id = _idController.id;
    if (isAndroid && id.isEmpty) {
      _idFocusNode.requestFocus();
      return;
    }
    // Otherwise Android restores the editor and keyboard on session exit.
    if (isAndroid) _idFocusNode.unfocus();
    connect(context, id,
        isFileTransfer: mode == _ConnectMode.file,
        isViewCamera: mode == _ConnectMode.camera,
        isTerminal: mode == _ConnectMode.terminal);
  }

  Future<void> _chooseMode() async {
    if (_idController.id.isEmpty) {
      _idFocusNode.requestFocus();
      return;
    }
    _idFocusNode.unfocus();
    final mode = await showModalBottomSheet<_ConnectMode>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) {
        final p = ClientPalette.of(context);
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 12),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ListTile(
                title: Text(_idController.text,
                    style:
                        TextStyle(color: p.title, fontWeight: FontWeight.w700)),
                trailing: IconButton(
                  tooltip: translate('Close'),
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(context),
                ),
              ),
              const Divider(),
              for (final choice in _ConnectMode.values)
                if (choice.enabled)
                  ListTile(
                    leading: Icon(choice.icon, color: p.primaryFg),
                    title: Text(translate(choice.label)),
                    trailing: Icon(Icons.chevron_right, color: p.muted),
                    onTap: () => Navigator.pop(context, choice),
                  ),
            ]),
          ),
        );
      },
    );
    if (mounted && mode != null && mode.enabled) onConnect(mode);
  }

  Widget _moreButton(ClientPalette p, {bool compact = false}) {
    return Obx(() {
      final action = _idEmpty.value ? null : _chooseMode;
      if (compact) {
        return IconButton(
            tooltip: translate('More'),
            icon: const Icon(Icons.more_horiz),
            onPressed: action);
      }
      return OutlinedButton(
        onPressed: action,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(64, 48),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          backgroundColor: p.surface,
          foregroundColor: p.title,
          side: BorderSide(color: p.strongBorder),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
              child: Text(translate('More'),
                  maxLines: 1, overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 4),
          const Icon(Icons.expand_more, size: 18),
        ]),
      );
    });
  }

  Future<void> _pasteRemoteId() async {
    ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } on PlatformException {
      if (mounted) showToast(translate('Retry'));
      return;
    }
    if (!mounted || _idController.id.isNotEmpty) return;
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      showToast('${translate("Paste")} · ${translate("Empty")}');
      return;
    }
    _idController.id = text;
    _idEditingController.value = TextEditingValue(
      text: _idController.text,
      selection: TextSelection.collapsed(offset: _idController.text.length),
    );
  }

  void onFocusChanged() {
    if (isAndroid && mounted) setState(() {});
    _idEmpty.value = isAndroid
        ? trimID(_idEditingController.text).isEmpty
        : _idEditingController.text.isEmpty;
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

  /// UI for software update.
  /// If _updateUrl] is not empty, shows a button to update the software.
  Widget _buildUpdateUI(String updateUrl) {
    return updateUrl.isEmpty
        ? const SizedBox(height: 0)
        : InkWell(
            onTap: () async {
              final url = 'https://rustdesk.com/download';
              // https://pub.dev/packages/url_launcher#configuration
              // https://developer.android.com/training/package-visibility/use-cases#open-urls-custom-tabs
              //
              // `await launchUrl(Uri.parse(url))` can also run if skip
              // 1. The following check
              // 2. `<action android:name="android.support.customtabs.action.CustomTabsService" />` in AndroidManifest.xml
              //
              // But it is better to add the check.
              await launchUrl(Uri.parse(url));
            },
            child: Container(
                alignment: AlignmentDirectional.center,
                width: double.infinity,
                color: Colors.pinkAccent,
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(translate('Download new version'),
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold))));
  }

  /// UI for the remote ID TextField.
  /// Search for a peer and connect to it if the id exists.
  Widget _buildRemoteIDTextField(double availableHeight) {
    const connectHeight = 48.0;
    final p = ClientPalette.of(context);
    final fieldHeight = isAndroid ? 58.0 : 84.0;
    final narrow = MediaQuery.sizeOf(context).width < 350;
    final pasteIcon = narrow || MediaQuery.textScalerOf(context).scale(14) > 19;
    // Keep the action beside the field when vertical space is scarce.
    final wideButton = isAndroid &&
        availableHeight >= fieldHeight + connectHeight + 8 &&
        MediaQuery.orientationOf(context) == Orientation.portrait &&
        MediaQuery.sizeOf(context).height >= 460;
    final w = SizedBox(
      height: fieldHeight,
      child: Padding(
        padding: isAndroid
            ? const EdgeInsets.only(bottom: 8)
            : const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
        child: Ink(
          decoration: BoxDecoration(
            color: isAndroid ? p.subtleSurface : Theme.of(context).cardColor,
            border: isAndroid
                ? Border.all(
                    color: _idFocusNode.hasFocus ? p.primaryFg : p.strongBorder)
                : null,
            borderRadius: BorderRadius.circular(isAndroid ? 10 : 13),
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Container(
                  padding: EdgeInsetsDirectional.only(
                      start: 16, end: isAndroid ? 2 : 16),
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
                                peer.username
                                    .toLowerCase()
                                    .contains(textToFind) ||
                                peer.hostname
                                    .toLowerCase()
                                    .contains(textToFind) ||
                                peer.alias.toLowerCase().contains(textToFind))
                            .toList();
                        _allPeersLoader.queryOnlines(_autocompleteOpts);
                      }
                      return _autocompleteOpts;
                    },
                    focusNode: _idFocusNode,
                    textEditingController: _idEditingController,
                    fieldViewBuilder: (BuildContext context,
                        TextEditingController fieldTextEditingController,
                        FocusNode fieldFocusNode,
                        VoidCallback onFieldSubmitted) {
                      updateTextAndPreserveSelection(
                          fieldTextEditingController, _idController.text);
                      return AutoSizeTextField(
                        controller: fieldTextEditingController,
                        focusNode: fieldFocusNode,
                        minFontSize: isAndroid ? 13 : 18,
                        autocorrect: false,
                        enableSuggestions: false,
                        keyboardType: TextInputType.visiblePassword,
                        textInputAction: isAndroid ? TextInputAction.go : null,
                        // keyboardType: TextInputType.number,
                        onChanged: (String text) {
                          _idController.id = text;
                        },
                        style: isAndroid
                            ? TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 19,
                                color: p.title,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              )
                            : const TextStyle(
                                fontFamily: 'WorkSans',
                                fontWeight: FontWeight.bold,
                                fontSize: 30,
                                color: MyTheme.idColor,
                              ),
                        decoration: isAndroid
                            ? InputDecoration(
                                hintText: translate('Enter Remote ID'),
                                hintStyle: TextStyle(
                                    color: p.muted,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w400),
                                border: InputBorder.none,
                                isDense: true,
                                contentPadding: EdgeInsets.zero,
                              )
                            : InputDecoration(
                                labelText: translate('Remote ID'),
                                border: InputBorder.none,
                                helperStyle: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                  color: MyTheme.darkGray,
                                ),
                                labelStyle: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 16,
                                  letterSpacing: 0.2,
                                  color: MyTheme.darkGray,
                                ),
                              ),
                        inputFormatters: [IDTextInputFormatter()],
                        onSubmitted: (_) {
                          onConnect();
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
                      if (isAndroid) {
                        final room = availableHeight -
                            fieldHeight -
                            (wideButton ? connectHeight + 8 : 0);
                        if (room < 48) return const SizedBox.shrink();
                        if (room < maxHeight) maxHeight = room;
                      }
                      // RawAutocomplete anchors the popup to the editor. Keep
                      // the wide Connect button and its padding tappable.
                      final optionWidth = isAndroid
                          ? (MediaQuery.sizeOf(context).width - 56)
                              .clamp(0.0, 320.0)
                              .toDouble()
                          : 320.0;
                      return Align(
                          alignment: Alignment.topLeft,
                          child: Container(
                              margin: wideButton
                                  ? const EdgeInsets.only(
                                      top: connectHeight + 12)
                                  : null,
                              decoration: BoxDecoration(
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacity(0.3),
                                    blurRadius: 5,
                                    spreadRadius: 1,
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                  borderRadius: BorderRadius.circular(5),
                                  child: Material(
                                      elevation: 4,
                                      child: ConstrainedBox(
                                          constraints: BoxConstraints(
                                            maxHeight: maxHeight,
                                            maxWidth: optionWidth,
                                          ),
                                          child: _allPeersLoader
                                                      .peers.isEmpty &&
                                                  !_allPeersLoader.isPeersLoaded
                                              ? Container(
                                                  height: 80,
                                                  child: Center(
                                                      child:
                                                          CircularProgressIndicator(
                                                    strokeWidth: 2,
                                                  )))
                                              : ListView(
                                                  padding:
                                                      EdgeInsets.only(top: 5),
                                                  children: options
                                                      .map((peer) =>
                                                          AutocompletePeerTile(
                                                              onSelect: () =>
                                                                  onSelected(
                                                                      peer),
                                                              peer: peer))
                                                      .toList(),
                                                ))))));
                    },
                  ),
                ),
              ),
              Obx(() => isAndroid && _idEmpty.value
                  ? (pasteIcon || !wideButton
                      ? IconButton(
                          tooltip: translate('Paste'),
                          onPressed: _pasteRemoteId,
                          icon: Icon(Icons.content_paste_rounded,
                              color: p.primaryFg, size: 20))
                      : ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 94),
                          child: TextButton(
                            onPressed: _pasteRemoteId,
                            child: Text(translate('Paste'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: p.primaryFg)),
                          )))
                  : Offstage(
                      offstage: _idEmpty.value,
                      child: IconButton(
                          tooltip: translate('Clear'),
                          onPressed: () {
                            setState(() {
                              _idController.clear();
                              _idEditingController.clear();
                            });
                            if (isAndroid) _idFocusNode.requestFocus();
                          },
                          icon: Icon(Icons.clear, color: MyTheme.darkGray)),
                    )),
              if (isAndroid && !wideButton) _moreButton(p, compact: true),
              if (!wideButton)
                SizedBox(
                  width: isAndroid ? 48 : 60,
                  height: isAndroid ? 48 : 60,
                  child: isAndroid
                      ? Padding(
                          padding: const EdgeInsets.all(3),
                          child: Obx(() => IconButton.filled(
                                tooltip: translate('Connect'),
                                icon: const Icon(Icons.arrow_forward_rounded),
                                onPressed: _idEmpty.value ? null : onConnect,
                              )))
                      : IconButton(
                          icon: const Icon(Icons.arrow_forward,
                              color: MyTheme.darkGray, size: 45),
                          onPressed: onConnect,
                        ),
                ),
            ],
          ),
        ),
      ),
    );
    final child = Column(children: [
      if (isWebDesktop)
        getConnectionPageTitle(context, true)
            .marginOnly(bottom: 10, top: 15, left: 12),
      w,
      if (wideButton)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(children: [
            Expanded(
              child: Obx(() => FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: p.brand,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor:
                          p.brand.withAlpha(p.dark ? 110 : 97),
                      disabledForegroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(connectHeight),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: _idEmpty.value ? null : onConnect,
                    child: Text(translate('Connect'),
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  )),
            ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * .36),
              child: _moreButton(p),
            ),
          ]),
        ),
    ]);
    return Align(
        alignment: Alignment.topCenter,
        child: Container(
            constraints: kMobilePageConstraints,
            child: isAndroid
                ? TextFieldTapRegion(
                    onTapOutside: (_) {
                      if (_idFocusNode.hasFocus) _idFocusNode.unfocus();
                    },
                    child: child)
                : child));
  }

  @override
  void dispose() {
    _uniLinksSubscription?.cancel();
    _idController.dispose();
    _idFocusNode.removeListener(onFocusChanged);
    _allPeersLoader.clear();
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
}

enum _ConnectMode {
  desktop('Connect', Icons.desktop_windows_outlined),
  file('Transfer file', Icons.folder_outlined),
  camera('View camera', Icons.videocam_outlined),
  terminal('Terminal', Icons.terminal);

  const _ConnectMode(this.label, this.icon);
  final String label;
  final IconData icon;

  bool get enabled => switch (this) {
        _ConnectMode.camera => !isViewCameraMenuHidden(),
        _ConnectMode.terminal => !isTerminalMenuHidden(),
        _ => true,
      };
}
