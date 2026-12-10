// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:matrixchat_private/matrixchat_private.dart';
import 'package:matrixchat_private_matrix/room_mode.dart';
import 'package:test/test.dart';

final class MemoryStore implements PrivateLocalStore {
  final values = <String, String>{};
  bool fail = false;

  @override
  Future<String?> read(String slot) async {
    if (fail) throw StateError('storage unavailable');
    return values[slot];
  }

  @override
  Future<bool> compareAndSet(
    String slot,
    String? expected,
    String value,
  ) async {
    if (fail) throw StateError('storage unavailable');
    if (values[slot] != expected) return false;
    values[slot] = value;
    return true;
  }
}

void main() {
  test('explicit opt-in is durable and isolated by account and room', () async {
    final store = MemoryStore();
    PrivateRoomModeStore room(String account, String id) =>
        PrivateRoomModeStore(store: store, accountId: account, roomId: id);
    final selected = room('alice-device', '!selected');
    expect(await selected.resolve(), PrivateRoomMode.ordinary);
    await selected.markPrivate();
    await selected.markPrivate();
    expect(await room('alice-device', '!selected').resolve(),
        PrivateRoomMode.private);
    expect(await room('alice-device', '!other').resolve(),
        PrivateRoomMode.ordinary);
    expect(await room('other-device', '!selected').resolve(),
        PrivateRoomMode.ordinary);
  });

  test('legacy pins, descriptors and interrupted activation stay protected',
      () async {
    final store = MemoryStore();
    final suffix = base64Url.encode(utf8.encode(jsonEncode(['account', '!r'])));
    final room = PrivateRoomModeStore(
        store: store, accountId: 'account', roomId: '!r');
    for (final prefix in ['private-v1.', 'private-pins-v1.']) {
      store.values.clear();
      store.values[prefix + suffix] = 'legacy';
      expect(await room.resolve(), PrivateRoomMode.private);
    }
    store.values.clear();
    await room.markPrivate();
    expect(await room.resolve(), PrivateRoomMode.private);
  });

  test('storage failure or corrupt intent is never ordinary', () async {
    final store = MemoryStore();
    final room = PrivateRoomModeStore(
        store: store, accountId: 'account', roomId: '!r');
    final suffix = base64Url.encode(utf8.encode(jsonEncode(['account', '!r'])));
    store.values['private-room-intent-v1.' + suffix] = 'invalid';
    expect(await room.resolve(), PrivateRoomMode.blocked);
    await expectLater(room.markPrivate(), throwsStateError);
    store.fail = true;
    expect(await room.resolve(), PrivateRoomMode.blocked);
  });
}
