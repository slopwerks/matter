import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

final composerDraftStore = ComposerDraftStore();

final composerDraftStoreProvider = Provider<ComposerDraftStore>((ref) {
  // The store is process-wide because account removal touches it outside the
  // provider graph. Containers still flush pending typing on teardown.
  ref.onDispose(() => unawaited(composerDraftStore.flush()));
  return composerDraftStore;
});

class ComposerDraftStore {
  ComposerDraftStore({FlutterSecureStorage? storage})
    : _storage = storage ?? _defaultStorage;

  static const _prefix = 'composer_draft_v1:';
  static final _defaultStorage = defaultTargetPlatform == TargetPlatform.macOS
      ? FlutterSecureStorage(
          mOptions: MacOsOptions(
            accessibility: KeychainAccessibility.first_unlock_this_device,
            usesDataProtectionKeychain: false,
          ),
        )
      : defaultTargetPlatform == TargetPlatform.android
      ? const FlutterSecureStorage(
          aOptions: AndroidOptions(resetOnError: false),
        )
      : const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final _entries = <String, Map<String, dynamic>>{};
  final _pending = <String, int>{};
  final _removedUsers = <String>{};
  final _generations = <String, int>{};
  int _revision = 0;
  Future<void>? _writing;
  Timer? _writeTimer;
  bool _disposed = false;
  int _clearingAll = 0;

  String _userPrefix(String userId) =>
      '$_prefix${Uri.encodeComponent(userId)}:';

  String _key(String userId, String roomId) =>
      '${_userPrefix(userId)}${Uri.encodeComponent(roomId)}';

  Future<void> initialize() async {
    final values = await _storage.readAll();
    _entries.clear();
    for (final entry in values.entries) {
      if (!entry.key.startsWith(_prefix)) continue;
      try {
        final value = jsonDecode(entry.value);
        if (value is Map<String, dynamic>) _entries[entry.key] = value;
      } catch (_) {
        debugPrint('Ignoring malformed persisted composer draft');
      }
    }
  }

  Object? read(String userId, String roomId, String field) =>
      _removedUsers.contains(userId)
      ? null
      : _entries[_key(userId, roomId)]?[field];

  void write(String userId, String roomId, String field, Object? value) {
    if (_disposed ||
        _clearingAll > 0 ||
        _removedUsers.contains(userId) ||
        userId.isEmpty ||
        userId == 'anonymous') {
      return;
    }
    final key = _key(userId, roomId);
    final entry = _entries.putIfAbsent(key, () => {});
    if (value == null || (field == 'text' && value == '')) {
      entry.remove(field);
    } else {
      entry[field] = value;
    }
    if (entry.isEmpty) _entries.remove(key);
    _pending[key] = ++_revision;
    if (value == null || (field == 'text' && value == '')) {
      unawaited(flush());
    } else {
      _writeTimer ??= Timer(const Duration(milliseconds: 300), () {
        _writeTimer = null;
        unawaited(flush());
      });
    }
  }

  Future<void> _drain() async {
    final pending = Map.of(_pending);
    for (final item in pending.entries) {
      if (_pending[item.key] != item.value) continue;
      final entry = _entries[item.key];
      try {
        if (entry == null) {
          await _storage.delete(key: item.key);
        } else {
          await _storage.write(key: item.key, value: jsonEncode(entry));
        }
        if (_pending[item.key] == item.value) _pending.remove(item.key);
      } catch (error) {
        debugPrint('Failed to persist composer draft: ${error.runtimeType}');
      }
    }
  }

  Future<bool> flush() async {
    _writeTimer?.cancel();
    _writeTimer = null;
    while (_writing != null) {
      await _writing;
    }
    while (_pending.isNotEmpty) {
      final before = Map.of(_pending);
      final writing = _writing = _drain();
      try {
        await writing;
      } finally {
        _writing = null;
      }
      if (_pending.isEmpty) break;
      final progressed = before.entries.any(
        (entry) =>
            !_pending.containsKey(entry.key) ||
            _pending[entry.key] != entry.value,
      );
      if (!progressed) return false;
    }
    return true;
  }

  void dispose() {
    _disposed = true;
    unawaited(flush());
  }

  int generation(String userId) => _generations.putIfAbsent(userId, () => 0);

  bool acceptsGeneration(String userId, int generation) =>
      !_removedUsers.contains(userId) && this.generation(userId) == generation;

  void resumeUser(String userId) => _removedUsers.remove(userId);

  void forgetUser(String userId) {
    _generations[userId] = generation(userId) + 1;
    _removedUsers.add(userId);
    final prefix = _userPrefix(userId);
    _entries.removeWhere((key, _) => key.startsWith(prefix));
    _pending.removeWhere((key, _) => key.startsWith(prefix));
  }

  Future<void> clearForUser(String userId) async {
    final prefix = _userPrefix(userId);
    final keys = {
      ..._entries.keys.where((key) => key.startsWith(prefix)),
      ..._pending.keys.where((key) => key.startsWith(prefix)),
    };
    forgetUser(userId);
    await flush();
    keys.addAll(await _storedKeysWithPrefix(prefix));
    await _deleteKeys(keys);
  }

  Future<void> clearAll() async {
    _clearingAll++;
    final keys = {..._entries.keys, ..._pending.keys};
    final users = {..._generations.keys};
    void collectUsers(Iterable<String> keys) {
      for (final key in keys) {
        final encoded = key.substring(_prefix.length).split(':').first;
        try {
          users.add(Uri.decodeComponent(encoded));
        } catch (error) {
          debugPrint('Ignoring malformed composer draft key: $error');
        }
      }
    }

    try {
      collectUsers(keys);
      for (final userId in users) {
        forgetUser(userId);
      }
      _entries.clear();
      _pending.clear();
      await flush();
      final storedKeys = await _storedKeysWithPrefix(_prefix);
      keys.addAll(storedKeys);
      collectUsers(storedKeys);
      for (final userId in users) {
        if (!_removedUsers.contains(userId)) forgetUser(userId);
      }
      await _deleteKeys(keys);
    } finally {
      _clearingAll--;
    }
  }

  Future<Set<String>> _storedKeysWithPrefix(String prefix) async {
    try {
      final values = await _storage.readAll();
      return values.keys.where((key) => key.startsWith(prefix)).toSet();
    } catch (error) {
      debugPrint(
        'Failed to enumerate persisted composer drafts: ${error.runtimeType}',
      );
      return {};
    }
  }

  Future<void> _deleteKeys(Iterable<String> keys) async {
    for (final key in keys) {
      try {
        await _storage.delete(key: key);
      } catch (error) {
        debugPrint(
          'Failed to clear persisted composer draft: ${error.runtimeType}',
        );
      }
    }
  }
}
