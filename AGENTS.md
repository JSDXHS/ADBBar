# AGENTS.md

ADBBar（macOS 菜单栏 ADB 管理工具，SwiftPM + AppKit `NSPanel` + SwiftUI `@Observable`）项目协作规范。

## 工程原则与架构约束

- **最小化实现，体验优先**：围绕实际功能和交互体验做最小必要改动，避免过度抽象和不必要的第三方依赖（优先使用系统原生框架，如 `CryptoKit`、`URLSession`、`SMAppService`）。
- **分层解耦，复用已有能力**：
  - 按 `Models` → `Services`（纯逻辑 / 进程 / 网络）→ `ViewModels`（`DeviceStore`、`TransferCoordinator`、`ScreenRecordingCoordinator`、`UpdateController`）→ `Views` 分层；视图层不直接堆砌异步副作用或底层命令拼装。
  - 新增能力前先检索并复用已有工具/方法；出现重复或高度相似逻辑时，及时抽取公共方法或组件。
- **审查关注点**：重点检查代码质量、性能（避免无意义状态刷新与重布局）、模块耦合度与边界情况；顺手清理已不可达的死代码和过时状态。
- **高价值注释**：对非显而易见的底层兼容、系统坑点补充简短 `WHY:` / `GOTCHA:` 注释。

## 本仓库关键坑点

- **配置向后兼容**：`AppSettings`（UserDefaults key `com.adbbar.settings.v1`）新增字段**必须**使用 `decodeIfPresent` 提供默认值，否则老版本配置会整体解码失败。
- **菜单栏快捷键**：`.accessory` 模式下必须保留 `AppDelegate.setupMainMenu()` 中的 `Edit` 菜单，否则所有 `TextField` 的 `Cmd+C/V/X/A/Z` 失效。
- **面板与 SwiftUI 交互**：
  - 主界面是 `NSPanel`（`FloatingPanelController`），内部不支持可靠弹出嵌套 SwiftUI popover；需要展开的内容使用内联布局，高度由 `hostingView.onLayout` 自适应。
  - macOS 下聚焦的 `TextField`（`NSTextView` field editor）会吞掉点击，不要用 `simultaneousGesture(TapGesture())` 实现“点已聚焦输入框重弹列表”。
  - 带 `.background(...)` 和圆角边框的卡片必须补 `.clipShape(RoundedRectangle(...))`，避免外侧露出直角白边。
- **打包脚本兼容性**：`scripts/build_app.sh` 需兼容 macOS 自带 bash 3.2（`set -u` 下空数组必须用 `${arr[@]+"${arr[@]}"}` 展开）。
- **更新检查限流兜底**：`api.github.com` 匿名请求在共享 IP/代理下易触发 403/429，需保留 `/releases/latest` 的 302 重定向解析兜底。

## 发版 / 打 Tag 清单

当用户说「发版 / 打 tag / 发布 `vX.Y.Z`」时，**自动按顺序执行以下步骤**，无需用户逐项提醒：

1. 运行 `git log <上一个tag>..HEAD --oneline` 汇总本次版本全部变更。
2. 检查 `README.md` 与 `README_CN.md` 是否需要同步新功能、交互或配置说明。
3. 同步更新 **`CHANGELOG.md`（英文）** 和 **`CHANGELOG_CN.md`（中文）**，在顶部新增 `## [X.Y.Z] - YYYY-MM-DD` 段落（格式与既有版本一致；`release.yml` 会自动提取生成双语 Release Notes）。
4. 检查 `scripts/build_app.sh` 顶部默认 `APP_VERSION` 是否需要同步（可选，CI 会从 tag 自动注入）。
5. 运行 `swift test`，并确认 `CHANGELOG.md` / `CHANGELOG_CN.md` 能提取出非空的 `X.Y.Z` 段落。
6. 汇总改动内容与待执行命令，**停下来等用户确认**后，再执行 `git commit`、`git push origin main`、`git tag vX.Y.Z`、`git push origin vX.Y.Z`。

## 验证与协作惯例

- **构建与测试**：逻辑改动后跑 `swift test`；需要真机/界面验证时使用 `./scripts/build_app.sh --install --run`（避免和已安装的 `/Applications/ADBBar.app` 并行运行导致点混菜单栏图标）。
- **PR 审查与验证**：外部 PR 默认只读审查；如需拉到本地测试且工作区有改动，必须先 `git stash push -u`（包含未跟踪文件）再切 `pr-<n>` 分支；合并后注意本地改动与 PR 的重叠冲突。
- **Git 安全红线**：未经用户在当前对话明确要求，不主动执行 `git commit`、`git push` 或 `git tag`。
