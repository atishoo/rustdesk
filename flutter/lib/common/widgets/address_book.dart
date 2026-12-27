import 'dart:math';

import 'package:bot_toast/bot_toast.dart';
import 'package:dynamic_layouts/dynamic_layouts.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/widgets/peer_card.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/common/widgets/resizable_side_panel.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/capylink_ui/main_window.dart';
import 'package:flutter_hbb/desktop/capylink_ui/menu.dart';
import 'package:flutter_hbb/desktop/capylink_ui/peer_dialog.dart';
import 'package:flutter_hbb/desktop/widgets/popup_menu.dart';
import 'package:flutter_hbb/models/ab_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import '../../desktop/widgets/material_mod_popup_menu.dart' as mod_menu;
import 'package:get/get.dart';
import 'package:flex_color_picker/flex_color_picker.dart';

import '../../common.dart';
import 'dialog.dart';

final hideAbTagsPanel = false.obs;

Widget addressBookPicker(String? selected, ValueChanged<String> onSelect) {
  final books = gFFI.abModel.books;
  return DropdownButtonHideUnderline(
    child: DropdownButton<String>(
      isExpanded: true,
      isDense: true,
      menuMaxHeight: 320,
      elevation: 3,
      value: selected,
      borderRadius: BorderRadius.circular(10),
      icon: const Icon(Icons.expand_more_rounded, size: 20),
      items: [
        for (final entry in books.entries)
          DropdownMenuItem(
            value: entry.key,
            child:
                Text(entry.value, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (guid) {
        if (guid != null) onSelect(guid);
      },
    ),
  );
}

class AddressBook extends StatefulWidget {
  final EdgeInsets? menuPadding;
  const AddressBook({Key? key, this.menuPadding}) : super(key: key);

  @override
  State<StatefulWidget> createState() {
    return _AddressBookState();
  }
}

class _AddressBookState extends State<AddressBook> {
  var menuPos = RelativeRect.fill;

  @override
  Widget build(BuildContext context) => Obx(() {
        if (!gFFI.userModel.isLogin) return const SizedBox.shrink();
        if (gFFI.userModel.networkError.isNotEmpty) {
          return peerViewCenter(child: netWorkErrorWidget());
        } else {
          return Column(
            children: [
              if (gFFI.abModel.hasAddressBook) _buildBookHeader(),
              // NOT use Offstage to wrap LinearProgressIndicator
              if (gFFI.abModel.currentAbLoading.value &&
                  gFFI.abModel.currentAbEmpty)
                const LinearProgressIndicator(),
              buildErrorBanner(context,
                  loading: gFFI.abModel.currentAbLoading,
                  err: gFFI.abModel.abPullError,
                  retry: null,
                  close: gFFI.abModel.clearPullErrors),
              Expanded(
                child: Obx(() => stateGlobal.isPortrait.isTrue
                    ? _buildAddressBookPortrait()
                    : _buildAddressBookLandscape()),
              ),
            ],
          );
        }
      });

  Widget _buildAddressBookLandscape() {
    return ResizablePanelRow(
      children: [
        Offstage(
          offstage: hideAbTagsPanel.value,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(translate('Tags')).marginOnly(left: 4, right: 4, top: 8),
              Expanded(child: _buildTags()),
            ],
          ).resizable(kOptionAbTagsPanelWidth, defaultWidth: 200),
        ),
        _buildPeersViews()
      ],
    );
  }

  Widget _buildAddressBookPortrait() {
    const padding = 8.0;
    return Column(
      children: [
        Offstage(
            offstage: hideAbTagsPanel.value,
            child: Container(
              decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                      color: Theme.of(context).colorScheme.background)),
              child: Container(
                padding:
                    const EdgeInsets.fromLTRB(padding, 0, padding, padding),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(translate('Tags')).marginOnly(left: 8.0, right: 0),
                    Container(
                      width: double.infinity,
                      child: _buildTags(),
                    ),
                  ],
                ),
              ),
            ).marginOnly(bottom: 12.0)),
        _buildPeersViews()
      ],
    );
  }

  Widget _buildBookHeader() {
    final model = gFFI.abModel;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Row(children: [
        Icon(Icons.folder_open_rounded, size: 20, color: MyTheme.accent),
        const SizedBox(width: 8),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 192),
            child: addressBookPicker(model.currentGuid, model.selectBook),
          ),
        ),
        const SizedBox(width: 8),
        Listener(
          onPointerDown: (event) {
            final p = event.position;
            menuPos = RelativeRect.fromLTRB(p.dx, p.dy, p.dx, p.dy);
          },
          onPointerUp: (_) => _showMenu(menuPos),
          child: build_more(context, invert: true),
        ),
      ]),
    );
  }

  Widget _buildTags() {
    return Obx(() {
      final tags = [kUntagged, ...gFFI.abModel.currentAbTags];
      final editPermission = gFFI.abModel.hasAddressBook;
      tagBuilder(String e) {
        return AddressBookTag(
            name: e,
            tags: gFFI.abModel.selectedTags,
            onTap: () {
              if (gFFI.abModel.selectedTags.contains(e)) {
                gFFI.abModel.selectedTags.remove(e);
              } else {
                gFFI.abModel.selectedTags.add(e);
              }
            },
            showActionMenu: editPermission);
      }

      gridView(bool isPortrait) => DynamicGridView.builder(
          shrinkWrap: isPortrait,
          gridDelegate: SliverGridDelegateWithWrapping(),
          itemCount: tags.length,
          itemBuilder: (BuildContext context, int index) {
            final e = tags[index];
            return tagBuilder(e);
          });
      final maxHeight = max(MediaQuery.of(context).size.height / 6, 100.0);
      return Obx(() => stateGlobal.isPortrait.isFalse
          ? gridView(false)
          : LimitedBox(maxHeight: maxHeight, child: gridView(true)));
    });
  }

  Widget _buildPeersViews() {
    return Expanded(
      child: Align(
          alignment: Alignment.topLeft,
          child: AddressBookPeersView(
            menuPadding: widget.menuPadding,
          )),
    );
  }

  @protected
  MenuEntryBase<String> filterMenuItem() {
    final isOptFixed = isOptionFixed(filterAbTagOption);
    return MenuEntrySwitch<String>(
      switchType: SwitchType.scheckbox,
      text: translate('Filter by intersection'),
      getter: () async {
        return filterAbTagByIntersection();
      },
      setter: (bool v) async {
        bind.mainSetLocalOption(
            key: filterAbTagOption, value: v ? 'Y' : defaultOptionNo);
        gFFI.abModel.filterByIntersection.value = v;
      },
      dismissOnClicked: true,
      enabled: (!isOptFixed).obs,
    );
  }

  void _showMenu(RelativeRect pos) {
    _showAddressBookMenu(
        context,
        [
          getEntry(Icons.add_to_queue_rounded, translate('Add ID'),
              addIdToCurrentAb),
          getEntry(Icons.create_new_folder_outlined,
              translate('New address book'), _createBook),
          getEntry(Icons.new_label_outlined, translate('Add Tag'), abAddTag),
          MenuEntryDivider<String>(),
          getEntry(
              Icons.filter_alt_off_outlined, translate('Unselect all tags'),
              () {
            gFFI.abModel.unsetSelectedTags();
            peerSearchTextController.clear();
            peerSearchText.value = '';
          }),
          filterMenuItem(),
        ],
        pos);
  }

  void _createBook() {
    final controller = TextEditingController();
    final key = GlobalKey<FormState>();
    gFFI.dialogManager
        .show((setState, close, context) => PeerDialog(
              title: translate('New address book'),
              icon: Icons.create_new_folder_outlined,
              content: Form(
                key: key,
                child: TextFormField(
                  controller: controller,
                  autofocus: true,
                  decoration: InputDecoration(hintText: translate('Name')),
                  validator: (value) {
                    final name = value?.trim() ?? '';
                    if (name.isEmpty) return translate('Can not be empty');
                    if (gFFI.abModel.books.containsValue(name)) {
                      return translate('Already exists');
                    }
                    return null;
                  },
                ),
              ),
              onSubmit: () async {
                if (key.currentState?.validate() != true) return;
                await gFFI.abModel.createBook(controller.text.trim());
                if (context.mounted) close();
              },
              onCancel: close,
            ))
        .whenComplete(controller.dispose);
  }

  void addIdToCurrentAb() async {
    if (gFFI.abModel.isCurrentAbFull(true)) {
      return;
    }
    IDTextEditingController idController = IDTextEditingController(text: '');
    TextEditingController aliasController = TextEditingController(text: '');
    TextEditingController noteController = TextEditingController(text: '');
    final tags = List.of(gFFI.abModel.currentAbTags);
    var selectedTag = List<dynamic>.empty(growable: true).obs;
    final style = TextStyle(fontSize: 14.0);
    String? errorMsg;

    gFFI.dialogManager.show((setState, close, context) {
      submit() async {
        if (errorMsg != null) setState(() => errorMsg = null);
        String id = idController.id;
        if (id.isEmpty) {
          setState(() => errorMsg = translate('Invalid ID'));
          return;
        } else {
          if (gFFI.abModel.idContainByCurrent(id)) {
            setState(() {
              errorMsg = translate('Already exists');
            });
            return;
          }
          String? errMsg2 = await gFFI.abModel.addIdToCurrent(id,
              aliasController.text.trim(), selectedTag, noteController.text);
          if (errMsg2 != null) {
            setState(() {
              errorMsg = errMsg2;
            });
            return;
          }
        }
        close();
      }

      double marginBottom = 4;

      row({required Widget label, required Widget input}) {
        makeChild(bool isPortrait) => Row(
              crossAxisAlignment: isDesktop
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                !isPortrait
                    ? SizedBox(
                        width: 100,
                        child:
                            label.marginOnly(right: 10, top: isDesktop ? 9 : 0))
                    : SizedBox.shrink(),
                Expanded(
                  child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 200),
                      child: input),
                ),
              ],
            ).marginOnly(bottom: !isPortrait ? 8 : 0);
        return Obx(() => makeChild(stateGlobal.isPortrait.isTrue));
      }

      return PeerDialog(
        title: translate('Add ID'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Column(
              children: [
                row(
                    label: Row(
                      children: [
                        Text(
                          '*',
                          style: TextStyle(color: Colors.red, fontSize: 14),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'ID',
                          style: style,
                        ),
                      ],
                    ),
                    input: Obx(() => TextField(
                          controller: idController,
                          autofocus: isDesktop,
                          inputFormatters: [IDTextInputFormatter()],
                          decoration: InputDecoration(
                              labelText: stateGlobal.isPortrait.isFalse
                                  ? null
                                  : translate('ID'),
                              errorText: errorMsg,
                              errorMaxLines: 5),
                        ).workaroundFreezeLinuxMint())),
                row(
                  label: Text(
                    translate('Alias'),
                    style: style,
                  ),
                  input: Obx(() => TextField(
                        controller: aliasController,
                        decoration: InputDecoration(
                          labelText: stateGlobal.isPortrait.isFalse
                              ? null
                              : translate('Alias'),
                        ),
                      ).workaroundFreezeLinuxMint()),
                ),
                row(
                    label: Text(
                      translate('Note'),
                      style: style,
                    ),
                    input: Obx(
                      () => TextField(
                        controller: noteController,
                        maxLines: 3,
                        minLines: 1,
                        maxLength: 300,
                        decoration: InputDecoration(
                          labelText: stateGlobal.isPortrait.isFalse
                              ? null
                              : translate('Note'),
                        ),
                      ).workaroundFreezeLinuxMint(),
                    )),
                if (gFFI.abModel.currentAbTags.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      translate('Tags'),
                      style: style,
                    ),
                  ).marginOnly(top: 8, bottom: marginBottom),
                if (gFFI.abModel.currentAbTags.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child:
                        AddressBookTagPicker(tags: tags, selected: selectedTag),
                  ),
              ],
            ),
          ],
        ),
        onSubmit: submit,
        onCancel: close,
      );
    });
  }

  void abAddTag() {
    final controller = TextEditingController();
    gFFI.dialogManager.show((setState, close, context) {
      submit() async {
        final field = controller.text.trim();
        if (field.isNotEmpty) {
          final tags = field.split(RegExp(r"[\s,;\n]+"));
          for (var t in [kUntagged, translate(kUntagged)]) {
            if (tags.contains(t)) {
              BotToast.showText(
                  contentColor: Colors.red, text: 'Tag name cannot be "$t"');
              return;
            }
          }
          await gFFI.abModel.addTags(tags);
        }
        close();
      }

      return PeerDialog(
        title: translate('Add Tag'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(translate('whitelist_sep')),
            const SizedBox(height: 8),
            TextField(
              maxLines: null,
              controller: controller,
              autofocus: true,
            ).workaroundFreezeLinuxMint(),
          ],
        ),
        onSubmit: submit,
        onCancel: close,
      );
    });
  }
}

class AddressBookTagPicker extends StatelessWidget {
  final List<String> tags;
  final RxList<dynamic> selected;

  const AddressBookTagPicker(
      {super.key, required this.tags, required this.selected});

  @override
  Widget build(BuildContext context) {
    final palette = CapyLinkMenu(context);
    Widget option(String tag) {
      void toggle() {
        if (!selected.remove(tag)) selected.add(tag);
      }

      if (!isDesktop) {
        return AddressBookTag(
            name: tag, tags: selected, showActionMenu: false, onTap: toggle);
      }
      return Obx(() {
        final active = selected.contains(tag);
        return Semantics(
          selected: active,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: active
                  ? palette.accent
                  : Theme.of(context).colorScheme.onSurface,
              backgroundColor: active ? palette.highlight : Colors.transparent,
              side: BorderSide(color: active ? palette.accent : palette.border),
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              shape:
                  const RoundedRectangleBorder(borderRadius: capyButtonCorners),
            ),
            onPressed: toggle,
            icon: SizedBox.square(
              dimension: 16,
              child: Icon(active ? Icons.check_circle : Icons.circle,
                  size: active ? 16 : 9,
                  color: gFFI.abModel.getCurrentAbTagColor(tag)),
            ),
            label: Text(tag, overflow: TextOverflow.ellipsis),
          ),
        );
      });
    }

    final gap = isDesktop ? 8.0 : 0.0;
    return Wrap(
        spacing: gap, runSpacing: gap, children: tags.map(option).toList());
  }
}

class AddressBookTag extends StatelessWidget {
  final String name;
  final RxList<dynamic> tags;
  final Function()? onTap;
  final bool showActionMenu;

  const AddressBookTag(
      {Key? key,
      required this.name,
      required this.tags,
      this.onTap,
      this.showActionMenu = true})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    var pos = RelativeRect.fill;

    void setPosition(TapDownDetails e) {
      final x = e.globalPosition.dx;
      final y = e.globalPosition.dy;
      pos = RelativeRect.fromLTRB(x, y, x, y);
    }

    const double radius = 8;
    final isUnTagged = name == kUntagged;
    final showAction = showActionMenu && !isUnTagged;
    return GestureDetector(
      onTap: onTap,
      onTapDown: showAction ? setPosition : null,
      onSecondaryTapDown: showAction ? setPosition : null,
      onSecondaryTap: showAction ? () => _showMenu(context, pos) : null,
      onLongPress: showAction ? () => _showMenu(context, pos) : null,
      child: Obx(() => Container(
            decoration: BoxDecoration(
                color: tags.contains(name)
                    ? gFFI.abModel.getCurrentAbTagColor(name)
                    : Theme.of(context).colorScheme.background,
                borderRadius: BorderRadius.circular(4)),
            margin: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 4.0),
            padding: EdgeInsets.symmetric(
                vertical: isDesktop ? 4 : 2, horizontal: 6),
            child: IntrinsicWidth(
              child: Row(
                children: [
                  if (!isUnTagged)
                    Container(
                      width: radius,
                      height: radius,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: tags.contains(name)
                              ? Colors.white
                              : gFFI.abModel.getCurrentAbTagColor(name)),
                    ).marginOnly(right: radius / 2),
                  Expanded(
                    child: Text(isUnTagged ? translate(name) : name,
                        style: TextStyle(
                            overflow: TextOverflow.ellipsis,
                            height: isDesktop ? capyButtonLineHeight : null,
                            color: tags.contains(name) ? Colors.white : null)),
                  ),
                ],
              ),
            ),
          )),
    );
  }

  void _showMenu(BuildContext context, RelativeRect pos) {
    final items = [
      getEntry(Icons.edit_outlined, translate('Rename'), () {
        renameDialog(
            oldName: name,
            validator: (String? newName) {
              if (newName == null || newName.isEmpty) {
                return translate('Can not be empty');
              }
              if (newName != name &&
                  gFFI.abModel.currentAbTags.contains(newName)) {
                return translate('Already exists');
              }
              return null;
            },
            onSubmit: (String newName) {
              if (name != newName) {
                gFFI.abModel.renameTag(name, newName);
              }
              Future.delayed(Duration.zero, () => Get.back());
            },
            onCancel: () {
              Future.delayed(Duration.zero, () => Get.back());
            });
      }),
      getEntry(Icons.palette_outlined, translate('Change Color'), () async {
        final model = gFFI.abModel;
        final oldColor = model.getCurrentAbTagColor(name);
        var newColor = oldColor;
        final picker = ColorPicker(
          color: oldColor,
          onColorChanged: (color) => newColor = color,
          padding: isDesktop ? EdgeInsets.zero : const EdgeInsets.all(16),
          width: isDesktop ? 36 : 40,
          height: isDesktop ? 36 : 40,
          borderRadius: isDesktop ? capyButtonRadius : null,
          pickersEnabled: {
            ColorPickerType.accent: false,
            ColorPickerType.wheel: true,
          },
          pickerTypeLabels: {
            ColorPickerType.primary: translate("Primary Color"),
            ColorPickerType.wheel: translate("HSV Color"),
          },
          actionButtons: ColorPickerActionButtons(
              dialogOkButtonLabel: translate("OK"),
              dialogCancelButtonLabel: translate("Cancel")),
          showColorCode: true,
        );
        final confirmed = isDesktop
            ? await gFFI.dialogManager
                .show<bool>((setState, close, context) => PeerDialog(
                      title: translate('Change Color'),
                      content: picker,
                      onSubmit: () => close(true),
                      onCancel: close,
                    ))
            : await picker.showPickerDialog(context);
        if (confirmed == true && oldColor != newColor) {
          model.setTagColor(name, newColor);
        }
      }),
      getEntry(Icons.delete_outline_rounded, translate('Delete'), () {
        gFFI.abModel.deleteTag(name);
        Future.delayed(Duration.zero, () => Get.back());
      }),
    ];

    _showAddressBookMenu(context, items, pos);
  }
}

void _showAddressBookMenu(
    BuildContext context, List<MenuEntryBase<String>> items, RelativeRect pos) {
  if (isDesktop) {
    CapyLinkMenu(context, width: 240).show(items, position: pos);
    return;
  }
  mod_menu.showMenu(
    context: context,
    position: pos,
    items: items
        .map((e) => e.build(
            context,
            MenuConfig(
                commonColor: CustomPopupMenuTheme.commonColor,
                height: CustomPopupMenuTheme.height,
                dividerHeight: CustomPopupMenuTheme.dividerHeight)))
        .expand((i) => i)
        .toList(),
    elevation: 8,
  );
}

MenuEntryButton<String> getEntry(
    IconData icon, String title, VoidCallback proc) {
  return MenuEntryButton<String>(
    childBuilder: (style) => capyMenuLabel(icon, title,
        style: style, danger: icon == Icons.delete_outline_rounded),
    proc: proc,
    dismissOnClicked: true,
  );
}
