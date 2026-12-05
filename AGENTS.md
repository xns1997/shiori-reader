# AGENTS.md — 智能体工作约定

本文件是给在本仓库中工作的 AI 智能体（以及人类贡献者）的约定。修改代码前请先读完。

## 项目速览

- **栞 / Shiori**：iPhone / iPad / Mac 的「小説家になろう」第三方阅读器，SwiftUI + 本地 llama.cpp 翻译（Index-Translate 2B GGUF）。
- 工程是 Xcode 26+ 的 JSON `.xcproj` 格式，用 `xcodebuild` 构建，不要手工编辑前先读结构。
- 代码全部 SwiftUI，`SWIFT_DEFAULT_ACTOR_ISOLATION=MainActor`，Swift 5 语言模式。不引入新的第三方依赖（llama.cpp 除外）。
- 目录：`Shiori/App`（入口/导航）、`Shiori/Design`（设计系统）、`Shiori/Features`（页面）、`Shiori/Services`（API/缓存/推理/翻译智能体）、`Packages/LlamaBridge`（llama.cpp 封装）、`wiki/`（文档）、`Build/`（发布产物）。


## 每次更新的交付铁律（强制）

任何代码、资源、模型、第三方内容或界面改动，提交前都必须逐项检查。**不接受「代码先走，文档/截图后补」的债。**

### 1. `.gitignore`
- 先检查本次是否新增构建产物、测试 / 覆盖率 / 性能文件、截图临时图、本地工具输出、模型 / 缓存 / 凭据。
- 新增生成物必须先补 `.gitignore`，再提交；`git status` 里不得出现应忽略的文件。
- 不要用忽略规则掩盖应提交的截图、许可证文本、第三方声明或配置。

### 2. `README.md`
- 功能、交互、版本、依赖、模型、存储、许可证有变化时，同步更新 README 对应章节。
- 新增用户可见能力必须有一句可检索的功能描述；不要只改代码。

### 3. `wiki/`
- 同步更新受影响的 wiki 页面；新增页面必须同时登记 `wiki/_Sidebar.md` 与 `wiki/Home.md`。
- 截图引用、安装步骤、模型体积 / 平台限制、FAQ 与当前实现保持一致。
- 文档一律简体中文；commit message 用英文。

### 4. 截图
- 任何用户可见 UI 变化（新增控件、布局、文案位置、弹层、空状态、错误状态）都必须重拍受影响的 macOS / iPhone / iPad 截图。
- 同时更新 `Screenshots/` 与 `wiki/images/` 中的副本，并确认 README / wiki 的引用路径仍有效；不得留下旧图或失效链接。
- 纯逻辑 / 文档 / 性能调整且无 UI 变化时，可以不重拍，但必须复核现有截图仍然准确，并在提交说明中写明「无 UI 变化」。

### 5. 「关于」第三方披露
- 每次新增或替换第三方代码、二进制、模型权重、字体、图标、图片、音频、数据集、许可证文本或其它素材，必须**在同一个 commit** 内完成「关于 → 开源与第三方组件」披露。
- 披露至少包含：名称、用途、许可证、来源链接；模型权重不随 App 分发时要写明「按需下载」。
- 需要展示全文的许可证要打包进 App（`Shiori/Resources/Licenses/`），并同步 `THIRD_PARTY_NOTICES.md` 与仓库根目录 `Licenses/`。
- 不允许只在 README 或 commit message 里提一句，而 App 内「关于」没有披露。

### 6. 测试环境唯一
- 同一时刻只允许一个被测目标：一台已启动模拟器，**或**一个 Mac 测试窗口；不能同时开多台模拟器、多个 Shiori 进程或多个测试窗口。
- 测试 / 截图前先清理：`xcrun simctl shutdown all`，并关闭多余 Shiori 实例；只启动一个目标。
- 运行 `Scripts/test-hygiene.sh preflight mac` 或 `Scripts/test-hygiene.sh preflight sim`，必须通过后才开始 UI 操作或截图。
- 测试结束关闭该目标；不要留下后台模拟器或测试窗口。

### 7. 内存检查
- 涉及 UI、列表、图片 / 封面、模型、缓存、长任务的改动，测试时必须做内存检查；只跑构建不算完成。
- 至少记录两个点：启动稳定后、完成一次主要交互后。看 `vmmap` 的 Physical footprint / peak 与 `footprint` 的 dirty 是否异常增长、是否在重复操作后不回落。
- 基础采集用 `Scripts/test-hygiene.sh memory <pid|进程名>`；全面检查必须再用 Instruments 跑 **Allocations + Leaks**，记录启动后、交互峰值、静置回落三组数据。
- Instruments CLI 示例：
  ```bash
  xcrun xctrace record --template 'Allocations' --attach <pid> --time-limit 30s --output Build/logs/alloc.trace --no-prompt
  xcrun xctrace record --template 'Leaks' --attach <pid> --time-limit 15s --output Build/logs/leaks.trace --no-prompt
  xcrun xctrace export --input Build/logs/alloc.trace --xpath '/trace-toc/run[@number="1"]/tracks/track[@name="Allocations"]/details/detail[@name="Statistics"]'
  xcrun xctrace export --input Build/logs/leaks.trace --xpath '/trace-toc/run[@number="1"]/tracks/track[@name="Leaks"]/details/detail[@name="Leaks"]'
  ```
- `leaks` 输出要先区分应用代码与系统框架噪声；应用自身泄漏、反复打开关闭持续增长必须修复后再提交，系统框架噪声在提交说明中注明。
- 在最终回复或 commit 说明里写出基线 / 峰值 / 静置值，以及是否发现应用代码泄漏。

### 8. 本地旧构建清理
- 开始 UI 测试或交付前，先运行 `Scripts/clean-builds.sh --all --derived-data` 预览，再加 `--apply` 清理。
- 不保留旧版本 IPA / macOS zip / dmg / xcarchive / Instruments trace / DerivedData；需要保留的只有当前 `MARKETING_VERSION` 的发布产物。
- `Build/`、trace 与 DerivedData 都是本地产物，不能进入 git；清理后再确认磁盘与 `git status`。

### 9. GitHub 同步前默认全量检查
- 每次准备 push 前默认运行 `Scripts/check-all.sh`；它负责 `git diff --check`、版本 / 许可证 / 截图引用、macOS + iOS 构建。任何一项失败都不得 push。
- UI / 列表 / 图片 / 模型 / 缓存 / 长任务改动，额外执行 `Scripts/test-hygiene.sh` 的 preflight 与 Instruments Allocations + Leaks。
- 主动复盘检查项：本次改动是否引入新风险（新格式、新依赖、新 UI、新第三方素材、新权限、新存储）？有就新增检查并更新脚本 / README / AGENTS；旧检查失效就删除或改写，不要机械保留死检查。
- 在最终回复或 commit 说明中写明跑了哪些检查，以及为什么没有增加 / 删除检查项。

### 10. 提交前检查
- 版本号按改动级别递增；`CURRENT_PROJECT_VERSION` 只在分发时 +1。
- macOS 与 iOS 均构建通过；`git diff --check` 无空白错误。
- 逐项确认：`.gitignore` / README / wiki / 截图 / 关于披露 / 测试环境唯一 / 内存检查 / 旧构建清理 / 默认全量检查 / 版本 / 构建 / commit / push。

## 版本号约定

两个版本号都在 `Shiori.xcodeproj/project.xcproj` 的 target build-settings 里：

| 字段 | 含义 | 何时动 |
| --- | --- | --- |
| `MARKETING_VERSION` | 对外版本号，`主.次.修订`（如 `1.2.1`） | 按下面的改动级别 |
| `CURRENT_PROJECT_VERSION` | 构建号，整数 | **只在打包分发时 +1**，日常同步不动 |

### 修订版本（第三级 +1，如 1.2.0 → 1.2.1）

小修复、交互微调、文案 / 文档调整、发布杂务等。每次小改完成后：第三级 +1 → commit → push 到 GitHub。修订号递增不改变构建号。

### 次版本（第二级 +1，如 1.2.x → 1.3.0）

新增功能或用户可感知的新能力。次版本递增时修订号归零，例如 1.2.3 → 1.3.0；同样 commit + push 到 GitHub。新功能不要用修订号承载。

### 主版本（第一级 +1，如 1.x.x → 2.0.0）

只由项目所有者决定，代理不得自行提升。主版本递增时次版本与修订号归零。以下情况通常需要考虑大版本，但必须等所有者确认：

- 存储 / 缓存格式发生**不兼容**变更（旧数据需要迁移逻辑）；
- 核心流程重做（阅读器排版、翻译流水线、模型管理的架构级改动）；
- 依赖或最低系统版本上调。

### 日常同步与分发

- **日常同步（每次小改 / 新功能）**：更新版本号 → 双平台构建验证 → commit → push。不需要打 tag，也不要求重新打包 IPA / macOS zip。
- **分发（需要发布安装包时，或项目所有者要求时）**：
  1. 确认版本号；把 `CURRENT_PROJECT_VERSION` +1（不回落）；
  2. 双平台构建验证，均无 error；
  3. 重打产物到 `Build/`：`Shiori-iOS-X.Y.Z.ipa`、`Shiori-macOS-X.Y.Z.zip`（mac 有改动时）；iOS 优先用 `Scripts/release-ios.sh`；
  4. 同步 `wiki/安装指南.md` 中的发布版本 / 文件名与 README 功能描述；
  5. commit + `git tag vX.Y.Z` + `git push --tags`；
  6. 在 GitHub 创建对应 Release，上传 IPA 与 macOS zip。

大版本发布必须额外完成：数据迁移代码 + 迁移失败回退；`wiki/常见问题.md` 增加迁移说明；README 与 wiki 受影响章节全部更新；截图重新拍摄；安装指南中的产物文件名同步。

## 文档同步约定

- 交付前按上方「每次更新的交付铁律」逐项执行；`README.md`、`wiki/`、截图与代码同一 commit，不再接受「紧随的 commit 后补」。
- wiki 新增页面要同时登记 `wiki/_Sidebar.md` 与 `wiki/Home.md` 的导航。
- 文档一律简体中文；commit message 用英文。

## 构建与验证

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

# macOS
xcodebuild -project Shiori.xcodeproj -scheme Shiori \
  -destination 'platform=macOS' build

# iOS（不签名，侧载由 Sideloadly 负责重签）
xcodebuild -project Shiori.xcodeproj -scheme Shiori \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

打包 IPA：

```bash
xcodebuild archive -project Shiori.xcodeproj -scheme Shiori \
  -destination 'generic/platform=iOS' \
  -archivePath Build/Shiori-iOS.xcarchive \
  CODE_SIGNING_ALLOWED=NO

cd Build && mkdir Payload && \
  cp -R Shiori-iOS.xcarchive/Products/Applications/Shiori.app Payload/ && \
  zip -qr Shiori-iOS-X.Y.Z.ipa Payload && rm -rf Payload
```

验证底线：双平台 `BUILD SUCCEEDED`；改动 asset catalog 后确认无 `unassigned children` 警告；改了图标/Info.plist 相关内容时用 `assetutil --info` / `plutil -p` 抽查产物。
