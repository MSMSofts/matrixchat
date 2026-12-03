// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

abstract final class ServiceEndpointPolicy {
  static bool permitsHttps(String? value) {
    final uri = Uri.tryParse(value ?? '');
    return uri != null &&
        uri.scheme == 'https' &&
        uri.hasAuthority &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment;
  }

  static bool permitsPushGateway(String? value) {
    if (!permitsHttps(value)) return false;
    final uri = Uri.parse(value!);
    final host = uri.host.toLowerCase();
    return host != 'push.fluffychat.im' &&
        host != 'matrix.gateway.unifiedpush.org' &&
        !uri.hasQuery &&
        uri.path == '/_matrix/push/v1/notify';
  }
}
