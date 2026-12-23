# 更新日志（Changelog）

[English](CHANGELOG.md) | 简体中文

记录 **ADBBar** 的所有重要变更。

## [1.1.1] - 2026-12-23

### 新增
- **无线设备 IP 历史记录**（感谢 @lixiangyi）：自动记住最近成功连接的无线地址（最多 10 条、去重、最新在前，旧配置向后兼容），在输入框内侧提供展开/收起按钮，支持点击回填、复制 IP、单条移除（`×`）、清空及平滑展开/收起动画。
- **`scrcpy` 无窗口录屏降级**：当设备内置 `screenrecord` 不可用或崩溃时，自动降级使用本机 `scrcpy --no-window --record`（含版本检测及 `scrcpy` 4.0 `--time-limit` 崩溃规避）。
- **触摸点权限轻提示**：当设备拒绝 `shell` 修改 `show_touches`（如小米未开启「USB 调试（安全设置）」）时，弹出非阻断 Toast 提示。

### 修复
- **修复截图复制出现两张图片**（感谢 @lixiangyi）：剪贴板改为仅写入单份 `.png` `NSPasteboardItem`。
- **兼容多屏/折叠屏设备截图**：按 PNG 魔数定位截取，跳过 `adb exec-out screencap -p` stdout 头部的 `[Warning]` 提示。
- **APK 安装 `-g` 授权降级重试**：当设备拒绝 `INSTALL_GRANT_RUNTIME_PERMISSIONS` 时自动去掉 `-g` 重试安装。
- **修复菜单栏输入框快捷键失效**：为 `NSApp.mainMenu` 补充 `Edit` 菜单，恢复 `Cmd+C/V/X/A/Z`。
- **修复设备卡片圆角裁切**：为卡片背景补充 `clipShape`，消除圆角外侧露出的直角白边。
- **修复打包脚本兼容性**：修复 `scripts/build_app.sh` 在 macOS bash 3.2（`set -u`）下不传 `--arch` 时的空数组报错。

## [1.1.0] - 2026-12-15

### 新增
- **屏幕录制（Record Screen）**：集成类似 Android Studio 的设备录屏（`adb shell screenrecord`），支持码率（`4/8/16 Mbps` 或设备默认）、分辨率缩放（`100% / 75% / 50%` 16px 对齐）、最大时长（含 Android 14+ 不限时长降级）、显示触摸点自动恢复、`--bugreport` 信息叠加、`SIGINT` 安全收尾、菜单栏实时录制指示与计时及右键快速停止。
- **架构与性能优化**：迁移至 macOS 14 `@Observable` 领域 store（`DeviceStore`、`TransferCoordinator`、`ScreenRecordingCoordinator`），事件驱动非阻塞 `ProcessRunner`，`BinaryLocator` 负缓存与异步探测，零空转唤醒多屏拖拽监听，以及 `SMAppService.mainApp` 开机自启。
- **紧凑双行操作按钮**：设备卡片操作按钮重构为两行等宽分类网格（`安装 / 截图 / 录屏` 与 `Activity / 投屏 / 无线`），适配 `400pt` 面板宽度。

### 修复
- 恢复所有 USB 设备的一键 USB 转 Wi-Fi 无线调试按钮显示，不再受 `scrcpy` 是否可用或 IP 获取延迟影响。

## [1.0.0] - 2026-12-14

### 新增
- **ADBBar** 首个正式版本：支持 `host:track-devices` 实时设备监听、拖拽安装 APK 与推送文件、可读化 ADB 错误翻译与一键修复动作、截图、前台 Activity 查看、无线调试、`scrcpy` 投屏集成及最近传输历史。
