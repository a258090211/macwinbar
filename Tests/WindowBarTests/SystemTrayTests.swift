import XCTest
@testable import WindowBar

final class SystemTrayTests: XCTestCase {
    func testStripLayoutReservesSystemTrayCapsulesOnWideDisplay() {
        let layout = StripLayout(
            screenWidth: 1440,
            preferredWidths: [140, 140, 140],
            permission: false,
            drawer: true,
            trash: true,
            showDesktop: true,
            nowPlayingWidth: 96,
            monitorWidth: 58,
            controlCenter: true,
            clockWidth: 114
        )
        XCTAssertEqual(layout.visible, 3)
        XCTAssertEqual(layout.nowPlayingWidth, 96)
        XCTAssertEqual(layout.monitorWidth, 58)
        XCTAssertEqual(layout.controlCenterWidth, 32)
        XCTAssertEqual(layout.clockWidth, 114)
        XCTAssertLessThanOrEqual(layout.width, 1440 - 24)
    }

    func testStripLayoutGracefullyDropsSecondaryTrayCapsulesOnNarrowDisplay() {
        let narrow = StripLayout(
            screenWidth: 680,
            preferredWidths: [120, 120],
            permission: false,
            drawer: true,
            trash: true,
            showDesktop: true,
            nowPlayingWidth: 96,
            monitorWidth: 58,
            controlCenter: true,
            clockWidth: 76
        )
        XCTAssertEqual(narrow.nowPlayingWidth, 0)
        XCTAssertEqual(narrow.monitorWidth, 0)
        XCTAssertEqual(narrow.controlCenterWidth, 32)
        XCTAssertEqual(narrow.clockWidth, 76)
        XCTAssertEqual(narrow.visible, 2)
    }

    func testNowPlayingStateDisplayFormatting() {
        let idle = NowPlayingState()
        XCTAssertEqual(idle.displayTitle, "未在播放")
        XCTAssertEqual(idle.compactBarLabel, "")

        let playing = NowPlayingState(
            isActive: true,
            isPlaying: true,
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            appName: "音乐",
            bundleIdentifier: "com.apple.Music",
            duration: 269,
            position: 42
        )
        XCTAssertEqual(playing.displayTitle, "晴天")
        XCTAssertEqual(playing.compactBarLabel, "晴天")
        XCTAssertTrue(playing.tooltip.contains("晴天"))
        XCTAssertTrue(playing.tooltip.contains("周杰伦"))
    }

    func testSystemMonitorTrayFormatterRespectsOrderAndToggles() {
        var snap = SystemMetricsCollector.Snapshot()
        snap.cpuPercent = 42
        snap.memoryPercent = 65
        snap.temperatureCelsius = 76
        snap.diskUsedPercent = 84

        var cfg = SystemMonitorConfig()
        cfg.showCPU = true
        cfg.showMemory = false
        cfg.showTemperature = true
        cfg.showFan = false
        cfg.showBattery = false
        cfg.showDisk = true
        cfg.metricOrder = [.disk, .temperature, .cpu, .memory, .fan, .battery, .gpu, .network]

        let cells = SystemMonitorTrayFormatter.cells(snapshot: snap, config: cfg, isLowPower: false)
        XCTAssertEqual(cells.map(\.label), ["DSK", "TMP", "CPU"])
        XCTAssertEqual(cells.map(\.value), ["84%", "76°", "42%"])
        XCTAssertEqual(cells[0].alert, .warning)
        XCTAssertEqual(cells[1].alert, .warning)
        XCTAssertEqual(cells[2].alert, .normal)

        let stackedW = SystemMonitorTrayFormatter.preferredWidth(cells: cells, stacked: true, compact: false)
        let singleW = SystemMonitorTrayFormatter.preferredWidth(cells: cells, stacked: false, compact: false)
        XCTAssertGreaterThan(singleW, stackedW)
    }

    func testLRCParserParsesTimestampsAndFindsActiveLine() {
        let raw = """
        [ti:晴天]
        [00:05.20]故事的小黄花
        [00:10.50][01:02.00]从出生那年就飘着
        [00:15.00]童年的荡秋千
        """
        let lines = LRCParser.parse(raw)
        XCTAssertEqual(lines.count, 4)
        XCTAssertEqual(lines[0].text, "故事的小黄花")
        XCTAssertEqual(lines[1].text, "从出生那年就飘着")
        XCTAssertEqual(lines[2].text, "童年的荡秋千")
        XCTAssertEqual(lines[3].text, "从出生那年就飘着")
        XCTAssertEqual(LRCParser.activeIndex(in: lines, at: 1.0), nil)
        XCTAssertEqual(LRCParser.activeIndex(in: lines, at: 6.0), 0)
        XCTAssertEqual(LRCParser.activeIndex(in: lines, at: 12.0), 1)
        XCTAssertEqual(LRCParser.activeIndex(in: lines, at: 65.0), 3)
    }

    func testInputSourceShortBadgeFormatting() {
        XCTAssertEqual(InputSourceController.shortBadge(name: "ABC", id: "com.apple.keylayout.ABC"), "A")
        XCTAssertEqual(InputSourceController.shortBadge(name: "微信输入法", id: "com.tencent.inputmethod.wetype"), "微")
        XCTAssertEqual(InputSourceController.shortBadge(name: "简体拼音", id: "com.apple.inputmethod.SCIM.ITABC"), "拼")
        XCTAssertEqual(InputSourceController.shortBadge(name: "Hiragana", id: "com.apple.inputmethod.Kotoeri.Japanese"), "あ")
    }

    func testClashConfigParserExtractsControllerAndSecret() {
        let yaml = """
        # Clash Verge config
        mixed-port: 7897
        external-controller: '127.0.0.1:9097'
        secret: "my-local-secret" # comment
        """
        let parsed = ClashConfigParser.extractControllerAndSecret(from: yaml)
        XCTAssertEqual(parsed.endpoint, "http://127.0.0.1:9097")
        XCTAssertEqual(parsed.secret, "my-local-secret")
    }

    func testQQMusicParserParsesTrackAndTime() {
        let parsed = QQMusicParser.parseTitleAndArtist("晴天 - 周杰伦 - QQ音乐")
        XCTAssertEqual(parsed?.title, "晴天")
        XCTAssertEqual(parsed?.artist, "周杰伦")
        XCTAssertNil(QQMusicParser.parseTitleAndArtist("QQ音乐"))

        let barParsed = QQMusicParser.parseTitleAndArtist("歌曲名：Devil in Disguise - 歌手名：Marino")
        XCTAssertEqual(barParsed?.title, "Devil in Disguise")
        XCTAssertEqual(barParsed?.artist, "Marino")

        let cnBarParsed = QQMusicParser.parseTitleAndArtist("歌曲名：稻香 - 歌手名：周杰伦")
        XCTAssertEqual(cnBarParsed?.title, "稻香")
        XCTAssertEqual(cnBarParsed?.artist, "周杰伦")

        XCTAssertEqual(QQMusicParser.parsePlayPauseState("暂停播放"), true)
        XCTAssertEqual(QQMusicParser.parsePlayPauseState("暂停"), true)
        XCTAssertEqual(QQMusicParser.parsePlayPauseState("Pause"), true)
        XCTAssertEqual(QQMusicParser.parsePlayPauseState("开始播放"), false)
        XCTAssertEqual(QQMusicParser.parsePlayPauseState("播放"), false)
        XCTAssertEqual(QQMusicParser.parsePlayPauseState("Play"), false)
        XCTAssertNil(QQMusicParser.parsePlayPauseState("播放列表"))

        XCTAssertEqual(
            QQMusicParser.cleanedTrackTitle("Happy（《神偷奶爸2》电影主题曲）"),
            "Happy"
        )
        XCTAssertEqual(
            QQMusicParser.cleanedTrackTitle("Flashlight (From \"Pitch Perfect 2\" Soundtrack)（《完美音调2》电影主题曲）"),
            "Flashlight"
        )
        XCTAssertEqual(
            QQMusicParser.cleanedTrackTitle("Uptown Funk (Explicit)"),
            "Uptown Funk"
        )

        XCTAssertTrue(QQMusicParser.artistMatches(target: "Alex G", candidate: "Alex G"))
        XCTAssertTrue(QQMusicParser.artistMatches(target: "Dua Lipa / 华莎", candidate: "Dua Lipa"))
        XCTAssertFalse(QQMusicParser.artistMatches(target: "Alex G", candidate: "Skrillex"))
        XCTAssertTrue(QQMusicParser.titleMatches(target: "Happy（《神偷奶爸2》电影主题曲）", candidate: "Happy"))
        XCTAssertFalse(QQMusicParser.titleMatches(target: "Butterflies", candidate: "Fireflies"))

        let pair1 = QQMusicParser.parseTimePair(from: ["晴天", "01:23 / 04:29"])
        XCTAssertEqual(pair1?.position, 83)
        XCTAssertEqual(pair1?.duration, 269)

        let pair2 = QQMusicParser.parseTimePair(from: ["00:45", "03:50"])
        XCTAssertEqual(pair2?.position, 45)
        XCTAssertEqual(pair2?.duration, 230)
    }

    func testAgentQuotaParserParsesCodexAndCustomJSON() {
        let codexLine = #"{"timestamp":"2026-12-26T09:00:00.000Z","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":125000}},"rate_limits":{"plan_type":"prolite","primary":{"used_percent":20.0,"window_minutes":10080,"resets_at":1798851895},"credits":{"has_credits":true,"balance":"44373.64"}}}}"#
        let parsed = AgentQuotaParser.parseCodexRateLimits(lines: [codexLine])
        XCTAssertEqual(parsed?.plan, "prolite")
        XCTAssertEqual(parsed?.primary?.remainingPercent, 80.0)
        XCTAssertEqual(parsed?.primary?.label, "周额度 (7d)")
        XCTAssertEqual(parsed?.credits, "44.4K")
        XCTAssertEqual(parsed?.totalTokens, 125000)

        let customJSON = #"{"name":"Claude Code","barLabel":"Claude","plan":"Max","primary":{"label":"5h 窗口","remainingPercent":72}}"#.data(using: .utf8)!
        let card = AgentQuotaParser.parseCustomQuotaJSON(customJSON, fallbackID: "claude", mtime: nil)
        XCTAssertEqual(card?.name, "Claude Code")
        XCTAssertEqual(card?.barLabel, "Claude")
        XCTAssertEqual(card?.headlineRemainingPercent, 72)

        let agyLines = [
            #"{"type":"USER_INPUT","content":"hi"}"#,
            #"{"type":"PLANNER_RESPONSE","model":"Gemini Neon","input_tokens":12000,"cache_read_tokens":9000,"output_tokens":800,"tool_calls":[{"name":"read_file"},{"name":"edit_file"}]}"#
        ]
        let agy = AgentQuotaParser.parseAntigravityTranscript(lines: agyLines)
        XCTAssertEqual(agy.model, "Gemini Neon")
        XCTAssertEqual(agy.inputTokens, 12000)
        XCTAssertEqual(agy.cacheReadTokens, 9000)
        XCTAssertEqual(agy.outputTokens, 800)
        XCTAssertEqual(agy.toolCalls, 2)
        XCTAssertEqual(agy.plannerTurns, 1)

        let dsJSON = #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"42.50","granted_balance":"2.50","topped_up_balance":"40.00"}]}"#.data(using: .utf8)!
        let ds = AgentQuotaParser.parseDeepSeekBalance(dsJSON)
        XCTAssertEqual(ds?.isAvailable, true)
        XCTAssertEqual(ds?.formattedTotal, "¥42.50")
        XCTAssertEqual(ds?.toppedUpBalance, "40.00")
        XCTAssertEqual(ds?.grantedBalance, "2.50")

        let agyUsageJSON = #"{"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.44,"reset_time":"2026-12-28T01:17:56Z"},{"window":"5h","remaining_fraction":0.58,"reset_time":"2026-12-26T11:25:23Z"}]},{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":1}]}]}}}"#.data(using: .utf8)!
        let agyWins = AgentQuotaParser.parseAntigravityUsageJSON(agyUsageJSON)
        XCTAssertEqual(agyWins.count, 3)
        XCTAssertEqual(agyWins[0].label, "Gemini · 周额度")
        XCTAssertEqual(Int(round(agyWins[0].remainingPercent)), 44)
        XCTAssertEqual(agyWins[1].label, "Gemini · 5h")
        XCTAssertEqual(Int(round(agyWins[1].remainingPercent)), 58)
        XCTAssertEqual(agyWins[2].label, "Claude/GPT · 周额度")
        XCTAssertEqual(Int(round(agyWins[2].remainingPercent)), 100)
    }

    func testQQMusicReconcilePrefersLiveAXOverStaleMediaRemote() {
        let axState = NowPlayingState(
            isActive: true,
            isPlaying: true,
            title: "Blank Space",
            artist: "Tiffany Alvord",
            album: "",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 0,
            position: 0,
            artworkData: nil
        )
        let staleMR = NowPlayingState(
            isActive: true,
            isPlaying: true,
            title: "Habits",
            artist: "Tove Lo",
            album: "Queen of the Clouds",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 209,
            position: 45,
            artworkData: Data([0xAA, 0xBB])
        )
        let query = QQMusicQueryResult(state: axState, hasLiveTrack: true, hasDefinitivePlayState: true)
        let res = QQMusicParser.reconcile(qq: query, mediaRemote: staleMR, lastTrack: ("Habits", "Tove Lo"))
        XCTAssertEqual(res.state.title, "Blank Space")
        XCTAssertEqual(res.state.artist, "Tiffany Alvord")
        XCTAssertNil(res.state.artworkData)
        XCTAssertEqual(res.state.duration, 0)
        XCTAssertEqual(res.updatedLastTrack?.title, "Blank Space")
    }

    func testQQMusicReconcileBorrowsArtworkAndTimingWhenTitlesMatch() {
        let axState = NowPlayingState(
            isActive: true,
            isPlaying: true,
            title: "Gasoline",
            artist: "Halsey",
            album: "",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 0,
            position: 0,
            artworkData: nil
        )
        let matchingMR = NowPlayingState(
            isActive: true,
            isPlaying: true,
            title: "Gasoline (Explicit)",
            artist: "Halsey",
            album: "BADLANDS",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 199,
            position: 62,
            artworkData: Data([0x01, 0x02, 0x03])
        )
        let query = QQMusicQueryResult(state: axState, hasLiveTrack: true, hasDefinitivePlayState: true)
        let res = QQMusicParser.reconcile(qq: query, mediaRemote: matchingMR, lastTrack: nil)
        XCTAssertEqual(res.state.title, "Gasoline")
        XCTAssertEqual(res.state.artworkData, Data([0x01, 0x02, 0x03]))
        XCTAssertEqual(res.state.duration, 199)
        XCTAssertEqual(res.state.position, 62)
    }

    func testQQMusicReconcileFallsBackToMediaRemoteWhenAXHasNoWindow() {
        let emptyAX = NowPlayingState(
            isActive: true,
            isPlaying: false,
            title: "",
            artist: "",
            album: "",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 0,
            position: 0,
            artworkData: nil
        )
        let liveMR = NowPlayingState(
            isActive: true,
            isPlaying: true,
            title: "Gasoline (Explicit)",
            artist: "Halsey",
            album: "BADLANDS",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 199,
            position: 33,
            artworkData: Data([0xDE, 0xAD])
        )
        let query = QQMusicQueryResult(state: emptyAX, hasLiveTrack: false, hasDefinitivePlayState: false)
        let res = QQMusicParser.reconcile(qq: query, mediaRemote: liveMR, lastTrack: nil)
        XCTAssertEqual(res.state.title, "Gasoline (Explicit)")
        XCTAssertEqual(res.state.artist, "Halsey")
        XCTAssertTrue(res.state.isPlaying)
        XCTAssertEqual(res.state.artworkData, Data([0xDE, 0xAD]))
        XCTAssertEqual(res.updatedLastTrack?.title, "Gasoline (Explicit)")
    }

    func testQQMusicReconcilePrefersUpdatedMediaRemoteOverStaleLastTrackWhenBackgrounded() {
        let emptyAX = NowPlayingState(
            isActive: true,
            isPlaying: true,
            title: "",
            artist: "",
            album: "",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 0,
            position: 0,
            artworkData: nil
        )
        let updatedMR = NowPlayingState(
            isActive: true,
            isPlaying: true,
            title: "New Song",
            artist: "New Artist",
            album: "",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 210,
            position: 5,
            artworkData: Data([0x10])
        )
        let query = QQMusicQueryResult(state: emptyAX, hasLiveTrack: false, hasDefinitivePlayState: true)
        let res = QQMusicParser.reconcile(qq: query, mediaRemote: updatedMR, lastTrack: ("Old Song", "Old Artist"))
        XCTAssertEqual(res.state.title, "New Song")
        XCTAssertEqual(res.state.artist, "New Artist")
        XCTAssertTrue(res.state.isPlaying)
        XCTAssertEqual(res.updatedLastTrack?.title, "New Song")
    }

    func testQQMusicReconcileDoesNotLetStaleBackgroundMenuOverrideMediaRemotePlaying() {
        let staleMenuAX = NowPlayingState(
            isActive: true,
            isPlaying: false,
            title: "",
            artist: "",
            album: "",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 0,
            position: 0,
            artworkData: nil
        )
        let liveMR = NowPlayingState(
            isActive: true,
            isPlaying: true,
            title: "Gasoline",
            artist: "Halsey",
            album: "BADLANDS",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 199,
            position: 42,
            artworkData: nil
        )
        // Window closed via red X -> AXMenuBar lags behind and reports isPlaying=false, while MediaRemote is playing.
        let query = QQMusicQueryResult(state: staleMenuAX, hasLiveTrack: false, hasDefinitivePlayState: true, isCoreAudioActive: true)
        let res = QQMusicParser.reconcile(qq: query, mediaRemote: liveMR, lastTrack: nil)
        XCTAssertEqual(res.state.title, "Gasoline")
        XCTAssertTrue(res.state.isPlaying)
    }

    func testQQMusicReconcileAllowsUnattributedMediaRemoteWhenPIDTimedOut() {
        let emptyAX = NowPlayingState(
            isActive: true,
            isPlaying: false,
            title: "",
            artist: "",
            album: "",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: 0,
            position: 0,
            artworkData: nil
        )
        let unattributedMR = NowPlayingState(
            isActive: true,
            isPlaying: true,
            title: "Blank Space",
            artist: "Tiffany Alvord",
            album: "",
            appName: "正在播放",
            bundleIdentifier: nil,
            duration: 215,
            position: 18,
            artworkData: nil
        )
        let query = QQMusicQueryResult(state: emptyAX, hasLiveTrack: false, hasDefinitivePlayState: false)
        let res = QQMusicParser.reconcile(qq: query, mediaRemote: unattributedMR, lastTrack: nil, allowUnattributedMR: true)
        XCTAssertEqual(res.state.title, "Blank Space")
        XCTAssertEqual(res.state.bundleIdentifier, "com.tencent.QQMusicMac")
        XCTAssertTrue(res.state.isPlaying)
    }

    func testCaffeinateAssertionPolicyDowngradesOnManualLockAndRestoresOnUnlock() {
        let unlocked = CaffeinateAssertionPolicy.resolve(
            preventDisplaySleep: true,
            allowDisplaySleepWhenLocked: true,
            isScreenLocked: false
        )
        XCTAssertTrue(unlocked.preventDisplay)
        XCTAssertFalse(unlocked.downgradedForLock)

        let lockedDowngraded = CaffeinateAssertionPolicy.resolve(
            preventDisplaySleep: true,
            allowDisplaySleepWhenLocked: true,
            isScreenLocked: true
        )
        XCTAssertFalse(lockedDowngraded.preventDisplay)
        XCTAssertTrue(lockedDowngraded.downgradedForLock)

        let lockedNoDowngrade = CaffeinateAssertionPolicy.resolve(
            preventDisplaySleep: true,
            allowDisplaySleepWhenLocked: false,
            isScreenLocked: true
        )
        XCTAssertTrue(lockedNoDowngrade.preventDisplay)
        XCTAssertFalse(lockedNoDowngrade.downgradedForLock)

        let systemOnly = CaffeinateAssertionPolicy.resolve(
            preventDisplaySleep: false,
            allowDisplaySleepWhenLocked: true,
            isScreenLocked: true
        )
        XCTAssertFalse(systemOnly.preventDisplay)
        XCTAssertFalse(systemOnly.downgradedForLock)
    }
}
