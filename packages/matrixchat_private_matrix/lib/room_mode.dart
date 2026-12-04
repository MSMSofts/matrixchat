// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:matrixchat_private/matrixchat_private.dart';

enum PrivateRoomMode { ordinary, private, blocked }

/// Local, account/device/room scoped, sticky opt-in. No Matrix state event.
/// A failed or interrupted read is not permission to use ordinary sending.
/// Legacy descriptors and device pins protect existing Lab rooms too.
final class PrivateRoomModeStore {
  PrivateRoomModeStore({
    required this.store,
    required this.accountId,
    required this.roomId,
  }) {
    if (accountId.isEmpty || roomId.isEmpty) {
      throw ArgumentError('Private room scope required');
    }
  }

  final PrivateLocalStore store;
  final String accountId;
  final String roomId;

  String get _suffix =>
      base64Url.encode(utf8.encode(jsonEncode([accountId, roomId])));
  String get _intent => 'private-room-intent-v1.' + _suffix;

  Future<PrivateRoomMode> resolve() async {
    try {
      final intent = await store.read(_intent);
      if (intent != null) {
        return intent == 'private'
            ? PrivateRoomMode.private
            : PrivateRoomMode.blocked;
      }
      final descriptor = await store.read('private-v1.' + _suffix);
      final pins = await store.read('private-pins-v1.' + _suffix);
      if (descriptor != null || pins != null) {
        return PrivateRoomMode.private;
      }
      // Recheck intent after the legacy reads.
      final latest = await store.read(_intent);
      if (latest == null) return PrivateRoomMode.ordinary;
      return latest == 'private'
          ? PrivateRoomMode.private
          : PrivateRoomMode.blocked;
    } catch (_) {
      return PrivateRoomMode.blocked;
    }
  }

  /// Call only after explicit user opt-in and before saving any credentials.
  /// No disable/reset operation: incomplete activation remains protected.
  Future<void> markPrivate() async {
    final current = await store.read(_intent);
    if (current == 'private') return;
    if (current != null) throw StateError('Private room intent corrupt');
    if (!await store.compareAndSet(_intent, null, 'private') &&
        await store.read(_intent) != 'private') {
      throw StateError('Private room intent changed');
    }
  }
}
