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
/// Actual Matrix SDK adapter, global room policy and UI are not yet enabled.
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
}
