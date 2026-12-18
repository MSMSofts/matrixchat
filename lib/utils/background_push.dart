// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
// Copyright (C) 2020, 2021 Famedly GmbH
// Copyright (C) 2021 Fluffychat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

//<GOOGLE_SERVICES>import 'package:fcm_shared_isolate/fcm_shared_isolate.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/main.dart';
import 'package:fluffychat/security/push_payload_policy.dart';
import 'package:fluffychat/security/push_transport_policy.dart';
import 'package:fluffychat/security/service_endpoint_policy.dart';
import 'package:fluffychat/utils/notification_background_handler.dart';
import 'package:fluffychat/utils/push_helper.dart';
import 'package:fluffychat/widgets/fluffy_chat_app.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:matrixchat_private_matrix/matrixchat_private_matrix.dart';
import 'package:synchronized/synchronized.dart';
import 'package:unifiedpush/unifiedpush.dart';
import 'package:unifiedpush_ui/unifiedpush_ui.dart';

import '../config/app_config.dart';
import '../config/setting_keys.dart';
import '../widgets/matrix.dart';
import 'platform_infos.dart';

class BackgroundPush {
  static BackgroundPush? _instance;
  final FlutterLocalNotificationsPlugin _flutterLocalNotificationsPlugin =
      FlutterLocalNotificationsPlugin();

  List<Client> _clients;

  List<Client> get clients => matrix?.widget.clients ?? _clients;

  MatrixState? matrix;
  String? _fcmToken;

  String? get fcmToken => _fcmToken;
  void Function(String errorMsg, {Uri? link})? onFcmError;
  L10n? l10n;

  Future<void> loadLocale() async {
    final context = matrix?.context;
    // inspired by _lookupL10n in .dart_tool/flutter_gen/gen_l10n/l10n.dart
    l10n ??=
        (context != null && context.mounted ? L10n.of(context) : null) ??
        (await L10n.delegate.load(PlatformDispatcher.instance.locale));
  }

  final pendingTests = <String, Completer<void>>{};
  bool firebaseEnabled = false;
  late final Future<void> _initialization;
  final _registeredFirebase = <String, ({String gateway, String token})>{};
  final _firebaseLock = Lock();

  bool firebaseRegistered(Client client) =>
      client.isLogged() &&
      (_fcmToken?.isNotEmpty ?? false) &&
      _registeredFirebase[client.clientName]?.gateway ==
          AppSettings.pushNotificationsGatewayUrl.value &&
      _registeredFirebase[client.clientName]?.token == _fcmToken;

  //<GOOGLE_SERVICES>final firebase = FcmSharedIsolate();

  DateTime? lastReceivedPush;

  bool upAction = false;

  Future<void> _init() async {
    try {
      mainIsolateReceivePort?.listen((message) async {
        try {
          await notificationTap(
            NotificationResponseJson.fromJsonString(message),
            clients: clients,
            router: FluffyChatApp.router,
            l10n: l10n,
          );
        } catch (e, s) {
          Logs().wtf('Main Notification Tap crashed', e, s);
        }
      });
      if (PlatformInfos.isAndroid) {
        final port = ReceivePort();
        IsolateNameServer.removePortNameMapping('background_tab_port');
        IsolateNameServer.registerPortWithName(
          port.sendPort,
          'background_tab_port',
        );
        port.listen((message) async {
          try {
            await notificationTap(
              NotificationResponseJson.fromJsonString(message),
              clients: clients,
              router: FluffyChatApp.router,
              l10n: l10n,
            );
          } catch (e, s) {
            Logs().wtf('Main Notification Tap crashed', e, s);
          }
        });
      }
      await _flutterLocalNotificationsPlugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('matrixchat_notification'),
          iOS: DarwinInitializationSettings(),
        ),
        onDidReceiveNotificationResponse: (response) => notificationTap(
          response,
          clients: clients,
          router: FluffyChatApp.router,
          l10n: l10n,
        ),
        onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
      );
      Logs().v('Flutter Local Notifications initialized');
      try {
        //<GOOGLE_SERVICES>firebase.setListeners(
        //<GOOGLE_SERVICES>  onMessage: (message) => _onRemotePayload(message),
        //<GOOGLE_SERVICES>  onNewToken: _onNewFirebaseToken,
        //<GOOGLE_SERVICES>);
        //<GOOGLE_SERVICES>firebaseEnabled = true;
      } catch (e) {
        Logs().w('[Push] Firebase listener setup failed (${e.runtimeType}).');
      }
      if (Platform.isAndroid) {
        await UnifiedPush.initialize(
          onNewEndpoint: _newUpEndpoint,
          onRegistrationFailed: (_, i) => _upUnregistered(i),
          onUnregistered: _upUnregistered,
          onMessage: _onUpMessage,
        );
      }
    } catch (e, s) {
      Logs().e('Unable to initialize Flutter local notifications', e, s);
    }
  }

  BackgroundPush._(this._clients) {
    _initialization = _init();
  }

  factory BackgroundPush.clientOnly(List<Client> clients) {
    return _instance ??= BackgroundPush._(clients);
  }

  factory BackgroundPush(
    MatrixState matrix, {
    void Function(String errorMsg, {Uri? link})? onFcmError,
  }) {
    final instance = BackgroundPush.clientOnly(matrix.widget.clients);
    instance.matrix = matrix;
    // ignore: prefer_initializing_formals
    instance.onFcmError = onFcmError;
    return instance;
  }

  /// Register this device without removing another device's pusher.
  Future<void> setupPusher({
    required Client client,
    String? gatewayUrl,
    String? token,
  }) async {
    await _registerPusher(client: client, gatewayUrl: gatewayUrl, token: token);
  }

  Future<bool> _registerPusher({
    required Client client,
    required String? gatewayUrl,
    required String? token,
  }) async {
    if (!client.isLogged() ||
        token == null ||
        token.isEmpty ||
        gatewayUrl == null ||
        !ServiceEndpointPolicy.permitsPushGateway(gatewayUrl)) {
      Logs().w('[Push] Missing login, token or authorized HTTPS gateway.');
      return false;
    }
    if (PlatformInfos.isIOS) {
      //<GOOGLE_SERVICES>await firebase.requestPermission();
    }
    if (PlatformInfos.isAndroid && !isIntegrationTest) {
      _flutterLocalNotificationsPlugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
    }
    final appDisplayName = PlatformInfos.appDisplayName;

    final pushers =
        await (client.getPushers().catchError((e) {
          Logs().w('[Push] Unable to request pushers', e);
          return <Pusher>[];
        })) ??
        [];

    // we need the deviceAppId to remove potential legacy pusher
    var deviceAppId = privateMixedEnabled
        ? AppConfig.pushNotificationsAppId
        : '${AppConfig.pushNotificationsAppId}.${client.deviceID}';
    // appId may only be up to 64 chars as per spec
    if (deviceAppId.length > 64) {
      deviceAppId = deviceAppId.substring(0, 64);
    }
    final thisAppId = deviceAppId;
    final pusherFormat = privateLabEnabled
        ? 'event_id_only'
        : AppSettings.pushNotificationsPusherFormat.value;

    if (pushers.any(
      (currentPusher) =>
          currentPusher.pushkey == token &&
          currentPusher.data.additionalProperties['client_name'] ==
              client.clientName &&
          currentPusher.kind == 'http' &&
          currentPusher.appId == thisAppId &&
          currentPusher.appDisplayName == appDisplayName &&
          currentPusher.deviceDisplayName == PlatformInfos.appDisplayName &&
          currentPusher.lang == 'en' &&
          currentPusher.data.url.toString() == gatewayUrl &&
          currentPusher.data.format == pusherFormat &&
          currentPusher.data.additionalProperties['data_message'] ==
              pusherDataMessageFormat &&
          (!privateMixedEnabled ||
              currentPusher.data.additionalProperties['default_payload']
                      is Map &&
                  (currentPusher.data.additionalProperties['default_payload']
                          as Map)['client_name'] ==
                      client.clientName),
    )) {
      Logs().i('[Push] Pusher already set for ${client.deviceID}');
      return true;
    }

    if (!client.isLogged()) return false;

    // Matrix updates the same app_id/pushkey pair on POST. Do not delete the
    // old registration first: a failed POST must not remove working push.
    Logs().i('Need to set new pusher for ${client.clientName}');
    try {
      await client.postPusher(
        Pusher(
          pushkey: token,
          appId: thisAppId,
          appDisplayName: appDisplayName,
          deviceDisplayName: PlatformInfos.appDisplayName,
          lang: 'en',
          data: PusherData(
            url: Uri.parse(gatewayUrl),
            format: pusherFormat,
            additionalProperties: {
              'client_name': client.clientName,
              if (privateMixedEnabled)
                'default_payload': {'client_name': client.clientName},
              'data_message': pusherDataMessageFormat,
            },
          ),
          kind: 'http',
        ),
        append: true,
      );
      return true;
    } catch (e, s) {
      Logs().e('[Push] Unable to set pushers', e, s);
      return false;
    }
  }

  final pusherDataMessageFormat = Platform.isAndroid;

  static bool _wentToRoomOnStartup = false;

  Future<void> setupPush(BuildContext context) async {
    await _initialization;
    if (!context.mounted) return;
    var hasDistributor = false;
    if (PlatformInfos.isAndroid) {
      try {
        hasDistributor = (await UnifiedPush.getDistributors()).isNotEmpty;
      } catch (e) {
        Logs().w('[Push] Cannot list UnifiedPush distributors', e);
      }
    }
    final selected = PushTransportPolicy.select(
      android: PlatformInfos.isAndroid,
      hasDistributor: hasDistributor,
      hasUnifiedPushEndpoint: AppSettings.unifiedPushEndpoint.value.isNotEmpty,
      unifiedPushRegistered: AppSettings.unifiedPushRegistered.value,
      firebaseEnabled: firebaseEnabled,
    );
    switch (selected) {
      case PushTransport.unifiedPush:
        await retryRegistration();
      case PushTransport.firebase:
        if (AppSettings.unifiedPushEndpoint.value.isNotEmpty &&
            !hasDistributor) {
          await AppSettings.unifiedPushRegistered.setItem(false);
        }
        for (final client in clients) {
          if (client.onLoginStateChanged.value == LoginState.loggedIn &&
              PlatformInfos.isMobile &&
              matrix != null) {
            await setupFirebase(client);
          }
        }
      case PushTransport.chooseDistributor:
        if (context.mounted) {
          await UnifiedPushUi(
            context: context,
            instances: ['default'],
            unifiedPushFunctions: UPFunctions(),
            showNoDistribDialog: false,
            onNoDistribDialogDismissed: () {},
          ).registerAppWithDialog();
        }
      case PushTransport.unavailable:
        await _noFcmWarning();
    }
    openRoomFromNotification();
  }

  void openRoomFromNotification({bool newActivity = false}) {
    if (newActivity) _wentToRoomOnStartup = false;
    // ignore: unawaited_futures
    _flutterLocalNotificationsPlugin.getNotificationAppLaunchDetails().then((
      details,
    ) {
      if (details == null ||
          !details.didNotificationLaunchApp ||
          _wentToRoomOnStartup) {
        return;
      }
      _wentToRoomOnStartup = true;
      final response = details.notificationResponse;
      if (response != null) {
        notificationTap(
          response,
          clients: clients,
          router: FluffyChatApp.router,
          l10n: l10n,
        );
      }
    });
  }

  Future<void> _noFcmWarning() async {
    if (matrix == null) {
      return;
    }
    if (AppSettings.showNoGoogle.value) {
      return;
    }
    await loadLocale();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (PlatformInfos.isAndroid) {
        onFcmError?.call(
          l10n!.noGoogleServicesWarning,
          link: Uri.parse(AppConfig.enablePushTutorial),
        );
        return;
      }
      onFcmError?.call(l10n!.oopsPushError);
    });
  }

  Future<void> setupFirebase(Client client) async {
    await _initialization;
    await _firebaseLock.synchronized(() async {
      _registeredFirebase.remove(client.clientName);
      Logs().v('Setup firebase');
      if (!firebaseEnabled) {
        await _noFcmWarning();
        return;
      }
      // Refresh on each explicit registration attempt. A cached token can
      // become invalid after Play Services or app data changes.
      _fcmToken = null;
      if (PlatformInfos.isIOS) {
        //<GOOGLE_SERVICES>await firebase.requestPermission();
      }
      const max = 5;
      for (var i = 0; i < max; i++) {
        try {
          await Future.delayed(const Duration(seconds: 1));
          //<GOOGLE_SERVICES>_fcmToken = await firebase.getToken();
          if (_fcmToken?.isNotEmpty == true) break;
        } catch (e, s) {
          Logs().w(
            '[Push] cannot get token - try ($i/$max)',
            e,
            e is String ? null : s,
          );
        }
      }
      if (_fcmToken?.isNotEmpty != true) {
        await _noFcmWarning();
        return;
      }
      final gateway = AppSettings.pushNotificationsGatewayUrl.value;
      final token = _fcmToken;
      if (token == null || token.isEmpty) return;
      final registered = await _registerPusher(
        client: client,
        gatewayUrl: gateway,
        token: token,
      );
      if (registered && client.isLogged() && token == _fcmToken) {
        _registeredFirebase[client.clientName] = (
          gateway: gateway,
          token: token,
        );
      }
    });
  }

  // Referenced when the optional Firebase integration is enabled at build time.
  // ignore: unused_element
  void _onNewFirebaseToken(String token) {
    if (token.isEmpty) return;
    unawaited(_registerRefreshedFirebaseToken(token));
  }

  Future<void> _registerRefreshedFirebaseToken(String token) async {
    try {
      await _initialization;
      await _firebaseLock.synchronized(() async {
        if (!firebaseEnabled) return;
        _fcmToken = token;
        _registeredFirebase.clear();
        // A selected UnifiedPush endpoint owns delivery until removed.
        if (AppSettings.unifiedPushEndpoint.value.isNotEmpty &&
            AppSettings.unifiedPushRegistered.value) {
          return;
        }
        final gateway = AppSettings.pushNotificationsGatewayUrl.value;
        for (final client in clients.where((client) => client.isLogged())) {
          final registered = await _registerPusher(
            client: client,
            gatewayUrl: gateway,
            token: token,
          );
          if (registered && token == _fcmToken) {
            _registeredFirebase[client.clientName] = (
              gateway: gateway,
              token: token,
            );
          }
        }
      });
    } catch (e) {
      Logs().w(
        '[Push] FCM token refresh registration failed (${e.runtimeType}).',
      );
    }
  }

  /// Explicit retry after configuring the independently operated gateway.
  Future<void> retryRegistration() async {
    await _initialization;
    final endpoint = AppSettings.unifiedPushEndpoint.value;
    if (PlatformInfos.isAndroid && endpoint.isNotEmpty) {
      var hasDistributor = false;
      try {
        hasDistributor = (await UnifiedPush.getDistributors()).isNotEmpty;
      } catch (e) {
        Logs().w('[Push] Cannot list UnifiedPush distributors', e);
      }
      if (!hasDistributor) {
        await AppSettings.unifiedPushRegistered.setItem(false);
      } else {
        final discovered = AppSettings.unifiedPushGateway.value;
        final gateway = ServiceEndpointPolicy.permitsPushGateway(discovered)
            ? discovered
            : AppSettings.pushNotificationsGatewayUrl.value;
        var ok = clients.any((client) => client.isLogged());
        for (final client in clients.where((client) => client.isLogged())) {
          final registered = await _registerPusher(
            client: client,
            gatewayUrl: gateway,
            token: endpoint,
          );
          ok = ok && registered;
        }
        await AppSettings.unifiedPushRegistered.setItem(ok);
        return;
      }
    }
    for (final client in clients.where((client) => client.isLogged())) {
      await setupFirebase(client);
    }
  }

  Future<void> _newUpEndpoint(PushEndpoint newPushEndpoint, String i) async {
    final newEndpoint = newPushEndpoint.url;
    upAction = true;
    if (newEndpoint.isEmpty) {
      await _upUnregistered(i);
      return;
    }
    if (!ServiceEndpointPolicy.permitsHttps(newEndpoint)) {
      Logs().w('[Push] Rejected insecure distributor endpoint.');
      return;
    }
    await AppSettings.unifiedPushRegistered.setItem(false);
    await AppSettings.unifiedPushEndpoint.setItem(newEndpoint);
    await AppSettings.unifiedPushGateway.setItem('');
    var endpoint = AppSettings.pushNotificationsGatewayUrl.value;
    try {
      final url = Uri.parse(newEndpoint)
          .replace(path: '/_matrix/push/v1/notify', query: '')
          .toString()
          .split('?')
          .first;
      final client = http.Client();
      try {
        final request = http.Request('GET', Uri.parse(url))
          ..followRedirects = false;
        final response = await http.Response.fromStream(
          await client.send(request).timeout(const Duration(seconds: 10)),
        ).timeout(const Duration(seconds: 10));
        if (response.statusCode != 200) {
          throw StateError('Gateway discovery failed');
        }
        final res = json.decode(utf8.decode(response.bodyBytes));
        if (res['gateway'] == 'matrix' ||
            (res['unifiedpush'] is Map &&
                res['unifiedpush']['gateway'] == 'matrix')) {
          if (ServiceEndpointPolicy.permitsPushGateway(url)) {
            endpoint = url;
            await AppSettings.unifiedPushGateway.setItem(url);
          }
        }
      } finally {
        client.close();
      }
    } catch (_) {
      Logs().i('[Push] No self-hosted gateway discovered.');
    }
    if (!ServiceEndpointPolicy.permitsPushGateway(endpoint)) {
      Logs().w('[Push] Configure an independent Matrix push gateway.');
      unawaited(_restoreFirebaseAfterUnifiedPush());
      return;
    }

    final loggedIn = clients.where((client) => client.isLogged()).toList();
    var allRegistered = loggedIn.isNotEmpty;
    for (final client in loggedIn) {
      final registered = await _registerPusher(
        client: client,
        gatewayUrl: endpoint,
        token: newEndpoint,
      );
      allRegistered = allRegistered && registered;
    }
    await AppSettings.unifiedPushEndpoint.setItem(newEndpoint);
    await AppSettings.unifiedPushRegistered.setItem(allRegistered);
    if (!allRegistered) {
      Logs().w('[Push] UnifiedPush endpoint exists; registration incomplete.');
      unawaited(_restoreFirebaseAfterUnifiedPush());
    }
  }

  Future<void> _upUnregistered(String i) async {
    upAction = true;
    Logs().i('[Push] Removing UnifiedPush endpoint...');
    await AppSettings.unifiedPushEndpoint.setItem(
      AppSettings.unifiedPushEndpoint.defaultValue,
    );
    await AppSettings.unifiedPushGateway.setItem('');
    await AppSettings.unifiedPushRegistered.setItem(false);
    // The distributor may disappear while the app is running. Restore the
    // configured FCM transport without waiting for the next app launch.
    unawaited(_restoreFirebaseAfterUnifiedPush());
  }

  Future<void> _restoreFirebaseAfterUnifiedPush() async {
    try {
      await _initialization;
      if (!firebaseEnabled || AppSettings.unifiedPushRegistered.value) {
        return;
      }
      for (final client in clients.where((client) => client.isLogged())) {
        await setupFirebase(client);
      }
    } catch (e) {
      Logs().w('[Push] Firebase fallback failed (${e.runtimeType}).');
    }
  }

  Future<void> _onUpMessage(PushMessage pushMessage, String i) async {
    upAction = true;
    try {
      await _onRemotePayload(utf8.decode(pushMessage.content));
    } on FormatException {
      Logs().w('[Push] Invalid UnifiedPush payload ignored.');
    }
  }

  Future<void> _onRemotePayload(Object? payload) async {
    final data = PushPayloadPolicy.extract(payload);
    if (data == null) {
      Logs().w('[Push] Malformed or incomplete notification ignored.');
      return;
    }
    try {
      await pushHelper(
        PushNotification.fromJson(data),
        clients: clients,
        l10n: l10n,
        activeRoomId: matrix?.activeRoomId,
        flutterLocalNotificationsPlugin: _flutterLocalNotificationsPlugin,
      );
    } catch (e) {
      Logs().w(
        '[Push] Notification could not be processed (${e.runtimeType}).',
      );
    }
  }
}

class UPFunctions extends UnifiedPushFunctions {
  final List<String> features = [
    /*list of features*/
  ];

  @override
  Future<String?> getDistributor() async {
    return await UnifiedPush.getDistributor();
  }

  @override
  Future<List<String>> getDistributors() async {
    return await UnifiedPush.getDistributors(features);
  }

  @override
  Future<void> registerApp(String instance) async {
    await UnifiedPush.register(instance: instance, features: features);
  }

  @override
  Future<void> saveDistributor(String distributor) async {
    await UnifiedPush.saveDistributor(distributor);
  }
}
