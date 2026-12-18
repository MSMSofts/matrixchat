// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/security/push_payload_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('FCM data message keeps account and event ID only', () {
    final payload = PushPayloadPolicy.extract({
      'data': {
        'client_name': 'account-a',
        'notification': '{"event_id":"\$event","room_id":"!room:server"}',
      },
    });
    expect(payload?['client_name'], 'account-a');
    expect(payload?['event_id'], r'$event');
    expect(payload?['devices'], isEmpty);
  });

  test('UnifiedPush can pass counts without an event', () {
    final payload = PushPayloadPolicy.extract(
      '{"notification":{"counts":{"unread":0},"devices":[]}}',
    );
    expect(payload?['counts'], {'unread': 0});
  });

  test('reject malformed or incomplete remote messages', () {
    for (final payload in [
      'not JSON',
      {
        'notification': {'event_id': r'$event'},
      },
      {
        'data': {'notification': 'not JSON'},
      },
      {
        'notification': {'counts': '[]'},
      },
      {
        'notification': {'room_id': '!room:server'},
      },
      {
        'client_name': 'account-a',
        'notification': {
          'client_name': 'account-b',
          'event_id': r'$event',
          'room_id': '!room:server',
        },
      },
    ]) {
      expect(PushPayloadPolicy.extract(payload), isNull);
    }
  });
}
