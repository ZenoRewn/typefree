# Typcho 转写故障修复与历史重试入口

Author: Zeno Ren

日期：2026-09-22。已安装版本：3.0.5 / Build 30508，位置 `/Applications/Typcho.app`。

## 已确认原因

本机原安装为 Build 30507，选择 MAI-Transcribe-2、East US Speech 端点及 `clean` 转写风格。最近录音正常停止，但识别和历史重试均返回 HTTP 400。

使用已有的 10.875 秒合成中英音频，向同一端点按当前请求格式复现 HTTP 400。Speech 网关返回的是前后带说明文字的 JSON，而非完整 JSON 响应：

```text
MAI service returned an error: BadRequest -
{"error":{"code":"unsupported_transcript_mode","message":"Unsupported transcript mode: 'clean'."}}
```

因此原错误解析只显示 HTTP 400，遗漏了可用于恢复的具体原因。官方 [MAI 文档](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/mai-transcribe) 当日列出 `clean`，但本机所用端点实测不接受。不能据文档推断所有区域或部署已支持。

## 本轮处理

- 通过 App 模型页将本机 MAI 风格保存为 `verbatim`；继续使用原 MAI 模型和现有文本部署。后续语音优化负责整理口头语。
- HTTP 层识别 MAI 网关包装的错误，仅保留错误码和请求 ID。`unsupported_transcript_mode` 会直接提示在模型页选择“逐字保留”，不显示可能包含私有文本的原始响应。不对确定性的 HTTP 400 自动重复上传音频。
- 普通录音的流式收尾失败也记录具体错误，避免日志只有“保存失败录音”。
- 历史卡片直接显示“复制输出 / 重试 / …”。有音频时完整重跑识别及优化；音频不存在但有原文时重新优化；两者均不存在时禁用。重试中仍显示原有进度。
- “…”只保留编辑文字、导出音频及删除。新旧失败占位均提示直接点击“重试”；旧记录仅调整显示，不迁移或重写历史文件。失败卡片不再显示空白“原文”。
- 模型页推荐逐字风格，标明清理口头语属于需要服务端支持的预览选项。

## 验证

| 验证层次 | 结果 |
| --- | --- |
| 回归测试 | 先复现包装错误丢失和恢复提示缺失，再修复。新增 3 项，核心库共 305 项通过、0 失败 |
| 真实请求对照 | 合成音频 `clean` 返回 400；`verbatim` 返回 200 |
| 生产 Swift 适配器 | AzureEvaluate 使用当前 MAI 及文本部署完成合成音频转写和整理；识别 2.597 秒，合计 5.544 秒，单次样本，不是性能基准 |
| 文本检查 | 合成样本保留 Azure OpenAI、Azure Speech、否定表达、500 美元和英文句子 |
| 已安装 App | 识别与文本服务两项“测试连接”均显示成功；此次使用 App 自身钥匙串配置 |
| 构建及签名 | Xcode Release 构建成功；构建包及安装包严格签名校验通过，沿用原 Apple Development 身份和 Bundle ID |
| 原生界面 | 实查按钮并排、更多菜单内容、旧失败提示及模型页排版 |
| 数据与运行 | 历史仍为 75 条；安装前后加密历史文件 SHA-256 相同、音频文件数量相同；配置 JSON 无 API Key；单实例运行，保持隐藏 Dock 模式 |

安装前后的配置文件字节哈希不同，因此不声称整个配置文件逐字节不变；已读回核对服务端点、所选模型及 `verbatim` 风格。没有更换凭据。

未录制或重传用户历史音频，没有验收真实麦克风到外部编辑器的完整链路，也未把按钮可见性检查解释为历史重试端到端测试。

另检查了 2026-09-21 的一次旧崩溃：系统记录 `memory corruption of free block`，触发于 `com.apple.NSEventThread`，栈中没有足以定位原因的应用函数。本轮没有复现、没有将其归因为上述 HTTP 400，也不声明修复该崩溃。

构建、测试和脱敏真实请求证据位于 Git 忽略目录 `mac/dist/local-20260922-30508/evidence/`。旧安装包保留在同版目录的 `Previous Installed Typcho.app`，可供回退。本轮没有提交、推送或发布 GitHub 版本。
