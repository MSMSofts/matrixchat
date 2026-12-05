// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:matrixchat_private_matrix/matrixchat_private_matrix.dart';
import 'package:test/test.dart';

final class _Database implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Store implements PrivateLocalStore {
  final values = <String, String>{};
  bool fail = false;
  @override
  Future<String?> read(String slot) async {
    if (fail) throw StateError('unavailable');
    return values[slot];
  }

  @override
  Future<bool> compareAndSet(String slot, String? expected, String value) async {
    if (fail) throw StateError('unavailable');
    if (values[slot] != expected) return false;
    values[slot] = value;
    return true;
  }
}

void main() {
  test('ordinary and protected rooms enforce distinct HTTP boundaries', () async {
    if (!privateMixedEnabled) return;
    final store = _Store();
    final requests = <http.Request>[];
    final client = PrivateLabClient(
      'mixed-test',
      database: _Database(),
      roomStoreFactory: (_, id) async =>
          PrivateRoomModeStore(store: store, accountId: 'account', roomId: id),
      httpClient: MockClient((r) async {
        requests.add(r);
        if (r.url.path.contains('/upload')) {
          return http.Response('{"content_uri":"mxc://example.org/file"}', 200,
              headers: {'content-type':'application/json'});
        }
        return http.Response(r'{"event_id":"$event"}', 200,
            headers: {'content-type':'application/json'});
      }),
    );
    client.baseUri = Uri.parse('https://example.org');
    client.bearerToken = 'test-token';
    try {
      const normal = '!normal:example.org';
      const secret = '!private:example.org';
      await client.activatePrivateRoom(secret);
      expect(await client.roomMode(normal), PrivateRoomMode.ordinary);
      expect(await client.roomMode(secret), PrivateRoomMode.private);
      await client.sendMessage(normal, 'm.room.message', 'normal',
          {'msgtype': 'm.text', 'body': 'normal'});
      final count = requests.length;
      await expectLater(client.sendMessage(secret, 'm.room.message', 'blocked',
          {'msgtype': 'm.text', 'body': 'blocked'}), throwsStateError);
      await expectLater(client.uploadContent(Uint8List(1)), throwsStateError);
      await expectLater(client.ordinaryMedia(secret, () async {
        await client.uploadContent(Uint8List(1));
      }), throwsStateError);
      expect(requests, hasLength(count));
      await client.ordinaryMedia(normal, () async {
        await client.uploadContent(Uint8List(1));
      });
      expect(requests, hasLength(count + 1));
      final entered = Completer<void>();
      final release = Completer<void>();
      final pending = client.ordinaryMedia(normal, () async {
        entered.complete();
        await release.future;
      });
      await entered.future;
      await expectLater(client.activatePrivateRoom(normal), throwsStateError);
      release.complete();
      await pending;
      final releaseCall = await client.reserveOrdinaryRoom(normal);
      await expectLater(client.activatePrivateRoom(normal), throwsStateError);
      await expectLater(client.reserveOrdinaryRoom(secret), throwsStateError);
      releaseCall();
      releaseCall();
      await client.activatePrivateRoom(normal);
      expect(await client.roomMode(normal), PrivateRoomMode.private);
      store.fail = true;
      expect(await client.roomMode('!unknown:example.org'), PrivateRoomMode.blocked);
    } finally {
      client.httpClient.close();
    }
  });
}
