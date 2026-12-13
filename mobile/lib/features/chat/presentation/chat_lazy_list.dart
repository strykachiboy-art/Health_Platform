import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

/// One scroll owner, lazy variable-height rows, stable identities across refresh.
/// Only the small non-row header and footer are constructed eagerly.
class ChatLazyList extends StatelessWidget {
  const ChatLazyList({
    super.key,
    this.scrollKey,
    this.controller,
    this.padding = EdgeInsets.zero,
    required this.header,
    required this.footer,
    required this.rowIds,
    required this.rowBuilder,
    this.onUserScroll,
  });

  final Key? scrollKey;
  final ScrollController? controller;
  final EdgeInsetsGeometry padding;
  final List<Widget> header;
  final List<Widget> footer;
  final List<String> rowIds;
  final IndexedWidgetBuilder rowBuilder;
  final VoidCallback? onUserScroll;

  @override
  Widget build(BuildContext context) {
    final indices = <String, int>{
      for (var i = 0; i < rowIds.length; i++) rowIds[i]: i + 1,
    };
    return NotificationListener<UserScrollNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 &&
            notification.direction != ScrollDirection.idle) {
          onUserScroll?.call();
        }
        return false;
      },
      child: ListView.builder(
        key: scrollKey,
        controller: controller,
        primary: false,
        padding: padding,
        itemCount: rowIds.length + 2,
        findChildIndexCallback: (key) {
          if (key is ValueKey<String>) {
            return indices[key.value];
          }
          return null;
        },
        itemBuilder: (context, index) {
          if (index == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: header,
            );
          }
          if (index == rowIds.length + 1) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: footer,
            );
          }
          return KeyedSubtree(
            key: ValueKey<String>(rowIds[index - 1]),
            child: rowBuilder(context, index - 1),
          );
        },
      ),
    );
  }
}

/// Variable-height lazy lists estimate their extent until the tail is laid out.
/// Recheck after layout, never loop indefinitely, and stop if ownership changes.
void followChatEnd(ScrollController controller, bool Function() isCurrent) {
  var remaining = 16;
  double? previousExtent;
  void step(Duration _) {
    if (!isCurrent() || !controller.hasClients) {
      return;
    }
    final position = controller.position;
    if (!position.hasContentDimensions || !position.maxScrollExtent.isFinite) {
      return;
    }
    final end = position.maxScrollExtent;
    final distance = (end - position.pixels).abs();
    final oldExtent = previousExtent;
    if (distance <= 0.5 && oldExtent != null &&
        (end - oldExtent).abs() <= 0.5) {
      return;
    }
    previousExtent = end;
    if (distance > 0.5) {
      controller.jumpTo(end);
    }
    if (--remaining > 0) {
      WidgetsBinding.instance.addPostFrameCallback(step);
      WidgetsBinding.instance.scheduleFrame();
    }
  }
  WidgetsBinding.instance.addPostFrameCallback(step);
  WidgetsBinding.instance.scheduleFrame();
}
