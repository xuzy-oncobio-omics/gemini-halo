#!/usr/bin/env python3
"""
Gemini Halo - Native Local MCP Server for official /Applications/Gemini.app.
Strictly reports official Gemini.app usage/quota/cost (zero Antigravity mixing),
controls the attached Liquid Glass HUD, and checks GitHub Releases for updates.
"""
import json
import subprocess
import sys
import time
import urllib.request

from usage_engine import build_snapshot, load_hud_settings, save_hud_settings, PLUGIN_DIR

HUD_BIN = PLUGIN_DIR / "bin" / "GeminiPowertoolsHUD.app" / "Contents" / "MacOS" / "GeminiPowertoolsHUD"
TRIGGER_SYNC_FLAG = PLUGIN_DIR / "data" / "trigger-sync.flag"
TRIGGER_LOGIN_FLAG = PLUGIN_DIR / "data" / "trigger-login.flag"
VERSION_FILE = PLUGIN_DIR / "VERSION"
REPO_FILE = PLUGIN_DIR / "REPO"
DEFAULT_REPO = "xuzy-oncobio-omics/gemini-halo"


def local_version() -> str:
    try:
        return VERSION_FILE.read_text(encoding="utf-8").strip() or "1.0.0"
    except Exception:
        return "1.0.0"


def configured_repo() -> str:
    try:
        val = REPO_FILE.read_text(encoding="utf-8").strip()
        return val if "/" in val else DEFAULT_REPO
    except Exception:
        return DEFAULT_REPO


def check_github_update() -> dict:
    repo = configured_repo()
    cur = local_version()
    url = f"https://api.github.com/repos/{repo}/releases/latest"
    req = urllib.request.Request(url, headers={"User-Agent": "gemini-halo-mcp/1.0"})
    try:
        with urllib.request.urlopen(req, timeout=8) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        latest_tag = str(data.get("tag_name") or "").lstrip("v").strip()
        has_update = bool(latest_tag and latest_tag != cur)
        return {
            "repo": repo,
            "currentVersion": cur,
            "latestVersion": latest_tag or cur,
            "hasUpdate": has_update,
            "releaseUrl": data.get("html_url") or f"https://github.com/{repo}/releases",
            "updateCommand": f"curl -fsSL https://raw.githubusercontent.com/{repo}/main/update.sh | zsh",
        }
    except Exception as exc:
        return {
            "repo": repo,
            "currentVersion": cur,
            "hasUpdate": False,
            "error": str(exc),
            "updateCommand": f"curl -fsSL https://raw.githubusercontent.com/{repo}/main/update.sh | zsh",
        }


TOOLS = [
    {
        "name": "get_gemini_usage_and_quota",
        "description": "获取官方 Gemini.app 专属的 5小时与 7天周剩余额度百分比（来自 gemini.google.com/usage 同步）、今日及周期内 Gemini.app 对话轮次、Token 与等价 API 美元花费。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "range_key": {
                    "type": "string",
                    "enum": ["today", "24h", "weekly_quota", "7d", "30d", "all"],
                    "description": "统计时间范围，默认 weekly_quota",
                }
            },
        },
    },
    {
        "name": "sync_official_gemini_quota",
        "description": "触发后台静默刷新 gemini.google.com/usage 官方消费者端真实余额；若尚未绑定登录，可传入 open_login_window=true 弹出一次性 Google 授权小窗。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "open_login_window": {
                    "type": "boolean",
                    "description": "是否弹出一次性 Google 授权登录窗口以绑定 /usage 配额",
                }
            },
        },
    },
    {
        "name": "customize_gemini_hud",
        "description": "个性化调整贴合在官方 Gemini.app 窗口上的透明额度圆环与旋转流光边框（尺寸、位置、绿/黄/红预警阈值、6 套流光色板、代理模式与计费口径等），立即热生效。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "hudEnabled": {"type": "boolean"},
                "ringSize": {"type": "string", "enum": ["small", "medium", "large"]},
                "badgeDisplay": {"type": "string", "enum": ["ring_quota_cost", "ring_quota", "ring_only"]},
                "anchorPosition": {
                    "type": "string",
                    "enum": ["titlebar_right", "titlebar_center", "composer_right", "bottom_right"],
                },
                "warnPercent": {"type": "integer"},
                "dangerPercent": {"type": "integer"},
                "beamMode": {"type": "string", "enum": ["streaming", "always", "static_halo", "off"]},
                "beamPalette": {"type": "string", "enum": ["gemini", "aurora", "colorful", "neon", "silver", "quota"]},
                "beamRegion": {"type": "string", "enum": ["window", "composer"]},
                "pricingMode": {"type": "string", "enum": ["promo", "standard"]},
                "proxyMode": {"type": "string", "enum": ["system", "http_1082", "socks5_1082"]},
                "manual5hPercent": {"type": "number"},
                "manualWeeklyPercent": {"type": "number"},
            },
        },
    },
    {
        "name": "control_gemini_hud_daemon",
        "description": "查看、启动、重启或停止贴合在官方 Gemini.app 上的无感贴边 HUD 守护进程。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {"type": "string", "enum": ["status", "start", "restart", "stop"]}
            },
            "required": ["action"],
        },
    },
    {
        "name": "check_gemini_halo_update",
        "description": "检查 GitHub 仓库上 Gemini Halo 插件的最新版本并返回一键更新命令。",
        "inputSchema": {"type": "object", "properties": {}},
    },
]


def manage_daemon(action: str) -> dict:
    proc = subprocess.run(["pgrep", "-x", "GeminiPowertoolsHUD"], capture_output=True, text=True)
    pids = [p.strip() for p in proc.stdout.splitlines() if p.strip()]
    running = len(pids) > 0

    if action == "status":
        return {"running": running, "pids": pids, "version": local_version(), "hudBinary": str(HUD_BIN), "settings": load_hud_settings()}
    if action in ("stop", "restart") and running:
        subprocess.run(["pkill", "-x", "GeminiPowertoolsHUD"], check=False)
        time.sleep(0.3)
        running = False
    if action in ("start", "restart") and not running and HUD_BIN.exists():
        subprocess.Popen(
            ["open", "-g", str(PLUGIN_DIR / "bin" / "GeminiPowertoolsHUD.app")],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        time.sleep(0.5)
        proc2 = subprocess.run(["pgrep", "-x", "GeminiPowertoolsHUD"], capture_output=True, text=True)
        pids = [p.strip() for p in proc2.stdout.splitlines() if p.strip()]
        running = len(pids) > 0
    return {"action": action, "running": running, "pids": pids}


def handle_request(msg: dict):
    method = msg.get("method")
    req_id = msg.get("id")

    if method == "initialize":
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": "2024-11-05",
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "gemini-halo", "version": local_version()},
            },
        }
    if method == "notifications/initialized":
        return None
    if method == "ping":
        return {"jsonrpc": "2.0", "id": req_id, "result": {}}
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}}
    if method == "tools/call":
        params = msg.get("params") or {}
        name = params.get("name")
        args = params.get("arguments") or {}

        if name == "get_gemini_usage_and_quota":
            rk = args.get("range_key") or "weekly_quota"
            res = build_snapshot(range_key=rk)
        elif name == "sync_official_gemini_quota":
            (PLUGIN_DIR / "data").mkdir(parents=True, exist_ok=True)
            if args.get("open_login_window"):
                TRIGGER_LOGIN_FLAG.write_text(str(int(time.time())), encoding="utf-8")
                res = {"ok": True, "message": "已通知后台挂件弹出一次性 Google 授权窗口，登录完成跳转到 /usage 后会自动读取并关闭窗口。"}
            else:
                TRIGGER_SYNC_FLAG.write_text(str(int(time.time())), encoding="utf-8")
                res = {"ok": True, "message": "已触发后台静默刷新 gemini.google.com/usage 官方配额。"}
        elif name == "customize_gemini_hud":
            patch = dict(args)
            if "manual5hPercent" in patch or "manualWeeklyPercent" in patch:
                patch["manualUpdatedAtMs"] = int(time.time() * 1000)
            updated = save_hud_settings(patch)
            res = {"ok": True, "message": "贴边 HUD 个性化配置已保存并实时生效", "settings": updated}
        elif name == "control_gemini_hud_daemon":
            res = manage_daemon(args.get("action", "status"))
        elif name == "check_gemini_halo_update":
            res = check_github_update()
        else:
            return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Unknown tool: {name}"}}

        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {"content": [{"type": "text", "text": json.dumps(res, ensure_ascii=False, indent=2)}]},
        }

    if req_id is not None:
        return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}
    return None


def main():
    stdin = sys.stdin.buffer
    stdout = sys.stdout.buffer
    while True:
        line = stdin.readline()
        if not line:
            break
        stripped = line.strip()
        if not stripped:
            continue
        use_headers = False
        if stripped.lower().startswith(b"content-length:"):
            use_headers = True
            length = int(stripped.split(b":", 1)[1].strip())
            while True:
                h = stdin.readline()
                if not h or h in (b"\r\n", b"\n"):
                    break
            raw = stdin.read(length)
        else:
            raw = stripped
        try:
            msg = json.loads(raw.decode("utf-8"))
        except Exception:
            continue
        resp = handle_request(msg)
        if resp is not None:
            out = json.dumps(resp, ensure_ascii=False).encode("utf-8")
            if use_headers:
                stdout.write(f"Content-Length: {len(out)}\r\n\r\n".encode("ascii") + out)
            else:
                stdout.write(out + b"\n")
            stdout.flush()


if __name__ == "__main__":
    main()
