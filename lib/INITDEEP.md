<!-- init-deep:synced@675ebfd -->

# Flutter · 代码地图

## 概述

Matter 的 Flutter 应用代码。启动层装配 Rust、会话和全局监听；页面、Riverpod 状态、功能服务与共享视觉组件按目录组织。

## 目录结构

| 位置 | 职责与下层索引 |
| --- | --- |
| [main.dart](main.dart) | 初始化、会话发现、错误日志、`ProviderScope` 和应用根组件 |
| [app.dart](app.dart) | `MatterApp`、主导航、房间和设置布局；配合 [Material 布局](app_material_layout.dart) 与 [拟物导航](app_legacy_navigation.dart) 两个 part |
| [pages/](pages/) | 登录、聊天、联系人和设置页面；复杂聊天域见 [聊天索引](pages/chat/INITDEEP.md) |
| [providers/](providers/INITDEEP.md) | 账号与聊天状态、导航和偏好 |
| [features/](features/INITDEEP.md) | 音频、下载、存储、推送、Markdown、HTML、更新和诊断 |
| [widgets/](widgets/) | 共用组件、分栏、路由与过渡动画 |
| [theme/](theme/) | Material 与拟物主题、系统字体与颜色、设计 token |
| [src/rust/](src/rust/) | FRB 自动生成的 Dart API、模型和绑定 |

## 导航指南

| 任务 | 入口 |
| --- | --- |
| 启动和全局监听装配 | `main.dart` 的 `main` 与 `_AppRoot`；登录恢复继续看 [状态索引](providers/INITDEEP.md) |
| 主导航、移动端与桌面分栏 | `app.dart`；[material_adaptive_shell.dart](widgets/material_adaptive_shell.dart)、[material_list_detail.dart](widgets/material_list_detail.dart)、[selected_chat_navigator.dart](widgets/selected_chat_navigator.dart) |
| 登录表单和 homeserver 解析 | [login_page.dart](pages/login/login_page.dart)、[login_form.dart](pages/login/login_form.dart)、[homeserver_resolver.dart](pages/login/homeserver_resolver.dart) |
| 聊天列表、房间、输入和时间线 | [聊天索引](pages/chat/INITDEEP.md) |
| 联系人与资料 | [contacts_page.dart](pages/contacts/contacts_page.dart)、[contact_profile_page.dart](pages/contacts/contact_profile_page.dart) |
| 设置入口与账号切换 | [settings_page.dart](pages/settings/settings_page.dart) 的 `SettingsPage`、`AccountSwitchController`；目录与分组为 [settings_directory.dart](pages/settings/settings_directory.dart)、[settings_sections.dart](pages/settings/settings_sections.dart) |
| 加密、通知与存储设置 | [encryption_page.dart](pages/settings/encryption_page.dart)、[notification_settings_page.dart](pages/settings/notification_settings_page.dart)、[storage_page.dart](pages/settings/storage_page.dart)；底层服务见 [功能索引](features/INITDEEP.md) |
| 字体、配色与基础尺寸 | [app_font_provider.dart](providers/app_font_provider.dart)、[material_theme.dart](theme/material_theme.dart)、[neu_theme.dart](theme/neu_theme.dart)、[tokens.dart](theme/tokens.dart) |
| 返回手势、路由动画与文本菜单 | [predictive_home_back.dart](widgets/predictive_home_back.dart)、[native_snapshot_transitions.dart](widgets/native_snapshot_transitions.dart)、[conversation_routes.dart](widgets/conversation_routes.dart)、[menu_text_selection_area.dart](widgets/menu_text_selection_area.dart) |

## 约定

- `app_material_layout.dart`、`app_legacy_navigation.dart` 和设置目录/分组文件使用 `part`，与所属主库共享上下文。
- 视觉规则入口见 [Style Guide](../AGENTS.md#style-guide)，共享视觉常量从 theme/token 层查找。
- Rust 绑定由 [flutter_rust_bridge.yaml](../flutter_rust_bridge.yaml) 配置生成；主 API 文件为 [matrix.dart](src/rust/api/matrix.dart)，源头见 [Rust Matrix 索引](../rust/src/api/matrix/INITDEEP.md)。修改要求见 [FRB 规则](../AGENTS.md#flutter-rust-bridge-frb)。

## 反模式

- 不要在查找功能时只搜页面目录：播放器、推送和存储等功能同时有自己的服务、provider 和 UI。
- 不要将 `part` 文件当成可独立导入的库。

## 调试路径

1. 应用尚未进入首页：从 `main.dart` 的 Rust 初始化、会话发现和 `_AppRoot` 开始。
2. 页面问题：从导航入口进入页面，再按状态或功能索引追踪数据。
3. 系统集成问题：找到 Dart 通道调用后，按 [根索引](../INITDEEP.md) 进入原生宿主。

## 引用

- [聊天](pages/chat/INITDEEP.md) · [状态](providers/INITDEEP.md) · [功能](features/INITDEEP.md)
- [测试](../test/INITDEEP.md)
