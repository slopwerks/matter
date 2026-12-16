<!-- init-deep:synced@675ebfd -->

# Chat · 代码地图

## 概述

会话列表、房间详情、消息时间线、输入面板和附件展示。页面读取 Riverpod 状态，通过生成的 Rust API 执行 Matrix 操作。

## 目录结构

| 位置 | 职责 |
| --- | --- |
| [chat_page.dart](chat_page.dart) | 会话列表、搜索入口、全局音频条 |
| [chat_detail_page.dart](chat_detail_page.dart) | 房间页面、消息列表组装、分页、订阅和滚动生命周期 |
| [composer/](composer/) | 输入宿主、草稿、键盘、发送和工具控制器 |
| [timeline/](timeline/) | 消息分组、气泡、动作、回执和回复预览 |
| [message_input.dart](message_input.dart)、[message_group.dart](message_group.dart) | 对外兼容导出入口；实现已拆入上述目录 |
| [desktop_split_view.dart](desktop_split_view.dart) | 桌面会话分栏 |

## 导航指南

| 任务 | 从哪里看 | 继续追踪 |
| --- | --- | --- |
| 输入框生命周期与面板切换 | [composer_input.dart](composer/composer_input.dart) | [键盘控制器](composer/composer_keyboard_controller.dart)、[工具路由](composer/composer_tools_controller.dart)、[面板](composer_picker_panel.dart) |
| 自动补全、输入状态与贴纸面板 | [自动补全控制器](composer_autocomplete.dart)、[输入状态控制器](composer/composer_typing_controller.dart) | [emoji/贴纸面板](emoji_picker_panel.dart) |
| 草稿、回复、编辑与 Markdown 发送 | [草稿控制器](composer/composer_draft_controller.dart)、[共享发送](composer/composer_send.dart) | [发送控制器](composer/composer_send_controller.dart)、[全屏编辑器](markdown_composer_page.dart) |
| 消息分组和气泡布局 | [分组算法](timeline/timeline_clustering.dart)、[分组组件](timeline/timeline_message_group.dart) | [消息分发](timeline/timeline_message_presenter.dart)、[气泡框](timeline/timeline_bubble_frame.dart)、[文本与元信息布局](timeline/timeline_text_metadata_layout.dart) |
| 菜单、反应、回执、滑动回复 | [消息菜单](timeline/timeline_message_menu.dart)、[动作](timeline/timeline_message_actions.dart) | [反应栏](timeline/timeline_reactions_bar.dart)、[回执](timeline/timeline_read_receipts.dart)、[滑动回复](timeline/timeline_swipe_reply.dart) |
| 本地发送消息重复或动画落点错误 | [本地消息匹配](local_outgoing_matcher.dart)、[发送动画](send_flight.dart) | [状态索引](../../providers/INITDEEP.md) 中的快照合并与本地回显 |
| 附件选择、预处理、发送 | [附件选择器](attachment_picker.dart)、[发送控制器](attachment_send_controller.dart) | [图像准备](attachment_image_preparation.dart)、[附言](attachment_caption_composer.dart)、[剪贴板](composer_clipboard.dart) |
| 图片显示与查看器 | [图片气泡](image_message_bubble.dart)、[图片加载](image_message_loader.dart) | [图片集合](image_message_collection.dart)、[查看器](image_viewer.dart)、[加载策略](image_loading_policy.dart) |
| 音视频、加密媒体和文件 | [媒体准备](media_preparation.dart)、[媒体源](prepared_media_source.dart) | [视频](video_message_bubble.dart)、[音频组件](audio_attachment_player.dart)、[文件](file_message_bubble.dart)、[功能索引](../../features/INITDEEP.md) |
| 富文本与链接 | [message_text.dart](message_text.dart) | [Matrix 链接组件](matrix_link_widgets.dart)、[链接预览](link_preview.dart)、[功能索引](../../features/INITDEEP.md) 中的 Matrix HTML |
| 搜索、聊天资料、历史跳转 | [search_page.dart](search_page.dart)、[聊天资料页面](room_shared_media_page.dart) | [筛选](search_filters_dialog.dart)、[媒体预览](search_media_preview.dart)、[结果刷新](search_results_refresh.dart)、[搜索导航状态](../../providers/search_navigation_provider.dart)、[导航控件](search_navigation_controls.dart) |
| 未读定位与最新消息 | [unread_navigation.dart](unread_navigation.dart) | [最新消息控制](latest_message_control.dart)、[跳转高亮](message_jump_highlight.dart) |
| 房间信息、权限和成员管理 | [room_management_page.dart](room_management_page.dart) | [权限](room_permissions_page.dart)、[封禁成员](room_banned_members_page.dart)、[管理辅助](room_moderation_helpers.dart) |
| Space、目录、置顶和贴纸 | [space_page.dart](space_page.dart)、[room_directory_page.dart](room_directory_page.dart) | [Space 详情](space_detail_page.dart)、[置顶](pinned_messages_page.dart)、[贴纸目录](sticker_catalog.dart)、[贴纸包编辑](sticker_pack_editor.dart) |

## 约定

本目录的修改要求统一见 [消息渲染](../../../AGENTS.md#message-rendering)、[输入与键盘](../../../AGENTS.md#composer-and-keyboard) 和 [消息对账](../../../AGENTS.md#chat-state-and-reconciliation)。外观规则入口见 [Style Guide](../../../AGENTS.md#style-guide)。

## 反模式

- 兼容导出文件无法展示完整实现，输入问题继续进入 `composer/`，气泡问题继续进入 `timeline/`。
- 气泡数据异常可能来自快照合并或本地消息匹配；先核对数据，再检查具体绘制组件。

## 调试路径

1. 会话列表问题从 `ChatPage` 开始；房间内的问题从 `ChatDetailPage` 的账号、订阅、列表组装开始。
2. 发送问题按草稿 → `sendDraftText` → Rust API → 本地回显对账 → 时间线与动画检查。分组算法位于 `timeline_clustering.dart`，房间页面负责列表排序和本地回显协调；快照合并在 `chat_provider.dart`。
3. 展示问题先确认 `ChatMessage` 数据，再检查分组、消息分发和对应气泡；媒体失败继续进入功能层的准备与缓存逻辑。

## 引用

- [Flutter 总索引](../../INITDEEP.md)
- [状态与会话](../../providers/INITDEEP.md)
- [跨页面功能](../../features/INITDEEP.md)
- [Rust Matrix](../../../rust/src/api/matrix/INITDEEP.md)
