import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/desktop/widgets/dragable_divider.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_breadcrumb/flutter_breadcrumb.dart';
import 'package:flutter_hbb/desktop/widgets/list_search_action_listener.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:get/get.dart';
import 'package:flutter_hbb/web/dummy.dart'
    if (dart.library.html) 'package:flutter_hbb/web/web_unique.dart';

import '../../consts.dart';
import '../../common.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../capylink_ui/file_transfer.dart';
import '../capylink_ui/main_window.dart';
import '../capylink_ui/menu.dart';
import '../widgets/popup_menu.dart';

/// status of location bar
enum LocationStatus {
  /// normal bread crumb bar
  bread,

  /// show path text field
  pathLocation,

  /// show file search bar text field
  fileSearchBar
}

class FileManagerPage extends StatefulWidget {
  FileManagerPage(
      {Key? key,
      required this.id,
      required this.password,
      this.loginMethod = '',
      required this.isSharedPassword,
      this.tabController,
      this.connToken,
      this.forceRelay})
      : super(key: key);
  final String id;
  final String? password;
  final String loginMethod;
  final bool? isSharedPassword;
  final bool? forceRelay;
  final String? connToken;
  final DesktopTabController? tabController;
  final SimpleWrapper<State<FileManagerPage>?> _lastState = SimpleWrapper(null);

  FFI get ffi => (_lastState.value! as _FileManagerPageState)._ffi;

  @override
  State<StatefulWidget> createState() {
    final state = _FileManagerPageState();
    _lastState.value = state;
    return state;
  }
}

class _FileManagerPageState extends State<FileManagerPage>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  final _dropMaskVisible = false.obs;
  final _overlayKeyState = OverlayKeyState();
  final _uniqueKey = UniqueKey();

  late FFI _ffi;

  FileModel get model => _ffi.fileModel;
  JobController get jobController => model.jobController;

  @override
  void initState() {
    super.initState();
    _ffi = FFI(null);
    _ffi.fileModel.restoreSortStyle();
    _ffi.start(widget.id,
        isFileTransfer: true,
        password: widget.password,
        loginMethod: widget.loginMethod,
        isSharedPassword: widget.isSharedPassword,
        connToken: widget.connToken,
        forceRelay: widget.forceRelay);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ffi.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    Get.put<FFI>(_ffi, tag: 'ft_${widget.id}');
    WakelockManager.enable(_uniqueKey);
    if (isWeb) {
      _ffi.ffiModel.updateEventListener(_ffi.sessionId, widget.id);
    }
    _ffi.dialogManager.setOverlayState(_overlayKeyState);
    // Call onSelected in post frame callback, since we cannot guarantee that the callback will not call setState.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.tabController?.onSelected?.call(widget.id);
    });
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    model.close().whenComplete(() {
      _ffi.close();
      _ffi.dialogManager.dismissAll();
      WakelockManager.disable(_uniqueKey);
      Get.delete<FFI>(tag: 'ft_${widget.id}');
    });
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      jobController.jobTable.refresh();
    }
  }

  Widget willPopScope(Widget child) {
    if (isWeb) {
      return WillPopScope(
        onWillPop: () async {
          clientClose(_ffi.sessionId, _ffi);
          return false;
        },
        child: child,
      );
    } else {
      return child;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Overlay(key: _overlayKeyState.key, initialEntries: [
      OverlayEntry(builder: (context) {
        final palette = CapyLinkMenu(context);
        return willPopScope(Scaffold(
          backgroundColor:
              palette.dark ? const Color(0xff191b20) : Colors.white,
          body: Row(children: [
            if (!isWeb) ...[
              Expanded(
                  flex: 3, child: FileManagerView(model.localController, _ffi)),
              VerticalDivider(width: 1, color: palette.border),
            ],
            Expanded(flex: 3, child: dropArea(palette)),
            VerticalDivider(width: 1, color: palette.border),
            Expanded(flex: 2, child: transferQueue(context, jobController)),
          ]),
        ));
      })
    ]);
  }

  Widget dropArea(CapyLinkMenu palette) {
    final target = model.remoteController;
    final files = FileManagerView(target, _ffi);
    if (isWeb) return files;
    bool canDrop() =>
        target.directory.value.path.isNotEmpty && _ffi.ffiModel.pi.isSet.value;
    return DropTarget(
      onDragDone: (details) {
        _dropMaskVisible.value = false;
        if (!canDrop()) return;
        final items = SelectedItems(isLocal: true);
        for (final file in details.files) {
          final stat = FileStat.statSync(file.path);
          if (stat.type == FileSystemEntityType.notFound) {
            showToast(translate('Failed'));
            return;
          }
          final dir = stat.type == FileSystemEntityType.directory;
          items.add(Entry()
            ..path = file.path
            ..name = file.name
            ..entryType = dir ? 1 : 4
            ..size = dir ? 0 : stat.size);
        }
        model.localController.sendFiles(items, target.directoryData());
      },
      onDragEntered: (_) => _dropMaskVisible.value = canDrop(),
      onDragExited: (_) => _dropMaskVisible.value = false,
      child: Stack(fit: StackFit.expand, children: [
        files,
        Obx(() => !_dropMaskVisible.value
            ? const SizedBox.shrink()
            : IgnorePointer(
                child: Container(
                margin: const EdgeInsets.all(8),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                    color: palette.surface.color!.withAlpha(235),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: palette.accent, width: 2)),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.drive_folder_upload_outlined,
                      color: palette.accent, size: 42),
                  const SizedBox(height: 10),
                  Text(translate('Drop files here to send')),
                  const SizedBox(height: 6),
                  Text(target.directory.value.path,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: transferMuted(palette))),
                ]),
              ))),
      ]),
    );
  }
}

class FileManagerView extends StatefulWidget {
  final FileController controller;
  final FFI _ffi;
  FileManagerView(this.controller, this._ffi);

  @override
  State<StatefulWidget> createState() => _FileManagerViewState();
}

class _FileManagerViewState extends State<FileManagerView> {
  final _locationStatus = LocationStatus.bread.obs;
  final _locationNode = FocusNode();
  final _locationText = TextEditingController();
  late final _platform =
      bind.sessionGetPlatform(sessionId: _ffi.sessionId, isRemote: !isLocal);
  final _contextEntry = Rx<Entry?>(null);
  late final StreamSubscription<FileDirectory> _directorySubscription;
  final _searchText = "".obs;
  final _breadCrumbScroller = ScrollController();
  final _keyboardNode = FocusNode();
  final _listSearchBuffer = TimeoutStringBuffer();
  final _nameColWidth = 0.0.obs;
  final _modifiedColWidth = 0.0.obs;
  final _typeColWidth = 0.0.obs;
  final _sizeColWidth = 0.0.obs;
  final _fileListScrollController = ScrollController();

  /// [_lastClickTime], [_lastClickEntry] help to handle double click
  var _lastClickTime =
      DateTime.now().millisecondsSinceEpoch - bind.getDoubleClickTime() - 1000;
  Entry? _lastClickEntry;

  double? _windowWidthPrev;
  double _fileTransferMinimumWidth = 0.0;

  FileController get controller => widget.controller;
  bool get isLocal => widget.controller.isLocal;
  FFI get _ffi => widget._ffi;
  SelectedItems get selectedItems => controller.selectedItems;

  @override
  void initState() {
    super.initState();
    // register location listener
    _locationNode.addListener(onLocationFocusChanged);
    breadCrumbScrollToEnd();
    _directorySubscription =
        controller.directory.listen((e) => breadCrumbScrollToEnd());
  }

  @override
  void dispose() {
    _directorySubscription.cancel();
    _locationNode.removeListener(onLocationFocusChanged);
    _locationNode.dispose();
    _locationText.dispose();
    _keyboardNode.dispose();
    _breadCrumbScroller.dispose();
    _fileListScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = CapyLinkMenu(context);
    return LayoutBuilder(builder: (context, box) {
      // Two panel margins and three 3px column dividers.
      _handleColumnProportions(max(1, box.maxWidth - 2 * capyScrollGutter - 9));
      return Padding(
        padding: const EdgeInsetsDirectional.only(start: capyScrollGutter),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: capyScrollPadding,
            child: headTools(palette, compact: !isWeb && box.maxWidth < 354),
          ),
          Expanded(
              child: MouseRegion(
            onEnter: (_) {
              if (!_locationNode.hasFocus) _keyboardNode.requestFocus();
            },
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: _onFileListKeyEvent,
              child: _buildFileList(context, _fileListScrollController),
            ),
          )),
          Divider(
              height: 1, endIndent: capyScrollGutter, color: palette.border),
          SizedBox(
              height: 38,
              child: Obx(() {
                final entries = _filteredEntries();
                final n = selectedItems.items.length;
                return Row(children: [
                  Text('${translate('Total')}  ${entries.length}',
                      style: TextStyle(
                          fontSize: 12, color: transferMuted(palette))),
                  const Spacer(),
                  if (n > 0)
                    Text('${translate('Selected')}  $n',
                        style: TextStyle(fontSize: 12, color: palette.accent)),
                  const SizedBox(width: capyScrollGutter),
                ]);
              })),
        ]),
      );
    });
  }

  void _handleColumnProportions(double width) {
    if (_windowWidthPrev == width) return;
    final previous = _windowWidthPrev;
    _windowWidthPrev = width;
    _fileTransferMinimumWidth = min(54, width * .13);
    if (previous == null) {
      _modifiedColWidth.value = min(150, width * .30);
      _typeColWidth.value = min(76, width * .15);
      _sizeColWidth.value = min(92, width * .18);
      _nameColWidth.value = width -
          _modifiedColWidth.value -
          _typeColWidth.value -
          _sizeColWidth.value;
      return;
    }
    final ratio = width / previous;
    _nameColWidth.value *= ratio;
    _modifiedColWidth.value *= ratio;
    _typeColWidth.value *= ratio;
    _sizeColWidth.value *= ratio;
  }

  void onLocationFocusChanged() {
    if (!_locationNode.hasFocus &&
        _locationStatus.value == LocationStatus.pathLocation) {
      _locationStatus.value = LocationStatus.bread;
    }
  }

  void _openLocation(LocationStatus mode) {
    _locationText.text = mode == LocationStatus.pathLocation
        ? controller.directory.value.path
        : _searchText.value;
    _locationText.selection =
        TextSelection.collapsed(offset: _locationText.text.length);
    _locationStatus.value = mode;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _locationStatus.value == mode) {
        _locationNode.requestFocus();
      }
    });
  }

  Widget headTools(CapyLinkMenu palette, {required bool compact}) {
    final color = isLocal
        ? palette.accent
        : palette.dark
            ? const Color(0xff65d3b1)
            : const Color(0xff008b68);
    final label = translate(isLocal ? 'Local Computer' : 'Remote Computer');
    final action = translate(isLocal
        ? 'Send'
        : isWeb
            ? 'Download'
            : 'Receive files');
    return Column(children: [
      SizedBox(
          height: 64,
          child: Row(children: [
            Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  color: color.withAlpha(palette.dark ? 42 : 22),
                  borderRadius: BorderRadius.circular(7)),
              child: Obx(() => !_ffi.ffiModel.pi.isSet.value
                  ? Icon(Icons.computer_rounded, size: 19, color: color)
                  : FutureBuilder<String>(
                      future: _platform,
                      builder: (_, snapshot) {
                        final platform = snapshot.data ?? '';
                        if (platform.isEmpty) {
                          return Icon(Icons.computer_rounded,
                              size: 19, color: color);
                        }
                        return Tooltip(
                            message: platform,
                            child: ColorFiltered(
                                colorFilter:
                                    ColorFilter.mode(color, BlendMode.srcIn),
                                child: getPlatformImage(platform, size: 18)));
                      })),
            ),
            SizedBox(width: compact ? 4 : 10),
            Expanded(
                child: Tooltip(
                    message: label,
                    child: Text(
                        compact
                            ? translate(isLocal ? 'Local' : 'Remote')
                            : label,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w600)))),
            fileTool(context, Icons.create_new_folder_outlined, 'Create Folder',
                _createFolder),
            Obx(() => fileTool(
                context,
                Icons.delete_outline_rounded,
                'Delete',
                SelectedItems.valid(selectedItems.items)
                    ? () async {
                        await controller.removeAction(selectedItems);
                        selectedItems.clear();
                      }
                    : null,
                danger: true)),
            Builder(
                builder: (anchor) => fileTool(anchor, Icons.more_horiz_rounded,
                    'More', () => _showMore(anchor))),
            SizedBox(width: compact ? 4 : 10),
            if (isWeb) _webUploadButton(),
            Obx(() => ElevatedButton(
                  onPressed: SelectedItems.valid(selectedItems.items)
                      ? () {
                          controller.sendFiles(selectedItems,
                              controller.getOtherSideDirectoryData());
                          selectedItems.clear();
                        }
                      : null,
                  style: ElevatedButton.styleFrom(
                      minimumSize: Size(compact ? 32 : 76, 32),
                      elevation: 0,
                      padding:
                          EdgeInsets.symmetric(horizontal: compact ? 6 : 12),
                      backgroundColor: MyTheme.accent,
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: palette.highlight,
                      disabledForegroundColor: palette.accent.withAlpha(160),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      shape: const RoundedRectangleBorder(
                          borderRadius: capyButtonCorners)),
                  child: compact
                      ? Tooltip(
                          message: action,
                          child: Icon(
                              isLocal
                                  ? Icons.arrow_forward_rounded
                                  : Icons.arrow_back_rounded,
                              size: 16))
                      : Row(mainAxisSize: MainAxisSize.min, children: [
                          if (!isLocal && !isWeb) ...[
                            const Icon(Icons.arrow_back_rounded, size: 16),
                            const SizedBox(width: 6)
                          ],
                          Text(action),
                          if (isLocal) ...[
                            const SizedBox(width: 6),
                            const Icon(Icons.arrow_forward_rounded, size: 16)
                          ],
                        ]),
                )),
          ])),
      Row(children: [
        fileTool(context, Icons.arrow_back_rounded, 'Back', () {
          selectedItems.clear();
          controller.goBack();
        }),
        fileTool(context, Icons.arrow_upward_rounded, 'Parent directory', () {
          selectedItems.clear();
          controller.goToParentDirectory();
        }),
        fileTool(
            context, Icons.home_outlined, 'Home', controller.goToHomeDirectory),
        const SizedBox(width: 6),
        Expanded(child: Obx(() {
          final mode = _locationStatus.value;
          return Container(
            height: 34,
            decoration: BoxDecoration(
                borderRadius: capyButtonCorners,
                border: Border.all(
                    color: mode == LocationStatus.bread
                        ? palette.inputBorder
                        : palette.accent)),
            child: Row(children: [
              Expanded(
                  child: mode == LocationStatus.bread
                      ? GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () =>
                              _openLocation(LocationStatus.pathLocation),
                          child: buildBread())
                      : buildPathLocation()),
              if (mode != LocationStatus.bread)
                fileTool(context, Icons.close_rounded, 'Clear', () {
                  if (mode == LocationStatus.fileSearchBar) onSearchText('');
                  _locationStatus.value = LocationStatus.bread;
                }),
            ]),
          );
        })),
        const SizedBox(width: 4),
        fileTool(context, Icons.search_rounded, 'Search',
            () => _openLocation(LocationStatus.fileSearchBar)),
        fileTool(
            context, Icons.refresh_rounded, 'Refresh File', controller.refresh),
      ]),
      const SizedBox(height: 14),
    ]);
  }

  void _createFolder() {
    final name = TextEditingController();
    final errorText = ''.obs;
    name.addListener(() => errorText.value = '');
    _ffi.dialogManager.show((setState, close, context) {
      void submit() {
        if (name.text.isEmpty ||
            !PathUtil.validName(
                name.text, controller.options.value.isWindows)) {
          errorText.value = translate('Invalid folder name');
          return;
        }
        controller.createDir(PathUtil.join(controller.directory.value.path,
            name.text, controller.options.value.isWindows));
        close();
      }

      return Obx(() => fileNameDialog(_ffi.dialogManager,
          local: isLocal,
          rename: false,
          name: name,
          error: errorText.isEmpty ? null : errorText.value,
          submit: submit,
          cancel: close));
    });
  }

  void _showMore(BuildContext anchor) {
    CapyLinkMenu(anchor, width: 218, switchIcon: Icons.visibility_outlined)
        .show([
      MenuEntrySwitch<String>(
          switchType: SwitchType.scheckbox,
          text: translate('Show Hidden Files'),
          getter: () async => controller.options.value.showHidden,
          setter: (v) async {
            controller.toggleShowHidden(showHidden: v);
          },
          dismissOnClicked: true),
      MenuEntryDivider<String>(),
      MenuEntryButton<String>(
          childBuilder: (style) => capyMenuLabel(
              Icons.select_all_rounded, translate('Select All'), style: style),
          proc: () => selectedItems
              .selectAll(_filteredEntries().where((e) => !e.isDrive).toList()),
          dismissOnClicked: true),
      MenuEntryButton<String>(
          childBuilder: (style) => capyMenuLabel(
              Icons.deselect_rounded, translate('Unselect All'),
              style: style),
          proc: selectedItems.clear,
          dismissOnClicked: true),
    ]);
  }

  Widget _webUploadButton() {
    var uploadButtonTapPosition = RelativeRect.fill;
    final isUploadFolder =
        (bind.mainGetLocalOption(key: 'upload-folder-button') == 'Y').obs;
    return Obx(() => ElevatedButton.icon(
          style: ButtonStyle(
            padding: WidgetStateProperty.all<EdgeInsetsGeometry>(isLocal
                ? EdgeInsets.only(left: 10)
                : EdgeInsets.only(right: 10)),
            backgroundColor: WidgetStateProperty.all(
              selectedItems.items.isEmpty ? MyTheme.accent80 : MyTheme.accent,
            ),
          ),
          onPressed: () => {webselectFiles(is_folder: isUploadFolder.value)},
          label: InkWell(
            hoverColor: Colors.transparent,
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            focusColor: Colors.transparent,
            onTapDown: (e) {
              final x = e.globalPosition.dx;
              final y = e.globalPosition.dy;
              uploadButtonTapPosition = RelativeRect.fromLTRB(x, y, x, y);
            },
            onTap: () async {
              final value = await showMenu<bool>(
                  context: context,
                  position: uploadButtonTapPosition,
                  items: [
                    PopupMenuItem<bool>(
                      value: false,
                      child: Text(translate('Upload files')),
                    ),
                    PopupMenuItem<bool>(
                      value: true,
                      child: Text(translate('Upload folder')),
                    ),
                  ]);
              if (value != null) {
                isUploadFolder.value = value;
                bind.mainSetLocalOption(
                    key: 'upload-folder-button', value: value ? 'Y' : '');
                webselectFiles(is_folder: value);
              }
            },
            child: Icon(Icons.arrow_drop_down),
          ),
          icon: Text(
            translate(isUploadFolder.isTrue ? 'Upload folder' : 'Upload files'),
            textAlign: TextAlign.right,
            style: TextStyle(
              color: Colors.white,
            ),
          ).marginOnly(left: 8),
        )).marginOnly(left: 16);
  }

  Widget _buildFileList(
      BuildContext context, ScrollController scrollController) {
    final palette = CapyLinkMenu(context);
    return ListSearchActionListener(
      node: _keyboardNode,
      buffer: _listSearchBuffer,
      onNext: (buffer) => _jumpToEntry(buffer, next: true),
      onSearch: (buffer) => _jumpToEntry(buffer),
      child: Column(children: [
        Padding(
            padding: capyScrollPadding,
            child: _buildFileBrowserHeader(context)),
        Expanded(child: Obx(() {
          final entries = _filteredEntries();
          return Stack(children: [
            ListView.builder(
                controller: scrollController,
                padding: capyScrollPadding,
                itemExtent: kDesktopFileTransferRowHeight,
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  final modified = entry.isDrive
                      ? ''
                      : entry.lastModified().toString().split('.').first;
                  final type = entry.isFile
                      ? fileExtension(entry.name).toUpperCase()
                      : '';
                  final size = entry.isFile
                      ? readableFileSize(entry.size.toDouble())
                      : '';
                  return Obx(() {
                    final selected = selectedItems.items.contains(entry);
                    final marked = selected || _contextEntry.value == entry;
                    final info =
                        TextStyle(color: transferMuted(palette), fontSize: 12);
                    return Material(
                        key: ValueKey(entry.name),
                        color: marked ? palette.highlight : Colors.transparent,
                        borderRadius: capyButtonCorners,
                        child: InkWell(
                          borderRadius: capyButtonCorners,
                          hoverColor: transferSurface(palette).withAlpha(170),
                          onTap: () {
                            _keyboardNode.requestFocus();
                            if (_checkDoubleClick(entry)) {
                              controller.openDirectory(entry.path);
                              selectedItems.clear();
                            } else {
                              _onSelectedChanged(selectedItems, entries, entry);
                            }
                          },
                          onSecondaryTapDown: (details) =>
                              _showEntryMenu(entry, details.globalPosition),
                          child: Row(children: [
                            SizedBox(
                                width: _nameColWidth.value,
                                child: Tooltip(
                                    message: entry.name,
                                    waitDuration:
                                        const Duration(milliseconds: 500),
                                    child: Row(children: [
                                      const SizedBox(width: 9),
                                      SizedBox(
                                          width: 22, child: fileGlyph(entry)),
                                      const SizedBox(width: 8),
                                      Expanded(
                                          child: Text(entry.name.nonBreaking,
                                              maxLines: 1,
                                              style: TextStyle(
                                                  fontSize: 13,
                                                  color: selected
                                                      ? palette.accent
                                                      : null),
                                              overflow: TextOverflow.ellipsis)),
                                      const SizedBox(width: 4),
                                    ]))),
                            const SizedBox(width: 3),
                            SizedBox(
                                width: _modifiedColWidth.value,
                                child: Tooltip(
                                    message: modified,
                                    child: Padding(
                                        padding: const EdgeInsets.only(left: 8),
                                        child: Text(
                                            modified.length > 16
                                                ? modified.substring(0, 16)
                                                : modified,
                                            style: info,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis)))),
                            const SizedBox(width: 3),
                            SizedBox(
                                width: _typeColWidth.value,
                                child: Padding(
                                    padding: const EdgeInsets.only(left: 8),
                                    child: Text(type,
                                        style: info,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis))),
                            const SizedBox(width: 3),
                            Expanded(
                                child: Tooltip(
                                    message: size,
                                    child: Padding(
                                        padding:
                                            const EdgeInsets.only(right: 8),
                                        child: Text(size,
                                            textAlign: TextAlign.end,
                                            style: info,
                                            overflow: TextOverflow.ellipsis)))),
                          ]),
                        ));
                  });
                }),
            if (entries.isEmpty)
              Container(
                  padding: capyScrollPadding,
                  alignment: Alignment.center,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(
                        _searchText.isEmpty
                            ? Icons.folder_open_rounded
                            : Icons.search_off_rounded,
                        color: palette.inputBorder,
                        size: 40),
                    const SizedBox(height: 8),
                    Text(
                        translate(_searchText.isEmpty
                            ? 'Empty Directory'
                            : 'No matching files'),
                        style: TextStyle(
                            fontSize: 13, color: transferMuted(palette))),
                  ])),
          ]);
        })),
      ]),
    );
  }

  Future<void> _showEntryMenu(Entry entry, Offset position) async {
    if (entry.isDrive || versionCmp(_ffi.ffiModel.pi.version, '1.3.0') < 0) {
      return;
    }
    _contextEntry.value = entry;
    try {
      await CapyLinkMenu(context).show([
        MenuEntryButton<String>(
            childBuilder: (style) => capyMenuLabel(
                Icons.edit_outlined, translate('Rename'),
                style: style),
            proc: () => controller.renameAction(entry, isLocal),
            dismissOnClicked: true),
      ], position: RelativeRect.fromLTRB(position.dx, position.dy, 0, 0));
    } finally {
      _contextEntry.value = null;
    }
  }

  void onSearchText(String searchText) {
    selectedItems.clear();
    _searchText.value = searchText;
  }

  void _jumpToEntry(String buffer, {bool next = false}) {
    final entries = _filteredEntries();
    final current = selectedItems.items;
    final start =
        next && current.isNotEmpty ? entries.indexOf(current.last) + 1 : 0;
    bool matches(Entry e) => e.name.toLowerCase().startsWith(buffer);
    var index = entries.indexWhere(matches, start);
    if (index < 0 && start > 0) index = entries.indexWhere(matches);
    selectedItems.clear();
    if (index < 0) return;
    final scroll = _fileListScrollController;
    scroll.jumpTo(min(scroll.position.maxScrollExtent,
        index * kDesktopFileTransferRowHeight));
    selectedItems.add(entries[index]);
  }

  KeyEventResult _onFileListKeyEvent(FocusNode node, KeyEvent event) {
    // A focused child such as a sort header keeps its default keys, e.g.
    // Enter to sort.
    if (!_keyboardNode.hasPrimaryFocus) return KeyEventResult.ignored;
    for (final binding in _fileListKeyBindings().entries) {
      if (binding.key.accepts(event, HardwareKeyboard.instance)) {
        binding.value();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Map<ShortcutActivator, VoidCallback> _fileListKeyBindings() {
    int all() => controller.directory.value.entries.length;
    return {
      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
          _moveSelectionByKey(-1, false),
      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
          _moveSelectionByKey(1, false),
      const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true): () =>
          _moveSelectionByKey(-1, true),
      const SingleActivator(LogicalKeyboardKey.arrowDown, shift: true): () =>
          _moveSelectionByKey(1, true),
      // Unhandled, they would move keyboard focus to the other pane.
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () {},
      const SingleActivator(LogicalKeyboardKey.arrowRight): () {},
      const SingleActivator(LogicalKeyboardKey.pageUp): () =>
          _moveSelectionByKey(_pageDelta(false), false),
      const SingleActivator(LogicalKeyboardKey.pageDown): () =>
          _moveSelectionByKey(_pageDelta(true), false),
      const SingleActivator(LogicalKeyboardKey.home): () =>
          _moveSelectionByKey(-all(), false),
      const SingleActivator(LogicalKeyboardKey.end): () =>
          _moveSelectionByKey(all(), false),
      const SingleActivator(LogicalKeyboardKey.pageUp, shift: true): () =>
          _moveSelectionByKey(_pageDelta(false), true),
      const SingleActivator(LogicalKeyboardKey.pageDown, shift: true): () =>
          _moveSelectionByKey(_pageDelta(true), true),
      const SingleActivator(LogicalKeyboardKey.home, shift: true): () =>
          _moveSelectionByKey(-all(), true),
      const SingleActivator(LogicalKeyboardKey.end, shift: true): () =>
          _moveSelectionByKey(all(), true),
      const SingleActivator(LogicalKeyboardKey.enter): _openSelectedDirectory,
      const SingleActivator(LogicalKeyboardKey.numpadEnter):
          _openSelectedDirectory,
    };
  }

  void _openSelectedDirectory() {
    final items = selectedItems.items;
    if (items.length != 1 || items.first.isFile) return;
    controller.openDirectory(items.first.path);
    selectedItems.clear();
  }

  List<Entry> _filteredEntries() {
    final entries = controller.directory.value.entries;
    return _searchText.isNotEmpty
        ? entries.where((element) {
            return element.name.contains(_searchText.value);
          }).toList(growable: false)
        : entries;
  }

  int _pageDelta(bool down) {
    final entries = _filteredEntries();
    final items = selectedItems.items;
    final index = items.isEmpty ? -1 : entries.indexOf(items.last);
    final position = _fileListScrollController.position;
    final first = (position.pixels / kDesktopFileTransferRowHeight).ceil();
    final last = ((position.pixels + position.viewportDimension) /
                kDesktopFileTransferRowHeight)
            .floor() -
        1;
    return pageDelta(
        index >= 0 ? index : (down ? -1 : entries.length), first, last, down);
  }

  void _moveSelectionByKey(int delta, bool extend) {
    final filteredEntries = _filteredEntries();
    final selection =
        navigateSelection(filteredEntries, selectedItems.items, delta, extend);
    if (selection.isEmpty) return;
    selectedItems.items.assignAll(selection.where((e) => !e.isDrive));
    final position = _fileListScrollController.position;
    final top =
        filteredEntries.indexOf(selection.last) * kDesktopFileTransferRowHeight;
    final bottom = top + kDesktopFileTransferRowHeight;
    if (top < position.pixels) {
      _fileListScrollController.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      _fileListScrollController.jumpTo(bottom - position.viewportDimension);
    }
  }

  void _onSelectedChanged(
      SelectedItems selectedItems, List<Entry> entries, Entry entry) {
    final keyboard = HardwareKeyboard.instance;
    final isCtrlDown =
        keyboard.isControlPressed || (isMacOS && keyboard.isMetaPressed);
    final isShiftDown = keyboard.isShiftPressed;
    if (isCtrlDown) {
      if (selectedItems.items.contains(entry)) {
        selectedItems.remove(entry);
      } else {
        selectedItems.add(entry);
      }
    } else if (isShiftDown) {
      final List<int> indexGroup = [];
      for (var selected in selectedItems.items) {
        indexGroup.add(entries.indexOf(selected));
      }
      indexGroup.add(entries.indexOf(entry));
      indexGroup.removeWhere((e) => e == -1);
      final maxIndex = indexGroup.reduce(max);
      final minIndex = indexGroup.reduce(min);
      selectedItems.clear();
      entries
          .getRange(minIndex, maxIndex + 1)
          .forEach((e) => selectedItems.add(e));
    } else {
      selectedItems.clear();
      selectedItems.add(entry);
    }
  }

  bool _checkDoubleClick(Entry entry) {
    final current = DateTime.now().millisecondsSinceEpoch;
    final elapsed = current - _lastClickTime;
    _lastClickTime = current;
    if (_lastClickEntry == entry) {
      if (elapsed < bind.getDoubleClickTime()) {
        return true;
      }
    } else {
      _lastClickEntry = entry;
    }
    return false;
  }

  void _onDrag(double dx, RxDouble column1, RxDouble column2) {
    if (column1.value + dx <= _fileTransferMinimumWidth ||
        column2.value - dx <= _fileTransferMinimumWidth) {
      return;
    }
    column1.value += dx;
    column2.value -= dx;
    column1.value = max(_fileTransferMinimumWidth, column1.value);
    column2.value = max(_fileTransferMinimumWidth, column2.value);
  }

  Widget _buildFileBrowserHeader(BuildContext context) {
    final palette = CapyLinkMenu(context);
    Widget divider(RxDouble a, RxDouble b) => DraggableDivider(
        axis: Axis.vertical,
        onPointerMove: (dx) => _onDrag(dx, a, b),
        color: palette.inputBorder,
        padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 9));
    Widget heading(SortBy sort, String label, {double? width}) {
      final bySize = sort == SortBy.size;
      final active = controller.sortBy.value == sort;
      return InkWell(
          onTap: () => controller.changeSortStyle(sort,
              isLocal: isLocal,
              ascending: !active || !controller.sortAscending),
          child: Container(
              width: width,
              height: kDesktopFileTransferHeaderHeight,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                  mainAxisAlignment:
                      bySize ? MainAxisAlignment.end : MainAxisAlignment.start,
                  children: [
                    Flexible(
                        child: Text(translate(label),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                color: transferMuted(palette),
                                fontSize: 12,
                                fontWeight: FontWeight.w500))),
                    if (active) ...[
                      const SizedBox(width: 3),
                      Icon(
                          controller.sortAscending
                              ? Icons.arrow_upward_rounded
                              : Icons.arrow_downward_rounded,
                          size: 14,
                          color: palette.accent)
                    ],
                  ])));
    }

    return Container(
        height: kDesktopFileTransferHeaderHeight,
        decoration: BoxDecoration(
            color: transferSurface(palette), borderRadius: capyButtonCorners),
        child: Obx(() {
          // Directory updates also notify us when reversing the same sort column.
          controller.directory.value;
          return Row(children: [
            heading(SortBy.name, 'Name', width: _nameColWidth.value),
            divider(_nameColWidth, _modifiedColWidth),
            heading(SortBy.modified, 'Modified',
                width: _modifiedColWidth.value),
            divider(_modifiedColWidth, _typeColWidth),
            heading(SortBy.type, 'Type', width: _typeColWidth.value),
            divider(_typeColWidth, _sizeColWidth),
            Expanded(child: heading(SortBy.size, 'Size')),
          ]);
        }));
  }

  Widget buildBread() {
    final items = getPathBreadCrumbItems((list) {
      var path = "";
      for (var item in list) {
        path = PathUtil.join(path, item, controller.options.value.isWindows);
      }
      controller.openDirectory(path);
    });
    return Row(children: [
      Expanded(
          child: Listener(
        onPointerSignal: (e) {
          if (e is PointerScrollEvent && _breadCrumbScroller.hasClients) {
            final sc = _breadCrumbScroller;
            final scale = isWindows ? 2 : 4;
            sc.jumpTo((sc.offset + e.scrollDelta.dy / scale)
                .clamp(0.0, sc.position.maxScrollExtent));
          }
        },
        child: items.isEmpty
            ? const SizedBox.shrink()
            : BreadCrumb(
                items: items,
                divider: Icon(Icons.chevron_right_rounded,
                    size: 15, color: transferMuted(CapyLinkMenu(context))),
                overflow: ScrollableOverflow(controller: _breadCrumbScroller)),
      )),
      Builder(
          builder: (anchor) => fileTool(anchor, Icons.expand_more_rounded,
              'This PC', () => _showDrives(anchor))),
    ]);
  }

  Future<void> _showDrives(BuildContext anchor) async {
    final windows = controller.options.value.isWindows;
    final menu = CapyLinkMenu(anchor, width: 206);
    final entries = <MenuEntryBase<String>>[
      MenuEntryButton<String>(
          childBuilder: (style) => capyMenuLabel(
              windows ? Icons.computer_rounded : Icons.folder_open_rounded,
              windows ? translate('This PC') : '/',
              style: style),
          proc: () => controller.openDirectory('/'),
          dismissOnClicked: true),
    ];
    if (windows) {
      final manager = _ffi.dialogManager;
      final loadingTag =
          isLocal ? null : manager.showLoading(translate('Waiting'));
      try {
        final fd = await controller.fileFetcher
            .fetchDirectory('/', isLocal, controller.options.value.showHidden);
        if (fd.entries.isNotEmpty) entries.add(MenuEntryDivider<String>());
        for (final drive in fd.entries) {
          entries.add(MenuEntryButton<String>(
              childBuilder: (style) => capyMenuLabel(
                  Icons.storage_rounded, drive.name,
                  style: style),
              proc: () => controller.openDirectory("${drive.name}\\"),
              dismissOnClicked: true));
        }
      } catch (e) {
        if (mounted) showToast(translate('Failed'));
      }
      if (loadingTag != null) {
        if (!manager.existing(loadingTag)) return;
        manager.dismissByTag(loadingTag);
      }
    }
    if (anchor.mounted) menu.show(entries);
  }

  List<BreadCrumbItem> getPathBreadCrumbItems(
      void Function(List<String>) onPressed) {
    final path = controller.directory.value.path;
    final windows = controller.options.value.isWindows;
    final root = windows && path == '/';
    final parts = root ? ['/'] : PathUtil.split(path, windows);
    final palette = CapyLinkMenu(context);
    return [
      for (int i = 0; i < parts.length; i++)
        BreadCrumbItem(
            content: TextButton(
          style: capyLinkStyle(
              i == parts.length - 1
                  ? (palette.dark ? Colors.white : Colors.black87)
                  : transferMuted(palette),
              padding: const EdgeInsets.symmetric(horizontal: 5),
              minimumSize: const Size(20, 30),
              fontSize: 13),
          onPressed: i == parts.length - 1
              ? () => _openLocation(LocationStatus.pathLocation)
              : () => onPressed(parts.sublist(0, i + 1)),
          child: Text(root ? translate('This PC') : parts[i]),
        )),
    ];
  }

  breadCrumbScrollToEnd() {
    Future.delayed(Duration(milliseconds: 200), () {
      if (_breadCrumbScroller.hasClients) {
        _breadCrumbScroller.animateTo(
            _breadCrumbScroller.position.maxScrollExtent,
            duration: Duration(milliseconds: 200),
            curve: Curves.fastLinearToSlowEaseIn);
      }
    });
  }

  Widget buildPathLocation() {
    final search = _locationStatus.value == LocationStatus.fileSearchBar;
    return Row(
      children: [
        const SizedBox(width: 8),
        Icon(search ? Icons.search_rounded : Icons.folder_open_outlined,
            size: 17, color: CapyLinkMenu(context).accent),
        Expanded(
          child: TextField(
            focusNode: _locationNode,
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              filled: false,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 7, vertical: 8),
              hintText: search ? translate("Search") : null,
              border: InputBorder.none,
              isDense: true,
            ),
            controller: _locationText,
            onSubmitted: (path) {
              if (!search) controller.openDirectory(path);
            },
            onChanged: _locationStatus.value == LocationStatus.fileSearchBar
                ? onSearchText
                : null,
          ).workaroundFreezeLinuxMint(),
        )
      ],
    );
  }
}

/// Selection after a navigation key moves it by [delta] rows. A shift range is
/// returned ordered from its anchor to the moved end, so the first and last
/// items of [selected] stand for those two ends on the next press without
/// separate state.
@visibleForTesting
List<Entry> navigateSelection(
    List<Entry> entries, List<Entry> selected, int delta, bool extend) {
  if (entries.isEmpty) return [];
  final current = selected.isEmpty ? -1 : entries.indexOf(selected.last);
  // With nothing selected, moving down starts above the first row and moving
  // up below the last one, as the Sciter grid did.
  final lead = current >= 0 ? current : (delta > 0 ? -1 : entries.length);
  final next = (lead + delta).clamp(0, entries.length - 1);
  if (!extend || current < 0) return [entries[next]];
  final first = entries.indexOf(selected.first);
  final anchor = first < 0 ? current : first;
  final step = next < anchor ? -1 : 1;
  return [for (var i = anchor; i != next + step; i += step) entries[i]];
}

/// Rows a PageUp/PageDown press moves from [lead] while rows [first]..[last]
/// are fully visible: to that edge first, then a page further, as list views
/// do.
@visibleForTesting
int pageDelta(int lead, int first, int last, bool down) {
  final page = max(1, last - first);
  if (down) return lead < last ? last - lead : page;
  return lead > first ? first - lead : -page;
}
