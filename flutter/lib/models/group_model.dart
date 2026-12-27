import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/hbbs/hbbs.dart';
import 'package:flutter_hbb/common/widgets/peers_view.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'dart:convert';
import '../utils/http_service.dart' as http;

class GroupModel {
  final RxBool groupLoading = false.obs;
  final RxString groupLoadError = "".obs;
  final RxList<Peer> peers = RxList.empty(growable: true);
  final aliasedPeersById = <String, Peer>{}.obs;
  WeakReference<FFI> parent;
  var initialized = false;
  var _cacheLoadOnceFlag = false;
  var _statusCode = 200;
  var _pulling = false;
  var _pullAgain = false;
  var _queuedPullQuiet = true;
  var _pullStale = false;
  List<String>? _pullContext;
  List<String>? _peersContext;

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

  final Map<String, VoidCallback> _peerIdUpdateListeners = {};

  late final Peers peersModel;

  GroupModel(this.parent) {
    peersModel = Peers(
        name: PeersModelName.group,
        getInitPeers: () => peers,
        loadEvent: LoadEvent.group);
  }

  Future<void> pull({force = true, quiet = false}) async {
    if (bind.isDisableGroupPanel()) return;
    if (!gFFI.userModel.isLogin) return;
    if (gFFI.userModel.networkError.isNotEmpty) return;
    if (_pulling) {
      _pullAgain = true;
      _queuedPullQuiet = _queuedPullQuiet && quiet;
      return;
    }
    if (!force && initialized) return;
    _pulling = true;
    try {
      for (var round = 0; round < 2; round++) {
        _pullAgain = false;
        _queuedPullQuiet = true;
        _pullStale = false;
        _statusCode = 200;
        if (!quiet) {
          groupLoading.value = true;
          groupLoadError.value = "";
        }
        try {
          _pullContext = await bind.mainAccountRequestContext();
          if (_pullContext![1].isNotEmpty) {
            await _pull();
            if (await _pullIsCurrent()) {
              _tryHandlePullError();
              initialized = true;
              platformFFI.tryHandle({'name': LoadEvent.group});
              if (_statusCode == 401) {
                gFFI.userModel.refreshCurrentUser(reloadOtherModels: false);
              } else {
                _saveCache();
              }
            }
          } else {
            _pullStale = true;
          }
        } catch (_) {
          await _pullIsCurrent();
        } finally {
          _pullContext = null;
        }
        if (_pullStale) {
          initialized = false;
          groupLoadError.value = '';
          if (round == 0) {
            _pullAgain = true;
            _queuedPullQuiet = _queuedPullQuiet && quiet;
          }
        }
        if (!_pullAgain || round == 1) break;
        quiet = _queuedPullQuiet;
      }
    } finally {
      _pulling = false;
      groupLoading.value = false;
      if (_pullAgain) {
        final nextQuiet = _queuedPullQuiet;
        scheduleMicrotask(() => pull(force: true, quiet: nextQuiet));
      }
    }
  }

  Future<void> _pull() async {
    List<Peer> tmpPeers = List.empty(growable: true);
    if (!await _getPeers(tmpPeers)) {
      return;
    }
    if (!await _pullIsCurrent()) return;
    // recover online
    final oldOnlineIDs = peers.where((e) => e.online).map((e) => e.id).toList();
    _peersContext = _pullContext;
    peers.value = tmpPeers;
    peers
        .where((e) => oldOnlineIDs.contains(e.id))
        .map((e) => e.online = true)
        .toList();
    groupLoadError.value = '';
    _callbackPeerUpdate();
  }

  Future<void> changeAlias(Peer peer, String alias) async {
    final [api, token] = await bind.mainAccountRequestContext();
    final context = _peersContext;
    final rowId = peer.aliasRowId;
    if (context == null ||
        context[0] != api ||
        context[1] != token ||
        token.isEmpty ||
        rowId == null ||
        rowId <= 0 ||
        !peers.contains(peer)) {
      throw translate('Please try later');
    }
    final response = await http.put(
      Uri.parse('$api/api/peer/alias'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'row_id': rowId, 'alias': alias}),
    );
    if (response.statusCode != 204) {
      final result =
          _jsonDecodeResp(decode_http_response(response), response.statusCode);
      throw result['error'] ?? 'HTTP ${response.statusCode}';
    }
    await pull(quiet: true);
  }

  Future<bool> _getPeers(List<Peer> tmpPeers) async {
    try {
      final [apiServer, token] = _pullContext!;
      final api = "$apiServer/api/peers";
      var uri0 = Uri.parse(api);
      final pageSize = 100;
      var total = 0;
      int current = 0;
      do {
        current += 1;
        var queryParameters = {
          'current': current.toString(),
          'pageSize': pageSize.toString(),
        };
        var uri = Uri(
            scheme: uri0.scheme,
            host: uri0.host,
            path: uri0.path,
            port: uri0.port,
            queryParameters: queryParameters);
        final resp =
            await http.get(uri, headers: {'Authorization': 'Bearer $token'});
        _statusCode = resp.statusCode;

        Map<String, dynamic> json =
            _jsonDecodeResp(decode_http_response(resp), resp.statusCode);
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
              for (final p in data) {
                final peerPayload = PeerPayload.fromJson(p);
                final peer = PeerPayload.toPeer(peerPayload);
                if ((peer.aliasRowId ?? 0) <= 0) continue;
                int index = tmpPeers.indexWhere((e) => e.id == peer.id);
                if (index < 0) {
                  tmpPeers.add(peer);
                } else {
                  tmpPeers[index] = peer;
                }
              }
            }
          }
        }
      } while (current * pageSize < total);
      return true;
    } catch (err) {
      groupLoadError.value =
          '${translate('My devices')}: ${translate(err.toString())}';
    }
    return false;
  }

  Map<String, dynamic> _jsonDecodeResp(String body, int statusCode) {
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

  void _saveCache() {
    try {
      final context = _peersContext;
      if (context == null || context != _pullContext) return;
      final map = (<String, dynamic>{
        'api_server': context[0],
        "access_token": context[1],
        'peers': peers.map((e) => e.toGroupCacheJson()).toList()
      });
      bind.mainSaveGroup(json: jsonEncode(map));
    } catch (e) {
      debugPrint('group save:$e');
    }
  }

  Future<void> loadCache() async {
    try {
      if (_cacheLoadOnceFlag || groupLoading.value || initialized) return;
      _cacheLoadOnceFlag = true;
      final rawToken = bind.mainGetLocalOption(key: 'access_token');
      if (rawToken.isEmpty) return;
      final context = await bind.mainAccountRequestContext();
      final access_token = context[1];
      if (access_token != rawToken) return;
      final cache = await bind.mainLoadGroup();
      final currentContext = await bind.mainAccountRequestContext();
      if (currentContext[0] != context[0] ||
          currentContext[1] != access_token) {
        return;
      }
      final data = jsonDecode(cache);
      if (data == null ||
          data['api_server'] != context[0] ||
          data['access_token'] != access_token) {
        return;
      }
      if (groupLoading.value || initialized) return;
      _peersContext = context;
      peers.clear();
      if (data['peers'] is List) {
        for (final peer in data['peers']) {
          final device = Peer.fromJson(peer);
          if ((device.aliasRowId ?? 0) > 0) peers.add(device);
        }
        _callbackPeerUpdate();
      }
    } catch (e) {
      debugPrint("load group cache: $e");
    }
  }

  reset() async {
    initialized = false;
    _peersContext = null;
    groupLoadError.value = '';
    peers.clear();
    _callbackPeerUpdate();
    await bind.mainClearGroup();
  }

  void _callbackPeerUpdate() {
    aliasedPeersById.value = {
      for (final peer in peers)
        if (peer.alias.isNotEmpty) peer.id: peer,
    };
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

  void _tryHandlePullError() {
    if (_statusCode == 401 ||
        _statusCode == 403 ||
        groupLoadError.value.toLowerCase().contains('disabled')) {
      _peersContext = null;
      peers.clear();
      _callbackPeerUpdate();
    }
  }
}
