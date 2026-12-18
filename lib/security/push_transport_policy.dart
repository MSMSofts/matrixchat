// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

enum PushTransport { unifiedPush, firebase, chooseDistributor, unavailable }

/// A distributor being installed is not evidence that the user registered an
/// endpoint. Preserve an explicitly registered UnifiedPush transport; otherwise
/// use configured Firebase without interrupting startup with a distributor UI.
abstract final class PushTransportPolicy {
  static PushTransport select({
    required bool android,
    required bool hasDistributor,
    required bool hasUnifiedPushEndpoint,
    required bool unifiedPushRegistered,
    required bool firebaseEnabled,
  }) {
    if (android &&
        hasDistributor &&
        hasUnifiedPushEndpoint &&
        (unifiedPushRegistered || !firebaseEnabled)) {
      return PushTransport.unifiedPush;
    }
    if (firebaseEnabled) return PushTransport.firebase;
    if (android && hasDistributor) return PushTransport.chooseDistributor;
    return PushTransport.unavailable;
  }
}
