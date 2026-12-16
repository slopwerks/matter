<!-- init-deep:synced@675ebfd -->

# Features · 代码地图

## 概述

跨页面的功能模块，包括音频、下载、存储、推送、富文本、更新与诊断。这里同时包含服务、状态和功能 UI；部分实现会调用聊天目录的媒体辅助代码。

## 目录结构

| 目录 | 主要职责 |
| --- | --- |
| [audio/](audio/) | 播放会话、音源缓存、波形、系统媒体控制和播放器 UI |
| [downloads/](downloads/) | 下载任务、传输适配与下载通知 |
| [storage/](storage/) | 存储统计、文件登记、媒体归属、缓存和清理策略 |
| [push/](push/) | Android FCM、Android 本机同步、浏览器 Web Push、桌面通知、注册和通知动作 |
| [markdown/](markdown/) | Markdown 编辑、格式工具栏、源码保留和保护区间 |
| [matrix_html/](matrix_html/) | Matrix HTML 解析与渲染、代码块、Matrix 链接路由 |
| [cache/](cache/) | 图片缓存文件系统、缓存控制和解码恢复 |
| [app_update/](app_update/) | 更新查询、提示和 APK 安装 |
| [auth/](auth/)、[desktop/](desktop/)、[fonts/](fonts/) | 会话过期监听、Linux 托盘监听与系统字体目录 |
| [diagnostics/](diagnostics/) | 媒体诊断与诊断包导出 |

## 导航指南

| 任务 | 从哪里看 | 相关位置 |
| --- | --- | --- |
| 音频队列、切歌与播放生命周期 | [audio_playback_provider.dart](audio/audio_playback_provider.dart)、[AudioPlaybackSession](audio/audio_playback_session.dart) | [系统控制](audio/audio_system_controls.dart)、[播放器面板](audio/audio_player_panel.dart) |
| 音源缓存与边下载边播 | [audio_source_cache.dart](audio/audio_source_cache.dart) | [原生缓存](audio/audio_source_cache_io.dart)、[回环服务](audio/audio_spool_server_io.dart)、[Web 缓存](audio/audio_source_cache_web.dart) |
| 波形提取 | [audio_waveform_loader.dart](audio/audio_waveform_loader.dart) | [IO 实现](audio/audio_waveform_loader_io.dart)、[Web 实现](audio/audio_waveform_loader_web.dart) |
| 文件下载、进度与取消 | [FileDownloadManager](downloads/download_manager.dart) | [传输适配](downloads/download_transfer.dart)、[通知](downloads/download_notification.dart)、[Rust 流式传输](../../rust/src/api/media_transfer.rs) |
| 存储统计和清理 | [storage_providers.dart](storage/storage_providers.dart)、[storage_service.dart](storage/storage_service.dart) | [IO 服务](storage/storage_service_io.dart)、[登记表](storage/storage_registry.dart)、[策略](storage/storage_policy.dart)、[设置 UI](../pages/settings/storage_page.dart) |
| 缓存文件归属与自动下载 | [storage_attribution.dart](storage/storage_attribution.dart)、[managed_media.dart](storage/managed_media.dart) | [自动附件缓存](storage/automatic_attachment_cache.dart)、[下载策略](storage/storage_download_policy.dart)、[图片缓存](storage/storage_image_cache.dart) |
| 推送初始化和注册 | [push_runtime.dart](push/push_runtime.dart)、[push_providers.dart](push/push_providers.dart) | [注册管理](push/push_registration_manager.dart)、[FCM](push/fcm_push_runtime.dart)、[本机同步服务](push/local_sync_service.dart)、[Web Push](push/web_push_runtime_web.dart) |
| 通知点击、回复、已读和桌面通知 | [push_notification_listener.dart](push/push_notification_listener.dart)、[push_notification_actions.dart](push/push_notification_actions.dart) | [回复](push/push_reply.dart)、[已读状态](push/push_read_state.dart)、[桌面运行时](push/desktop_notification_runtime.dart)、[桌面监听](push/desktop_notification_listener.dart)、[本机同步运行时](push/local_sync_runtime.dart)、[本机同步监听](push/local_sync_listener.dart) |
| Markdown 输入和源码 | [markdown_composer.dart](markdown/markdown_composer.dart)、[markdown_text_editing_controller.dart](markdown/markdown_text_editing_controller.dart) | [源码存储](markdown/markdown_source_store.dart)、[格式工具栏](markdown/markdown_format_toolbar.dart) |
| 消息 HTML、代码块与链接 | [matrix_html_parser.dart](matrix_html/matrix_html_parser.dart)、[matrix_html_renderer.dart](matrix_html/matrix_html_renderer.dart) | [代码块](matrix_html/matrix_code_block.dart)、[链接路由](matrix_html/matrix_link_router.dart) |
| 更新和故障导出 | [app_update_service.dart](app_update/app_update_service.dart)、[diagnostic_exporter.dart](diagnostics/diagnostic_exporter.dart) | [APK 安装适配](app_update/apk_installer.dart)、[媒体诊断](diagnostics/media_diagnostics.dart) |

## 约定

- 从条件导出的门面文件进入 IO、Web 或 stub 实现；不要把某个平台实现当作所有平台的行为。
- 音频媒体控制通过平台通道连接 Android/iOS；波形原生解码器和桌面工具依赖见 [根索引](../../INITDEEP.md) 与 [README](../../README.md)。
- 存储、推送注册、头像与音源缓存涉及账号身份，排查切账号问题时一起检查生命周期。
- FCM、浏览器 Web Push 与 Android 本机同步使用不同配置；配置说明见 [推送文档](../../docs/fcm-push.md)。

## 反模式

- 不要在平台通用文件里无条件引入 `dart:io`。
- 不要在文件仍被播放或提取波形时直接清理它；先检查使用方持有的资源。
- 不要绕过已有的注册、下载和存储服务，在页面中另建独立状态。

## 调试路径

1. 确定问题属于功能状态、平台适配还是页面展示。
2. 从表中的 provider 或服务入口查到实际平台实现，再追踪 Rust API 或原生通道。
3. 媒体问题同时检查媒体准备、账号归属、缓存状态与诊断记录；推送问题按配置 → 注册 → 收到载荷 → 动作与导航检查。

## 引用

- [Flutter 总索引](../INITDEEP.md)
- [聊天页面](../pages/chat/INITDEEP.md)
- [测试入口](../../test/INITDEEP.md)
