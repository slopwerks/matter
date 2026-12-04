import 'package:flutter/foundation.dart';

import 'chat_provider.dart';
import 'composer_draft_store.dart';
import 'mutable_state.dart';

MutableState<T> captureComposerState<T>(MutableState<T> state) =>
    state is PersistentComposerState<T> ? state.capture() : state;

class _ComposerStateHandle<T> extends MutableState<T> {
  _ComposerStateHandle(this.owner, this.store, this.generation)
    : _lastValue = owner.value,
      super(owner.value);

  final PersistentComposerState<T> owner;
  final ComposerDraftStore store;
  final int generation;
  T _lastValue;

  @override
  bool get mounted =>
      owner.mounted && store.acceptsGeneration(owner.key.userId, generation);

  @override
  T get value => mounted ? owner.value : _lastValue;

  @override
  set value(T value) {
    if (!mounted) return;
    _lastValue = value;
    owner.value = value;
  }
}

class PersistentComposerState<T> extends AccountScopedMutableState<T> {
  PersistentComposerState(
    T initialValue,
    this.key,
    this.field, {
    required this.decode,
    required this.encode,
  }) : super(initialValue, key.userId);

  final RoomAccountKey key;
  final String field;
  final T Function(Object?) decode;
  final Object? Function(T) encode;

  MutableState<T> capture() {
    final store = ref.read(composerDraftStoreProvider);
    return _ComposerStateHandle(this, store, store.generation(key.userId));
  }

  @override
  T build() {
    final initial = super.build();
    ref.read(composerDraftStoreProvider).generation(key.userId);
    final stored = ref
        .read(composerDraftStoreProvider)
        .read(key.userId, key.roomId, field);
    if (stored == null) return initial;
    try {
      return decode(stored);
    } catch (_) {
      debugPrint('Ignoring invalid composer draft field: $field');
      return initial;
    }
  }

  @override
  set value(T value) {
    if (!ref.mounted) return;
    if (value == state) return;
    state = value;
    ref
        .read(composerDraftStoreProvider)
        .write(key.userId, key.roomId, field, encode(value));
  }
}
