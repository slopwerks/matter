import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:matter/features/audio/audio_source_cache_io.dart';
import 'package:matter/features/storage/managed_media_io.dart';
import 'package:matter/features/storage/storage_attribution.dart';
import 'package:matter/features/storage/storage_models.dart';
import 'package:matter/features/storage/storage_registry.dart';
import 'package:matter/pages/chat/media_preparation.dart';
import 'package:matter/pages/chat/prepared_media_source.dart';
import 'package:matter/providers/authenticated_media_cache.dart';
import 'package:matter/providers/message_cache_persistence.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/temp_path_provider.dart';

class _HistoryApi implements RustLibApi {
  Map<String, List<rust.ChatMessage>> rooms = {};
  final users = <String>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName ==
        const Symbol('crateApiMatrixStorageGetCachedMediaMessages')) {
      users.add(invocation.namedArguments[#expectedUserId] as String);
      return Future<Map<String, List<rust.ChatMessage>>>.value(rooms);
    }
    return super.noSuchMethod(invocation);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const user = '@alice:example.org', server = 'https://example.org';
  late Directory root;
  late _HistoryApi api;
  final account = storageAccountKey(user, server);

  rust.ChatMessage message(
    String id,
    String url, {
    String? encrypted,
    String? mime = 'audio/ogg',
  }) => chatMessageFromMap({
    'id': id,
    'msgType': 'file',
    'imageUrl': encrypted == null ? url : null,
    'mediaSourceJson': encrypted,
    'mimeType': mime,
    'filename': 'voice.ogg',
    'timestamp': '1',
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('matter-history-attribution-');
    installTempPathProvider(root);
    api = _HistoryApi();
    RustLib.initMock(api: api);
  });
  tearDown(() async {
    await resetAuthenticatedMediaCacheManagers();
    await storageRegistry.flush();
    RustLib.dispose();
    await root.delete(recursive: true);
  });

  test('video covers recover image ownership without a video URL', () async {
    const roomId = '!video:example.org';
    final encrypted = jsonEncode({
      'file': {'url': 'mxc://example.org/private-cover'},
    });
    final plain = jsonEncode('mxc://example.org/plain-cover');
    api.rooms = {
      roomId: [
        for (final cover in [encrypted, plain])
          chatMessageFromMap({
            'id': cover,
            'msgType': 'video',
            'thumbnailSourceJson': cover,
            'filename': 'clip.mp4',
            'timestamp': '1',
          }),
      ],
    };
    final local = await managedMediaFile(account, encrypted, 'video-cover.img');
    await local.parent.create(recursive: true);
    await local.writeAsBytes([1, 2, 3]);
    final url =
        '$server/_matrix/client/v1/media/download/example.org/plain-cover';
    final manager = authenticatedMediaCacheManager(
      url: url,
      userId: user,
      homeserver: server,
    )!;
    final key = authenticatedMediaCacheKey(
      url: url,
      userId: user,
      homeserver: server,
    )!;
    final cached = await manager.putFile(
      url,
      Uint8List.fromList([4, 5]),
      key: key,
    );
    final registry = StorageRegistry();
    await restoreStorageAttribution(
      userId: user,
      homeserver: server,
      registry: registry,
    );
    for (final path in [local.path, cached.path]) {
      final entry = registry.files[path];
      expect(entry, isNotNull, reason: path);
      expect(entry!.kind, StorageKind.image);
      expect(entry.owners.values.single.roomId, roomId);
    }
  });

  test('SDK history recovers media trimmed from the real 200-message disk snapshot', () async {
    const roomId = '!busy:example.org', url = 'mxc://example.org/old';
    final old = message('old', url);
    await saveCachedMessages(
      namespace: user,
      roomId: roomId,
      messages: [
        old,
        for (var i = 2; i < 205; i++)
          chatMessageFromMap({
            'id': '$i',
            'timestamp': '$i',
            'msgType': 'text',
            'content': 'new',
          }),
      ],
    );
    final recent = await loadCachedMessages(namespace: user, roomId: roomId);
    expect(recent.length, 200);
    expect(recent.any((m) => m.id == 'old'), isFalse);
    api.rooms = {
      roomId: [old],
    };
    final file = await managedMediaFile(account, url, 'voice.ogg');
    await file.parent.create(recursive: true);
    await file.writeAsBytes([4, 5]);
    final orphan = await managedMediaFile(account, 'unmatched', 'orphan.ogg');
    await orphan.parent.create(recursive: true);
    await orphan.writeAsBytes([9]);
    final registry = StorageRegistry();
    await restoreStorageAttribution(
      userId: user,
      homeserver: server,
      registry: registry,
    );
    expect(registry.files[file.path]?.owners.keys, [
      StorageOwner(account, roomId).key,
    ]);
    expect(registry.files.containsKey(orphan.path), isFalse);
    expect(await orphan.readAsBytes(), [9]);
  });

  test('cached image URL identifies MXC media after saved URL mappings are gone', () async {
    const roomId = '!images:example.org';
    const mxc = 'mxc://example.org/photo';
    const url =
        '$server/_matrix/client/v1/media/thumbnail/example.org/photo?width=320&height=320';
    api.rooms = {
      roomId: [
        chatMessageFromMap({
          'id': 'photo',
          'msgType': 'image',
          'imageUrl': mxc,
          'filename': 'photo.jpg',
        }),
      ],
    };
    final manager =
        authenticatedMediaCacheManager(
              url: url,
              userId: user,
              homeserver: server,
            )!
            as CacheManager;
    final key = authenticatedMediaCacheKey(
      url: url,
      userId: user,
      homeserver: server,
    )!;
    final file = await manager.putFile(
      url,
      Uint8List.fromList([1, 2, 3]),
      key: key,
      fileExtension: 'jpg',
    );
    final modified = DateTime(2020);
    await file.setLastModified(modified);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('mxc_http_cache_v1_$user'), isNull);
    final registry = StorageRegistry();
    await restoreStorageAttribution(
      userId: user,
      homeserver: server,
      registry: registry,
    );
    expect(registry.files[file.path]?.owners.keys, [
      StorageOwner(account, roomId).key,
    ]);
    expect(await file.lastModified(), modified);
  });

  for (final mime in <String?>['audio/ogg', null]) {
    test(
      'completed audio cache source markers recover owners without replay or network ($mime)',
      () async {
        const roomId = '!audio:example.org', url = 'mxc://example.org/audio';
        final cache = AudioSourceCache()..selectAccount(user, server);
        addTearDown(cache.close);
        final incoming = File('${root.path}/incoming.ogg');
        await incoming.writeAsBytes([1, 2, 3, 4]);
        final prepared = await cache.prepare(
          key: jsonEncode(['plain', url]),
          filename: 'voice.ogg',
          preparation: MediaPreparation(),
          verifiedLoader: (_) async => PreparedMediaSource(
            media: Media(incoming.path),
            cleanup: () async {},
          ),
        );
        final file = File(Uri.parse(prepared.media.uri).toFilePath());
        await prepared.cleanup();
        await cache.close();
        final marker = File('${file.parent.path}/ready.json');
        expect(await marker.exists(), isTrue);
        final modified = DateTime(2020);
        await file.setLastModified(modified);
        final corrupt = Directory('${file.parent.parent.path}/source-corrupt');
        await corrupt.create();
        final corruptFile = File('${corrupt.path}/data.bin');
        await corruptFile.writeAsBytes([4, 3, 2, 1]);
        await File('${corrupt.path}/ready.json')
            .writeAsString(await marker.readAsString());
        final otherAccount = storageAccountKey('@other:example.org', server);
        final foreign = Directory(
          '${root.path}/matter_audio_cache/$otherAccount/source-other',
        );
        await foreign.create(recursive: true);
        final foreignFile = File('${foreign.path}/data.bin');
        await foreignFile.writeAsBytes([1, 2, 3, 4]);
        await File('${foreign.path}/ready.json')
            .writeAsString(await marker.readAsString());
        final linked = Directory('${file.parent.parent.path}/source-linked');
        await linked.create();
        await Link('${linked.path}/data.bin').create(incoming.path);
        await File('${linked.path}/ready.json')
            .writeAsString(await marker.readAsString());
        api.rooms = {
          roomId: [message('audio', url, mime: mime)],
          '!shared:example.org': [message('shared-audio', url, mime: mime)],
        };
        final registry = StorageRegistry();
        var requests = 0;
        await HttpOverrides.runZoned(
          () => restoreStorageAttribution(
            userId: user,
            homeserver: server,
            registry: registry,
          ),
          createHttpClient: (_) {
            requests++;
            throw StateError('Recovery must not use HTTP');
          },
        );
        expect(requests, 0);
        final expectedOwners = [
          StorageOwner(account, roomId).key,
          StorageOwner(account, '!shared:example.org').key,
        ];
        expect(
          registry.files[file.path]?.owners.keys,
          unorderedEquals(expectedOwners),
        );
        expect(
          registry.files[marker.path]?.owners.keys,
          unorderedEquals(expectedOwners),
        );
        expect(registry.files.containsKey(corruptFile.path), isFalse);
        expect(registry.files.containsKey(foreignFile.path), isFalse);
        expect(registry.files.containsKey('${linked.path}/data.bin'), isFalse);
        expect(registry.files.containsKey(incoming.path), isFalse);
        expect(await file.lastModified(), modified);
        expect(await file.readAsBytes(), [1, 2, 3, 4]);
        expect(registry.files[file.path]?.displayName, 'voice.ogg');
      },
    );
  }
}
