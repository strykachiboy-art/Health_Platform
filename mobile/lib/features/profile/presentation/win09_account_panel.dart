import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' as platform show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../core/networking/api_exception.dart';
import '../../auth/data/authenticated_sign_out_coordinator.dart';
import '../../auth/data/google_desktop_oauth.dart';
import '../../auth/data/models/auth_token_response.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';
import '../../chat/presentation/communication_panels.dart';
import '../data/win09_account_remote.dart';

/// Only mounted in the authenticated account workspace. No persisted secrets,
/// no automatic repeat of uncertain writes, and no unprotected image preview.
class Win09AccountPanel extends StatefulWidget {
  const Win09AccountPanel({super.key, required this.remote, required this.actor,
      this.signOut});
  final Win09AccountRemote remote;
  final AuthTokenResponse actor;
  final AuthenticatedSignOutCoordinator? signOut;
  @override
  State<Win09AccountPanel> createState() => _Win09AccountPanelState();
}

class _Win09AccountPanelState extends State<Win09AccountPanel>
    with WidgetsBindingObserver {
  final _clinic = TextEditingController();
  final _patient = TextEditingController();
  final _token = TextEditingController();
  final _password = TextEditingController();
  Uint8List? _avatar;
  ({bool configured, bool hasImage, bool legacyImage, String? revision})? _avatarStatus;
  ({String state, bool googleLinked, int? patientId})? _enrollment;
  String? _challenge;
  String? _notice;
  Timer? _expiry;
  bool _busy = false;
  bool _uncertain = false;
  bool _approvalUncertain = false;
  bool _verifyIdentity = false;
  int _generation = 0;
  bool get _patientActor => widget.actor.role.trim().toLowerCase() == 'patient';
  bool get _admin => widget.actor.role.trim().toLowerCase() == 'admin' &&
      widget.actor.clinicContextId != null;
  bool get _allowed => widget.remote.guard.canAccessProtectedRoutes;
  bool get _canAct => _allowed && !_busy && !_uncertain;
  static const _googleClientId = String.fromEnvironment('GOOGLE_WINDOWS_CLIENT_ID');
  bool get _googleReady => !platform.kIsWeb && platform.defaultTargetPlatform == platform.TargetPlatform.windows &&
      _googleClientId.isNotEmpty && widget.signOut != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.remote.guard.addListener(_changed);
    unawaited(_refresh());
  }

  @override
  void didUpdateWidget(covariant Win09AccountPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.remote.guard, widget.remote.guard) ||
        oldWidget.actor.accessToken != widget.actor.accessToken ||
        oldWidget.actor.refreshToken != widget.actor.refreshToken ||
        oldWidget.actor.userId != widget.actor.userId ||
        oldWidget.actor.clinicContextId != widget.actor.clinicContextId) {
      oldWidget.remote.guard.removeListener(_changed);
      widget.remote.guard.addListener(_changed);
      _clear();
      unawaited(_refresh());
    }
  }

  void _wipeAvatar() {
    final old = _avatar;
    _avatar = null;
    if (old != null) {
      unawaited(MemoryImage(old).evict());
      old.fillRange(0,old.length,0);
    }
  }

  void _clear() {
    _generation++;
    _expiry?.cancel();
    _expiry = null;
    _challenge = null;
    _token.clear();
    _password.clear();
    _patient.clear();
    _clinic.clear();
    _wipeAvatar();
    _avatarStatus = null;
    _enrollment = null;
    _verifyIdentity = false;
    _busy = false;
    _uncertain = false;
    _approvalUncertain = false;
    _notice = null;
  }

  void _changed() {
    if (mounted) setState(_clear);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted && (state == AppLifecycleState.paused || state == AppLifecycleState.detached)) {
      setState(_clear);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.remote.guard.removeListener(_changed);
    _clear();
    _clinic.dispose();
    _patient.dispose();
    _token.dispose();
    _password.dispose();
    super.dispose();
  }

  bool _current(int generation) => mounted && _allowed && generation == _generation;
  String _reason(Object error) => error is ApiException
      ? switch (error.statusCode) {
          401 => 'Session expired. Sign in again.',
          403 || 404 => 'Access denied or this feature is not enabled by the server.',
          409 => 'Account or image state changed. Review before continuing.',
          429 => 'Rate limit reached. Try again later.',
          400 || 422 => 'The server rejected the request or file validation.',
          _ => 'Request not confirmed (HTTP ${error.statusCode ?? "unknown"}).',
        }
      : 'The operation could not be verified. Review the connection and account.';

  Future<void> _refresh() async {
    if (!_allowed || _busy) return;
    final generation = ++_generation;
    setState(() { _busy = true; _notice = null; _wipeAvatar(); _avatarStatus = null; _enrollment = null; });
    try {
      if (_patientActor) {
        final enrollment = await widget.remote.enrollment();
        if (!_current(generation)) return;
        setState(() => _enrollment = enrollment);
      }
    } on Object catch (error) {
      if (_current(generation)) setState(() => _notice = _reason(error));
    }
    try {
      final status = await widget.remote.avatarRevisionStatus();
      if (!_current(generation)) return;
      setState(() => _avatarStatus = status);
      if (status.configured && status.hasImage && await ChatFScreenProtection.verified() && _current(generation)) {
        final raw = await widget.remote.avatar();
        var sameRevision = false;
        try {
          final confirmed = await widget.remote.avatarRevisionStatus();
          sameRevision = confirmed == status;
        } on Object {
          raw.fillRange(0, raw.length, 0);
          rethrow;
        }
        final protected = await ChatFScreenProtection.verified();
        if (!_current(generation) || !protected || !sameRevision) {
          raw.fillRange(0,raw.length,0);
          if (_current(generation) && !sameRevision) {
            setState(() { _avatarStatus = null; _notice = 'Photo changed during readback. Refresh status.'; });
          }
          return;
        }
        setState(() => _avatar = raw);
      }
      // Refresh is a readback, not an automatic retry of a write.
      if (_current(generation) && !_approvalUncertain) setState(() => _uncertain = false);
    } on Object catch (error) {
      if (_current(generation)) setState(() => _notice = _reason(error));
    } finally {
      if (_current(generation)) setState(() => _busy = false);
    }
  }

  Future<void> _avatarWrite({required bool remove}) async {
    if (!_canAct || _avatarStatus?.configured != true || _avatarStatus?.legacyImage == true) return;
    final generation = _generation;
    final priorRevision = _avatarStatus?.revision;
    setState(() { _busy = true; _notice = null; });
    Uint8List? bytes;
    bool submitted = false;
    try {
      if (!await ChatFScreenProtection.verified() || !mounted || !_current(generation)) {
        throw StateError('Protected preview unavailable.');
      }
      if (remove) {
        final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('Remove your profile photo?'),
          content: const Text('Your account will display its default avatar.'),
          actions: [TextButton(onPressed: ()=>Navigator.pop(ctx,false),child:const Text('Cancel')),
            FilledButton(onPressed: ()=>Navigator.pop(ctx,true),child:const Text('Remove'))],
        ));
        if (!_current(generation) || confirmed != true) return;
        submitted = true;
        await widget.remote.deleteAvatar();
      } else {
        final file = await FilePicker.pickFile(type:FileType.custom,allowedExtensions:['jpg','jpeg','png']);
        if (file == null || !_current(generation)) return;
        final length = await file.length();
        if (!_current(generation)) return;
        if (length == null || length <= 0 || length > Win09AccountRemote.maxImage) {
          throw const FormatException('Photo too large.');
        }
        final name = file.name.toLowerCase();
        final mime = name.endsWith('.png') ? 'image/png' :
            (name.endsWith('.jpg') || name.endsWith('.jpeg') ? 'image/jpeg' : null);
        if (mime == null) throw const FormatException('Image type unavailable.');
        bytes = await file.readAsBytes();
        if (!_current(generation) || !await ChatFScreenProtection.verified() || !_current(generation)) return;
        submitted = true;
        await widget.remote.putAvatar(bytes,mime);
      }
      if (!_current(generation)) return;
      final readback = await widget.remote.avatarRevisionStatus();
      if (!_current(generation)) { return; }
      if (!readback.configured || readback.legacyImage ||
          (remove ? readback.hasImage || readback.revision != null
              : !readback.hasImage || readback.revision == null || readback.revision == priorRevision)) {
        throw StateError('Photo revision change not verified.');
      }
      setState(() => _busy = false);
      await _refresh();
    } on Object catch (error) {
      if (_current(generation)) {
        setState(() {
          _uncertain = submitted;
          _notice = submitted ? '${_reason(error)} Refresh status before another change.' : _reason(error);
        });
      }
    } finally {
      if (bytes != null) bytes.fillRange(0,bytes.length,0);
      if (_current(generation)) setState(() => _busy = false);
    }
  }

  Future<void> _newChallenge() async {
    if (!_canAct || _enrollment?.state != 'enrollment_required') return;
    final cid = int.tryParse(_clinic.text.trim());
    if (cid == null || cid <= 0) { setState(()=>_notice='Enter the clinic ID supplied by your clinic.'); return; }
    final generation = _generation;
    setState(() { _busy=true; _notice=null; _challenge=null; });
    _expiry?.cancel();
    try {
      final value = await widget.remote.challenge(cid);
      if (!_current(generation)) return;
      setState(()=>_challenge=value);
      _expiry=Timer(const Duration(seconds:290),(){
        if (_current(generation)) setState(()=>_challenge=null);
      });
    } on Object catch (error) {
      if (_current(generation)) setState(()=>_notice=_reason(error));
    } finally {
      if (_current(generation)) setState(()=>_busy=false);
    }
  }

  Future<void> _approve() async {
    if (!_canAct || !_admin || !_verifyIdentity) return;
    final id = int.tryParse(_patient.text.trim());
    final token = _token.text.trim();
    if (id == null || id <= 0 || token.isEmpty) { setState(()=>_notice='Enter the verified patient ID and enrollment token.'); return; }
    final generation = _generation;
    setState((){_busy=true;_notice=null;});
    try {
      final confirmed = await showDialog<bool>(context:context,builder:(ctx)=>AlertDialog(
        title:const Text('Approve patient account link?'),
        content:Text('Clinical Patient ID $id in clinic ${widget.actor.clinicContextId}. Confirm that you verified the patient in person and selected the correct unlinked clinical record.'),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Cancel')),
          FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Approve link'))],
      ));
      if (!_current(generation) || confirmed != true) return;
      await widget.remote.approve(id,token);
      if (_current(generation)) setState(()=>_notice='Account linked. Ask the patient to sign in again.');
    } on Object catch(error) {
      if (_current(generation)) {
        setState((){
          _uncertain=true;
          _approvalUncertain=true;
          _notice='${_reason(error)} Verify the patient record before any further approval.';
        });
      }
    } finally {
      if (_current(generation)) setState((){_token.clear();_verifyIdentity=false;_busy=false;});
    }
  }

  Future<void> _linkGoogle() async {
    if (!_canAct || !_googleReady || _enrollment?.googleLinked != false) return;
    final password = _password.text;
    _password.clear();
    if (password.isEmpty) { setState(()=>_notice='Enter your existing account password.'); return; }
    final generation = _generation;
    bool submitted = false;
    setState((){_busy=true;_notice=null;});
    try {
      final identity = await acquireDesktopGoogleIdentity(clientId:_googleClientId);
      if (!_current(generation) || identity == null) return;
      submitted = true;
      await widget.remote.linkGoogle(password,identity,widget.actor);
      // The backend rotates the token version. Never continue using the old pair.
      if (_current(generation)) await widget.signOut!.signOut();
    } on Object catch(error) {
      final definitive = error is ApiException && const {400,403,404,409,422,429}.contains(error.statusCode);
      if (submitted && !definitive && _current(generation)) {
        // On an uncertain write, sign out instead of silently continuing with
        // potentially revoked credentials or replaying the OAuth code.
        try { await widget.signOut!.signOut(); }
        on Object { widget.remote.guard.invalidate(); }
      } else if (_current(generation)) {
        setState(()=>_notice=_reason(error));
      }
    } finally {
      if (_current(generation)) setState(()=>_busy=false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_allowed) return const SizedBox.shrink();
    final status = _avatarStatus;
    final enrollment = _enrollment;
    return Padding(
      padding:const EdgeInsets.symmetric(vertical:12),
      child:CommunicationPanel(child:Column(
        crossAxisAlignment:CrossAxisAlignment.start,mainAxisSize:MainAxisSize.min,
        children:[
          Row(children:[
            CircleAvatar(radius:32,child:_avatar==null?const Icon(Icons.person_outline,size:32):
              ClipOval(child:Image.memory(_avatar!,width:64,height:64,fit:BoxFit.cover,
                errorBuilder:(_,_,_)=>const Icon(Icons.person_outline)))),
            const SizedBox(width:12),
            Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
              Text('Private profile photo',style:Theme.of(context).textTheme.titleMedium),
              const Text('JPEG or PNG · up to 5 MB · protected private storage'),
            ])),
            IconButton(tooltip:'Refresh account and photo',onPressed:_busy?null:_refresh,icon:const Icon(Icons.refresh)),
          ]),
          if(status?.legacyImage==true) const Text('An older profile photo exists. Ask the clinic to review it before replacing it.'),
          if(status?.configured!=true) const Text('Private photo service is not yet verified.'),
          if(status?.hasImage==true && _avatar==null) const Text('Photo is available; protected display has not been verified.'),
          const SizedBox(height:8),
          Wrap(spacing:8,runSpacing:8,children:[
            OutlinedButton.icon(key:const ValueKey('win09-avatar-upload'),onPressed:_canAct&&status?.configured==true&&status?.legacyImage==false?()=>_avatarWrite(remove:false):null,icon:const Icon(Icons.add_a_photo_outlined),label:Text(status?.hasImage==true?'Replace photo':'Upload photo')),
            TextButton(onPressed:_canAct&&status?.configured==true&&status?.hasImage==true?()=>_avatarWrite(remove:true):null,child:const Text('Remove photo')),
          ]),
          if(_patientActor)...[
            const Divider(),
            Text('Patient account',style:Theme.of(context).textTheme.titleMedium),
            Text(switch(enrollment?.state){
              'linked'=>'Linked clinical Patient ID: ${enrollment!.patientId}',
              'enrollment_required'=>'Your account is not linked to a clinical patient record yet.',
              'clinic_access_required'=>'Clinical access needs clinic review. Do not create a duplicate account.',
              _=>'Patient enrollment could not be verified.',
            }),
            if(enrollment?.state=='enrollment_required')...[
              TextField(controller:_clinic,enabled:_canAct,keyboardType:TextInputType.number,
                decoration:const InputDecoration(labelText:'Clinic ID supplied by the clinic')),
              FilledButton(onPressed:_canAct?_newChallenge:null,child:const Text('Generate enrollment token')),
              if(_challenge!=null)...[
                const Text('Show this short-lived token only to your verified clinic administrator in person. Do not send it to support or chat.'),
                SelectableText(_challenge!),
                TextButton(onPressed:()=>setState(()=>_challenge=null),child:const Text('Hide token')),
              ],
              if(widget.signOut!=null) TextButton(onPressed:_busy?null:()async{await widget.signOut!.signOut();},child:const Text('Sign in again after clinic approval')),
            ],
            if(enrollment?.googleLinked==true) const Text('Google identity linked.'),
            if(enrollment?.googleLinked==false)...[
              const Text('Already have a password account? Link Google to that account instead of creating another patient account.'),
              if(_googleReady)...[
                TextField(controller:_password,enabled:_canAct,obscureText:true,autocorrect:false,enableSuggestions:false,
                  decoration:const InputDecoration(labelText:'Current password')),
                OutlinedButton.icon(key:const ValueKey('win09-link-google'),onPressed:_canAct?_linkGoogle:null,icon:const Icon(Icons.link),label:const Text('Link Google account')),
              ]else const Text('Google linking requires the configured Windows sign-in build.'),
            ],
          ],
          if(_admin)...[
            const Divider(),
            Text('Patient enrollment approval',style:Theme.of(context).textTheme.titleMedium),
            Text('Clinic ${widget.actor.clinicContextId} · requires organization administrator authority'),
            TextButton(onPressed:_busy?null:()=>context.push<void>('/patients'),child:const Text('Review patient directory')),
            TextField(controller:_patient,enabled:_canAct,keyboardType:TextInputType.number,decoration:const InputDecoration(labelText:'Clinical Patient ID (not User ID)')),
            TextField(controller:_token,enabled:_canAct,obscureText:true,autocorrect:false,enableSuggestions:false,decoration:const InputDecoration(labelText:'Patient-presented enrollment token')),
            CheckboxListTile(value:_verifyIdentity,onChanged:_canAct?(value)=>setState(()=>_verifyIdentity=value==true):null,
              title:const Text('I verified identity in person and reviewed the correct unlinked patient record.')),
            FilledButton(key:const ValueKey('win09-approve-patient'),onPressed:_canAct&&_verifyIdentity?_approve:null,child:const Text('Review and approve link')),
          ],
          if(_approvalUncertain) const Text('Approval outcome requires review. Confirm the patient record before reopening this workspace.'),
          if(_busy) const LinearProgressIndicator(),
          if(_notice!=null) Text(_notice!,key:const ValueKey('win09-account-status')),
        ],
      )),
    );
  }
}
