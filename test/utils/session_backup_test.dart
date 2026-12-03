// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/utils/init_with_restore.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('session backup serialization is explicit and logs are redacted', () {
    const backup = SessionBackup(
      olmAccount: 'test-olm-value',
      accessToken: 'test-token-value',
      userId: '@test:example.org',
      homeserver: 'https://example.org',
      deviceId: 'TEST',
    );
    expect(backup.toString(), 'SessionBackup(redacted)');
    final restored = SessionBackup.fromJsonString(backup.toJsonString());
    expect(restored.accessToken, backup.accessToken);
    expect(restored.olmAccount, backup.olmAccount);
    expect(restored.userId, backup.userId);
  });
}
