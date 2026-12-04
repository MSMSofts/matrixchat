// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart';
import 'package:matrixchat_private_matrix/matrixchat_private_matrix.dart';

class UnusedDatabase implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('lab denies ordinary room and media sends before HTTP; default build delegates', () async {
    const expected = bool.fromEnvironment('MATRIXCHAT_PRIVATE_LAB');
    expect(privateLabEnabled, expected);
    final requests = <http.Request>[];
    final client = PrivateLabClient(
      'lab-network-test',
      database: UnusedDatabase(),
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode({'event_id':r'$test-event'}),200,
          headers:{'content-type':'application/json'});
      }),
    );
    client.baseUri = Uri.parse('https://matrix.example.org/');
    client.bearerToken = 'synthetic-test-token';
    try {
      if (!expected) {
        expect(await client.sendMessage('!test:example.org','m.room.message','test',
          {'msgtype':'m.text','body':'synthetic normal message'}),r'$test-event');
        expect(requests,hasLength(1));
        expect(requests.single.method,'PUT');
        expect(requests.single.url.path,contains('/send/m.room.message/'));
        expect(jsonDecode(requests.single.body)['body'],'synthetic normal message');
        return;
      }
      for (final eventType in ['m.room.message','m.room.encrypted','m.sticker','m.call.invite']) {
        await expectLater(client.sendMessage('!test:example.org',eventType,'test',
          {'body':'synthetic never-transmit sentinel'}),
          throwsA(isA<StateError>().having((e)=>e.message,'reason',
            'Ordinary room sends disabled in Private Lab')));
      }
      await expectLater(client.uploadContent(Uint8List(16),filename:'synthetic.pdf'),
        throwsA(isA<StateError>().having((e)=>e.message,'reason',
          'Ordinary media uploads disabled in Private Lab')));
      expect(requests,isEmpty,reason:'Blocked paths must not make any HTTP request');
    } finally { client.httpClient.close(); }
  });
}
