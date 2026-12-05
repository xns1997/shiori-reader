# 栞 Shiori

**小説家になろう（成为小说家吧）非官方阅读器** —— 在 iPhone、iPad 和 Mac 上安静读日文网络小说，并由设备本地的翻译大模型把它们译成中文。

![iPad 横屏首页](images/ipad-landscape-home.jpg)

「栞（しおり）」是日语里「书签」的意思。整个 App 的设计目标只有一个：**打开书 → 阅读**，其余一切都安静地在后台完成。

---

## 这是什么

- 一个 [小説家になろう](https://syosetu.com)（日本最大的网络小说投稿网站）的第三方客户端；
- 内置**完全离线**的日译中翻译引擎：llama.cpp 驱动 Index-Translate 2B（移动端默认）、MiniCPM5 2B（中英通用）或 Qwen4-35B-A3B（macOS 桌面可选），不需要联网、不需要 API Key、没有翻译额度；
- 一个带术语表、章节预翻译、逐段对照的**智能体翻译流水线**，而不只是「调一下模型」。

## 核心特性一览

| 特性 | 说明 |
| --- | --- |
| 本地翻译 | Index-Translate 2B、MiniCPM5 2B 与 Qwen4-35B-A3B GGUF 经 llama.cpp 在设备上推理，全程离线 |
| 翻译智能体 | 术语提取 → 术语解析 → 上下文感知的逐页翻译 → 结构化缓存 |
| 术语表 | 公共 + 本书私有双层结构，智能体自动补全、自动去重 |
| 预翻译 | 读本章时自动后台翻译下一话，翻页即达，无需等待 |
| 三种阅读模式 | 原文 / 译文 / 左右对照 |
| 章节衔接 | 章节尾部自动延续下章开头，消除「断章」感 |
| 模型自选 | 顶部模型 chip + 版本意图 chip；Index 12 档、MiniCPM5 3 档、Qwen4 3 档（仅 macOS），说明收进详情弹层 |
| 性能估算 | 模型详情显示峰值内存、首次加载、解码速度与每章耗时；本机实测会自动校准并收紧范围 |
| 开源披露 | 「关于」列出 llama.cpp、Index-Translate、MiniCPM5、Qwen4 的许可证，并可离线阅读 MIT / Apache 2.0 全文 |
| 程序化封面 | 按作品编码稳定生成墨色封面；小尺寸收敛为字标，不请求远程图片 |
| 批量管理 | 多选藏书一键「全部缓存」「全部翻译」（整本逐章），或清理缓存、移出书架 |
| 章节选择 | 作品页与阅读器目录都可「选择」章节，用「后 10 / 20 / 50 章」圈范围后缓存或翻译所选 |
| 翻译胶囊 | 阅读器右下角一个胶囊承载全部翻译操作与进度，多章任务显示「第 N 话 · 3 / 20 · 还剩 17 话」 |
| 全平台 | iPhone / iPad（横竖屏、双页排版）/ Mac（原生 SwiftUI） |

## Wiki 导航

- [安装指南](安装指南.md) —— 用 Sideloadly 把 App 侧载到 iPhone / iPad
- [阅读器](阅读器.md) —— 三种阅读模式、翻页排版、章节衔接
- [本地翻译](本地翻译.md) —— 模型选择、量化档位、MiniCPM5 / Qwen4 要求、预翻译机制
- [性能估算](性能估算.md) —— 内存、加载、解码与每章耗时的估算和实测校准
- [术语表](术语表.md) —— 双层术语表与翻译智能体
- [书库与发现](书库与发现.md) —— 书架、排行、动画化作品、搜索
- [数据与隐私](数据与隐私.md) —— 缓存管理、隐私边界
- [技术架构](技术架构.md) —— llama.cpp 集成与翻译流水线
- [常见问题](常见问题.md) —— 侧载续签、模型下载、量化怎么选

## 图集

| iPhone | iPad | Mac |
| --- | --- | --- |
| ![iPhone 首页](images/iphone-home.jpg) | ![iPad 双页](images/ipad-spread.jpg) | ![Mac 首页](images/mac-home.jpg) |

## 许可

- 翻译模型 [Index-Translate](https://huggingface.co/IndexTeam)、[MiniCPM5-2B](https://huggingface.co/openbmb/MiniCPM5-2B) 与 [Qwen4-35B-A3B](https://huggingface.co/Qwen/Qwen4-35B-A3B) 采用 **Apache 2.0**（Index Team / OpenBMB / Qwen Team）
- [llama.cpp](https://github.com/ggml-org/llama.cpp) 采用 **MIT**
- 详见仓库根目录的 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)

> 本项目与「株式会社ヒナプロジェクト」及小説家になろう官方无任何关联，仅供个人学习交流使用。
