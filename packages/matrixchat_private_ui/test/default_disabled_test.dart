// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:matrixchat_private_matrix/matrixchat_private_matrix.dart';

class UnusedDatabase implements DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('lab mode is explicit; ordinary send and media are blocked in lab', () async {
    const expected = bool.fromEnvironment('MATRIXCHAT_PRIVATE_LAB');
    expect(privateLabEnabled, expected);
    if (!expected) return;
    final client=PrivateLabClient('lab-test',database:UnusedDatabase());
    await expectLater(client.sendMessage('!test:example.org','m.room.message','test',{'body':'must not leave device'}),
      throwsA(isA<StateError>().having((e)=>e.message,'reason','Ordinary room sends disabled in Private Lab')));
    await expectLater(client.uploadContent(Uint8List(16),filename:'secret.pdf'),
      throwsA(isA<StateError>().having((e)=>e.message,'reason','Ordinary media uploads disabled in Private Lab')));
    client.httpClient.close();
  });
}
