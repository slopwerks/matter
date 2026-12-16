import 'package:material_ui/material_ui.dart';

import '../../providers/search_navigation_provider.dart';
import 'search_filters_dialog.dart';
import '../../theme/tokens.dart';
import '../../widgets/floating_app_bar.dart';
import '../../widgets/glass.dart';

class SearchNavigationControls extends StatelessWidget {
  const SearchNavigationControls({
    super.key,
    required this.state,
    required this.onPrevious,
    required this.onNext,
    required this.onResults,
    required this.onClose,
    required this.onRetry,
  });

  final SearchNavigationState state;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onResults;
  final VoidCallback onClose;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final session = state.session!;
    final index = session.index;
    final filterLabel = messageSearchFiltersLabel(session.filters);
    final label = session.query.isNotEmpty
        ? session.query
        : filterLabel.isNotEmpty
        ? filterLabel
        : '搜索';
    final counter =
        '${index < 0 ? '—' : index + 1} / ${session.results.length}${session.canLoadMore ? '+' : ''}';
    return ClipRRect(
      borderRadius: BorderRadius.circular(context.tokens.radii.surface),
      child: Stack(
        children: [
          Positioned.fill(
            child: GlassPanel(
              radius: context.tokens.radii.surface,
              child: const SizedBox.shrink(),
            ),
          ),
          Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: kMinInteractiveDimension,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: context.tokens.spacing.xs,
                    ),
                    child: MaterialToolbar(
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: '返回搜索结果',
                            onPressed: state.busy ? null : onResults,
                            icon: const Icon(Icons.manage_search_rounded),
                          ),
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelLarge,
                                  ),
                                ),
                                Text(
                                  ' · $counter',
                                  maxLines: 1,
                                  style: Theme.of(context).textTheme.labelLarge
                                      ?.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: '下一条结果（较早）',
                            onPressed:
                                state.busy ||
                                    index < 0 ||
                                    (index + 1 >= session.results.length &&
                                        !session.canLoadMore)
                                ? null
                                : onNext,
                            icon: const Icon(Icons.keyboard_arrow_up_rounded),
                          ),
                          IconButton(
                            tooltip: '上一条结果（较新）',
                            onPressed: state.busy || index <= 0
                                ? null
                                : onPrevious,
                            icon: const Icon(Icons.keyboard_arrow_down_rounded),
                          ),
                          IconButton(
                            tooltip: '关闭搜索导航',
                            onPressed: onClose,
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (state.error != null)
                  TextButton(
                    onPressed: state.busy ? null : onRetry,
                    child: Text(
                      state.error!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          ),
          if (state.busy)
            const Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(child: LinearProgressIndicator()),
            ),
        ],
      ),
    );
  }
}
