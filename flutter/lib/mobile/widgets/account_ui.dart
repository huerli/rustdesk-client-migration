import 'package:flutter/material.dart';

import '../../common/widgets/client_palette.dart';

AppBar accountAppBar(BuildContext context, String title,
    {List<Widget>? actions}) {
  final p = ClientPalette.of(context);
  return AppBar(
    foregroundColor: p.title,
    backgroundColor: p.surface,
    surfaceTintColor: Colors.transparent,
    elevation: 0,
    scrolledUnderElevation: 0,
    centerTitle: false,
    titleSpacing: 4,
    title: Text(title,
        style: TextStyle(
            fontSize: 17, fontWeight: FontWeight.w600, color: p.title)),
    actions: actions,
  );
}

/// Keep the main action in thumb reach. On a short screen the complete
/// page scrolls, so the action never covers a warning or device details.
class AccountActionPage extends StatelessWidget {
  const AccountActionPage({
    super.key,
    required this.title,
    required this.child,
    required this.actions,
  });

  final String title;
  final Widget child;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    return Scaffold(
      backgroundColor: p.surface,
      appBar: accountAppBar(context, title),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 504),
            child: LayoutBuilder(builder: (context, size) {
              final compact = size.maxHeight < 630;
              final content = Padding(
                padding: EdgeInsets.symmetric(
                    vertical: compact ? 6 : 12, horizontal: 20),
                child: Center(child: child),
              );
              final buttons = <Widget>[
                if (actions.isNotEmpty) ...[
                  Divider(height: 1, color: p.border),
                  SizedBox(height: compact ? 8 : 12),
                  ...actions,
                  SizedBox(height: compact ? 4 : 12),
                ],
              ];
              if (size.maxHeight < 350 ||
                  size.maxHeight <
                      MediaQuery.textScalerOf(context).scale(270)) {
                return SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [content, ...buttons]),
                );
              }
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                        child: Center(
                            child: SingleChildScrollView(child: content))),
                    Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: buttons)),
                  ]);
            }),
          ),
        ),
      ),
    );
  }
}

class AccountAction extends StatelessWidget {
  const AccountAction(
    this.text, {
    super.key,
    this.icon,
    this.secondary = false,
    required this.onPressed,
  });

  final String text;
  final IconData? icon;
  final bool secondary;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    return FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: secondary ? p.recessedSurface : ClientPalette.accent,
        foregroundColor: secondary ? p.title : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
        minimumSize: const Size(0, 48),
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        if (icon != null) ...[Icon(icon, size: 19), const SizedBox(width: 6)],
        Flexible(
            child: Text(text,
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w600))),
      ]),
    );
  }
}
