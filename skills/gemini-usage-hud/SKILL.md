---
name: gemini-usage-hud
description: Query official Gemini.app 5-hour and 7-day remaining quotas, token consumption, generation speed and equivalent API cost, customize the attached Liquid Glass ring and 6-palette rotating border-beam HUD, or check GitHub updates for Gemini Halo.
---

# Gemini Halo (Official Gemini.app Quota, Spend & Native HUD)

当用户询问官方 `Gemini.app` 的账号剩余额度、Token 消耗、模型调用分布、参考美元花费，希望调整窗口贴边圆环与流光边框，或检查插件更新时，调用 `gemini-powertools` MCP 工具：

1. **查询实时额度与花费**：调用 `get_gemini_usage_and_quota`（可选 `range_key`: `today` / `24h` / `weekly_quota` / `7d` / `30d` / `all`）。
2. **刷新或绑定官方 `/usage` 真实余额**：调用 `sync_official_gemini_quota`（后台刷新传 `open_login_window: false`，首次绑定传 `open_login_window: true`）。
3. **对话内直接个性化调整官方窗口贴边 HUD**：调用 `customize_gemini_hud` 实时修改圆环尺寸（`small` / `medium` / `large`）、吸附位置（`titlebar_right` / `titlebar_center` / `composer_right` / `bottom_right`）、绿/黄/红预警阈值（`warnPercent` / `dangerPercent`）、6 套流光色板（`gemini` / `aurora` / `colorful` / `neon` / `silver` / `quota`）及流光触发模式（`streaming` / `always` / `static_halo` / `off`），修改后贴边 HUD 在 0.25 秒内热更新生效。
4. **检查 GitHub 新版本**：调用 `check_gemini_halo_update` 对比最新 Release 版本并返回一键更新命令。
