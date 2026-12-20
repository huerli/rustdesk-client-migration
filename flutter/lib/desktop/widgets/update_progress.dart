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

class ToolboxUpdateButton extends StatelessWidget {
  const ToolboxUpdateButton({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final url = stateGlobal.updateUrl.value;
      final available = isToolboxUpdate(url);
      final label = available
          ? '${translate('New version available')} ${bind.mainGetNewVersion()}'
          : translate('Check for updates');
      final color = Theme.of(context).colorScheme.primary;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: available ? color : Theme.of(context).hintColor,
            backgroundColor: available ? color.withOpacity(0.10) : null,
          ),
          icon: Icon(available ? Icons.system_update_alt : Icons.refresh,
              size: 16),
          label: Text(label, textAlign: TextAlign.center),
          onPressed: () => _showToolboxUpdate(context),
        ),
      );
    });
  }
}

Future<Map<String, dynamic>> _checkToolboxUpdate() async {
  final raw = await bind.mainGetCommon(key: 'toolbox-check-update');
  if (raw.startsWith('error:')) throw raw.substring(6);
  return jsonDecode(raw) as Map<String, dynamic>;
}

Future<void> _showToolboxUpdate(BuildContext context) async {
  // Subscribe in the same frame that starts the request, even on a fast error.
  Future<Map<String, dynamic>>? check;
  final selected = await showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, refresh) => FutureBuilder<Map<String, dynamic>>(
        future: check ??= _checkToolboxUpdate(),
        builder: (context, snapshot) {
          final checking = snapshot.connectionState != ConnectionState.done;
          final info = snapshot.data;
          final url = info?['url'] as String? ?? '';
          final available = isToolboxUpdate(url);
          final notes = info?['notes'] as String? ?? '';
          void close() => Navigator.pop(context);
          return CustomAlertDialog(
            title: Text(translate('Check for updates')),
            content: checking
                ? const SizedBox(width: 320, child: LinearProgressIndicator())
                : snapshot.hasError
                    ? Text(snapshot.error.toString())
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${translate('Version')}  v${info?['current_version']}'
                              '${available ? " → v${info?['latest_version']}" : ""}'),
                          const SizedBox(height: 10),
                          Text(translate(available
                              ? 'New version available'
                              : info?['status'] == 'no_release'
                                  ? 'No installer for this platform'
                                  : 'No updates available')),
                          if (available && notes.isNotEmpty)
                            SelectableText(notes).paddingOnly(top: 10),
                        ],
                      ),
            onCancel: close,
            actions: [
              dialogButton('Close', onPressed: close, isOutline: true),
              if (!checking && snapshot.hasError)
                dialogButton('Retry', onPressed: () => refresh(() => check = null)),
              if (!checking && available)
                dialogButton('Download new version',
                    onPressed: () => Navigator.pop(context, url)),
            ],
          );
        },
      ),
    ),
  );
  if (selected != null) await handleUpdate(selected);
}

Future<void> _handleUpdateMe(
    String releasePageUrl, Map<String, dynamic> evt) async {
  platformFFI.unregisterEventHandler(_eventKeyUpdateMe, _eventKeyUpdateMe);
  if (evt.containsKey('error')) {
    _showUpdateError(releasePageUrl, evt['error'] as String);
  } else if (evt['installed'] == true && isToolboxUpdate(releasePageUrl)) {
    stateGlobal.updateUrl.value = '';
    msgBox(gFFI.sessionId, 'custom-nocancel-nook-hasclose', 'Update',
        'Restart the app to use the new version.', '', gFFI.dialogManager);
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
            if (isToolboxUpdate(releasePageUrl)) {
              close();
              return;
            }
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
      isToolboxUpdate(releasePageUrl) ? '' : releasePageUrl, gFFI.dialogManager);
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
    if (isToolboxUpdate(widget.releasePageUrl)) {
      _startToolboxDownload(widget.downloadUrl);
      return;
    }
    platformFFI.registerEventHandler(_eventKeyDownloadNewVersion,
        _eventKeyDownloadNewVersion, handleDownloadNewVersion,
        replace: true);
    bind.mainSetCommon(key: 'download-new-version', value: widget.downloadUrl);
  }

  @override
  void dispose() {
    _cancel();
    if (!isToolboxUpdate(widget.releasePageUrl)) {
      platformFFI.unregisterEventHandler(
          _eventKeyDownloadNewVersion, _eventKeyDownloadNewVersion);
    }
    super.dispose();
  }

  void _cancel() {
    if (_cancelled) return;
    _cancelled = true;
    cancelQueryTimer();
    if (!_downloadFinished && widget.downloadId.value.startsWith('toolbox-')) {
      bind.mainSetCommon(key: 'cancel-downloader', value: widget.downloadId.value);
    }
  }

  Future<void> _startToolboxDownload(String url) async {
    try {
      final id = await bind.mainGetCommon(key: 'toolbox-download-$url');
      if (_cancelled || !mounted) {
        // Cancel can happen before Rust has returned the transfer id.
        if (id.startsWith('toolbox-')) {
          await bind.mainSetCommon(key: 'cancel-downloader', value: id);
        }
        return;
      }
      if (id.startsWith('error:')) {
        _onError(id.substring(6));
        return;
      }
      _startPolling(id);
    } catch (error) {
      if (mounted && !_cancelled) _onError(error.toString());
    }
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
      if (!isToolboxUpdate(releasePageUrl))
        dialogButton('Download', onPressed: jumplink),
      dialogButton('Retry', onPressed: retry),
      dialogButton('Close', onPressed: close),
    ];
    dialogManager.dismissAll();
    dialogManager.show(
      (setState, close, context) => CustomAlertDialog(
        title: null,
        content: SelectionArea(
            child: msgboxContent(msgBoxType, msgBoxTitle,
                isToolboxUpdate(releasePageUrl) ? error : msgBoxText)),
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
        if (!isToolboxUpdate(widget.releasePageUrl)) {
          bind.mainSetCommon(
              key: 'remove-downloader', value: widget.downloadId.value);
        }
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
    final toolbox = isToolboxUpdate(releasePageUrl);
    final value = toolbox ? widget.downloadId.value as String : widget.downloadUrl;
    Future<void> submit() async {
      platformFFI.registerEventHandler(_eventKeyUpdateMe, _eventKeyUpdateMe,
          (evt) => _handleUpdateMe(releasePageUrl, evt),
          replace: true);
      try {
        await bind.mainSetCommon(key: 'update-me', value: value);
      } catch (error) {
        platformFFI.unregisterEventHandler(_eventKeyUpdateMe, _eventKeyUpdateMe);
        _showUpdateError(releasePageUrl, error.toString());
      }
    }

    if (toolbox) {
      gFFI.dialogManager.dismissAll();
      final confirmed = await gFFI.dialogManager.show<bool>(
        (setState, close, context) => CustomAlertDialog(
          title: Text(translate('{$appName} Update')),
          // A new connection can start while this confirmation is open.
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(translate('Install the downloaded update now?')),
              const SizedBox(height: 10),
              Text(translate(
                  'Installing the update will disconnect active remote sessions. Reconnect after the update finishes.')),
            ],
          ),
          onCancel: () => close(false),
          actions: [
            OutlinedButton(
              autofocus: true,
              onPressed: () => close(false),
              child: Text(translate('Cancel')),
            ),
            dialogButton('Install', onPressed: () => close(true)),
          ],
        ),
      );
      if (confirmed == true) {
        await submit();
      } else {
        await bind.mainSetCommon(key: 'cancel-downloader', value: value);
      }
      return;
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
