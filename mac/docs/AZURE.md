# Azure 自用版

Author: Zeno Ren

本机已签名构建和真实 API 调用结果见 [2026-09-20 本地 App 验证记录](LOCAL-APP-20260920.md)。

本版保留 Typefree 的录音、词库、加密历史和文本投递，增加 Mac 直连 Azure 的文本处理与文件转写。没有部署服务器，也没有内置凭据。代码基线：v3.0.5 / `4182bfe`。

## 配置与使用

打开 **设置 → 模型**。上方分别选择语音识别和语音优化服务，下方 **Azure 连接** 填写对应资源。字段失去焦点时自动保存；Key 写入 macOS 钥匙串，其他设置写入原有配置文件。

推荐先保持原来的识别服务，将语音优化切到 **Azure GPT**，验证整理、翻译和问答后，再把识别切到 **Azure → GPT 文件转写** 或 **MAI-Transcribe-2**。

| 字段 | 填写内容 |
| --- | --- |
| OpenAI 资源地址 | `https://资源名.openai.azure.com` 或 `https://资源名.services.ai.azure.com`；也接受末尾带 `/openai/v1/` 的地址 |
| OpenAI API Key | 与上述资源匹配的 Key；不要填写在 URL 中 |
| 整理／翻译部署 | Azure 中实际的 deployment name，例如 `my-polisher`，不一定等于模型名称 |
| 整理模型类型 | GPT-4.1 系列选普通模型；GPT-5 等推理模型选推理模型，以免发送不支持的采样参数 |
| 问答部署 | 可选；留空沿用整理部署。问答模型类型也可独立选择 |
| GPT 转写部署 | `gpt-transcribe`、`gpt-4o-transcribe` 或 `gpt-4o-mini-transcribe` 的部署名称；不用于 diarize 或 Realtime 模型 |
| Speech 资源地址 | `https://资源名.cognitiveservices.azure.com`；不是 Azure Portal 页面，也不是 Foundry 项目 URL |
| Speech API Key | 与 Speech 资源匹配的 Key |
| 语言提示 | 中英混说建议留空自动识别；MAI 单语言示例 `zh`、`en`，普通 Speech 示例 `zh-CN`、`en-US` |
| MAI 转写风格 | 推荐 `verbatim`，口头语交给后续文本优化；3.1.0 开启自动恢复时，`clean` 被拒后会在本次录音改用 `verbatim`，不改写保存的首选设置 |

GPT 文件转写与文本可以使用同一资源的不同部署。Speech Fast 与 MAI 共用 Speech 配置，但 MAI 需要支持该预览模型的区域。实际部署、配额和区域可用性以你的 Azure 资源为准。

**测试连接会产生真实 API 调用**：识别发送短静音音频，文本和问答发送简短测试文本。测试通过只说明这条连接能处理测试请求，不代表实际语音质量已经验证。凭据保存失败时不会继续测试。

## 首版行为

- 文本整理和翻译共用「整理力度」里选的提示词（见下文）和语言口令规则；10 个字以内的短句直接输出，不经过模型。
- Azure 问答支持流式显示和最近六轮对话；**不联网搜索**，面板会明确显示。更换为 Azure GPT 不会继承千问的搜索能力。
- 明确选择 Azure 后始终直连所选资源，包括缺 Key、会员优先或服务失败时；不会自动回退到托管通道或其他供应商。
- 文件转写使用 16 kHz 单声道 PCM WAV。GPT 单次文件最多 25 MB；超限会提示分段，不截断音频。
- 边录边识别仍是按停顿提前提交文件片段；这不是 Azure Speech SDK／Realtime 的持续音频流。
- Azure 分段并发默认 2，可通过非敏感配置 `azure_asr_max_concurrent` 调整为 1–5；1 会关闭并发分段。
- MAI / Speech Fast 默认开启自动恢复：已知风格不兼容先恢复逐字模式；HTTP 408、500、502、503、504、超时或不完整响应可在本次录音切换备用一次。401、403、404、429、未知 400、断网、音频错误及内容过滤直接报告，不切换。识别主备共用同一资源，不能覆盖区域或资源整体故障。
- MAI / Speech Fast 的主备控制统一管理请求次数，不叠加 HTTP 层重试；每段及松手后的整批识别都有总预算。文本与 GPT 文件转写仍保留原有同址重试一次及 Retry-After 规则。
- 流式文本必须收到正常结束事件；过滤、截断和中断不作为完整回答。整理失败仍按原有逻辑输出 ASR 原文并提示原因。
- 英文分段保留词间空格。尾段失败不会静默返回前半段；尾段明确无语音时可合并上一段恢复一次，替换上一段结果以免重复。
- 取消录音会取消在途 Azure 请求及等待中的重试，不会投递取消的结果。
- 文本 token 用量写入现有加密历史；流式录音的处理时长从松手开始统计。旧历史仍可读取。
- 自用构建停用 Sparkle 上游更新启动与安装入口，避免上游版本覆盖 Azure 改动。

Key 配置名称为 `azure_openai_api_key` 和 `azure_speech_api_key`。启动时沿用原有 Keychain 迁移机制。开发进程也可读取 `AZURE_OPENAI_API_KEY`／`AZURE_SPEECH_API_KEY`，但从 Finder 启动的 App 通常不继承终端环境变量，推荐使用设置页。


## 整理速度与备用识别

- 推理型部署默认关闭推理以加快整理，服务不接受时自动降级。可在「语音优化 → 思考强度」调整，或在 `config.json` 用 `azure_openai_polish_reasoning_effort` 指定，填 `default` 则由服务决定。
- 用 `az login` 认证时，「语音优化 → 整理模型」会列出当前资源里可用的 OpenAI 聊天部署（约 15 秒，只读列表），选中后自动设置模型类型。其他认证方式仍手动填写部署名。
- 微软文档（2026-12-23）中 6.1 系列只有 `gpt-6.1-sol` 和 `gpt-6.1-terra`，没有 Luna。Terra 可以关闭推理，适合整理；Sol 不能关闭，会慢一些。模型要先在 Azure 建好部署才会出现在列表里。

## 整理力度

- **标准（默认）**：一直在用的提示词。
- **精简**：输出略短，但较少分段和编号。
- 配置键 `polish_style`，取值 `standard` / `concise`，对所有整理服务生效。

## Gemini

Azure 不提供 Gemini，选「Gemini」后直连 Google，需要自己的 Google AI Studio Key（存钥匙串）。

- 可选 `gemini-3.8-flash`（默认，思考强度 `low`，它的最低档）和 `gemini-3.5-flash-lite`（更快，`minimal`）。可在 `config.json` 用 `gemini_polish_model` 填其他模型。
- 识别出的文字会发给 Google。按其价格页说明，免费额度内的内容可能用于改进产品，付费额度不会。
- 没填 Key 时直接报错并输出原文，不会改走其他服务。
- 主识别响应慢时会同时请求备用识别，先返回者胜出；这类录音会多计一次识别费用。

## Microsoft Entra ID 认证（复用本机 az login）

设置页「Azure 连接 → 认证方式」选择「Microsoft Entra ID」后，不再需要 Key，请求改用 `Authorization: Bearer <token>`，scope 为 `https://cognitiveservices.azure.com/.default`。

- 前提：已安装 Azure CLI 并执行 `az login`。App 会依次查找 `PATH`、`/opt/homebrew/bin`、`/usr/local/bin` 中的 `az`。
- 「使用的登录」默认为自动：首次请求成功后记住该登录对应的订阅（`azure_cli_subscription`），之后用 `az account set` 或 `az login` 切换租户不影响听写。令牌与资源租户不符时，会改用 az 当前登录再试一次；不会逐个尝试其他租户。
- 自动方式首次使用时，az 当前登录须在资源所在租户；不在时直接从下拉列表选择。列表来自本机 `az account list`，不请求 Azure 资源。
- 旧配置中手填的租户 ID（`azure_tenant_id`）仍然有效，且优先于上面的选择。
- 资源必须使用自定义子域名 endpoint（如 `https://资源名.cognitiveservices.azure.com`）；区域通用地址不接受 Entra 令牌。
- 登录账号需要 RBAC 角色：Azure OpenAI 用 `Cognitive Services OpenAI User`，Speech/MAI 用 `Cognitive Services Speech User` 或 `Cognitive Services User`。
- 令牌只缓存在内存中，过期前 5 分钟自动重新获取；App 不写入任何令牌文件。启用后可在资源上设置 `disableLocalAuth=true` 关闭 Key。
- 环境变量引导：`TYPEFREE_AZURE_AUTH=azure_cli`（可选 `AZURE_TENANT_ID`），此时无需 `AZURE_OPENAI_API_KEY`／`AZURE_SPEECH_KEY`，但必须提供 `AZURE_SPEECH_ENDPOINT`。

## Microsoft Entra ID 认证（App Registration 登录）

适合没有安装 Azure CLI 的用户。认证方式选「App Registration 登录」，填写租户 ID 与 Client ID，点「登录 Microsoft」：App 复制登录码并打开 microsoft.com/devicelogin，完成登录（支持 MFA、条件访问）后自动生效。

- App Registration 要求：支持的帐户类型按需选择；「身份验证 → 高级设置 → 允许公共客户端流」设为「是」；无需 client secret、无需 redirect URI。API 权限无需额外添加（使用 `https://cognitiveservices.azure.com/.default`，首次登录时用户或管理员同意）。
- 实现：OAuth 2.0 设备代码流程，仅用 `URLSession`，不引入 MSAL。refresh token 只存钥匙串（`azure_entra_refresh_token`），access token 只在内存中，过期前 5 分钟用 refresh token 续期；refresh token 失效时自动清除并提示重新登录。
- RBAC 与 endpoint 要求同上一节。

## 构建与离线验证

```bash
cd /path/to/typefree
swift test --package-path mac/VoicePolishCore
xcodebuild -project mac/VoicePolish.xcodeproj \
  -scheme VoicePolish -configuration Debug \
  -derivedDataPath /tmp/typefree-azure-build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

第二条命令用于编译验证，不等于完成签名、安装或实际录音验收。实际使用可按原有 `mac/build.sh` 流程使用自己的签名配置构建。不要替换原有配置目录或清空钥匙串。

离线测试通过注入 URLSession 和 URLProtocol 模拟 Azure，覆盖协议格式、部署名称、SSE 拆包、UTF-8、错误响应、重试、取消、Key 保存迁移、分段拼接和尾段完整性。这些测试不证明 Azure 资源已开通。

## 同一批录音对照

[`../evaluation/corpus.json`](../evaluation/corpus.json) 包含 60 条朗读脚本及术语检查点，**尚未附带真实录音**。用自己的声音录制为 `case-01.wav` 至 `case-60.wav`，16 kHz、单声道；将 reference 校正为你实际说出的内容。数字、日期和缩写的合理转写形式需要人工核对。

先 dry run，只检查文件，不读取 Key、不发网络请求、不生成结果目录：

```bash
swift run --package-path mac/VoicePolishCore AzureEvaluate \
  mac/evaluation/corpus.json /absolute/path/to/audio \
  /absolute/path/to/new-evaluation-run
```

在 App 中完成 Azure 配置后，显式加 `--run` 才调用服务。可使用 `--providers=current,azure_openai,azure_mai,azure_speech` 指定对照组；`current` 使用当前保存的 ASR 选择。每组都使用相同的 Azure 文本部署，工具不会改动 App 的供应商选择。每组每条录音会产生 ASR 和可能的文本处理费用。

```bash
swift run --package-path mac/VoicePolishCore AzureEvaluate \
  mac/evaluation/corpus.json /absolute/path/to/audio \
  /absolute/path/to/new-evaluation-run \
  --providers=current,azure_openai,azure_mai,azure_speech --run
```

工具预先检查配置和音频格式。不存在的录音记作 `missing_audio`，不能算通过；已存在的结果目录不会覆盖。输出文件只允许当前用户读取：

- `results.jsonl`：原始转写、整理结果、ASR／总处理耗时、成功 ASR 的请求次数、文本 token 和缺失术语。失败单独记录；费用未知时不填美元估算。
- `summary.json`：成功、失败、缺失数量和成功样本的 P50／P95。

`success` 仅代表调用成功，不代表语义验收通过。CER 仅比较中文字符，WER 仅比较英文词，均忽略其他字符；不代表完整语义正确率。该工具测量**文件 ASR + 文本处理**，不包含录音中提前上传、麦克风转换或光标投递，不能当作 App 的松手延迟。数字、否定词、意义保留、翻译口令和改写幅度需要人工及 App 验证。纯文件对照会对每条非空识别结果调用整理，避免短句跳过模型干扰比较。

请勿把包含私人录音或转写内容的评测结果提交到仓库。

## 后续范围

Azure Speech 持续流、GPT Realtime、MAI-Thinking-1、联网搜索和回答朗读均未包含在首版。MAI-Thinking 使用独立 `/mai/v1` 接口，不能通过填写 GPT 部署名称来启用。应先用上述对照确认文件转写链路的收益，再决定后续投入。

官方参考：[Azure OpenAI v1](https://learn.microsoft.com/en-us/azure/foundry/openai/api-version-lifecycle)、[MAI-Transcribe](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/mai-transcribe)、[Speech Fast](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/fast-transcription-create)。
