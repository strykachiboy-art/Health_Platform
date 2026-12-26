import 'package:go_router/go_router.dart';
import 'package:clinic_system_pro/features/radiology/data/rad01_f1_source.dart' show rad01F3Staged;
import 'dart:async';

import 'package:flutter/material.dart';

import 'communication_workspace_layout.dart';
import 'case_meeting_workspace.dart';

import 'chat_lazy_list.dart';
import 'package:uuid/uuid.dart';

import '../data/chat_f_scoped_client.dart';
import '../data/c8_chat_contract.dart';
import '../data/chat_g_incoming.dart';
import '../data/patient_waiting_state.dart';
import '../data/consultation_sync.dart';
import 'communication_panels.dart';
import '../../ambulance/presentation/ambulance_call_workspace.dart';
import '../../ambulance/presentation/operational_ambulance_workspace.dart';
import '../../ambulance/data/operational_ambulance_client.dart';
import '../data/clinic_chat_read_remote_data_source.dart';
import 'chat_f_live_room.dart';
import 'chat01_management_screen.dart';
import 'chat_f_screen_protection.dart';
import 'clinic_chat_text_conversation_screen.dart';

/// Staged collaboration workspace inside the existing chat/portal shell.
/// On narrow displays, the list and details are stacked. No duplicate global rail.
class ChatFWorkspace extends StatefulWidget {
  const ChatFWorkspace({
    super.key,
    required this.read,
    this.conversationId,
    this.patientOnly = false,
    this.returnConversationToInbox = false,
    this.startWithContacts = false,
    this.initialStaffId,
    this.initialStaffName,
    this.fixedSection,
  }) : assert(fixedSection == null || fixedSection == 'sessions' ||
            fixedSection == 'invitations' || fixedSection == 'patient');
  final ClinicChatReadRemoteDataSource read;
  final int? conversationId;
  final bool patientOnly;
  final bool returnConversationToInbox;
  final bool startWithContacts;
  final int? initialStaffId;
  final String? initialStaffName;
  final String? fixedSection;
  @override
  State<ChatFWorkspace> createState() => _ChatFWorkspaceState();
}

class _ChatFWorkspaceState extends State<ChatFWorkspace> with WidgetsBindingObserver {
  late final ChatFScopedClient _api;
  String _section = 'sessions';
  List<Map<String, dynamic>> _rows = [];
  Map<String, dynamic>? _selected;
  final _chosen = <int>{};
  bool _group = false;
  int? _groupLimit;
  final _contactSearch = TextEditingController();
  String _contactQuery = '';
  bool _busy = false, _locked = false;
  int _generation = 0, _page = 1;
  int? _cursor, _nextCursor, _acceptedCall;
  final _priorCursors = <int?>[];
  bool _nextPage = false;
  int? _user, _clinic;
  String? _role, _notice;
  final _title = TextEditingController();
  final _ids = TextEditingController();
  final _appointment = TextEditingController();
  final _when = TextEditingController();
  final _reason = TextEditingController();
  String _kind = 'call', _media = 'audio';
  Timer? _waitingRefresh;
  bool _refreshingConsultations=false;
  String? _consultationPageRevision, _consultationDetailRevision;
  DateTime? _consultationRetryAfter;
  bool get _foreground => WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool get _current => mounted && _api.current;
  bool get _canAct => _current && !_busy && !_locked;
  @override
  void initState() {
    super.initState();
    _api = ChatFScopedClient(widget.read);
    if (widget.patientOnly) {
      _section = 'patient';
    } else if (widget.fixedSection != null) {
      _section = widget.fixedSection!;
    } else if (widget.startWithContacts && widget.conversationId == null) {
      _section = 'contacts';
      if (widget.initialStaffId != null) {
        final name = widget.initialStaffName ?? '';
        _contactQuery = name.length > 100 ? name.substring(0, 100) : name;
        _contactSearch.text = _contactQuery;
      }
    }
    widget.read.sessionNavigationGuard.addListener(_invalidate);
    WidgetsBinding.instance.addObserver(this);
    if (chatFStaged) {
      unawaited(_load());
      _waitingRefresh = Timer.periodic(const Duration(seconds: 5), (_) {
        if (_section == 'patient' && _canAct && _foreground &&
            !_refreshingConsultations && ModalRoute.of(context)?.isCurrent == true &&
            (_consultationRetryAfter==null || !DateTime.now().isBefore(_consultationRetryAfter!))) {
          unawaited(_refreshConsultation());
        }
      });
    }
  }

  void _invalidate() {
    _waitingRefresh?.cancel();
    _generation++;
    _api.dispose();
    if (mounted) {
      setState(() {
        _rows = [];
        _selected = null;
        _acceptedCall = null;
        _priorCursors.clear();
        if (communicationWorkspaceStaged) {
          _page = 1;
          _cursor = null;
          _nextCursor = null;
          _nextPage = false;
        }
        _chosen.clear();
        _groupLimit = null;
        _contactSearch.clear();
        _contactQuery = '';
        _busy = false;
        _locked = true;
        _title.clear();
        _ids.clear();
        _appointment.clear();
        _when.clear();
        _reason.clear();
        _notice = 'Session changed. Collaboration access cleared.';
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _invalidate();
    }
  }

  @override
  void dispose() {
    _waitingRefresh?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _generation++;
    widget.read.sessionNavigationGuard.removeListener(_invalidate);
    _api.dispose();
    for (final controller in [_title, _ids, _appointment, _when, _reason, _contactSearch]) {
      controller.dispose();
    }
    super.dispose();
  }

  String _listPath() => switch (_section) {
    'contacts' => 'management/contacts?page=$_page&per_page=50&search=${Uri.encodeQueryComponent(_contactQuery)}',
    'invitations' => 'management/invitations?page=$_page&per_page=50',
    'patient' =>
      'patient-communications?sync=1&limit=30${_cursor == null ? '' : '&before_id=$_cursor'}',
    _ => widget.conversationId == null
        ? 'live-sessions/incoming'
        : 'conversations/${widget.conversationId}/live-sessions?limit=20${_cursor == null ? '' : '&before_id=$_cursor'}',
  };
  int _positive(Object? x) {
    if (x is! int || x < 1 || x > 2147483647) {
      throw const FormatException('Invalid ID');
    }
    return x;
  }

  List<int> _parseIds(String raw, {int max = 7, bool empty = false}) {
    final text = raw.trim();
    if (empty && text.isEmpty) return [];
    final ids = text
        .split(',')
        .map((part) => _positive(int.tryParse(part.trim())))
        .toList();
    if (ids.length > max ||
        ids.toSet().length != ids.length ||
        ids.contains(_user)) {
      throw const FormatException('Invalid participants');
    }
    return ids;
  }

  Map<String, dynamic> _row(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('Invalid item');
    }
    final key = _section == 'contacts' ? 'user_id' : 'id';
    _positive(raw[key]);
    if (_section != 'patient' && raw['clinic_id'] != _clinic) {
      throw const FormatException('Foreign clinic');
    }
    if (_section == 'invitations' &&
        (raw['user_id'] != _user || raw['status'] != 'pending')) {
      throw const FormatException('Foreign invitation');
    }
    if (_section == 'sessions' || _section == 'patient') {
      _positive(raw['version']);
      if (raw['status'] is! String ||
          !['audio', 'video'].contains(raw['media_kind']) ||
          raw['my_status'] is! String) {
        throw const FormatException('Invalid session');
      }
      if (_section == 'sessions' &&
          widget.conversationId != null &&
          raw['conversation_id'] != widget.conversationId) {
        throw const FormatException('Foreign conversation');
      }
      if (_section == 'patient' &&
          (!['patient', 'host', 'clinician'].contains(raw['my_role']) ||
              (widget.patientOnly != (raw['my_role'] == 'patient')))) {
        throw const FormatException('Invalid patient role');
      }
    }
    return raw;
  }

  Future<List<Map<String, dynamic>>> _incomingAndAccepted() async {
    final incoming = ChatGIncoming(_api);
    final rows = await incoming.read();
    final accepted = _acceptedCall;
    if (accepted == null) return rows;
    try {
      final row = await incoming.detail(accepted);
      if (row['kind'] == 'call' && row['status'] == 'open' &&
          row['my_status'] == 'accepted') {
        return [row, ...rows.where((r) => r['id'] != accepted).take(49)];
      }
    } on ChatFRejected catch (error) {
      if (error.status != 403 && error.status != 404) rethrow;
    }
    _acceptedCall = null;
    return rows;
  }

  Future<void> _refreshConsultation() async {
    if (!_canAct || !_foreground || _section!='patient' || _refreshingConsultations ||
        ModalRoute.of(context)?.isCurrent!=true) {
      return;
    }
    _refreshingConsultations=true;
    final generation=_generation;
    final previous=_selected;
    final cursor=_cursor;
    bool valid()=>_current && generation==_generation && !_busy && !_locked &&
        _section=='patient' && _foreground && _cursor==cursor && identical(previous,_selected) &&
        ModalRoute.of(context)?.isCurrent==true;
    try {
      if (!await ChatFScreenProtection.verified()) throw StateError('Protection unavailable');
      if (!valid()) return;
      final response=await _api.request('api/v1/chat/${_listPath()}',timeout:const Duration(seconds:4));
      if (!valid()) return;
      final pageRevision=consultationSyncRevision(response['refresh_revision']);
      final items=response['items'];
      if (items is! List || items.length>30) throw const FormatException('Invalid page');
      final rows=items.map(_row).toList();
      for (final row in rows) {
        validateConsultationClock(row);
      }
      if (rows.map((r)=>r['id']).toSet().length!=rows.length) throw const FormatException('Duplicate consultation');
      final nextCursor=response['next_before_id'];
      if (nextCursor!=null) _positive(nextCursor);
      Map<String,dynamic>? selected;
      String? detailRevision;
      if (previous!=null && rows.any((r)=>r['id']==previous['id'])) {
        final id=_positive(previous['id']);
        selected=_row(await _api.request('api/v1/chat/patient-communications/$id?sync=1',timeout:const Duration(seconds:4)));
        validateConsultationClock(selected);
        detailRevision=consultationSyncRevision(selected['refresh_revision']);
        if (!samePatientConsultation(rows.firstWhere((row) => row['id'] == id), selected)) {
          throw const FormatException('Consultation changed during refresh');
        }
        if (!samePatientConsultation(previous,selected)) throw const FormatException('Unverified consultation');
      }
      if (!await ChatFScreenProtection.verified()) throw StateError('Protection unavailable');
      await _api.check();
      if (!valid()) return;
      _consultationRetryAfter=null;
      if (_consultationPageRevision==pageRevision && _consultationDetailRevision==detailRevision &&
          (previous==null)==(selected==null) && (_notice==null || rows.isEmpty)) {
        return;
      }
      setState(() {
        _rows=[for(final row in rows) if(selected!=null && row['id']==selected['id']) selected else row];
        _selected=selected;
        _nextCursor=nextCursor as int?;
        _nextPage=response['has_next']==true;
        _consultationPageRevision=pageRevision;
        _consultationDetailRevision=detailRevision;
        _notice=null;
      });
    } on Object {
      if (valid()) {
        _consultationRetryAfter=DateTime.now().add(const Duration(seconds:15));
        setState(() {
          _rows=[]; _selected=null;
          _consultationPageRevision=null; _consultationDetailRevision=null;
          _notice='Consultation could not be reverified. Refresh the list before continuing.';
          _nextCursor=null; _nextPage=false;
        });
      }
    } finally {
      _refreshingConsultations=false;
    }
  }

  Future<void> _load({int? preservePatientId, bool preserveContacts = false}) async {
    if (!_current || _busy || !chatFStaged) return;
    final g = ++_generation;
    _consultationPageRevision=null; _consultationDetailRevision=null;
    setState(() {
      _busy = true;
      _rows = [];
      if (communicationWorkspaceStaged) {
        _nextCursor = null;
        _nextPage = false;
      }
      _selected = null;
      if (_section != 'contacts' || !preserveContacts) _chosen.clear();
      _groupLimit = null;
      _notice = null;
    });
    try {
      if (!await ChatFScreenProtection.verified()) {
        throw StateError('Native screen protection required');
      }
      final a = await _api.check();
      _user = a.userId;
      _clinic = a.clinicContextId;
      _role = a.role;
      if (widget.patientOnly && a.role != 'patient') {
        throw StateError('Patient scope required');
      }
      if (!widget.patientOnly && a.role == 'patient') {
        throw StateError('Staff workspace unavailable');
      }
      final response = _section == 'sessions' && widget.conversationId == null
          ? <String, dynamic>{'items': await _incomingAndAccepted()}
          : await _api.request('api/v1/chat/${_listPath()}');
      final items = response['items'];
      if (items is! List || items.length > 50) {
        throw const FormatException('Invalid page');
      }
      final rows = items.map(_row).toList();
      final syncRevision = _section == 'patient' ? consultationSyncRevision(response['refresh_revision']) : null;
      if (_section == 'patient') {
        if (rows.length > 30 || rows.map((r) => r['id']).toSet().length != rows.length) {
          throw const FormatException('Invalid consultation page');
        }
        for (final row in rows) {
          validateConsultationClock(row);
        }
      }
      final maximum = _section == 'contacts' ? chat01GroupLimit(response['max_group_participants']) : null;
      final next = response['next_before_id'];
      if (next != null) _positive(next);
      if (!await ChatFScreenProtection.verified()) {
        throw StateError('Native screen protection required');
      }
      await _api.check();
      if (_current && g == _generation) {
        setState(() {
          _rows = rows;
          _consultationPageRevision=syncRevision;
          _groupLimit = maximum;
          if (_section == 'contacts' && widget.initialStaffId != null) {
            _rows = rows.where((r) => r['staff_id'] == widget.initialStaffId).toList();
            _chosen.clear();
            final target = c8ProfileContact(_rows, widget.initialStaffId!, a.userId);
            if (target == null) _rows = [];
            if (target != null && maximum != null && maximum >= 2) _chosen.add(target);
          }
          if (maximum != null && _chosen.length + 1 > maximum) {
            _chosen.clear();
            _notice = 'Group limit changed; select staff again.';
          }
          if (_section == 'patient' && preservePatientId != null) {
            for (final row in rows) {
              if (row['id'] == preservePatientId) _selected = row;
            }
          }
          _nextCursor = next as int?;
          _nextPage = response['has_next'] == true;
          _busy = false;
          if (_rows.isEmpty) _notice = widget.initialStaffId != null ? 'Selected colleague not found on this eligible contact page. Search or check the next page.' : 'No authorized items returned.';
        });
      }
    } on ChatFUnconfirmed {
      if (_current && g == _generation) {
        setState(() {
          _busy = false;
          _notice = 'Server response unconfirmed or network timeout. Verify connection.';
        });
      }
    } on StateError catch (e) {
      if (_current && g == _generation) {
        setState(() {
          _busy = false;
          _notice = 'Protection check failed: ${e.message}';
        });
      }
    } on ChatFRejected catch (e) {
      if (_current && g == _generation) {
        setState(() {
          _busy = false;
          _notice = 'Server denied request (HTTP ${e.status}). Verify permissions.';
        });
      }
    } on ClinicChatSessionUnavailable {
      if (_current && g == _generation) {
        setState(() {
          _busy = false;
          _notice = 'Session expired or invalid. Please sign in again.';
        });
      }
    } on Object {
      if (_current && g == _generation) {
        setState(() {
          _busy = false;
          _notice = 'Collaboration could not be verified. Refresh the authorized list.';
        });
      }
    }
  }

  void _switch(String value) {
    if (!_canAct || value == _section || widget.initialStaffId != null || widget.fixedSection != null) return;
    setState(() {
      _section = value;
      _contactSearch.clear();
      _contactQuery = '';
      _page = 1;
      _cursor = null;
      _priorCursors.clear();
      _nextCursor = null;
      _nextPage = false;
      _title.clear();
      _ids.clear();
      _appointment.clear();
      _when.clear();
      _reason.clear();
    });
    unawaited(_load());
  }

  Future<bool> _confirm(String label, {String? details}) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(label),
          content: Text(
            details ?? 'Submit this action once to the clinic server? No offline replay or automatic retry.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Confirm'),
            ),
          ],
        ),
      ) ==
      true;
  Future<void> _write(
    String label,
    String path,
    Map<String, dynamic> body, {
    String? details,
    bool openConversation = false,
  }) async {
    if (!_canAct) return;
    final g = ++_generation;
    setState(() => _busy = true);
    try {
      final confirmed = await _confirm(label, details: details);
      if (!_current || g != _generation || !confirmed) return;
      if (!await ChatFScreenProtection.verified()) {
        throw StateError('Native protection lost');
      }
      final incomingDecision = _section == 'sessions' &&
          widget.conversationId == null &&
          _selected != null &&
          const ['accept', 'decline'].contains(body['action']);
      final result = incomingDecision
          ? await ChatGIncoming(_api).respond(_selected!, body['action'] as String)
          : await _api.request('api/v1/chat/$path', body: body);
      if (incomingDecision && body['action'] == 'accept') {
        if (!_current || g != _generation || result['status'] != 'open') {
          throw const ChatFUnconfirmed();
        }
        setState(() { _acceptedCall = _positive(result['id']); _rows = [result]; _selected = result; _busy = false; });
        return;
      }
      if (!_current || g != _generation) return;
      if (_section == 'invitations' && body['status'] == 'accepted') {
        final id = _positive(result['conversation_id']);
        if (result['clinic_id'] != _clinic || result['user_id'] != _user || result['status'] != 'accepted') throw const ChatFUnconfirmed();
        final verified = await widget.read.getConversation(id);
        await _api.check();
        if (!_current || g != _generation || verified.clinicId != _clinic) return;
        if (!await ChatFScreenProtection.verified()) throw StateError('Native protection lost');
        if (!_current || g != _generation || !mounted) return;
        await _feedback('Invitation accepted', 'The authorized conversation is now available.');
        await _api.check();
        if (!_current || g != _generation || !mounted) return;
        if (widget.returnConversationToInbox) { Navigator.of(context).pop<int>(id); return; }
        await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => ClinicChatTextConversationScreen(dataSource: widget.read, conversationId: id, realtimeEnabled: true)));
      }
      if (openConversation) {
        final id = _positive(result['id']);
        if (result['clinic_id'] != _clinic) throw const ChatFUnconfirmed();
        final verified = await widget.read.getConversation(id);
        await _api.check();
        if (!_current || g != _generation || verified.clinicId != _clinic) {
          return;
        }
        final outcome = c8CreationOutcome(result['creation_outcome']);
        if (!await ChatFScreenProtection.verified()) throw StateError('Native protection lost');
        if (!_current || g != _generation || !mounted) return;
        await _feedback(outcome == 'created' ? 'Conversation created' : 'Existing conversation',
            outcome == 'created' ? 'Invited colleagues must accept before viewing messages.' : 'Opening the existing authorized conversation. No duplicate was created.');
        await _api.check();
        if (!_current || g != _generation) return;
        if (widget.returnConversationToInbox && mounted) {
          Navigator.of(context).pop<int>(id);
          return;
        }
        if (mounted) {
          await Navigator.of(context).push<void>(
            MaterialPageRoute<void>(
              builder: (_) => ClinicChatTextConversationScreen(
                dataSource: widget.read,
                conversationId: id,
                realtimeEnabled: true,
              ),
            ),
          );
        }
      }
      if (_current && g == _generation) {
        _busy = false;
        final selected = _selected;
        await _load(
          preservePatientId: _section == 'patient' && selected != null
              ? (selected['id'] as int?)
              : null,
        );
      }
    } on ChatFRejected catch (e) {
      if (_current && g == _generation) {
        final message = c8RejectionMessage(e.status);
        setState(() {
          _rows = [];
          _selected = null;
          _notice = message;
        });
        await _feedback('Operation restricted', message);
      }
    } on Object {
      if (_current && g == _generation) {
        setState(() {
          _locked = true;
          _rows = [];
          _selected = null;
          _notice = 'Outcome unconfirmed. Do not resend. Reconcile with the clinic server.';
        });
      }
    } finally {
      if (_current && g == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _feedback(String title, String message) async {
    if (!_current) return;
    await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
      title: Text(title), content: Text(message),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
    ));
  }

  void _createGroup() {
    if (!_canAct || _groupLimit == null) return;
    try {
      final body = c8ConversationBody(group: _group, ids: _chosen, limit: _groupLimit!, title: _title.text);
      unawaited(_write('Create authorized conversation', 'conversations', body, openConversation: true));
    } on FormatException catch (e) {
      unawaited(_feedback('Review conversation', e.message));
    }
  }

  void _newSession() {
    try {
      if (widget.conversationId == null) return;
      final ids = _parseIds(_ids.text);
      final when = _when.text.trim();
      final reason = _reason.text.trim();
      unawaited(
        _write(
          'Invite staff to $_kind',
          'conversations/${widget.conversationId}/live-sessions',
          {
            'kind': _kind,
            'media_kind': _media,
            'invitee_ids': ids,
            'request_key': Uuid().v4(),
            if (_kind == 'meeting' && when.isNotEmpty) 'scheduled_time': when,
            if (_kind == 'meeting' && reason.isNotEmpty) 'agenda': reason,
          },
        ),
      );
    } on FormatException {
      setState(
        () =>
            _notice = 'Use distinct, positive authorized participant user IDs.',
      );
    }
  }

  void _newPatient() {
    try {
      final id = _positive(int.tryParse(_appointment.text.trim()));
      final ids = _parseIds(_ids.text, max: 6, empty: true);
      unawaited(
        _write(
          'Invite patient to consultation',
          'patient-communications/appointments/$id',
          {'media_kind': _media, 'clinician_user_ids': ids},
        ),
      );
    } on FormatException {
      setState(
        () => _notice =
            'Enter an authorized appointment and distinct clinician IDs.',
      );
    }
  }

  void _specialist(Map<String, dynamic> row) {
    try {
      final uid = _parseIds(_ids.text, max: 1).single;
      final date = DateTime.tryParse(_when.text.trim());
      final reason = _reason.text.trim();
      if (date == null ||
          !RegExp(r'(Z|[+-]\d{2}:\d{2})$').hasMatch(_when.text.trim()) ||
          !date.isAfter(DateTime.now()) ||
          reason.isEmpty ||
          reason.length > 500) {
        throw const FormatException('Expiry and reason required');
      }
      unawaited(
        _write(
          'Invite meeting-only specialist',
          'live-sessions/${row['id']}/specialists',
          {
            'target_user_id': uid,
            'expires_at': date.millisecondsSinceEpoch ~/ 1000,
            'reason': reason,
            'expected_version': row['version'],
          },
        ),
      );
    } on FormatException {
      setState(
        () => _notice =
            'Enter one specialist user ID, explicit expiry and reason.',
      );
    }
  }

  List<String> _actions(Map<String, dynamic> r) {
    final status = r['status'], mine = r['my_status'];
    if (_section == 'patient') {
      final role = r['my_role'];
      final waiting = PatientWaitingState.fromWire(r);
      return [
        if (role == 'patient' && status == 'invited') ...['consent', 'decline'],
        if (role == 'patient' && ['consented', 'open'].contains(status))
          'withdraw',
        if (role == 'clinician' &&
            mine == 'invited' &&
            ['invited', 'consented'].contains(status)) ...[
          'accept_invitation',
          'decline_invitation',
        ],
        if (role == 'host' && status == 'consented' && waiting.canStart) 'start',
        if (role == 'host' && ['invited', 'consented'].contains(status))
          'cancel',
        if (role == 'host' && status == 'open') 'end',
      ];
    }
    final host = r['creator_id'] == _user;
    if (!['scheduled', 'ringing', 'open'].contains(status)) return [];
    return [
      if (!host && mine == 'invited' &&
          (r['kind'] != 'call' || callStillRinging(r, DateTime.now().millisecondsSinceEpoch ~/ 1000))) ...['accept', 'decline'],
      if (!host && mine == 'accepted') 'leave',
      if (host && mine == 'accepted' && status == 'scheduled') 'start',
      if (host &&
          mine == 'accepted' &&
          ['scheduled', 'ringing'].contains(status))
        'cancel',
      if (host && mine == 'accepted' && status == 'open') 'end',
    ];
  }

  Widget _mediaChoice() => DropdownButton<String>(
    value: _media,
    items: const [
      DropdownMenuItem(value: 'audio', child: Text('Audio')),
      DropdownMenuItem(value: 'video', child: Text('Video')),
    ],
    onChanged: _canAct
        ? (v) {
            if (v != null) setState(() => _media = v);
          }
        : null,
  );
  Widget _field(
    TextEditingController controller,
    String label, {
    int max = 200,
  }) => TextField(
    controller: controller,
    enabled: _canAct,
    maxLength: max,
    decoration: InputDecoration(labelText: label),
  );
  Widget _details() {
    final row = _selected;
    if (_section == 'contacts') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${_chosen.length} selected · ${_groupLimit == null ? 'limit unavailable' : '${_groupLimit! - 1} additional staff allowed'}'),
          if (_chosen.isNotEmpty) TextButton(onPressed: _canAct ? () => setState(_chosen.clear) : null, child: const Text('Clear selected staff')),
          if (widget.initialStaffId == null)
            Wrap(spacing: 8, children: [
              ChoiceChip(label: const Text('Direct chat'), selected: !_group, onSelected: _canAct ? (_) => setState(() { _group = false; _chosen.clear(); }) : null),
              ChoiceChip(label: const Text('Group chat'), selected: _group, onSelected: _canAct ? (_) => setState(() { _group = true; _chosen.clear(); }) : null),
            ]),
          if (_group) _field(_title, 'Group title (required)'),
          FilledButton(
            onPressed: _canAct && _chosen.isNotEmpty && _groupLimit != null && _chosen.length + 1 <= _groupLimit! ? _createGroup : null,
            child: const Text('Create conversation'),
          ),
        ],
      );
    }
    if (_section == 'invitations') {
      return row == null
          ? const Text('Select an invitation.')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Invitation #${row['id']} · no message access before acceptance',
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final decision in ['accepted', 'declined'])
                      OutlinedButton(
                        onPressed: _canAct
                            ? () => _write(
                                'Invitation $decision',
                                'management/invitations/${row['id']}/respond',
                                {'status': decision},
                              )
                            : null,
                        child: Text(decision),
                      ),
                  ],
                ),
              ],
            );
    }
    if (row == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_section == 'sessions' && widget.conversationId != null) ...[
            const Text('Create staff call or meeting'),
            DropdownButton<String>(
              value: _kind,
              items: const [
                DropdownMenuItem(value: 'call', child: Text('Call')),
                DropdownMenuItem(value: 'meeting', child: Text('Meeting')),
              ],
              onChanged: _canAct
                  ? (v) {
                      if (v != null) setState(() => _kind = v);
                    }
                  : null,
            ),
            _mediaChoice(),
            _field(
              _ids,
              'Authorized conversation participant IDs (comma-separated)',
            ),
            if (_kind == 'meeting') ...[
              _field(_when, 'Optional ISO time with offset and seconds'),
              _field(_reason, 'Meeting agenda', max: 1000),
            ],
            FilledButton(
              onPressed: _canAct ? _newSession : null,
              child: const Text('Invite staff'),
            ),
          ] else if (_section == 'patient' && _role == 'doctor') ...[
            const Text('Create appointment-linked consultation'),
            _field(_appointment, 'Authorized appointment ID'),
            _field(_ids, 'Optional invited clinician IDs, maximum 6'),
            _mediaChoice(),
            FilledButton(
              onPressed: _canAct ? _newPatient : null,
              child: const Text('Invite patient'),
            ),
          ] else
            const Text('Select an authorized session.'),
        ],
      );
    }
    final patient = _section == 'patient';
    final base = patient ? 'patient-communications' : 'live-sessions';
    final clinicians = row['clinicians'];
    final consentNotice = row['consent_notice'];
    final canJoin =
        (!patient || PatientWaitingState.fromWire(row).canRequestAdmission) &&
        row['status'] == 'open' &&
        (row['my_status'] == 'accepted' ||
            (patient &&
                row['my_role'] == 'patient' &&
                row['my_status'] == 'open'));
    final named = clinicians is List
        ? clinicians
              .whereType<Map<String, dynamic>>()
              .map((c) => '${c['name']} (${c['role']})')
              .join(', ')
        : '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (patient) ...[
          PatientWaitingPanel(row: row, onRefresh: _canAct ? _refreshConsultation : null),
          const SizedBox(height: 16),
        ] else ...[
          CommunicationPanel(child: CommunicationHeading(
            icon: row['media_kind'] == 'video' ? Icons.videocam_outlined : Icons.call_outlined,
            title: row['kind'] == 'meeting' ? 'Staff meeting' : 'Staff call',
            subtitle: 'Authorized session #${row['id']} · ${row['status']}',
          )),
          const SizedBox(height: 16),
        ],
        Text(
          'Session #${row['id']}',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        Text(
          '${row['status']} · ${row['media_kind']} · version ${row['version']}',
        ),
        if (row['meeting_only'] == true)
          const Text(
            'Meeting-only access. No parent chart or conversation access.',
          ),
        if (row['agenda'] is String) Text(row['agenda'] as String),
        if (consentNotice is String) Text(consentNotice),
        if (named.isNotEmpty) Text('Named clinicians: $named'),
        const Text('Session state is not proof of connected media.'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final action in _actions(row))
              OutlinedButton(
                onPressed:
                    _canAct &&
                        (action != 'consent' ||
                            (consentNotice is String &&
                                named.isNotEmpty &&
                                row['consent_version'] == 1))
                    ? () => _write(
                        action.replaceAll('_', ' '),
                        '$base/${row['id']}/actions',
                        {
                          'action': action,
                          'expected_version': row['version'],
                          if (action == 'consent') 'consent_version': 1,
                        },
                        details: action == 'consent'
                            ? '$consentNotice\n\nClinicians: $named'
                            : null,
                      )
                    : null,
                child: Text(action.replaceAll('_', ' ')),
              ),
            FilledButton(
              onPressed: _canAct && canJoin
                  ? () async {
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => ChatFLiveRoom(
                            read: widget.read,
                            kind: patient ? 'patient' : 'staff',
                            sessionId: row['id'] as int,
                            video: row['media_kind'] == 'video',
                          ),
                        ),
                      );
                      if (_current) await _load();
                    }
                  : null,
              child: const Text('Open media room'),
            ),
          ],
        ),
        if (communicationWorkspaceStaged && !patient &&
            row['kind'] == 'meeting' && row['my_status'] == 'accepted')
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: OutlinedButton.icon(
              onPressed: _canAct ? () => _openMeeting(row['id'] as int) : null,
              icon: const Icon(Icons.groups_outlined),
              label: const Text('Open meeting workspace'),
            ),
          ),
        if (!patient &&
            row['kind'] == 'meeting' &&
            row['creator_id'] == _user &&
            ['scheduled', 'open'].contains(row['status'])) ...[
          const Divider(),
          if (rad01F3Staged && chatFStaged && _role == 'doctor' && row['status'] == 'open' && row['id'] is int)
            OutlinedButton(onPressed:!_canAct ? null : () async {
              final g = _generation;
              await context.push<void>('/rad01-f3/meeting/${row['id']}');
              if (mounted && _current && g == _generation) { await _load(); }
            }, child:const Text('Attach imaging reference')),
          const Text('Meeting-only specialist invitation'),
          _field(_ids, 'Specialist user ID'),
          _field(_when, 'Expiry ISO timestamp with offset'),
          _field(_reason, 'Clinical reason', max: 500),
          OutlinedButton(
            onPressed: _canAct ? () => _specialist(row) : null,
            child: const Text('Invite specialist'),
          ),
        ],
      ],
    );
  }

  Future<void> _openMeeting([int? id]) async {
    if (!_canAct || !chatFStaged || !communicationWorkspaceStaged || widget.patientOnly) {
      return;
    }
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => CaseMeetingWorkspace(read: widget.read, meetingId: id),
    ));
    if (_current) {
      await _load();
    }
  }

  bool get _pagedCollaboration => _section != 'sessions' || widget.conversationId != null;

  Widget _pageControls() => Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton(
            onPressed: _canAct
                ? () {
                    setState(() {
                      _page = 1;
                      _cursor = null;
                      _priorCursors.clear();
                    });
                    unawaited(_load(preserveContacts: _section == 'contacts'));
                  }
                : null,
            child: const Text('First / refresh'),
          ),
          if (communicationWorkspaceStaged && _pagedCollaboration)
            OutlinedButton(
              onPressed: _canAct && _page > 1 && _priorCursors.isNotEmpty ? () {
                setState(() {
                  _page--;
                  _cursor = _priorCursors.removeLast();
                });
                unawaited(_load(preserveContacts: _section == 'contacts'));
              } : null,
              child: const Text('Previous page'),
            ),
          if (communicationWorkspaceStaged && _pagedCollaboration)
            Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text('Page $_page')),
          if (!communicationWorkspaceStaged || _pagedCollaboration)
          OutlinedButton(
            onPressed: _canAct && (_nextPage || _nextCursor != null)
                ? () {
                    setState(() {
                      if (communicationWorkspaceStaged) {
                        _priorCursors.add(_cursor);
                      }
                      _page++;
                      _cursor = _nextCursor;
                    });
                    unawaited(_load(preserveContacts: _section == 'contacts'));
                  }
                : null,
            child: const Text('Next page'),
          ),
          if (_selected != null)
            TextButton(
              onPressed: _canAct
                  ? () => setState(() {
                      _generation++;
                      _consultationDetailRevision = null;
                      _selected = null;
                    })
                  : null,
              child: const Text('Clear selection'),
            ),
        ],
      );

  Widget _list({bool includeDetails = false, bool fixedPager = false}) => ChatLazyList(
    scrollKey: ValueKey('chat-perf-workspace-$_section-$_page'),
    header: [
      if (communicationWorkspaceStaged)
        CommunicationSectionTitle(switch (_section) {
          'contacts' => 'Eligible staff',
          'invitations' => 'Conversation invitations',
          'patient' => 'Consultation schedule',
          _ => 'Calls and meetings',
        }, subtitle: 'Authorized records · ${_rows.length} loaded'),
      if (_section == 'contacts') ...[
        TextField(controller: _contactSearch, enabled: _canAct, maxLength: 100, decoration: const InputDecoration(labelText: 'Search eligible staff'), onSubmitted: (_) { if (_canAct) { _page = 1; _priorCursors.clear(); _contactQuery = _contactSearch.text.trim(); unawaited(_load(preserveContacts: true)); } }),
        OutlinedButton(onPressed: _canAct ? () { _page = 1; _priorCursors.clear(); _contactQuery = _contactSearch.text.trim(); unawaited(_load(preserveContacts: true)); } : null, child: const Text('Search staff')),
      ],
    ],
    rowIds: [
      for (final row in _rows)
        'chat-perf-$_section-${_section == 'contacts' ? row['user_id'] : row['id']}',
    ],
    rowBuilder: (context, index) {
      final row = _rows[index];
      return _section == 'contacts' ?
          CheckboxListTile(
            value: _chosen.contains(row['user_id']),
            title: Text('${row['name']}'),
            subtitle: Text('${row['role']} · #${row['user_id']}'),
            onChanged: _canAct && _groupLimit != null && (_chosen.contains(row['user_id']) || (_group ? _chosen.length + 1 < _groupLimit! : _groupLimit! >= 2))
                ? (v) => setState(() {
                    final id = row['user_id'] as int;
                    if (v == true && (_group ? _chosen.length + 1 < _groupLimit! : _groupLimit! >= 2)) {
                      if (!_group) _chosen.clear();
                      _chosen.add(id);
                    } else if (v != true) {
                      _chosen.remove(id);
                    }
                  })
                : null,
          )
        : ListTile(
            key: ValueKey('communication-session-${row['id']}'),
            leading: Icon(row['media_kind'] == 'video' ? Icons.videocam_outlined : Icons.call_outlined),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
            selected: identical(row, _selected),
            title: Text(
              '${row['kind'] ?? (_section == 'invitations' ? 'Invitation' : 'Consultation')} #${row['id']}',
            ),
            subtitle: Text(
              '${row['status']} · ${row['media_kind'] ?? row['conversation_type'] ?? ''}',
            ),
            onTap: _canAct
                ? () => setState(() {
                    _generation++;
                    _consultationDetailRevision = null;
                    _selected = row;
                    _ids.clear();
                    _when.clear();
                    _reason.clear();
                  })
                : null,
          );
    },
    footer: [
      const SizedBox(height: 12),
      if (!fixedPager) _pageControls(),
      if (includeDetails) ...[
        const SizedBox(height: 16),
        if (communicationWorkspaceStaged)
          CommunicationSectionTitle(_section == 'contacts' ? 'Conversation setup' : 'Session details'),
        CommunicationPanel(child: _details()),
      ],
    ],
  );
  @override
  Widget build(BuildContext context) => communicationWorkspaceFrame(context, Scaffold(
    appBar: AppBar(
      title: Text(
        widget.patientOnly ? 'My consultations' : switch (widget.fixedSection) {
          'sessions' => 'Calls and meetings',
          'invitations' => 'Invitations',
          'patient' => 'Patient consultations',
          _ => communicationWorkspaceStaged ? 'Communication & telemedicine' : 'Communication center',
        },
      ),
      actions: [
        if (chatFStaged && communicationWorkspaceStaged && !widget.patientOnly &&
            widget.conversationId == null && _section == 'sessions' &&
            widget.initialStaffId == null)
          TextButton.icon(
            onPressed: _canAct ? () => _openMeeting() : null,
            icon: const Icon(Icons.event_available_outlined),
            label: const Text('Meeting invitations'),
          ),
        if (chatFStaged && !widget.patientOnly && widget.conversationId == null && _role == 'admin')
          TextButton.icon(onPressed: _canAct ? () async {
            await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => Chat01ManagementScreen(read: widget.read)));
            if (_current) await _load();
          } : null, icon: const Icon(Icons.settings_outlined), label: const Text('Chat settings')),
      ],
    ),
    body: !chatFStaged
        ? const Center(child: Text('Staged collaboration is disabled.'))
        : LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 850;
              return Column(
                children: [
                  if (!widget.patientOnly && widget.conversationId == null && widget.initialStaffId == null && widget.fixedSection == null)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Wrap(
                        spacing: 8,
                        children: [
                          for (final entry in const {
                            'sessions': 'Calls and meetings',
                            'contacts': 'Staff contacts',
                            'invitations': 'Invitations',
                            'patient': 'Patient consultations',
                          }.entries)
                            ChoiceChip(
                              label: Text(entry.value),
                              selected: _section == entry.key,
                              onSelected: _canAct
                                  ? (_) => _switch(entry.key)
                                  : null,
                            ),
                        ],
                      ),
                      ),
                    ),
                  if (!widget.patientOnly && widget.conversationId == null &&
                      (ambulanceOperationalStaged ? operationalRoles.contains(_role) : AmbulanceCallWorkspace.hasRole(_role)))
                    TextButton(
                      onPressed: _canAct ? () async {
                        await Navigator.of(context).push<void>(MaterialPageRoute<void>(
                          builder: (_) => ambulanceOperationalStaged ? OperationalAmbulanceWorkspace(read: widget.read) : AmbulanceCallWorkspace(read: widget.read),
                        ));
                        if (_current) await _load();
                      } : null,
                      child: Text(communicationWorkspaceStaged ? 'Open ambulance workspace' : 'Ambulance communications'),
                    ),
                  if (_busy) const LinearProgressIndicator(),
                  if (_notice != null)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        _notice!,
                        key: const ValueKey('chat-f-notice'),
                      ),
                    ),
                  if (_locked) const Text('Writes locked for this workspace.'),
                  Expanded(
                    child: wide
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: constraints.maxWidth * 0.37,
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: CommunicationPanel(child: communicationWorkspaceStaged && constraints.maxHeight >= 620
                                    ? Column(children: [
                                        Expanded(child: _list(fixedPager: true)),
                                        const Divider(height: 1),
                                        _pageControls(),
                                      ])
                                    : _list()),
                                ),
                              ),
                              const VerticalDivider(),
                              Expanded(
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(16),
                                  child: CommunicationPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                    if (communicationWorkspaceStaged)
                                      CommunicationSectionTitle(_section == 'contacts' ? 'Conversation setup' : 'Session details'),
                                    _details(),
                                  ])),
                                ),
                              ),
                            ],
                          )
                        : Padding(
                            padding: const EdgeInsets.all(12),
                            child: CommunicationPanel(child: _list(includeDetails: true)),
                          ),
                  ),
                ],
              );
            },
          ),
  ));
}
