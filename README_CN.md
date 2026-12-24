# ADBBar

[English](README.md) | 简体中文

原生 macOS 状态栏 Android 设备管理、拖放安装与屏幕录制工具（基于 **Swift + SwiftUI + AppKit** 构建）。

<!-- 可在此处补充主界面截图或录屏演示 GIF，例如：
![ADBBar 界面预览](docs/screenshot.png)
-->

## 核心功能

- **常驻状态栏**：轻量无 Dock 图标（`LSUIElement`），直连 ADB `host:track-devices` 原生 socket 协议毫秒级感知设备插拔与授权状态变化。
- **拖拽即装（零中断悬浮展开）**：
  - 将 `.apk` 文件拖到状态栏图标（支持多显示器副屏）上悬停，不抢占 Finder 焦点自动展开设备列表；
  - 拖到目标设备卡片松手即可安装；仅 1 台在线设备时直接松手在状态栏图标上立即执行；多台设备支持底部并行批量安装；
  - 拖入非 `.apk` 文件时自动执行 `adb push` 推送到手机 `/sdcard/Download/`（可在设置中自定义）。
- **零依赖 APK 解析与人性化错误修复**：纯 Swift 解析二进制 `AndroidManifest.xml`（无需本机安装 `aapt`），自动翻译签名冲突、版本降级、`testOnly` 测试包、空间不足、系统拦截等 ADB 报错，并提供「卸载旧版并重装」「使用 `-t` 参数重装」「开启 `-d` 降级并重装」「装完自动打开 App」等快捷恢复操作。
- **屏幕录制（Record Screen）**：
  - 支持码率（`4 / 8 / 16 Mbps` 或设备默认）、分辨率缩放（`100% / 75% / 50%` 按 16px 对齐）、时长上限（兼容 Android 14+ 不限时与旧版自动回退）、附加 `--bugreport` 叠加层以及录制期间自动开启并恢复「显示触摸点（Show Taps）」；
  - 停止时向设备发送 `SIGINT` 确保 MP4 索引完整封装，自动拉取到本机并清理手机端临时文件；录屏期间菜单栏显示红色指示灯与实时计时，支持右键一键停止。
- **前台应用快捷治理**：获取前台 Activity 后直接展开「**重启**（强杀冷启）」「**清数据**（3 秒二次点击防误触）」「**提 APK**（兼容 Split APKs 目录导出）」「**详情**（直达系统应用详情页）」「**杀后台**（退桌面模拟系统回收进程）」。
- **内联联调工具箱（4 个 Tab）**：
  - **抓包代理**：自动探测同网段 Mac 局域网 IP（`getifaddrs`）、常用端口预设（`8888/9090/7890/8080`）、`host:port` 智能拆分，生效时卡片顶部常驻橙色防断网徽章支持一键关闭；
  - **路由跳转**：单引号安全转义发起 DeepLink / Scheme（`am start -W` 返回启动耗时）、内联历史路由，并支持原生 `CoreImage` 识别剪贴板二维码图片直接跳转；
  - **文本输入**：支持 ASCII 文本/剪贴板直发手机焦点框，配快捷退格/回车与自动回车开关；
  - **显示调节与纯净截图**：SystemUI Demo Mode 纯净截图（截完自动退出并还原状态栏）、浅色/深色/自动切换、分辨率（`wm size`）与最小宽度（`sw` dp / `wm density`）快捷调节与防忘还原一键重置徽章。
- **亮屏自动解锁与开发者工具箱**：按设备独立配置本地加密解锁密码（`CryptoKit` AES-GCM、`0600` 权限、两段锁屏检测防误输入），`⋯` 菜单支持一键打开开发者选项；同时提供一键截屏保存并复制、一键 USB 转 Wi-Fi 无线调试、手动连接无线设备、自动探测 `scrcpy` 投屏、最近 30 条传输历史、原生开机自启（`SMAppService`）以及偏好设置内手动检查更新（SHA-256 校验 DMG）。

## 运行要求

- **macOS 14.0+**（支持 Apple Silicon 与 Intel 通用二进制）
- 已安装 **`adb`**（例如 `brew install android-platform-tools` 或 Android Studio SDK Platform-Tools）
- 已安装 **`scrcpy`** *（可选，用于屏幕镜像投屏：`brew install scrcpy`）*

## 安装使用

### 1. 下载正式版 DMG

1. 前往 [GitHub Releases](https://github.com/JSDXHS/ADBBar/releases) 按 Mac 芯片架构下载对应安装包：
   - Apple Silicon（M1/M2/M3/M4）：`ADBBar-x.y.z-arm64.dmg`
   - Intel Mac：`ADBBar-x.y.z-x86_64.dmg`
2. 打开 DMG 后将 `ADBBar.app` 拖入「应用程序（`/Applications`）」。

> [!IMPORTANT]
> **首次打开说明（macOS Gatekeeper 放行）**  
> 当前安装包使用 `ad-hoc` 签名（未经 Apple Developer 公证），首次直接打开时系统可能会提示「已损坏，无法打开」或「无法验证开发者」。拖入 `/Applications` 后在终端执行以下命令解除隔离属性即可：
> ```bash
> xattr -cr /Applications/ADBBar.app
> ```
> 之后即可正常打开（也可在「系统设置 → 隐私与安全性」中点击「仍要打开」）。

### 2. 从源码构建与打包

```bash
git clone https://github.com/JSDXHS/ADBBar.git
cd ADBBar

# 运行单元测试
swift test

# 直接通过 SwiftPM 启动调试
swift run ADBBar

# 分架构打包 DMG（arm64 / x86_64）、通用架构 DMG，或直接安装到 /Applications 并运行
chmod +x scripts/build_app.sh
./scripts/build_app.sh --arch arm64 --dmg
./scripts/build_app.sh --arch x86_64 --dmg
./scripts/build_app.sh --universal --dmg
./scripts/build_app.sh --install --run
```

## 变更记录

版本更新详情请查看 [CHANGELOG.md](CHANGELOG.md)。

## 开源协议

基于 [MIT License](LICENSE) 开源。Copyright © 2026 [JSDXHS](https://github.com/JSDXHS)。
