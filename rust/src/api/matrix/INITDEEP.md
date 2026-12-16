<!-- init-deep:synced@675ebfd -->

# Rust Matrix · 代码地图

## 概述

Matrix SDK 的应用适配层，负责账号、同步、房间、消息、加密和搜索。`mod.rs` 是 FRB 的公共签名命名空间，领域实现主要保留在私有模块内。

## 目录结构

| 位置 | 职责 |
| --- | --- |
| [mod.rs](mod.rs) | 领域模块装配、公共子模块和 FFI 声明宏展开 |
| [ffi_models.rs](ffi_models.rs) 与 `ffi_*.rs` | 供 Dart 使用的数据模型与 API 声明 |
| [runtime.rs](runtime.rs) | 账号客户端、活动用户、同步任务、生命周期锁、队列与订阅等共享状态 |
| `auth_*`、`session_*`、`sync_*`、`room_*`、`message_*`、`media_*`、`search_*` | 按领域组织的实现；任务入口见下表 |
| [sdk_timeline.rs](sdk_timeline.rs) 与 `sdk_*.rs` | SDK 时间线适配、快照和事件转换 |
| [tests/](tests/) | 由 `mod.rs` 挂载的领域测试；部分测试位于相邻的 `*_tests.rs` |

## 导航指南

| 任务 | API 声明 | 主要实现 |
| --- | --- | --- |
| 登录、注册、恢复与移除账号 | [ffi_auth.rs](ffi_auth.rs)、[ffi_lifecycle.rs](ffi_lifecycle.rs) | [登录](auth_login.rs)、[注册](auth_registration.rs)、[恢复](session_restore.rs)、[重新登录](session_relogin.rs)、[最终登录处理](finalize_login.rs)、[移除](account_removal.rs)、[账号存储](account_store.rs) |
| 连接、同步与实时事件 | [ffi_sync_crypto.rs](ffi_sync_crypto.rs) | [传统同步](sync_traditional.rs)、[Sliding Sync](sync_sliding.rs)、[生命周期](sync_lifecycle.rs)、[同步事件](sync_events.rs)、[事件处理器](event_handlers.rs)、[连接](connection.rs) |
| 加密恢复与设备验证 | [ffi_sync_crypto.rs](ffi_sync_crypto.rs) | [恢复](encryption_recovery.rs)、[验证](device_verification.rs)、[加密事件](encryption_events.rs) |
| 消息加载、历史与 SDK 转换 | [ffi_media.rs](ffi_media.rs)、[ffi_search.rs](ffi_search.rs) | [历史 API](history_api.rs)、[历史状态](history.rs)、[SDK 时间线](sdk_timeline.rs)、[消息转换](sdk_message.rs)、[快照](sdk_snapshot.rs)、[历史适配](sdk_history.rs) |
| 文本发送、编辑、回复和转发 | [ffi_media.rs](ffi_media.rs)、[ffi_room_state.rs](ffi_room_state.rs) | [发送](message_send.rs)、[动作](message_actions.rs)、[转发](message_forward.rs)、[内容转换](message_content.rs) |
| 媒体上传、下载和发送 | [ffi_media.rs](ffi_media.rs) | [上传](media_upload.rs)、[下载](media_download.rs)、[发送](media_send.rs)；流式文件传输另见 [media_transfer.rs](../media_transfer.rs) |
| 房间列表、加入退出、管理与 Space | [ffi_media.rs](ffi_media.rs)、[ffi_room_operations.rs](ffi_room_operations.rs)、[ffi_room_state.rs](ffi_room_state.rs) | [列表](room_list.rs)、[预览](room_preview.rs)、[成员关系](room_membership.rs)、[管理](room_moderation.rs)、[敲门请求](room_knocks.rs)、[Space](spaces.rs)、[权限继承](space_inheritance.rs) |
| 已读、输入状态、订阅与置顶 | [ffi_room_operations.rs](ffi_room_operations.rs)、[ffi_sync_crypto.rs](ffi_sync_crypto.rs)、[ffi_room_state.rs](ffi_room_state.rs) | [已读](room_reads.rs)、[本地未读覆盖](read_overrides.rs)、[输入状态](typing.rs)、[订阅](subscriptions.rs)、[置顶](room_pins.rs)、[未读计算](unread.rs) |
| 消息搜索与历史回填 | [ffi_search.rs](ffi_search.rs) | [执行](search_execution.rs)、[查询与代次](search_query.rs)、[缓存回填](search_cached_backfill.rs)、[历史回填](search_history.rs)、[结果分页](search_results.rs)、[内容补全](search_hydration.rs) |
| 贴纸、投票、位置与联系人 | [ffi_media.rs](ffi_media.rs)、[ffi_room_state.rs](ffi_room_state.rs) | [贴纸](stickers.rs)、[贴纸包](sticker_packs.rs)、[投票](polls.rs)、[位置](location.rs)、[联系人](contacts.rs)、[屏蔽](ignored_users.rs) |
| 推送、通知、存储和日志 | [push.rs](push.rs)、[notifications.rs](notifications.rs)、[desktop_notifications.rs](desktop_notifications.rs)、[storage.rs](storage.rs) | [房间通知](room_notifications.rs)、[日志](logging.rs)；公共子模块会形成各自的生成绑定 |
| 异步竞态、超时、账号错用 | [runtime.rs](runtime.rs) | [客户端租约](client_lease.rs)、[有界修改队列](mutation.rs)、[运行时清理](runtime_cleanup.rs)、[远端登出重试](remote_logout.rs) |

## 约定

- 公共签名位于 `crate::api::matrix`，`ffi_*.rs` 声明宏在 `mod.rs` 展开；`runtime.rs` 是共享状态的持有者。
- FRB v2 API 的 `#[frb]` 标注和声明位于源码中，生成配置见 [flutter_rust_bridge.yaml](../../../../flutter_rust_bridge.yaml)。命名空间、生成物、生命周期和异步行为的修改要求统一见 [FRB 规则](../../../../AGENTS.md#flutter-rust-bridge-frb)。
- 搜索事件转换使用 [matrix-sdk 补丁](../../../vendor/matrix-sdk/MATTER-PATCHES.md)，索引存储使用 [matrix-sdk-search](../../../vendor/matrix-sdk-search/README.md)；补丁配置在 [Cargo.toml](../../../Cargo.toml)。原消息时间与迁移规则见 [搜索约定](../../../../docs/ui-conventions.md)。

## 反模式

- `ffi_*.rs` 文件名不能代替 API 定位，例如消息发送在 `ffi_media.rs`，编辑和回复在 `ffi_room_state.rs`。
- 本地 UI 消息错误也可能发生在 FFI 模型转换或 Dart 状态合并，排查时同时核对这些位置。

## 调试路径

1. 从 Dart 调用对应的 `ffi_*.rs` 声明，追到领域实现。
2. 检查客户端租约、账号身份、同步代次和修改队列，再检查网络与 SDK 行为。
3. 时间线数据问题继续进入 `sdk_*.rs`；搜索问题区分本地缓存索引、历史回填和结果补全。
4. 公共 HTTP 配置与请求诊断分别在 [http_client.rs](../../http_client.rs)、[network_diagnostics.rs](../../network_diagnostics.rs)。相关回归入口见 [测试索引](../../../../test/INITDEEP.md)。
