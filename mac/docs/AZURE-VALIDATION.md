# Azure 首版验证记录

Author: Zeno Ren

本文件保留首版离线验证结果；后续已完成的真实 Azure 调用与已签名 App 验证见 [本地 App 验证记录](LOCAL-APP-20260920.md)。

日期：2026-09-20。原始基线：`4182bfe`（v3.0.5）。

| 项目 | 本轮结果 |
| --- | --- |
| 核心库 XCTest | 262 项通过，0 失败；原基线为 238 项 |
| Azure 协议与集成模拟 | 19 项通过，使用注入的 URLSession／URLProtocol，没有连接真实 Azure |
| 丢尾与英文拼接 | 先用测试复现失败，再修复；包含静音尾段恢复、无重复拼接及取消 |
| macOS Debug 构建 | `xcodebuild` 成功；关闭代码签名，仅用于编译验证 |
| App 产物检查 | 可执行文件存在；上游自动更新关闭；Author 标识存在 |
| 评测语料 | 60 条唯一脚本，尚无真实录音 |
| 评测工具 dry run | 通过，0/60 录音；没有请求 Azure、访问 Key 或生成结果目录 |
| 缺少录音时显式 `--run` | 提前失败，没有请求 Azure或生成结果目录 |
| 源码与配置检查 | `git diff --check` 与 `plutil -lint mac/Info.plist` 通过 |

完整测试命令：

```bash
swift test --package-path mac/VoicePolishCore
```

应用构建命令见 [Azure 使用指南](AZURE.md)。本机验证使用 `/tmp/typefree-azure-xcode-build` 作为 derived data，未覆盖安装现有 App。

全量复验曾发现一项原有 SupportChat 测试的异步等待问题：测试只等待工单文件写完，便断言消息文件已保存。单独重跑通过后，检查确认两个文件在队列中分别写入；测试现同时等待两者，并保留原来的数据完整性断言。修正后全量 262 项测试通过，未修改客服业务实现。

尚未完成：真实 Azure Key／部署验证、真实中英混说录音对比、实际价格与账单核对、应用启动后的界面及麦克风／光标投递验收、签名与安装。模拟测试和编译成功不代表这些项目已经通过。

后续功能仍为未实现：Speech SDK 持续流、GPT Realtime、MAI-Thinking、联网搜索和语音朗读。
