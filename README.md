# 栞 / Shiori

一个面向 **iPhone / iPad / Mac** 的非官方「小説家になろう」阅读器。

> 📖 **完整文档（带图 Wiki）：[wiki/Home.md](wiki/Home.md)** —— 安装、阅读器、本地翻译、术语表、架构与 FAQ。

> ⬇️ **下载安装包：[GitHub Releases](https://github.com/xns1997/shiori-reader/releases/latest)** —— 未签名 IPA，用 Sideloadly 侧载；Mac 版为 zip。

```bash
git clone https://github.com/xns1997/shiori-reader.git
```

- iPad 与 Mac 完整适配横竖屏：横屏切换双栏首页、双栏作品页、双列搜索与设置书桌，窗口变窄时自动回退单列
- 三端共享同一套导航语义：iPhone 使用标签栏，iPad / Mac 使用自绘侧栏；窗口窄于阈值时侧栏变为可左滑关闭的抽屉，且启动时保持收起。切换分区会保留滚动位置、筛选、搜索词和已打开页面
- Mac 可用 `⌘R` 刷新首页 / 排行榜 / 动画化；这三页的 masthead 也提供刷新按钮，窄窗口和 iPad 继续使用下拉刷新
- iPhone / iPad 上，作品页、完整目录页、设置与数据管理统一使用系统导航栏；详情页滚动时才在顶栏淡入书名，返回与 swipe-back 保持原生（Mac 使用自绘 masthead）
- iPhone / iPad 的 chrome、目录、设置和按钮支持动态字体（大字号下不截断），常用控件至少 44pt 命中区；iPad 触控板 / 鼠标有悬停反馈，长页面显示滚动条
- iPhone 保持竖屏单列阅读，使用标签栏；iPad / Mac 使用自绘书卷侧栏与原生窗口控制
- iPad 横屏与 Mac 宽幅窗口自动进入双页跨页阅读；iPad 竖屏、窄窗口和手机保持单页，书脊保留为纯留白与一条极细折线
- 首页、今日热榜、推荐、搜索、书架、书籍管理与术语表；侧栏“发现”提供排行榜与动画化小说，iPhone 可从顶部“发现”菜单进入
- 原文、译文与左右对照均支持横向滑动、点击两侧、底部箭头、方向键 / 空格 / PageUp / PageDown 翻页
- 章节边缘继续拖动可跨章：末页向左拖进入下一话首页，首页向右拖回到上一话末页；拖得更远则回到上一话开头，边缘箭头与进度环提示落点并有触感反馈，过章时整页滑动衔接，未过阈值会回弹
- 章首在正文内显示话数与标题；上一章末页在左、右页空白时，右页衔接下一章首页并显示上一章信息
- 阅读排版可调：字号、行距、明朝 / 黑体、和纸 / 素白 / 墨夜 / 青瓷主题
- 本地 GGUF 翻译（默认 `Index-Translate-2B.Q4_K_M.gguf`），原文 / 译文 / 左右对照三种阅读模式；Index-Translate 2B 的 12 个量化档位（0.99–3.90 GB）在应用内自行下载、切换、删除，切换时先备新再删旧
- 多模型管理：Index-Translate 2B / MiniCPM5 2B / Qwen4-35B-A3B / 本地 GGUF；顶部模型 chip + 版本意图 chip 二级筛选，模型说明收进详情弹层，版本行显示体积、分片数与本机兼容性，支持多分片后台下载、断点续传与整体校验
- 程序化封面：按作品编码稳定生成深色墨色封面，竖排标题、大首字、双细框、纸纹与朱印；不请求远程图片，小尺寸自动收敛为字标
- 性能估算：模型详情按「权重 + KV + 运行时」估算峰值内存，并给出首次加载、解码速度与每章耗时；翻译后自动用本机 token 指标与章节耗时校准，标出本机实测 / 参考同系列 / 初步估算三档置信度与误差范围
- 关于页提供开源组件与许可证全文：llama.cpp（MIT）、Index-Translate / MiniCPM5 / Qwen4（Apache 2.0）；模型权重不随 App 分发，按需下载
- 翻译中断可恢复：翻译途中被闪退/强制退出打断时，会在作品页提示「上次翻译被中断」，可一键从头重译那几话（不续接半成品输出）
- 翻译操作与进度合并成阅读器右下角的一个胶囊：空闲时是「翻译本章 / 翻译下一话」，翻译中变成单条进度，显示第几话、已完成 / 总数与还剩多少话，并可随时取消（批量选择的多章任务同样在这里报进度）
- 书名与章节标题独立翻译：术语表建立后先翻译本章标题，首次翻译时生成独立书名译名；原文标题始终保留，译文 / 对照模式的标题栏与目录显示译名
- 公共术语表与每本书的私有术语表分别存储：公共表全局可编辑，本书私有表单独存取并覆盖同名译名
- 术语表支持手动增删改、启用 / 停用；术语提取会扫描人名（日式 / 中式 / 西式）、地名、组织、设定词、拟声词与名词，返回原文、译名和类型说明，私有术语按原文去重后写入本书私有表
- 阅读器支持选中原文词语，从系统「复制 / 查询 / 翻译」菜单直接「加入术语表」或「编辑术语」：已有词条进入编辑状态，新词以「待添加」状态预填原词，译名可先留空
- 章节 / 译文自动缓存按最近使用轮换，两者合计共享一个上限（默认 256 MB，可在设置中切换 128 / 256 / 512 MB）
- 显式“缓存全本”会固定保留，不参与自动淘汰；译文缓存带原文与术语指纹，内容变化后会标记为待更新
- 已缓存目录 / 章节的书在接口暂时不可达（离线、403、超时）时也能直接打开作品页和阅读器：先用本机目录与章节，网络恢复后再后台刷新；未缓存作品和首屏榜单仍需要网络
- 加入书架会立即缓存作品元数据（标题、作者、简介）并预热目录；目录与章节一起放在离线区，不会因系统清理 Library/Caches 而拆散；「缓存全本」每章失败自动重试最多 3 次，跑完后若有未完成章节，作品页底部会出现「重试未完成」只补这些章节
- 书架与书籍管理支持「批量管理」：多选藏书后一键「全部缓存」或「全部翻译」（整本逐章，已有内容自动跳过），也可批量清除缓存或移出书架；长任务显示进度并支持取消
- 作品页目录、完整目录页与阅读器目录都支持「选择」章节：点选任意章节，或用「后 10 / 20 / 50 章」「全部」快速圈定范围，再一键缓存或翻译所选；作品页另有「章节操作 → 翻译本作」按已缓存 / 前 3 / 5 / 10 话快速开始
- 作品页内联目录、完整目录页与阅读器目录抽屉共用一份实时状态和同一套行样式：每一话标出「已缓存 / 已翻译」，在阅读器里翻译、预缓存，或从目录批量处理后，作品页目录与「缓存 N / M 话」计数同步更新，返回时无需重进页面
- 完整目录页与另外两个目录保持一致：同样的分组头、话数、状态标记和「读到这里」，并补上了「选择」多选与批量缓存 / 翻译；修复了数百话的长作品在 macOS 上展开完整目录后持续占满 CPU、界面卡死的问题
- 目录按站点真实的「章」分组：小説家になろう 的目录每 100 话分一页，且章标题只出现在该章起始的那一页，以前每页开头那一段会被错切成名为「正文」的大章节；现在跨页续写的话数留在原章节内，已缓存的旧目录也按同一规则修正。分组唯一键是「大章节名 + 首话序号」，多个同名大章节（如反复出现的「番外編」）各自独立展开 / 收起，「读到这里」只展开当前话所在的那一组
- 翻译智能体：先通读全章扫描术语，查询公共 / 私有术语表，缺失项自动写入本书私有表；再按页翻译，并根据上下文窗口动态携带更多前文（Mac 默认 16K，iPhone / iPad 默认 8K）
- 目标语言按书设置：在作品简介页选择语言，阅读器与翻译都使用该设置；原文、译文与对照模式都支持翻页
- 阅读器底部直接提供“原文 / 译文 / 对照”开关与“重新翻译本章”按钮，不再弹出翻译面板
- 阅读器目录改为左边缘抽屉：支持拖拽关闭、遮罩点击关闭、章节搜索与当前话定位，每话显示已缓存 / 已翻译标记；macOS 与 iPad 指针悬停有底色与抬升反馈
- 设置中提供集中式“数据管理”页：可删除整本书、单独删除本书译文，或展开到章节删除单章译文
- 应用图标双版本（晴日书卷 / 月下书页）：在「设置 → 外观 → 应用图标」固定其一，或按可调的白天 / 夜晚时间自动切换；iOS 26.1 起切换会弹系统确认框（更早的系统会尝试静默）
- 应用内直接下载翻译模型：Index-Translate 2B、MiniCPM5 2B 与 Qwen4-35B-A3B 官方 GGUF；优先魔搭，失败后自动切换 Hugging Face，支持多分片、进度、取消、GGUF 校验与断点续传
- 用户数据、离线章节、模型与可清理缓存分层存储，大文件不进入 iCloud 备份
- 排行榜支持日榜 / 周榜 / 月榜，并可在大类间筛选；动画化小说直接读取官方动画化作品页，按动画播出季度分组，可按年份切换
- 搜索页提供异世界、转生、恶役千金、作弊、恋爱、奇幻、校园、日常、动画化、书籍化等预设标签
- 阅读进度、阅读状态、置顶和离线管理

## 截图

| iPad 横屏 · 首页 | Mac · 双栏首页 | iPhone · 竖屏 |
| --- | --- | --- |
| ![iPad 横屏首页](Screenshots/ipad-landscape-home.jpg) | ![Mac 首页](Screenshots/mac-home.jpg) | ![iPhone 首页](Screenshots/iphone-home.jpg) |

| iPad · 双页阅读 | iPad · 左右对照 | iPad · 作品页 |
| --- | --- | --- |
| ![iPad 双页](Screenshots/ipad-spread.jpg) | ![iPad 左右对照](Screenshots/ipad-bilingual.jpg) | ![iPad 作品页](Screenshots/ipad-landscape-detail.jpg) |

| iPad · 章节衔接 |
| --- |
| ![iPad 章节衔接](Screenshots/ipad-chapter-bridge.jpg) |

| iPad · 搜索 | iPad · 设置 | iPhone · 阅读 |
| --- | --- | --- |
| ![iPad 搜索](Screenshots/ipad-landscape-search.jpg) | ![iPad 设置](Screenshots/ipad-landscape-settings.jpg) | ![iPhone 阅读](Screenshots/iphone-reader.jpg) |

| iPad · 排行榜 | iPad · 动画化小说 |
| --- | --- |
| ![排行榜](Screenshots/rankings.jpg) | ![动画化小说](Screenshots/anime-novels.jpg) |

| iPad · 竖屏单页译文 | iPad · 目录抽屉 |
| --- | --- |
| ![iPad 竖屏单页译文](Screenshots/ipad-portrait-translation.jpg) | ![目录抽屉](Screenshots/reader-toc-drawer.jpg) |

### 程序化封面

没有官方封面时，栞用作品编码生成一套稳定的「墨色文库」封面：深色渐变、竖排标题、大首字水印、双细框、纸纹与朱印。尺寸变小时会收敛为字标，不会把标题硬塞进 39 px 的缩略图。

| 书架封面 |
| --- |
| ![书架封面](Screenshots/bookshelf.jpg) |

## 翻译智能体

每次翻译新章节时，智能体按以下顺序工作：

1. **通读并扫描全章**：片假名专名、引号内名称、常见奇幻设定词，以及带称呼 / 说话动词的汉字人名，都会成为候选术语；不再把整句或日常寒暄当成术语。
2. **查询合并术语表**：公共术语和本书私有术语一起查询；已有启用译名优先，已有空译名的私有词会被补全，公共词和用户明确停用的词不会被智能体覆盖。
3. **主动补全缺失译名**：未收录的候选项由模型结合首次出现的前后文确定译名。目标会过滤整句、含日文假名的回声、日常物品和疑似书名幻觉；只有通过校验的译名才会写入本书私有术语表，来源标记为“自动”。
4. **翻译书名与章节标题**：术语表落盘后，先用同一份术语表翻译本章标题；如果这本书在当前目标语言下还没有书名译名，再独立翻译书名。标题译名与正文译文分开保存，原文标题不被覆盖。
5. **带上下文逐页翻译**：以约一页正文为一个翻译单元，Mac 默认 16384、iPhone / iPad 默认 8192 token 上下文，按上下文预算动态携带前文单元（4096 时约两页，8192 时约四页，16384 时更多）；开头不足时只用已有内容。每个单元都保留译文，供缓存与后续重试使用。
6. **目标语言按书设置**：在作品简介页选择目标语言，按作品保存在 `UserDefaults` 的 `translation.bookLanguages` 中；打开阅读器、生成译文和读取译文缓存都使用该设置。对照模式以原文的 CoreText 分页为单位，与原文模式共享页边界和页码；译文模式使用自身目标文本分页。
7. **阅读器内联控制**：底部提供“原文 / 译文 / 对照”三段开关；翻译按钮与全部翻译进度合并到右下角一个胶囊里——空闲时是“翻译本章 / 翻译下一话”，翻译中变成单条进度（第几话、第几页或「正在构建术语表」）并可随时取消；范围任务的进度同样落在这个胶囊上。没有译文时点击“译文 / 对照”会自动开始翻译（需已安装模型），已有译文则立即切换；术语更新后按钮会显示“更新术语后重译”。

| 阅读器 · 翻译胶囊 | 章节选择 |
| --- | --- |
| ![翻译胶囊](Screenshots/translation-capsule.jpg) | ![章节选择](Screenshots/reader-toc-selection.jpg) |

### 译文缓存结构

缓存不再只是“整章一段文本”，而是一份带单元索引的文档，按作品 / 话 / 语言保存：

```swift
struct ChapterTranslation: Codable {
    let novelCode: String
    let chapterIndex: Int
    let language: TranslationLanguage
    let paragraphs: [TranslatedParagraph]   // 阅读器按段渲染
    let glossarySnapshot: [String: String]
    let sourceDigest: String?                // 原文指纹
    let glossaryDigest: String?              // 合并术语指纹
    let pageCharacterBudget: Int?            // 翻译时的约一页字符预算
    let agentVersion: Int?
    let autoGlossaryAdded: Int?
    let units: [TranslationUnit]?            // 旧缓存可缺失

    struct TranslationUnit: Codable {
        let index: Int
        let paragraphIndexes: [Int]          // 对应原文段落
        let source: String
        let target: String
        let contextUnitCount: Int            // 实际带入的前文页数
    }
}
```

`units` 让缓存既能继续按段显示，也能在未来做单元级重试或增量更新；`contextUnitCount` 明确记录这一页实际参考了几页前文。旧版本的缓存没有 `units` 也能解码，不会因升级失效。

## 缓存与术语

### 缓存

- **自动缓存**：阅读时缓存的章节、生成的译文共享设置里的同一个上限（默认 256 MB，可调 128 / 256 / 512 MB），各自按一半预算做 LRU，合计不会超出所选数值；目录缓存另有 16 MB 上限。超过上限时只清理自动缓存。
- **离线固定**：作品页的“缓存全本”会把章节标记为固定内容，写入 `chapter-pins.json`；这些章节不会被自动清理，也不会随系统清理 `Library/Caches` 而丢失，只有手动清除对应作品或全部缓存才会删除。
- **翻译缓存**：译文按作品 / 话 / 语言保存，同时记录原文 SHA-256 与合并后术语表的指纹。原文或公共 / 本书私有术语发生变化时，旧译文会保留但标记为“待更新”，重新翻译后覆盖。
- **目录与元数据**：目录保存离线副本；联网时优先更新，失败时回退本地目录。网络层另有 HTTP URLCache。
- **兼容迁移**：旧的 `glossary.json` 会自动拆分为公共表与私有表，并备份为 `glossary.migrated.json`。

### 术语表

- **公共术语**：`Glossaries/public.json`，所有作品共享，可从全局术语页编辑。
- **本书私有术语**：`Glossaries/private/<作品编号>.json`，只属于当前书；本书页的术语编辑器可切换作用范围。
- **读取顺序**：公共术语先合并，本书私有术语后合并；同名原词由私有译名覆盖，再注入翻译提示词。
- **阅读器选词**：在原文或对照模式选中日文词语后，系统文本菜单会在复制、查询、翻译等操作旁显示术语操作；已有词条直接编辑，新词加入本书私有表。

| 本书私有 + 公共术语 |
| --- |
| ![术语表](Screenshots/glossary-book.jpg) |

## 自适应推理调度

本地推理不应该把所有设备当成同一种机器。`InferencePolicy` 在每次生成前后重新读取：

- `hw.perflevel0.logicalcpu` / `hw.perflevel1.logicalcpu`：性能核与能效核数量
- `hw.logicalcpu`、物理内存：设备规模
- `ProcessInfo.thermalState`：正常 / 偏热 / 严重 / 临界
- `isLowPowerModeEnabled`：低电量模式

正常状态下，生成和预处理使用除 UI 保留核之外的全部逻辑核心；低电量模式收敛到性能核，严重热压力下进一步降到性能核减一，临界状态下只保留少量线程并插入 1.2 秒冷却。batch 大小按设备规模在 128 / 256 / 512 间选择，token 循环每 32 个 token 检查一次热状态。实现见 [InferenceScheduler.swift](Shiori/Services/InferenceScheduler.swift) 与 [LlamaBridge.swift](Packages/LlamaBridge/Sources/LlamaBridge/LlamaBridge.swift)。

## 异常处理

- 持久化错误统一由 `AppErrorReporter` 汇总：常规界面用根视图 Alert，阅读器内则转换为顶部可关闭的内联卡片（阅读器是独立 presentation，根视图的 Alert 与 Toast 都会被它盖住）。可重试的操作提供“重试”按钮。
- 书架、公共/私有术语、章节缓存、译文缓存、固定标记和目录缓存均使用可区分的读取错误；损坏 JSON 会被移到同级 `Quarantine/` 目录的 `*.corrupt` 备份（不再保留 `.json` 后缀，避免被目录扫描当成新条目反复隔离）。区分“读取失败”与“解码失败”：前者不隔离文件，且会暂停保存以免用空数据覆盖唯一副本。
- 目录（TOC）只有在章数达到 API 报告的章数时才会写盘；分页中途失败会抛错并回落到缓存，而不是把截断的目录当成完整结果缓存下来。
- 缓存删除改为抛出错误，界面只在真正成功时显示成功提示；多个文件逐个删除、失败不中断，最后汇总失败项，清理后无论成败都会重新统计体积。
- 网络 API 只对瞬时错误（超时、连接中断、429、5xx）做一次短退避重试；404/410 不再重试并给出“作品或章节已不存在”的说明。排行榜候选日期遇到网络失败立即停止，不再逐个日期耗尽超时。
- 章节/译文缓存写入失败不会阻断本次阅读，但会提示缓存不可持久化；批量缓存/翻译在连续 5 章失败后自动中止并汇报，避免离线时把弹窗锁住数小时。
- 模型目录读取、移除、下载校验和暂存清理错误均有独立处理，模型文件损坏时会回到可重试状态。
- 翻译输出带示例回声防护：小模型偶尔会把提示词里的格式示例（「走吧。」哥哥说。外面下着雨。）当成译文鹦鹉学舌，解析层会按行过滤并做相似度校验（含轻微改写），命中后自动改用无示例提示词重试；agentVersion 低于当前版本的旧译文缓存一律标记为待更新。
- 长段落切分保证每次迭代都缩短剩余文本，不会再因切分点退化到下标 0 而无限循环（曾会导致主线程硬冻结）。
- 移除 `fatalError`、`try!`、`as!` 等崩溃路径，并清理解析器中的强制范围转换。

核心实现：[AppErrorReporter.swift](Shiori/App/AppErrorReporter.swift)、[AppFiles.swift](Shiori/Services/AppFiles.swift)、[ContentStores.swift](Shiori/Services/ContentStores.swift)。

## 数据存储与模型下载

### 存储分层

- **用户数据**（`Application Support/Shiori`，随设备备份）：`library.json`、公共 / 本书私有术语表、阅读进度等。
- **离线章节**（`Application Support/Shiori/Offline`，不进入 iCloud 备份）：自动缓存与手动“缓存全本”的章节、`chapter-pins.json`。放在这里是为了让用户主动离线保存的内容不会被系统清理 `Caches` 时一并清掉。
- **设备评估**：读取 CPU 性能核/能效核、内存、可用存储、热状态和低电量模式；默认上下文长度与缓存上限按设备档位选择。
- **模型**（不进入 iCloud 备份）：Index-Translate 2B 约 1.31 GB；MiniCPM5 2B 约 1.56–5.04 GB；Qwen4-35B-A3B 单个版本约 27.86–49.00 GB。macOS 放在 `~/Documents/Models`，方便同一份 GGUF 给其他工具使用；iOS / iPadOS 放在 `Application Support/Shiori/Models`，这是 App 自管数据的官方位置。移动设备删除 App 时，系统会连同该容器一起删除导入或下载的模型；macOS 的 `~/Documents/Models` 属于用户文件，卸载 App 不会自动删除。
- **可清理缓存**（`Library/Caches/Shiori`，不备份）：译文、TOC、模型下载暂存等可重新生成的缓存。
- **性能样本**（`Application Support/Shiori/performance-samples.json`）：本机生成的 token 速度与章节耗时，仅用于估算校准，不上传；删除后回到规格估算。
- 旧版本的章节 / 译文 / TOC 会在升级后自动迁移到对应目录；macOS 旧模型会从 Application Support 迁移到 `~/Documents/Models`。原 `glossary.json` 拆分后保留为 `glossary.migrated.json`。
- 模型下载暂存于 `Library/Caches/Shiori/ModelStaging`；取消或失败会保留已下载分片与续传数据，只有全部分片校验通过后才安装；安装失败的临时文件不会留下半个「已安装」版本。

### 数据管理

从「设置 → 存储 → 数据管理」进入，按作品集中查看和清理本地数据：

- **删除本书**：从书架移除，并删除该作品的章节、目录、译文和私有术语；作者网站上的作品不受影响。
- **删除本书译文**：只删除该作品的全部译文缓存，保留书架、进度、章节、目录和术语。
- **更多清理**：可分别清除本书的章节缓存、目录缓存或私有术语，并显示各自的占用。
- **单章删除**：展开“查看译文”，按章节删除该话所有语言的译文缓存。
- **删除全部译文**：清空所有作品的译文；术语与章节缓存保留。
- 页面同时显示每本书的缓存章节、译文字数、私有术语数量与占用大小。

| 数据管理 |
| --- |
| ![数据管理](Screenshots/data-management.jpg) |

### 应用内模型下载

- 模型目录由 `ModelCatalog` 驱动：当前包含 Index-Translate 2B（12 个量化档位，0.99–3.90 GB）、MiniCPM5 2B（官方 GGUF，Q4_K_M / Q8_0 / F16，1.56–5.04 GB，全平台）与 Qwen4-35B-A3B（官方 GGUF，3 个版本，27.86–49.00 GB，仅 macOS）。
- 模型页采用「模型 → 版本」二级筛选：一级 chip 按用途选「轻量 / 通用 / 高质量 / 本地」，下方标题显示具体模型名与推荐版本；二级 chip 按「全部 / 已安装 / 省空间 / 均衡 / 高精度」筛选版本。当前模型下方直接显示「上下文长度」（4K / 8K / 16K / 32K，32K 仅 macOS），改动后下次翻译按新长度重新加载。模型简介、版本大小 / 每章耗时与技术细节收进信息按钮弹层，主页面只保留当前模型、版本列表和一行隐私摘要。
- 模型详情的主表只显示版本大小与每章耗时；展开「技术细节」才显示峰值内存、解码 tok/s、首次加载和误差范围。初始为初步估算，之后用真实生成 token 指标和整章耗时校准。详见 [性能估算](wiki/性能估算.md)。
- MiniCPM5 2B 是面向端侧的中英双语通用模型：Q4_K_M 1.56 GB（4 GB 内存起，建议 6 GB）、Q8_0 2.68 GB（6 GB 起，建议 8 GB）、F16 5.04 GB（8 GB 起，建议 12 GB）；iPhone、iPad、Mac 均可运行，默认推荐 Q4_K_M。
- Qwen4 仅支持 macOS：Q2_K 需 32 GB 内存，Q4_K_M 需 48 GB，Q8_0 需 64 GB；建议内存分别为 48 / 64 / 96 GB。低于最低内存显示「内存不足」，达到最低但低于建议值显示「内存紧张」；iPhone / iPad 显示「设备不支持」并禁用下载 / 使用。
- Qwen4 每个版本由 3 个 GGUF 分片组成，下载时按顺序拉取并显示聚合进度；取消后已完成分片会保留，重试或切换下载源时无需从 0 开始。MiniCPM5 2B 与 Index-Translate 为单文件版本。
- 安装前校验每个分片的 `GGUF` 文件头与字节长度，全部通过后才移入模型目录；任一分片失败不会留下半套「已安装」状态。
- 下载顺序：**魔搭 → Hugging Face**。前一个源失败时自动切换到后一个；用户可以随时取消。
- 下载前检查可用空间（总体积 + 512 MB 余量），建议使用 Wi-Fi；安装使用同卷 move，不额外复制整份模型。
- 使用后台 URLSession 下载；取消或网络中断时保存 resume data，下次下载尝试断点续传；下次下载同一版本时会先校验暂存分片，全部完整则直接安装。
- 下载开始前和下载过程中持续检查可用存储；剩余空间不足以容纳剩余字节和 512 MB 余量时立即中止，保留断点数据并提示清理空间，避免写到一半占满设备。
- 设备评估会在启动和进入模型页时读取 CPU 拓扑、内存、可用存储与低电量/热状态；首次运行时据此选择安全的上下文长度和自动缓存上限，不覆盖用户手动设置。

| 模型设置 |
| --- |
| ![模型设置](Screenshots/model-settings.jpg) |

### 开源披露

「设置 → 关于 → 开源与第三方组件」列出 llama.cpp（MIT）与 Index-Translate / MiniCPM5 / Qwen4（Apache 2.0），并可离线阅读 MIT 与 Apache 2.0 全文；模型权重不随 App 分发。

| 关于页开源披露 |
| --- |
| ![关于页开源披露](Screenshots/about.jpg) |

## 项目结构

```text
Shiori/
  App/          应用入口、根导航、全局错误报告
  Design/       设计系统、排版、材质、按钮与自适应布局
  Features/     Home / Reader / Discover / Shelf / Novel / Glossary / Settings
  Models/       数据模型与标题解析
  Services/     API、缓存、存储、推理调度、翻译智能体
Packages/
  LlamaBridge/  llama.cpp XCFramework 与 Swift 封装
Config/         macOS entitlements
Scripts/        模型与 llama.cpp 产物获取脚本
Screenshots/    README 截图
wiki/           完整图文文档（与 GitHub Wiki 同步）
AGENTS.md       智能体 / 贡献者约定（版本号、发布流程、文档同步）
```

## 开发与测试

提交前按 [AGENTS.md](AGENTS.md) 的「每次更新的交付铁律」逐项检查：`.gitignore`、README、wiki、截图、第三方披露、版本号与双平台构建；不再接受「代码先行、文档截图后补」。

测试时同一时刻只允许一个目标：一台模拟器 **或** 一个 Mac 测试窗口，不能同时开多个。先清理再运行：

```bash
xcrun simctl shutdown all
Scripts/test-hygiene.sh preflight mac   # 或 preflight sim
Scripts/test-hygiene.sh memory Shiori   # 记录 vmmap + footprint；加 --leaks 做泄漏检查
```

内存检查至少覆盖启动稳定后与一次主要交互后；全面检查再用 Instruments：

```bash
xcrun xctrace record --template 'Allocations' --attach <pid> --time-limit 30s --output Build/logs/alloc.trace --no-prompt
xcrun xctrace record --template 'Leaks' --attach <pid> --time-limit 15s --output Build/logs/leaks.trace --no-prompt
xcrun xctrace export --input Build/logs/alloc.trace --xpath '/trace-toc/run[@number="1"]/tracks/track[@name="Allocations"]/details/detail[@name="Statistics"]'
xcrun xctrace export --input Build/logs/leaks.trace --xpath '/trace-toc/run[@number="1"]/tracks/track[@name="Leaks"]/details/detail[@name="Leaks"]'
```

发现应用自身泄漏或持续增长必须先修复；系统框架噪声要在提交说明里注明。

同步 GitHub 前默认先清理旧构建并跑全量检查：

```bash
Scripts/clean-builds.sh --all --derived-data          # 先预览
Scripts/clean-builds.sh --all --derived-data --apply  # 确认后清理
Scripts/check-all.sh                                  # 静态检查 + macOS/iOS 构建
```

`check-all.sh` 会检查版本、许可证、README / wiki 图片引用与双平台构建；任何失败都不要 push。每次 push 前还应主动复盘：本次改动是否引入了需要新增或删除的检查项。

要求：

- Xcode 27+
- iOS / iPadOS 18+
- macOS 15+
- 可选：本地 GGUF 翻译模型

构建 iOS 真机未签名产物：

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -project Shiori.xcodeproj \
  -scheme Shiori -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

构建 macOS：

```bash
xcodebuild -project Shiori.xcodeproj \
  -scheme Shiori -configuration Release \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO build
```

真机运行需要在 Xcode 中配置签名 Team。免费 Apple ID 的个人 Team 可直接安装到自己的 iPad，但签名 7 天过期；TestFlight 需要付费 Apple Developer Program。

## 构建

需要 Xcode 27+（项目使用 Xcode 的 JSON `.xcproj` 格式）。

```bash
open Shiori.xcodeproj
```

选择 `Shiori` scheme，并选择 iPhone / iPad 模拟器、真机或 My Mac 运行。

发布用的一键打包（未签名 IPA，签名交给 Sideloadly）：

```bash
Scripts/release-ios.sh                  # 构建 + 打包 + 打开 Sideloadly
Scripts/release-ios.sh --renew          # 免费证书 7 天到期，复用最新 IPA 只重签
```

脚本会校验 `Payload/` 结构、版本号与可执行文件名，再输出体积和 SHA-256。Sideloadly 没有 CLI，脚本负责到「把 IPA 塞进窗口」为止，细节见 [wiki/安装指南.md](wiki/安装指南.md)。

### 依赖

- **llama.cpp XCFramework**：已生成在 `Packages/LlamaBridge/Artifacts/llama.xcframework`（含 iOS 真机、iOS 模拟器与 macOS 切片）。如果该目录被清理，运行 `Scripts/fetch-llama.sh` 重新生成。
- **翻译模型**（可选，运行时也可导入）：运行 `Scripts/fetch-model.sh`，或从 [IndexTeam/Index-Translate-2B-GGUF](https://huggingface.co/IndexTeam/Index-Translate-2B-GGUF) 下载 `Index-Translate-2B.Q4_K_M.gguf` 并放入 `Shiori/Resources/Models/`。MiniCPM5 2B 与 Qwen4-35B-A3B 建议直接在应用内按需下载；Qwen4 体积很大（单个版本 27.86 GB 起），不要放进仓库。

Index-Translate 2B 约 1.31 GB，MiniCPM5 2B 约 1.56–5.04 GB，Qwen4-35B-A3B 单个版本约 27.86–49.00 GB；权重都不纳入 git。

## 翻译实现

应用通过 `Packages/LlamaBridge` 调用 llama.cpp C API，在设备本地加载 GGUF。优先使用 Metal 推理；模拟器使用 CPU。模型目录为每个家族携带提示词与采样配置：Index-Translate 使用 ChatML + 贪心解码；Qwen4 使用 GGUF 内 chat template 的 `reasoning_effort=off` 分支 + 官方推荐的非思考采样，并以 mmap / lazy mode 读取，把 engram 表放在 CPU。术语表仍作为硬性约束注入。翻译智能体先扫描全章术语、补全本书私有表，再翻译书名 / 本章标题，最后以约一页为一个单元，按配置的上下文窗口动态携带前文翻译；译文按段落渲染并按单元缓存，在宽屏上按页提供左右对照。

## 声明

栞是非官方客户端，与株式会社ヒナプロジェクト / 小説家になろう没有隶属关系。所有作品信息、标题、简介与正文的权利归各作者所有。请支持作者与官方平台。本地模型生成的译文可能存在误差，请以原文为准。

## 代码许可

本仓库目前未附加开源许可证；未经作者明确许可，不自动授予复制、分发或再许可权利。第三方组件与模型许可如下。

## 第三方许可

- llama.cpp — MIT
- Index-Translate 2B — Apache 2.0（模型权重单独分发）
- MiniCPM5-2B — Apache 2.0（模型权重单独分发，官方 GGUF 由 OpenBMB 发布）
- Qwen4-35B-A3B — Apache 2.0（模型权重单独分发，官方 GGUF 由 ggml-org 转换）
- 小説家になろう公开 API 与页面 — 依官方使用条款
