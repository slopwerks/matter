import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../pages/chat/message_text.dart';
import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../src/rust/api/matrix.dart' as rust;
import 'matrix_html_node.dart';
import 'matrix_html_parser.dart';
import 'matrix_link_router.dart';

typedef MatrixRoomPreviewLoader = Future<rust.DirectoryRoom> Function({
  required String accountUserId,
  required String address,
});

typedef MatrixRoomEnterExecutor = Future<void> Function({
  required String accountUserId,
  required String roomId,
  required List<String> via,
  required bool knock,
});

final matrixRoomPreviewLoaderProvider = Provider<MatrixRoomPreviewLoader>(
  (_) => rust.previewRoomAddress,
);

final matrixRoomEnterProvider = Provider<MatrixRoomEnterExecutor>(
  (_) => rust.enterDirectoryRoom,
);

class StandaloneMatrixLink {
  final MatrixLinkTarget target;
  final String? label;

  const StandaloneMatrixLink({required this.target, this.label});
}

/// Returns the single [MatrixLinkTarget] when a message consists solely of a
/// Matrix link (`matrix.to` or `matrix:`), so the bubble can render a card
/// instead of a plain text link + generic web embed.
///
/// Bare user links (`https://matrix.to/#/@alice:hs`) render as cards, whereas
/// formatted `@Alice` mentions whose anchor text differs from the URL stay inline
/// mention pills.
StandaloneMatrixLink? extractStandaloneMatrixLink({
  required String content,
  String? formattedBody,
}) {
  if (formattedBody != null && formattedBody.trim().isNotEmpty) {
    final fromHtml = _extractStandaloneFromHtml(formattedBody);
    if (fromHtml != null) return fromHtml;
    return null;
  }

  final trimmed = content.trim();
  if (trimmed.isEmpty) return null;
  final matches = detectMessageUrls(trimmed);
  if (matches.length != 1) return null;
  final match = matches.single;
  if (match.start != 0 || match.end != trimmed.length) return null;

  final target = parseMatrixLink(match.uri);
  if (target == null) return null;
  return StandaloneMatrixLink(target: target);
}

StandaloneMatrixLink? _extractStandaloneFromHtml(String formattedBody) {
  final nodes = const MatrixHtmlParser().parse(formattedBody);
  var current = _stripWhitespaceNodes(nodes);
  if (current.length == 1 &&
      current.single is MatrixElementNode &&
      (current.single as MatrixElementNode).tag == 'p') {
    current = _stripWhitespaceNodes(
      (current.single as MatrixElementNode).children,
    );
  }
  if (current.length != 1) return null;
  final node = current.single;
  if (node is MatrixTextNode) {
    final trimmed = node.text.trim();
    if (trimmed.isEmpty) return null;
    final matches = detectMessageUrls(trimmed);
    if (matches.length != 1) return null;
    final match = matches.single;
    if (match.start != 0 || match.end != trimmed.length) return null;
    final target = parseMatrixLink(match.uri);
    if (target == null) return null;
    return StandaloneMatrixLink(target: target);
  }
  if (node is! MatrixElementNode || node.tag != 'a') return null;

  final href = node.attributes['href'];
  if (href == null || href.isEmpty) return null;
  final uri = Uri.tryParse(href);
  if (uri == null) return null;
  final target = parseMatrixLink(uri);
  if (target == null) return null;

  final anchorText = node.textContent.trim();
  if (target is MatrixUserLinkTarget && anchorText != href.trim()) {
    return null;
  }
  return StandaloneMatrixLink(
    target: target,
    label: anchorText.isEmpty ? null : anchorText,
  );
}

List<MatrixHtmlNode> _stripWhitespaceNodes(List<MatrixHtmlNode> nodes) => nodes
    .where((node) => node is! MatrixTextNode || node.text.trim().isNotEmpty)
    .toList();

class MatrixLinkPreviewState {
  final MatrixLinkTarget target;
  final rust.DirectoryRoom? room;
  final rust.ChatRoom? localRoom;
  final bool loading;
  final String? error;

  const MatrixLinkPreviewState({
    required this.target,
    this.room,
    this.localRoom,
    this.loading = false,
    this.error,
  });

  String? get roomId => room?.id ?? localRoom?.id;
  bool get isSpace => room?.isSpace ?? localRoom?.roomType == 'space';
  String get membershipState => localRoom?.roomState ?? room?.state ?? 'left';
  bool get isJoined => membershipState == 'joined';

  String get title {
    final target = this.target;
    if (target is MatrixUserLinkTarget) return target.userId;
    final roomName = room?.name?.trim();
    if (roomName != null && roomName.isNotEmpty) return roomName;
    final localName = localRoom?.name.trim();
    if (localName != null && localName.isNotEmpty) return localName;
    final alias = room?.alias?.trim();
    if (alias != null && alias.isNotEmpty) return alias;
    return target.fallbackLabel;
  }

  String? get avatarUrl => room?.avatarUrl ?? localRoom?.avatarUrl;
  String? get topic => room?.topic;
  String? get alias => room?.alias;
  String? get joinRule => room?.joinRule;
  List<String> get via => room?.via ?? target.via;
}

class MatrixLinkPreviewRepository {
  static final Map<String, Future<rust.DirectoryRoom>> _cache = {};

  const MatrixLinkPreviewRepository._();

  static String _cacheKey(String accountUserId, MatrixLinkTarget target) {
    final identifier = switch (target) {
      MatrixUserLinkTarget(:final userId) => userId,
      MatrixRoomLinkTarget(:final roomIdOrAlias) => roomIdOrAlias,
      MatrixEventLinkTarget(:final roomIdOrAlias) => roomIdOrAlias,
    };
    return '$accountUserId|$identifier|${target.via.join(",")}';
  }

  static Future<rust.DirectoryRoom> fetchRoomPreview({
    required String accountUserId,
    required MatrixLinkTarget target,
    required MatrixRoomPreviewLoader loader,
  }) {
    final key = _cacheKey(accountUserId, target);
    final existing = _cache[key];
    if (existing != null) return existing;

    final future =
        loader(
          accountUserId: accountUserId,
          address: target.uri.toString(),
        ).catchError((Object error, StackTrace stackTrace) {
          _cache.remove(key);
          Error.throwWithStackTrace(error, stackTrace);
        });
    _cache[key] = future;
    return future;
  }

  static void invalidateRoom(String accountUserId, String roomIdOrAlias) {
    _cache.removeWhere(
      (key, _) =>
          key.startsWith('$accountUserId|') &&
          (key.contains('|$roomIdOrAlias|') ||
              key.startsWith('$accountUserId|$roomIdOrAlias|')),
    );
  }

  static void clearCache() => _cache.clear();
}

final matrixRoomPreviewProvider = FutureProvider.autoDispose
    .family<rust.DirectoryRoom?, MatrixLinkTarget>((ref, target) async {
      if (target is MatrixUserLinkTarget) return null;
      final accountUserId = ref.watch(activeUserIdProvider);
      if (accountUserId == null || accountUserId.isEmpty) return null;

      final roomIdOrAlias = switch (target) {
        MatrixRoomLinkTarget(:final roomIdOrAlias) => roomIdOrAlias,
        MatrixEventLinkTarget(:final roomIdOrAlias) => roomIdOrAlias,
        MatrixUserLinkTarget() => '',
      };

      final localRooms =
          ref.watch(allChatRoomsProvider).asData?.value ??
          const <rust.ChatRoom>[];
      final localSpaces =
          ref.watch(spacesProvider).asData?.value ?? const <rust.Space>[];

      rust.ChatRoom? matchedRoom;
      for (final room in localRooms) {
        if (room.id == roomIdOrAlias) {
          matchedRoom = room;
          break;
        }
      }
      rust.Space? matchedSpace;
      if (matchedRoom == null) {
        for (final space in localSpaces) {
          if (space.id == roomIdOrAlias) {
            matchedSpace = space;
            break;
          }
        }
      }

      if (matchedRoom != null && matchedRoom.roomState == 'joined') {
        return rust.DirectoryRoom(
          id: matchedRoom.id,
          name: matchedRoom.name,
          avatarUrl: matchedRoom.avatarUrl,
          isSpace: matchedRoom.roomType == 'space',
          state: matchedRoom.roomState,
          via: target.via,
        );
      }
      if (matchedSpace != null) {
        return rust.DirectoryRoom(
          id: matchedSpace.id,
          name: matchedSpace.name,
          avatarUrl: matchedSpace.avatarUrl,
          isSpace: true,
          state: 'joined',
          via: target.via,
        );
      }

      final loader = ref.watch(matrixRoomPreviewLoaderProvider);
      final remote = await MatrixLinkPreviewRepository.fetchRoomPreview(
        accountUserId: accountUserId,
        target: target,
        loader: loader,
      );

      // Reconcile alias lookups against the live local room list so membership
      // state stays accurate even when sync joined the room after caching.
      for (final room in localRooms) {
        if (room.id == remote.id) {
          return rust.DirectoryRoom(
            id: remote.id,
            name: remote.name ?? room.name,
            alias: remote.alias,
            topic: remote.topic,
            avatarUrl: remote.avatarUrl ?? room.avatarUrl,
            isSpace: remote.isSpace || room.roomType == 'space',
            state: room.roomState,
            joinRule: remote.joinRule,
            via: remote.via,
          );
        }
      }
      return remote;
    });
