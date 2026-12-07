part of 'search_page.dart';

class RoomSharedMediaPage extends ConsumerStatefulWidget {
  const RoomSharedMediaPage({
    super.key,
    required this.roomId,
    this.returnSelection = false,
    this.initialSearch,
    this.onResultSelected,
  });

  final String? roomId;
  final bool returnSelection;
  final SearchNavigationSession? initialSearch;
  final ValueChanged<rust.MessageSearchResult>? onResultSelected;

  @override
  ConsumerState<RoomSharedMediaPage> createState() =>
      _RoomSharedMediaPageState();
}

class _RoomSharedMediaPageState extends ConsumerState<RoomSharedMediaPage> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  final _visitedKinds = <rust.MessageSearchKind>{};
  Timer? _debounce;
  late rust.MessageSearchKind _kind;
  late rust.MessageSearchFilters _filters;
  late String? _account;
  late final String? _entryAccount;
  bool _canRestore = true;
  String _query = '';
  String _activeQuery = '';

  @override
  void initState() {
    super.initState();
    _account = ref.read(activeUserIdProvider);
    _entryAccount = _account;
    final initial = widget.initialSearch;
    _kind = initial?.filters.kind ?? rust.MessageSearchKind.image;
    _filters = _withoutKind(
      initial?.filters ?? const rust.MessageSearchFilters(),
    );
    _query = initial?.query ?? '';
    _activeQuery = _query;
    _controller.text = _query;
    _visitedKinds.add(_kind);
  }

  rust.MessageSearchFilters _withoutKind(rust.MessageSearchFilters filters) =>
      rust.MessageSearchFilters(
        senderId: filters.senderId,
        startTimestampMs: filters.startTimestampMs,
        endTimestampMs: filters.endTimestampMs,
      );

  void _cancelPendingSearch() {
    try {
      unawaited(
        rust.cancelMessageSearch(roomId: widget.roomId).catchError((_) {}),
      );
    } catch (_) {}
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _cancelPendingSearch();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _changeQuery(String value) {
    _debounce?.cancel();
    if (value.trim() != _activeQuery) _cancelPendingSearch();
    setState(() => _query = value);
    _debounce = Timer(const Duration(milliseconds: 280), () {
      if (mounted) setState(() => _activeQuery = value.trim());
    });
  }

  void _submitQuery(String value) {
    _debounce?.cancel();
    if (value.trim() != _activeQuery) _cancelPendingSearch();
    setState(() {
      _query = value;
      _activeQuery = value.trim();
    });
  }

  Future<void> _editFilters() async {
    final account = _account;
    final filters = await showDialog<rust.MessageSearchFilters>(
      context: context,
      builder: (_) => SearchFiltersDialog(
        roomId: widget.roomId,
        filters: _filters,
        showKind: false,
      ),
    );
    if (!mounted ||
        ref.read(activeUserIdProvider) != account ||
        filters == null ||
        _withoutKind(filters) == _filters) {
      return;
    }
    _cancelPendingSearch();
    setState(() => _filters = _withoutKind(filters));
  }

  Widget _surface(Widget child) => Padding(
    padding: EdgeInsets.symmetric(horizontal: context.tokens.spacing.sm),
    child: context.isMaterial
        ? Material(
            color: context.tokens.surfaces.overlay,
            borderRadius: BorderRadius.circular(context.tokens.radii.surface),
            clipBehavior: Clip.antiAlias,
            child: child,
          )
        : GlassPanel(radius: context.tokens.radii.surface, child: child),
  );

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(activeUserIdProvider);
    if (account != _account) {
      _account = account;
      _canRestore = false;
      _debounce?.cancel();
      _query = '';
      _activeQuery = '';
      _filters = const rust.MessageSearchFilters();
      _visitedKinds
        ..clear()
        ..add(_kind);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _query.isEmpty) _controller.clear();
      });
    }
    final hasFilters = hasMessageSearchFilters(_filters);
    final search = MaxContentWidth(
      child: AppSearchField(
        controller: _controller,
        focusNode: _focusNode,
        hint: '搜索${messageSearchKindLabel(_kind)} · 可留空',
        textInputAction: TextInputAction.search,
        onChanged: _changeQuery,
        onSubmitted: _submitQuery,
        trailing: _query.isEmpty
            ? null
            : IconButton(
                tooltip: '清除搜索',
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  _controller.clear();
                  _submitQuery('');
                },
              ),
      ),
    );
    final categories = SizedBox(
      height: 48,
      child: _surface(
        ListView(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: context.tokens.spacing.sm),
          children: [
            for (final kind in rust.MessageSearchKind.values)
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: context.tokens.spacing.xs,
                ),
                child: ChoiceChip(
                  label: Text(messageSearchKindLabel(kind)),
                  selected: _kind == kind,
                  onSelected: (_) {
                    if (_kind == kind) return;
                    _cancelPendingSearch();
                    setState(() {
                      _kind = kind;
                      _visitedKinds.add(kind);
                    });
                  },
                ),
              ),
          ],
        ),
      ),
    );
    final status = hasFilters
        ? SizedBox(
            height: 48,
            child: _surface(
              Row(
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
                      _cancelPendingSearch();
                      setState(
                        () => _filters = const rust.MessageSearchFilters(),
                      );
                    },
                  ),
                ],
              ),
            ),
          )
        : null;
    final searchHeight = context.isMaterial ? 68.0 : _searchFieldRowHeight;
    final bottomHeight = searchHeight + 48 + (hasFilters ? 48 : 0);
    final topInset =
        MediaQuery.paddingOf(context).top + kToolbarHeight + bottomHeight;
    final bottom = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: searchHeight,
          child: Padding(
            padding: EdgeInsets.only(
              left: context.tokens.spacing.md,
              right: context.tokens.spacing.md,
              bottom: context.isMaterial ? 12 : 0,
            ),
            child: search,
          ),
        ),
        categories,
        ?status,
      ],
    );
    final actions = [
      IconButton(
        tooltip: hasFilters ? '修改搜索筛选' : '筛选发送者和日期',
        icon: Icon(hasFilters ? Icons.filter_alt : Icons.filter_alt_outlined),
        onPressed: _editFilters,
      ),
    ];
    final body = IndexedStack(
      index: rust.MessageSearchKind.values.indexOf(_kind),
      children: [
        for (final kind in rust.MessageSearchKind.values)
          if (!_visitedKinds.contains(kind))
            const SizedBox.shrink()
          else
            TickerMode(
              enabled: kind == _kind,
              child: _MessageSearchResults(
                key: ValueKey((account, kind)),
                active: kind == _kind && _query.trim() == _activeQuery,
                query: _activeQuery,
                roomId: widget.roomId,
                filters: rust.MessageSearchFilters(
                  senderId: _filters.senderId,
                  startTimestampMs: _filters.startTimestampMs,
                  endTimestampMs: _filters.endTimestampMs,
                  kind: kind,
                ),
                sharedMedia: true,
                returnSelection: widget.returnSelection,
                initialSearch:
                    _canRestore &&
                        account == _entryAccount &&
                        widget.initialSearch?.filters.kind == kind &&
                        widget.initialSearch?.query == _activeQuery &&
                        _withoutKind(widget.initialSearch!.filters) == _filters
                    ? widget.initialSearch
                    : null,
                onResultSelected: widget.onResultSelected,
                topInset: topInset,
              ),
            ),
      ],
    );
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _cancelPendingSearch();
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        extendBodyBehindAppBar: context.isMaterial,
        appBar: context.isMaterial
            ? buildFloatingAppBar(
                title: const Text('聊天资料'),
                actions: actions,
                bottom: PreferredSize(
                  preferredSize: Size.fromHeight(bottomHeight),
                  child: bottom,
                ),
              )
            : null,
        body: Stack(
          children: [
            Positioned.fill(
              child: context.isMaterial ? MaxContentWidth(child: body) : body,
            ),
            if (!context.isMaterial) ...[
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: topInset,
                child: const TopFadeBlur(useShader: true),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Column(
                    children: [
                      SizedBox(
                        height: kToolbarHeight,
                        child: Row(
                          children: [
                            const BackButton(),
                            Expanded(
                              child: Text(
                                '聊天资料',
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineSmall,
                              ),
                            ),
                            ...actions,
                          ],
                        ),
                      ),
                      bottom,
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
