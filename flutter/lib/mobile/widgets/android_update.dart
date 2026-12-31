import 'dart:async';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../common/widgets/client_palette.dart';
import '../models/android_update.dart';

String _size(int bytes) => '${(bytes / 1048576).toStringAsFixed(1)} MB';

String _headline(AndroidUpdateController u) => switch (u.stage) {
      UpdateStage.idle => translate('Check for updates'),
      UpdateStage.checking => translate('Checking for updates…'),
      UpdateStage.current => translate('You are up to date'),
      UpdateStage.unavailable => translate('No installer for this platform'),
      UpdateStage.available =>
        '${translate('New version available')} ${u.latest}',
      UpdateStage.downloading =>
        '${translate('Downloading update')} ${u.total > 0 ? "${(100 * u.received / u.total).clamp(0, 100).floor()}%" : ""}',
      UpdateStage.verifying => translate('Verifying APK…'),
      UpdateStage.ready => '${u.latest} · ${translate('Ready to install')}',
      UpdateStage.session => translate('Installation paused during a session'),
      UpdateStage.permission ||
      UpdateStage.denied =>
        translate('Allow this app to install updates'),
      UpdateStage.installing => translate('Preparing installation…'),
      UpdateStage.installed => translate('Update installed'),
      UpdateStage.cancelled => translate('Installation cancelled'),
      UpdateStage.checkError => translate('Could not check for updates'),
      UpdateStage.downloadError => translate('Download interrupted'),
      UpdateStage.invalid => translate('APK verification failed'),
      UpdateStage.expired =>
        translate('Update expired. Check for updates again.'),
      UpdateStage.installError => translate('Could not install the update'),
      UpdateStage.permissionError =>
        translate('Could not open system settings'),
    };

String _details(AndroidUpdateController u) {
  final base = switch (u.stage) {
      UpdateStage.checking ||
      UpdateStage.current ||
      UpdateStage.unavailable =>
        [version, u.arch].where((s) => s.isNotEmpty).join(' · '),
      UpdateStage.available || UpdateStage.ready => [
          '$version → ${u.latest}',
          if (u.total > 0) _size(u.total),
          u.arch
        ].join('  ·  '),
      UpdateStage.downloading => u.total > 0
          ? '${_size(u.received)} / ${_size(u.total)}  ·  ${u.arch}'
          : translate('Getting package information…'),
      UpdateStage.verifying => translate(
          'Checking SHA-256, signing certificate and CPU architecture.'),
      UpdateStage.session => translate(
          'Finish remote sessions and stop screen sharing first. The verified APK is saved.'),
      UpdateStage.permission => translate(
          'In Android settings, allow installs from this source. Return here to confirm the update.'),
      UpdateStage.denied => translate(
          'Permission is still off. Allow this source in Android settings to continue.'),
      UpdateStage.installing => translate(
          'The package is rechecked before Android asks for confirmation.'),
      UpdateStage.installed =>
        translate('Restart the app to use the new version.'),
      UpdateStage.cancelled =>
        translate('The verified APK is saved for later.'),
      UpdateStage.checkError ||
      UpdateStage.downloadError =>
        translate('Check your connection and available storage, then retry.'),
      UpdateStage.invalid => translate(
          'The package did not pass verification. Installation was blocked.'),
      UpdateStage.installError => translate(
          'Check your connection, install permission and free space, then retry.'),
      UpdateStage.permissionError => translate(
          'Allow installs from this app in Android settings, then retry.'),
      _ => '',
    };
  if (_error(u.stage) && u.detail.isNotEmpty) {
    return base.isEmpty ? u.detail : '$base\n${u.detail}';
  }
  return base;
}

bool _error(UpdateStage stage) => const {
      UpdateStage.checkError,
      UpdateStage.downloadError,
      UpdateStage.invalid,
      UpdateStage.installError,
      UpdateStage.permissionError,
      UpdateStage.expired,
    }.contains(stage);

class AndroidUpdateBanner extends StatelessWidget {
  const AndroidUpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final u = androidUpdate;
    final p = ClientPalette.of(context);
    final server = gFFI.serverModel;
    final compact = MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(14) > 17;
    return AnimatedBuilder(
      animation: Listenable.merge([u, server]),
      builder: (context, _) {
        if (!u.showBadge ||
            server.mediaOk ||
            server.clients.any((c) => !c.disconnected)) {
          return const SizedBox.shrink();
        }
        final ready = u.stage == UpdateStage.ready;
        final error = _error(u.stage);
        final fg = error
            ? p.danger
            : ready
                ? p.successFg
                : p.primaryFg;
        final size = [u.arch, if (u.total > 0) _size(u.total)].join(' · ');
        return Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 8),
          child: Material(
            color: error
                ? p.dangerBg
                : ready
                    ? p.successBg
                    : p.primaryBg,
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => showAndroidUpdate(context),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                    start: 14, end: 4, top: 6, bottom: 6),
                child: Row(children: [
                  Icon(
                      error
                          ? Icons.error_outline_rounded
                          : ready
                              ? Icons.verified_outlined
                              : Icons.system_update_alt_rounded,
                      size: 21,
                      color: fg),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(_headline(u),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: p.title)),
                        if (size.isNotEmpty)
                          Text(u.isTransfer ? _details(u) : size,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: p.muted)),
                      ])),
                  if (compact)
                    IconButton(
                        onPressed: () => showAndroidUpdate(context),
                        tooltip: translate('View update'),
                        icon: Icon(Icons.chevron_right_rounded, color: fg))
                  else
                    TextButton(
                        onPressed: () => showAndroidUpdate(context),
                        child: Text(translate('View update'),
                            style: TextStyle(color: fg))),
                  if (u.canDismiss)
                    IconButton(
                        onPressed: u.dismiss,
                        tooltip: translate('Close'),
                        icon: Icon(Icons.close, size: 18, color: p.muted)),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }
}

class AndroidUpdateStatus extends StatelessWidget {
  const AndroidUpdateStatus({super.key, this.permission = false});
  final bool permission;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: androidUpdate,
        builder: (context, _) {
          final u = androidUpdate;
          if (permission) {
            return Text(translate(u.allowed ? 'Allowed' : 'Not allowed'));
          }
          return Text(
              u.stage == UpdateStage.idle
                  ? translate('Manage Android app updates')
                  : _headline(u),
              style: TextStyle(
                  color: u.showBadge
                      ? ClientPalette.of(context).primaryFg
                      : null));
        },
      );
}

bool _sheetVisible = false;

Future<void> showAndroidUpdate(BuildContext context,
    {bool manual = false}) async {
  if (_sheetVisible) return;
  _sheetVisible = true;
  try {
    if (manual) androidUpdate.openManual();
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _UpdateSheet(),
    );
  } finally {
    _sheetVisible = false;
  }
}

class _UpdateSheet extends StatefulWidget {
  const _UpdateSheet();

  @override
  State<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<_UpdateSheet> {
  final u = androidUpdate;
  bool expanded = false;

  void close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    final p = ClientPalette.of(context);
    final height = MediaQuery.sizeOf(context).height;
    final compact = height < 400;
    return Material(
      color: p.surface,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints:
                BoxConstraints(maxHeight: height * (compact ? .98 : .86)),
            child: AnimatedBuilder(
                animation: u,
                builder: (context, _) {
                  final error = _error(u.stage);
                  final verified = u.stage == UpdateStage.ready ||
                      u.stage == UpdateStage.installed;
                  final warn = const {
                    UpdateStage.session,
                    UpdateStage.denied,
                    UpdateStage.permission,
                    UpdateStage.cancelled
                  }.contains(u.stage);
                  final loading = u.requesting ||
                      u.cancelling ||
                      const {
                        UpdateStage.checking,
                        UpdateStage.verifying,
                        UpdateStage.installing,
                      }.contains(u.stage);
                  final details = _details(u);
                  final fg = error
                      ? p.danger
                      : verified
                          ? p.successFg
                          : warn
                              ? p.warningFg
                              : p.primaryFg;
                  return Column(mainAxisSize: MainAxisSize.min, children: [
                    Padding(
                        padding: EdgeInsetsDirectional.fromSTEB(
                            20, compact ? 0 : 8, 8, compact ? 0 : 6),
                        child: Row(children: [
                          Expanded(
                              child: Text(translate('App update'),
                                  style: TextStyle(
                                      color: p.title,
                                      fontSize: 17,
                                      fontWeight: FontWeight.w600))),
                          IconButton(
                              onPressed: close,
                              tooltip: translate('Close'),
                              icon: Icon(Icons.close_rounded, color: p.muted)),
                        ])),
                    Divider(height: 1, color: p.border),
                    Flexible(
                        child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                          20, compact ? 8 : 18, 20, compact ? 4 : 10),
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    width: 44,
                                    height: 44,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(14),
                                        color: error
                                            ? p.dangerBg
                                            : verified
                                                ? p.successBg
                                                : warn
                                                    ? p.warningBg
                                                    : p.primaryBg),
                                    child: loading
                                        ? SizedBox.square(
                                            dimension: 20,
                                            child: CircularProgressIndicator(
                                                color: fg, strokeWidth: 2))
                                        : Icon(
                                            error
                                                ? Icons.error_outline_rounded
                                                : verified
                                                    ? Icons.verified_outlined
                                                    : warn
                                                        ? Icons
                                                            .info_outline_rounded
                                                        : Icons
                                                            .system_update_alt_rounded,
                                            color: fg),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                      child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                        Text(
                                            u.cancelling
                                                ? translate('Cancelling…')
                                                : _headline(u),
                                            style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w600,
                                                color: p.title)),
                                        if (details.isNotEmpty)
                                          Padding(
                                              padding:
                                                  const EdgeInsets.only(top: 5),
                                              child: Text(details,
                                                  style: TextStyle(
                                                      fontSize: 13,
                                                      height: 1.5,
                                                      color: p.muted))),
                                      ])),
                                ]),
                            if (u.isTransfer)
                              Padding(
                                  padding: const EdgeInsets.only(top: 16),
                                  child: LinearProgressIndicator(
                                      value: u.total > 0
                                          ? (u.received / u.total)
                                              .clamp(0.0, 1.0)
                                              .toDouble()
                                          : null,
                                      backgroundColor: p.trackSurface,
                                      color: p.brand,
                                      minHeight: 6,
                                      borderRadius: BorderRadius.circular(6))),
                            if ((u.stage == UpdateStage.available ||
                                    u.stage == UpdateStage.ready) &&
                                u.notes.isNotEmpty)
                              _notes(p),
                          ]),
                    )),
                    Padding(
                        padding: EdgeInsets.fromLTRB(
                            20, compact ? 4 : 10, 20, compact ? 6 : 18),
                        child: _actions(p)),
                  ]);
                }),
          )),
    );
  }

  Widget _notes(ClientPalette p) {
    final content = u.notes
        .replaceAll(RegExp(r'^#{1,6}\s+', multiLine: true), '')
        .replaceAll(RegExp(r'^[-*] ', multiLine: true), '• ')
        .replaceAll('**', '')
        .trim();
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Material(
          color: p.subtleSurface,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            InkWell(
                onTap: () => setState(() => expanded = !expanded),
                child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    child: Row(children: [
                      Expanded(
                          child: Text(translate('Release notes'),
                              style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: p.title))),
                      Icon(expanded ? Icons.expand_less : Icons.expand_more,
                          color: p.muted, size: 22),
                    ]))),
            if (expanded)
              Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                  child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(content,
                          style: TextStyle(
                              fontSize: 13, height: 1.5, color: p.label)))),
          ])),
    );
  }

  Widget _actions(ClientPalette p) {
    Widget actions(String label, VoidCallback primary,
        {String? secondary, VoidCallback? back}) {
      final locked = u.requesting || u.cancelling;
      final shape =
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
      const inset = EdgeInsets.symmetric(horizontal: 8, vertical: 12);
      return Row(children: [
        if (secondary != null) ...[
          Expanded(
              child: TextButton(
                  style: TextButton.styleFrom(
                      backgroundColor: p.subtleSurface,
                      foregroundColor: p.title,
                      shape: shape,
                      padding: inset),
                  onPressed: locked ? null : back ?? close,
                  child:
                      Text(translate(secondary), textAlign: TextAlign.center))),
          const SizedBox(width: 10),
        ],
        Expanded(
            child: FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: p.brand,
                    foregroundColor: Colors.white,
                    shape: shape,
                    padding: inset),
                onPressed: locked ? null : primary,
                child: Text(translate(label), textAlign: TextAlign.center))),
      ]);
    }

    void cancel() {
      unawaited(u.cancel());
      close();
    }

    switch (u.stage) {
      case UpdateStage.checking:
        return actions('Cancel', cancel);
      case UpdateStage.available:
        return actions('Download now', u.download, secondary: 'Later');
      case UpdateStage.downloading:
        return actions('Continue in background', close,
            secondary: 'Cancel download', back: cancel);
      case UpdateStage.verifying:
        return actions('Continue in background', close);
      case UpdateStage.ready:
        return actions('Install update', u.install, secondary: 'Later');
      case UpdateStage.session:
        return actions('Check again', u.install, secondary: 'Later');
      case UpdateStage.denied:
      case UpdateStage.permission:
        return actions(
            'Open settings', () => u.permission(continueInstall: true),
            secondary: 'Cancel');
      case UpdateStage.installing:
        return actions('Close', close);
      case UpdateStage.cancelled:
      case UpdateStage.installError:
      case UpdateStage.permissionError:
        return actions('Retry installation', u.install, secondary: 'Later');
      case UpdateStage.downloadError:
      case UpdateStage.invalid:
        return actions('Download again', u.download, secondary: 'Close');
      case UpdateStage.expired:
      case UpdateStage.checkError:
      case UpdateStage.idle:
        return actions('Check for updates', u.check, secondary: 'Close');
      default:
        return actions('OK', close);
    }
  }
}
