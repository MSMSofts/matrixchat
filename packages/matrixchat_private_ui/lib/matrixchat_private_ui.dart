// SPDX-FileCopyrightText: 2026 MatrixChat contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:matrix/matrix.dart';
import 'package:matrixchat_private/matrixchat_private.dart';
import 'package:matrixchat_private/native_stage.dart';
import 'package:matrixchat_private_matrix/matrixchat_private_matrix.dart';
import 'package:matrixchat_private_matrix/sqlcipher_store.dart';
import 'package:matrixchat_private_matrix/room_mode.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Native lab only. No ordinary composer, Matrix drafts, link previews,
/// share actions, plaintext timeline cache or automatic plaintext export.
class PrivateLabPage extends StatefulWidget {
  const PrivateLabPage({super.key, required this.room, required this.database});
  final Room room;
  final Database database;
  @override
  State<PrivateLabPage> createState() => _PrivateLabPageState();
}

class _PrivateLabPageState extends State<PrivateLabPage>
    with WidgetsBindingObserver {
  final _key = TextEditingController();
  final _password = TextEditingController();
  final _salt = TextEditingController();
  final _epoch = TextEditingController(text:'v1');
  final _message = TextEditingController();
  final _peerVerificationCode = TextEditingController();
  PrivateMode _mode = PrivateMode.keyAndPassword;
  PrivateKeyVault? _vault;
  PrivateSqlCipherStore? _store;
  PrivateRoomModeStore? _roomMode;
  MatrixPrivateTransport? _transport;
  PrivateGateway? _gateway;
  PrivateDevicePin? _local, _peer;
  String? _pinsRaw, _pinsSlot;
  bool _ready = false, _configured = false, _confirmed = false, _busy = false;
  bool _rotatePanel = false, _showKey = false;
  bool _initializing = false;
  bool _fingerprintConfirmed = false;
  String? _verificationCode;
  XFile? _pendingFile;
  int _generation = 0;
  String _status = 'Initializing local Private workspace...';
  String? _openedText;
  NativeVerifiedFile? _openedFile;
  Timeline? _timeline;
  List<Event> _events = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    if (_initializing || !mounted) return;
    setState(()=>_initializing=true);
    final generation = _generation;
    try {
      if (!privateLabEnabled || kIsWeb || widget.room.client is! PrivateLabClient) {
        throw StateError('Native Private Lab only');
      }
      final c = widget.room.client;
      final userId = c.userID;
      final deviceId = c.deviceID;
      if (userId == null || deviceId == null || !c.isLogged()) {
        throw StateError('Matrix login required');
      }
      final account = jsonEncode([c.clientName,userId,deviceId,c.baseUri.toString()]);
      final localStore = await PrivateSqlCipherStore.initialize(widget.database);
      final v = PrivateKeyVault(store: localStore,accountId:account,roomId:widget.room.id);
      final roomMode = PrivateRoomModeStore(store: localStore, accountId: account, roomId: widget.room.id);
      final slot = 'private-pins-v1.' +
          base64Url.encode(utf8.encode(jsonEncode([account,widget.room.id])));
      final existing = await localStore.read(slot);
      PrivateDevicePin local, peer;
      if (existing != null) {
        final data = jsonDecode(existing) as List;
        PrivateDevicePin parse(Object? row) {
          final r = row as List;
          return PrivateDevicePin(r[0] as String,r[1] as String,r[2] as String,r[3] as String);
        }
        local = parse(data[0]); peer = parse(data[1]);
      } else {
        final members = await widget.room.requestParticipants(
          const [Membership.join,Membership.invite,Membership.knock],true,true,true);
        if (members.length != 2 || members.any((m)=>m.membership != Membership.join)) {
          throw StateError('Exactly two joined users required');
        }
        final peerId = members.singleWhere((m)=>m.id != userId).id;
        await c.userDeviceKeysLoading;
        PrivateDevicePin pin(String id) {
          final list = c.userDeviceKeys[id];
          if (list == null || list.outdated || list.deviceKeys.length != 1) {
            throw StateError('Exactly one verified device per user required');
          }
          final key = list.deviceKeys.values.single;
          final idValue = key.deviceId, curve = key.curve25519Key, ed = key.ed25519Key;
          if (!key.verified || key.blocked || !key.isValid ||
              idValue == null || curve == null || ed == null) {
            throw StateError('Verify both Matrix devices first');
          }
          return PrivateDevicePin(id,idValue,curve,ed);
        }
        local = pin(userId); peer = pin(peerId);
      }
      final transport = MatrixPrivateTransport(room:widget.room,local:local,peer:peer);
      await transport.currentEvidence();
      final descriptor = await v.configuredDescriptor();
      if (descriptor != null && existing == null) throw StateError('Missing local device pins');
      if (!mounted || generation != _generation) { v.dispose(); return; }
      _vault?.dispose();
      _store=localStore; _vault=v; _local=local; _peer=peer;
      _roomMode=roomMode;
      _pinsRaw=existing; _pinsSlot=slot; _transport=transport;
      _gateway=PrivateGateway(vault:v,ledger:PrivateReplayLedger(localStore,account),
        transport:transport,localUserId:local.userId,peerUserId:peer.userId,
        localDeviceId:local.deviceId,peerDeviceId:peer.deviceId);
      setState(() {
        _ready=true; _configured=descriptor!=null;
        if (descriptor!=null) _mode=descriptor.mode;
        _confirmed=existing!=null;
        _status='Locked. Enter your locally shared credentials.';
      });
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(()=>_status='Private unavailable. Check encryption, two verified devices, HTTPS and local storage.');
      }
    } finally { if(mounted)setState(()=>_initializing=false); }
  }

  void _lock() {
    _generation++;
    _vault?.lock();
    _key.clear(); _password.clear(); _message.clear();
    _openedText=null;
    _rotatePanel=false; _showKey=false;
    _pendingFile=null;
    _peerVerificationCode.clear();
    _fingerprintConfirmed=false;
    _verificationCode=null;
    _salt.clear();
    final file=_openedFile;
    _openedFile=null;
    if (file!=null) unawaited(file.dispose().catchError((Object _){ }));
    _timeline?.cancelSubscriptions();
    _timeline=null; _events=[];
    _status='Private locked. No content has been downgraded.';
    if (mounted) setState((){});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Native file picker may trigger inactive. Lock on background/hidden;
    // returning from an external picker requires a fresh unlock if paused.
    if (state==AppLifecycleState.paused || state==AppLifecycleState.hidden ||
        state==AppLifecycleState.detached) _lock();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _generation++;
    _vault?.dispose();
    final file=_openedFile;
    if(file!=null) unawaited(file.dispose().catchError((Object _){ }));
    _timeline?.cancelSubscriptions();
    _key.dispose();_password.dispose();_salt.dispose();_epoch.dispose();_message.dispose();_peerVerificationCode.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(int) operation) async {
    if (_busy || !_ready) return;
    final generation=_generation;
    setState(()=>_busy=true);
    try {
      await operation(generation);
    } catch (_) {
      if (mounted && generation==_generation) {
        setState(()=>_status='Private operation refused or failed. No ordinary send fallback.');
      }
    } finally {
      if(mounted) setState(()=>_busy=false);
    }
  }

  void _check(int generation) {
    if (!mounted || generation!=_generation) throw StateError('Private workspace locked');
  }

  Future<void> _unlock({bool rotate=false}) => _run((generation) async {
    if (!_confirmed) throw StateError('Confirm verified device pins locally');
    final v=_vault!;
    Uint8List? key,password;
    try {
      if(_mode!=PrivateMode.password) key=base64Url.decode(_key.text.trim());
      if(_mode!=PrivateMode.key) password=Uint8List.fromList(utf8.encode(_password.text));
      final newDescriptor=(!_configured || rotate)? PrivateDescriptor(
        roomId:widget.room.id,epoch:_epoch.text.trim(),mode:_mode,
        salt:base64Url.decode(_salt.text.trim())):null;
      _key.clear();_password.clear();
      _showKey=false;
      await _transport!.currentEvidence();
      _check(generation);
      // Persist protection before pins or credentials; never downgrade on a partial activation.
      await _roomMode!.markPrivate();
      _check(generation);
      if(_pinsRaw==null){
        List<String> fields(PrivateDevicePin pin)=>[pin.userId,pin.deviceId,pin.curve25519,pin.ed25519];
        final raw=jsonEncode([fields(_local!),fields(_peer!)]);
        if(!await _store!.compareAndSet(_pinsSlot!,null,raw)) throw StateError('Device pins changed');
        _pinsRaw=raw;
      }
      _check(generation);
      if(rotate){
        await v.rotate(newDescriptor!,key:key,password:password);
      }else if(!_configured){
        await v.activate(newDescriptor!,key:key,password:password);
      }else{
        await v.unlock(key:key,password:password);
      }
      _check(generation);
      final verificationCode=await v.session.verificationCode();
      _check(generation);
      setState((){
        _verificationCode=verificationCode;
        _peerVerificationCode.clear();
        _fingerprintConfirmed=false;
        _configured=true;
        _rotatePanel=false;
        _status='Private active. Standard Matrix encryption is mandatory.';
        _salt.clear();
      });
      await _refreshTimeline(generation);
    } finally {
      if(key!=null) key.fillRange(0,key.length,0);
      if(password!=null) password.fillRange(0,password.length,0);
      if(mounted){_key.clear();_password.clear();}
    }
  });

  Future<void> _refreshTimeline(int generation) async {
    final timeline=await widget.room.getTimeline(limit:100);
    if(!mounted || generation!=_generation || _vault?.unlocked!=true){
      timeline.cancelSubscriptions();
      throw StateError('Private workspace locked');
    }
    _timeline?.cancelSubscriptions();
    _timeline=timeline;
    setState(()=>_events=timeline.events.where((e)=>!e.redacted &&
      (e.type==EventTypes.Encrypted ||
       MatrixPrivateTransport.isPrivateEventContent(e.content))).take(100).toList());
  }

  Future<void> _confirmPeer() => _run((generation) async {
    setState(()=>_fingerprintConfirmed=false);
    try {
      await _gateway!.confirmPeerVerificationCode(_peerVerificationCode.text);
      _check(generation);
      _peerVerificationCode.clear();
      setState(()=>_fingerprintConfirmed=true);
      setState(()=>_status='Private verification code matches. Private actions are enabled.');
    } catch (_) {
      _check(generation);
      setState(()=>_status='Verification codes do not match. Do not send or decrypt. Check the agreed credentials or rotate to a new epoch.');
    }
  });

  Future<void> _send() => _run((generation) async {
    if(!_fingerprintConfirmed)throw StateError('Compare the Private verification code out of band first');
    final text=_message.text;
    if(text.isEmpty)return;
    await _gateway!.sendText(text);
    _check(generation);
    _message.clear();
    setState(()=>_status='Private encrypted text sent.');
    await _refreshTimeline(generation);
  });

  // Picker runs while locked. On mobile the system activity can pause the
  // app. Keep only the selected source handle in memory after returning;
  // never read bytes or send until the user unlocks again explicitly.
  Future<void> _chooseFile() async {
    if(_busy || !_ready || !_fingerprintConfirmed)return;
    _lock();
    setState(()=>_busy=true);
    try {
      final file=await openFile();
      if(!mounted || file==null)return;
      setState((){
        _pendingFile=file;
        _status='File selected. Unlock Private and explicitly send the file.';
      });
    } catch (_) {
      if(mounted)setState(()=>_status='Private file selection failed.');
    } finally { if(mounted)setState(()=>_busy=false); }
  }

  Future<void> _sendFile() => _run((generation) async {
    if(!_fingerprintConfirmed)throw StateError('Compare the Private verification code out of band first');
    final file=_pendingFile;
    if(file==null)return;
    _check(generation);
    if(await file.length()>PrivateGateway.maxMediaBytes-4096) {
      throw StateError('Private media exceeds current lab limit');
    }
    _check(generation);
    await _gateway!.sendAttachment(file.openRead(),PrivateFileInfo(
      file.name,file.mimeType ?? 'application/octet-stream'));
    _check(generation);
    setState((){_pendingFile=null;_status='Private encrypted attachment sent.';});
    await _refreshTimeline(generation);
  });

  Future<void> _openEvent(Event event) => _run((generation) async {
    if(!_fingerprintConfirmed)throw StateError('Compare the Private verification code out of band first');
    final prior=_openedFile;
    _openedFile=null;
    _openedText=null;
    if(prior!=null)await prior.dispose();
    _check(generation);
    final verified=await _transport!.authenticateEvent(event);
    _check(generation);
    if(verified.content.containsKey(PrivateGateway.fileField)){
      final root=await getApplicationCacheDirectory();
      final stage=await NativePrivateStage.create(root);
      if(!mounted || generation!=_generation){await stage.abort();return;}
      final file=await _gateway!.receiveAttachment(
        authenticatedEvidence:verified.evidence,wasMatrixEncrypted:true,
        eventId:verified.eventId,content:verified.content,stage:stage);
      if(!mounted || generation!=_generation){await file.dispose();return;}
      setState(()=>_openedFile=file);
    }else{
      final text=await _gateway!.receiveText(
        authenticatedEvidence:verified.evidence,wasMatrixEncrypted:true,
        eventId:verified.eventId,content:verified.content);
      _check(generation);
      setState(()=>_openedText=text);
    }
  });

  Future<void> _export() => _run((generation) async {
    if(!_fingerprintConfirmed)throw StateError('Private verification is not confirmed');
    final file=_openedFile;
    if(file==null)return;
    // Android export uses an explicit system save dialog with bounded
    // plaintext bytes; neither the app nor the peer initiates this.
    if(Platform.isAndroid){
      final bytes=await file.readForExplicitExport();
      try{
        _check(generation);
        // File is already fully authenticated. Lock before handing the
        // explicitly requested export to the OS; the buffer is wiped later.
        _lock();
        final location=await FilePicker.saveFile(fileName:'private-export.bin',
          bytes:bytes,mimeType:'application/octet-stream');
        if(mounted)setState(()=>_status=location==null?
          'Export cancelled. Private remains locked.':'Explicit export completed. Private remains locked.');
      }finally{bytes.fillRange(0,bytes.length,0);}
      return;
    }
    // iOS export remains disabled until its native picker/temp behavior is tested.
    if(!(Platform.isLinux||Platform.isMacOS||Platform.isWindows)){
      throw StateError('Explicit export not enabled on this platform');
    }
    final location=await getSaveLocation(suggestedName:'private-export.bin');
    if(location==null)return;
    _check(generation);
    await file.exportExclusive(File(location.path));
    _check(generation);
    setState(()=>_status='Explicit plaintext export completed.');
  });

  Widget _secretField(TextEditingController controller,String label) => TextField(
    controller:controller,obscureText:controller!=_key || !_showKey,autocorrect:false,enableSuggestions:false,
    enableIMEPersonalizedLearning:false,decoration:InputDecoration(labelText:label,
      suffixIcon:controller==_key?IconButton(onPressed:()=>setState(()=>_showKey=!_showKey),
        icon:Icon(_showKey?Icons.visibility_off:Icons.visibility)):null),
  );

  @override
  Widget build(BuildContext context) {
    final unlocked=_vault?.unlocked==true;
    return Scaffold(
      appBar:AppBar(title:const Text('MatrixChat Private Lab'),actions:[
        IconButton(onPressed:_lock,icon:const Icon(Icons.lock),tooltip:'Lock now'),
      ]),
      body:SafeArea(child:ListView(padding:const EdgeInsets.all(16),children:[
        const Text('EXPERIMENTAL — use disposable accounts only. No Private secret exchange.'),
        const SizedBox(height:8),
        Text(_status),
        if(!_ready && !_busy && !_initializing) OutlinedButton(onPressed:()=>unawaited(_initialize()),child:const Text('Retry checks')),
        if(_ready && !unlocked)...[
          Text('This device: '+_local!.userId+' / '+_local!.deviceId),
          SelectableText('This device Ed25519: '+_local!.ed25519),
          Text('Peer: '+_peer!.userId+' / '+_peer!.deviceId),
          SelectableText('Peer Ed25519: '+_peer!.ed25519),
          CheckboxListTile(value:_confirmed,onChanged:_pinsRaw!=null?null:(v)=>setState(()=>_confirmed=v??false),
            title:const Text('I verified both Matrix device identities and exchanged the Private credentials outside Matrix.')),
          if(!_configured)...[
            DropdownButton<PrivateMode>(value:_mode,onChanged:_busy?null:(v){if(v!=null)setState(()=>_mode=v);},
              items:PrivateMode.values.map((m)=>DropdownMenuItem(value:m,child:Text(m.name))).toList()),
            TextField(controller:_epoch,decoration:const InputDecoration(labelText:'Key epoch (shared manually)')),
            TextField(controller:_salt,autocorrect:false,enableSuggestions:false,
              decoration:const InputDecoration(labelText:'16-byte salt (base64url, shared manually)')),
            OutlinedButton(onPressed:_busy?null:()=>_salt.text=base64Url.encode(PrivateDescriptor.newSalt()),child:const Text('Generate local salt')),
          ],
          if(_mode!=PrivateMode.password) _secretField(_key,'256-bit key (base64url)'),
          if(!_configured && _mode!=PrivateMode.password)
            OutlinedButton(onPressed:_busy?null:()=>_key.text=base64Url.encode(PrivateDescriptor.newKey()),child:const Text('Generate local key (not shared by app)')),
          if(_mode!=PrivateMode.key) _secretField(_password,'Shared password'),
          if(_pendingFile!=null) const Text('A source file is selected; it will not be read before unlock.'),
          FilledButton(onPressed:_busy?null:()=>unawaited(_unlock()),child:Text(_configured?'Unlock':'Activate Private')),
          const Text('Private credentials are not remembered. Compare the local verification code with the peer out of band before any Private action; a mismatch blocks sending and decryption.'),
        ],
        if(unlocked)...[
          if(_verificationCode!=null)...[
            const Text('Private verification code (local only; never send it in Matrix):'),
            Text(_verificationCode!,style:Theme.of(context).textTheme.titleLarge),
            TextField(controller:_peerVerificationCode,autocorrect:false,enableSuggestions:false,
              textCapitalization:TextCapitalization.characters,maxLength:27,
              decoration:const InputDecoration(labelText:'Peer verification code (enter out-of-band code)')),
            FilledButton(onPressed:_busy?null:()=>unawaited(_confirmPeer()),
              child:const Text('Verify peer code locally')),
          ],
          TextField(controller:_message,autocorrect:false,enableSuggestions:false,
            enableIMEPersonalizedLearning:false,maxLines:4,
            decoration:const InputDecoration(labelText:'Private text (not saved as draft)')),
          FilledButton(onPressed:_busy||!_fingerprintConfirmed?null:()=>unawaited(_send()),child:const Text('Send Private text')),
          OutlinedButton(onPressed:_busy||!_fingerprintConfirmed?null:()=>unawaited(_chooseFile()),child:const Text('Choose Private file (locks session)')),
          if(_pendingFile!=null)...[
            const Text('A source file is selected.'),
            FilledButton(onPressed:_busy||!_fingerprintConfirmed?null:()=>unawaited(_sendFile()),child:const Text('Send selected Private file (16 MiB limit)')),
            OutlinedButton(onPressed:_busy?null:()=>setState(()=>_pendingFile=null),child:const Text('Forget selected file')),
          ],
          OutlinedButton(onPressed:_busy?null:()=>unawaited(_run(_refreshTimeline)),child:const Text('Refresh encrypted events')),
          if(_openedText!=null) Text(_openedText!),
          if(_openedFile!=null)...[
            Text('Verified file: '+_openedFile!.info.name+' ('+_openedFile!.length.toString()+' bytes)'),
            if(!kIsWeb && (Platform.isAndroid||Platform.isLinux||Platform.isMacOS||Platform.isWindows))
              OutlinedButton(onPressed:_busy||!_fingerprintConfirmed?null:()=>unawaited(_export()),child:const Text('Export decrypted file explicitly')),
          ],
          OutlinedButton(onPressed:_busy?null:()=>setState((){
            _rotatePanel=!_rotatePanel; _key.clear(); _password.clear();
            _showKey=false; _salt.clear(); _epoch.clear();
          }),child:const Text('Rotate shared key manually')),
          if(_rotatePanel)...[
            const Text('Use this if the verification codes do not match or when rotating deliberately. Agree on the new epoch, salt and credentials outside Matrix. Previous epoch will no longer be readable in this lab.'),
            TextField(controller:_epoch,decoration:const InputDecoration(labelText:'New epoch')),
            TextField(controller:_salt,decoration:const InputDecoration(labelText:'New shared salt (base64url)')),
            OutlinedButton(onPressed:()=>_salt.text=base64Url.encode(PrivateDescriptor.newSalt()),child:const Text('Generate new local salt')),
            if(_mode!=PrivateMode.password) _secretField(_key,'New shared key'),
            if(_mode!=PrivateMode.password) OutlinedButton(onPressed:()=>_key.text=base64Url.encode(PrivateDescriptor.newKey()),child:const Text('Generate new local key')),
            if(_mode!=PrivateMode.key) _secretField(_password,'New shared password'),
            FilledButton(onPressed:_busy?null:()=>unawaited(_unlock(rotate:true)),child:const Text('Replace local key epoch')),
          ],
          const Divider(),
          ..._events.map((event)=>ListTile(
            leading:const Icon(Icons.lock_outline),
            title:Text(event.senderId),
            subtitle:Text(event.originServerTs.toLocal().toString()),
            onTap:_busy||!_fingerprintConfirmed?null:()=>unawaited(_openEvent(event)),
          )),
        ],
        if(_busy||_initializing)const LinearProgressIndicator(),
      ])),
    );
  }
}
