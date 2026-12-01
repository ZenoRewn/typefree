# App 内设置录音快捷键

Author: Zeno Ren

2026-09-22：已更新本机 `/Applications/Typcho.app`。

- 「设置 → 快捷键」新增「开始录音快捷键」选择入口；首页共用同一菜单。
- 首组预设为 Option、Command+Option、Shift+Option；默认仍是 Option，已有选择不迁移。其他单键和自定义快捷键继续保留。
- 选择后自动保存、立即更新监听器，并同步刷新首页、设置页及菜单栏提示。
- 组合键的两键都按下才开始；长按后松开任一所需键结束。支持两种按下顺序与松开顺序，保留单击开始/停止模式。
- 区分完整组合与多余修饰键，避免松开无关修饰键时误启动。使用第一次松开的时刻判定单击/长按，避免组合键逐个松开跨越时间阈值而误判。
- 快捷键选择不打开系统设置；首次麦克风、辅助功能授权仍由 macOS 管理。

## 验证

- 先用生产快捷键代码复现 `Missing recording preset: commandOption`，再实现。
- `bash mac/scripts/test_recording_hotkeys.sh`：96 项断言通过，包括组合匹配、按下/松开顺序、重复事件、单击/长按、临界松开、即时切换、配置重载及旧自定义快捷键兼容。使用临时配置、内存凭据和模拟事件，不监听全局按键、不录音。
- `swift test --package-path mac/VoicePolishCore`：324 项测试通过，0 失败。
- Xcode Release 构建成功，构建包与安装包的严格签名校验通过；沿用已安装版本的 Bundle ID 和 Apple Development 身份。
- 原生 UI 实查：设置页入口、三个菜单预设、Shift+Option 与 Command+Option 的双向页面同步、长选项的首页及设置页排版；检查后选中 Command+Option。
- 安装后单实例运行，继续隐藏 Dock；界面显示麦克风与辅助功能均已允许。

按键手势通过注入事件验证；本轮未另行验收真实麦克风到云端转写的完整链路。

构建及测试日志位于 `mac/dist/hotkeys-20260922/evidence/`，本次构建副本位于同目录的 `Typcho.app`，原安装包备份为 `Previous Installed Typcho.app`。未提交或推送 Git 更改。
