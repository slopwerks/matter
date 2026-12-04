import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:matter/features/storage/storage_image_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/temp_path_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('index initialization failure does not prevent showing a valid preview', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    // getString throws before index decoding when the stored value has the
    // wrong type. This file has a fresh registry, with no earlier load cached.
    SharedPreferences.setMockInitialValues({'storage_file_index_v1': 123});
    final root = await Directory.systemTemp.createTemp('image-index-failure-');
    installTempPathProvider(root);
    final cache = StorageImageCacheManager(
      Config(
        'index-failure',
        repo: JsonCacheInfoRepository(path: '${root.path}/index.json'),
      ),
    );
    addTearDown(() async {
      await cache.dispose();
      await root.delete(recursive: true);
    });
    const url = 'https://example.org/cached.png';
    await cache.putFile(
      url,
      img.encodePng(img.Image(width: 8, height: 8)),
      fileExtension: 'png',
    );
    final responses = (await cache.getImageFile(url, maxWidth: 4).toList())
        .whereType<FileInfo>()
        .toList();
    expect(responses, hasLength(1));
    expect(img.decodePng(await responses.single.file.readAsBytes())?.width, 4);
  });
}
