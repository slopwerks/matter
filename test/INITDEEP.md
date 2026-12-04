<!-- init-deep:synced@675ebfd -->

# Tests · 代码地图

## 概述

本目录主要是 Dart 单元与 widget 测试，也包含 Web 推送 worker 的 Node 测试。Rust 和原生平台测试位于各自源码目录。

## 目录结构

| 位置 | 用途 |
| --- | --- |
| 顶层 `*_test.dart` | 按功能命名的状态、服务、解析和 widget 回归测试 |
| [helpers/neu_test_theme.dart](helpers/neu_test_theme.dart) | 拟物主题测试辅助 |
| [support/](support/) | 测试播放器、临时路径和媒体传输替身 |
| [web_push_worker_test.mjs](web_push_worker_test.mjs) | Web Push service worker 测试 |

## 导航指南

| 修改领域 | 代表性测试入口 |
| --- | --- |
| 登录、多账号与凭据 | [auth_provider_test.dart](auth_provider_test.dart)、[login_session_recovery_test.dart](login_session_recovery_test.dart)、[session_credential_store_test.dart](session_credential_store_test.dart)、[account_cache_regression_test.dart](account_cache_regression_test.dart) |
| 聊天状态与消息对账 | [chat_provider_state_test.dart](chat_provider_state_test.dart)、[chat_provider_helpers_test.dart](chat_provider_helpers_test.dart)、[local_outgoing_matcher_test.dart](local_outgoing_matcher_test.dart)、[message_cache_persistence_test.dart](message_cache_persistence_test.dart) |
| 时间线、未读与消息展示 | [timeline_clustering_test.dart](timeline_clustering_test.dart)、[timeline_reactions_test.dart](timeline_reactions_test.dart)、[message_text_test.dart](message_text_test.dart)、[unread_navigation_test.dart](unread_navigation_test.dart) |
| 输入面板、Markdown 与剪贴板 | [keyboard_panel_recovery_test.dart](keyboard_panel_recovery_test.dart)、[markdown_composer_test.dart](markdown_composer_test.dart)、[composer_clipboard_paste_test.dart](composer_clipboard_paste_test.dart)、[composer_ime_content_test.dart](composer_ime_content_test.dart) |
| 媒体、音频与下载 | [prepared_media_source_test.dart](prepared_media_source_test.dart)、[encrypted_media_source_test.dart](encrypted_media_source_test.dart)、[audio_playback_session_test.dart](audio_playback_session_test.dart)、[audio_source_cache_test.dart](audio_source_cache_test.dart)、[download_manager_test.dart](download_manager_test.dart) |
| 存储策略和归属 | [storage_service_test.dart](storage_service_test.dart)、[storage_policy_test.dart](storage_policy_test.dart)、[storage_attribution_test.dart](storage_attribution_test.dart)、[storage_managed_media_test.dart](storage_managed_media_test.dart) |
| 推送配置、注册和动作 | [firebase_client_config_test.dart](firebase_client_config_test.dart)、[push_registration_test.dart](push_registration_test.dart)、[push_notification_actions_test.dart](push_notification_actions_test.dart)、[push_notification_navigation_test.dart](push_notification_navigation_test.dart) |
| HTML、代码块和链接 | [matrix_html_parser_test.dart](matrix_html_parser_test.dart)、[matrix_code_block_test.dart](matrix_code_block_test.dart)、[matrix_link_router_test.dart](matrix_link_router_test.dart) |
| 导航、设置和字体 | [selected_chat_navigator_test.dart](selected_chat_navigator_test.dart)、[settings_account_switch_test.dart](settings_account_switch_test.dart)、[predictive_home_back_test.dart](predictive_home_back_test.dart)、[font_propagation_test.dart](font_propagation_test.dart) |
| Rust Matrix 领域 | [领域测试目录](../rust/src/api/matrix/tests/)、[搜索索引测试](../rust/src/api/matrix/search_index_tests.rs)、[存储测试](../rust/src/api/matrix/storage_tests.rs)、[媒体传输测试](../rust/src/media_transfer_tests.rs) |
| 原生桥接 | [Android Kotlin 测试](../android/app/src/test/kotlin/moe/aks/matter/)、[Linux runner 测试](../linux/runner/test/)、[iOS 测试](../ios/RunnerTests/)、[macOS 测试](../macos/RunnerTests/) |

## 约定

- 测试范围与资源限制统一见 [Verification Scope](../AGENTS.md#verification-scope)，缺陷修复顺序见 [Goal-Driven Execution](../AGENTS.md#goal-driven-execution)。
- Dart 测试基于 `flutter_test`，本目录包含单元、provider 和 widget 用例。
- CI 配置见 [flutter-checks.yml](../.github/workflows/flutter-checks.yml) 和手动触发的 [flutter-and-rust-tests.yml](../.github/workflows/flutter-and-rust-tests.yml)。

## 反模式

文件名只能定位候选测试，覆盖范围需要查看用例的触发条件与断言；平台替身能模拟的行为也取决于具体实现。

## 运行命令

以下命令从仓库根执行；按验证范围选择所需目标。

| 用途 | 命令 |
| --- | --- |
| 全部 Dart 测试 | `flutter test` |
| 单文件 Dart 测试 | `flutter test test/some_test.dart` |
| 按名称筛选 | `flutter test test/some_test.dart --name "test name"` |
| 更新 golden | `flutter test test/some_test.dart --update-goldens` |
| Web worker | `node --test test/web_push_worker_test.mjs` |
| Rust 编译检查 | `nice -n 10 cargo check --manifest-path rust/Cargo.toml -p rust_lib_matter --lib --locked -j 1` |
| Rust 单元测试 | `nice -n 10 cargo test --manifest-path rust/Cargo.toml -p rust_lib_matter --lib <test_filter> --locked -j 1`；追加 `-- --nocapture` 查看测试输出 |
| Rust lint | `nice -n 10 cargo clippy --manifest-path rust/Cargo.toml -p rust_lib_matter --lib --locked -j 1` |

分析与格式化要求见 [Style Guide](../AGENTS.md#style-guide)，发布前检查见 [Version and Release Checklist](../AGENTS.md#version-and-release-checklist)。

## 调试路径

1. 从上表选择同领域的已有用例，查看所需主题、provider 覆盖和平台替身。
2. 缺陷修复先定位最小失败场景，修改后验证同一用例及直接受影响的行为。
3. 区分 Dart、Rust 和原生层问题，进入对应测试目标。
