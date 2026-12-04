import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matter/pages/chat/composer/composer_draft_controller.dart';
import 'package:matter/providers/chat_provider.dart';
import 'package:matter/providers/composer_draft_store.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;

const _alice = (userId: '@alice:example.org', roomId: '!room:example.org');
const _bob = (userId: '@bob:example.org', roomId: '!room:example.org');
const _otherRoom = (userId: '@alice:example.org', roomId: '!other:example.org');
const _message = rust.ChatMessage(
  id: r'$editing',
  senderId: '@alice:example.org',
  senderName: 'Alice',
  content: 'Original',
  mentionedUserIds: [],
  mentionsRoom: false,
  timestamp: '1',
  isMe: true,
  msgType: rust.MessageType.text,
  isEdited: false,
  editHistory: [],
  reactions: [],
  readers: [],
  totalMembers: 2,
);

class _SlowStorage extends FlutterSecureStorage {
  final started = Completer<void>();
  final release = Completer<void>();
  bool delayed = false;

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WindowsOptions? wOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
  }) async {
    if (!delayed) {
      delayed = true;
      started.complete();
      await release.future;
    }
    await super.write(
      key: key,
      value: value,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      wOptions: wOptions,
      webOptions: webOptions,
      mOptions: mOptions,
    );
  }
}

class _FailingStorage extends FlutterSecureStorage {
  bool failWrites = false;
  bool failDeletes = false;
  bool failReads = false;
  int writes = 0;
  int deletes = 0;

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WindowsOptions? wOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
  }) async {
    writes++;
    if (failWrites) throw StateError('temporarily locked');
    await super.write(key: key, value: value);
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WindowsOptions? wOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
  }) async {
    if (failReads) throw StateError('temporarily unreadable');
    return super.readAll(
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      wOptions: wOptions,
      webOptions: webOptions,
      mOptions: mOptions,
    );
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WindowsOptions? wOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
  }) async {
    deletes++;
    if (failDeletes) throw StateError('temporarily locked');
    await super.delete(key: key);
  }
}

class _SlowReadStorage extends FlutterSecureStorage {
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WindowsOptions? wOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
  }) async {
    started.complete();
    await release.future;
    return super.readAll();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  ProviderContainer containerFor(ComposerDraftStore store) {
    final container = ProviderContainer(
      overrides: [composerDraftStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('ordinary and editing drafts restore in a new process state', () async {
    final store = ComposerDraftStore();
    final first = containerFor(store);
    first.read(messageDraftProvider(_alice).notifier).value = '草稿 **text**\n';
    first.read(editingMessageProvider(_alice).notifier).value = _message;
    first.read(editingDraftProvider(_alice).notifier).value = (
      editingId: _message.id,
      text: 'Edited **text**',
    );
    await store.flush();

    final restoredStore = ComposerDraftStore();
    await restoredStore.initialize();
    final restored = containerFor(restoredStore);
    expect(restored.read(messageDraftProvider(_alice)), '草稿 **text**\n');
    expect(restored.read(editingMessageProvider(_alice))?.id, _message.id);
    expect(restored.read(editingMessageProvider(_alice))?.content, 'Original');
    expect(restored.read(editingDraftProvider(_alice)), (
      editingId: _message.id,
      text: 'Edited **text**',
    ));
    expect(restored.read(editingSendInFlightProvider(_alice)), isNull);
  });

  test('accounts and rooms remain isolated across restoration', () async {
    final store = ComposerDraftStore();
    final first = containerFor(store);
    for (final key in [_alice, _bob, _otherRoom]) {
      first.read(messageDraftProvider(key).notifier).value =
          '${key.userId}/${key.roomId}';
    }
    await store.flush();
    final restoredStore = ComposerDraftStore();
    await restoredStore.initialize();
    final restored = containerFor(restoredStore);
    for (final key in [_alice, _bob, _otherRoom]) {
      expect(
        restored.read(messageDraftProvider(key)),
        '${key.userId}/${key.roomId}',
      );
    }
  });

  test(
    'clearing sent text and cancelled edits does not resurrect them',
    () async {
      final store = ComposerDraftStore();
      final first = containerFor(store);
      first.read(messageDraftProvider(_alice).notifier).value = 'send me';
      first.read(editingMessageProvider(_alice).notifier).value = _message;
      first.read(editingDraftProvider(_alice).notifier).value = (
        editingId: _message.id,
        text: '',
      );
      await store.flush();
      first.read(messageDraftProvider(_alice).notifier).value = '';
      first.read(editingMessageProvider(_alice).notifier).value = null;
      first.read(editingDraftProvider(_alice).notifier).value = null;
      await store.flush();
      final restoredStore = ComposerDraftStore();
      await restoredStore.initialize();
      final restored = containerFor(restoredStore);
      expect(restored.read(messageDraftProvider(_alice)), '');
      expect(restored.read(editingMessageProvider(_alice)), isNull);
      expect(restored.read(editingDraftProvider(_alice)), isNull);
      expect(await const FlutterSecureStorage().readAll(), isEmpty);
    },
  );

  test('new text and clearing win over a slow older write', () async {
    final storage = _SlowStorage();
    final store = ComposerDraftStore(storage: storage);
    final first = containerFor(store);
    final state = first.read(messageDraftProvider(_alice).notifier);
    state.value = 'old';
    await storage.started.future;
    state.value = 'new';
    state.value = '';
    storage.release.complete();
    await store.flush();
    expect(await storage.readAll(), isEmpty);
  });

  for (final all in [false, true]) {
    test(
      'clear all=$all removes an in-flight write of a consumed draft',
      () async {
        final storage = _SlowStorage();
        final store = ComposerDraftStore(storage: storage);
        store.write(_alice.userId, _alice.roomId, 'text', 'old');
        final writing = store.flush();
        await storage.started.future;
        store.write(_alice.userId, _alice.roomId, 'text', '');
        final clearing = all
            ? store.clearAll()
            : store.clearForUser(_alice.userId);
        storage.release.complete();
        await writing;
        await clearing;
        expect(await storage.readAll(), isEmpty);
        store.dispose();
      },
    );

    test('clear all=$all blocks writes during disk enumeration', () async {
      final storage = _SlowReadStorage();
      final store = ComposerDraftStore(storage: storage);
      final clearing = all
          ? store.clearAll()
          : store.clearForUser(_alice.userId);
      await storage.started.future;
      store.write(_alice.userId, _otherRoom.roomId, 'text', 'late');
      storage.release.complete();
      await clearing;
      await store.flush();
      expect(await const FlutterSecureStorage().readAll(), isEmpty);
      store.dispose();
    });
  }

  test('clearAll blocks disk-only users after failed hydration', () async {
    final storage = _FailingStorage()..failReads = true;
    FlutterSecureStorage.setMockInitialValues({
      'composer_draft_v1:%40alice%3Aexample.org:!room%3Aexample.org':
          '{"text":"old"}',
    });
    final store = ComposerDraftStore(storage: storage);
    await expectLater(store.initialize(), throwsStateError);
    storage.failReads = false;
    await store.clearAll();
    store.write(_alice.userId, _alice.roomId, 'text', 'detached');
    await store.flush();
    expect(await storage.readAll(), isEmpty);
    store.dispose();
  });

  test(
    'account removal drains older writes and blocks detached editors',
    () async {
      final storage = _SlowStorage();
      final store = ComposerDraftStore(storage: storage);
      final first = containerFor(store);
      final detached = first.read(messageDraftProvider(_alice).notifier);
      detached.value = 'old';
      await storage.started.future;
      first.read(messageDraftProvider(_bob).notifier).value = 'bob';
      final clearing = store.clearForUser(_alice.userId);
      detached.value = 'late detached text';
      storage.release.complete();
      await clearing;
      final restoredStore = ComposerDraftStore();
      await restoredStore.initialize();
      final restored = containerFor(restoredStore);
      expect(restored.read(messageDraftProvider(_alice)), '');
      expect(restored.read(messageDraftProvider(_bob)), 'bob');
    },
  );

  test(
    'malformed drafts and unrelated secure values are left isolated',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'composer_draft_v1:%40alice%3Aexample.org:!room%3Aexample.org': '{bad',
        'composer_draft_v1:%40bob%3Aexample.org:!room%3Aexample.org':
            '{"text":17,"edit":{"text":false}}',
        'matrix_access_token': 'keep',
      });
      final store = ComposerDraftStore();
      await store.initialize();
      final container = containerFor(store);
      expect(container.read(messageDraftProvider(_alice)), '');
      expect(container.read(messageDraftProvider(_bob)), '');
      expect(container.read(editingDraftProvider(_bob)), isNull);
      await store.clearAll();
      expect(await const FlutterSecureStorage().readAll(), {
        'matrix_access_token': 'keep',
      });
    },
  );

  test('removing edit state preserves ordinary text', () async {
    final store = ComposerDraftStore();
    final first = containerFor(store);
    first.read(messageDraftProvider(_alice).notifier).value = 'ordinary';
    first.read(editingMessageProvider(_alice).notifier).value = _message;
    first.read(editingDraftProvider(_alice).notifier).value = (
      editingId: _message.id,
      text: 'editing',
    );
    first.read(editingMessageProvider(_alice).notifier).value = null;
    first.read(editingDraftProvider(_alice).notifier).value = null;
    await store.flush();
    final restoredStore = ComposerDraftStore();
    await restoredStore.initialize();
    final restored = containerFor(restoredStore);
    expect(restored.read(messageDraftProvider(_alice)), 'ordinary');
    expect(restored.read(editingMessageProvider(_alice)), isNull);
  });

  test(
    'an empty edit remains distinct from no edit after restoration',
    () async {
      final store = ComposerDraftStore();
      final first = containerFor(store);
      first.read(editingMessageProvider(_alice).notifier).value = _message;
      first.read(editingDraftProvider(_alice).notifier).value = (
        editingId: _message.id,
        text: '',
      );
      await store.flush();
      final restoredStore = ComposerDraftStore();
      await restoredStore.initialize();
      final restored = containerFor(restoredStore);
      expect(restored.read(editingDraftProvider(_alice)), (
        editingId: _message.id,
        text: '',
      ));
    },
  );

  test(
    'drafts are writable again after explicitly adding an account',
    () async {
      final store = ComposerDraftStore();
      await store.clearForUser(_alice.userId);
      store.resumeUser(_alice.userId);
      final container = containerFor(store);
      container.read(messageDraftProvider(_alice).notifier).value = 'new login';
      await store.flush();
      final restoredStore = ComposerDraftStore();
      await restoredStore.initialize();
      expect(
        restoredStore.read(_alice.userId, _alice.roomId, 'text'),
        'new login',
      );
    },
  );

  test(
    'failed writes remain dirty and flush retries without a busy loop',
    () async {
      final storage = _FailingStorage()..failWrites = true;
      final store = ComposerDraftStore(storage: storage);
      store.write(_alice.userId, _alice.roomId, 'text', 'unsent');
      expect(await store.flush(), isFalse);
      expect(storage.writes, 1);
      expect(await store.flush(), isFalse);
      expect(storage.writes, 2);
      storage.failWrites = false;
      expect(await store.flush(), isTrue);
      final restored = ComposerDraftStore();
      await restored.initialize();
      expect(restored.read(_alice.userId, _alice.roomId, 'text'), 'unsent');
    },
  );

  test(
    'account removal clears known drafts when secure storage is unreadable',
    () async {
      final storage = _FailingStorage();
      final store = ComposerDraftStore(storage: storage);
      store.write(_alice.userId, _alice.roomId, 'text', 'remove me');
      expect(await store.flush(), isTrue);
      storage.failReads = true;
      await store.clearForUser(_alice.userId);
      await store.clearAll();
      expect(storage.deletes, 1);
    },
  );

  test('clearing all ignores malformed draft keys', () async {
    FlutterSecureStorage.setMockInitialValues({
      'composer_draft_v1:%ZZ:!room%3Aexample.org': '{"text":"bad key"}',
    });
    final store = ComposerDraftStore();
    await store.initialize();
    await store.clearAll();
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
  });

  test(
    'failed deletion retries and does not resurrect consumed text',
    () async {
      final storage = _FailingStorage();
      final store = ComposerDraftStore(storage: storage);
      store.write(_alice.userId, _alice.roomId, 'text', 'sent');
      await store.flush();
      storage.failDeletes = true;
      store.write(_alice.userId, _alice.roomId, 'text', '');
      expect(await store.flush(), isFalse);
      storage.failDeletes = false;
      expect(await store.flush(), isTrue);
      final restored = ComposerDraftStore();
      await restored.initialize();
      expect(restored.read(_alice.userId, _alice.roomId, 'text'), isNull);
    },
  );

  test('newer text replaces the failed snapshot on retry', () async {
    final storage = _FailingStorage()..failWrites = true;
    final store = ComposerDraftStore(storage: storage);
    store.write(_alice.userId, _alice.roomId, 'text', 'old');
    expect(await store.flush(), isFalse);
    store.write(_alice.userId, _alice.roomId, 'text', 'new');
    storage.failWrites = false;
    expect(await store.flush(), isTrue);
    final restored = ComposerDraftStore();
    await restored.initialize();
    expect(restored.read(_alice.userId, _alice.roomId, 'text'), 'new');
  });

  test(
    'old captured editor and send callbacks stay invalid after re-login',
    () async {
      final store = ComposerDraftStore();
      final container = containerFor(store);
      final oldDraft = captureComposerState(
        container.read(messageDraftProvider(_alice).notifier),
      );
      final oldEdit = captureComposerState(
        container.read(editingDraftProvider(_alice).notifier),
      );
      final oldEditing = captureComposerState(
        container.read(editingMessageProvider(_alice).notifier),
      );
      oldDraft.value = 'old';
      await store.clearForUser(_alice.userId);
      final reset = Provider(
        (ref) => () {
          clearAccountComposerStateFromRef(ref, _alice.userId);
        },
      );
      container.read(reset)();
      expect(container.read(messageDraftProvider(_alice)), '');
      store.resumeUser(_alice.userId);
      final newDraft = captureComposerState(
        container.read(messageDraftProvider(_alice).notifier),
      );
      newDraft.value = 'new session';
      oldDraft.value = 'late old text';
      oldEdit.value = (editingId: _message.id, text: 'late old edit');
      oldEditing.value = _message;
      expect(oldDraft.mounted, isFalse);
      expect(newDraft.mounted, isTrue);
      expect(oldDraft.value, 'old');
      expect(oldEdit.value, isNull);
      expect(oldEditing.value, isNull);
      expect(container.read(messageDraftProvider(_alice)), 'new session');
      expect(container.read(editingDraftProvider(_alice)), isNull);
      expect(container.read(editingMessageProvider(_alice)), isNull);
      await store.flush();
      final restored = ComposerDraftStore();
      await restored.initialize();
      expect(
        restored.read(_alice.userId, _alice.roomId, 'text'),
        'new session',
      );
      expect(restored.read(_alice.userId, _alice.roomId, 'edit'), isNull);
    },
  );

  testWidgets('continuous typing is coalesced with a maximum 300ms wait', (
    tester,
  ) async {
    final storage = _FailingStorage();
    final store = ComposerDraftStore(storage: storage);
    addTearDown(store.dispose);
    for (var count = 0; count < 3; count++) {
      store.write(_alice.userId, _alice.roomId, 'text', 'text $count');
      await tester.pump(const Duration(milliseconds: 100));
      expect(storage.writes, count == 2 ? 1 : 0);
    }
    for (var count = 3; count < 6; count++) {
      store.write(_alice.userId, _alice.roomId, 'text', 'text $count');
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(storage.writes, 2);
    expect(await store.flush(), isTrue);
    final restored = ComposerDraftStore();
    await restored.initialize();
    expect(restored.read(_alice.userId, _alice.roomId, 'text'), 'text 5');
  });

  testWidgets('explicit flush and clearing bypass the typing delay', (
    tester,
  ) async {
    final storage = _FailingStorage();
    final store = ComposerDraftStore(storage: storage);
    addTearDown(store.dispose);
    store.write(_alice.userId, _alice.roomId, 'text', 'unsent');
    expect(storage.writes, 0);
    expect(await store.flush(), isTrue);
    expect(storage.writes, 1);
    store.write(_alice.userId, _alice.roomId, 'text', '');
    await tester.pump();
    expect(storage.deletes, 1);
    expect(await storage.readAll(), isEmpty);
  });

  testWidgets('restoring an edit does not invoke the text change callback', (
    tester,
  ) async {
    final store = ComposerDraftStore();
    final container = containerFor(store);
    container.read(editingMessageProvider(_alice).notifier).value = _message;
    container.read(editingDraftProvider(_alice).notifier).value = (
      editingId: _message.id,
      text: 'saved edit',
    );
    final text = TextEditingController();
    var changes = 0;
    void changed() => changes++;
    text.addListener(changed);
    ComposerDraftController? draft;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, _) {
            draft ??= ComposerDraftController(
              ref: ref,
              draftKey: _alice,
              textController: text,
              onTextRestored: () {},
              onEditingCancelled: () {},
              onTextChanged: changed,
            );
            draft!.synchronize(ref.watch(editingMessageProvider(_alice)));
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pump();
    expect(text.text, 'saved edit');
    expect(changes, 0);
    draft!.dispose();
    await tester.pumpWidget(const SizedBox());
    text.dispose();
    await store.flush();
    store.dispose();
  });

  testWidgets(
    'a retained inline controller cannot save after account re-login',
    (tester) async {
      final store = ComposerDraftStore();
      final container = containerFor(store);
      final text = TextEditingController(text: 'old inline text');
      addTearDown(text.dispose);
      ComposerDraftController? draft;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (context, ref, child) {
              draft ??= ComposerDraftController(
                ref: ref,
                draftKey: _alice,
                textController: text,
                onTextRestored: () {},
                onEditingCancelled: () {},
                onTextChanged: () {},
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      draft!.saveText();
      await store.clearForUser(_alice.userId);
      final reset = Provider(
        (ref) => () {
          clearAccountComposerStateFromRef(ref, _alice.userId);
        },
      );
      container.read(reset)();
      store.resumeUser(_alice.userId);
      container.read(messageDraftProvider(_alice).notifier).value = 'new login';
      draft!.saveText();
      expect(container.read(messageDraftProvider(_alice)), 'new login');
      await store.flush();
      draft!.dispose();
    },
  );

  test('removing one account leaves other captured editors writable', () async {
    final store = ComposerDraftStore();
    final container = containerFor(store);
    final bob = captureComposerState(
      container.read(messageDraftProvider(_bob).notifier),
    );
    await store.clearForUser(_alice.userId);
    bob.value = 'still editing';
    expect(bob.mounted, isTrue);
    expect(await store.flush(), isTrue);
    final restored = ComposerDraftStore();
    await restored.initialize();
    expect(restored.read(_bob.userId, _bob.roomId, 'text'), 'still editing');
    await store.clearAll();
    store.resumeUser(_bob.userId);
    bob.value = 'late after clear all';
    expect(bob.mounted, isFalse);
    expect(await const FlutterSecureStorage().readAll(), isEmpty);
  });

  test('slow old writes cannot consume a newer queued revision', () async {
    final storage = _SlowStorage();
    final store = ComposerDraftStore(storage: storage);
    store.write(_alice.userId, _alice.roomId, 'text', 'old snapshot');
    final firstFlush = store.flush();
    await storage.started.future;
    store.write(_alice.userId, _alice.roomId, 'text', 'new snapshot');
    storage.release.complete();
    expect(await firstFlush, isTrue);
    expect(await store.flush(), isTrue);
    final restored = ComposerDraftStore();
    await restored.initialize();
    expect(restored.read(_alice.userId, _alice.roomId, 'text'), 'new snapshot');
  });

  test(
    'edit restoration persists only the fields needed to resume editing',
    () async {
      final store = ComposerDraftStore();
      final first = containerFor(store);
      first
          .read(editingMessageProvider(_alice).notifier)
          .value = rust.ChatMessage(
        id: _message.id,
        senderId: _message.senderId,
        senderName: _message.senderName,
        content: 'Original',
        formattedBody: '<b>Original</b>',
        mentionedUserIds: const ['@bob:example.org'],
        mentionsRoom: true,
        timestamp: _message.timestamp,
        isMe: true,
        msgType: rust.MessageType.text,
        isEdited: true,
        editHistory: List.filled(200, 'large edit history'),
        reactions: List.generate(
          200,
          (index) => rust.Reaction(
            key: 'reaction-$index',
            senders: const ['@bob:example.org'],
          ),
        ),
        readers: List.generate(
          200,
          (index) => rust.MessageReader(
            userId: '@reader-$index:example.org',
            displayName: 'Reader $index',
          ),
        ),
        totalMembers: 400,
      );
      await store.flush();
      final values = await const FlutterSecureStorage().readAll();
      final raw = values.values.single;
      expect(raw, isNot(contains('large edit history')));
      expect(raw, isNot(contains('reaction-')));
      expect(raw, isNot(contains('Reader 0')));
      final restoredStore = ComposerDraftStore();
      await restoredStore.initialize();
      final restored = containerFor(restoredStore);
      final message = restored.read(editingMessageProvider(_alice));
      expect(message?.id, _message.id);
      expect(message?.content, 'Original');
      expect(message?.formattedBody, '<b>Original</b>');
      expect(message?.mentionedUserIds, const ['@bob:example.org']);
      expect(message?.mentionsRoom, isTrue);
    },
  );
}
