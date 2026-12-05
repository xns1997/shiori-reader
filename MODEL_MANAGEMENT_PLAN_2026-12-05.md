# 翻译模型管理：交互改进方案

日期：2026-12-05  
范围：`设置 → 翻译模型`（iPhone / iPad / macOS）  
目标：从「一个模型 + 一长串量化档位」升级为「多模型 + 二级筛选」，首批加入 Qwen4-35B-A3B，并让后续新增模型不需要重做页面。

## 1. 结论先行

1. **一级筛选选模型，二级筛选选版本。** 这是用户做决定时的自然顺序：先决定「用哪个模型」，再决定「用多大/多精确的版本」。现有页面把 12 个量化档位平铺，模型身份被写死在标题里，新增第二个模型后无法扩展。
2. **二级筛选不使用 bit 数做标签，而用使用意图。** `省空间 / 均衡 / 高精度` 比 `2-bit / 3-bit / 4-bit…` 更容易被普通读者理解；量化名称仍保留在每一行，供高级用户核对。
3. **筛选结果与筛选控件必须同屏。** 不把模型选择放进模态 sheet，也不把筛选藏进「筛选」按钮；两级筛选都常驻在结果上方。这是 NN/g 移动端分面筛选研究的核心结论：控件和结果同屏，用户才能立即理解筛选的因果关系。
4. **Qwen4-35B-A3B 是桌面模型，不是手机模型。** 官方 GGUF 的 Q2_K 约 27.86 GB（3 个分片），Q4_K_M 约 32.90 GB，Q8_0 约 49.00 GB。它需要 macOS + 至少 32 GB 内存（Q2_K），并且首次加载会从磁盘读取大量权重。UI 必须明确平台/内存/空间门槛，不能把「下载」按钮做成一个必然失败的陷阱。
5. **模型目录是数据，不是 if 分支。** 新增 `ModelFamily` / `ModelVariant` 目录后，页面、下载、兼容性、提示词配置都由条目驱动。以后加模型只需要加目录项，不改页面结构。

## 2. 调研

### 2.1 分面筛选：控件与结果同屏

NN/g 的移动端分面筛选研究指出：把筛选控件放到独立页面，会让用户难以理解筛选如何影响结果；同时展示筛选与结果，关系才直观。移动端可以用横向 chip 条保留这种「同屏」关系，而不必打开 tray。

→ 采用常驻横向 chip：一级模型条 + 二级版本条，结果列表紧随其后。

来源：[Mobile Faceted Search with a Tray: New and Improved Design Pattern](https://www.nngroup.com/articles/mobile-faceted-search/)

### 2.2 Apple HIG：分段控件适合「紧密相关的子视图」，但段数有限

HIG 建议用分段控件在紧密相关的子视图间切换，宽界面不超过约 5–7 段，iPhone 不超过约 5 段；段标签用名词。模型家族未来会增长，且每个家族需要显示参数、体积、平台等元信息，固定等宽分段控件会很快不够用。

→ 一级用可横向滚动的「模型卡片」，不是 `Picker(.segmented)`；二级用 5 个意图 chip（全部/已安装/省空间/均衡/高精度），正好落在 HIG 的舒适段数内，但使用自定义 chip 以保持栞的纸感语言。

来源：[Apple HIG — Segmented controls](https://developer.apple.com/design/human-interface-guidelines/segmented-controls)

### 2.3 LM Studio：模型 → 变体是成熟的两级选择

LM Studio 0.3.28 在「My Models」中加入 variant picker：先选模型，再选同一模型的 MLX/GGUF 或不同量化；同时改进 RAM/VRAM 估算，并在量化徽标旁显示体积。它验证了两点：

- 用户需要先看到「模型」这一层，再决定「变体」；
- 兼容性/内存估算必须和变体放在一起，而不是让用户下载后才发现跑不动。

→ 每个版本行显示体积、兼容性徽标和不可用原因；当前模型卡片显示内存/平台状态。

来源：[LM Studio 0.3.28](https://lmstudio.ai/blog/lmstudio-v0.3.28)

### 2.4 Qwen4-35B-A3B 的真实约束

- 35B 总参数、3B 激活，MoE；另有 20B n-gram 嵌入表（engram）和 2B MTP。原生上下文 1,048,576。
- 官方 GGUF 由 `ggml-org` 转换，需要带 `qwen4_moe` 支持的 llama.cpp。当前仓库的 llama.cpp `b12477` 已包含 `qwen4exp` 架构与 gated delta net 支持。
- Unsloth 的硬件表：2-bit 约 12–16 GB 内存、3-bit 约 17–19 GB、4-bit 约 21–25 GB、8-bit 约 41 GB（不含 engram 的 SSD 懒加载策略）。官方 Q2_K 下载约 27.86 GB，Q4_K_M 约 32.90 GB，Q8_0 约 49.00 GB。
- 非思考模式推荐采样：`temperature=0.7, top_p=0.8, top_k=20, min_p=0, presence_penalty=1.5`；本轮翻译使用非思考模式，避免把推理过程写进译文。
- llama.cpp 运行建议：`--load-mode mmap --lazy-mode on -ot per_layer_token_embd=CPU`，让 engram 按需从 SSD 读取，不常驻内存。
- Qwen4 是通用模型，不是专用翻译模型；中文/日文能力好，但体积和首载成本远高于 Index-Translate 2B。

来源：[Qwen4-35B-A3B 模型卡](https://huggingface.co/Qwen/Qwen4-35B-A3B)、[ggml-org GGUF](https://huggingface.co/ggml-org/Qwen4-35B-A3B-GGUF)、[Unsloth 本地运行指南](https://unsloth.ai/docs/zh/mo-xing/qwen4)

## 3. 信息架构

```text
翻译模型
├─ 当前使用（常驻状态卡）
│  ├─ 模型名 · 版本 · 体积
│  ├─ 加载状态 / 预热 / 上下文长度
│  └─ 设备兼容性提示（不可用时显示原因）
├─ 模型（一级筛选，横向卡片）
│  ├─ Index-Translate 2B   [轻量 · 全平台] [已安装 1]
│  ├─ Qwen4 35B A3B        [大型 · 仅 macOS] [已安装 0]
│  └─ 本地导入             [自定义 GGUF]
├─ 选中模型摘要
│  ├─ 发布者 / 参数 / 许可证 / 语言
│  ├─ 2–3 行定位说明
│  ├─ 平台与内存要求
│  └─ 官方页面 / GGUF 仓库链接
├─ 版本（二级筛选，chip）
│  ├─ 全部 N / 已安装 N / 省空间 N / 均衡 N / 高精度 N
│  └─ 版本列表
│     ├─ 量化名 + 推荐/使用中/已安装徽标
│     ├─ 精度说明 + 体积
│     ├─ 兼容性徽标（仅 macOS / 内存不足 / 空间不足）
│     └─ 下载 / 取消 / 使用 / 删除
├─ 下载进度（仅在下载时出现，聚合 3 个分片）
└─ 隐私说明
```

### 3.1 一级：模型卡片

- 横向滚动，每张卡两行：模型名 + 参数/定位；右下角显示「已安装 N」或「当前」。
- 选中态：`Palette.vermilionSoft` 底 + 朱色描边；未选中：纸面底 + 细线。
- 不用系统 segmented：模型会增长，且卡片要承载元信息。
- 默认选中：当前模型所属家族；没有当前模型时选 Index-Translate 2B。
- 「本地导入」作为第三张卡，承载自定义 GGUF；导入按钮也放在该面板内，避免与官方模型混排。

### 3.2 二级：版本意图 chip

| chip | 含义 | Index-Translate 2B | Qwen4-35B-A3B |
| --- | --- | --- | --- |
| 全部 | 所有版本 | 12 | 3 |
| 已安装 | 本机已有文件（含当前） | 0–12 | 0–3 |
| 省空间 | ≤ 3-bit | Q2_K、Q3_K_S/M/L（4） | Q2_K（1） |
| 均衡 | 4-bit | IQ4_XS、Q4_K_S/M（3） | Q4_K_M（1） |
| 高精度 | ≥ 5-bit | Q5_K_S/M、Q6_K、Q8_0、f16（5） | Q8_0（1） |

- chip 带数量，用户不用点开就知道有没有结果。
- 「已安装」跨版本管理：在某个家族内只看该家族的已安装版本；切换家族即可管理另一组。
- 兼容性不作为独立 chip，而是留在行内和家族摘要里。原因：在 iPhone 上打开 Qwen4 时，如果默认「只看可用」，列表会空；用户需要看到「为什么没有」。
- 空结果状态给「查看全部」按钮，而不是只显示空白。

### 3.3 版本行

- 左：量化名（等宽/圆体），推荐/使用中/已安装徽标，精度说明，体积。
- 右：动作。
  - 可下载：`下载`
  - 下载中：`取消`（进度条在列表上方的聚合卡里）
  - 已安装且非当前：`使用` / `删除`
  - 当前：`使用中`，不显示「使用」；允许删除（先卸载当前模型）
  - 不兼容：动作显示 `不可用`，旁边一个 `?` 打开原因说明；不隐藏行。
- 行高比现有略高，但保持 PageRule 分隔和纸面留白。

### 3.4 当前使用卡

- 有当前模型：图标 + 模型名 + 版本 + 体积；状态点（就绪/加载中/失败）；「预热模型 / 重新预热」；上下文长度 Picker。
- 无当前模型：`尚未安装翻译模型` + 引导文案；推荐版本在版本列表中用「推荐」徽标突出，不额外放一个重复的下载大按钮。
- 当前模型不可用（例如把 64 GB Mac 的 Q4 拷到 32 GB Mac）：显示朱色说明，禁用预热，引导切换到兼容版本或删除。
- 加载失败：显示失败原因 + 重试按钮。

### 3.5 下载

- 一个模型同一时间只允许一个下载任务；其他版本的下载按钮禁用。
- 多分片下载按顺序进行；聚合进度显示「第 2/3 个文件 · 45% · 12.3 / 25.9 GB」。
- 大于 5 GB 的下载先确认，文案包含分片数、总体积、Wi-Fi 建议和可删除说明。
- 取消后保留已完成分片与断点数据；再次下载优先复用已完成分片，不需要从 0 开始。
- 下载源顺序：魔搭 → Hugging Face；任一分片失败时保留已下载分片，重试可继续。
- 安装前校验每个分片：存在、大小、GGUF 头；任一分片失败则整体不进入「已安装」，不留下半套文件。

### 3.6 设备与兼容性

- 平台：Index 支持 iOS/iPadOS/macOS；Qwen4 仅 macOS。
- 内存门槛：Qwen4 Q2_K ≥ 32 GB，Q4_K_M ≥ 48 GB，Q8_0 ≥ 64 GB；低于门槛显示「内存不足（需 N GB）」，达到最低但低于建议值时显示「内存紧张」。
- 空间门槛：下载前检查 `总体积 + 512 MB` 余量；安装移动不再额外复制（同卷 move）。
- 设备摘要压缩成两行：`本机 · 64 GB 内存 · 可用 123 GB`；下一行给当前家族的可运行性结论，不重复大卡片。
- 失效原因用朱色，可用状态用苔色；不用红色大面积警告。

## 4. 模型目录

### 4.1 Index-Translate 2B

- 发布者：Bilibili Index；许可证 Apache 2.0；150 种语言。
- 12 个版本，单文件，文件名 `Index-Translate-2B.<quant>.gguf`。
- 精确字节数取自 Hugging Face 仓库（不再用约数），下载校验和进度都以它为准。
- 全平台；Q4_K_M 为推荐默认。

### 4.2 Qwen4-35B-A3B

- 发布者：Qwen（Alibaba）；许可证 Apache 2.0；35B 总参 / 3B 激活；1M 上下文。
- 官方 GGUF 仓库 `ggml-org/Qwen4-35B-A3B-GGUF`，每个版本 3 个分片：

| 版本 | 分片总大小 | 最低内存 | 建议内存 | 备注 |
| --- | ---: | ---: | ---: | --- |
| Q2_K | 27,864,673,920 B（约 27.86 GB） | 32 GB | 48 GB | 唯一适合 32 GB Mac 的版本 |
| Q4_K_M | 32,897,838,496 B（约 32.90 GB） | 48 GB | 64 GB | 质量/体积均衡 |
| Q8_0 | 49,003,965,856 B（约 49.00 GB） | 64 GB | 96 GB | 接近无损，磁盘/内存开销大 |

- 分片命名：`Qwen4-35B-A3B-Q2_K-00001-of-00003.gguf` 等，完全符合 llama.cpp 的 split 命名规则；选择第一个分片即可加载全套。
- 不下载 mmproj / MTP 侧车：本轮只用文本翻译，视觉编码器和投机解码不参与。
- 运行时：mmap + lazy mode，`per_layer_token_embd` 放 CPU；非思考提示词；推荐非思考采样。
- 提示词格式（与 GGUF 内 chat template 的 `reasoning_effort=off` 分支一致）：

```text
<|im_start|>system
Reasoning effort is set to off.<|im_end|>
<|im_start|>user
{用户内容}<|im_end|>
<|im_start|>assistant
<think></think>
```

## 5. 代码改造清单

1. 新增 `ModelCatalog.swift`：`ModelFamily`、`ModelVariant`、`ModelFile`、`ModelRequirement`、量化档位/意图、提示词与采样配置、目录数据。
2. 重写 `ModelStore`：
   - 扫描目录时按目录条目分组多分片文件；保留自定义 GGUF；
   - 新增 `installedModel(for variant:)`、`download(variant:)`、`delete(variant:)`、`select(variant:)`；
   - 多分片下载、聚合进度、按版本暂存、已完成分片复用、整体校验、原子安装；
   - 迁移旧的 `model.selectedFileName` 选择键；
   - 兼容性 guard（平台/内存/空间）。
3. 扩展 `ModelDownload.swift`：
   - 下载源接受仓库名；
   - 下载状态携带变体/分片进度；
   - 保留后台下载、断点续传、取消。
4. 重写 `ModelSettingsView`：
   - 当前使用卡、模型卡片一级筛选、版本 chip 二级筛选、版本行、聚合下载卡、设备摘要、本地导入、隐私说明；
   - 大文件下载确认、删除确认、不可用原因弹窗；
   - 保持现有设计系统（Palette / Typo / SettingsSection / PageRule / PrimaryButtonStyle / SecondaryButtonStyle）。
5. 扩展 `LlamaBridge`：
   - `LlamaPromptStyle`（ChatML / Qwen4 reasoning-off）；
   - `LlamaSampling`（temperature/top-k/top-p/min-p/presence/repetition）；
   - mmap/lazy/CPU engram 加载选项；
   - 每次生成使用对应采样链。
6. 扩展 `LocalLlamaBackend` / `TranslationCoordinator`：
   - 从 `ModelVariant` 读取运行时配置；
   - 切换模型时重建 runner；
   - 保持现有翻译提示词与缓存键不变，避免全量重译。
7. 更新 `DeviceAssessment`：按变体判断，不再写死 Q4_K_M。
8. 更新 `README.md`、`wiki/本地翻译.md`、`wiki/常见问题.md`（Qwen4 平台限制/首次加载说明）。
9. 版本号：第一版 `1.8.0`；精简交互 + MiniCPM5 后升到 `1.9.0`；日常同步不递增 `CURRENT_PROJECT_VERSION`。

## 6. 验收标准

### 功能

- [ ] 一级模型卡片可在 Index / Qwen4 / 本地导入之间切换，切换后版本 chip 与列表即时更新。
- [ ] 二级 chip 的计数正确；「已安装」只显示当前家族已安装版本。
- [ ] 已安装版本可切换、删除；当前版本删除前先卸载，删除后回退到其他可用版本或空状态。
- [ ] Qwen4 在 iPhone/iPad 显示「仅 macOS」，下载/使用均不可点；在 <32 GB Mac 显示「内存不足」。
- [ ] Qwen4 在 32 GB Mac 上只让 Q2_K 可下载；48 GB 放开 Q4_K_M；64 GB 放开 Q8_0。
- [ ] 多分片下载聚合进度正确；取消后重进可复用已完成分片；安装后 3 个分片齐全，选择第一个即可加载。
- [ ] 下载前空间检查包含总体积 + 512 MB；空间不足给出具体差额。
- [ ] 大文件下载有确认；删除有确认；失败有可读原因和重试入口。
- [ ] Index 12 个版本仍可下载/切换/删除，原有捆绑模型和自定义导入不回归。

### 兼容与回归

- [ ] macOS `BUILD SUCCEEDED`。
- [ ] iOS `BUILD SUCCEEDED`（不签名）。
- [ ] 现有翻译流程、术语表、标题翻译、预翻译、缓存键不变。
- [ ] 旧版本已安装的 Index 模型在升级后仍被识别为已安装并保持当前选择。
- [ ] 旧 `model.selectedFileName` 迁移后仍指向同一个模型。

### 体验

- [ ] 两级筛选同屏，滚动时结果不被筛选条遮挡。
- [ ] 所有 chip 44 pt 命中区域；选中态有 `accessibilityAddTraits(.isSelected)`。
- [ ] 不可用原因可被 VoiceOver 读到；下载进度有可读百分比。
- [ ] 窄屏（iPhone）无横向溢出；宽屏（Mac）内容列不超过 760。
- [ ] 暗色模式下纸面/朱色/苔色对比正常。

## 7. 风险与取舍

- **Qwen4 首次加载慢**：28 GB 从磁盘 mmap，首次 token 可能等数十秒到数分钟。UI 用「正在加载模型…」和说明文案管理预期；本轮不做加载进度条（llama.cpp 的进度回调需要额外桥接，收益低于风险）。
- **Qwen4 在 32 GB Mac 上仍可能内存紧张**：engram 懒加载能显著降低常驻内存，但上下文、KV 和系统缓存仍会挤压。建议上下文 8192，不主动建议 32K；Q2_K 标为「可运行」而非「流畅」，并在达到最低但低于建议内存时显示「内存紧张」。
- **模型下载体积大**：28 GB 下载对网络和磁盘都是重操作；确认弹窗、分片复用和断点续传是必要支撑，不追求「一键静默下载」。
- **Qwen4 是通用模型**：翻译提示词仍按现有文学翻译约束构造；不在本轮做 Qwen4 专属 prompt 调优，先保证格式、采样和非思考模式正确。
- **未来模型**：目录是 Swift 静态数据；新增模型需要发版。若将来需要远程目录，可在 `ModelCatalog` 外再加一层 JSON 加载，不影响本轮 UI。

## 8. 实施顺序

1. 目录类型 + ModelStore 多分片能力（先让数据层正确）。
2. LlamaBridge 提示词/采样/加载选项（先让 Qwen4 可运行）。
3. ModelSettingsView 两级筛选与状态（再做视觉）。
4. 构建、修复、文档、版本号。
5. 截图核对（macOS 宽屏 + iPhone 窄屏）；不下载 28 GB 做端到端推理，只验证目录、状态与构建。

## 9. 后续迭代：精简交互 + MiniCPM5 2B

第一版上线后，主页面仍然把「当前使用 / 模型说明 / 设备 / 隐私」各做成一块，iPhone 首屏只能看到筛选条。第二版做减法：

- **去掉主页面的大块说明**：模型简介、许可、体积门槛、下载源和兼容性列表全部收进模型标题右侧的信息弹层；主页面只保留当前模型条、模型 chip、模型标题、版本 chip、版本列表和一行页脚。
- **模型卡片改为紧凑 chip**：4 个家族在 iPhone 上也能同屏；已安装用苔色圆点表示，不再占一张 100 pt 高的卡片。
- **去掉「模型」「版本」两个重复的分节标题**：chip 与版本名本身已经表达层级，筛选 chip 直接跟在模型标题下。
- **信息弹层去掉 header / footer**：不再用 `NavigationStack` 标题栏和「完成」工具条，只保留内容与右上角关闭按钮；iOS 仍可下滑关闭。
- **当前模型条合并状态与操作**：体积、上下文、加载状态一行显示；上下文长度收进 `⋯` 菜单，「预热 / 重新预热」留在条内。
- **页脚合并设备与隐私**：一行显示已安装数量、内存、可用空间与「正文不离开设备」，不再单独做设备卡和隐私卡。
- **零计数的筛选 chip 隐藏**：例如 MiniCPM5 没有 2–3 bit 版本时，不显示「省空间 0」；切换模型时筛选回到「全部」。

### MiniCPM5 2B 接入

- 官方仓库：`openbmb/MiniCPM5-2B-GGUF`，单文件，Apache 2.0。
- 版本：Q4_K_M 1.56 GB、Q8_0 2.68 GB、F16 5.04 GB；全平台，默认 Q4_K_M。
- 提示词：官方 chat template，`<s>` BOS + 关闭思考块；采样 temperature 1.0 / top_p 0.95 / min_p 0 / repetition 1.05。
- 验证：Q4_K_M 在 macOS 上加载 0.3 s、一次翻译生成 0.4 s，输出无额外说明；双平台构建通过。

版本号随之从 `1.8.0` 升到 `1.9.0`。

## 10. 性能估算体制

模型详情页新增「性能估算」，不再只靠静态最低内存：

- **输入**：模型结构（全注意力层数、KV 头、head dim、总/激活参数）、本机 `LlamaRunner` 的 token 与 prefill/decode 用时、整章耗时、设备档位兜底；
- **输出**：峰值内存（权重 + KV + 运行时）、首次加载、解码 tok/s、每章耗时，以及误差范围；
- **校准**：同版本 ≥2 次实测为「本机实测」；同家族样本按激活权重缩放为「同族校准」；否则「规格估算」；
- **隔离**：样本按芯片名保存，换设备不污染；样本只在本机，不上传；
- **兼容性**：模型卡最低/建议内存仍是硬门槛，估算只用于选型，不改变可用性判断；
- **诚实标注**：Qwen4 的 mmap 峰值、热降频、低电量与章节长度差异都写进限制，不用单点数字冒充跑分。

版本号 `1.10.0`。

## 11. 读者向卡片整合

性能与模型数据继续保留，但把开发者视角的内容从卡片上移走：

- 删掉发布者、参数、语言、许可证、平台徽章、模型主页 / GGUF 仓库链接和兼容性表；
- 模型详情主表只留「版本 / 大小 / 每章」；峰值内存、解码 tok/s、误差范围收进「技术细节」折叠项；
- 详情标题只留名称 + 一句读者向定位（轻量翻译 / 通用译文 / 高质量），不再写 `OpenBMB · 2.5B 参数`；
- 主页面模型 chip 改为「轻量 / 通用 / 高质量 / 本地」，模型标题只留名称 +「推荐版本 · 体积」，不再显示参数量；当前模型条去掉量化名与上下文长度；页脚只保留隐私一句；
- 兼容性文案从「仅 macOS / 本机可用」改为「设备不支持 / 适合这台设备 / 不适合这台设备」；
- 量化说明去掉 `2-bit / 4-bit` 前缀，改成「更省空间，质量一般」「推荐，体积与质量均衡」等读者语言。

版本号 `1.10.1`。

## 12. 显性上下文长度

把上下文长度从 `⋯` 菜单挪回主页面，但保持精简：

- 当前模型下方一行「上下文长度」+ 右侧胶囊按钮，显示 `4K（短）/ 8K（标准）/ 16K（长文）/ 32K（超长）`；
- 32K 只在 macOS 出现；iOS 保留 4K / 8K / 16K；
- 改动后 `ModelStore.loadState` 标为未加载，下一次翻译按新长度重新加载，避免“显示已就绪但还在用旧上下文”；
- 翻译进行中禁用切换，避免卸载正在生成 runner；
- 详情页的 KV / 每章估算继续使用当前上下文。

版本号 `1.10.2`。

## 13. 关于页开源披露

「关于」新增「开源与第三方组件」：

- 说明 llama.cpp（MIT）与 Index / MiniCPM5 / Qwen4（Apache 2.0）；
- 「查看开源许可与全文」进入独立页面，列出组件、职责、许可证与项目链接；
- 内置 `llama.cpp-MIT.txt` 与 `Apache-2.0.txt`，许可全文可离线阅读，也保留来源链接；
- 模型权重不随 App 分发，页面明确写出这一点；
- 许可文本同时保留在仓库 `Licenses/`，App 资源是其副本。

版本号 `1.11.0`。

## 15. 程序化封面重做

保留原有深色墨色、竖排标题、大首字、双细框的视觉语言，不照搬调研中的极简网格 / 日式杂志方案；重写实现层：

- 用 FNV-1a 64 位哈希生成稳定 `CoverSpec`，palette / 水印 / 纸纹使用独立位段；
- `CoverMetrics` 按 39 / 62 / 92 / 124 / 160 等宽度分三档，书脊、圆角、标题区、页边距按比例；
- `CoverTitleLayout` 按真实可用矩形测标题，CJK 逐字竖排并在行数上限处使用竖排省略号；
- 小尺寸只保留字标，避免 39 px 封面塞入不可读标题；
- 增加双细框内的朱印、纸纹、书页边缘 Canvas 绘制、柔和水印和统一 accent 进度条；
- 不引入第三方素材或运行期随机源，每次打开同一作品封面一致。

调研参考仅用于约束和代码结构：[V&A Marber Grid](https://www.vam.ac.uk/archives/unit/ARC5609)、[Penguin Modern Classics](https://www.penguin.co.uk/discover/articles/penguin-modern-classics-design)、[Visual Complexity 封面可读性](https://visualcomplexity.com/the-visual-language-of-books/)、[anotum/covers 的确定性哈希分层](https://github.com/anotum/covers)、[W3C 日文竖排要求](https://www.w3.org/2007/02/japanese-layout/docs/aligned/japanese-layout-requirements-ja.html#3)。

版本号 `1.12.0`。

## 16. 测试环境唯一与 Instruments 内存检查

新增 `Scripts/test-hygiene.sh`：

- `preflight mac`：0 台已启动模拟器 + 恰好 1 个 Mac 测试窗口；
- `preflight sim`：恰好 1 台已启动模拟器 + 0 个 Mac 测试窗口；
- `memory`：采集 `vmmap -summary` 与 `footprint`，写 `Build/logs/`；
- 全面检查要求再用 Instruments 的 `Allocations` + `Leaks`，导出 `Statistics` / `Leaks` 表。

本轮 1.12.1 实测（Mac，封面 / 书架 / 首页交互）：

- Allocations：启动稳定 persistent 40.6 MB；交互峰值 83.0 MB；静置回落到 50.0 MB；
- 再两轮切换后 persistent 55.3 MB，但 persistent object count 稳定在约 24.8 万，未出现无界增长；
- Leaks：416 个 / 19,936 B，全部落在无 responsible library / frame 的系统 XPC / AppIntents 噪声，交互前后数量不变，未见应用代码泄漏信号。

版本号 `1.12.1`。

## 17. 本地构建清理与默认全量检查

- `Scripts/clean-builds.sh --all --derived-data --apply` 清理了约 1.8 GB 旧构建：`Build/` 内 1.0–1.11.1 的 IPA / macOS zip / dmg / xcarchive / 日志 / trace，两个 Shiori DerivedData，以及 LlamaBridge 的 `.build` / `.swiftpm`。
- `Scripts/check-all.sh` 成为 push 前默认检查：`git diff --check`、版本 / 许可证 / Markdown 图片引用、macOS + iOS 构建；失败即停止。
- 每次 push 前主动复盘检查项：新格式、新依赖、新 UI、新第三方素材、新权限、新存储是否要求新增检查；失效检查删除或改写。
- 本次全量检查结果：静态检查通过，macOS `BUILD SUCCEEDED`，iOS `BUILD SUCCEEDED`；无 UI 变化，截图不重拍。

版本号 `1.12.2`。
