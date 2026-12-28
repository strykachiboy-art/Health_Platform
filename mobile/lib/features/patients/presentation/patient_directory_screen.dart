import 'package:clinic_system_pro/presentation/widgets/workspace_loaded_pager.dart';
import 'package:clinic_system_pro/presentation/widgets/workspace_panel_sizing.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';
import 'dart:async';

import 'patient_workspace_layout.dart';

import 'package:clinic_system_pro/features/patients/data/patient_workspace_policy.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'package:clinic_system_pro/core/networking/api_exception.dart';
import 'package:clinic_system_pro/core/session/authenticated_session_access.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient.dart';
import 'package:clinic_system_pro/features/patients/data/models/patient_page.dart';
import 'package:clinic_system_pro/features/patients/data/patient_remote_data_source.dart';
import 'package:clinic_system_pro/features/home/presentation/windows_workstation_shortcuts.dart';

class PatientDirectoryScreen extends StatefulWidget {
  const PatientDirectoryScreen({
    super.key,
    required this.dataSource,
    this.selectedChartBuilder,
    this.canPreviewPatient,
  });

  /// Only the router supplies the existing authorized chart. No route grant
  /// or patient selection is synthesized by the directory.
  final Widget Function(BuildContext context, int patientId)? selectedChartBuilder;
  final bool Function(int patientId)? canPreviewPatient;

  final PatientRemoteDataSource dataSource;

  @override
  State<PatientDirectoryScreen> createState() => _PatientDirectoryScreenState();
}

class _PatientDirectoryScreenState extends State<PatientDirectoryScreen> {
  static const int _pageSize = 25;

  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'patient-search');
  Timer? _searchDebounce;
  List<Patient> _patients = <Patient>[];
  int _page = 0;
  static const _displaySize = 8;
  int _displayPage = 0;
  final _pagedScroll = ScrollController();
  bool get _pagedDirectory =>
      finalWorkspacePolishStaged && patientWorkspaceUiStaged;
  LoadedWorkspacePage<Patient> get _window =>
      LoadedWorkspacePage(_patients, _displayPage, _displaySize);

  void _moveDirectoryPage(int next) {
    if (!_pagedDirectory || !_selectionFresh || _loadingMore) {
      return;
    }
    setState(() {
      _selectedPatientId = null;
      _displayPage = LoadedWorkspacePage(_patients, next, _displaySize).index;
    });
    if (_pagedScroll.hasClients) {
      _pagedScroll.jumpTo(0);
    }
  }

  Future<void> _fetchDirectoryPage() async {
    if (!_selectionFresh || _loadingMore || _total == null ||
        _patients.length >= _total!) {
      return;
    }
    final before = _patients.length;
    final generation = _requestGeneration + 1;
    setState(() => _selectedPatientId = null);
    await _loadPage(reset: false);
    if (mounted && generation == _requestGeneration &&
        _selectionFresh && _patients.length > before) {
      _moveDirectoryPage(before ~/ _displaySize);
    }
  }
  int? _total;
  int _requestGeneration = 0;
  bool _loadingInitial = true;
  bool _loadingMore = false;
  bool _refreshing = false;
  bool _resultsStale = false;
  bool _invalidated = false;
  bool _includeInactive = false;
  String? _role;
  int? _selectedPatientId;
  bool get _inlineAllowed => patientWorkspaceUiStaged &&
      _role == 'doctor' &&
      widget.selectedChartBuilder != null &&
      widget.dataSource.sessionNavigationGuard?.canAccessProtectedRoutes == true;
  bool get _selectionFresh => _canUseDirectory &&
      !_loadingInitial && !_refreshing && !_resultsStale &&
      (!_pagedDirectory || !_loadingMore) &&
      _errorMessage == null;
  bool get _canRegister =>
      _canUseDirectory &&
      !_loadingInitial &&
      !_refreshing &&
      !_resultsStale &&
      PatientWorkspacePolicy(_role).canEdit;
  String? _errorMessage;
  Object? _lastError;

  @override
  void initState() {
    super.initState();
    widget.dataSource.sessionNavigationGuard?.addListener(_invalidate);
    unawaited(_loadPage(reset: true));
  }

  @override
  void dispose() {
    widget.dataSource.sessionNavigationGuard?.removeListener(_invalidate);
    _searchDebounce?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _pagedScroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant PatientDirectoryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dataSource, widget.dataSource)) {
      oldWidget.dataSource.sessionNavigationGuard?.removeListener(_invalidate);
      widget.dataSource.sessionNavigationGuard?.addListener(_invalidate);
      _invalidate();
    }
  }

  void _invalidate() {
    if (!mounted) return;
    _searchController.clear();
    _searchDebounce?.cancel();
    _requestGeneration++;
    setState(() {
      _selectedPatientId = null;
      _displayPage = 0;
      _invalidated = true;
      _role = null;
      _includeInactive = false;
      _patients = <Patient>[];
      _total = null;
      _loadingInitial = false;
      _loadingMore = false;
      _refreshing = false;
      _resultsStale = false;
      _errorMessage =
          'Session or clinic changed. Reopen the authorized patient directory.';
    });
  }

  bool get _canUseDirectory =>
      !_invalidated &&
      widget.dataSource.sessionNavigationGuard?.canAccessProtectedRoutes !=
          false;

  Future<void> _openAndRefresh(String path) async {
    if (!_canUseDirectory || (path == '/patients/register' && !_canRegister)) {
      return;
    }
    await context.push<void>(path);
    if (!mounted || !_canUseDirectory) return;
    _searchDebounce?.cancel();
    await _loadPage(reset: true);
  }

  Future<PatientPage> _readPage(int page) async {
    final search = _searchController.text.trim();
    if (!search.toLowerCase().startsWith('id:')) {
      return widget.dataSource.fetchPatients(
        search: search,
        page: page,
        perPage: _pageSize,
        activeOnly: !_includeInactive,
      );
    }
    final value = search.substring(3).trim();
    final id = int.tryParse(value);
    if (!RegExp(r'^[0-9]{1,18}$').hasMatch(value) || id == null || id <= 0) {
      throw const _InvalidPatientSearchId();
    }
    final rows = <Patient>[];
    try {
      final patient = await widget.dataSource.fetchPatient(patientId: id);
      if (patient.id != id) {
        throw const PatientReadScopeViolationException();
      }
      if (patient.isActive || _includeInactive) {
        rows.add(patient);
      }
    } on ApiException catch (error) {
      if (error.statusCode != 404) rethrow;
    }
    return PatientPage(
      items: rows,
      total: rows.length,
      page: 1,
      perPage: _pageSize,
    );
  }

  void _onSearchChanged(String query, {bool clearResults = false}) {
    _searchDebounce?.cancel();

    // Invalidate an in-flight request for the previous query immediately,
    // before the debounce timer allows the next query to be requested.
    _requestGeneration++;

    final retain =
        !clearResults &&
        !query.trim().toLowerCase().startsWith('id:') &&
        _patients.isNotEmpty;
    setState(() {
      _selectedPatientId = null;
      _displayPage = 0;
      if (!retain) {
        _patients = <Patient>[];
      }
      _page = 0;
      _total = null;
      _errorMessage = null;
      _lastError = null;
      _loadingInitial = !retain;
      _loadingMore = false;
      _refreshing = retain;
      _resultsStale = retain;
    });

    _searchDebounce = Timer(
      const Duration(milliseconds: 350),
      () => unawaited(_loadPage(reset: true)),
    );
  }

  Future<void> _loadPage({required bool reset}) async {
    if (!_canUseDirectory) return;
    if (!reset &&
        (_loadingInitial || _loadingMore || _refreshing || _resultsStale)) {
      return;
    }

    final generation = ++_requestGeneration;
    final requestedPage = reset ? 1 : _page + 1;
    final hasExistingResults = reset && _patients.isNotEmpty;

    setState(() {
      _errorMessage = null;
      _lastError = null;
      if (reset) {
        _displayPage = 0;
        _selectedPatientId = null;
        // Retained snapshots are visibly stale and noninteractive until confirmed.
        _loadingInitial = !hasExistingResults;
        _loadingMore = false;
        _refreshing = hasExistingResults;
      } else {
        _loadingMore = true;
      }
    });

    try {
      final role = await widget.dataSource.workspaceRole();
      final result = await _readPage(requestedPage);
      final confirmedRole = await widget.dataSource.workspaceRole();
      if (role != confirmedRole) {
        throw const PatientReadSessionMismatchException();
      }

      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _role = confirmedRole;
        _patients = reset
            ? result.items
            : <Patient>[..._patients, ...result.items];
        _page = result.page;
        _total = result.total;
        _loadingInitial = false;
        _loadingMore = false;
        _refreshing = false;
        _resultsStale = false;
      });
    } catch (error) {
      if (!mounted || generation != _requestGeneration) return;

      final accessRejected =
          error is AuthenticatedSessionUnavailableException ||
          error is PatientReadSessionMismatchException ||
          error is PatientReadScopeViolationException ||
          (error is ApiException &&
              const <int>{401, 403}.contains(error.statusCode));

      setState(() {
        _selectedPatientId = null;
        _lastError = error;
        _errorMessage = _messageFor(error);
        _loadingInitial = false;
        _loadingMore = false;
        _refreshing = false;

        if (accessRejected) {
          _role = null;
          // Never retain a displayed directory after authentication or
          // authorization has been rejected by the backend.
          _patients = <Patient>[];
          _page = 0;
          _total = 0;
          _resultsStale = false;
        } else if (reset && _patients.isNotEmpty) {
          // This is an in-memory snapshot, not a persistent offline cache.
          _resultsStale = true;
        } else if (_patients.isEmpty) {
          _resultsStale = false;
        }
      });
    }
  }

  String _messageFor(Object error) {
    if (error is PatientReadSessionMismatchException) {
      return 'Session or clinic changed. Patient results were cleared. Sign in or reopen the authorized clinic.';
    }
    if (error is PatientReadScopeViolationException) {
      return 'The backend returned a patient outside the authorized clinic. Results were cleared.';
    }
    if (error is AuthenticatedSessionUnavailableException) {
      return error.failure == AuthenticatedSessionAccessFailure.recoveryRequired
          ? 'Your saved session requires recovery before patient data can be loaded.'
          : 'No authenticated session is available. Return to sign in.';
    }
    if (error is ApiException) {
      if (error.statusCode == 401) {
        return 'The backend rejected this session (HTTP 401). Return to sign in, sign out, and authenticate again.';
      }
      if (error.statusCode == 403) {
        return 'Your account is not permitted to view the patient directory.';
      }
      return switch (error.kind) {
        ApiFailureKind.timeout =>
          'The patient request timed out. Check the connection and retry.',
        ApiFailureKind.connection =>
          'Cannot connect to the backend. Check the API address and network.',
        ApiFailureKind.httpStatus =>
          'The backend returned HTTP ${error.statusCode}. Retry or contact support.',
        ApiFailureKind.invalidResponse =>
          'The backend returned an invalid response. Retry or contact support.',
      };
    }
    if (error is _InvalidPatientSearchId) {
      return 'Enter a valid clinical Patient ID, for example id:123.';
    }
    if (error is FormatException) {
      return 'The backend returned incomplete or malformed patient data.';
    }
    return 'Unable to load patients. Check the connection and retry.';
  }

  bool get _needsSignIn =>
      _lastError is PatientReadSessionMismatchException ||
      _lastError is PatientReadScopeViolationException ||
      _lastError is AuthenticatedSessionUnavailableException ||
      (_lastError is ApiException &&
          (_lastError as ApiException).statusCode == 401);

  @override
  Widget build(BuildContext context) {
    return WindowsWorkstationShortcuts(
      onSearch: () => _searchFocusNode.requestFocus(),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Patient directory'),
          actions: [
            if (_canRegister)
              IconButton(
                key: const ValueKey('patient-register-button'),
                tooltip: 'Register patient',
                icon: const Icon(Icons.person_add_alt_1),
                onPressed: _canRegister
                    ? () => unawaited(_openAndRefresh('/patients/register'))
                    : null,
              ),
          ],
        ),
        body: LayoutBuilder(builder: (context, constraints) {
          final inline = _inlineAllowed &&
              constraints.maxWidth >= 1200 && constraints.maxHeight >= 520;
          final directory = _directoryPane(inline: inline);
          if (!inline) {
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1320),
                child: directory,
              ),
            );
          }
          final selected = _selectedPatientId;
          final showChart = _selectionFresh &&
              _patients.where((patient) => patient.id == selected).length == 1;
          return Row(
            key: const ValueKey('ui07-directory-split'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: constraints.maxWidth >= 1600 ? 350 : 310, child: PatientWorkspaceColors.premium
                  ? Material(color: workspaceTone(context, PatientWorkspaceColors.rail), child: directory)
                  : directory),
              const VerticalDivider(width: 1),
              Expanded(
                child: showChart && selected != null
                    ? KeyedSubtree(
                        key: ValueKey('ui07-selected-chart-$selected'),
                        child: widget.selectedChartBuilder!(context, selected),
                      )
                    : const PatientWorkspaceEmptySelection(),
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _directoryPane({required bool inline}) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Row(
            children: [
              Icon(
                Icons.folder_shared_outlined,
                color: Theme.of(context).colorScheme.primary,
                size: 28,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Patient records',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const Text(
                      'Search verified identities in your selected clinic.',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: TextField(
            key: const ValueKey('patient-search-field'),
            controller: _searchController,
            enabled: _canUseDirectory,
            focusNode: _searchFocusNode,
            onChanged: _onSearchChanged,
            onSubmitted: (_) {
              _searchDebounce?.cancel();
              unawaited(_loadPage(reset: true));
            },
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              labelText: 'Search patients',
              hintText: 'Name, patient number, or id:123',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _searchController.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchController.clear();
                        _onSearchChanged('');
                        setState(() {});
                      },
                    ),
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        SwitchListTile(
          key: const ValueKey('patient-include-inactive'),
          title: const Text('Include inactive patient records'),
          subtitle: const Text(
            'Directory discovery only; clinical eligibility is unchanged.',
          ),
          value: _includeInactive,
          onChanged: _canUseDirectory
              ? (value) {
                  setState(() => _includeInactive = value);
                  _onSearchChanged(
                    _searchController.text,
                    clearResults: true,
                  );
                }
              : null,
        ),
        if (_refreshing && _resultsStale)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              'Previous results — selection disabled while searching.',
            ),
          ),
        if (_total != null && _errorMessage == null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                patientWorkspaceUiStaged
                    ? 'Loaded ${_patients.length} of $_total'
                    : '$_total ${_includeInactive ? 'matching' : 'active'} patient${_total == 1 ? '' : 's'}',
              ),
            ),
          ),
        if (_loadingInitial || _refreshing)
          const LinearProgressIndicator(minHeight: 2),
        Flexible(
          fit: _pagedDirectory && !inline ? FlexFit.loose : FlexFit.tight,
          child: Opacity(
            opacity: _resultsStale || _refreshing ? 0.55 : 1,
            child: _buildResults(inline: inline),
          ),
        ),
        if (_patients.isNotEmpty &&
            (_errorMessage != null || _resultsStale || _refreshing))
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 8,
            ),
            child: Column(
              children: [
                if (_resultsStale)
                  const Text(
                    'Showing previously loaded patients. These results may be out of date.',
                    textAlign: TextAlign.center,
                  ),
                if (_errorMessage != null)
                  Text(_errorMessage!, textAlign: TextAlign.center),
                TextButton(
                  onPressed: _refreshing
                      ? null
                      : () =>
                            unawaited(_loadPage(reset: !_needsSignIn)),
                  child: Text(
                    _refreshing
                        ? 'Refreshing...'
                        : (_needsSignIn
                              ? 'Return to sign in'
                              : 'Retry'),
                  ),
                ),
              ],
            ),
          ),
        if (_pagedDirectory && _patients.isNotEmpty && _total != null &&
            _errorMessage == null && !_resultsStale && !_refreshing)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: WorkspaceLoadedPager(
              prefix: 'ui28-patient-page',
              start: _window.start, end: _window.end, total: _window.total,
              index: _window.index, pageCount: _window.pageCount,
              enabled: _selectionFresh && !_loadingMore,
              hasMore: _patients.length < _total!,
              fetching: _loadingMore,
              onPrevious: () => _moveDirectoryPage(_window.index - 1),
              onNext: () => _moveDirectoryPage(_window.index + 1),
              onFetch: () => unawaited(_fetchDirectoryPage()),
            ),
          )
        else if (!_pagedDirectory && _patients.isNotEmpty &&
            _total != null &&
            _patients.length < _total! &&
            _errorMessage == null &&
            !_resultsStale &&
            !_refreshing)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const ValueKey('patient-load-more-button'),
                onPressed: _loadingMore
                    ? null
                    : () => unawaited(_loadPage(reset: false)),
                icon: _loadingMore
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(Icons.expand_more),
                label: Text(_loadingMore ? 'Loading...' : 'Load more'),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildResults({required bool inline}) {
    if (_loadingInitial) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(
              key: ValueKey('patient-directory-loading'),
            ),
            SizedBox(height: 12),
            Text('Loading patients...'),
          ],
        ),
      );
    }

    if (_patients.isEmpty && _errorMessage != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.warning_amber_rounded, size: 42),
              const SizedBox(height: 12),
              Text(_errorMessage!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              if (_needsSignIn)
                ElevatedButton(
                  onPressed: () => context.go('/login'),
                  child: const Text('Return to sign in'),
                )
              else
                ElevatedButton.icon(
                  onPressed: () => unawaited(_loadPage(reset: true)),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
            ],
          ),
        ),
      );
    }

    if (_patients.isEmpty) {
      final hasSearch = _searchController.text.trim().isNotEmpty;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                hasSearch ? Icons.search_off : Icons.people_outline,
                size: 48,
              ),
              const SizedBox(height: 12),
              Text(
                hasSearch ? 'No matching patients' : 'No active patients found',
              ),
              if (hasSearch)
                TextButton(
                  onPressed: () {
                    _searchController.clear();
                    _onSearchChanged('');
                    setState(() {});
                  },
                  child: const Text('Clear search'),
                ),
            ],
          ),
        ),
      );
    }

    final visible = _pagedDirectory ? _window.rows : _patients;
    return RefreshIndicator(
      onRefresh: () => _loadPage(reset: true),
      child: ListView.separated(
        key: const ValueKey('patient-directory-list'),
        shrinkWrap: _pagedDirectory && !inline,
        controller: _pagedDirectory ? _pagedScroll : null,
        primary: inline || _pagedDirectory ? false : null,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        itemCount: visible.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final patient = visible[index];
          final selected = inline && _selectedPatientId == patient.id;
          return Card(
            color: patientWorkspaceUiStaged && selected
                ? workspaceTone(context, PatientWorkspaceColors.selection) : null,
            margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            shape: PatientWorkspaceColors.premium && selected
                ? RoundedRectangleBorder(
                    borderRadius: const BorderRadius.all(Radius.circular(8)),
                    side: BorderSide(color: workspaceTone(context, PatientWorkspaceColors.selectionBorder)),
                  )
                : null,
            child: ListTile(
              selected: selected,
              key: ValueKey('patient-row-${patient.id}'),
              leading: CircleAvatar(
                backgroundColor: PatientWorkspaceColors.premium
                    ? (selected ? workspaceTone(context, PatientWorkspaceColors.selectedAvatar) : workspaceTone(context, PatientWorkspaceColors.avatar))
                    : null,
                foregroundColor: PatientWorkspaceColors.premium
                    ? workspaceTone(context, PatientWorkspaceColors.ink) : null,
                child: Text(patient.firstName[0].toUpperCase()),
              ),
              title: Text(
                patient.fullName,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              subtitle: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Patient no. ${patient.patientNumber}'),
                  Text('Clinical Patient ID: ${patient.id}'),
                  if (!patient.isActive)
                    const Text('Inactive — historical record')
                  else if (patientWorkspaceUiStaged)
                    const Text('Active'),
                ],
              ),
              trailing: IconButton(
                key: ValueKey('copy-directory-patient-id-${patient.id}'),
                tooltip: 'Copy clinical Patient ID',
                icon: const Icon(Icons.copy_outlined),
                onPressed: !_canUseDirectory || _resultsStale || _refreshing ||
                        ((inline || _pagedDirectory) && !_selectionFresh)
                    ? null
                    : () => Clipboard.setData(
                        ClipboardData(text: '${patient.id}'),
                      ),
              ),
              onTap: !_canUseDirectory || _resultsStale || _refreshing ||
                      ((inline || _pagedDirectory) && !_selectionFresh)
                  ? null
                  : () {
                      if (inline && _inlineAllowed && _selectionFresh &&
                          _patients.where((row) => row.id == patient.id).length == 1 &&
                          (widget.canPreviewPatient?.call(patient.id) ?? true)) {
                        setState(() => _selectedPatientId = patient.id);
                      } else if (!inline ||
                          (_selectionFresh && _patients.where((row) =>
                            row.id == patient.id).length == 1 &&
                            widget.canPreviewPatient?.call(patient.id) == false)) {
                        unawaited(_openAndRefresh('/patients/${patient.id}'));
                      }
                    },
            ),
          );
        },
      ),
    );
  }
}

class _InvalidPatientSearchId implements Exception {
  const _InvalidPatientSearchId();
}
