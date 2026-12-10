// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

abstract final class PushAccountPolicy {
  /// Missing account metadata is usable only when the local account is
  /// unambiguous. Never create an account from an untrusted push payload.
  static String? resolve(String? requested, Iterable<String> knownAccounts) {
    final known = knownAccounts.where((name) => name.isNotEmpty).toSet();
    if (requested != null) {
      return known.contains(requested) ? requested : null;
    }
    return known.length == 1 ? known.single : null;
  }
}
