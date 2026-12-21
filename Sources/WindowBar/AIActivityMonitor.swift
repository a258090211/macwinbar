import AppKit
import Foundation

// MARK: - AI Activity Core Models

enum AIActivityState: Int, Comparable, Codable, Sendable {
    case idle = 0
    case completed = 1
    case working = 2
    case needsInput = 3

    static func < (lhs: AIActivityState, rhs: AIActivityState) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var shortLabel: String {
        switch self {
        case .idle: return ""
        case .completed: return "已完成"
        case .working: return "运行中"
        case .needsInput: return "待确认"
        }
    }

    var searchKeywords: String {
        switch self {
        case .idle: return ""
        case .completed: return "ai 已完成 完成 done completed"
        case .working: return "ai 运行中 执行中 working running"
        case .needsInput: return "ai 待确认 等待 输入 审批 input approval"
        }
    }

    var tintColor: NSColor {
        switch self {
        case .idle: return .secondaryLabelColor
        case .completed: return NSColor(srgbRed: 0.16, green: 0.76, blue: 0.38, alpha: 1)
        case .working: return NSColor(srgbRed: 0.34, green: 0.48, blue: 0.98, alpha: 1)
        case .needsInput: return NSColor(srgbRed: 0.96, green: 0.58, blue: 0.11, alpha: 1)
        }
    }

    static func parse(_ raw: String) -> AIActivityState? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "idle", "stopped", "clear", "none":
            return .idle
        case "working", "running", "busy", "thinking", "in_progress", "active":
            return .working
        case "needs_input", "needsinput", "waiting", "waiting_input", "approval", "confirm", "blocked", "question":
            return .needsInput
        case "completed", "complete", "done", "finished", "success":
            return .completed
        default:
            return nil
        }
    }
}

struct AIActivityInfo: Equatable, Sendable {
    enum Source: String, Equatable, Sendable {
        case hook
        case antigravityTranscript
        case codexSession
        case claudeSession
    }

    let appKey: String
    let state: AIActivityState
    let summary: String
    let activeCount: Int
    let updatedAt: Date
    let source: Source

    var compactPillText: String {
        if activeCount > 1 && state == .working {
            return "\(state.shortLabel) · \(activeCount)"
        }
        return state.shortLabel
    }

    var hoverStatusLine: String {
        let base = state.shortLabel
        guard !base.isEmpty else { return "" }
        let suffix = activeCount > 1 && state == .working ? " (\(activeCount))" : ""
        if summary.isEmpty { return base + suffix }
        return "\(base)\(suffix) · \(summary)"
    }
}

struct AISessionSample: Equatable, Sendable {
    let sessionID: String
    let appKey: String
    let state: AIActivityState
    let summary: String
    let updatedAt: Date
    let source: AIActivityInfo.Source
    let ttl: TimeInterval
}

// MARK: - Canonical AI App Identity Mapping

enum AIAppIdentity {
    static let antigravity = "antigravity"
    static let codex = "codex"
    static let claude = "claude"
    static let cursor = "cursor"
    static let windsurf = "windsurf"
    static let vscode = "vscode"
    static let xcode = "xcode"

    private static let bundleToCanonical: [String: String] = [
        "com.google.antigravity": antigravity,
        "com.openai.codex": codex,
        "com.openai.codex.desktop": codex,
        "com.openai.chat": codex,
        "com.anthropic.claudefordesktop": claude,
        "com.todesktop.230313mzl4w4u92": cursor,
        "com.exafunction.windsurf": windsurf,
        "com.microsoft.vscode": vscode,
        "com.microsoft.vscodeinsiders": vscode,
        "com.apple.dt.xcode": xcode,
    ]

    private static let aliasToCanonical: [String: String] = [
        "antigravity": antigravity,
        "agy": antigravity,
        "codex": codex,
        "chatgpt": codex,
        "openai": codex,
        "claude": claude,
        "claude code": claude,
        "claude-code": claude,
        "claudecode": claude,
        "cursor": cursor,
        "windsurf": windsurf,
        "vscode": vscode,
        "visual studio code": vscode,
        "code": vscode,
        "xcode": xcode,
    ]

    static func canonicalKey(bundleID: String? = nil, appName: String? = nil, bundleURL: URL? = nil) -> String? {
        if let bundleID = normalized(bundleID), !bundleID.isEmpty {
            if let mapped = bundleToCanonical[bundleID] { return mapped }
            if let mapped = aliasToCanonical[bundleID] { return mapped }
        }
        if let url = bundleURL {
            let base = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let mapped = aliasToCanonical[base] { return mapped }
        }
        if let name = normalized(appName), !name.isEmpty {
            if let mapped = aliasToCanonical[name] { return mapped }
            for (alias, canonical) in aliasToCanonical where alias.count >= 5 && name.contains(alias) {
                return canonical
            }
        }
        if let bundleID = normalized(bundleID), !bundleID.isEmpty {
            return bundleID
        }
        if let name = normalized(appName), !name.isEmpty {
            return name
        }
        return nil
    }

    static func lookupKeys(bundleIDs: [String], urls: [URL], names: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        func add(_ raw: String?) {
            guard let raw, !raw.isEmpty, seen.insert(raw).inserted else { return }
            result.append(raw)
        }
        for bid in bundleIDs {
            add(canonicalKey(bundleID: bid))
            add(normalized(bid))
        }
        for url in urls {
            let base = url.deletingPathExtension().lastPathComponent
            add(canonicalKey(appName: base, bundleURL: url))
            add(normalized(base))
        }
        for name in names {
            add(canonicalKey(appName: name))
            add(normalized(name))
        }
        return result
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Pure Unit-Testable AI Activity State Machine

struct AIActivityTracker: Equatable, Sendable {
    private struct TrackedSession: Equatable, Sendable {
        var appKey: String
        var rawState: AIActivityState
        var summary: String
        var updatedAt: Date
        var source: AIActivityInfo.Source
        var ttl: TimeInterval
    }

    private struct StickyCompletion: Equatable, Sendable {
        var summary: String
        var completedAt: Date
        var source: AIActivityInfo.Source
    }

    private(set) var initialized = false
    private var sessions: [String: TrackedSession] = [:]
    private var completions: [String: StickyCompletion] = [:]
    private var dismissedHookTimestamps: [String: Date] = [:]
    private(set) var activities: [String: AIActivityInfo] = [:]

    static let completionRetention: TimeInterval = 30 * 60

    mutating func update(
        samples: [AISessionSample],
        activeAppKeys: Set<String>,
        now: Date = Date()
    ) {
        let isInitial = !initialized
        initialized = true

        var nextSessions: [String: TrackedSession] = [:]

        for sample in samples {
            let effectiveState: AIActivityState
            let age = now.timeIntervalSince(sample.updatedAt)
            if (sample.state == .working || sample.state == .needsInput) && sample.ttl > 0 && age > sample.ttl {
                effectiveState = .idle
            } else {
                effectiveState = sample.state
            }

            let prior = sessions[sample.sessionID]

            if effectiveState == .completed {
                // Explicit completion from a Hook: avoid re-triggering if already seen/dismissed or initial baseline.
                let dismissedAt = dismissedHookTimestamps[sample.sessionID]
                let alreadyDismissed = dismissedAt.map { sample.updatedAt <= $0 } ?? false
                if !isInitial && !alreadyDismissed && !activeAppKeys.contains(sample.appKey) {
                    if age <= Self.completionRetention {
                        let summary = sample.summary.isEmpty ? "后台任务已完成" : sample.summary
                        completions[sample.appKey] = StickyCompletion(
                            summary: summary,
                            completedAt: sample.updatedAt,
                            source: sample.source
                        )
                    }
                } else if activeAppKeys.contains(sample.appKey) {
                    dismissedHookTimestamps[sample.sessionID] = sample.updatedAt
                }
            } else if effectiveState == .idle {
                // Transition from working / needsInput -> idle while app is in background yields sticky .completed.
                if !isInitial,
                   let prior,
                   (prior.rawState == .working || prior.rawState == .needsInput),
                   !activeAppKeys.contains(sample.appKey) {
                    let summary = sample.summary.isEmpty ? "后台任务已完成" : sample.summary
                    completions[sample.appKey] = StickyCompletion(
                        summary: summary,
                        completedAt: now,
                        source: sample.source
                    )
                }
            } else {
                // Active state (.working or .needsInput): clear older sticky completion for this app.
                completions.removeValue(forKey: sample.appKey)
            }

            nextSessions[sample.sessionID] = TrackedSession(
                appKey: sample.appKey,
                rawState: effectiveState,
                summary: sample.summary,
                updatedAt: sample.updatedAt,
                source: sample.source,
                ttl: sample.ttl
            )
        }

        // If a previously active session disappeared cleanly while app is in background, mark completed.
        if !isInitial {
            for (sessionID, prior) in sessions where nextSessions[sessionID] == nil {
                if (prior.rawState == .working || prior.rawState == .needsInput),
                   !activeAppKeys.contains(prior.appKey),
                   now.timeIntervalSince(prior.updatedAt) <= prior.ttl {
                    completions[prior.appKey] = StickyCompletion(
                        summary: "后台任务已完成",
                        completedAt: now,
                        source: prior.source
                    )
                }
            }
        }

        // Clear sticky completions when app is frontmost or retention window expires.
        for (appKey, completion) in completions {
            if activeAppKeys.contains(appKey) || now.timeIntervalSince(completion.completedAt) > Self.completionRetention {
                completions.removeValue(forKey: appKey)
            }
        }

        sessions = nextSessions
        recomputeActivities()
    }

    mutating func markSeen(appKeys: Set<String>) {
        var changed = false
        for key in appKeys {
            if completions.removeValue(forKey: key) != nil {
                changed = true
            }
            for (sessionID, session) in sessions where session.appKey == key && session.rawState == .completed {
                dismissedHookTimestamps[sessionID] = session.updatedAt
            }
        }
        if changed { recomputeActivities() }
    }

    func activity(for keys: [String]) -> AIActivityInfo? {
        var best: AIActivityInfo?
        for key in keys {
            guard let info = activities[key], info.state != .idle else { continue }
            if let current = best {
                if info.state > current.state || (info.state == current.state && info.updatedAt > current.updatedAt) {
                    best = info
                }
            } else {
                best = info
            }
        }
        return best
    }

    private mutating func recomputeActivities() {
        var grouped: [String: [TrackedSession]] = [:]
        for session in sessions.values where session.rawState == .working || session.rawState == .needsInput {
            grouped[session.appKey, default: []].append(session)
        }

        var next: [String: AIActivityInfo] = [:]

        for (appKey, list) in grouped {
            guard let topState = list.map(\.rawState).max() else { continue }
            let matching = list.filter { $0.rawState == topState }
            guard let latest = matching.max(by: { $0.updatedAt < $1.updatedAt }) else { continue }
            next[appKey] = AIActivityInfo(
                appKey: appKey,
                state: topState,
                summary: latest.summary,
                activeCount: matching.count,
                updatedAt: latest.updatedAt,
                source: latest.source
            )
        }

        for (appKey, completion) in completions where next[appKey] == nil {
            next[appKey] = AIActivityInfo(
                appKey: appKey,
                state: .completed,
                summary: completion.summary,
                activeCount: 1,
                updatedAt: completion.completedAt,
                source: completion.source
            )
        }

        activities = next
    }
}

// MARK: - Pure Parsers (Hook JSON + Antigravity / Codex / Claude Code JSONL Tails)

enum AIActivityParsers {
    static let maxSummaryLength = 42

    static func sanitizeSummary(_ raw: String?) -> String {
        guard let raw else { return "" }
        let collapsed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "" }
        if collapsed.count <= maxSummaryLength { return collapsed }
        return String(collapsed.prefix(maxSummaryLength - 1)) + "…"
    }

    static func humanizeToolName(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        let name = raw.lowercased()
        if name.contains("ask_question") || name.contains("askuser") || name.contains("request_user_input") || name.contains("approval") {
            return "等待确认"
        }
        if name.contains("run_command") || name.contains("run_checks") || name.contains("exec_command") || name.contains("bash") || name.contains("shell") || name == "terminal" {
            return "执行命令"
        }
        if name.contains("edit_file") || name.contains("apply_edits") || name.contains("apply_patch") || name.contains("write_file") || name.contains("multi_replace") {
            return "编辑文件"
        }
        if name.contains("read_file") || name.contains("read_slices") || name.contains("outline") || name.contains("view_file") {
            return "阅读代码"
        }
        if name.contains("search") || name.contains("grep") || name.contains("find") || name.contains("glob") {
            return "检索代码"
        }
        if name.contains("subagent") || name.contains("workflow") || name.contains("swarm") {
            return "协作代理"
        }
        if name.contains("browser") || name.contains("web") {
            return "浏览检索"
        }
        if name.contains("update_focus") || name.contains("update_steps") {
            return "推进任务"
        }
        return sanitizeSummary(raw)
    }

    /// Parse a Tier-1 Hook status payload from JSON Data.
    static func parseHookPayload(_ data: Data, fallbackSessionID: String, fallbackDate: Date) -> AISessionSample? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parseHookDictionary(obj, fallbackSessionID: fallbackSessionID, fallbackDate: fallbackDate)
    }

    static func parseHookDictionary(_ obj: [String: Any], fallbackSessionID: String, fallbackDate: Date) -> AISessionSample? {
        guard let stateRaw = obj["state"] as? String,
              let state = AIActivityState.parse(stateRaw) else { return nil }
        let bundleID = obj["bundleId"] as? String ?? obj["bundle_id"] as? String
        let appName = obj["app"] as? String ?? obj["appName"] as? String
        guard let appKey = AIAppIdentity.canonicalKey(bundleID: bundleID, appName: appName) else { return nil }
        let session = (obj["session"] as? String ?? obj["sessionId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionID = "hook:" + (session?.isEmpty == false ? session! : fallbackSessionID)
        let summary = sanitizeSummary(obj["summary"] as? String ?? obj["message"] as? String)
        let updatedAt: Date
        if let ts = obj["updatedAt"] as? Double ?? (obj["updated_at"] as? Double) {
            updatedAt = Date(timeIntervalSince1970: ts > 10_000_000_000 ? ts / 1000.0 : ts)
        } else if let ts = obj["updatedAt"] as? Int ?? (obj["updated_at"] as? Int) {
            let d = Double(ts)
            updatedAt = Date(timeIntervalSince1970: d > 10_000_000_000 ? d / 1000.0 : d)
        } else {
            updatedAt = fallbackDate
        }
        let ttl = (obj["ttl"] as? Double) ?? 300
        return AISessionSample(
            sessionID: sessionID,
            appKey: appKey,
            state: state,
            summary: summary,
            updatedAt: updatedAt,
            source: .hook,
            ttl: max(30, min(3600, ttl))
        )
    }

    /// Parse the tail lines of an Antigravity `transcript.jsonl` file.
    static func parseAntigravityTranscriptTail(
        _ tail: String,
        sessionID: String,
        fileMtime: Date,
        now: Date = Date()
    ) -> AISessionSample? {
        let objects = parseJSONLines(tail)
        guard let last = objects.last else { return nil }
        let type = (last["type"] as? String ?? "").uppercased()
        let status = (last["status"] as? String ?? "").uppercased()
        let age = now.timeIntervalSince(fileMtime)

        let toolNames: [String] = (last["tool_calls"] as? [[String: Any]] ?? []).compactMap {
            ($0["name"] as? String) ?? ($0["tool_name"] as? String)
        }

        // Check if asking the user a question right now
        if toolNames.contains(where: { $0.lowercased().contains("ask_question") }) {
            return AISessionSample(
                sessionID: "ag:\(sessionID)",
                appKey: AIAppIdentity.antigravity,
                state: age <= 900 ? .needsInput : .idle,
                summary: "等待回答问题",
                updatedAt: fileMtime,
                source: .antigravityTranscript,
                ttl: 900
            )
        }

        if status == "RUNNING" {
            let summary = humanizeToolName(toolNames.last)
            return AISessionSample(
                sessionID: "ag:\(sessionID)",
                appKey: AIAppIdentity.antigravity,
                state: .working,
                summary: summary.isEmpty ? "思考中" : summary,
                updatedAt: fileMtime,
                source: .antigravityTranscript,
                ttl: 180
            )
        }

        if type == "PLANNER_RESPONSE" {
            if !toolNames.isEmpty {
                // Planner requested tool calls; agent loop is actively executing them.
                let summary = humanizeToolName(toolNames.last)
                return AISessionSample(
                    sessionID: "ag:\(sessionID)",
                    appKey: AIAppIdentity.antigravity,
                    state: age <= 180 ? .working : .idle,
                    summary: summary.isEmpty ? "执行工具" : summary,
                    updatedAt: fileMtime,
                    source: .antigravityTranscript,
                    ttl: 180
                )
            }
            // Planner finished replying to the user with no pending tool calls -> turn completed.
            return AISessionSample(
                sessionID: "ag:\(sessionID)",
                appKey: AIAppIdentity.antigravity,
                state: .idle,
                summary: "回复已完成",
                updatedAt: fileMtime,
                source: .antigravityTranscript,
                ttl: 180
            )
        }

        if type == "USER_INPUT" || type == "GENERIC" {
            // User prompt or tool output just landed -> model is working on the next step.
            let lastTool = objects.reversed().compactMap { obj -> String? in
                let tcs = obj["tool_calls"] as? [[String: Any]] ?? []
                return tcs.last.flatMap { ($0["name"] as? String) ?? ($0["tool_name"] as? String) }
            }.first
            let hint = type == "USER_INPUT" ? "思考中" : (humanizeToolName(lastTool).isEmpty ? "处理结果" : humanizeToolName(lastTool))
            return AISessionSample(
                sessionID: "ag:\(sessionID)",
                appKey: AIAppIdentity.antigravity,
                state: age <= 120 ? .working : .idle,
                summary: hint,
                updatedAt: fileMtime,
                source: .antigravityTranscript,
                ttl: 120
            )
        }

        return AISessionSample(
            sessionID: "ag:\(sessionID)",
            appKey: AIAppIdentity.antigravity,
            state: .idle,
            summary: "",
            updatedAt: fileMtime,
            source: .antigravityTranscript,
            ttl: 120
        )
    }

    /// Parse the tail lines of a Codex `rollout-*.jsonl` file.
    static func parseCodexSessionTail(
        _ tail: String,
        sessionID: String,
        fileMtime: Date,
        now: Date = Date()
    ) -> AISessionSample? {
        let objects = parseJSONLines(tail)
        guard !objects.isEmpty else { return nil }
        let age = now.timeIntervalSince(fileMtime)

        // Walk backward to find the latest meaningful lifecycle event (skipping token_count / usage noise).
        for obj in objects.reversed() {
            let type = (obj["type"] as? String ?? "").lowercased()
            let payload = obj["payload"] as? [String: Any] ?? [:]
            let payloadType = (payload["type"] as? String ?? "").lowercased()

            if type == "token_usage_record" || (type == "event_msg" && payloadType == "token_count") {
                continue
            }

            if type == "event_msg" {
                if payloadType == "task_complete" || payloadType == "turn_aborted" {
                    return AISessionSample(
                        sessionID: "cx:\(sessionID)",
                        appKey: AIAppIdentity.codex,
                        state: .idle,
                        summary: payloadType == "turn_aborted" ? "任务已中止" : "任务已完成",
                        updatedAt: fileMtime,
                        source: .codexSession,
                        ttl: 180
                    )
                }
                if payloadType == "task_started" {
                    return AISessionSample(
                        sessionID: "cx:\(sessionID)",
                        appKey: AIAppIdentity.codex,
                        state: age <= 180 ? .working : .idle,
                        summary: "执行任务中",
                        updatedAt: fileMtime,
                        source: .codexSession,
                        ttl: 180
                    )
                }
                if payloadType.contains("approval") || payloadType.contains("request_user_input") {
                    return AISessionSample(
                        sessionID: "cx:\(sessionID)",
                        appKey: AIAppIdentity.codex,
                        state: age <= 900 ? .needsInput : .idle,
                        summary: "等待确认",
                        updatedAt: fileMtime,
                        source: .codexSession,
                        ttl: 900
                    )
                }
                if payloadType == "item_completed" {
                    return AISessionSample(
                        sessionID: "cx:\(sessionID)",
                        appKey: AIAppIdentity.codex,
                        state: age <= 120 ? .working : .idle,
                        summary: "推进任务",
                        updatedAt: fileMtime,
                        source: .codexSession,
                        ttl: 120
                    )
                }
            }

            if type == "response_item" {
                if payloadType == "function_call" || payloadType == "custom_tool_call" {
                    let toolName = payload["name"] as? String ?? ""
                    let lowered = toolName.lowercased()
                    if lowered.contains("ask") || lowered.contains("request_user_input") || lowered.contains("approval") {
                        return AISessionSample(
                            sessionID: "cx:\(sessionID)",
                            appKey: AIAppIdentity.codex,
                            state: age <= 900 ? .needsInput : .idle,
                            summary: "等待确认",
                            updatedAt: fileMtime,
                            source: .codexSession,
                            ttl: 900
                        )
                    }
                    let hint = humanizeToolName(toolName)
                    return AISessionSample(
                        sessionID: "cx:\(sessionID)",
                        appKey: AIAppIdentity.codex,
                        state: age <= 180 ? .working : .idle,
                        summary: hint.isEmpty ? "执行工具" : hint,
                        updatedAt: fileMtime,
                        source: .codexSession,
                        ttl: 180
                    )
                }
                if payloadType == "reasoning" || payloadType == "function_call_output" || payloadType == "custom_tool_call_output" {
                    return AISessionSample(
                        sessionID: "cx:\(sessionID)",
                        appKey: AIAppIdentity.codex,
                        state: age <= 120 ? .working : .idle,
                        summary: payloadType == "reasoning" ? "思考中" : "处理结果",
                        updatedAt: fileMtime,
                        source: .codexSession,
                        ttl: 120
                    )
                }
                if payloadType == "message" && (payload["role"] as? String)?.lowercased() == "assistant" {
                    return AISessionSample(
                        sessionID: "cx:\(sessionID)",
                        appKey: AIAppIdentity.codex,
                        state: age <= 8 ? .working : .idle,
                        summary: age <= 8 ? "输出回复" : "任务已完成",
                        updatedAt: fileMtime,
                        source: .codexSession,
                        ttl: 120
                    )
                }
            }
        }

        return nil
    }

    /// Parse the tail lines of a Claude Code project JSONL file.
    static func parseClaudeSessionTail(
        _ tail: String,
        sessionID: String,
        fileMtime: Date,
        now: Date = Date()
    ) -> AISessionSample? {
        let objects = parseJSONLines(tail)
        guard !objects.isEmpty else { return nil }
        let age = now.timeIntervalSince(fileMtime)

        for obj in objects.reversed() {
            let type = (obj["type"] as? String ?? "").lowercased()
            if type == "assistant" {
                let message = obj["message"] as? [String: Any] ?? [:]
                let stopReason = (message["stop_reason"] as? String ?? "").lowercased()
                let content = message["content"] as? [[String: Any]] ?? []
                let toolNames = content.compactMap { item -> String? in
                    guard (item["type"] as? String)?.lowercased() == "tool_use" else { return nil }
                    return item["name"] as? String
                }
                if toolNames.contains(where: { $0.lowercased().contains("askuser") || $0.lowercased().contains("ask_user") }) {
                    return AISessionSample(
                        sessionID: "cc:\(sessionID)",
                        appKey: AIAppIdentity.claude,
                        state: age <= 900 ? .needsInput : .idle,
                        summary: "等待回答问题",
                        updatedAt: fileMtime,
                        source: .claudeSession,
                        ttl: 900
                    )
                }
                if stopReason == "tool_use" || !toolNames.isEmpty {
                    let hint = humanizeToolName(toolNames.last)
                    return AISessionSample(
                        sessionID: "cc:\(sessionID)",
                        appKey: AIAppIdentity.claude,
                        state: age <= 180 ? .working : .idle,
                        summary: hint.isEmpty ? "执行工具" : hint,
                        updatedAt: fileMtime,
                        source: .claudeSession,
                        ttl: 180
                    )
                }
                if stopReason == "end_turn" {
                    return AISessionSample(
                        sessionID: "cc:\(sessionID)",
                        appKey: AIAppIdentity.claude,
                        state: .idle,
                        summary: "回复已完成",
                        updatedAt: fileMtime,
                        source: .claudeSession,
                        ttl: 180
                    )
                }
            } else if type == "user" {
                return AISessionSample(
                    sessionID: "cc:\(sessionID)",
                    appKey: AIAppIdentity.claude,
                    state: age <= 120 ? .working : .idle,
                    summary: "思考中",
                    updatedAt: fileMtime,
                    source: .claudeSession,
                    ttl: 120
                )
            }
        }
        return nil
    }

    private static func parseJSONLines(_ text: String) -> [[String: Any]] {
        var result: [[String: Any]] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard trimmed.first == "{", trimmed.last == "}",
                  let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            result.append(obj)
        }
        return result
    }
}

// MARK: - Live AI Activity Monitor (Tier 1 Hooks + Tier 2 Auto-Detection)

@MainActor
final class AIActivityMonitor {
    static let notificationName = Notification.Name("local.fengmiao.WindowBar.aiStatus")

    static var statusDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("WindowBar/ai-status", isDirectory: true)
    }

    /// Ready-to-use shell snippet users can paste into Claude Code / Codex / Antigravity hooks.
    static var hookHelperSnippet: String {
        """
        # WindowBar AI 状态上报示例（写入即生效，零轮询）
        # 用法: wb_ai_status <app> <working|needs_input|completed|idle> [摘要] [会话ID]
        wb_ai_status() {
          local dir="$HOME/Library/Application Support/WindowBar/ai-status"
          mkdir -p "$dir"
          local app="${1:-antigravity}"
          local state="${2:-working}"
          local summary="${3:-}"
          local sid="${4:-default}"
          local tmp="$dir/.${app}-${sid}.tmp"
          printf '{"app":"%s","session":"%s","state":"%s","summary":"%s","updatedAt":%s}\\n' \
            "$app" "$sid" "$state" "${summary//\\"/\\\\\\"}" "$(date +%s)" > "$tmp"
          mv -f "$tmp" "$dir/${app}-${sid}.json"
        }
        # 示例:
        # wb_ai_status antigravity working "正在运行测试"
        # wb_ai_status antigravity needs_input "等待你审批命令"
        # wb_ai_status antigravity completed "构建与测试已通过"
        """
    }

    private let queue = DispatchQueue(label: "local.windowbar.ai-activity", qos: .utility)
    private var enabled = false
    private var sleeping = false
    private var busy = false
    private var generation = 0
    private var timer: Timer?
    private var dirFD: Int32 = -1
    private var dirSource: DispatchSourceFileSystemObject?
    private var notificationSamples: [String: AISessionSample] = [:]
    nonisolated(unsafe) private var wakeObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var distObserver: NSObjectProtocol?

    private var tracker = AIActivityTracker()
    var changed: () -> Void = {}

    init() {
        let ws = NSWorkspace.shared.notificationCenter
        wakeObservers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(true) }
        })
        wakeObservers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(true) }
        })
        wakeObservers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(false) }
        })
        wakeObservers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(false) }
        })
        distObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.notificationName,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let dict = (note.userInfo as? [String: Any]) ?? [:]
            MainActor.assumeIsolated {
                self?.ingestDistributedNotification(dict)
            }
        }
    }

    deinit {
        timer?.invalidate()
        dirSource?.cancel()
        for token in wakeObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        if let distObserver {
            DistributedNotificationCenter.default().removeObserver(distObserver)
        }
    }

    func start(_ enabled: Bool) {
        self.enabled = enabled
        generation += 1
        timer?.invalidate()
        timer = nil
        stopDirectoryWatch()

        guard enabled else {
            let hadAny = !tracker.activities.isEmpty
            notificationSamples.removeAll()
            tracker = AIActivityTracker()
            if hadAny { changed() }
            return
        }

        ensureStatusDirectory()
        startDirectoryWatch()
        scheduleTimerIfNeeded()
        refresh()
    }

    func markSeen(bundleIDs: [String], urls: [URL], names: [String]) {
        guard enabled else { return }
        let keys = Set(AIAppIdentity.lookupKeys(bundleIDs: bundleIDs, urls: urls, names: names))
        guard !keys.isEmpty else { return }
        let before = tracker.activities
        tracker.markSeen(appKeys: keys)
        if tracker.activities != before { changed() }
    }

    func activity(bundleIDs: [String] = [], urls: [URL] = [], names: [String] = []) -> AIActivityInfo? {
        guard enabled else { return nil }
        let keys = AIAppIdentity.lookupKeys(bundleIDs: bundleIDs, urls: urls, names: names)
        return tracker.activity(for: keys)
    }

    func openStatusDirectory() {
        ensureStatusDirectory()
        NSWorkspace.shared.open(Self.statusDirectoryURL)
    }

    func copyHookSnippet() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(Self.hookHelperSnippet, forType: .string)
    }

    private func setSleeping(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        if value {
            timer?.invalidate()
            timer = nil
        } else if enabled {
            scheduleTimerIfNeeded()
            refresh()
        }
    }

    private func scheduleTimerIfNeeded() {
        guard enabled, !sleeping, timer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = 0.35
        timer = t
    }

    private func ensureStatusDirectory() {
        try? FileManager.default.createDirectory(at: Self.statusDirectoryURL, withIntermediateDirectories: true)
    }

    private func startDirectoryWatch() {
        stopDirectoryWatch()
        let path = Self.statusDirectoryURL.path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        dirFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        dirSource = source
        source.resume()
    }

    private func stopDirectoryWatch() {
        dirSource?.cancel()
        dirSource = nil
        dirFD = -1
    }

    private func ingestDistributedNotification(_ dict: [String: Any]) {
        guard enabled else { return }
        let now = Date()
        guard let sample = AIActivityParsers.parseHookDictionary(dict, fallbackSessionID: "notify", fallbackDate: now) else {
            return
        }
        notificationSamples[sample.sessionID] = sample
        refresh()
    }

    func refresh() {
        guard enabled, !sleeping, !busy else { return }
        let token = generation
        let statusDir = Self.statusDirectoryURL
        let notifCopy = Array(notificationSamples.values)
        busy = true
        queue.async { [weak self] in
            let now = Date()
            var collected = Self.collectDiskSamples(statusDir: statusDir, now: now)
            collected.append(contentsOf: notifCopy)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.busy = false
                    guard token == self.generation, self.enabled else { return }
                    // Prune expired notification samples
                    self.notificationSamples = self.notificationSamples.filter { _, s in
                        now.timeIntervalSince(s.updatedAt) <= max(s.ttl, AIActivityTracker.completionRetention)
                    }
                    let activeKeys = self.currentActiveAppKeys()
                    let before = self.tracker.activities
                    self.tracker.update(samples: collected, activeAppKeys: activeKeys, now: now)
                    if self.tracker.activities != before {
                        self.changed()
                    }
                }
            }
        }
    }

    private func currentActiveAppKeys() -> Set<String> {
        guard let app = NSWorkspace.shared.frontmostApplication else { return [] }
        let bundleIDs = app.bundleIdentifier.map { [$0] } ?? []
        let urls = app.bundleURL.map { [$0] } ?? []
        let names = app.localizedName.map { [$0] } ?? []
        return Set(AIAppIdentity.lookupKeys(bundleIDs: bundleIDs, urls: urls, names: names))
    }

    // MARK: - Off-Main-Thread Lightweight Disk Collectors

    private nonisolated static func collectDiskSamples(statusDir: URL, now: Date) -> [AISessionSample] {
        var samples: [AISessionSample] = []
        samples.append(contentsOf: readHookStatusFiles(in: statusDir, now: now))
        samples.append(contentsOf: readAntigravityTranscripts(now: now))
        samples.append(contentsOf: readCodexSessions(now: now))
        samples.append(contentsOf: readClaudeSessions(now: now))
        return samples
    }

    private nonisolated static func readHookStatusFiles(in dir: URL, now: Date) -> [AISessionSample] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var samples: [AISessionSample] = []
        for url in items where url.pathExtension.lowercased() == "json" {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0, size <= 65_536 else { continue }
            let mtime = values.contentModificationDate ?? now
            // Ignore ancient hook files older than 2 hours
            if now.timeIntervalSince(mtime) > 7200 { continue }
            guard let data = try? Data(contentsOf: url),
                  let sample = AIActivityParsers.parseHookPayload(
                      data,
                      fallbackSessionID: url.deletingPathExtension().lastPathComponent,
                      fallbackDate: mtime
                  ) else { continue }
            samples.append(sample)
        }
        return samples
    }

    private nonisolated static func readAntigravityTranscripts(now: Date) -> [AISessionSample] {
        let fm = FileManager.default
        let brainDir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
        guard let folders = try? fm.contentsOfDirectory(
            at: brainDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let lookback: TimeInterval = 15 * 60
        var candidates: [(sessionID: String, file: URL, mtime: Date)] = []

        for folder in folders {
            let logFile = folder
                .appendingPathComponent(".system_generated/logs/transcript.jsonl", isDirectory: false)
            guard let attrs = try? fm.attributesOfItem(atPath: logFile.path),
                  let mtime = attrs[.modificationDate] as? Date,
                  now.timeIntervalSince(mtime) <= lookback else { continue }
            candidates.append((folder.lastPathComponent, logFile, mtime))
        }

        // Only inspect the 6 most recently modified active conversations
        candidates.sort { $0.mtime > $1.mtime }
        var samples: [AISessionSample] = []
        for item in candidates.prefix(6) {
            guard let tail = readTailString(of: item.file, maxBytes: 16_384),
                  let sample = AIActivityParsers.parseAntigravityTranscriptTail(
                      tail,
                      sessionID: item.sessionID,
                      fileMtime: item.mtime,
                      now: now
                  ) else { continue }
            samples.append(sample)
        }
        return samples
    }

    private nonisolated static func readCodexSessions(now: Date) -> [AISessionSample] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/sessions", isDirectory: true)
        guard fm.fileExists(atPath: root.path) else { return [] }

        let calendar = Calendar(identifier: .gregorian)
        let lookback: TimeInterval = 15 * 60
        var dayDirs: [URL] = []
        for offset in [0, -1] {
            if let date = calendar.date(byAdding: .day, value: offset, to: now) {
                let comps = calendar.dateComponents([.year, .month, .day], from: date)
                if let y = comps.year, let m = comps.month, let d = comps.day {
                    let path = root
                        .appendingPathComponent(String(format: "%04d", y), isDirectory: true)
                        .appendingPathComponent(String(format: "%02d", m), isDirectory: true)
                        .appendingPathComponent(String(format: "%02d", d), isDirectory: true)
                    dayDirs.append(path)
                }
            }
        }

        var candidates: [(sessionID: String, file: URL, mtime: Date)] = []
        for dir in dayDirs {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for file in files where file.pathExtension.lowercased() == "jsonl" {
                guard let vals = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                      vals.isRegularFile == true,
                      let mtime = vals.contentModificationDate,
                      now.timeIntervalSince(mtime) <= lookback else { continue }
                candidates.append((file.deletingPathExtension().lastPathComponent, file, mtime))
            }
        }

        candidates.sort { $0.mtime > $1.mtime }
        var samples: [AISessionSample] = []
        for item in candidates.prefix(5) {
            guard let tail = readTailString(of: item.file, maxBytes: 16_384),
                  let sample = AIActivityParsers.parseCodexSessionTail(
                      tail,
                      sessionID: item.sessionID,
                      fileMtime: item.mtime,
                      now: now
                  ) else { continue }
            samples.append(sample)
        }
        return samples
    }

    private nonisolated static func readClaudeSessions(now: Date) -> [AISessionSample] {
        let fm = FileManager.default
        let projectsDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects", isDirectory: true)
        guard let projects = try? fm.contentsOfDirectory(
            at: projectsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let lookback: TimeInterval = 15 * 60
        var candidates: [(sessionID: String, file: URL, mtime: Date)] = []

        for project in projects {
            guard let files = try? fm.contentsOfDirectory(
                at: project,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for file in files where file.pathExtension.lowercased() == "jsonl" {
                guard let vals = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                      vals.isRegularFile == true,
                      let mtime = vals.contentModificationDate,
                      now.timeIntervalSince(mtime) <= lookback else { continue }
                candidates.append((file.deletingPathExtension().lastPathComponent, file, mtime))
            }
        }

        candidates.sort { $0.mtime > $1.mtime }
        var samples: [AISessionSample] = []
        for item in candidates.prefix(5) {
            guard let tail = readTailString(of: item.file, maxBytes: 16_384),
                  let sample = AIActivityParsers.parseClaudeSessionTail(
                      tail,
                      sessionID: item.sessionID,
                      fileMtime: item.mtime,
                      now: now
                  ) else { continue }
            samples.append(sample)
        }
        return samples
    }

    private nonisolated static func readTailString(of url: URL, maxBytes: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        let start = size > maxBytes ? size - maxBytes : 0
        do {
            try handle.seek(toOffset: start)
            guard let data = try handle.readToEnd() else { return nil }
            var text = String(decoding: data, as: UTF8.self)
            // If we started mid-line, drop the first partial line
            if start > 0, let nl = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: nl)...])
            }
            return text
        } catch {
            return nil
        }
    }
}
