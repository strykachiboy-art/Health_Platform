import 'dart:async';
import 'rad01_f3_workspace.dart';
import 'rad01_acquisition_shell.dart';
import 'rad01_reporting_shell.dart';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../data/rad01_f1_source.dart';
import '../data/rad01_integration_contract.dart';

/// A child workspace on the already authenticated F1 examination selection.
/// No diagnostic claim, local persistence or arbitrary image identifiers.
class Rad01F2Workspace extends StatefulWidget {
  const Rad01F2Workspace({super.key, required this.session, required this.exam});
  final Rad01F1Session session;
  final Rad01ExamRow exam;
  @override
  State<Rad01F2Workspace> createState()=>_Rad01F2WorkspaceState();
}
class _Rad01F2WorkspaceState extends State<Rad01F2Workspace> {
  Rad01Operation? _op;
  Rad01SpecialistReport? _report;
  Rad01FreezePreview? _preview;
  Rad01CtStudy? _study;
  ui.Image? _image;
  int _slice=0,_generation=0;
  bool _busy=false;
  String? _notice;
  final _text=TextEditingController(),_reason=TextEditingController();
  Rad01F1Session get _session=>widget.session;
  bool get _ready=>rad01F2Staged&&!_busy&&_session.source.guard.canAccessProtectedRoutes;
  bool get _write=>_ready&&!_session.writesHeld;
  @override
  void initState(){super.initState();_session.source.guard.addListener(_invalidate);unawaited(_refresh());}
  void _dropImage(){_image?.dispose();_image=null;_study=null;_slice=0;}
  void _clear(){_op=null;_report=null;_preview=null;_dropImage();_text.clear();_reason.clear();}
  void _invalidate(){_generation++;_clear();_session.clear();_busy=false;_notice='Session changed. Staged details cleared.';if(mounted){setState((){});}}
  @override
  void dispose(){_generation++;_session.source.guard.removeListener(_invalidate);_image?.dispose();_text.dispose();_reason.dispose();super.dispose();}
  bool _current(int g,int r)=>mounted&&g==_generation&&_session.source.guard.revision==r&&_session.source.guard.canAccessProtectedRoutes;
  Future<void> _run(Future<void> Function(bool Function()) work) async {
    if(!_ready)return;final g=++_generation,r=_session.source.guard.revision;
    bool ok()=>_current(g,r);
    setState((){_busy=true;_notice=null;});
    try{await _session.check();if(!ok())return;await work(ok);await _session.check();}
    on Rad01Uncertain{if(ok()){setState((){_clear();_notice='Outcome uncertain. Return to the assigned worklist and read current server state. Never replay a write. Only an eligible pending archive reconciliation may recover the hold.';});}}
    on Object{if(ok()){setState((){_clear();_notice='Staged operation unavailable, changed or not authorized. Return to the worklist if refresh fails.';});}}
    finally{if(mounted&&g==_generation){setState(()=>_busy=false);}}
  }
  Future<void> _refresh()=>_run((ok)async{final o=await _session.operation(widget.exam);if(ok()){setState((){_clear();_op=o;});}});
  Future<void> _confirm(String title,Future<void> Function() f) async {
    if(!_ready)return;final g=_generation,r=_session.source.guard.revision;
    final answer=await showDialog<bool>(context:context,builder:(context)=>AlertDialog(title:Text(title),content:const Text('SYNTHETIC staged operation only. No clinical signature, real device acknowledgement or diagnostic use.'),actions:[TextButton(onPressed:()=>Navigator.pop(context,false),child:const Text('Cancel')),FilledButton(onPressed:()=>Navigator.pop(context,true),child:const Text('Confirm once'))]));
    if(answer==true&&_current(g,r)&&_ready){await f();}
  }
  Future<void> _act(Rad01Operation o,String action)=>_confirm(action,()=>_run((ok)async{final next=await _session.operationalAction(o,action);if(ok()){setState((){_clear();_op=next;_notice='Server action and readback confirmed (staged only).';});}}));
  Future<void> _loadReport(Rad01Operation o)=>_run((ok)async{final r=await _session.specialistReport(o);if(ok()){setState((){_report=r;_preview=null;_text.text=r.text??'';_reason.clear();});}});
  Future<void> _draft(Rad01SpecialistReport r)=>_confirm('Save synthetic private draft',()=>_run((ok)async{final n=await _session.saveSpecialistDraft(r,_text.text);if(ok()){setState((){_report=n;_preview=null;_text.text=n.text??'';});}}));
  Future<void> _review(Rad01SpecialistReport r)=>_run((ok)async{final p=await _session.reviewSpecialistDraft(r);if(ok()){setState(()=>_preview=p);}});
  Future<void> _freeze(Rad01FreezePreview p)=>_confirm('Freeze the reviewed synthetic draft',()=>_run((ok)async{final n=await _session.freezeSpecialistDraft(p);if(ok()){setState((){_report=n;_preview=null;_text.text=n.text??'';});}}));
  Future<void> _amend(Rad01SpecialistReport r)=>_confirm('Append synthetic amendment',()=>_run((ok)async{final n=await _session.amendSpecialistReport(r,_text.text,_reason.text);if(ok()){setState((){_report=n;_preview=null;_text.text=n.text??'';_reason.clear();});}}));
  Future<ui.Image> _decode(Rad01PreviewPixels pixels) async {
    final rgba=Uint8List(pixels.grayscale.length*4);
    for(var i=0;i<pixels.grayscale.length;i++){final v=pixels.grayscale[i];rgba[i*4]=v;rgba[i*4+1]=v;rgba[i*4+2]=v;rgba[i*4+3]=255;}
    final buffer=await ui.ImmutableBuffer.fromUint8List(rgba);
    ui.ImageDescriptor? descriptor;ui.Codec? codec;
    try{descriptor=ui.ImageDescriptor.raw(buffer,width:pixels.columns,height:pixels.rows,pixelFormat:ui.PixelFormat.rgba8888);codec=await descriptor.instantiateCodec();final frame=await codec.getNextFrame();return frame.image;}
    finally{codec?.dispose();descriptor?.dispose();buffer.dispose();}
  }
  Future<void> _showPixels(Rad01PreviewPixels pixels,bool Function() ok,{Rad01CtStudy? study,int slice=0}) async {
    final image=await _decode(pixels);
    try{await _session.check();if(!ok()){image.dispose();return;}}
    on Object{image.dispose();rethrow;}
    setState((){_dropImage();_image=image;_study=study;_slice=slice;});
  }
  Future<void> _results(bool safety) async {
    if (!_ready) { return; }
    _clear();
    setState(() {});
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) =>
      Rad01F3Workspace(source:_session.source, session:_session, exam:widget.exam, safety:safety)));
    if (mounted && _ready) { await _refresh(); }
  }

  Future<void> _openStudy(Rad01Operation o)=>_run((ok)async{
    if(ok()){setState(_dropImage);}
    if(o.exam.modality=='ct'){final s=await _session.ctStudy(o);final pixels=await _session.ctFrame(s,0);await _showPixels(pixels,ok,study:s);}
    else {final pixels=await _session.scPreview(o);await _showPixels(pixels,ok);}
  });
  Future<void> _moveSlice(Rad01CtStudy s,int i)=>_run((ok)async{if(ok()){setState((){_image?.dispose();_image=null;});}final p=await _session.ctFrame(s,i);await _showPixels(p,ok,study:s,slice:i);});
  Widget _button(String label,VoidCallback? fn)=>OutlinedButton(onPressed:fn,child:Text(label));
  @override
  Widget build(BuildContext context){
    final o=_op,r=_report,p=_preview,s=_study,image=_image;
    const labels={'worklist-intent':'Publish local worklist intent','dispatch':'Dispatch to staged archive','reconcile':'Reconcile recorded pending delivery','withdraw-worklist':'Withdraw staged worklist','device-evidence':'Record configured synthetic device evidence','validate-sc':'Validate staged SC acquisition','validate-ct':'Validate staged CT acquisition'};
    if (rad01AcquisitionUiStaged) {
      final verified = _session.source.guard.canAccessProtectedRoutes ? o : null;
      final allowed = verified != null && verified.viewable &&
          const {'ct','xray'}.contains(verified.exam.modality);
      return Rad01AcquisitionShell(
        operation: verified, busy: _busy, writesHeld: _session.writesHeld,
        notice: _notice, onRefresh: _ready ? () {
          setState(_clear);
          unawaited(_refresh());
        } : null,
        operations: [
          if (o != null && verified != null) ...[
        for(final entry in labels.entries)if(o.permits(entry.key))_button(entry.value,_ready&&_session.permitsOperation(o,entry.key)?()=>unawaited(_act(o,entry.key)):null),
          ],
        ],
        reporting: [
          if (o != null && verified != null) ...[
      if (rad01F3Staged && _session.role == 'doctor' && widget.exam.capability != Rad01Capability.acquire &&
          {'ct','xray'}.contains(widget.exam.modality)) ...[
        _button('Review frozen result', _ready ? () => unawaited(_results(false)) : null),
        if (widget.exam.capability == Rad01Capability.owner)
          _button('Safety withdrawal', _ready ? () => unawaited(_results(true)) : null),
      ],
        if(o.exam.capability==Rad01Capability.interpret&&!o.reportingSupported)const Text('Staged reporting is unavailable for this modality. No modality substitution.'),
        if(o.viewable&&o.reportingSupported)_button('Read specialist report state',_ready?()=>unawaited(_loadReport(o)):null),
        if (rad01ReportingUiStaged) ...[
          if (r != null && identical(r.operation, o) && o.viewable && o.reportingSupported)
            Rad01SpecialistReportPanel(
              report: r, preview: p, text: _text, reason: _reason, writable: _write,
              onSave: () => unawaited(_draft(r)), onReview: () => unawaited(_review(r)),
              onFreeze: p == null ? null : () => unawaited(_freeze(p)),
              onDiscard: () => setState(() => _preview = null),
              onAmend: () => unawaited(_amend(r)),
            ),
        ] else ...[
        if(r!=null)...[const Divider(),Text('Report (${r.operation.exam.modality=="xray"?"SC/X-ray":"CT"}): ${r.state} · draft ${r.draftRevision}${r.recordVersion==null?"":" · record ${r.recordVersion}"}'),if(r.text!=null)Text(r.text!),if(r.copyReleased)const Text('A staged patient copy is active. The ordering doctor must withdraw it before amendment.'),if(!r.copyReleased)...[TextField(controller:_text,enabled:_write,maxLength:12000,maxLines:5,decoration:const InputDecoration(labelText:'SYNTHETIC report text')),if(r.state=='frozen')... [TextField(controller:_reason,enabled:_write,maxLength:1000,decoration:const InputDecoration(labelText:'Amendment reason')),_button('Append amendment',_write?()=>unawaited(_amend(r)):null)]else...[_button('Save private draft',_write?()=>unawaited(_draft(r)):null),if(r.state=='private_draft')_button('Review exact draft preview',_write?()=>unawaited(_review(r)):null)]]],
        if(p!=null)...[const Text('Review exact frozen preview (unsigned)'),Text(p.text),_button('Freeze reviewed version once',_write?()=>unawaited(_freeze(p)):null)],
        ],
          ],
        ],
        image: allowed ? image : null,
        study: allowed ? s : null, slice: _slice,
        onOpen: verified != null && verified.viewable &&
            const {'ct','xray'}.contains(verified.exam.modality) && _ready
            ? () => unawaited(_openStudy(verified)) : null,
        onPrevious: allowed && _ready && s != null && _slice > 0
            ? () => unawaited(_moveSlice(s, _slice-1)) : null,
        onNext: allowed && _ready && s != null && _slice+1 < s.slices.length
            ? () => unawaited(_moveSlice(s, _slice+1)) : null,
        onClose: allowed && _ready && image != null ? () => setState(_dropImage) : null,
      );
    }
    return Scaffold(appBar:AppBar(title:const Text('Staged radiology operations')),body:SafeArea(child:ListView(padding:const EdgeInsets.all(16),children:[
      const Text('SYNTHETIC ONLY — NOT FOR DIAGNOSIS, CLINICAL SIGNATURE OR CHART RELEASE',key:ValueKey('rad01-f2-boundary')),
      if(_session.source.guard.canAccessProtectedRoutes)Text('${widget.exam.label} · ${widget.exam.modality} · ${widget.exam.capability.name}'),
      if (rad01F3Staged && _session.role == 'doctor' && widget.exam.capability != Rad01Capability.acquire &&
          {'ct','xray'}.contains(widget.exam.modality)) ...[
        _button('Review frozen result', _ready ? () => unawaited(_results(false)) : null),
        if (widget.exam.capability == Rad01Capability.owner)
          _button('Safety withdrawal', _ready ? () => unawaited(_results(true)) : null),
      ],
      _button('Refresh operational state',_ready?()=>unawaited(_refresh()):null),
      if(_busy)const LinearProgressIndicator(),if(_notice!=null)Text(_notice!,key:const ValueKey('rad01-f2-notice')),
      if(_session.writesHeld)const Text('Writes held. No automatic replay.'),
      if(o!=null)...[
        Text('Publication: ${o.publication??"Not current"} · ${o.localState}'),Text('Recorded archive delivery: ${o.delivery}'),Text('Synthetic device receipt: ${o.deviceCurrent?"current":o.deviceRecorded?"recorded but not current":"not recorded"}'),Text('Recorded study: ${o.studyState} · ${o.count} instances'),
        const Text('Recorded evidence is not live archive verification or modality acknowledgement.'),
        if(o.studyState=='quarantined')const Text('Quarantined — image retrieval and reporting unavailable.'),
        for(final entry in labels.entries)if(o.permits(entry.key))_button(entry.value,_ready&&_session.permitsOperation(o,entry.key)?()=>unawaited(_act(o,entry.key)):null),
        if(o.viewable&&const {'ct','xray'}.contains(o.exam.modality))_button('Open non-diagnostic image preview',_ready?()=>unawaited(_openStudy(o)):null),
        if(image!=null)...[const Text('NON-DIAGNOSTIC SYNTHETIC PREVIEW · illustrative grayscale'),SizedBox(height:320,child:ColoredBox(color:Colors.black,child:RawImage(image:image,fit:BoxFit.contain,filterQuality:FilterQuality.none))),if(s!=null)Wrap(spacing:8,crossAxisAlignment:WrapCrossAlignment.center,children:[_button('Previous slice',_ready&&_slice>0?()=>unawaited(_moveSlice(s,_slice-1)):null),Text('${_slice+1}/${s.slices.length}'),_button('Next slice',_ready&&_slice+1<s.slices.length?()=>unawaited(_moveSlice(s,_slice+1)):null)]),_button('Close image preview',_ready?()=>setState(_dropImage):null)],
        if(o.exam.capability==Rad01Capability.interpret&&!o.reportingSupported)const Text('Staged reporting is unavailable for this modality. No modality substitution.'),
        if(o.viewable&&o.reportingSupported)_button('Read specialist report state',_ready?()=>unawaited(_loadReport(o)):null),
        if(r!=null)...[const Divider(),Text('Report (${r.operation.exam.modality=="xray"?"SC/X-ray":"CT"}): ${r.state} · draft ${r.draftRevision}${r.recordVersion==null?"":" · record ${r.recordVersion}"}'),if(r.text!=null)Text(r.text!),if(r.copyReleased)const Text('A staged patient copy is active. The ordering doctor must withdraw it before amendment.'),if(!r.copyReleased)...[TextField(controller:_text,enabled:_write,maxLength:12000,maxLines:5,decoration:const InputDecoration(labelText:'SYNTHETIC report text')),if(r.state=='frozen')... [TextField(controller:_reason,enabled:_write,maxLength:1000,decoration:const InputDecoration(labelText:'Amendment reason')),_button('Append amendment',_write?()=>unawaited(_amend(r)):null)]else...[_button('Save private draft',_write?()=>unawaited(_draft(r)):null),if(r.state=='private_draft')_button('Review exact draft preview',_write?()=>unawaited(_review(r)):null)]]],
        if(p!=null)...[const Text('Review exact frozen preview (unsigned)'),Text(p.text),_button('Freeze reviewed version once',_write?()=>unawaited(_freeze(p)):null)],
      ],
    ])));
  }
}
