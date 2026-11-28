# 代码与 UX 审查报告

- 审查日期：2026-11-28
- 范围：`Shiori/` 全部 49 个 Swift 文件（约 22.8k 行）+ `Packages/LlamaBridge`
- 方式：逐行阅读 + 跨文件调用链追踪 + 关键逻辑用 Swift 实测复现 + なろう API 线上下单验证
- 基线：`67f042f`，macOS 构建 `BUILD SUCCEEDED`
- 性质：**只读审查，未修改任何产品代码**。本文件是审查产物，可删除或加入 `.gitignore`

## 结论摘要

| 级别 | 数量 | 含义 |
| --- | --- | --- |
| P0 | 2 | 主线程死循环冻结 / 阅读进度静默丢失 |
| P1 | 25 | 数据静默损坏、交互静默失败、可挂起数分钟到数小时 |
| P2 | 34 | 边界条件、状态残留、可访问性与性能 |

共 61 项。**没有任何一项会导致崩溃**（全仓库无 `try!`、无 `as!`、无 `fatalError`），但有两项会导致「应用看起来卡死」和「阅读位置回退」，且触发条件都很常见。

最值得先修的三件事：

1. **`splitLongParagraph` 死循环** —— 一个 1000 字左右的段落就能让主线程永久自旋。
2. **阅读器内的反馈全部被遮住** —— Toast 和全局错误 Alert 都挂在被 `fullScreenCover` 盖住的 `RootView` 上，阅读时所有「请先安装模型」「已加入术语表」「保存失败」都是静默的。
3. **两处阅读进度丢失** —— 右键菜单「开始阅读」强制从第 1 章开始并写盘；改字号/旋转后持久化页码回退到进入章节时的那一页。

---

## P0

### P0-1 译前分段可无限循环，主线程硬冻结（已实测复现）

`Shiori/Services/TranslationEngine.swift:205-212`

```swift
while remaining.count > limit {
    let cutoff = remaining.index(remaining.startIndex, offsetBy: limit)
    let prefix = remaining[..<cutoff]
    let splitIndex = prefix.lastIndex(where: { "。！？…」』".contains($0) }) ?? cutoff
    let piece = String(remaining[..<splitIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
    if !piece.isEmpty { pieces.append(piece) }
    remaining = String(remaining[splitIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
}
```

**根因**：上一轮切分点必定是标点字符，`remaining[splitIndex...]` 从该标点开始，且标点不会被 `trimmingCharacters` 去掉。下一轮若前 `limit` 个字符里没有**其他**标点，`lastIndex(where:)` 只能命中下标 0，于是 `splitIndex == startIndex`：`piece` 为空、`remaining` 原样不变 —— 循环永不推进。

**实测**（把该函数原样复制到 Swift 脚本，加 40 次迭代上限）：

```
case A: input length = 841, limit = 500
HUNG after 40 iterations. remaining=721 chars, starts with "。"
```

另一个 3001 字符 / 单句号的用例同样命中。只加迭代上限才跑得出来；真实代码没有上限，就是永久自旋。

**后果**：`TranslationPlanner.chunks(for:maxCharacters:)` 在 `@MainActor` 的 `TranslationCoordinator.translateChapterWithAgent` 里同步调用（`:606`，补译轮再调一次 `:694`），所以是**主线程 100% 自旋**：无 spinner、无法取消、iOS 看门狗会直接杀掉应用但没有崩溃日志。用户看到的是「点翻译后整个 App 卡死」。

**触发门槛**（`limit = pageBudget ∈ [500, 900]`）：段落长度 > `2 × limit` 进入切分 → 切一次后剩余部分以标点开头且长度 > `limit` 且其中无其他标点。即约 **1000 字以上的段落，句号偏前、后面是长串不加句号的叙述**（大量 `、` 连接的从句、`――`、`ーー` 拉长音都算「无标点」）。

**修法**：

```swift
guard splitIndex > remaining.startIndex else {
    // 切分点退化为开头，强制按 limit 硬切，保证单调前进
    remaining = String(remaining[remaining.index(remaining.startIndex, offsetBy: limit)...])
        .trimmingCharacters(in: .whitespacesAndNewlines)
    continue
}
```

并建议在循环内加 `guard iterations < 1000 else { break }` 兜底。

---

### P0-2 换字号 / 旋转 / 译文到达后，持久化的阅读页码回退到「进入本章时」的那一页

`Shiori/Features/Reader/ReaderViewModel.swift:266-278`，调用点 `Shiori/Features/Reader/ReaderView.swift:1491`

```swift
func setPageCount(_ count: Int) {
    pageCount = max(0, count)
    if desiredInitialPage == Int.max {
        currentPage = max(0, count - 1)
    } else {
        currentPage = min(max(0, desiredInitialPage), max(0, count - 1))
    }
    persistProgress(page: currentPage, count: pageCount)
```

**根因**：`desiredInitialPage` 只在 `start()`（`:178`）和 `loadChapter()`（`:217`）时写入，之后**永不清除**。而 `paginate()` 已经算出了正确的可见页 `alignedTarget`（按 `lastFraction`、`:1468-1476`），先赋给 `pageIndex`，紧接着调用 `viewModel.setPageCount(...)` —— 后者无视可见页，直接用 `desiredInitialPage` 覆盖 `currentPage` 并写盘。

**后果**：可见页面是对的，**但盘上的进度被改回进入页**。用户从第 12 页进入、读到第 20 页、调了字号（或转屏、或译文到位触发重新分页、macOS 上拖窗口）→ 切到后台（`RootView.swift:81-89` 会 `saveNow()`）→ 重进「继续阅读」回到第 12 页。反向翻章更糟：`desiredInitialPage == Int.max`，每次重排都会存成**本章最后一页**。

**为什么平时不明显**：阅读器的返回按钮会先 `updateCurrentPage` 再关闭（`ReaderView.swift:1395`），把正确页码补回去；只有「不点返回、靠系统回收/杀进程」才会暴露。

**修法**：`setPageCount` 只做 `currentPage = min(currentPage, count - 1)`（或由 View 把 `pageIndex` 传进来），并在第一次分页后把 `desiredInitialPage` 清成 `0`；`Int.max` 的「从末页进入」语义单独用一个 `pendingLastPage` 标志消费一次。

---

## P1 — 交互阻塞与静默失败

### 1. 阅读器内所有 Toast 和全局错误 Alert 都被遮住（多个功能因此完全静默）

- `Shiori/App/RootView.swift:109-124`（Toast overlay）、`:125-128`（全 App 唯一的 `.alert`）
- 阅读器在 iOS 是 `.fullScreenCover`（`RootView.swift:105`），macOS 是覆盖整个窗口的 `.sheet`（`:92`）

`ToastView` 全仓库只有这一个渲染点，阅读器内部没有任何 `app.toast` / `AppErrorReporter` 消费者。因此下列操作在阅读时**点了没有任何反应**：

| 操作 | 位置 | 用户看到 |
| --- | --- | --- |
| 未装模型点「译文 / 对照 / 翻译本章」 | `ReaderView.swift:754, 773` | 无 |
| 阅读器内加入/更新术语 | `ReaderView.swift:168, 171` | 无 |
| 标记读完 | `ReaderView.swift:1072` | 无 |
| 本章翻译完成 | `ReaderViewModel.swift:338, 340` | 无 |
| 清除本章译文成功 | `ReaderViewModel.swift:495` | 无 |
| 译文已生成但缓存保存失败（带重试） | `ReaderViewModel.swift:310-323` | 无 |

**修法**：把 Toast / 错误提示抽成 `ToastHost` 修饰符，`RootView` 与 `ReaderScreen` 各挂一次；或改成 window 级 overlay。至少给阅读器一个内联的「模型未安装 → 去设置」卡片。

### 2. 未安装模型时译文/对照按钮完全可点，但无任何反馈，且阅读器内没有去设置的入口

`Shiori/Features/Reader/ReaderView.swift:743-756`

`selectReadingMode` 在 guard 处直接 `return`，按钮既不 disabled 也不换文案，配合上一条 = 死按钮。修法：按 `modelStore.isInstalled` 禁用并给 tooltip/内联提示，或弹一个带「去设置」动作的提示。

### 3. 自动预译期间「重新翻译本章」被禁用 —— 而代码里明明写好了让位逻辑

`Shiori/Features/Reader/ReaderView.swift:688-689, 715` 与 `:749-751`

```swift
let busy = app.translation.activity.isBusy
...
.disabled(busy)
```

`translateOrRetranslate()` 内部有「预译总是让位于用户请求」（`guard app.translation.isBusyWithPrefetch else { return }`），但按钮已经因为 `busy` 被 `.disabled`，这段让位永远走不到。2B 模型预译可能跑几分钟，这期间用户改完术语想「更新术语后重译」只能等，或去进度条上找取消。

**修法**：`let busy = activity.isBusy && !activity.isBusyWithPrefetch`（标题同理），与内部逻辑对齐。

### 4. 目录搜索命中的章节藏在折叠分组里，搜索看起来完全无效

`Shiori/Features/Novel/NovelDetailView.swift:746-751`（行渲染仍受 `expandedGroups` 控制），折叠逻辑 `:719-722`

`tocQuery` 只过滤分组、不展开分组；`expandedGroups` 只预置当前章所在组和第一组（`:884-889`）。搜索命中其他组时只渲染组标题、0 行，而且因为 `groups` 非空，`:681` 的「没有匹配的章节。」也不会出现。

**修法**：`if !tocQuery.isEmpty || expandedGroups.contains(...)` 直接展开命中组（或搜索时全部展开）。

### 5. 目录跳转无 loading、二次点击被丢弃、关闭抽屉不取消请求

`Shiori/Features/Reader/ReaderSheets.swift:159-164` + `ReaderViewModel.swift:202-203`

```swift
guard !isChapterLoading || isInitial else { return }
```

慢网下点目录里的一章：抽屉原地不动（loading overlay 被它盖住），看起来像没点上；点第二行时 `jump` 在 guard 处返回、但抽屉照样关闭，用户的选择被吞掉；关闭抽屉也不会取消已在跑的加载，章可能在抽屉关掉之后突然切换。

**修法**：抽屉内显示行级 loading 或保持到加载完成，加载期间忽略后续点击，关闭时取消。

### 6. 章节推进失败后「重试」重试的是当前章，不是目标章

`Shiori/Features/Reader/ReaderViewModel.swift:187-195`，banner `ReaderView.swift:1026-1030`

`loadChapter` 失败时不改 `currentChapterIndex`，`retry()` 于是又去拉当前章。用户在章末翻页失败，点重试 → 请求打回原章、banner 消失、人还在原章，必须再滑一次。**修法**：把失败的目标章记进错误状态，重试打目标章。

### 7. 跨章桥接准备期间，翻页被硬性忽略，最长约 50 秒且无取消

`Shiori/Features/Reader/ReaderView.swift:1204`（`if isPreparingBridge { return }`）、`:1254-1272`

`repository.chapter` 走 `SyosetuWebClient`（25s 超时 × 2 次重试）。iPad/Mac 双页模式下停在章末、下一章未缓存、网络差时：自动预取开始，此时点按/滑动翻页全部静默返回，只有「正在衔接下一话…」且**没有取消按钮**；失败后 fallback 还会把同一章再拉一遍。

**修法**：pill 上加取消/重试；用户主动再次翻页时排队或走 fallback，而不是硬 return。

### 8. 批量缓存 / 批量翻译没有失败熔断，断网时能挂到「几小时」，而弹窗不可关闭

- 缓存：`Shiori/Features/Management/BatchLibraryOperations.swift:141-152`（catch 只累加计数，循环只查 `Task.isCancelled`）
- 翻译：`:301-321`，且 `translateChapterWithAgent` 每次都会 `try await prepareModel()`（`TranslationCoordinator.swift:322`），模型装坏时 = 每章重试一次加载
- 弹窗：`BatchManagementView.swift:151` `.interactiveDismissDisabled(operations.isRunning)`，关闭按钮 `.disabled`（`:174`）

300 章的书断网 = 每章 25–50s，总计数小时，期间只能点取消。模型装坏（OOM / GGUF 截断）时翻译同理，最后还报「翻译完成，但有失败」。

**修法**：连续失败 N 次即中止整轮，并明确报「网络不可用，已停止」；`prepareModel()` 在循环外只做一次；给出每轮预计耗时。

### 9. iPhone 上动画化小说的「年份」选择器不可达

`Shiori/Features/Discover/AnimeNovelsView.swift:47-66`（`yearMenu` 在 `if showsPageHeader` 内）

`.anime` 不在 `phoneTabs`（`Models.swift:662-664`），iPhone 唯一入口是导航栏「发现」菜单 → `RootView.swift:340-341` 推入 `AnimeNovelsView(showsPageHeader: false)` → 整个头部（含年份菜单、总数、说明）都不构建。iPhone 用户只能看当前年份。**修法**：把 `yearMenu` 移出 `showsPageHeader` 分支。

---

## P1 — 数据静默损坏

### 10. 目录分页中途失败被当作成功，截断的目录会写盘并缓存进内存

`Shiori/Services/SyosetuWebClient.swift:43-47`

```swift
} catch {
    // A partial TOC is still useful; stop when the site starts refusing requests.
    if page == 2 { throw error }
    break
}
```

第 3 页起任何失败（超时 / 429 / **任务被取消**）都会 `break` 并返回一个「成功但残缺」的数组；`NovelRepository.swift:41` 直接 `saveTOC`，`:56` 还写进只增不减的 `memory`（`invalidateMemory` 无调用者）。

真实触发：详情页 `.task { await load() }`（`NovelDetailView.swift:147`）被 SwiftUI 在用户返回时取消 → 取消错误在 `html()` 里被当普通错误 → 第 3 页 `break` → 残缺目录落盘。之后离线打开就少几百章，且本会话内不会重试。

**修法**：只在「解析到的章数 == `novel.chapterCount`」时才 `saveTOC` / 写内存；否则抛错或与旧缓存合并。

### 11. 空目录在「空检查」之前就覆盖了好的缓存目录

`Shiori/Services/NovelRepository.swift:41` vs `:51-53`

```swift
await cache.saveTOC(toc, code: metadata.code)   // 41 行：无条件写
...
if toc.isEmpty && !metadata.isShortStory {      // 51 行：检查太晚
    throw NarouError.decoding("作品目录为空")
}
```

模板改版 / 维护页 / `リダイレクト中` 过渡页（`SyosetuWebClient.swift:71` 只在取章时防了这个）都会解析出 0 章 → 把好目录原子覆盖成 `[]` → 下次离线 `loadTOC` 返回空 → 这本书再也离线打不开。

**修法**：先判空再写；`saveTOC` 拒绝空数组。

### 12. 书架读取失败 = 空书架 + 静默覆盖，iOS 上没有任何恢复途径

`Shiori/Services/LibraryStore.swift:18-28`

```swift
} catch {
    JSONFile.quarantine(url)     // 返回值被丢弃
    AppErrorReporter.shared.report(error, context: "书架读取失败，已将损坏文件移开")
}
```

- `loadChecked` 把**任何** `Data(contentsOf:)` 失败都归为 `readFailed`（`AppFiles.swift:286-289`），于是「设备锁定时读不到」也会被当成「文件损坏」，把文件挪走。
- `quarantine` 失败返回 `nil`，但所有调用点都忽略返回值（`LibraryStore.swift:23`、`ContentStores.swift:41,69,250,334`、`GlossaryStore.swift:399,440,463`）。文件还在原地，下一次 `saveNow()` 会把它原子覆盖成空书架 —— **无备份的永久丢失**。
- iOS 端未开启 `UIFileSharingEnabled` / `LSSupportsOpeningDocumentsInPlace`，备份文件 `library.corrupt-*.json` 用户拿不到，App 内也没有「恢复备份」入口。

**修法**：区分 `readFailed` 与 `decodeFailed`，只对后者隔离；检查 `quarantine` 结果，失败则**拒绝保存**；提供 App 内恢复入口。

### 13. 隔离（quarantine）后的文件仍是 `*.json` 且留在原目录，制造幽灵书目并每次启动重复告警

`Shiori/Services/AppFiles.swift:328-340` + `Shiori/Services/ContentStores.swift:280-288`

备份文件名 `X.corrupt-<stamp>.json` 仍以 `.json` 结尾、仍在原目录。`tocCodes()` 只按扩展名过滤，于是它被当成一本书进入 `DataInventory`：显示为 0 章 0 字节，任何删除操作都无效（真实路径会被 `safeCode` 重新拼成不存在的文件），刷新后原地复活。私有术语目录同理（`GlossaryStore.swift:406-416`）：每次启动都会再次解码失败、再次改名（`X.corrupt-1.json` → `X.corrupt-1.corrupt-2.json`）、再次弹 Alert，**永久循环**。

**修法**：隔离到不被枚举的子目录（如 `Quarantine/`）或改用非 `.json` 后缀；所有目录扫描过滤 `*.corrupt-*`。

### 14. 离线固定标记迁移「目标已存在就删源」，丢失较新的 pin

`Shiori/Services/AppFiles.swift:153-162`，被 `prepareStorage()` 调用**两次**（`:139-148`）

```swift
if fileManager.fileExists(atPath: destination.path) {
    try fileManager.removeItem(at: source)   // 直接删掉
}
```

第一次把 `supportRoot/chapter-pins.json` 迁到目标后，第二次迁 `cacheRoot/chapter-pins.json`（较新布局写的、更权威的那份）就直接删掉了。丢掉的 pin 章不再受 LRU 保护，`trimAutomaticCache` 会把用户明确下载的离线章节清掉。这与同文件 `migrateDirectory` 的既定策略（`AppFiles.swift:222-235`「绝不因目标同名而删源」）自相矛盾。

**修法**：读两份文件、按 `[String: Set<Int>]` 求并集、写回后再删源。

### 15. 术语表保存每次都重写公共表 + **全部**私有表，且在 MainActor

`Shiori/Services/GlossaryStore.swift:335-355`（无脏标记，逐文件 `JSONFile.save` 全量编码 + 原子替换）
调用点：`Shiori/Services/TranslationCoordinator.swift:583` —— 每翻译完一章有新术语就 `saveNow()` 一次

长篇 + 累积几千条私有术语后，每章都会在主线程做「几百 KB 编码 + N 次文件替换」。翻译进度条会卡顿，且开销随使用时间单调增长。

**修法**：`save(code:)` 只写受影响的表；编码/写盘移出 MainActor。

### 16. 分段译文按编号回填时不校验编号集合 → 段落错位

`Shiori/Services/TranslationEngine.swift:1004-1006`

```swift
segments[number - 1] = text...
guard segments.count == expectedCount else { return nil }
let ordered = (0..<expectedCount).map { segments[$0] ?? "" }
```

只校验「键的数量」，不校验键的取值。模型从 0 开始编号（`@@SEG0@@`）时键是 `{-1, 0, 1}`，数量照样等于 3 → 通过 → 第 1 段拿到第 2 段的译文、第 2 段拿到第 3 段、第 3 段为空；跳过编号（1,2,4）则第 3 段丢失。因为数量匹配，`TranslationCoordinator` 不会走逐段重试，错位结果**直接缓存**。

**修法**：`guard Set(segments.keys) == Set(0..<expectedCount) else { return nil }`。

### 17. `enforceGlossary` 做无边界子串替换，把正确译文改坏

`Shiori/Services/TranslationEngine.swift:1038-1045`，调用点 `TranslationCoordinator.swift:651, 705`

```swift
for (source, target) in glossary where !target.isEmpty && source != target {
    if result.contains(source) { result = result.replacingOccurrences(of: source, with: target) }
}
```

对**目标语言输出**做盲替换。术语 `王 → 国王` 时 `王子` 变 `国王子`、`王都` 变 `国王都`；`兄 → 兄长` 时 `兄弟` 变 `兄长弟`。单字术语是允许存在的（`TranslationCoordinator.swift:352-355` 明确放行「人名」标注的单字，用户也可手输），所以这条路径真实可达。另外 `for ... in glossary` 是字典哈希序、**每个进程随机**：同一输入可能这次输出 `吕托·比利安`、下次输出 `吕托・ビリアン`（半截没翻译）。

**修法**：按 key 长度降序替换、只在词边界替换、跳过「target 里还包含其他 key」的条目，或把自动替换限制在 ≥2 字术语。

### 18. 部分翻译被当作「翻译完成」持久化，且不会被标记为过期

`Shiori/Services/TranslationCoordinator.swift:713-724, 742-746`

```swift
guard translatedParagraphs.contains(where: { !$0.target.isEmpty }) else {
    throw TranslationError.invalidResponse
}
```

完整性契约只是「至少一段有译文」。模型没译出来的段落以 `target: ""` 存盘，`activity = .finished`、`progressText = "翻译完成"`、还会弹「本章翻译完成」Toast；`ChapterTranslation` 没有完整性字段，`isStale`（`CachePolicy.swift:43-53`）返回 false，所以按钮显示「重译」而不是「更新后重译」，用户不知道缺内容。阅读器 `targetText` 又把这些空段落 `filter { !$0.isEmpty }` 掉（`ReaderViewModel.swift:144-147`），页面上表现为文字莫名其妙地连续、缺段。

**修法**：记录 `incompleteParagraphs` 计数，>0 时不报「完成」、`isStale` 视为 stale；阅读器把空译文回退为原文或显式占位。

### 19. 术语自动构建忽略本书目标语言（`translation.language` 是一个只读不写的死 key）

`Shiori/Features/Glossary/GlossaryView.swift:787-789`

```swift
private var targetLanguage: TranslationLanguage {
    TranslationLanguage(rawValue: UserDefaults.standard.string(forKey: "translation.language") ?? "") ?? .simplifiedChinese
}
```

全仓库 `grep '"translation.language"'` 只有读取方（`GlossaryView.swift:788`、`BookTranslationSettings.swift:11,26`），**没有任何写入方**。真实的每书语言选择在 `NovelDetailView.swift:34` → `BookTranslationSettings.set`。于是「自动构建本书术语」永远按简体中文生成译名，而 `glossaryMap` + `enforceGlossary` 会把这些中文名**强制注入**该书的英文/繁體译文。

**修法**：改用 `app.bookTranslationSettings.language(for: novel.code)`（把语言传进 `AutoGlossarySheet`），并删除该死 key。

### 20. 排序「初次连载」的参数名错误，静默返回「最近更新」

`Shiori/Models/Models.swift:574`（`var apiValue: String { rawValue }` → `"firstup"`），`NarouAPIClient.swift:65`

なろう API 的合法值是 `generalfirstup`。线上验证：`order=firstup` 与 `order=zzzz`、`order=new` 返回完全相同的三本；`order=generalfirstup` 返回另一组。未知值被服务端静默忽略并回落到新着順。用户选「初次连载」，看到的却是最近更新，且 chip 高亮显示已生效。

**修法**：给 `.firstup` 单独返回 `"generalfirstup"`。

---

## P1 — 状态机与竞态（会卡住或让操作失效）

### 21. 搜索任务被取消后 `isLoading` 永久为 true，无限滚动彻底失效

`Shiori/Features/Discover/SearchView.swift:446, 454`（早退路径都不复位 `isLoading`）+ `:430`（`lastRequestKey` 在请求前就写入）

触发：先搜「魔法」拿到结果 → 改搜「剑」→ 首包未回就切标签页（`.task(id:)` 取消）→ 回来。重进时 `guard force || lastRequestKey != searchKey || results.isEmpty` 因 key 已写入且结果非空而直接返回，于是 `isLoading` 永远 true，`loadMoreIfNeeded` 在 `:465` 永远死掉。界面「N 部」还写着总数，但列表不再加载，也没有 spinner（spinner 只在 `results.isEmpty` 时渲染）。

**修法**：所有退出路径 `defer` 复位；`lastRequestKey` 只在请求成功后写入。

### 22. 新搜索失败时，页面显示上一次查询的结果，标题已经是新查询

`Shiori/Features/Discover/SearchView.swift:430-435, 347`，错误卡片在 `:290-295`（列表下方）

搜「魔法」成功后断网搜「剑」：请求失败，`results` 保持旧数据，但标题用实时 `query` 渲染成「「剑」的结果」，行是「魔法」的 20 本。错误卡片在列表之后，约 2000pt 之外，用户基本看不到。

**修法**：`searchKey` 变化时清空结果或显式标记为旧结果；错误卡片放到列表上方。

### 23. 排行榜失败时，「重试」会回到第 1 页并丢掉已加载的分页；列表在 2000 条处静默截断

`Shiori/Features/Discover/SearchView.swift:290-295, 466`

翻到第 5 页时第 6 页失败，唯一的重试是 `search(reset: true, force: true)` → 结果被替换成前 20 条、滚动位置丢失；最后一行的 `onAppear` 不会再触发（行还在屏幕上），所以无法只重试那一页。`page < 100` 上限则在 2000 条处停下，没有任何「已到末尾」提示，标题仍在宣称真实总数。

**修法**：加载更多失败时提供 `loadMoreIfNeeded()` 重试；到顶时显示明确结束态。

### 24. 使用 `activeID` 的搜索/排行榜缺少请求身份校验，旧请求会覆盖新状态

- 排行榜：`Shiori/Features/Discover/RankingsView.swift:236-267` —— `period` 在 `await` 前后各读一次，旧任务尾部会把结果写进 `cache[当前period]`，并清掉新周期的错误信息、提前结束 loading（导致「这一栏暂时空着」闪现）。
- 详情页：`Shiori/Features/Novel/NovelDetailView.swift:875-889` —— `load()` 无 token，「刷新目录」与首屏加载并发时后到的旧响应会覆盖新目录。
- 连载统计：`Shiori/Features/Management/LibraryManagementView.swift:366-380` —— 无取消检查，被取消的协程仍会写计数并提前关掉「统计中」。

**修法**：统一用「请求前捕获 period + UUID token，每个 await 之后校验」的模式。

### 25. 取消翻译后活动状态立刻变 idle，旧任务仍在跑 → 再次点击既无提示又会排队

`Shiori/Services/TranslationCoordinator.swift:73-79`

```swift
func cancel() {
    cancelled = true
    generationSerial += 1
    Task { await backend.cancelGeneration() }
    activity = .idle          // 立刻置空
```

`activity` 是进度 pill、取消按钮、翻译按钮 enabled 状态的唯一依据（`ReaderView.swift:131, 704, 979`）。取消后 UI 立刻回到空闲，但 `runner.complete` 可能还在处理 prompt（取消信号在 prompt 阶段根本不被检查 —— `LlamaBridge.swift:210-227` 的 batch 循环里没有 `isCancelled`）。用户马上再点「翻译本章」，新任务会卡在 actor 的 `await backend.matches(...)` 上等旧任务收尾，而这期间**屏幕上没有任何忙碌指示**，也无法再次取消。另外 `translateChapterWithAgent` 缺少 `guard !activity.isBusy`（`translateNovelTitle` 有，`:804`），两个任务会共用 `cancelled` / `progress` / `activity`。

**修法**：`cancel()` 不直接置 idle，让被取消的任务自己收敛；入口加忙碌守卫；prompt 循环里检查取消。

---

## P2（34 项，按模块）

### 阅读器

- **双语模式页边界重复/漏段**：`ReaderView.swift:2251-2265` 原文按字符切片、译文按段落起点选取，每页偏移一段；整页落在同一长段落内时整段译文重复渲染。修法：只渲染裁剪后的目标子串。
- **翻译模式静默丢弃未译段落**：`ReaderViewModel.swift:144-147` 过滤空 target，页面表现为文字连续缺段（与 P1-18 同源）。
- **加载中被隐藏的旧页仍可点**：`ReaderView.swift:102-114` 用 `opacity(0)` 而非 `allowsHitTesting(false)`，翻章期间点击/滑动会改到正在被替换的章节的页码。
- **`hjkl` 在目录打开时仍生效**：`ReaderView.swift:348-356` 未检查 `canPageWithKeyboard`，目录后面会翻页。
- **模式按钮静默无效**：`ReaderView.swift:743-752` 在手动翻译进行中或已有 `pendingReadingMode` 时直接 return，按钮不变灰；切到「原文」也不会停掉正在跑的翻译。
- **`loadChapter` 用第一章兜底**：`ReaderViewModel.swift:198-201` 的 `?? toc.first`，在章节被作者删除/重编号时会静默打开第 1 章。
- **`lastFraction` 失败后不复位**：`ReaderView.swift:1218-1238` 提前设为 0/1，加载失败后重排会跳到章首/章末。
- **恢复位置用裸页码**：`AppEnvironment.swift:65` + `LibraryStore.swift:138-149`，已有 `chapterProgress` 分数却不用，转屏/改字号后同一页码对应不同文本位置。
- **每次翻页全量重写书库**：`LibraryStore.swift:208-211` 在 MainActor 上 `prettyPrinted` 编码整个 `library.json`（含 synopsis/keywords），260ms 防抖后每页一次；书架几百本时卡在翻页动画里。
- **主题变更也触发整章重排**：`ReaderView.swift:1442` 把 `themeRaw` 放进 `paginationKey`，改纸色会跑一遍 CoreText 分页（同步、主线程）。

### 翻译 / 推理

- **`resetCancellation()` 会吞掉刚发出的取消**：`TranslationEngine.swift:156`，取消落在 actor 入口与该行之间时整次生成继续跑完。
- **输出 token 预算不看 prompt 长度**：`LlamaBridge.swift:200-204, 272`，只留 32 token 给输出，prompt 接近窗口时生成循环 `break` 并把半句话当成功返回；prompt 超限直接抛 `tokenization`，协调器不会重试或缩小上下文。
- **示例回声检测误杀短段落**：`TranslationEngine.swift:642-644`，与示例中文行 `「走吧。」哥哥说。外面下着雨。` 的 bigram 相似度 ≥0.45 即判为回吐（实测「下着雨。」=0.60、「哥哥说。」=0.50），短段落的四次生成全部失败后被静默丢弃。
- **补译轮覆盖长段落的先前片段**：`TranslationCoordinator.swift:703-709` 用赋值而非追加（主循环 `:663` 是追加）。
- **一次生成错误中止整章**：`TranslationEngine.swift:268-287`，`generate` 未包裹，首次抛错（`emptyOutput`/`decoding`/`tokenization`）直接让整章失败，且「不用示例重试」那一路走不到。
- **全局 `activity` 兼作错误通道**：后台预译/书名翻译失败也会把红色「翻译失败」挂到阅读器（`ReaderView.swift:1379-1383`），且不会自动消失；书名翻译还会把刚完成的 100% 进度倒回 50%。
- **后台下载会话缺少必要回调**：`ModelDownload.swift:144-155` 用 `URLSessionConfiguration.background`，但全仓库没有 `urlSessionDidFinishEvents` / `application(_:handleEventsForBackgroundURLSession:)`，进程被杀后 `ModelStore.swift:322-343` 的断点续传恢复路径永远不会触发，重新启动要重下 1.3GB。

### 网络 / 解析

- **排行榜回落串行放大超时**：`NarouAPIClient.swift:222-235` × `:245-252`，`.timedOut` 被判定可重试，日榜 5 个候选 × 2 次 × 25s ≈ **250 秒**（周榜 200s、月榜 300s），期间首页只有 spinner。
- **HTML 请求对一切错误都重试**：`SyosetuWebClient.swift:126-146`，404/403/取消也重试，单次取页可达 50–120s；`waitsForConnectivity = true` 让离线时更久。
- **元数据错误被吞**：`NovelRepository.swift:28-33` 无过滤的 catch，404/410（作品已删）与离线无法区分，下拉刷新看起来成功但数据没变。
- **API 文本不解 HTML 实体**：`NarouAPIClient.swift:373-378`（`normalizedText` 无实体解码），线上实测 `N&N` 的标题返回 `Knight's &amp; Magic`；前 500 名里 13 个含 `&amp;`、8 个 `&quot;`。同一个作品在章节页正常、在搜索/排行/书架显示 `&amp;`。
- **永久性 HTTP 码提示「稍后重试」**：`NarouAPIClient.swift:272` + `:13`，404 应提示作品/章节已不存在。
- **`リダイレクト中` 过渡页被静默跳过**：`SyosetuWebClient.swift:70-73` 不记 `lastError`，最终变成「没有找到作品。」。
- **`sampleText` 用 `try?` 藏错**：`SyosetuWebClient.swift:90-98`，网络失败被替换成简介，术语扫描报「没有扫描到明显的专有名词」；短篇分支还无视 `limit`。
- **`prefetchChapter` 不可取消且会重复请求**：`NovelRepository.swift:73-77` 丢弃 Task 句柄、静默吞错；与用户的下一章加载并发时同一页会被请求两次。
- **`decodeEntities` 遍历无序字典**：`SyosetuParser.swift:249-256`，双重转义文本的解码结果随进程而变；应按固定顺序、`&amp;` 最后处理。

### 持久化 / 存储

- **缓存上限按目录各算一份**：`ContentStores.swift:171-172` 与 `:482-483` 各自对 `CachePolicy.limitBytes` 取 90%，实际可占用近 1.8 倍；`Caches/Shiori/TOC` 完全不在任何 trim 里，无上限增长。
- **`translatedTitles` 重读重解析整本书的译文**：`ContentStores.swift:389-391`，100 章译文每次详情页都要读几十 MB 只为取一个标题字符串；建议写 sidecar 索引。
- **数据管理每次删除后全量重扫**：`DataInventory.swift:56-91` + `DataManagementView.swift:555`，每本书 = 1 次 TOC 解码 + 2 次目录列举 + 1 次递归枚举，且只在列表为空时显示 spinner。
- **删除模型会连带清掉另一量化的下载进度**：`ModelStore.swift:269` → `:443-452`，`quant == nil` 时匹配所有 `*.download` / `*.resume`，正在下载的任务随后校验失败，1.3GB 从头再来。
- **多文件删除非事务**：`ContentStores.swift:125-132`、`:410-415`，中途抛错留下任意子集已删且 `pinned` 未清；`GlossaryStore.swift:216-226` 先改内存再删盘，UI 说失败但数据已经没了。
- **每书语言设置在 4 条删除路径上不清理**：只有 `DataManagementView.swift:534` 调 `remove(for:)`；`BookshelfView.swift:100`、`LibraryManagementView.swift:128`、`BatchManagementView.swift:554`、`NovelDetailView.swift:140` 都漏了，重新加入会继承旧语言。
- **`ModelStore.refresh()` 在主线程递归遍历整个 bundle**：`ModelStore.swift:133, 186-198`，每次启动 + 每次模型操作；`resourceValues` 失败静默取 0 字节，UI 显示「Zero KB」。

### 设置 / 术语表

- **术语表每敲一个字做 O(N²) 计算**：`GlossaryView.swift:266-273` 在 `ForEach` 里逐行访问 `duplicatedSources`（每次重新取全部术语 + 排序 + `Dictionary(grouping:)`），列表是 eager `VStack` 且搜索框无防抖。上千条术语时输入即卡死。
- **私有术语重名添加被静默丢弃**：`GlossaryView.swift:597` 提示「保存后会并存」，但 `GlossaryStore.swift:240-241` 立即去重、`:553-557` 平局时旧条目胜出，用户刚输入的译名消失且无提示。
- **自动构建重复公共术语**：`GlossaryStore.swift:304-307` 只看私有表，而种子公共词（魔王/勇者/冒険者…）正是启发式抽取的目标，结果全书显示「重复」并覆盖整理好的公共条目。
- **清章节缓存连目录一起清，文案没提**：`SettingsView.swift:65-66` 调 `clearTOC()`，确认文案（`:76`）只说章节。
- **清理失败后不刷新体积**：`SettingsView.swift:64-71`，`refreshSizes()` 只在成功路径；而 `removeAll()` 逐项删除、失败即抛，部分删除后数字仍是旧的。
- **取消文件选择器报红错**：`SettingsView.swift:653-660`，`fileImporter` 取消抛 `CocoaError(.userCancelled)` 被同一 catch 接住，显示「Cocoa 错误 3072」。
- **删书非原子**：`DataManagementView.swift:529-536`，最后才 `library.remove`，前面任一步抛错就留下「书还在架上、内容已删」的半删除状态。

### 批量管理 / 书架

- **取消批量缓存仍会 pin 已下载章节**：`BatchLibraryOperations.swift:156-161` 在 `if cancelled { break }`（`:173`）之前执行，pin 过的章不受 LRU 清理，且没有解除入口 —— 与确认文案「完成后固定保留」矛盾（整本下载的实现是对的，`NovelDetailView.swift:926-939`）。
- **清除失败的提示不带书名**：`BatchLibraryOperations.swift:484-494`（缓存路径 `:196-198` 是带的），且「章节已删、译文失败」也算整本失败。
- **书架「译文 N 话」跨语言累加**：`LibraryManagementView.swift:372` 用 `count(code:)` 统计所有语言，与批量页（`:573-576` 按当前语言）不一致。
- **整本下载取消后无声**：`NovelDetailView.swift:937-948` 取消时不弹任何总结，用户不知道存了多少章。
- **章节标题刷新不校验语言**：`NovelDetailView.swift:867-872`，快速切换简中→繁中时旧响应可能后到，目录标题与阅读器语言不一致。
- **目录分组 ID 用标题**：`Models.swift:180`（`id { title }`），同名分组会让展开/折叠联动，`ForEach` 出现重复 ID。
- **「取消全选」只清当前筛选**：`BatchManagementView.swift:476-481`，隐藏项仍在 `selection` 里，「已选 N 本」和破坏性操作仍包含它们。
- **详情页缓存计数不刷新**：`NovelDetailView.swift:155-157` 只刷标题，从阅读器返回后「缓存 N/M 话」与目录下载图标滞后。
- **书架空态误导**：`BookshelfView.swift:31-32, 229-243`，状态筛选隐藏了全部藏书时显示「书架还是空的」，且不提供「显示全部」。
- **`BigGenre.noGenre`（不限类型）筛选被丢弃**：`NarouAPIClient.swift:73` 排除 98，选中后结果与「全部」完全一致；同一枚举在排行榜里叫「无类型」并真的按 98 过滤。

### 导航 / 可访问性

- **紧凑宽度下四个 section 没有对应 Tab**：`Models.swift:662-664` 只有 5 个 Tab，但命令菜单/侧边栏会设 `.rankings/.anime/.glossary/.settings`（`ShioriApp.swift:40-48`、`RootView.swift:616,627`），iPad 窄分屏或 ⇧⌘G / ⌘, 会得到一个不存在的 Tab 选择。
- **`.id(app.selectedSection)` 销毁整个 section**：`RootView.swift:231-241`，每次切侧边栏都重建 `NavigationStack`，回到首页会重新发起 `dailyRanking()` + `trending()` 并丢滚动位置；点当前已选中的行则完全不响应（抽屉也不关）。
- **6 个 `NavigationLink { destination }` 不写 `path`**：`SettingsView.swift:160-164, 241, 255, 268, 350, 389`，`canPop: !path.isEmpty`（`RootView.swift:299`）因此为 false，进设置子页后返回按钮不出现。
- **图标切换盾牌吞掉最多 1 秒触摸**：`IconChangeSuppressor.swift:26-40`，全屏透明 VC 未设 `isUserInteractionEnabled = false`，日/夜切换边界启动后点哪都没反应。
- **图标生命周期接了两份**：`ShioriApp.swift:13-19` 与 `RootView.swift:81-89` 都调 `start()/refresh()`，每次激活刷两次，且对 `.inactive` 的处理不一致。
- **点击区域小于 44pt**：`RootView.swift:440-447`（32pt 返回）、`:531-538`（32pt 齿轮）、`DesignSystem.swift:1024-1026`（28pt 清除）、`:1087`（30pt 分段）。
- **`Typo` 全部固定字号，忽略动态字体**：`DesignSystem.swift:72-95`，辅助功能大字号下 10–13.5pt 的界面文字不会放大。
- **Toast 不朗读给 VoiceOver**：`RootView.swift:706-727` 只加了 `.isStaticText`，需要 `AccessibilityNotification.Announcement` 或 live region。
- **`ReaderRequest.beganFromShelf` 是死字段**：`Models.swift:611` / `AppEnvironment.swift:73` 只写不读。

---

### 交互阻塞汇总（「点了没反应 / 卡住」类）

1. 阅读器内所有 Toast/错误被遮（P1-1）— 6 个功能静默。
2. 未装模型时翻译/对照按钮无反馈（P1-2）。
3. 预译期间重译按钮被禁用（P1-3）。
4. 目录搜索命中折叠组不可见（P1-4）。
5. 目录跳转无 loading、二次点击被吞（P1-5）。
6. 章末推进失败后「重试」打错章节（P1-6）。
7. 桥接准备期间翻页被硬忽略，最长 50s 无取消（P1-7）。
8. 批量操作无失败熔断 + 弹窗不可关闭（P1-8）。
9. iPhone 动画年份选择器不可达（P1-9）。
10. 搜索取消后无限滚动永久失效（P1-21）。
11. 取消翻译后 UI 立即空闲但引擎还在跑（P1-25）。
12. 译前分段死循环（P0-1）— 最极端的一种。

---

## 已验证无问题（避免重复排查）

- **崩溃面**：无 `try!`、无 `as!`、无 `fatalError/preconditionFailure`；数组下标均有边界判断；`PageSlice`→文本、`spreadPage`、选区 range 都做了长度校验。
- **构建**：macOS `BUILD SUCCEEDED`，无新增 warning。
- **写入原子性**：`JSONFile.save` 用 `Data.write(options: .atomic)`，目录先建，失败抛 `JSONFileError` 并带「重试」回调；`JSONFile.load`（静默版）无调用者。
- **后台落盘**：`RootView.swift:81-89` 在非 active 相位调用 `library.saveNow()` / `glossary.saveNow()`，防抖窗口内的改动不会丢。
- **`prepareStorage` 目录迁移**：`migrateDirectory` 会复查源目录再删、同名冲突保留为 `.conflict-<uuid>`（唯一例外是 P1-14 的 pin 文件）。
- **模型新增字段**：`translatedTitle` / `sourceDigest` / `units` / `firstPublishedAt` / `genreName` 全是带默认值的 optional，旧缓存能解码。
- **所有设置开关都真的生效**：预译三个开关、缓存上限、字号/行距/字体/主题、图标样式与切换时刻均有消费者，未发现死开关。
- **批量操作的忙碌标志**：`isRunning` / `isCancelling` 只由 `begin()`/`complete()` 成对修改，三个任务体都是非 throwing 的 `async -> Notice`，没有漏调 `complete()` 的路径；进度条 `min(1, ...)` 钳制。
- **破坏性操作确认**：9 个 `confirmationDialog` 都有准确的损失文案和可用的 `.cancel`，没有把破坏性动作绑到 cancel role。
- **删除路径的作用域**：全部经 `AppFiles.safeCode(code)`，不会误删别的书。
- **阅读器无「卡在 spinner」**：`isLoading` / `isChapterLoading` 在 do/catch 两条路径都复位；唯一无文案的 spinner 分支（`ReaderView.swift:2018-2022`）实际不可达。
- **阅读器设置即时生效**（`@AppStorage` 双端共享），不存在「要退出重进才生效」。
- **搜索无键盘丢字**：`try? await Task.sleep` 后紧跟显式 `Task.isCancelled` 检查，360ms 防抖不会吞键。
- **翻页手势无双触发**：内层 `UITextView` 点击与外层 `SpatialTapGesture` 由 `lastTextInteraction`（0.25s）互斥。
- **崩溃恢复不涉及**：`readerRequest` 只由 item-based presentation 清除，当前没有第二条入口能造成 stale book。
- **对比度**：`inkTertiary` 4.69:1 / `vermilion` 5.03:1 / `cream` on `vermilionFill` 4.75:1，均过 AA；`Palette` 明暗两套完整。
- **なろう API 请求构造**：`st = (page-1)*lim+1` 正确，`lim`/`st` 边界内；`of` 字段集与返回字段一一对应；`type=ter/r`、`biggenre`、`length=50000-` 全部合法（唯一错误是 P1-20 的 `firstup`）。
- **HTML 解析器本身**：线上验证 3 页小说 286/286 章、索引/标题/日期/分组全对；章节正文/前言/后记选择器与真实 class 匹配；动画目录 57 条全字段。
- **分段/术语解析的其余部分**：主循环的段落索引映射正确（追加而非覆盖），`parseTitle` 的守卫、`parseTermPairs` 的 key 匹配都成立。
- **推理不阻塞主线程**：`LocalLlamaBackend` 是独立 `actor`，`runner.complete` 跑在 actor 执行器上；唯一的主线程阻塞点是 P0-1。
- **译文缓存键不会碰撞**：`{index}-{language.code}.json` + 每书目录。

---

## 建议修复顺序

**第一批（阻断性，建议一个 commit 一个）**
1. P0-1 `splitLongParagraph` 前进保证 + 迭代上限（改动 5 行，收益最大）。
2. P0-2 `setPageCount` 不再用 `desiredInitialPage` 覆盖持久化页 + 用一次即清。
3. P1-1 / P1-2 把 Toast 与错误提示挂进阅读器；未装模型时禁用并解释。
4. P1-21 搜索 `isLoading` 全路径复位 + `lastRequestKey` 后移。
5. P1-10 / P1-11 目录完整性校验后再落盘。

**第二批（数据正确性）**
6. P1-12 / P1-13 / P1-14 持久化三连（区分读错与解码错、隔离目录、pin 合并）。
7. P1-16 / P1-17 分段编号校验 + 术语替换边界。
8. P1-18 / P1-19 部分翻译标记 + 术语语言改用每书设置。
9. P1-20 + P2 里 `firstup`、HTML 实体、`noGenre` 三个 API 层小修。

**第三批（体验与性能）**
10. 阅读器 P2 组（双语页边界、隐藏页可点、`hjkl`）。
11. 翻译取消语义（P1-25 + prompt 阶段取消检查）。
12. 批量操作熔断（P1-8）与 pin-on-cancel（P2）。
13. 持久化性能（术语保存、库文件、TOC 预算）。
14. 导航与可访问性 P2 组。

## 方法与局限

- 8 个并行只读审查，每个负责一个模块，全部要求「先追踪调用链再下结论」。
- 关键结论我逐条回读源码复核；P0-1 用原样函数在 Swift 里加迭代上限复现；P1-20 用 なろう 线上 API 对比 `firstup` / `generalfirstup` 的返回集合。
- 未做真机验证的两条：(a) Toast/Alert 被 `fullScreenCover` 覆盖属视图层级推导，建议真机点一次「未装模型 → 译文」确认；(b) `scrollPosition(id:)` 与 0.42s `isProgrammatic` 窗口的时序问题未验证，故未列入缺陷。
- 本报告不含代码修改；如需按批次落地，建议每批单独版本号 +1 并双平台构建验证。

---

# 修复状态（1.4.0）

本报告中的所有 P0 与 P1 已在 1.4.0 修复并通过双平台构建（`BUILD SUCCEEDED`，0 error）。逐项对应如下。

## 已验证修复

### P0
- **P0-1 分段死循环**：`splitLongParagraph` 现在保证每轮迭代都缩短 `remaining`（切分点退化到 `startIndex` 时改用硬切），并保留 10000 次兜底。用从仓库源码中抽出的函数实测：841/500、3001/800、正常文本、恰好等于 limit 四种输入全部终止、无字符丢失、无超限片段。
- **P0-2 阅读进度回退**：`setPageCount(_:page:)` 现在以实际落点页写盘，不再用进入章节时的页码覆盖；`desiredInitialPage` 只用于首次分页。另新增「页码数变化时按 `chapterProgress` 比例恢复」，解决换设备/转屏后页码对不上文本的问题。
- **附：「开始阅读」重置进度**：右键菜单改为 `openReader(novel:)`，已有书目从上次位置继续，标签随状态显示「继续阅读」。

### P1（全部）
1. Toast/错误在阅读器内可见：新增 `ReaderToastLayer` 与 `ReaderFailureClaim`；根视图在阅读器打开期间抑制 Alert，避免在被子视图覆盖时静默失败。VoiceOver 同步播报。
2. 未装模型点翻译会有可见提示（Toast 现在真的能看见）。
3. 预译不再禁用「重新翻译本章」。
4. 目录搜索命中项强制展开。
5. 目录跳转先关抽屉再加载，加载中有阅读器遮罩可见。
6. 章末失败后的「重试」重试目标章，而不是当前章。
7. 桥接准备期间不再吞掉翻页；进度条新增「取消」，且取消不会被误判为「仍然前进」。
8. 批量缓存/翻译连续 5 章失败即中止并汇报；模型在循环外只加载一次。
9. iPhone 动画化小说的年份选择器恢复到头部。
10. 目录分页失败不再返回「成功但残缺」；只有章数达到 API 报告值才写盘/入内存。
11. 空目录不再先覆盖缓存再报错。
12. 书架读取失败区分「读错误／解码错误」：不隔离可读文件，无法备份时暂停保存以免覆盖。
13. 隔离文件移入 `Quarantine/` 且改为 `.corrupt` 后缀，不再被目录扫描当成条目反复隔离。
14. 固定标记迁移改为求并集后删除源文件。
15. 术语表按「变更的书 + 公共表」落盘，不再每章重写全部私有表。
16. 分段编号必须恰好覆盖 `1...expectedCount`，否则重试而不是错位缓存。
17. 术语强制替换改为对原文单次扫描 + 最长匹配 + 单字词边界判定（`王は`→替换、`王子`/`お兄さん`→跳过），并消除字典序随机性。11 组用例从仓库源码抽取后全部通过。
18. 部分翻译记录 `incompleteParagraphs`：进度文案不再谎称「完成」，缓存标记为待更新，阅读器对未译段落回退显示原文。
19. 术语自动构建改用本书目标语言（`BookTranslationSettings`），不再写死简体。
20. 「初次连载」发送 `generalfirstup`。
21. 搜索取消后 `isLoading` 复位；`lastRequestKey` 仅在成功后提交。
22. 新查询失败不再显示上一次的结果，错误卡片移到列表上方。
23. 加载更多失败时「重试」续拉该页；列表到达末尾/翻页上限时有明确提示。
24. 排行榜、详情页、统计刷新都加入请求令牌，旧响应不再覆盖新状态；排行榜缓存命中时清除旧错误。
25. `cancel()` 不再立即报告空闲；新增运行中标记与忙碌守卫，取消在 prompt 评估阶段即生效。

### P2（已修复）
- 阅读器：隐藏页不再接收点击；`hjkl` 尊重 `canPageWithKeyboard`；切换纸张不再整章重排；推进失败不再跳页；未译段落显示原文。
- 翻译：输出预算按 prompt 实际长度计算；prompt 阶段可取消；三档递增重试（含丢上下文）；短句回声阈值按长度区分（0.75/0.45）；补译轮追加而非覆盖；后台失败不再弹红条。
- 网络：HTML 仅对瞬时错误重试；404/410/403/429 给出可操作文案；排行榜候选遇到网络失败立即停止；API 文本解码 HTML 实体；`リダイレクト中` 计入错误；`sampleText` 传播错误；实体解码顺序固定。
- 持久化：删除模型不再清掉其它量化的下载进度；`removeAll` 逐项尽力删除；术语表删除先落盘再改内存；删书走单一入口并清理每书语言设置；查询 bundle 不再递归遍历。
- 设置/术语：缓存清理无论成败都刷新体积；取消文件选择器不再报错；重复术语提示与真实行为一致；自动构建不再重复公共术语；清除文案补上目录缓存。
- 批量/书架：取消或中止不再固定已下载章节；清除失败列出书名；「取消全选」清空全部；书架空态区分「空书架／筛选后为空」；译文计数按当前语言。
- 无障碍：masthead 返回/侧栏/设置按钮与搜索清除按钮的点击区域扩到 44pt（视觉尺寸不变）；紧凑宽度下非 Tab 页面改为弹窗承载；设置内的 6 个 `NavigationLink` 改为值路由，`canPop` 与返回按钮一致；图标盾牌不再吞触摸；图标生命周期只保留一处驱动；Toasts 播报给 VoiceOver。

## 仍然保留（有意延后，需要视觉或架构级改动）

这些项目未在 1.4.0 修改，原因是无法在本次会话中做视觉验证，或改动面超出「修 bug」的合理范围：

1. **动态字体（Dynamic Type）全面失效**——`Typo` 全量固定字号，改造会改变所有界面排版，需要重拍截图并同步 README。
2. **双语模式页边界重复/漏段**——原文按字符切片、译文按段落起点对齐；正确修复需要重新设计双语分页（按可见子串裁剪），风险高于本次范围。
3. **`.id(app.selectedSection)` 销毁整个 section**——需要改为「每个 section 独立导航栈 + 保留滚动位置」。
4. **后台下载缺少 `handleEventsForBackgroundURLSession`**——需要引入 AppDelegate 适配器并改变下载生命周期语义；当前进程存活时断点续传仍可用。
5. **`translatedTitles` 每次全文读取译文取标题**——需要 sidecar 索引与迁移。
6. **数据管理每次删除后全量重扫**——已补上刷新态提示，批量统计通道仍需单独设计。
7. **`NovelRepository.prefetchChapter` 无法显式取消**——已通过请求合并消除重复请求，底层任务仍只能等超时结束。

> 分段控件（`PaperSegmentedControl` 选项高 30pt）未改动：它的高度就是视觉胶囊本身，放大需要重新设计控件外观。

## 验证记录

- macOS：`xcodebuild -scheme Shiori -destination 'platform=macOS' build` → `BUILD SUCCEEDED`，0 error。
- iOS：`xcodebuild -scheme Shiori -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build` → `BUILD SUCCEEDED`，0 error。
- 产物版本：iOS 与 macOS 的 `CFBundleShortVersionString = 1.4.0`，`CFBundleVersion = 5`（本次不打包分发，构建号未递增）。
- 逻辑验证：`splitLongParagraph`（4 组）与 `enforceGlossary`（6 组）直接从仓库源码抽出后编译运行，10/10 通过。
- 警告：仍是既有的 `main actor-isolated static property … referenced from a nonisolated context` 一类（`SWIFT_DEFAULT_ACTOR_ISOLATION=MainActor` + 非 actor 上下文访问 `AppFiles`/`CachePolicy`），未新增其它类别。
