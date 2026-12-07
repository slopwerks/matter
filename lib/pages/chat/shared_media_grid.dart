import 'package:material_ui/material_ui.dart';

import '../../src/rust/api/matrix.dart' as rust;
import '../../theme/tokens.dart';

class SharedMediaResultsView extends StatelessWidget {
  const SharedMediaResultsView({
    super.key,
    required this.results,
    required this.grid,
    required this.padding,
    required this.header,
    required this.footer,
    required this.itemBuilder,
    this.keyboardDismissBehavior = ScrollViewKeyboardDismissBehavior.manual,
    this.controller,
  });

  final List<rust.MessageSearchResult> results;
  final bool grid;
  final EdgeInsets padding;
  final Widget header;
  final Widget footer;
  final Widget Function(BuildContext, int, bool) itemBuilder;
  final ScrollViewKeyboardDismissBehavior keyboardDismissBehavior;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final months = <({String label, int start, int end})>[];
    if (grid) {
      for (var index = 0; index < results.length; index++) {
        final milliseconds = int.tryParse(results[index].timestamp);
        final date = milliseconds == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(milliseconds);
        final label = date == null ? '日期未知' : '${date.year}年${date.month}月';
        if (months.isNotEmpty && months.last.label == label) {
          final previous = months.removeLast();
          months.add((label: label, start: previous.start, end: index + 1));
        } else {
          months.add((label: label, start: index, end: index + 1));
        }
      }
    }
    return CustomScrollView(
      controller: controller,
      keyboardDismissBehavior: keyboardDismissBehavior,
      slivers: [
        SliverPadding(
          padding: padding.copyWith(bottom: 0),
          sliver: SliverToBoxAdapter(child: header),
        ),
        if (grid)
          for (final month in months) ...[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(padding.left, 16, padding.right, 8),
              sliver: SliverToBoxAdapter(
                child: Text(
                  month.label,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: padding.left),
              sliver: SliverLayoutBuilder(
                builder: (context, constraints) => SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: (constraints.crossAxisExtent / 150)
                        .floor()
                        .clamp(2, 8),
                    crossAxisSpacing: context.tokens.spacing.xs,
                    mainAxisSpacing: context.tokens.spacing.xs,
                  ),
                  itemCount: month.end - month.start,
                  itemBuilder: (context, index) =>
                      itemBuilder(context, month.start + index, true),
                ),
              ),
            ),
          ]
        else
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: padding.left),
            sliver: SliverList.builder(
              itemCount: results.length,
              itemBuilder: (context, index) =>
                  itemBuilder(context, index, false),
            ),
          ),
        SliverPadding(
          padding: padding.copyWith(top: 0),
          sliver: SliverToBoxAdapter(child: footer),
        ),
      ],
    );
  }
}
