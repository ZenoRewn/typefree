# TypeFree 对照 voxt：优化建议与菜单栏模式

Author: Zeno Ren

日期：2026-09-20。TypeFree 基线：`9b3edab`；voxt 源码快照：[04962c1](https://github.com/hehehai/voxt/tree/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9)。

## 建议路线

保留 TypeFree 现有的 Swift/AppKit、VoicePolishCore 和 Azure 适配器。最值得借鉴的是 **voxt 对会话与文字投递的管理，以及按应用配置的交互**。优先补强“文字投到哪里、是否只投一次、复制内容能否恢复”，然后增加菜单栏最近结果和应用风格预设。暂不引入会议录音、本地大模型和数据库迁移。

本次已完成 Dock 行为修改；下表是后续建议，不代表这些功能已经实现。结论来自源码对照，没有构建运行 voxt，也没有测量两个 App 的性能差异。

| 优先级 | 建议与用户收益 | TypeFree 当前依据 | voxt 可借鉴部分 | 最小落地范围与验收 |
| --- | --- | --- | --- | --- |
| P1 | **会话与投递统一管理**：减少切换 App、取消或晚到回调时的误投递 | `AppDelegate.startRecording` 只记录目标 App 名作反馈；`handlePipelineState(.done)` 使用完成时的前台 App；`TextDelivery.deliver` 排队 30 ms 发粘贴键，但立即返回 `.pasted`。流水线的历史 ID 不等于可取消的投递代次 | [RecordingSessionLifecycle](https://github.com/hehehai/voxt/blob/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9/Voxt/App/Recording/RecordingSessionLifecycle.swift)、[TextInjectionTransaction](https://github.com/hehehai/voxt/blob/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9/Voxt/App/TextInjectionTransaction.swift) 把过期回调、取消、只完成一次分别管住 | 录音开始保存会话 ID 和目标进程；投递前再次校验；异步报告“已发粘贴请求 / 仅复制 / 已取消”。先测试重复回调、取消后返回、录音中切 App、目标退出。不能把发出快捷键当作编辑器确认接收 |
| P1 | **重叠粘贴保留原始剪贴板**：连续操作后仍能粘贴用户原先复制的内容 | 已复制全部 pasteboard item/type，也检查 `changeCount`；但第二次投递若赶在第一次 200 ms 恢复前开始，会把第一次的临时结果当作用户原剪贴板 | [PasteboardTextWriter](https://github.com/hehehai/voxt/blob/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9/Voxt/Core/Utilities/PasteboardTextWriter.swift) 让重叠写入继承最初快照，并用恢复 ID 管理归属 | 保留 TypeFree 支持图片、文件和富文本的完整快照，增加恢复令牌。用独立测试剪贴板覆盖 A→B 连续写入、期间用户复制相同文字、图片和文件还原。voxt 当前只保留文字，不能直接替换现有实现 |
| P2 | **菜单栏最近 5 条结果**：隐藏 Dock 后，无需打开主窗口就能取回刚才的文字 | `StatusBarController` 已有录音、设置、麦克风和纠错入口，缺少最近结果 | [StatusMenuHistorySupport](https://github.com/hehehai/voxt/blob/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9/Voxt/App/StatusMenuHistorySupport.swift) 使用有界预览和缓存，菜单展开不读存储 | 最近 5 条、点击复制、进入完整历史；历史更新时刷新缓存，预览缩短但复制全文。允许隐藏预览，避免菜单展开暴露口述内容。验证删除、空历史、长中文和 emoji |
| P2 | **按 App 选择整理风格**：聊天保留口吻，邮件更正式，代码场景保留术语 | `TextDelivery.adjustedTextForDelivery` 已有聊天软件去句末句号规则；尚未形成按 App 配置提示词的入口 | [AppBranchURLPatternService](https://github.com/hehehai/voxt/blob/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9/Voxt/Core/AppBranchURLPatternService.swift) 支持 URL 分组及提示词；功能配置独立存储 | 第一版只按 bundle ID 选“聊天 / 邮件 / 技术记录”预设，并允许回到全局配置。录音开始冻结选择；词库、人名、数字、否定表达必须保留。网页 URL、选中文本和截图上下文另行评估，默认不采集 |
| P2 | **配置状态与连接验证分开显示**：明确“填完配置”和“最近连通过” | 首页健康卡主要检查权限与 `isConfigured()`，全绿显示“配置就绪 · 一切正常”；模型页已有显式连接测试 | [ModelConfigurationIssueResolver](https://github.com/hehehai/voxt/blob/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9/Voxt/Settings/Models/ModelConfigurationIssueResolver.swift) 区分未配置、检测中及确认缺失，避免把未知当故障；[FeatureSettingsStore](https://github.com/hehehai/voxt/blob/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9/Voxt/Settings/Features/FeatureSettingsStore.swift) 按功能管理配置 | 复用现有 Azure 测试适配器，记录验证时间与配置版本；变更 endpoint/deployment 后旧成功状态失效；ASR、润色、问答分别呈现。未验证显示“已配置，尚未验证”，不在启动时自动消耗 API 用量 |
| P3 | **历史读取与设置代码按职责整理**：数据变多时再做针对性优化 | 历史界面已有分批创建卡片，但入口先 `historyStore.load(limit: 500)`；`SettingsWindowController.swift` 7,719 行、`AppDelegate.swift` 2,779 行，职责集中 | [HistoryRepository](https://github.com/hehehai/voxt/blob/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9/Voxt/Core/History/HistoryRepository.swift) 支持列表摘要、limit/offset；[架构说明](https://github.com/hehehai/voxt/blob/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9/docs/Architecture.md) 按所有权拆分 | 先测 500/5,000 条数据的首屏、主线程阻塞与内存，再决定后台分页/索引。模型设置、历史视图可逐步独立；不要仅按行数拆文件。若改数据库，必须保持现有历史加密、备份和失败回退 |

P1 是建议处理顺序，不表示已经在真实用户环境复现数据误投。尤其剪贴板重叠是可从当前写入/恢复顺序推导出的边界，需先用受控时序测试复现，再改代码。

## 保留现有优势

- TypeFree 已有多类型剪贴板快照、加密历史、失败录音保存与重新转写、术语纠正、流式转写和 Azure 服务适配。这些能力应继续使用。
- voxt 自身的架构文档也说明：目录拆分不等于模块隔离；主 App 仍有跨功能状态；文字注入没有编辑器端确认。不能将它当成无条件可靠的实现模板。
- voxt 的本地 MLX/GGUF、会议与笔记功能会增加模型下载、常驻资源、音源权限和维护范围。只有明确需要离线识别或会议场景时，再单独验证准确率、内存与耗电。
- voxt 的屏幕/选区上下文是新能力，也意味着新的数据来源。建议先做好仅按应用选择提示词，不默认读取或发送窗口内容。

## 本次菜单栏修改

1. `Info.plist` 增加 `LSUIElement=true`，让 macOS 从启动阶段把 App 视为菜单栏应用。
2. `DockIcon.isShown` 默认改为 `false`。已有明确选择仍被尊重；当前本机“在 Dock 中显示”已通过 App 设置关闭。
3. 保留现有状态栏、打开设置、访达重开及手动开启 Dock 的逻辑。打开设置也维持隐藏 Dock。

没有直接复制 voxt 的 Dock 策略：[AppBehaviorController](https://github.com/hehehai/voxt/blob/04962c1b4a4f6c46fbda84c1cf29124c4d9edab9/Voxt/Core/AppBehaviorController.swift) 在主窗口显示时返回 `.regular`，即使 `showInDock=false` 也会显示 Dock，不符合本次要求。

本机交付：`/Applications/Typefree Azure.app`，版本 **3.0.5 / Build 30503**，Bundle ID 保持 `ink.zeno.typefree.azure`，使用原 Apple Development 身份签名。新产物及旧安装包备份在 `mac/dist/local-20260920-30503/`；未重建配置或历史目录。

## 验证

- 修改前运行进程为 `.regular`，隐藏 Dock 断言失败；旧包的 `LSUIElement` 检查也失败。
- 新版 Release 构建成功，`codesign --verify --deep --strict` 通过。
- 核心库 XCTest：**265 项通过，0 失败**。这不代替 AppKit 窗口与菜单栏验收。
- 新版启动后只运行一个目标实例，`LSUIElement=true`、`activationPolicy=.accessory`；主窗口打开时 Dock 仍隐藏，桌面截图确认顶部菜单栏图标保留。
- 关闭主窗口后，窗口枚举没有 Typefree 可见窗口，原进程仍运行且保持 `.accessory`；从 App 入口重新打开主窗口成功。显式打开 Dock 开关变为 `.regular`，再关闭恢复 `.accessory`；最终保持关闭。
- 构建保留现有编译警告（包括 AnswerPanel 捕获方式、缺失 Frameworks 搜索目录及无 AppIntents 元数据）；本次未扩大范围清理。

可重复的只读检查（先运行 App，并关闭“在 Dock 中显示”）：

```bash
xcrun swift mac/scripts/verify_menu_bar.swift '/Applications/Typefree Azure.app'
```

日志位于被 Git 忽略的 `mac/dist/local-20260920-30503/evidence/`。本轮没有发起 Azure 计费测试、录制麦克风内容或重新评测识别质量。

## 来源与许可

参考项目：[hehehai/voxt](https://github.com/hehehai/voxt)，Apache-2.0；TypeFree 延续上游 GPL-3.0 及原有商标声明。本次仅做源码研究和独立的 Dock 配置修改，没有引入 voxt 源码或依赖。若后续复制实现，应保留相关许可、版权及 NOTICE（如适用）。
