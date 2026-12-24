#!/bin/bash
# Author: Zeno Ren
# 渲染主窗口各页和状态栏菜单的深浅色截图：scripts/render_ui_previews.sh 输出目录 [页名,页名-dark…]
# TYPCHO_PREVIEW_VARIANT=empty / narrow / expanded 分别看空数据、最窄窗口、全部展开的样子。
# TYPCHO_PREVIEW_THEME=graphite / mist / pine / clay 指定主题；再加 TYPCHO_PREVIEW_VARIANT=switch
# 则先用默认主题打开页面、再当场切换，结果应当和直接指定主题一样。
# UI_PREVIEW_REUSE=1 直接用 UI_PREVIEW_WORK 里上次编译好的程序，同时看几套主题时不用重编。
# 菜单（menu）要点名才渲染：截图时会在屏幕上弹出不到一秒。
# 在源码副本里换掉钥匙串和共享偏好设置，并使用临时主目录；不读真实数据、不联网、不录音。
# SPARKLE_DIR 指向含 Sparkle.framework 的目录（任意一次 Xcode 构建的 Products 目录）。
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?用法: render_ui_previews.sh 输出目录 [页名]}"
PAGES="${2:-}"
SPARKLE_DIR="${SPARKLE_DIR:-/tmp/VoicePolishDerived/Build/Products/Release}"
WORK="${UI_PREVIEW_WORK:-$(mktemp -d "${TMPDIR:-/tmp}/typcho-ui.XXXXXX")}"
APP="$WORK/TypchoUIPreview.app"
mkdir -p "$OUT"
if [ -z "${UI_PREVIEW_REUSE:-}" ]; then
mkdir -p "$WORK/src" "$APP/Contents/MacOS" "$APP/Contents/Resources"
rm -rf "$WORK/src"/*

cp "$ROOT_DIR"/VoicePolishCore/Sources/VoicePolishCore/*.swift "$WORK/src/"
# 核心库和 App 各有一个 AudioRecorder，编进同一个模块前先改名
perl -pi -e 's/\bAudioRecorder\b/CoreAudioRecorder/g' "$WORK"/src/*.swift
for f in "$ROOT_DIR"/Sources/*.swift; do
    base=$(basename "$f")
    [ "$base" = main.swift ] && continue
    cp "$f" "$WORK/src/App_$base"
done
cp "$ROOT_DIR/scripts/ui_preview_main.swift" "$WORK/src/UIPreviewMain.swift"
cd "$WORK/src"
# 钥匙串 → 内存；共享偏好设置 → 预览专用；旧钥匙串迁移 → 不执行
perl -0pi -e 's/public final class KeychainSecretStore: SecretStoring \{.*?\n\}\n/public final class KeychainSecretStore: SecretStoring {\n    public static let shared = KeychainSecretStore()\n    private static let store = InMemorySecretStore()\n    public init(service: String = "", accessGroup: String? = nil) {}\n    public func get(_ account: String) -> String? { Self.store.get(account) }\n    \@discardableResult public func set(_ account: String, _ value: String?) -> Bool { Self.store.set(account, value) }\n}\n/s' SecretStore.swift
# 全部编进一个模块，去掉对核心库模块的引用
perl -pi -e 's/^\s*import VoicePolishCore\s*$/\n/' ./*.swift
perl -pi -e 's/group\.com\.voicepolish\.shared/typcho.ui.preview.shared/' ProcessingMode.swift
perl -pi -e 's/^(\s*)migrateLegacyArkKeychainItem\(\)$/$1\/\/ preview: skipped/' VoicePolishConfig.swift
if grep -q 'SecItem' SecretStore.swift || grep -qE '^\s*migrateLegacyArkKeychainItem\(\)$' VoicePolishConfig.swift; then
    echo "预览副本里仍有钥匙串访问，停止" >&2; exit 1
fi

cp "$ROOT_DIR/Info.plist" "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string ink.zeno.typcho.ui-preview "$APP/Contents/Info.plist"
plutil -replace CFBundleExecutable -string TypchoUIPreview "$APP/Contents/Info.plist"
plutil -replace CFBundleName -string Typcho "$APP/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string Typcho "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$(grep -m1 -o 'MARKETING_VERSION = [0-9.]*' "$ROOT_DIR/VoicePolish.xcodeproj/project.pbxproj" | sed 's/.*= //')" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string preview "$APP/Contents/Info.plist"
find "$ROOT_DIR/Resources" "$ROOT_DIR/Sources" -maxdepth 2 \( -name '*.png' -o -name '*.icns' -o -name '*.html' \) -exec cp {} "$APP/Contents/Resources/" \;

# 强调色在素材目录里，和正式构建一样编译进去
xcrun actool "$ROOT_DIR/Resources/Assets.xcassets" --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 14.0 --accent-color AccentColor \
    --output-partial-info-plist "$WORK/assets.plist" > "$WORK/actool.log" 2>&1 || { tail -20 "$WORK/actool.log" >&2; exit 1; }
plutil -replace NSAccentColorName -string AccentColor "$APP/Contents/Info.plist"

xcrun swiftc -disable-sandbox -swift-version 5 -Onone -j 6 -parse-as-library -module-name Typcho \
    -target "$(uname -m)-apple-macos14.0" -module-cache-path "$WORK/modules" \
    -F "$SPARKLE_DIR" -framework Sparkle -Xlinker -rpath -Xlinker "$SPARKLE_DIR" \
    "$WORK"/src/*.swift -o "$APP/Contents/MacOS/TypchoUIPreview" 2> "$WORK/build.log" || {
        grep -E 'error:' "$WORK/build.log" | head -40 >&2; exit 1; }

fi

THEME="${TYPCHO_PREVIEW_THEME:-standard}"
theme_args=(-AppTheme "$THEME")
[ "${TYPCHO_PREVIEW_VARIANT:-}" = switch ] && theme_args=()   # 启动参数会盖住运行中的切换

# 深浅色各开一个进程、各用一个临时主目录，同时渲染；偏好设置不随主目录隔离，外观用启动参数固定
pids=()
for mode in light dark; do
    home="$WORK/home-$THEME-${TYPCHO_PREVIEW_VARIANT:-}-$mode"
    rm -rf "$home" && mkdir -p "$home"
    env TYPCHO_PREVIEW_VARIANT="${TYPCHO_PREVIEW_VARIANT:-}" TYPCHO_PREVIEW_THEME="$THEME" HOME="$home" CFFIXED_USER_HOME="$home" TYPCHO_PREVIEW_HOME="$home" PATH=/usr/bin:/bin \
        "$APP/Contents/MacOS/TypchoUIPreview" "$OUT" "$PAGES" "$mode" -MainWindowAppearance "$mode" ${theme_args[@]+"${theme_args[@]}"} 2>"$home.log" &
    pids+=($!)
    # 当场切换要改偏好设置，两个进程共用一份，只能先后跑
    if [ "${TYPCHO_PREVIEW_VARIANT:-}" = switch ]; then wait "$!" || true; fi
done
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
[ "$status" = 0 ] || { tail -20 "$WORK/home-$THEME-${TYPCHO_PREVIEW_VARIANT:-}-"*.log >&2; exit 1; }
