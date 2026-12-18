// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

/// Accepts Matrix gateway payloads from FCM and UnifiedPush. A push is a hint:
/// event contents are fetched from the homeserver after account validation.
abstract final class PushPayloadPolicy {
  static Map<String, dynamic>? extract(Object? raw) {
    var value = raw;
    String? account;
    for (var depth = 0; depth < 4; depth++) {
      if (value is String) {
        if (value.length > 16384) return null;
        try {
          value = jsonDecode(value);
        } on FormatException {
          return null;
        }
      }
      if (value is! Map || value.keys.any((key) => key is! String)) {
        return null;
      }
      final data = Map<String, dynamic>.from(value);
      final candidate = data['client_name'];
      if (candidate != null &&
          (candidate is! String ||
              candidate.isEmpty ||
              candidate.length > 256 ||
              (account != null && candidate != account))) {
        return null;
      }
      if (candidate is String) {
        account ??= candidate;
      }
      if (data.containsKey('data') && data['data'] != null) {
        value = data['data'];
        continue;
      }
      if (data.containsKey('notification') && data['notification'] != null) {
        value = data['notification'];
        continue;
      }
      final eventId = data['event_id'];
      final roomId = data['room_id'];
      if (eventId != null &&
          (eventId is! String ||
              !eventId.startsWith(r'$') ||
              eventId.length > 512 ||
              roomId is! String ||
              roomId.isEmpty ||
              roomId.length > 512)) {
        return null;
      }
      if (roomId != null && (roomId is! String || roomId.length > 512)) {
        return null;
      }
      if (eventId == null && data['counts'] == null) return null;
      if (data['counts'] is String) {
        try {
          data['counts'] = jsonDecode(data['counts'] as String);
        } on FormatException {
          return null;
        }
      }
      if (data['counts'] != null && data['counts'] is! Map) return null;
      if (data['devices'] is String) {
        try {
          data['devices'] = jsonDecode(data['devices'] as String);
        } on FormatException {
          return null;
        }
      }
      if (data['devices'] != null && data['devices'] is! List) return null;
      data['devices'] ??= <Object>[];
      if (account != null && data['client_name'] == null) {
        data['client_name'] = account;
      }
      return data;
    }
    return null;
  }
}
