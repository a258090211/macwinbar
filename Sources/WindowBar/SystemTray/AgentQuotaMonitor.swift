import AppKit
import Foundation
import Security
import SwiftUI

// MARK: - Agent Quota Models

struct AgentQuotaWindow: Equatable, Identifiable {
    var id: String { label }
    let label: String
    let remainingPercent: Double   // 0 ... 100
    let resetsAt: Date?

    var shortResetText: String? {
        guard let resetsAt else { return nil }
        let diff = Int(resetsAt.timeIntervalSinceNow)
        if diff <= 0 { return "即将重置" }
        let days = diff / 86400
        let hours = (diff % 86400) / 3600
        let mins = (diff % 3600) / 60
        if days > 0 { return "\(days)天" }
        if hours > 0 { return "\(hours)h" }
        return "\(max(1, mins))m"
    }

    var resetCountdownText: String? {
        guard let resetsAt else { return nil }
        let diff = Int(resetsAt.timeIntervalSinceNow)
        if diff <= 0 { return "即将重置" }
        let days = diff / 86400
        let hours = (diff % 86400) / 3600
        let mins = (diff % 3600) / 60
        let cal = Calendar.current
        let dateStr = String(
            format: "%d/%d %02d:%02d",
            cal.component(.month, from: resetsAt),
            cal.component(.day, from: resetsAt),
            cal.component(.hour, from: resetsAt),
            cal.component(.minute, from: resetsAt)
        )
        if days > 0 { return "\(dateStr) · \(days)天\(hours)h后重置" }
        if hours > 0 { return "\(dateStr) · \(hours)h\(mins)m后重置" }
        return "\(max(1, mins))分钟后重置"
    }
}

struct AgentQuotaCard: Identifiable, Equatable {
    let id: String
    let name: String
    let barLabel: String           // Short explicit name shown on bottom taskbar (e.g. "Codex", "DS", "AGY")
    let symbolName: String
    let planLabel: String?
    let windows: [AgentQuotaWindow]
    let balanceText: String?       // e.g. "¥42.50" or "44.4K"
    let balanceSubtext: String?    // e.g. "充值 ¥40.00 · 赠送 ¥2.50"
    let isHealthy: Bool
    let detailNote: String?
    let updatedAt: Date?

    var primary: AgentQuotaWindow? { windows.first }

    var headlineWindow: AgentQuotaWindow? {
        windows.min { $0.remainingPercent < $1.remainingPercent }
    }

    var headlineRemainingPercent: Double? {
        headlineWindow?.remainingPercent
    }
}

// MARK: - Bottom Taskbar Quota Cell Model

struct TrayAgentQuotaCell: Equatable {
    enum Alert: Equatable { case normal, warning, critical }
    let label: String
    let value: String
    let alert: Alert
}

enum AgentQuotaTrayFormatter {
    static func cells(from cards: [AgentQuotaCard]) -> [TrayAgentQuotaCell] {
        var result: [TrayAgentQuotaCell] = []
        for card in cards {
            if let win = card.headlineWindow {
                let pct = win.remainingPercent
                let alert: TrayAgentQuotaCell.Alert = pct <= 15 ? .critical : (pct <= 35 ? .warning : .normal)
                let base = "\(Int(round(pct)))%"
                let val = win.shortResetText.map { "\(base)·\($0)" } ?? base
                result.append(TrayAgentQuotaCell(
                    label: card.barLabel,
                    value: val,
                    alert: alert
                ))
            } else if let bal = card.balanceText, !bal.isEmpty {
                let alert: TrayAgentQuotaCell.Alert = card.isHealthy ? .normal : .warning
                result.append(TrayAgentQuotaCell(
                    label: card.barLabel,
                    value: bal,
                    alert: alert
                ))
            }
        }
        return result
    }

    static func preferredWidth(cells: [TrayAgentQuotaCell], compact: Bool) -> CGFloat {
        guard !cells.isEmpty else { return compact ? 28 : 30 }
        if compact {
            let first = cells[0]
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            let w = ceil(("\(first.label) \(first.value)" as NSString).size(withAttributes: [.font: font]).width)
            return min(104, max(44, w + 12))
        }
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let lblFont = NSFont.systemFont(ofSize: 8.5, weight: .medium)
        let cellGap: CGFloat = 10
        var total: CGFloat = 12
        for (idx, cell) in cells.enumerated() {
            if idx > 0 { total += cellGap }
            let lw = ceil((cell.label as NSString).size(withAttributes: [.font: lblFont]).width)
            let vw = ceil((cell.value as NSString).size(withAttributes: [.font: valFont]).width)
            total += max(36, max(lw, vw))
        }
        return min(260, max(54, ceil(total)))
    }
}

// MARK: - Keychain Helper for DeepSeek API Key

enum DeepSeekKeychain {
    private static let service = "local.fengmiao.WindowBar.deepseek"
    private static let account = "api-key"

    static func loadKey() -> String? {
        if let env = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            return nil
        }
        return key
    }

    static func saveKey(_ key: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return false }
        deleteKey()
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data
        ]
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    static func deleteKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Pure Parsers (Unit-Tested)

struct CodexParsedSnapshot {
    var plan: String?
    var primary: AgentQuotaWindow?
    var secondary: AgentQuotaWindow?
    var credits: String?
    var totalTokens: Int
    var updatedAt: Date?
}

struct AntigravityParsedTranscript {
    var model: String?
    var inputTokens: Int
    var cacheReadTokens: Int
    var outputTokens: Int
    var toolCalls: Int
    var plannerTurns: Int
}

struct DeepSeekBalanceSnapshot: Equatable {
    let isAvailable: Bool
    let currency: String
    let totalBalance: String
    let grantedBalance: String
    let toppedUpBalance: String

    var currencySymbol: String {
        switch currency.uppercased() {
        case "CNY", "RMB": return "¥"
        case "USD": return "$"
        default: return "\(currency) "
        }
    }

    var formattedTotal: String {
        "\(currencySymbol)\(totalBalance)"
    }
}

enum AgentQuotaParser {
    static func parseCodexRateLimits(lines: [String], fallbackDate: Date? = nil) -> CodexParsedSnapshot? {
        var totalTokens = 0
        for raw in lines.reversed() {
            guard raw.contains("token_count"),
                  let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any],
                  (payload["type"] as? String) == "token_count" else { continue }

            if totalTokens == 0,
               let info = payload["info"] as? [String: Any],
               let total = info["total_token_usage"] as? [String: Any] {
                totalTokens = (total["total_tokens"] as? Int) ?? 0
            }

            guard let rl = payload["rate_limits"] as? [String: Any] else { continue }
            let plan = rl["plan_type"] as? String
            let primary = parseCodexWindow(rl["primary"] as? [String: Any], defaultLabel: "主窗口")
            let secondary = parseCodexWindow(rl["secondary"] as? [String: Any], defaultLabel: "周额度")
            var creditsStr: String? = nil
            if let credits = rl["credits"] as? [String: Any],
               (credits["has_credits"] as? Bool) == true,
               let bal = credits["balance"] as? String,
               let num = Double(bal) {
                creditsStr = num >= 1000 ? String(format: "%.1fK", num / 1000.0) : String(format: "%.2f", num)
            }
            var ts = fallbackDate
            if let tsStr = obj["timestamp"] as? String {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let parsed = iso.date(from: tsStr) { ts = parsed }
            }
            return CodexParsedSnapshot(
                plan: plan,
                primary: primary,
                secondary: secondary,
                credits: creditsStr,
                totalTokens: totalTokens,
                updatedAt: ts
            )
        }
        return nil
    }

    private static func parseCodexWindow(_ dict: [String: Any]?, defaultLabel: String) -> AgentQuotaWindow? {
        guard let dict, let used = dict["used_percent"] as? Double else { return nil }
        let remaining = max(0, min(100, 100.0 - used))
        let windowMins = dict["window_minutes"] as? Int ?? 0
        let label: String
        if windowMins >= 10000 {
            label = "周额度 (7d)"
        } else if windowMins >= 1440 {
            label = "\(windowMins / 1440)天窗口"
        } else if windowMins >= 60 {
            label = "\(windowMins / 60)小时窗口"
        } else {
            label = defaultLabel
        }
        var resetDate: Date? = nil
        if let epoch = dict["resets_at"] as? Double, epoch > 0 {
            resetDate = Date(timeIntervalSince1970: epoch)
        } else if let epochInt = dict["resets_at"] as? Int, epochInt > 0 {
            resetDate = Date(timeIntervalSince1970: TimeInterval(epochInt))
        }
        return AgentQuotaWindow(label: label, remainingPercent: remaining, resetsAt: resetDate)
    }

    static func parseAntigravityTranscript(lines: [String]) -> AntigravityParsedTranscript {
        var model: String? = nil
        var inputTokens = 0
        var cacheReadTokens = 0
        var outputTokens = 0
        var toolCalls = 0
        var plannerTurns = 0
        for raw in lines {
            guard raw.contains("PLANNER_RESPONSE"),
                  let data = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["type"] as? String) == "PLANNER_RESPONSE" else { continue }
            plannerTurns += 1
            if let m = obj["model"] as? String, !m.isEmpty { model = m }
            inputTokens += (obj["input_tokens"] as? Int) ?? 0
            cacheReadTokens += (obj["cache_read_tokens"] as? Int) ?? 0
            outputTokens += (obj["output_tokens"] as? Int) ?? 0
            if let calls = obj["tool_calls"] as? [Any] { toolCalls += calls.count }
        }
        return AntigravityParsedTranscript(
            model: model,
            inputTokens: inputTokens,
            cacheReadTokens: cacheReadTokens,
            outputTokens: outputTokens,
            toolCalls: toolCalls,
            plannerTurns: plannerTurns
        )
    }

    /// Parses official `agy usage --json` output into per-group quota windows.
    static func parseAntigravityUsageJSON(_ data: Data) -> [AgentQuotaWindow] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cmd = root["command"] as? [String: Any],
              let cmdData = cmd["data"] as? [String: Any],
              let groups = cmdData["groups"] as? [[String: Any]] else { return [] }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var windows: [AgentQuotaWindow] = []
        for group in groups {
            let rawGroupName = (group["name"] as? String) ?? ""
            let shortGroup: String
            if rawGroupName.localizedCaseInsensitiveContains("gemini") {
                shortGroup = "Gemini"
            } else if rawGroupName.localizedCaseInsensitiveContains("claude") {
                shortGroup = "Claude/GPT"
            } else {
                shortGroup = rawGroupName
            }

            guard let buckets = group["buckets"] as? [[String: Any]] else { continue }
            for bucket in buckets {
                let fraction: Double?
                if let f = bucket["remaining_fraction"] as? Double {
                    fraction = f
                } else if let i = bucket["remaining_fraction"] as? Int {
                    fraction = Double(i)
                } else {
                    fraction = nil
                }
                guard let fraction else { continue }
                let winCode = (bucket["window"] as? String) ?? ""
                let winLabel = winCode == "5h" ? "5h" : (winCode == "weekly" ? "周额度" : ((bucket["name"] as? String) ?? winCode))
                let label = shortGroup.isEmpty ? winLabel : "\(shortGroup) · \(winLabel)"
                var resetDate: Date? = nil
                if let resetStr = bucket["reset_time"] as? String, !resetStr.isEmpty {
                    resetDate = isoFrac.date(from: resetStr) ?? iso.date(from: resetStr)
                }
                windows.append(AgentQuotaWindow(
                    label: label,
                    remainingPercent: max(0, min(100, fraction * 100.0)),
                    resetsAt: resetDate
                ))
            }
        }
        return windows
    }

    static func parseDeepSeekBalance(_ data: Data) -> DeepSeekBalanceSnapshot? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let available = (obj["is_available"] as? Bool) ?? false
        guard let infos = obj["balance_infos"] as? [[String: Any]], !infos.isEmpty else { return nil }
        let chosen = infos.first(where: { ($0["currency"] as? String)?.uppercased() == "CNY" }) ?? infos[0]
        return DeepSeekBalanceSnapshot(
            isAvailable: available,
            currency: (chosen["currency"] as? String) ?? "CNY",
            totalBalance: (chosen["total_balance"] as? String) ?? "0.00",
            grantedBalance: (chosen["granted_balance"] as? String) ?? "0.00",
            toppedUpBalance: (chosen["topped_up_balance"] as? String) ?? "0.00"
        )
    }

    static func parseCustomQuotaJSON(_ data: Data, fallbackID: String, mtime: Date?) -> AgentQuotaCard? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = obj["name"] as? String, !name.isEmpty else { return nil }
        let id = (obj["id"] as? String) ?? "custom-\(fallbackID)"
        let barLabel = (obj["barLabel"] as? String) ?? String(name.prefix(6))
        let plan = obj["plan"] as? String
        let note = obj["note"] as? String
        let balance = (obj["balance"] as? String) ?? (obj["credits"] as? String)
        let symbol = (obj["symbol"] as? String) ?? "cpu"

        func parseWin(_ dict: [String: Any]?, fallback: String) -> AgentQuotaWindow? {
            guard let dict else { return nil }
            let pct: Double?
            if let rem = dict["remainingPercent"] as? Double {
                pct = rem
            } else if let used = dict["usedPercent"] as? Double {
                pct = 100.0 - used
            } else {
                pct = nil
            }
            guard let pct else { return nil }
            let label = (dict["label"] as? String) ?? fallback
            let resetEpoch = (dict["resetsAt"] as? Double) ?? (dict["resetsAt"] as? Int).map(Double.init)
            let reset = resetEpoch.map { Date(timeIntervalSince1970: $0) }
            return AgentQuotaWindow(label: label, remainingPercent: max(0, min(100, pct)), resetsAt: reset)
        }

        var wins: [AgentQuotaWindow] = []
        if let p = parseWin(obj["primary"] as? [String: Any], fallback: "主额度") { wins.append(p) }
        if let s = parseWin(obj["secondary"] as? [String: Any], fallback: "周额度") { wins.append(s) }
        return AgentQuotaCard(
            id: id,
            name: name,
            barLabel: barLabel,
            symbolName: symbol,
            planLabel: plan,
            windows: wins,
            balanceText: balance,
            balanceSubtext: nil,
            isHealthy: true,
            detailNote: note,
            updatedAt: mtime
        )
    }
}

// MARK: - Native Agent Quota Store

final class AgentQuotaStore: ObservableObject {
    static let shared = AgentQuotaStore()

    @Published private(set) var cards: [AgentQuotaCard] = []
    @Published private(set) var lastUpdated: Date = Date()
    @Published private(set) var hasDeepSeekKey: Bool = false
    @Published private(set) var deepSeekError: String? = nil

    private let queue = DispatchQueue(label: "windowbar.agentquota.scan", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var started = false
    private var lastDeepSeekFetch: Date = .distantPast
    private var cachedDeepSeek: DeepSeekBalanceSnapshot? = nil
    private var lastAGYFetch: Date = .distantPast
    private var cachedAGYWindows: [AgentQuotaWindow] = []

    let customQuotaDirectory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("WindowBar/agent-quota", isDirectory: true)
    }()

    private init() {
        self.hasDeepSeekKey = DeepSeekKeychain.loadKey() != nil
        start()
    }

    func start() {
        guard !started else { return }
        started = true
        refreshNow(forceNetwork: true)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 25, repeating: .seconds(30), leeway: .seconds(3))
        t.setEventHandler { [weak self] in
            self?.scanAll(forceNetwork: false)
        }
        t.resume()
        timer = t
    }

    func refreshNow(forceNetwork: Bool = true) {
        queue.async { [weak self] in
            self?.scanAll(forceNetwork: forceNetwork)
        }
    }

    func saveDeepSeekAPIKey(_ key: String) -> Bool {
        let ok = DeepSeekKeychain.saveKey(key)
        DispatchQueue.main.async {
            self.hasDeepSeekKey = DeepSeekKeychain.loadKey() != nil
            self.deepSeekError = nil
        }
        if ok { refreshNow(forceNetwork: true) }
        return ok
    }

    func removeDeepSeekAPIKey() {
        DeepSeekKeychain.deleteKey()
        cachedDeepSeek = nil
        lastDeepSeekFetch = .distantPast
        DispatchQueue.main.async {
            self.hasDeepSeekKey = DeepSeekKeychain.loadKey() != nil
            self.deepSeekError = nil
        }
        refreshNow(forceNetwork: false)
    }

    func openCustomQuotaDirectory() {
        try? FileManager.default.createDirectory(at: customQuotaDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(customQuotaDirectory)
    }

    var tooltipSummary: String {
        let lines = cards.compactMap { card -> String? in
            if let pct = card.headlineRemainingPercent {
                let extra = card.primary?.resetCountdownText.map { "（\($0)）" } ?? ""
                return "\(card.name)：余 \(Int(round(pct)))%\(extra)"
            }
            if let bal = card.balanceText {
                return "\(card.name)：余额 \(bal)"
            }
            return "\(card.name)：\(card.detailNote ?? "未配置配额")"
        }
        return "Agent 余量监控\n" + (lines.isEmpty ? "点击查看详情" : lines.joined(separator: "\n"))
    }

    private func scanAll(forceNetwork: Bool) {
        var result: [AgentQuotaCard] = []
        let customCards = scanCustomDropIns()
        let customByID = Dictionary(customCards.map { ($0.id.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })

        if let codex = scanCodex() {
            result.append(codex)
        }
        if let agy = scanAntigravity(forceRefresh: forceNetwork, customOverride: customByID["antigravity"] ?? customByID["custom-antigravity"]) {
            result.append(agy)
        }
        result.append(scanDeepSeek(forceNetwork: forceNetwork))

        for card in customCards where card.id.lowercased() != "antigravity" && card.id.lowercased() != "custom-antigravity" {
            result.append(card)
        }

        let hasKey = DeepSeekKeychain.loadKey() != nil
        DispatchQueue.main.async {
            self.hasDeepSeekKey = hasKey
            self.cards = result
            self.lastUpdated = Date()
        }
    }

    private func scanCodex() -> AgentQuotaCard? {
        let fm = FileManager.default
        let sessionsRoot = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/sessions")
        guard fm.fileExists(atPath: sessionsRoot.path) else { return nil }

        let now = Date()
        var recentFiles: [(url: URL, mtime: Date)] = []
        if let enumerator = fm.enumerator(
            at: sessionsRoot,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "jsonl" else { continue }
                let vals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard vals?.isRegularFile == true, let mtime = vals?.contentModificationDate else { continue }
                if now.timeIntervalSince(mtime) <= 14 * 86400 {
                    recentFiles.append((fileURL, mtime))
                }
            }
        }
        recentFiles.sort { $0.mtime > $1.mtime }

        var latestSnap: CodexParsedSnapshot? = nil
        for entry in recentFiles.prefix(6) {
            let lines = Self.readTailLines(url: entry.url, maxBytes: 96_000)
            if let parsed = AgentQuotaParser.parseCodexRateLimits(lines: lines, fallbackDate: entry.mtime),
               parsed.primary != nil {
                latestSnap = parsed
                break
            }
        }

        var codexWindows: [AgentQuotaWindow] = []
        if let p = latestSnap?.primary { codexWindows.append(p) }
        if let s = latestSnap?.secondary { codexWindows.append(s) }
        return AgentQuotaCard(
            id: "codex",
            name: "Codex",
            barLabel: "Codex",
            symbolName: "terminal.fill",
            planLabel: latestSnap?.plan?.uppercased(),
            windows: codexWindows,
            balanceText: latestSnap?.credits.map { "Credits \($0)" },
            balanceSubtext: nil,
            isHealthy: (latestSnap?.primary?.remainingPercent ?? 100) > 15,
            detailNote: latestSnap == nil ? "暂无近期配额记录" : nil,
            updatedAt: latestSnap?.updatedAt ?? recentFiles.first?.mtime
        )
    }

    private func scanAntigravity(forceRefresh: Bool, customOverride: AgentQuotaCard?) -> AgentQuotaCard? {
        if let customOverride { return customOverride }

        let now = Date()
        if let cliPath = Self.locateAntigravityCLI() {
            if forceRefresh || cachedAGYWindows.isEmpty || now.timeIntervalSince(lastAGYFetch) >= 90 {
                if let data = Self.runCommandData(cliPath, ["usage", "--json"], timeout: 8.0) {
                    let parsed = AgentQuotaParser.parseAntigravityUsageJSON(data)
                    if !parsed.isEmpty {
                        cachedAGYWindows = parsed
                        lastAGYFetch = now
                    }
                }
            }
            return AgentQuotaCard(
                id: "antigravity",
                name: "Antigravity",
                barLabel: "AGY",
                symbolName: "sparkles",
                planLabel: "CLI",
                windows: cachedAGYWindows,
                balanceText: nil,
                balanceSubtext: nil,
                isHealthy: (cachedAGYWindows.map(\.remainingPercent).min() ?? 100) > 15,
                detailNote: cachedAGYWindows.isEmpty ? "正在读取 agy usage 配额…" : nil,
                updatedAt: cachedAGYWindows.isEmpty ? nil : lastAGYFetch
            )
        }

        return nil
    }

    private static func locateAntigravityCLI() -> String? {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["ANTIGRAVITY_CLI_PATH"],
           !env.isEmpty, fm.isExecutableFile(atPath: env) {
            return env
        }
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.homebrew/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "\(home)/.local/bin/agy",
            "\(home)/.gemini/antigravity/bin/agy"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private static func runCommandData(_ path: String, _ args: [String], timeout: TimeInterval) -> Data? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sem.signal() }
        do {
            try proc.run()
        } catch {
            return nil
        }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            proc.terminate()
            return nil
        }
        guard proc.terminationStatus == 0 else { return nil }
        return pipe.fileHandleForReading.readDataToEndOfFile()
    }

    private func scanDeepSeek(forceNetwork: Bool) -> AgentQuotaCard {
        guard let apiKey = DeepSeekKeychain.loadKey() else {
            return AgentQuotaCard(
                id: "deepseek",
                name: "DeepSeek",
                barLabel: "DS",
                symbolName: "waveform.path.ecg",
                planLabel: "API",
                windows: [],
                balanceText: nil,
                balanceSubtext: nil,
                isHealthy: false,
                detailNote: "配置 API Key 后可实时显示账户余额（仅存钥匙串）",
                updatedAt: nil
            )
        }

        let now = Date()
        if forceNetwork || cachedDeepSeek == nil || now.timeIntervalSince(lastDeepSeekFetch) >= 120 {
            if let fetched = Self.fetchDeepSeekBalance(apiKey: apiKey) {
                cachedDeepSeek = fetched
                lastDeepSeekFetch = now
                DispatchQueue.main.async { self.deepSeekError = nil }
            } else {
                DispatchQueue.main.async { self.deepSeekError = "查询失败，请检查 Key 或网络" }
            }
        }

        if let bal = cachedDeepSeek {
            let sym = bal.currencySymbol
            return AgentQuotaCard(
                id: "deepseek",
                name: "DeepSeek",
                barLabel: "DS",
                symbolName: "waveform.path.ecg",
                planLabel: bal.isAvailable ? "可用" : "余额不足",
                windows: [],
                balanceText: bal.formattedTotal,
                balanceSubtext: "充值 \(sym)\(bal.toppedUpBalance) · 赠送 \(sym)\(bal.grantedBalance)",
                isHealthy: bal.isAvailable,
                detailNote: nil,
                updatedAt: lastDeepSeekFetch
            )
        }

        return AgentQuotaCard(
            id: "deepseek",
            name: "DeepSeek",
            barLabel: "DS",
            symbolName: "waveform.path.ecg",
            planLabel: "API",
            windows: [],
            balanceText: nil,
            balanceSubtext: nil,
            isHealthy: false,
            detailNote: deepSeekError ?? "正在查询余额…",
            updatedAt: nil
        )
    }

    private static func fetchDeepSeekBalance(apiKey: String) -> DeepSeekBalanceSnapshot? {
        guard let url = URL(string: "https://api.deepseek.com/user/balance") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 6.0)
        req.httpMethod = "GET"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let sem = DispatchSemaphore(value: 0)
        var parsed: DeepSeekBalanceSnapshot? = nil
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse, http.statusCode == 200, let data {
                parsed = AgentQuotaParser.parseDeepSeekBalance(data)
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 6.5)
        return parsed
    }

    private func scanCustomDropIns() -> [AgentQuotaCard] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: customQuotaDirectory.path),
              let files = try? fm.contentsOfDirectory(at: customQuotaDirectory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var list: [AgentQuotaCard] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file) else { continue }
            let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let card = AgentQuotaParser.parseCustomQuotaJSON(data, fallbackID: file.deletingPathExtension().lastPathComponent, mtime: mtime) {
                list.append(card)
            }
        }
        return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func readTailLines(url: URL, maxBytes: Int) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        let start = fileSize > UInt64(maxBytes) ? fileSize - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        guard let str = String(data: data, encoding: .utf8) else { return [] }
        return str.components(separatedBy: .newlines)
    }
}

// MARK: - Focused Agent Quota Popover View (Quotas & Balances Only)

struct AgentQuotaPopoverView: View {
    @ObservedObject var store = AgentQuotaStore.shared
    @State private var showDeepSeekConfig = false
    @State private var deepSeekKeyInput = ""
    @State private var deepSeekFeedback: String? = nil
    var onMeasuredHeight: (CGFloat) -> Void = { _ in }

    static let panelWidth: CGFloat = 352
    static let maxPanelHeight: CGFloat = 540

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(Color.accentColor)
                Text("Agent 余量监控")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                Button {
                    store.refreshNow(forceNetwork: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.panelHover(cornerRadius: 6, washInset: 0))
                .help("立即刷新全部余量")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            PanelSectionDivider()
                .padding(.horizontal, 14)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 9) {
                    if showDeepSeekConfig {
                        deepSeekConfigDrawer
                    }

                    ForEach(store.cards) { card in
                        agentCardView(card)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .onPanelHeightChange { h in
                    let total = min(Self.maxPanelHeight, max(200, ceil(h) + 84))
                    onMeasuredHeight(total)
                }
            }
            .frame(maxHeight: .infinity)

            PanelSectionDivider()
                .padding(.horizontal, 14)

            HStack(spacing: 6) {
                Button {
                    showDeepSeekConfig.toggle()
                    deepSeekFeedback = nil
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 10))
                        Text(store.hasDeepSeekKey ? "DeepSeek Key" : "配置 DeepSeek")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundColor(showDeepSeekConfig ? Color.accentColor : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.panelHover(cornerRadius: 6, washInset: 0))

                Button {
                    store.openCustomQuotaDirectory()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 10))
                        Text("扩展目录")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.panelHover(cornerRadius: 6, washInset: 0))
                .help("在 agent-quota 目录放入 JSON 可接入 Antigravity / Claude 等配额")

                Spacer()

                Text("更新于 \(formatClock(store.lastUpdated))")
                    .font(.system(size: 10, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.secondary.opacity(0.75))
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .frame(width: Self.panelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var deepSeekConfigDrawer: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("DeepSeek API Key（仅存本机钥匙串）")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                if store.hasDeepSeekKey {
                    Button("清除 Key") {
                        store.removeDeepSeekAPIKey()
                        deepSeekKeyInput = ""
                        deepSeekFeedback = "已从钥匙串清除"
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(PanelPalette.softRed)
                }
            }

            HStack(spacing: 6) {
                SecureField("sk-...", text: $deepSeekKeyInput)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                PanelPillButton(title: "保存", isActive: true, tint: Color.accentColor, fontSize: 10) {
                    if store.saveDeepSeekAPIKey(deepSeekKeyInput) {
                        deepSeekKeyInput = ""
                        deepSeekFeedback = nil
                        showDeepSeekConfig = false
                    } else {
                        deepSeekFeedback = "保存失败，请确认 Key 非空"
                    }
                }
            }

            if let fb = deepSeekFeedback ?? store.deepSeekError {
                Text(fb)
                    .font(.system(size: 10))
                    .foregroundColor(PanelPalette.warmAmber)
            }
        }
        .padding(9)
        .panelCardSurface(cornerRadius: 9)
    }

    private func agentCardView(_ card: AgentQuotaCard) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: card.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.accentColor)
                    .frame(width: 16)

                Text(card.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.primary)

                if let plan = card.planLabel, !plan.isEmpty {
                    Text(plan)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }

                Spacer()

                if let pct = card.headlineRemainingPercent {
                    Text("余 \(Int(round(pct)))%")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(quotaColor(pct))
                } else if let bal = card.balanceText {
                    Text(bal)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(card.isHealthy ? PanelPalette.sageGreen : PanelPalette.warmAmber)
                }
            }

            ForEach(card.windows) { win in
                quotaBarRow(win)
            }

            if let sub = card.balanceSubtext {
                Text(sub)
                    .font(.system(size: 10.5, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            } else if card.primary != nil, let credits = card.balanceText {
                Text(credits)
                    .font(.system(size: 10.5, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
            }

            if card.id == "deepseek" && !store.hasDeepSeekKey {
                Button {
                    showDeepSeekConfig = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 10))
                        Text("配置 DeepSeek API Key 查询余额")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundColor(Color.accentColor)
                }
                .buttonStyle(.plain)
            } else if let note = card.detailNote {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .panelCardSurface(cornerRadius: 10)
    }

    private func quotaBarRow(_ win: AgentQuotaWindow) -> some View {
        VStack(alignment: .leading, spacing: 3.5) {
            HStack(spacing: 4) {
                Text(win.label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
                Spacer()
                if let reset = win.resetCountdownText {
                    Text(reset)
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary.opacity(0.85))
                        .lineLimit(1)
                }
                Text("\(Int(round(win.remainingPercent)))%")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(quotaColor(win.remainingPercent))
                    .frame(minWidth: 30, alignment: .trailing)
            }

            GeometryReader { geo in
                let ratio = max(0.02, min(1.0, win.remainingPercent / 100.0))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(quotaColor(win.remainingPercent))
                        .frame(width: max(4, geo.size.width * ratio))
                }
            }
            .frame(height: 5.5)
        }
    }

    private func quotaColor(_ remainingPercent: Double) -> Color {
        if remainingPercent <= 15 { return PanelPalette.softRed }
        if remainingPercent <= 35 { return PanelPalette.warmAmber }
        return PanelPalette.sageGreen
    }

    private func formatClock(_ date: Date) -> String {
        let cal = Calendar.current
        return String(format: "%02d:%02d", cal.component(.hour, from: date), cal.component(.minute, from: date))
    }
}

// MARK: - Bottom Taskbar Agent Quota Controller

final class AgentQuotaTrayController: NSObject {
    private let panel: GlassPopoverPanel
    private let hostingVC: NSHostingController<AgentQuotaPopoverView>
    private var lastMeasuredHeight: CGFloat = 320

    var onWillOpen: (() -> Void)?
    var isShown: Bool { panel.isShown }

    override init() {
        hostingVC = NSHostingController(rootView: AgentQuotaPopoverView(onMeasuredHeight: { _ in }))
        panel = GlassPopoverPanel(contentViewController: hostingVC)
        super.init()

        hostingVC.rootView = AgentQuotaPopoverView(onMeasuredHeight: { [weak self] height in
            guard let self else { return }
            let clamped = max(200, min(AgentQuotaPopoverView.maxPanelHeight, height))
            if abs(clamped - self.lastMeasuredHeight) > 2 {
                self.lastMeasuredHeight = clamped
                self.panel.updateSize(NSSize(width: AgentQuotaPopoverView.panelWidth, height: clamped), animated: true)
            }
        })
    }

    func toggle(above taskbar: TaskbarPanel, anchor: NSView) {
        if panel.isShown {
            let same = panel.currentHost === taskbar
            closePopover()
            if same { return }
        }
        onWillOpen?()
        AgentQuotaStore.shared.refreshNow(forceNetwork: true)
        panel.show(
            above: taskbar,
            anchor: anchor,
            size: NSSize(width: AgentQuotaPopoverView.panelWidth, height: lastMeasuredHeight)
        )
    }

    func closePopover() {
        panel.closePanel()
    }
}
