// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fluffychat/utils/client_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:matrix/matrix.dart';
import 'package:matrixchat_private_matrix/matrixchat_private_matrix.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'data/environment_constants.dart';
import 'utils/fluffy_chat_tester.dart';

class _MemoryPrivateStore implements PrivateLocalStore {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String slot) async => values[slot];
  @override
  Future<bool> compareAndSet(String slot, String? expected, String value) async {
    if (values[slot] != expected) return false;
    values[slot] = value;
    return true;
  }
}

Future<PrivateDevicePin> _pinDevice(Client client, String userId) async {
  final list = client.userDeviceKeys[userId];
  if (list == null || list.outdated || list.deviceKeys.length != 1) {
    throw StateError('Expected exactly one fresh Matrix device for $userId');
  }
  final device = list.deviceKeys.values.single;
  final deviceId = device.deviceId;
  final curve = device.curve25519Key;
  final ed = device.ed25519Key;
  if (deviceId == null || curve == null || ed == null || !device.isValid) {
    throw StateError('Matrix device keys are incomplete for $userId');
  }
  device.setDirectVerified(true);
  await client.database.storeDeviceKeysList(list);
  return PrivateDevicePin(userId, deviceId, curve, ed);
}

Future<Event> _waitForEvent(Room room, Client client, String eventId) async {
  for (var attempt = 0; attempt < 8; attempt++) {
    await client.oneShotSync(timeout: const Duration(seconds: 5));
    final timeline = await room.getTimeline(limit: 30);
    try {
      for (final event in timeline.events) {
        if (event.eventId == eventId && event.status == EventStatus.synced) {
          return event;
        }
      }
    } finally {
      timeline.cancelSubscriptions();
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  throw StateError('Timed out waiting for synced Matrix event $eventId');
}

int _privateTxnCounter = 0;

String _privateTestTransactionId() =>
    'private-e2e-${DateTime.now().microsecondsSinceEpoch}-${_privateTxnCounter++}';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Private PSK round-trips text and attachments through real Matrix E2EE', (tester) async {
    await tester.startFluffyChatTest();
    await Future<void>.delayed(const Duration(seconds: 2));
    final prefs = await SharedPreferences.getInstance();
    PrivateLabClient? alice;
    PrivateLabClient? bob;
    PrivateKeyVault? vaultAlice;
    PrivateKeyVault? vaultBob;
    VerifiedPrivateFile? receivedFile;

    try {
      final homeserverUri = Uri.parse('http://$homeserver');
      alice = (await ClientManager.createClient('private-e2e-alice', prefs)) as PrivateLabClient;
      bob = (await ClientManager.createClient('private-e2e-bob', prefs)) as PrivateLabClient;
      alice.homeserver = homeserverUri;
      bob.homeserver = homeserverUri;

      await alice.login(
        LoginType.mLoginPassword,
        identifier: AuthenticationUserIdentifier(user: privateUser1Name),
        password: privateUser1Pw,
        initialDeviceDisplayName: 'Private E2E Alice',
      );
      await bob.login(
        LoginType.mLoginPassword,
        identifier: AuthenticationUserIdentifier(user: privateUser2Name),
        password: privateUser2Pw,
        initialDeviceDisplayName: 'Private E2E Bob',
      );

      expect(privateLabEnabled, isTrue);
      expect(alice.encryptionEnabled, isTrue);
      expect(bob.encryptionEnabled, isTrue);
      expect(alice.userID, isNotNull);
      expect(bob.userID, isNotNull);
      expect(alice.deviceID, isNotNull);
      expect(bob.deviceID, isNotNull);

      // In the mixed build, create an ordinary encrypted chat first and
      // verify that normal messages survive through the actual Matrix SDK.
      String? ordinaryRoomId;
      if (privateMixedEnabled) {
        final id = await alice.startDirectChat(
          bob.userID!,
          enableEncryption: true,
          skipExistingChat: true,
        );
        await bob.oneShotSync(timeout: const Duration(seconds: 10));
        final ordinaryInvite = bob.getRoomById(id);
        if (ordinaryInvite == null) throw StateError('Ordinary invite missing');
        if (ordinaryInvite.membership != Membership.join) {
          await ordinaryInvite.join();
        }
        await bob.oneShotSync(timeout: const Duration(seconds: 10));
        await alice.oneShotSync(timeout: const Duration(seconds: 10));
        expect(await alice.roomMode(id), PrivateRoomMode.ordinary);
        expect(await bob.roomMode(id), PrivateRoomMode.ordinary);
        ordinaryRoomId = id;
      }

      final roomId = await alice.startDirectChat(
        bob.userID!,
        enableEncryption: true,
        skipExistingChat: true,
      );
      await bob.oneShotSync(timeout: const Duration(seconds: 10));
      final invite = bob.getRoomById(roomId);
      if (invite == null) throw StateError('Bob did not receive the Matrix room invite');
      if (invite.membership != Membership.join) await invite.join();
      await bob.oneShotSync(timeout: const Duration(seconds: 10));
      await alice.oneShotSync(timeout: const Duration(seconds: 10));

      final roomAlice = alice.getRoomById(roomId);
      final roomBob = bob.getRoomById(roomId);
      if (roomAlice == null || roomBob == null ||
          roomAlice.membership != Membership.join || roomBob.membership != Membership.join ||
          roomAlice.encryptionAlgorithm != 'm.megolm.v1.aes-sha2' ||
          roomBob.encryptionAlgorithm != 'm.megolm.v1.aes-sha2') {
        throw StateError('The test room is not a two-user encrypted Matrix room');
      }

      await alice.userDeviceKeysLoading;
      await bob.userDeviceKeysLoading;
      await roomAlice.getUserDeviceKeys();
      await roomBob.getUserDeviceKeys();
      final aliceLocal = await _pinDevice(alice, alice.userID!);
      final alicePeer = await _pinDevice(alice, bob.userID!);
      final bobPeer = await _pinDevice(bob, alice.userID!);
      final bobLocal = await _pinDevice(bob, bob.userID!);
      expect(aliceLocal.deviceId, alice.deviceID);
      expect(bobLocal.deviceId, bob.deviceID);
      expect(aliceLocal.ed25519, bobPeer.ed25519);
      expect(alicePeer.ed25519, bobLocal.ed25519);
      expect(aliceLocal.curve25519, bobPeer.curve25519);
      expect(alicePeer.curve25519, bobLocal.curve25519);

      if (privateMixedEnabled) {
        final ordinaryAlice = alice.getRoomById(ordinaryRoomId!)!;
        final ordinaryBob = bob.getRoomById(ordinaryRoomId)!;
        expect(ordinaryRoomId, isNot(roomId));
        const text = 'ordinary encrypted chat before private opt-in';
        final id = await ordinaryAlice.sendTextEvent(text);
        if (id == null) throw StateError('Ordinary send was not acknowledged');
        final event = await _waitForEvent(ordinaryBob, bob, id);
        expect(event.body, text);
        await alice.activatePrivateRoom(roomId);
        await bob.activatePrivateRoom(roomId);
        expect(await alice.roomMode(roomId), PrivateRoomMode.private);
        expect(await bob.roomMode(roomId), PrivateRoomMode.private);
        expect(await alice.roomMode(ordinaryRoomId), PrivateRoomMode.ordinary);
      }

      final transportAlice = MatrixPrivateTransport(
        room: roomAlice, local: aliceLocal, peer: alicePeer,
      );
      final transportBob = MatrixPrivateTransport(
        room: roomBob, local: bobLocal, peer: bobPeer,
      );
      final storeAlice = _MemoryPrivateStore();
      final storeBob = _MemoryPrivateStore();
      final accountAlice = '${alice.userID!}/${alice.deviceID!}';
      final accountBob = '${bob.userID!}/${bob.deviceID!}';
      vaultAlice = PrivateKeyVault(store: storeAlice, accountId: accountAlice, roomId: roomId);
      vaultBob = PrivateKeyVault(store: storeBob, accountId: accountBob, roomId: roomId);

      final salt = Uint8List.fromList(List.generate(16, (i) => i + 1));
      final key = Uint8List.fromList(List.generate(32, (i) => i + 1));
      PrivateDescriptor descriptor() => PrivateDescriptor(
        roomId: roomId, epoch: 'live-e2e-1', mode: PrivateMode.key, salt: salt,
      );
      await vaultAlice.activate(descriptor(), key: Uint8List.fromList(key));
      await vaultBob.activate(descriptor(), key: Uint8List.fromList(key));

      final gatewayAlice = PrivateGateway(
        vault: vaultAlice, ledger: PrivateReplayLedger(storeAlice, accountAlice),
        transport: transportAlice, localUserId: alice.userID!, peerUserId: bob.userID!,
        localDeviceId: alice.deviceID!, peerDeviceId: bob.deviceID!,
      );
      final gatewayBob = PrivateGateway(
        vault: vaultBob, ledger: PrivateReplayLedger(storeBob, accountBob),
        transport: transportBob, localUserId: bob.userID!, peerUserId: alice.userID!,
        localDeviceId: bob.deviceID!, peerDeviceId: alice.deviceID!,
      );

      final codeAlice = await vaultAlice.session.verificationCode();
      final codeBob = await vaultBob.session.verificationCode();
      expect(codeAlice, codeBob);
      await expectLater(
        gatewayBob.confirmPeerVerificationCode('000000-000000-000000-000000'),
        throwsStateError,
      );
      await gatewayAlice.confirmPeerVerificationCode(codeBob);
      await gatewayBob.confirmPeerVerificationCode(codeAlice);

      await expectLater(
        alice.sendMessage(roomId, EventTypes.Message, _privateTestTransactionId(),
          {'msgtype': 'm.text', 'body': 'plaintext fallback must be blocked'}),
        throwsStateError,
      );
      await expectLater(
        alice.uploadContent(Uint8List.fromList([1, 2, 3]), filename: 'plain.txt'),
        throwsStateError,
      );

      const secretText = 'سلام MatrixChat — پیام خصوصی آزمایشی 🔒';
      final textEventId = await gatewayAlice.sendText(secretText);
      expect(textEventId, startsWith(r'$'));
      final textEvent = await _waitForEvent(roomBob, bob, textEventId);
      final rawTextEvent = textEvent.type == EventTypes.Encrypted ? textEvent : textEvent.originalSource;
      expect(rawTextEvent?.type, EventTypes.Encrypted);
      final rawTextJson = jsonEncode(rawTextEvent?.content ?? {});
      expect(rawTextJson, isNot(contains(secretText)));
      expect(rawTextJson, isNot(contains(base64Url.encode(key))));
      expect(rawTextJson, isNot(contains(base64Url.encode(salt))));
      expect(rawTextJson, isNot(contains(codeAlice)));
      final authenticatedText = await transportBob.authenticateEvent(textEvent);
      final openedText = await gatewayBob.receiveText(
        authenticatedEvidence: authenticatedText.evidence,
        wasMatrixEncrypted: true,
        eventId: authenticatedText.eventId,
        content: authenticatedText.content,
      );
      expect(openedText, secretText);

      final fileBytes = Uint8List.fromList([0, 1, 2, 127, 128, 255, 13, 10]);
      final fileEventId = await gatewayAlice.sendAttachment(
        Stream<List<int>>.value(fileBytes),
        PrivateFileInfo('گزارش-محرمانه.bin', 'application/octet-stream'),
      );
      final fileEvent = await _waitForEvent(roomBob, bob, fileEventId);
      final rawFileEvent = fileEvent.type == EventTypes.Encrypted ? fileEvent : fileEvent.originalSource;
      expect(rawFileEvent?.type, EventTypes.Encrypted);
      final rawFileJson = jsonEncode(rawFileEvent?.content ?? {});
      expect(rawFileJson, isNot(contains('گزارش-محرمانه.bin')));
      expect(rawFileJson, isNot(contains(base64Url.encode(key))));
      expect(rawFileJson, isNot(contains(base64Url.encode(salt))));
      expect(rawFileJson, isNot(contains(codeAlice)));
      final authenticatedFile = await transportBob.authenticateEvent(fileEvent);
      receivedFile = await gatewayBob.receiveAttachment<VerifiedPrivateFile>(
        authenticatedEvidence: authenticatedFile.evidence,
        wasMatrixEncrypted: true,
        eventId: authenticatedFile.eventId,
        content: authenticatedFile.content,
        stage: MemoryPrivateStage(),
      );
      expect(receivedFile.info.name, 'گزارش-محرمانه.bin');
      expect(receivedFile.bytes, fileBytes);
      if (privateMixedEnabled) {
        final ordinaryAlice = alice.getRoomById(ordinaryRoomId!)!;
        final ordinaryBob = bob.getRoomById(ordinaryRoomId)!;
        const text = 'ordinary encrypted chat after private opt-in';
        final id = await ordinaryAlice.sendTextEvent(text);
        if (id == null) throw StateError('Ordinary send was not acknowledged');
        final event = await _waitForEvent(ordinaryBob, bob, id);
        expect(event.body, text);
        final ordinaryFileId = await ordinaryRoomMedia(ordinaryAlice,
            () => ordinaryAlice.sendFileEvent(MatrixFile(
              bytes: fileBytes, name: 'ordinary-test.bin',
              mimeType: 'application/octet-stream',
            )));
        if (ordinaryFileId == null) throw StateError('Ordinary attachment not acknowledged');
        final ordinaryFile = await _waitForEvent(ordinaryBob, bob, ordinaryFileId);
        expect(ordinaryFile.content['msgtype'], 'm.file');
        expect(await alice.roomMode(roomId), PrivateRoomMode.private);
      }
    } finally {
      receivedFile?.destroy();
      vaultAlice?.dispose();
      vaultBob?.dispose();
      if (alice != null) {
        try { if (alice.isLogged()) await alice.logout(); } catch (_) {}
        try { await alice.dispose(); } catch (_) {}
      }
      if (bob != null) {
        try { if (bob.isLogged()) await bob.logout(); } catch (_) {}
        try { await bob.dispose(); } catch (_) {}
      }
    }
  });
}
