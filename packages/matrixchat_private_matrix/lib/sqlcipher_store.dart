// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'package:matrixchat_private/matrixchat_private.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Caller must supply the already-open keyed native account database
/// (MatrixChat's VaultMatrixDatabase), never an arbitrary SQLite file.
/// PRAGMA cipher_version proves the library, not that a key was applied.
/// This adapter deliberately refuses remembered roots. Private credentials
/// are re-entered locally after lock; no derived secrets enter the SDK DB.
final class PrivateSqlCipherStore implements PrivateLocalStore {
  PrivateSqlCipherStore._(this._db);
  final Database _db;
  static const _table = 'matrixchat_private_local_v1';

  static Future<PrivateSqlCipherStore> initialize(Database alreadyKeyedDatabase) async {
    final version = await alreadyKeyedDatabase.rawQuery('PRAGMA cipher_version');
    if (version.isEmpty || version.first.values.every((v) => v == null || v.toString().isEmpty)) {
      throw StateError('Native SQLCipher required for Private storage');
    }
    await alreadyKeyedDatabase.execute('CREATE TABLE IF NOT EXISTS ' + _table +
      ' (slot TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)');
    return PrivateSqlCipherStore._(alreadyKeyedDatabase);
  }

  void _validate(String slot, String value) {
    if (slot.startsWith('private-v1.')) {
      final row = jsonDecode(value);
      if (row is! Map || row.containsKey('root') || row.keys.any((k) =>
          !['v','account','room','epoch','mode','salt','check'].contains(k))) {
        throw StateError('Private credential persistence prohibited in account DB');
      }
    } else if (slot.startsWith('private-room-intent-v1.')) {
      if (value != 'private') throw StateError('Invalid Private room intent');
    } else if (slot.startsWith('private-pins-v1.')) {
      final row = jsonDecode(value);
      if (row is! List || row.length != 2 || row.any((pin) =>
          pin is! List || pin.length != 4 ||
          pin.any((field) => field is! String || field.isEmpty || field.length > 1024))) {
        throw StateError('Invalid local device pins');
      }
    } else if (!slot.startsWith('private-replay-v1.') || !value.startsWith(r'$')) {
      throw StateError('Invalid Private local record');
    }
  }

  @override
  Future<String?> read(String slot) async {
    final rows = await _db.query(_table, columns:['value'], where:'slot = ?', whereArgs:[slot], limit:1);
    if (rows.isEmpty) return null;
    final value = rows.single['value'] as String;
    _validate(slot, value);
    return value;
  }

  @override
  Future<bool> compareAndSet(String slot, String? expected, String value) async {
    _validate(slot,value);
    return _db.transaction((txn) async {
      final rows = await txn.query(_table, columns:['value'], where:'slot = ?', whereArgs:[slot],limit:1);
      final existing = rows.isEmpty ? null : rows.single['value'] as String;
      if (existing != expected) return false;
      if (existing == null) {
        await txn.insert(_table, {'slot':slot,'value':value});
      } else {
        if (await txn.update(_table, {'value':value},where:'slot = ? AND value = ?',whereArgs:[slot,existing]) != 1) {
          throw StateError('Private local record changed');
        }
      }
      return true;
    });
  }
}
