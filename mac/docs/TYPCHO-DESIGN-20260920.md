# Typcho 视觉与品牌更新

Author: Zeno Ren

日期：2026-09-20。当前本地版本：3.0.5 / Build 30507。安装位置：`/Applications/Typcho.app`。

## 已交付

- 应用显示名、可执行文件、窗口、菜单、权限说明、导出文件名与构建脚本改为 Typcho。
- 保留 Bundle ID `ink.zeno.typefree.azure`、原 Apple Development 签名身份、配置目录、UserDefaults 键名与钥匙串服务名，避免改名造成配置或历史迁移。
- 原生 Glass 浮动侧栏、36pt 导航行、20pt 连续圆角卡片、分层标题、紫蓝色语音入口与统一语义配色。内容阅读区保持实底。
- 主窗口、问答面板和引导页共享视觉方向；保留现有录音浮窗样式和鼠标/翻译交互。
- 侧栏导航支持辅助功能按钮语义和 press 动作。
- macOS 26+ 使用 `NSGlassEffectView`；旧系统使用 NSVisualEffectView；降低透明度时使用不透明背景。macOS 14–15 回退路径已编译，未在旧系统运行验收。
- 第一组 03「流动丝带」已接入 macOS App 图标、侧栏和关于页。第二组风格探索由用户否定，未应用。

## 验证与证据

- VoicePolishCore：302 项测试通过，0 失败。此次只改界面/品牌，没有修改核心语音模型行为。
- Xcode 27 Release 构建通过；`codesign --verify --deep --strict` 对构建包、分发副本和安装包均通过。
- 安装包的 CFBundleName、CFBundleDisplayName、CFBundleExecutable 均为 Typcho；图标文件与所选源资源逐字节一致。
- 在实际 macOS 27 窗口检查了首页、设置、模型、关于页；检查浅色与深色显示、导航切换和品牌图标。历史条数保持 39，模型配置与已授权麦克风/辅助功能仍可见。
- 退出预览进程后完成安装，只有一个已安装应用实例运行。菜单栏启动属性与隐藏 Dock 状态用 `verify_menu_bar.swift` 复核。
- 外观恢复为用户原有“跟随系统”。没有录制用户音频，没有重新调用转写/润色服务。
- 两组 Logo 的 12 张 PNG 均校验为 1024 × 1024，并保存 SHA-256；完整提示词和模型信息见 [Logo 探索](../../output/imagegen/README.md)。

构建、签名、测试及运行检查日志保存在 Git 忽略目录 `mac/dist/local-20260920-30507/evidence/`。旧应用备份位于同版目录的 `Previous Installed Typefree Azure.app`。更早交付包未覆盖。

## 实际边界

本轮没有验收新的麦克风 → Azure → 外部编辑器全链路，也没有开发或验收 iOS 应用。系统材质由 macOS 决定，未来 iOS 可沿用品牌与语义层次，具体控件应按平台实现。生成 Logo 是带背景的栅格源图，后续若需要矢量或分层图标应另行制作。

## 设计依据

- [Apple macOS 27](https://www.apple.com/os/macos/)
- [Apple iOS 27](https://www.apple.com/os/ios/)
- 本机 Xcode 27 SDK 的 `NSGlassEffectView.h`：Glass 自 macOS 26 可用，按可用性分支保留旧系统路径。
- [OpenAI Image generation](https://developers.openai.com/api/docs/guides/image-generation)：核实 Flare 的实际模型名；调用走 Azure，未使用第三方图像网关。

保留上游代码与 GPL-3.0 归属，原上游说明位于 `mac/docs/upstream/`。本项目根 README 已标明 Author: Zeno Ren。
