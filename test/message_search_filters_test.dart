import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PlatformInt64Util;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/search_filters_dialog.dart';
import 'package:matter/pages/chat/search_page.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/chat_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:matter/providers/search_navigation_provider.dart';
import 'package:matter/pages/chat/shared_media_grid.dart';
import 'package:matter/pages/chat/search_media_preview.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/src/rust/frb_generated.dart';

import 'helpers/neu_test_theme.dart';

class _SearchApi implements RustLibApi {
  final requests = <rust.MessageSearchFilters?>[];
  List<String>? ignored;
  VoidCallback? onCancel;

  @override
  Future<void> crateApiMatrixCancelMessageSearch({String? roomId}) async {
    onCancel?.call();
  }

  @override
  Future<rust.MessageSearchPage> crateApiMatrixSearchMessages({
    required String query,
    String? roomId,
    required int offset,
    required int limit,
    List<String>? ignoredUserIds,
    rust.MessageSearchFilters? filters,
  }) async {
    requests.add(filters);
    ignored = ignoredUserIds;
    return const rust.MessageSearchPage(
      results: [],
      hasMore: false,
      terms: [],
      historyComplete: true,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

rust.MessageSearchResult _result(rust.MessageSearchKind kind) =>
    rust.MessageSearchResult(
      roomId: '!room:example.org',
      roomName: 'Room',
      eventId: '\$${kind.name}',
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: '${kind.name} attachment',
      timestamp: '1000',
      isDm: false,
      isEdited: false,
      links: const [],
    );

void main() {
  late _SearchApi api;
  setUp(() {
    api = _SearchApi();
    RustLib.initMock(api: api);
  });
  tearDown(RustLib.dispose);

  test('request identity includes every filter and paging parameter', () {
    const base = MessageSearchRequest(query: '', roomId: '!room:example.org');
    final requests = [
      base,
      const MessageSearchRequest(
        query: '',
        roomId: '!room:example.org',
        filters: rust.MessageSearchFilters(senderId: '@alice:example.org'),
      ),
      MessageSearchRequest(
        query: '',
        roomId: '!room:example.org',
        filters: rust.MessageSearchFilters(
          startTimestampMs: PlatformInt64Util.from(1000),
        ),
      ),
      MessageSearchRequest(
        query: '',
        roomId: '!room:example.org',
        filters: rust.MessageSearchFilters(
          endTimestampMs: PlatformInt64Util.from(2000),
        ),
      ),
      const MessageSearchRequest(
        query: '',
        roomId: '!room:example.org',
        filters: rust.MessageSearchFilters(kind: rust.MessageSearchKind.file),
      ),
      const MessageSearchRequest(
        query: '',
        roomId: '!room:example.org',
        offset: 30,
      ),
    ];
    expect(requests.toSet(), hasLength(requests.length));
    expect(
      base,
      const MessageSearchRequest(query: '', roomId: '!room:example.org'),
    );
  });

  test(
    'provider permits filter-only requests and forwards authoritative ignores',
    () async {
      final container = ProviderContainer(
        overrides: [
          activeUserIdProvider.overrideWith(
            () => MutableState('@me:example.org'),
          ),
          sessionReadyProvider.overrideWith(() => MutableState(true)),
          ignoredUserIdsProvider.overrideWith(
            (_) async => {'@ignored:example.org'},
          ),
        ],
      );
      addTearDown(container.dispose);
      await container.read(
        messageSearchProvider(const MessageSearchRequest(query: '')).future,
      );
      expect(api.requests, isEmpty);
      const filters = rust.MessageSearchFilters(
        senderId: '@alice:example.org',
        kind: rust.MessageSearchKind.file,
      );
      await container.read(
        messageSearchProvider(
          const MessageSearchRequest(query: '', filters: filters),
        ).future,
      );
      expect(api.requests, [filters]);
      expect(api.ignored, ['@ignored:example.org']);
    },
  );

  for (final material in [false, true]) {
    testWidgets(
      'shared media browses without keywords and returns timeline target ($material)',
      (tester) async {
        final requests = <MessageSearchRequest>[];
        String? selected;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              activeUserIdProvider.overrideWith(
                () => MutableState('@me:example.org'),
              ),
              messageSearchProvider.overrideWith((ref, request) async {
                requests.add(request);
                return rust.MessageSearchPage(
                  results: [_result(request.filters.kind!)],
                  hasMore: false,
                  terms: const [],
                  historyComplete: true,
                );
              }),
            ],
            child: MaterialApp(
              theme: neuTestTheme(material: material),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () async => selected = await ChatSearchPage.open(
                      context,
                      roomId: '!room:example.org',
                      sharedMedia: true,
                    ),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(requests.last.query, isEmpty);
        expect(requests.last.filters.kind, rust.MessageSearchKind.image);
        expect(
          find.byKey(const ValueKey('message-search-result-\$image')),
          findsOneWidget,
        );
        await tester.tap(find.widgetWithText(ChoiceChip, '文件'));
        await tester.pumpAndSettle();
        expect(requests.last.filters.kind, rust.MessageSearchKind.file);
        expect(requests.last.offset, 0);
        expect(find.text('image attachment', findRichText: true), findsNothing);
        await tester.tap(
          find.byKey(const ValueKey('message-search-result-\$file')),
        );
        await tester.pumpAndSettle();
        expect(selected, '\$file');
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'returning to search restores query filters and result scroll position',
    (tester) async {
      final requests = <MessageSearchRequest>[];
      final results = List.generate(
        80,
        (index) => rust.MessageSearchResult(
          roomId: '!room:example.org',
          roomName: 'Room',
          eventId: '\$result-$index',
          senderId: '@alice:example.org',
          senderName: 'Alice',
          body: 'needle report $index',
          timestamp: '${100000 - index}',
          isDm: false,
          isEdited: false,
          links: const [],
        ),
      );
      const filters = rust.MessageSearchFilters(
        senderId: '@alice:example.org',
        kind: rust.MessageSearchKind.file,
      );
      final initial = SearchNavigationSession(
        query: 'needle report',
        roomId: '!room:example.org',
        filters: filters,
        sharedMedia: true,
        results: results,
        selectedRoomId: '!room:example.org',
        selectedEventId: results[10].eventId,
        hasMore: false,
        historyComplete: true,
        terms: const ['needle', 'report'],
        scrollOffset: 800,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeUserIdProvider.overrideWith(
              () => MutableState('@me:example.org'),
            ),
            messageSearchProvider.overrideWith((ref, request) async {
              requests.add(request);
              return rust.MessageSearchPage(
                results: results,
                hasMore: false,
                terms: const ['needle', 'report'],
                historyComplete: true,
              );
            }),
          ],
          child: MaterialApp(
            theme: neuTestTheme(material: true),
            home: ChatSearchPage(
              roomId: initial.roomId,
              sharedMedia: true,
              initialSearch: initial,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(requests.last.query, initial.query);
      expect(requests.last.filters, filters);
      expect(requests.last.limit, greaterThanOrEqualTo(results.length));
      final view = tester.widget<SharedMediaResultsView>(
        find.byType(SharedMediaResultsView),
      );
      expect(view.controller!.offset, 800);
      expect(view.grid, isFalse);
      expect(view.results.length, results.length);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'media categories retain loaded pages and scroll across switching',
    (tester) async {
      final requests = <MessageSearchRequest>[];
      final container = ProviderContainer(
        overrides: [
          activeUserIdProvider.overrideWith(
            () => MutableState('@me:example.org'),
          ),
          messageSearchProvider.overrideWith((ref, request) async {
            requests.add(request);
            return rust.MessageSearchPage(
              results: List.generate(
                request.limit,
                (index) => rust.MessageSearchResult(
                  roomId: '!room:example.org',
                  roomName: 'Room',
                  eventId:
                      '\$${request.filters.kind!.name}-${request.offset + index}',
                  senderId: '@alice:example.org',
                  senderName: 'Alice',
                  body: 'attachment ${request.offset + index}',
                  timestamp: '${100000 - request.offset - index}',
                  isDm: false,
                  isEdited: false,
                  links: const [],
                ),
              ),
              hasMore: request.offset == 0,
              terms: const [],
              historyComplete: true,
            );
          }),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: neuTestTheme(material: true),
            home: const ChatSearchPage(
              roomId: '!room:example.org',
              sharedMedia: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, '文件'));
      await tester.pumpAndSettle();
      var view = tester.widget<SharedMediaResultsView>(
        find.byType(SharedMediaResultsView),
      );
      view.controller!.jumpTo(view.controller!.position.maxScrollExtent);
      await tester.pumpAndSettle();
      await tester.tap(find.text('加载更多'));
      await tester.pumpAndSettle();
      view = tester.widget<SharedMediaResultsView>(
        find.byType(SharedMediaResultsView),
      );
      expect(view.results, hasLength(90));
      view.controller!.jumpTo(600);
      await tester.pumpAndSettle();
      final offset = view.controller!.offset;
      final retainedView = tester.element(find.byType(SharedMediaResultsView));
      final requestCount = requests.length;
      await tester.tap(find.widgetWithText(ChoiceChip, '图片'));
      await tester.pumpAndSettle();
      expect(retainedView.mounted, isTrue);
      await tester.tap(find.widgetWithText(ChoiceChip, '文件'));
      await tester.pumpAndSettle();
      view = tester.widget<SharedMediaResultsView>(
        find.byType(SharedMediaResultsView),
      );
      expect(view.results, hasLength(90));
      expect(view.controller!.offset, offset);
      expect(requests.length, requestCount);
      container.read(activeUserIdProvider.notifier).value =
          '@other:example.org';
      await tester.pumpAndSettle();
      view = tester.widget<SharedMediaResultsView>(
        find.byType(SharedMediaResultsView),
      );
      expect(view.results, hasLength(60));
      expect(view.controller!.offset, 0);
      expect(requests.length, requestCount + 1);
      expect(tester.takeException(), isNull);
    },
  );

  for (final sharedMedia in [false, true]) {
    testWidgets(
      'debouncing retains mounted results until the query commits ($sharedMedia)',
      (tester) async {
        final requests = <MessageSearchRequest>[];
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              activeUserIdProvider.overrideWith(
                () => MutableState('@me:example.org'),
              ),
              messageSearchProvider.overrideWith((ref, request) async {
                requests.add(request);
                return rust.MessageSearchPage(
                  results: [_result(rust.MessageSearchKind.image)],
                  hasMore: false,
                  terms: const [],
                  historyComplete: true,
                );
              }),
            ],
            child: MaterialApp(
              theme: neuTestTheme(material: true),
              home: ChatSearchPage(
                roomId: '!room:example.org',
                sharedMedia: sharedMedia,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (sharedMedia) {
          await tester.tap(find.widgetWithText(ChoiceChip, '文件'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(ChoiceChip, '图片'));
          await tester.pumpAndSettle();
        }
        final field = find.byType(EditableText);
        await tester.enterText(field, 'first');
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        final retainedView = tester.element(
          find.byType(SharedMediaResultsView),
        );
        final count = requests.length;
        await tester.enterText(field, 'second');
        await tester.pump(const Duration(milliseconds: 100));
        expect(retainedView.mounted, isTrue);
        expect(find.byType(SharedMediaResultsView), findsOneWidget);
        expect(requests, hasLength(count));
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pumpAndSettle();
        expect(requests.last.query, 'second');
        expect(requests, hasLength(count + 1));
        if (sharedMedia) {
          expect(requests.last.filters.kind, rust.MessageSearchKind.image);
          await tester.tap(find.widgetWithText(ChoiceChip, '文件'));
          await tester.pumpAndSettle();
          expect(requests.last.query, 'second');
          expect(requests.last.filters.kind, rust.MessageSearchKind.file);
          expect(requests, hasLength(count + 2));
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('media category switching retains preview state', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeUserIdProvider.overrideWith(
            () => MutableState('@me:example.org'),
          ),
          messageSearchProvider.overrideWith((ref, request) async {
            final result = _result(request.filters.kind!);
            return rust.MessageSearchPage(
              results: [result],
              hasMore: false,
              terms: const [],
              historyComplete: true,
            );
          }),
        ],
        child: MaterialApp(
          theme: neuTestTheme(material: true),
          home: const ChatSearchPage(
            roomId: '!room:example.org',
            sharedMedia: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final preview = tester.state(find.byType(SearchMediaPreview));
    await tester.tap(find.widgetWithText(ChoiceChip, '文件'));
    await tester.pumpAndSettle();
    expect(preview.mounted, isTrue);
    await tester.tap(find.widgetWithText(ChoiceChip, '图片'));
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(SearchMediaPreview)), same(preview));
    expect(tester.takeException(), isNull);
  });

  for (final sharedMedia in [false, true]) {
    testWidgets('returning to a cancelled query retries it ($sharedMedia)', (
      tester,
    ) async {
      final pending = Completer<rust.MessageSearchPage>();
      var requests = 0;
      api.onCancel = () {
        if (requests > 0 && !pending.isCompleted) {
          pending.completeError(StateError('search_cancelled'));
        }
      };
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeUserIdProvider.overrideWith(
              () => MutableState('@me:example.org'),
            ),
            messageSearchProvider.overrideWith((ref, request) {
              requests++;
              if (requests == 1) return pending.future;
              return Future.value(
                rust.MessageSearchPage(
                  results: [_result(rust.MessageSearchKind.image)],
                  hasMore: false,
                  terms: const [],
                  historyComplete: true,
                ),
              );
            }),
          ],
          child: MaterialApp(
            theme: neuTestTheme(material: true),
            home: ChatSearchPage(
              roomId: '!room:example.org',
              sharedMedia: sharedMedia,
            ),
          ),
        ),
      );
      if (!sharedMedia) {
        await tester.enterText(find.byType(EditableText), 'first');
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.pump();
      expect(requests, 1);
      await tester.enterText(
        find.byType(EditableText),
        sharedMedia ? ' ' : 'first ',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(pending.isCompleted, isFalse);
      await tester.enterText(find.byType(EditableText), 'other');
      await tester.pump(const Duration(milliseconds: 50));
      await tester.enterText(
        find.byType(EditableText),
        sharedMedia ? '' : 'first',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.byType(SharedMediaResultsView), findsOneWidget);
      expect(requests, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'media history backfill pauses per batch and hidden categories cannot resume it',
    (tester) async {
      var backfills = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeUserIdProvider.overrideWith(
              () => MutableState('@me:example.org'),
            ),
            messageSearchProvider.overrideWith(
              (ref, request) async => const rust.MessageSearchPage(
                results: [],
                hasMore: false,
                terms: [],
                historyComplete: false,
              ),
            ),
            mediaSearchHistoryBackfillProvider.overrideWithValue((_) async {
              backfills++;
              return const rust.MessageSearchBackfill(
                loadedEvents: 10,
                reachedStart: false,
              );
            }),
          ],
          child: MaterialApp(
            theme: neuTestTheme(material: true),
            home: const ChatSearchPage(
              roomId: '!room:example.org',
              sharedMedia: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(backfills, 1);
      await tester.tap(find.text('查找较早资料'));
      await tester.pumpAndSettle();
      expect(backfills, 2);
      await tester.tap(find.widgetWithText(ChoiceChip, '文件'));
      await tester.pumpAndSettle();
      expect(backfills, 3);
      await tester.tap(find.widgetWithText(ChoiceChip, '图片'));
      await tester.pumpAndSettle();
      expect(backfills, 3);
      expect(find.text('查找较早资料'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'switching media category ignores an in-flight history completion',
    (tester) async {
      final pending = Completer<rust.MessageSearchBackfill>();
      var backfills = 0;
      final searches = <rust.MessageSearchKind>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeUserIdProvider.overrideWith(
              () => MutableState('@me:example.org'),
            ),
            messageSearchProvider.overrideWith((ref, request) async {
              searches.add(request.filters.kind!);
              return rust.MessageSearchPage(
                results: [_result(request.filters.kind!)],
                hasMore: false,
                terms: const [],
                historyComplete:
                    request.filters.kind != rust.MessageSearchKind.image,
              );
            }),
            mediaSearchHistoryBackfillProvider.overrideWithValue((_) {
              backfills++;
              return pending.future;
            }),
          ],
          child: MaterialApp(
            theme: neuTestTheme(material: true),
            home: const ChatSearchPage(
              roomId: '!room:example.org',
              sharedMedia: true,
            ),
          ),
        ),
      );
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(backfills, 1);
      await tester.tap(find.widgetWithText(ChoiceChip, '文件'));
      await tester.pumpAndSettle();
      pending.complete(
        const rust.MessageSearchBackfill(loadedEvents: 20, reachedStart: true),
      );
      await tester.pumpAndSettle();
      expect(backfills, 1);
      expect(searches, [
        rust.MessageSearchKind.image,
        rust.MessageSearchKind.file,
      ]);
      final view = tester.widget<SharedMediaResultsView>(
        find.byType(SharedMediaResultsView),
      );
      expect(view.results.single.eventId, '\$file');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'filter dialog preserves inclusive local dates and selected sender',
    (tester) async {
      rust.MessageSearchFilters? selected;
      final start = DateTime(2026, 11, 1);
      final end = DateTime(2026, 12, 1);
      final filters = rust.MessageSearchFilters(
        senderId: '@alice:example.org',
        startTimestampMs: PlatformInt64Util.from(start.millisecondsSinceEpoch),
        endTimestampMs: PlatformInt64Util.from(end.millisecondsSinceEpoch),
        kind: rust.MessageSearchKind.file,
      );
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: neuTestTheme(material: true),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    selected = await showDialog<rust.MessageSearchFilters>(
                      context: context,
                      builder: (_) => SearchFiltersDialog(filters: filters),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('至 2026-11-30'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).first, 'alice');
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(find.text('请输入完整的 Matrix ID'), findsOneWidget);
      expect(selected, isNull);
      await tester.enterText(
        find.byType(TextFormField).first,
        '@alice:example.org',
      );
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(selected, filters);
    },
  );

  testWidgets('required category defaults to a valid image selection', (
    tester,
  ) async {
    rust.MessageSearchFilters? selected;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: neuTestTheme(material: true),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await showDialog<rust.MessageSearchFilters>(
                    context: context,
                    builder: (_) => const SearchFiltersDialog(
                      filters: rust.MessageSearchFilters(),
                      requireKind: true,
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('图片'), findsOneWidget);
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(selected?.kind, rust.MessageSearchKind.image);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'date picker accepts restored dates outside its selectable range',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: neuTestTheme(material: true),
            home: Scaffold(
              body: SearchFiltersDialog(
                filters: rust.MessageSearchFilters(
                  startTimestampMs: PlatformInt64Util.from(0),
                  endTimestampMs: PlatformInt64Util.from(
                    DateTime(2200).millisecondsSinceEpoch,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.calendar_today_outlined).first);
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.calendar_today_outlined).last);
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
