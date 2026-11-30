import 'package:flutter_cache_manager/flutter_cache_manager.dart';

FileSystem imageCacheFileSystem(String key) => MemoryCacheSystem();

Future<void> clearLegacyImageCache(String key) async {}
