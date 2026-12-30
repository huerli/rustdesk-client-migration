import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../common/widgets/client_palette.dart';

/// Local modifiers belong to the panel. They never generate a separate
/// key-down event or change the hardware keyboard's modifier state.
typedef RemoteKeyStroke = ({
  String name,
  bool ctrl,
  bool alt,
  bool shift,
  bool command,
});

enum _Layer { letters, numbers, symbols, functions }

class AndroidRemoteKeyboard extends StatefulWidget {
  const AndroidRemoteKeyboard({
    super.key,
    required this.onKey,
    required this.onSystemKeyboard,
    required this.onClose,
    required this.translate,
    required this.mac,
  });

  final ValueChanged<RemoteKeyStroke> onKey;
  final VoidCallback onSystemKeyboard;
  final VoidCallback onClose;
  final String Function(String) translate;
  final bool mac;

  @override
  State<AndroidRemoteKeyboard> createState() => _AndroidRemoteKeyboardState();
}

class _AndroidRemoteKeyboardState extends State<AndroidRemoteKeyboard> {
  _Layer _layer = _Layer.letters;
  final _oneshot = <String>{};
  final _locked = <String>{};
  final _clock = Stopwatch()..start();
  String? _lastModifier;
  int _lastTap = 0;
  Timer? _repeat;

  String get _meta => widget.mac ? 'Cmd' : 'Win';
  bool _active(String key) => _oneshot.contains(key) || _locked.contains(key);

  @override
  void dispose() {
    _stopRepeat();
    _clock.stop();
    super.dispose();
  }

  void _stopRepeat() {
    _repeat?.cancel();
    _repeat = null;
  }

  void _backspace() => _send('VK_BACK');

  void _repeatBackspace() {
    _stopRepeat();
    _backspace();
    _repeat = Timer.periodic(const Duration(milliseconds: 70), (_) {
      if (mounted) _backspace();
    });
  }

  String _resolvedKey(String key) =>
      key.length == 1 && _active('Shift') ? key.toUpperCase() : key;

  void _send(String name) {
    // A second tap can arrive before the new labels have been painted.
    // Resolve the character and modifiers from the same state at tap time.
    widget.onKey((
      name: _resolvedKey(name),
      ctrl: _active('Ctrl'),
      alt: _active('Alt'),
      shift: _active('Shift'),
      command: _active(_meta),
    ));
    _lastModifier = null;
    if (_oneshot.isNotEmpty && mounted) setState(_oneshot.clear);
  }

  void _modifier(String key) {
    final now = _clock.elapsedMilliseconds;
    setState(() {
      if (_oneshot.remove(key)) {
        if (_lastModifier == key && now - _lastTap < 420) _locked.add(key);
      } else if (!_locked.remove(key)) {
        _oneshot.add(key);
      }
      _lastTap = now;
      _lastModifier = key;
    });
  }

  void _switch(_Layer layer) {
    _stopRepeat();
    setState(() => _layer = layer);
  }

  static const _names = {
    'Esc': 'VK_ESCAPE',
    'Tab': 'VK_TAB',
    'Del': 'VK_DELETE',
    'Ins': 'VK_INSERT',
    'Home': 'VK_HOME',
    'End': 'VK_END',
    'PgUp': 'VK_PRIOR',
    'PgDn': 'VK_NEXT',
    '←': 'VK_LEFT',
    '↑': 'VK_UP',
    '↓': 'VK_DOWN',
    '→': 'VK_RIGHT',
  };

  Widget _key(
    String text, {
    String? code,
    IconData? icon,
    int flex = 10,
    VoidCallback? onTap,
    bool modifier = false,
    bool special = false,
    bool primary = false,
    bool rail = false,
    bool erase = false,
  }) {
    final active = modifier && _active(text);
    final locked = modifier && _locked.contains(text);
    final p = ClientPalette.of(context);
    final fg = primary || locked
        ? Colors.white
        : active
            ? p.primaryFg
            : rail || special
                ? p.body
                : p.title;
    final bg = primary || locked
        ? p.brand
        : active
            ? p.primaryBg
            : rail
                ? Colors.transparent
                : special
                    ? (p.dark ? const Color(0xFF34415A) : p.strongBorder)
                    : (p.dark ? const Color(0xFF232E41) : p.surface);
    final label = _resolvedKey(text);
    final send = onTap ??
        (modifier
            ? () => _modifier(text)
            : () => _send(code ?? _names[text] ?? text));
    const radius = BorderRadius.all(Radius.circular(7));
    Widget key = Semantics(
      button: true,
      label: label,
      selected: modifier ? active : null,
      onTap: send,
      excludeSemantics: true,
      child: Material(
        color: bg,
        elevation: rail ? 0 : 1,
        shadowColor: const Color(0x30061026),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: active && !locked
              ? BorderSide(color: p.primaryFg)
              : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: erase ? null : send,
          canRequestFocus: false,
          splashColor: p.primaryBorder,
          highlightColor: p.primaryBorder,
          child: Stack(alignment: Alignment.center, children: [
            Positioned.fill(
                child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: icon != null
                      ? Icon(icon, color: fg, size: 20)
                      : Text(label,
                          maxLines: 1,
                          style: TextStyle(
                              fontSize:
                                  rail || special || text.length > 1 ? 13 : 17,
                              height: 1.1,
                              fontWeight: FontWeight.w500,
                              color: fg))),
            )),
            if (active && !locked)
              PositionedDirectional(
                  end: 5,
                  top: 4,
                  child: Icon(Icons.circle, size: 4, color: fg)),
            if (locked)
              Positioned(
                  bottom: 2,
                  child: SizedBox(
                      width: 13, height: 2, child: ColoredBox(color: fg))),
          ]),
        ),
      ),
    );
    if (erase) {
      // A system interruption can cancel a pointer after the long press
      // was accepted, without delivering an onLongPressEnd callback.
      key = Listener(
        onPointerCancel: (_) => _stopRepeat(),
        onPointerUp: (_) => _stopRepeat(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _backspace,
          onLongPressStart: (_) => _repeatBackspace(),
          onLongPressEnd: (_) => _stopRepeat(),
          onLongPressCancel: _stopRepeat,
          child: key,
        ),
      );
    }
    return Expanded(
        flex: flex,
        child: Padding(padding: const EdgeInsets.all(1.7), child: key));
  }

  Widget _row(List<Widget> children) => Expanded(
      child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: children));

  Widget get _shift => _key('Shift',
      flex: 15,
      modifier: true,
      special: true,
      icon: Icons.keyboard_capslock_rounded);
  Widget get _erase => _key(widget.translate('Backspace'),
      flex: 15,
      special: true,
      erase: true,
      onTap: _backspace,
      icon: Icons.backspace_outlined);

  List<Widget> _characters(String s) =>
      [for (final char in s.split('')) _key(char)];

  List<Widget> _letters() => [
        _row(_characters('qwertyuiop')),
        _row([
          const Spacer(flex: 5),
          ..._characters('asdfghjkl'),
          const Spacer(flex: 5)
        ]),
        _row([_shift, ..._characters('zxcvbnm'), _erase]),
      ];

  List<Widget> _numbers(bool symbols) => [
        _row(_characters(symbols ? '[]{}#%^*+=' : '1234567890')),
        _row(_characters(symbols ? '_\\|~<>€£¥•' : '-/:;()\$&@"')),
        _row([
          _key(symbols ? '123' : '#+=',
              flex: 15,
              special: true,
              onTap: () => _switch(symbols ? _Layer.numbers : _Layer.symbols)),
          ..._characters(".,?!'@_"),
          _erase,
        ]),
      ];

  List<Widget> _functions() => [
        _row([for (var i = 1; i <= 8; i++) _key('F$i', code: 'VK_F$i')]),
        _row([
          for (var i = 9; i <= 12; i++) _key('F$i', code: 'VK_F$i'),
          for (final name in ['Home', 'End', 'PgUp', 'PgDn']) _key(name),
        ]),
        _row([
          _shift,
          for (final name in ['Ins', 'Del', '←', '↑', '↓', '→']) _key(name),
          _erase
        ]),
      ];

  Widget _rail(bool compact) {
    final portraitRail =
        MediaQuery.orientationOf(context) == Orientation.portrait;
    final controls = [
      for (final key in ['Esc', 'Tab']) _key(key, rail: true),
      for (final key in ['Ctrl', 'Alt', _meta])
        _key(key, modifier: true, rail: true),
      _key('Del', rail: true),
      if (!compact)
        for (final key in ['←', '↑', '↓', '→']) _key(key, rail: true),
    ];
    final p = ClientPalette.of(context);
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(child: LayoutBuilder(builder: (context, box) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
              width: math.max(
                  (portraitRail ? 41.0 : 43.0) * controls.length, box.maxWidth),
              child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: controls)),
        );
      })),
      SizedBox(
          width: 94,
          child: TextButton(
            style: TextButton.styleFrom(
              foregroundColor: p.primaryFg,
              backgroundColor: p.primaryBg,
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: widget.onSystemKeyboard,
            child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(widget.translate('System keyboard'),
                    style: const TextStyle(fontSize: 12))),
          )),
      IconButton(
        constraints: const BoxConstraints(minWidth: 42),
        padding: EdgeInsets.zero,
        tooltip: widget.translate('Hide keyboard'),
        icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 22),
        onPressed: widget.onClose,
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final portrait = media.height >= media.width;
    final compact = !portrait && media.height <= 340;
    final letters = _layer == _Layer.letters;
    final functions = _layer == _Layer.functions;
    final p = ClientPalette.of(context);
    final height = portrait
        ? 264.0
        : compact
            ? 158.0
            : 184.0;
    return Directionality(
        textDirection: TextDirection.ltr,
        child: Material(
          color: p.dark ? p.surface : p.trackSurface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
              top: false,
              child: SizedBox(
                height: math.min(height, media.height * .6),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                      horizontal: portrait
                          ? 3
                          : compact
                              ? 14
                              : 22,
                      vertical: 3),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 9, child: _rail(compact)),
                        Expanded(
                            flex: 40,
                            child: Column(children: [
                              if (letters)
                                ..._letters()
                              else if (functions)
                                ..._functions()
                              else
                                ..._numbers(_layer == _Layer.symbols),
                              _row([
                                _key(letters ? '123' : 'ABC',
                                    special: true,
                                    flex: 15,
                                    onTap: () => _switch(letters
                                        ? _Layer.numbers
                                        : _Layer.letters)),
                                _key(functions ? '123' : 'Fn',
                                    special: true,
                                    flex: 12,
                                    onTap: () => _switch(functions
                                        ? _Layer.numbers
                                        : _Layer.functions)),
                                _key(widget.translate('Space'),
                                    code: 'VK_SPACE', flex: 45),
                                _key('.'),
                                _key(widget.translate('Enter'),
                                    code: 'VK_RETURN',
                                    icon: Icons.keyboard_return_rounded,
                                    flex: 18,
                                    primary: true),
                              ]),
                            ])),
                      ]),
                ),
              )),
        ));
  }
}
