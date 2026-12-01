# Typcho

Author: Zeno Ren

A native macOS voice-to-text workspace: hold to speak, release to transcribe, polish and insert at the cursor. Includes voice translation, quick spoken questions, personal vocabulary and encrypted local history.

Typcho builds on the GPL-3.0 source of [Typefree](https://github.com/kdsz001/typefree), with direct Azure integration, safer text delivery and a refreshed native interface. Original authorship and [license](mac/LICENSE) remain intact. The Typefree trademark and icon are not used as Typcho branding. See the [original upstream README](mac/docs/upstream/README.en.md).

The interface uses native glass for navigation and opaque surfaces for content, with light, dark and system appearances. macOS 26+ uses NSGlassEffectView; macOS 14–15 and reduced transparency have fallbacks. The current deliverable is macOS only; iOS is a future platform.

See the [Chinese project guide](README.md), [Azure setup](mac/docs/AZURE.md) and [logo concepts and prompts](output/imagegen).

Current version: **3.1.0 / Build 31000**, with bounded MAI / Speech Fast failover and recorded recovery details. [Release notes](mac/docs/ASR-FAILOVER-3.1.0.md).
