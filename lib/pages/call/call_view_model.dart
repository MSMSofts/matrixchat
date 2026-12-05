// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:fluffychat/config/setting_keys.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/security/room_crypto_policy.dart';
import 'package:fluffychat/security/rtc_security.dart';
import 'package:fluffychat/utils/call_kit_params.dart';
import 'package:fluffychat/utils/error_reporter.dart';
import 'package:fluffychat/utils/matrix_live_kit_calls/call_keys_event_content.dart';
import 'package:fluffychat/utils/matrix_live_kit_calls/matrix_live_kit_call.dart';
import 'package:fluffychat/utils/matrix_live_kit_calls/matrix_live_kit_call_member.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/position_from_build_context.dart';
import 'package:fluffychat/widgets/future_loading_dialog.dart';
import 'package:fluffychat/widgets/matrix.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:just_audio/just_audio.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';
import 'package:matrixchat_private_matrix/matrixchat_private_matrix.dart';
import 'package:synchronized/synchronized.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

class CallViewModelState {
  lk.Room? room;
  lk.LocalVideoTrack? localVideoTrack;
  bool startWithAudio = true;
  bool isLoading = false;
  Object? error;
  String? focusedTrack;
}

class CallViewModel extends ValueNotifier<CallViewModelState> {
  final Room room;
  Timeline? timeline;
  final AudioPlayer _audioPlayer = AudioPlayer();
  DateTime? startTime;
  StreamSubscription? _onCallEncryptionKeysSub, _onCallMembersChanged;
  Timer? _resendCallMemberState, _rotateCallKeyTimer;
  final _callKeyLock = Lock();
  bool waitForOtherSide = false;
  String? callKitId;

  Set<String> _lastSharedParticipants = {};
  DateTime? _keyCreatedAt;
  Uint8List? _lastKey;

  lk.BaseKeyProvider? _keyProvider;
  void Function()? _releaseOrdinaryRoom;
  bool _disposed = false;
  bool _closing = false;
  late final Future<void> _initTask;
  Future<void>? _connectTask;
  Future<void>? _cleanupTask;

  CallViewModel({required this.room}) : super(CallViewModelState()) {
    _initTask = _init().catchError((Object error, StackTrace stack) {
      Logs().w('Call initialization failed.');
      if (!_closing && !_disposed) {
        value.error = StateError('Unable to initialize a secure call.');
        notifyListeners();
      }
    });
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  void setFocusedTrack(String trackId) {
    Logs().d('Set focus on', trackId);
    if (value.focusedTrack == trackId) {
      value.focusedTrack = null;
    } else {
      value.focusedTrack = trackId;
    }
    notifyListeners();
  }

  Future<void> _onCallEncryptionKeys(CallKeysEvent event) async {
    if (_closing || _disposed) return;
    try {
      final callKeys = event.callKeysContent;
      final keyProvider = _keyProvider;
      if (keyProvider == null) return;
      final knownCallId = room.ownMatrixRtcMembership?.callId;
      if (callKeys.roomId != room.id ||
          callKeys.session.application != 'm.call' ||
          callKeys.session.scope != 'm.room' ||
          (knownCallId != null && callKeys.session.callId != knownCallId)) {
        return;
      }

      final deviceId = callKeys.member.claimedDeviceId;
      final device =
          room.client.userDeviceKeys[event.sender]?.deviceKeys[deviceId];
      if (device == null ||
          !device.isValid ||
          device.blocked ||
          !RtcSecurity.matchesOlmSender(
            encryptedContent: event.encryptedContent,
            deviceCurveKey: device.curve25519Key,
          ) ||
          (AppSettings.requireVerifiedIdentities.value && !device.verified)) {
        return;
      }
      final active = room.getActiveMatrixRtcMembers().any(
        (member) =>
            member.senderId == event.sender &&
            member.deviceId == deviceId &&
            member.membershipId == callKeys.member.id &&
            member.callId == callKeys.session.callId,
      );
      if (!active) return;

      final key = RtcSecurity.decodeCallKey(
        callKeys.keys.key,
        callKeys.keys.index,
      );
      if (key == null) return;
      await keyProvider.setRawKey(
        key,
        participantId: '${event.sender}:$deviceId',
        keyIndex: callKeys.keys.index,
      );
    } catch (_) {
      Logs().w('Rejected invalid RTC key event.');
    }
  }

  Future<void> _createKeyAndShare({bool forceRotate = false}) =>
      _callKeyLock.synchronized(() async {
        if (_closing || _disposed) return;
        await _shareCallKey(forceRotate: forceRotate);
      });

  Future<void> _shareCallKey({required bool forceRotate}) async {
    final liveKitRoom = value.room;
    if (liveKitRoom == null) return;

    final ownMemberId = '${room.client.userID}:${room.client.deviceID}';

    final currentParticipants = <String>{
      for (final member in room.getActiveMatrixRtcMembers())
        if (member.senderId != null &&
            member.deviceId != null &&
            member.membershipId != null)
          '${member.senderId}:${member.deviceId}',
    }..remove(ownMemberId);

    if (!forceRotate &&
        setEquals(currentParticipants, _lastSharedParticipants) &&
        currentParticipants.isNotEmpty) {
      Logs().d(
        'Participant list has not changed. No need to share keys again!',
      );
      return;
    }

    var index = liveKitRoom.roomOptions.encryption!.keyProvider.getLatestIndex(
      ownMemberId,
    );

    final keyCreatedAt = _keyCreatedAt;
    final canJustForwardToNewUsers =
        !forceRotate &&
        keyCreatedAt != null &&
        DateTime.now().difference(keyCreatedAt).inSeconds < 15 &&
        _lastSharedParticipants.difference(currentParticipants).isEmpty;

    late final Uint8List key;
    if (_lastKey == null || !canJustForwardToNewUsers) {
      // Key generation
      final rng = Random.secure();
      key = Uint8List(16);
      key.setAll(0, Iterable.generate(key.length, (i) => rng.nextInt(256)));
      if (_lastKey != null) index = (index + 1) % 256;

      await liveKitRoom.roomOptions.encryption!.keyProvider.setRawKey(
        key,
        keyIndex: index,
        participantId: ownMemberId,
      );
      _keyCreatedAt = DateTime.now();
      final oldKey = _lastKey;
      _lastKey = key;
      if (oldKey != null) oldKey.fillRange(0, oldKey.length, 0);
      if (_lastKey != null) {
        await liveKitRoom.e2eeManager?.setKeyIndex(
          index,
          participantIdentity: ownMemberId,
        );
      }
    } else {
      key = _lastKey!;
    }

    final forwardParticipants = canJustForwardToNewUsers
        ? currentParticipants.difference(_lastSharedParticipants)
        : currentParticipants;
    final deviceKeys = <DeviceKeys>[];
    for (final membershipId in forwardParticipants) {
      final membershipParts = membershipId.split(':');
      final deviceId = membershipParts.removeLast();
      final userId = membershipParts.join(':');
      final keys = room.client.userDeviceKeys[userId]?.deviceKeys[deviceId];
      if (keys == null ||
          !keys.isValid ||
          !keys.encryptToDevice ||
          (AppSettings.requireVerifiedIdentities.value && !keys.verified)) {
        Logs().w('No trusted device keys available for RTC participant.');
        continue;
      }
      deviceKeys.add(keys);
    }

    await room.shareMatrixRtcCallKey(
      key: key,
      index: index,
      memberId: ownMemberId,
      deviceKeys: deviceKeys,
    );
    _lastSharedParticipants = currentParticipants;
  }

  Future<void> _init() async {
    if (privateLabEnabled) {
      final client = room.client;
      try {
        if (client is! PrivateLabClient) {
          throw StateError('Private policy unavailable');
        }
        final release = await client.reserveOrdinaryRoom(room.id);
        if (_disposed || _closing) {
          release();
          return;
        }
        _releaseOrdinaryRoom = release;
      } catch (_) {
        if (!_disposed) {
          value.error = StateError(
            'Ordinary calls are disabled in Private rooms.',
          );
          notifyListeners();
        }
        return;
      }
    }
    _onCallEncryptionKeysSub = room.client.onCallEncryptionKeys.listen(
      _onCallEncryptionKeys,
    );

    await WakelockPlus.enable();
    if (_closing || _disposed) return;
    await lk.LiveKitClient.initialize();
    if (_closing || _disposed) return;

    // kHKDF matches the key derivation used by element-web's LiveKit JS SDK
    final keyProviderOptions = rtc.KeyProviderOptions(
      sharedKey: false,
      ratchetSalt: Uint8List.fromList('LKFrameEncryptionKey'.codeUnits),
      ratchetWindowSize: 0,
      discardFrameWhenCryptorNotReady: true,
      keyDerivationAlgorithm: rtc.KeyDerivationAlgorithm.kHKDF,
      keyRingSize: 255,
    );
    final nativeKeyProvider = await rtc.frameCryptorFactory
        .createDefaultKeyProvider(keyProviderOptions);
    final baseKeyProvider = _keyProvider = lk.BaseKeyProvider(
      nativeKeyProvider,
      keyProviderOptions,
    );

    final liveKitRoom = value.room = lk.Room(
      roomOptions: lk.RoomOptions(
        adaptiveStream: true,
        dynacast: true,
        defaultAudioCaptureOptions: lk.AudioCaptureOptions(
          echoCancellation: true,
          noiseSuppression: true,
          autoGainControl: true,
          highPassFilter: true,
        ),
        defaultScreenShareCaptureOptions: lk.ScreenShareCaptureOptions(
          useiOSBroadcastExtension: PlatformInfos.isIOS,
        ),
        defaultAudioOutputOptions: lk.AudioOutputOptions(
          speakerOn: PlatformInfos.isMobile,
        ),
        encryption: lk.E2EEOptions(keyProvider: baseKeyProvider),
      ),
    );

    liveKitRoom.events.on<lk.ParticipantConnectedEvent>((event) async {
      if (event.participant.identity ==
          liveKitRoom.localParticipant?.identity) {
        return;
      }
      if (waitForOtherSide) {
        waitForOtherSide = false;
        await _audioPlayer.stop();
        final callKitId = this.callKitId;
        if (callKitId != null) {
          await FlutterCallkitIncoming.setCallConnected(callKitId);
        }
      }
      _playJoinSound();
    });

    liveKitRoom.events.on<lk.ParticipantDisconnectedEvent>(_playLeaveSound);

    liveKitRoom.events.on<lk.TrackE2EEStateEvent>((event) {
      if (event.state == .kOk || event.state == .kNew) {
        Logs().i(
          'E2EE event from ${event.participant} (${event.publication})',
          event.state,
        );
        return;
      }
      if (event.state == .kMissingKey) {
        Logs().d('Waiting for call key...', event);
        return;
      }
      Logs().e('LiveKit E2EE Error', event);
    });

    liveKitRoom.addListener(notifyListeners);
    if (_closing || _disposed) return;

    if (room.isDirectChat && room.hasActiveMatrixRtcCall) {
      await connect();
    } else {
      value.localVideoTrack = await lk.LocalVideoTrack.createCameraTrack();
      if (_closing || _disposed) return;
      if (room.getActiveMatrixRtcMembers().firstOrNull?.callIntent == .voice) {
        value.localVideoTrack?.mute();
      }
      value.localVideoTrack?.addListener(notifyListeners);
      notifyListeners();
    }
  }

  Future<void> togglePreviewCamera() async {
    final track = value.localVideoTrack;
    if (track == null) return;
    if (!track.muted) {
      await track.mute();
      return;
    }
    track.removeListener(notifyListeners);
    await track.stop();
    value.localVideoTrack = await lk.LocalVideoTrack.createCameraTrack();
    value.localVideoTrack?.addListener(notifyListeners);

    notifyListeners();
  }

  void togglePreviewMic() {
    value.startWithAudio = !value.startWithAudio;
    notifyListeners();
  }

  bool participantRaisedHand(String matrixId) {
    final timeline = this.timeline;
    if (timeline == null) return false;
    return room.participantRaisedHandInMatrixRtcCall(matrixId, timeline);
  }

  Future<void> _onNewTimelineEvent(int i) async {
    final event = timeline?.events[i];
    if (event == null) return;
    switch (event.type) {
      case 'io.element.call.reaction':
        Logs().d(
          'Call reactions are not yet handled',
          event.content.tryGet<String>('emoji'),
        );
        // TODO: handle reaction
        break;
      case EventTypes.Reaction:
        final reactedEvent = await timeline!.getEventById(
          event.relationshipEventId!,
        );
        if (reactedEvent != null &&
            reactedEvent.type == MatrixRtcCallMember.eventType &&
            event.senderId == reactedEvent.senderId &&
            event.content
                    .tryGetMap<String, Object?>('m.relates_to')
                    ?.tryGet<String>('key') ==
                '🖐️') {
          Logs().d('User raised hand!');
          _playRaiseHandSound();
          notifyListeners();
        }
        break;
      case EventTypes.Redaction:
        notifyListeners();
        break;
    }
  }

  Future<void> connect() {
    if (_disposed ||
        _closing ||
        (privateLabEnabled && _releaseOrdinaryRoom == null)) {
      return Future<void>.value();
    }
    return _connectTask ??= _connect().whenComplete(() {
      _connectTask = null;
    });
  }

  Future<void> _connect() async {
    try {
      value.isLoading = true;
      notifyListeners();
      if ((AppSettings.requireEncryptedRooms.value ||
              AppSettings.requireVerifiedIdentities.value) &&
          !RoomCryptoPolicy.canEncryptRoom(room)) {
        throw StateError('Strict mode requires an encrypted call room.');
      }
      final playWaitingSound =
          !room.hasActiveMatrixRtcCall && room.isDirectChat;

      final intent =
          room.getActiveMatrixRtcMembers().firstOrNull?.callIntent ??
          (value.localVideoTrack?.muted == false ? .video : .voice);
      if (PlatformInfos.isMobile) {
        await lk.AudioManager.instance.setSpeakerOutputPreferred(
          intent == .video,
        );
      }

      if (_closing || _disposed) return;
      timeline = await room.getTimeline(onInsert: _onNewTimelineEvent);
      if (_closing || _disposed) return;
      final credentials = await room.joinMatrixRtcCall(intent: intent);
      if (_closing || _disposed) return;
      _onCallMembersChanged = room.client.onSync.stream
          .where(
            (syncUpdate) => [
              ...?syncUpdate.rooms?.join?[room.id]?.timeline?.events,
              ...?syncUpdate.rooms?.join?[room.id]?.state,
            ].any((event) => event.type == MatrixRtcCallMember.eventType),
          )
          .listen((_) {
            notifyListeners();
            _createKeyAndShare().catchError((Object _) {
              Logs().w('RTC key update failed.');
            });
          });
      await _createKeyAndShare();
      if (_closing || _disposed) return;

      final startWithVideo =
          !(value.localVideoTrack?.muted ?? intent == .voice);
      final startWithAudio = value.startWithAudio;
      await value.localVideoTrack?.stop();
      await value.localVideoTrack?.dispose();
      value.localVideoTrack = null;
      await value.room!.connect(
        credentials.url,
        credentials.jwt,
        fastConnectOptions: lk.FastConnectOptions(
          microphone: lk.TrackOption(
            track: startWithAudio ? await lk.LocalAudioTrack.create() : null,
          ),
          camera: lk.TrackOption(
            track: startWithVideo
                ? await lk.LocalVideoTrack.createCameraTrack()
                : null,
          ),
        ),
      );

      if (_closing || _disposed) return;
      _rotateCallKeyTimer?.cancel();
      _rotateCallKeyTimer = Timer.periodic(const Duration(minutes: 10), (_) {
        _createKeyAndShare(forceRotate: true).catchError((Object _) {
          Logs().w('RTC key rotation failed.');
        });
      });
      _resendCallMemberState?.cancel();
      _resendCallMemberState = Timer.periodic(const Duration(hours: 1), (_) {
        if (_closing || _disposed) return;
        final ownMembership = room.ownMatrixRtcMembership;
        if (ownMembership == null) {
          _resendCallMemberState?.cancel();
          return;
        }
        room.setMatrixRtcMembershipState(
          ownMembership.fociPreferred,
          intent: intent,
        );
      });
      startTime = DateTime.now();

      if (PlatformInfos.isMobile) {
        final activeCalls = await FlutterCallkitIncoming.activeCalls();
        callKitId = activeCalls
            .firstWhereOrNull(
              (call) =>
                  call.extra?['roomId'] == room.id &&
                  call.extra?['clientName'] == room.client.clientName,
            )
            ?.id;
        if (callKitId == null) {
          final params = await buildFluffyChatCallKitParams(
            room,
            intent: intent,
          );
          await FlutterCallkitIncoming.startCall(params);
          callKitId = params.id;
        }
      }
      if (playWaitingSound) {
        waitForOtherSide = true;
        _playWaitingSound();
      } else {
        final callKitId = this.callKitId;
        if (callKitId != null) {
          await FlutterCallkitIncoming.setCallConnected(callKitId);
        }
        _playJoinSound();
      }

      notifyListeners();
    } catch (_) {
      Logs().e('Secure call connection failed.');
      final error = StateError('Unable to establish a secure call.');
      value.error = error;
      ErrorReporter(null, 'Unable to connect').onErrorCallback(error);
    } finally {
      value.isLoading = false;
      notifyListeners();
    }
  }

  Future<void> _finishCall() {
    _closing = true;
    return _cleanupTask ??= _cleanupCall();
  }

  Future<void> _cleanupCall() async {
    // No Private activation until in-flight initialization and connection
    // have actually stopped and native media resources have been released.
    await _initTask;
    await _connectTask;
    _rotateCallKeyTimer?.cancel();
    _resendCallMemberState?.cancel();
    await _onCallEncryptionKeysSub?.cancel();
    await _onCallMembersChanged?.cancel();
    await _callKeyLock.synchronized(() async {});
    timeline?.cancelSubscriptions();
    final lastKey = _lastKey;
    if (lastKey != null) lastKey.fillRange(0, lastKey.length, 0);
    _lastKey = null;

    final localVideoTrack = value.localVideoTrack;
    value.localVideoTrack = null;
    if (localVideoTrack != null) {
      localVideoTrack.removeListener(notifyListeners);
      await localVideoTrack.stop();
      await localVideoTrack.dispose();
    }
    final liveKitRoom = value.room;
    if (liveKitRoom != null) {
      liveKitRoom.removeListener(notifyListeners);
      if (liveKitRoom.connectionState != lk.ConnectionState.disconnected) {
        await liveKitRoom.disconnect();
      }
      await liveKitRoom.dispose();
      value.room = null;
    }
    if (room.ownMatrixRtcMembership != null) {
      await room.leaveMatrixRtcCall();
    }
    final callKitId = this.callKitId;
    if (callKitId != null) {
      await FlutterCallkitIncoming.endCall(callKitId);
    }
    await _audioPlayer.dispose();
    await WakelockPlus.disable();
    // If any cleanup step throws, retain the reservation (fail closed).
    _releaseOrdinaryRoom?.call();
    _releaseOrdinaryRoom = null;
  }

  Future<void> close(BuildContext context) async {
    await showFutureLoadingDialog(context: context, future: _finishCall);
    if (context.mounted) {
      Matrix.of(context).activeCallRoomId.value = null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(
      _finishCall().catchError((Object error, StackTrace stack) {
        Logs().w('Call cleanup could not be confirmed.');
      }),
    );
    super.dispose();
  }

  Future<void> _playSoundIndex(
    AudioSource audioSource, {
    LoopMode loopMode = .off,
  }) async {
    if (_closing || _disposed) return;
    if (_audioPlayer.playing) await _audioPlayer.stop();
    await _audioPlayer.setAudioSource(audioSource);
    if (_audioPlayer.loopMode != loopMode) {
      await _audioPlayer.setLoopMode(loopMode);
    }
    try {
      await _audioPlayer.play();
    } catch (e) {
      Logs().w('Unable to start audio player. Try again...', e);
      await Future.delayed(const Duration(milliseconds: 300));
      await _audioPlayer.play();
    }
  }

  final _joinSource = AudioSource.asset('assets/sounds/call_join.mp3');
  final _leaveSource = AudioSource.asset('assets/sounds/call_leave.mp3');
  final _raiseHandSource = AudioSource.asset(
    'assets/sounds/call_attention.mp3',
  );
  final _waitSource = AudioSource.asset('assets/sounds/call_wait.mp3');

  Future<void> _playJoinSound() => _playSoundIndex(_joinSource);

  Future<void> _playLeaveSound([_]) => _playSoundIndex(_leaveSource);

  Future<void> _playRaiseHandSound() => _playSoundIndex(_raiseHandSource);

  Future<void> _playWaitingSound() =>
      _playSoundIndex(_waitSource, loopMode: .all);

  Future<lk.MediaDevice?> _selectMediaDevice(
    BuildContext context,
    List<lk.MediaDevice> devices,
    String? activeDeviceId,
  ) async {
    if (!context.mounted) return null;
    return await showMenu<lk.MediaDevice>(
      context: context,
      position: context.position,
      items: devices.isEmpty
          ? [
              PopupMenuItem(
                enabled: false,
                child: Text(L10n.of(context).noDevicesFound),
              ),
            ]
          : devices
                .map(
                  (device) => PopupMenuItem(
                    value: device,
                    child: Row(
                      mainAxisSize: .min,
                      spacing: 12,
                      children: [
                        Icon(
                          device.deviceId == activeDeviceId
                              ? Icons.check_circle_outlined
                              : Icons.circle_outlined,
                        ),
                        Expanded(
                          child: Text(
                            device.label,
                            maxLines: 1,
                            overflow: .ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
                .toList(),
    );
  }

  Future<void> selectCamera(BuildContext context) async {
    final devices = await lk.Hardware.instance.videoInputs();
    if (!context.mounted) return;
    final source = await _selectMediaDevice(
      context,
      devices,
      value.room?.selectedVideoInputDeviceId,
    );
    if (source == null) return;
    await value.room?.setVideoInputDevice(source);
  }

  Future<void> selectMicrophone(BuildContext context) async {
    final devices = await lk.Hardware.instance.audioInputs();
    if (!context.mounted) return;
    final source = await _selectMediaDevice(
      context,
      devices,
      value.room?.selectedAudioInputDeviceId,
    );
    if (source == null) return;
    await value.room?.setAudioInputDevice(source);
  }

  Future<void> selectSpeaker(BuildContext context) async {
    final devices = await lk.Hardware.instance.audioOutputs();
    if (!context.mounted) return;
    if (devices.isEmpty && PlatformInfos.isMobile) {
      final preferSpeaker = lk.AudioManager.instance.isSpeakerOutputPreferred;
      final toggle = await showMenu<bool>(
        context: context,
        position: context.position,
        items: [
          PopupMenuItem(
            value: true,
            child: Row(
              mainAxisSize: .min,
              spacing: 12,
              children: [
                Icon(
                  preferSpeaker
                      ? Icons.check_circle_outlined
                      : Icons.circle_outlined,
                ),
                Expanded(
                  child: Text(
                    L10n.of(context).preferSpeaker,
                    maxLines: 1,
                    overflow: .ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ],
      );
      if (toggle == null) return;
      await lk.AudioManager.instance.setSpeakerOutputPreferred(!preferSpeaker);
      return;
    }
    final source = await _selectMediaDevice(
      context,
      devices,
      value.room?.selectedAudioOutputDeviceId,
    );
    if (source == null) return;
    await value.room?.setAudioOutputDevice(source);
  }
}
