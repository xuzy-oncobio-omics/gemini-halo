<div align="center">
  <img src="assets/logo.svg" width="84" height="84" alt="Gemini Halo Logo" />
  <h1>Gemini Halo</h1>
  <p><strong>macOS 官方 Gemini.app 原生额度监控、等价花费统计与 6 套旋转流光贴边 HUD 插件</strong></p>
  <p>v1.0.0 | MIT License | macOS 15+ (Apple Silicon) | Swift + Python 零依赖原生构建</p>
  <p>
    <strong>简体中文</strong> | <a href="README_EN.md">English</a>
  </p>
  <p>
    <a href="#核心特性">核心特性</a> |
    <a href="#快速安装">快速安装</a> |
    <a href="#一键更新">一键更新</a> |
    <a href="#首次绑定与使用">首次绑定与使用</a> |
    <a href="#个性化配置与-mcp-工具">个性化配置与 MCP</a> |
    <a href="#卸载">卸载</a>
  </p>
</div>

---

> **设计原则**：不做独立网页套壳 App、无 Dock 图标、不破坏官方 `/Applications/Gemini.app` 签名、不混入 Antigravity 配额数据、无需授予辅助功能或屏幕录制权限。全程留在官方 `Gemini.app` 内对话，即可拥有精准的 5 小时 / 周剩余余额圆环、生成时旋转流光与等价花费统计。

## 核心特性

- **真实官方 `Gemini.app` 5h 与周余额自动绑定同步**：首次点击「立即绑定」会自动拉起本机 **Google Chrome**（若未安装 Chrome 则自动回退到系统默认浏览器）打开 `https://gemini.google.com/usage`；登录进入 `/usage` 后通过本地 CDP 通道**全自动读取真实 5 小时与每周限额并关闭窗口**，无需手动复制或额外操作（兼容中/英/日界面）。
- **纯官方 `Gemini.app` 用量归档与等价 API 花费**：零权限只读解析官方 `Gemini.app` 诊断流日志（`RobinProcessQueryStreamer`），永久本地归档每一次对话轮次（自动识别 `Gemini Pro`、`Gemini Canvas / Code`、`Deep Research`），估算输入/输出 Token、流式生成速度（`tok/s`）及 API 优惠价 / 标准价双口径美元花费。
- **贴合官方窗口的个性化圆环与 6 套旋转流光**：基于 macOS 原生无边框透明面板与免权限窗口坐标追踪，自动吸附于官方 `Gemini.app` 主窗口与 `Option + Space` 迷你窗上：
  - **可调圆环胶囊**：支持小 / 中 / 大三档圆环尺寸、`环+额度+花费` / `环+额度` / `纯圆环极简` 三种模式、4 组锚点（标题栏右上/居中、底部输入区右侧、窗口右下角）与 `X/Y` 像素微调。
  - **三色预警阈值**：自由设定琥珀黄预警线与珊瑚红告警线百分比。
  - **6 套旋转流光边框**：内置 `Gemini 蓝紫`、`北极光翠蓝`、`全彩光谱`、`赛博霓虹`、`液态流银`、`跟随额度色` 6 套色板；支持「仅生成回复时自动流光旋转（空闲 0% GPU）」「常驻旋转预览」「静态额度色框」「关闭」，并可选贴合「整窗边缘」或「底部输入区光带」。
- **内置官方 `Gemini.app` 本地 MCP 服务与技能**：遵循官方 `LocalPluginLoader` 与 `McpServerRegistry` 规范，重启官方 `Gemini.app` 后即可直接在聊天框里查询余额/花费，或用自然语言指挥修改贴边圆环与流光样式。

---

## 工作架构

```mermaid
flowchart LR
    subgraph Data["100% 纯 Gemini.app 数据源"]
        Usage["https://gemini.google.com/usage\n后台无窗静默同步真实 5h / 周余额"]
        Logs["Gemini.app 诊断日志\n只读解析对话轮次 / Canvas / 流式状态"]
    end

    subgraph Plugin["~/.gemini/plugins/gemini-halo"]
        Engine["usage_engine.py\n永久历史归档与双口径美元折算"]
        MCP["mcp_server.py\n本地 MCP 服务与更新检查"]
        HUD["GeminiHaloHUD (LSUIElement)\n免权限跟随官方窗口坐标 + 6 套流光"]
    end

    subgraph App["官方 /Applications/Gemini.app"]
        Ring["标题栏贴边额度圆环与三栏毛玻璃定制窗"]
        Beam["生成时自动亮起的旋转流光边框"]
        Chat["对话框内自然语言查额度 / 调 UI"]
    end

    Usage & Logs --> Engine
    Engine --> MCP --> Chat
    Engine --> HUD --> Ring & Beam
```

---

## 快速安装

> **环境要求**：Apple Silicon Mac（M1/M2/M3/M4）、macOS 15.0+、已安装官方 `/Applications/Gemini.app`。无需 Node.js、Rust 或 Homebrew（若本机装有 Xcode Command Line Tools 则 4 秒原地原生编译；未装则自动从 GitHub Releases 下载预编译 `arm64` 挂件）。

### 方式一：终端一行命令直接通过 GitHub 仓库安装（推荐）

```zsh
curl -fsSL https://raw.githubusercontent.com/xuzy-oncobio-omics/gemini-halo/main/install.sh | zsh
```

*如果你在代理环境下运行终端，可附加代理环境变量（以本地 `1082` 或 `7890` 端口为例）：*

```zsh
https_proxy=http://127.0.0.1:1082 curl -fsSL https://raw.githubusercontent.com/xuzy-oncobio-omics/gemini-halo/main/install.sh | https_proxy=http://127.0.0.1:1082 zsh
```

*如需安装指定 Release 标签版本（例如 `v1.0.0`）：*

```zsh
GEMINI_HALO_REF=v1.0.0 curl -fsSL https://raw.githubusercontent.com/xuzy-oncobio-omics/gemini-halo/v1.0.0/install.sh | GEMINI_HALO_REF=v1.0.0 zsh
```

### 方式二：发给 AI Agent 自动安装

把下面这段话直接发给 **Antigravity / Gemini / Codex / Claude Code** 等支持本地终端的 Agent：

> 请帮我从 GitHub 仓库 `xuzy-oncobio-omics/gemini-halo` 安装 Gemini Halo 插件。先阅读 `docs/INSTALL_AGENT.md` 和 `README.md`，使用项目提供的 `install.sh` 完成安装（保留我原有的 `~/.gemini/config/mcp_config.json` 其他配置及历史数据），安装完成后检查 `GeminiHaloHUD` 进程与 MCP 响应，最后提醒我重启官方 `Gemini.app` 并完成首次 `/usage` 绑定。

### 方式三：克隆仓库或下载 ZIP 双击安装

```zsh
git clone https://github.com/xuzy-oncobio-omics/gemini-halo.git
cd gemini-halo
./install.sh
```

或者从 [Releases](https://github.com/xuzy-oncobio-omics/gemini-halo/releases) 下载压缩包解压后，直接双击 **`安装_Gemini_Halo.command`**。

---

## 一键更新

所有更新方式都会**完整保留**你的个人 HUD 样式设置、Google 绑定会话与历史对话归档记录：

- **方式 1（最简单，已安装用户直接运行）**：
  ```zsh
  ~/.gemini/plugins/gemini-halo/update.sh
  ```
  *(如需强制覆盖重装当前同版本，追加 `--force`：`~/.gemini/plugins/gemini-halo/update.sh --force`)*
- **方式 2（直接通过 GitHub 仓库名远程更新）**：
  ```zsh
  curl -fsSL https://raw.githubusercontent.com/xuzy-oncobio-omics/gemini-halo/main/update.sh | zsh
  ```
- **方式 3（在官方 `Gemini.app` 里检查更新）**：
  直接在对话框发送 *「检查 Gemini Halo 有没有新版本」*，插件会调用 `check_gemini_halo_update` 对比 GitHub 最新 Release。

---

## 首次绑定与使用

1. 安装完成后，按 **`⌘Q` 重启一次官方 `/Applications/Gemini.app`** 使本地 MCP 服务生效。
2. 切回官方 `Gemini.app`，右上角标题栏（以及 macOS 顶部状态栏）会出现 **`✦ 待绑定`** 胶囊，点击弹出三栏毛玻璃面板：
   - 点击黄色提示条的 **「立即绑定」**（或切到 **「官方同步 -> 登录绑定官方 /usage」**）。
   - 在自动打开的 **Google Chrome** 中登录你用于 `Gemini.app` 的同一个 Google 账号；登录跳转至 `/usage` 读取到真实 5 小时与每周限额后，Chrome 绑定窗口会**自动完成同步并关闭**，无需任何额外操作。（如果本机未安装 Chrome，则自动使用系统默认浏览器打开，并在页面按 `⌘A` → `⌘C` 后自动识别导入。）
   - 若本机使用分流代理（如 Shadowrocket / ProxyBridge），可在 **「官方同步 -> /usage 同步代理模式」** 中切换 `跟随系统 / TUN`、`SOCKS5 127.0.0.1:1082` 或 `HTTP 127.0.0.1:1082`。
3. 此后切回官方 `Gemini.app` 即可看到实时余额圆环、精准重置倒计时与每次生成回复时的旋转流光效果。

---

## 个性化配置与 MCP 工具

### 鼠标图形化定制（点击贴边胶囊 -> 「贴边 UI」）

| 配置项 | 可选值 | 说明 |
| :--- | :--- | :--- |
| 贴边 HUD 开关 | 开启 / 关闭 | 控制是否吸附显示在官方 `Gemini.app` 窗口上 |
| 圆环尺寸与展示 | `小 / 中 / 大` + `环+额+费 / 环+额度 / 纯圆环` | 实时调整胶囊紧凑度 |
| 吸附锚点与偏移 | `标题栏右上 / 标题栏居中 / 底部输入区右 / 窗口右下角` | 支持 `X / Y` 像素微调，适配不同窗口与屏幕分辨率 |
| 6 套流光边框模式 | `生成时流光 / 常驻流光 / 静态色框 / 关闭` | 生成时自动跟随 `Gemini.app` 流式输出亮起与停转 |
| 流光色板与部位 | `Gemini 蓝紫 / 北极光 / 全彩 / 霓虹 / 流银 / 跟随额度色` | 可选贴合 `整窗边缘` 或 `底部输入区光带` |
| 三色预警阈值 | 琥珀黄（默认 `25%`）/ 珊瑚红（默认 `8%`） | 低于阈值时圆环与边框自动变色提示 |
| 折算口径 | `API 优惠价` / `API 标准价` | 按百万 Token 单价折算等价参考花费 |

### 对话内可调用的 MCP 工具

| 工具名称 | 功能说明 |
| :--- | :--- |
| `get_gemini_usage_and_quota` | 查询官方 `Gemini.app` 5h/周真实余额、重置时间、Token、速度与参考花费 |
| `sync_official_gemini_quota` | 立即触发后台静默刷新 `/usage`，或按需弹出一次性 Google 授权小窗 |
| `customize_gemini_hud` | 通过自然语言实时修改贴边圆环尺寸、位置、预警阈值与 6 套流光色板 |
| `control_gemini_hud_daemon` | 查看、启动、重启或停止后台贴边 HUD 守护进程 |
| `check_gemini_halo_update` | 查询 GitHub 最新 Release 版本并返回更新命令 |

---

## 卸载

- **完整卸载**（停止守护进程、删除 `LaunchAgent`、清理插件目录及 `~/.gemini/config/mcp_config.json` 中的对应条目，不影响其他插件与官方 `Gemini.app`）：
  ```zsh
  ~/.gemini/plugins/gemini-halo/uninstall.sh
  ```
- **保留个人设置与历史归档卸载**：
  ```zsh
  ~/.gemini/plugins/gemini-halo/uninstall.sh --keep-data
  ```
- 也可直接双击仓库目录中的 **`卸载_Gemini_Halo.command`**。

---

## 隐私与安全说明

- **100% 本地运行**：所有配置、历史对话轮次归档与配额快照均仅保存在本机 `~/.gemini/plugins/gemini-halo/data/`，不向任何第三方服务器上传数据。
- **不破签、免高危权限**：不修改 `/Applications/Gemini.app` 安装包或代码签名；无需辅助功能（Accessibility）或屏幕录制权限。
- **零凭据落盘**：Google 登录态仅保存在本地浏览器隔离配置目录（`chrome-profile`）与系统原生存储中，不向任何第三方服务器上传明文密码或 Token。
