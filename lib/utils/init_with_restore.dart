// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';

import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/security/protected_storage.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:matrix/matrix.dart';

class SessionBackup {
  final String? olmAccount;
  final String accessToken;
  final String userId;
  final String homeserver;
  final String? deviceId;
  final String? deviceName;

  const SessionBackup({
    required this.olmAccount,
    required this.accessToken,
    required this.userId,
    required this.homeserver,
    required this.deviceId,
    this.deviceName,
  });

  factory SessionBackup.fromJsonString(String json) =>
      SessionBackup.fromJson(jsonDecode(json));

  factory SessionBackup.fromJson(Map<String, dynamic> json) => SessionBackup(
    olmAccount: json['olm_account'],
    accessToken: json['access_token'],
    userId: json['user_id'],
    homeserver: json['homeserver'],
    deviceId: json['device_id'],
    deviceName: json['device_name'],
  );

  Map<String, dynamic> toJson() => {
    'olm_account': olmAccount,
    'access_token': accessToken,
    'user_id': userId,
    'homeserver': homeserver,
    'device_id': deviceId,
    if (deviceName != null) 'device_name': deviceName,
  };

  String toJsonString() => jsonEncode(toJson());

  @override
  String toString() => 'SessionBackup(redacted)';
}

extension InitWithRestoreExtension on Client {
  static Future<void> deleteSessionBackup(String clientName) async {
    final storage = PlatformInfos.isMobile || PlatformInfos.isLinux
        ? ProtectedStorage.local
        : null;
    await storage?.delete(
      key: '${AppSettings.applicationName.value}_session_backup_$clientName',
    );
  }

  Future<void> initWithRestore({void Function()? onMigration}) async {
    final storageKey =
        '${AppSettings.applicationName.value}_session_backup_$clientName';
    final storage = PlatformInfos.isMobile || PlatformInfos.isLinux
        ? ProtectedStorage.local
        : null;

    // Never attempt implicit token/Olm restoration after an arbitrary
    // initialization error. Preserve the existing database and backup.
    await init(
      onInitStateChanged: (state) {
        if (state == InitState.migratingDatabase) onMigration?.call();
      },
      waitForFirstSync: false,
      waitUntilLoadCompletedLoaded: false,
    );
    final accessToken = this.accessToken;
    final homeserver = this.homeserver?.toString();
    final deviceId = deviceID;
    final userId = userID;
    if (storage == null ||
        !isLogged() ||
        accessToken == null ||
        homeserver == null ||
        deviceId == null ||
        userId == null) {
      return;
    }
    // A backup write failure must not trigger a second initialization.
    // The existing primary session stays available and is never deleted.
    try {
      await storage.write(
        key: storageKey,
        value: SessionBackup(
          olmAccount: encryption?.pickledOlmAccount,
          accessToken: accessToken,
          deviceId: deviceId,
          homeserver: homeserver,
          deviceName: deviceName,
          userId: userId,
        ).toJsonString(),
      );
    } catch (_) {
      Logs().w('MatrixChat: session backup could not be saved.');
    }
  }
}
