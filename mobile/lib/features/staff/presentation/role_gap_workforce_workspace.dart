import 'package:clinic_system_pro/features/administration/presentation/hr_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:clinic_system_pro/core/networking/role_gap_workforce_policy.dart';
import 'package:clinic_system_pro/features/chat/data/chat_f_scoped_client.dart';
import 'package:clinic_system_pro/features/chat/data/clinic_chat_read_remote_data_source.dart';
import 'package:clinic_system_pro/features/pharmacy/presentation/specialized_picker.dart';
import '../data/role_gap_workforce_source.dart';

class RoleGapWorkforceWorkspace extends StatefulWidget {
  const RoleGapWorkforceWorkspace({super.key,required this.read});
  final ClinicChatReadRemoteDataSource read;
  @override State<RoleGapWorkforceWorkspace> createState()=>_RoleGapWorkforceWorkspaceState();
}
class _RoleGapWorkforceWorkspaceState extends State<RoleGapWorkforceWorkspace> with WidgetsBindingObserver {
  late final ChatFScopedClient _client;late final WorkforceSource _source;
  bool _closed=false,_busy=false,_authorized=false,_next=false,_payNext=false,_own=false;
  bool _payrollDesk = false;
  int _page=1,_payPage=1;String _role='',_message='Checking workforce access…';
  List<WorkforceShift> _shifts=[];List<PersonalPayroll> _pay=[];WorkforceShift? _detail;PayrollAttendance? _evidence;
  bool get _current=>mounted&&!_closed&&_client.current;
  bool get _ready=>_current&&_authorized&&!_busy;
  bool get _write=>_ready&&!_source.blocked;
  @override void initState(){super.initState();_client=ChatFScopedClient(widget.read);_source=WorkforceSource(_client);widget.read.sessionNavigationGuard.addListener(_invalidate);WidgetsBinding.instance.addObserver(this);unawaited(_open());}
  void _invalidate(){_closed=true;_client.dispose();_shifts=[];_pay=[];_detail=null;_evidence=null;_authorized=false;if(mounted){setState(()=>_message='Session changed. Records cleared; reopen workspace.');}}
  @override void didChangeAppLifecycleState(AppLifecycleState state){if(state!=AppLifecycleState.resumed)_invalidate();}
  @override void dispose(){widget.read.sessionNavigationGuard.removeListener(_invalidate);WidgetsBinding.instance.removeObserver(this);_closed=true;_client.dispose();super.dispose();}
  Future<void> _open()async{try{final a=await _source.actor();if(!_current)return;setState((){_role=a.role.trim().toLowerCase();_authorized=true;});await _load(1);}on Object{if(_current){setState(()=>_message='Workforce access unavailable.');}}}
  Future<void> _perform(Future<void> Function() f)async{if(!_ready)return;setState((){_busy=true;_message='Checking server evidence…';});try{await _client.check();await f();await _client.check();if(_current)setState(()=>_message='Server evidence loaded.');}on Object{if(_current){try{await _client.check();}on Object{_invalidate();return;}if(!_current)return;setState(()=>_message=_source.blocked?'Outcome unconfirmed. Reconcile records; writes locked for this session.':'Request unavailable or evidence changed. Refresh and review.');}}finally{if(_current)setState(()=>_busy=false);}}
  Future<void> _refreshShifts(int page)async{final (rows,next)=await _source.shifts(page);if(_current)setState((){_shifts=rows;_page=page;_next=next;});}
  Future<void> _load(int page)async{await _perform(()async{_detail=null;await _refreshShifts(page);});}
  Future<void> _selectShift(int id)async{if(hrWorkspaceStaged && _ready) { setState(()=>_detail=null); } await _perform(()async{final s=await _source.detail(id);final own=await _source.isOwn(s);if(_current)setState((){_detail=s;_own=own;});});}
  Future<void> _loadPay(int page)async{await _perform(()async{final (rows,next)=await _source.personalPayroll(page);if(_current)setState((){_pay=rows;_payPage=page;_payNext=next;});});}
  SpecializedPicker get _picker=>SpecializedPicker(api:widget.read.apiClient,load:widget.read.loadSession,guard:widget.read.sessionNavigationGuard);
  Future<List<String>?> _form(String title,String explanation,List<String> fields)async{if(!_ready)return null;final result=await showDialog<List<String>>(context:context,builder:(_)=>_WorkforceDialog(title:title,explanation:explanation,fields:fields));return _ready?result:null;}
  Future<void> _create()async{if(!_write||_role!='admin')return;final staff=await _picker.choose(context,title:'Select staff member',path:workforceRoot,roles:const {'admin'},staffDirectory:true,extra:const {'status':'active'});if(!_write||staff==null)return;final values=await _form('Schedule shift','${staff.label} · Staff #${staff.id}. Enter offset-aware timestamps; server checks overlap, clinic timezone and approved leave.',['Start (ISO 8601)','End (ISO 8601)']);if(values==null||!_write)return;await _perform(()async{final s=await _source.create(staff.id,values[0],values[1],const Uuid().v4(),confirmed:true);final own=await _source.isOwn(s);await _refreshShifts(1);if(_current)setState((){_detail=s;_own=own;});});}
  Future<void> _act(WorkforceShift s,String action)async{if(!_write)return;final timed=action=='reschedule'||action=='correct',personal=workforceOwnActions.contains(action);final values=await _form(action.replaceAll('_',' '),'Staff #${s.staffId} · shift #${s.id} · revision ${s.revision}. ${personal?'The server records current time, not the scheduled time.':'Separate manager review and reason required; corrections retain original evidence.'}',personal?const []:timed?['Reason','Start (ISO 8601)','End (ISO 8601)']:['Reason']);if(values==null||!_write)return;await _perform(()async{final fresh=await _source.action(s,action,confirmed:true,reason:personal?null:values[0],start:timed?values[1]:null,end:timed?values[2]:null);final own=await _source.isOwn(fresh);await _refreshShifts(_page);if(_current)setState((){_detail=fresh;_own=own;});});}
  Future<void> _pickPayroll()async{if(!_ready||!payrollEvidenceRoles.contains(_role))return;final p=await _picker.choose(context,title:'Select payroll record',path:'$workforceRoot/selection/payroll',roles:payrollEvidenceRoles,relatedIdField:'staff_id');if(!_ready||p==null)return;if(hrWorkspaceStaged){setState(()=>_evidence=null);}await _perform(()async{final e=await _source.payrollEvidence(p.id);if(e.staffId!=p.relatedId)throw const FormatException('Payroll staff mismatch');if(_current)setState(()=>_evidence=e);});}
  String _time(DateTime? t)=>t==null?'Not recorded':'${t.toIso8601String()} (UTC)';
  String _duration(int? seconds)=>seconds==null?'Not recorded':'${seconds~/3600}h ${(seconds%3600)~/60}m ${seconds%60}s';
  Widget _shift(WorkforceShift s)=>Card(child:ListTile(title:Text('Shift #${s.id} · Staff #${s.staffId} · ${s.state}'),subtitle:Text('${_time(s.start)} → ${_time(s.end)}\nDuty: ${s.duty}'),onTap:_ready?()=>unawaited(_selectShift(s.id)):null));
  Widget _stagedWorkspace() {
    final s = _detail;
    final e = _evidence;
    final active = _authorized && _current;
    return Theme(
      data: applyPremiumWorkspaceTheme(Theme.of(context)),
      child: Scaffold(
        appBar: AppBar(title: const Text('Workforce and payroll')),
        body: HrWorkspaceLayout(
          key: const ValueKey('hr-workforce-workspace'),
          title: _payrollDesk ? 'Personal payroll' : 'Workforce & attendance',
          subtitle: _message,
          primaryTitle: _payrollDesk ? 'Payroll records' :
              (_role == 'admin' ? 'Clinic shifts' : 'My shifts'),
          secondaryTitle: _payrollDesk ? 'Payroll attendance evidence' : 'Selected shift',
          toolbar: [
            if (active) ...[
              ChoiceChip(
                label: const Text('Shift schedule'),
                selected: !_payrollDesk,
                onSelected: _busy ? null : (_) => setState(() => _payrollDesk = false),
              ),
              ChoiceChip(
                label: const Text('My payroll'),
                selected: _payrollDesk,
                onSelected: _busy ? null : (_) => setState(() => _payrollDesk = true),
              ),
              if (!_payrollDesk && _role == 'admin')
                FilledButton.icon(onPressed: _write ? _create : null,
                  icon: const Icon(Icons.add), label: const Text('Schedule shift')),
              if (!_payrollDesk)
                OutlinedButton.icon(onPressed: _ready ? () => unawaited(_load(_page)) : null,
                  icon: const Icon(Icons.refresh), label: const Text('Refresh shifts')),
              if (_payrollDesk)
                OutlinedButton.icon(onPressed: _ready ? () => unawaited(_loadPay(_payPage)) : null,
                  icon: const Icon(Icons.refresh), label: const Text('Load payroll')),
            ],
          ],
          primary: [
            if (_busy) const LinearProgressIndicator(),
            if (!active)
              const HrEmpty('Workforce records are not available in this session.')
            else if (!_payrollDesk) ...[
              if (_shifts.isEmpty)
                const HrEmpty('No shift records displayed. Refresh to check the server.'),
              for (final row in _shifts)
                HrRecordTile(
                  key: ValueKey('hr-shift-${row.id}'),
                  title: 'Shift #${row.id} · Staff #${row.staffId} · ${row.state}',
                  subtitle: '${_time(row.start)} → ${_time(row.end)}\nDuty: ${row.duty}',
                  selected: s?.id == row.id,
                  icon: Icons.calendar_today_outlined,
                  onTap: _ready ? () => unawaited(_selectShift(row.id)) : null,
                ),
              HrPageControls(
                page: _page,
                previousKey: const ValueKey('hr-shifts-previous'),
                nextKey: const ValueKey('hr-shifts-next'),
                onPrevious: _ready && _page > 1 ? () => unawaited(_load(_page - 1)) : null,
                onNext: _ready && _next ? () => unawaited(_load(_page + 1)) : null,
              ),
            ] else ...[
              if (_pay.isEmpty)
                const HrEmpty('Load your payroll records from the server.'),
              for (final p in _pay)
                Card(
                  child: ListTile(
                    title: Text('Payroll #${p.id} · ${p.start} to ${p.end}'),
                    subtitle: Text(
                      '${p.currency ?? "Currency unspecified"} · Base ${p.base} · Bonuses ${p.bonuses} · Deductions ${p.deductions}\n'
                      'Net ${p.net} · Paid at ${_time(p.paidAt)} (recorded, not bank verification)',
                    ),
                  ),
                ),
              HrPageControls(
                page: _payPage,
                previousKey: const ValueKey('hr-payroll-previous'),
                nextKey: const ValueKey('hr-payroll-next'),
                onPrevious: _ready && _payPage > 1 ? () => unawaited(_loadPay(_payPage - 1)) : null,
                onNext: _ready && _payNext ? () => unawaited(_loadPay(_payPage + 1)) : null,
              ),
            ],
          ],
          secondary: [
            if (active && !_payrollDesk && s != null) ...[
              Text('Verified shift #${s.id} · ${s.state}',
                style: Theme.of(context).textTheme.titleLarge),
              Text('Staff #${s.staffId} · revision ${s.revision}'),
              Text('Scheduled: ${_time(s.start)} → ${_time(s.end)}'),
              Text('Check-in: ${_time(s.checkIn)} · Check-out: ${_time(s.checkOut)}'),
              Text('Actual: ${_duration(s.actual)} · Approved: ${_duration(s.approved)}'),
              if (s.reviewer != null)
                Text('Approved by staff #${s.reviewer} · ${_time(s.approvedAt)}'),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final action in s.actions(_role, own: _own))
                  OutlinedButton(
                    onPressed: _write ? () => unawaited(_act(s, action)) : null,
                    child: Text(action.replaceAll('_', ' ')),
                  ),
              ]),
              const Divider(),
              const Text('Attendance history'),
              for (final h in s.history)
                ListTile(
                  title: Text('${h.revision} · ${h.action} · Staff #${h.actor}'),
                  subtitle: Text('${_time(h.at)}\n${h.evidence.entries.map((v) => "${v.key}: ${v.value ?? 'not recorded'}").join('\n')}'),
                ),
            ] else if (active && _payrollDesk && payrollEvidenceRoles.contains(_role)) ...[
              OutlinedButton.icon(
                onPressed: _ready ? _pickPayroll : null,
                icon: const Icon(Icons.search),
                label: const Text('Select payroll attendance evidence'),
              ),
              if (e == null)
                const HrEmpty('Select an exact payroll record to inspect attendance evidence.')
              else ...[
                Text('Payroll #${e.id} · Staff #${e.staffId}'),
                Text('${e.start} to ${e.end} (clinic payroll dates)'),
                Text('Approved attendance: ${_duration(e.approvedSeconds)} · ${e.unapproved} unapproved · ${e.absent} absent · ${e.count} shifts'),
                Text('Recorded net pay: ${e.currency ?? "Currency unspecified"} ${e.net}'),
                const Text('Attendance evidence only. Coverage not verified; payroll not recalculated.'),
              ],
            ] else
              HrEmpty(_payrollDesk
                  ? 'Managerial attendance evidence is not available for this role.'
                  : 'Select an exact shift to verify attendance and permitted actions.'),
            const Divider(),
            const Text('Schedule is not actual attendance. Payroll values are read-only; no salary recalculation, payout or coverage certification.'),
          ],
        ),
      ),
    );
  }

  @override Widget build(BuildContext context){
    if (hrWorkspaceStaged && roleGapWorkforceStaged) return _stagedWorkspace();
    final s=_detail,e=_evidence;return Scaffold(appBar:AppBar(title:const Text('Workforce and payroll')),body:ListView(padding:const EdgeInsets.all(16),children:[const Text('Staged timekeeping. Schedule is not actual attendance. Payroll values are read-only; no salary recalculation, payout or coverage certification.'),Text(_message),if(_busy)const LinearProgressIndicator(),if(_authorized&&_current)...[Wrap(spacing:8,children:[if(_role=='admin')OutlinedButton(onPressed:_write?_create:null,child:const Text('Schedule shift')),OutlinedButton(onPressed:_ready?()=>unawaited(_load(_page)):null,child:const Text('Refresh shifts')),OutlinedButton(onPressed:_ready?()=>unawaited(_loadPay(1)):null,child:const Text('My payroll')),if(payrollEvidenceRoles.contains(_role))OutlinedButton(onPressed:_ready?_pickPayroll:null,child:const Text('Payroll attendance evidence'))]),Text(_role=='admin'?'Clinic shifts · page $_page':'My shifts · page $_page',style:Theme.of(context).textTheme.titleLarge),for(final row in _shifts)_shift(row),Wrap(spacing:8,children:[OutlinedButton(onPressed:_ready&&_page>1?()=>unawaited(_load(_page-1)):null,child:const Text('Previous shifts')),OutlinedButton(onPressed:_ready&&_next?()=>unawaited(_load(_page+1)):null,child:const Text('Next shifts'))]),if(s!=null)...[Text('Verified shift #${s.id} · ${s.state}',style:Theme.of(context).textTheme.titleLarge),Text('Staff #${s.staffId} · revision ${s.revision}'),Text('Scheduled: ${_time(s.start)} → ${_time(s.end)}'),Text('Check-in: ${_time(s.checkIn)} · Check-out: ${_time(s.checkOut)}'),Text('Actual: ${_duration(s.actual)} · Approved: ${_duration(s.approved)}'),if(s.reviewer!=null)Text('Approved by staff #${s.reviewer} · ${_time(s.approvedAt)}'),Wrap(spacing:8,children:[for(final a in s.actions(_role,own:_own))OutlinedButton(onPressed:_write?()=>unawaited(_act(s,a)):null,child:Text(a.replaceAll('_',' ')))]),const Text('Attendance history'),for(final h in s.history)ListTile(title:Text('${h.revision} · ${h.action} · Staff #${h.actor}'),subtitle:Text('${_time(h.at)}\n${h.evidence.entries.map((v)=>'${v.key}: ${v.value??"not recorded"}').join('\n')}'))],if(e!=null)...[Text('Payroll #${e.id} · Staff #${e.staffId}',style:Theme.of(context).textTheme.titleLarge),Text('${e.start} to ${e.end} (clinic payroll dates)'),Text('Approved attendance: ${_duration(e.approvedSeconds)} · ${e.unapproved} unapproved · ${e.absent} absent · ${e.count} shifts'),Text('Recorded net pay: ${e.currency??"Currency unspecified"} ${e.net}'),const Text('Attendance evidence only. Coverage not verified; payroll not recalculated.')],Text('Personal payroll · page $_payPage',style:Theme.of(context).textTheme.titleLarge),for(final p in _pay)Card(child:ListTile(title:Text('Payroll #${p.id} · ${p.start} to ${p.end}'),subtitle:Text('${p.currency??"Currency unspecified"} · Base ${p.base} · Bonuses ${p.bonuses} · Deductions ${p.deductions}\nNet ${p.net} · Paid at ${_time(p.paidAt)} (recorded, not bank verification)'))),Wrap(spacing:8,children:[OutlinedButton(onPressed:_ready&&_payPage>1?()=>unawaited(_loadPay(_payPage-1)):null,child:const Text('Previous payroll')),OutlinedButton(onPressed:_ready&&_payNext?()=>unawaited(_loadPay(_payPage+1)):null,child:const Text('Next payroll'))])]]));}
}
class _WorkforceDialog extends StatefulWidget {
  const _WorkforceDialog({required this.title,required this.explanation,required this.fields});final String title,explanation;final List<String> fields;
  @override State<_WorkforceDialog> createState()=>_WorkforceDialogState();
}
class _WorkforceDialogState extends State<_WorkforceDialog>{
  late final List<TextEditingController> _fields;bool _confirmed=false;
  @override void initState(){super.initState();_fields=List.generate(widget.fields.length,(_)=>TextEditingController());}
  @override void dispose(){for(final c in _fields){c.dispose();}super.dispose();}
  @override Widget build(BuildContext context)=>AlertDialog(title:Text(widget.title),content:SizedBox(width:480,child:SingleChildScrollView(child:Column(mainAxisSize:MainAxisSize.min,children:[Text(widget.explanation),for(var i=0;i<_fields.length;i++)TextField(controller:_fields[i],maxLength:300,decoration:InputDecoration(labelText:widget.fields[i]),onChanged:(_)=>setState(()=>_confirmed=false)),CheckboxListTile(value:_confirmed,onChanged:(v)=>setState(()=>_confirmed=v==true),title:const Text('I verified the exact record and action.'))]))),actions:[TextButton(onPressed:()=>Navigator.pop(context),child:const Text('Back')),FilledButton(onPressed:_confirmed?()=>Navigator.pop(context,_fields.map((c)=>c.text.trim()).toList()):null,child:const Text('Confirm once'))]);
}
