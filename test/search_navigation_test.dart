import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/chat_provider.dart';
import 'package:matter/providers/search_navigation_provider.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;

rust.MessageSearchResult result(
  String id, {
  String room = '!room:example.org',
}) => rust.MessageSearchResult(
  roomId: room,
  roomName: 'Room',
  eventId: id,
  senderId: '@alice:example.org',
  senderName: 'Alice',
  body: 'needle',
  timestamp: '1000',
  isDm: false,
  isEdited: false,
  links: const [],
);

SearchNavigationSession session({
  List<rust.MessageSearchResult>? results,
  String selected = 'one',
  bool hasMore = false,
  bool historyComplete = true,
  String? roomId = '!room:example.org',
}) => SearchNavigationSession(
  query: 'needle',
  roomId: roomId,
  filters: const rust.MessageSearchFilters(
    senderId: '@alice:example.org',
    kind: rust.MessageSearchKind.file,
  ),
  sharedMedia: false,
  results: results ?? [result('one'), result('two')],
  selectedRoomId: '!room:example.org',
  selectedEventId: selected,
  hasMore: hasMore,
  historyComplete: historyComplete,
);

rust.MessageSearchPage page(
  List<rust.MessageSearchResult> results, {
  bool historyComplete = true,
}) => rust.MessageSearchPage(
  results: results,
  hasMore: false,
  terms: const ['needle'],
  historyComplete: historyComplete,
);

void main() {
  late ProviderContainer container;
  setUp(() {
    container = ProviderContainer();
    container.read(activeUserIdProvider.notifier).value = '@me:example.org';
  });
  tearDown(() => container.dispose());

  SearchNavigationController controller() =>
      container.read(searchNavigationProvider.notifier);
  SearchNavigationState state() => container.read(searchNavigationProvider);

  test('account switch cancels a pending location immediately', () async {
    final navigation = controller();
    final pending = navigation.expectLocation('!room:example.org', 'one');
    container.read(activeUserIdProvider.notifier).value = '@other:example.org';
    expect(state().session, isNull);
    expect(await pending, isFalse);
  });

  test('container disposal cancels a pending location immediately', () async {
    final pending = controller().expectLocation('!room:example.org', 'one');
    container.dispose();
    container = ProviderContainer();
    expect(await pending, isFalse);
  });

  test('history notice appears once per search entry across rooms', () async {
    controller().start(
      session(
        results: [
          result('one'),
          result('two', room: '!other:example.org'),
        ],
      ),
    );
    expect(
      controller().claimHistoryNotice('!other:example.org', 'one'),
      isFalse,
    );
    expect(controller().claimHistoryNotice('!room:example.org', 'one'), isTrue);
    expect(
      controller().claimHistoryNotice('!room:example.org', 'one'),
      isFalse,
    );
    await controller().navigate(1, (_) async => true);
    expect(
      controller().claimHistoryNotice('!other:example.org', 'two'),
      isFalse,
    );
    controller().start(session());
    expect(controller().claimHistoryNotice('!room:example.org', 'one'), isTrue);
    controller().close();
    expect(
      controller().claimHistoryNotice('!room:example.org', 'one'),
      isFalse,
    );
  });

  test(
    'navigation uses room and event identity and stops at loaded boundaries',
    () async {
      final targets = <String>[];
      controller().start(
        session(
          results: [
            result('one'),
            result('one', room: '!other:example.org'),
          ],
        ),
      );
      await controller().navigate(
        -1,
        (_) async => throw StateError('boundary'),
      );
      await controller().navigate(1, (entry) async {
        targets.add(entry.roomId);
        return true;
      });
      await controller().navigate(1, (_) async => throw StateError('boundary'));
      expect(targets, ['!other:example.org']);
      expect(state().session!.index, 1);
      expect(state().error, isNull);
    },
  );

  test('duplicate clicks are ignored and failed locations can retry without advancing', () async {
    final pending = Completer<bool>();
    controller().start(session());
    final navigation = controller().navigate(1, (_) => pending.future);
    await controller().navigate(1, (_) async => throw StateError('duplicate'));
    pending.complete(false);
    await navigation;
    expect(state().session!.selectedEventId, 'two');
    expect(state().error, contains('无法定位'));
    await controller().navigate(0, (entry) async => entry.eventId == 'two');
    expect(state().error, isNull);
    expect(state().busy, isFalse);
  });

  test('next page preserves query filters scope and selected identity after reordering', () async {
    final requests = <MessageSearchRequest>[];
    container.dispose();
    container = ProviderContainer(
      overrides: [
        messageSearchProvider.overrideWith((ref, request) async {
          requests.add(request);
          return page([result('new'), result('one'), result('two')]);
        }),
      ],
    );
    final initial = session(
      results: [result('one')],
      hasMore: true,
      roomId: null,
    );
    controller().start(initial);
    String? target;
    await controller().navigate(1, (entry) async {
      target = entry.eventId;
      return true;
    });
    expect(target, 'two');
    expect(requests.single.query, initial.query);
    expect(requests.single.filters, initial.filters);
    expect(requests.single.roomId, isNull);
    expect(requests.single.offset, 0);
    expect(requests.single.limit, 31);
    expect(state().session!.index, 2);
  });

  test('history backfill remains bounded and offers continuation', () async {
    var backfills = 0;
    container.dispose();
    container = ProviderContainer(
      overrides: [
        messageSearchProvider.overrideWith(
          (ref, request) async => page([result('one')], historyComplete: false),
        ),
        mediaSearchHistoryBackfillProvider.overrideWithValue((roomId) async {
          backfills++;
          return const rust.MessageSearchBackfill(
            loadedEvents: 10,
            reachedStart: false,
          );
        }),
      ],
    );
    controller().start(
      session(results: [result('one')], historyComplete: false),
    );
    await controller().navigate(1, (_) async => throw StateError('no result'));
    expect(backfills, 8);
    expect(state().busy, isFalse);
    expect(state().session!.canLoadMore, isTrue);
    expect(state().retryDirection, 1);
    expect(state().error, contains('较早历史'));
  });

  test(
    'removed selected messages do not silently jump to an unrelated hit',
    () async {
      container.dispose();
      container = ProviderContainer(
        overrides: [
          messageSearchProvider.overrideWith(
            (ref, request) async => page([result('other')]),
          ),
        ],
      );
      controller().start(session(results: [result('one')], hasMore: true));
      await controller().navigate(1, (_) async => throw StateError('removed'));
      expect(state().session!.index, -1);
      expect(state().error, contains('不在搜索结果'));
    },
  );

  for (final reset in ['close', 'account', 'new search']) {
    test('$reset discards a pending navigation completion', () async {
      final pending = Completer<bool>();
      controller().start(session());
      final navigation = controller().navigate(1, (_) => pending.future);
      if (reset == 'close') {
        controller().close();
      } else if (reset == 'account') {
        container.read(activeUserIdProvider.notifier).value =
            '@other:example.org';
        expect(state().session, isNull);
      } else {
        controller().start(session(selected: 'one'));
      }
      pending.complete(false);
      await navigation;
      expect(state().busy, isFalse);
      expect(state().error, isNull);
      expect(
        state().session?.selectedEventId,
        reset == 'new search' ? 'one' : null,
      );
    });
  }

  test(
    'closing during pagination prevents the delayed page from opening a room',
    () async {
      final pending = Completer<rust.MessageSearchPage>();
      container.dispose();
      container = ProviderContainer(
        overrides: [
          messageSearchProvider.overrideWith((ref, request) => pending.future),
        ],
      );
      controller().start(session(results: [result('one')], hasMore: true));
      final navigation = controller().navigate(
        1,
        (_) async => throw StateError('stale page'),
      );
      controller().close();
      pending.complete(page([result('one'), result('two')]));
      await navigation;
      expect(state().session, isNull);
    },
  );

  test('pagination failures retry the page instead of repeating the current message', () async {
    var fail = true;
    container.dispose();
    container = ProviderContainer(
      overrides: [
        messageSearchProvider.overrideWith((ref, request) async {
          if (fail) throw StateError('offline');
          return page([result('one'), result('two')]);
        }),
      ],
    );
    controller().start(session(results: [result('one')], hasMore: true));
    await controller().navigate(1, (_) async => throw StateError('no page'));
    expect(state().retryDirection, 1);
    expect(state().session!.selectedEventId, 'one');
    expect(state().error, isNotNull);
    fail = false;
    await controller().navigate(
      state().retryDirection,
      (entry) async => entry.eventId == 'two',
    );
    expect(state().session!.selectedEventId, 'two');
    expect(state().error, isNull);
  });
}
