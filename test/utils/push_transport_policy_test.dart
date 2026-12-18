// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/security/push_transport_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an installed distributor does not suppress working Firebase', () {
    expect(
      PushTransportPolicy.select(
        android: true,
        hasDistributor: true,
        hasUnifiedPushEndpoint: false,
        unifiedPushRegistered: false,
        firebaseEnabled: true,
      ),
      PushTransport.firebase,
    );
  });

  test('a chosen distributor takes precedence when its endpoint exists', () {
    expect(
      PushTransportPolicy.select(
        android: true,
        hasDistributor: true,
        hasUnifiedPushEndpoint: true,
        unifiedPushRegistered: true,
        firebaseEnabled: true,
      ),
      PushTransport.unifiedPush,
    );
  });

  test('missing distributor falls back to Firebase; otherwise prompts', () {
    expect(
      PushTransportPolicy.select(
        android: true,
        hasDistributor: false,
        hasUnifiedPushEndpoint: true,
        unifiedPushRegistered: true,
        firebaseEnabled: true,
      ),
      PushTransport.firebase,
    );
    expect(
      PushTransportPolicy.select(
        android: true,
        hasDistributor: true,
        hasUnifiedPushEndpoint: false,
        unifiedPushRegistered: false,
        firebaseEnabled: false,
      ),
      PushTransport.chooseDistributor,
    );
    expect(
      PushTransportPolicy.select(
        android: true,
        hasDistributor: false,
        hasUnifiedPushEndpoint: false,
        unifiedPushRegistered: false,
        firebaseEnabled: false,
      ),
      PushTransport.unavailable,
    );
  });

  test('failed distributor registration uses available Firebase', () {
    expect(
      PushTransportPolicy.select(
        android: true,
        hasDistributor: true,
        hasUnifiedPushEndpoint: true,
        unifiedPushRegistered: false,
        firebaseEnabled: true,
      ),
      PushTransport.firebase,
    );
  });
}
