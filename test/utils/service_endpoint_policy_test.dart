// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/security/service_endpoint_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('push requires a configured independent HTTPS Matrix gateway', () {
    for (final url in [
      null,
      '',
      'http://example.org/_matrix/push/v1/notify',
      'https://user@example.org/_matrix/push/v1/notify',
      'https://push.fluffychat.im/_matrix/push/v1/notify',
      'https://matrix.gateway.unifiedpush.org/_matrix/push/v1/notify',
      'https://example.org/_matrix/push/v1/notify?token=example',
      'https://example.org/_matrix/push/v1/notify#fragment',
      'https://example.org/other',
    ]) {
      expect(ServiceEndpointPolicy.permitsPushGateway(url), isFalse);
    }
    expect(
      ServiceEndpointPolicy.permitsPushGateway(
        'https://example.org/_matrix/push/v1/notify',
      ),
      isTrue,
    );
  });
}
