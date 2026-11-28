# AGENTS.md — 智能体工作约定

本文件是给在本仓库中工作的 AI 智能体（以及人类贡献者）的约定。修改代码前请先读完。

## 项目速览

- **栞 / Shiori**：iPhone / iPad / Mac 的「小説家になろう」第三方阅读器，SwiftUI + 本地 llama.cpp 翻译（Index-Translate 2B GGUF）。
- 工程是 Xcode 26+ 的 JSON `.xcproj` 格式，用 `xcodebuild` 构建，不要手工编辑前先读结构。
- 代码全部 SwiftUI，`SWIFT_DEFAULT_ACTOR_ISOLATION=MainActor`，Swift 5 语言模式。不引入新的第三方依赖（llama.cpp 除外）。
- 目录：`Shiori/App`（入口/导航）、`Shiori/Design`（设计系统）、`Shiori/Features`（页面）、`Shiori/Services`（API/缓存/推理/翻译智能体）、`Packages/LlamaBridge`（llama.cpp 封装）、`wiki/`（文档）、`Build/`（发布产物）。

## 版本号约定

两个版本号都在 `Shiori.xcodeproj/project.xcproj` 的 target build-settings 里：

| 字段 | 含义 | 何时动 |
| --- | --- | --- |
| `MARKETING_VERSION` | 对外版本号，`主.次.修订`（如 `1.2.0`） | 见下表 |
| `CURRENT_PROJECT_VERSION` | 构建号，整数 | **每次打包发布 +1**，不回落 |

### 大版本（主版本 +1，如 1.x.x → 2.0.0）

满足任一即视为大版本：

- 存储 / 缓存格式发生**不兼容**变更（旧数据需要迁移逻辑）；
- 核心流程重做（阅读器排版、翻译流水线、模型管理的架构级改动）；
- 依赖或最低系统版本上调。

大版本必须完成：数据迁移代码 + 迁移失败回退；`wiki/常见问题.md` 增加迁移说明；README 与 wiki 受影响的章节全部更新；截图重新拍摄；安装指南中的产物文件名同步。

### 小版本（次版本 +1，如 1.1.0 → 1.2.0）

新功能、交互改进、问题修复。必须完成：README 功能列表与 wiki 对应章节同步；安装指南中的产物文件名同步。

### 发布动作清单（按顺序）

1. 按上表决定版本号并修改 `project.xcproj`；
2. 双平台构建验证（命令见下），均无 error；
3. 重打发布产物到 `Build/`：`Shiori-iOS-X.Y.Z.ipa`（必须，用户侧载用）、`Shiori-macOS-X.Y.Z.zip`（mac 有改动时）；iOS 打包优先用 `Scripts/release-ios.sh`（构建 + 校验 + 交给 Sideloadly）；
4. 同步 `wiki/安装指南.md` 中的 IPA 文件名与 README 的功能描述；
5. commit（简短英文祈使句，如 `Add day/night app icons`）+ `git tag vX.Y.Z` + `git push --tags`；
6. 在 GitHub 创建对应 Release，上传 `Build/` 中的 IPA 与 macOS zip。

## 文档同步约定

- 改功能必须同 commit 或紧随的 commit 更新 `README.md` 与 `wiki/` 对应页面，不留「代码先行文档后补」的债。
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
