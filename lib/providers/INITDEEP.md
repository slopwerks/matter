<!-- init-deep:synced@675ebfd -->

# Providers · 代码地图

## 概述

Riverpod 会话与聊天状态、持久化辅助、导航信号和用户偏好。功能专属 provider 也存在于 `lib/features/`，本目录不是所有状态的唯一归属。

## 目录结构

| 位置 | 职责 |
| --- | --- |
| [auth_provider.dart](auth_provider.dart) | 当前用户、多账号会话、凭据迁移、账号移除与本地清理 |
| [session_credential_store.dart](session_credential_store.dart) | 会话凭据存储 |
| [chat_provider.dart](chat_provider.dart) | 房间、Space、联系人、消息缓存、本地回显、同步事件和搜索 provider |
| [navigation_provider.dart](navigation_provider.dart) | 主导航索引、桌面房间与设置、通知跳转信号 |
| [connection_provider.dart](connection_provider.dart) | Rust 连接状态到 UI 状态的适配 |
| [mutable_state.dart](mutable_state.dart) | 可变状态 notifier 基础类 |

## 导航指南

| 任务 | 入口与关键符号 |
| --- | --- |
| 启动恢复和登录状态 | `auth_provider.dart` 的 `loadAllSessions`、`activeUserIdProvider`、`sessionReadyProvider`；`chat_provider.dart` 的 `applyActiveSessionState`、`bootstrapActiveSessionSync` |
| 房间、Space、联系人列表 | `chat_provider.dart` 的 `allChatRoomsProvider`、`chatRoomsProvider`、`spacesProvider`、`spaceChildrenProvider`、`contactsProvider` |
| 消息缓存与快照合并 | `chat_provider.dart` 的 `messagesProvider`、`messageCacheProvider`、`reconcileMessageSnapshot`；[持久化](message_cache_persistence.dart)、[排序](message_ordering.dart)、[历史游标](message_history_cursor.dart) |
| 本地发送消息 | `chat_provider.dart` 的 `localOutgoingMessagesProvider`、`retryFailedLocalMessage`、`reconcileSentLocalMessage`；配合 [聊天索引](../pages/chat/INITDEEP.md) |
| 实时同步和输入状态 | `chat_provider.dart` 的 `syncStreamProvider`、`typingStreamProvider`；房间页面持有房间订阅 |
| 搜索 | `messageSearchProvider`、`messageSearchHistoryBackfillProvider`；[Rust 搜索实现](../../rust/src/api/matrix/INITDEEP.md) |
| 未读、隐藏与屏蔽 | `chat_provider.dart` 中的未读覆盖和自动已读抑制；[隐藏房间](hidden_rooms_provider.dart)、[屏蔽持久化](ignored_users_persistence.dart) |
| 媒体和贴纸状态 | [认证媒体缓存](authenticated_media_cache.dart)、[图片查看历史](image_view_history.dart)、[禁用贴纸包](disabled_sticker_packs_provider.dart)、[附件草稿](composer_attachment_provider.dart) |
| 外观与交互偏好 | [主题](theme_provider.dart)、[Material 配色](material_color_provider.dart)、[字体](app_font_provider.dart)、[聊天视觉](chat_visual_settings_provider.dart)、[输入键盘](composer_keyboard_settings_provider.dart)、[时间线事件](timeline_event_settings_provider.dart)、[代码块](code_block_settings_provider.dart)、[交互方式](interaction_mode_provider.dart)、[启动页](startup_page_provider.dart) |

## 约定

- 区分已经登录与会话初始化完成：分别查看 `isLoggedInProvider` 和 `sessionReadyProvider`。
- 缓存和异步结果要对应账号与房间；切账号后旧请求不能写入新账号状态。
- 本地消息前缀以代码常量为准：`local_outgoing_pending:`、`local_outgoing_sent:`、`local_outgoing_failed:`。
- 同步事件负责刷新相关状态；修改 provider 生命周期时检查流订阅的释放和重建。

## 反模式

- 不要把房间 ID 当作足够的跨账号缓存身份。
- 远端快照、本地发送回显及缓存是不同数据来源；对账修改要求见 [Chat State and Reconciliation](../../AGENTS.md#chat-state-and-reconciliation)。
- 不要把功能目录里的音频、存储和推送 provider 误认为缺失状态而重新实现。

## 调试路径

1. 确认活动账号、`sessionReadyProvider` 和当前房间。
2. 检查初始加载、缓存归属与 `syncStreamProvider` 收到的事件。
3. 对照 Rust 返回数据和快照合并结果，再检查页面消费状态的位置。
4. 回归入口见 [测试索引](../../test/INITDEEP.md) 中的会话、缓存与聊天状态用例。
