import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../providers/navigation_provider.dart';
import '../../providers/search_navigation_provider.dart';
import '../../src/rust/api/matrix.dart' as rust;
import 'chat_detail_page.dart';

Future<bool> openSearchResult(
  BuildContext context,
  WidgetRef ref,
  rust.MessageSearchResult result, {
  bool replace = false,
  bool waitForReturn = false,
  bool waitForLocation = false,
}) async {
  final account = ref.read(activeUserIdProvider);
  final session = ref.read(searchNavigationProvider).session;
  rust.ChatRoom? room;
  try {
    final rooms = await ref.read(chatRoomsProvider.future);
    for (final candidate in rooms) {
      if (candidate.id == result.roomId) {
        room = candidate;
        break;
      }
    }
  } catch (_) {}
  if (!context.mounted ||
      ref.read(activeUserIdProvider) != account ||
      !identical(ref.read(searchNavigationProvider).session, session)) {
    return false;
  }
  final destination =
      room ??
      rust.ChatRoom(
        id: result.roomId,
        name: result.roomName,
        avatarUrl: result.roomAvatarUrl,
        lastMessage: '',
        lastMessageTime: '',
        lastEventId: '',
        unreadCount: 0,
        isMarkedUnread: false,
        roomType: result.isDm ? 'dm' : 'group',
        isEncrypted: false,
        isMuted: false,
        roomState: 'joined',
      );
  final location = waitForLocation
      ? ref
            .read(searchNavigationProvider.notifier)
            .expectLocation(result.roomId, result.eventId)
      : null;
  if (ref
          .read(desktopRoomNavigationProvider)
          .open
          ?.call(destination, messageId: result.eventId) ??
      false) {
    if (location != null) return await location;
    return true;
  }
  final route = MaterialPageRoute<void>(
    builder: (_) => ChatDetailPage(
      roomId: destination.id,
      roomName: destination.name,
      avatarUrl: destination.avatarUrl,
      nameEventId: destination.nameEventId,
      avatarEventId: destination.avatarEventId,
      isDm: destination.roomType == 'dm',
      initialMessageId: result.eventId,
      openedFromSearch: true,
    ),
  );
  if (replace) {
    Navigator.of(context).pushReplacement(route);
  } else {
    final returned = Navigator.of(context).push(route);
    if (waitForReturn) await returned;
  }
  if (location != null) return await location;
  return true;
}
