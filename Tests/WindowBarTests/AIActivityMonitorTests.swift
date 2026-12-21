import AppKit
import XCTest
@testable import WindowBar

final class AIActivityMonitorTests: XCTestCase {

    func testCanonicalAppIdentityMapping() {
        XCTAssertEqual(AIAppIdentity.canonicalKey(bundleID: "com.google.antigravity"), "antigravity")
        XCTAssertEqual(AIAppIdentity.canonicalKey(bundleID: "com.openai.codex"), "codex")
        XCTAssertEqual(AIAppIdentity.canonicalKey(appName: "ChatGPT"), "codex")
        XCTAssertEqual(AIAppIdentity.canonicalKey(appName: "Claude Code"), "claude")
        XCTAssertEqual(AIAppIdentity.canonicalKey(bundleID: "com.todesktop.230313mzl4w4u92"), "cursor")
        XCTAssertEqual(AIAppIdentity.canonicalKey(bundleID: "com.example.customai"), "com.example.customai")

        let keys = AIAppIdentity.lookupKeys(
            bundleIDs: ["com.openai.codex"],
            urls: [URL(fileURLWithPath: "/Applications/ChatGPT.app")],
            names: ["ChatGPT"]
        )
        XCTAssertTrue(keys.contains("codex"))
        XCTAssertTrue(keys.contains("com.openai.codex"))
    }

    func testHookPayloadParsing() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let json = """
        {"app":"antigravity","session":"conv-1","state":"needs_input","summary":"请审批 swift test 命令","updatedAt":1800000000000}
        """
        let sample = AIActivityParsers.parseHookPayload(
            Data(json.utf8),
            fallbackSessionID: "fallback",
            fallbackDate: now
        )
        XCTAssertEqual(sample?.appKey, "antigravity")
        XCTAssertEqual(sample?.sessionID, "hook:conv-1")
        XCTAssertEqual(sample?.state, .needsInput)
        XCTAssertEqual(sample?.summary, "请审批 swift test 命令")
        XCTAssertEqual(sample?.updatedAt, now)
        XCTAssertEqual(sample?.source, .hook)
    }

    func testAntigravityTranscriptTailParsing() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. Active tool call -> working
        let workingTail = """
        {"step_index":1,"type":"USER_INPUT","status":"DONE"}
        {"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command"}]}
        """
        let s1 = AIActivityParsers.parseAntigravityTranscriptTail(workingTail, sessionID: "c1", fileMtime: now.addingTimeInterval(-4), now: now)
        XCTAssertEqual(s1?.state, .working)
        XCTAssertEqual(s1?.summary, "执行命令")

        // 2. ask_question -> needsInput
        let askTail = """
        {"step_index":3,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"ask_question"}]}
        """
        let s2 = AIActivityParsers.parseAntigravityTranscriptTail(askTail, sessionID: "c1", fileMtime: now.addingTimeInterval(-10), now: now)
        XCTAssertEqual(s2?.state, .needsInput)
        XCTAssertEqual(s2?.summary, "等待回答问题")

        // 3. Final text reply with empty tool_calls -> idle (tracker turns into completed if previously working in background)
        let doneTail = """
        {"step_index":4,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[]}
        """
        let s3 = AIActivityParsers.parseAntigravityTranscriptTail(doneTail, sessionID: "c1", fileMtime: now.addingTimeInterval(-1), now: now)
        XCTAssertEqual(s3?.state, .idle)

        // 4. Recent tool result returned (GENERIC) -> working
        let genericTail = """
        {"step_index":2,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"edit_file"}]}
        {"step_index":3,"type":"GENERIC","status":"DONE"}
        """
        let s4 = AIActivityParsers.parseAntigravityTranscriptTail(genericTail, sessionID: "c1", fileMtime: now.addingTimeInterval(-5), now: now)
        XCTAssertEqual(s4?.state, .working)
        XCTAssertEqual(s4?.summary, "编辑文件")
    }

    func testCodexAndClaudeSessionTailParsing() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Codex task_started -> working
        let cxWorking = """
        {"type":"event_msg","payload":{"type":"task_started"}}
        {"type":"response_item","payload":{"type":"custom_tool_call","name":"exec_command"}}
        {"type":"event_msg","payload":{"type":"token_count"}}
        """
        let c1 = AIActivityParsers.parseCodexSessionTail(cxWorking, sessionID: "r1", fileMtime: now.addingTimeInterval(-3), now: now)
        XCTAssertEqual(c1?.appKey, "codex")
        XCTAssertEqual(c1?.state, .working)
        XCTAssertEqual(c1?.summary, "执行命令")

        // Codex task_complete followed by token_count -> idle
        let cxDone = """
        {"type":"event_msg","payload":{"type":"task_complete"}}
        {"type":"token_usage_record"}
        """
        let c2 = AIActivityParsers.parseCodexSessionTail(cxDone, sessionID: "r1", fileMtime: now.addingTimeInterval(-1), now: now)
        XCTAssertEqual(c2?.state, .idle)

        // Claude AskUserQuestion -> needsInput
        let ccAsk = """
        {"type":"assistant","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","name":"AskUserQuestion"}]}}
        """
        let cl1 = AIActivityParsers.parseClaudeSessionTail(ccAsk, sessionID: "s1", fileMtime: now.addingTimeInterval(-5), now: now)
        XCTAssertEqual(cl1?.appKey, "claude")
        XCTAssertEqual(cl1?.state, .needsInput)

        // Claude end_turn -> idle
        let ccDone = """
        {"type":"assistant","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"done"}]}}
        """
        let cl2 = AIActivityParsers.parseClaudeSessionTail(ccDone, sessionID: "s1", fileMtime: now.addingTimeInterval(-1), now: now)
        XCTAssertEqual(cl2?.state, .idle)
    }

    func testTrackerBackgroundCompletionAndMarkSeen() {
        var tracker = AIActivityTracker()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Initial baseline: already idle session must NOT alert completed
        tracker.update(
            samples: [AISessionSample(sessionID: "ag:1", appKey: "antigravity", state: .idle, summary: "", updatedAt: t0, source: .antigravityTranscript, ttl: 180)],
            activeAppKeys: [],
            now: t0
        )
        XCTAssertNil(tracker.activity(for: ["antigravity"]))

        // Starts working in background
        let t1 = t0.addingTimeInterval(5)
        tracker.update(
            samples: [AISessionSample(sessionID: "ag:1", appKey: "antigravity", state: .working, summary: "执行命令", updatedAt: t1, source: .antigravityTranscript, ttl: 180)],
            activeAppKeys: ["safari"],
            now: t1
        )
        XCTAssertEqual(tracker.activity(for: ["antigravity"])?.state, .working)
        XCTAssertEqual(tracker.activity(for: ["antigravity"])?.hoverStatusLine, "运行中 · 执行命令")

        // Finishes while still in background -> sticky .completed
        let t2 = t0.addingTimeInterval(20)
        tracker.update(
            samples: [AISessionSample(sessionID: "ag:1", appKey: "antigravity", state: .idle, summary: "回复已完成", updatedAt: t2, source: .antigravityTranscript, ttl: 180)],
            activeAppKeys: ["safari"],
            now: t2
        )
        XCTAssertEqual(tracker.activity(for: ["antigravity"])?.state, .completed)

        // Switching to Antigravity clears the sticky completion
        tracker.markSeen(appKeys: ["antigravity"])
        XCTAssertNil(tracker.activity(for: ["antigravity"]))

        // Finishing while frontmost must NOT trigger sticky completion
        let t3 = t0.addingTimeInterval(30)
        tracker.update(
            samples: [AISessionSample(sessionID: "ag:1", appKey: "antigravity", state: .working, summary: "思考中", updatedAt: t3, source: .antigravityTranscript, ttl: 180)],
            activeAppKeys: ["antigravity"],
            now: t3
        )
        let t4 = t0.addingTimeInterval(40)
        tracker.update(
            samples: [AISessionSample(sessionID: "ag:1", appKey: "antigravity", state: .idle, summary: "", updatedAt: t4, source: .antigravityTranscript, ttl: 180)],
            activeAppKeys: ["antigravity"],
            now: t4
        )
        XCTAssertNil(tracker.activity(for: ["antigravity"]))
    }

    func testTrackerPriorityAggregationAndTTLExpiry() {
        var tracker = AIActivityTracker()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        tracker.update(samples: [], activeAppKeys: [], now: t0)

        // Two working sessions + one needsInput -> needsInput wins
        let t1 = t0.addingTimeInterval(10)
        tracker.update(
            samples: [
                AISessionSample(sessionID: "ag:1", appKey: "antigravity", state: .working, summary: "阅读代码", updatedAt: t1, source: .antigravityTranscript, ttl: 180),
                AISessionSample(sessionID: "ag:2", appKey: "antigravity", state: .needsInput, summary: "等待回答问题", updatedAt: t1, source: .antigravityTranscript, ttl: 600),
            ],
            activeAppKeys: ["safari"],
            now: t1
        )
        XCTAssertEqual(tracker.activity(for: ["antigravity"])?.state, .needsInput)
        XCTAssertEqual(tracker.activity(for: ["antigravity"])?.summary, "等待回答问题")

        // Two working sessions -> activeCount = 2, compactPillText shows count
        let t2 = t0.addingTimeInterval(20)
        tracker.update(
            samples: [
                AISessionSample(sessionID: "ag:1", appKey: "antigravity", state: .working, summary: "阅读代码", updatedAt: t2, source: .antigravityTranscript, ttl: 180),
                AISessionSample(sessionID: "ag:2", appKey: "antigravity", state: .working, summary: "执行命令", updatedAt: t2.addingTimeInterval(1), source: .antigravityTranscript, ttl: 180),
            ],
            activeAppKeys: ["safari"],
            now: t2.addingTimeInterval(1)
        )
        let info = tracker.activity(for: ["antigravity"])
        XCTAssertEqual(info?.state, .working)
        XCTAssertEqual(info?.activeCount, 2)
        XCTAssertEqual(info?.compactPillText, "运行中 · 2")
        XCTAssertEqual(info?.summary, "执行命令")
    }

    func testSwitcherFilterMatchesAIStatusKeywords() {
        let ai = AIActivityInfo(
            appKey: "antigravity",
            state: .needsInput,
            summary: "等待回答问题",
            activeCount: 1,
            updatedAt: Date(),
            source: .antigravityTranscript
        )
        let e1 = SwitcherEntry(
            id: UUID(),
            title: "WindowBar Workspace",
            appName: "Antigravity",
            englishAppName: "Antigravity",
            displayName: "主屏",
            detail: "Antigravity",
            badge: nil,
            aiActivity: ai,
            icon: NSImage(),
            focused: false,
            minimized: false,
            thumbnail: nil,
            recencyRank: -30
        )
        let e2 = SwitcherEntry(
            id: UUID(),
            title: "Notes",
            appName: "备忘录",
            englishAppName: "Notes",
            displayName: "主屏",
            detail: "备忘录",
            badge: nil,
            aiActivity: nil,
            icon: NSImage(),
            focused: true,
            minimized: false,
            thumbnail: nil,
            recencyRank: -10
        )

        let byState = WindowSwitcherFilter.filter([e1, e2], query: "待确认")
        XCTAssertEqual(byState.map(\.id), [e1.id])

        let byAI = WindowSwitcherFilter.filter([e1, e2], query: "ai")
        XCTAssertEqual(byAI.map(\.id), [e1.id])
    }
}
