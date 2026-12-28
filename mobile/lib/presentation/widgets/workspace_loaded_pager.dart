import 'package:flutter/material.dart';

/// A bounded slice of already retrieved data, never an asserted server page.
class LoadedWorkspacePage<T> {
  LoadedWorkspacePage(List<T> loaded, int requested, int size)
      : assert(size > 0),
        total = loaded.length,
        pageCount = loaded.isEmpty ? 1 : (loaded.length + size - 1) ~/ size {
    index = requested.clamp(0, pageCount - 1).toInt();
    start = index * size;
    end = (start + size).clamp(0, total).toInt();
    rows = loaded.sublist(start, end);
  }
  final int total;
  final int pageCount;
  late final int index;
  late final int start;
  late final int end;
  late final List<T> rows;
}

class WorkspaceLoadedPager extends StatelessWidget {
  const WorkspaceLoadedPager({
    super.key,
    required this.prefix,
    required this.start,
    required this.end,
    required this.total,
    required this.index,
    required this.pageCount,
    required this.enabled,
    required this.hasMore,
    required this.fetching,
    required this.onPrevious,
    required this.onNext,
    required this.onFetch,
  });
  final String prefix;
  final int start, end, total, index, pageCount;
  final bool enabled, hasMore, fetching;
  final VoidCallback onPrevious, onNext, onFetch;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(children: [
        IconButton(
          key: ValueKey('$prefix-previous'),
          tooltip: 'Previous loaded page',
          onPressed: enabled && index > 0 ? onPrevious : null,
          icon: const Icon(Icons.chevron_left),
        ),
        Expanded(child: Text(
          total == 0 ? 'No loaded matches' :
          '${start + 1}–$end of $total loaded',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        )),
        IconButton(
          key: ValueKey('$prefix-next'),
          tooltip: index + 1 < pageCount ? 'Next loaded page' :
              (hasMore ? 'Read next server page' : 'Next loaded page'),
          onPressed: !enabled ? null : index + 1 < pageCount ? onNext :
              hasMore ? onFetch : null,
          icon: const Icon(Icons.chevron_right),
        ),
      ]),
      Text(fetching ? 'Reading next server page…' :
        'Loaded page ${index + 1} of $pageCount${hasMore ? ' · more on server' : ''}',
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodySmall),
    ],
  );
}
