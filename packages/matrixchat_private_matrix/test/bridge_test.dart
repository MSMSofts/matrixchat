// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'dart:typed_data';
import 'package:matrixchat_private/matrixchat_private.dart';
import 'package:matrixchat_private_matrix/matrixchat_private_matrix.dart';
import 'package:test/test.dart';

void main() {
  test('adapter rejects plaintext, added fields, and malformed envelopes', () {
    expect(MatrixPrivateTransport.isPrivateEventContent({
      'msgtype':'m.text','body':'secret',
    }), isFalse);
    final good = <String,Object?>{
      'msgtype':'m.text','body':PrivateGateway.placeholder,
      PrivateGateway.eventField:'MCP1.epoch.test',
    };
    expect(MatrixPrivateTransport.isPrivateEventContent(good),isTrue);
    expect(MatrixPrivateTransport.isPrivateEventContent({...good,'formatted_body':'secret'}),isFalse);
    expect(MatrixPrivateTransport.isPrivateEventContent({...good,PrivateGateway.eventField:'plaintext'}),isFalse);
  });
  test('pin requires two complete public keys', () {
    final k = base64.encode(Uint8List(32)).replaceAll('=','');
    expect(PrivateDevicePin('@alice:example.org','A',k,k).deviceId,'A');
    expect(()=>PrivateDevicePin('@alice:example.org','A','bad',k),throwsArgumentError);
  });
  test('media references reject non-MXC and unsafe paths', () {
    final k=base64.encode(Uint8List(32)), iv=base64.encode(Uint8List(16));
    for (final uri in ['https://example.org/a','mxc://example.org/a/b','mxc://example.org/a?x=1']) {
      expect(()=>PrivateMediaReference(mxc:Uri.parse(uri),matrixKey:k,matrixIv:iv,matrixSha256:k),throwsArgumentError);
    }
  });
}
