# AI Agent Install & Update Guide (`xuzy-oncobio-omics/gemini-halo`)

This runbook is designed for automated installation or upgrades by coding agents (Antigravity, Gemini, Codex, Claude Code).

## Prerequisites

- macOS 15.0+ on Apple Silicon (`arm64`)
- Official `/Applications/Gemini.app` installed
- Never modify or re-sign `/Applications/Gemini.app`
- Preserve all other entries in `~/.gemini/config/mcp_config.json` and any existing user data under `~/.gemini/plugins/gemini-powertools/data/`

## Install or Update Procedure

1. Run the unified installer directly from GitHub (or locally if cloned):

   ```zsh
   curl -fsSL https://raw.githubusercontent.com/xuzy-oncobio-omics/gemini-halo/main/install.sh | zsh
   ```

   If the user already has Gemini Halo installed and only wants an update:

   ```zsh
   ~/.gemini/plugins/gemini-powertools/update.sh
   ```

2. Verify the installation without launching any extra visible chat windows:

   ```zsh
   pgrep -fl GeminiPowertoolsHUD
   cat ~/.gemini/plugins/gemini-powertools/VERSION
   printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}\n' | /usr/bin/python3 ~/.gemini/plugins/gemini-powertools/server/mcp_server.py
   ```

3. Report back to the user:
   - Installed version (`VERSION`) and running daemon PID.
   - Remind them to restart official `/Applications/Gemini.app` (`⌘Q`) once if this is a fresh install so `McpServerRegistry` picks up `gemini-powertools`.
   - Remind them to click the attached **`✦`** pill on `Gemini.app` -> **Bind Official `/usage`** (`立即绑定`) once if they have not yet bound their Google account.
