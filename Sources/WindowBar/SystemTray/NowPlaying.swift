import ApplicationServices
import Cocoa
import IOKit.hidsystem
import SwiftUI

// MARK: - Synced Lyrics Models & Parser

struct LyricsLine: Equatable, Identifiable {
    let id: Int
    let time: Double
    let text: String
}

enum LRCParser {
    static func parse(_ raw: String) -> [LyricsLine] {
        var entries: [(Double, String)] = []
        let pattern = #"\[(\d{1,2}):(\d{2})(?:[\.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        for line in raw.components(separatedBy: .newlines) {
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = regex.matches(in: line, range: fullRange)
            guard !matches.isEmpty else { continue }

            let textStart = matches.last!.range.location + matches.last!.range.length
            let text = nsLine.substring(from: textStart).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            for m in matches {
                let minStr = nsLine.substring(with: m.range(at: 1))
                let secStr = nsLine.substring(with: m.range(at: 2))
                var frac: Double = 0
                if m.range(at: 3).location != NSNotFound {
                    let fStr = nsLine.substring(with: m.range(at: 3))
                    if let fVal = Double(fStr) {
                        frac = fStr.count == 3 ? fVal / 1000.0 : fVal / 100.0
                    }
                }
                if let mins = Double(minStr), let secs = Double(secStr) {
                    entries.append((mins * 60.0 + secs + frac, text))
                }
            }
        }
        entries.sort { $0.0 < $1.0 }
        return entries.enumerated().map { LyricsLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }

    static func activeIndex(in lines: [LyricsLine], at time: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var low = 0
        var high = lines.count - 1
        var answer: Int? = nil
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= time + 0.15 {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }
}

private struct LRCLibRecord: Decodable {
    let syncedLyrics: String?
    let plainLyrics: String?
}

private final class LyricsCacheStore {
    static let shared = LyricsCacheStore()
    private var memory: [String: (lines: [LyricsLine], synced: Bool)] = [:]
    private let cacheDir: URL?

    private init() {
        if let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = base.appendingPathComponent("WindowBar/lyrics", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            cacheDir = dir
        } else {
            cacheDir = nil
        }
    }

    private func diskURL(for key: String) -> URL? {
        guard let cacheDir else { return nil }
        let safe = key.replacingOccurrences(of: "[^a-zA-Z0-9\\u4e00-\\u9fa5_-]", with: "_", options: .regularExpression)
        let trimmed = String(safe.prefix(120))
        return cacheDir.appendingPathComponent("\(trimmed).lrc")
    }

    func fetch(title: String, artist: String, duration: Double, completion: @escaping ([LyricsLine], Bool) -> Void) {
        let key = "\(title.lowercased())|\(artist.lowercased())"
        if let cached = memory[key] {
            completion(cached.lines, cached.synced)
            return
        }
        if let url = diskURL(for: key), let raw = try? String(contentsOf: url, encoding: .utf8), !raw.isEmpty {
            let parsed = LRCParser.parse(raw)
            if !parsed.isEmpty {
                memory[key] = (parsed, true)
                completion(parsed, true)
                return
            }
            let plain = raw.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .enumerated()
                .map { LyricsLine(id: $0.offset, time: 0, text: $0.element) }
            if !plain.isEmpty {
                memory[key] = (plain, false)
                completion(plain, false)
                return
            }
        }

        // Network lookup via lrclib.net (free public synced-lyrics database)
        var comps = URLComponents(string: "https://lrclib.net/api/get")!
        var items = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: artist)) }
        if duration > 1 { items.append(URLQueryItem(name: "duration", value: "\(Int(round(duration)))")) }
        comps.queryItems = items

        guard let reqURL = comps.url else { completion([], false); return }
        var req = URLRequest(url: reqURL, timeoutInterval: 8)
        req.setValue("WindowBar/0.12 (macOS)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, _ in
            if let http = response as? HTTPURLResponse, http.statusCode == 200,
               let data, let rec = try? JSONDecoder().decode(LRCLibRecord.self, from: data) {
                if let synced = rec.syncedLyrics, !synced.isEmpty {
                    let parsed = LRCParser.parse(synced)
                    if !parsed.isEmpty {
                        self?.save(key: key, raw: synced, lines: parsed, synced: true)
                        completion(parsed, true)
                        return
                    }
                }
                if let plain = rec.plainLyrics, !plain.isEmpty {
                    let lines = plain.components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .enumerated()
                        .map { LyricsLine(id: $0.offset, time: 0, text: $0.element) }
                    if !lines.isEmpty {
                        self?.save(key: key, raw: plain, lines: lines, synced: false)
                        completion(lines, false)
                        return
                    }
                }
            }
            // Fallback: fuzzy search endpoint
            self?.searchFallback(key: key, title: title, artist: artist, completion: completion)
        }.resume()
    }

    private func searchFallback(key: String, title: String, artist: String, completion: @escaping ([LyricsLine], Bool) -> Void) {
        var comps = URLComponents(string: "https://lrclib.net/api/search")!
        let query = artist.isEmpty ? title : "\(title) \(artist)"
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps.url else { completion([], false); return }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("WindowBar/0.12 (macOS)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let data, let list = try? JSONDecoder().decode([LRCLibRecord].self, from: data), !list.isEmpty else {
                completion([], false)
                return
            }
            if let bestSynced = list.first(where: { !($0.syncedLyrics ?? "").isEmpty }),
               let raw = bestSynced.syncedLyrics {
                let parsed = LRCParser.parse(raw)
                if !parsed.isEmpty {
                    self?.save(key: key, raw: raw, lines: parsed, synced: true)
                    completion(parsed, true)
                    return
                }
            }
            if let bestPlain = list.first(where: { !($0.plainLyrics ?? "").isEmpty }),
               let raw = bestPlain.plainLyrics {
                let lines = raw.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .enumerated()
                    .map { LyricsLine(id: $0.offset, time: 0, text: $0.element) }
                if !lines.isEmpty {
                    self?.save(key: key, raw: raw, lines: lines, synced: false)
                    completion(lines, false)
                    return
                }
            }
            completion([], false)
        }.resume()
    }

    private func save(key: String, raw: String, lines: [LyricsLine], synced: Bool) {
        memory[key] = (lines, synced)
        if let url = diskURL(for: key) {
            try? raw.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - Now Playing State

struct NowPlayingState: Equatable {
    var isActive: Bool = false
    var isPlaying: Bool = false
    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var appName: String = ""
    var bundleIdentifier: String? = nil
    var duration: Double = 0
    var position: Double = 0
    var artworkData: Data? = nil

    var displayTitle: String {
        if !title.isEmpty { return title }
        if !appName.isEmpty { return appName }
        return "未在播放"
    }

    var compactBarLabel: String {
        guard isActive else { return "" }
        if !title.isEmpty { return title }
        return appName
    }

    var tooltip: String {
        guard isActive else { return "正在播放 · 点击打开媒体控制" }
        var parts: [String] = []
        if !title.isEmpty { parts.append(title) }
        if !artist.isEmpty { parts.append(artist) }
        if !appName.isEmpty { parts.append("[\(appName)]") }
        return parts.joined(separator: " — ")
    }
}

// MARK: - Native Now Playing Engine

final class NowPlayingEngine: ObservableObject {
    static let shared = NowPlayingEngine()

    @Published private(set) var state = NowPlayingState()
    @Published private(set) var lyrics: [LyricsLine] = []
    @Published private(set) var isSyncedLyrics: Bool = false
    @Published private(set) var isLoadingLyrics: Bool = false
    @Published private(set) var activeLyricIndex: Int? = nil
    @Published private(set) var currentLyricLine: String = ""
    @Published var showLyricsInBar: Bool {
        didSet {
            UserDefaults.standard.set(showLyricsInBar, forKey: "nowPlayingShowLyricsInBar")
        }
    }

    var onStateChanged: ((NowPlayingState) -> Void)?

    private let pollQueue = DispatchQueue(label: "windowbar.nowplaying.poll", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var lyricSyncTimer: Timer?
    private var positionAnchorTime: Double = 0
    private var positionAnchorDate: Date = Date()
    private var currentTrackKey: String = ""
    private var isSleeping = false
    private var started = false

    private typealias MRGetInfoFn = @convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void
    private typealias MRGetPlayingFn = @convention(c) (DispatchQueue, @escaping (Bool) -> Void) -> Void
    private var mrGetInfo: MRGetInfoFn?
    private var mrGetPlaying: MRGetPlayingFn?

    private init() {
        if UserDefaults.standard.object(forKey: "nowPlayingShowLyricsInBar") != nil {
            self.showLyricsInBar = UserDefaults.standard.bool(forKey: "nowPlayingShowLyricsInBar")
        } else {
            self.showLyricsInBar = true
        }
        loadMediaRemoteSymbols()
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isSleeping = true
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isSleeping = false
            self?.refreshNow()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        let t = DispatchSource.makeTimerSource(queue: pollQueue)
        t.schedule(deadline: .now() + 0.5, repeating: .seconds(2), leeway: .milliseconds(300))
        t.setEventHandler { [weak self] in
            self?.pollTick()
        }
        t.resume()
        timer = t

        DispatchQueue.main.async { [weak self] in
            let sync = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
                self?.updateActiveLyric()
            }
            RunLoop.main.add(sync, forMode: .common)
            self?.lyricSyncTimer = sync
        }
    }

    func refreshNow() {
        pollQueue.async { [weak self] in
            self?.pollTick()
        }
    }

    private func loadMediaRemoteSymbols() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY) else { return }
        if let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo") {
            mrGetInfo = unsafeBitCast(sym, to: MRGetInfoFn.self)
        }
        if let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") {
            mrGetPlaying = unsafeBitCast(sym, to: MRGetPlayingFn.self)
        }
    }

    private func pollTick() {
        guard !isSleeping else { return }

        if let fromMR = queryMediaRemote(), fromMR.isActive {
            publish(fromMR)
            return
        }

        let running = NSWorkspace.shared.runningApplications
        let runningBundleIDs = Set(running.compactMap(\.bundleIdentifier))

        if runningBundleIDs.contains("com.apple.Music"), let music = queryAppleMusic() {
            publish(music)
            return
        }
        if runningBundleIDs.contains("com.spotify.client"), let spotify = querySpotify() {
            publish(spotify)
            return
        }
        if let qqApp = running.first(where: { $0.bundleIdentifier == "com.tencent.QQMusicMac" }) {
            let qqState = queryQQMusic(pid: qqApp.processIdentifier)
            publish(qqState)
            return
        }

        let knownPlayers: [(bundleID: String, name: String)] = [
            ("com.netease.163music", "网易云音乐"),
            ("com.colliderli.iina", "IINA")
        ]
        for player in knownPlayers where runningBundleIDs.contains(player.bundleID) {
            let fallback = NowPlayingState(
                isActive: true,
                isPlaying: state.bundleIdentifier == player.bundleID ? state.isPlaying : false,
                title: player.name,
                artist: "点击控制播放",
                album: "",
                appName: player.name,
                bundleIdentifier: player.bundleID,
                duration: 0,
                position: 0,
                artworkData: nil
            )
            publish(fallback)
            return
        }

        publish(NowPlayingState())
    }

    private func publish(_ next: NowPlayingState) {
        DispatchQueue.main.async {
            self.positionAnchorTime = next.position
            self.positionAnchorDate = Date()

            let trackKey = (next.isActive && next.duration > 1 && !next.title.isEmpty)
                ? "\(next.title)|\(next.artist)"
                : ""

            if trackKey != self.currentTrackKey {
                self.currentTrackKey = trackKey
                self.lyrics = []
                self.isSyncedLyrics = false
                self.activeLyricIndex = nil
                self.currentLyricLine = ""
                if !trackKey.isEmpty {
                    self.loadLyrics(title: next.title, artist: next.artist, duration: next.duration, expectedKey: trackKey)
                }
            }

            if self.state != next {
                self.state = next
                self.onStateChanged?(next)
            }
            self.updateActiveLyric()
        }
    }

    private func loadLyrics(title: String, artist: String, duration: Double, expectedKey: String) {
        isLoadingLyrics = true
        LyricsCacheStore.shared.fetch(title: title, artist: artist, duration: duration) { [weak self] lines, synced in
            DispatchQueue.main.async {
                guard let self, self.currentTrackKey == expectedKey else { return }
                self.isLoadingLyrics = false
                self.lyrics = lines
                self.isSyncedLyrics = synced
                self.updateActiveLyric()
            }
        }
    }

    private func interpolatedPosition() -> Double {
        guard state.isPlaying else { return positionAnchorTime }
        let elapsed = Date().timeIntervalSince(positionAnchorDate)
        let est = positionAnchorTime + max(0, elapsed)
        return state.duration > 0 ? min(state.duration, est) : est
    }

    private func updateActiveLyric() {
        guard state.isActive, isSyncedLyrics, !lyrics.isEmpty else {
            if activeLyricIndex != nil { activeLyricIndex = nil }
            if !currentLyricLine.isEmpty { currentLyricLine = "" }
            return
        }
        let pos = interpolatedPosition()
        let idx = LRCParser.activeIndex(in: lyrics, at: pos)
        if activeLyricIndex != idx {
            activeLyricIndex = idx
        }
        let text = idx.map { lyrics[$0].text } ?? ""
        if currentLyricLine != text {
            currentLyricLine = text
        }
    }

    private func queryMediaRemote() -> NowPlayingState? {
        guard let mrGetInfo else { return nil }
        let sem = DispatchSemaphore(value: 0)
        var info: [String: Any] = [:]
        mrGetInfo(pollQueue) { dict in
            info = dict
            sem.signal()
        }
        guard sem.wait(timeout: .now() + 0.35) == .success, !info.isEmpty else { return nil }

        let title = (info["kMRMediaRemoteNowPlayingInfoTitle"] as? String) ?? ""
        guard !title.isEmpty else { return nil }
        let artist = (info["kMRMediaRemoteNowPlayingInfoArtist"] as? String) ?? ""
        let album = (info["kMRMediaRemoteNowPlayingInfoAlbum"] as? String) ?? ""
        let duration = (info["kMRMediaRemoteNowPlayingInfoDuration"] as? Double) ?? 0
        let elapsed = (info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? Double) ?? 0
        let rate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double) ?? 0
        let artwork = info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data

        var playing = rate > 0
        if let mrGetPlaying {
            let pSem = DispatchSemaphore(value: 0)
            mrGetPlaying(pollQueue) { flag in
                playing = flag
                pSem.signal()
            }
            _ = pSem.wait(timeout: .now() + 0.2)
        }

        return NowPlayingState(
            isActive: true,
            isPlaying: playing,
            title: title,
            artist: artist,
            album: album,
            appName: "正在播放",
            bundleIdentifier: nil,
            duration: duration,
            position: elapsed,
            artworkData: artwork
        )
    }

    private func queryAppleMusic() -> NowPlayingState? {
        let script = """
        tell application "Music"
            if player state is stopped then return ""
            set st to (player state as string)
            set tName to name of current track
            set tArtist to artist of current track
            set tAlbum to album of current track
            set tDur to duration of current track
            set tPos to player position
            return st & "|||" & tName & "|||" & tArtist & "|||" & tAlbum & "|||" & tDur & "|||" & tPos
        end tell
        """
        guard let output = runAppleScript(script), !output.isEmpty else { return nil }
        let parts = output.components(separatedBy: "|||")
        guard parts.count >= 6 else { return nil }
        let isPlaying = parts[0].lowercased() == "playing"
        return NowPlayingState(
            isActive: true,
            isPlaying: isPlaying,
            title: parts[1],
            artist: parts[2],
            album: parts[3],
            appName: "音乐",
            bundleIdentifier: "com.apple.Music",
            duration: Double(parts[4]) ?? 0,
            position: Double(parts[5]) ?? 0,
            artworkData: nil
        )
    }

    private func querySpotify() -> NowPlayingState? {
        let script = """
        tell application "Spotify"
            if player state is stopped then return ""
            set st to (player state as string)
            set tName to name of current track
            set tArtist to artist of current track
            set tAlbum to album of current track
            set tDur to (duration of current track) / 1000
            set tPos to player position
            return st & "|||" & tName & "|||" & tArtist & "|||" & tAlbum & "|||" & tDur & "|||" & tPos
        end tell
        """
        guard let output = runAppleScript(script), !output.isEmpty else { return nil }
        let parts = output.components(separatedBy: "|||")
        guard parts.count >= 6 else { return nil }
        let isPlaying = parts[0].lowercased() == "playing"
        return NowPlayingState(
            isActive: true,
            isPlaying: isPlaying,
            title: parts[1],
            artist: parts[2],
            album: parts[3],
            appName: "Spotify",
            bundleIdentifier: "com.spotify.client",
            duration: Double(parts[4]) ?? 0,
            position: Double(parts[5]) ?? 0,
            artworkData: nil
        )
    }

    // MARK: - Native QQ Music Adapter (AXUIElement + Menu Bar + CoreAudio)

    private func queryQQMusic(pid: pid_t) -> NowPlayingState {
        let appEl = AXUIElementCreateApplication(pid)
        var title = ""
        var artist = ""
        var isPlaying = AppVolumeController.shared.sessions.first(where: { $0.id == pid })?.isRunningOutput ?? false
        var position: Double = 0
        var duration: Double = 0

        // 1. Check QQ Music menu bar ("控制" -> "暂停" means currently playing, "播放" means paused)
        if let menuPlaying = Self.axDetectMenuPlayingState(appEl: appEl) {
            isPlaying = menuPlaying
        }

        // 2. Inspect main window title and playback bar AX elements (depth-bounded, fast)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winRef) == .success,
           let windows = winRef as? [AXUIElement] {
            for win in windows {
                if let winTitle = Self.axString(win, kAXTitleAttribute),
                   let parsed = QQMusicParser.parseTitleAndArtist(winTitle) {
                    title = parsed.title
                    artist = parsed.artist
                    break
                }
            }

            if let mainWin = windows.first {
                let collected = Self.axCollectPlaybackInfo(root: mainWin, maxNodes: 260)
                if let btnPlaying = collected.isPlaying {
                    isPlaying = btnPlaying
                }
                if let pair = QQMusicParser.parseTimePair(from: collected.texts) {
                    position = pair.position
                    duration = pair.duration
                }
                if title.isEmpty {
                    for text in collected.texts {
                        if let parsed = QQMusicParser.parseTitleAndArtist(text) {
                            title = parsed.title
                            artist = parsed.artist
                            break
                        }
                    }
                }
            }
        }

        // 3. Fallback: read CGWindowList title if AX window list was empty (e.g. minimized)
        if title.isEmpty,
           let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in list {
                guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid,
                      let name = info[kCGWindowName as String] as? String,
                      let parsed = QQMusicParser.parseTitleAndArtist(name) else { continue }
                title = parsed.title
                artist = parsed.artist
                break
            }
        }

        return NowPlayingState(
            isActive: true,
            isPlaying: isPlaying,
            title: title.isEmpty ? "QQ音乐" : title,
            artist: artist,
            album: "",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: duration,
            position: position,
            artworkData: nil
        )
    }

    private static func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success else { return nil }
        return val as? String
    }

    private static func axDetectMenuPlayingState(appEl: AXUIElement) -> Bool? {
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &barRef) == .success,
              let bar = barRef else { return nil }
        let barEl = bar as! AXUIElement
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barEl, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let topItems = childrenRef as? [AXUIElement] else { return nil }
        for item in topItems {
            let t = axString(item, kAXTitleAttribute) ?? ""
            guard t.contains("控制") || t.lowercased().contains("play") || t.lowercased().contains("control") else { continue }
            var subRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &subRef) == .success,
                  let menus = subRef as? [AXUIElement], let menu = menus.first else { continue }
            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                  let entries = itemsRef as? [AXUIElement] else { continue }
            for entry in entries {
                let title = axString(entry, kAXTitleAttribute) ?? ""
                if title == "暂停" || title.lowercased() == "pause" { return true }
                if title == "播放" || title.lowercased() == "play" { return false }
            }
        }
        return nil
    }

    private static func axPressQQMusicMenuItem(pid: pid_t, titles: [String]) -> Bool {
        let appEl = AXUIElementCreateApplication(pid)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &barRef) == .success,
              let bar = barRef else { return false }
        let barEl = bar as! AXUIElement
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barEl, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let topItems = childrenRef as? [AXUIElement] else { return false }
        for item in topItems {
            let t = axString(item, kAXTitleAttribute) ?? ""
            guard t.contains("控制") || t.lowercased().contains("play") || t.lowercased().contains("control") else { continue }
            var subRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &subRef) == .success,
                  let menus = subRef as? [AXUIElement], let menu = menus.first else { continue }
            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                  let entries = itemsRef as? [AXUIElement] else { continue }
            for entry in entries {
                let entryTitle = axString(entry, kAXTitleAttribute) ?? ""
                if titles.contains(where: { entryTitle.caseInsensitiveCompare($0) == .orderedSame || entryTitle.contains($0) }) {
                    return AXUIElementPerformAction(entry, kAXPressAction as CFString) == .success
                }
            }
        }
        return false
    }

    private static func axCollectPlaybackInfo(root: AXUIElement, maxNodes: Int) -> (texts: [String], isPlaying: Bool?) {
        var queue: [AXUIElement] = [root]
        var visited = 0
        var texts: [String] = []
        var isPlaying: Bool? = nil

        while !queue.isEmpty && visited < maxNodes {
            let node = queue.removeFirst()
            visited += 1
            let role = axString(node, kAXRoleAttribute) ?? ""
            if role == kAXStaticTextRole as String {
                if let val = axString(node, kAXValueAttribute), !val.isEmpty {
                    texts.append(val)
                } else if let title = axString(node, kAXTitleAttribute), !title.isEmpty {
                    texts.append(title)
                }
            } else if role == kAXButtonRole as String, isPlaying == nil {
                let desc = (axString(node, kAXDescriptionAttribute) ?? "") + " " + (axString(node, kAXTitleAttribute) ?? "")
                if desc.contains("暂停") || desc.lowercased().contains("pause") {
                    isPlaying = true
                } else if desc == "播放" || desc.contains("播放 ") || desc.lowercased() == "play" {
                    isPlaying = false
                }
            }
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children where queue.count + visited < maxNodes {
                    queue.append(child)
                }
            }
        }
        return (texts, isPlaying)
    }

    private func runAppleScript(_ source: String) -> String? {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let result = script.executeAndReturnError(&error)
        guard error == nil else { return nil }
        return result.stringValue
    }

    // MARK: - Playback Controls

    func togglePlayPause() {
        let bundle = state.bundleIdentifier
        pollQueue.async { [weak self] in
            if bundle == "com.apple.Music" {
                _ = self?.runAppleScript("tell application \"Music\" to playpause")
            } else if bundle == "com.spotify.client" {
                _ = self?.runAppleScript("tell application \"Spotify\" to playpause")
            } else if bundle == "com.tencent.QQMusicMac",
                      let pid = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundle })?.processIdentifier,
                      Self.axPressQQMusicMenuItem(pid: pid, titles: ["暂停", "播放", "Pause", "Play"]) {
                // Controlled directly via QQ Music native menu bar
            } else {
                Self.sendMediaKey(NX_KEYTYPE_PLAY)
                DispatchQueue.main.async {
                    if let self, self.state.isActive {
                        var updated = self.state
                        updated.isPlaying.toggle()
                        self.state = updated
                        self.onStateChanged?(updated)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self?.refreshNow()
            }
        }
    }

    func nextTrack() {
        let bundle = state.bundleIdentifier
        pollQueue.async { [weak self] in
            if bundle == "com.apple.Music" {
                _ = self?.runAppleScript("tell application \"Music\" to next track")
            } else if bundle == "com.spotify.client" {
                _ = self?.runAppleScript("tell application \"Spotify\" to next track")
            } else if bundle == "com.tencent.QQMusicMac",
                      let pid = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundle })?.processIdentifier,
                      Self.axPressQQMusicMenuItem(pid: pid, titles: ["下一首", "Next"]) {
                // Controlled directly via QQ Music native menu bar
            } else {
                Self.sendMediaKey(NX_KEYTYPE_NEXT)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self?.refreshNow()
            }
        }
    }

    func previousTrack() {
        let bundle = state.bundleIdentifier
        pollQueue.async { [weak self] in
            if bundle == "com.apple.Music" {
                _ = self?.runAppleScript("tell application \"Music\" to previous track")
            } else if bundle == "com.spotify.client" {
                _ = self?.runAppleScript("tell application \"Spotify\" to previous track")
            } else if bundle == "com.tencent.QQMusicMac",
                      let pid = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundle })?.processIdentifier,
                      Self.axPressQQMusicMenuItem(pid: pid, titles: ["上一首", "Previous"]) {
                // Controlled directly via QQ Music native menu bar
            } else {
                Self.sendMediaKey(NX_KEYTYPE_PREVIOUS)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self?.refreshNow()
            }
        }
    }

    func seek(to seconds: Double) {
        let bundle = state.bundleIdentifier
        let target = max(0, seconds)
        DispatchQueue.main.async {
            self.positionAnchorTime = target
            self.positionAnchorDate = Date()
            self.updateActiveLyric()
        }
        pollQueue.async { [weak self] in
            if bundle == "com.apple.Music" {
                _ = self?.runAppleScript("tell application \"Music\" to set player position to \(target)")
            } else if bundle == "com.spotify.client" {
                _ = self?.runAppleScript("tell application \"Spotify\" to set player position to \(target)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self?.refreshNow()
            }
        }
    }

    func openPlayerApp() {
        if let bundle = state.bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    private static func sendMediaKey(_ key: Int32) {
        func post(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((key << 16) | (down ? 0xa00 : 0xb00))
            guard let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )?.cgEvent else { return }
            ev.post(tap: .cghidEventTap)
        }
        post(down: true)
        post(down: false)
    }
}

// MARK: - Now Playing Popover View

struct NowPlayingPopoverView: View {
    @ObservedObject var engine = NowPlayingEngine.shared
    @ObservedObject var audio = AudioController.shared
    @ObservedObject var appVolume = AppVolumeController.shared
    var onClose: () -> Void
    var onLyricsToggled: (Bool) -> Void = { _ in }

    @State private var isScrubbing = false
    @State private var scrubPosition: Double = 0
    @State private var showLyricsPanel = false
    @State private var controlAppVolume = true

    static let panelWidth: CGFloat = 324

    var body: some View {
        let st = engine.state
        VStack(spacing: 11) {
            // Top Track Header
            HStack(spacing: 12) {
                artworkView(state: st)
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(st.displayTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if !st.artist.isEmpty {
                        Text(st.album.isEmpty ? st.artist : "\(st.artist) · \(st.album)")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(st.isActive ? st.appName : "打开音乐播放器即可同步控制")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    if !st.appName.isEmpty {
                        Button {
                            onClose()
                            engine.openPlayerApp()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.system(size: 9.5))
                                Text(st.appName)
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundColor(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 1)
                    }
                }
                Spacer(minLength: 4)

                // Lyrics drawer toggle button
                Button {
                    showLyricsPanel.toggle()
                    onLyricsToggled(showLyricsPanel)
                } label: {
                    Text("词")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(showLyricsPanel ? .white : .secondary)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(showLyricsPanel ? Color.accentColor : Color.primary.opacity(0.08))
                        )
                }
                .buttonStyle(.plain)
                .help("展开/收起同步歌词")
            }

            // Expandable Synced Lyrics View
            if showLyricsPanel {
                VStack(spacing: 6) {
                    HStack {
                        Text(engine.isSyncedLyrics ? "同步歌词" : "歌词")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.secondary)
                        Spacer()
                        PanelPillButton(
                            title: engine.showLyricsInBar ? "任务栏歌词：开" : "任务栏歌词：关",
                            isActive: engine.showLyricsInBar,
                            tint: Color.accentColor,
                            fontSize: 9.5,
                            horizontalPadding: 7,
                            verticalPadding: 2
                        ) {
                            engine.showLyricsInBar.toggle()
                        }
                    }

                    if engine.isLoadingLyrics {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("正在匹配歌词…")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 132)
                    } else if engine.lyrics.isEmpty {
                        VStack(spacing: 4) {
                            Image(systemName: "text.quote")
                                .font(.system(size: 16))
                                .foregroundColor(.secondary.opacity(0.6))
                            Text(st.duration > 1 ? "未找到匹配歌词" : "当前播放器未提供曲目进度")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 132)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                LazyVStack(alignment: .leading, spacing: 7) {
                                    ForEach(engine.lyrics) { line in
                                        let isCurrent = engine.activeLyricIndex == line.id
                                        Button {
                                            if engine.isSyncedLyrics {
                                                engine.seek(to: line.time)
                                            }
                                        } label: {
                                            Text(line.text)
                                                .font(.system(size: isCurrent ? 12.5 : 11, weight: isCurrent ? .semibold : .regular))
                                                .foregroundColor(isCurrent ? .primary : .secondary.opacity(0.75))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(.vertical, 2)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .id(line.id)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                            }
                            .frame(height: 152)
                            .panelCardSurface(cornerRadius: 9)
                            .onChange(of: engine.activeLyricIndex) { _, newIdx in
                                if let idx = newIdx {
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        proxy.scrollTo(idx, anchor: .center)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Progress Bar
            if st.duration > 1 {
                VStack(spacing: 4) {
                    PanelCapsuleSlider(
                        value: Binding(
                            get: { isScrubbing ? scrubPosition : min(st.position, st.duration) },
                            set: { val in
                                isScrubbing = true
                                scrubPosition = val
                            }
                        ),
                        range: 0...st.duration,
                        variant: .slim,
                        onEditingChanged: { editing in
                            if !editing {
                                isScrubbing = false
                                engine.seek(to: scrubPosition)
                            }
                        }
                    )

                    HStack {
                        Text(formatTime(isScrubbing ? scrubPosition : st.position))
                        Spacer()
                        Text("-\(formatTime(max(0, st.duration - (isScrubbing ? scrubPosition : st.position))))")
                    }
                    .font(.system(size: 9.5, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                }
            }

            // Transport Controls
            HStack(spacing: 26) {
                Button {
                    engine.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.panelHover(cornerRadius: 18, washInset: 0))

                Button {
                    engine.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 42, height: 42)
                        Image(systemName: st.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(.white)
                            .offset(x: st.isPlaying ? 0 : 1)
                    }
                }
                .buttonStyle(.plain)

                Button {
                    engine.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.panelHover(cornerRadius: 18, washInset: 0))
            }

            PanelSectionDivider()

            // Inline Per-Media / System Volume
            let matchedSession = appVolume.session(forBundleID: st.bundleIdentifier)
            let useAppVol = controlAppVolume && matchedSession != nil
            VStack(spacing: 5) {
                if matchedSession != nil {
                    HStack {
                        Text(useAppVol ? "\(st.appName) 独立音量" : "系统主音量")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(.secondary)
                        Spacer()
                        PanelPillButton(
                            title: useAppVol ? "切至系统音量" : "切至应用音量",
                            isActive: useAppVol,
                            tint: Color.accentColor,
                            fontSize: 9,
                            horizontalPadding: 6,
                            verticalPadding: 1.5
                        ) {
                            controlAppVolume.toggle()
                        }
                    }
                }

                if useAppVol, let session = matchedSession {
                    HStack(spacing: 8) {
                        Button {
                            appVolume.toggleMute(for: session)
                        } label: {
                            Image(systemName: session.isMuted || session.volume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 11.5))
                                .foregroundColor(session.isMuted ? PanelPalette.softRed : Color.accentColor)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.panelHover(cornerRadius: 5, washInset: 1))

                        PanelCapsuleSlider(
                            value: Binding(
                                get: { session.isMuted ? 0 : Double(session.volume) * 100 },
                                set: { appVolume.setVolume(Float($0 / 100.0), for: session) }
                            ),
                            range: 0...100,
                            variant: .slim,
                            tint: Color.accentColor
                        )

                        Text(session.isMuted ? "静音" : "\(Int((session.volume * 100).rounded()))%")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(minWidth: 30, alignment: .trailing)
                    }
                } else {
                    HStack(spacing: 8) {
                        Button {
                            audio.toggleMute()
                        } label: {
                            Image(systemName: audio.volumeSymbol)
                                .font(.system(size: 11.5))
                                .foregroundColor(audio.isMuted ? PanelPalette.softRed : .secondary)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.panelHover(cornerRadius: 5, washInset: 1))

                        if audio.canControlVolume {
                            PanelCapsuleSlider(
                                value: Binding(
                                    get: { Double(audio.volume) * 100 },
                                    set: { audio.setVolume(Float($0 / 100.0)) }
                                ),
                                range: 0...100,
                                variant: .slim
                            )
                        } else {
                            Text(audio.defaultOutputName)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Spacer()
                        }

                        Text(audio.isMuted ? "静音" : "\(Int((audio.volume * 100).rounded()))%")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(minWidth: 30, alignment: .trailing)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: Self.panelWidth)
    }

    @ViewBuilder
    private func artworkView(state: NowPlayingState) -> some View {
        if let data = state.artworkData, let img = NSImage(data: data) {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
        } else if let bundle = state.bundleIdentifier,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .padding(6)
                .background(Color.primary.opacity(0.06))
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.10)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: state.isPlaying ? "waveform" : "music.note")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(Color.accentColor)
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - Bottom Taskbar Now Playing Controller

final class NowPlayingTrayController: NSObject {
    private let panel: GlassPopoverPanel
    private let hostingVC: NSHostingController<NowPlayingPopoverView>
    private var showingLyrics = false

    var onWillOpen: (() -> Void)?
    var isShown: Bool { panel.isShown }

    override init() {
        hostingVC = NSHostingController(rootView: NowPlayingPopoverView(onClose: {}))
        panel = GlassPopoverPanel(contentViewController: hostingVC)
        super.init()
        hostingVC.rootView = NowPlayingPopoverView(
            onClose: { [weak self] in self?.closePopover() },
            onLyricsToggled: { [weak self] expanded in
                guard let self else { return }
                self.showingLyrics = expanded
                self.panel.updateSize(self.currentPanelSize(), animated: true)
            }
        )
        NowPlayingEngine.shared.start()
    }

    private func currentPanelSize() -> NSSize {
        let hasAppVol = AppVolumeController.shared.session(forBundleID: NowPlayingEngine.shared.state.bundleIdentifier) != nil
        let baseHeight: CGFloat = (NowPlayingEngine.shared.state.duration > 1 ? 236 : 204) + (hasAppVol ? 22 : 0)
        let extra: CGFloat = showingLyrics ? 190 : 0
        return NSSize(width: NowPlayingPopoverView.panelWidth, height: baseHeight + extra)
    }

    func toggle(above taskbar: TaskbarPanel, anchor: NSView) {
        if panel.isShown {
            let same = panel.currentHost === taskbar
            closePopover()
            if same { return }
        }
        onWillOpen?()
        NowPlayingEngine.shared.refreshNow()
        AudioController.shared.refresh()
        AppVolumeController.shared.refresh()
        panel.show(above: taskbar, anchor: anchor, size: currentPanelSize())
    }

    func closePopover() {
        panel.closePanel()
    }
}


// MARK: - QQ Music Text & Time Parser

enum QQMusicParser {
    private static let ignoredTitles: Set<String> = [
        "QQ音乐", "QQMusic", "音乐馆", "推荐", "播客", "雷达", "我喜欢", "本地和下载", "最近播放", "试听列表"
    ]

    /// Parses typical QQ Music window/bar strings such as `"晴天 - 周杰伦"` or `"七里香 - 周杰伦 - QQ音乐"`.
    static func parseTitleAndArtist(_ raw: String) -> (title: String, artist: String)? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !ignoredTitles.contains(cleaned) else { return nil }
        for suffix in [" - QQ音乐", " — QQ音乐", " - QQMusic"] where cleaned.hasSuffix(suffix) {
            cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty, !ignoredTitles.contains(cleaned) else { return nil }
        for sep in [" - ", " — ", " – "] {
            if let range = cleaned.range(of: sep) {
                let t = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let a = String(cleaned[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !a.isEmpty && !ignoredTitles.contains(t) {
                    return (t, a)
                }
            }
        }
        return nil
    }

    /// Extracts `(position, duration)` in seconds from AX text labels like `"01:23 / 04:29"` or separate `"01:23"` & `"04:29"`.
    static func parseTimePair(from texts: [String]) -> (position: Double, duration: Double)? {
        let pairPattern = #"^(\d{1,2}):(\d{2})\s*/\s*(\d{1,2}):(\d{2})$"#
        if let regex = try? NSRegularExpression(pattern: pairPattern) {
            for t in texts {
                let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
                let ns = s as NSString
                if let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
                    let p = (Double(ns.substring(with: m.range(at: 1))) ?? 0) * 60 + (Double(ns.substring(with: m.range(at: 2))) ?? 0)
                    let d = (Double(ns.substring(with: m.range(at: 3))) ?? 0) * 60 + (Double(ns.substring(with: m.range(at: 4))) ?? 0)
                    if d > 1 && p <= d { return (p, d) }
                }
            }
        }

        let singlePattern = #"^(\d{1,2}):(\d{2})$"#
        guard let singleRegex = try? NSRegularExpression(pattern: singlePattern) else { return nil }
        var times: [Double] = []
        for t in texts {
            let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
            let ns = s as NSString
            if let m = singleRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
                let secs = (Double(ns.substring(with: m.range(at: 1))) ?? 0) * 60 + (Double(ns.substring(with: m.range(at: 2))) ?? 0)
                times.append(secs)
            }
        }
        if times.count >= 2 {
            let pos = times[0]
            let dur = times[1]
            if dur > 1 && pos <= dur { return (pos, dur) }
        }
        return nil
    }
}
