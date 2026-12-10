// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'dart:typed_data';

import 'package:matrixchat_private/matrixchat_private.dart';
import 'package:test/test.dart';

// Public test-only fixtures generated independently with Python cryptography
// (HKDF/AES-GCM), argon2-cffi and system libsodium XChaCha20-Poly1305-IETF.
// Fixed fixture nonces are never used by the production encryption engine.
void main() {
  final key = Uint8List.fromList(List.generate(32, (i) => i));
  final salt = Uint8List.fromList(List.generate(16, (i) => i));
  final password = Uint8List.fromList(utf8.encode('vector passphrase — آزمایش'));
  final sender = PrivateSender('@alice:example.org', 'ALICE');
  const vectors = {
    PrivateMode.key:
        'MCP1.kat1.oaGhoaGhoaGhoaGhoaGhoaGhoaGhoaGhoaGhoaGhoaEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAFYeBnRRtkpRiixAZXBA-Tlhc4HgJVLHL3nB0kkBi0taOmO5DT1087-kF2ygUwhiV8x4eE243_gKjzfXNBp6EUR4qDA9w==',
    PrivateMode.password:
        'MCP1.kat1.oqKioqKioqKioqKioqKioqKioqKioqKioqKioqKioqIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAJztZ2My5bKNTZYKUJrzn2ioj-frMS5ZjkQQjNnc4aCkc4k0o89b_vs5TYFqkCb13Eqn5JyM13cDmF_F79AkP3VI63UTA==',
    PrivateMode.keyAndPassword:
        'MCP1.kat1.o6Ojo6Ojo6Ojo6Ojo6Ojo6Ojo6Ojo6Ojo6Ojo6Ojo6MAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAPtiY9TesXBCpDosWsRrp8Y9123LiJnelrwx6EUEPMWwos_vL4EsfOlGiETjw7vh5XTkQ7Gmq3UvldzE6EDm6raI5JvwQ==',
  };

  Future<PrivateSession> session(PrivateMode mode) => PrivateSession.unlock(
    PrivateDescriptor(roomId: '!vector:example.org', epoch: 'kat1', mode: mode, salt: salt),
    key: mode == PrivateMode.password ? null : key,
    password: mode == PrivateMode.key ? null : password,
  );

  for (final entry in vectors.entries) {
    test('Independent known-answer MCP1: '+entry.key.name, () async {
      final s = await session(entry.key);
      try {
        expect((await s.openText(entry.value, sender)).text, 'سلام MatrixChat 🔒');
        await expectLater(s.openText(entry.value, PrivateSender(sender.userId, 'OTHER')), throwsA(anything));
      } finally {
        s.close();
      }
    }, timeout: Timeout(Duration(minutes: 5)));
  }

  test('Independent known-answer MCF1, Unicode metadata and binary bytes', () async {
    const encoded = 'TUNGMbS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0tLS0AAAAcQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABBn0oQiqtO7geBOEAu19RU5r62UMxIr9yJ9L89d1-LrjbkSvZqzvrsMbr1KBhQLMJeb_Hny3QSOZhyOsmgILGjyhVEUELeOTnQrcEBbwU6gq3ROGfJ6CMZYFAAAASgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABVCFf9xJVqJFLC1zTXti3cV9u51atZNUIxfQG61YhmKMmof6tMI5mP0IjDTjoX8QyVcmAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABnt6JYacXRDNQvtjRPe79RkowUeEKki_E-gkBQf33weG5S5VquzU5XVn68JE0qMaGIUWZ--Iov_z';
    final s = await session(PrivateMode.keyAndPassword);
    try {
      final wire = base64Url.decode(encoded);
      final file = await s.openAttachment(Stream.value(wire),sender,MemoryPrivateStage());
      expect(file.info.name,'نمونه.bin');
      expect(file.info.mediaType,'application/octet-stream');
      expect(file.bytes,[0,1,2,127,128,255]);
      file.destroy();
      wire[wire.length-1] ^= 1;
      await expectLater(s.openAttachment(Stream.value(wire),sender,MemoryPrivateStage()),throwsA(anything));
    } finally { s.close(); }
  }, timeout: Timeout(Duration(minutes: 5)));
}
