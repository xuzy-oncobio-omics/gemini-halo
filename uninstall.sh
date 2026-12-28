#!/bin/zsh
set -euo pipefail

KEEP_DATA=0
if [ "${1:-}" = "--keep-data" ] || [ "${1:-}" = "--keep-settings" ]; then
  KEEP_DATA=1
fi

UID_NUM="$(id -u)"
TARGET_DIR="$HOME/.gemini/plugins/gemini-powertools"
MCP_GLOBAL="$HOME/.gemini/config/mcp_config.json"

echo "=== 卸载 Gemini Halo ==="
launchctl bootout "gui/$UID_NUM/com.gemini-halo.hud" 2>/dev/null || true
pkill -x GeminiPowertoolsHUD 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/com.gemini-halo.hud.plist"

if [ "$KEEP_DATA" -eq 1 ] && [ -d "$TARGET_DIR/data" ]; then
  BACKUP_DATA="$(mktemp -d /tmp/gemini-halo-data.XXXXXX)"
  cp -R "$TARGET_DIR/data" "$BACKUP_DATA/data"
  rm -rf "$TARGET_DIR"
  mkdir -p "$TARGET_DIR"
  mv "$BACKUP_DATA/data" "$TARGET_DIR/data"
  rm -rf "$BACKUP_DATA"
  echo "已保留个人设置与历史归档目录: $TARGET_DIR/data"
else
  rm -rf "$TARGET_DIR"
fi

if [ -f "$MCP_GLOBAL" ]; then
  /usr/bin/python3 - "$MCP_GLOBAL" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
try:
    data = json.loads(p.read_text(encoding="utf-8"))
    if isinstance(data, dict) and isinstance(data.get("mcpServers"), dict):
        data["mcpServers"].pop("gemini-powertools", None)
        p.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
except Exception:
    pass
PY
fi

echo "Gemini Halo 已干净卸载（未改动官方 Gemini.app 或其他插件）。"
