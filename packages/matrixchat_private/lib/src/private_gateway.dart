// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
part of '../matrixchat_private.dart';

/// This evidence must be freshly resolved by the trusted Matrix adapter.
/// Never build it from fields supplied by a remote inner envelope.
final class PrivateRoomEvidence {
  PrivateRoomEvidence({
    required this.roomId,
    required this.algorithm,
    required this.encryptionReady,
    required this.members,
    required this.verifiedDeviceIds,
    required this.sender,
  });
  final String roomId;
  final String algorithm;
  final bool encryptionReady;
  final Set<String> members;
  final Map<String, Set<String>> verifiedDeviceIds;
  final PrivateSender sender;
}

/// A narrow transport boundary. Implementations must enforce Matrix E2EE
/// at actual submission and never fall back to an unencrypted event.
/// No credentials or plaintext are accepted by the transport interface.
abstract interface class PrivateMatrixTransport {
  Future<PrivateRoomEvidence> currentEvidence();
  Future<String> sendEncryptedPrivateText(Map<String, Object> content);
}

/// Only a separately verified native two-person room may use this gateway.
/// The adapter/UI are enabled only in the compile-time isolated Android lab.
final class PrivateGateway {
  PrivateGateway({
    required this.vault,
    required this.ledger,
    required this.transport,
    required this.localUserId,
    required this.peerUserId,
    required this.localDeviceId,
    required this.peerDeviceId,
  }) {
    if (localUserId == peerUserId || ledger.accountId != vault.accountId ||
        ![localUserId, peerUserId, localDeviceId, peerDeviceId].every(_validLabel)) {
      throw ArgumentError('Invalid Private participants');
    }
  }
  final PrivateKeyVault vault;
  final PrivateReplayLedger ledger;
  final PrivateMatrixTransport transport;
  final String localUserId, peerUserId, localDeviceId, peerDeviceId;
  static const eventField = 'org.matrixchat.private.v1';
  static const placeholder = 'Private encrypted message';
  static const maxWireTextBytes = 8192;
  PrivateSession? _confirmedSession;

  /// Compare a user-entered peer code locally. This performs no network call
  /// and never sends the verifier or any PSK material to Matrix.
  Future<void> confirmPeerVerificationCode(String peerCode) async {
    _confirmedSession = null;
    final session = vault.session;
    final normalized = peerCode.toUpperCase().replaceAll(RegExp(r'[-\\s]'), '');
    if (!RegExp(r'^[0-9A-F]{24}(PrivateRoomEvidence e, {required bool sending}) {
    if (e.roomId != vault.roomId ||
        !e.encryptionReady || e.algorithm != 'm.megolm.v1.aes-sha2' ||
        e.members.length != 2 || !e.members.containsAll([localUserId, peerUserId]) ||
        e.verifiedDeviceIds.length != 2 ||
        e.verifiedDeviceIds[localUserId]?.length != 1 ||
        e.verifiedDeviceIds[peerUserId]?.length != 1 ||
        e.verifiedDeviceIds[localUserId]?.contains(localDeviceId) != true ||
        e.verifiedDeviceIds[peerUserId]?.contains(peerDeviceId) != true ||
        (sending && (e.sender.userId != localUserId || e.sender.deviceId != localDeviceId)) ||
        (!sending && !((e.sender.userId == localUserId && e.sender.deviceId == localDeviceId) ||
                       (e.sender.userId == peerUserId && e.sender.deviceId == peerDeviceId)))) {
      throw StateError('Private Matrix policy blocked');
    }
  }

  Future<String> sendText(String text) async {
    _requirePeerConfirmation();
    if (utf8.encode(text).length > maxWireTextBytes) {
      throw ArgumentError('Private text exceeds event budget');
    }
    final session = vault.session;
    final first = await transport.currentEvidence();
    _verify(first, sending: true);
    final wire = await session.sealText(text, first.sender);
    _verify(await transport.currentEvidence(), sending: true);
    if (!identical(vault.session, session)) throw StateError('Private session changed');
    // No original text, filename, key, verifier, or local descriptor.
    return transport.sendEncryptedPrivateText({
      'msgtype': 'm.text', 'body': placeholder, eventField: wire,
    });
  }

  /// The adapter must supply authenticated evidence from the original
  /// encrypted event, not the claimed sender/device inside message content.
  Future<String> receiveText({
    required PrivateRoomEvidence authenticatedEvidence,
    required bool wasMatrixEncrypted,
    required String eventId,
    required Map<String, Object?> content,
  }) async {
    _requirePeerConfirmation();
    if (!wasMatrixEncrypted || content['msgtype'] != 'm.text' ||
        content['body'] != placeholder || content[eventField] is! String ||
        content.keys.any((key) => !['msgtype', 'body', eventField].contains(key))) {
      throw StateError('Unsupported or plaintext Private event');
    }
    _verify(authenticatedEvidence, sending: false);
    _verify(await transport.currentEvidence(), sending: true);
    final session = vault.session;
    final decoded = await session.openText(
      content[eventField] as String, authenticatedEvidence.sender,
    );
    await ledger.claim(descriptor: session.descriptor, sender: authenticatedEvidence.sender,
      objectId: decoded.objectId, eventId: eventId);
    if (!identical(vault.session, session)) throw StateError('Private session changed');
    return decoded.text;
  }
  /// The media implementation accepts only MCF1 ciphertext. For the SDK's
  /// buffer-based media API, limit complete ciphertext to 16 MiB.
  static const maxMediaBytes = 16 * 1024 * 1024;
  static const fileField = 'org.matrixchat.private.file.v1';

  Future<String> sendAttachment(
    Stream<List<int>> source, PrivateFileInfo info,
  ) async {
    _requirePeerConfirmation();
    final t = transport;
    if (t is! PrivateMatrixMediaTransport) {
      throw StateError('Private media transport unavailable');
    }
    final session = vault.session;
    final first = await t.currentEvidence();
    _verify(first, sending: true);
    final buffer = BytesBuilder();
    await for (final record in session.sealAttachment(source, first.sender, info)) {
      if (buffer.length + record.length > maxMediaBytes) {
        throw ArgumentError('Private media exceeds transport budget');
      }
      buffer.add(record);
    }
    final opaque = buffer.takeBytes();
    _verify(await t.currentEvidence(), sending: true);
    if (!identical(vault.session, session)) throw StateError('Private session changed');
    final media = await t.uploadEncryptedPrivateMedia(opaque);
    final digest = await Sha256().hash(opaque);
    final fileId = base64Url.encode(opaque.sublist(4, 36));
    final pointer = Uint8List.fromList(utf8.encode(jsonEncode([
      media.toJson(), fileId, base64Url.encode(digest.bytes), opaque.length,
    ])));
    try {
      final id = _random(32);
      final sealed = await session._seal(pointer, first.sender, 'file-pointer', id, 0);
      final envelope = ['MCP1P', session.descriptor.epoch,
        base64Url.encode(_cat([id, sealed]))].join('.');
      _verify(await t.currentEvidence(), sending: true);
      if (!identical(vault.session, session)) throw StateError('Private session changed');
      return await t.sendEncryptedPrivateText({
        'msgtype': 'm.text', 'body': placeholder, fileField: envelope,
      });
    } finally {
      _wipe(pointer);
    }
  }

  /// Receiver must supply authenticated Matrix provenance. Authenticate the
  /// media descriptor before requesting any URL, and the complete ciphertext
  /// before handing data to the streaming decryptor. The replay claim precedes
  /// publication of the stage result.
  Future<T> receiveAttachment<T>({
    required PrivateRoomEvidence authenticatedEvidence,
    required bool wasMatrixEncrypted,
    required String eventId,
    required Map<String, Object?> content,
    required PrivateStage<T> stage,
  }) async {
    _requirePeerConfirmation();
    final guardedStage = _ReplayStage<T>(stage);
    try {
      final t = transport;
      if (t is! PrivateMatrixMediaTransport || !wasMatrixEncrypted ||
          content['msgtype'] != 'm.text' || content['body'] != placeholder ||
          content[fileField] is! String || content.length != 3) {
        throw StateError('Unsupported Private media event');
      }
      _verify(authenticatedEvidence, sending: false);
      _verify(await t.currentEvidence(), sending: true);
      final session = vault.session;
      final wire = content[fileField] as String;
      if (wire.length > 8192) throw const FormatException('Private pointer too large');
      final parts = wire.split('.');
      if (parts.length != 3 || parts[0] != 'MCP1P' ||
          parts[1] != session.descriptor.epoch) {
        throw const FormatException('Unsupported Private pointer');
      }
      final bytes = base64Url.decode(parts[2]);
      if (bytes.length < 100 || base64Url.encode(bytes) != parts[2]) {
        throw const FormatException('Invalid Private pointer');
      }
      final plain = await session._open(bytes.sublist(32),
        authenticatedEvidence.sender, 'file-pointer', bytes.sublist(0,32), 0);
      late final PrivateMediaReference media;
      late final String expectedId, expectedHash;
      late final int expectedLength;
      try {
        final data = jsonDecode(utf8.decode(plain));
        if (data is! List || data.length != 4 ||
            data[0] is! Map<String,dynamic> || data[1] is! String ||
            data[2] is! String || data[3] is! int) {
          throw const FormatException('Invalid Private pointer content');
        }
        media = PrivateMediaReference.fromJson(data[0] as Map<String,dynamic>);
        expectedId = data[1] as String;
        expectedHash = data[2] as String;
        expectedLength = data[3] as int;
        if (expectedLength < 36 || expectedLength > maxMediaBytes ||
            base64Url.decode(expectedId).length != 32 ||
            base64Url.decode(expectedHash).length != 32) {
          throw const FormatException('Invalid Private media bounds');
        }
      } finally {
        _wipe(plain);
      }
      final opaque = await t.downloadEncryptedPrivateMedia(media, expectedLength);
      if (opaque.length != expectedLength ||
          ascii.decode(opaque.sublist(0,4)) != 'MCF1' ||
          base64Url.encode(opaque.sublist(4,36)) != expectedId ||
          base64Url.encode((await Sha256().hash(opaque)).bytes) != expectedHash) {
        throw const FormatException('Private media digest mismatch');
      }
      guardedStage.beforeCommit = (objectId) async {
        if (objectId != expectedId) throw StateError('Private media ID mismatch');
        _verify(await t.currentEvidence(), sending: true);
        if (!identical(vault.session, session)) throw StateError('Private session changed');
        await ledger.claim(descriptor: session.descriptor,
          sender: authenticatedEvidence.sender, objectId: objectId, eventId: eventId);
        if (!identical(vault.session, session)) throw StateError('Private session changed');
      };
      return await session.openAttachment(
        Stream.value(opaque), authenticatedEvidence.sender, guardedStage,
      );
    } catch (_) {
      await guardedStage.abort();
      rethrow;
    }
  }

}


/// Standard Matrix media key/IV/hash only. These are unrelated to the
/// pre-shared Private secret. URI is strictly MXC, never an arbitrary URL.
final class PrivateMediaReference {
  PrivateMediaReference({
    required this.mxc,
    required this.matrixKey,
    required this.matrixIv,
    required this.matrixSha256,
  }) {
    if (mxc.scheme != 'mxc' || mxc.host.isEmpty ||
        mxc.userInfo.isNotEmpty || mxc.hasQuery || mxc.hasFragment ||
        mxc.pathSegments.length != 1 || mxc.pathSegments.first.isEmpty ||
        !RegExp(r'^[A-Za-z0-9._~-]+$').hasMatch(mxc.pathSegments.first) ||
        !_validBase64(matrixKey,32) || !_validBase64(matrixIv,16) ||
        !_validBase64(matrixSha256,32)) {
      throw ArgumentError('Invalid encrypted Matrix media descriptor');
    }
  }
  final Uri mxc;
  final String matrixKey, matrixIv, matrixSha256;

  static bool _validBase64(String s, int length) {
    try {
      return s.length <= 64 && base64.decode(base64.normalize(s)).length == length;
    } catch (_) { return false; }
  }

  Map<String,Object> toJson() => {
    'url': mxc.toString(), 'k': matrixKey, 'iv': matrixIv, 'sha256': matrixSha256,
  };
  factory PrivateMediaReference.fromJson(Map<String,dynamic> data) {
    if (data.length != 4 || data['url'] is! String || data['k'] is! String ||
        data['iv'] is! String || data['sha256'] is! String) {
      throw const FormatException('Invalid Matrix media descriptor');
    }
    return PrivateMediaReference(mxc: Uri.parse(data['url'] as String),
      matrixKey: data['k'] as String, matrixIv: data['iv'] as String,
      matrixSha256: data['sha256'] as String);
  }
}

/// Implementations apply and verify the standard Matrix attachment layer
/// before upload and after download. The bytes crossing this interface
/// remain Private ciphertext even after Matrix media decryption.
abstract interface class PrivateMatrixMediaTransport implements PrivateMatrixTransport {
  Future<PrivateMediaReference> uploadEncryptedPrivateMedia(Uint8List opaque);
  Future<Uint8List> downloadEncryptedPrivateMedia(PrivateMediaReference reference, int expectedLength);
}

final class _ReplayStage<T> implements PrivateStage<T> {
  _ReplayStage(this.inner);
  final PrivateStage<T> inner;
  Future<void> Function(String)? beforeCommit;
  bool _aborted = false;
  @override
  Future<void> add(Uint8List bytes) => inner.add(bytes);
  @override
  Future<T> commit(PrivateFileInfo info, String objectId) async {
    final check = beforeCommit;
    if (check == null) throw StateError('Private media commit not authorized');
    await check(objectId);
    return inner.commit(info, objectId);
  }
  @override
  Future<void> abort() async {
    if (_aborted) return;
    _aborted = true;
    await inner.abort();
  }
}
).hasMatch(normalized)) {
      throw ArgumentError('Invalid Private verification code format');
    }
    final local = (await session.verificationCode()).replaceAll('-', '');
    var difference = 0;
    for (var i = 0; i < 24; i++) {
      difference |= local.codeUnitAt(i) ^ normalized.codeUnitAt(i);
    }
    if (difference != 0 || !identical(vault.session, session)) {
      throw StateError('Private verification codes do not match');
    }
    _confirmedSession = session;
  }

  void _requirePeerConfirmation() {
    final session = vault.session;
    if (!identical(_confirmedSession, session)) {
      throw StateError('Compare the Private verification code out of band first');
    }
  }

  void _verify(PrivateRoomEvidence e, {required bool sending}) {
    if (e.roomId != vault.roomId ||
        !e.encryptionReady || e.algorithm != 'm.megolm.v1.aes-sha2' ||
        e.members.length != 2 || !e.members.containsAll([localUserId, peerUserId]) ||
        e.verifiedDeviceIds.length != 2 ||
        e.verifiedDeviceIds[localUserId]?.length != 1 ||
        e.verifiedDeviceIds[peerUserId]?.length != 1 ||
        e.verifiedDeviceIds[localUserId]?.contains(localDeviceId) != true ||
        e.verifiedDeviceIds[peerUserId]?.contains(peerDeviceId) != true ||
        (sending && (e.sender.userId != localUserId || e.sender.deviceId != localDeviceId)) ||
        (!sending && !((e.sender.userId == localUserId && e.sender.deviceId == localDeviceId) ||
                       (e.sender.userId == peerUserId && e.sender.deviceId == peerDeviceId)))) {
      throw StateError('Private Matrix policy blocked');
    }
  }

  Future<String> sendText(String text) async {
    if (utf8.encode(text).length > maxWireTextBytes) {
      throw ArgumentError('Private text exceeds event budget');
    }
    final session = vault.session;
    final first = await transport.currentEvidence();
    _verify(first, sending: true);
    final wire = await session.sealText(text, first.sender);
    _verify(await transport.currentEvidence(), sending: true);
    if (!identical(vault.session, session)) throw StateError('Private session changed');
    // No original text, filename, key, verifier, or local descriptor.
    return transport.sendEncryptedPrivateText({
      'msgtype': 'm.text', 'body': placeholder, eventField: wire,
    });
  }

  /// The adapter must supply authenticated evidence from the original
  /// encrypted event, not the claimed sender/device inside message content.
  Future<String> receiveText({
    required PrivateRoomEvidence authenticatedEvidence,
    required bool wasMatrixEncrypted,
    required String eventId,
    required Map<String, Object?> content,
  }) async {
    if (!wasMatrixEncrypted || content['msgtype'] != 'm.text' ||
        content['body'] != placeholder || content[eventField] is! String ||
        content.keys.any((key) => !['msgtype', 'body', eventField].contains(key))) {
      throw StateError('Unsupported or plaintext Private event');
    }
    _verify(authenticatedEvidence, sending: false);
    _verify(await transport.currentEvidence(), sending: true);
    final session = vault.session;
    final decoded = await session.openText(
      content[eventField] as String, authenticatedEvidence.sender,
    );
    await ledger.claim(descriptor: session.descriptor, sender: authenticatedEvidence.sender,
      objectId: decoded.objectId, eventId: eventId);
    if (!identical(vault.session, session)) throw StateError('Private session changed');
    return decoded.text;
  }
  /// The media implementation accepts only MCF1 ciphertext. For the SDK's
  /// buffer-based media API, limit complete ciphertext to 16 MiB.
  static const maxMediaBytes = 16 * 1024 * 1024;
  static const fileField = 'org.matrixchat.private.file.v1';

  Future<String> sendAttachment(
    Stream<List<int>> source, PrivateFileInfo info,
  ) async {
    final t = transport;
    if (t is! PrivateMatrixMediaTransport) {
      throw StateError('Private media transport unavailable');
    }
    final session = vault.session;
    final first = await t.currentEvidence();
    _verify(first, sending: true);
    final buffer = BytesBuilder();
    await for (final record in session.sealAttachment(source, first.sender, info)) {
      if (buffer.length + record.length > maxMediaBytes) {
        throw ArgumentError('Private media exceeds transport budget');
      }
      buffer.add(record);
    }
    final opaque = buffer.takeBytes();
    _verify(await t.currentEvidence(), sending: true);
    if (!identical(vault.session, session)) throw StateError('Private session changed');
    final media = await t.uploadEncryptedPrivateMedia(opaque);
    final digest = await Sha256().hash(opaque);
    final fileId = base64Url.encode(opaque.sublist(4, 36));
    final pointer = Uint8List.fromList(utf8.encode(jsonEncode([
      media.toJson(), fileId, base64Url.encode(digest.bytes), opaque.length,
    ])));
    try {
      final id = _random(32);
      final sealed = await session._seal(pointer, first.sender, 'file-pointer', id, 0);
      final envelope = ['MCP1P', session.descriptor.epoch,
        base64Url.encode(_cat([id, sealed]))].join('.');
      _verify(await t.currentEvidence(), sending: true);
      if (!identical(vault.session, session)) throw StateError('Private session changed');
      return await t.sendEncryptedPrivateText({
        'msgtype': 'm.text', 'body': placeholder, fileField: envelope,
      });
    } finally {
      _wipe(pointer);
    }
  }

  /// Receiver must supply authenticated Matrix provenance. Authenticate the
  /// media descriptor before requesting any URL, and the complete ciphertext
  /// before handing data to the streaming decryptor. The replay claim precedes
  /// publication of the stage result.
  Future<T> receiveAttachment<T>({
    required PrivateRoomEvidence authenticatedEvidence,
    required bool wasMatrixEncrypted,
    required String eventId,
    required Map<String, Object?> content,
    required PrivateStage<T> stage,
  }) async {
    final guardedStage = _ReplayStage<T>(stage);
    try {
      final t = transport;
      if (t is! PrivateMatrixMediaTransport || !wasMatrixEncrypted ||
          content['msgtype'] != 'm.text' || content['body'] != placeholder ||
          content[fileField] is! String || content.length != 3) {
        throw StateError('Unsupported Private media event');
      }
      _verify(authenticatedEvidence, sending: false);
      _verify(await t.currentEvidence(), sending: true);
      final session = vault.session;
      final wire = content[fileField] as String;
      if (wire.length > 8192) throw const FormatException('Private pointer too large');
      final parts = wire.split('.');
      if (parts.length != 3 || parts[0] != 'MCP1P' ||
          parts[1] != session.descriptor.epoch) {
        throw const FormatException('Unsupported Private pointer');
      }
      final bytes = base64Url.decode(parts[2]);
      if (bytes.length < 100 || base64Url.encode(bytes) != parts[2]) {
        throw const FormatException('Invalid Private pointer');
      }
      final plain = await session._open(bytes.sublist(32),
        authenticatedEvidence.sender, 'file-pointer', bytes.sublist(0,32), 0);
      late final PrivateMediaReference media;
      late final String expectedId, expectedHash;
      late final int expectedLength;
      try {
        final data = jsonDecode(utf8.decode(plain));
        if (data is! List || data.length != 4 ||
            data[0] is! Map<String,dynamic> || data[1] is! String ||
            data[2] is! String || data[3] is! int) {
          throw const FormatException('Invalid Private pointer content');
        }
        media = PrivateMediaReference.fromJson(data[0] as Map<String,dynamic>);
        expectedId = data[1] as String;
        expectedHash = data[2] as String;
        expectedLength = data[3] as int;
        if (expectedLength < 36 || expectedLength > maxMediaBytes ||
            base64Url.decode(expectedId).length != 32 ||
            base64Url.decode(expectedHash).length != 32) {
          throw const FormatException('Invalid Private media bounds');
        }
      } finally {
        _wipe(plain);
      }
      final opaque = await t.downloadEncryptedPrivateMedia(media, expectedLength);
      if (opaque.length != expectedLength ||
          ascii.decode(opaque.sublist(0,4)) != 'MCF1' ||
          base64Url.encode(opaque.sublist(4,36)) != expectedId ||
          base64Url.encode((await Sha256().hash(opaque)).bytes) != expectedHash) {
        throw const FormatException('Private media digest mismatch');
      }
      guardedStage.beforeCommit = (objectId) async {
        if (objectId != expectedId) throw StateError('Private media ID mismatch');
        _verify(await t.currentEvidence(), sending: true);
        if (!identical(vault.session, session)) throw StateError('Private session changed');
        await ledger.claim(descriptor: session.descriptor,
          sender: authenticatedEvidence.sender, objectId: objectId, eventId: eventId);
        if (!identical(vault.session, session)) throw StateError('Private session changed');
      };
      return await session.openAttachment(
        Stream.value(opaque), authenticatedEvidence.sender, guardedStage,
      );
    } catch (_) {
      await guardedStage.abort();
      rethrow;
    }
  }

}


/// Standard Matrix media key/IV/hash only. These are unrelated to the
/// pre-shared Private secret. URI is strictly MXC, never an arbitrary URL.
final class PrivateMediaReference {
  PrivateMediaReference({
    required this.mxc,
    required this.matrixKey,
    required this.matrixIv,
    required this.matrixSha256,
  }) {
    if (mxc.scheme != 'mxc' || mxc.host.isEmpty ||
        mxc.userInfo.isNotEmpty || mxc.hasQuery || mxc.hasFragment ||
        mxc.pathSegments.length != 1 || mxc.pathSegments.first.isEmpty ||
        !RegExp(r'^[A-Za-z0-9._~-]+$').hasMatch(mxc.pathSegments.first) ||
        !_validBase64(matrixKey,32) || !_validBase64(matrixIv,16) ||
        !_validBase64(matrixSha256,32)) {
      throw ArgumentError('Invalid encrypted Matrix media descriptor');
    }
  }
  final Uri mxc;
  final String matrixKey, matrixIv, matrixSha256;

  static bool _validBase64(String s, int length) {
    try {
      return s.length <= 64 && base64.decode(base64.normalize(s)).length == length;
    } catch (_) { return false; }
  }

  Map<String,Object> toJson() => {
    'url': mxc.toString(), 'k': matrixKey, 'iv': matrixIv, 'sha256': matrixSha256,
  };
  factory PrivateMediaReference.fromJson(Map<String,dynamic> data) {
    if (data.length != 4 || data['url'] is! String || data['k'] is! String ||
        data['iv'] is! String || data['sha256'] is! String) {
      throw const FormatException('Invalid Matrix media descriptor');
    }
    return PrivateMediaReference(mxc: Uri.parse(data['url'] as String),
      matrixKey: data['k'] as String, matrixIv: data['iv'] as String,
      matrixSha256: data['sha256'] as String);
  }
}

/// Implementations apply and verify the standard Matrix attachment layer
/// before upload and after download. The bytes crossing this interface
/// remain Private ciphertext even after Matrix media decryption.
abstract interface class PrivateMatrixMediaTransport implements PrivateMatrixTransport {
  Future<PrivateMediaReference> uploadEncryptedPrivateMedia(Uint8List opaque);
  Future<Uint8List> downloadEncryptedPrivateMedia(PrivateMediaReference reference, int expectedLength);
}

final class _ReplayStage<T> implements PrivateStage<T> {
  _ReplayStage(this.inner);
  final PrivateStage<T> inner;
  Future<void> Function(String)? beforeCommit;
  bool _aborted = false;
  @override
  Future<void> add(Uint8List bytes) => inner.add(bytes);
  @override
  Future<T> commit(PrivateFileInfo info, String objectId) async {
    final check = beforeCommit;
    if (check == null) throw StateError('Private media commit not authorized');
    await check(objectId);
    return inner.commit(info, objectId);
  }
  @override
  Future<void> abort() async {
    if (_aborted) return;
    _aborted = true;
    await inner.abort();
  }
}
