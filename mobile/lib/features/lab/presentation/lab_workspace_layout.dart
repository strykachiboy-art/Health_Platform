part of 'lab_patient_orders_screen.dart';

const _labPanel = PremiumWorkspaceTokens.legacyPanel;
const _labShelf = PremiumWorkspaceTokens.legacyElevated;
const _labRule = PremiumWorkspaceTokens.legacyBorder;
const _labInk = PremiumWorkspaceTokens.legacyInk;
const _labSlate = PremiumWorkspaceTokens.legacySecondaryInk;
const _labMint = PremiumWorkspaceTokens.legacyMint;
const _labAmber = Color(0xFFF3C080);
const _labRed = Color(0xFFF49A96);

Widget _labPanelBox(BuildContext context, List<Widget> children, {Key? key}) => Container(
  key: key,
  padding: const EdgeInsets.all(14),
  decoration: BoxDecoration(color: workspaceTone(context, _labPanel),
    border: Border.all(color: workspaceTone(context, _labRule)),
    borderRadius: BorderRadius.circular(premiumWorkspaceThemeStaged ? PremiumWorkspacePalette.cardRadius : 12)),
  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min, children: children),
);

Widget _labTitle(BuildContext context, String title, {String? subtitle}) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    Text(title, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700,
      color: workspaceTone(context, _labInk))),
    if (subtitle != null) ...[
      const SizedBox(height: 4),
      Text(subtitle, style: TextStyle(fontSize: 12, color: workspaceTone(context, _labSlate))),
    ],
  ],
);

Widget _labTag(String label, Color color) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
  decoration: BoxDecoration(color: color.withValues(alpha: .09),
    borderRadius: BorderRadius.circular(6),
    border: Border.all(color: color.withValues(alpha: .30))),
  child: Text(label, style: TextStyle(color: color, fontSize: 11,
    fontWeight: FontWeight.w600)),
);

Color _labStatusColor(BuildContext context, LabOrderStatus status) => switch (status) {
  LabOrderStatus.ordered => workspaceTone(context, _labAmber),
  LabOrderStatus.sampleCollected => workspaceTone(context, const Color(0xFF94B8E6)),
  LabOrderStatus.inProgress => workspaceTone(context, _labMint),
  LabOrderStatus.completed => workspaceTone(context, _labMint),
  LabOrderStatus.cancelled => workspaceTone(context, _labSlate),
};

String _labTestName(LabOrderResultItem item) =>
    item.test?.name ?? 'Test #${item.testId}';

int _labEntered(LabPatientOrder order) =>
    order.items.where((item) => item.resultValue != null).length;

extension _LaboratoryWorkspaceLayout on _LabPatientOrdersScreenState {
  Widget _buildLabWorkspace(BuildContext context, bool available) {
    final selected = available ? _detail : null;
    final rail = _labRail(available);
    final center = _labCenter(selected);
    final workflow = _labWorkflow(selected);
    return Theme(
      data: workspaceThemeFor(context, laboratoryWorkspaceTheme()),
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: premiumWorkspaceThemeStaged ? workspaceTone(context, PremiumWorkspacePalette.rail) : workspaceTone(context, _labPanel),
          title: const Text('Laboratory workspace',
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          actions: [
            IconButton(tooltip: 'Refresh lab orders',
              key: const ValueKey('lab-orders-refresh'),
              onPressed: available && _idle ? () => unawaited(_load()) : null,
              icon: const Icon(Icons.refresh)),
            const SizedBox(width: 8),
          ],
        ),
        body: SafeArea(child: LayoutBuilder(builder: (context, bounds) {
          final wide = bounds.maxWidth >= 1180;
          final split = bounds.maxWidth >= 850;
          return SingleChildScrollView(
            key: const ValueKey('lab-workspace-scroll'),
            padding: EdgeInsets.all(bounds.maxWidth < 500 ? 10 : 18),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_loading || _detailLoading || _actionBusy)
                  const LinearProgressIndicator(),
                if (_error != null) ...[
                  Text(_error!, key: const ValueKey('lab-read-error'),
                    style: TextStyle(color: workspaceTone(context, _labAmber))),
                  const SizedBox(height: 10),
                ],
                if (wide)
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 274, child: rail),
                    const SizedBox(width: 14),
                    Expanded(child: center),
                    const SizedBox(width: 14),
                    SizedBox(width: 282, child: workflow),
                  ])
                else if (split)
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 272, child: rail),
                    const SizedBox(width: 14),
                    Expanded(child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [center, const SizedBox(height: 14), workflow],
                    )),
                  ])
                else ...[
                  rail, const SizedBox(height: 12),
                  center, const SizedBox(height: 12), workflow,
                ],
              ],
            ),
          );
        })),
      ),
    );
  }

  List<LabPatientOrder> _labVisibleOrders() {
    final query = _query.trim().toLowerCase();
    return _orders.where((order) {
      final matches = _filter == null || order.status == _filter;
      final text = '${order.id} ${_status(order.status)} '
          '${order.items.map(_labTestName).join(' ')}'.toLowerCase();
      return matches && (query.isEmpty || text.contains(query));
    }).toList();
  }

  Widget _labRail(bool available) {
    final visible = available ? _labVisibleOrders() : <LabPatientOrder>[];
    final window = LoadedWorkspacePage(visible, _displayPage,
      _LabPatientOrdersScreenState._displaySize);
    return _labPanelBox(context, [
      _labTitle(context, 'Patient orders',
        subtitle: available && _total != null
            ? '${_orders.length} of $_total returned' : null),
      const SizedBox(height: 14),
      if (available && _total != null) ...[
        Container(
          padding: const EdgeInsets.all(11),
          decoration: BoxDecoration(color: workspaceTone(context, _labShelf),
            borderRadius: BorderRadius.circular(8)),
          child: Row(children: [
            Icon(Icons.person_outline, color: workspaceTone(context, _labSlate)),
            const SizedBox(width: 10),
            Expanded(child: Text('Patient #${widget.patientId}',
              style: const TextStyle(fontWeight: FontWeight.w600))),
          ]),
        ),
        const SizedBox(height: 14),
        TextField(
          key: const ValueKey('lab-workspace-search'),
          controller: _search, enabled: _idle,
          decoration: const InputDecoration(
            hintText: 'Search loaded orders', prefixIcon: Icon(Icons.search)),
          onChanged: _changeQuery,
        ),
        const SizedBox(height: 9),
        Wrap(spacing: 6, runSpacing: 3, children: [
          for (final status in <LabOrderStatus?>[null, ...LabOrderStatus.values])
            ChoiceChip(label: Text(status == null ? 'All' : _status(status)),
              selected: _filter == status,
              onSelected: _idle ? (_) => _changeFilter(status) : null),
        ]),
        const SizedBox(height: 8),
        if (_total == 0)
          const Text('No orders returned. This is not proof of absent lab history.',
            key: ValueKey('lab-orders-empty'))
        else if (visible.isEmpty)
          const Text('No loaded orders match this filter.'),
        for (final order in (_pagedLab ? window.rows : visible)) ...[
          _labOrderCard(order),
          const SizedBox(height: 8),
        ],
        if (_pagedLab && (visible.isNotEmpty || _orders.length < _total!))
          WorkspaceLoadedPager(
            prefix: 'ui28-lab-page',
            start: window.start, end: window.end, total: window.total,
            index: window.index, pageCount: window.pageCount,
            enabled: _idle && _error == null,
            hasMore: _orders.length < _total!,
            fetching: _loading,
            onPrevious: () => _moveLabPage(window.index - 1),
            onNext: () => _moveLabPage(window.index + 1),
            onFetch: () => unawaited(_fetchLabPage()),
          )
        else if (!_pagedLab && _orders.length < _total!)
          OutlinedButton.icon(
            key: const ValueKey('lab-orders-load-more'),
            onPressed: _idle ? () => unawaited(_load(more: true)) : null,
            icon: const Icon(Icons.expand_more),
            label: const Text('Load more lab orders'),
          ),
      ] else
        Text('No verified order list available.',
          style: TextStyle(color: workspaceTone(context, _labSlate))),
    ]);
  }

  Widget _labOrderCard(LabPatientOrder order) {
    final selected = _detail?.id == order.id;
    final title = order.items.isEmpty ? 'Laboratory order'
        : order.items.map(_labTestName).take(3).join(' · ');
    return Material(
      key: ValueKey('lab-order-${order.id}'),
      color: selected ? workspaceTone(context, PremiumWorkspaceTokens.legacySelection) : workspaceTone(context, _labShelf),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9),
        side: BorderSide(color: selected ? workspaceTone(context, _labMint) : workspaceTone(context, _labRule))),
      child: InkWell(
        key: ValueKey('lab-view-detail-${order.id}'),
        borderRadius: BorderRadius.circular(9),
        onTap: _idle ? () => unawaited(_loadDetail(order.id)) : null,
        child: Padding(padding: const EdgeInsets.all(11),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 8, runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text('#${order.id}', style: TextStyle(
                  fontWeight: FontWeight.bold, color: workspaceTone(context, _labInk))),
                _labTag(_status(order.status), _labStatusColor(context, order.status)),
              ]),
            const SizedBox(height: 8),
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 5),
            Text(order.createdAt, style: TextStyle(
              color: workspaceTone(context, _labSlate), fontSize: 11)),
          ])),
      ),
    );
  }

  Widget _labCenter(LabPatientOrder? order) {
    if (order == null) {
      return _labPanelBox(context, [
        _labTitle(context, 'Order workspace'),
        const SizedBox(height: 20),
        Icon(Icons.biotech_outlined, color: workspaceTone(context, _labSlate), size: 35),
        const SizedBox(height: 12),
        if (_detailError != null)
          Text(_detailError!, key: const ValueKey('lab-detail-error'),
            style: TextStyle(color: workspaceTone(context, _labAmber)))
        else
          Text(_detailLoading ? 'Checking selected order…'
              : 'Select an order to recheck its server details.',
            style: TextStyle(color: workspaceTone(context, _labSlate))),
      ]);
    }
    final entered = _labEntered(order);
    final remaining = order.items.length - entered;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _labPanelBox(context, [
        if (!order.administrativeOnly && order.items.isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(color: workspaceTone(context, _labShelf),
              border: Border.all(color: workspaceTone(context, _labRule)),
              borderRadius: BorderRadius.circular(8)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(remaining == 0 ? Icons.check_circle_outline
                  : Icons.pending_actions, color: workspaceTone(context, _labMint)),
              const SizedBox(width: 10),
              Expanded(child: Text(remaining == 0
                  ? 'All listed results have recorded values.'
                  : '$remaining result values not recorded.',
                style: const TextStyle(fontWeight: FontWeight.w600))),
            ]),
          ),
          const SizedBox(height: 16),
        ],
        Wrap(spacing: 10, runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center, children: [
            _labTitle(context, 'Order #${order.id}',
              subtitle: 'Patient #${order.patientId} · Clinic #${order.clinicId}'),
            _labTag(_status(order.status), _labStatusColor(context, order.status)),
            OutlinedButton.icon(
              key: const ValueKey('lab-workspace-recheck'),
              onPressed: _idle ? () => unawaited(_loadDetail(order.id)) : null,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Recheck')),
          ]),
        const SizedBox(height: 8),
        Text('Recorded: ${order.createdAt}',
          style: TextStyle(color: workspaceTone(context, _labSlate), fontSize: 12)),
        const Divider(height: 27),
        if (order.administrativeOnly) ...[
          const Text('Administrative status only. Results and clinical notes are restricted.'),
          Text('Ordered by staff #${order.orderedById}'),
          for (final entry in order.administrativeStaff.entries)
            Text('${entry.key.replaceAll("_id", "").replaceAll("_", " ")}: staff #${entry.value}'),
          for (final entry in order.administrativeMilestones.entries)
            Text('${entry.key.replaceAll("_", " ")}: ${entry.value}'),
        ] else ...[
          _labTitle(context, 'Test items',
            subtitle: '${order.items.length} tests · $entered values recorded'),
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, width) {
            final table = width.maxWidth >= 530;
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (table)
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: Row(children: [
                      Expanded(flex: 4, child: Text('ITEM / TEST',
                        style: TextStyle(color: workspaceTone(context, _labSlate), fontSize: 10))),
                      Expanded(flex: 4, child: Text('RECORDED VALUE / NOTE',
                        style: TextStyle(color: workspaceTone(context, _labSlate), fontSize: 10))),
                      Expanded(flex: 3, child: Text('FLAG / STATE',
                        style: TextStyle(color: workspaceTone(context, _labSlate), fontSize: 10))),
                      const SizedBox(width: 25),
                    ])),
                for (final item in order.items)
                  _labItem(item, table),
              ]);
          }),
          if (_selectedItem != null)
            Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('Item #$_selectedItem selected',
                  style: TextStyle(color: workspaceTone(context, _labMint))),
                TextButton(onPressed: _idle ? () => _chooseItem(null) : null,
                  child: const Text('Clear selection')),
              ]),
        ],
      ], key: ValueKey('lab-detail-${order.id}')),
      if (!order.administrativeOnly) ...[
        const SizedBox(height: 14),
        _labTimeline(order),
      ],
    ]);
  }

  Widget _labItem(LabOrderResultItem item, bool table) {
    final selected = _selectedItem == item.id;
    final value = item.resultValue;
    final flag = item.flag;
    final label = Column(crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('#${item.id}', style: TextStyle(color: workspaceTone(context, _labSlate), fontSize: 11)),
        Text(_labTestName(item), style: const TextStyle(fontWeight: FontWeight.w600)),
      ]);
    final result = Column(crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(value ?? 'Not recorded',
          style: TextStyle(color: value == null ? workspaceTone(context, _labAmber) : workspaceTone(context, _labInk))),
        if (item.resultNotes != null)
          Text(item.resultNotes!, style: TextStyle(color: workspaceTone(context, _labSlate), fontSize: 12)),
      ]);
    final status = Wrap(spacing: 5, runSpacing: 4, children: [
      if (flag != null)
        _labTag(flag.name, flag == LabResultFlag.critical ? workspaceTone(context, _labRed)
          : flag == LabResultFlag.abnormal ? workspaceTone(context, _labAmber) : workspaceTone(context, _labMint)),
      _labTag(value == null ? 'Needs value' : 'Value recorded',
        value == null ? workspaceTone(context, _labAmber) : workspaceTone(context, _labSlate)),
    ]);
    return Padding(padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: selected ? workspaceTone(context, PremiumWorkspaceTokens.legacySelection) : workspaceTone(context, _labShelf),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: selected ? workspaceTone(context, _labMint) : workspaceTone(context, _labRule))),
        child: InkWell(
          key: ValueKey('lab-workspace-item-${item.id}'),
          onTap: _idle ? () => _chooseItem(item.id) : null,
          child: Padding(padding: const EdgeInsets.all(10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (table)
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(flex: 4, child: label),
                    const SizedBox(width: 8),
                    Expanded(flex: 4, child: result),
                    const SizedBox(width: 8),
                    Expanded(flex: 3, child: status),
                    Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked,
                      size: 18, color: selected ? workspaceTone(context, _labMint) : workspaceTone(context, _labSlate)),
                  ])
                else ...[
                  Row(children: [Expanded(child: label),
                    Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked,
                      size: 18, color: selected ? workspaceTone(context, _labMint) : workspaceTone(context, _labSlate))]),
                  const SizedBox(height: 7), result,
                  const SizedBox(height: 8), status,
                ],
                if (flag == LabResultFlag.critical) ...[
                  const SizedBox(height: 7),
                  Text('CRITICAL RESULT — clinical review required; no acknowledgement recorded here.',
                    key: const ValueKey('lab-critical-result'),
                    style: TextStyle(color: workspaceTone(context, _labRed), fontSize: 12)),
                ],
              ],
            )),
        ),
      ),
    );
  }

  Widget _labTimeline(LabPatientOrder order) {
    final e = _workspaceEvidence;
    final entered = _labEntered(order);
    String event(String? date, int? staff) =>
        date != null && staff != null ? '$date · Staff #$staff' : 'Not verified';
    return _labPanelBox(context, [
      _labTitle(context, 'Workflow evidence',
        subtitle: e == null ? 'Detailed milestone evidence not available in this view'
            : 'Server-recorded events'),
      const SizedBox(height: 10),
      _labMilestone('Collection', event(e?.collectedAt, e?.collectedById),
        e?.collectedAt != null),
      _labMilestone('Processing', event(e?.processedAt, e?.processedById),
        e?.processedAt != null),
      _labMilestone('Result values', '$entered of ${order.items.length}',
        e?.allResulted == true),
      _labMilestone('Verification', event(e?.verifiedAt, e?.verifiedById),
        e?.verifiedAt != null),
      _labMilestone('Completion', e?.completedAt ?? 'Not verified',
        e?.completedAt != null),
    ]);
  }

  Widget _labMilestone(String title, String detail, bool evidenced) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(evidenced ? Icons.check_circle_outline : Icons.circle_outlined,
        color: evidenced ? workspaceTone(context, _labMint) : workspaceTone(context, _labSlate), size: 18),
      const SizedBox(width: 9),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
        children: [Text(title), Text(detail,
          style: TextStyle(fontSize: 12, color: workspaceTone(context, _labSlate)))])),
    ]),
  );

  Widget _labWorkflow(LabPatientOrder? order) {
    final items = order?.items ?? const <LabOrderResultItem>[];
    final entered = order == null ? 0 : _labEntered(order);
    LabOrderResultItem? chosen;
    for (final item in items) {
      if (item.id == _selectedItem) {
        chosen = item;
      }
    }
    return _labPanelBox(context, [
      _labTitle(context, 'Next steps'),
      const SizedBox(height: 14),
      if (items.isNotEmpty) ...[
        Text('Results recorded · $entered / ${items.length}',
          style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: entered / items.length,
          backgroundColor: workspaceTone(context, _labRule), minHeight: 6,
          borderRadius: BorderRadius.circular(8)),
        const SizedBox(height: 6),
        Text('${items.length - entered} without recorded values',
          style: TextStyle(color: workspaceTone(context, _labSlate), fontSize: 12)),
        const Divider(height: 25),
      ],
      if (order == null)
        const Text('Choose a verified order to view available actions.'),
      if (order != null && _technician) ...[
        if (chosen != null) ...[
          _labTitle(context, 'Item #${chosen.id}', subtitle: _labTestName(chosen)),
          const SizedBox(height: 8),
        ] else
          Text('Select a test item before result entry.',
            style: TextStyle(color: workspaceTone(context, _labSlate))),
        if (_canSpecimen && roleGapLabStaged)
          OutlinedButton.icon(key: const ValueKey('lab-open-specimen-workspace'),
            onPressed: _idle ? _openSpecimen : null,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('Specimen identity and collection')),
        if (!roleGapLabStaged)
          _labStep('Review collection', P23HClinicalActionKind.collectSample),
        _labStep('Link equipment', P23HClinicalActionKind.linkEquipment),
        _labStep('Process sample', P23HClinicalActionKind.processSample),
        FilledButton.icon(
          key: const ValueKey('lab-workspace-enterResult'),
          onPressed: _eligible(P23HClinicalActionKind.enterResult)
            ? () => _openClinical(P23HClinicalActionKind.enterResult) : null,
          icon: const Icon(Icons.edit_note),
          label: Text(chosen?.resultValue == null ? 'Enter result' : 'Review result revision')),
        _labStep('Verify all results', P23HClinicalActionKind.verifyResults),
        _labStep('Complete verified order', P23HClinicalActionKind.completeLabOrder),
        const SizedBox(height: 6),
        Text('Each action requires fresh server evidence and confirmation.',
          style: TextStyle(color: workspaceTone(context, _labSlate), fontSize: 12)),
      ],
      if (order != null && !_technician)
        const Text('Read-only laboratory view. Clinical writes require technician authority.'),
      if (_canRelease && order != null)
        OutlinedButton(
          key: const ValueKey('lab-open-patient-release'),
          onPressed: _idle ? _openRelease : null,
          child: const Text('Review patient release')),
      const Divider(height: 25),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.shield_outlined, color: workspaceTone(context, _labAmber), size: 19),
        const SizedBox(width: 8),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Completion is not release',
              style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('Patient release is a separate controlled workflow.',
              style: TextStyle(color: workspaceTone(context, _labSlate), fontSize: 12)),
          ])),
      ]),
    ]);
  }

  Widget _labStep(String label, P23HClinicalActionKind kind) => Padding(
    padding: const EdgeInsets.only(bottom: 5),
    child: OutlinedButton.icon(
      key: ValueKey('lab-workspace-${kind.name}'),
      onPressed: _eligible(kind) ? () => _openClinical(kind) : null,
      icon: Icon(_eligible(kind) ? Icons.chevron_right : Icons.lock_outline, size: 16),
      label: Text(label),
    ),
  );
}
