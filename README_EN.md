<div align="center">
  <img src="assets/logo.svg" width="84" height="84" alt="Gemini Halo Logo" />
  <h1>Gemini Halo</h1>
  <p><strong>Native Quota Ring, 6-Palette Rotating Border-Beam HUD, Spend Telemetry & Local MCP Plugin for Official Gemini.app on macOS</strong></p>
  <p>v1.0.0 | MIT License | macOS 15+ (Apple Silicon) | Native Swift + Python Zero-Dependency Build</p>
  <p>
    <a href="README.md">简体中文</a> | <strong>English</strong>
  </p>
  <p>
    <a href="#key-features">Features</a> |
    <a href="#installation">Installation</a> |
    <a href="#updating">Updating</a> |
    <a href="#first-time-setup">First-Time Setup</a> |
    <a href="#customization--mcp-tools">Customization & MCP</a> |
    <a href="#uninstalling">Uninstall</a>
  </p>
</div>

---

> **Design Philosophy**: Not a standalone web wrapper app, zero Dock icon, zero code-signature tampering of `/Applications/Gemini.app`, zero Antigravity quota mixing, and zero Accessibility or Screen Recording permission prompts. Stay inside the official native `Gemini.app` while enjoying a live 5-hour & 7-day quota ring, reactive border-beam glow, and equivalent API cost tracking.

## Key Features

- **Real Official `Gemini.app` 5-Hour & Weekly Quota Sync**: Sign in once via a compact one-time Google authorization window; once redirected to `https://gemini.google.com/usage` and synced, the window closes automatically. Thereafter, an invisible background syncer refreshes your true remaining percentages and exact reset countdowns every **10 minutes** and **3 seconds after each completed turn** (supports English, Simplified/Traditional Chinese, and Japanese locales).
- **Pure `Gemini.app` Usage Archiving & Equivalent API Spend**: Read-only parsing of official `Gemini.app` streaming diagnostic logs (`RobinProcessQueryStreamer`) with persistent 365-day local archiving, distinguishing `Gemini Pro`, `Gemini Canvas / Code`, and `Deep Research` turns with token counts, decode speed (`tok/s`), and dual-tier (`Promo` / `Standard`) equivalent USD spend.
- **Borderless Native Window HUD & 6-Palette Rotating Border Beam**: Tracks official `Gemini.app` main windows and `Option + Space` MiniChat windows via permission-free `CGWindowListCopyWindowInfo`:
  - **Customizable Quota Pill**: Choose `Small` / `Medium` / `Large` ring sizes, `Ring + Quota + Spend` / `Ring + Quota` / `Ring Only` modes, 4 window anchors (`Titlebar Right`, `Titlebar Center`, `Composer Right`, `Bottom Right`), plus pixel-level `X / Y` offsets.
  - **Custom Threshold Colors**: Adjustable Amber warning and Coral Red alert percentage thresholds.
  - **6 Border-Beam Palettes**: `Gemini`, `Aurora`, `Colorful`, `Neon`, `Silver`, and `Quota-Reactive`. Choose `Auto on Streaming` (0% GPU while idle, spins smoothly the instant `Gemini.app` streams a reply), `Always On`, `Static Halo`, or `Off`, mapped either to the full window edge or the bottom composer strip.
- **Built-In Local MCP Server for Official `Gemini.app`**: Registered in `~/.gemini/plugins/gemini-halo` and merged cleanly into `~/.gemini/config/mcp_config.json`, allowing you to ask `Gemini.app` directly about your quota/spend or restyle the HUD using natural language.

---

## Architecture

```mermaid
flowchart LR
    subgraph Data["100% Official Gemini.app Data Sources"]
        Usage["https://gemini.google.com/usage\nSilent offscreen sync for real 5h & weekly quotas"]
        Logs["Gemini.app Diagnostic Logs\nRead-only turn, Canvas & live streaming state"]
    end

    subgraph Plugin["~/.gemini/plugins/gemini-halo"]
        Engine["usage_engine.py\nPersistent archive & dual-rate USD estimator"]
        MCP["mcp_server.py\nLocal MCP server & GitHub update checker"]
        HUD["GeminiHaloHUD (LSUIElement)\nPermission-free window tracker & 6-palette beam"]
    end

    subgraph App["Official /Applications/Gemini.app"]
        Ring["Attached Titlebar Quota Ring & Liquid Glass Popover"]
        Beam["Reactive Rotating Border Beam while Generating"]
        Chat["In-Chat Quota Queries & Natural-Language HUD Controls"]
    end

    Usage & Logs --> Engine
    Engine --> MCP --> Chat
    Engine --> HUD --> Ring & Beam
```

---

## Installation

> **Requirements**: Apple Silicon Mac (M1/M2/M3/M4), macOS 15.0+, and official `/Applications/Gemini.app`. No Node.js, Rust, or Homebrew required (compiles natively in ~4 seconds with macOS Command Line Tools, or falls back automatically to the prebuilt `arm64` Release binary).

### Option 1: One-Line Install Directly from GitHub (Recommended)

```zsh
curl -fsSL https://raw.githubusercontent.com/xuzy-oncobio-omics/gemini-halo/main/install.sh | zsh
```

*Install a specific release tag (e.g. `v1.0.0`):*

```zsh
GEMINI_HALO_REF=v1.0.0 curl -fsSL https://raw.githubusercontent.com/xuzy-oncobio-omics/gemini-halo/v1.0.0/install.sh | GEMINI_HALO_REF=v1.0.0 zsh
```

### Option 2: Ask Your AI Agent to Install

Send this prompt directly to **Antigravity, Gemini, Codex, or Claude Code**:

> Please install Gemini Halo from GitHub repository `xuzy-oncobio-omics/gemini-halo`. Read `docs/INSTALL_AGENT.md` and `README_EN.md` first, run `install.sh` while preserving my existing MCP servers and personal data, verify the running `GeminiHaloHUD` daemon and MCP health, and remind me when to restart official `Gemini.app`.

### Option 3: Clone Locally

```zsh
git clone https://github.com/xuzy-oncobio-omics/gemini-halo.git
cd gemini-halo
./install.sh
```

---

## Updating

Updates **preserve all HUD preferences, archived turn history, and your Google `/usage` session**:

- **Local one-command updater**:
  ```zsh
  ~/.gemini/plugins/gemini-halo/update.sh
  ```
  *(Pass `--force` to reinstall the same version.)*
- **Direct remote update via GitHub repository**:
  ```zsh
  curl -fsSL https://raw.githubusercontent.com/xuzy-oncobio-omics/gemini-halo/main/update.sh | zsh
  ```
- **In-chat check**: Ask `Gemini.app` *"Check if Gemini Halo has a new update"* (`check_gemini_halo_update`).

---

## First-Time Setup

1. Quit and reopen official `/Applications/Gemini.app` (`⌘Q`) so it loads the local MCP registration.
2. Focus `Gemini.app` and click the attached **`✦`** pill in the top-right titlebar (or the macOS menu bar icon).
3. Click **Bind Official `/usage`** (`立即绑定`): Gemini Halo automatically launches **Google Chrome** (or falls back to your **system default browser** if Chrome is not installed) to `https://gemini.google.com/usage`. Once signed in, it reads your real 5-hour & weekly quota automatically over local CDP and closes the Chrome binding window with zero manual copying.
4. If you use a local proxy, switch the sync proxy mode inside the third tab (`System / TUN`, `SOCKS5 127.0.0.1:1082`, or `HTTP 127.0.0.1:1082`).

---

## Customization & MCP Tools

Click the attached quota ring to open the 3-tab Liquid Glass popover, or call these MCP tools directly in `Gemini.app`:

| Tool | Description |
| :--- | :--- |
| `get_gemini_usage_and_quota` | Returns official `Gemini.app` 5h/weekly quotas, reset times, tokens, speed (`tok/s`), and equivalent API USD cost |
| `sync_official_gemini_quota` | Triggers `/usage` quota refresh or launches Google Chrome (or default browser) for automatic binding |
| `customize_gemini_hud` | Live-updates ring size, badge display, anchor position, warning thresholds, and 6 border-beam palettes |
| `control_gemini_hud_daemon` | Checks status, starts, restarts, or stops the background HUD daemon |
| `check_gemini_halo_update` | Checks latest GitHub Release tag and returns the update command |

---

## Uninstalling

```zsh
# Full clean uninstall (leaves Gemini.app and other MCP servers untouched)
~/.gemini/plugins/gemini-halo/uninstall.sh

# Keep personal settings and archived history
~/.gemini/plugins/gemini-halo/uninstall.sh --keep-data
```

---

## Privacy & Security

- **100% Local-First**: All settings, archived turn metadata, and quota snapshots stay under `~/.gemini/plugins/gemini-halo/data/`. Nothing is transmitted to third-party servers.
- **Zero App Tampering & Zero Invasive Permissions**: Never modifies `/Applications/Gemini.app` binaries or signatures; never requests Accessibility or Screen Recording permissions.
- **No Plaintext Credentials**: Google login cookies stay isolated inside Apple's native `WKWebsiteDataStore`.
