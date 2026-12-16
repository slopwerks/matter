import 'package:material_ui/material_ui.dart';

import 'search_page.dart';

class RoomSharedMediaTile extends StatelessWidget {
  const RoomSharedMediaTile({super.key, required this.roomId, this.onTap});

  final String roomId;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.perm_media_outlined),
    title: const Text('聊天资料'),
    subtitle: const Text('图片、视频、音频、文件与链接'),
    trailing: const Icon(Icons.chevron_right),
    onTap:
        onTap ??
        () => ChatSearchPage.open(
          context,
          roomId: roomId,
          sharedMedia: true,
          returnSelection: false,
        ),
  );
}
