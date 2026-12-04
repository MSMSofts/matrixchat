// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:matrixchat_private_matrix/matrixchat_private_matrix.dart';
import 'package:test/test.dart';

class _UnusedDatabase implements DatabaseApi {
  @override
  Future<List<Never>> getToDeviceEventQueue() async => const <Never>[];

  @override
  Future<void> deleteFromToDeviceQueue(int id) async {}

  @override
  Future<void> insertIntoToDeviceQueue(String type, String txnId, String content) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('Private Lab blocks plaintext metadata and arbitrary to-device traffic before HTTP', () async {
    final requests = <http.Request>[];
    final client = PrivateLabClient(
      'private-lab-guard-test',
      database: _UnusedDatabase(),
      httpClient: MockClient((request) async {
        requests.add(request);
        if (request.url.path.contains('/state/')) {
          return http.Response(jsonEncode({'event_id': r'$state-event'}), 200);
        }
        if (request.url.path.contains('/redact/')) {
          return http.Response(jsonEncode({'event_id': r'$redaction-event'}), 200);
        }
        return http.Response('{}', 200);
      }),
    );
    client.baseUri = Uri.parse('https://matrix.example.org');
    client.bearerToken = 'synthetic-test-token';
    final messages = <String, Map<String, Map<String, dynamic>>>{
      '@bob:example.org': {
        'BOBDEVICE': {'ciphertext': <String, dynamic>{}, 'algorithm': 'm.olm.v1.curve25519-aes-sha2'},
      },
    };
    try {
      if (!privateLabEnabled) {
        await client.setRoomStateWithKey('!room:example.org', 'm.room.name', '', {'name': 'normal'});
        await client.setTyping('@alice:example.org', '!room:example.org', true, timeout: 1000);
        await client.postReceipt('!room:example.org', ReceiptType.mRead, r'$event');
        await client.setReadMarker('!room:example.org', mFullyRead: r'$event');
        await client.setPresence('@alice:example.org', PresenceType.online, statusMsg: 'normal');
        await client.redactEvent('!room:example.org', r'$event', 'txn', reason: 'normal');
        await client.sendToDevice('com.example.private', 'txn-custom', messages);
        expect(requests, hasLength(7));
        return;
      }

      final stateEvent = await client.setRoomStateWithKey(
        '!room:example.org', 'm.room.encryption', '',
        {'algorithm': 'm.megolm.v1.aes-sha2'},
      );
      expect(stateEvent, r'$state-event');
      expect(requests, hasLength(1), reason: 'Only standard Matrix encryption state is allowed');

      await expectLater(
        client.setRoomStateWithKey('!room:example.org', 'm.room.name', '', {'name': 'sensitive'}),
        throwsStateError,
      );
      await expectLater(client.setTyping('@alice:example.org', '!room:example.org', true), throwsStateError);
      await expectLater(client.postReceipt('!room:example.org', ReceiptType.mRead, r'$event'), throwsStateError);
      await expectLater(client.setReadMarker('!room:example.org', mFullyRead: r'$event'), throwsStateError);
      await expectLater(client.setPresence('@alice:example.org', PresenceType.online, statusMsg: 'sensitive'), throwsStateError);
      await expectLater(client.redactEvent('!room:example.org', r'$event', 'txn', reason: 'sensitive'), throwsStateError);
      await expectLater(client.sendToDevice('com.example.private', 'txn-custom', messages), throwsStateError);
      expect(requests, hasLength(1), reason: 'Blocked metadata and arbitrary to-device paths must not reach HTTP');

      await client.sendToDevice(EventTypes.Encrypted, 'txn-olm', messages);
      await client.sendToDevice('m.key.verification.start', 'txn-sas', messages);
      await client.sendToDevice('m.room_key_request', 'txn-key-request', messages);
      expect(requests, hasLength(4), reason: 'Standard Matrix E2EE and verification traffic remains available');
    } finally {
      client.httpClient.close();
    }
  });
}
