import 'dart:io' as io;

import 'package:file/file.dart' show Directory, File;
import 'package:file/local.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

FileSystem imageCacheFileSystem(String key) =>
    io.Platform.isLinux ? _LinuxImageCacheFileSystem(key) : IOFileSystem(key);

Future<void> clearLegacyImageCache(String key) async {
  if (!io.Platform.isLinux) return;
  final temporary = await getTemporaryDirectory();
  final directory = io.Directory(path.join(temporary.path, key));
  if (await directory.exists()) await directory.delete(recursive: true);
}

class _LinuxImageCacheFileSystem implements FileSystem {
  _LinuxImageCacheFileSystem(String key) : _directory = _createDirectory(key);

  final Future<Directory> _directory;

  static Future<Directory> _createDirectory(String key) async {
    final root = await getApplicationCacheDirectory();
    final directory = const LocalFileSystem().directory(
      path.join(root.path, key),
    );
    await directory.create(recursive: true);
    return directory;
  }

  @override
  Future<File> createFile(String name) async {
    final directory = await _directory;
    if (!await directory.exists()) await directory.create(recursive: true);
    return directory.childFile(name);
  }
}
