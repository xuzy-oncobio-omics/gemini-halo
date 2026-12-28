#!/bin/zsh
set -euo pipefail

# Gemini Halo one-command updater (pulls latest release or main branch directly from GitHub)
TARGET_DIR="$HOME/.gemini/plugins/gemini-powertools"
REPO_SLUG="${GEMINI_HALO_REPO:-$(cat "$TARGET_DIR/REPO" 2>/dev/null || echo "xuzy-oncobio-omics/gemini-halo")}"
REF="${GEMINI_HALO_REF:-main}"
CUR_VER="$(cat "$TARGET_DIR/VERSION" 2>/dev/null || echo "未安装")"

echo "=== Gemini Halo 更新检查 ($REPO_SLUG) ==="
echo "当前本地版本: $CUR_VER"

REMOTE_VER="$(curl -fsSL "https://raw.githubusercontent.com/$REPO_SLUG/$REF/VERSION" 2>/dev/null | tr -d '[:space:]' || true)"
if [ -n "$REMOTE_VER" ]; then
  echo "远程最新版本: $REMOTE_VER ($REF)"
  if [ "$CUR_VER" = "$REMOTE_VER" ] && [ "${1:-}" != "--force" ]; then
    echo "当前已是最新版本（如需强制重装可追加 --force 参数）。"
    exit 0
  fi
fi

echo "正在从 GitHub 下载并覆盖更新（保留个人配置、历史归档与 Google 绑定会话）..."
GEMINI_HALO_REPO="$REPO_SLUG" GEMINI_HALO_REF="$REF" zsh -c "$(curl -fsSL "https://raw.githubusercontent.com/$REPO_SLUG/$REF/install.sh")"
