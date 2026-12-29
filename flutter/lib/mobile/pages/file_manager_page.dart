import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_breadcrumb/flutter_breadcrumb.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:get/get.dart';
import 'package:toggle_switch/toggle_switch.dart';

import '../../common.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/client_palette.dart';
import '../../common/widgets/dialog.dart';
import '../../consts.dart';
import '../../utils/android_documents.dart';

class FileManagerPage extends StatefulWidget {
  FileManagerPage(
      {Key? key,
      required this.id,
      this.loginMethod = '',
      this.password,
      this.isSharedPassword,
      this.forceRelay})
      : super(key: key);
  final String id;
  final String loginMethod;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;

  @override
  State<StatefulWidget> createState() => _FileManagerPageState();
}

enum SelectMode { local, remote, none }

extension SelectModeEq on SelectMode {
  bool eq(bool? currentIsLocal) {
    if (currentIsLocal == null) {
      return false;
    }
    if (currentIsLocal) {
      return this == SelectMode.local;
    } else {
      return this == SelectMode.remote;
    }
  }
}

class _FileManagerPageState extends State<FileManagerPage> {
  final model = gFFI.fileModel;
  final selectMode = SelectMode.none.obs;

  var showLocal = true;

  FileController get currentFileController =>
      showLocal ? model.localController : model.remoteController;
  FileDirectory get currentDir => currentFileController.directory.value;
  DirectoryOptions get currentOptions => currentFileController.options.value;
  final _uniqueKey = UniqueKey();

  Future<T> _runAndroidDocumentPicker<T>(Future<T> Function() action) async {
    gFFI.ffiModel.beginAndroidDocumentPicker();
    try {
      return await action();
    } finally {
      gFFI.ffiModel.endAndroidDocumentPicker();
    }
  }

  Future<void> _importFiles() async {
    var imported = 0;
    var failed = false;
    final importController = currentFileController;
    final importDirectory = currentDir.path;
    final importIsWindows = currentOptions.isWindows;
    try {
      final selectedFiles = await _runAndroidDocumentPicker(() =>
          gFFI.invokeMethodWithResult<List<dynamic>>(
              AndroidChannel.kPickImportFiles));
      if (selectedFiles == null || selectedFiles.isEmpty) return;

      for (final selected in selectedFiles) {
        final uri = (selected as Map<dynamic, dynamic>)['uri'] as String?;
        final selectedName = selected['name'] as String?;
        final name = selectedName?.replaceAll('\\', '/').split('/').last;
        if (uri == null ||
            name == null ||
            !PathUtil.validName(name, importIsWindows)) {
          failed = true;
          continue;
        }
        final destination =
            PathUtil.join(importDirectory, name, importIsWindows);
        var overwrite = false;
        if (await File(destination).exists()) {
          final overwriteResult = await model.showFileConfirmDialog(
              translate('Overwrite'), destination, false, false);
          if (overwriteResult == false) break;
          if (overwriteResult != true) continue;
          overwrite = true;
        }
        try {
          final success = await gFFI.invokeMethod(AndroidChannel.kImportFile,
              {'uri': uri, 'path': destination, 'overwrite': overwrite});
          if (success == true) {
            imported++;
          } else {
            failed = true;
          }
        } catch (e) {
          failed = true;
          debugPrint('Failed to import $name: $e');
        }
      }
    } catch (e) {
      failed = true;
      debugPrint('Failed to select files for import: $e');
    }
    await importController.refresh();
    if (failed) {
      showToast(translate('Failed'));
    } else if (imported > 0) {
      showToast(translate('Successful'));
    }
  }

  Future<void> _changeLocalStorage({required bool workspace}) async {
    try {
      final path = workspace
          ? await AndroidDocuments.workspace()
          : (await AndroidDocuments.selectFolder())?['path'] as String?;
      if (path == null || !mounted) return;
      final previousHome = model.localController.homePath;
      model.localController.homePath = path;
      try {
        if (await model.localController.openDirectory(path, isBack: true)) {
          model.localController.history.clear();
        } else {
          model.localController.homePath = previousHome;
        }
      } catch (_) {
        model.localController.homePath = previousHome;
        rethrow;
      }
    } catch (error) {
      showToast(error.toString());
    }
  }

  Future<void> _exportFile(Entry entry) async {
    try {
      final exported = await _runAndroidDocumentPicker(() =>
          gFFI.invokeMethod(AndroidChannel.kExportFile, {'path': entry.path}));
      if (exported == true) {
        showToast(translate('Successful'));
      }
    } catch (e) {
      debugPrint('Failed to export ${entry.name}: $e');
      showToast(translate('Failed'));
    }
  }

  Future<void> _importFolder() async {
    final importController = currentFileController;
    final importDirectory = currentDir.path;
    final importIsWindows = currentOptions.isWindows;
    try {
      final picked = await _runAndroidDocumentPicker(() =>
          gFFI.invokeMethodWithResult<Map<dynamic, dynamic>>(
              AndroidChannel.kPickImportDirectory));
      if (picked == null || picked.isEmpty) return;
      final uri = picked['uri'] as String?;
      final name =
          (picked['name'] as String?)?.replaceAll('\\', '/').split('/').last;
      if (uri == null ||
          name == null ||
          name == '.' ||
          name == '..' ||
          !PathUtil.validName(name, importIsWindows)) {
        showToast(translate('Failed'));
        return;
      }
      final destination = PathUtil.join(importDirectory, name, importIsWindows);
      final destinationType = await FileSystemEntity.type(destination);
      var overwrite = false;
      if (destinationType == FileSystemEntityType.directory) {
        final overwriteResult = await model.showFileConfirmDialog(
            translate('Overwrite'), destination, false, false);
        if (overwriteResult != true) return;
        overwrite = true;
      } else if (destinationType != FileSystemEntityType.notFound) {
        showToast(translate('Failed'));
        return;
      }
      final success = await gFFI.invokeMethod(AndroidChannel.kImportDirectory,
          {'uri': uri, 'path': destination, 'overwrite': overwrite});
      if (success == true) {
        showToast(translate('Successful'));
      } else {
        showToast(translate('Failed'));
      }
    } catch (e) {
      debugPrint('Failed to import folder: $e');
      showToast(translate('Failed'));
    }
    await importController.refresh();
  }

  Future<void> _exportItems(SelectedItems items) async {
    await _exportPaths(items.items.map((e) => e.path));
  }

  Future<void> _exportLogs() async {
    final String home;
    try {
      home = await AndroidDocuments.workspace();
    } catch (error) {
      showToast(error.toString());
      return;
    }
    final appDir = PathUtil.join(home, appName, false);
    final paths = [
      PathUtil.join(appDir, 'Logs', false),
      PathUtil.join(appDir, 'ScreenRecord', false),
    ].where((p) => File(p).existsSync() || Directory(p).existsSync()).toList();
    await _exportPaths(paths, includeDocumentLogs: true);
  }

  Future<void> _exportPaths(Iterable<String> paths,
      {bool includeDocumentLogs = false}) async {
    try {
      final result = await _runAndroidDocumentPicker(() => gFFI
              .invokeMethodWithResult<Map<dynamic, dynamic>>(
                  AndroidChannel.kExportFiles, {
            'paths': paths.toList(),
            if (includeDocumentLogs) 'documentLogs': true,
          }));
      if (result == null) return;
      final exported = result['exported'] as int? ?? 0;
      final failed = result['failed'] as int? ?? 0;
      if (includeDocumentLogs && exported > 0 && failed > 0) {
        showToast('${translate('Successful')}: $exported, '
            '${translate('Failed')}: $failed');
      } else if (failed > 0 || (includeDocumentLogs && exported == 0)) {
        showToast(translate('Failed'));
      } else if (exported > 0) {
        showToast(translate('Successful'));
      }
    } catch (e) {
      debugPrint('Failed to export paths: $e');
      showToast(translate('Failed'));
    }
  }

  @override
  void initState() {
    super.initState();
    gFFI.start(widget.id,
        isFileTransfer: true,
        loginMethod: widget.loginMethod,
        password: widget.password,
        isSharedPassword: widget.isSharedPassword,
        forceRelay: widget.forceRelay);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      gFFI.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    gFFI.ffiModel.updateEventListener(gFFI.sessionId, widget.id);
    WakelockManager.enable(_uniqueKey);
  }

  @override
  void dispose() {
    model.close().whenComplete(() {
      gFFI.close();
      gFFI.dialogManager.dismissAll();
      WakelockManager.disable(_uniqueKey);
    });
    model.jobController.clear();
    super.dispose();
  }

  bool get _canCreateFolder =>
      currentDir.path.isNotEmpty &&
      (currentDir.path != '/' || (!showLocal && !currentOptions.isWindows));

  void _newFolder() {
    final target = currentFileController;
    final destination = currentDir.path;
    final windows = currentOptions.isWindows;
    if (!_canCreateFolder) return;
    String name = '';
    String? error;
    gFFI.dialogManager.show((redraw, close, context) {
      void create() {
        if (!mounted || name.isEmpty) return;
        if (!PathUtil.validName(name, windows)) {
          redraw(() => error = translate('Invalid folder name'));
          return;
        }
        target.createDir(PathUtil.join(destination, name, windows));
        close();
      }

      return CustomAlertDialog(
        title: Text(translate('Create Folder')),
        content: TextFormField(
          autofocus: true,
          onChanged: (value) {
            name = value;
            if (error != null) redraw(() => error = null);
          },
          decoration: InputDecoration(
              labelText: translate('Please enter the folder name'),
              errorText: error),
        ).workaroundFreezeLinuxMint(),
        actions: [
          dialogButton('Cancel',
              onPressed: () => close(false), isOutline: true),
          dialogButton('OK', onPressed: create),
        ],
      );
    });
  }

  bool _canCancel(JobProgress job) =>
      job.type == JobType.transfer &&
      (job.state == JobState.inProgress ||
          job.state == JobState.paused ||
          job.state == JobState.none);

  Future<void> _cancelTransfer(JobProgress job) async {
    final controller = model.jobController;
    if (!_canCancel(job) || !controller.jobTable.contains(job)) return;
    try {
      await controller.cancelJob(job.id);
      if (!mounted || !_canCancel(job) || !controller.jobTable.contains(job)) {
        return;
      }
      controller.updateJobStatus(job.id, error: 'cancel', state: JobState.done);
    } catch (_) {
      if (mounted) showToast(translate('Failed'));
    }
  }

  String _historyStatus(JobProgress job) {
    if (job.err == 'cancel') return translate('Canceled');
    if (job.state == JobState.paused) return translate('Paused');
    return job.display();
  }

  void _showTransfers() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => SafeArea(child: Obx(() {
        final jobs = model.jobController.jobTable.toList().reversed.toList();
        return ListView.builder(
          shrinkWrap: true,
          itemCount: jobs.length + 1,
          itemBuilder: (context, i) {
            if (i == 0) {
              return ListTile(
                  title: Text(
                      translate(jobs.isEmpty
                          ? 'No transfers yet'
                          : 'Transfer history'),
                      style: const TextStyle(fontWeight: FontWeight.w600)));
            }
            final job = jobs[i - 1];
            final running = job.state == JobState.inProgress;
            final status = _historyStatus(job);
            return ListTile(
              leading: Icon(job.type != JobType.transfer
                  ? Icons.delete_outline_rounded
                  : job.isRemoteToLocal
                      ? Icons.download_rounded
                      : Icons.upload_rounded),
              title: Text(
                  job.jobName.isNotEmpty
                      ? AndroidDocuments.displayPath(job.jobName)
                      : status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
              subtitle: Text(running
                  ? [job.percentText, '${readableFileSize(job.speed)}/s']
                      .join(' · ')
                  : status),
              trailing: !_canCancel(job)
                  ? null
                  : IconButton(
                      tooltip: translate('Cancel'),
                      icon: const Icon(Icons.stop_circle_outlined),
                      onPressed: () => _cancelTransfer(job)),
            );
          },
        );
      })),
    );
  }

  Widget _fileTabs() {
    final p = ClientPalette.of(context);
    Widget tab(bool local) {
      final active = local == showLocal;
      return Semantics(
          selected: active,
          button: true,
          child: InkWell(
            onTap: () => setState(() => showLocal = local),
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                  border: Border(
                      bottom: BorderSide(
                          width: 2,
                          color: active ? p.primaryFg : Colors.transparent))),
              child: Text(translate(local ? 'Local files' : 'Remote files'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      color: active ? p.primaryFg : p.label,
                      fontSize: 14,
                      fontWeight:
                          active ? FontWeight.w600 : FontWeight.normal)),
            ),
          ));
    }

    return SizedBox(
        height: 45,
        child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 7),
            child: Row(children: [tab(true), tab(false)])));
  }

  @override
  Widget build(BuildContext context) => WillPopScope(
      onWillPop: () async {
        if (selectMode.value != SelectMode.none) {
          _clearSelection();
        } else {
          currentFileController.goBack();
        }
        return false;
      },
      child: Scaffold(
        // backgroundColor: MyTheme.grayBg,
        appBar: AppBar(
          leading: Row(children: [
            IconButton(
                icon: Icon(Icons.close),
                onPressed: () => clientClose(gFFI.sessionId, gFFI)),
          ]),
          centerTitle: !isAndroid,
          titleSpacing: isAndroid ? 0 : null,
          bottom: isAndroid
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(45),
                  child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: _fileTabs()))
              : null,
          title: isAndroid
              ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(translate('Transfer file'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w600)),
                  if (MediaQuery.textScalerOf(context).scale(12) < 17)
                    Text(formatID(widget.id),
                        style: TextStyle(
                            fontSize: 12,
                            color: ClientPalette.of(context).muted)),
                ])
              : ToggleSwitch(
                  initialLabelIndex: showLocal ? 0 : 1,
                  activeBgColor: [MyTheme.idColor],
                  inactiveBgColor:
                      Theme.of(context).brightness == Brightness.light
                          ? MyTheme.grayBg
                          : null,
                  inactiveFgColor:
                      Theme.of(context).brightness == Brightness.light
                          ? Colors.black54
                          : null,
                  totalSwitches: 2,
                  minWidth: 100,
                  fontSize: 15,
                  iconSize: 18,
                  labels: [translate("Local"), translate("Remote")],
                  icons: [Icons.phone_android_sharp, Icons.screen_share],
                  onToggle: (index) {
                    final current = showLocal ? 0 : 1;
                    if (index != current) {
                      setState(() => showLocal = !showLocal);
                    }
                  },
                ),
          actions: [
            if (isAndroid)
              Obx(() => IconButton(
                  tooltip: translate('Transfer history'),
                  onPressed: _showTransfers,
                  icon: Badge.count(
                      count: model.jobController.jobTable.length,
                      isLabelVisible: model.jobController.jobTable.isNotEmpty,
                      child: const Icon(Icons.history_rounded)))),
            PopupMenuButton<String>(
                tooltip: translate('More'),
                icon: Icon(Icons.more_vert),
                itemBuilder: (context) {
                  return [
                    if (isAndroid && showLocal) ...[
                      PopupMenuItem(
                        value: 'workspace',
                        child: Row(
                          children: [
                            Icon(Icons.storage_outlined,
                                color: Theme.of(context).iconTheme.color),
                            SizedBox(width: 5),
                            Text(translate('RustDesk storage')),
                          ],
                        ),
                      ),
                      PopupMenuItem(
                        value: 'choose_folder',
                        child: Row(
                          children: [
                            Icon(Icons.folder_open_outlined,
                                color: Theme.of(context).iconTheme.color),
                            SizedBox(width: 5),
                            Text('${translate('Other folders')}…'),
                          ],
                        ),
                      ),
                      const PopupMenuDivider(),
                    ],
                    PopupMenuItem(
                      child: Row(
                        children: [
                          Icon(Icons.refresh,
                              color: Theme.of(context).iconTheme.color),
                          SizedBox(width: 5),
                          Text(translate("Refresh File"))
                        ],
                      ),
                      value: "refresh",
                    ),
                    if (isAndroid && !AndroidDocuments.isPath(currentDir.path))
                      PopupMenuItem(
                        enabled: showLocal && currentDir.path.isNotEmpty,
                        value: "import",
                        child: Row(
                          children: [
                            Icon(Icons.add_to_drive,
                                color: Theme.of(context).iconTheme.color),
                            SizedBox(width: 5),
                            Text(translate("Add"))
                          ],
                        ),
                      ),
                    if (isAndroid && !AndroidDocuments.isPath(currentDir.path))
                      PopupMenuItem(
                        enabled: showLocal && currentDir.path.isNotEmpty,
                        value: "import_folder",
                        child: Row(
                          children: [
                            Icon(Icons.create_new_folder_outlined,
                                color: Theme.of(context).iconTheme.color),
                            SizedBox(width: 5),
                            Text(translate("Import Folder"))
                          ],
                        ),
                      ),
                    if (isAndroid)
                      PopupMenuItem(
                        enabled: showLocal && currentDir.path.isNotEmpty,
                        value: "export_logs",
                        child: Row(
                          children: [
                            Icon(Icons.article_outlined,
                                color: Theme.of(context).iconTheme.color),
                            SizedBox(width: 5),
                            Text(translate("Export Logs"))
                          ],
                        ),
                      ),
                    PopupMenuItem(
                      enabled: currentDir.path != "/",
                      child: Row(
                        children: [
                          Icon(Icons.check,
                              color: Theme.of(context).iconTheme.color),
                          SizedBox(width: 5),
                          Text(translate("Multi Select"))
                        ],
                      ),
                      value: "select",
                    ),
                    PopupMenuItem(
                      enabled: _canCreateFolder,
                      child: Row(
                        children: [
                          Icon(Icons.folder_outlined,
                              color: Theme.of(context).iconTheme.color),
                          SizedBox(width: 5),
                          Text(translate("Create Folder"))
                        ],
                      ),
                      value: "folder",
                    ),
                    PopupMenuItem(
                      enabled: currentDir.path != "/",
                      child: Row(
                        children: [
                          Icon(
                              currentOptions.showHidden
                                  ? Icons.check_box_outlined
                                  : Icons.check_box_outline_blank,
                              color: Theme.of(context).iconTheme.color),
                          SizedBox(width: 5),
                          Text(translate("Show Hidden Files"))
                        ],
                      ),
                      value: "hidden",
                    )
                  ];
                },
                onSelected: (v) {
                  if (v == 'workspace' || v == 'choose_folder') {
                    _changeLocalStorage(workspace: v == 'workspace');
                  } else if (v == "refresh") {
                    currentFileController.refresh();
                  } else if (v == "import") {
                    _importFiles();
                  } else if (v == "import_folder") {
                    _importFolder();
                  } else if (v == "export_logs") {
                    _exportLogs();
                  } else if (v == "select") {
                    _toggleSelection();
                  } else if (v == "folder") {
                    _newFolder();
                  } else if (v == "hidden") {
                    currentFileController.toggleShowHidden();
                  }
                }),
          ],
        ),
        body: showLocal
            ? FileManagerView(
                key: const ValueKey(true),
                controller: model.localController,
                selectMode: selectMode,
                onToggleSelection: _toggleSelection,
              )
            : FileManagerView(
                key: const ValueKey(false),
                controller: model.remoteController,
                selectMode: selectMode,
                onToggleSelection: _toggleSelection,
              ),
        bottomSheet: bottomSheet(),
      ));

  Widget? bottomSheet() {
    return Obx(() {
      final selectedItems = getActiveSelectedItems();
      final jobTable = model.jobController.jobTable;

      final localLabel = selectedItems?.isLocal == null
          ? ""
          : " [${selectedItems!.isLocal ? translate("Local") : translate("Remote")}]";
      if (selectMode.value != SelectMode.none) {
        final selectedItemsLen =
            "${selectedItems?.items.length ?? 0} ${translate("items")}";
        if (selectedItems == null ||
            selectedItems.items.isEmpty ||
            selectMode.value.eq(showLocal)) {
          return BottomSheetBody(
              leading: Icon(Icons.check),
              title: translate("Selected"),
              text: selectedItemsLen + localLabel,
              onCanceled: _clearSelection,
              actions: [
                if (isAndroid &&
                    !AndroidDocuments.isPath(currentDir.path) &&
                    selectedItems?.isLocal == true &&
                    selectedItems?.items.isNotEmpty == true) ...[
                  if (selectedItems!.items.length == 1 &&
                      selectedItems.items.single.isFile)
                    IconButton(
                      tooltip: translate("Save as"),
                      icon: Icon(Icons.save_alt),
                      onPressed: () => _exportFile(selectedItems.items.single),
                    )
                  else
                    IconButton(
                      tooltip: translate("Export"),
                      icon: Icon(Icons.drive_folder_upload),
                      onPressed: () => _exportItems(selectedItems),
                    ),
                ],
                IconButton(
                  icon: Icon(Icons.compare_arrows),
                  onPressed: () => setState(() => showLocal = !showLocal),
                ),
                IconButton(
                  icon: Icon(Icons.delete_forever),
                  onPressed: selectedItems != null
                      ? () async {
                          if (selectedItems.items.isNotEmpty) {
                            await currentFileController
                                .removeAction(selectedItems);
                            if (mounted) _clearSelection();
                          }
                        }
                      : null,
                )
              ]);
        } else {
          return BottomSheetBody(
              leading: Icon(Icons.input),
              title: translate("Paste here?"),
              text: selectedItemsLen + localLabel,
              onCanceled: _clearSelection,
              actions: [
                IconButton(
                  icon: Icon(Icons.compare_arrows),
                  onPressed: () => setState(() => showLocal = !showLocal),
                ),
                IconButton(
                  icon: Icon(Icons.paste),
                  onPressed: () {
                    final otherSide = showLocal
                        ? model.remoteController
                        : model.localController;
                    final thisSideData =
                        DirectoryData(currentDir, currentOptions);
                    otherSide.sendFiles(selectedItems, thisSideData);
                    _clearSelection();
                  },
                )
              ]);
        }
      }

      // Completed tasks remain in history without blocking the next selection.
      final running = jobTable.firstWhereOrNull((job) =>
          job.state == JobState.inProgress &&
          (!isAndroid || job.type == JobType.transfer));
      if (jobTable.isEmpty || (isAndroid && running == null)) {
        if (!isAndroid) return Offstage();
        return SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(children: [
                Flexible(
                    child: OutlinedButton.icon(
                        onPressed: _canCreateFolder ? _newFolder : null,
                        icon: const Icon(Icons.create_new_folder_outlined,
                            size: 18),
                        label: Text(translate('Create Folder'),
                            overflow: TextOverflow.ellipsis, maxLines: 1))),
                const SizedBox(width: 10),
                Expanded(
                    child: FilledButton(
                        onPressed: currentDir.entries.isEmpty
                            ? null
                            : _toggleSelection,
                        child: Text(translate('Select files'),
                            overflow: TextOverflow.ellipsis, maxLines: 1))),
              ]),
            ));
      }

      final activeJob = running ?? jobTable.last;
      switch (activeJob.state) {
        case JobState.inProgress:
          return BottomSheetBody(
            leading: CircularProgressIndicator(),
            title: translate("Waiting"),
            text: "${readableFileSize(activeJob.speed)}/s",
            onCanceled: () {
              if (isAndroid) {
                _cancelTransfer(activeJob);
              } else {
                model.jobController.cancelJob(activeJob.id);
                jobTable.clear();
              }
            },
          );
        case JobState.done:
          return BottomSheetBody(
            leading: Icon(Icons.check),
            title: "${translate("Successful")}!",
            text: activeJob.display(),
            onCanceled: () => jobTable.clear(),
          );
        case JobState.error:
          return BottomSheetBody(
            leading: Icon(Icons.error),
            title: "${translate("Error")}!",
            text: "",
            onCanceled: () => jobTable.clear(),
          );
        case JobState.none:
          break;
        case JobState.paused:
          // TODO: Handle this case.
          break;
      }
      return Offstage();
    });
  }

  void _clearSelection() {
    selectMode.value = SelectMode.none;
    model.localController.selectedItems.clear();
    model.remoteController.selectedItems.clear();
  }

  void _toggleSelection([Entry? initial]) {
    final entering = selectMode.value == SelectMode.none;
    _clearSelection();
    if (!entering) return;
    if (initial != null) currentFileController.selectedItems.add(initial);
    selectMode.value = showLocal ? SelectMode.local : SelectMode.remote;
  }

  SelectedItems? getActiveSelectedItems() {
    // Switching tabs changes the destination, not the selection owner.
    final selected = switch (selectMode.value) {
      SelectMode.local => model.localController.selectedItems,
      SelectMode.remote => model.remoteController.selectedItems,
      SelectMode.none => null,
    };
    return selected == null || selected.items.isEmpty ? null : selected;
  }
}

class FileManagerView extends StatefulWidget {
  final FileController controller;
  final Rx<SelectMode> selectMode;
  final void Function([Entry? initial]) onToggleSelection;

  FileManagerView(
      {super.key,
      required this.controller,
      required this.selectMode,
      required this.onToggleSelection});

  @override
  State<StatefulWidget> createState() => _FileManagerViewState();
}

class _FileManagerViewState extends State<FileManagerView> {
  StreamSubscription<FileDirectory>? _directorySubscription;
  Timer? _scrollDelay;
  final _listScrollController = ScrollController();
  final _breadCrumbScroller = ScrollController();
  late final ascending = Rx<bool>(controller.sortAscending);

  bool get isLocal => widget.controller.isLocal;
  FileController get controller => widget.controller;
  SelectedItems get _selectedItems => widget.controller.selectedItems;

  @override
  void initState() {
    super.initState();
    _directorySubscription =
        controller.directory.listen((e) => breadCrumbScrollToEnd());
    breadCrumbScrollToEnd();
  }

  @override
  void dispose() {
    _directorySubscription?.cancel();
    _scrollDelay?.cancel();
    _listScrollController.dispose();
    _breadCrumbScroller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      headTools(),
      Expanded(child: Obx(() {
        final entries = controller.directory.value.entries;
        // Lazy row builders run after Obx stops collecting dependencies.
        final showCheckBox = widget.selectMode.value.eq(isLocal);
        final checked =
            showCheckBox ? _selectedItems.items.toSet() : const <Entry>{};
        return ListView.builder(
          controller: _listScrollController,
          itemCount: entries.length + 1,
          itemBuilder: (context, index) {
            if (index >= entries.length) {
              return listTail();
            }
            final selected = checked.contains(entries[index]);
            final sizeStr = entries[index].isFile
                ? readableFileSize(entries[index].size.toDouble())
                : "";

            final p = ClientPalette.of(context);
            return Material(
              color: selected ? p.primaryBg : p.surface,
              shape: Border(bottom: BorderSide(color: p.border)),
              child: ListTile(
                leading: entries[index].isDrive
                    ? Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Image(
                            image: iconHardDrive,
                            fit: BoxFit.scaleDown,
                            color: Theme.of(context)
                                .iconTheme
                                .color
                                ?.withOpacity(0.7)))
                    : Icon(
                        entries[index].isFile
                            ? Icons.feed_outlined
                            : Icons.folder,
                        color: entries[index].isFile ? p.label : p.primaryFg,
                        size: 23),
                title: Text(entries[index].name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontWeight: FontWeight.w500,
                        fontSize: 15,
                        color: p.title)),
                selected: selected,
                subtitle: entries[index].isDrive
                    ? null
                    : Text(
                        "${entries[index].lastModified().toString().replaceAll(".000", "")}   $sizeStr",
                        style: TextStyle(fontSize: 12, color: MyTheme.darkGray),
                      ),
                trailing: entries[index].isDrive
                    ? null
                    : showCheckBox
                        ? Checkbox(
                            value: selected,
                            onChanged: (v) {
                              if (v == null) return;
                              if (v && !selected) {
                                _selectedItems.add(entries[index]);
                              } else if (!v && selected) {
                                _selectedItems.remove(entries[index]);
                              }
                            })
                        : PopupMenuButton<String>(
                            tooltip: "",
                            icon: Icon(Icons.more_vert),
                            itemBuilder: (context) {
                              return [
                                PopupMenuItem(
                                  child: Text(translate("Delete")),
                                  value: "delete",
                                ),
                                PopupMenuItem(
                                  child: Text(translate("Multi Select")),
                                  value: "multi_select",
                                ),
                                PopupMenuItem(
                                  child: Text(translate("Properties")),
                                  value: "properties",
                                  enabled: false,
                                ),
                                if (!entries[index].isDrive &&
                                    versionCmp(gFFI.ffiModel.pi.version,
                                            "1.3.0") >=
                                        0)
                                  PopupMenuItem(
                                    child: Text(translate("Rename")),
                                    value: "rename",
                                  )
                              ];
                            },
                            onSelected: (v) {
                              if (v == "delete") {
                                final items = SelectedItems(isLocal: isLocal);
                                items.add(entries[index]);
                                controller.removeAction(items);
                              } else if (v == "multi_select") {
                                widget.onToggleSelection();
                              } else if (v == "rename") {
                                controller.renameAction(
                                    entries[index], isLocal);
                              }
                            }),
                onTap: () {
                  if (showCheckBox) {
                    if (selected) {
                      _selectedItems.remove(entries[index]);
                    } else {
                      _selectedItems.add(entries[index]);
                    }
                    return;
                  }
                  if (entries[index].isDirectory || entries[index].isDrive) {
                    controller.openDirectory(entries[index].path);
                  } else if (isAndroid &&
                      widget.selectMode.value == SelectMode.none) {
                    widget.onToggleSelection(entries[index]);
                  }
                },
                onLongPress: entries[index].isDrive
                    ? null
                    : () => widget.onToggleSelection(entries[index]),
              ),
            );
          },
        );
      }))
    ]);
  }

  void breadCrumbScrollToEnd() {
    _scrollDelay?.cancel();
    _scrollDelay = Timer(const Duration(milliseconds: 200), () {
      if (mounted && _breadCrumbScroller.hasClients) {
        _breadCrumbScroller.animateTo(
            _breadCrumbScroller.position.maxScrollExtent,
            duration: Duration(milliseconds: 200),
            curve: Curves.fastLinearToSlowEaseIn);
      }
    });
  }

  Widget headTools() => Container(
      color: ClientPalette.of(context).subtleSurface,
      padding: const EdgeInsetsDirectional.only(start: 12),
      child: Row(
        children: [
          Expanded(child: Obx(() {
            final home = controller.options.value.home;
            final isWindows = controller.options.value.isWindows;
            return BreadCrumb(
              items: getPathBreadCrumbItems(controller.shortPath, isWindows,
                  () => controller.goToHomeDirectory(), (list) {
                var path = "";
                if (home.startsWith(list[0])) {
                  // absolute path
                  for (var item in list) {
                    path = PathUtil.join(path, item, isWindows);
                  }
                } else {
                  path += home;
                  for (var item in list) {
                    path = PathUtil.join(path, item, isWindows);
                  }
                }
                controller.openDirectory(path);
              }),
              divider: Icon(Icons.chevron_right),
              overflow: ScrollableOverflow(controller: _breadCrumbScroller),
            );
          })),
          Row(
            children: [
              IconButton(
                icon: Icon(Icons.arrow_back),
                onPressed: controller.goBack,
              ),
              IconButton(
                tooltip: translate("Parent directory"),
                icon: Icon(Icons.arrow_upward),
                onPressed: controller.goToParentDirectory,
              ),
              PopupMenuButton<SortBy>(
                  tooltip: "",
                  icon: Icon(Icons.sort),
                  itemBuilder: (context) {
                    return SortBy.values
                        .map((e) => PopupMenuItem(
                              child: Text(translate(e.toString())),
                              value: e,
                            ))
                        .toList();
                  },
                  onSelected: (sortBy) {
                    // If selecting the same sort option, flip the order
                    // If selecting a different sort option, use ascending order
                    if (controller.sortBy.value == sortBy) {
                      ascending.value = !controller.sortAscending;
                    } else {
                      ascending.value = true;
                    }
                    controller.changeSortStyle(sortBy,
                        ascending: ascending.value);
                  }),
            ],
          )
        ],
      ));

  Widget listTail() => Obx(() => Container(
        height: 100,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(30, 5, 30, 0),
              child: Text(
                AndroidDocuments.displayPath(controller.directory.value.path),
                style: TextStyle(color: MyTheme.darkGray),
              ),
            ),
            Padding(
              padding: EdgeInsets.all(2),
              child: Text(
                "${translate("Total")}: ${controller.directory.value.entries.length} ${translate("items")}",
                style: TextStyle(color: MyTheme.darkGray),
              ),
            )
          ],
        ),
      ));

  List<BreadCrumbItem> getPathBreadCrumbItems(String shortPath, bool isWindows,
      void Function() onHome, void Function(List<String>) onPressed) {
    final list = PathUtil.split(shortPath, isWindows);
    final breadCrumbList = [
      BreadCrumbItem(
          content: IconButton(
        icon: Icon(Icons.home_filled),
        onPressed: onHome,
      ))
    ];
    breadCrumbList.addAll(list.asMap().entries.map((e) => BreadCrumbItem(
        content: TextButton(
            child: Text(e.value),
            style:
                ButtonStyle(minimumSize: MaterialStateProperty.all(Size(0, 0))),
            onPressed: () => onPressed(list.sublist(0, e.key + 1))))));
    return breadCrumbList;
  }
}

class BottomSheetBody extends StatelessWidget {
  BottomSheetBody(
      {required this.leading,
      required this.title,
      required this.text,
      this.onCanceled,
      this.actions});

  final Widget leading;
  final String title;
  final String text;
  final VoidCallback? onCanceled;
  final List<IconButton>? actions;

  @override
  BottomSheet build(BuildContext context) {
    // ignore: no_leading_underscores_for_local_identifiers
    final _actions = actions ?? [];
    return BottomSheet(
      builder: (BuildContext context) {
        final mediaQuery = MediaQuery.of(context);
        final view = View.maybeOf(context);
        final viewBottomPadding = view != null && view.devicePixelRatio > 0
            ? view.padding.bottom / view.devicePixelRatio
            : 0.0;
        final bottomInset = mediaQuery.padding.bottom > viewBottomPadding
            ? mediaQuery.padding.bottom
            : viewBottomPadding;
        return Container(
            decoration: BoxDecoration(
                color: ClientPalette.of(context).primaryBg,
                borderRadius: BorderRadius.vertical(top: Radius.circular(10))),
            child: SafeArea(
              top: false,
              minimum: EdgeInsets.only(bottom: bottomInset),
              child: Container(
                height: 65,
                alignment: Alignment.centerLeft,
                padding: EdgeInsets.symmetric(horizontal: 15),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          leading,
                          SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 18)),
                                Text(text,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        TextStyle(fontSize: 14)) // TODO color
                              ],
                            ),
                          )
                        ],
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ..._actions,
                        IconButton(
                          icon: Icon(Icons.cancel_outlined),
                          onPressed: onCanceled,
                        ),
                      ],
                    )
                  ],
                ),
              ),
            ));
      },
      onClosing: () {},
      // backgroundColor: MyTheme.grayBg,
      enableDrag: false,
    );
  }
}
