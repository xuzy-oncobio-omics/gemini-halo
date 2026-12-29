import Cocoa
import SwiftUI
import CoreGraphics
import WebKit
import Network

// MARK: - Data Structures

struct HUDSettings: Codable, Equatable {
    var hudEnabled: Bool = true
    var ringSize: String = "medium"               // small | medium | large
    var badgeDisplay: String = "ring_quota_cost"  // ring_quota_cost | ring_quota | ring_only
    var anchorPosition: String = "titlebar_right" // titlebar_right | titlebar_center | composer_right | bottom_right
    var offsetX: Double = -16
    var offsetY: Double = 8
    var quotaWindow: String = "auto"              // auto | 5h | weekly
    var warnPercent: Int = 25
    var dangerPercent: Int = 8
    var beamMode: String = "streaming"            // streaming | always | static_halo | off
    var beamPalette: String = "gemini"            // gemini | aurora | colorful | neon | silver | quota
    var beamRegion: String = "window"             // window | composer
    var beamLineWidth: Double = 2.4
    var windowCornerRadius: Double = 16.0
    var glassAppearance: String = "system"        // system | light | dark
    var pricingMode: String = "promo"             // promo | standard
    var proxyMode: String = "system"              // system | http_1082 | socks5_1082
    var syncIntervalMinutes: Int = 10
    var local5hTurnCap: Int = 50
    var localWeeklyTurnCap: Int = 350
    var showMenuBarIcon: Bool = true
    var manual5hPercent: Double? = nil
    var manualWeeklyPercent: Double? = nil
    var manualUpdatedAtMs: Int64? = nil
}

struct QuotaItem: Codable {
    var fraction: Double
    var resetTimeMs: Int64?
    var source: String
    var detail: String?
}

struct QuotaBundle: Codable {
    var signedIn: Bool
    var authExpired: Bool
    var accountEmail: String?
    var syncedAtMs: Int64?
    var fiveHour: QuotaItem
    var weekly: QuotaItem
    var primaryFraction: Double
}

struct UsageAgg: Codable {
    var requests: Int
    var inputTokens: Int
    var cacheReadTokens: Int
    var outputTokens: Int
    var totalTokens: Int
    var costUsd: Double
    var avgTps: Double
}

struct ModelStat: Codable, Identifiable {
    var id: String { model }
    var model: String
    var requests: Int
    var tokens: Int
    var costUsd: Double
    var avgTps: Double
}

struct EngineSnapshot: Codable {
    var nowMs: Int64
    var isGeminiAppStreaming: Bool
    var geminiAppTurnCount: Int
    var quotas: QuotaBundle
    var today: UsageAgg
    var rangeKey: String
    var rangeSummary: UsageAgg
    var models: [ModelStat]
    var settings: HUDSettings
}

// MARK: - Formatting (Clean Telemetry, Zero Middle Dots)

enum Fmt {
    static func tok(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1_000_000.0) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000.0) }
        return "\(n)"
    }

    static func usd(_ v: Double) -> String {
        if v > 0 && v < 0.01 { return String(format: "$%.4f", v) }
        return String(format: "$%.2f", v)
    }

    static func resetText(_ item: QuotaItem) -> String {
        if let resetMs = item.resetTimeMs {
            let diff = max(0, Int((resetMs - Int64(Date().timeIntervalSince1970 * 1000)) / 1000))
            if diff > 0 {
                let d = diff / 86400
                let h = (diff % 86400) / 3600
                let m = (diff % 3600) / 60
                if d > 0 { return "\(d)天 \(h)小时后重置" }
                if h > 0 { return "\(h)小时 \(m)分后重置" }
                return "\(m)分钟后重置"
            }
        }
        return item.detail ?? "满额就绪"
    }

    static func relativeSync(_ ms: Int64?) -> String {
        guard let ms = ms else { return "尚未绑定" }
        let sec = max(0, Int((Int64(Date().timeIntervalSince1970 * 1000) - ms) / 1000))
        if sec < 60 { return "刚刚同步" }
        if sec < 3600 { return "\(sec / 60) 分钟前同步" }
        return "\(sec / 3600) 小时前同步"
    }
}

// MARK: - Official https://gemini.google.com/usage Silent Sync & One-Time Auth Controller

final class KeyableHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class OfficialUsageSyncController: NSObject, WKNavigationDelegate, WKScriptMessageHandler, NSWindowDelegate {
    static let shared = OfficialUsageSyncController()

    var onDismissPopover: (() -> Void)?
    private var silentHostWindow: NSWindow?
    private var silentWebView: WKWebView?
    private var authWindow: NSPanel?
    private var authWebView: WKWebView?
    private var authStatusLabel: NSTextField?
    private var syncTimer: Timer?
    private var clipboardWatchTimer: Timer?
    private var clipboardWatchDeadline: Date?
    private var lastPasteboardChangeCount: Int = 0
    private var chromeProcess: Process?
    private var cdpPollTimer: Timer?
    private var cdpPollDeadline: Date?
    private var cdpInFlight = false
    private let cdpPort = 9229
    private var silentChromeProcess: Process?
    private var silentCDPTimer: Timer?
    private var silentCDPDeadline: Date?
    private var silentCDPInFlight = false
    private let silentCDPPort = 9230
    private lazy var localDirectSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 5
        return URLSession(configuration: cfg)
    }()
    private var isInteractiveAuth = false

    let quotaOutputURL: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent(".gemini/plugins/gemini-halo/data/gemini-app-quota.json")
    }()

    private let safariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Safari/605.1.15"

    private override init() {
        super.init()
    }

    func applyProxyConfiguration(mode: String) {
        let store = WKWebsiteDataStore.default()
        if #available(macOS 14.0, *) {
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"), port: NWEndpoint.Port(rawValue: 1082)!)
            switch mode {
            case "http_1082":
                store.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: endpoint)]
            case "socks5_1082":
                store.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: endpoint)]
            default:
                store.proxyConfigurations = []
            }
        }
    }

    func startPeriodicSilentSync() {
        syncTimer?.invalidate()
        let mins = max(5, HUDState.shared.settings.syncIntervalMinutes)
        syncTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(mins * 60), repeats: true) { [weak self] _ in
            self?.triggerSilentSync()
        }
        // Initial silent check 2s after launch if chrome-profile exists (recovers automatically even after restart)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self else { return }
            let profileDir = self.quotaOutputURL.deletingLastPathComponent().appendingPathComponent("chrome-profile", isDirectory: true)
            if HUDState.shared.officialSignedIn || FileManager.default.fileExists(atPath: profileDir.path) {
                self.triggerSilentSync()
            }
        }
    }

    private func makeConfiguredWebView(interactive: Bool) -> WKWebView {
        applyProxyConfiguration(mode: HUDState.shared.settings.proxyMode)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.default()
        let ucc = WKUserContentController()
        ucc.removeScriptMessageHandler(forName: "geminiUsageBridge", contentWorld: .page)
        ucc.add(self, contentWorld: .page, name: "geminiUsageBridge")

        // Intercept batchexecute qpEbW (CheckGeminiQuota) responses in addition to DOM scraping
        let hookJS = """
        (function() {
            if (window.__ggUsageHooked) return;
            window.__ggUsageHooked = true;
            window.__ggCapturedQuotaChunks = [];
            const origOpen = XMLHttpRequest.prototype.open;
            const origSend = XMLHttpRequest.prototype.send;
            XMLHttpRequest.prototype.open = function(m, u, ...rest) {
                this.__ggUrl = String(u || '');
                return origOpen.call(this, m, u, ...rest);
            };
            XMLHttpRequest.prototype.send = function(b) {
                if (this.__ggUrl.includes('batchexecute') || this.__ggUrl.includes('Quota')) {
                    this.addEventListener('load', () => {
                        try {
                            if (typeof this.responseText === 'string' && this.responseText.length < 200000) {
                                window.__ggCapturedQuotaChunks.push(this.responseText);
                            }
                        } catch (_) {}
                    });
                }
                return origSend.call(this, b);
            };
        })();
        """
        ucc.addUserScript(WKUserScript(source: hookJS, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        config.userContentController = ucc

        let wv = WKWebView(frame: interactive ? NSRect(x: 0, y: 0, width: 500, height: 610) : NSRect(x: -4000, y: -4000, width: 900, height: 700), configuration: config)
        wv.customUserAgent = safariUA
        wv.navigationDelegate = self
        return wv
    }

    func triggerSilentSync() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // Never contend with an active interactive Chrome binding session
            if let proc = self.chromeProcess, proc.isRunning { return }
            if let sProc = self.silentChromeProcess, sProc.isRunning { return }

            let profileDir = self.quotaOutputURL.deletingLastPathComponent().appendingPathComponent("chrome-profile", isDirectory: true)
            let chromeAppURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome")
                ?? (FileManager.default.fileExists(atPath: "/Applications/Google Chrome.app")
                    ? URL(fileURLWithPath: "/Applications/Google Chrome.app")
                    : nil)
            let chromeExec = chromeAppURL?.appendingPathComponent("Contents/MacOS/Google Chrome")

            guard let execURL = chromeExec,
                  FileManager.default.isExecutableFile(atPath: execURL.path),
                  FileManager.default.fileExists(atPath: profileDir.path) else {
                // No Chrome profile yet (or non-Chrome browser): preserve existing synced quota without clobbering
                return
            }

            HUDState.shared.syncStatusMessage = "正在后台静默同步 /usage..."
            let proc = Process()
            proc.executableURL = execURL
            proc.arguments = [
                "--headless=new",
                "--disable-gpu",
                "--user-data-dir=\(profileDir.path)",
                "--remote-debugging-port=\(self.silentCDPPort)",
                "--remote-allow-origins=*",
                "--no-first-run",
                "--no-default-browser-check",
                "https://gemini.google.com/usage"
            ]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                self.silentChromeProcess = proc
                self.startSilentChromeCDPPoll()
            } catch {
                HUDState.shared.syncStatusMessage = "后台同步启动失败，保留上次配额"
            }
        }
    }

    private func stopSilentChrome() {
        silentCDPTimer?.invalidate()
        silentCDPTimer = nil
        silentCDPInFlight = false
        if let proc = silentChromeProcess, proc.isRunning {
            proc.terminate()
        }
        silentChromeProcess = nil
    }

    private func startSilentChromeCDPPoll() {
        silentCDPTimer?.invalidate()
        silentCDPDeadline = Date().addingTimeInterval(24)
        silentCDPInFlight = false

        silentCDPTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }
            if let deadline = self.silentCDPDeadline, Date() > deadline {
                // Timeout: stop headless Chrome but NEVER clobber valid cached quota
                self.stopSilentChrome()
                HUDState.shared.syncStatusMessage = "后台同步超时，已保留上次配额"
                return
            }
            if let proc = self.silentChromeProcess, !proc.isRunning {
                self.stopSilentChrome()
                return
            }
            if self.silentCDPInFlight { return }
            self.silentCDPInFlight = true
            self.pollSilentChromeCDP()
        }
    }

    private func pollSilentChromeCDP() {
        guard let listURL = URL(string: "http://127.0.0.1:\(silentCDPPort)/json/list") else {
            silentCDPInFlight = false
            return
        }
        localDirectSession.dataTask(with: listURL) { [weak self] data, _, _ in
            guard let self = self else { return }
            guard let data = data,
                  let targets = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                DispatchQueue.main.async { self.silentCDPInFlight = false }
                return
            }
            let pageTarget = targets.first { t in
                (t["type"] as? String) == "page" && ((t["url"] as? String)?.isEmpty == false)
            }
            guard let target = pageTarget,
                  let wsStr = target["webSocketDebuggerUrl"] as? String,
                  let wsURL = URL(string: wsStr),
                  let pageURL = target["url"] as? String else {
                DispatchQueue.main.async { self.silentCDPInFlight = false }
                return
            }
            let lowerURL = pageURL.lowercased()
            if lowerURL.contains("accounts.google.com") || lowerURL.contains("servicelogin") {
                DispatchQueue.main.async {
                    self.saveQuotaJSON(signedIn: false, authExpired: true, email: "", f5: nil, r5: nil, t5: nil, fw: nil, rw: nil, tw: nil)
                    HUDState.shared.syncStatusMessage = "Google 登录态已过期，请点击重新绑定"
                    HUDState.shared.refreshFromEngine()
                    self.stopSilentChrome()
                }
                return
            }
            if !lowerURL.contains("gemini.google.com/usage") {
                if lowerURL.contains("gemini.google.com") {
                    self.sendCDPCommand(wsURL: wsURL, method: "Page.navigate", params: ["url": "https://gemini.google.com/usage"]) { _ in
                        DispatchQueue.main.async { self.silentCDPInFlight = false }
                    }
                } else {
                    DispatchQueue.main.async { self.silentCDPInFlight = false }
                }
                return
            }

            let evalJS = """
            (function() {
                const bodyText = document.body ? document.body.innerText : '';
                let realEmail = '';
                for (const el of document.querySelectorAll('[aria-label*="@"], [data-email]')) {
                    const candidate = el.getAttribute('data-email') || el.getAttribute('aria-label') || '';
                    const em = candidate.match(/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}/);
                    if (em && em[0].toLowerCase() !== 'googlers@google.com') { realEmail = em[0]; break; }
                }
                const signInBtns = Array.from(document.querySelectorAll('a, button')).filter(el => {
                    const tx = (el.innerText || '').trim().toLowerCase();
                    return tx === 'sign in' || tx === '登录' || tx === '登入' || tx === 'ログイン';
                });
                const guestPhrase = /登录即可保存|sign in to save|sign in to continue/i.test(bodyText);
                const hasSignInGate = (!realEmail && (signInBtns.length > 0 || guestPhrase));
                const barNodes = Array.from(document.querySelectorAll('[role="progressbar"], progress, mat-progress-bar, .mdc-linear-progress'));
                const bars = [];
                for (const el of barNodes) {
                    const tagL = (el.tagName || '').toLowerCase();
                    const clsL = String(el.className || '').toLowerCase();
                    if (tagL.includes('spinner') || clsL.includes('spinner') || clsL.includes('circular') || clsL.includes('indeterminate')) continue;
                    let pct = NaN;
                    const valNow = el.getAttribute('aria-valuenow');
                    const valMax = el.getAttribute('aria-valuemax') || '100';
                    if (valNow !== null && valNow !== '') {
                        const n = parseFloat(valNow), m = parseFloat(valMax) || 100;
                        if (Number.isFinite(n) && m > 0) pct = (n <= 1 && m === 1) ? n * 100 : (n / m * 100);
                    }
                    if (!Number.isFinite(pct)) {
                        const inner = el.querySelector('[style*="width"], [style*="scaleX"]');
                        const st = (inner ? inner.getAttribute('style') : el.getAttribute('style')) || '';
                        const wm = st.match(/width:\\s*([\\d.]+)%/);
                        const sm = st.match(/scaleX\\(([\\d.]+)\\)/i);
                        if (wm) pct = parseFloat(wm[1]);
                        else if (sm) pct = parseFloat(sm[1]) * 100;
                    }
                    const card = el.closest('section, article, mat-card, [class*="card"], [class*="quota"], [class*="limit"], [class*="usage"]') || el.parentElement?.parentElement || el.parentElement;
                    const contextText = ((el.getAttribute('aria-label') || '') + ' ' + (card ? card.innerText : '')).replace(/\\s+/g, ' ').trim().slice(0, 320);
                    if (Number.isFinite(pct) && pct >= 0 && pct <= 100) {
                        bars.push({ pct, contextText });
                    }
                }
                return JSON.stringify({ email: realEmail, hasSignInGate, bodyText: bodyText.slice(0, 8000), bars });
            })();
            """
            self.sendCDPCommand(wsURL: wsURL, method: "Runtime.evaluate", params: ["expression": evalJS, "returnByValue": true]) { result in
                defer { DispatchQueue.main.async { self.silentCDPInFlight = false } }
                guard let res = result?["result"] as? [String: Any],
                      let valStr = res["value"] as? String,
                      let valData = valStr.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: valData) as? [String: Any] else {
                    return
                }
                let hasSignInGate = (obj["hasSignInGate"] as? Bool) ?? false
                let email = (obj["email"] as? String) ?? ""
                let bodyText = (obj["bodyText"] as? String) ?? ""
                let bars = (obj["bars"] as? [[String: Any]]) ?? []
                if hasSignInGate {
                    DispatchQueue.main.async {
                        self.saveQuotaJSON(signedIn: false, authExpired: true, email: "", f5: nil, r5: nil, t5: nil, fw: nil, rw: nil, tw: nil)
                        HUDState.shared.syncStatusMessage = "Google 登录态已过期，请点击重新绑定"
                        HUDState.shared.refreshFromEngine()
                        self.stopSilentChrome()
                    }
                    return
                }
                if !bodyText.contains("%") && bars.isEmpty { return }
                let lower = bodyText.lowercased()
                let looksLikeUsage = lower.contains("当前用量")
                    || lower.contains("每周限额")
                    || lower.contains("current usage")
                    || lower.contains("weekly limit")
                    || lower.contains("重置")
                    || lower.contains("resets")
                if !looksLikeUsage { return }

                DispatchQueue.main.async {
                    let parsed = self.parseUsageMetrics(bodyText: bodyText, bars: bars)
                    self.saveQuotaJSON(
                        signedIn: true,
                        authExpired: false,
                        email: email,
                        f5: parsed.f5,
                        r5: parsed.r5,
                        t5: parsed.t5,
                        fw: parsed.fw,
                        rw: parsed.rw,
                        tw: parsed.tw
                    )
                    let f5Pct = "\(Int(round(parsed.f5 * 100)))%"
                    let fwPct = "\(Int(round(parsed.fw * 100)))%"
                    HUDState.shared.syncStatusMessage = "后台静默同步成功 (5h \(f5Pct) / 周 \(fwPct))"
                    HUDState.shared.refreshFromEngine()
                    self.stopSilentChrome()
                }
            }
        }.resume()
    }

    func openOneTimeLoginWindow() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.onDismissPopover?()

            guard let url = URL(string: "https://gemini.google.com/usage") else { return }
            let chromeAppURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome")
                ?? (FileManager.default.fileExists(atPath: "/Applications/Google Chrome.app")
                    ? URL(fileURLWithPath: "/Applications/Google Chrome.app")
                    : nil)
            let chromeExec = chromeAppURL?.appendingPathComponent("Contents/MacOS/Google Chrome")

            if let execURL = chromeExec, FileManager.default.isExecutableFile(atPath: execURL.path) {
                self.launchChromeForAutoBind(execURL: execURL)
            } else {
                NSWorkspace.shared.open(url)
                HUDState.shared.syncStatusMessage = "已在默认浏览器打开 /usage：登录后按 ⌘A → ⌘C 自动绑定"
                self.startClipboardAutoBindWatcher()
            }
        }
    }

    private func launchChromeForAutoBind(execURL: URL) {
        cdpPollTimer?.invalidate()
        cdpPollTimer = nil
        cdpInFlight = false
        if let oldProc = chromeProcess, oldProc.isRunning {
            oldProc.terminate()
        }

        let profileDir = quotaOutputURL.deletingLastPathComponent().appendingPathComponent("chrome-profile", isDirectory: true)
        try? FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = execURL
        proc.arguments = [
            "--user-data-dir=\(profileDir.path)",
            "--remote-debugging-port=\(cdpPort)",
            "--remote-allow-origins=*",
            "--no-first-run",
            "--no-default-browser-check",
            "https://gemini.google.com/usage"
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            self.chromeProcess = proc
            HUDState.shared.syncStatusMessage = "已在 Chrome 打开 /usage：登录后将自动完成绑定"
            startChromeCDPAutoBind()
        } catch {
            if let url = URL(string: "https://gemini.google.com/usage") {
                NSWorkspace.shared.open(url)
            }
            HUDState.shared.syncStatusMessage = "已在默认浏览器打开 /usage：登录后按 ⌘A → ⌘C 自动绑定"
            startClipboardAutoBindWatcher()
        }
    }

    private func startChromeCDPAutoBind() {
        cdpPollTimer?.invalidate()
        cdpPollDeadline = Date().addingTimeInterval(300)
        cdpInFlight = false

        cdpPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }
            if let deadline = self.cdpPollDeadline, Date() > deadline {
                timer.invalidate()
                self.cdpPollTimer = nil
                return
            }
            if let proc = self.chromeProcess, !proc.isRunning {
                timer.invalidate()
                self.cdpPollTimer = nil
                return
            }
            if self.cdpInFlight { return }
            self.cdpInFlight = true
            self.pollChromeCDPTargets()
        }
    }

    private func pollChromeCDPTargets() {
        guard let listURL = URL(string: "http://127.0.0.1:\(cdpPort)/json/list") else {
            cdpInFlight = false
            return
        }
        localDirectSession.dataTask(with: listURL) { [weak self] data, _, _ in
            guard let self = self else { return }
            guard let data = data,
                  let targets = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                DispatchQueue.main.async { self.cdpInFlight = false }
                return
            }
            let geminiTarget = targets.first { t in
                guard (t["type"] as? String) == "page",
                      let u = (t["url"] as? String)?.lowercased() else { return false }
                return u.contains("gemini.google.com")
            }
            guard let target = geminiTarget,
                  let wsStr = target["webSocketDebuggerUrl"] as? String,
                  let wsURL = URL(string: wsStr),
                  let pageURL = target["url"] as? String else {
                DispatchQueue.main.async { self.cdpInFlight = false }
                return
            }

            if !pageURL.lowercased().contains("/usage") {
                self.sendCDPCommand(wsURL: wsURL, method: "Page.navigate", params: ["url": "https://gemini.google.com/usage"]) { _ in
                    DispatchQueue.main.async { self.cdpInFlight = false }
                }
                return
            }

            let evalJS = """
            (function() {
                const bodyText = document.body ? document.body.innerText : '';
                let realEmail = '';
                for (const el of document.querySelectorAll('[aria-label*="@"], [data-email]')) {
                    const candidate = el.getAttribute('data-email') || el.getAttribute('aria-label') || '';
                    const em = candidate.match(/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}/);
                    if (em && em[0].toLowerCase() !== 'googlers@google.com') { realEmail = em[0]; break; }
                }
                const signInBtns = Array.from(document.querySelectorAll('a, button')).filter(el => {
                    const tx = (el.innerText || '').trim().toLowerCase();
                    return tx === 'sign in' || tx === '登录' || tx === '登入' || tx === 'ログイン';
                });
                const guestPhrase = /登录即可保存|sign in to save|sign in to continue/i.test(bodyText);
                const hasSignInGate = (!realEmail && (signInBtns.length > 0 || guestPhrase));
                const barNodes = Array.from(document.querySelectorAll('[role="progressbar"], progress, mat-progress-bar, .mdc-linear-progress'));
                const bars = [];
                for (const el of barNodes) {
                    const tagL = (el.tagName || '').toLowerCase();
                    const clsL = String(el.className || '').toLowerCase();
                    if (tagL.includes('spinner') || clsL.includes('spinner') || clsL.includes('circular') || clsL.includes('indeterminate')) continue;
                    let pct = NaN;
                    const valNow = el.getAttribute('aria-valuenow');
                    const valMax = el.getAttribute('aria-valuemax') || '100';
                    if (valNow !== null && valNow !== '') {
                        const n = parseFloat(valNow), m = parseFloat(valMax) || 100;
                        if (Number.isFinite(n) && m > 0) pct = (n <= 1 && m === 1) ? n * 100 : (n / m * 100);
                    }
                    if (!Number.isFinite(pct)) {
                        const inner = el.querySelector('[style*="width"], [style*="scaleX"]');
                        const st = (inner ? inner.getAttribute('style') : el.getAttribute('style')) || '';
                        const wm = st.match(/width:\\s*([\\d.]+)%/);
                        const sm = st.match(/scaleX\\(([\\d.]+)\\)/i);
                        if (wm) pct = parseFloat(wm[1]);
                        else if (sm) pct = parseFloat(sm[1]) * 100;
                    }
                    const card = el.closest('section, article, mat-card, [class*="card"], [class*="quota"], [class*="limit"], [class*="usage"]') || el.parentElement?.parentElement || el.parentElement;
                    const contextText = ((el.getAttribute('aria-label') || '') + ' ' + (card ? card.innerText : '')).replace(/\\s+/g, ' ').trim().slice(0, 320);
                    if (Number.isFinite(pct) && pct >= 0 && pct <= 100) {
                        bars.push({ pct, contextText });
                    }
                }
                return JSON.stringify({ email: realEmail, hasSignInGate, bodyText: bodyText.slice(0, 8000), bars });
            })();
            """
            self.sendCDPCommand(wsURL: wsURL, method: "Runtime.evaluate", params: ["expression": evalJS, "returnByValue": true]) { result in
                defer { DispatchQueue.main.async { self.cdpInFlight = false } }
                guard let res = result?["result"] as? [String: Any],
                      let valStr = res["value"] as? String,
                      let valData = valStr.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: valData) as? [String: Any] else {
                    return
                }
                let hasSignInGate = (obj["hasSignInGate"] as? Bool) ?? false
                let email = (obj["email"] as? String) ?? ""
                let bodyText = (obj["bodyText"] as? String) ?? ""
                let bars = (obj["bars"] as? [[String: Any]]) ?? []
                if hasSignInGate || (!bodyText.contains("%") && bars.isEmpty) { return }

                let lower = bodyText.lowercased()
                let looksLikeUsage = lower.contains("当前用量")
                    || lower.contains("每周限额")
                    || lower.contains("current usage")
                    || lower.contains("weekly limit")
                    || lower.contains("重置")
                    || lower.contains("resets")
                if !looksLikeUsage { return }

                DispatchQueue.main.async {
                    let parsed = self.parseUsageMetrics(bodyText: bodyText, bars: bars)
                    self.saveQuotaJSON(
                        signedIn: true,
                        authExpired: false,
                        email: email,
                        f5: parsed.f5,
                        r5: parsed.r5,
                        t5: parsed.t5,
                        fw: parsed.fw,
                        rw: parsed.rw,
                        tw: parsed.tw
                    )
                    let f5Pct = "\(Int(round(parsed.f5 * 100)))%"
                    let fwPct = "\(Int(round(parsed.fw * 100)))%"
                    HUDState.shared.syncStatusMessage = "Chrome 已自动绑定同步 (5h \(f5Pct) / 周 \(fwPct))"
                    HUDState.shared.refreshFromEngine()

                    self.cdpPollTimer?.invalidate()
                    self.cdpPollTimer = nil
                    if let proc = self.chromeProcess, proc.isRunning {
                        proc.terminate()
                    }
                    self.chromeProcess = nil
                }
            }
        }.resume()
    }

    private func sendCDPCommand(wsURL: URL, method: String, params: [String: Any], completion: @escaping ([String: Any]?) -> Void) {
        let task = localDirectSession.webSocketTask(with: wsURL)
        task.resume()
        let reqObj: [String: Any] = ["id": 1, "method": method, "params": params]
        guard let reqData = try? JSONSerialization.data(withJSONObject: reqObj),
              let reqStr = String(data: reqData, encoding: .utf8) else {
            task.cancel(with: .goingAway, reason: nil)
            completion(nil)
            return
        }
        task.send(.string(reqStr)) { err in
            if err != nil {
                task.cancel(with: .goingAway, reason: nil)
                completion(nil)
                return
            }
            task.receive { res in
                defer { task.cancel(with: .goingAway, reason: nil) }
                switch res {
                case .success(let msg):
                    let str: String?
                    switch msg {
                    case .string(let s): str = s
                    case .data(let d): str = String(data: d, encoding: .utf8)
                    @unknown default: str = nil
                    }
                    if let s = str, let d = s.data(using: .utf8),
                       let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                       let result = json["result"] as? [String: Any] {
                        completion(result)
                    } else {
                        completion(nil)
                    }
                case .failure:
                    completion(nil)
                }
            }
        }
    }

    private func startClipboardAutoBindWatcher() {
        clipboardWatchTimer?.invalidate()
        lastPasteboardChangeCount = NSPasteboard.general.changeCount
        clipboardWatchDeadline = Date().addingTimeInterval(120)

        clipboardWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }
            if let deadline = self.clipboardWatchDeadline, Date() > deadline {
                timer.invalidate()
                self.clipboardWatchTimer = nil
                return
            }
            let pb = NSPasteboard.general
            if pb.changeCount == self.lastPasteboardChangeCount { return }
            self.lastPasteboardChangeCount = pb.changeCount

            guard let text = pb.string(forType: .string), !text.isEmpty else { return }
            if self.tryImportUsageTextFromBrowser(text) {
                timer.invalidate()
                self.clipboardWatchTimer = nil
            }
        }
    }

    private func tryImportUsageTextFromBrowser(_ text: String) -> Bool {
        let lower = text.lowercased()
        let looksLikeUsage = lower.contains("当前用量")
            || lower.contains("每周限额")
            || lower.contains("current usage")
            || lower.contains("weekly limit")
            || lower.contains("重置")
            || lower.contains("resets")
        guard looksLikeUsage else { return false }

        guard text.contains("%") else { return false }

        let parsed = parseUsageMetrics(bodyText: text, bars: [])

        var email = ""
        if let rx = try? NSRegularExpression(pattern: "[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}"),
           let m = rx.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(m.range, in: text) {
            let candidate = String(text[r])
            if candidate.lowercased() != "googlers@google.com" {
                email = candidate
            }
        }

        saveQuotaJSON(
            signedIn: true,
            authExpired: false,
            email: email,
            f5: parsed.f5,
            r5: parsed.r5,
            t5: parsed.t5,
            fw: parsed.fw,
            rw: parsed.rw,
            tw: parsed.tw
        )
        let f5Pct = "\(Int(round(parsed.f5 * 100)))%"
        let fwPct = "\(Int(round(parsed.fw * 100)))%"
        HUDState.shared.syncStatusMessage = "浏览器同步成功 (5h \(f5Pct) / 周 \(fwPct))"
        HUDState.shared.refreshFromEngine()
        return true
    }

    @objc private func manualCaptureAndClose() {
        closeAuthWindowAndRestoreAccessory()
    }

    func closeAuthWindowAndRestoreAccessory() {
        isInteractiveAuth = false
        authWindow?.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    func windowWillClose(_ notification: Notification) {
        isInteractiveAuth = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func signOutAndClearCookies() {
        let store = WKWebsiteDataStore.default()
        store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: records) {
                try? FileManager.default.removeItem(at: self.quotaOutputURL)
                DispatchQueue.main.async {
                    HUDState.shared.syncStatusMessage = "已清除绑定会话"
                    HUDState.shared.refreshFromEngine()
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let currentURL = webView.url?.absoluteString ?? ""
        let lowerURL = currentURL.lowercased()

        // Check if redirected to Google Sign-In
        if lowerURL.contains("accounts.google.com") || lowerURL.contains("servicelogin") {
            if webView === silentWebView {
                saveQuotaJSON(signedIn: false, authExpired: true, email: "", f5: nil, r5: nil, t5: nil, fw: nil, rw: nil, tw: nil)
                HUDState.shared.syncStatusMessage = "需登录一次 Google 绑定 /usage"
            } else if webView === authWebView {
                authStatusLabel?.stringValue = "请在下方完成 Google 登录，登录成功后将自动跳转 /usage 并关闭此窗口..."
            }
            return
        }

        if lowerURL.contains("gemini.google.com") {
            if webView === authWebView && !lowerURL.contains("/usage") {
                // If login landed on /app, automatically navigate to /usage unless still signed out
                self.authStatusLabel?.stringValue = "正在检测登录态并前往 /usage 页面..."
            } else if webView === authWebView {
                self.authStatusLabel?.stringValue = "已进入 /usage，正在读取官方 5h 与周配额..."
            }
            // Wait 3.2s for SPA progress bars & CheckGeminiQuota RPC to hydrate
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self, weak webView] in
                guard let self = self, let wv = webView else { return }
                self.scrapeUsagePage(from: wv, isInteractiveWindow: wv === self.authWebView)
            }
        }
    }

    private func scrapeUsagePage(from webView: WKWebView, isInteractiveWindow: Bool) {
        let script = """
        (function() {
            const href = location.href;
            const bodyText = document.body ? document.body.innerText : '';
            const htmlText = document.documentElement ? document.documentElement.innerHTML : '';

            // Detect logged-in email strictly from real Google account avatar / aria-label (never script bundles)
            let realEmail = '';
            for (const el of document.querySelectorAll('[aria-label*="@"], [data-email]')) {
                const candidate = el.getAttribute('data-email') || el.getAttribute('aria-label') || '';
                const em = candidate.match(/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}/);
                if (em && em[0] !== 'googlers@google.com') { realEmail = em[0]; break; }
            }

            // Detect guest / logged-out page accurately in Chinese / English / Japanese
            const signInBtns = Array.from(document.querySelectorAll('a, button')).filter(el => {
                const tx = (el.innerText || '').trim().toLowerCase();
                return tx === 'sign in' || tx === '登录' || tx === '登入' || tx === 'ログイン';
            });
            const guestPhrase = /登录即可保存|sign in to save|sign in to continue/i.test(bodyText);
            const hasMainSignInGate = (!realEmail && (signInBtns.length > 0 || guestPhrase));

            // Gather ONLY real linear progress bars (strictly exclude indeterminate loading spinners & SVG stroke-width)
            const barNodes = Array.from(document.querySelectorAll('[role="progressbar"], progress, mat-progress-bar, .mdc-linear-progress'));
            const bars = [];
            for (const el of barNodes) {
                const tagL = (el.tagName || '').toLowerCase();
                const clsL = String(el.className || '').toLowerCase();
                if (tagL.includes('spinner') || clsL.includes('spinner') || clsL.includes('circular') || clsL.includes('indeterminate')) continue;
                let pct = NaN;
                const valNow = el.getAttribute('aria-valuenow');
                const valMax = el.getAttribute('aria-valuemax') || '100';
                if (valNow !== null && valNow !== '') {
                    const n = parseFloat(valNow), m = parseFloat(valMax) || 100;
                    if (Number.isFinite(n) && m > 0) pct = (n <= 1 && m === 1) ? n * 100 : (n / m * 100);
                }
                if (!Number.isFinite(pct)) {
                    const inner = el.querySelector('[style*="width"], [style*="scaleX"]');
                    const st = (inner ? inner.getAttribute('style') : el.getAttribute('style')) || '';
                    const wm = st.match(/width:\\s*([\\d.]+)%/);
                    const sm = st.match(/scaleX\\(([\\d.]+)\\)/i);
                    if (wm) pct = parseFloat(wm[1]);
                    else if (sm) pct = parseFloat(sm[1]) * 100;
                }
                const card = el.closest('section, article, mat-card, [class*="card"], [class*="quota"], [class*="limit"], [class*="usage"]') || el.parentElement?.parentElement || el.parentElement;
                const contextText = ((el.getAttribute('aria-label') || '') + ' ' + (card ? card.innerText : '')).replace(/\\s+/g, ' ').trim().slice(0, 320);
                if (Number.isFinite(pct) && pct >= 0 && pct <= 100) {
                    bars.push({ pct, contextText });
                }
            }

            // Capture any remaining text/style indicators on /usage for diagnostics
            const allPercentNodes = [];
            const walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_ELEMENT);
            let node;
            while ((node = walker.nextNode())) {
                const tagL = (node.tagName || '').toLowerCase();
                const clsL = String(node.className || '').toLowerCase();
                if (tagL === 'circle' || tagL.includes('spinner') || clsL.includes('spinner')) continue;
                const st = node.getAttribute('style') || '';
                const role = node.getAttribute('role') || '';
                const ariaNow = node.getAttribute('aria-valuenow');
                const ownText = Array.from(node.childNodes).filter(c => c.nodeType === 3).map(c => c.textContent.trim()).join(' ');
                if (role === 'progressbar' || ariaNow !== null || st.includes('scaleX') || /\\bwidth:\\s*\\d/.test(st) || /\\d+\\s*%/.test(ownText)) {
                    allPercentNodes.push({
                        tag: node.tagName,
                        cls: String(node.className || '').slice(0, 100),
                        role,
                        ariaNow,
                        ariaLabel: node.getAttribute('aria-label') || '',
                        style: st.slice(0, 120),
                        ownText: ownText.slice(0, 120),
                        parentText: (node.parentElement?.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 220)
                    });
                }
            }

            window.webkit.messageHandlers.geminiUsageBridge.postMessage({
                interactive: \(isInteractiveWindow ? "true" : "false"),
                href,
                title: document.title || '',
                email: realEmail,
                hasMainSignInGate,
                bodyText: bodyText.slice(0, 8000),
                bars,
                percentNodes: allPercentNodes.slice(0, 50),
                rpcChunks: (window.__ggCapturedQuotaChunks || []).slice(-4)
            });
        })();
        """
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "geminiUsageBridge",
              let payload = message.body as? [String: Any] else { return }

        let interactive = (payload["interactive"] as? Bool) ?? false
        let hasSignInGate = (payload["hasMainSignInGate"] as? Bool) ?? false
        let email = (payload["email"] as? String) ?? ""
        let bodyText = (payload["bodyText"] as? String) ?? ""
        let bars = (payload["bars"] as? [[String: Any]]) ?? []

        // Remove temporary debug dump if present
        let debugURL = quotaOutputURL.deletingLastPathComponent().appendingPathComponent("usage-dom-snapshot.json")
        try? FileManager.default.removeItem(at: debugURL)

        let href = (payload["href"] as? String) ?? ""
        if hasSignInGate {
            if !interactive {
                saveQuotaJSON(signedIn: false, authExpired: true, email: "", f5: nil, r5: nil, t5: nil, fw: nil, rw: nil, tw: nil)
                HUDState.shared.syncStatusMessage = "尚未登录，请点「绑定登录 /usage」"
            } else {
                authStatusLabel?.stringValue = "请先在下方登录 Google 账号（登录完自动跳 /usage）..."
            }
            return
        }

        // If user just signed in and Google landed on /app instead of /usage, navigate to /usage now!
        if !href.lowercased().contains("/usage") {
            if interactive {
                authStatusLabel?.stringValue = "登录成功！正在跳转到 /usage 读取真实配额..."
                if let url = URL(string: "https://gemini.google.com/usage") {
                    authWebView?.load(URLRequest(url: url))
                }
            }
            return
        }

        let parsed = parseUsageMetrics(bodyText: bodyText, bars: bars)
        saveQuotaJSON(
            signedIn: true,
            authExpired: false,
            email: email,
            f5: parsed.f5,
            r5: parsed.r5,
            t5: parsed.t5,
            fw: parsed.fw,
            rw: parsed.rw,
            tw: parsed.tw
        )

        HUDState.shared.syncStatusMessage = "官方 /usage 已同步" + (email.isEmpty ? "" : " (\(email))")
        HUDState.shared.refreshFromEngine()

        if interactive {
            authStatusLabel?.stringValue = "配额读取成功！正在自动关闭授权窗口..."
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.closeAuthWindowAndRestoreAccessory()
            }
        }
    }

    private func parseResetTimeMs(from text: String) -> (ms: Int64?, label: String?) {
        let now = Date()
        let cal = Calendar.current
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)

        // 1. Chinese absolute date+time: "12月3日20:42" or "12月3日 20:42"
        if let rxMDHM = try? NSRegularExpression(pattern: "(\\d{1,2})\\s*月\\s*(\\d{1,2})\\s*日\\s*(\\d{1,2}):(\\d{2})"),
           let m = rxMDHM.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let rMo = Range(m.range(at: 1), in: text),
           let rDay = Range(m.range(at: 2), in: text),
           let rHr = Range(m.range(at: 3), in: text),
           let rMin = Range(m.range(at: 4), in: text),
           let mo = Int(text[rMo]), let day = Int(text[rDay]), let hr = Int(text[rHr]), let mn = Int(text[rMin]) {
            var comps = cal.dateComponents([.year], from: now)
            comps.month = mo
            comps.day = day
            comps.hour = hr
            comps.minute = mn
            comps.second = 0
            if var dt = cal.date(from: comps) {
                if dt.timeIntervalSince(now) < -86400 * 30 {
                    comps.year = (comps.year ?? 2026) + 1
                    dt = cal.date(from: comps) ?? dt
                }
                let lbl = String(format: "%d月%d日 %02d:%02d", mo, day, hr, mn)
                return (Int64(dt.timeIntervalSince1970 * 1000), lbl)
            }
        }

        // 2. Absolute HH:MM (e.g. "重置时间：0:42" or "Resets at 0:42")
        if let rxHM = try? NSRegularExpression(pattern: "(?:重置时间[：:]?|resets?\\s*(?:at)?\\s*)(\\d{1,2}):(\\d{2})\\s*(am|pm)?", options: [.caseInsensitive]),
           let m = rxHM.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let rHr = Range(m.range(at: 1), in: text),
           let rMin = Range(m.range(at: 2), in: text),
           var hr = Int(text[rHr]), let mn = Int(text[rMin]) {
            if m.range(at: 3).location != NSNotFound, let rAp = Range(m.range(at: 3), in: text) {
                let ap = text[rAp].lowercased()
                if ap == "pm" && hr < 12 { hr += 12 }
                if ap == "am" && hr == 12 { hr = 0 }
            }
            var comps = cal.dateComponents([.year, .month, .day], from: now)
            comps.hour = hr
            comps.minute = mn
            comps.second = 0
            if var dt = cal.date(from: comps) {
                if dt <= now {
                    dt = cal.date(byAdding: .day, value: 1, to: dt) ?? dt
                }
                let lbl = String(format: "%02d:%02d", hr, mn)
                return (Int64(dt.timeIntervalSince1970 * 1000), lbl)
            }
        }

        // 3. Relative durations: "3d 5h", "2h 15m", "42m"
        let s = text.lowercased()
        if let rxDH = try? NSRegularExpression(pattern: "(\\d+)\\s*(?:d|day|days|天|日)\\s*(\\d+)?\\s*(?:h|hr|hour|hours|小时|時間)?"),
           let m = rxDH.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           let r1 = Range(m.range(at: 1), in: s),
           let days = Int64(s[r1]) {
            var hrs: Int64 = 0
            if m.range(at: 2).location != NSNotFound, let r2 = Range(m.range(at: 2), in: s) {
                hrs = Int64(s[r2]) ?? 0
            }
            return (nowMs + (days * 86400 + hrs * 3600) * 1000, nil)
        }
        if let rxRelHM = try? NSRegularExpression(pattern: "(\\d+)\\s*(?:h|hr|hrs|hour|hours|小时|時間)\\s*(\\d+)?\\s*(?:m|min|mins|minute|minutes|分|分钟)?"),
           let m = rxRelHM.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           let r1 = Range(m.range(at: 1), in: s),
           let hrs = Int64(s[r1]) {
            var mins: Int64 = 0
            if m.range(at: 2).location != NSNotFound, let r2 = Range(m.range(at: 2), in: s) {
                mins = Int64(s[r2]) ?? 0
            }
            return (nowMs + (hrs * 3600 + mins * 60) * 1000, nil)
        }
        return (nil, nil)
    }

    private func convertBarPctToRemaining(pct: Double, context: String) -> Double {
        let lower = context.lowercased()
        let isRemainingLabel = lower.contains("remaining") || lower.contains("left") || lower.contains("剩余") || lower.contains("残り")
        let frac = max(0.0, min(1.0, pct / 100.0))
        return isRemainingLabel ? frac : (1.0 - frac)
    }

    private func extractFirstPercent(in section: String) -> (pct: Double, remaining: Double)? {
        guard let rx = try? NSRegularExpression(pattern: "(\\d{1,3}(?:\\.\\d+)?)\\s*%"),
              let m = rx.firstMatch(in: section, range: NSRange(section.startIndex..., in: section)),
              let r1 = Range(m.range(at: 1), in: section),
              let pct = Double(section[r1]), pct >= 0, pct <= 100 else {
            return nil
        }
        let rem = convertBarPctToRemaining(pct: pct, context: section)
        return (pct, rem)
    }

    private func parseUsageMetrics(bodyText: String, bars: [[String: Any]]) -> (f5: Double, r5: Int64?, t5: String, fw: Double, rw: Int64?, tw: String) {
        var f5: Double? = nil
        var r5: Int64? = nil
        var t5 = "官方 /usage 同步"

        var fw: Double? = nil
        var rw: Int64? = nil
        var tw = "官方 /usage 同步"

        // Pass 1: Clean section-based parsing on rendered /usage text (supports zh-CN / zh-TW / en / ja)
        let norm = bodyText.replacingOccurrences(of: "\r\n", with: "\n")
        let curRange = norm.range(of: "当前用量") ?? norm.range(of: "目前用量") ?? norm.range(of: "Current usage", options: .caseInsensitive) ?? norm.range(of: "現在の使用量")
        let wkRange = norm.range(of: "每周限额") ?? norm.range(of: "每週限額") ?? norm.range(of: "Weekly limit", options: .caseInsensitive) ?? norm.range(of: "週間の上限")
        let promoRange = norm.range(of: "AI Ultra", options: .caseInsensitive) ?? norm.range(of: "升级") ?? norm.range(of: "Upgrade", options: .caseInsensitive)

        if let cStart = curRange?.lowerBound {
            let cEnd = wkRange?.lowerBound ?? promoRange?.lowerBound ?? norm.endIndex
            if cStart < cEnd {
                let sec5 = String(norm[cStart..<cEnd])
                if let p = extractFirstPercent(in: sec5) {
                    f5 = p.remaining
                    let rst = parseResetTimeMs(from: sec5)
                    r5 = rst.ms
                    t5 = rst.label != nil ? "已用 \(Int(p.pct.rounded()))% | 重置 \(rst.label!)" : "官方 /usage 已用 \(Int(p.pct.rounded()))%"
                }
            }
        }

        if let wStart = wkRange?.lowerBound {
            let wEnd = promoRange?.lowerBound ?? norm.endIndex
            if wStart < wEnd {
                let secW = String(norm[wStart..<wEnd])
                if let p = extractFirstPercent(in: secW) {
                    fw = p.remaining
                    let rst = parseResetTimeMs(from: secW)
                    rw = rst.ms
                    tw = rst.label != nil ? "已用 \(Int(p.pct.rounded()))% | 重置 \(rst.label!)" : "官方 /usage 已用 \(Int(p.pct.rounded()))%"
                }
            }
        }

        // Pass 2: Fallback to structured ARIA progress bars if section headings differed
        if f5 == nil || fw == nil {
            for bar in bars {
                guard let pct = (bar["pct"] as? NSNumber)?.doubleValue else { continue }
                let ctx = (bar["contextText"] as? String) ?? ""
                let lower = ctx.lowercased()
                let rem = convertBarPctToRemaining(pct: pct, context: ctx)
                if lower.contains("week") || lower.contains("周") || lower.contains("7") {
                    if fw == nil {
                        fw = rem
                        rw = parseResetTimeMs(from: ctx).ms
                    }
                } else if f5 == nil {
                    f5 = rem
                    r5 = parseResetTimeMs(from: ctx).ms
                }
            }
        }

        return (
            f5 ?? 1.0,
            r5,
            f5 != nil ? t5 : "官方 /usage 满额就绪",
            fw ?? 1.0,
            rw,
            fw != nil ? tw : "官方 /usage 满额就绪"
        )
    }

    private func saveQuotaJSON(signedIn: Bool, authExpired: Bool, email: String, f5: Double?, r5: Int64?, t5: String?, fw: Double?, rw: Int64?, tw: String?) {
        var dict: [String: Any] = [
            "signedIn": signedIn,
            "authExpired": authExpired,
            "accountEmail": email,
            "syncedAtMs": Int64(Date().timeIntervalSince1970 * 1000)
        ]
        if let f5 = f5 { dict["fiveHourFraction"] = f5 }
        if let r5 = r5 { dict["fiveHourResetMs"] = r5 }
        if let t5 = t5 { dict["fiveHourText"] = t5 }
        if let fw = fw { dict["weeklyFraction"] = fw }
        if let rw = rw { dict["weeklyResetMs"] = rw }
        if let tw = tw { dict["weeklyText"] = tw }

        try? FileManager.default.createDirectory(at: quotaOutputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: quotaOutputURL, options: .atomic)
        }
    }
}

// MARK: - Reactive State Store

final class HUDState: ObservableObject {
    static let shared = HUDState()

    let pluginDir: URL
    let settingsURL: URL
    let triggerSyncURL: URL
    let triggerLoginURL: URL
    let engineScriptURL: URL
    let geminiLogsDir: URL

    @Published var settings = HUDSettings()
    @Published var officialSignedIn: Bool = false
    @Published var officialAuthExpired: Bool = false
    @Published var officialEmail: String = ""
    @Published var officialSyncedAtMs: Int64? = nil
    @Published var syncStatusMessage: String = ""

    @Published var fiveHourItem = QuotaItem(fraction: 1.0, resetTimeMs: nil, source: "gemini_app_local", detail: nil)
    @Published var weeklyItem = QuotaItem(fraction: 1.0, resetTimeMs: nil, source: "gemini_app_local", detail: nil)
    @Published var todayAgg = UsageAgg(requests: 0, inputTokens: 0, cacheReadTokens: 0, outputTokens: 0, totalTokens: 0, costUsd: 0, avgTps: 0)
    @Published var rangeAgg = UsageAgg(requests: 0, inputTokens: 0, cacheReadTokens: 0, outputTokens: 0, totalTokens: 0, costUsd: 0, avgTps: 0)
    @Published var models: [ModelStat] = []
    @Published var selectedRange: String = "weekly_quota"
    @Published var geminiAppTurns: Int = 0
    @Published var isStreaming: Bool = false

    private var lastSettingsMtime: Date?
    private var isFetchingEngine = false

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.pluginDir = home.appendingPathComponent(".gemini/plugins/gemini-halo", isDirectory: true)
        self.settingsURL = pluginDir.appendingPathComponent("data/hud-settings.json")
        self.triggerSyncURL = pluginDir.appendingPathComponent("data/trigger-sync.flag")
        self.triggerLoginURL = pluginDir.appendingPathComponent("data/trigger-login.flag")
        self.engineScriptURL = pluginDir.appendingPathComponent("server/usage_engine.py")
        self.geminiLogsDir = home.appendingPathComponent("Library/Caches/com.google.GeminiMacOS/Logs", isDirectory: true)
        reloadSettingsFromDiskIfChanged(force: true)
        refreshFromEngine()
    }

    var primaryFraction: Double {
        switch settings.quotaWindow {
        case "5h": return fiveHourItem.fraction
        case "weekly": return weeklyItem.fraction
        default: return min(fiveHourItem.fraction, weeklyItem.fraction)
        }
    }

    var statusColor: Color {
        let pct = primaryFraction * 100.0
        if pct <= Double(settings.dangerPercent) {
            return Color(red: 0.96, green: 0.26, blue: 0.31)
        } else if pct <= Double(settings.warnPercent) {
            return Color(red: 0.95, green: 0.65, blue: 0.18)
        }
        return Color(red: 0.18, green: 0.80, blue: 0.56)
    }

    func beamColors() -> [Color] {
        switch settings.beamPalette {
        case "aurora":
            return [.clear, Color(red: 0.06, green: 0.82, blue: 0.58), Color(red: 0.02, green: 0.71, blue: 0.88), Color(red: 0.42, green: 0.38, blue: 0.96), .clear]
        case "colorful":
            return [Color.orange, Color.red, Color.pink, Color.purple, Color.blue, Color.mint, Color.orange]
        case "neon":
            return [.clear, Color(red: 0.0, green: 0.96, blue: 0.83), Color(red: 0.95, green: 0.35, blue: 0.71), Color(red: 0.99, green: 0.89, blue: 0.25), .clear]
        case "silver":
            return [.clear, Color.white.opacity(0.95), Color(white: 0.68), .clear]
        case "quota":
            return [.clear, statusColor, Color.white.opacity(0.9), statusColor, .clear]
        default:
            return [.clear, Color(red: 0.26, green: 0.52, blue: 0.96), Color(red: 0.61, green: 0.45, blue: 0.88), Color(red: 0.85, green: 0.40, blue: 0.48), .clear]
        }
    }

    func checkExternalFlags() {
        let fm = FileManager.default
        if fm.fileExists(atPath: triggerLoginURL.path) {
            try? fm.removeItem(at: triggerLoginURL)
            OfficialUsageSyncController.shared.openOneTimeLoginWindow()
        }
        if fm.fileExists(atPath: triggerSyncURL.path) {
            try? fm.removeItem(at: triggerSyncURL)
            OfficialUsageSyncController.shared.triggerSilentSync()
        }
    }

    func reloadSettingsFromDiskIfChanged(force: Bool = false) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: settingsURL.path),
              let mtime = attrs[.modificationDate] as? Date else { return }
        if !force, let prev = lastSettingsMtime, prev == mtime { return }
        lastSettingsMtime = mtime
        if let data = try? Data(contentsOf: settingsURL),
           let decoded = try? JSONDecoder().decode(HUDSettings.self, from: data) {
            if decoded != self.settings {
                self.settings = decoded
                NotificationCenter.default.post(name: .hudSettingsDidChange, object: nil)
            }
        }
    }

    func saveSettings(_ mutate: (inout HUDSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        self.settings = copy
        try? FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(copy) {
            try? data.write(to: settingsURL, options: .atomic)
            lastSettingsMtime = (try? FileManager.default.attributesOfItem(atPath: settingsURL.path)[.modificationDate] as? Date)
        }
        NotificationCenter.default.post(name: .hudSettingsDidChange, object: nil)
        refreshFromEngine()
    }

    func quickPollGeminiStreamingLog() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: geminiLogsDir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return }
        let diagFiles = files.filter { $0.lastPathComponent.hasPrefix("diagnostic") && $0.pathExtension == "log" }
        guard let latest = diagFiles.max(by: {
            let d1 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let d2 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return d1 < d2
        }) else { return }

        guard let fh = try? FileHandle(forReadingFrom: latest) else { return }
        defer { try? fh.close() }
        let end = (try? fh.seekToEnd()) ?? 0
        let readLen: UInt64 = min(end, 12_288)
        try? fh.seek(toOffset: end - readLen)
        guard let tailData = try? fh.readToEnd(),
              let tailStr = String(data: tailData, encoding: .utf8) else { return }

        var lastStartIdx = -1
        var lastFinishIdx = -1
        let lines = tailStr.components(separatedBy: "\n")
        for (i, line) in lines.enumerated() {
            if line.contains("ChatMessageSender.swift sendChatMessage") || (line.contains("openTurn(") && line.contains("finishSending")) || line.contains("addStreamingConversation") {
                lastStartIdx = i
            } else if line.contains("isMessageTreeCompleted=true") || line.contains("ClientGenerateResponseStream.endOfData") || line.contains("cancelActiveStream") {
                lastFinishIdx = i
            }
        }

        let modDate = (try? latest.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let recentlyTouched = Date().timeIntervalSince(modDate) < 45.0
        let liveNow = recentlyTouched && (lastStartIdx > lastFinishIdx)
        if liveNow != self.isStreaming {
            let wasStreaming = self.isStreaming
            self.isStreaming = liveNow
            if wasStreaming && !liveNow {
                refreshFromEngine()
                // Also silently re-sync official /usage 3s after a Gemini.app turn completes!
                if self.officialSignedIn {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                        OfficialUsageSyncController.shared.triggerSilentSync()
                    }
                }
            }
        }
    }

    func refreshFromEngine() {
        guard !isFetchingEngine else { return }
        isFetchingEngine = true
        let scriptPath = engineScriptURL.path
        let rk = selectedRange

        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer { DispatchQueue.main.async { self?.isFetchingEngine = false } }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = [scriptPath, rk]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                guard let snap = try? JSONDecoder().decode(EngineSnapshot.self, from: data) else { return }
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.officialSignedIn = snap.quotas.signedIn
                    self.officialAuthExpired = snap.quotas.authExpired
                    self.officialEmail = snap.quotas.accountEmail ?? ""
                    self.officialSyncedAtMs = snap.quotas.syncedAtMs
                    self.fiveHourItem = snap.quotas.fiveHour
                    self.weeklyItem = snap.quotas.weekly
                    self.todayAgg = snap.today
                    self.rangeAgg = snap.rangeSummary
                    self.models = snap.models
                    self.geminiAppTurns = snap.geminiAppTurnCount
                    if snap.isGeminiAppStreaming {
                        self.isStreaming = true
                    }
                }
            } catch {}
        }
    }
}

extension Notification.Name {
    static let hudSettingsDidChange = Notification.Name("GeminiHaloHUDSettingsChanged")
}

// MARK: - SwiftUI Views: Border Beam Overlay & Attached Quota Ring Pill

struct BorderBeamOverlayView: View {
    @ObservedObject var state: HUDState

    var body: some View {
        let mode = state.settings.beamMode
        let shouldRotate = (mode == "always") || (mode == "streaming" && state.isStreaming)
        let showStatic = (mode == "static_halo") || (mode == "streaming" && !state.isStreaming)
        let radius = CGFloat(state.settings.beamRegion == "composer" ? 24.0 : state.settings.windowCornerRadius)
        let lw = CGFloat(state.settings.beamLineWidth)

        ZStack {
            if mode != "off" && showStatic {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(state.statusColor.opacity(0.48), lineWidth: max(1.2, lw * 0.65))
                    .padding(1.5)
            }
            if mode != "off" && shouldRotate {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldRotate)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let angle = Angle.degrees((t * 135.0).truncatingRemainder(dividingBy: 360.0))
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            AngularGradient(
                                gradient: Gradient(colors: state.beamColors()),
                                center: .center,
                                angle: angle
                            ),
                            lineWidth: lw
                        )
                        .shadow(color: state.statusColor.opacity(0.35), radius: 5)
                        .padding(1.5)
                }
            }
        }
        .background(Color.clear)
    }
}

struct AttachedQuotaPillView: View {
    @ObservedObject var state: HUDState
    var onClick: () -> Void

    private var ringDiameter: CGFloat {
        switch state.settings.ringSize {
        case "small": return 18
        case "large": return 30
        default: return 23
        }
    }

    var body: some View {
        let frac = max(0.02, min(1.0, state.primaryFraction))
        let pct = Int((state.primaryFraction * 100.0).rounded())
        let display = state.settings.badgeDisplay

        Button(action: onClick) {
            HStack(spacing: 6) {
                ZStack {
                    Circle()
                        .stroke(Color.primary.opacity(0.16), lineWidth: ringDiameter >= 28 ? 3.4 : 2.6)
                    Circle()
                        .trim(from: 0, to: CGFloat(frac))
                        .stroke(state.statusColor, style: StrokeStyle(lineWidth: ringDiameter >= 28 ? 3.4 : 2.6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    if state.isStreaming {
                        Circle()
                            .fill(state.statusColor)
                            .frame(width: 5, height: 5)
                    } else if !state.officialSignedIn && state.fiveHourItem.source == "gemini_app_local" {
                        Text("?")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundColor(.orange)
                    } else if ringDiameter >= 28 {
                        Text("\(pct)")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                    }
                }
                .frame(width: ringDiameter, height: ringDiameter)

                if display != "ring_only" {
                    Text(state.officialSignedIn || state.fiveHourItem.source == "manual" ? "\(pct)%" : "待绑定")
                        .font(.system(size: ringDiameter >= 28 ? 12.5 : 11.5, weight: .bold, design: .rounded))
                        .foregroundColor(.primary)
                }
                if display == "ring_quota_cost" {
                    Text("|")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary.opacity(0.5))
                    Text(Fmt.usd(state.todayAgg.costUsd))
                        .font(.system(size: ringDiameter >= 28 ? 12 : 11, weight: .semibold, design: .rounded))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, display == "ring_only" ? 5 : 9)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(
                        Capsule()
                            .strokeBorder(state.statusColor.opacity(0.45), lineWidth: 0.9)
                    )
            )
        }
        .buttonStyle(.plain)
        .help("点击查看 Gemini.app 官方真实余额、同步 /usage 或定制贴边 UI")
    }
}

// MARK: - Attached Liquid Glass Inspector & Customizer Popover

struct HUDPopoverControlView: View {
    @ObservedObject var state: HUDState
    @State private var tab: String = "usage" // usage | ui | sync
    @State private var manual5hInput: Double = 90
    @State private var manualWkInput: Double = 85

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("✦ Gemini Halo")
                    .font(.system(size: 13.5, weight: .bold))
                Spacer()
                Picker("", selection: $tab) {
                    Text("额度与花费").tag("usage")
                    Text("贴边 UI").tag("ui")
                    Text("官方同步").tag("sync")
                }
                .pickerStyle(.segmented)
                .frame(width: 210)
            }

            Divider().opacity(0.45)

            if tab == "usage" {
                usageTabView
            } else if tab == "ui" {
                uiCustomizeTabView
            } else {
                officialSyncTabView
            }
        }
        .padding(14)
        .frame(width: 382)
        .onAppear {
            manual5hInput = (state.fiveHourItem.fraction * 100.0).rounded()
            manualWkInput = (state.weeklyItem.fraction * 100.0).rounded()
            state.refreshFromEngine()
        }
    }

    private var usageTabView: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Sync Banner if not yet bound to official /usage
            if !state.officialSignedIn || state.officialAuthExpired {
                HStack(spacing: 8) {
                    Image(systemName: "person.badge.key.fill")
                        .foregroundColor(.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.officialAuthExpired ? "官方 /usage 登录态已过期" : "尚未绑定官方 /usage 真实配额")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("点右侧登录一次后自动关窗，即可静默同步真实余额")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("立即绑定") {
                        OfficialUsageSyncController.shared.openOneTimeLoginWindow()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(9)
                .background(RoundedRectangle(cornerRadius: 11).fill(Color.orange.opacity(0.12)))
            } else {
                HStack {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("官方 /usage 已绑定" + (state.officialEmail.isEmpty ? "" : " (\(state.officialEmail))") + " | " + Fmt.relativeSync(state.officialSyncedAtMs))
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        OfficialUsageSyncController.shared.triggerSilentSync()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("立即后台静默刷新 gemini.google.com/usage")
                }
            }

            HStack(spacing: 8) {
                quotaMiniCard(title: "Gemini 5h 余额", item: state.fiveHourItem)
                quotaMiniCard(title: "Gemini 周余额", item: state.weeklyItem)
            }

            HStack(spacing: 5) {
                ForEach([("weekly_quota", "本轮周期"), ("today", "今天"), ("24h", "24h"), ("30d", "30天"), ("all", "全部")], id: \.0) { item in
                    Button(item.1) {
                        state.selectedRange = item.0
                        state.refreshFromEngine()
                    }
                    .buttonStyle(.bordered)
                    .tint(state.selectedRange == item.0 ? .accentColor : .secondary)
                    .controlSize(.mini)
                }
                Spacer()
                Text("纯 Gemini.app 共 \(state.geminiAppTurns) 轮")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 8) {
                statBox(title: "今日 Gemini.app 花费", val: Fmt.usd(state.todayAgg.costUsd), sub: "\(state.todayAgg.requests) 轮 | \(Fmt.tok(state.todayAgg.totalTokens)) tok")
                statBox(title: "选定周期花费", val: Fmt.usd(state.rangeAgg.costUsd), sub: "\(state.rangeAgg.requests) 轮 | \(Fmt.tok(state.rangeAgg.totalTokens)) tok")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Gemini.app 模式调用分布 (已剔除 Antigravity)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.secondary)

                if state.models.isEmpty {
                    Text("当前周期暂无官方 Gemini.app 对话记录")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(state.models.prefix(4)) { m in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(m.model)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(m.requests)轮 | \(Fmt.tok(m.tokens)) | \(String(format: "%.0f", m.avgTps)) tok/s | \(Fmt.usd(m.costUsd))")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                            GeometryReader { geo in
                                let total = max(1, state.rangeAgg.totalTokens)
                                let ratio = CGFloat(m.tokens) / CGFloat(total)
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color.accentColor.opacity(0.75))
                                    .frame(width: max(6, geo.size.width * ratio), height: 4)
                            }
                            .frame(height: 4)
                        }
                    }
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.045)))
        }
    }

    private var uiCustomizeTabView: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle("启用官方 Gemini.app 窗口贴边 HUD", isOn: Binding(
                get: { state.settings.hudEnabled },
                set: { v in state.saveSettings { $0.hudEnabled = v } }
            ))
            .font(.system(size: 12, weight: .semibold))

            HStack {
                Text("圆环尺寸与展示")
                    .font(.system(size: 11.5))
                Spacer()
                Picker("", selection: Binding(
                    get: { state.settings.ringSize },
                    set: { v in state.saveSettings { $0.ringSize = v } }
                )) {
                    Text("小").tag("small")
                    Text("中").tag("medium")
                    Text("大").tag("large")
                }
                .pickerStyle(.segmented)
                .frame(width: 96)

                Picker("", selection: Binding(
                    get: { state.settings.badgeDisplay },
                    set: { v in state.saveSettings { $0.badgeDisplay = v } }
                )) {
                    Text("环+额+费").tag("ring_quota_cost")
                    Text("环+额度").tag("ring_quota")
                    Text("纯圆环").tag("ring_only")
                }
                .frame(width: 110)
            }

            HStack {
                Text("官方窗口贴合锚点")
                    .font(.system(size: 11.5))
                Spacer()
                Picker("", selection: Binding(
                    get: { state.settings.anchorPosition },
                    set: { v in state.saveSettings { $0.anchorPosition = v } }
                )) {
                    Text("标题栏右上").tag("titlebar_right")
                    Text("标题栏居中").tag("titlebar_center")
                    Text("底部输入区右").tag("composer_right")
                    Text("窗口右下角").tag("bottom_right")
                }
                .frame(width: 145)
            }

            HStack(spacing: 10) {
                Text("位置微调 X:\(Int(state.settings.offsetX))")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 82, alignment: .leading)
                Slider(value: Binding(
                    get: { state.settings.offsetX },
                    set: { v in state.saveSettings { $0.offsetX = v } }
                ), in: -160...120, step: 2)

                Text("Y:\(Int(state.settings.offsetY))")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 44, alignment: .leading)
                Slider(value: Binding(
                    get: { state.settings.offsetY },
                    set: { v in state.saveSettings { $0.offsetY = v } }
                ), in: -60...80, step: 2)
            }

            Divider().opacity(0.4)

            HStack {
                Text("6 套边框流光模式")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Picker("", selection: Binding(
                    get: { state.settings.beamMode },
                    set: { v in state.saveSettings { $0.beamMode = v } }
                )) {
                    Text("生成时流光").tag("streaming")
                    Text("常驻流光").tag("always")
                    Text("静态色框").tag("static_halo")
                    Text("关闭").tag("off")
                }
                .frame(width: 135)
            }

            HStack {
                Text("流光色板与部位")
                    .font(.system(size: 11.5))
                Spacer()
                Picker("", selection: Binding(
                    get: { state.settings.beamPalette },
                    set: { v in state.saveSettings { $0.beamPalette = v } }
                )) {
                    Text("Gemini 蓝紫").tag("gemini")
                    Text("北极光翠蓝").tag("aurora")
                    Text("全彩光谱").tag("colorful")
                    Text("赛博霓虹").tag("neon")
                    Text("液态流银").tag("silver")
                    Text("跟随额度色").tag("quota")
                }
                .frame(width: 122)

                Picker("", selection: Binding(
                    get: { state.settings.beamRegion },
                    set: { v in state.saveSettings { $0.beamRegion = v } }
                )) {
                    Text("整窗边缘").tag("window")
                    Text("输入区光带").tag("composer")
                }
                .frame(width: 102)
            }

            HStack(spacing: 10) {
                Text("琥珀黄 ≤\(state.settings.warnPercent)%")
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
                    .frame(width: 82, alignment: .leading)
                Slider(value: Binding(
                    get: { Double(state.settings.warnPercent) },
                    set: { v in state.saveSettings { $0.warnPercent = Int(v) } }
                ), in: 10...50, step: 1)

                Text("红 ≤\(state.settings.dangerPercent)%")
                    .font(.system(size: 11))
                    .foregroundColor(.red)
                    .frame(width: 62, alignment: .leading)
                Slider(value: Binding(
                    get: { Double(state.settings.dangerPercent) },
                    set: { v in state.saveSettings { $0.dangerPercent = Int(v) } }
                ), in: 2...25, step: 1)
            }
        }
    }

    private var officialSyncTabView: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Google 官方 /usage 消费者端配额同步")
                        .font(.system(size: 12, weight: .bold))
                    Spacer()
                    Text(state.officialSignedIn ? "已连接" : "未连接")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(state.officialSignedIn ? .green : .orange)
                }
                Text("首次点击「登录绑定」弹出小授权框登录 Google，进入 /usage 读取成功后自动关窗；此后每 \(state.settings.syncIntervalMinutes) 分钟及每次对话后后台无窗静默刷新。")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)

                HStack(spacing: 8) {
                    Button(state.officialSignedIn ? "重新打开授权窗" : "登录绑定官方 /usage") {
                        OfficialUsageSyncController.shared.openOneTimeLoginWindow()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("立即后台静默刷新") {
                        OfficialUsageSyncController.shared.triggerSilentSync()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if state.officialSignedIn {
                        Button("解绑") {
                            OfficialUsageSyncController.shared.signOutAndClearCookies()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if !state.syncStatusMessage.isEmpty {
                    Text(state.syncStatusMessage)
                        .font(.system(size: 10.5))
                        .foregroundColor(.accentColor)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.045)))

            HStack {
                Text("/usage 同步代理模式")
                    .font(.system(size: 11.5))
                Spacer()
                Picker("", selection: Binding(
                    get: { state.settings.proxyMode },
                    set: { v in
                        state.saveSettings { $0.proxyMode = v }
                        OfficialUsageSyncController.shared.applyProxyConfiguration(mode: v)
                    }
                )) {
                    Text("跟随系统 / TUN").tag("system")
                    Text("SOCKS5 127.0.0.1:1082").tag("socks5_1082")
                    Text("HTTP 127.0.0.1:1082").tag("http_1082")
                }
                .frame(width: 185)
            }

            HStack {
                Text("折算口径与光环窗口")
                    .font(.system(size: 11.5))
                Spacer()
                Picker("", selection: Binding(
                    get: { state.settings.pricingMode },
                    set: { v in state.saveSettings { $0.pricingMode = v } }
                )) {
                    Text("优惠价").tag("promo")
                    Text("标准价").tag("standard")
                }
                .frame(width: 90)

                Picker("", selection: Binding(
                    get: { state.settings.quotaWindow },
                    set: { v in state.saveSettings { $0.quotaWindow = v } }
                )) {
                    Text("自动较低").tag("auto")
                    Text("5H 窗口").tag("5h")
                    Text("周限额").tag("weekly")
                }
                .frame(width: 95)
            }

            Divider().opacity(0.4)

            HStack {
                Text("手动临时覆盖")
                    .font(.system(size: 11, weight: .medium))
                Text("5H:\(Int(manual5hInput))%")
                    .font(.system(size: 10.5, design: .monospaced))
                Slider(value: $manual5hInput, in: 0...100, step: 1)
                Text("周:\(Int(manualWkInput))%")
                    .font(.system(size: 10.5, design: .monospaced))
                Slider(value: $manualWkInput, in: 0...100, step: 1)
                Button("设") {
                    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
                    state.saveSettings {
                        $0.manual5hPercent = manual5hInput
                        $0.manualWeeklyPercent = manualWkInput
                        $0.manualUpdatedAtMs = nowMs
                    }
                }
                .controlSize(.mini)
                if state.settings.manualUpdatedAtMs != nil {
                    Button("清") {
                        state.saveSettings {
                            $0.manual5hPercent = nil
                            $0.manualWeeklyPercent = nil
                            $0.manualUpdatedAtMs = nil
                        }
                    }
                    .controlSize(.mini)
                }
            }
        }
    }

    private func quotaMiniCard(title: String, item: QuotaItem) -> some View {
        let pct = Int((item.fraction * 100.0).rounded())
        let c: Color = pct <= state.settings.dangerPercent ? .red : (pct <= state.settings.warnPercent ? .orange : Color(red: 0.18, green: 0.80, blue: 0.56))
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text("\(pct)%").font(.system(size: 13, weight: .bold, design: .rounded)).foregroundColor(c)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    Capsule().fill(c).frame(width: max(4, geo.size.width * CGFloat(max(0, min(1, item.fraction)))))
                }
            }
            .frame(height: 6)
            Text(Fmt.resetText(item)).font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1)
        }
        .padding(9)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.primary.opacity(0.045)))
    }

    private func statBox(title: String, val: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10.5)).foregroundColor(.secondary)
            Text(val).font(.system(size: 16, weight: .bold, design: .rounded))
            Text(sub).font(.system(size: 10)).foregroundColor(.secondary).lineLimit(1)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.primary.opacity(0.045)))
    }
}

// MARK: - Window Follower & Zero-Dock Accessory AppDelegate

final class HUDAppDelegate: NSObject, NSApplicationDelegate {
    private var beamPanel: NSPanel!
    private var badgePanel: NSPanel!
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?

    private var trackTimer: Timer?
    private var engineTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupEditMenuForAuthWindow()
        setupPanels()
        setupPopover()
        OfficialUsageSyncController.shared.onDismissPopover = { [weak self] in
            self?.popover.performClose(nil)
        }
        updateMenuBarIconVisibility()
        OfficialUsageSyncController.shared.startPeriodicSilentSync()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(onSettingsChanged),
            name: .hudSettingsDidChange,
            object: nil
        )

        trackTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tickWindowTracking()
        }
        engineTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            HUDState.shared.reloadSettingsFromDiskIfChanged()
            HUDState.shared.checkExternalFlags()
            HUDState.shared.quickPollGeminiStreamingLog()
            if Int(Date().timeIntervalSince1970 * 10) % 120 == 0 {
                HUDState.shared.refreshFromEngine()
            }
            self?.refreshMenuBarTitle()
        }
    }

    private func setupEditMenuForAuthWindow() {
        // Enables Cmd+C / Cmd+V password paste in the one-time Google sign-in window
        let mainMenu = NSMenu()
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        NSApp.mainMenu = mainMenu
    }

    private func setupPanels() {
        beamPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        beamPanel.isOpaque = false
        beamPanel.backgroundColor = .clear
        beamPanel.hasShadow = false
        beamPanel.ignoresMouseEvents = true
        beamPanel.level = .floating
        beamPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        beamPanel.contentView = NSHostingView(rootView: BorderBeamOverlayView(state: HUDState.shared))

        badgePanel = KeyableHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 148, height: 38),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        badgePanel.isOpaque = false
        badgePanel.backgroundColor = .clear
        badgePanel.hasShadow = true
        badgePanel.ignoresMouseEvents = false
        badgePanel.level = .floating
        badgePanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        badgePanel.contentView = NSHostingView(rootView: AttachedQuotaPillView(state: HUDState.shared, onClick: { [weak self] in
            self?.toggleAttachedPopover()
        }))
    }

    private func setupPopover() {
        popover.contentSize = NSSize(width: 382, height: 410)
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: HUDPopoverControlView(state: HUDState.shared))
    }

    @objc private func onSettingsChanged() {
        updateMenuBarIconVisibility()
        refreshMenuBarTitle()
        applyAppearance()
        OfficialUsageSyncController.shared.startPeriodicSilentSync()
    }

    private func applyAppearance() {
        let app: NSAppearance?
        switch HUDState.shared.settings.glassAppearance {
        case "light": app = NSAppearance(named: .aqua)
        case "dark": app = NSAppearance(named: .darkAqua)
        default: app = nil
        }
        badgePanel.appearance = app
        popover.appearance = app
    }

    private func updateMenuBarIconVisibility() {
        if HUDState.shared.settings.showMenuBarIcon {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                item.button?.target = self
                item.button?.action = #selector(onClickMenuBar(_:))
                item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
                statusItem = item
                refreshMenuBarTitle()
            }
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func refreshMenuBarTitle() {
        guard let btn = statusItem?.button else { return }
        if !HUDState.shared.officialSignedIn && HUDState.shared.fiveHourItem.source == "gemini_app_local" {
            btn.title = "✦ 待绑定"
        } else {
            let pct = Int((HUDState.shared.primaryFraction * 100.0).rounded())
            btn.title = "✦ \(pct)%"
        }
    }

    @objc private func onClickMenuBar(_ sender: AnyObject?) {
        guard let btn = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func toggleAttachedPopover() {
        guard let cv = badgePanel.contentView else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: cv.bounds, of: cv, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func findGeminiAppMainWindowFrame() -> NSRect? {
        let runningGemini = NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == "com.google.GeminiMacOS" && !$0.isHidden
        }
        guard let geminiApp = runningGemini else { return nil }
        let pid = geminiApp.processIdentifier

        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let keepVisible = (frontBundle == "com.google.GeminiMacOS") || popover.isShown || (frontBundle == "com.gemini-halo.hud")
        guard keepVisible else { return nil }

        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infoList = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else { return nil }

        let primaryScreenH = NSScreen.screens.first?.frame.height ?? 900.0
        var bestRect: NSRect?
        var bestArea: CGFloat = 0

        for entry in infoList {
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == 0 || layer == 3 || layer == 8,
                  let boundsDict = entry[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = boundsDict["X"],
                  let y = boundsDict["Y"],
                  let w = boundsDict["Width"],
                  let h = boundsDict["Height"],
                  w >= 300, h >= 120 else { continue }

            let area = w * h
            if area > bestArea {
                bestArea = area
                let appKitY = primaryScreenH - y - h
                bestRect = NSRect(x: x, y: appKitY, width: w, height: h)
            }
        }
        return bestRect
    }

    private func tickWindowTracking() {
        let s = HUDState.shared.settings
        guard s.hudEnabled, let winRect = findGeminiAppMainWindowFrame() else {
            if beamPanel.isVisible { beamPanel.orderOut(nil) }
            if badgePanel.isVisible && !popover.isShown { badgePanel.orderOut(nil) }
            return
        }

        if s.beamMode == "off" {
            if beamPanel.isVisible { beamPanel.orderOut(nil) }
        } else {
            let beamRect: NSRect
            if s.beamRegion == "composer" {
                let insetW = min(44.0, winRect.width * 0.06)
                beamRect = NSRect(
                    x: winRect.minX + insetW,
                    y: winRect.minY + 14.0,
                    width: max(220.0, winRect.width - insetW * 2.0),
                    height: min(76.0, winRect.height * 0.28)
                )
            } else {
                beamRect = winRect
            }
            if beamPanel.frame != beamRect {
                beamPanel.setFrame(beamRect, display: true)
            }
            if !beamPanel.isVisible {
                beamPanel.orderFrontRegardless()
            }
        }

        let fitting = badgePanel.contentView?.fittingSize ?? NSSize(width: 132, height: 34)
        let pw = max(36.0, fitting.width + 4.0)
        let ph = max(28.0, fitting.height + 2.0)

        var bx: CGFloat
        var by: CGFloat
        switch s.anchorPosition {
        case "titlebar_center":
            bx = winRect.midX - pw * 0.5 + CGFloat(s.offsetX)
            by = winRect.maxY - ph - CGFloat(s.offsetY)
        case "composer_right":
            bx = winRect.maxX - pw + CGFloat(s.offsetX)
            by = winRect.minY + 22.0 + CGFloat(s.offsetY)
        case "bottom_right":
            bx = winRect.maxX - pw + CGFloat(s.offsetX)
            by = winRect.minY + 6.0 + CGFloat(s.offsetY)
        default:
            bx = winRect.maxX - pw + CGFloat(s.offsetX)
            by = winRect.maxY - ph - CGFloat(s.offsetY)
        }

        let badgeRect = NSRect(x: bx.rounded(), y: by.rounded(), width: pw.rounded(), height: ph.rounded())
        if badgePanel.frame != badgeRect {
            badgePanel.setFrame(badgeRect, display: true)
        }
        if !badgePanel.isVisible {
            badgePanel.orderFrontRegardless()
        }
    }
}

@main
struct GeminiHaloHUDMain {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = HUDAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
