import 'dart:async';

import 'package:flutter/material.dart';
import 'package:clinic_system_pro/features/specialist_tools/presentation/specialist_workspace_layout.dart';

import 'package:clinic_system_pro/features/auth/data/models/auth_token_response.dart';

import '../data/doc_verify_contract.dart';
import '../data/print_tools_remote.dart';

/// Opened from an explicitly selected staff source or a returned patient row.
/// No request-supplied clinic/patient identity, download, or offline replay.
class DocumentHistoryButton extends StatelessWidget {
  const DocumentHistoryButton({super.key, required this.source,
      required this.kind, required this.recordId, required this.patient, this.enabled = true});
  final PrintToolsRemote source;
  final String kind;
  final int recordId;
  final bool patient, enabled;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: !enabled || !source.staging || !validDocumentId(recordId) ||
      !source.guard.canAccessProtectedRoutes ? null : () {
        unawaited(Navigator.of(context).push<void>(MaterialPageRoute<void>(
          builder: (_) => DocumentHistoryScreen(source: source, kind: kind,
            recordId: recordId, patient: patient))));
      },
    icon: const Icon(Icons.history),
    label: const Text('Document issuance history'),
  );
}

class DocumentHistoryScreen extends StatefulWidget {
  const DocumentHistoryScreen({super.key, required this.source,
    required this.kind, required this.recordId, required this.patient});
  final PrintToolsRemote source;
  final String kind;
  final int recordId;
  final bool patient;
  @override
  State<DocumentHistoryScreen> createState() => _DocumentHistoryScreenState();
}

class _DocumentHistoryScreenState extends State<DocumentHistoryScreen> {
  DocumentHistoryPage? _page;
  AuthTokenResponse? _actor;
  String? _notice;
  String _manager = '';
  bool _busy = false, _invalidated = false, _writeAttempted = false;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    widget.source.guard.addListener(_invalidate);
    unawaited(_load(1));
  }
  @override
  void dispose() {
    ++_generation;
    widget.source.guard.removeListener(_invalidate);
    super.dispose();
  }
  void _invalidate() {
    ++_generation;
    if (!mounted) return;
    setState(() {
      _invalidated = true; _page = null; _actor = null; _busy = false; _manager = '';
      _notice = 'Session changed. Close this history and reopen the record.';
    });
  }
  bool _active(int g,int r) => mounted && !_invalidated &&
      _generation == g && widget.source.guard.revision == r &&
      widget.source.guard.canAccessProtectedRoutes;

  Future<void> _load(int number) async {
    if (_busy || _invalidated || !widget.source.staging) { return; }
    final g = ++_generation, r = widget.source.guard.revision;
    bool active() => _active(g,r);
    setState(() { _busy = true; _page = null; _manager = ''; _notice = null; });
    try {
      final actor = _actor ?? await widget.source.documentActor(active);
      if (!active()) { return; }
      _actor = actor;
      final data = await widget.source.history(widget.kind, widget.recordId, number,
        active, patient: widget.patient, expectedActor: actor);
      final role = !widget.patient && PrintToolsRemote.thermalRole(actor) &&
          canRevokeDocumentCopies(actor.role,widget.kind) ? actor.role : '';
      if (active()) setState(() { _page = data; _manager = role; });
    } on Object {
      if (active()) setState(() => _notice = 'Document history unavailable. The record or your access may have changed.');
    } finally {
      if (active()) setState(() => _busy = false);
    }
  }

  Future<void> _write({required bool voidInvoice}) async {
    final actor = _actor;
    if (actor == null || _busy || _invalidated || _writeAttempted || _page == null ||
        widget.patient || _manager.isEmpty ||
        (voidInvoice && (_manager != 'admin' || widget.kind != 'invoice'))) { return; }
    final g = ++_generation, r = widget.source.guard.revision;
    bool active() => _active(g,r);
    setState(() { _busy = true; _notice = null; });
    try {
      final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: Text(voidInvoice ? 'Void this unpaid invoice?' : 'Revoke previously issued copies?'),
        content: Text(voidInvoice
          ? 'Invoice #${widget.recordId}. Only an eligible unpaid standalone invoice without payment attempts may be voided. This does not reverse any payment.'
          : '${widget.kind.replaceAll('_',' ')} #${widget.recordId}. This revokes existing document copies, not the source invoice, payroll or payment record.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx,false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx,true), child: const Text('Confirm once'))],
      ));
      if (ok != true || !active()) { return; }
      // One attempt per opened source; uncertain results never auto-replay.
      setState(() { _writeAttempted = true; _page = null; _manager = ''; });
      final count = voidInvoice
        ? await widget.source.voidUnpaidInvoice(widget.recordId,active,expectedActor: actor)
        : await widget.source.revokeCopies(widget.kind,widget.recordId,active,expectedActor: actor);
      if (active()) {
        setState(() => _notice = voidInvoice
        ? 'Server confirmed invoice cancelled. $count copies revoked. No payment reversed. Refresh history and the invoice workspace.'
        : 'Server confirmed $count copies revoked. Source record unchanged. Refresh history.');
      }
    } on Object {
      if (active()) setState(() => _notice = 'Action denied or outcome unconfirmed. Refresh and reconcile with the clinic before another attempt. No automatic retry.');
    } finally {
      if (active()) setState(() => _busy = false);
    }
  }

  Widget _specialistBody(DocumentHistoryPage? page) => SpecialistPage(
    contextLabel: '${widget.kind.replaceAll('_',' ')} #${widget.recordId}',
    description: const Text('Recorded issuance status only. Not proof of payment, signature, clinical validity or physical delivery. Times shown in UTC.'),
    children: [
      SpecialistPanel(
        title: 'Issuance ledger',
        icon: Icons.history,
        children: [
        if (_busy) const LinearProgressIndicator(),
        if (_notice != null) Text(_notice!),
        if (page == null && !_busy && _notice == null)
          const Text('No issuance page loaded. Refresh to check authorized history.'),
        if (page != null) ...[
          if (page.items.isEmpty) const Text('No authorized issuance records returned.'),
          if (page.items.isNotEmpty)
            SpecialistLedger(
              headers: const ['Status', 'Version', 'Issued (UTC)', 'Expires (UTC)', 'Changed (UTC)'],
              rows: [
                for (final item in page.items)
                  [
                    documentStatusLabel(item.status),
                    '${item.sourceVersion}',
                    readableDocumentUtc(item.issuedAt),
                    item.expiresAt == null ? '—' : readableDocumentUtc(item.expiresAt!),
                    item.terminalAt == null ? '—' : readableDocumentUtc(item.terminalAt!),
                  ],
              ],
            ),
          Wrap(spacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
            TextButton(onPressed: _busy || page.page <= 1 ? null : () => unawaited(_load(page.page-1)), child: const Text('Previous')),
            Text('Page ${page.page}'),
            TextButton(onPressed: _busy || !page.hasNext || page.page >= 1000 ? null : () => unawaited(_load(page.page+1)), child: const Text('Next')),
          ]),
          if (!widget.patient && _manager.isNotEmpty && !_writeAttempted) ...[
            const Divider(),
            OutlinedButton(onPressed: _busy ? null : () => unawaited(_write(voidInvoice: false)), child: const Text('Revoke existing document copies')),
          ],
        ],
        if (_writeAttempted) const Text('Mutation controls remain locked in this view. Reconcile the authoritative source before opening another action.'),

        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return Scaffold(
      appBar: AppBar(title: const Text('Document issuance history'), actions: [
        IconButton(tooltip: 'Refresh history', onPressed: _busy || _invalidated
          ? null : () => unawaited(_load(1)), icon: const Icon(Icons.refresh)),
      ]),
      body: SafeArea(child: specialistWorkspaceStaged ? _specialistBody(page) : ListView(padding: const EdgeInsets.all(16), children: [
        Text('${widget.kind.replaceAll('_',' ')} #${widget.recordId}',
          style: Theme.of(context).textTheme.titleLarge),
        const Text('Recorded issuance status only. Not proof of payment, signature, clinical validity or physical delivery. Times shown in UTC.'),
        if (_busy) const LinearProgressIndicator(),
        if (_notice != null) Text(_notice!),
        if (page != null) ...[
          if (page.items.isEmpty) const Text('No authorized issuance records returned.'),
          for (final item in page.items) Card(child: ListTile(
            title: Text(documentStatusLabel(item.status)),
            subtitle: Text('Version ${item.sourceVersion}\nIssued: ${readableDocumentUtc(item.issuedAt)}'
              '${item.expiresAt == null ? '' : '\nExpires: ${readableDocumentUtc(item.expiresAt!)}'}'
              '${item.terminalAt == null ? '' : '\nChanged: ${readableDocumentUtc(item.terminalAt!)}'}'),
          )),
          Wrap(spacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
            TextButton(onPressed: _busy || page.page <= 1 ? null : () => unawaited(_load(page.page-1)), child: const Text('Previous')),
            Text('Page ${page.page}'),
            TextButton(onPressed: _busy || !page.hasNext || page.page >= 1000 ? null : () => unawaited(_load(page.page+1)), child: const Text('Next')),
          ]),
          if (!widget.patient && _manager.isNotEmpty && !_writeAttempted) ...[
            const Divider(),
            OutlinedButton(onPressed: _busy ? null : () => unawaited(_write(voidInvoice: false)), child: const Text('Revoke existing document copies')),
            if (_manager == 'admin' && widget.kind == 'invoice')
              OutlinedButton(onPressed: _busy ? null : () => unawaited(_write(voidInvoice: true)), child: const Text('Void eligible unpaid invoice')),
          ],
        ],
        if (_writeAttempted) const Text('Mutation controls remain locked in this view. Reconcile the authoritative source before opening another action.'),
      ])),
    );
  }
}
