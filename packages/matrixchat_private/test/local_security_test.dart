// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:matrixchat_private/matrixchat_private.dart';
import 'package:matrixchat_private/native_stage.dart';
import 'package:test/test.dart';

final class MemoryStore implements PrivateLocalStore {
  final rows = <String, String>{};
  @override
  Future<String?> read(String slot) async => rows[slot];
  @override
  Future<bool> compareAndSet(String slot, String? expected, String value) async {
    if (rows[slot] != expected) return false;
    rows[slot] = value;
    return true;
  }
}

final class FakeTransport implements PrivateMatrixMediaTransport {
  FakeTransport(this.evidence);
  PrivateRoomEvidence evidence;
  Map<String, Object>? sent;
  Uint8List? opaque;
  @override
  Future<PrivateMediaReference> uploadEncryptedPrivateMedia(Uint8List bytes) async {
    opaque = Uint8List.fromList(bytes);
    return PrivateMediaReference(mxc: Uri.parse('mxc://example.org/cipher'),
      matrixKey: base64Url.encode(Uint8List(32)), matrixIv: base64.encode(Uint8List(16)),
      matrixSha256: base64.encode(Uint8List(32)));
  }
  @override
  Future<Uint8List> downloadEncryptedPrivateMedia(PrivateMediaReference reference, int expectedLength) async => Uint8List.fromList(opaque!);
  @override
  Future<PrivateRoomEvidence> currentEvidence() async => evidence;
  @override
  Future<String> sendEncryptedPrivateText(Map<String, Object> content) async {
    sent = content;
    return r'$event';
  }
}

void main() {
  const room = '!room:example.org';
  const account = 'local-account';
  const alice = '@alice:example.org';
  const bob = '@bob:example.org';
  final a = PrivateSender(alice, 'A');
  final key = Uint8List.fromList(List.generate(32, (i) => i + 1));
  final salt = PrivateDescriptor.newSalt();
  PrivateDescriptor descriptor([String epoch = 'one']) =>
      PrivateDescriptor(roomId: room, epoch: epoch, mode: PrivateMode.key, salt: salt);
  PrivateRoomEvidence evidence({bool encrypted = true, bool added = false, bool newDevice = false}) =>
      PrivateRoomEvidence(roomId: room, algorithm: 'm.megolm.v1.aes-sha2',
        encryptionReady: encrypted, members: {alice, bob, if (added) '@eve:example.org'},
        verifiedDeviceIds: {alice: {'A'}, bob: {'B', if (newDevice) 'B2'}}, sender: a);
  test('vault lock, restart, explicit remembered root, account scope, rotation', () async {
    final store = MemoryStore();
    final v = PrivateKeyVault(store: store, accountId: account, roomId: room);
    await v.activate(descriptor(), key: key, rememberDerivedKey: true);
    final wire = await v.session.sealText('secret', a);
    v.lock();
    expect(v.unlocked, isFalse);
    expect(await v.isConfigured(), isTrue);
    final restarted = PrivateKeyVault(store: store, accountId: account, roomId: room);
    await restarted.unlock(useRememberedKey: true);
    expect((await restarted.session.openText(wire, a)).text, 'secret');
    final other = PrivateKeyVault(store: store, accountId: 'other', roomId: room);
    expect(await other.isConfigured(), isFalse);
    await restarted.rotate(descriptor('two'), key: key);
    await expectLater(restarted.session.openText(wire, a), throwsA(anything));
    restarted.lock();
    await expectLater(restarted.unlock(useRememberedKey: true), throwsStateError);
    await expectLater(restarted.rotate(descriptor('three'),key:key), throwsStateError);
    await expectLater(restarted.unlock(key: Uint8List(32)), throwsA(anything));
    expect(restarted.unlocked,isFalse);
    await restarted.unlock(key: key);
    restarted.dispose();
    v.dispose();
  });
  test('atomic replay ledger accepts reread, rejects new event id', () async {
    final store = MemoryStore();
    final ledger = PrivateReplayLedger(store, account);
    const id = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
    await ledger.claim(descriptor: descriptor(), sender: a, objectId: id, eventId: r'$one');
    await PrivateReplayLedger(store, account).claim(descriptor: descriptor(), sender: a, objectId: id, eventId: r'$one');
    await expectLater(ledger.claim(descriptor: descriptor(), sender: a, objectId: id, eventId: r'$two'), throwsStateError);
  });
  test('gateway only emits opaque content; refuses downgrade and replay', () async {
    final store = MemoryStore();
    final v = PrivateKeyVault(store: store, accountId: account, roomId: room);
    await v.activate(descriptor(), key: key);
    final transport = FakeTransport(evidence());
    final g = PrivateGateway(vault: v, ledger: PrivateReplayLedger(store, account),
      transport: transport, localUserId: alice, peerUserId: bob,
      localDeviceId: 'A', peerDeviceId: 'B');
    await g.confirmPeerVerificationCode(await v.session.verificationCode());
    await g.sendText('TOP SECRET');
    final wire = transport.sent!;
    expect(wire.toString(), isNot(contains('TOP SECRET')));
    expect(wire['body'], PrivateGateway.placeholder);
    expect(await g.receiveText(authenticatedEvidence: evidence(), wasMatrixEncrypted: true,
      eventId: r'$one', content: wire), 'TOP SECRET');
    await expectLater(g.receiveText(authenticatedEvidence: evidence(), wasMatrixEncrypted: false,
      eventId: r'$one', content: wire), throwsStateError);
    await expectLater(g.receiveText(authenticatedEvidence: evidence(), wasMatrixEncrypted: true,
      eventId: r'$two', content: wire), throwsStateError);
    for (final e in [evidence(encrypted: false), evidence(added: true), evidence(newDevice: true)]) {
      transport.evidence = e;
      await expectLater(g.sendText('blocked'), throwsStateError);
    }
    v.dispose();
  });
  test('native stage encrypts spool, verifies final record, exports exclusively', () async {
    final root = await Directory.systemTemp.createTemp('mcp-test-');
    final session = await PrivateSession.unlock(descriptor(), key: key);
    try {
      final plain = Uint8List.fromList(List.generate(PrivateSession.chunkBytes + 7, (i) => i % 251));
      final stage = await NativePrivateStage.create(root);
      final wire = session.sealAttachment(Stream.value(plain), a, PrivateFileInfo('secret.pdf','application/pdf'));
      final file = await session.openAttachment(wire, a, stage);
      expect(file.length, plain.length);
      final spool = await root.list(recursive: true).where((f) => f is File).cast<File>().single;
      final encrypted = await spool.readAsBytes();
      expect(encrypted, isNot(plain));
      final dest = File.fromUri(root.uri.resolve('export.pdf'));
      await file.exportExclusive(dest);
      expect(await dest.readAsBytes(), plain);
      await expectLater(file.exportExclusive(dest), throwsA(anything));
      await file.dispose();
      expect(await spool.exists(), isFalse);
    } finally {
      session.close();
      await root.delete(recursive: true);
    }
  });
  test('native stage aborts truncated input, rejects spool tamper before export', () async {
    final root = await Directory.systemTemp.createTemp('mcp-test-');
    final session = await PrivateSession.unlock(descriptor(), key: key);
    try {
      final parts = await session.sealAttachment(Stream.value([1,2,3]), a, PrivateFileInfo('secret','application/octet-stream')).toList();
      final stage = await NativePrivateStage.create(root);
      await expectLater(session.openAttachment(Stream.fromIterable(parts.take(parts.length-1)), a, stage), throwsA(anything));
      expect(await root.list().toList(), isEmpty);
      final second = await NativePrivateStage.create(root);
      final file = await session.openAttachment(Stream.fromIterable(parts), a, second);
      final spool = await root.list(recursive:true).where((f)=>f is File).cast<File>().single;
      final bytes = await spool.readAsBytes();
      bytes[bytes.length - 1] ^= 1;
      await spool.writeAsBytes(bytes);
      final dest = File.fromUri(root.uri.resolve('must-not-exist'));
      await expectLater(file.exportExclusive(dest), throwsA(anything));
      expect(await dest.exists(), isFalse);
      await file.dispose();
    } finally {
      session.close();
      await root.delete(recursive: true);
    }
  });
  test('gateway requires matching out-of-band code and does not retain it across lock', () async {
    final store = MemoryStore();
    final v = PrivateKeyVault(store: store, accountId: account, roomId: room);
    await v.activate(descriptor(), key: key);
    final transport = FakeTransport(evidence());
    final g = PrivateGateway(vault: v, ledger: PrivateReplayLedger(store, account),
      transport: transport, localUserId: alice, peerUserId: bob,
      localDeviceId: 'A', peerDeviceId: 'B');
    await expectLater(g.sendText('must stay local'), throwsStateError);
    await expectLater(g.confirmPeerVerificationCode('000000-000000-000000-000000'), throwsStateError);
    await expectLater(g.sendText('must stay local'), throwsStateError);
    expect(transport.sent, isNull);
    await g.confirmPeerVerificationCode((await v.session.verificationCode()).toLowerCase());
    await g.sendText('verified');
    expect(transport.sent, isNotNull);
    v.lock();
    await v.unlock(key:key);
    await expectLater(g.sendText('must stay local again'), throwsStateError);
    v.dispose();
  });
  test('gateway attachment binds opaque media, encrypted filename and replay ID', () async {
    final store = MemoryStore();
    final v = PrivateKeyVault(store: store, accountId: account, roomId: room);
    await v.activate(descriptor(), key: key);
    final transport = FakeTransport(evidence());
    final g = PrivateGateway(vault: v, ledger: PrivateReplayLedger(store, account),
      transport: transport, localUserId: alice, peerUserId: bob,
      localDeviceId: 'A', peerDeviceId: 'B');
    await g.confirmPeerVerificationCode(await v.session.verificationCode());
    final raw = utf8.encode('very secret attachment');
    await g.sendAttachment(Stream.value(raw), PrivateFileInfo('secret.pdf','application/pdf'));
    final event = transport.sent!;
    expect(event.toString(), isNot(contains('secret.pdf')));
    expect(latin1.decode(transport.opaque!), isNot(contains('very secret attachment')));
    final file = await g.receiveAttachment(authenticatedEvidence: evidence(),
      wasMatrixEncrypted: true, eventId: r'$file', content: event, stage: MemoryPrivateStage());
    expect(file.info.name,'secret.pdf');
    expect(file.bytes,raw);
    file.destroy();
    await expectLater(g.receiveAttachment(authenticatedEvidence: evidence(),
      wasMatrixEncrypted: true,eventId:r'$replay',content:event,stage:MemoryPrivateStage()),throwsStateError);
    transport.opaque![40] ^= 1;
    await expectLater(g.receiveAttachment(authenticatedEvidence:evidence(),
      wasMatrixEncrypted:true,eventId:r'$file',content:event,stage:MemoryPrivateStage()),throwsFormatException);
    v.dispose();
  });

}
