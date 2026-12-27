import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

const _eventKeyUpdateMe = 'update-me';

bool isToolboxUpdate(String url) => url.startsWith(
    'https://64.81.112.231:9443/rustdesk-client-migration/releases/');

class ToolboxUpdateButton extends StatefulWidget {
  const ToolboxUpdateButton({
    super.key,
    this.compact = false,
    this.iconOnly = false,
  });

  final bool compact;
  final bool iconOnly;

  @override
  State<ToolboxUpdateButton> createState() => _ToolboxUpdateButtonState();
}

class _ToolboxUpdateButtonState extends State<ToolboxUpdateButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final height = widget.compact ? 28.0 : 32.0;

    return Obx(() {
      final url = stateGlobal.updateUrl.value;
      final available = isToolboxUpdate(url);
      final newVer =
          bind.mainGetNewVersion().replaceFirst(RegExp(r'^[vV]+'), '');
      final tooltipText = available
          ? '${translate('New version available')}${newVer.isNotEmpty ? ' v$newVer' : ''}'
          : translate('Check for updates');
      final label = widget.compact
          ? (available
              ? (newVer.isNotEmpty ? 'v$newVer' : translate('Update'))
              : translate('Check for updates'))
          : tooltipText;

      final Color bg;
      final Color border;
      final Color fg;
      final Color iconColor;
      if (available) {
        if (isDark) {
          bg = _hover ? const Color(0x472563EB) : const Color(0x332563EB);
          border = const Color(0x663B82F6);
          fg = const Color(0xFF93C5FD);
        } else {
          bg = _hover ? const Color(0xFFDBEAFE) : const Color(0xFFEFF6FF);
          border = const Color(0xFF93C5FD);
          fg = const Color(0xFF1D4ED8);
        }
        iconColor = fg;
      } else {
        if (isDark) {
          bg = _hover ? const Color(0xFF252E3F) : const Color(0xFF181E29);
          border = _hover ? const Color(0xFF3B4963) : const Color(0xFF283040);
          fg = _hover ? Colors.white : const Color(0xFFCBD5E1);
          iconColor =
              _hover ? const Color(0xFF60A5FA) : const Color(0xFF94A3B8);
        } else {
          bg = _hover ? const Color(0xFFEEF2F7) : Colors.white;
          border = _hover ? const Color(0xFFCBD5E1) : const Color(0xFFE2E8F0);
          fg = _hover ? const Color(0xFF0F172A) : const Color(0xFF334155);
          iconColor =
              _hover ? const Color(0xFF2563EB) : const Color(0xFF64748B);
        }
      }

      final icon = Icon(
        available ? Icons.system_update_alt_rounded : Icons.refresh_rounded,
        size: widget.compact ? 13.5 : 15,
        color: iconColor,
      );

      return Tooltip(
        message: tooltipText,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: Container(
            width: widget.iconOnly ? (widget.compact ? 28.0 : 32.0) : null,
            height: height,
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
                onTap: () => _showToolboxUpdate(context),
                child: widget.iconOnly
                    ? Center(child: icon)
                    : Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: widget.compact ? 8 : 12,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            icon,
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: widget.compact ? 11.5 : 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: fg,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ),
        ),
      );
    });
  }
}

Future<void> _showToolboxUpdate(BuildContext context) async {
  final dark = Theme.of(context).brightness == Brightness.dark;
  try {
    final result = await bind.mainGetCommon(
        key: dark
            ? 'toolbox-update-dialog-dark'
            : 'toolbox-update-dialog-light');
    if (result.startsWith('error:')) {
      _showUpdateError('', result.substring(6));
    }
  } catch (error) {
    _showUpdateError('', error.toString());
  }
}

Future<void> _handleUpdateMe(
    String releasePageUrl, Map<String, dynamic> evt) async {
  platformFFI.unregisterEventHandler(_eventKeyUpdateMe, _eventKeyUpdateMe);
  if (evt.containsKey('error')) {
    _showUpdateError(releasePageUrl, evt['error'] as String);
  }
}

Future<void> handleUpdate(String releasePageUrl) async {
  final dialogClosed = _showVerifyingUpdate();
  final String? downloadUrl;
  try {
    downloadUrl = await waitForUpdateVerification(
      bind.mainGetCommon(key: 'verified-download-url-$releasePageUrl'),
      dialogClosed,
    );
  } catch (error) {
    _showUpdateError(releasePageUrl, error.toString());
    return;
  }
  if (downloadUrl == null) {
    return;
  }
  final verifiedDownloadUrl = downloadUrl;
  if (downloadUrl.startsWith('error:')) {
    _showUpdateError(releasePageUrl, downloadUrl.replaceFirst('error:', ''));
    return;
  }

  SimpleWrapper downloadId = SimpleWrapper('');
  SimpleWrapper<VoidCallback> onCanceled = SimpleWrapper(() {});
  gFFI.dialogManager.dismissAll();
  gFFI.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
        title: Text(translate('Downloading {$appName}')),
        content: UpdateProgress(
                releasePageUrl, verifiedDownloadUrl, downloadId, onCanceled)
            .marginSymmetric(horizontal: 8)
            .paddingOnly(top: 12),
        actions: [
          dialogButton('Cancel', onPressed: () async {
            onCanceled.value();
            await bind.mainSetCommon(
                key: 'cancel-downloader', value: downloadId.value);
            // Wait for the downloader to be removed.
            for (int i = 0; i < 10; i++) {
              await Future.delayed(const Duration(milliseconds: 300));
              final isCanceled = 'error:Downloader not found' ==
                  await bind.mainGetCommon(
                      key: 'download-data-${downloadId.value}');
              if (isCanceled) {
                break;
              }
            }
            close();
          }, isOutline: true),
        ]);
  });
}

Future<T?> waitForUpdateVerification<T extends Object>(
  Future<T> verification,
  Future<void> dialogClosed,
) async {
  final dialogClosedMarker = Object();
  final result = await Future.any<Object>([
    verification.then<Object>((value) => value),
    dialogClosed.then<Object>((_) => dialogClosedMarker),
  ]);
  return identical(result, dialogClosedMarker) ? null : result as T;
}

Future<void> _showVerifyingUpdate() async {
  gFFI.dialogManager.dismissAll();
  await gFFI.dialogManager.show<void>(
    (setState, close, context) => CustomAlertDialog(
      title: Text(translate('Preparing for installation ...')),
      content: const LinearProgressIndicator(),
      actions: [
        dialogButton('Close', onPressed: close, isOutline: true),
      ],
      onCancel: close,
    ),
    tag: 'verifying-update',
  );
}

void _showUpdateError(String releasePageUrl, String error) {
  debugPrint('Update error: $error');
  gFFI.dialogManager.dismissAll();
  msgBox(gFFI.sessionId, 'custom-nocancel-nook-hasclose', 'Error', error,
      releasePageUrl, gFFI.dialogManager);
}

class UpdateProgress extends StatefulWidget {
  final String releasePageUrl;
  final String downloadUrl;
  final SimpleWrapper downloadId;
  final SimpleWrapper onCanceled;
  UpdateProgress(
      this.releasePageUrl, this.downloadUrl, this.downloadId, this.onCanceled,
      {Key? key})
      : super(key: key);

  @override
  State<UpdateProgress> createState() => UpdateProgressState();
}

class UpdateProgressState extends State<UpdateProgress> {
  Timer? _timer;
  int? _totalSize;
  int _downloadedSize = 0;
  bool _downloadFinished = false;
  bool _cancelled = false;
  int _getDataFailedCount = 0;
  final String _eventKeyDownloadNewVersion = 'download-new-version';

  @override
  void initState() {
    super.initState();
    widget.onCanceled.value = _cancel;
    platformFFI.registerEventHandler(_eventKeyDownloadNewVersion,
        _eventKeyDownloadNewVersion, handleDownloadNewVersion,
        replace: true);
    bind.mainSetCommon(key: 'download-new-version', value: widget.downloadUrl);
  }

  @override
  void dispose() {
    _cancel();
    platformFFI.unregisterEventHandler(
        _eventKeyDownloadNewVersion, _eventKeyDownloadNewVersion);
    super.dispose();
  }

  void _cancel() {
    if (_cancelled) return;
    _cancelled = true;
    cancelQueryTimer();
  }

  void _startPolling(String id) {
    cancelQueryTimer();
    widget.downloadId.value = id;
    _timer = Timer.periodic(const Duration(milliseconds: 300), (timer) {
      _updateDownloadData();
    });
  }

  void cancelQueryTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> handleDownloadNewVersion(Map<String, dynamic> evt) async {
    if (!mounted || _cancelled) return;
    if (evt.containsKey('id')) {
      _startPolling(evt['id'] as String);
    } else {
      if (evt.containsKey('error')) {
        _onError(evt['error'] as String);
      } else {
        // unreachable
        _onError('$evt');
      }
    }
  }

  void _onError(String error) {
    cancelQueryTimer();

    debugPrint('Download new version error: $error');
    final msgBoxType = 'custom-nocancel-nook-hasclose';
    final msgBoxTitle = 'Error';
    final msgBoxText = 'download-new-version-failed-tip';
    final dialogManager = gFFI.dialogManager;
    final releasePageUrl = widget.releasePageUrl;

    close() {
      dialogManager.dismissAll();
    }

    jumplink() {
      launchUrl(Uri.parse(releasePageUrl));
      dialogManager.dismissAll();
    }

    retry() {
      dialogManager.dismissAll();
      handleUpdate(releasePageUrl);
    }

    final List<Widget> buttons = [
      dialogButton('Close', onPressed: close, isOutline: true),
      dialogButton('Retry', onPressed: retry, isOutline: true),
      dialogButton('Download', onPressed: jumplink),
    ];
    dialogManager.dismissAll();
    dialogManager.show(
      (setState, close, context) => CustomAlertDialog(
        title: null,
        content: SelectionArea(
            child: msgboxContent(msgBoxType, msgBoxTitle, msgBoxText)),
        actions: buttons,
      ),
      tag: '$msgBoxType-$msgBoxTitle-$msgBoxTitle',
    );
  }

  void _updateDownloadData() {
    String err = '';
    String downloadData =
        bind.mainGetCommonSync(key: 'download-data-${widget.downloadId.value}');
    if (downloadData.startsWith('error:')) {
      err = downloadData.substring('error:'.length);
    } else {
      try {
        jsonDecode(downloadData).forEach((key, value) {
          if (key == 'total_size') {
            if (value != null && value is int) {
              _totalSize = value;
            }
          } else if (key == 'downloaded_size') {
            _downloadedSize = value as int;
          } else if (key == 'finished') {
            _downloadFinished = value as bool;
          } else if (key == 'error') {
            if (value != null) {
              err = value.toString();
            }
          }
        });
      } catch (e) {
        _getDataFailedCount += 1;
        debugPrint(
            'Failed to get download data ${widget.downloadUrl}, error $e');
        if (_getDataFailedCount > 3) {
          err = e.toString();
        }
      }
    }
    if (err != '') {
      _onError(err);
    } else {
      if (_downloadFinished &&
          _totalSize != null &&
          _downloadedSize >= _totalSize!) {
        cancelQueryTimer();
        bind.mainSetCommon(
            key: 'remove-downloader', value: widget.downloadId.value);
        if (_totalSize == 0) {
          _onError('The download file size is 0.');
        } else {
          setState(() {});
          updateMsgBox();
        }
      } else {
        setState(() {});
      }
    }
  }

  Future<void> updateMsgBox() async {
    final releasePageUrl = widget.releasePageUrl;
    Future<void> submit() async {
      platformFFI.registerEventHandler(_eventKeyUpdateMe, _eventKeyUpdateMe,
          (evt) => _handleUpdateMe(releasePageUrl, evt),
          replace: true);
      try {
        await bind.mainSetCommon(key: 'update-me', value: widget.downloadUrl);
      } catch (error) {
        platformFFI.unregisterEventHandler(
            _eventKeyUpdateMe, _eventKeyUpdateMe);
        _showUpdateError(releasePageUrl, error.toString());
      }
    }

    msgBox(
      gFFI.sessionId,
      'custom-nocancel',
      '{$appName} Update',
      '{$appName}-to-update-tip',
      '',
      gFFI.dialogManager,
      onSubmit: submit,
      submitTimeout: 5,
    );
  }

  @override
  Widget build(BuildContext context) {
    getValue() => _totalSize == null
        ? 0.0
        : (_totalSize == 0 ? 1.0 : _downloadedSize / _totalSize!);
    return LinearProgressIndicator(
      value: getValue(),
      minHeight: 20,
      borderRadius: BorderRadius.circular(5),
      backgroundColor: Colors.grey[300],
      valueColor: const AlwaysStoppedAnimation<Color>(Colors.blue),
    );
  }
}
