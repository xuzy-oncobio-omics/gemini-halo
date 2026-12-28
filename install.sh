#!/bin/zsh
set -euo pipefail

# Gemini Halo unified installer (works both from a local clone AND via `curl -fsSL ... | zsh`)
REPO_SLUG="${GEMINI_HALO_REPO:-xuzy-oncobio-omics/gemini-halo}"
REF="${GEMINI_HALO_REF:-main}"
TARGET_DIR="$HOME/.gemini/plugins/gemini-halo"
CONFIG_DIR="$HOME/.gemini/config"
MCP_GLOBAL="$CONFIG_DIR/mcp_config.json"

SCRIPT_SOURCE="${(%):-%N}"
SCRIPT_DIR=""
if [ -n "$SCRIPT_SOURCE" ] && [ -f "$SCRIPT_SOURCE" ]; then
  SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_SOURCE")" && pwd)"
fi

TMP_STAGE=""
cleanup() {
  if [ -n "$TMP_STAGE" ] && [ -d "$TMP_STAGE" ]; then
    rm -rf "$TMP_STAGE"
  fi
}
trap cleanup EXIT

if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/plugin.json" ] && [ -f "$SCRIPT_DIR/hud/HUDApp.swift" ]; then
  PKG_DIR="$SCRIPT_DIR"
  echo "=== 从本地目录安装 Gemini Halo ($PKG_DIR) ==="
else
  echo "=== 正在从 GitHub 拉取 Gemini Halo ($REPO_SLUG @ $REF) ==="
  TMP_STAGE="$(mktemp -d /tmp/gemini-halo-install.XXXXXX)"
  if [[ "$REF" == v* ]]; then
    TAR_URL="https://github.com/$REPO_SLUG/archive/refs/tags/$REF.tar.gz"
  else
    TAR_URL="https://github.com/$REPO_SLUG/archive/refs/heads/$REF.tar.gz"
  fi
  curl -fsSL "$TAR_URL" -o "$TMP_STAGE/src.tar.gz"
  tar -xzf "$TMP_STAGE/src.tar.gz" -C "$TMP_STAGE"
  PKG_DIR="$(find "$TMP_STAGE" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  if [ -z "$PKG_DIR" ] || [ ! -f "$PKG_DIR/plugin.json" ]; then
    echo "错误: 下载的压缩包中未找到 plugin.json，请检查仓库名 $REPO_SLUG 与分支/标签 $REF。"
    exit 1
  fi
fi

mkdir -p "$TARGET_DIR/skills/gemini-usage-hud" "$TARGET_DIR/server" "$TARGET_DIR/hud" "$TARGET_DIR/assets" "$TARGET_DIR/bin" "$TARGET_DIR/data" "$CONFIG_DIR"

# Migrate legacy data if upgrading from old pre-release directory
LEGACY_DIR="$HOME/.gemini/plugins/gemini-powertools"
if [ -d "$LEGACY_DIR" ]; then
  pkill -x GeminiPowertoolsHUD 2>/dev/null || true
  if [ -d "$LEGACY_DIR/data" ]; then
    cp -n "$LEGACY_DIR/data/"* "$TARGET_DIR/data/" 2>/dev/null || true
  fi
fi

# Copy code & manifests while preserving existing user data/ (settings, quota cache, archived turns)
cp "$PKG_DIR/plugin.json" "$TARGET_DIR/plugin.json"
cp "$PKG_DIR/VERSION" "$TARGET_DIR/VERSION"
printf "%s\n" "$REPO_SLUG" > "$TARGET_DIR/REPO"
[ -f "$PKG_DIR/assets/logo.svg" ] && cp "$PKG_DIR/assets/logo.svg" "$TARGET_DIR/assets/logo.svg"
cp "$PKG_DIR/skills/gemini-usage-hud/SKILL.md" "$TARGET_DIR/skills/gemini-usage-hud/SKILL.md"
cp "$PKG_DIR/server/usage_engine.py" "$TARGET_DIR/server/usage_engine.py"
cp "$PKG_DIR/server/mcp_server.py" "$TARGET_DIR/server/mcp_server.py"
cp "$PKG_DIR/hud/HUDApp.swift" "$TARGET_DIR/hud/HUDApp.swift"
cp "$PKG_DIR/hud/build_hud.sh" "$TARGET_DIR/hud/build_hud.sh"
cp "$PKG_DIR/update.sh" "$TARGET_DIR/update.sh"
cp "$PKG_DIR/uninstall.sh" "$TARGET_DIR/uninstall.sh"

chmod +x "$TARGET_DIR/server/usage_engine.py" "$TARGET_DIR/server/mcp_server.py" "$TARGET_DIR/hud/build_hud.sh" "$TARGET_DIR/update.sh" "$TARGET_DIR/uninstall.sh"

# Write plugin-local mcp_config.json and merge cleanly into ~/.gemini/config/mcp_config.json
/usr/bin/python3 - "$TARGET_DIR" "$MCP_GLOBAL" <<'PY'
import json, pathlib, sys
target_dir = pathlib.Path(sys.argv[1])
mcp_global = pathlib.Path(sys.argv[2])
server_entry = {
    "command": "/usr/bin/python3",
    "args": [str(target_dir / "server" / "mcp_server.py")],
}
(target_dir / "mcp_config.json").write_text(
    json.dumps({"mcpServers": {"gemini-halo": server_entry}}, ensure_ascii=False, indent=2) + "\n",
    encoding="utf-8",
)
existing = {}
if mcp_global.exists():
    try:
        raw = mcp_global.read_text(encoding="utf-8").strip()
        if raw:
            parsed = json.loads(raw)
            if isinstance(parsed, dict):
                existing = parsed
    except Exception:
        existing = {}
servers = existing.get("mcpServers")
if not isinstance(servers, dict):
    servers = {}
servers.pop("gemini-powertools", None)
servers["gemini-halo"] = server_entry
existing["mcpServers"] = servers
mcp_global.write_text(json.dumps(existing, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY

GEMINI_HALO_REPO="$REPO_SLUG" "$TARGET_DIR/hud/build_hud.sh"
if [ -d "$LEGACY_DIR" ]; then
  rm -rf "$LEGACY_DIR"
fi

VER_INSTALLED="$(cat "$TARGET_DIR/VERSION" 2>/dev/null || echo "1.0.0")"
echo ""
echo "=== Gemini Halo v$VER_INSTALLED 安装/更新成功 ==="
echo "1. 已有个人设置、登录会话与历史对话归档均已完整保留。"
echo "2. 首次安装请 ⌘Q 重启一次官方 /Applications/Gemini.app 让本地 MCP 生效。"
echo "3. 点击官方窗口右上角贴边胶囊「✦ 待绑定」->「立即绑定」，将自动打开 Google Chrome（无 Chrome 则用默认浏览器）登录 /usage 并全自动完成绑定。"
echo "4. 后续随时运行 ~/.gemini/plugins/gemini-halo/update.sh 即可一键从 GitHub 拉取最新版。"
