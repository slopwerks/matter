import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:matter/features/cache/image_cache_control.dart';
import 'package:matter/features/cache/image_cache_file_system.dart';
import 'package:matter/features/storage/storage_image_cache.dart';
import 'package:matter/providers/authenticated_media_cache.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/temp_path_provider.dart';

class _CachePaths extends TempPathProvider {
  _CachePaths(super.root);

  @override
  Future<String?> getTemporaryPath() async => '${root.path}/tmp';

  @override
  Future<String?> getApplicationCachePath() async => '${root.path}/cache';

  @override
  Future<String?> getApplicationSupportPath() async => '${root.path}/support';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform previous;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('matter-xdg-cache-');
    for (final name in ['tmp', 'cache', 'support']) {
      await Directory('${root.path}/$name').create();
    }
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _CachePaths(root);
  });

  tearDown(() async {
    await resetAuthenticatedMediaCacheManagers();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  test(
    'Linux cache survives temporary directory removal and recreation',
    () async {
      final fileSystem = imageCacheFileSystem('images');
      final file = await fileSystem.createFile('sticker.png');
      await file.writeAsBytes([1, 2, 3]);
      expect(file.path, '${root.path}/cache/images/sticker.png');
      await Directory('${root.path}/tmp').delete(recursive: true);
      final reopened = await imageCacheFileSystem('images')
          .createFile('sticker.png');
      expect(await reopened.readAsBytes(), [1, 2, 3]);
      await reopened.parent.delete(recursive: true);
      await (await fileSystem.createFile('new.png')).writeAsBytes([4]);
    },
    skip: !Platform.isLinux,
  );

  test(
    'session cleanup removes current and legacy cache for only that account',
    () async {
      const url =
          'https://example.org/_matrix/client/v1/media/download/s/sticker';
      final alice = authenticatedMediaCacheManager(
        url: url,
        userId: '@alice:example.org',
        homeserver: 'https://example.org',
      )!;
      final bob = authenticatedMediaCacheManager(
        url: url,
        userId: '@bob:example.org',
        homeserver: 'https://example.org',
      )!;
      final aliceFile = await alice.putFile(url, Uint8List.fromList([1, 2]));
      final bobFile = await bob.putFile(url, Uint8List.fromList([3]));
      expect(aliceFile.path, startsWith('${root.path}/cache/'));
      final directoryName = aliceFile.parent.uri.pathSegments
          .where((part) => part.isNotEmpty)
          .last;
      final legacy = File('${root.path}/tmp/$directoryName/old.png');
      await legacy.parent.create(recursive: true);
      await legacy.writeAsBytes([5]);
      await clearAuthenticatedMediaCacheForSession(
        userId: '@alice:example.org',
        homeserver: 'https://example.org',
      );
      expect(await aliceFile.exists(), isFalse);
      expect(await legacy.exists(), isFalse);
      expect(await bobFile.exists(), isTrue);
    },
    skip: !Platform.isLinux,
  );

  test('image cache accounting and cleanup include both roots', () async {
    for (final name in ['tmp', 'cache']) {
      for (final store in ['libCachedImageData', 'matter-auth-media-old']) {
        final file = File('${root.path}/$name/$store/sticker.png');
        await file.parent.create(recursive: true);
        await file.writeAsBytes([1, 2, 3]);
      }
    }
    final unrelated = File('${root.path}/cache/unrelated.txt');
    await unrelated.writeAsString('keep');
    expect(await imageCacheSizeBytes(), 12);
    await clearImageCacheFiles();
    expect(await imageCacheSizeBytes(), 0);
    expect(await unrelated.exists(), isTrue);
    await managedDefaultImageCache.dispose();
  }, skip: !Platform.isLinux);
}
