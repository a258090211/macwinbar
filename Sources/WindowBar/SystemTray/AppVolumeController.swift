import AppKit
import CoreAudio
import Foundation

// MARK: - Per-App / Per-Media Audio Session Model

struct AppAudioSession: Identifiable, Equatable {
    let id: pid_t
    let audioObjectID: AudioObjectID
    let name: String
    let bundleIdentifier: String
    var volume: Float          // 0.0 ... 1.0
    var isMuted: Bool
    var isRunningOutput: Bool
    let usesDirectPlayerControl: Bool

    static func == (lhs: AppAudioSession, rhs: AppAudioSession) -> Bool {
        lhs.id == rhs.id &&
        lhs.audioObjectID == rhs.audioObjectID &&
        lhs.name == rhs.name &&
        lhs.bundleIdentifier == rhs.bundleIdentifier &&
        abs(lhs.volume - rhs.volume) < 0.005 &&
        lhs.isMuted == rhs.isMuted &&
        lhs.isRunningOutput == rhs.isRunningOutput &&
        lhs.usesDirectPlayerControl == rhs.usesDirectPlayerControl
    }
}

// MARK: - CoreAudio Process Tap Real-Time Gain Engine (macOS 14.2+)

/// Mutes the target process's direct output via CoreAudio Process Tap and re-renders its
/// stereo mixdown into the default output device scaled by an atomic float gain.
@available(macOS 14.2, *)
private final class ProcessAudioGainTap {
    let pid: pid_t
    let processObjectID: AudioObjectID

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private let gainBox: GainBox

    private final class GainBox {
        private var lock = os_unfair_lock_s()
        private var _gain: Float = 1.0
        var gain: Float {
            get {
                os_unfair_lock_lock(&lock)
                defer { os_unfair_lock_unlock(&lock) }
                return _gain
            }
            set {
                os_unfair_lock_lock(&lock)
                _gain = newValue
                os_unfair_lock_unlock(&lock)
            }
        }
    }

    init?(pid: pid_t, processObjectID: AudioObjectID, initialGain: Float) {
        self.pid = pid
        self.processObjectID = processObjectID
        self.gainBox = GainBox()
        self.gainBox.gain = initialGain

        guard startTap() else {
            stop()
            return nil
        }
    }

    deinit {
        stop()
    }

    func setGain(_ gain: Float) {
        gainBox.gain = max(0, min(1, gain))
    }

    private func startTap() -> Bool {
        guard let outputUID = Self.defaultOutputDeviceUID() else { return false }

        let desc = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        desc.name = "WindowBar-Gain-\(pid)"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped

        var createdTapID: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateProcessTap(desc, &createdTapID) == noErr,
              createdTapID != kAudioObjectUnknown else {
            return false
        }
        tapID = createdTapID

        let aggUID = "local.fengmiao.windowbar.tap.\(pid).\(UUID().uuidString)"
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "WindowBar Tap \(pid)",
            kAudioAggregateDeviceUIDKey as String: aggUID,
            kAudioAggregateDeviceMainSubDeviceKey as String: outputUID,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceSubDeviceListKey as String: [
                [kAudioSubDeviceUIDKey as String: outputUID]
            ],
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapDriftCompensationKey as String: true,
                    kAudioSubTapUIDKey as String: desc.uuid.uuidString
                ]
            ]
        ]

        var createdAggID: AudioObjectID = kAudioObjectUnknown
        guard AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &createdAggID) == noErr,
              createdAggID != kAudioObjectUnknown else {
            return false
        }
        aggregateDeviceID = createdAggID

        let box = gainBox
        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateDeviceID, nil) { _, inInputData, _, outOutputData, _ in
            let gain = box.gain
            let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
            let outList = UnsafeMutableAudioBufferListPointer(outOutputData)
            let bufferCount = min(inList.count, outList.count)
            for i in 0..<bufferCount {
                guard let srcRaw = inList[i].mData, let dstRaw = outList[i].mData else { continue }
                let byteCount = min(Int(inList[i].mDataByteSize), Int(outList[i].mDataByteSize))
                let sampleCount = byteCount / MemoryLayout<Float32>.size
                let src = srcRaw.bindMemory(to: Float32.self, capacity: sampleCount)
                let dst = dstRaw.bindMemory(to: Float32.self, capacity: sampleCount)
                if gain <= 0.0005 {
                    memset(dstRaw, 0, byteCount)
                } else {
                    for s in 0..<sampleCount {
                        dst[s] = src[s] * gain
                    }
                }
            }
        }
        guard status == noErr, let procID else { return false }
        ioProcID = procID

        guard AudioDeviceStart(aggregateDeviceID, procID) == noErr else { return false }
        return true
    }

    func stop() {
        if let procID = ioProcID, aggregateDeviceID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateDeviceID, procID)
            AudioDeviceDestroyIOProcID(aggregateDeviceID, procID)
            ioProcID = nil
        }
        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }

    private static func defaultOutputDeviceUID() -> String? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else { return nil }

        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &uidAddr, 0, nil, &uidSize, &cfUID) == noErr,
              let uid = cfUID?.takeRetainedValue() as String? else { return nil }
        return uid
    }
}

// MARK: - Per-App / Per-Media Volume Controller

final class AppVolumeController: ObservableObject {
    static let shared = AppVolumeController()

    @Published private(set) var sessions: [AppAudioSession] = []
    @Published private(set) var statusMessage: String = ""

    private var savedVolumes: [pid_t: Float] = [:]
    private var savedMutes: [pid_t: Bool] = [:]
    private var activeTaps: [pid_t: AnyObject] = [:] // ProcessAudioGainTap on macOS 14.2+
    private let workQueue = DispatchQueue(label: "windowbar.appvolume.work", qos: .userInitiated)
    private var listenerInstalled = false

    private static let directControlBundles: Set<String> = [
        "com.apple.Music",
        "com.spotify.client"
    ]

    private init() {
        installProcessListListener()
        refresh()
    }

    func shutdownAllTaps() {
        if #available(macOS 14.2, *) {
            for (_, obj) in activeTaps {
                (obj as? ProcessAudioGainTap)?.stop()
            }
        }
        activeTaps.removeAll()
    }

    func icon(for session: AppAudioSession) -> NSImage {
        if let app = NSRunningApplication(processIdentifier: session.id), let icon = app.icon {
            return icon
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: session.bundleIdentifier) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: nil) ?? NSImage()
    }

    func session(forBundleID bundleID: String?) -> AppAudioSession? {
        guard let bundleID else { return nil }
        return sessions.first(where: { $0.bundleIdentifier == bundleID })
    }

    func refresh() {
        workQueue.async { [weak self] in
            guard let self else { return }
            let myPID = ProcessInfo.processInfo.processIdentifier
            let runningApps = NSWorkspace.shared.runningApplications
            let appByPID = Dictionary(
                runningApps.compactMap { $0.processIdentifier > 0 ? ($0.processIdentifier, $0) : nil },
                uniquingKeysWith: { first, _ in first }
            )

            var foundByPID: [pid_t: AppAudioSession] = [:]

            // 1. Enumerate CoreAudio audio-producing processes
            for objID in Self.listAudioProcessObjects() {
                guard let pid = Self.readPID(objID), pid != myPID else { continue }
                let isRunningOut = Self.readIsRunningOutput(objID)
                let app = appByPID[pid]
                let bundleID = Self.readBundleID(objID) ?? app?.bundleIdentifier ?? ""
                // Only show GUI apps or apps actively outputting audio or tapped
                let hasTap = self.activeTaps[pid] != nil
                guard isRunningOut || hasTap || Self.directControlBundles.contains(bundleID) else { continue }
                // Skip non-GUI system audio daemons unless recognized
                if app == nil && !Self.directControlBundles.contains(bundleID) { continue }
                if let app, app.activationPolicy == .prohibited && !hasTap { continue }

                let name = app?.localizedName ?? (bundleID.split(separator: ".").last.map(String.init) ?? "应用")
                let direct = Self.directControlBundles.contains(bundleID)
                let vol: Float
                if direct, let playerVol = self.readDirectPlayerVolume(bundleID: bundleID) {
                    vol = playerVol
                } else {
                    vol = self.savedVolumes[pid] ?? 1.0
                }
                let muted = self.savedMutes[pid] ?? (vol <= 0.001)
                foundByPID[pid] = AppAudioSession(
                    id: pid,
                    audioObjectID: objID,
                    name: name,
                    bundleIdentifier: bundleID,
                    volume: vol,
                    isMuted: muted,
                    isRunningOutput: isRunningOut,
                    usesDirectPlayerControl: direct
                )
            }

            // 2. Also include running Music / Spotify even before first audio buffer
            for app in runningApps {
                guard let bundleID = app.bundleIdentifier,
                      Self.directControlBundles.contains(bundleID),
                      foundByPID[app.processIdentifier] == nil else { continue }
                let vol = self.readDirectPlayerVolume(bundleID: bundleID) ?? (self.savedVolumes[app.processIdentifier] ?? 1.0)
                foundByPID[app.processIdentifier] = AppAudioSession(
                    id: app.processIdentifier,
                    audioObjectID: kAudioObjectUnknown,
                    name: app.localizedName ?? (bundleID == "com.apple.Music" ? "音乐" : "Spotify"),
                    bundleIdentifier: bundleID,
                    volume: vol,
                    isMuted: vol <= 0.001,
                    isRunningOutput: false,
                    usesDirectPlayerControl: true
                )
            }

            // Tear down stale taps for exited PIDs
            let livePIDs = Set(runningApps.map(\.processIdentifier))
            if #available(macOS 14.2, *) {
                for pid in Array(self.activeTaps.keys) where !livePIDs.contains(pid) {
                    (self.activeTaps.removeValue(forKey: pid) as? ProcessAudioGainTap)?.stop()
                    self.savedVolumes.removeValue(forKey: pid)
                    self.savedMutes.removeValue(forKey: pid)
                }
            }

            let sorted = foundByPID.values.sorted { lhs, rhs in
                if lhs.isRunningOutput != rhs.isRunningOutput { return lhs.isRunningOutput }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

            DispatchQueue.main.async {
                if self.sessions != sorted {
                    self.sessions = sorted
                }
            }
        }
    }

    func setVolume(_ newVolume: Float, for session: AppAudioSession) {
        let clamped = max(0, min(1, newVolume))
        savedVolumes[session.id] = clamped
        if clamped > 0.005 { savedMutes[session.id] = false }
        updatePublishedSession(pid: session.id, volume: clamped, isMuted: clamped <= 0.005 ? true : false)

        if session.usesDirectPlayerControl {
            workQueue.async { [weak self] in
                self?.writeDirectPlayerVolume(bundleID: session.bundleIdentifier, volume: clamped)
            }
        } else {
            applyTapGain(pid: session.id, objectID: session.audioObjectID, effectiveGain: clamped)
        }
    }

    func toggleMute(for session: AppAudioSession) {
        let nextMuted = !session.isMuted
        savedMutes[session.id] = nextMuted
        let restoredVol = max(0.25, savedVolumes[session.id] ?? session.volume)
        let effectiveGain: Float = nextMuted ? 0.0 : restoredVol
        updatePublishedSession(pid: session.id, volume: nextMuted ? session.volume : restoredVol, isMuted: nextMuted)

        if session.usesDirectPlayerControl {
            workQueue.async { [weak self] in
                self?.writeDirectPlayerVolume(bundleID: session.bundleIdentifier, volume: effectiveGain)
            }
        } else {
            applyTapGain(pid: session.id, objectID: session.audioObjectID, effectiveGain: effectiveGain)
        }
    }

    private func updatePublishedSession(pid: pid_t, volume: Float, isMuted: Bool) {
        DispatchQueue.main.async {
            if let idx = self.sessions.firstIndex(where: { $0.id == pid }) {
                self.sessions[idx].volume = volume
                self.sessions[idx].isMuted = isMuted
            }
        }
    }

    private func applyTapGain(pid: pid_t, objectID: AudioObjectID, effectiveGain: Float) {
        guard #available(macOS 14.2, *), objectID != kAudioObjectUnknown else { return }
        workQueue.async { [weak self] in
            guard let self else { return }
            if effectiveGain >= 0.99 {
                if let tap = self.activeTaps.removeValue(forKey: pid) as? ProcessAudioGainTap {
                    tap.stop()
                }
                DispatchQueue.main.async { self.statusMessage = "" }
                return
            }
            if let existing = self.activeTaps[pid] as? ProcessAudioGainTap {
                existing.setGain(effectiveGain)
                return
            }
            if let created = ProcessAudioGainTap(pid: pid, processObjectID: objectID, initialGain: effectiveGain) {
                self.activeTaps[pid] = created
                DispatchQueue.main.async { self.statusMessage = "" }
            } else {
                DispatchQueue.main.async {
                    self.statusMessage = "需在「系统设置 → 隐私与安全性 → 录屏与系统录音」允许 WindowBar 后才能独立调节该应用音量"
                }
            }
        }
    }

    // MARK: - Direct Player Volume (Music / Spotify)

    private func readDirectPlayerVolume(bundleID: String) -> Float? {
        let appName = bundleID == "com.apple.Music" ? "Music" : "Spotify"
        var err: NSDictionary?
        guard let script = NSAppleScript(source: "tell application \"\(appName)\" to return sound volume") else { return nil }
        let res = script.executeAndReturnError(&err)
        guard err == nil else { return nil }
        return max(0, min(1, Float(res.int32Value) / 100.0))
    }

    private func writeDirectPlayerVolume(bundleID: String, volume: Float) {
        let appName = bundleID == "com.apple.Music" ? "Music" : "Spotify"
        let pct = Int(round(max(0, min(1, volume)) * 100))
        var err: NSDictionary?
        if let script = NSAppleScript(source: "tell application \"\(appName)\" to set sound volume to \(pct)") {
            script.executeAndReturnError(&err)
        }
    }

    // MARK: - CoreAudio Process Object Enumeration

    static func isProcessRunningOutput(pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        for obj in listAudioProcessObjects() {
            if readPID(obj) == pid, readIsRunningOutput(obj) {
                return true
            }
        }
        return false
    }

    private static func listAudioProcessObjects() -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objects = Array(repeating: AudioObjectID(0), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &objects) == noErr else {
            return []
        }
        return objects
    }

    private static func readPID(_ objID: AudioObjectID) -> pid_t? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(objID, &addr, 0, nil, &size, &pid) == noErr, pid > 0 else { return nil }
        return pid
    }

    private static func readBundleID(_ objID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objID, &addr, 0, nil, &size, &cfStr) == noErr,
              let s = cfStr?.takeRetainedValue() as String? else { return nil }
        return s
    }

    private static func readIsRunningOutput(_ objID: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var val: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objID, &addr, 0, nil, &size, &val) == noErr else { return false }
        return val != 0
    }

    private func installProcessListListener() {
        guard !listenerInstalled else { return }
        listenerInstalled = true
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main) { [weak self] _, _ in
            self?.refresh()
        }
    }
}
