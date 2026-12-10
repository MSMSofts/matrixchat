// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'dart:typed_data';
import 'package:matrixchat_private/matrixchat_private.dart';
import 'package:test/test.dart';

void main() {
  final key = Uint8List.fromList(List.generate(32, (i) => i + 1));
  final salt = Uint8List.fromList(List.generate(16, (i) => i + 7));
  final alice = PrivateSender('@alice:example.org', 'ALICE');
  final bob = PrivateSender('@bob:example.org', 'BOB');
  PrivateDescriptor descriptor({String room = '!room:example.org', String epoch = 'v1', PrivateMode mode = PrivateMode.key}) =>
      PrivateDescriptor(roomId: room, epoch: epoch, mode: mode, salt: salt);
  late PrivateSession a;
  late PrivateSession b;
  setUp(() async {
    a = await PrivateSession.unlock(descriptor(), key: key);
    b = await PrivateSession.unlock(descriptor(), key: key);
  });
  tearDown(() {
    a.close();
    b.close();
  });
  test('independent endpoints and Unicode text; randomized envelopes', () async {
    final wire = await a.sealText('سلام — hello 🔒', alice);
    expect((await b.openText(wire, alice)).text, 'سلام — hello 🔒');
    expect(wire, isNot(contains('hello')));
    expect(await a.sealText('سلام — hello 🔒', alice), isNot(wire));
  });
  test('wrong sender and device rejected', () async {
    final wire = await a.sealText('private', alice);
    await expectLater(b.openText(wire, bob), throwsA(anything));
    await expectLater(b.openText(wire, PrivateSender(alice.userId, 'OTHER')), throwsA(anything));
  });
  test('cross-room, wrong key and epoch rejected', () async {
    final wire = await a.sealText('private', alice);
    for (final other in [
      await PrivateSession.unlock(descriptor(room: '!other:example.org'), key: key),
      await PrivateSession.unlock(descriptor(epoch: 'v2'), key: key),
      await PrivateSession.unlock(descriptor(), key: Uint8List.fromList(List.filled(32, 99))),
    ]) {
      try {
        await expectLater(other.openText(wire, alice), throwsA(anything));
      } finally {
        other.close();
      }
    }
  });
  test('tampered message rejected', () async {
    final fields = (await a.sealText('private', alice)).split('.');
    final bytes = base64Url.decode(fields[2]);
    bytes[bytes.length - 1] ^= 1;
    fields[2] = base64Url.encode(bytes);
    await expectLater(b.openText(fields.join('.'), alice), throwsA(anything));
  });
  test('strict modes and locked session', () async {
    await expectLater(PrivateSession.unlock(descriptor(), key: Uint8List(31)), throwsArgumentError);
    await expectLater(PrivateSession.unlock(descriptor(mode: PrivateMode.keyAndPassword), key: key), throwsArgumentError);
    a.close();
    await expectLater(a.sealText('blocked', alice), throwsStateError);
  });
  test('attachment metadata and content; arbitrary transport fragmentation', () async {
    final input = Uint8List.fromList(List.generate(PrivateSession.chunkBytes + 5, (i) => i % 251));
    final records = await a.sealAttachment(Stream.value(input), alice, PrivateFileInfo('secret.pdf', 'application/pdf')).toList();
    final wire = BytesBuilder();
    for (final record in records) { wire.add(record); }
    final bytes = wire.takeBytes();
    expect(latin1.decode(bytes), isNot(contains('secret.pdf')));
    final chunks = <List<int>>[];
    for (var i = 0; i < bytes.length; i += 7777) {
      chunks.add(bytes.sublist(i, i + 7777 < bytes.length ? i + 7777 : bytes.length));
    }
    final file = await b.openAttachment(Stream.fromIterable(chunks), alice, MemoryPrivateStage());
    expect(file.info.name, 'secret.pdf');
    expect(file.bytes, input);
    file.destroy();
  });
  test('truncation, reorder, trailing data and tampering reject', () async {
    final records = await a.sealAttachment(
      Stream.value(Uint8List(PrivateSession.chunkBytes + 1)),
      alice, PrivateFileInfo('x.bin', 'application/octet-stream')).toList();
    final corrupt = Uint8List.fromList(records[2]);
    corrupt[corrupt.length - 1] ^= 1;
    for (final parts in [
      records.sublist(0, records.length - 1),
      [records[0], records[1], records[3], records[2], records[4]],
      [...records, Uint8List(1)],
      [records[0], records[1], corrupt, ...records.sublist(3)],
    ]) {
      await expectLater(b.openAttachment(Stream.fromIterable(parts), alice, MemoryPrivateStage()), throwsA(anything));
    }
  });
  test('empty file supported and stage limit fail closed', () async {
    final empty = await a.sealAttachment(Stream<List<int>>.empty(), alice, PrivateFileInfo('empty', 'application/octet-stream')).toList();
    final file = await b.openAttachment(Stream.fromIterable(empty), alice, MemoryPrivateStage(maxBytes: 0));
    expect(file.bytes, isEmpty);
    final records = await a.sealAttachment(Stream.value([1, 2]), alice, PrivateFileInfo('x', 'application/octet-stream')).toList();
    await expectLater(b.openAttachment(Stream.fromIterable(records), alice, MemoryPrivateStage(maxBytes: 1)), throwsStateError);
  });
  test('concurrent password unlocks keep distinct credentials isolated', () async {
    final d = descriptor(mode: PrivateMode.password);
    final passwordA = Uint8List.fromList(utf8.encode('first independent test password'));
    final passwordB = Uint8List.fromList(utf8.encode('second independent test password'));
    final sessions = await Future.wait<PrivateSession>([
      PrivateSession.unlock(d, password: passwordA),
      PrivateSession.unlock(d, password: passwordB),
    ], cleanUp: (session) => session.close());
    try {
      final wireA = await sessions[0].sealText('first', alice);
      final wireB = await sessions[1].sealText('second', alice);
      expect((await sessions[0].openText(wireA, alice)).text, 'first');
      expect((await sessions[1].openText(wireB, alice)).text, 'second');
      await expectLater(sessions[0].openText(wireB, alice), throwsA(anything));
      await expectLater(sessions[1].openText(wireA, alice), throwsA(anything));
    } finally {
      for (final session in sessions) { session.close(); }
    }
  }, timeout: Timeout(Duration(minutes: 5)));
  test('password and combined profiles agree locally and do not downgrade', () async {
    final password = Uint8List.fromList(utf8.encode('a long independent test passphrase'));
    for (final mode in [PrivateMode.password, PrivateMode.keyAndPassword]) {
      final d = descriptor(mode: mode);
      final k = mode == PrivateMode.keyAndPassword ? key : null;
      final x = await PrivateSession.unlock(d, password: password, key: k);
      final y = await PrivateSession.unlock(d, password: password, key: k);
      try {
        final wire = await x.sealText('test', alice);
        expect((await y.openText(wire, alice)).text, 'test');
        await expectLater(b.openText(wire, alice), throwsA(anything));
      } finally {
        x.close(); y.close();
      }
    }
  }, timeout: Timeout(Duration(minutes: 5)));
}
