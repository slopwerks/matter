<!-- init-deep:synced@675ebfd -->

# Matter · Code Sitemap

## 概述

Matter 是 Flutter + Rust 的 Matrix 客户端，Flutter 负责界面与应用状态，Rust 适配 Matrix SDK，通过 flutter_rust_bridge（FRB）连接。先按任务选择下层索引，再进入具体源码。

## 目录结构

| 位置 | 职责与入口 |
| --- | --- |
| `lib/` | Flutter 启动、页面、状态、功能和主题：[Flutter 索引](lib/INITDEEP.md) |
| `rust/` | Matrix SDK 适配与原生库：[Matrix 索引](rust/src/api/matrix/INITDEEP.md)、[crate 入口](rust/src/lib.rs)、[流式媒体传输](rust/src/api/media_transfer.rs)、[依赖配置](rust/Cargo.toml) |
| `test/` | Dart 与 Web worker 测试，也导航到 Rust/原生测试：[测试索引](test/INITDEEP.md) |
| 平台目录 | Android、iOS、macOS、Linux、Windows、Web 宿主：见下方平台入口 |
| `vendor/flutter/`、`rust/vendor/` | 仓库内的依赖补丁：[Flutter vendor 说明](vendor/flutter/README.md)、[搜索 crate](rust/vendor/matrix-sdk-search/README.md) |
| `docs/` | [UI 公约](docs/ui-conventions.md)、[推送](docs/fcm-push.md)、[推送中文说明](docs/fcm-push.zh-CN.md)、[剪贴板](docs/clipboard.md) |
| `.github/`、`tool/` | [Flutter 检查](.github/workflows/flutter-checks.yml)、[完整测试](.github/workflows/flutter-and-rust-tests.yml)、[Android 发布](.github/workflows/android-release.yml)、[Linux 测试脚本](tool/test_linux_desktop.sh) |
| 根配置 | [Flutter 依赖](pubspec.yaml)、[FRB 配置](flutter_rust_bridge.yaml)、[容器定义](Containerfile)、[开发命令](justfile) |

## 导航指南

| 要做什么 | 先读哪份地图 |
| --- | --- |
| 找启动入口、主导航、登录、设置、主题与公共组件 | [Flutter](lib/INITDEEP.md) |
| 改消息列表、输入框、附件、房间管理或搜索页面 | [Chat](lib/pages/chat/INITDEEP.md) |
| 查账号切换、消息状态、缓存、未读和同步刷新 | [Providers](lib/providers/INITDEEP.md) |
| 查音频、下载、存储、推送、Markdown、HTML 或更新 | [Features](lib/features/INITDEEP.md) |
| 查登录协议、同步、加密、SDK 时间线、消息 API 或搜索索引 | [Rust Matrix](rust/src/api/matrix/INITDEEP.md) |
| 找已有回归用例与验证入口 | [Tests](test/INITDEEP.md) |

### 主要调用关系

下图概括常见调用关系，页面也会直接调用生成的 Rust API；它不是强制的分层约束。

```mermaid
flowchart TD
    Main[lib/main.dart] --> App[lib/app.dart 与页面]
    Main --> Runtime[全局功能监听]
    App --> State[Riverpod providers]
    App --> Features[features 服务与功能 UI]
    App --> Bindings[lib/src/rust 生成绑定]
    State --> Bindings
    Features --> Bindings
    Bindings --> API[rust/src/api]
    API --> Matrix[Matrix 领域模块与 runtime]
    Matrix --> SDK[Matrix SDK 与搜索存储]
    Features --> Native[平台通道与原生宿主]
```

### 平台入口

| 平台 | 入口与系统集成 |
| --- | --- |
| Android | [MainActivity.kt](android/app/src/main/kotlin/moe/aks/matter/MainActivity.kt) 注册桥接；同目录的剪贴板、存储、返回手势、下载、音频、FCM 与安装器模块承担各自功能。[Manifest](android/app/src/main/AndroidManifest.xml) 声明组件；[插件覆盖](android/plugins/README.md)、[Firebase 补丁](android/patches/firebase_messaging/README.md) 记录依赖定制。 |
| iOS | [AppDelegate.swift](ios/Runner/AppDelegate.swift) 注册插件、剪贴板和波形通道；[AudioPlaybackBridge.swift](ios/Runner/AudioPlaybackBridge.swift)、[AudioWaveformDecoder.swift](ios/Runner/AudioWaveformDecoder.swift) 处理音频。 |
| macOS | [MainFlutterWindow.swift](macos/Runner/MainFlutterWindow.swift)、[AppDelegate.swift](macos/Runner/AppDelegate.swift)；工程配置在 [Runner.xcodeproj](macos/Runner.xcodeproj/project.pbxproj)。 |
| Linux | [my_application.cc](linux/runner/my_application.cc) 装配宿主；[托盘](linux/runner/linux_tray.cc)、[输入法](linux/runner/linux_ime_bridge.cc)、[系统字体](linux/runner/system_font.cc)、[窗口状态](linux/runner/window_state.cc) 各自独立。 |
| Windows | [main.cpp](windows/runner/main.cpp)、[flutter_window.cpp](windows/runner/flutter_window.cpp)、[CMakeLists.txt](windows/CMakeLists.txt)。 |
| Web | [index.html](web/index.html)、[推送接口](web/matter-push.js)、[service worker](web/matter-push-sw.js)；完整客户端的 Rust WASM 限制见 [推送说明](docs/fcm-push.md)。 |

## 约定

开发规则统一见 [AGENTS.md](AGENTS.md)。本地图描述模块职责、源码入口和调用关系；首行提交标记供增量核对使用，不表示运行时版本。

## 反模式

- 构建产物、依赖缓存和第三方完整源码不适合作为应用模块入口；依赖补丁从目录表中的维护说明进入。
- 目录名不等于调用边界；页面可能直调 Rust，功能层也可能引用聊天媒体辅助代码。

## 调试路径

1. 按导航指南找到负责该行为的页面、状态或服务。
2. 数据不符时沿 provider/功能服务 → 生成绑定 → Rust 领域实现追踪；系统交互问题转向平台入口。
3. 从测试地图选择直接相关的用例，避免先启动全量构建。

## 常用命令

| 用途 | 命令或说明 |
| --- | --- |
| 获取或升级依赖 | `flutter pub get` / `flutter pub upgrade` |
| Rust API 变动后生成绑定 | `flutter_rust_bridge_codegen generate` |
| Dart 静态分析 | `flutter analyze` |
| 生产构建 | `flutter build apk` / `flutter build ios` / `flutter build web` |
| 调试应用 | `flutter run`；`flutter run -d chrome` 调试 Web，`flutter run -d linux` / `flutter run -d macos` 调试桌面；其他设备标识由 `flutter devices` 查询 |
| 容器开发与 APK 构建 | [justfile](justfile)、[Containerfile](Containerfile) |

Rust 验证范围见 [Verification Scope](AGENTS.md#verification-scope)，测试选项见 [测试索引](test/INITDEEP.md#运行命令)。平台依赖、媒体工具和构建说明见 [README](README.md)。
