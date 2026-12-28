#!/usr/bin/env python3
"""
Pure Official Gemini.app Usage & Quota Engine (Zero Antigravity data mixing).
Data sources:
1. ~/.gemini/plugins/gemini-powertools/data/gemini-app-quota.json
   (Written by HUDApp's silent https://gemini.google.com/usage syncer for real consumer 5h & weekly quotas)
2. ~/Library/Caches/com.google.GeminiMacOS/Logs/diagnostic*.log
   (Official Gemini.app native RobinProcessQueryStreamer turns + Canvas/DeepResearch detection, archived persistently)
3. ~/.gemini/plugins/gemini-powertools/data/hud-settings.json
   (User HUD customization & proxy/calibration preferences)
"""
import datetime
import json
import re
import time
from pathlib import Path

HOME = Path.home()
PLUGIN_DIR = HOME / ".gemini" / "plugins" / "gemini-powertools"
DATA_DIR = PLUGIN_DIR / "data"
SETTINGS_PATH = DATA_DIR / "hud-settings.json"
OFFICIAL_QUOTA_PATH = DATA_DIR / "gemini-app-quota.json"
TURNS_ARCHIVE_PATH = DATA_DIR / "gemini-app-turns-archive.json"
GEMINI_LOGS_DIR = HOME / "Library" / "Caches" / "com.google.GeminiMacOS" / "Logs"

FIVE_HOURS_MS = 5 * 3600 * 1000
SEVEN_DAYS_MS = 7 * 86400 * 1000
ARCHIVE_RETENTION_MS = 365 * 86400 * 1000

DEFAULT_RATES = {
    "gemini-pro": {
        "name": "Gemini Pro (Gemini.app)",
        "standard": (2.5, 0.31, 15.0),
        "promo": (1.25, 0.15, 10.0),
    },
    "gemini-canvas": {
        "name": "Gemini Canvas / Code",
        "standard": (2.5, 0.31, 15.0),
        "promo": (1.25, 0.15, 10.0),
    },
    "gemini-deep-research": {
        "name": "Gemini Deep Research",
        "standard": (4.0, 0.20, 20.0),
        "promo": (2.5, 0.15, 15.0),
    },
    "gemini-flash": {
        "name": "Gemini Flash",
        "standard": (0.30, 0.03, 2.50),
        "promo": (0.15, 0.018, 0.60),
    },
}

DEFAULT_HUD_SETTINGS = {
    "hudEnabled": True,
    "ringSize": "medium",               # small | medium | large
    "badgeDisplay": "ring_quota_cost",  # ring_quota_cost | ring_quota | ring_only
    "anchorPosition": "titlebar_right", # titlebar_right | titlebar_center | composer_right | bottom_right
    "offsetX": -16,
    "offsetY": 8,
    "quotaWindow": "auto",              # auto (lower of 5h/weekly) | 5h | weekly
    "warnPercent": 25,
    "dangerPercent": 8,
    "beamMode": "streaming",            # streaming | always | static_halo | off
    "beamPalette": "gemini",            # gemini | aurora | colorful | neon | silver | quota
    "beamRegion": "window",             # window | composer
    "beamLineWidth": 2.4,
    "windowCornerRadius": 16.0,
    "glassAppearance": "system",        # system | light | dark
    "pricingMode": "promo",             # promo | standard
    "proxyMode": "system",              # system | http_1082 | socks5_1082
    "syncIntervalMinutes": 10,
    "local5hTurnCap": 50,               # Fallback local cap ONLY before user binds /usage
    "localWeeklyTurnCap": 350,
    "showMenuBarIcon": True,
    "manual5hPercent": None,
    "manualWeeklyPercent": None,
    "manualUpdatedAtMs": None,
}


def load_hud_settings() -> dict:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    merged = dict(DEFAULT_HUD_SETTINGS)
    if SETTINGS_PATH.exists():
        try:
            raw = json.loads(SETTINGS_PATH.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                for k in DEFAULT_HUD_SETTINGS:
                    if k in raw:
                        merged[k] = raw[k]
        except Exception:
            pass
    else:
        tmp = SETTINGS_PATH.with_suffix(".tmp")
        tmp.write_text(json.dumps(merged, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        tmp.replace(SETTINGS_PATH)
    return merged


def save_hud_settings(patch: dict) -> dict:
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    cur = load_hud_settings()
    for k, v in patch.items():
        if k in DEFAULT_HUD_SETTINGS:
            cur[k] = v
    tmp = SETTINGS_PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps(cur, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    tmp.replace(SETTINGS_PATH)
    return cur


def estimate_cost(model_key: str, in_tok: int, cache_tok: int, out_tok: int, pricing_mode: str) -> float:
    entry = DEFAULT_RATES.get(model_key, DEFAULT_RATES["gemini-pro"])
    inp, cache, out = entry["promo"] if pricing_mode == "promo" else entry["standard"]
    return round((in_tok * inp + cache_tok * cache + out_tok * out) / 1_000_000.0, 6)


_LOG_TS_RE = re.compile(r"^(\d{8})-(\d{6})\.(\d{3})")
_STREAM_ELAPSED_RE = re.compile(r"\[Stream\]\s*\[([\d.]+)s\]\s*RECV#(\d+):\s*([^\[]+?)(?:\s*\[raw=(\d+)B\])?$")


def _parse_log_ts_ms(line: str):
    m = _LOG_TS_RE.match(line)
    if not m:
        return None
    ymd, hms, ms = m.group(1), m.group(2), int(m.group(3))
    try:
        dt = datetime.datetime.strptime(ymd + hms, "%Y%m%d%H%M%S")
        return int(dt.timestamp() * 1000) + ms
    except Exception:
        return None


def _finalize_log_turn(t: dict, pricing_mode: str) -> dict:
    dur = max(450, t["durationMs"] or (t["lastMs"] - t["startMs"]))
    ttft = t["ttftMs"] or min(500, dur // 3)
    est_out = max(32, min(16000, int(t["chunks"] * 14 + t["rawBytes"] * 0.18)))
    est_in = max(160, int(est_out * 1.4))
    stream_ms = max(200, dur - ttft)
    tps = round(est_out * 1000.0 / stream_ms, 1)

    model_key = t.get("modelKey") or "gemini-pro"
    model_name = DEFAULT_RATES.get(model_key, DEFAULT_RATES["gemini-pro"])["name"]
    cost = estimate_cost(model_key, est_in, 0, est_out, pricing_mode)
    return {
        "id": f"gapp-{t['startMs']}",
        "source": "gemini_app",
        "timestampMs": t["startMs"],
        "modelKey": model_key,
        "model": model_name,
        "inputTokens": est_in,
        "cacheReadTokens": 0,
        "outputTokens": est_out,
        "thinkingTokens": 0,
        "ttftMs": ttft,
        "durationMs": dur,
        "tps": tps,
        "costUsd": cost,
        "status": "success",
    }


def parse_and_archive_gemini_app_turns(pricing_mode: str = "promo"):
    """
    Parses ALL diagnostic*.log files of official /Applications/Gemini.app and merges them into
    a persistent local archive (gemini-app-turns-archive.json) so history survives log rotation.
    """
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    now_ms = int(time.time() * 1000)

    archived_by_id = {}
    if TURNS_ARCHIVE_PATH.exists():
        try:
            prev = json.loads(TURNS_ARCHIVE_PATH.read_text(encoding="utf-8"))
            if isinstance(prev, list):
                for item in prev:
                    if isinstance(item, dict) and item.get("id") and item.get("timestampMs"):
                        if now_ms - int(item["timestampMs"]) <= ARCHIVE_RETENTION_MS:
                            # Recompute cost according to current pricing_mode
                            mk = item.get("modelKey") or "gemini-pro"
                            item["costUsd"] = estimate_cost(
                                mk,
                                int(item.get("inputTokens") or 0),
                                int(item.get("cacheReadTokens") or 0),
                                int(item.get("outputTokens") or 0),
                                pricing_mode,
                            )
                            archived_by_id[item["id"]] = item
        except Exception:
            pass

    is_streaming = False
    last_activity_ms = 0

    if GEMINI_LOGS_DIR.exists():
        log_files = sorted(GEMINI_LOGS_DIR.glob("diagnostic*.log"), key=lambda p: p.stat().st_mtime)
        for idx, lf in enumerate(log_files):
            is_latest = idx == len(log_files) - 1
            cur_turn = None
            try:
                with lf.open("r", encoding="utf-8", errors="ignore") as fh:
                    for line in fh:
                        if "ChatMessageSender.swift sendChatMessage" in line or ("openTurn(" in line and "finishSending" in line):
                            ts = _parse_log_ts_ms(line)
                            if ts:
                                if cur_turn and cur_turn["chunks"] > 1:
                                    fin = _finalize_log_turn(cur_turn, pricing_mode)
                                    archived_by_id[fin["id"]] = fin
                                cur_turn = {
                                    "startMs": ts,
                                    "lastMs": ts,
                                    "ttftMs": 0,
                                    "durationMs": 0,
                                    "chunks": 0,
                                    "rawBytes": 0,
                                    "modelKey": "gemini-pro",
                                    "completed": False,
                                }
                                if is_latest:
                                    last_activity_ms = max(last_activity_ms, ts)

                        elif cur_turn is not None:
                            if "ImmersiveArtifact" in line or "[FileGen2]" in line:
                                cur_turn["modelKey"] = "gemini-canvas"
                            elif "DeepResearch" in line:
                                cur_turn["modelKey"] = "gemini-deep-research"

                            if "RobinProcessQueryStreamer.swift" in line:
                                ts = _parse_log_ts_ms(line) or cur_turn["lastMs"]
                                cur_turn["lastMs"] = ts
                                if is_latest:
                                    last_activity_ms = max(last_activity_ms, ts)

                                sm = _STREAM_ELAPSED_RE.search(line)
                                if sm:
                                    elapsed_ms = int(float(sm.group(1)) * 1000)
                                    recv_no = int(sm.group(2))
                                    desc = sm.group(3)
                                    raw_b = int(sm.group(4)) if sm.group(4) else 0
                                    cur_turn["durationMs"] = max(cur_turn["durationMs"], elapsed_ms)
                                    cur_turn["chunks"] = max(cur_turn["chunks"], recv_no)
                                    if "ClientGenerateResponseStream" in desc:
                                        cur_turn["rawBytes"] += min(raw_b, 2400)
                                    if recv_no >= 2 and cur_turn["ttftMs"] == 0:
                                        cur_turn["ttftMs"] = elapsed_ms
                                    if "isMessageTreeCompleted=true" in desc or "endOfData" in desc:
                                        cur_turn["completed"] = True
                                        fin = _finalize_log_turn(cur_turn, pricing_mode)
                                        archived_by_id[fin["id"]] = fin
                                        cur_turn = None
                                elif "cancelActiveStream" in line:
                                    cur_turn["completed"] = True
                                    if cur_turn["chunks"] > 1:
                                        fin = _finalize_log_turn(cur_turn, pricing_mode)
                                        archived_by_id[fin["id"]] = fin
                                    cur_turn = None

                        if is_latest and "isStreaming=true" in line:
                            ts = _parse_log_ts_ms(line)
                            if ts:
                                last_activity_ms = max(last_activity_ms, ts)
                                if cur_turn is not None:
                                    cur_turn["lastMs"] = ts

                if is_latest and cur_turn is not None and not cur_turn["completed"]:
                    if now_ms - cur_turn["lastMs"] <= 75_000:
                        is_streaming = True
                    elif cur_turn["chunks"] > 1:
                        fin = _finalize_log_turn(cur_turn, pricing_mode)
                        archived_by_id[fin["id"]] = fin
            except Exception:
                continue

    turns_sorted = sorted(archived_by_id.values(), key=lambda x: x["timestampMs"], reverse=True)
    try:
        tmp = TURNS_ARCHIVE_PATH.with_suffix(".tmp")
        tmp.write_text(json.dumps(turns_sorted[:5000], ensure_ascii=False), encoding="utf-8")
        tmp.replace(TURNS_ARCHIVE_PATH)
    except Exception:
        pass

    return turns_sorted, is_streaming, last_activity_ms


def load_official_usage_quota() -> dict:
    if not OFFICIAL_QUOTA_PATH.exists():
        return {"signedIn": False, "authExpired": False}
    try:
        data = json.loads(OFFICIAL_QUOTA_PATH.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            return data
    except Exception:
        pass
    return {"signedIn": False, "authExpired": False}


def resolve_gemini_app_quotas(settings: dict, gapp_turns: list) -> dict:
    """
    Strictly resolves quota ONLY for official Gemini.app:
    Priority 1: Manual user slider calibration (if active within window)
    Priority 2: Official https://gemini.google.com/usage silent sync snapshot
    Priority 3: Pure Gemini.app turn-based rolling estimate (until user binds /usage)
    """
    now_ms = int(time.time() * 1000)
    official = load_official_usage_quota()
    signed_in = bool(official.get("signedIn", False))
    auth_expired = bool(official.get("authExpired", False))
    synced_at_ms = official.get("syncedAtMs")
    account_email = official.get("accountEmail") or ""

    # Compute local Gemini.app turn fallback first
    turns_5h = [t for t in gapp_turns if t["timestampMs"] >= now_ms - FIVE_HOURS_MS]
    turns_wk = [t for t in gapp_turns if t["timestampMs"] >= now_ms - SEVEN_DAYS_MS]
    cap_5h = max(5, int(settings.get("local5hTurnCap") or 50))
    cap_wk = max(20, int(settings.get("localWeeklyTurnCap") or 350))

    local_f5 = max(0.0, min(1.0, 1.0 - len(turns_5h) / float(cap_5h)))
    local_fw = max(0.0, min(1.0, 1.0 - len(turns_wk) / float(cap_wk)))
    oldest_5h = min((t["timestampMs"] for t in turns_5h), default=None)
    oldest_wk = min((t["timestampMs"] for t in turns_wk), default=None)

    b5 = {
        "fraction": round(local_f5, 4),
        "resetTimeMs": (oldest_5h + FIVE_HOURS_MS) if oldest_5h else None,
        "source": "gemini_app_local",
        "detail": f"未绑定 /usage，暂按近5h {len(turns_5h)}/{cap_5h} 轮估算",
    }
    bw = {
        "fraction": round(local_fw, 4),
        "resetTimeMs": (oldest_wk + SEVEN_DAYS_MS) if oldest_wk else None,
        "source": "gemini_app_local",
        "detail": f"未绑定 /usage，暂按近7天 {len(turns_wk)}/{cap_wk} 轮估算",
    }

    # Override with real official https://gemini.google.com/usage data if synced!
    if signed_in and not auth_expired:
        off_f5 = official.get("fiveHourFraction")
        off_r5 = official.get("fiveHourResetMs")
        off_t5 = official.get("fiveHourText") or ""
        if isinstance(off_f5, (int, float)):
            if isinstance(off_r5, (int, float)) and now_ms >= int(off_r5):
                # Official reset timestamp has already passed -> recovered to 100%!
                b5 = {"fraction": 1.0, "resetTimeMs": None, "source": "official_usage", "detail": "官方 /usage 已重置满额"}
            else:
                b5 = {
                    "fraction": round(max(0.0, min(1.0, float(off_f5))), 4),
                    "resetTimeMs": int(off_r5) if isinstance(off_r5, (int, float)) else None,
                    "source": "official_usage",
                    "detail": off_t5 or "官方 /usage 实时同步",
                }

        off_fw = official.get("weeklyFraction")
        off_rw = official.get("weeklyResetMs")
        off_tw = official.get("weeklyText") or ""
        if isinstance(off_fw, (int, float)):
            if isinstance(off_rw, (int, float)) and now_ms >= int(off_rw):
                bw = {"fraction": 1.0, "resetTimeMs": None, "source": "official_usage", "detail": "官方 /usage 已重置满额"}
            else:
                bw = {
                    "fraction": round(max(0.0, min(1.0, float(off_fw))), 4),
                    "resetTimeMs": int(off_rw) if isinstance(off_rw, (int, float)) else None,
                    "source": "official_usage",
                    "detail": off_tw or "官方 /usage 实时同步",
                }

    # Priority 1: Manual override if user explicitly set calibration sliders
    m_ts = settings.get("manualUpdatedAtMs")
    m5 = settings.get("manual5hPercent")
    mw = settings.get("manualWeeklyPercent")
    if isinstance(m5, (int, float)) and isinstance(m_ts, (int, float)) and (now_ms - int(m_ts)) < FIVE_HOURS_MS:
        b5 = {
            "fraction": round(max(0.0, min(1.0, float(m5) / 100.0)), 4),
            "resetTimeMs": int(m_ts) + FIVE_HOURS_MS,
            "source": "manual",
            "detail": "手动校准值",
        }
    if isinstance(mw, (int, float)) and isinstance(m_ts, (int, float)) and (now_ms - int(m_ts)) < SEVEN_DAYS_MS:
        bw = {
            "fraction": round(max(0.0, min(1.0, float(mw) / 100.0)), 4),
            "resetTimeMs": int(m_ts) + SEVEN_DAYS_MS,
            "source": "manual",
            "detail": "手动校准值",
        }

    qwin = settings.get("quotaWindow", "auto")
    if qwin == "5h":
        primary = b5["fraction"]
    elif qwin == "weekly":
        primary = bw["fraction"]
    else:
        primary = min(b5["fraction"], bw["fraction"])

    return {
        "signedIn": signed_in,
        "authExpired": auth_expired,
        "accountEmail": account_email,
        "syncedAtMs": synced_at_ms,
        "fiveHour": b5,
        "weekly": bw,
        "primaryFraction": round(primary, 4),
    }


def build_snapshot(range_key: str = "weekly_quota") -> dict:
    settings = load_hud_settings()
    pricing_mode = settings.get("pricingMode", "promo")

    gapp_turns, is_streaming, last_stream_ms = parse_and_archive_gemini_app_turns(pricing_mode=pricing_mode)
    quotas = resolve_gemini_app_quotas(settings, gapp_turns)

    now_ms = int(time.time() * 1000)
    today_start = int(datetime.datetime.now().replace(hour=0, minute=0, second=0, microsecond=0).timestamp() * 1000)

    if range_key == "today":
        cutoff = today_start
    elif range_key == "24h":
        cutoff = now_ms - 86400 * 1000
    elif range_key == "30d":
        cutoff = now_ms - 30 * 86400 * 1000
    elif range_key == "all":
        cutoff = 0
    elif range_key == "weekly_quota":
        wk_rst = quotas["weekly"].get("resetTimeMs")
        cutoff = (wk_rst - SEVEN_DAYS_MS) if (wk_rst and wk_rst > now_ms) else (now_ms - SEVEN_DAYS_MS)
    else:
        cutoff = now_ms - SEVEN_DAYS_MS

    today_reqs = [r for r in gapp_turns if r["timestampMs"] >= today_start]
    range_reqs = [r for r in gapp_turns if r["timestampMs"] >= cutoff]

    def agg(items):
        in_t = sum(x["inputTokens"] for x in items)
        ca_t = sum(x["cacheReadTokens"] for x in items)
        ou_t = sum(x["outputTokens"] for x in items)
        cost = round(sum(x["costUsd"] for x in items), 4)
        tps_vals = [x["tps"] for x in items if x.get("tps", 0) > 0]
        return {
            "requests": len(items),
            "inputTokens": in_t,
            "cacheReadTokens": ca_t,
            "outputTokens": ou_t,
            "totalTokens": in_t + ca_t + ou_t,
            "costUsd": cost,
            "avgTps": round(sum(tps_vals) / len(tps_vals), 1) if tps_vals else 0.0,
        }

    models_map = {}
    for r in range_reqs:
        m = r["model"]
        bucket = models_map.setdefault(m, {"model": m, "requests": 0, "tokens": 0, "costUsd": 0.0, "tpsList": []})
        bucket["requests"] += 1
        bucket["tokens"] += r["inputTokens"] + r["cacheReadTokens"] + r["outputTokens"]
        bucket["costUsd"] += r["costUsd"]
        if r.get("tps", 0) > 0:
            bucket["tpsList"].append(r["tps"])

    models_list = sorted(
        [
            {
                "model": v["model"],
                "requests": v["requests"],
                "tokens": v["tokens"],
                "costUsd": round(v["costUsd"], 4),
                "avgTps": round(sum(v["tpsList"]) / len(v["tpsList"]), 1) if v["tpsList"] else 0.0,
            }
            for v in models_map.values()
        ],
        key=lambda x: x["tokens"],
        reverse=True,
    )

    return {
        "nowMs": now_ms,
        "isGeminiAppStreaming": is_streaming,
        "lastStreamActivityMs": last_stream_ms,
        "geminiAppTurnCount": len(gapp_turns),
        "quotas": quotas,
        "today": agg(today_reqs),
        "rangeKey": range_key,
        "rangeSummary": agg(range_reqs),
        "models": models_list[:8],
        "recentRequests": range_reqs[:20],
        "settings": settings,
    }


if __name__ == "__main__":
    import sys
    rk = sys.argv[1] if len(sys.argv) > 1 else "weekly_quota"
    print(json.dumps(build_snapshot(range_key=rk), ensure_ascii=False))
