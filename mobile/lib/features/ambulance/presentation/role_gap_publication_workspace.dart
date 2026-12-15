import 'dart:async';
import 'package:flutter/material.dart';
import '../../chat/data/chat_f_scoped_client.dart';
import '../../chat/data/clinic_chat_read_remote_data_source.dart';
import '../../chat/presentation/chat_f_screen_protection.dart';
import '../../clinical_timeline/data/timeline_source.dart';
import '../data/role_gap_clinical_source.dart';
import '../data/role_gap_operations_source.dart' show opInt,opMap,opRows,opText,invalidOperation;

class AmbulancePublication {
  AmbulancePublication(this.trip,this.version,this.hash,this.records,this.medications);
  final int trip,version;
  final String hash;
  final List<ClinicalRecord> records,medications;
  factory AmbulancePublication.parse(Map<String,dynamic> d,{required int clinic,required int patient,required int publication,required int version}) {
    if(d['clinic_id']!=clinic||d['patient_id']!=patient||d['publication_id']!=publication||d['record_version']!=version||d['signature_verified']!=true||d['signature_type']!='authenticated_server_attestation') return invalidOperation();
    final trip=opInt(d['trip_id']),hash=opText(d['content_sha256']);
    if(!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)||!RegExp(r'^[a-f0-9]{64}$').hasMatch(opText(d['release_sha256']))) return invalidOperation();
    opText(d['signature_key_id']);final doc=opMap(d['document']);
    if(doc['schema']!='ambulance-epcr-v1'||doc['clinic_id']!=clinic||doc['patient_id']!=patient||doc['trip_id']!=trip||doc['signed_revision']!=version) return invalidOperation();
    final signed=opInt(doc['signed_record_id']),medRevision=opInt(doc['medication_revision'],min:0);
    List<ClinicalRecord> rows(String key,String kind,int limit) {
      var last=0;final ids=<int>{};final result=<ClinicalRecord>[];
      for(final v in opRows(doc[key],600)) {
        final row=ClinicalRecord(opMap(v),clinic:clinic,trip:trip,patient:patient,kind:kind);
        if(row.revision<=last||row.revision>limit||!ids.add(row.id)) return invalidOperation();last=row.revision;result.add(row);
      }
      return List.unmodifiable(result);
    }
    final records=rows('records','epcr',version),medications=rows('medication_records','medication',medRevision);
    if(records.isEmpty||records.last.id!=signed||records.last.revision!=version||!const {'sign','amend'}.contains(records.last.action)) return invalidOperation();
    return AmbulancePublication(trip,version,hash,records,medications);
  }
}
class RoleGapPublicationWorkspace extends StatefulWidget {
  const RoleGapPublicationWorkspace({super.key,required this.session,required this.event});
  final TimelineSession session;
  final TimelineEvent event;
  @override
  State<RoleGapPublicationWorkspace> createState()=>_RoleGapPublicationWorkspaceState();
}
class _RoleGapPublicationWorkspaceState extends State<RoleGapPublicationWorkspace> with WidgetsBindingObserver {
  late final ChatFScopedClient _client;
  AmbulancePublication? _data;
  bool _busy=false,_closed=false;
  Timer? _timer;
  String _notice='Verifying current publication';
  bool get _current=>mounted&&!_closed&&widget.session.current&&_client.current;
  @override
  void initState() {
    super.initState();final s=widget.session.source;_client=ChatFScopedClient(ClinicChatReadRemoteDataSource(apiClient:s.apiClient,loadSession:s.loadSession,sessionNavigationGuard:s.guard));s.guard.addListener(_invalidate);WidgetsBinding.instance.addObserver(this);unawaited(_load());
    _timer=Timer.periodic(const Duration(seconds:15),(_) {if(_current&&!_busy&&ModalRoute.of(context)?.isCurrent==true) {unawaited(_load());}});
  }
  void _invalidate() {
    _closed=true;_timer?.cancel();_client.dispose();_data=null;if(mounted) {setState(()=>_notice='Session changed. Report cleared.');}
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {if(state!=AppLifecycleState.resumed) {_invalidate();}}
  @override
  void dispose() {_timer?.cancel();widget.session.source.guard.removeListener(_invalidate);WidgetsBinding.instance.removeObserver(this);_client.dispose();super.dispose();}
  Future<void> _load() async {
    if(!_current||_busy) return;
    setState(() {_busy=true;_data=null;});
    try {
      final s=widget.session,e=widget.event;
      if(e.sourceKind!='ambulance_epcr'||e.type!='ambulance_epcr_released'||e.category!='ambulance'||e.version==null||!await ChatFScreenProtection.verified()) throw const FormatException('Report unavailable');
      await s.check();final data=await _client.request('api/v1/patients/${s.patientId}/clinical-timeline/ambulance-reports/${e.sourceId}');
      final result=AmbulancePublication.parse(data,clinic:s.clinicId,patient:s.patientId,publication:e.sourceId,version:e.version!);await s.check();
      if(_current) {setState(() {_data=result;_notice='Current server-verified publication';});}
    } on Object {if(_current) {setState(()=>_notice='Report unavailable, withdrawn or integrity not verified.');}}
    finally {if(_current) {setState(()=>_busy=false);}}
  }
  @override
  Widget build(BuildContext context) {
    final data=_data;
    return Scaffold(appBar:AppBar(title:const Text('Released ambulance report')),body:ListView(padding:const EdgeInsets.all(16),children:[Text(_notice),if(_busy) const LinearProgressIndicator(),if(!_closed) OutlinedButton(onPressed:_busy?null:()=>unawaited(_load()),child:const Text('Reverify current publication')),
      if(data!=null&&!_closed) ...[Text('Patient #${widget.session.patientId} · Trip #${data.trip} · Signed version ${data.version}'),const Text('Authenticated server attestation; not an externally certified personal signature.'),SelectableText('Content SHA-256: ${data.hash}'),for(final row in [...data.records,...data.medications]) ListTile(title:Text('${row.action.replaceAll('_',' ')} · record #${row.id}'),subtitle:Text('Revision ${row.revision} · staff #${row.actor}\n${row.payload.entries.where((e)=>e.key!='safety_result').map((e)=>'${e.key}: ${e.value??'Not recorded'}').join('\n')}'))],
    ]));
  }
}
