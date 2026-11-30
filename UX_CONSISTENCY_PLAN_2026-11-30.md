# 三端体验一致性修复计划

- 计划日期：2026-11-30
- 输入：[UX_AUDIT_2026-11-30.md](UX_AUDIT_2026-11-30.md)（17 项：P1×4、P2×9、P3×4）
- 代码基线：`da9631c`（1.6.1 / build 7）
- 目标：**一个功能只有一种导航容器；三端的状态语义、信息层级、交互反馈一致；移动端可访问性达标**
- 非目标：重做阅读器排版/翻译流水线；改数据格式；换品牌；引入第三方依赖
- 原则：先结构后视觉；每个阶段独立可交付、可回滚；每阶段结束双平台构建

---

## 0. 需要先确认的决策

以下决策会改变实现路线。每项给出推荐值和备选；未确认前，对应阶段保持阻塞。

| ID | 决策 | 推荐 | 备选 | 影响 |
| --- | --- | --- | --- | --- |
| D1 | iPad/Mac 切换分区是否保留页面状态 | **保留**（滚动、筛选、搜索、导航路径） | 重置，但 iPhone 也重置 | Phase 1 的架构 |
| D2 | iPhone 非 tab 分区（设置/排行榜/动画化/术语表）用哪种容器 | **push**（移除 compact sheet 兜底） | 保留 sheet，把齿轮/发现也改成 sheet | Phase 1 / Phase 3 |
| D3 | iOS 二级页顶栏 | **全部使用系统导航栏**（详情页去掉自定义顶栏，动作放进 toolbar） | 抽出共享纸感顶栏替换系统栏 | Phase 3 的范围 |
| D4 | Dynamic Type 范围 | **优先 chrome/目录/设置/按钮**，正文继续用阅读器字号 | 全量 403 处字号迁移 | Phase 5 工作量 |
| D5 | 抽屉模式首次启动 | **默认收起** | 首次展开（当前行为） | Phase 1 |
| D6 | 版本节奏 | **每个阶段 patch bump**（1.6.2 起） | 全部完成后一次 1.7.0 | 发布流程 |
| D7 | 术语表在 iPhone 的入口 | **在“发现”菜单加入术语表，设置仍走齿轮** | 合并为“工具”菜单（设置也进菜单） | Phase 2 |

> 推荐组合：D1 保留 + D2 push + D3 系统栏 + D4 分阶段 + D5 收起。理由是改动可控、保留原生返回手势、避免把设置变成模态。

---

## 1. 目标架构

### 1.1 壳层模型（ShellKind）

在 `RootView` 统一计算一次壳层，向下传 environment，页面不再各自用 `#if os(iOS)` 猜：

```swift
enum ShellKind {
    case tabs          // iPhone；iPad compact
    case split         // iPad regular / Mac
}

struct PageChrome {
    var shell: ShellKind
    var hasPersistentSidebar: Bool
    var bottomInset: CGFloat       // tabs 104 / split 64 / sheet 24
    var showsScrollIndicators: Bool // iPhone false；iPad true；Mac 遵循系统偏好
    var pointerHover: Bool          // iPad/Mac true
    var showsSectionLabel: Bool     // 侧栏可见时 false
}
```

- `RootView` 在 `usesSplitLayout`、`sidebarFits` 确定后注入 `.environment(\.pageChrome, ...)`。
- `pageBottomInset()`、`pageScrollIndicators()`、`macHoverRow`、masthead 的 section label 都改为读这个环境值。
- 模态 sheet 在自身根节点覆盖 `bottomInset = 24`（如果 D2 保留 sheet）。

**解决的问题**：P2-8、P2-9 的根因，以及 P2-4 中“按 OS 判断”的散落逻辑。

### 1.2 分区状态保活（SectionHost）

把当前“只渲染选中分区 + `.id` 重建”改为**懒加载 + 保活**：

```swift
@State private var visitedSections: Set<AppSection> = [.home]

ZStack {
    ForEach(AppSection.allCases.filter { visitedSections.contains($0) }) { section in
        SectionHost(section: section, isActive: app.selectedSection == section)
    }
}
.onChange(of: app.selectedSection) { _, new in
    visitedSections.insert(new)
}
```

`SectionHost`：

```swift
SectionNavigation(section: section, showsBrand: ..., onToggleSidebar: ...)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .opacity(isActive ? 1 : 0)
    .allowsHitTesting(isActive)
    .accessibilityHidden(!isActive)
```

- `SectionNavigation` 内部的 `@State path`、子页面 `@State`（搜索词、筛选、滚动位置）因此保留。
- 懒加载保证没有访问过的分区不会在启动时发网络请求；访问过的分区常驻，行为与 iPhone 的 `TabView` 一致。
- 删除 `RootView.swift:269` 的 `.id(app.selectedSection)`。
- 隐藏分区需要停止无意义的后台工作：给 `SectionNavigation` 传 `isActive`，`HomeView`/`RankingsView` 等的 `.task` 只在 `isActive` 时刷新（首次进入已由懒加载保证）。
- iPad compact（tabs）继续用 `TabView`，不改；保活只用于 split 壳层。

**备选方案（若保活的内存/任务不可接受）**：`SectionStateStore` 保存每个分区的 `[AppRoute]` 路径与页面级筛选/搜索状态，滚动位置用 `ScrollViewReader` 锚点恢复。缺点是滚动恢复不完美，工作量更大；作为 S1-0 失败后的 fallback。

**验收**：iPhone 切换 tab、iPad/Mac 切换侧栏分区后，搜索词/结果/筛选/滚动/已推入详情全部保留；后台无重复网络请求。

### 1.3 统一入口路由（open(section:)）

新增一个集中入口，替代“齿轮/发现 push、侧栏 section、命令菜单 sheet”三套语义：

```swift
extension AppEnvironment {
    func open(_ section: AppSection, in shell: ShellKind) {
        switch shell {
        case .split:
            selectedSection = section          // 侧栏高亮同步
        case .tabs:
            if AppSection.phoneTabs.contains(section) {
                selectedSection = section
            } else if let route = AppRoute(section: section) {
                pendingRoute = PendingRoute(route: route) // 由当前 tab 的 SectionNavigation 消费并 push
            }
        }
    }
}
```

- `AppMasthead` 的“发现/设置”改为调用 `app.open(.rankings/.settings/...)`，不再 `path.append`。
- iPhone 上 `pendingRoute` 由当前活跃的 `SectionNavigation` 观察、append 后清空。
- 删除 `RootView.swift:140-148` 的 `compactRoute` sheet，以及 `:131-138` 的 `onChange` 兜底；同步更新 `handleDemoArguments` 的导航方式。
- `ShioriApp` 命令菜单读不到 view 的 size class，不能直接调 `open(section:in:)`；改为写 `app.commandSection = section`，由 `RootView` 用当前 `shell` 调 `open` 后清空。这样命令、齿轮、发现菜单走同一条路径。
- 侧栏可见时，masthead 可以隐藏“发现/设置”（见 P1-2 的收尾）；抽屉/tabs 模式保留，作为顶层入口。

**解决的问题**：P1-2（高亮与内容不一致）、P3-3（push/sheet 两套容器）、P2-3 的入口基础。

### 1.4 侧栏与抽屉状态分离

```swift
@State private var sidebarCollapsed = false // 宽屏常驻侧栏
@State private var drawerPresented = false  // 窄屏覆盖抽屉
```

- `showsSidebar = sidebarFits && !sidebarCollapsed`
- `showsDrawer = !sidebarFits && drawerPresented`
- 初始状态：`sidebarCollapsed = false`、`drawerPresented = false` → 宽屏有侧栏、窄屏无抽屉。
- 宽度跨过 980pt：关闭抽屉；宽屏保留 `sidebarCollapsed` 的用户选择。
- 选择分区后关闭抽屉。
- 抽屉支持左滑关闭 + 可选 X（复用阅读器目录抽屉手势）。

### 1.5 页面框架常量

```swift
enum PageLayout {
    static let contentMaxWidth: CGFloat = 1120
    static let formMaxWidth: CGFloat = 680
    static let gutter: CGFloat = 24
}
```

- 首页去掉 20/32 特例，统一 24；推荐页 1000 → 1120；术语表保留动态宽度（表格类例外）；表单页显式声明 `formMaxWidth`。
- 所有顶层 feed 共用 `contentMaxWidth`，避免跨分区左右边缘跳动。

### 1.6 刷新中心（Mac）

```swift
@Observable final class RefreshHub {
    var feedToken = 0
    func requestFeedRefresh() { feedToken += 1 }
}
```

- `ShioriApp` 增加 `⌘R`（“查看 → 刷新”），调用 `app.refreshHub.requestFeedRefresh()`。
- `HomeView`/`RankingsView`/`AnimeNovelsView` 观察 token，`isActive` 时执行 `load(force: true)`；加载中忽略重复请求。
- Mac 的 feed 页通过 `.mastheadActions` 放一个刷新按钮；iPhone/iPad 继续下拉刷新，不新增按钮。
- 错误/加载态复用现有 inline card 和 spinner。

### 1.7 iOS 二级页顶栏（D3 决定）

推荐 **B：系统导航栏统一**：

- 删除 `NovelDetailView` 的 `detailTopBar`，恢复系统导航栏；`navigationTitle` 使用 `""`（或滚动时显示书名），动作放进 `.toolbar`。
- 目录页/设置/数据管理继续使用系统导航栏；补 `.inlineNavigationTitle()`。
- 统一 `.toolbar` 的 leading/trailing 位置、44pt 命中区、tint。
- 保留原生 interactive pop（不需要自定义左滑）。
- Mac 继续用常驻 masthead。

备选 **A：共享纸感顶栏**：抽出 `PaperPageBar`，替换目录/设置/数据管理的系统栏；需要补一个 interactive pop 的 UIKit bridge，工作量与风险更高。若品牌一致性优先，再选 A。

### 1.8 可访问性基础

- 命中区：`minimumHitTarget(44)`（iOS），视觉尺寸不变。
- 指针：`pointerHoverRow` 在 iOS 也编译，`.onHover` 在 iPadOS 生效。
- 滚动条：`PageChrome.showsScrollIndicators`（iPhone false，iPad true，Mac 遵循系统偏好）。
- Dynamic Type：见 Phase 5，不要求一次迁移 403 处；优先 chrome 与目录。
- Reduce Motion：RootView 读取 `accessibilityReduceMotion`，替代直接 spring。

---

## 2. 工作分解

### Phase 0 — 基线与验证准备（0.5 天）

| 任务 | 内容 | 产出 |
| --- | --- | --- |
| T0.1 | 冻结基线，保存 iPhone/iPad 11/iPad 13/Mac 的首页、书架、设置、排行榜、详情、目录、阅读器截图 | `Audit/` 临时基线（不提交大图） |
| T0.2 | 建立 QA 矩阵与验收脚本（见 §4）；确认 D1–D7 | 勾选后的决策表 |
| T0.3 | 补 DEBUG 启动参数（`-drawerOpen`、`-sectionStateDemo`、`-axLarge`），并把 `handleDemoArguments` 改为走新的 `open(section:in:)` | 可复现状态；demo 不再依赖 compact sheet |
| T0.4 | 双平台基线构建，记录耗时与警告 | 构建日志 |

**Gate**：D1/D2/D3 确认后才能开始 Phase 1/3。

### Phase 1 — 壳层与导航（P1-1 / P1-2 / P1-3 / P3-3 / P2-7）（2–3 天）

| 任务 | 内容 | 验收 |
| --- | --- | --- |
| T1.0 | Spike：两个分区保活，观察内存、网络、滚动恢复；决定是否采用 `SectionHost` | 记录数据；若失败切 fallback |
| T1.1 | 引入 `ShellKind` / `PageChrome` environment；迁移 `pageBottomInset`、`pageScrollIndicators`、masthead section label | 三端编译；视觉无回归 |
| T1.2 | 实现懒加载 `SectionHost`，删除 `.id(app.selectedSection)`；给分区传 `isActive` | 切换分区保留搜索/筛选/滚动/详情 |
| T1.3 | 实现 `AppEnvironment.open(section:)` + `pendingRoute`；masthead/命令菜单改用；删除 `compactRoute` sheet | iPad/Mac 高亮与内容一致；iPhone 无 sheet 双容器 |
| T1.4 | 拆分 `sidebarCollapsed` / `drawerPresented`；抽屉默认收起；跨宽度规则 | iPad 11 冷启动无抽屉；宽屏常驻 |
| T1.5 | 抽屉加左滑关闭 + 可选关闭按钮；与阅读器目录抽屉复用阈值 | 手势/遮罩/选择三条关闭路径都可用 |
| T1.6 | 宽屏隐藏 masthead 的“发现/设置”（或统一走 `open`），保留抽屉/tabs 入口 | 侧栏可见时只有一个顶层入口 |

**风险**：保活导致隐藏分区仍持有网络任务；`SectionNavigation` 的 DEBUG `-pushDetail` 会在每个新访问分区重复触发（需加一次性标记）。**回滚**：T1.2 可单独 revert 回 `.id`，其余改动仍可保留。

### Phase 2 — Mac 刷新与信息补齐（P1-4 / P2-2 / P2-3 / P3-2）（1 天）

| 任务 | 内容 | 验收 |
| --- | --- | --- |
| T2.1 | `RefreshHub` + `⌘R` + Mac feed masthead 刷新按钮；三个 feed 接 token | 无需切换分区即可刷新；加载中不重复 |
| T2.2 | 排行榜总数移出 `if showsPageHeader`（照动画化）；无页头时显示在筛选行 | iPhone/push 页显示总数 |
| T2.3 | “发现”菜单加入“术语表”（设置仍走齿轮）；项目名/分隔线 | iPhone 一级可达术语表；不新增设置重复入口 |
| T2.4 | 侧栏可见时隐藏 masthead 的 section label（P3-2） | 侧栏 + masthead 不再重复分区名 |

### Phase 3 — iOS 二级页顶栏（P2-1）（1–2 天，依赖 D3）

**若选 B（推荐）**

| 任务 | 内容 | 验收 |
| --- | --- | --- |
| T3.1 | 详情页删除自定义顶栏；`.toolbar` 放“更多”；`navigationTitle` 处理滚动标题 | 详情/目录/设置/数据管理顶栏一致 |
| T3.2 | 统一 toolbar 的 leading/trailing、tint、44pt 命中区；确认 swipe-back | 原生返回手势可用；VoiceOver 顺序正确 |
| T3.3 | 清理 `hidesNavigationChrome` 的页面级特例与多余 `.toolbar(.visible)` | 无重复导航栏/空白条 |

**若选 A**：抽出 `PaperPageBar`，替换 4 类页面；增加 interactive pop bridge；工期 +1–2 天。**回滚**：T3 只影响顶栏文件，可单独 revert。

### Phase 4 — 页面框架与底部留白（P2-4 / P2-9）（0.5–1 天）

| 任务 | 内容 | 验收 |
| --- | --- | --- |
| T4.1 | `PageLayout` 常量；Home 去 20/32 特例；Recommendations 统一 1120；表单显式 680 | 同壳层切换分区左边缘/内容宽度不跳 |
| T4.2 | `PageChrome.bottomInset` 按壳层：tabs 104 / split 64 / sheet 24；`pageBottomInset()` 读环境 | iPad split 与 modal sheet 不再多 40pt |
| T4.3 | 滚动指示器按 `PageChrome.showsScrollIndicators`；iPad 显示，Mac 遵循系统偏好 | iPad 长页面有位置提示 |

### Phase 5 — 可访问性与指针交互（P2-5 / P2-6 / P2-8 / P3-1）（2–4 天）

| 任务 | 内容 | 验收 |
| --- | --- | --- |
| T5.1 | `minimumHitTarget(44)`；应用于阅读器工具/模式切换/选择 chip/动作/搜索标签/榜单周期 | iOS 命中区 ≥44；视觉尺寸不变 |
| T5.2 | `pointerHoverRow` 跨 iOS 编译；iPad 指针 hover；滚动条见 T4.3 | iPad 触控板有 hover；iPhone 无影响；Mac 保持系统滚动条行为 |
| T5.3a | 定义 `Typo.scaled(...)`/`@ScaledMetric` 方案；迁移 masthead、目录行、设置行、按钮、徽标 | 系统字号 AX3 下这些界面不截断 |
| T5.3b | 迁移其余高频 chrome；`dynamicTypeSize` 上限保护密集布局 | AX5 抽查无破版 |
| T5.4 | RootView 读取 Reduce Motion；sidebar/drawer/toast 动画降级 | 开启减弱动态后无弹跳 |

**Dynamic Type 注意**：正文继续保持阅读器自己的字号滑杆；不要用 Dynamic Type 改写阅读器排版。`403` 处固定字号不要求一次改完，按“用户能读到的 chrome”优先，剩余记录在案。

### Phase 6 — 收尾、文档与截图（0.5–1 天）

| 任务 | 内容 | 验收 |
| --- | --- | --- |
| T6.1 | 更新 `ChapterSelection` 注释（完整目录页也复用） | 注释与实现一致 |
| T6.2 | 文档：`wiki/技术架构.md` 增加壳层/分区保活；`wiki/书库与发现.md` 更新入口；平台能力差异（32768、Documents、图标确认）注明 | 文档与行为一致 |
| T6.3 | 重拍受影响的 Wiki 截图（目录/设置/书架/阅读器抽屉） | 截图与当前 UI 一致 |
| T6.4 | 全矩阵回归、双平台构建、版本号与提交 | `BUILD SUCCEEDED` ×2；无 P1 回归 |

---

## 3. 审计项 → 任务追踪

| 审计项 | 任务 | Phase | 优先级 |
| --- | --- | --- | --- |
| P1-1 分区状态丢失 | T1.2 | 1 | P1 |
| P1-2 双入口/高亮不一致 | T1.3、T1.6 | 1 | P1 |
| P1-3 首次启动抽屉 | T1.4、T1.5 | 1 | P1 |
| P1-4 Mac 无刷新 | T2.1 | 2 | P1 |
| P2-1 iOS 顶栏两套 | T3.1–T3.3 | 3 | P2 |
| P2-2 排行榜页头/总数 | T2.2 | 2 | P2 |
| P2-3 术语表入口 | T2.3 | 2 | P2 |
| P2-4 gutter/宽度漂移 | T4.1 | 4 | P2 |
| P2-5 Dynamic Type | T5.3a/b | 5 | P2 |
| P2-6 触控目标 | T5.1 | 5 | P2 |
| P2-7 抽屉关闭方式 | T1.5 | 1 | P2 |
| P2-8 iPad 指针/滚动条 | T5.2、T4.3 | 4–5 | P2 |
| P2-9 底部留白 | T4.2 | 4 | P2 |
| P3-1 Reduce Motion | T5.4 | 5 | P3 |
| P3-2 section label 重复 | T2.4 | 2 | P3 |
| P3-3 push/sheet 双容器 | T1.3 | 1 | P3 |
| P3-4 注释/平台差异 | T6.1、T6.2 | 6 | P3 |

---

## 4. 测试与验收

### 4.1 设备矩阵

| 设备 | 尺寸/模式 | 重点 |
| --- | --- | --- |
| iPhone 18 Pro | 402×874 | tabs、push、阅读器单页、Dynamic Type |
| iPad Pro 11 M5 | 834×1210 竖屏 | 抽屉、初始态、阅读器单页 |
| iPad Air 13 M4 | 1024×1366 竖屏 | 常驻侧栏、窄内容 |
| Mac | 1240×850、900×700、<980 宽 | 侧栏/抽屉、⌘R、hover、双页 |
| iPad 横屏/Stage Manager | 若可获得模拟器 | 双页、侧栏宽屏；当前环境缺失，列为待补 |

### 4.2 验收脚本

1. **状态保留（P1-1）**：搜索输入“転生” → 打开结果 → 回分区 → 再进“搜索”：查询/结果/滚动位置仍在；iPhone 与 iPad/Mac 行为一致。
2. **单一入口（P1-2）**：iPad/Mac 侧栏可见时无“发现/设置”按钮；从侧栏进入排行榜，高亮正确；iPhone 从“发现”进入，push 而非 sheet；返回路径正确。
3. **首次启动（P1-3）**：iPad 11 冷启动、Mac 900pt 宽窗口冷启动均无抽屉；点击 masthead 侧栏按钮打开；左滑/遮罩/选择分区均可关闭；旋转/改宽度后状态合理。
4. **Mac 刷新（P1-4）**：首页 `⌘R` 与 masthead 按钮均能刷新；加载中重复触发被忽略；失败显示现有错误卡。
5. **顶栏（P2-1）**：详情/目录/设置/数据管理四页的返回位置、标题、动作、swipe-back、VoiceOver 顺序一致。
6. **信息与入口（P2-2/P2-3）**：iPhone 排行榜显示总数；`发现 → 术语表` 一级可达。
7. **框架（P2-4/P2-9）**：同一壳层切换 Home/书架/搜索，左右边缘不跳；iPad split 底部无 104pt 空白；modal sheet 底部合理。
8. **可访问性（P2-5/P2-6/P2-8/P3-1）**：
   - `simctl ui <device> content_size accessibility-extra-extra-extra-large` 截图，检查 masthead/目录/设置/按钮无截断；
   - 命中区 ≥44（可用临时 DEBUG 红框检查后移除）；
   - iPad 指针 hover、滚动条可见；
   - `reduce motion` 下侧栏/抽屉/Toast 无 spring。
9. **回归**：阅读器打开/翻页/目录/翻译胶囊、缓存状态徽标、批量缓存/翻译、明暗外观。

### 4.3 自动化

- 构建：`xcodebuild` macOS + generic iOS，均需 `BUILD SUCCEEDED`。
- 截图：`xcrun simctl io ... screenshot`；外观 `simctl ui ... appearance dark`；字号 `simctl ui ... content_size accessibility-extra-large`（AX3）与 `accessibility-extra-extra-extra-large`（AX5）。
- 可选：新增一个 XCUITest target，专测“切换分区后搜索词保留”和“初始抽屉收起”；若引入成本过高，用 T0.3 的 DEBUG 参数 + 手工脚本。
- 纯逻辑（`PageChrome`、`PageLayout`、`AppSection→Route`）可加单元测试；当前仓库无测试 target，作为可选加分项。

---

## 5. 版本、提交与文档

- **分支**：建议 Phase 1 在短分支 `ux-shell` 上做 spike + 实现，合并回 `main`；其余阶段直接 `main` 小步提交。
- **版本**：默认每个 Phase 结束 `MARKETING_VERSION` 修订号 +1（1.6.2、1.6.3…）；`CURRENT_PROJECT_VERSION` 不动。若 D6 选 1.7.0，则最后统一 bump。
- **提交粒度**：一个任务一个 commit；commit message 英文；每个 Phase 结束双平台构建 + push。
- **文档同 commit**：T6.2 与 T6.3 可与代码同 commit 或紧随其后；不留“代码先行文档后补”。
- **发布**：本计划不要求 IPA/tag；若所有者要发布，按 AGENTS 加 build 号、打包、更新安装指南、打 tag。

---

## 6. 风险与回滚

| 风险 | 概率/影响 | 缓解 |
| --- | --- | --- |
| 保活分区导致内存/后台请求 | 中/中 | 懒加载；`isActive` 门控；T1.0 spike；失败切 `SectionStateStore` |
| 删除 `.id` 后 preference/标题串台 | 中/中 | 每个 SectionNavigation 自带 masthead；逐分区验证；必要时把 masthead 提升到 RootView |
| 路由 `pendingRoute` 丢失/重复 | 中/中 | 路由带 UUID；消费后清空；命令菜单/齿轮/发现三条路径测试 |
| 详情页去自定义顶栏后品牌感下降 | 中/低 | D3 决策；备选共享纸感顶栏；先做 B 再评估 |
| Dynamic Type 破版 | 高/中 | 只迁 chrome；`dynamicTypeSize` 上限；AX3/AX5 截图回归 |
| 去除 compact sheet 改变 iPhone 习惯 | 中/低 | 释放说明；保留 `⌘,`/菜单入口；可先灰度一个版本 |
| 抽屉默认收起后用户找不到侧栏 | 低/中 | masthead 侧栏按钮保持可见；首次可加一次性提示（可选） |

**回滚策略**：每个 Phase 独立 commit；Phase 1 的 `SectionHost` 与路由分别可 revert；顶栏、页面框架、可访问性互不依赖，可单独回退。

---

## 7. 排期估算

| Phase | 内容 | 估算 | 可并行 |
| --- | --- | --- | --- |
| 0 | 基线、决策、QA 准备 | 0.5 天 | — |
| 1 | 壳层、保活、统一入口、抽屉 | 2–3 天 | 否（核心） |
| 2 | Mac 刷新、排行榜总数、术语表入口 | 1 天 | 与 3/4 可并行 |
| 3 | iOS 顶栏（依赖 D3） | 1–2 天 | 与 2/4 可并行 |
| 4 | PageLayout、底部留白、滚动条 | 0.5–1 天 | 与 2/3 可并行 |
| 5 | 命中区、hover、Dynamic Type、Reduce Motion | 2–4 天 | Dynamic Type 可后置 |
| 6 | 收尾、文档、截图、回归 | 0.5–1 天 | 否 |
| **合计** | | **8–12 个开发日** | |

> 估算按一名熟悉 SwiftUI 的开发者计；Dynamic Type 是最大不确定项，可按 T5.3a（高影响面）先交付，T5.3b 后续跟进。

---

## 8. 完成定义（Definition of Done）

- [ ] 三种壳层下，同一功能的容器、入口、关闭方式只有一种。
- [ ] iPhone / iPad / Mac 切换分区均保留页面状态（或三端一致地重置，按 D1）。
- [ ] 侧栏高亮与内容始终一致；宽屏无重复“发现/设置”入口。
- [ ] 窄屏首次启动不弹出抽屉；抽屉可拖拽/按钮/遮罩关闭。
- [ ] Mac 可用 `⌘R` 与 masthead 刷新 feed。
- [ ] iOS 二级页顶栏、返回、标题、动作一致；swipe-back 可用。
- [ ] 同壳层页面 gutter/最大宽度一致；底部留白按壳层计算。
- [ ] 移动端高频控件命中区 ≥44pt；iPad 指针有 hover；iPad 滚动条可见；Reduce Motion 生效。
- [ ] 系统字号 AX3 下 masthead/目录/设置/按钮无截断（AX5 抽查）。
- [ ] 双平台 `BUILD SUCCEEDED`；明暗外观；阅读器/缓存/翻译回归通过。
- [ ] README/wiki 与平台差异说明更新；受影响的截图重拍。

---

## 9. 最小可交付切分（时间受限时）

如果只能投入 3–4 个开发日，建议先交付：

1. **T1.2 分区保活**（P1-1）：这是用户每天都会遇到的回归。
2. **T1.3 / T1.6 统一入口**（P1-2 / P3-3）：消除侧栏高亮矛盾。
3. **T1.4 / T1.5 抽屉初始态与关闭方式**（P1-3 / P2-7）：修复第一印象。
4. **T2.1 Mac 刷新**（P1-4）：桌面端功能性缺口。
5. **T2.2 排行榜总数**（P2-2）：一行信息回归。

暂缓：顶栏统一（P2-1）、Dynamic Type（P2-5）、页面框架（P2-4）、iPad hover（P2-8）。这些不阻塞日常使用，可在后续 patch 继续。

### 里程碑

| 里程碑 | 完成内容 | 判断标准 |
| --- | --- | --- |
| M1 壳层稳定 | Phase 1 | 分区状态保留、入口唯一、抽屉不自动弹出 |
| M2 桌面补齐 | Phase 2 | ⌘R、刷新按钮、排行榜总数、术语表入口 |
| M3 视觉对齐 | Phase 3–4 | 顶栏、gutter、底部留白一致 |
| M4 可访问性收口 | Phase 5–6 | AX3 不截断、44pt、hover/滚动条、Reduce Motion、文档截图 |

---

## 10. 实施记录（2026-11-30）

本轮按推荐决策完成 Phase 0–6 的用户可见部分，版本 `1.6.2`：

- **壳层**：`ShellKind` / `PageChrome` 环境值；分区首次访问后保活，切换侧栏不再重建 `NavigationStack`；删除 `.id`；新增 `AppEnvironment.open(_:in:)` 与 `pendingRoute`，命令菜单、齿轮、发现菜单、侧栏走同一条入口。
- **抽屉**：宽屏常驻侧栏与窄屏抽屉状态分离，抽屉默认收起，支持左滑关闭；iPad 11 竖屏和 900pt Mac 窗口冷启动均不再自动弹出抽屉。
- **Mac**：首页/排行榜/动画化支持 `⌘R` 与 masthead 刷新按钮；隐藏原生窗口工具栏，去掉推入页面时标题栏里的第二个返回按钮。
- **iOS 顶栏**：详情页改用系统导航栏（返回、swipe-back、toolbar 动作），与完整目录、设置、数据管理一致；标题在滚动时淡入。
- **信息**：排行榜在无页头时也在筛选行显示总数；iPhone “发现”菜单加入术语表；侧栏可见时 masthead 不再重复“发现/设置”。
- **版心**：`PageLayout` 统一首页/推荐页的 24pt gutter 与 1120pt 版心；底部留白改由 `PageChrome` 按标签栏/侧栏/sheet 计算；iPad 显示滚动条，iPhone 保持隐藏。
- **可访问性**：masthead、目录行/分组头/徽标、TOC 头、设置行、阅读器 chrome 使用 `@ScaledMetric` 或语义字体并在大字号下限制增长；主要控件通过 `minimumHitTarget` 保证 44pt；iPad 指针启用 hover；壳层与 Toast 动画响应 Reduce Motion。

**有意偏离/保留**

- P3-2 的分区名在根页面 masthead 保留：视觉检查发现隐藏后宽屏 masthead 只剩一个侧栏按钮，留下空条；现在 push 页面用页面标题、根页面用分区名提供上下文，二者不重复。
- 作品详情仍隐藏 iPhone 标签栏（沉浸阅读路径）；完整目录/设置/术语表沿用所在导航栈的标签栏状态。
- Dynamic Type 按 D4 覆盖 chrome、目录、设置、阅读器控件，未把 403 处固定字号全部迁移；正文继续使用阅读器自己的字号控制。
- `P3-4` 的注释已更新；平台能力差异（32768 仅 Mac、模型在 `~/Documents/Models`、图标确认）保留并记录在 README/wiki。
- T6.3 的截图重拍推迟到下一次分发/大版本：本轮是源码同步，不打包 IPA/zip；README 与 wiki 的文字已同步，现有截图留待打包时统一重拍，避免半新半旧。

**验证**

- macOS 与 iOS（generic/platform=iOS）均 `BUILD SUCCEEDED`。
- macOS：分区切换保留首页详情；Cmd+6 切到排行榜且侧栏高亮同步；Cmd+R 刷新；窄窗口抽屉默认收起、左滑/选分区关闭；窗口工具栏无重复返回按钮。
- iOS 模拟器：iPhone 详情/完整目录/设置使用一致的导航栏；排行榜在 push 页面显示“100 部”；iPad 11 竖屏冷启动无抽屉，iPad 13 竖屏常驻侧栏；iPhone 阅读器、目录、设置、详情在 AX3 字号下无截断（设置行允许换行）。
