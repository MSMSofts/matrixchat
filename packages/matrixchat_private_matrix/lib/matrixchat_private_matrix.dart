// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';
import 'package:matrixchat_private/matrixchat_private.dart';

import 'room_mode.dart';

export 'package:matrixchat_private/matrixchat_private.dart';
export 'room_mode.dart';

/// Public device keys are pinned locally after interactive Matrix
/// verification. Never construct a pin from an unverified remote event.
final class PrivateDevicePin {
  PrivateDevicePin(this.userId, this.deviceId, this.curve25519, this.ed25519) {
    if (!userId.startsWith('@') || deviceId.isEmpty ||
        !_validKey(curve25519) || !_validKey(ed25519)) {
      throw ArgumentError('Invalid Private Matrix device pin');
    }
  }
  final String userId, deviceId, curve25519, ed25519;
  static bool _validKey(String value) {
    try { return value.length <= 48 && base64.decode(base64.normalize(value)).length == 32; }
    catch (_) { return false; }
  }
}

/// Direct Matrix 18.0.0 bridge. Experimental; not linked into app composer.
/// No network entry point takes a PSK/password or unencrypted attachment.
final class MatrixPrivateTransport implements PrivateMatrixMediaTransport {
  MatrixPrivateTransport({
    required this.room,
    required this.local,
    required this.peer,
  }) {
    if (local.userId == peer.userId) throw ArgumentError('Private room must be two-person');
  }
  final Room room;
  final PrivateDevicePin local, peer;
  Client get _client => room.client;
  bool _sending = false;
  static const _algorithm = 'm.megolm.v1.aes-sha2';

  void _requireRoom() {
    final server = _client.baseUri;
    const allowLocalTestHttp = bool.fromEnvironment('MATRIXCHAT_ALLOW_LOCAL_TEST_HTTP');
    final localTestHttp = allowLocalTestHttp && server != null &&
        server.scheme == 'http' &&
        const {'localhost', '127.0.0.1', '10.0.2.2'}.contains(server.host);
    if (!privateLabEnabled || _client is! PrivateLabClient ||
        _client.userID != local.userId || _client.deviceID != local.deviceId ||
        !_client.isLogged() || !_client.encryptionEnabled ||
        _client.getRoomById(room.id) != room ||
        room.encryptionAlgorithm != _algorithm ||
        room.membership != Membership.join ||
        server == null || (server.scheme != 'https' && !localTestHttp) || server.host.isEmpty ||
        server.userInfo.isNotEmpty || server.hasQuery || server.hasFragment) {
      throw StateError('Private Matrix room unavailable');
    }
  }

  /// Require complete fresh member list, no invites/knocks, one exact
  /// locally verified and pinned device per participant. Fresh query must
  /// match the local verified identity; no trust-on-first-use.
  @override
  Future<PrivateRoomEvidence> currentEvidence() async {
    _requireRoom();
    final participants = await room.requestParticipants(
      const [Membership.join, Membership.invite, Membership.knock],
      true, true, true,
    );
    final users = {local.userId, peer.userId};
    if (participants.length != 2 || participants.any((p) =>
        p.membership != Membership.join || !users.contains(p.id)) ||
        participants.map((p) => p.id).toSet().length != 2) {
      throw StateError('Private room membership changed');
    }
    await _client.userDeviceKeysLoading;
    final query = await _client.queryKeys({for (final id in users) id: <String>[]},
      timeout: 10000);
    final lists = query.deviceKeys;
    if (lists == null || lists.length != 2 || (query.failures?.isNotEmpty ?? false)) {
      throw StateError('Private device query incomplete');
    }
    for (final pin in [local, peer]) {
      final fresh = lists[pin.userId];
      final known = _client.userDeviceKeys[pin.userId];
      final device = known?.deviceKeys[pin.deviceId];
      final candidate = fresh?[pin.deviceId];
      if (fresh == null || fresh.length != 1 || candidate == null ||
          candidate.deviceId != pin.deviceId || candidate.userId != pin.userId ||
          candidate.keys['curve25519:' + pin.deviceId] != pin.curve25519 ||
          candidate.keys['ed25519:' + pin.deviceId] != pin.ed25519 ||
          known == null || known.outdated || known.deviceKeys.length != 1 ||
          device == null || !device.isValid || !device.verified || device.blocked ||
          device.curve25519Key != pin.curve25519 || device.ed25519Key != pin.ed25519) {
        throw StateError('Private verified device changed or unavailable');
      }
    }
    _requireRoom();
    return PrivateRoomEvidence(roomId: room.id, algorithm: _algorithm,
      encryptionReady: true, members: users, sender: PrivateSender(local.userId, local.deviceId),
      verifiedDeviceIds: {local.userId: {local.deviceId}, peer.userId: {peer.deviceId}});
  }

  static bool isPrivateEventContent(Map<String, Object?> content) {
    if (content.length != 3 || content['msgtype'] != 'm.text' ||
        content['body'] != PrivateGateway.placeholder) return false;
    final text = content[PrivateGateway.eventField];
    final file = content[PrivateGateway.fileField];
    return (text is String && text.startsWith('MCP1.') && text.length <= 16000) ||
        (file is String && file.startsWith('MCP1P.') && file.length <= 8192);
  }

  /// Explicitly require the outer SDK ciphertext and send only encrypted
  /// event type. Room.sendEvent can otherwise choose an unencrypted path.
  @override
  Future<String> sendEncryptedPrivateText(Map<String, Object> content) async {
    if (_sending || !isPrivateEventContent(content)) {
      throw StateError('Invalid or concurrent Private send');
    }
    _sending = true;
    try {
      await currentEvidence();
      final encryption = _client.encryption;
      if (encryption == null) throw StateError('Matrix encryption unavailable');
      final outer = await encryption.encryptGroupMessagePayload(
        room.id, Map<String,dynamic>.from(content), type: EventTypes.Message,
      );
      if (outer['algorithm'] != _algorithm || outer['ciphertext'] is! String ||
          (outer['ciphertext'] as String).isEmpty ||
          outer['session_id'] is! String || (outer['session_id'] as String).isEmpty ||
          outer['device_id'] != local.deviceId || outer['sender_key'] != local.curve25519 ||
          outer.keys.any((key) => !['algorithm','ciphertext','session_id','device_id','sender_key'].contains(key)) ||
          utf8.encode(jsonEncode(outer)).length > 60000) {
        throw StateError('Matrix encryption did not produce a valid outer envelope');
      }
      await currentEvidence();
      _requireRoom();
      final client = _client;
      if (client is! PrivateLabClient || !privateLabEnabled) {
        throw StateError('Private Lab transport not enabled');
      }
      final id = await client._sendPrivateOuter(room.id, outer);
      if (!id.startsWith(r'$')) throw StateError('Matrix send not acknowledged');
      return id;
    } finally { _sending = false; }
  }

  @override
  Future<PrivateMediaReference> uploadEncryptedPrivateMedia(Uint8List opaque) async {
    if (opaque.length < 36 || opaque.length > PrivateGateway.maxMediaBytes ||
        ascii.decode(opaque.sublist(0,4)) != 'MCF1') {
      throw ArgumentError('Expected bounded Private ciphertext');
    }
    await currentEvidence();
    final outer = await MatrixFile(bytes: opaque, name: 'private.bin',
      mimeType: 'application/octet-stream').encrypt();
    if (outer.data.length != opaque.length) throw StateError('Matrix media encryption failed');
    await currentEvidence();
    final client = _client;
    if (client is! PrivateLabClient || !privateLabEnabled) {
      throw StateError('Private Lab transport not enabled');
    }
    final uri = await client._uploadPrivateOuter(room.id, outer.data);
    return PrivateMediaReference(mxc: uri, matrixKey: outer.k,
      matrixIv: outer.iv, matrixSha256: outer.sha256);
  }

  /// Authenticated media endpoint on the configured HTTPS homeserver only.
  /// No redirects, no public/unauthenticated fallback, and strict streaming
  /// response budget before buffering; retain the app's hardened HTTP client.
  @override
  Future<Uint8List> downloadEncryptedPrivateMedia(
    PrivateMediaReference reference, int expectedLength,
  ) async {
    if (expectedLength < 36 || expectedLength > PrivateGateway.maxMediaBytes) {
      throw ArgumentError('Invalid Private media length');
    }
    await currentEvidence();
    final server = _client.baseUri!;
    final token = _client.bearerToken;
    if (token == null || token.isEmpty) throw StateError('Matrix login unavailable');
    final mxc = reference.mxc;
    final uri = server.resolveUri(Uri(pathSegments: [
      '_matrix','client','v1','media','download',mxc.authority,mxc.pathSegments.single,
    ]));
    if (uri.origin != server.origin) throw StateError('Private media endpoint refused');
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers['authorization'] = 'Bearer ' + token;
    final response = await _client.httpClient.send(request)
      .timeout(const Duration(seconds: 30));
    final builder = BytesBuilder();
    if (response.statusCode != 200 ||
        (response.contentLength != null && response.contentLength != expectedLength)) {
      final sub = response.stream.listen((_) {});
      await sub.cancel();
      throw StateError('Private media response rejected');
    }
    await for (final chunk in response.stream.timeout(const Duration(seconds: 30))) {
      if (builder.length + chunk.length > expectedLength) {
        throw StateError('Private media response exceeds authenticated length');
      }
      builder.add(chunk);
    }
    final encrypted = builder.takeBytes();
    if (encrypted.length != expectedLength) throw StateError('Incomplete Matrix media');
    final result = await _client.nativeImplementations.decryptFile(EncryptedFile(
      data: encrypted, k: reference.matrixKey, iv: reference.matrixIv,
      sha256: reference.matrixSha256,
    ));
    if (result == null || result.length != expectedLength) {
      throw StateError('Matrix media authentication failed');
    }
    return result;
  }

  /// Require original encrypted event and a directly sourced inbound
  /// Megolm session tied to the pinned device. Reject forwarded sessions,
  /// plaintext events, local echoes and mismatched sender/session data.
  /// Re-decrypt raw Matrix source rather than trusting cached inner fields.
  Future<({PrivateRoomEvidence evidence, Map<String,Object?> content, String eventId})>
      authenticateEvent(Event event) async {
    final current = await currentEvidence();
    if (event.room != room || event.redacted || event.status != EventStatus.synced ||
        !event.eventId.startsWith(r'$')) throw StateError('Private event unavailable');
    final raw = event.type == EventTypes.Encrypted ? event : event.originalSource;
    if (raw == null || raw.type != EventTypes.Encrypted ||
        raw.eventId != event.eventId || raw.senderId != event.senderId ||
        raw.roomId != room.id) {
      throw StateError('Private event missing original Matrix ciphertext');
    }
    final pin = event.senderId == local.userId ? local :
        event.senderId == peer.userId ? peer : null;
    final data = raw.parsedRoomEncryptedContent;
    final sessionId = data.sessionId;
    if (pin == null || data.algorithm != _algorithm || sessionId == null ||
        data.senderKey != pin.curve25519 || data.deviceId != pin.deviceId ||
        data.ciphertextMegolm == null) {
      throw StateError('Private Matrix sender provenance rejected');
    }
    final encryption = _client.encryption;
    if (encryption == null) throw StateError('Matrix encryption unavailable');
    final session = await encryption.keyManager.loadInboundGroupSession(room.id, sessionId);
    if (session == null || !session.isValid || session.sessionId != sessionId ||
        session.roomId != room.id || session.senderKey != pin.curve25519 ||
        session.senderClaimedKeys['ed25519'] != pin.ed25519 ||
        session.forwardingCurve25519KeyChain.isNotEmpty) {
      throw StateError('Private Matrix session provenance rejected');
    }
    final decoded = encryption.decryptRoomEventSync(Event.fromMatrixEvent(raw, room));
    if (decoded.type != EventTypes.Message || decoded.eventId != event.eventId ||
        decoded.senderId != pin.userId || !isPrivateEventContent(decoded.content)) {
      throw StateError('Private Matrix event authentication failed');
    }
    await currentEvidence();
    return (evidence: PrivateRoomEvidence(roomId: room.id,
      algorithm: _algorithm, encryptionReady: true, members: current.members,
      verifiedDeviceIds: current.verifiedDeviceIds,
      sender: PrivateSender(pin.userId,pin.deviceId)),
      content: Map<String,Object?>.from(decoded.content), eventId: event.eventId);
  }
}

/// A deliberately isolated compile-time lab. In this build, ordinary
/// Matrix room sends and media uploads are denied account-wide, including
/// calls from sharing/forwarding paths that do not open the Private page.
/// Normal production builds delegate unchanged to the original SDK methods.
const privateLabEnabled = bool.fromEnvironment('MATRIXCHAT_PRIVATE_LAB');
const privateMixedEnabled = privateLabEnabled &&
    bool.fromEnvironment('MATRIXCHAT_PRIVATE_MIXED');

typedef PrivateRoomStoreFactory = Future<PrivateRoomModeStore> Function(
    Client client, String roomId);

final class _OrdinaryLease {
  _OrdinaryLease(this.roomId);
  final String roomId;
  bool active = true;
}


final class PrivateLabClient extends Client {
  PrivateLabClient(
    super.clientName, {
    required super.database,
    super.httpClient,
    super.verificationMethods,
    super.importantStateEvents,
    super.customImageResizer,
    super.logLevel,
    super.supportedLoginTypes,
    super.nativeImplementations,
    super.defaultNetworkRequestTimeout,
    super.enableDehydratedDevices,
    super.shareKeysWith,
    super.onSoftLogout,
    super.sendTimelineEventTimeout,
    this.roomStoreFactory,
  });

  final PrivateRoomStoreFactory? roomStoreFactory;
  final _mediaZoneKey = Object();
  final _ordinaryInFlight = <String, int>{};
  final _activating = <String>{};

  Future<PrivateRoomMode> roomMode(String roomId) async {
    if (!privateLabEnabled) return PrivateRoomMode.ordinary;
    if (!privateMixedEnabled) return PrivateRoomMode.private;
    if (_activating.contains(roomId)) return PrivateRoomMode.blocked;
    try {
      final factory = roomStoreFactory;
      if (factory == null) return PrivateRoomMode.blocked;
      final store = await factory(this, roomId);
      return await store.resolve();
    } catch (_) {
      return PrivateRoomMode.blocked;
    }
  }

  /// Preflight only: do not persist a room marker before membership and
  /// locally verified device identities are known to be eligible.
  Future<void> checkPrivateEnrollment(Room room) async {
    if (!privateMixedEnabled || room.client != this || userID == null ||
        deviceID == null || !isLogged() ||
        room.encryptionAlgorithm != 'm.megolm.v1.aes-sha2' ||
        room.membership != Membership.join) {
      throw StateError('Private requires a joined encrypted direct room');
    }
    final participants = await room.requestParticipants(
      const [Membership.join, Membership.invite, Membership.knock],
      true, true, true,
    );
    final users = participants.map((p) => p.id).toSet();
    if (participants.length != 2 || users.length != 2 ||
        !users.contains(userID) ||
        participants.any((p) => p.membership != Membership.join)) {
      throw StateError('Private requires exactly two joined users');
    }
    await userDeviceKeysLoading;
    await room.getUserDeviceKeys();
    PrivateDevicePin pin(String id) {
      final keys = userDeviceKeys[id];
      if (keys == null || keys.outdated || keys.deviceKeys.length != 1) {
        throw StateError('Private requires one verified device per user');
      }
      final device = keys.deviceKeys.values.single;
      final deviceId = device.deviceId;
      final curve = device.curve25519Key;
      final ed = device.ed25519Key;
      if (!device.verified || device.blocked || !device.isValid ||
          deviceId == null || curve == null || ed == null) {
        throw StateError('Verify Matrix devices before enabling Private');
      }
      return PrivateDevicePin(id, deviceId, curve, ed);
    }
    final local = pin(userID!);
    final peer = pin(users.singleWhere((id) => id != userID));
    await MatrixPrivateTransport(room: room, local: local, peer: peer)
        .currentEvidence();
  }

  Future<void> activatePrivateRoom(String roomId) async {
    if (!privateMixedEnabled || roomStoreFactory == null ||
        _activating.contains(roomId) ||
        (_ordinaryInFlight[roomId] ?? 0) != 0) {
      throw StateError('Private activation unavailable; retry after pending sends');
    }
    _activating.add(roomId);
    try {
      final store = await roomStoreFactory!(this, roomId);
      if (await store.resolve() == PrivateRoomMode.blocked) {
        throw StateError('Private room storage unavailable');
      }
      await store.markPrivate();
    } finally {
      _activating.remove(roomId);
    }
  }

  /// Reserve an ordinary room for the lifetime of a call or other operation.
  /// The idempotent release prevents activation while ordinary work is live.
  Future<void Function()> reserveOrdinaryRoom(String roomId) async {
    if (!privateLabEnabled) return () {};
    if (!privateMixedEnabled || _activating.contains(roomId)) {
      throw StateError('Ordinary action denied by Private policy');
    }
    _ordinaryInFlight.update(roomId, (n) => n + 1, ifAbsent: () => 1);
    var released = false;
    void release() {
      if (released) return;
      released = true;
      final remaining = _ordinaryInFlight[roomId]! - 1;
      if (remaining == 0) {
        _ordinaryInFlight.remove(roomId);
      } else {
        _ordinaryInFlight[roomId] = remaining;
      }
    }
    try {
      if (await roomMode(roomId) != PrivateRoomMode.ordinary) {
        throw StateError('Ordinary action denied for protected room');
      }
      return release;
    } catch (_) {
      release();
      rethrow;
    }
  }

  Future<T> _ordinary<T>(String roomId, Future<T> Function() action) async {
    final release = await reserveOrdinaryRoom(roomId);
    try {
      return await action();
    } finally {
      release();
    }
  }

  Future<T> ordinaryRoomAction<T>(String roomId, Future<T> Function() action) =>
      _ordinary(roomId, action);

  Future<T> ordinaryMedia<T>(String roomId, Future<T> Function() action) {
    return _ordinary(roomId, () async {
      final lease = _OrdinaryLease(roomId);
      try {
        return await runZoned(action, zoneValues: {_mediaZoneKey: lease});
      } finally {
        lease.active = false;
      }
    });
  }

  @override
  Future<String> sendMessage(
    String roomId, String eventType, String txnId, Map<String,Object?> body,
  ) async {
    if (privateLabEnabled && !privateMixedEnabled) {
      throw StateError('Ordinary room sends disabled in Private Lab');
    }
    return _ordinary(roomId, () => super.sendMessage(roomId,eventType,txnId,body));
  }

  @override
  Future<Uri> uploadContent(
    Uint8List file, {
    String? filename,
    String? contentType,
  }) async {
    if (!privateLabEnabled) {
      return super.uploadContent(file,filename:filename,contentType:contentType);
    }
    if (!privateMixedEnabled) {
      throw StateError('Ordinary media uploads disabled in Private Lab');
    }
    final lease = Zone.current[_mediaZoneKey];
    if (lease is! _OrdinaryLease || !lease.active) {
      throw StateError('Unscoped ordinary media upload denied');
    }
    return _ordinary(lease.roomId,
        () => super.uploadContent(file,filename:filename,contentType:contentType));
  }

  static const _privateLabToDeviceTypes = {
    EventTypes.Encrypted,
    'm.room_key_request',
    'm.room_key.withheld',
    'm.secret.request',
    'm.secret.send',
  };

  @override
  Future<String> setRoomStateWithKey(
    String roomId, String eventType, String stateKey, Map<String, Object?> body,
  ) async {
    if (privateLabEnabled) {
      final safeEncryptionState = eventType == 'm.room.encryption' &&
          stateKey.isEmpty && body.length == 1 &&
          body['algorithm'] == 'm.megolm.v1.aes-sha2';
      if (!safeEncryptionState) {
        return _ordinary(roomId, () => super.setRoomStateWithKey(roomId, eventType, stateKey, body));
      }
    }
    return super.setRoomStateWithKey(roomId, eventType, stateKey, body);
  }

  @override
  Future<void> setTyping(String userId, String roomId, bool typing, {int? timeout}) async {
    return _ordinary(roomId, () => super.setTyping(userId, roomId, typing, timeout: timeout));
  }

  @override
  Future<void> postReceipt(String roomId, ReceiptType receiptType, String eventId, {String? threadId}) async {
    return _ordinary(roomId, () => super.postReceipt(roomId, receiptType, eventId, threadId: threadId));
  }

  @override
  Future<void> setReadMarker(String roomId, {String? mFullyRead, String? mRead, String? mReadPrivate}) async {
    return _ordinary(roomId, () => super.setReadMarker(roomId, mFullyRead: mFullyRead, mRead: mRead, mReadPrivate: mReadPrivate));
  }

  @override
  Future<void> setPresence(String userId, PresenceType presence, {String? statusMsg}) async {
    if (privateLabEnabled) throw StateError('Explicit presence updates disabled in Private Lab');
    return super.setPresence(userId, presence, statusMsg: statusMsg);
  }

  @override
  Future<String?> redactEvent(String roomId, String eventId, String txnId, {String? reason}) async {
    return _ordinary(roomId, () => super.redactEvent(roomId, eventId, txnId, reason: reason));
  }

  @override
  Future<void> sendToDevice(
    String eventType, String txnId, Map<String, Map<String, Map<String, dynamic>>> messages,
  ) async {
    if (privateLabEnabled &&
        !_privateLabToDeviceTypes.contains(eventType) &&
        !eventType.startsWith('m.key.verification.')) {
      throw StateError('Non-Matrix-crypto to-device events disabled in Private Lab');
    }
    return super.sendToDevice(eventType, txnId, messages);
  }

  Future<String> _sendPrivateOuter(
    String roomId, Map<String,Object?> body,
  ) async {
    if (!privateLabEnabled ||
        (privateMixedEnabled && await roomMode(roomId) != PrivateRoomMode.private) || body['algorithm'] != 'm.megolm.v1.aes-sha2' ||
        body['ciphertext'] is! String || body['session_id'] is! String ||
        body.keys.any((k)=>!['algorithm','ciphertext','session_id','device_id','sender_key'].contains(k))) {
      throw StateError('Private outer send denied');
    }
    return super.sendMessage(roomId,EventTypes.Encrypted,generateUniqueTransactionId(),body);
  }

  Future<Uri> _uploadPrivateOuter(String roomId, Uint8List data) async {
    if (!privateLabEnabled ||
        (privateMixedEnabled && await roomMode(roomId) != PrivateRoomMode.private) || data.length > PrivateGateway.maxMediaBytes) {
      throw StateError('Private outer upload denied');
    }
    return super.uploadContent(data,filename:'private.bin',contentType:'application/octet-stream');
  }
}

/// Only explicit ordinary room operations may reach the generic media API.
Future<T> ordinaryRoomMedia<T>(Room room, Future<T> Function() action) {
  final client = room.client;
  if (client is PrivateLabClient) return client.ordinaryMedia(room.id, action);
  if (privateLabEnabled) throw StateError('Private media policy unavailable');
  return action();
}

Future<T> ordinaryRoomAction<T>(Room room, Future<T> Function() action) {
  final client = room.client;
  if (client is PrivateLabClient) return client.ordinaryRoomAction(room.id, action);
  if (privateLabEnabled) throw StateError('Private room policy unavailable');
  return action();
}

/// Fail closed for a protected room or unavailable local storage.
Future<bool> permitsOrdinaryRoom(Room room) async {
  if (!privateLabEnabled) return true;
  final client = room.client;
  return client is PrivateLabClient &&
      await client.roomMode(room.id) == PrivateRoomMode.ordinary;
}
