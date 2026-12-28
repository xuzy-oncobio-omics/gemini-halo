#!/bin/zsh
set -euo pipefail

PLUGIN_DIR="$HOME/.gemini/plugins/gemini-powertools"
APP_BUNDLE="$PLUGIN_DIR/bin/GeminiPowertoolsHUD.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_LABEL="com.gemini-halo.hud"
PLIST_PATH="$LAUNCH_AGENTS_DIR/$PLIST_LABEL.plist"
UID_NUM="$(id -u)"
REPO_SLUG="${GEMINI_HALO_REPO:-$(cat "$PLUGIN_DIR/REPO" 2>/dev/null || echo "xuzy-oncobio-omics/gemini-halo")}"
VER_STR="$(cat "$PLUGIN_DIR/VERSION" 2>/dev/null || echo "1.0.0")"

echo "[1/3] 停止旧守护并准备官方 Gemini.app 透明贴边 HUD (Apple Silicon arm64)..."
launchctl bootout "gui/$UID_NUM/$PLIST_LABEL" 2>/dev/null || true
pkill -x GeminiPowertoolsHUD 2>/dev/null || true
sleep 0.3
mkdir -p "$PLUGIN_DIR/data" "$PLUGIN_DIR/bin" "$LAUNCH_AGENTS_DIR"

if [ -x /usr/bin/swiftc ] && [ -f "$PLUGIN_DIR/hud/HUDApp.swift" ]; then
  echo "      检测到系统 Swift 编译器，原生本地编译中..."
  rm -rf "$APP_BUNDLE"
  mkdir -p "$MACOS_DIR"
  /usr/bin/swiftc \
    -O \
    -swift-version 5 \
    -target arm64-apple-macosx15.0 \
    -parse-as-library \
    "$PLUGIN_DIR/hud/HUDApp.swift" \
    -framework Cocoa \
    -framework SwiftUI \
    -framework CoreGraphics \
    -framework WebKit \
    -framework Network \
    -o "$MACOS_DIR/GeminiPowertoolsHUD"

  cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key>
    <string>Gemini Halo HUD</string>
    <key>CFBundleExecutable</key>
    <string>GeminiPowertoolsHUD</string>
    <key>CFBundleIdentifier</key>
    <string>com.gemini-halo.hud</string>
    <key>CFBundleName</key>
    <string>Gemini Halo HUD</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VER_STR</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF
elif [ ! -x "$MACOS_DIR/GeminiPowertoolsHUD" ]; then
  echo "      未检测到 /usr/bin/swiftc，尝试从 GitHub Releases 下载预编译 arm64 挂件..."
  TMP_ZIP="$(mktemp /tmp/gemini-halo-hud.XXXXXX.zip)"
  ASSET_URL="https://github.com/$REPO_SLUG/releases/latest/download/GeminiPowertoolsHUD-arm64.zip"
  if curl -fsSL "$ASSET_URL" -o "$TMP_ZIP"; then
    rm -rf "$APP_BUNDLE"
    ditto -xk "$TMP_ZIP" "$PLUGIN_DIR/bin"
    rm -f "$TMP_ZIP"
  else
    rm -f "$TMP_ZIP"
    echo "错误: 未安装 Xcode Command Line Tools 且未能下载预编译包。"
    echo "请先运行 xcode-select --install 后重新执行 install.sh。"
    exit 1
  fi
fi

echo "[2/3] 执行本机 Ad-hoc 签名并校验..."
/usr/bin/codesign --force --deep --sign - "$APP_BUNDLE"
/usr/bin/codesign --verify --verbose=2 "$APP_BUNDLE"

echo "[3/3] 注册用户级 LaunchAgent 随登录静默启动..."
cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$PLIST_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$MACOS_DIR/GeminiPowertoolsHUD</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$UID_NUM/$PLIST_LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST_PATH"
echo "Gemini Halo HUD ($VER_STR) 已启动并驻留后台！"
