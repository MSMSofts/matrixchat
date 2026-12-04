// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:typed_data';

import 'package:matrixchat_private/matrixchat_private.dart';
import 'package:test/test.dart';

void main() {
  test('verification code is stable for the same PSK and differs for another PSK', () async {
    final salt=Uint8List.fromList(List.generate(16,(i)=>i));
    final key=Uint8List.fromList(List.generate(32,(i)=>i+1));
    final other=Uint8List.fromList(List.generate(32,(i)=>255-i));
    PrivateSession? a,b,c;
    final descriptor=PrivateDescriptor(roomId:'!verify:example.org',
      epoch:'epoch-7',mode:PrivateMode.key,salt:salt);
    try {
      a=await PrivateSession.unlock(descriptor,key:key);
      b=await PrivateSession.unlock(descriptor,key:Uint8List.fromList(key));
      c=await PrivateSession.unlock(descriptor,key:other);
      final code=await a.verificationCode();
      expect(code, '1F54C7-A3CA39-DA1844-393C97');
      expect(code, matches(RegExp(r'^[0-9A-F]{6}(-[0-9A-F]{6}){3}
      expect(await b.verificationCode(),code);
      expect(await c.verificationCode(),isNot(code));
    } finally {
      a?.close();b?.close();c?.close();
    }
  });

  test('verification code changes with epoch and is unavailable after lock', () async {
    final salt=Uint8List(16), key=Uint8List(32);
    final a=await PrivateSession.unlock(PrivateDescriptor(
      roomId:'!verify:example.org',epoch:'v1',mode:PrivateMode.key,salt:salt),key:key);
    final b=await PrivateSession.unlock(PrivateDescriptor(
      roomId:'!verify:example.org',epoch:'v2',mode:PrivateMode.key,salt:salt),key:key);
    try {
      expect(await a.verificationCode(),isNot(await b.verificationCode()));
      a.close();
      await expectLater(a.verificationCode(),throwsStateError);
    } finally { b.close(); }
  });
}
)));
      expect(await b.verificationCode(),code);
      expect(await c.verificationCode(),isNot(code));
    } finally {
      a?.close();b?.close();c?.close();
    }
  });

  test('verification code changes with epoch and is unavailable after lock', () async {
    final salt=Uint8List(16), key=Uint8List(32);
    final a=await PrivateSession.unlock(PrivateDescriptor(
      roomId:'!verify:example.org',epoch:'v1',mode:PrivateMode.key,salt:salt),key:key);
    final b=await PrivateSession.unlock(PrivateDescriptor(
      roomId:'!verify:example.org',epoch:'v2',mode:PrivateMode.key,salt:salt),key:key);
    try {
      expect(await a.verificationCode(),isNot(await b.verificationCode()));
      a.close();
      await expectLater(a.verificationCode(),throwsStateError);
    } finally { b.close(); }
  });
}
