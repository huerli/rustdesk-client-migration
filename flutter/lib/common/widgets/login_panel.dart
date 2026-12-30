import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../common.dart' hide Dialog;
import '../../desktop/widgets/account_ui_kit.dart';
import '../../mobile/widgets/account_ui.dart';
import 'client_palette.dart';

class _LoginFocus extends StatefulWidget {
  const _LoginFocus({required this.child});

  final Widget child;

  @override
  State<_LoginFocus> createState() => _LoginFocusState();
}

class _LoginFocusState extends State<_LoginFocus> {
  final _scope = FocusScopeNode(debugLabel: 'Login');

  @override
  void initState() {
    super.initState();
    // An OverlayEntry shares the navigator's focus scope. Autofocus alone
    // cannot move focus away from the page underneath an already open tab.
    if (isDesktop) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_scope.hasFocus) _scope.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FocusScope(node: _scope, autofocus: !isDesktop, child: widget.child);
}

/// The controls around a login method stay stable while its content changes.
/// Narrow windows and the Android keyboard can scroll the entire dialog.
class LoginPanel extends StatelessWidget {
  const LoginPanel({
    super.key,
    required this.server,
    required this.onClose,
    required this.busy,
    required this.child,
    this.labels = const [],
    this.selected = 0,
    this.onSelect,
    this.onEdit,
    this.editing = false,
  });

  final String server;
  final VoidCallback onClose;
  final bool busy;
  final List<String> labels;
  final int selected;
  final ValueChanged<int>? onSelect;
  final VoidCallback? onEdit;
  final bool editing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final desktop = isDesktop;
    const pad = 18.0;
    final serverRow = _server(p);
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
      // Enter can unfocus a field and changing methods removes it entirely.
      // Keep keyboard focus in this overlay so Escape still reaches it.
      child: _LoginFocus(
        child: Dialog(
          insetPadding: EdgeInsets.all(desktop ? 22 : 16),
          backgroundColor: p.surface,
          surfaceTintColor: Colors.transparent,
          elevation: 14,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(desktop ? 12 : 17),
              side: BorderSide(color: p.border)),
          child: SizedBox(
            width: desktop ? 496 : 388,
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsetsDirectional.fromSTEB(pad,
                          desktop ? 7 : 9, desktop ? 14 : 8, desktop ? 6 : 3),
                      child: Row(children: [
                        if (desktop) ...[
                          Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                  color: DesktopPalette.accent,
                                  borderRadius: BorderRadius.circular(7)),
                              child: const Icon(Icons.desktop_windows_outlined,
                                  color: Colors.white, size: 15)),
                          const SizedBox(width: 9),
                        ],
                        Expanded(
                            child: Text(translate('Sign in to your account'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: desktop ? 14 : 16,
                                    fontWeight: FontWeight.w700,
                                    color: p.title))),
                        IconButton(
                          tooltip: translate('Close'),
                          constraints: BoxConstraints.tightFor(
                              width: desktop ? 38 : 44,
                              height: desktop ? 38 : 44),
                          padding: EdgeInsets.zero,
                          icon: Icon(Icons.close_rounded,
                              size: 18, color: p.muted),
                          onPressed: onClose,
                        ),
                      ]),
                    ),
                    if (desktop && labels.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.fromLTRB(pad, 0, pad, 4),
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: p.trackSurface,
                          border: Border.all(color: p.border),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(children: [
                          for (var i = 0; i < labels.length; i++)
                            Expanded(child: _tab(p, i)),
                        ]),
                      ),
                    if (busy)
                      const LinearProgressIndicator(
                          minHeight: 2, color: ClientPalette.accent)
                    else if (desktop)
                      const SizedBox(height: 2),
                    if (!desktop && server.isNotEmpty)
                      Container(
                        margin: EdgeInsets.fromLTRB(pad, 0, pad, 12),
                        padding: const EdgeInsets.symmetric(
                            vertical: 9, horizontal: 10),
                        decoration: BoxDecoration(
                            color: p.recessedSurface,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: p.border)),
                        child: serverRow,
                      ),
                    Container(
                      constraints: BoxConstraints(minHeight: desktop ? 224 : 0),
                      alignment: Alignment.center,
                      padding: EdgeInsets.symmetric(
                          horizontal: pad, vertical: desktop ? 14 : 0),
                      child: child,
                    ),
                    if (!desktop)
                      Padding(
                          padding: EdgeInsets.fromLTRB(pad, 8, pad, 16),
                          child: AccountAction(translate('Close'),
                              secondary: true, onPressed: onClose))
                    else if (!editing) ...[
                      Divider(height: 1, color: p.border),
                      Padding(
                          padding: EdgeInsets.symmetric(horizontal: pad),
                          child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 38),
                              child: serverRow)),
                    ],
                  ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _tab(ClientPalette p, int index) {
    final active = !editing && index == selected;
    return Semantics(
      selected: active,
      button: true,
      child: Material(
        color: active ? p.elevatedControl : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onSelect == null || editing || active
              ? null
              : () => onSelect!(index),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Text(labels[index],
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    color: active
                        ? p.primaryFg
                        : editing
                            ? p.muted
                            : p.label)),
          ),
        ),
      ),
    );
  }

  Widget _server(ClientPalette p) {
    return LayoutBuilder(builder: (context, constraints) {
      final compact =
          constraints.maxWidth < MediaQuery.textScalerOf(context).scale(275);
      final edit = busy ? null : onEdit;
      return Row(children: [
        Icon(Icons.dns_outlined,
            size: 15,
            color: p.muted,
            semanticLabel: compact ? translate('Server') : null),
        const SizedBox(width: 7),
        if (!compact) ...[
          Text(translate('Server'),
              style: TextStyle(fontSize: 12, color: p.muted)),
          const SizedBox(width: 8),
        ],
        Expanded(
            child: Tooltip(
                message: server,
                child: Text(server,
                    textDirection: TextDirection.ltr,
                    textAlign:
                        isDesktop || compact ? TextAlign.start : TextAlign.end,
                    maxLines: compact
                        ? 3
                        : isDesktop
                            ? 1
                            : 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: p.body,
                        fontSize: isDesktop ? 12 : 11.5,
                        fontFamily: 'monospace')))),
        if (onEdit != null && compact)
          IconButton(
              icon: const Icon(Icons.edit_outlined, size: 17),
              color: p.primaryFg,
              tooltip: translate('Change'),
              onPressed: edit)
        else if (onEdit != null)
          TextButton(
              style: TextButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  foregroundColor: p.primaryFg,
                  minimumSize: const Size(0, 36)),
              onPressed: edit,
              child: Text(translate('Change'),
                  style: const TextStyle(fontSize: 13))),
      ]);
    });
  }
}

class LoginNetworkNotice extends StatelessWidget {
  const LoginNetworkNotice({super.key, required this.retry});

  final VoidCallback? retry;

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(11, 6, 7, 6),
      margin: const EdgeInsets.only(top: 12),
      decoration: BoxDecoration(
          color: p.dangerBg,
          border: Border.all(color: p.dangerBorder),
          borderRadius: BorderRadius.circular(9)),
      child: Row(children: [
        Icon(Icons.error_outline_rounded, color: p.danger, size: 16),
        const SizedBox(width: 8),
        Expanded(
            child: Text(
                translate(
                    'Cannot reach the login server. Check your network and try again.'),
                style: TextStyle(color: p.danger, fontSize: 12, height: 1.5))),
        const SizedBox(width: 6),
        OutlinedButton(
            style: OutlinedButton.styleFrom(
                foregroundColor: p.danger,
                backgroundColor: p.surface,
                side: BorderSide(color: p.dangerBorder),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 9),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6))),
            onPressed: retry,
            child:
                Text(translate('Retry'), style: const TextStyle(fontSize: 12))),
      ]),
    );
  }
}

class LoginCredentials extends StatelessWidget {
  const LoginCredentials({
    super.key,
    required this.username,
    required this.password,
    required this.userFocus,
    required this.enabled,
    required this.visible,
    required this.onToggle,
    required this.onSubmit,
    this.usernameError,
    this.passwordError,
  });

  final TextEditingController username;
  final TextEditingController password;
  final FocusNode userFocus;
  final bool enabled;
  final bool visible;
  final VoidCallback onToggle;
  final VoidCallback onSubmit;
  final String? usernameError;
  final String? passwordError;

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final style = TextStyle(fontSize: isDesktop ? 13 : 15, color: p.title);
    InputDecoration decoration(String? error, {Widget? suffix}) {
      return desktopInputDecoration(context,
              errorText: error,
              suffixIcon: suffix,
              contentPadding: EdgeInsets.symmetric(
                  horizontal: 12, vertical: isDesktop ? 10 : 13))
          .copyWith(
        fillColor: isDesktop ? p.elevatedControl : p.recessedSurface,
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(9),
            borderSide: BorderSide(color: p.strongBorder)),
      );
    }

    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DesktopFieldLabel(translate(isDesktop ? 'Account' : 'Username')),
          TextField(
            controller: username,
            focusNode: userFocus,
            enabled: enabled,
            autocorrect: false,
            style: style,
            textInputAction:
                isDesktop ? TextInputAction.done : TextInputAction.next,
            onSubmitted: isDesktop ? (_) => onSubmit() : null,
            decoration: decoration(usernameError),
          ).workaroundFreezeLinuxMint(),
          const SizedBox(height: 12),
          DesktopFieldLabel(translate('Password')),
          TextField(
            controller: password,
            enabled: enabled,
            obscureText: !visible,
            autocorrect: false,
            enableSuggestions: false,
            style: style,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => onSubmit(),
            decoration: decoration(passwordError,
                suffix: IconButton(
                  tooltip:
                      translate(visible ? 'Hide password' : 'Show password'),
                  padding: EdgeInsets.zero,
                  constraints: BoxConstraints.tightFor(
                      width: isDesktop ? 36 : 44, height: isDesktop ? 34 : 44),
                  icon: Icon(
                      visible
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: isDesktop ? 16 : 19,
                      color: p.muted),
                  onPressed: enabled ? onToggle : null,
                )),
          ).workaroundFreezeLinuxMint(),
        ]);
  }
}
