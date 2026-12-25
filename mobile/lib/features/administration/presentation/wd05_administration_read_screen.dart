import 'package:clinic_system_pro/features/administration/presentation/facilities_workspace_layout.dart';
import 'dart:async';
import 'package:clinic_system_pro/features/administration/presentation/hr_workspace_layout.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';


import 'package:flutter/material.dart';
import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/features/administration/data/wd05_administration_read_remote_data_source.dart';

/// Read-only server worklist. No local statistics, edits, exports or replay.
class Wd05AdministrationReadScreen extends StatefulWidget {
  const Wd05AdministrationReadScreen({
    super.key,
    required this.section,
    required this.source,
    this.facilitiesMode = false,
  });

  final Wd05AdministrationSection section;
  final Wd05AdministrationReadRemoteDataSource source;
  final bool facilitiesMode;

  @override
  State<Wd05AdministrationReadScreen> createState() =>
      _Wd05AdministrationReadScreenState();
}

class _Wd05AdministrationReadScreenState
    extends State<Wd05AdministrationReadScreen> {
  Wd05AdministrationReadPage? _page;
  Wd05AdministrationItem? _selectedItem;
  String? _error;
  bool _loading = true;
  int _generation = 0;
  final _hrSearch = TextEditingController();
  String _hrAppliedSearch = '';
  int _hrLocalPage = 1;
  static const _hrLocalPageSize = 10;

  bool get _hrStaffSearch => hrWorkspaceStaged &&
      widget.section == Wd05AdministrationSection.staff;
  bool get _hrSearchCurrent => !_hrStaffSearch ||
      _hrSearch.text.trim() == _hrAppliedSearch;

  void _searchHr() {
    if (!_hrStaffSearch || _loading ||
        !widget.source.sessionNavigationGuard.canAccessProtectedRoutes) {
      return;
    }
    _hrAppliedSearch = _hrSearch.text.trim();
    unawaited(_load());
  }

  @override
  void initState() {
    super.initState();
    widget.source.sessionNavigationGuard.addListener(_changed);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant Wd05AdministrationReadScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.source, widget.source) ||
        oldWidget.section != widget.section) {
      oldWidget.source.sessionNavigationGuard.removeListener(_changed);
      widget.source.sessionNavigationGuard.addListener(_changed);
      _generation++;
      _hrSearch.clear();
      _hrAppliedSearch = '';
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    _generation++;
    widget.source.sessionNavigationGuard.removeListener(_changed);
    _hrSearch.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    _generation++;
    _hrSearch.clear();
    _hrAppliedSearch = '';
    setState(() {
      _page = null;
      _hrLocalPage = 1;
      _selectedItem = null;
      _error = 'Session changed. Reopen this worklist after authentication.';
      _loading = false;
    });
  }

  Future<void> _detail(Wd05AdministrationItem item) async {
    if (_loading) {
      return;
    }
    final source = widget.source;
    final revision = source.sessionNavigationGuard.revision;
    final generation = ++_generation;
    setState(() { _selectedItem = null; _loading = true; _error = null; });
    try {
      final result = await source.detail(widget.section, item.id,
        assetDetail: facilitiesWorkspaceStaged && widget.facilitiesMode);
      if (_current(generation, source, revision)) {
        setState(() => _selectedItem = result);
      }
    } on Object catch (error) {
      if (_current(generation, source, revision)) {
        setState(() => _error = _message(error));
      }
    } finally {
      if (_current(generation, source, revision)) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _load({int page = 1}) async {
    final generation = ++_generation;
    final source = widget.source;
    final revision = source.sessionNavigationGuard.revision;
    setState(() {
      _loading = true;
      _page = null;
      _hrLocalPage = 1;
      _selectedItem = null;
      _error = null;
    });
    try {
      final term = _hrStaffSearch ? _hrAppliedSearch : '';
      final numeric = RegExp(r'^\d+$').hasMatch(term);
      final exact = numeric ? int.tryParse(term) : null;
      if (numeric && (exact == null || exact < 1 || exact > 2147483647)) {
        throw const FormatException('Invalid staff identifier');
      }
      final result = await source.load(
        section: widget.section, page: page,
        search: numeric ? '' : term, exactId: exact,
      );
      if (!_current(generation, source, revision)) return;
      setState(() {
        _page = result;
        _loading = false;
      });
    } on Object catch (failure) {
      if (!_current(generation, source, revision)) return;
      setState(() {
        _error = _message(failure);
        _loading = false;
      });
    }
  }

  bool _current(
    int generation,
    Wd05AdministrationReadRemoteDataSource source,
    int revision,
  ) =>
      mounted &&
      identical(widget.source, source) &&
      generation == _generation &&
      source.sessionNavigationGuard.canAccessProtectedRoutes &&
      source.sessionNavigationGuard.revision == revision;

  String _message(Object error) {
    if (error is Wd05AdministrationReadUnavailable) {
      return 'Administrative access unavailable. Select an authorized clinic.';
    }
    if (error is ApiException &&
        const <int>{401, 403, 404}.contains(error.statusCode)) {
      return 'Server denied administrative access or the record is unavailable.';
    }
    return 'Administrative records could not be verified from Flask.';
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final active =
        widget.source.sessionNavigationGuard.canAccessProtectedRoutes;
    if (facilitiesWorkspaceStaged && widget.facilitiesMode &&
        widget.section == Wd05AdministrationSection.assets) {
      final selected = _selectedItem;
      return FacilitiesLayout(
        key: const ValueKey('facilities-asset-register'),
        title: 'Asset register',
        subtitle: 'Current clinic · equipment, devices and vehicles',
        primaryTitle: 'Assets & equipment',
        secondaryTitle: 'Selected asset',
        toolbar: [
          OutlinedButton.icon(
            key: const ValueKey('wd05-admin-read-refresh'),
            onPressed: active && !_loading ? () => unawaited(_load()) : null,
            icon: const Icon(Icons.refresh), label: const Text('Refresh'),
          ),
        ],
        primary: [
          if (_loading) const LinearProgressIndicator(),
          if (_error != null) Text(_error!, key: const ValueKey('wd05-admin-read-error')),
          if (page != null) ...[
            Text('${page.items.length} records on this page · ${page.total} total'),
            if (page.items.isEmpty) const FacilitiesEmpty('No assets returned.'),
            for (final item in page.items)
              FacilitiesRow(
                key: ValueKey('wd05-admin-read-item-${item.id}'),
                title: item.title, subtitle: item.assetCategory == null ? item.description : '${item.description} · ${item.assetCategory}',
                reference: '#${item.id}', selected: selected?.id == item.id,
                onTap: active && !_loading ? () => unawaited(_detail(item)) : null,
              ),
          ],
        ],
        footer: page == null ? null : HrPageControls(
          page: page.page,
          previousKey: const ValueKey('wd05-admin-read-previous'),
          nextKey: const ValueKey('wd05-admin-read-next'),
          onPrevious: active && !_loading && page.page > 1 ? () => unawaited(_load(page: page.page - 1)) : null,
          onNext: active && !_loading && page.hasNext ? () => unawaited(_load(page: page.page + 1)) : null,
        ),
        secondary: [
          if (selected == null) const FacilitiesEmpty('Select an asset to read its verified record.')
          else ...[
            Text(selected.title, style: Theme.of(context).textTheme.titleLarge),
            Text('Asset #${selected.id}'),
            Text(selected.description),
            if (selected.assetCategory != null) Text('Category: ${selected.assetCategory}'),
            if (selected.assetLocation != null) Text('Location: ${selected.assetLocation}'),
            const Text('Use Asset actions to prepare a change with the verified asset selector.'),
          ],
        ],
      );
    }
    if (hrWorkspaceStaged &&
        (widget.section == Wd05AdministrationSection.staff ||
         widget.section == Wd05AdministrationSection.departments)) {
      final selected = _selectedItem;
      final loadedPage = page != null && !page.paged;
      final visible = page == null ? const <Wd05AdministrationItem>[] :
          loadedPage ? page.items.skip((_hrLocalPage - 1) * _hrLocalPageSize)
              .take(_hrLocalPageSize).toList(growable: false) : page.items;
      return Theme(
        data: applyPremiumWorkspaceTheme(Theme.of(context)),
        child: Scaffold(
          appBar: AppBar(title: Text(widget.section.title)),
          body: HrWorkspaceLayout(
            key: const ValueKey('hr-record-directory'),
            title: widget.section.title,
            subtitle: 'Current-clinic records · read only',
            primaryTitle: 'Verified records',
            secondaryTitle: 'Selected record',
            toolbar: [
              OutlinedButton.icon(
                key: const ValueKey('wd05-admin-read-refresh'),
                onPressed: _loading || !active || !_hrSearchCurrent ? null : () => unawaited(_load()),
                icon: const Icon(Icons.refresh),
                label: const Text('Refresh from Flask'),
              ),
            ],
            primary: [
              if (_hrStaffSearch) ...[
                TextField(
                  key: const ValueKey('hr-admin-staff-search'),
                  controller: _hrSearch,
                  enabled: active && !_loading,
                  maxLength: 100,
                  onChanged: (_) => setState(() => _selectedItem = null),
                  onSubmitted: (_) => _searchHr(),
                  decoration: const InputDecoration(
                    labelText: 'Search staff name or exact ID',
                    prefixIcon: Icon(Icons.search),
                    counterText: '',
                  ),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: OutlinedButton(
                    key: const ValueKey('hr-admin-staff-submit-search'),
                    onPressed: active && !_loading ? _searchHr : null,
                    child: const Text('Search'),
                  ),
                ),
                if (!_hrSearchCurrent)
                  const Text('Apply search to replace the current server page.'),
              ],
              if (_loading) const LinearProgressIndicator(),
              if (_error != null)
                Text(_error!, key: const ValueKey('wd05-admin-read-error')),
              if (page != null) ...[
                Text('Verified records: ${page.items.length} of ${page.total}'),
                if (page.items.isEmpty)
                  const HrEmpty('No server records returned for this clinic.'),
                for (final item in visible)
                  HrRecordTile(
                    key: ValueKey('wd05-admin-read-item-${item.id}'),
                    title: item.title,
                    subtitle: item.description,
                    selected: selected?.id == item.id,
                    icon: widget.section == Wd05AdministrationSection.staff
                        ? Icons.badge_outlined : Icons.apartment_outlined,
                    onTap: _loading || !active || !_hrSearchCurrent ? null : () => unawaited(_detail(item)),
                  ),
                if (page.paged)
                  HrPageControls(
                    page: page.page,
                    previousKey: const ValueKey('wd05-admin-read-previous'),
                    nextKey: const ValueKey('wd05-admin-read-next'),
                    onPrevious: _loading || !active || !_hrSearchCurrent || page.page <= 1
                        ? null : () => unawaited(_load(page: page.page - 1)),
                    onNext: _loading || !active || !_hrSearchCurrent || !page.hasNext
                        ? null : () => unawaited(_load(page: page.page + 1)),
                  )
                else if (page.items.length > _hrLocalPageSize) ...[
                  const Text('Pages of loaded department records'),
                  HrPageControls(
                    page: _hrLocalPage,
                    previousKey: const ValueKey('hr-department-previous'),
                    nextKey: const ValueKey('hr-department-next'),
                    onPrevious: _loading || !active || _hrLocalPage <= 1 ? null :
                        () => setState(() { _hrLocalPage--; _selectedItem = null; }),
                    onNext: _loading || !active ||
                        _hrLocalPage * _hrLocalPageSize >= page.items.length ? null :
                        () => setState(() { _hrLocalPage++; _selectedItem = null; }),
                  ),
                ],
              ],
            ],
            secondary: [
              if (selected == null)
                const HrEmpty('Select a record to verify its details.')
              else ...[
                Text('Verified detail: ${selected.title}'),
                Text('Record #${selected.id}'),
                Text(selected.description),
              ],
              const Text('Live server read-only worklist. No edits or automatic retries.',
                key: ValueKey('wd05-admin-read-warning')),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(widget.section.title)),
      body: ListView(
        key: const ValueKey('wd05-admin-read-workspace'),
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'Live server read-only worklist. No local counts, edits, '
            'payments, downloads or automatic retries.',
            key: ValueKey('wd05-admin-read-warning'),
          ),
          const SizedBox(height: 12),
          if (_loading) const Center(child: CircularProgressIndicator()),
          if (_error != null)
            Text(_error!, key: const ValueKey('wd05-admin-read-error')),
          if (_selectedItem != null) ...[
            Text('Verified detail: ${_selectedItem!.title}'),
            Text(_selectedItem!.description),
          ],
          if (page != null) ...[
            Text('Verified records: ${page.items.length} of ${page.total}'),
            if (page.items.isEmpty)
              const Text('No server records returned for this clinic.'),
            for (final item in page.items)
              ListTile(
                key: ValueKey('wd05-admin-read-item-${item.id}'),
                title: Text(item.title),
                subtitle: Text(item.description),
                onTap: _loading || !active || (widget.section != Wd05AdministrationSection.staff && widget.section != Wd05AdministrationSection.departments)
                    ? null : () => unawaited(_detail(item)),
              ),
            Row(
              children: [
                if (page.paged && page.page > 1)
                  TextButton(
                    key: const ValueKey('wd05-admin-read-previous'),
                    onPressed: _loading || !active
                        ? null
                        : () => unawaited(_load(page: page.page - 1)),
                    child: const Text('Previous'),
                  ),
                if (page.hasNext)
                  TextButton(
                    key: const ValueKey('wd05-admin-read-next'),
                    onPressed: _loading || !active
                        ? null
                        : () => unawaited(_load(page: page.page + 1)),
                    child: const Text('Next'),
                  ),
              ],
            ),
          ],
          if (!_loading && active)
            OutlinedButton(
              key: const ValueKey('wd05-admin-read-refresh'),
              onPressed: () => unawaited(_load()),
              child: const Text('Refresh from Flask'),
            ),
        ],
      ),
    );
  }
}
