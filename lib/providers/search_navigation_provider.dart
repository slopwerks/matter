import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../src/rust/api/matrix.dart' as rust;
import 'auth_provider.dart';
import 'chat_provider.dart';

class SearchNavigationSession {
  SearchNavigationSession({
    required this.query,
    required this.roomId,
    required this.filters,
    required this.sharedMedia,
    required Iterable<rust.MessageSearchResult> results,
    required this.selectedRoomId,
    required this.selectedEventId,
    required this.hasMore,
    required this.historyComplete,
    this.returnToSearch = false,
    this.terms = const [],
    this.scrollOffset = 0,
  }) : results = List.unmodifiable(results);

  final String query;
  final String? roomId;
  final rust.MessageSearchFilters filters;
  final bool sharedMedia;
  final List<rust.MessageSearchResult> results;
  final String selectedRoomId;
  final String selectedEventId;
  final bool hasMore;
  final bool historyComplete;

  /// True when the session was started by an on-screen search page, so the
  /// chat can return to that route instead of stacking another search page.
  final bool returnToSearch;
  final List<String> terms;
  final double scrollOffset;

  int get index => results.indexWhere(
    (result) =>
        result.roomId == selectedRoomId && result.eventId == selectedEventId,
  );

  bool get canLoadMore => hasMore || !historyComplete;

  SearchNavigationSession select(
    rust.MessageSearchResult result, {
    double? scrollOffset,
  }) => SearchNavigationSession(
    query: query,
    roomId: roomId,
    filters: filters,
    sharedMedia: sharedMedia,
    results: results,
    selectedRoomId: result.roomId,
    selectedEventId: result.eventId,
    hasMore: hasMore,
    historyComplete: historyComplete,
    returnToSearch: returnToSearch,
    terms: terms,
    scrollOffset: scrollOffset ?? this.scrollOffset,
  );

  SearchNavigationSession refreshed(rust.MessageSearchPage page) =>
      SearchNavigationSession(
        query: query,
        roomId: roomId,
        filters: filters,
        sharedMedia: sharedMedia,
        results: page.results,
        selectedRoomId: selectedRoomId,
        selectedEventId: selectedEventId,
        hasMore: page.hasMore,
        historyComplete: page.historyComplete,
        returnToSearch: returnToSearch,
        terms: page.terms,
        scrollOffset: scrollOffset,
      );
}

class SearchNavigationState {
  const SearchNavigationState({
    this.session,
    this.busy = false,
    this.error,
    this.retryDirection = 0,
  });

  final SearchNavigationSession? session;
  final bool busy;
  final String? error;
  final int retryDirection;
}

class SearchNavigationController extends Notifier<SearchNavigationState> {
  int _generation = 0;
  bool _historyNoticeShown = false;
  ({String roomId, String eventId, Completer<bool> completer})?
  _pendingLocation;

  @override
  SearchNavigationState build() {
    ref.watch(activeUserIdProvider);
    _cancelPendingLocation();
    ref.onDispose(_cancelPendingLocation);
    _generation++;
    _historyNoticeShown = false;
    return const SearchNavigationState();
  }

  void start(SearchNavigationSession session) {
    _generation++;
    _historyNoticeShown = false;
    _cancelPendingLocation();
    state = SearchNavigationState(session: session);
  }

  void close() {
    _generation++;
    _historyNoticeShown = false;
    _cancelPendingLocation();
    state = const SearchNavigationState();
  }

  Future<bool> expectLocation(
    String roomId,
    String eventId, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    _cancelPendingLocation();
    final completer = Completer<bool>();
    _pendingLocation = (roomId: roomId, eventId: eventId, completer: completer);
    try {
      return await completer.future.timeout(timeout, onTimeout: () => false);
    } finally {
      if (identical(_pendingLocation?.completer, completer)) {
        _pendingLocation = null;
      }
    }
  }

  void _resolvePendingLocation(String roomId, String eventId, bool located) {
    final pending = _pendingLocation;
    if (pending == null ||
        pending.roomId != roomId ||
        pending.eventId != eventId) {
      return;
    }
    _pendingLocation = null;
    if (!pending.completer.isCompleted) pending.completer.complete(located);
  }

  void _cancelPendingLocation() {
    final pending = _pendingLocation;
    _pendingLocation = null;
    if (pending != null && !pending.completer.isCompleted) {
      pending.completer.complete(false);
    }
  }

  bool claimHistoryNotice(String roomId, String eventId) {
    final session = state.session;
    if (_historyNoticeShown ||
        session?.selectedRoomId != roomId ||
        session?.selectedEventId != eventId) {
      return false;
    }
    _historyNoticeShown = true;
    return true;
  }

  void reportLocation(String roomId, String eventId, bool located) {
    _resolvePendingLocation(roomId, eventId, located);
    final session = state.session;
    if (session?.selectedRoomId != roomId ||
        session?.selectedEventId != eventId) {
      return;
    }
    state = SearchNavigationState(
      session: session,
      busy: state.busy,
      error: located ? null : '无法定位此消息，可重试或切换其他结果',
    );
  }

  Future<void> navigate(
    int direction,
    Future<bool> Function(rust.MessageSearchResult) locate,
  ) async {
    final initial = state.session;
    if (initial == null || state.busy) return;
    var session = initial;
    if (session.index < 0) return;
    final generation = _generation;
    final account = ref.read(activeUserIdProvider);
    bool current() =>
        ref.mounted &&
        generation == _generation &&
        ref.read(activeUserIdProvider) == account;
    state = SearchNavigationState(session: session, busy: true);
    var locating = false;
    try {
      var target = session.index + direction;
      for (
        var attempt = 0;
        direction > 0 &&
            target >= session.results.length &&
            session.canLoadMore &&
            attempt < 8;
        attempt++
      ) {
        if (!session.hasMore && !session.historyComplete) {
          await ref.read(
            session.filters.kind == null
                ? messageSearchHistoryBackfillProvider
                : mediaSearchHistoryBackfillProvider,
          )(session.roomId);
          if (!current()) return;
        }
        final request = MessageSearchRequest(
          query: session.query,
          roomId: session.roomId,
          filters: session.filters,
          limit: session.results.length + 30,
        );
        ref.invalidate(messageSearchProvider(request));
        final page = await ref.read(messageSearchProvider(request).future);
        if (!current()) return;
        if (page.hasMore && page.results.length < request.limit) {
          throw StateError('搜索结果窗口未完整返回');
        }
        session = session.refreshed(page);
        state = SearchNavigationState(session: session, busy: true);
        if (session.index < 0) {
          state = SearchNavigationState(
            session: session,
            error: '当前消息已不在搜索结果中，请返回结果列表',
          );
          return;
        }
        target = session.index + direction;
      }
      if (!current()) return;
      if (target < 0 || target >= session.results.length) {
        state = SearchNavigationState(
          session: session,
          error: session.canLoadMore ? '暂未找到更多结果，可继续搜索较早历史' : null,
          retryDirection: direction,
        );
        return;
      }
      final result = session.results[target];
      session = session.select(result);
      state = SearchNavigationState(session: session, busy: true);
      locating = true;
      final located = await locate(result);
      if (!current()) return;
      reportLocation(result.roomId, result.eventId, located);
    } catch (_) {
      if (current()) {
        state = SearchNavigationState(
          session: session,
          error: '加载搜索结果失败，请重试',
          retryDirection: locating ? 0 : direction,
        );
      }
    } finally {
      if (current() && state.busy) {
        state = SearchNavigationState(
          session: state.session,
          error: state.error,
          retryDirection: state.retryDirection,
        );
      }
    }
  }
}

final searchNavigationProvider =
    NotifierProvider<SearchNavigationController, SearchNavigationState>(
      SearchNavigationController.new,
    );
