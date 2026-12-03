// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
part of '../matrixchat_private.dart';

/// Contract: durable, local-only, authenticated storage with atomic CAS.
/// Missing/corrupt storage is an error unless explicitly initializing.
/// Production adapter must use OS-protected keys and encrypted transactions.
abstract interface class PrivateLocalStore {
  Future<String?> read(String slot);
  Future<bool> compareAndSet(String slot, String? expected, String value);
}

/// Per-account/room local binding. Removing the in-memory secret never
/// removes the persistent private-room marker. No automatic downgrade.
final class PrivateKeyVault {
  PrivateKeyVault({
    required this.store,
    required this.accountId,
    required this.roomId,
  }) {
    if (!_validLabel(accountId) || !_validLabel(roomId)) {
      throw ArgumentError('Invalid local vault scope');
    }
  }

  final PrivateLocalStore store;
  final String accountId;
  final String roomId;
  PrivateSession? _session;
  bool _busy = false;
  int _generation = 0;
  bool _disposed = false;
  String get _slot => 'private-v1.' +
      base64Url.encode(utf8.encode(jsonEncode([accountId, roomId])));
  bool get unlocked => _session != null && !_disposed;

  PrivateSession get session {
    if (!unlocked) throw StateError('Private vault locked');
    return _session!;
  }

  void lock() {
    _generation++;
    _session?.close();
    _session = null;
  }

  void dispose() {
    lock();
    _disposed = true;
  }

  Future<bool> isConfigured() async => (await store.read(_slot)) != null;

  Future<void> activate(
    PrivateDescriptor descriptor, {
    Uint8List? key,
    Uint8List? password,
    bool rememberDerivedKey = false,
  }) => _install(descriptor, key, password, rememberDerivedKey, false);

  /// Explicit rotation only. Previous epoch is not silently retained.
  Future<void> rotate(
    PrivateDescriptor descriptor, {
    Uint8List? key,
    Uint8List? password,
    bool rememberDerivedKey = false,
  }) => _install(descriptor, key, password, rememberDerivedKey, true);

  Future<void> _install(
    PrivateDescriptor d, Uint8List? key, Uint8List? password,
    bool remember, bool rotate,
  ) async {
    if (_disposed || _busy) throw StateError('Private vault unavailable');
    if (d.roomId != roomId) throw ArgumentError('Wrong Private room');
    if (rotate && !unlocked) throw StateError('Unlock current Private key before rotation');
    lock();
    _busy = true;
    final generation = _generation;
    PrivateSession? next;
    try {
      final current = await store.read(_slot);
      if ((current != null) != rotate) {
        throw StateError('Private binding already exists or is missing');
      }
      final previous = current == null ? null : _parse(current);
      if (previous != null && previous['epoch'] == d.epoch) {
        throw StateError('Rotation requires a new epoch');
      }
      next = await PrivateSession.unlock(d, key: key, password: password);
      final checkId = _random(32);
      final check = await next._seal(
        Uint8List.fromList(utf8.encode('MCP1 local unlock check')),
        PrivateSender(accountId, 'local-vault'), 'vault-check', checkId, 0,
      );
      final root = remember
          ? Uint8List.fromList(await next._root.extractBytes()) : null;
      late final String value;
      try {
        value = jsonEncode({
          'v': 1, 'account': accountId, 'room': roomId,
          'epoch': d.epoch, 'mode': d.mode.name,
          'salt': base64Url.encode(d._salt),
          'check': base64Url.encode(_cat([checkId,check])),
          if (root != null) 'root': base64Url.encode(root),
        });
      } finally {
        if (root != null) _wipe(root);
      }
      if (_disposed || generation != _generation) {
        throw StateError('Private vault locked during setup');
      }
      if (!await store.compareAndSet(_slot, current, value)) {
        throw StateError('Private binding changed concurrently');
      }
      if (_disposed || generation != _generation) {
        throw StateError('Private vault locked during setup');
      }
      _session = next;
      next = null;
    } finally {
      next?.close();
      _busy = false;
    }
  }

  Map<String, dynamic> _parse(String value) {
    final decoded = jsonDecode(value);
    if (decoded is! Map<String, dynamic> ||
        decoded['v'] != 1 || decoded['account'] != accountId ||
        decoded['room'] != roomId || decoded['epoch'] is! String ||
        decoded['mode'] is! String || decoded['salt'] is! String ||
        decoded['check'] is! String ||
        (decoded.containsKey('root') && decoded['root'] is! String)) {
      throw StateError('Invalid local Private binding');
    }
    return decoded;
  }

  /// Public local descriptor only; never returns saved root or password.
  Future<PrivateDescriptor?> configuredDescriptor() async {
    final raw = await store.read(_slot);
    if (raw == null) return null;
    final row = _parse(raw);
    return PrivateDescriptor(
      roomId: roomId, epoch: row['epoch'] as String,
      mode: PrivateMode.values.byName(row['mode'] as String),
      salt: base64Url.decode(row['salt'] as String),
    );
  }

  /// A remembered root may only be opened by an explicit local unlock
  /// action. Production UI must require local device authentication first.
  Future<void> unlock({
    Uint8List? key,
    Uint8List? password,
    bool useRememberedKey = false,
  }) async {
    if (_disposed || _busy) throw StateError('Private vault unavailable');
    if (useRememberedKey && (key != null || password != null)) {
      throw ArgumentError('Choose exactly one unlock path');
    }
    lock();
    _busy = true;
    final generation = _generation;
    PrivateSession? next;
    try {
      final raw = await store.read(_slot);
      if (raw == null) throw StateError('Private binding missing');
      final row = _parse(raw);
      final d = PrivateDescriptor(
        roomId: roomId, epoch: row['epoch'] as String,
        mode: PrivateMode.values.byName(row['mode'] as String),
        salt: base64Url.decode(row['salt'] as String),
      );
      if (useRememberedKey) {
        final saved = row['root'];
        if (saved is! String) throw StateError('No remembered Private key');
        final bytes = base64Url.decode(saved);
        try {
          if (bytes.length != 32) throw StateError('Invalid remembered key');
          next = PrivateSession._(d, SecretKeyData(
            Uint8List.fromList(bytes), overwriteWhenDestroyed: true,
          ));
        } finally {
          _wipe(bytes);
        }
      } else {
        next = await PrivateSession.unlock(d, key: key, password: password);
      }
      // Local authentication only: never send this record, hash or a
      // password-verification request over the network. The encrypted
      // check can permit offline guessing if local storage is compromised.
      final check = base64Url.decode(row['check'] as String);
      if (check.length != 32 + 68 + utf8.encode('MCP1 local unlock check').length) {
        throw StateError('Invalid local unlock record');
      }
      final plain = await next._open(check.sublist(32),
        PrivateSender(accountId,'local-vault'),'vault-check',check.sublist(0,32),0);
      try {
        if (utf8.decode(plain) != 'MCP1 local unlock check') {
          throw StateError('Private credential authentication failed');
        }
      } finally { _wipe(plain); }
      if (_disposed || generation != _generation || await store.read(_slot) != raw ||
          _disposed || generation != _generation) {
        throw StateError('Private vault changed during unlock');
      }
      _session = next;
      next = null;
    } finally {
      next?.close();
      _busy = false;
    }
  }
}

/// One authenticated object may be attached to exactly one Matrix event.
/// Storage errors must propagate; never fall back to a volatile ledger.
final class PrivateReplayLedger {
  PrivateReplayLedger(this.store, this.accountId) {
    if (!_validLabel(accountId)) throw ArgumentError('Invalid account');
  }
  final PrivateLocalStore store;
  final String accountId;

  Future<void> claim({
    required PrivateDescriptor descriptor,
    required PrivateSender sender,
    required String objectId,
    required String eventId,
  }) async {
    final bytes = base64Url.decode(objectId);
    if (bytes.length != 32 || base64Url.encode(bytes) != objectId ||
        !_validLabel(eventId) || !eventId.startsWith(r'$')) {
      throw ArgumentError('Invalid authenticated replay context');
    }
    final key = 'private-replay-v1.' + base64Url.encode(utf8.encode(jsonEncode([
      accountId, descriptor.roomId, descriptor.epoch,
      sender.userId, sender.deviceId, objectId,
    ])));
    final current = await store.read(key);
    if (current == eventId) return;
    if (current != null) throw StateError('Private replay rejected');
    if (await store.compareAndSet(key, null, eventId)) return;
    if (await store.read(key) != eventId) throw StateError('Private replay rejected');
  }
}
