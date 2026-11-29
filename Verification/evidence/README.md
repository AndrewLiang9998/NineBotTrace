# B72 验证证据

本目录记录 Linux 实际执行、源码与接口复核；不是 Apple SDK 或实车验证。

- swift-full.log：完整 SwiftPM Core，291 项。
- python-full.log：完整 Python 回归，340 项。
- web-tests.log：9 项合成 DOM 网页脚本行为测试。
- swift-subset.log：不带 Crypto 的精简子集，254 项，不与完整套件相加。
- swift-syntax.*：60 份 Swift 源码语法解析，Swift 5 语言模式，不是 iOS 类型检查。
- swift-python-roundtrip.json：从全新目录生成的 Swift 诊断报告与原件，在 Python 中校验。
- cross-language-evidence.json、synthetic-evidence.zip：真实 Swift 类型与导出器生成的合成 fixture，7 份源文件／8491 字节，含旧 GATT；不是实车日志。可用包内 analyze_evidence_bundle.py 对 ZIP 复查。
- early-version-audit.json：10 个早期 ZIP 的 CRC、SHA 和源码对照。历史版本仅做源码审计，没有重跑各旧版全套测试。
- b72-*review.json：广播、投屏历史、媒体重入等专项复查与边界说明。
- b72-real-gatt-regression.json：用户提供 GATT 原件与 B71 分析结果比较；未把零通知或缺 sidecar 改成成功。

日志中的绝对路径是本次验证环境的路径。复现请按项目 README 和 Verification/Mac本地验证.md 使用自己的路径。
