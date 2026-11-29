import 'dart:convert';

import '../features/cache/image_cache_file_system.dart';
import '../features/storage/managed_media.dart';
import '../features/storage/storage_identity.dart';
import '../features/storage/storage_image_cache.dart';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';

const _cachePrefix = 'matter-auth-media';
final _cacheManagers = <String, CacheManager>{};

bool isMatrixAuthenticatedMediaUrl(String url) {
  final uri = Uri.tryParse(url);
  return uri != null && uri.path.startsWith('/_matrix/client/');
}

bool isCurrentHomeserverMatrixMediaUrl(String url, String? homeserver) {
  final mediaUri = Uri.tryParse(url);
  final homeserverUri = homeserver == null
      ? null
      : Uri.tryParse(homeserver.trim());
  if (mediaUri == null || homeserverUri == null) return false;
  if (!mediaUri.isScheme('http') && !mediaUri.isScheme('https')) return false;
  return isMatrixAuthenticatedMediaUrl(url) &&
      mediaUri.scheme == homeserverUri.scheme &&
      mediaUri.host == homeserverUri.host &&
      mediaUri.port == homeserverUri.port;
}

String? authenticatedMediaCacheKey({
  required String url,
  required String? userId,
  required String? homeserver,
}) {
  final uri = Uri.tryParse(url);
  if (uri == null || !isMatrixAuthenticatedMediaUrl(url)) return null;
  final scope = _scopeId(
    userId: userId,
    homeserver: _homeserverScope(uri, homeserver),
  );
  return '$_cachePrefix:$scope:${_cacheToken(url)}';
}

BaseCacheManager? authenticatedMediaCacheManager({
  required String url,
  required String? userId,
  required String? homeserver,
}) {
  final uri = Uri.tryParse(url);
  if (uri == null || !isMatrixAuthenticatedMediaUrl(url)) return null;
  final scope = _scopeId(
    userId: userId,
    homeserver: _homeserverScope(uri, homeserver),
  );
  return _cacheManagers.putIfAbsent(scope, () => _newCacheManager(scope));
}

Future<void> clearAuthenticatedMediaCacheForSession({
  required String userId,
  required String homeserver,
}) async {
  final scope = _scopeId(userId: userId, homeserver: homeserver);
  final manager = _cacheManagers.remove(scope) ?? _newCacheManager(scope);
  await manager.emptyCache();
  await manager.dispose();
  await clearLegacyImageCache('$_cachePrefix-$scope');
  await clearManagedMediaAccount(storageAccountKey(userId, homeserver));
}

/// Whether [dirName] (a basename under an image cache root) belongs to an
/// authenticated media cache store.
bool isAuthenticatedMediaCacheDirName(String dirName) =>
    dirName.startsWith('$_cachePrefix-');

/// Empty and dispose every authenticated media cache manager created this
/// session. On-disk stores not touched this session are removed separately
/// by the platform image cache control.
Future<void> resetAuthenticatedMediaCacheManagers() async {
  final managers = _cacheManagers.values.toList();
  _cacheManagers.clear();
  for (final manager in managers) {
    await manager.emptyCache();
    await manager.dispose();
  }
}

CacheManager _newCacheManager(String scope) {
  return _AuthenticatedMediaCacheManager(
    Config(
      '$_cachePrefix-$scope',
      fileSystem: imageCacheFileSystem('$_cachePrefix-$scope'),
      stalePeriod: const Duration(days: 30),
      maxNrOfCacheObjects: 500,
    ),
  );
}

class _AuthenticatedMediaCacheManager extends StorageImageCacheManager {
  _AuthenticatedMediaCacheManager(super.config);

  @override
  Future<void> emptyCache() async {
    // IOFileSystem starts creating its directory in the constructor, but
    // CacheManager.emptyCache/dispose only wait for the metadata repository.
    // Resolving a file handle waits for that initialization without writing a
    // file, so no directory work can outlive session cleanup.
    await config.fileSystem.createFile('.cleanup');
    await super.emptyCache();
  }
}

String _homeserverScope(Uri uri, String? homeserver) {
  final trimmed = homeserver?.trim();
  if (trimmed != null && trimmed.isNotEmpty) return trimmed;
  final port = uri.hasPort ? ':${uri.port}' : '';
  return '${uri.scheme}://${uri.host}$port';
}

String _scopeId({required String? userId, required String homeserver}) {
  return _cacheToken('${userId ?? 'anonymous'}|$homeserver');
}

String _cacheToken(String input) {
  return base64Url.encode(utf8.encode(input)).replaceAll('=', '');
}
