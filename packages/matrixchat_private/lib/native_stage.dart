// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'matrixchat_private.dart';

Uint8List _num(int value) =>
    (ByteData(8)..setUint64(0, value, Endian.big)).buffer.asUint8List();
Uint8List _join(List<List<int>> parts) {
  final b = BytesBuilder();
  for (final p in parts) { b.add(p); }
  return b.takeBytes();
}
void _wipe(Uint8List b) => b.fillRange(0, b.length, 0);

/// App-private directory only. Each spool has a fresh ephemeral 256-bit
/// key, never persisted. No plaintext temporary file is created.
final class NativePrivateStage implements PrivateStage<NativeVerifiedFile> {
  NativePrivateStage._(this._dir, this._file, this._writer, this._key, this.maxBytes);
  final Directory _dir;
  final File _file;
  RandomAccessFile? _writer;
  final SecretKeyData _key;
  final int maxBytes;
  final _cipher = AesGcm.with256bits();
  int _index = 0, _total = 0;
  bool _closed = false, _busy = false, _handedOff = false;

  static Future<NativePrivateStage> create(
    Directory privateRoot, {
    int maxBytes = PrivateSession.maxFileBytes,
  }) async {
    if (maxBytes < 0 || maxBytes > PrivateSession.maxFileBytes ||
        await FileSystemEntity.type(privateRoot.path, followLinks: false) != FileSystemEntityType.directory) {
      throw ArgumentError('Invalid private staging directory or limit');
    }
    final dir = await privateRoot.createTemp('mcp-spool-');
    final file = File.fromUri(dir.uri.resolve('cipher.bin'));
    final key = SecretKeyData(PrivateDescriptor.newKey(), overwriteWhenDestroyed: true);
    try {
      await file.create(exclusive: true);
      return NativePrivateStage._(dir, file, await file.open(mode: FileMode.writeOnly), key, maxBytes);
    } catch (_) {
      key.destroy();
      await dir.delete(recursive: true);
      rethrow;
    }
  }

  List<int> _aad(int size, bool finalRecord) => _join([
    [0x4d, 0x43, 0x53, 1, finalRecord ? 1 : 0], _num(_index), _num(size),
  ]);

  Future<void> _write(Uint8List bytes, {required bool finalRecord}) async {
    final box = await _cipher.encrypt(bytes, secretKey: _key,
      aad: _aad(bytes.length, finalRecord));
    await _writer!.writeFrom(_join([
      _num(finalRecord ? 0 : bytes.length), box.nonce, box.cipherText, box.mac.bytes,
    ]));
  }

  @override
  Future<void> add(Uint8List bytes) async {
    if (_closed || _busy || bytes.isEmpty || bytes.length > PrivateSession.chunkBytes ||
        _total + bytes.length > maxBytes) {
      throw StateError('Private staging refused record');
    }
    _busy = true;
    try {
      await _write(bytes, finalRecord: false);
      _index++;
      _total += bytes.length;
    } finally {
      _busy = false;
    }
  }

  @override
  Future<NativeVerifiedFile> commit(PrivateFileInfo info, String objectId) async {
    if (_closed || _busy) throw StateError('Private stage unavailable');
    _busy = true;
    try {
      await _write(_join([_num(_index), _num(_total)]), finalRecord: true);
      await _writer!.flush();
      await _writer!.close();
      _writer = null;
      _closed = true;
      final file = NativeVerifiedFile._(_dir, _file, _key, info, objectId, _index, _total);
      // Authenticate the entire local spool before handing ownership over.
      await file._verify();
      _handedOff = true;
      return file;
    } finally {
      _busy = false;
    }
  }

  @override
  Future<void> abort() async {
    if (_handedOff) return;
    if (_busy) throw StateError('Private staging operation active');
    _closed = true;
    _key.destroy();
    try {
      await _writer?.close();
    } finally {
      _writer = null;
      if (await _dir.exists()) await _dir.delete(recursive: true);
    }
  }
}

/// Owns ciphertext-only storage until disposed. No automatic export or
/// OS file opening. Caller must dispose on lock, logout and cancellation.
final class NativeVerifiedFile {
  NativeVerifiedFile._(this._dir, this._file, this._key, this.info,
      this.objectId, this._count, this.length);
  final Directory _dir;
  final File _file;
  final SecretKeyData _key;
  final PrivateFileInfo info;
  final String objectId;
  final int _count, length;
  bool _disposed = false, _reading = false;
  final _cipher = AesGcm.with256bits();

  Future<Uint8List> _exact(RandomAccessFile r, int n) async {
    final b = BytesBuilder();
    while (b.length < n) {
      final part = await r.read(n - b.length);
      if (part.isEmpty) throw const FormatException('Truncated local Private spool');
      b.add(part);
    }
    return b.takeBytes();
  }

  Stream<Uint8List> _plaintext() async* {
    if (_disposed || _reading) throw StateError('Private file unavailable');
    _reading = true;
    RandomAccessFile? input;
    try {
      input = await _file.open();
      var count = 0, total = 0;
      while (true) {
        final size = ByteData.sublistView(await _exact(input, 8)).getUint64(0, Endian.big);
        final finalRecord = size == 0;
        if (size > PrivateSession.chunkBytes || (!finalRecord &&
            (count >= _count || total + size > length))) {
          throw const FormatException('Invalid local Private spool record');
        }
        final n = finalRecord ? 16 : size;
        final nonce = await _exact(input, 12);
        final ciphertext = await _exact(input, n);
        final mac = await _exact(input, 16);
        final plain = Uint8List.fromList(await _cipher.decrypt(
          SecretBox(ciphertext, nonce: nonce, mac: Mac(mac)), secretKey: _key,
          aad: _join([[0x4d, 0x43, 0x53, 1, finalRecord ? 1 : 0], _num(count), _num(n)]),
        ));
        try {
          if (_disposed) throw StateError('Private file locked');
          if (finalRecord) {
            final data = ByteData.sublistView(plain);
            if (data.getUint64(0, Endian.big) != count ||
                data.getUint64(8, Endian.big) != total ||
                count != _count || total != length ||
                (await input.read(1)).isNotEmpty) {
              throw const FormatException('Invalid local Private spool final record');
            }
            return;
          }
          total += plain.length;
          count++;
          yield plain;
        } finally {
          _wipe(plain);
        }
      }
    } finally {
      try { await input?.close(); } finally { _reading = false; }
    }
  }

  Future<void> _verify() async {
    await for (final _ in _plaintext()) {}
  }

  /// Only for an explicit bounded native export. Authenticate the entire
  /// spool first, then collect the verified bytes. Caller owns the buffer
  /// and must wipe it after the OS save operation. Not a preview API.
  Future<Uint8List> readForExplicitExport({int limit=16*1024*1024}) async {
    if(limit<0 || limit>16*1024*1024 || length>limit) {
      throw StateError('Private export exceeds memory limit');
    }
    await _verify();
    final result=Uint8List(length);
    var offset=0;
    try{
      await for(final part in _plaintext()){
        if(offset+part.length>result.length)throw StateError('Private export length changed');
        result.setRange(offset,offset+part.length,part);
        offset+=part.length;
      }
      if(_disposed || offset!=length)throw StateError('Private export incomplete or locked');
      return result;
    }catch(_){_wipe(result);rethrow;}
  }

  /// Explicit export only; never overwrite existing files. A cancelled
  /// export deletes the newly created output when possible. A crash during
  /// explicit plaintext export may leave a partial user-authorized output.
  Future<void> exportExclusive(File destination) async {
    await _verify();
    if (_disposed) throw StateError('Private file unavailable');
    await destination.create(exclusive: true);
    RandomAccessFile? writer;
    try {
      writer = await destination.open(mode: FileMode.writeOnlyAppend);
      if (await writer.length() != 0) throw StateError('Export destination changed');
      await for (final bytes in _plaintext()) {
        await writer.writeFrom(bytes);
      }
      await writer.flush();
      await writer.close();
      writer = null;
    } catch (_) {
      try { await writer?.close(); } finally {
        if (await destination.exists()) await destination.delete();
      }
      rethrow;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _key.destroy();
    if (await _dir.exists()) await _dir.delete(recursive: true);
  }
}
