import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/auth_provider.dart';
import '../../providers/search_navigation_provider.dart';
import '../../providers/chat_provider.dart';
import '../../src/rust/api/matrix.dart' as rust;
import '../../theme/neu_colors.dart';
import '../../theme/material_theme.dart';
import '../../theme/tokens.dart';
import '../../widgets/app_avatar.dart';
import '../../widgets/floating_app_bar.dart';
import '../../widgets/glass.dart';
import '../../widgets/max_content_width.dart';
import '../../widgets/material_root_header.dart';
import '../../widgets/material_list_detail.dart';
import '../../widgets/neu_action.dart';
import '../../widgets/app_search_field.dart';
import '../../widgets/neu_surface.dart';
import 'chat_list_item.dart';
import 'chat_timestamp.dart';
import 'material_message_preview.dart';

import 'search_results_refresh.dart';
import 'search_filters_dialog.dart';
import 'search_media_preview.dart';
import 'shared_media_grid.dart';
import 'open_search_result.dart';

part 'room_shared_media_page.dart';

const _searchInitialPageSize = 60;
const _searchPageSize = 30;
const _searchHistoryEmptyPageLimit = 8;

/// 搜索框行的实测高度:上下内边距 8/4 加输入框自身高度 50。
const _searchFieldRowHeight = 62.0;

List<rust.ChatRoom> filterRoomsForSearch(
  List<rust.ChatRoom> rooms,
  String query,
) {
  final normalized = query.trim().toLowerCase();
  if (normalized.isEmpty) return const [];
  return rooms.where((room) {
    if (room.roomState != 'joined') return false;
    return room.name.toLowerCase().contains(normalized) ||
        room.id.toLowerCase().contains(normalized);
  }).toList();
}

class ChatSearchPage extends ConsumerStatefulWidget {
  final String? roomId;
  final bool sharedMedia;
  final bool returnSelection;
  final SearchNavigationSession? initialSearch;
  final ValueChanged<rust.MessageSearchResult>? onResultSelected;

  const ChatSearchPage({
    super.key,
    this.roomId,
    this.sharedMedia = false,
    this.returnSelection = true,
    this.initialSearch,
    this.onResultSelected,
  });

  static Future<String?> open(
    BuildContext anchor, {
    String? roomId,
    BuildContext? entry,
    bool sharedMedia = false,
    bool returnSelection = true,
    SearchNavigationSession? initialSearch,
    ValueChanged<rust.MessageSearchResult>? onResultSelected,
  }) {
    final page = ChatSearchPage(
      roomId: roomId,
      sharedMedia: sharedMedia,
      returnSelection: returnSelection,
      initialSearch: initialSearch,
      onResultSelected: onResultSelected,
    );
    if (sharedMedia) {
      return MaterialListDetail.push<String>(
        anchor,
        MaterialPageRoute(builder: (_) => page),
      );
    }
    final navigator = Navigator.of(anchor);
    if (!anchor.isMaterial || MaterialRootHeader.isCompact(anchor)) {
      return navigator.push(MaterialPageRoute<String>(builder: (_) => page));
    }
    // Re-measure the originating pane when the window or keyboard changes.
    return showDialog<String>(
      context: anchor,
      useRootNavigator: false,
      useSafeArea: false,
      builder: (context) => LayoutBuilder(
        builder: (context, constraints) {
          if (!anchor.mounted || MaterialRootHeader.isCompact(context)) {
            return page;
          }
          final pane = anchor.findRenderObject() as RenderBox?;
          final overlay =
              navigator.overlay?.context.findRenderObject() as RenderBox?;
          if (pane == null || overlay == null || !pane.hasSize) return page;
          final origin = pane.localToGlobal(Offset.zero, ancestor: overlay);
          final field = entry?.mounted == true
              ? entry!.findRenderObject() as RenderBox?
              : null;
          final fieldOrigin = field?.localToGlobal(
            Offset.zero,
            ancestor: overlay,
          );
          final width = roomId == null
              ? math.max(pane.size.width, 400.0)
              : pane.size.width;
          final size = constraints.biggest;
          final panelWidth = math.min(width, size.width);
          final left = (fieldOrigin?.dx ?? origin.dx).clamp(
            0.0,
            size.width - panelWidth,
          );
          final top = (fieldOrigin?.dy ?? origin.dy).clamp(0.0, size.height);
          return Stack(
            children: [
              Positioned(
                left: left,
                top: top,
                width: panelWidth,
                height: math.min(pane.size.height, size.height - top),
                child: Material(
                  shape: Theme.of(context).cardTheme.shape,
                  clipBehavior: Clip.antiAlias,
                  child: page,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  @override
  ConsumerState<ChatSearchPage> createState() => _ChatSearchPageState();
}

class _ChatSearchPageState extends ConsumerState<ChatSearchPage>
    with SingleTickerProviderStateMixin {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  Timer? _debounce;
  String _query = '';
  String _activeQuery = '';
  TabController? _tabController;
  int _selectedTab = 0;
  rust.MessageSearchFilters _filters = const rust.MessageSearchFilters();
  late final String? _entryAccount;
  String? _account;

  bool get _isRoomSearch => widget.roomId != null;

  @override
  void initState() {
    super.initState();
    _entryAccount = ref.read(activeUserIdProvider);
    _account = _entryAccount;
    if (widget.initialSearch case final initial?) {
      _controller.text = initial.query;
      _query = initial.query;
      _activeQuery = initial.query;
      _filters = initial.filters;
    }
    if (!_isRoomSearch) {
      _tabController = TabController(length: 2, vsync: this)
        ..addListener(_handleTabChanged);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.sharedMedia) _focusNode.requestFocus();
    });
  }

  void _handleTabChanged() {
    final index = _tabController?.index ?? 0;
    if (index == _selectedTab || !mounted) return;
    setState(() => _selectedTab = index);
    if (index != 0) _cancelPendingMessageSearch();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _cancelPendingMessageSearch();
    _tabController
      ?..removeListener(_handleTabChanged)
      ..dispose();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    if (value.trim() != _activeQuery) _cancelPendingMessageSearch();
    setState(() {
      _query = value;
    });
    _debounce = Timer(const Duration(milliseconds: 280), () {
      if (!mounted) return;
      setState(() => _activeQuery = value.trim());
    });
  }

  void _onQuerySubmitted(String value) {
    _debounce?.cancel();
    final submitted = value.trim();
    if (submitted == _activeQuery) return;
    _cancelPendingMessageSearch();
    setState(() {
      _query = value;
      _activeQuery = submitted;
    });
  }

  void _clearQuery() {
    _debounce?.cancel();
    _cancelPendingMessageSearch();
    _controller.clear();
    setState(() {
      _query = '';
      _activeQuery = '';
    });
    _focusNode.requestFocus();
  }

  void _cancelPendingMessageSearch() {
    if (_activeQuery.isEmpty && !hasMessageSearchFilters(_filters)) return;
    try {
      unawaited(
        rust.cancelMessageSearch(roomId: widget.roomId).catchError((_) {}),
      );
    } catch (_) {
      // Widget tests can override the provider without initializing Rust.
    }
  }

  Future<void> _editFilters() async {
    final account = ref.read(activeUserIdProvider);
    final filters = await showDialog<rust.MessageSearchFilters>(
      context: context,
      builder: (_) => SearchFiltersDialog(
        filters: _filters,
        roomId: widget.roomId,
        requireKind: widget.sharedMedia,
      ),
    );
    if (!mounted ||
        account != ref.read(activeUserIdProvider) ||
        filters == null ||
        filters == _filters) {
      return;
    }
    _cancelPendingMessageSearch();
    setState(() => _filters = filters);
  }

  Widget _filterButton() => IconButton(
    tooltip: hasMessageSearchFilters(_filters)
        ? '修改搜索筛选：${messageSearchFiltersLabel(_filters)}'
        : '筛选发送者、日期和类型',
    onPressed: _editFilters,
    icon: Icon(
      hasMessageSearchFilters(_filters)
          ? Icons.filter_alt
          : Icons.filter_alt_outlined,
    ),
  );

  Widget? _filterRow() {
    if (!_isRoomSearch && _selectedTab != 0) return null;
    if (!hasMessageSearchFilters(_filters)) return null;
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          Expanded(
            child: TextButton(
              onPressed: _editFilters,
              child: Text(
                messageSearchFiltersLabel(_filters),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          IconButton(
            tooltip: '清除筛选',
            icon: const Icon(Icons.filter_alt_off_outlined),
            onPressed: () {
              _cancelPendingMessageSearch();
              setState(() => _filters = const rust.MessageSearchFilters());
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(activeUserIdProvider);
    if (account != _account) {
      _account = account;
      _debounce?.cancel();
      _query = '';
      _activeQuery = '';
      _filters = const rust.MessageSearchFilters();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _query.isEmpty) _controller.clear();
      });
    }
    if (widget.sharedMedia) {
      return RoomSharedMediaPage(
        roomId: widget.roomId,
        returnSelection: widget.returnSelection,
        initialSearch: widget.initialSearch,
        onResultSelected: widget.onResultSelected,
      );
    }
    final colors = context.neu;
    final searchFieldRowHeight = context.isMaterial
        ? 68.0
        : _searchFieldRowHeight;
    final searchField = AppSearchField(
      key: const ValueKey('chat-search-field'),
      controller: _controller,
      focusNode: _focusNode,
      hint: _isRoomSearch ? '搜索此聊天的消息' : '搜索消息或聊天',
      textInputAction: TextInputAction.search,
      trailing: _query.isEmpty
          ? null
          : context.isMaterial
          ? IconButton(
              icon: const Icon(Icons.close),
              tooltip: '清除搜索',
              onPressed: _clearQuery,
            )
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _clearQuery,
              child: const Icon(Icons.close_rounded),
            ),
      onChanged: _onQueryChanged,
      onSubmitted: _onQuerySubmitted,
    );
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(
        NeuSpacing.sm,
        NeuSpacing.sm,
        NeuSpacing.lg,
        NeuSpacing.xs,
      ),
      child: Row(
        children: [
          NeuIconButton(
            icon: context.isMaterial
                ? Icons.arrow_back_rounded
                : Icons.arrow_back_ios_new_rounded,
            size: context.isMaterial ? 44 : 40,
            tooltip: '返回',
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: NeuSpacing.sm),
          Expanded(child: searchField),
          if (_isRoomSearch || _selectedTab == 0) _filterButton(),
        ],
      ),
    );

    final tabBar = _isRoomSearch
        ? null
        : TabBar(
            controller: _tabController,
            tabs: const [
              Tab(text: '消息'),
              Tab(text: '聊天'),
            ],
            labelColor: context.isMaterial ? null : colors.accent,
            unselectedLabelColor: context.isMaterial
                ? null
                : colors.textTertiary,
            indicatorColor: context.isMaterial ? null : colors.accent,
            dividerColor: context.isMaterial ? null : colors.hairline,
          );
    // 浮动标题栏的高度(搜索框行 + 标签栏),同时用作结果列表的顶部内边距
    // 和渐变模糊层的高度,结果滚动时从标题栏下方穿过。
    final viewPaddingTop = MediaQuery.viewPaddingOf(context).top;
    final filterContent = _filterRow();
    final filterRow = filterContent == null
        ? null
        : SizedBox(
            height: 48,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: context.tokens.spacing.sm,
              ),
              child: context.isMaterial
                  ? Material(
                      color: context.tokens.surfaces.overlay,
                      borderRadius: BorderRadius.circular(
                        context.tokens.radii.surface,
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: filterContent,
                    )
                  : GlassPanel(
                      radius: context.tokens.radii.surface,
                      child: filterContent,
                    ),
            ),
          );
    final headerHeight =
        searchFieldRowHeight +
        (tabBar?.preferredSize.height ?? 0) +
        (filterRow == null ? 0 : 48);
    final bottom = tabBar == null && filterRow == null
        ? null
        : PreferredSize(
            preferredSize: Size.fromHeight(
              (tabBar?.preferredSize.height ?? 0) +
                  (filterRow == null ? 0 : 48),
            ),
            child: Column(children: [?tabBar, ?filterRow]),
          );
    final topInset = viewPaddingTop + headerHeight;

    final messageSearchKey = ValueKey(
      Object.hash(
        'message-search',
        ref.watch(activeUserIdProvider),
        widget.roomId,
      ),
    );
    final body = _isRoomSearch
        ? _MessageSearchResults(
            key: messageSearchKey,
            active: _query.trim() == _activeQuery,
            query: _activeQuery,
            filters: _filters,
            returnSelection: widget.returnSelection,
            sharedMedia: widget.sharedMedia,
            initialSearch: ref.watch(activeUserIdProvider) == _entryAccount
                ? widget.initialSearch
                : null,
            onResultSelected: widget.onResultSelected,
            roomId: widget.roomId,
            topInset: topInset,
          )
        : TabBarView(
            controller: _tabController,
            children: [
              _MessageSearchResults(
                key: messageSearchKey,
                active: _selectedTab == 0 && _query.trim() == _activeQuery,
                query: _activeQuery,
                filters: _filters,
                initialSearch: ref.watch(activeUserIdProvider) == _entryAccount
                    ? widget.initialSearch
                    : null,
                onResultSelected: widget.onResultSelected,
                topInset: topInset,
              ),
              _RoomSearchResults(
                active: _selectedTab == 1,
                query: _query,
                topInset: topInset,
              ),
            ],
          );

    final scaffold = Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: context.isMaterial ? null : colors.base,
      extendBodyBehindAppBar: context.isMaterial,
      appBar: context.isMaterial
          ? buildFloatingAppBar(
              leading: IconButton(
                icon: const Icon(Icons.arrow_back),
                tooltip: '返回',
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              toolbarHeight: searchFieldRowHeight,
              title: MaxContentWidth(child: searchField),
              actions: [
                if (_isRoomSearch || _selectedTab == 0) _filterButton(),
              ],
              bottom: bottom,
            )
          : null,
      body: Stack(
        children: [
          Positioned.fill(
            child: context.isMaterial ? MaxContentWidth(child: body) : body,
          ),
          // 渐变模糊层:柔和过渡从标题栏下方滚过的内容。
          if (!context.isMaterial)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: topInset,
              child: const TopFadeBlur(useShader: true),
            ),
          // 标题栏移到上方浮层,结果从它下方穿过。
          if (!context.isMaterial)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: SizedBox(
                  height: headerHeight,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [header, ?tabBar, ?filterRow],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _debounce?.cancel();
          _cancelPendingMessageSearch();
        }
      },
      child: scaffold,
    );
  }
}

class _MessageSearchResults extends ConsumerStatefulWidget {
  final bool active;
  final String query;
  final String? roomId;
  final rust.MessageSearchFilters filters;
  final bool returnSelection;

  /// 浮动标题栏占用的顶部内边距(设备顶部安全区 + 标题栏高度)。
  final double topInset;

  const _MessageSearchResults({
    super.key,
    this.active = true,
    required this.query,
    this.roomId,
    required this.filters,
    this.returnSelection = true,
    this.sharedMedia = false,
    this.initialSearch,
    this.onResultSelected,
    required this.topInset,
  });

  final bool sharedMedia;
  final SearchNavigationSession? initialSearch;
  final ValueChanged<rust.MessageSearchResult>? onResultSelected;

  @override
  ConsumerState<_MessageSearchResults> createState() =>
      _MessageSearchResultsState();
}

class _MessageSearchResultsState extends ConsumerState<_MessageSearchResults> {
  final Map<String, rust.MessageSearchResult> _completedResults = {};
  late final ScrollController _resultsScroll;
  bool _navigationAway = false;
  bool _hasSearched = false;
  bool _retrySearchOnActivation = false;
  bool _restoringResults = false;
  @override
  void initState() {
    super.initState();
    _searchAccount = ref.read(activeUserIdProvider);
    final initial = widget.initialSearch;
    _resultsScroll = ScrollController(
      initialScrollOffset: initial?.scrollOffset ?? 0,
    );
    if (initial != null) {
      _restoringResults = true;
      for (final result in initial.results) {
        _completedResults['${result.roomId}\n${result.eventId}'] = result;
      }
      _progressivePage = rust.MessageSearchPage(
        results: initial.results,
        hasMore: initial.hasMore,
        terms: initial.terms,
        historyComplete: initial.historyComplete,
      );
    }
  }

  List<String> _terms = const [];
  int _offset = 0;
  int _backfillGeneration = 0;
  bool _backfillRunning = false;
  Object? _backfillError;
  Object? _refreshError;
  rust.MessageSearchPage? _progressivePage;
  SearchResultsRefresh? _resultRefresh;
  bool _historyExhausted = false;
  bool _historyPaused = false;
  bool _autoLoadScheduled = false;
  bool _userScrolling = false;
  String? _searchAccount;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == true) _navigationAway = false;
  }

  void _resetSearch() {
    _resultRefresh?.dispose();
    _resultRefresh = null;
    _historyExhausted = false;
    _historyPaused = false;
    _autoLoadScheduled = false;
    _userScrolling = false;
    _backfillGeneration++;
    _backfillRunning = false;
    _backfillError = null;
    _refreshError = null;
    _progressivePage = null;
    _restoringResults = false;
    _hasSearched = false;
    _retrySearchOnActivation = false;
    _completedResults.clear();
    _terms = const [];
    _offset = 0;
    final generation = _backfillGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          generation == _backfillGeneration &&
          _resultsScroll.hasClients) {
        _resultsScroll.jumpTo(0);
      }
    });
  }

  @override
  void didUpdateWidget(covariant _MessageSearchResults oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query ||
        oldWidget.filters != widget.filters ||
        oldWidget.roomId != widget.roomId) {
      _resetSearch();
    } else if (oldWidget.active != widget.active) {
      if (_hasSearched) {
        final provider = messageSearchProvider(_request);
        if (!widget.active) {
          final search = ref.read(provider);
          _retrySearchOnActivation = search.isLoading || search.hasError;
        } else if (_retrySearchOnActivation) {
          _retrySearchOnActivation = false;
          final request = _request;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !widget.active || request != _request) return;
            ref.invalidate(provider);
          });
        }
      }
      _backfillGeneration++;
      _backfillRunning = false;
      _autoLoadScheduled = false;
      _userScrolling = false;
      _resultRefresh?.dispose();
      _resultRefresh = null;
      if (widget.active &&
          _hasSearched &&
          (_historyPaused || _historyExhausted)) {
        final generation = _backfillGeneration;
        final account = ref.read(activeUserIdProvider);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_searchStillCurrent(generation, account)) return;
          _ensureResultRefresh(generation, account).request(immediate: true);
        });
      }
    }
  }

  @override
  void dispose() {
    _resultsScroll.dispose();
    _resultRefresh?.dispose();
    _backfillGeneration++;
    super.dispose();
  }

  MessageSearchRequest get _request {
    return MessageSearchRequest(
      query: widget.query,
      roomId: widget.roomId,
      filters: widget.filters,
      offset: _offset,
      limit: _offset == 0
          ? math.max(
              _searchInitialPageSize,
              widget.initialSearch?.results.length ?? 0,
            )
          : _searchPageSize,
    );
  }

  void _scheduleLoadMore(MessageSearchRequest request) {
    if (_autoLoadScheduled ||
        ref.read(messageSearchProvider(request)).isLoading) {
      return;
    }
    _autoLoadScheduled = true;
    final generation = _backfillGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _autoLoadScheduled = false;
      if (!mounted ||
          !widget.active ||
          generation != _backfillGeneration ||
          request != _request) {
        return;
      }
      final current = ref.read(messageSearchProvider(request));
      if (current.isLoading || current.hasError) return;
      final page = _progressivePage ?? current.asData?.value;
      if (page?.hasMore == true) _loadMore(page!, request);
    });
  }

  void _loadMore(rust.MessageSearchPage page, MessageSearchRequest request) {
    final nextOffset = request.offset + request.limit;
    setState(() {
      _progressivePage = null;
      _backfillError = null;
      _refreshError = null;
      for (final result in page.results) {
        _completedResults['${result.roomId}\n${result.eventId}'] = result;
      }
      _terms = page.terms;
      _offset = nextOffset;
    });
    if (_backfillRunning || _resultRefresh?.hasPending == true) {
      _resultRefresh?.request(immediate: true);
    }
  }

  void _startHistoryBackfill(rust.MessageSearchPage page) {
    if (!widget.active ||
        page.historyComplete ||
        (widget.sharedMedia && page.hasMore) ||
        _historyExhausted ||
        _historyPaused ||
        _backfillRunning ||
        _backfillError != null) {
      return;
    }
    _progressivePage ??= page;
    _backfillRunning = true;
    _backfillError = null;
    final generation = ++_backfillGeneration;
    final account = ref.read(activeUserIdProvider);
    _resultRefresh?.dispose();
    _resultRefresh = null;
    _ensureResultRefresh(generation, account);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _backfillGeneration) return;
      unawaited(_runHistoryBackfill(widget.roomId, generation));
    });
  }

  SearchResultsRefresh _ensureResultRefresh(int generation, String? account) =>
      _resultRefresh ??= SearchResultsRefresh(
        refresh: () =>
            _refreshHistoryResults(widget.roomId, generation, account),
        onError: (error) {
          if (_searchStillCurrent(generation, account)) {
            setState(() => _refreshError = error);
          }
        },
      );

  bool _searchStillCurrent(int generation, String? account) =>
      mounted &&
      !_navigationAway &&
      widget.active &&
      generation == _backfillGeneration &&
      ref.read(activeUserIdProvider) == account;

  Future<void> _refreshHistoryResults(
    String? roomId,
    int generation,
    String? account,
  ) async {
    if (!_searchStillCurrent(generation, account)) return;
    final request = _request;
    if (_historyExhausted && request.offset > 0) {
      await _refreshLoadedPrefix(request, generation, account);
      return;
    }
    try {
      final provider = messageSearchProvider(request);
      if (!ref.read(provider).isLoading) {
        try {
          await rust.cancelMessageSearch(roomId: roomId).catchError((_) {});
        } catch (_) {
          // Provider-only widget fixtures do not initialize the bridge.
        }
        if (!_searchStillCurrent(generation, account) || request != _request) {
          return;
        }
        ref.invalidate(provider);
      }
      // A user-requested next page may already be loading. Share that future
      // instead of canceling/restarting it when history also changes.
      final refreshed = await ref.read(provider.future);
      if (!_searchStillCurrent(generation, account)) return;
      if (request != _request) {
        _resultRefresh?.request(immediate: true);
        return;
      }
      setState(() {
        _progressivePage = refreshed;
        _terms = refreshed.terms;
        _refreshError = null;
      });
    } catch (error) {
      if (_searchStillCurrent(generation, account) && request == _request) {
        rethrow;
      }
    }
  }

  Future<void> _refreshLoadedPrefix(
    MessageSearchRequest request,
    int generation,
    String? account,
  ) async {
    final end = request.offset + request.limit;
    final window = MessageSearchRequest(
      query: request.query,
      roomId: request.roomId,
      filters: request.filters,
      limit: end,
    );
    ProviderSubscription<AsyncValue<rust.MessageSearchPage>>? subscription;
    try {
      final active = messageSearchProvider(request);
      if (ref.read(active).isLoading) await ref.read(active.future);
      if (!_searchStillCurrent(generation, account) || request != _request) {
        if (_searchStillCurrent(generation, account)) {
          _resultRefresh?.request(immediate: true);
        }
        return;
      }
      final provider = messageSearchProvider(window);
      subscription = ref.listenManual(provider, (_, _) {});
      if (!ref.read(provider).isLoading) ref.invalidate(provider);
      final refreshed = await ref.read(provider.future);
      if (!_searchStillCurrent(generation, account)) return;
      if (request != _request) {
        _resultRefresh?.request(immediate: true);
        return;
      }
      if (refreshed.hasMore && refreshed.results.length < end) {
        throw StateError('搜索结果窗口未完整返回，请重试');
      }
      setState(() {
        _completedResults
          ..clear()
          ..addEntries(
            refreshed.results
                .take(request.offset)
                .map(
                  (result) =>
                      MapEntry('${result.roomId}\n${result.eventId}', result),
                ),
          );
        _progressivePage = rust.MessageSearchPage(
          results: refreshed.results.skip(request.offset).toList(),
          hasMore: refreshed.hasMore,
          terms: refreshed.terms,
          historyComplete: refreshed.historyComplete,
        );
        _terms = refreshed.terms;
        _refreshError = null;
      });
    } catch (error) {
      if (_searchStillCurrent(generation, account) && request == _request) {
        rethrow;
      }
    } finally {
      subscription?.close();
    }
  }

  Future<void> _runHistoryBackfill(String? roomId, int generation) async {
    final account = ref.read(activeUserIdProvider);
    var emptyPages = 0;
    try {
      while (_searchStillCurrent(generation, account)) {
        final progress = await ref.read(
          widget.filters.kind == null
              ? messageSearchHistoryBackfillProvider
              : mediaSearchHistoryBackfillProvider,
        )(roomId);
        if (!_searchStillCurrent(generation, account)) return;
        if (progress.reachedStart) {
          setState(() => _historyExhausted = true);
        }
        _resultRefresh?.request(
          immediate: progress.reachedStart || widget.sharedMedia,
        );
        if (progress.reachedStart) break;
        if (widget.sharedMedia) {
          setState(() => _historyPaused = true);
          break;
        }
        emptyPages = progress.loadedEvents == 0 ? emptyPages + 1 : 0;
        if (emptyPages >= _searchHistoryEmptyPageLimit) {
          throw StateError('搜索较早消息暂未取得进展，请重试继续');
        }
        // Let the first results paint, without waiting for a query to finish.
        await WidgetsBinding.instance.endOfFrame;
      }
    } catch (error) {
      if (_searchStillCurrent(generation, account)) {
        setState(() => _backfillError = error);
      }
    } finally {
      if (_searchStillCurrent(generation, account)) {
        setState(() => _backfillRunning = false);
      }
    }
  }

  void _retryHistoryBackfill() {
    final page = _progressivePage;
    if (page == null) return;
    setState(() {
      _backfillError = null;
      _refreshError = null;
      _historyPaused = false;
    });
    if (_historyExhausted || _backfillRunning) {
      _ensureResultRefresh(
        _backfillGeneration,
        ref.read(activeUserIdProvider),
      ).request(immediate: true);
    } else {
      _startHistoryBackfill(page);
    }
  }

  Widget _pageAction({
    required bool loading,
    required Object? error,
    required bool canLoadMore,
    required MessageSearchRequest request,
    rust.MessageSearchPage? page,
  }) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: NeuButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => ref.invalidate(messageSearchProvider(request)),
            child: const Text('加载失败，点击重试'),
          ),
        ),
      );
    }
    if (canLoadMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: NeuButton(
            icon: const Icon(Icons.expand_more_rounded),
            onPressed: page == null ? null : () => _loadMore(page, request),
            child: const Text('加载更多'),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    return TickerMode(
      enabled: widget.active,
      child: IgnorePointer(
        ignoring: !widget.active,
        child: _buildResults(context),
      ),
    );
  }

  Widget _buildResults(BuildContext context) {
    final colors = context.neu;
    final account = ref.watch(activeUserIdProvider);
    if (_searchAccount != account) {
      _searchAccount = account;
      _resetSearch();
    }
    if (!widget.active && !_hasSearched) {
      return const SizedBox.shrink();
    }
    if (widget.query.isEmpty && !hasMessageSearchFilters(widget.filters)) {
      return context.isMaterial
          ? _SearchStatus(
              icon: Icons.search_rounded,
              text: '查找一条消息',
              description: widget.roomId == null
                  ? '输入关键词，查找已加入聊天中的历史消息。'
                  : '输入关键词，查找此聊天中的历史消息。',
            )
          : const SizedBox.shrink();
    }
    final request = _request;
    _hasSearched = true;
    final search = ref.watch(messageSearchProvider(request));
    if (_restoringResults && search.asData?.value != null) {
      _restoringResults = false;
      _progressivePage = null;
      _completedResults.clear();
    }
    final page = _progressivePage ?? search.asData?.value;
    if (page != null && !_navigationAway) {
      _startHistoryBackfill(page);
    }
    if (_completedResults.isEmpty && page == null) {
      if (search.hasError) {
        return _SearchStatus(
          icon: Icons.error_outline_rounded,
          text: '搜索暂时不可用，请重试',
          action: NeuIconButton(
            icon: Icons.refresh_rounded,
            tooltip: '重试',
            onPressed: () => ref.invalidate(messageSearchProvider(request)),
          ),
        );
      }
      return Center(
        child: CircularProgressIndicator(color: colors.accent, strokeWidth: 2),
      );
    }

    final resultsById = Map<String, rust.MessageSearchResult>.of(
      _completedResults,
    );
    if (page != null) {
      for (final result in page.results) {
        resultsById['${result.roomId}\n${result.eventId}'] = result;
      }
    }
    final results = resultsById.values.toList(growable: false);
    if (widget.sharedMedia) {
      results.sort((left, right) {
        final byTime = (int.tryParse(right.timestamp) ?? 0).compareTo(
          int.tryParse(left.timestamp) ?? 0,
        );
        return byTime != 0 ? byTime : right.eventId.compareTo(left.eventId);
      });
    }
    if (results.isEmpty && page != null && !page.historyComplete) {
      if (_backfillError != null || _refreshError != null) {
        return _SearchStatus(
          icon: Icons.error_outline_rounded,
          text: '搜索较早消息失败，请重试',
          action: NeuIconButton(
            icon: Icons.refresh_rounded,
            tooltip: '重试',
            onPressed: _retryHistoryBackfill,
          ),
        );
      }
      if (widget.sharedMedia && _historyPaused) {
        return _SearchStatus(
          icon: Icons.history_rounded,
          text: '已查找的历史中没有匹配的资料',
          description: '可以继续查找较早资料，或调整关键词和筛选条件。',
          action: TextButton(
            onPressed: _retryHistoryBackfill,
            child: const Text('查找较早资料'),
          ),
        );
      }
      return Center(
        child: CircularProgressIndicator(color: colors.accent, strokeWidth: 2),
      );
    }
    if (results.isEmpty && page != null) {
      return _SearchStatus(
        icon: Icons.search_off_rounded,
        text: widget.sharedMedia ? '没有找到匹配的资料' : '没有找到匹配的消息',
        description: widget.sharedMedia
            ? '已查找到历史起点，试试其他关键词或筛选条件。'
            : '试试其他关键词或筛选条件。',
      );
    }

    final loadingMore = _completedResults.isNotEmpty && search.isLoading;
    final loadMoreError = _completedResults.isNotEmpty ? search.error : null;
    final canLoadMore = page?.hasMore == true;
    final historyIncomplete = page != null && !page.historyComplete;
    final showPageAction = loadingMore || loadMoreError != null || canLoadMore;
    final navigationSession = SearchNavigationSession(
      query: widget.query,
      roomId: widget.roomId,
      filters: widget.filters,
      sharedMedia: widget.sharedMedia,
      results: results,
      selectedRoomId: results.first.roomId,
      selectedEventId: results.first.eventId,
      hasMore: page?.hasMore ?? false,
      historyComplete: page?.historyComplete ?? false,
      returnToSearch: true,
      terms: page?.terms ?? _terms,
    );
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth != 0) return false;
        if (notification is ScrollStartNotification) {
          _userScrolling = notification.dragDetails != null;
        } else if (notification is UserScrollNotification) {
          _userScrolling = notification.direction != ScrollDirection.idle;
        }
        if (_userScrolling &&
            canLoadMore &&
            !loadingMore &&
            loadMoreError == null &&
            notification is ScrollUpdateNotification &&
            (notification.scrollDelta ?? 0) > 0 &&
            notification.metrics.extentAfter <=
                notification.metrics.viewportDimension) {
          _scheduleLoadMore(request);
        }
        if (_userScrolling &&
            widget.sharedMedia &&
            !canLoadMore &&
            _historyPaused &&
            _backfillError == null &&
            _refreshError == null &&
            notification is ScrollUpdateNotification &&
            (notification.scrollDelta ?? 0) > 0 &&
            notification.metrics.extentAfter <=
                notification.metrics.viewportDimension) {
          _retryHistoryBackfill();
        }
        if (notification is ScrollEndNotification) _userScrolling = false;
        return false;
      },
      child: SharedMediaResultsView(
        controller: _resultsScroll,
        grid:
            widget.sharedMedia &&
            (widget.filters.kind == rust.MessageSearchKind.image ||
                widget.filters.kind == rust.MessageSearchKind.video),
        results: results,
        key: PageStorageKey(
          Object.hash(
            'message-search-results',
            account,
            widget.roomId,
            widget.query,
            widget.filters,
          ),
        ),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(
          NeuSpacing.lg,
          widget.topInset + NeuSpacing.sm,
          NeuSpacing.lg,
          NeuSpacing.xl +
              MediaQuery.paddingOf(context).bottom +
              MediaQuery.viewInsetsOf(context).bottom,
        ),
        header: context.isMaterial || widget.sharedMedia
            ? Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Text(
                  '${historyIncomplete || canLoadMore ? '已加载' : '已找到'} ${results.length} 个结果${widget.roomId == null ? ' · ${results.map((result) => result.roomId).toSet().length} 个会话' : ''}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              )
            : const SizedBox.shrink(),
        footer: showPageAction || historyIncomplete
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (historyIncomplete &&
                      (!widget.sharedMedia || !canLoadMore))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: _backfillError != null || _refreshError != null
                          ? NeuButton(
                              icon: const Icon(Icons.refresh_rounded),
                              onPressed: _retryHistoryBackfill,
                              child: const Text('搜索较早消息失败，点击重试'),
                            )
                          : widget.sharedMedia && _historyPaused
                          ? TextButton.icon(
                              onPressed: _retryHistoryBackfill,
                              icon: const Icon(Icons.history_rounded),
                              label: const Text('查找较早资料'),
                            )
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  widget.sharedMedia
                                      ? '正在查找较早资料…'
                                      : '正在搜索较早消息…',
                                ),
                              ],
                            ),
                    ),
                  if (showPageAction)
                    _pageAction(
                      loading: loadingMore,
                      error: loadMoreError,
                      canLoadMore: canLoadMore,
                      request: request,
                      page: page,
                    ),
                ],
              )
            : widget.sharedMedia
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: Text('已到最早的资料')),
              )
            : const SizedBox.shrink(),
        itemBuilder: (context, index, grid) {
          return _MessageSearchTile(
            key: ValueKey(
              '${results[index].roomId}\n${results[index].eventId}',
            ),
            result: results[index],
            gallery: results,
            searchSession: navigationSession,
            onResultSelected: widget.onResultSelected,
            onNavigationAway: (away) {
              if (!mounted) return;
              if (!away && ModalRoute.isCurrentOf(context) != true) return;
              _backfillGeneration++;
              _backfillRunning = false;
              _resultRefresh?.dispose();
              _resultRefresh = null;
              setState(() => _navigationAway = away);
            },
            scrollOffset: () =>
                _resultsScroll.hasClients ? _resultsScroll.offset : 0,
            grid: grid,
            terms: page?.terms ?? _terms,
            roomScoped: widget.roomId != null,
            returnSelection: widget.returnSelection,
            showRoomHeader:
                index == 0 ||
                results[index - 1].roomId != results[index].roomId,
          );
        },
      ),
    );
  }
}

class _MessageSearchTile extends ConsumerWidget {
  final rust.MessageSearchResult result;
  final List<String> terms;
  final bool roomScoped;
  final bool showRoomHeader;
  final bool returnSelection;
  final bool grid;
  final List<rust.MessageSearchResult> gallery;
  final SearchNavigationSession searchSession;
  final ValueChanged<bool> onNavigationAway;
  final double Function() scrollOffset;
  final ValueChanged<rust.MessageSearchResult>? onResultSelected;

  const _MessageSearchTile({
    super.key,
    required this.result,
    required this.terms,
    required this.roomScoped,
    required this.showRoomHeader,
    this.returnSelection = true,
    this.grid = false,
    required this.gallery,
    required this.searchSession,
    required this.onNavigationAway,
    required this.scrollOffset,
    this.onResultSelected,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.neu;
    final hasPreview = result.media != null || result.links.isNotEmpty;
    final preview = SearchMediaPreview(
      result: result,
      gallery: gallery,
      grid: grid,
      linksOnly: searchSession.filters.kind == rust.MessageSearchKind.link,
      onMessageJump: (entry) => _openResult(context, ref, entry),
    );
    final jump = IconButton(
      tooltip: '在聊天中查看',
      icon: const Icon(Icons.chat_bubble_outline_rounded),
      onPressed: () => _openResult(context, ref),
    );
    if (grid) {
      return Semantics(
        label:
            '${result.senderName} · ${formatChatListTime(result.timestamp)} · ${result.body}',
        child: Stack(
          key: ValueKey('message-search-result-${result.eventId}'),
          fit: StackFit.expand,
          children: [
            preview,
            Positioned(
              right: 0,
              bottom: 0,
              child: Material(
                color: context.tokens.surfaces.card,
                borderRadius: BorderRadius.circular(
                  context.tokens.radii.thumbnail,
                ),
                child: jump,
              ),
            ),
          ],
        ),
      );
    }
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasPreview) ...[preview, const SizedBox(height: 8)],
        if (!searchSession.sharedMedia ||
            result.media == null ||
            searchSession.filters.kind == rust.MessageSearchKind.link)
          _HighlightedMessageText(text: result.body, terms: terms),
      ],
    );
    if (context.isMaterial) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!roomScoped && showRoomHeader)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Row(
                children: [
                  AppAvatar(
                    fallback: result.roomName,
                    size: 28,
                    radius: NeuRadius.content,
                    url: result.roomAvatarUrl,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      result.roomName,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                ],
              ),
            ),
          MaterialMessagePreview(
            key: ValueKey('message-search-result-${result.eventId}'),
            senderName: result.senderName,
            timestamp: result.timestamp,
            edited: result.isEdited,
            body: body,
            trailing: jump,
            onTap: () => _openResult(context, ref),
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: NeuSpacing.md),
      child: NeuAction(
        key: ValueKey('message-search-result-${result.eventId}'),
        radius: NeuRadius.content,
        onTap: () => _openResult(context, ref),
        child: NeuSurface(
          color: colors.card,
          radius: NeuRadius.content,
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppAvatar(
                fallback: roomScoped ? result.senderName : result.roomName,
                size: 40,
                radius: NeuRadius.content,
                url: roomScoped ? null : result.roomAvatarUrl,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            roomScoped ? result.senderName : result.roomName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          formatChatListTime(result.timestamp),
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                        jump,
                      ],
                    ),
                    if (!roomScoped) ...[
                      const SizedBox(height: 2),
                      Text(
                        result.isEdited
                            ? '${result.senderName} · 已编辑'
                            : result.senderName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                    const SizedBox(height: 5),
                    body,
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openResult(
    BuildContext context,
    WidgetRef ref, [
    rust.MessageSearchResult? selected,
  ]) async {
    final result = selected ?? this.result;
    final navigation = ref.read(searchNavigationProvider.notifier);
    navigation.start(
      searchSession.select(result, scrollOffset: scrollOffset()),
    );
    if (onResultSelected case final selected?) {
      selected(result);
      Navigator.of(context).pop(result.eventId);
      return;
    }
    if (roomScoped && returnSelection) {
      Navigator.of(context).pop(result.eventId);
      return;
    }

    onNavigationAway(true);
    try {
      final opened = await openSearchResult(
        context,
        ref,
        result,
        waitForReturn: true,
      );
      if (!opened && context.mounted) {
        navigation.reportLocation(result.roomId, result.eventId, false);
      }
    } finally {
      if (context.mounted) onNavigationAway(false);
    }
  }
}

({String text, List<int> starts, List<int> ends}) _lowercaseWithOffsets(
  String source,
) {
  final normalized = StringBuffer();
  final starts = <int>[];
  final ends = <int>[];
  var sourceOffset = 0;
  for (final rune in source.runes) {
    final character = String.fromCharCode(rune);
    final lowered = character.toLowerCase();
    final sourceEnd = sourceOffset + character.length;
    normalized.write(lowered);
    for (var index = 0; index < lowered.length; index++) {
      starts.add(sourceOffset);
      ends.add(sourceEnd);
    }
    sourceOffset = sourceEnd;
  }
  return (text: normalized.toString(), starts: starts, ends: ends);
}

List<TextRange> messageHighlightRanges(String text, List<String> terms) {
  final normalizedText = _lowercaseWithOffsets(text);
  final ranges = <TextRange>[];
  for (final term in terms) {
    final normalizedTerm = _lowercaseWithOffsets(term).text;
    if (normalizedTerm.isEmpty) continue;
    var from = 0;
    while (from < normalizedText.text.length) {
      final start = normalizedText.text.indexOf(normalizedTerm, from);
      if (start < 0) break;
      final end = start + normalizedTerm.length;
      ranges.add(
        TextRange(
          start: normalizedText.starts[start],
          end: normalizedText.ends[end - 1],
        ),
      );
      from = end;
    }
  }
  if (ranges.isEmpty) return const [];
  ranges.sort((left, right) => left.start.compareTo(right.start));
  final merged = <TextRange>[];
  for (final range in ranges) {
    if (merged.isEmpty || range.start > merged.last.end) {
      merged.add(range);
      continue;
    }
    final previous = merged.removeLast();
    merged.add(
      TextRange(
        start: previous.start,
        end: range.end > previous.end ? range.end : previous.end,
      ),
    );
  }
  return merged;
}

class _HighlightedMessageText extends StatelessWidget {
  final String text;
  final List<String> terms;

  const _HighlightedMessageText({required this.text, required this.terms});

  @override
  Widget build(BuildContext context) {
    final colors = context.neu;
    final ranges = messageHighlightRanges(text, terms);
    final normalStyle = Theme.of(context).textTheme.bodyMedium;
    if (ranges.isEmpty) {
      return Text(
        text,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: normalStyle,
      );
    }
    final spans = <TextSpan>[];
    var offset = 0;
    for (final range in ranges) {
      if (range.start > offset) {
        spans.add(TextSpan(text: text.substring(offset, range.start)));
      }
      spans.add(
        TextSpan(
          text: text.substring(range.start, range.end),
          style: context.isMaterial
              ? materialSearchHighlightStyle(Theme.of(context))
              : TextStyle(color: colors.accent, fontWeight: FontWeight.w700),
        ),
      );
      offset = range.end;
    }
    if (offset < text.length) {
      spans.add(TextSpan(text: text.substring(offset)));
    }
    return Text.rich(
      TextSpan(style: normalStyle, children: spans),
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
    );
  }
}

class _RoomSearchResults extends ConsumerWidget {
  final bool active;
  final String query;

  /// 浮动标题栏占用的顶部内边距(设备顶部安全区 + 标题栏高度)。
  final double topInset;

  const _RoomSearchResults({
    required this.active,
    required this.query,
    required this.topInset,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.neu;
    if (!active) return const SizedBox.shrink();
    if (query.trim().isEmpty) {
      return context.isMaterial
          ? const _SearchStatus(
              icon: Icons.forum_outlined,
              text: '查找一段聊天',
              description: '输入聊天名称或房间 ID。',
            )
          : const SizedBox.shrink();
    }
    return ref
        .watch(chatRoomsProvider)
        .when(
          loading: () => Center(
            child: CircularProgressIndicator(
              color: colors.accent,
              strokeWidth: 2,
            ),
          ),
          error: (error, _) => _SearchStatus(
            icon: Icons.error_outline_rounded,
            text: '加载聊天失败: $error',
          ),
          data: (rooms) {
            final results = filterRoomsForSearch(rooms, query);
            if (results.isEmpty) {
              return const _SearchStatus(
                icon: Icons.search_off_rounded,
                text: '没有找到匹配的聊天',
                description: '试试更短的名称或房间 ID。',
              );
            }
            return ListView.separated(
              key: PageStorageKey(Object.hash('room-search-results', query)),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.fromLTRB(
                NeuSpacing.lg,
                topInset + NeuSpacing.sm,
                NeuSpacing.lg,
                NeuSpacing.xl +
                    MediaQuery.paddingOf(context).bottom +
                    MediaQuery.viewInsetsOf(context).bottom,
              ),
              itemCount: results.length + (context.isMaterial ? 1 : 0),
              separatorBuilder: (_, index) => context.isMaterial && index == 0
                  ? const SizedBox.shrink()
                  : const ChatListDivider(),
              itemBuilder: (context, index) {
                if (context.isMaterial) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                      child: Text(
                        '${results.length} 个聊天',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    );
                  }
                  index--;
                }
                return ChatListItem(room: results[index]);
              },
            );
          },
        );
  }
}

class _SearchStatus extends StatelessWidget {
  final IconData icon;
  final String text;
  final Widget? action;
  final String? description;

  const _SearchStatus({
    required this.icon,
    required this.text,
    this.action,
    this.description,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(NeuSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (context.isMaterial)
              Icon(icon, size: 48)
            else
              NeuIconButton(icon: icon, size: 84, onPressed: null),
            const SizedBox(height: NeuSpacing.lg),
            Text(
              text,
              textAlign: TextAlign.center,
              style: context.isMaterial
                  ? Theme.of(context).textTheme.titleMedium
                  : Theme.of(context).textTheme.bodyMedium,
            ),
            if (context.isMaterial && description != null) ...[
              const SizedBox(height: 8),
              Text(
                description!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: NeuSpacing.sm),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}
