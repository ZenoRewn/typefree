<p align="center"><img src="mac/Resources/TypchoMark.png" width="112" height="112" alt="Typcho"></p>
<h1 align="center">Typcho</h1>
<p align="center">让想法，自然成文。<br>Author: Zeno Ren</p>

Typcho 是原生 macOS 语音输入应用：按住快捷键或鼠标说话，松开后识别、整理并输入到光标处。支持语音翻译、快速问答、个人词库与本地加密历史。

当前版本：**3.1.0 / Build 31000**。新增 MAI 与 Speech Fast 自动主备恢复、切换记录及独立备用连接测试；[版本说明](mac/docs/ASR-FAILOVER-3.1.0.md)。

本项目基于 [Typefree](https://github.com/kdsz001/typefree) 的 GPL-3.0 代码，加入 Azure 直连、输入投递保护与新的 Typcho 界面。保留上游作者的代码归属与 [许可证](mac/LICENSE)。上游 Typefree 商标、图标及官网内容不作为 Typcho 的品牌素材；[原上游说明](mac/docs/upstream/README.md) 留作来源记录。

## 界面与品牌

- 原生 Glass 侧栏、实底内容卡片、统一的紫蓝强调色，支持浅色、深色和跟随系统。
- macOS 26+ 使用 `NSGlassEffectView`；macOS 14–15 使用系统材质；降低透明度时使用实底。
- 保留菜单栏模式、最近转写、鼠标长按和右上滑动翻译。
- 在「设置 → 快捷键 → 开始录音快捷键」选择 Option（默认）、Command+Option 或 Shift+Option，立即生效并自动保存；首页也可切换。
- 图标方案由 Azure OpenAI `gpt-image-2.5-flare` 生成；原始图片、提示词及对比图在 [output/imagegen](output/imagegen)。
- 参考 macOS 27 / iOS 27 的设计语言；当前交付为 macOS，尚未实现 iOS 应用。

## 开发与构建

要求 macOS 14+，Xcode 26+（本次验证使用 Xcode 27）。

```bash
swift test --package-path mac/VoicePolishCore
TYPCHO_DEVELOPMENT_TEAM=你的个人TeamID bash mac/build.sh
```

构建产物为 `mac/dist/Typcho Install.app`。安装脚本会保存旧包备份，不迁移或删除配置、钥匙串与历史。当前自用安装沿用 `ink.zeno.typefree.azure` 作为兼容标识；显示名称和可执行文件名为 Typcho。

详细配置见 [Azure 使用指南](mac/docs/AZURE.md)，历史视觉改动见 [Typcho 视觉更新](mac/docs/TYPCHO-DESIGN-20260920.md)。
