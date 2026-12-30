import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/client_palette.dart';
import 'package:flutter_hbb/desktop/widgets/session_header.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:xterm/xterm.dart' show TerminalStyle;
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/terminal_model.dart';
import 'package:flutter_hbb/models/terminal_mouse_handler.dart';
import 'terminal_connection_manager.dart';

class TerminalPage extends StatefulWidget {
  TerminalPage({
    Key? key,
    required this.id,
    required this.password,
    this.loginMethod = '',
    required this.tabController,
    required this.isSharedPassword,
    required this.terminalId,
    required this.tabKey,
    this.forceRelay,
    this.connToken,
    this.onClipboardWriteBlocked,
    this.onClipboardWriteSucceeded,
  }) : super(key: key);
  final String id;
  final String? password;
  final String loginMethod;
  final DesktopTabController tabController;
  final bool? forceRelay;
  final bool? isSharedPassword;
  final String? connToken;
  final ValueChanged<String>? onClipboardWriteBlocked;
  final ValueChanged<String>? onClipboardWriteSucceeded;
  final int terminalId;

  /// Tab key for focus management, passed from parent to avoid duplicate construction
  final String tabKey;
  final SimpleWrapper<State<TerminalPage>?> _lastState = SimpleWrapper(null);

  FFI get ffi => (_lastState.value! as _TerminalPageState)._ffi;

  @override
  State<TerminalPage> createState() {
    final state = _TerminalPageState();
    _lastState.value = state;
    return state;
  }
}

class _TerminalPageState extends State<TerminalPage>
    with AutomaticKeepAliveClientMixin {
  static const EdgeInsets _defaultTerminalPadding =
      EdgeInsets.symmetric(horizontal: 15.0, vertical: 4.0);

  late FFI _ffi;
  late TerminalModel _terminalModel;
  double? _cellHeight;
  final _line = TextEditingController();
  final _lineFocus = FocusNode();
  bool _submitting = false;

  final FocusNode _terminalFocusNode = FocusNode(canRequestFocus: false);
  StreamSubscription<DesktopTabState>? _tabStateSubscription;

  @override
  void initState() {
    super.initState();

    // Listen for tab selection changes to request focus
    _tabStateSubscription = widget.tabController.state.listen(_onTabStateChanged);

    // Use shared FFI instance from connection manager
    _ffi = TerminalConnectionManager.getConnection(
      peerId: widget.id,
      password: widget.password,
      loginMethod: widget.loginMethod,
      isSharedPassword: widget.isSharedPassword,
      forceRelay: widget.forceRelay,
      connToken: widget.connToken,
    );

    // Create terminal model with specific terminal ID
    _terminalModel = TerminalModel(_ffi, widget.terminalId);
    _terminalModel.onClipboardWriteBlocked = widget.onClipboardWriteBlocked;
    _terminalModel.onClipboardWriteSucceeded = widget.onClipboardWriteSucceeded;
    debugPrint(
        '[TerminalPage] Terminal model created for terminal ${widget.terminalId}');

    _terminalModel.onResizeExternal = (w, h, pw, ph) {
      _cellHeight = ph * 1.0;

      // Enable focus once terminal has valid dimensions (first valid resize)
      if (!_terminalFocusNode.canRequestFocus && w > 0 && h > 0) {
        _terminalFocusNode.canRequestFocus = true;
        // Auto-focus if this tab is currently selected
        _requestFocusIfSelected();
      }

      // Schedule the setState for the next frame
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() {});
        }
      });
    };

    // Register this terminal model with FFI for event routing
    _ffi.registerTerminalModel(widget.terminalId, _terminalModel);

    // Auto-close tab when shell exits
    _terminalModel.onClosed = () {
      if (mounted) {
        widget.tabController.closeBy(widget.tabKey);
      }
    };

    // Initialize terminal connection
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.tabController.onSelected?.call(widget.id);

      // Check if this is a new connection or additional terminal
      // Note: When a connection exists, the ref count will be > 1 after this terminal is added
      final isExistingConnection =
          TerminalConnectionManager.hasConnection(widget.id) &&
              TerminalConnectionManager.getTerminalCount(widget.id) > 1;

      if (!isExistingConnection) {
        // First terminal - show loading dialog, wait for onReady
        _ffi.dialogManager
            .showLoading(translate('Connecting...'), onCancel: closeConnection);
      } else {
        // Additional terminal - connection already established
        // Open the terminal directly
        _terminalModel.openTerminal();
      }
    });
  }

  @override
  void dispose() {
    // Cancel tab state subscription to prevent memory leak
    _tabStateSubscription?.cancel();
    // Unregister terminal model from FFI
    _ffi.unregisterTerminalModel(widget.terminalId);
    _terminalModel.dispose();
    _line.dispose();
    _lineFocus.dispose();
    _terminalFocusNode.dispose();
    // Release connection reference instead of closing directly
    TerminalConnectionManager.releaseConnection(widget.id);
    super.dispose();
  }

  void _onTabStateChanged(DesktopTabState state) {
    // Check if this tab is now selected and request focus
    if (state.selected >= 0 && state.selected < state.tabs.length) {
      final selectedTab = state.tabs[state.selected];
      if (selectedTab.key == widget.tabKey && mounted) {
        _requestFocusIfSelected();
      }
    }
  }

  void _requestFocusIfSelected() {
    if (!mounted ||
        _lineFocus.hasFocus ||
        !_terminalFocusNode.canRequestFocus) {
      return;
    }
    // Use post-frame callback to ensure widget is fully laid out in focus tree
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Re-check conditions after frame: mounted, focusable, still selected, not already focused
      if (!mounted ||
          !_terminalFocusNode.canRequestFocus ||
          _terminalFocusNode.hasFocus ||
          _lineFocus.hasFocus) return;
      final state = widget.tabController.state.value;
      if (state.selected >= 0 && state.selected < state.tabs.length) {
        if (state.tabs[state.selected].key == widget.tabKey) {
          _terminalFocusNode.requestFocus();
        }
      }
    });
  }

  // This method ensures that the number of visible rows is an integer by computing the
  // extra space left after dividing the available height by the height of a single
  // terminal row (`_cellHeight`) and distributing it evenly as top and bottom padding.
  EdgeInsets _calculatePadding(double heightPx) {
    final cellHeight = _cellHeight;
    if (!heightPx.isFinite ||
        heightPx <= 0 ||
        cellHeight == null ||
        !cellHeight.isFinite ||
        cellHeight <= 0) {
      return _defaultTerminalPadding;
    }
    final rows = (heightPx / cellHeight).floor();
    if (rows <= 0) {
      return _defaultTerminalPadding;
    }
    final extraSpace = heightPx - rows * cellHeight;
    if (!extraSpace.isFinite || extraSpace < 0) {
      return _defaultTerminalPadding;
    }
    final topBottom = extraSpace / 2.0;
    return EdgeInsets.symmetric(
      horizontal: _defaultTerminalPadding.horizontal / 2,
      vertical: topBottom,
    );
  }

  void _suggest(String line) {
    if (_submitting || !_terminalModel.terminalOpened) return;
    _line.value = TextEditingValue(
        text: line, selection: TextSelection.collapsed(offset: line.length));
    _lineFocus.requestFocus();
  }

  Future<void> _submit() async {
    if (_submitting ||
        !_terminalModel.terminalOpened ||
        _line.text.trim().isEmpty ||
        widget.tabController.state.value.selectedTabInfo.key != widget.tabKey) {
      return;
    }
    final line = _line.text;
    setState(() => _submitting = true);
    try {
      await _terminalModel.sendLine(line);
      if (mounted && _line.text == line) _line.clear();
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
        _requestFocusIfSelected();
      }
    }
  }

  Widget _header() => ListenableBuilder(
      listenable: _terminalModel,
      builder: (context, _) {
        final windows = _ffi.ffiModel.pi.platform == kPeerPlatformWindows;
        final enabled = _terminalModel.terminalOpened && !_submitting;
        Widget preset(String label, String value) => Tooltip(
            message: value,
            child: TextButton(
                onPressed: enabled ? () => _suggest(value) : null,
                child: Text(translate(label),
                    style: const TextStyle(fontSize: 12))));
        return DesktopSessionHeader(
            controller: widget.tabController,
            tabKey: widget.tabKey,
            peerId: widget.id,
            title: 'Terminal',
            icon: Icons.terminal_rounded,
            actions: [
              preset('System status', windows ? 'ver' : 'uptime'),
              preset('List directory', windows ? 'dir' : 'ls'),
              preset('Clear screen', windows ? 'cls' : 'clear'),
            ]);
      });

  Widget _composer() => ListenableBuilder(
      listenable: _terminalModel,
      builder: (context, _) {
        final p = ClientPalette.of(context);
        final enabled = _terminalModel.terminalOpened && !_submitting;
        return Container(
            height: 42,
            color: p.trackSurface,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Row(children: [
              Expanded(
                  child: TextField(
                focusNode: _lineFocus,
                controller: _line,
                enabled: enabled,
                maxLines: 1,
                inputFormatters: [
                  FilteringTextInputFormatter.deny(RegExp(r'[\x00-\x1f\x7f]'),
                      replacementString: ' ')
                ],
                autocorrect: false,
                enableSuggestions: false,
                style: TextStyle(
                    fontSize: 13, color: p.title, fontFamily: 'monospace'),
                decoration: InputDecoration(
                    isDense: true,
                    prefixIconConstraints: const BoxConstraints(minWidth: 30),
                    prefixIcon: Icon(Icons.chevron_right_rounded,
                        size: 18, color: p.primaryFg),
                    hintText: translate(
                        'Enter a command or type directly in the terminal'),
                    contentPadding:
                        const EdgeInsets.symmetric(vertical: 7, horizontal: 8)),
                onSubmitted: (_) => _submit(),
              ).workaroundFreezeLinuxMint()),
              const SizedBox(width: 9),
              ValueListenableBuilder(
                  valueListenable: _line,
                  builder: (context, value, child) => FilledButton(
                      onPressed: enabled && value.text.trim().isNotEmpty
                          ? _submit
                          : null,
                      child: Text(translate('Run')))),
            ]));
      });

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
        backgroundColor: ClientPalette.terminal,
        body: Column(children: [
          _header(),
          Expanded(child: LayoutBuilder(
            builder: (context, constraints) {
              final heightPx = constraints.maxHeight;
              return TerminalMouseInteraction(
                _terminalModel.terminal,
                controller: _terminalModel.terminalController,
                focusNode: _terminalFocusNode,
                // Note: autofocus is not used here because focus is managed manually
                // via _onTabStateChanged() to handle tab switching properly.
                backgroundOpacity: 0.0,
                textStyle: const TerminalStyle(fontSize: 14),
                padding: _calculatePadding(heightPx),
                onSecondaryTapDown: (details, offset) async {
                  final selection = _terminalModel.terminalController.selection;
                  if (selection != null) {
                    final text =
                        _terminalModel.terminal.buffer.getText(selection);
                    _terminalModel.terminalController.clearSelection();
                    await Clipboard.setData(ClipboardData(text: text));
                  } else {
                    final data = await Clipboard.getData('text/plain');
                    final text = data?.text;
                    if (mounted && text != null) {
                      _terminalModel.terminal.paste(text);
                    }
                  }
                },
              );
            },
          )),
          _composer(),
        ]));
  }

  @override
  bool get wantKeepAlive => true;
}
