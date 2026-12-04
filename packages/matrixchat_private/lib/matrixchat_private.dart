// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

part 'src/local_vault.dart';
part 'src/private_gateway.dart';

enum PrivateMode { password, key, keyAndPassword }

Uint8List _random(int n) {
  final rng = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => rng.nextInt(256)));
}
Uint8List _cat(Iterable<List<int>> data) {
  final b = BytesBuilder();
  for (final part in data) {
    b.add(part);
  }
  return b.takeBytes();
}
Uint8List _u32(int n) =>
    (ByteData(4)..setUint32(0, n, Endian.big)).buffer.asUint8List();
int _readU32(Uint8List b) => ByteData.sublistView(b).getUint32(0, Endian.big);
void _wipe(Uint8List b) => b.fillRange(0, b.length, 0);
bool _validLabel(String s) =>
    s.isNotEmpty && utf8.encode(s).length <= 1024 && !s.contains('\u0000');

/// Local-only descriptor; never constructed from a remote event.
final class PrivateDescriptor {
  PrivateDescriptor({
    required this.roomId,
    required this.epoch,
    required this.mode,
    required List<int> salt,
  }) : _salt = Uint8List.fromList(salt) {
    if (!_validLabel(roomId) ||
        !RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(epoch) ||
        salt.length != 16) {
      throw ArgumentError('Invalid Private descriptor');
    }
  }
  final String roomId;
  final String epoch;
  final PrivateMode mode;
  final Uint8List _salt;
  static Uint8List newSalt() => _random(16);
  static Uint8List newKey() => _random(32);
}

/// Caller must obtain these from authenticated Matrix event context.
final class PrivateSender {
  PrivateSender(this.userId, this.deviceId) {
    if (!_validLabel(userId) || !_validLabel(deviceId)) {
      throw ArgumentError('Invalid sender context');
    }
  }
  final String userId;
  final String deviceId;
}

/// Experimental, local-only cryptographic core. No network, persistence,
/// key exchange or production integration. See docs/private-psk.md.
final class PrivateSession {
  PrivateSession._(this.descriptor, this._root);
  final PrivateDescriptor descriptor;
  final SecretKeyData _root;
  bool _closed = false;
  static const int maxTextBytes = 64 * 1024;
  static const int chunkBytes = 1024 * 1024;
  static const int maxFileBytes = 4 * 1024 * 1024 * 1024;
  static const int _overhead = 68;
  static const int _maxMeta = 8192;
  final _aes = AesGcm.with256bits();
  final _x = Xchacha20.poly1305Aead();
  final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  /// No normalization or fallback. Password bytes must be UTF-8 by agreement.
  static Future<PrivateSession> unlock(
    PrivateDescriptor d, {
    Uint8List? password,
    Uint8List? key,
  }) async {
    if ((d.mode != PrivateMode.key) != (password != null) ||
        (d.mode != PrivateMode.password) != (key != null) ||
        (password != null && (password.length < 16 || password.length > 1024)) ||
        (key != null && key.length != 32)) {
      throw ArgumentError('Invalid local Private credentials');
    }
    final localPassword = password == null ? null : Uint8List.fromList(password);
    final localKey = key == null ? null : Uint8List.fromList(key);
    SecretKey? input;
    SecretKey? derived;
    SecretKeyData? combined;
    Uint8List? material;
    try {
      if (localPassword != null) {
        input = SecretKeyData(localPassword, overwriteWhenDestroyed: true);
        derived = await Argon2id(
          parallelism: 4, memory: 65536, iterations: 3, hashLength: 32,
        ).deriveKey(secretKey: input, nonce: d._salt);
      }
      material = _cat([
        if (localKey != null) localKey,
        if (derived != null) await derived.extractBytes(),
      ]);
      combined = SecretKeyData(material, overwriteWhenDestroyed: true);
      final root = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
        secretKey: combined,
        nonce: d._salt,
        info: utf8.encode(jsonEncode(['MCP1/root', d.roomId, d.epoch, d.mode.name])),
      );
      return PrivateSession._(d, root);
    } finally {
      input?.destroy();
      derived?.destroy();
      combined?.destroy();
      if (localPassword != null) _wipe(localPassword);
      if (localKey != null) _wipe(localKey);
      if (material != null) _wipe(material);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _root.destroy();
  }

  /// Short local-only key confirmation authenticator. It is never attached
  /// to Matrix events; users compare it over a trusted out-of-band channel.
  /// Sharing this code permits offline guesses against weak credentials.
  Future<String> verificationCode() async {
    _requireOpen();
    final mac = await Hmac.sha256().calculateMac(
      utf8.encode(jsonEncode([
        'MCP1/verification-code', descriptor.roomId,
        descriptor.epoch, descriptor.mode.name,
      ])),
      secretKey: _root,
    );
    _requireOpen();
    final hex = mac.bytes.map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join().substring(0, 24).toUpperCase();
    return hex.substring(0, 6) + '-' + hex.substring(6, 12) + '-' +
      hex.substring(12, 18) + '-' + hex.substring(18, 24);
  }

  void _requireOpen() {
    if (_closed) throw StateError('Private session locked');
  }
  List<int> _aad(PrivateSender sender, String type, Uint8List id, int index, String layer) =>
      utf8.encode(jsonEncode([
        'MCP1', descriptor.roomId, descriptor.epoch, descriptor.mode.name,
        sender.userId, sender.deviceId, type, base64Url.encode(id), index, layer,
      ]));

  Future<Uint8List> _seal(
    Uint8List data, PrivateSender sender, String type, Uint8List id, int index,
  ) async {
    _requireOpen();
    final a = _aad(sender, type, id, index, 'aes');
    final x = _aad(sender, type, id, index, 'xchacha');
    final ak = await _hkdf.deriveKey(secretKey: _root, nonce: id, info: a);
    SecretKeyData? xk;
    Uint8List? intermediate;
    try {
      xk = await _hkdf.deriveKey(secretKey: _root, nonce: id, info: x);
      final inner = await _aes.encrypt(data, secretKey: ak, nonce: _random(12), aad: a);
      intermediate = _cat([inner.nonce, inner.cipherText, inner.mac.bytes]);
      final outer = await _x.encrypt(intermediate, secretKey: xk, nonce: _random(24), aad: x);
      _requireOpen();
      return _cat([outer.nonce, outer.cipherText, outer.mac.bytes]);
    } finally {
      ak.destroy();
      xk?.destroy();
      if (intermediate != null) _wipe(intermediate);
    }
  }

  Future<Uint8List> _open(
    Uint8List record, PrivateSender sender, String type, Uint8List id, int index,
  ) async {
    _requireOpen();
    if (record.length < _overhead) throw const FormatException('Invalid Private record');
    final a = _aad(sender, type, id, index, 'aes');
    final x = _aad(sender, type, id, index, 'xchacha');
    final ak = await _hkdf.deriveKey(secretKey: _root, nonce: id, info: a);
    SecretKeyData? xk;
    Uint8List? intermediate;
    try {
      xk = await _hkdf.deriveKey(secretKey: _root, nonce: id, info: x);
      intermediate = Uint8List.fromList(await _x.decrypt(
        SecretBox(record.sublist(24, record.length - 16),
          nonce: record.sublist(0, 24), mac: Mac(record.sublist(record.length - 16))),
        secretKey: xk, aad: x,
      ));
      if (intermediate.length < 28) throw const FormatException('Invalid Private inner record');
      final plain = Uint8List.fromList(await _aes.decrypt(
        SecretBox(intermediate.sublist(12, intermediate.length - 16),
          nonce: intermediate.sublist(0, 12), mac: Mac(intermediate.sublist(intermediate.length - 16))),
        secretKey: ak, aad: a,
      ));
      if (_closed) {
        _wipe(plain);
        throw StateError('Private session locked');
      }
      return plain;
    } finally {
      ak.destroy();
      xk?.destroy();
      if (intermediate != null) _wipe(intermediate);
    }
  }

  Future<String> sealText(String text, PrivateSender sender) async {
    final plain = Uint8List.fromList(utf8.encode(text));
    try {
      if (plain.length > maxTextBytes) throw ArgumentError('Private text too large');
      final id = _random(32);
      final record = await _seal(plain, sender, 'text', id, 0);
      return ['MCP1', descriptor.epoch, base64Url.encode(_cat([id, record]))].join('.');
    } finally {
      _wipe(plain);
    }
  }

  /// Caller must persist replay identity against authenticated Matrix event ID.
  Future<PrivateText> openText(String envelope, PrivateSender sender) async {
    _requireOpen();
    if (envelope.length > 90000) throw const FormatException('Private text too large');
    final fields = envelope.split('.');
    if (fields.length != 3 || fields[0] != 'MCP1' || fields[1] != descriptor.epoch) {
      throw const FormatException('Unsupported Private text or epoch');
    }
    final payload = base64Url.decode(fields[2]);
    if (base64Url.encode(payload) != fields[2] ||
        payload.length < 32 + _overhead ||
        payload.length > 32 + _overhead + maxTextBytes) {
      throw const FormatException('Invalid Private text envelope');
    }
    final id = payload.sublist(0, 32);
    final plain = await _open(payload.sublist(32), sender, 'text', id, 0);
    try {
      return PrivateText(utf8.decode(plain), base64Url.encode(id));
    } finally {
      _wipe(plain);
    }
  }

  /// Streaming ciphertext writer. Metadata and final count are authenticated.
  Stream<Uint8List> sealAttachment(
    Stream<List<int>> source, PrivateSender sender, PrivateFileInfo info,
  ) async* {
    _requireOpen();
    final id = _random(32);
    yield _cat([ascii.encode('MCF1'), id]);
    final meta = Uint8List.fromList(utf8.encode(jsonEncode([info.name, info.mediaType])));
    try {
      if (meta.length > _maxMeta) throw ArgumentError('Private metadata too large');
      final record = await _seal(meta, sender, 'file-meta', id, 0);
      yield _cat([_u32(record.length), record]);
    } finally {
      _wipe(meta);
    }
    var index = 0;
    var total = 0;
    final buf = Uint8List(chunkBytes);
    var used = 0;
    try {
      await for (final part in source) {
        var offset = 0;
        while (offset < part.length) {
          final n = min(chunkBytes - used, part.length - offset);
          total += n;
          if (total > maxFileBytes) throw ArgumentError('Private attachment too large');
          buf.setRange(used, used + n, part, offset);
          used += n;
          offset += n;
          if (used == chunkBytes) {
            final record = await _seal(buf, sender, 'file-chunk', id, ++index);
            yield _cat([_u32(record.length), record]);
            used = 0;
          }
        }
      }
      if (used != 0) {
        final record = await _seal(Uint8List.sublistView(buf, 0, used), sender, 'file-chunk', id, ++index);
        yield _cat([_u32(record.length), record]);
      }
      final end = await _seal(
        _cat([_u32(index), _u32(total ~/ 0x100000000), _u32(total % 0x100000000)]),
        sender, 'file-end', id, index + 1,
      );
      yield _cat([_u32(0), end]);
    } finally {
      _wipe(buf);
    }
  }

  /// Stage must not expose provisional plaintext. Commit only after
  /// authentication of the complete stream including final record and EOF.
  Future<T> openAttachment<T>(
    Stream<List<int>> source, PrivateSender sender, PrivateStage<T> stage,
  ) async {
    final reader = _Reader(source);
    try {
      _requireOpen();
      final header = await reader.exact(36);
      if (ascii.decode(header.sublist(0, 4)) != 'MCF1') {
        throw const FormatException('Unsupported Private attachment');
      }
      final id = header.sublist(4);
      final metaLen = _readU32(await reader.exact(4));
      if (metaLen < _overhead || metaLen > _maxMeta + _overhead) {
        throw const FormatException('Invalid Private metadata record');
      }
      final meta = await _open(await reader.exact(metaLen), sender, 'file-meta', id, 0);
      late final PrivateFileInfo info;
      try {
        final fields = jsonDecode(utf8.decode(meta));
        if (fields is! List || fields.length != 2 || fields[0] is! String || fields[1] is! String) {
          throw const FormatException('Invalid Private file metadata');
        }
        info = PrivateFileInfo(fields[0] as String, fields[1] as String);
      } finally {
        _wipe(meta);
      }
      var index = 0;
      var total = 0;
      var shortChunk = false;
      while (true) {
        final size = _readU32(await reader.exact(4));
        if (size == 0) {
          final end = await _open(await reader.exact(12 + _overhead), sender, 'file-end', id, index + 1);
          try {
            final count = _readU32(end.sublist(0, 4));
            final length = _readU32(end.sublist(4, 8)) * 0x100000000 + _readU32(end.sublist(8));
            if (count != index || length != total || !await reader.eof()) {
              throw const FormatException('Private file completeness check failed');
            }
          } finally {
            _wipe(end);
          }
          _requireOpen();
          return await stage.commit(info, base64Url.encode(id));
        }
        if (shortChunk || size <= _overhead || size > chunkBytes + _overhead) {
          throw const FormatException('Invalid Private chunk size');
        }
        total += size - _overhead;
        if (total > maxFileBytes) throw const FormatException('Private attachment too large');
        final plain = await _open(await reader.exact(size), sender, 'file-chunk', id, ++index);
        try {
          shortChunk = plain.length < chunkBytes;
          await stage.add(plain);
        } finally {
          _wipe(plain);
        }
      }
    } catch (_) {
      await stage.abort();
      rethrow;
    } finally {
      await reader.cancel();
    }
  }
}

final class PrivateText {
  const PrivateText(this.text, this.objectId);
  final String text;
  final String objectId;
}
final class PrivateFileInfo {
  PrivateFileInfo(this.name, this.mediaType) {
    if (!_validLabel(name) || !_validLabel(mediaType) ||
        name == '.' || name == '..' || name.contains('/') || name.contains('\\') ||
        name.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw ArgumentError('Invalid Private filename or media type');
    }
  }
  final String name;
  final String mediaType;
}
abstract interface class PrivateStage<T> {
  /// Copy or consume before returning; the engine wipes these bytes.
  Future<void> add(Uint8List bytes);
  Future<T> commit(PrivateFileInfo info, String objectId);
  Future<void> abort();
}
final class VerifiedPrivateFile {
  VerifiedPrivateFile(this.info, this.objectId, this.bytes);
  final PrivateFileInfo info;
  final String objectId;
  final Uint8List bytes;
  void destroy() => _wipe(bytes);
}
/// Single-use bounded memory stage. Large-file receive requires native
/// encrypted staging and must not silently fall back to plaintext disk.
final class MemoryPrivateStage implements PrivateStage<VerifiedPrivateFile> {
  MemoryPrivateStage({this.maxBytes = 16 * 1024 * 1024}) {
    if (maxBytes < 0 || maxBytes > 64 * 1024 * 1024) throw ArgumentError('Invalid memory limit');
  }
  final int maxBytes;
  final _chunks = <Uint8List>[];
  int _length = 0;
  bool _done = false;
  @override
  Future<void> add(Uint8List bytes) async {
    if (_done || _length + bytes.length > maxBytes) throw StateError('Private staging limit exceeded');
    _chunks.add(Uint8List.fromList(bytes));
    _length += bytes.length;
  }
  @override
  Future<VerifiedPrivateFile> commit(PrivateFileInfo info, String objectId) async {
    if (_done) throw StateError('Private stage already closed');
    final result = VerifiedPrivateFile(info, objectId, _cat(_chunks));
    await abort();
    return result;
  }
  @override
  Future<void> abort() async {
    for (final chunk in _chunks) {
      _wipe(chunk);
    }
    _chunks.clear();
    _done = true;
  }
}

final class _Reader {
  _Reader(Stream<List<int>> stream) : _iterator = StreamIterator(stream);
  final StreamIterator<List<int>> _iterator;
  List<int> _current = const [];
  int _offset = 0;
  Future<bool> _available() async {
    while (_offset == _current.length) {
      if (!await _iterator.moveNext()) return false;
      _current = _iterator.current;
      _offset = 0;
    }
    return true;
  }
  Future<Uint8List> exact(int length) async {
    final result = Uint8List(length);
    var written = 0;
    while (written < length) {
      if (!await _available()) throw const FormatException('Truncated Private attachment');
      final count = min(length - written, _current.length - _offset);
      result.setRange(written, written + count, _current, _offset);
      written += count;
      _offset += count;
    }
    return result;
  }
  Future<bool> eof() async => !await _available();
  Future<void> cancel() => _iterator.cancel();
}
