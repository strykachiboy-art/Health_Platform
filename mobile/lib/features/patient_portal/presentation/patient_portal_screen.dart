import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';

import 'package:clinic_system_pro/features/patient_portal/data/patient_portal_remote_data_source.dart';

import 'patient_portal_service_screens.dart';
import 'patient_identity_panel.dart';
import 'patient_portal_layout.dart';
import 'package:clinic_system_pro/features/blood_bank/data/blood_bank_source.dart';
import 'package:clinic_system_pro/features/blood_bank/presentation/patient_released_transfusion_entry.dart';
import '../data/live01_booking_policy.dart';
import 'package:clinic_system_pro/features/printing/data/print_tools_remote.dart';
import 'package:clinic_system_pro/features/printing/presentation/document_history_screen.dart';

/// Patient-specific, owned-data portal. Server authorization is authoritative.
/// Neither queued mutations nor arbitrary patient IDs are supported here.
class PatientPortalScreen extends StatefulWidget {
  const PatientPortalScreen({
    super.key,
    required this.source,
    this.onOpenLabResults,
    this.onOpenRadiologyCopies,
    this.onOpenConsultations,
    this.onOpenAppointmentWorkspace,
    this.transfusionSource,
    this.onOpenTransfusions,
    this.onOpenSection,
    this.onOpenIntegratedRadiology,
    this.onOpenNotifications,
    this.onOpenAccount,
    this.onOpenAppHome,
    this.onOpenSession,
  });

  final PatientPortalDataSource source;
  final Future<void> Function()? onOpenLabResults;
  final Future<void> Function()? onOpenRadiologyCopies;
  final Future<void> Function()? onOpenConsultations;
  final Future<void> Function()? onOpenAppointmentWorkspace;
  final BloodBankSource? transfusionSource;
  final Future<void> Function()? onOpenTransfusions;
  final Future<void> Function(String section)? onOpenSection;
  final Future<void> Function()? onOpenIntegratedRadiology;
  final VoidCallback? onOpenNotifications, onOpenAccount, onOpenAppHome, onOpenSession;

  @override
  State<PatientPortalScreen> createState() => _PatientPortalScreenState();
}

class _PatientPortalScreenState extends State<PatientPortalScreen> {
  PatientPortalView? _view;
  bool _loading = true;
  bool _saving = false;
  bool _writeAttempted = false;
  String? _message;
  int _generation = 0;
  int? _staffId;
  DateTime? _date;
  TimeOfDay? _time;
  String _type = 'in_person';
  Timer? _eligibilityTimer;
  PatientCareArea _careArea = PatientCareArea.home;
  final _careStorage = PageStorageBucket();
  final _attemptedCareMessages = <int>{};

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _eligibilityTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && _view != null && !_loading && !_saving) setState(() {});
    });
  }

  @override
  void dispose() {
    _eligibilityTimer?.cancel();
    _generation++;
    _view = null;
    super.dispose();
  }

  Future<void> _refresh() async {
    final generation = ++_generation;
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _message = null;
      _view = null;
    });
    try {
      final view = await widget.source.load();
      if (!mounted || generation != _generation) {
        return;
      }
      setState(() {
        _view = view;
        _loading = false;
        final eligible = _eligible(view);
        final matches = eligible.where((row) => row['id'] == _staffId);
        if (matches.length != 1) {
          _staffId = null;
          _type = 'in_person';
        } else {
          final types = patientClinicianVisitTypes(matches.single);
          if (!types.contains(_type)) _type = types.first;
        }
      });
    } on ApiException catch (error) {
      if (!mounted || generation != _generation) {
        return;
      }
      setState(() {
        _loading = false;
        _view = null;
        _message =
            error.statusCode == 409 &&
                error.serverCode == 'PATIENT_ENROLLMENT_REQUIRED'
            ? 'Clinical enrollment is pending. Please contact your clinic to link your patient profile.'
            : 'Personal records unavailable. Check enrollment and session, then refresh.';
      });
    } on Object {
      if (!mounted || generation != _generation) {
        return;
      }
      setState(() {
        _loading = false;
        _view = null;
        _message = 'Personal records unavailable. Check enrollment and session, then refresh.';
      });
    }
  }

  List<Map<String, dynamic>> _eligible(PatientPortalView view) {
    final counts = <int, int>{};
    for (final row in view.clinicians) {
      final id = row['id'];
      if (id is int && id > 0) counts[id] = (counts[id] ?? 0) + 1;
    }
    return view.clinicians.where((row) => counts[row['id']] == 1 &&
        row['name'] is String && (row['name'] as String).trim().isNotEmpty &&
        patientClinicianVisitTypes(row).isNotEmpty).toList(growable: false);
  }

  List<String> _typesFor(PatientPortalView view) {
    final rows = _eligible(view).where((row) => row['id'] == _staffId);
    return rows.length == 1 ? patientClinicianVisitTypes(rows.single) : patientVisitTypes;
  }

  String _newKey() {
    final random = Random.secure();
    final bytes = List<int>.generate(24, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  Future<void> _chooseDate() async {
    final today = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: today.add(const Duration(days: 1)),
      firstDate: today,
      lastDate: today.add(const Duration(days: 90)),
    );
    if (date == null || !mounted) {
      return;
    }
    setState(() {
      _date = date;
    });
  }

  Future<void> _chooseTime() async {
    final time = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 10, minute: 0),
    );
    if (time == null || !mounted) {
      return;
    }
    setState(() {
      _time = time;
    });
  }

  DateTime? get _requestedStart {
    final date = _date;
    final time = _time;
    if (date == null || time == null) return null;
    return DateTime(date.year, date.month, date.day, time.hour, time.minute).toUtc();
  }

  String? _bookingBlock(PatientPortalView view) {
    if (_saving) return 'A request is being submitted.';
    if (_writeAttempted) return 'Previous request outcome is unconfirmed. Review My appointments and contact the clinic if uncertain. Do not submit a duplicate.';
    if (_eligible(view).isEmpty) return 'No eligible clinician is available.';
    if (!_eligible(view).any((row) => row['id'] == _staffId)) return 'Choose an eligible clinician.';
    if (!_typesFor(view).contains(_type)) return 'Choose an eligible visit type.';
    final start = _requestedStart;
    if (start == null) return 'Choose both a date and a time.';
    return live01BookingTimeError(start, DateTime.now().toUtc());
  }

  bool _canCancel(int id) {
    final matches = _view?.appointments.where((item) => item['id'] == id).toList();
    return matches != null && matches.length == 1 &&
        live01PatientCanCancel(matches.single, DateTime.now().toUtc());
  }

  Future<void> _book() async {
    if (_saving ||
        _writeAttempted ||
        _staffId == null ||
        _date == null ||
        _time == null) {
      return;
    }
    final selectedView = _view;
    if (selectedView == null || _bookingBlock(selectedView) != null) {
      return;
    }
    final generation = _generation;
    final staffId = _staffId!;
    final appointmentType = _type;
    final start = _requestedStart!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Submit appointment request?'),
        content: const Text(
          'This is a requested time, not a verified available slot. The clinic must confirm your appointment.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Back'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Submit request'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || generation != _generation ||
        staffId != _staffId || appointmentType != _type || _saving || _writeAttempted ||
        !identical(_view, selectedView) || _requestedStart != start ||
        _bookingBlock(selectedView) != null) {
      return;
    }
    setState(() {
      _saving = true;
      _writeAttempted = true;
      _message = null;
    });
    try {
      await widget.source.book(
        staffId: staffId,
        startUtc: start,
        appointmentType: appointmentType,
        idempotencyKey: _newKey(),
      );
      if (!mounted) {
        return;
      }
      // Server returned an appointment ID with scheduled status.
      // Clinic confirmation remains distinct from appointment creation.
      await _refresh();
      if (mounted) {
        setState(() {
          _saving = false;
          _writeAttempted = false;
          _message =
              'Request recorded by the server. Await clinic confirmation.';
        });
      }
    } on Object {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _message = 'Booking outcome is unconfirmed. Refresh My appointments before starting a NEW request. Do not retry this submission blindly.';
      });
    }
  }

  Future<void> _cancel(int id) async {
    if (_saving || _writeAttempted || !_canCancel(id)) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel this request?'),
        content: const Text(
          'Only eligible unconfirmed requests can be cancelled here. Confirmed appointments require contacting the clinic.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep appointment'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Cancel request'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _saving || _writeAttempted || !_canCancel(id)) {
      return;
    }
    setState(() {
      _saving = true;
      _writeAttempted = true;
      _message = null;
    });
    try {
      await widget.source.cancel(id);
      if (!mounted) {
        return;
      }
      await _refresh();
      if (mounted) {
        setState(() {
          _saving = false;
          _writeAttempted = false;
          _message = 'Cancellation confirmed by the server.';
        });
      }
    } on Object {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _message = 'Cancellation outcome is uncertain or not permitted. Refresh records or contact the clinic. Do not retry blindly.';
      });
    }
  }

  String _display(Object? value) =>
      value is String && value.isNotEmpty ? value : 'Not specified';

  Widget _group(
    String title,
    List<Map<String, dynamic>> rows,
    Widget Function(Map<String, dynamic>) tile, {String? historyKind}
  ) {
    final source = widget.source;
    final dashboard = source is BackendPatientPortalDataSource ? source.dashboard : null;
    final guard = dashboard?.sessionNavigationGuard;
    final tools = dashboard != null && guard != null
        ? PrintToolsRemote(api: dashboard.apiClient, guard: guard, loadSession: dashboard.loadSession)
        : null;
    final content = <Widget>[
            if (rows.isEmpty)
              const Text('No records returned for this patient.'),
            for (final item in rows) ...[
              tile(item),
              if (tools != null && tools.staging && historyKind != null && item['id'] is int && (item['id'] as int) > 0)
                DocumentHistoryButton(source: tools, kind: historyKind,
                  recordId: item['id'] as int, patient: true, enabled: !_saving),
            ],
    ];
    if (patientPortalWorkspaceStaged) {
      return PatientCarePanel(title: title, children: content);
    }
    return Card(child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        ...content,
      ]),
    ));
  }

  Widget _appointments(PatientPortalView view) =>
    _group(
      'My appointments',
      view.appointments,
      (item) => ListTile(
        title: Text(
          'Appointment #${item['id']} · ${_display(item['status'])}',
        ),
        subtitle: Text(
          '${_display(item['scheduled_start'])}\n${_display(item['appointment_type'])}',
        ),
        isThreeLine: true,
        trailing:
            live01PatientCanCancel(item, DateTime.now().toUtc()) &&
                !_saving && !_writeAttempted
            ? TextButton(
                onPressed: () =>
                    unawaited(_cancel(item['id'] as int)),
                child: const Text('Cancel request'),
              )
            : null,
      ),
      historyKind: 'appointment',
    );

  Widget _bookingForm(PatientPortalView view) =>
    Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Request an appointment',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const Text(
              'Available times have not been independently confirmed. Your request is checked by the clinic backend. Booking date/time uses this device’s local timezone; verify the UTC time before submitting.',
            ),
            const SizedBox(height: 10),
            if (_eligible(view).isEmpty)
              const Text(
                'No available clinician is listed for your clinic.',
              ),
            if (_eligible(view).isNotEmpty)
              DropdownButtonFormField<int>(
                key: const ValueKey('s12-clinician'),
                isExpanded: true,
                initialValue: _staffId,
                decoration: const InputDecoration(
                  labelText: 'Choose clinician',
                ),
                items: [
                  for (final c in _eligible(view))
                    DropdownMenuItem(
                      value: c['id'] as int,
                      child: Text(patientClinicianLabel(c), overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (value) => setState(() {
                        _staffId = value;
                        final types = _typesFor(view);
                        if (!types.contains(_type)) _type = types.first;
                      }),
              ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              key: ValueKey('win07-visit-type-$_staffId-$_type'),
              initialValue: _type,
              decoration: const InputDecoration(
                labelText: 'Visit type',
              ),
              items: [
                for (final type in _typesFor(view))
                  DropdownMenuItem(
                    value: type,
                    child: Text(switch (type) {
                      'in_person' => 'In person',
                      'telemedicine' => 'Telemedicine',
                      _ => 'Follow-up',
                    }),
                  ),
              ],
              onChanged: _saving
                  ? null
                  : (v) => setState(() {
                      _type = v ?? 'in_person';
                    }),
            ),
            Wrap(
              spacing: 10,
              children: [
                OutlinedButton(
                  onPressed: _saving ? null : _chooseDate,
                  child: Text(
                    _date == null
                        ? 'Choose date'
                        : '${_date!.year}-${_date!.month}-${_date!.day}',
                  ),
                ),
                OutlinedButton(
                  onPressed: _saving ? null : _chooseTime,
                  child: Text(
                    _time == null
                        ? 'Choose time'
                        : _time!.format(context),
                  ),
                ),
              ],
            ),
            if (_requestedStart != null) Text('Requested UTC time: ${_requestedStart!.toIso8601String()}'),
            if (_bookingBlock(view) case final String reason)
              Text(reason, key: const ValueKey('live01-booking-block-reason')),
            FilledButton(
              key: const ValueKey('s12-book'),
              onPressed: _bookingBlock(view) == null
                  ? () => unawaited(_book()) : null,
              child: Text(
                _saving
                    ? 'Submitting...'
                    : 'Submit appointment request',
              ),
            ),
          ],
        ),
      ),
    );

  Widget _prescriptions(PatientPortalView view) =>
    _group(
      'My prescriptions',
      view.prescriptions,
      (item) => ListTile(
        leading: const Icon(Icons.medication_outlined),
        title: Text('Prescription #${item['id']}'),
        trailing:
            item['id'] is int &&
                widget.source is PatientPortalServiceActions
            ? const Icon(Icons.chevron_right)
            : null,
        onTap:
            item['id'] is int &&
                widget.source is PatientPortalServiceActions
            ? () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => PatientPrescriptionDetailPage(
                    actions:
                        widget.source
                            as PatientPortalServiceActions,
                    recordId: item['id'] as int,
                  ),
                ),
              )
            : null,
        subtitle: Text(
          'Status: ${_display(item['status'])} · Issued: ${_display(item['issued_at'])}',
        ),
      ),
      historyKind: 'prescription_record',
    );

  Widget _invoices(PatientPortalView view) =>
    _group(
      'My invoices',
      view.invoices,
      (item) => ListTile(
        leading: const Icon(Icons.receipt_long_outlined),
        title: Text(_display(item['invoice_number'])),
        trailing:
            item['id'] is int &&
                widget.source is PatientPortalServiceActions
            ? const Icon(Icons.chevron_right)
            : null,
        onTap:
            item['id'] is int &&
                widget.source is PatientPortalServiceActions
            ? () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => PatientInvoiceDetailPage(
                    actions:
                        widget.source
                            as PatientPortalServiceActions,
                    recordId: item['id'] as int,
                  ),
                ),
              )
            : null,
        subtitle: Text(
          'Status: ${_display(item['status'])} · Due: ${_display(item['due_date'])}\n'
          'Total: ${_display(item['total_amount'])} ${_display(item['currency'])} · '
          'Paid: ${_display(item['amount_paid'])}',
        ),
        isThreeLine: true,
      ),
      historyKind: 'invoice',
    );



  VoidCallback? _action(Future<void> Function()? action) =>
      action == null || _saving ? null : () => unawaited(action());

  void _selectCare(PatientCareArea area) {
    if (!_saving && _careArea != area) {
      setState(() => _careArea = area);
    }
  }

  Widget _releasedRecords(PatientPortalView view) => PatientCarePanel(
    title: 'Released results',
    subtitle: 'Records your clinic has made available to you.',
    children: [
      if (widget.onOpenLabResults != null)
        ListTile(
          contentPadding: EdgeInsets.zero,
          key: const ValueKey('patient-portal-lab-results'),
          leading: const Icon(Icons.science_outlined),
          title: const Text('Laboratory results'),
          trailing: const Icon(Icons.chevron_right),
          onTap: _action(widget.onOpenLabResults),
        ),
      if (widget.onOpenRadiologyCopies != null)
        ListTile(
          contentPadding: EdgeInsets.zero,
          key: const ValueKey('patient-portal-radc-copies'),
          leading: const Icon(Icons.description_outlined),
          title: const Text('Staged radiology copies'),
          trailing: const Icon(Icons.chevron_right),
          onTap: _action(widget.onOpenRadiologyCopies),
        ),
      if (widget.onOpenIntegratedRadiology != null)
        ListTile(
          contentPadding: EdgeInsets.zero,
          key: const ValueKey('ui22-integrated-radiology'),
          leading: const Icon(Icons.monitor_heart_outlined),
          title: const Text('Integrated staged imaging copies'),
          trailing: const Icon(Icons.chevron_right),
          onTap: _action(widget.onOpenIntegratedRadiology),
        ),
      if (widget.transfusionSource != null && widget.onOpenTransfusions != null && view.patientId != null)
        PatientReleasedTransfusionEntry(
          key: ValueKey('released-transfusions-${view.patientId}'),
          source: widget.transfusionSource!,
          onOpen: widget.onOpenTransfusions!,
        ),
      if (widget.onOpenLabResults == null && widget.onOpenRadiologyCopies == null &&
          widget.onOpenIntegratedRadiology == null &&
          (widget.transfusionSource == null || widget.onOpenTransfusions == null || view.patientId == null))
        const Text('No released-result service is available in this session.'),
    ],
  );

  List<Map<String, dynamic>> _upcoming(PatientPortalView view) {
    final now = DateTime.now().toUtc();
    final entries = <(DateTime, Map<String, dynamic>)>[];
    for (final row in view.appointments) {
      if (row['status'] != 'confirmed' && row['status'] != 'scheduled') {
        continue;
      }
      final raw = row['scheduled_start'];
      final at = raw is String ? DateTime.tryParse(raw) : null;
      if (at != null && at.toUtc().isAfter(now)) {
        entries.add((at, row));
      }
    }
    entries.sort((a, b) => a.$1.compareTo(b.$1));
    return entries.map((entry) => entry.$2).toList(growable: false);
  }

  Widget _home(PatientPortalView view) {
    final upcoming = _upcoming(view);
    final next = upcoming.isEmpty ? null : upcoming.first;
    final scheme = Theme.of(context).colorScheme;
    return PatientCareColumns(
      primary: PatientCareStack(children: [
        PatientCarePanel(title: 'Next visit', children: [
          if (next == null)
            const Text('No upcoming visit in your recent appointment records.')
          else ...[
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 46, height: 46,
                decoration: BoxDecoration(color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(10)),
                child: Icon(Icons.event_available_outlined,
                  color: scheme.onPrimaryContainer),
              ),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_display(next['scheduled_start']),
                    style: Theme.of(context).textTheme.titleMedium),
                  Text(_display(next['appointment_type']).replaceAll('_', ' ')),
                  Text(next['status'] == 'confirmed' ? 'Confirmed by the clinic' :
                    'Requested time · awaiting clinic confirmation'),
                ])),
            ]),
          ],
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: _saving ? null : () => _selectCare(PatientCareArea.visits),
              icon: Icon(next == null ? Icons.add : Icons.calendar_month_outlined),
              label: Text(next == null ? 'Request a visit' : 'View visits'),
            ),
            if (widget.onOpenConsultations != null)
              OutlinedButton.icon(
                key: const ValueKey('chat-f-patient-consultations'),
                onPressed: _action(widget.onOpenConsultations),
                icon: const Icon(Icons.video_call_outlined),
                label: const Text('My consultations'),
              ),
          ]),
        ]),
        PatientCarePanel(
          title: 'My records',
          subtitle: 'Prescriptions and clinic-authorized results.',
          children: [
            ListTile(contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.medication_outlined),
              title: const Text('Recent prescriptions'),
              subtitle: Text('${view.prescriptions.length} returned'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _selectCare(PatientCareArea.records)),
            ListTile(contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.folder_open_outlined),
              title: const Text('Released results'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _selectCare(PatientCareArea.records)),
          ],
        ),
      ]),
      secondary: PatientCareStack(children: [
        PatientCarePanel(title: 'Billing', subtitle: 'Review invoices and recorded payments.',
          children: [
            if (view.invoices.isEmpty) const Text('No recent invoices returned.')
            else
              for (final row in view.invoices.take(2))
                ListTile(contentPadding: EdgeInsets.zero,
                  title: Text(_display(row['invoice_number'])),
                  subtitle: Text('${_display(row['status'])} · ${_display(row['total_amount'])} ${_display(row['currency'])}')),
            TextButton(onPressed: _saving ? null : () => _selectCare(PatientCareArea.billing),
              child: const Text('View my invoices')),
          ],
        ),
        PatientCarePanel(title: 'Care messages', children: [
          const Text('Open conversations your clinic has authorized.'),
          const SizedBox(height: 8),
          OutlinedButton.icon(onPressed: _saving ? null : () => _selectCare(PatientCareArea.messages),
            icon: const Icon(Icons.forum_outlined), label: const Text('Open messages')),
        ]),
        PatientCarePanel(title: 'My profile', children: [PatientIdentityPanel(view: view)]),
      ]),
    );
  }

  Widget _stagedPage(PatientPortalView view) {
    final area = _careArea;
    if (area == PatientCareArea.messages && widget.source is PatientPortalServiceActions) {
      return PatientCareMessagesPage(
        key: const ValueKey('ui22-care-messages'),
        actions: widget.source as PatientPortalServiceActions, embedded: true,
        attemptedConversationIds: _attemptedCareMessages,
      );
    }
    final title = switch (area) {
      PatientCareArea.home => 'Welcome, ${view.name}',
      PatientCareArea.visits => 'My visits',
      PatientCareArea.records => 'My records',
      PatientCareArea.billing => 'Billing & invoices',
      PatientCareArea.messages => 'Care messages',
    };
    final description = switch (area) {
      PatientCareArea.home => 'Your care, appointments and personal records in one place.',
      PatientCareArea.visits => 'Manage your own appointments and request a preferred time.',
      PatientCareArea.records => 'View prescriptions and records released to your profile.',
      PatientCareArea.billing => 'Review recent invoices. Payments are verified by the clinic.',
      PatientCareArea.messages => 'Only approved patient-care conversations are available.',
    };
    return PageStorage(bucket: _careStorage, child: LayoutBuilder(builder: (context, bounds) {
      final theme = Theme.of(context);
      return ListView(
        key: PageStorageKey('ui22-${area.name}-scroll'),
        padding: EdgeInsets.all(bounds.maxWidth < 600 ? 14 : 24),
        children: [
          Text(title, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 5),
          Text(description, style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant)),
          if (_message != null) ...[
            const SizedBox(height: 12),
            PatientCarePanel(title: 'Notice', children: [Text(_message!)]),
          ],
          const SizedBox(height: 18),
          switch (area) {
            PatientCareArea.home => _home(view),
            PatientCareArea.visits => PatientCareColumns(
              primary: PatientCareStack(children: [
                _appointments(view),
                if (widget.onOpenAppointmentWorkspace != null)
                  OutlinedButton.icon(onPressed: _action(widget.onOpenAppointmentWorkspace),
                    icon: const Icon(Icons.event_note_outlined),
                    label: const Text('Search and manage all my appointments')),
                if (widget.onOpenConsultations != null)
                  OutlinedButton.icon(onPressed: _action(widget.onOpenConsultations),
                    icon: const Icon(Icons.video_call_outlined),
                    label: const Text('My audio and video consultations')),
              ]),
              secondary: _bookingForm(view),
            ),
            PatientCareArea.records => PatientCareColumns(
              primary: _prescriptions(view),
              secondary: _releasedRecords(view),
            ),
            PatientCareArea.billing => _invoices(view),
            PatientCareArea.messages => PatientCarePanel(
              title: 'Care messages', children: [
                const Text('No authorized messaging service is available in this session.'),
                if (widget.onOpenSection != null)
                  TextButton(onPressed: _saving ? null :
                    () => unawaited(widget.onOpenSection!('messages')),
                    child: const Text('Check my care messages')),
              ]),
          },
          const SizedBox(height: 18),
          Text('Only your own clinic-authorized records are shown. Lists contain up to 30 recent records.',
            style: theme.textTheme.bodySmall),
        ],
      );
    }));
  }

  Widget _stagedWorkspace(PatientPortalView? view) => PatientCareShell(
    area: _careArea,
    busy: _saving || _loading,
    onArea: _selectCare,
    onRefresh: () => unawaited(_refresh()),
    onNotifications: widget.onOpenNotifications,
    onAccount: widget.onOpenAccount,
    onAppHome: widget.onOpenAppHome,
    onSession: widget.onOpenSession,
    body: _loading ? const Center(child: CircularProgressIndicator()) :
      view == null ? Center(child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(_message ?? 'Unable to load patient portal.'),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: () => unawaited(_refresh()), child: const Text('Retry')),
        ]),
      )) : _stagedPage(view),
  );

  @override
  Widget build(BuildContext context) {
    final view = _view;
    if (patientPortalWorkspaceStaged) {
      return _stagedWorkspace(view);
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('My care'),
        actions: [
          if (widget.onOpenConsultations != null)
            IconButton(
              tooltip: 'My audio and video consultations',
              key: const ValueKey('chat-f-patient-consultations'),
              onPressed: _saving
                  ? null
                  : () => unawaited(widget.onOpenConsultations!()),
              icon: const Icon(Icons.video_call_outlined),
            ),
          IconButton(
            tooltip: 'Refresh my records',
            onPressed: _saving ? null : () => unawaited(_refresh()),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : view == null
          ? Center(child: Text(_message ?? 'Unable to load patient portal.'))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(
                  'Welcome, ${view.name}',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 4),
                PatientIdentityPanel(view: view),
                const SizedBox(height: 8),
                const Text(
                  'Only your own clinic-authorized records are available. Booking requests are not confirmed visits. Lists show at most 30 recent records each.',
                ),
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(_message!),
                  ),
                const SizedBox(height: 12),
                if (widget.transfusionSource != null && widget.onOpenTransfusions != null && view.patientId != null)
                  PatientReleasedTransfusionEntry(
                    key: ValueKey('released-transfusions-${view.patientId}'),
                    source: widget.transfusionSource!, onOpen: widget.onOpenTransfusions!),
                if (widget.onOpenRadiologyCopies != null)
                  OutlinedButton.icon(
                    key: const ValueKey('patient-portal-radc-copies'),
                    onPressed: _saving
                        ? null
                        : () => unawaited(widget.onOpenRadiologyCopies!()),
                    icon: const Icon(Icons.description_outlined),
                    label: const Text('My staged radiology copies'),
                  ),
                if (widget.onOpenLabResults != null)
                  OutlinedButton.icon(
                    key: const ValueKey('patient-portal-lab-results'),
                    onPressed: _saving
                        ? null
                        : () => unawaited(widget.onOpenLabResults!()),
                    icon: const Icon(Icons.science_outlined),
                    label: const Text('My Lab Results'),
                  ),
                if (widget.onOpenAppointmentWorkspace != null)
                  FilledButton.icon(
                    onPressed: _saving ? null : () => unawaited(widget.onOpenAppointmentWorkspace!()),
                    icon: const Icon(Icons.event_note_outlined),
                    label: const Text('Search and manage all my appointments'),
                  ),
                _appointments(view),
                _bookingForm(view),
                if (widget.onOpenSection != null) ...[
                  OutlinedButton.icon(
                    onPressed: _saving ? null : () => unawaited(widget.onOpenSection!('prescriptions')),
                    icon: const Icon(Icons.medication_outlined), label: const Text('Browse all my prescriptions')),
                  OutlinedButton.icon(
                    onPressed: _saving ? null : () => unawaited(widget.onOpenSection!('billing')),
                    icon: const Icon(Icons.receipt_long_outlined), label: const Text('Browse all my invoices')),
                  OutlinedButton.icon(
                    key: const ValueKey('s13-care-messages'),
                    onPressed: _saving ? null : () => unawaited(widget.onOpenSection!('messages')),
                    icon: const Icon(Icons.forum_outlined), label: const Text('My care messages')),
                ] else if (widget.source is PatientPortalServiceActions)
                  OutlinedButton.icon(
                    key: const ValueKey('s13-care-messages'),
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => PatientCareMessagesPage(
                          actions: widget.source as PatientPortalServiceActions,
                        ),
                      ),
                    ),
                    icon: const Icon(Icons.forum_outlined),
                    label: const Text('My care messages'),
                  ),
                _prescriptions(view),
                _invoices(view),
                const Text(
                  'Invoice details, test-only payment checkout and approved care messages are available where authorized by your clinic. Clinical record release is separate.',
                ),
              ],
            ),
    );
  }
}
