import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/hbbs/hbbs.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'package:bot_toast/bot_toast.dart';

import '../utils/http_service.dart' as http;
import '../common.dart';

bool _currentAccountBinding(String? binding) =>
    binding == null ||
    bind.mainGetLocalOption(key: 'access_token_deployment') == binding;

bool _matchesAccountBinding(String? binding, Map<String, String> headers) {
  if (binding == null) return true;
  final token = bind.mainGetLocalOption(key: 'access_token');
  return token.isNotEmpty &&
      headers['Authorization'] == 'Bearer $token' &&
      _currentAccountBinding(binding);
}

final syncAbOption = 'sync-ab-with-recent-sessions';
bool shouldSyncAb() {
  return bind.mainGetLocalOption(key: syncAbOption) == 'Y';
}

final filterAbTagOption = 'filter-ab-by-intersection';
bool filterAbTagByIntersection() {
  return bind.mainGetLocalOption(key: filterAbTagOption) == 'Y';
}

const _personalAddressBookName = "My address book";

const kUntagged = "Untagged";

enum ForcePullAb {
  listAndCurrent,
  current,
}

class AbModel {
  final _current = Rx<BaseAb>(DummyAb());
  BaseAb get current => _current.value;
  final books = <String, String>{}.obs;
  Ab? _personal;
  String? get currentGuid => current is Ab ? (current as Ab).guid : null;
  bool get hasAddressBook => current is Ab && gFFI.userModel.isLogin;
  bool get isPersonal => current == _personal;
  bool _reloadPersonal = false;

  RxList<Peer> get currentAbPeers => current.peers;
  RxList<String> get currentAbTags => current.tags;
  RxList<String> get selectedTags => current.selectedTags;

  RxBool get currentAbLoading => current.abLoading;
  bool get currentAbEmpty => current.peers.isEmpty && current.tags.isEmpty;
  final _listPullError = ''.obs;
  RxString get abPullError =>
      _listPullError.value.isNotEmpty ? _listPullError : current.pullError;

  // Only handles peers add/remove
  final Map<String, VoidCallback> _peerIdUpdateListeners = {};

  final filterByIntersection = filterAbTagByIntersection().obs;

  var _syncAllFromRecent = true;
  var _syncFromRecentLock = false;
  var _timerCounter = 0;
  var _maxPeerOneAb = 0;

  late final Peers peersModel;

  WeakReference<FFI> parent;

  AbModel(this.parent) {
    peersModel = Peers(
        name: PeersModelName.addressBook,
        getInitPeers: () => currentAbPeers,
        loadEvent: LoadEvent.addressBook);
    if (!isWeb && !isIOS && !isAndroid) {
      platformFFI.registerEventHandler('address_book_sync', 'address_book_sync',
          (_) async {
        _reloadPersonal = true;
        await pullAb(force: ForcePullAb.current, quiet: true);
      });
    }
    if (desktopType == DesktopType.main && (isWeb || isIOS || isAndroid)) {
      Timer.periodic(Duration(milliseconds: 500), (timer) async {
        if (_timerCounter++ % 6 == 0) {
          if (!gFFI.userModel.isLogin) return;
          if (_personal?.initialized != true) return;
          _syncFromRecent();
        }
      });
    }
  }

  reset() async {
    _current.value = DummyAb();
    books.clear();
    _personal = null;
    _reloadPersonal = false;
    _listPullError.value = '';
    _maxPeerOneAb = 0;
    _syncAllFromRecent = true;
    _refreshTab();
    _callbackPeerUpdate();
    await bind.mainClearAb();
  }

  void clearPullErrors() {
    _listPullError.value = '';
    current.pullError.value = '';
  }

// #region ab
  /// Pulls the address book data from the server.
  ///
  /// `ForcePullAb.listAndCurrent` refreshes the collection list as well.
  /// If `force` is `ForcePullAb.current`, the function will only pull the current address book.
  /// If `quiet` is true, the function will not display any notifications or errors.
  Completer<void>? _pulling;
  ForcePullAb? _queuedPullForce;
  var _queuedPullQuiet = true;
  List<String>? _pullContext;
  var _pullStale = false;

  Future<bool> _pullIsCurrent() async {
    final context = _pullContext;
    if (context == null) return true;
    final current = await bind.mainAccountRequestContext();
    final valid = current[0] == context[0] &&
        current[1] == context[1] &&
        current[1].isNotEmpty;
    if (!valid) _pullStale = true;
    return valid;
  }

  Future<void> pullAb({required ForcePullAb force, required bool quiet}) async {
    if (bind.isDisableAb()) return;
    if (!gFFI.userModel.isLogin) return;
    if (gFFI.userModel.networkError.isNotEmpty) return;
    final active = _pulling;
    if (active != null) {
      if (force == ForcePullAb.listAndCurrent ||
          _queuedPullForce != ForcePullAb.listAndCurrent) {
        _queuedPullForce = force;
      }
      _queuedPullQuiet = _queuedPullQuiet && quiet;
      // Selection and writes must wait for the queued book to finish loading.
      return active.future;
    }
    final pending = _pulling = Completer<void>();
    var retried = false;
    try {
      while (true) {
        _queuedPullForce = null;
        _queuedPullQuiet = true;
        _pullStale = false;
        if (!quiet) {
          _listPullError.value = '';
          current.pullError.value = '';
        }
        try {
          _pullContext = await bind.mainAccountRequestContext();
          if (_pullContext![1].isNotEmpty) {
            await _pullAb(force: force, quiet: quiet);
            if (await _pullIsCurrent()) {
              _refreshTab();
            }
          } else {
            _pullStale = true;
          }
        } catch (_) {
          await _pullIsCurrent();
        } finally {
          _pullContext = null;
        }
        if (_pullStale && !retried) {
          retried = true;
          _queuedPullForce = ForcePullAb.listAndCurrent;
          _queuedPullQuiet = _queuedPullQuiet && quiet;
        }
        if (_pullStale) {
          _listPullError.value = '';
          current.pullError.value = '';
        }
        final next = _queuedPullForce;
        if (next == null) break;
        force = next;
        quiet = _queuedPullQuiet;
      }
    } finally {
      _pulling = null;
      pending.complete();
    }
  }

  Future<void> _pullAb(
      {required ForcePullAb force, required bool quiet}) async {
    final binding = bind.mainGetLocalOption(key: 'access_token_deployment');
    if (_personal != null && _personal!.binding != binding) await reset();
    if (_personal == null || force == ForcePullAb.listAndCurrent) {
      try {
        final names = await _getBooks(quiet: quiet);
        if (names == null || !await _pullIsCurrent()) return;
        final guid = names.keys.first;
        if (_personal == null) {
          await _getAbSettings(quiet: quiet);
          if (!await _pullIsCurrent()) return;
        }
        if (_personal?.guid != guid) {
          _personal = Ab(guid, binding);
          _syncAllFromRecent = true;
        }
        books.value = names;
        if (!names.containsKey(currentGuid)) _activate(_personal!);
      } catch (e) {
        debugPrint("pull ab list error: $e");
        _setListPullError(e, quiet: quiet);
        return;
      }
    }
    final ab = current;
    final personal = _personal;
    final reloadPersonal = _reloadPersonal;
    _reloadPersonal = false;
    if (reloadPersonal && personal != null && personal != ab) {
      await personal.pullAb(quiet: true);
      if (!await _pullIsCurrent()) return;
    }
    await ab.pullAb(quiet: quiet);
    if (!await _pullIsCurrent()) return;
    if (ab == current) _callbackPeerUpdate();
    if (ab == personal || reloadPersonal) _saveCache();
  }

  void _setListPullError(Object err, {required bool quiet, int? statusCode}) {
    if (!quiet) {
      _listPullError.value =
          '${translate('pull_ab_failed_tip')}: ${translate(err.toString())}';
    }
    if (statusCode == 401) {
      gFFI.userModel.refreshCurrentUser(reloadOtherModels: false);
    }
  }

  Future<bool> _getAbSettings({required bool quiet}) async {
    int? statusCode;
    try {
      final (apiServer, accountHeaders) = await getAccountHttpContext();
      final api = "$apiServer/api/ab/settings";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      _setEmptyBody(headers);
      final resp = await http.post(Uri.parse(api), headers: headers);
      statusCode = resp.statusCode;
      if (statusCode == 404) {
        return false;
      }
      Map<String, dynamic> json =
          _jsonDecodeRespMap(decode_http_response(resp), resp.statusCode);
      if (json.containsKey('error')) {
        throw json['error'];
      }
      if (statusCode != 200) {
        throw 'HTTP $statusCode';
      }
      _maxPeerOneAb = json['max_peer_one_ab'] ?? 0;
      return true;
    } catch (err) {
      debugPrint('get ab settings err: ${err.toString()}');
      _setListPullError(err, quiet: quiet, statusCode: statusCode);
    }
    return false;
  }

  Future<Map<String, String>?> _getBooks({required bool quiet}) async {
    int? statusCode;
    try {
      final (apiServer, accountHeaders) = await getAccountHttpContext();
      final api = "$apiServer/api/ab/personal";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      _setEmptyBody(headers);
      final resp = await http.post(Uri.parse(api), headers: headers);
      statusCode = resp.statusCode;
      Map<String, dynamic> json =
          _jsonDecodeRespMap(decode_http_response(resp), resp.statusCode);
      if (json.containsKey('error')) {
        throw json['error'];
      }
      if (statusCode != 200) {
        throw 'HTTP $statusCode';
      }
      final guid = json['guid'];
      if (guid is! String || guid.isEmpty) throw 'Invalid address book ID';
      return {
        guid: translate(_personalAddressBookName),
        for (final entry in json['collections'] as List)
          entry['guid'] as String: entry['name'] as String,
      };
    } catch (err) {
      debugPrint('get personal ab err: ${err.toString()}');
      _setListPullError(err, quiet: quiet, statusCode: statusCode);
    }
    return null;
  }

  void _activate(Ab book) {
    final tabs = parent.target?.peerTabModel;
    if (tabs != null && tabs.currentTab == PeerTabIndex.ab.index) {
      tabs.setMultiSelectionMode(false);
      tabs.setCurrentTabCachedPeers([]);
      peerSearchTextController.clear();
      peerSearchText.value = '';
    }
    _current.value = book;
    book.selectedTags.clear();
    _refreshTab();
    _callbackPeerUpdate();
  }

  Future<void> selectBook(String guid) async {
    final personal = _personal;
    if (personal == null || !books.containsKey(guid) || guid == currentGuid) {
      return;
    }
    _activate(guid == personal.guid ? personal : Ab(guid, personal.binding));
    await pullAb(force: ForcePullAb.current, quiet: false);
  }

  Future<void> createBook(String name) async {
    final personal = _personal;
    if (personal == null) throw translate('Please try later');
    if (name.isEmpty) throw translate('Can not be empty');
    final context = await bind.mainAccountRequestContext();
    if (personal != _personal ||
        context[1].isEmpty ||
        !_currentAccountBinding(personal.binding)) {
      throw translate('Please try later');
    }
    final resp = await http.post(Uri.parse('${context[0]}/api/ab/collection'),
        headers: {
          'Authorization': 'Bearer ${context[1]}',
          'Content-Type': 'application/json'
        },
        body: jsonEncode({'name': name}));
    final data =
        _jsonDecodeRespMap(decode_http_response(resp), resp.statusCode);
    if (resp.statusCode != 200 || data['error'] != null) {
      throw data['error'] ?? 'HTTP ${resp.statusCode}';
    }
    // An older list response must not replace the newly created collection.
    await _pulling?.future;
    final latest = await bind.mainAccountRequestContext();
    if (personal != _personal ||
        latest[0] != context[0] ||
        latest[1] != context[1]) {
      throw translate('Please try later');
    }
    final guid = data['guid'] as String;
    books[guid] = data['name'] as String;
    await selectBook(guid);
  }

// #endregion

// #region peer
  Future<String?> addIdToCurrent(
      String id, String alias, List<dynamic> tags, String note) async {
    if (idContainByCurrent(id)) {
      return translate('Already exists');
    }
    return addPeersTo([
      {
        'id': id,
        'alias': alias,
        'tags': tags,
        if (note.isNotEmpty) 'note': note,
      }
    ]);
  }

  // Use Map<String, dynamic> rather than Peer to distinguish between empty and null
  Future<String?> addPeersTo(List<Map<String, dynamic>> ps) async {
    final ab = current;
    if (!ab.initialized) await _pulling?.future;
    if (ab != current || !ab.initialized) return translate('Please try later');
    for (var p in ps) {
      // Only the verified password sync may attach a hash.
      p.remove('hash');
      ab.removeNonExistentTags(p);
    }
    final errMsg = await ab.addPeers(ps);
    if (ab != current) return errMsg;
    await pullAb(force: ForcePullAb.current, quiet: false);
    _syncAllFromRecent = true;
    return errMsg;
  }

  Future<bool> changeTagForPeers(List<String> ids, List<dynamic> tags) async {
    bool ret = await current.changeTagForPeers(ids, tags);
    await pullAb(force: ForcePullAb.current, quiet: false);
    return ret;
  }

  Future<bool> changeAlias({required String id, required String alias}) async {
    bool res = await current.changeAlias(id: id, alias: alias);
    await pullAb(force: ForcePullAb.current, quiet: false);
    return res;
  }

  Future<bool> changeNote({required String id, required String note}) async {
    bool res = await current.changeNote(id: id, note: note);
    await pullAb(force: ForcePullAb.current, quiet: false);
    return res;
  }

  Future<bool> changePersonalHashPassword(String id, String hash,
      {String? accountBinding}) async {
    if (!hasAddressBook || !_currentAccountBinding(accountBinding)) {
      return false;
    }
    final ab = _personal;
    if (ab == null) return false;
    final ret = await ab.changePersonalHashPassword(id, hash,
        accountBinding: accountBinding);
    if (ab != _personal || !_currentAccountBinding(accountBinding)) {
      return false;
    }
    _reloadPersonal = true;
    await pullAb(force: ForcePullAb.current, quiet: true);
    return ret && ab == _personal && _currentAccountBinding(accountBinding);
  }

  Future<bool> deletePeers(List<String> ids) async {
    final ret = await current.deletePeers(ids);
    await pullAb(force: ForcePullAb.current, quiet: false);
    return ret;
  }

// #endregion

// #region tags
  Future<bool> addTags(List<String> tagList) async {
    tagList.removeWhere((e) => e == kUntagged);
    final ret = await current.addTags(tagList, {});
    await pullAb(force: ForcePullAb.current, quiet: false);
    return ret;
  }

  Future<bool> renameTag(String oldTag, String newTag) async {
    final ret = await current.renameTag(oldTag, newTag);
    if (ret && selectedTags.contains(oldTag)) {
      selectedTags[selectedTags.indexOf(oldTag)] = newTag;
    }
    await pullAb(force: ForcePullAb.current, quiet: false);
    return ret;
  }

  Future<bool> setTagColor(String tag, Color color) async {
    final ret = await current.setTagColor(tag, color);
    await pullAb(force: ForcePullAb.current, quiet: false);
    return ret;
  }

  Future<bool> deleteTag(String tag) async {
    final ret = await current.deleteTag(tag);
    await pullAb(force: ForcePullAb.current, quiet: false);
    return ret;
  }

// #endregion

// #region sync from recent
  Future<void> _syncFromRecent() async {
    if (!_syncFromRecentLock) {
      _syncFromRecentLock = true;
      await _syncFromRecentWithoutLock();
      _syncFromRecentLock = false;
    }
  }

  Future<void> _syncFromRecentWithoutLock() async {
    final binding = bind.mainGetLocalOption(key: 'access_token_deployment');
    if (binding.isEmpty) return;
    Future<List<Peer>> getRecentPeers() async {
      try {
        List<String> filteredPeerIDs;
        if (_syncAllFromRecent) {
          _syncAllFromRecent = false;
          filteredPeerIDs = [];
        } else {
          final new_stored_str = await bind.mainGetNewStoredPeers();
          if (new_stored_str.isEmpty) return [];
          filteredPeerIDs = (jsonDecode(new_stored_str) as List<dynamic>)
              .map((e) => e.toString())
              .toList();
          if (filteredPeerIDs.isEmpty) return [];
        }
        final loadStr = await bind.mainLoadRecentPeersForAb(
            filter: jsonEncode([filteredPeerIDs, binding]));
        if (loadStr.isEmpty) {
          return [];
        }
        List<dynamic> mapPeers = jsonDecode(loadStr);
        List<Peer> recents = List.empty(growable: true);
        for (var m in mapPeers) {
          if (m is Map<String, dynamic>) {
            recents.add(Peer.fromJson(m));
          }
        }
        return recents;
      } catch (e) {
        debugPrint('getRecentPeers: $e');
      }
      return [];
    }

    try {
      if (!shouldSyncAb()) return;
      final recents = await getRecentPeers();
      if (recents.isEmpty || !_currentAccountBinding(binding)) return;
      final personal = _personal;
      if (personal != null && personal.initialized) {
        await personal.syncFromRecent(recents, accountBinding: binding);
      }
    } catch (e) {
      debugPrint('_syncFromRecentWithoutLock: $e');
    }
  }

  Future<void> setShouldAsync(bool v) async {
    await bind.mainSetLocalOption(
        key: syncAbOption, value: v ? 'Y' : defaultOptionNo);
    _syncAllFromRecent = true;
    _timerCounter = 0;
    _saveCache();
  }

// #endregion

// #region cache
  // Native password lookup and background sync still use this snapshot.
  // The address book UI only loads entries from the account API.
  _saveCache() {
    final ab = _personal;
    if (ab == null ||
        !ab.initialized ||
        !gFFI.userModel.isLogin ||
        !_currentAccountBinding(ab.binding)) {
      return;
    }
    try {
      Map<String, dynamic> m = <String, dynamic>{
        "access_token": bind.mainGetLocalOption(key: 'access_token'),
        "ab_entries": [
          {
            "guid": ab.guid,
            "name": _personalAddressBookName,
            "tags": ab.tags,
            "peers": ab.peers.map((e) => e.toCustomJson()).toList(),
            "tag_colors": jsonEncode(ab.tagColors)
          }
        ],
        "current_ab_name": _personalAddressBookName,
        "sync_enabled": shouldSyncAb(),
      };
      bind.mainSaveAb(json: jsonEncode(m));
    } catch (e) {
      debugPrint('ab save:$e');
    }
  }

// #endregion

// #region tools
  Peer? find(String id) {
    return currentAbPeers.firstWhereOrNull((e) => e.id == id);
  }

  bool idContainByCurrent(String id) {
    return currentAbPeers.where((element) => element.id == id).isNotEmpty;
  }

  void unsetSelectedTags() {
    selectedTags.clear();
  }

  List<dynamic> getPeerTags(String id) {
    final it = currentAbPeers.where((p0) => p0.id == id);
    if (it.isEmpty) {
      return [];
    } else {
      return it.first.tags;
    }
  }

  String getPeerNote(String id) {
    final it = currentAbPeers.where((p0) => p0.id == id);
    if (it.isEmpty) {
      return '';
    } else {
      return it.first.note;
    }
  }

  Color getCurrentAbTagColor(String tag) {
    if (tag == kUntagged) {
      return MyTheme.accent;
    }
    int? colorValue = current.tagColors[tag];
    if (colorValue != null) {
      return Color(colorValue);
    }
    return str2color2(tag, existing: current.tagColors.values.toList());
  }

  bool isCurrentAbFull(bool warn) {
    final res = current.isFull();
    if (res && warn) {
      BotToast.showText(
          contentColor: Colors.red, text: translate('exceed_max_devices'));
    }
    return res;
  }

  void _refreshTab() {
    platformFFI.tryHandle({'name': LoadEvent.addressBook});
  }

  void _callbackPeerUpdate() {
    for (var listener in _peerIdUpdateListeners.values) {
      listener();
    }
  }

  void addPeerUpdateListener(String key, VoidCallback listener) {
    _peerIdUpdateListeners[key] = listener;
  }

  void removePeerUpdateListener(String key) {
    _peerIdUpdateListeners.remove(key);
  }

// #endregion
}

abstract class BaseAb {
  final peers = List<Peer>.empty(growable: true).obs;
  final RxList<String> tags = <String>[].obs;
  final RxMap<String, int> tagColors = Map<String, int>.fromEntries([]).obs;
  final selectedTags = List<String>.empty(growable: true).obs;

  final pullError = "".obs;
  final abLoading = false
      .obs; // Indicates whether the UI should show a loading state for the address book.
  var abPulling =
      false; // Tracks whether a pull operation is currently in progress to prevent concurrent pulls. Unlike abLoading, this is not tied to UI updates.
  bool initialized = false;

  Future<void> pullAb({quiet = false}) async {
    if (abPulling) return;
    abPulling = true;
    if (!quiet) {
      abLoading.value = true;
      pullError.value = "";
    }
    initialized = false;
    try {
      initialized = await pullAbImpl(quiet: quiet);
    } catch (e) {
      debugPrint("Error occurred while pulling address book: $e");
    } finally {
      abLoading.value = false;
      abPulling = false;
    }
  }

  Future<bool> pullAbImpl({quiet = false});

  Future<String?> addPeers(List<Map<String, dynamic>> ps);

  removeNonExistentTags(Map<String, dynamic> p) {
    final oldTags = p.remove('tags');
    if (oldTags is List) {
      p['tags'] = oldTags.where(tags.contains).toList();
    }
  }

  Future<bool> changeTagForPeers(List<String> ids, List<dynamic> tags);

  Future<bool> changeAlias({required String id, required String alias});

  Future<bool> changeNote({required String id, required String note});

  Future<bool> changePersonalHashPassword(String id, String hash,
      {String? accountBinding});

  Future<bool> deletePeers(List<String> ids);

  Future<bool> addTags(List<String> tagList, Map<String, int> tagColorMap);

  Future<bool> renameTag(String oldTag, String newTag);

  Future<bool> setTagColor(String tag, Color color);

  Future<bool> deleteTag(String tag);

  bool isFull();

  Future<void> syncFromRecent(List<Peer> recents, {String? accountBinding});
}

class Ab extends BaseAb {
  final String guid;
  final String binding;

  Ab(this.guid, this.binding);

  // GUIDs can repeat on different deployments. Never use a different
  // session's headers for a book already loaded into the UI.
  Future<(String, Map<String, String>)> _requestContext() async {
    final context = await getAccountHttpContext();
    if (!_matchesAccountBinding(binding, context.$2)) {
      throw translate('Please try later');
    }
    return context;
  }

  @override
  bool isFull() {
    return gFFI.abModel._maxPeerOneAb > 0 &&
        peers.length >= gFFI.abModel._maxPeerOneAb;
  }

  @override
  Future<bool> pullAbImpl({quiet = false}) async {
    final tmpPeers = <Peer>[];
    final tmpTags = <AbTag>[];
    if (!await _fetchPeers(tmpPeers, quiet: quiet) ||
        !await _fetchTags(tmpTags, quiet: quiet) ||
        !await gFFI.abModel._pullIsCurrent()) {
      return false;
    }
    peers.value = tmpPeers;
    tags.value = tmpTags.map((e) => e.name).toList();
    Map<String, int> tmpTagColors = {};
    for (var t in tmpTags) {
      tmpTagColors[t.name] = t.color;
    }
    tagColors.value = tmpTagColors;
    selectedTags.removeWhere((tag) => tag != kUntagged && !tags.contains(tag));
    return true;
  }

  Future<bool> _fetchPeers(List<Peer> tmpPeers, {quiet = false}) async {
    final (apiServer, accountHeaders) = await _requestContext();
    final api = "$apiServer/api/ab/peers";
    int? statusCode;
    try {
      var uri0 = Uri.parse(api);
      final pageSize = 100;
      var total = 0;
      int current = 0;
      do {
        current += 1;
        var uri = Uri(
            scheme: uri0.scheme,
            host: uri0.host,
            path: uri0.path,
            port: uri0.port,
            queryParameters: {
              'current': current.toString(),
              'pageSize': pageSize.toString(),
              'ab': guid,
            });
        var headers = Map<String, String>.of(accountHeaders);
        headers['Content-Type'] = "application/json";
        _setEmptyBody(headers);
        final resp = await http.post(uri, headers: headers);
        statusCode = resp.statusCode;
        Map<String, dynamic> json =
            _jsonDecodeRespMap(decode_http_response(resp), resp.statusCode);
        if (json.containsKey('error')) {
          throw json['error'];
        }
        if (resp.statusCode != 200) {
          throw 'HTTP ${resp.statusCode}';
        }
        if (json.containsKey('total')) {
          if (total == 0) total = json['total'];
          if (json.containsKey('data')) {
            final data = json['data'];
            if (data is List) {
              for (final peer in data) {
                final u = Peer.fromJson(peer);
                int index = tmpPeers.indexWhere((e) => e.id == u.id);
                if (index < 0) {
                  tmpPeers.add(u);
                } else {
                  tmpPeers[index] = u;
                }
              }
            }
          }
        }
      } while (current * pageSize < total);
      return true;
    } catch (err) {
      if (!quiet) {
        pullError.value =
            '${translate('pull_ab_failed_tip')}: ${translate(err.toString())}';
      }
    } finally {
      if (pullError.isNotEmpty) {
        if (statusCode == 401) {
          gFFI.userModel.refreshCurrentUser(reloadOtherModels: false);
        }
      }
    }
    return false;
  }

  Future<bool> _fetchTags(List<AbTag> tmpTags, {quiet = false}) async {
    final (apiServer, accountHeaders) = await _requestContext();
    final api = "$apiServer/api/ab/tags/$guid";
    int? statusCode;
    try {
      var uri0 = Uri.parse(api);
      var uri = Uri(
        scheme: uri0.scheme,
        host: uri0.host,
        path: uri0.path,
        port: uri0.port,
      );
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      _setEmptyBody(headers);
      final resp = await http.post(uri, headers: headers);
      statusCode = resp.statusCode;
      List<dynamic> json =
          _jsonDecodeRespList(decode_http_response(resp), resp.statusCode);
      if (resp.statusCode != 200) {
        throw 'HTTP ${resp.statusCode}';
      }

      for (final d in json) {
        final t = AbTag.fromJson(d);
        int index = tmpTags.indexWhere((e) => e.name == t.name);
        if (index < 0) {
          tmpTags.add(t);
        } else {
          tmpTags[index] = t;
        }
      }
      return true;
    } catch (err) {
      if (!quiet) {
        pullError.value =
            '${translate('pull_ab_failed_tip')}: ${translate(err.toString())}';
      }
    } finally {
      if (pullError.isNotEmpty) {
        if (statusCode == 401) {
          gFFI.userModel.refreshCurrentUser(reloadOtherModels: false);
        }
      }
    }
    return false;
  }

// #region Peers
  @override
  Future<String?> addPeers(List<Map<String, dynamic>> ps) async {
    try {
      final (apiServer, accountHeaders) = await _requestContext();
      final api = "$apiServer/api/ab/peer/add/$guid";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      final ids = peers.map((peer) => peer.id).toSet();
      var added = false;
      for (final p in ps) {
        if (!ids.add(p['id'] as String)) continue;
        if (isFull()) {
          return translate("exceed_max_devices");
        }
        String body = jsonEncode(p);
        final resp =
            await http.post(Uri.parse(api), headers: headers, body: body);
        if (resp.statusCode == 409) continue;
        final errMsg = _jsonDecodeActionResp(resp);
        if (errMsg.isNotEmpty) {
          return errMsg;
        }
        added = true;
      }
      if (!added) return translate('Already exists');
    } catch (err) {
      return err.toString();
    }
    return null;
  }

  @override
  Future<bool> changeTagForPeers(List<String> ids, List<dynamic> tags) async {
    try {
      final (apiServer, accountHeaders) = await _requestContext();
      final api = "$apiServer/api/ab/peer/update/$guid";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      var ret = true;
      for (var id in ids) {
        final body = jsonEncode({"id": id, "tags": tags});
        final resp =
            await http.put(Uri.parse(api), headers: headers, body: body);
        final errMsg = _jsonDecodeActionResp(resp);
        if (errMsg.isNotEmpty) {
          BotToast.showText(contentColor: Colors.red, text: errMsg);
          ret = false;
          break;
        }
      }
      return ret;
    } catch (err) {
      debugPrint('changeTagForPeers err: ${err.toString()}');
      return false;
    }
  }

  @override
  Future<bool> changeAlias({required String id, required String alias}) async {
    try {
      final (apiServer, accountHeaders) = await _requestContext();
      final api = "$apiServer/api/ab/peer/update/$guid";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      final body = jsonEncode({"id": id, "alias": alias});
      final resp = await http.put(Uri.parse(api), headers: headers, body: body);
      final errMsg = _jsonDecodeActionResp(resp);
      if (errMsg.isNotEmpty) {
        BotToast.showText(contentColor: Colors.red, text: errMsg);
        return false;
      }
      return true;
    } catch (err) {
      debugPrint('changeAlias err: ${err.toString()}');
      return false;
    }
  }

  @override
  Future<bool> changeNote({required String id, required String note}) async {
    try {
      final (apiServer, accountHeaders) = await _requestContext();
      final api = "$apiServer/api/ab/peer/update/$guid";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      final body = jsonEncode({"id": id, "note": note});
      final resp = await http.put(Uri.parse(api), headers: headers, body: body);
      final errMsg = _jsonDecodeActionResp(resp);
      if (errMsg.isNotEmpty) {
        BotToast.showText(contentColor: Colors.red, text: errMsg);
        return false;
      }
      return true;
    } catch (err) {
      debugPrint('changeNote err: ${err.toString()}');
      return false;
    }
  }

  @override
  Future<bool> changePersonalHashPassword(String id, String hash,
      {String? accountBinding}) async {
    if (!peers.any((e) => e.id == id)) return true;
    try {
      final (apiServer, accountHeaders) = await _requestContext();
      if (!_matchesAccountBinding(accountBinding, accountHeaders)) return false;
      final api = "$apiServer/api/ab/peer/update/$guid";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      final body = jsonEncode({"id": id, "hash": hash});
      final resp = await http.put(Uri.parse(api), headers: headers, body: body);
      final errMsg = _jsonDecodeActionResp(resp);
      if (errMsg.isNotEmpty) {
        BotToast.showText(contentColor: Colors.red, text: errMsg);
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> syncFromRecent(List<Peer> recents,
      {String? accountBinding}) async {
    var updated = false;
    final (apiServer, accountHeaders) = await _requestContext();
    if (!_matchesAccountBinding(accountBinding, accountHeaders)) return;
    final api = "$apiServer/api/ab/peer/update/$guid";
    var headers = Map<String, String>.of(accountHeaders);
    headers['Content-Type'] = "application/json";

    Future<void> trySyncOnePeer(Peer p, Peer r) async {
      final map = <String, String>{};
      if (p.sameServer != true &&
          r.username.isNotEmpty &&
          p.username != r.username) {
        map['username'] = r.username;
      }
      if (p.sameServer != true &&
          r.hostname.isNotEmpty &&
          p.hostname != r.hostname) {
        map['hostname'] = r.hostname;
      }
      if (p.sameServer != true &&
          r.platform.isNotEmpty &&
          p.platform != r.platform) {
        map['platform'] = r.platform;
      }
      if (r.hash.isNotEmpty && p.hash != r.hash) {
        map['hash'] = r.hash;
      }
      if (map.isEmpty) return;
      map['id'] = p.id;
      final resp = await http.put(Uri.parse(api),
          headers: headers, body: jsonEncode(map));
      if (_jsonDecodeActionResp(resp).isEmpty) updated = true;
    }

    try {
      for (final p in peers.toList()) {
        if (gFFI.abModel._personal != this ||
            !_matchesAccountBinding(accountBinding, accountHeaders)) {
          break;
        }
        final recent = recents.firstWhereOrNull((e) => e.id == p.id);
        if (recent != null) await trySyncOnePeer(p, recent);
      }
    } finally {
      if (updated &&
          gFFI.abModel._personal == this &&
          _matchesAccountBinding(accountBinding, accountHeaders)) {
        gFFI.abModel._reloadPersonal = true;
        await gFFI.abModel.pullAb(force: ForcePullAb.current, quiet: true);
      }
    }
  }

  @override
  Future<bool> deletePeers(List<String> ids) async {
    try {
      final (apiServer, accountHeaders) = await _requestContext();
      final api = "$apiServer/api/ab/peer/$guid";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      final body = jsonEncode(ids);
      final resp =
          await http.delete(Uri.parse(api), headers: headers, body: body);
      final errMsg = _jsonDecodeActionResp(resp);
      if (errMsg.isNotEmpty) {
        BotToast.showText(contentColor: Colors.red, text: errMsg);
        return false;
      }
      return true;
    } catch (err) {
      debugPrint('deletePeers err: ${err.toString()}');
      return false;
    }
  }
// #endregion

// #region Tags
  @override
  Future<bool> addTags(
      List<String> tagList, Map<String, int> tagColorMap) async {
    try {
      final (apiServer, accountHeaders) = await _requestContext();
      final api = "$apiServer/api/ab/tag/add/$guid";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      for (var t in tagList) {
        final body = jsonEncode({
          "name": t,
          "color": tagColorMap[t] ??
              str2color2(t, existing: tagColors.values.toList()).value,
        });
        final resp =
            await http.post(Uri.parse(api), headers: headers, body: body);
        final errMsg = _jsonDecodeActionResp(resp);
        if (errMsg.isNotEmpty) {
          BotToast.showText(contentColor: Colors.red, text: errMsg);
          return false;
        }
      }
      return true;
    } catch (err) {
      debugPrint('addTags err: ${err.toString()}');
      return false;
    }
  }

  @override
  Future<bool> renameTag(String oldTag, String newTag) async {
    if (tags.contains(newTag)) {
      BotToast.showText(
          contentColor: Colors.red, text: 'Tag $newTag already exists');
      return false;
    }
    try {
      final (apiServer, accountHeaders) = await _requestContext();
      final api = "$apiServer/api/ab/tag/rename/$guid";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      final body = jsonEncode({
        "old": oldTag,
        "new": newTag,
      });
      final resp = await http.put(Uri.parse(api), headers: headers, body: body);
      final errMsg = _jsonDecodeActionResp(resp);
      if (errMsg.isNotEmpty) {
        BotToast.showText(contentColor: Colors.red, text: errMsg);
        return false;
      }
      return true;
    } catch (err) {
      debugPrint('renameTag err: ${err.toString()}');
      return false;
    }
  }

  @override
  Future<bool> setTagColor(String tag, Color color) async {
    try {
      final (apiServer, accountHeaders) = await _requestContext();
      final api = "$apiServer/api/ab/tag/update/$guid";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      final body = jsonEncode({
        "name": tag,
        "color": color.value,
      });
      final resp = await http.put(Uri.parse(api), headers: headers, body: body);
      final errMsg = _jsonDecodeActionResp(resp);
      if (errMsg.isNotEmpty) {
        BotToast.showText(contentColor: Colors.red, text: errMsg);
        return false;
      }
      return true;
    } catch (err) {
      debugPrint('setTagColor err: ${err.toString()}');
      return false;
    }
  }

  @override
  Future<bool> deleteTag(String tag) async {
    try {
      final (apiServer, accountHeaders) = await _requestContext();
      final api = "$apiServer/api/ab/tag/$guid";
      var headers = Map<String, String>.of(accountHeaders);
      headers['Content-Type'] = "application/json";
      final body = jsonEncode([tag]);
      final resp =
          await http.delete(Uri.parse(api), headers: headers, body: body);
      final errMsg = _jsonDecodeActionResp(resp);
      if (errMsg.isNotEmpty) {
        BotToast.showText(contentColor: Colors.red, text: errMsg);
        return false;
      }
      return true;
    } catch (err) {
      debugPrint('deleteTag err: ${err.toString()}');
      return false;
    }
  }

// #endregion
}

// DummyAb is for current ab is null
class DummyAb extends BaseAb {
  @override
  bool isFull() {
    return false;
  }

  @override
  Future<String?> addPeers(List<Map<String, dynamic>> ps) async {
    return "dummpy";
  }

  @override
  Future<bool> addTags(
      List<String> tagList, Map<String, int> tagColorMap) async {
    return false;
  }

  @override
  Future<bool> changeAlias({required String id, required String alias}) async {
    return false;
  }

  @override
  Future<bool> changeNote({required String id, required String note}) async {
    return false;
  }

  @override
  Future<bool> changePersonalHashPassword(String id, String hash,
      {String? accountBinding}) async {
    return false;
  }

  @override
  Future<bool> changeTagForPeers(List<String> ids, List tags) async {
    return false;
  }

  @override
  Future<bool> deletePeers(List<String> ids) async {
    return false;
  }

  @override
  Future<bool> deleteTag(String tag) async {
    return false;
  }

  @override
  Future<bool> pullAbImpl({quiet = false}) async {
    return false;
  }

  @override
  Future<bool> renameTag(String oldTag, String newTag) async {
    return false;
  }

  @override
  Future<bool> setTagColor(String tag, Color color) async {
    return false;
  }

  @override
  Future<void> syncFromRecent(List<Peer> recents,
      {String? accountBinding}) async {}
}

Map<String, dynamic> _jsonDecodeRespMap(String body, int statusCode) {
  try {
    Map<String, dynamic> json = jsonDecode(body);
    return json;
  } catch (e) {
    final err = body.isNotEmpty && body.length < 128 ? body : e.toString();
    if (statusCode != 200) {
      throw 'HTTP $statusCode, $err';
    }
    throw err;
  }
}

List<dynamic> _jsonDecodeRespList(String body, int statusCode) {
  try {
    List<dynamic> json = jsonDecode(body);
    return json;
  } catch (e) {
    final err = body.isNotEmpty && body.length < 128 ? body : e.toString();
    if (statusCode != 200) {
      throw 'HTTP $statusCode, $err';
    }
    throw err;
  }
}

String _jsonDecodeActionResp(http.Response resp) {
  var errMsg = '';
  if (resp.statusCode == 200 && resp.body.isEmpty) {
    // ok
  } else {
    try {
      errMsg = jsonDecode(resp.body)['error'].toString();
    } catch (_) {}
    if (errMsg.isEmpty) {
      if (resp.statusCode != 200) {
        errMsg = 'HTTP ${resp.statusCode}';
      }
      if (resp.body.isNotEmpty) {
        if (errMsg.isNotEmpty) {
          errMsg += ', ';
        }
        errMsg += resp.body;
      }
      if (errMsg.isEmpty) {
        errMsg = "unknown error";
      }
    }
  }
  return errMsg;
}

// https://github.com/seanmonstar/reqwest/issues/838
void _setEmptyBody(Map<String, String> headers) {
  headers['Content-Length'] = '0';
}
