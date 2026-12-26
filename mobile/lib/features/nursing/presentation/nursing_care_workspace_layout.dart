import 'package:flutter/material.dart';
import 'package:clinic_system_pro/presentation/theme/premium_workspace_theme.dart';

/// Presentation-only gate. Existing APIs, route guards and one-shot workflows
/// own identity, reads, writes and reconciliation.
const nursingCareWorkspaceUiStaged = premiumWorkspaceThemeStaged &&
    bool.fromEnvironment('CSP_NURSING_CARE_UI_STAGED');

class NursingCarePage extends StatelessWidget {
  const NursingCarePage({
    super.key,
    required this.title,
    required this.scope,
    required this.children,
  });

  final String title;
  final List<Widget> scope;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final inherited = Theme.of(context);
    final theme = workspaceThemeFor(context, applyPremiumWorkspaceTheme(
      inherited.brightness == Brightness.dark
          ? inherited
          : ThemeData.dark(useMaterial3: true),
    ));
    return Theme(
      data: theme,
      child: Builder(builder: (context) => ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: LayoutBuilder(builder: (context, constraints) {
          final inset = constraints.maxWidth < 600 ? 12.0 : 20.0;
          return Semantics(
            label: title,
            container: true,
            child: ListView(
            padding: EdgeInsets.all(inset),
            children: [
              if (scope.isNotEmpty) ...[
                NursingPanel(title: 'Admission scope', children: scope),
                const SizedBox(height: 12),
              ],
              for (final child in children) ...[
                child,
                const SizedBox(height: 12),
              ],
            ],
          ));
        }),
      )),
    );
  }
}

/// The two panels size to their content instead of stretching a short queue
/// to the height of an unrelated editor. At narrow widths they stack.
class NursingAdaptiveColumns extends StatelessWidget {
  const NursingAdaptiveColumns({
    super.key,
    required this.leading,
    required this.detail,
  });

  final Widget leading;
  final Widget detail;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => constraints.maxWidth >= 880
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 4, child: leading),
              const SizedBox(width: 12),
              Expanded(flex: 6, child: detail),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [leading, const SizedBox(height: 12), detail],
          ),
  );
}

class NursingPanel extends StatelessWidget {
  const NursingPanel({super.key, required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 10),
            ...children.expand((child) => [child, const SizedBox(height: 8)]),
          ],
        ),
      ),
    );
  }
}

/// Scope inputs wrap without changing the existing controllers or callbacks.
class NursingScopeControls extends StatelessWidget {
  const NursingScopeControls({super.key, required this.controls});

  final List<Widget> controls;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 720;
      return Wrap(
        spacing: 10,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (var i = 0; i < controls.length; i++)
            SizedBox(
              width: !wide ? constraints.maxWidth : i == 0 ? 220.0 : null,
              child: controls[i],
            ),
        ],
      );
    },
  );
}

/// Only already-verified, loaded records are filtered/paged. No API calls,
/// aggregate guesses, automatic selection, or mutation authority.
class NursingLocalList<T> extends StatefulWidget {
  const NursingLocalList({
    super.key,
    required this.records,
    required this.noun,
    required this.label,
    required this.row,
    required this.enabled,
  });

  final List<T> records;
  final String noun;
  final String Function(T) label;
  final Widget Function(BuildContext, T) row;
  final bool enabled;

  @override
  State<NursingLocalList<T>> createState() => _NursingLocalListState<T>();
}

class _NursingLocalListState<T> extends State<NursingLocalList<T>> {
  static const _pageSize = 5;
  String _query = '';
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final filtered = widget.records.where((record) =>
        widget.label(record).toLowerCase().contains(_query)).toList();
    final totalPages = (filtered.length + _pageSize - 1) ~/ _pageSize;
    final page = totalPages == 0 ? 0 : _page.clamp(0, totalPages - 1).toInt();
    final start = page * _pageSize;
    final rows = filtered.skip(start).take(_pageSize).toList();
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          enabled: widget.enabled,
          decoration: InputDecoration(
            labelText: 'Search loaded ${widget.noun}',
            prefixIcon: const Icon(Icons.search, size: 18),
          ),
          onChanged: (value) => setState(() {
            _query = value.trim().toLowerCase();
            _page = 0;
          }),
        ),
        const SizedBox(height: 10),
        if (rows.isEmpty)
          Text(widget.records.isEmpty
              ? 'No ${widget.noun} returned for this admission.'
              : 'No loaded ${widget.noun} match the search.')
        else
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: colors.outlineVariant),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Column(
              children: [
                for (var i = 0; i < rows.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  ListTileTheme(
                    dense: true,
                    selectedColor: colors.primary,
                    selectedTileColor: workspaceTone(context, PremiumWorkspacePalette.selection),
                    child: widget.row(context, rows[i]),
                  ),
                ],
              ],
            ),
          ),
        const SizedBox(height: 6),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              rows.isEmpty
                  ? '0 of ${widget.records.length} loaded'
                  : '${start + 1}–${start + rows.length} of ${filtered.length} matching · ${widget.records.length} loaded',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Previous ${widget.noun} page',
                  onPressed: widget.enabled && page > 0
                      ? () => setState(() => _page = page - 1) : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Text('Page ${totalPages == 0 ? 0 : page + 1}/$totalPages'),
                IconButton(
                  tooltip: 'Next ${widget.noun} page',
                  onPressed: widget.enabled && page + 1 < totalPages
                      ? () => setState(() => _page = page + 1) : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

/// A selected identity is local to this immutable verified review. The
/// caller keys the browser to the review; it never guesses another record.
class NursingRecordBrowser<T extends Object> extends StatefulWidget {
  const NursingRecordBrowser({
    super.key,
    required this.title,
    required this.records,
    required this.identity,
    required this.label,
    required this.enabled,
    required this.row,
    required this.detail,
    this.onSelect,
    this.extra,
  });

  final String title;
  final List<T> records;
  final int Function(T) identity;
  final String Function(T) label;
  final bool enabled;
  final Widget Function(BuildContext, T, bool, VoidCallback?) row;
  final List<Widget> Function(BuildContext, T) detail;
  final VoidCallback? onSelect;
  final Widget? extra;

  @override
  State<NursingRecordBrowser<T>> createState() => _NursingRecordBrowserState<T>();
}

class _NursingRecordBrowserState<T extends Object> extends State<NursingRecordBrowser<T>> {
  int? _selectedId;

  @override
  Widget build(BuildContext context) {
    final matches = widget.records.where((record) =>
        widget.identity(record) == _selectedId).toList();
    final selected = matches.length == 1 ? matches.single : null;
    final extra = widget.extra;
    return NursingAdaptiveColumns(
      leading: NursingPanel(
        title: widget.title,
        children: [
          NursingLocalList<T>(
            records: widget.records,
            noun: widget.title.toLowerCase(),
            label: widget.label,
            enabled: widget.enabled,
            row: (context, record) => widget.row(
              context, record, widget.identity(record) == _selectedId,
              widget.enabled ? () {
                if (_selectedId == widget.identity(record)) {
                  return;
                }
                widget.onSelect?.call();
                setState(() => _selectedId = widget.identity(record));
              } : null,
            ),
          ),
        ],
      ),
      detail: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          NursingPanel(
            title: 'Selected record',
            children: selected == null
                ? [const Text('Select a record from the loaded worklist.')]
                : widget.detail(context, selected),
          ),
          if (extra != null) ...[const SizedBox(height: 12), extra],
        ],
      ),
    );
  }
}
