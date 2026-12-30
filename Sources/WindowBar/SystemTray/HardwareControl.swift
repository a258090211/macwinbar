import Cocoa
import CoreGraphics
import Foundation
import IOKit.pwr_mgt
import ObjectiveC.runtime

struct DisplayEntry: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let isBuiltin: Bool
    let name: String
    let m1ddcIndex: Int
    var brightness: Double
    var usesDDC: Bool
    var volume: Double? = nil
    var isMuted: Bool = false
    var inputSource: UInt16? = nil
    var supportsEDR: Bool = false
    var maxEDRHeadroom: Double = 1.0
    var edrBoost: Double = 1.0
}

struct CaffeinateAssertionPlan: Equatable {
    let preventDisplay: Bool
    let downgradedForLock: Bool
}

enum CaffeinateAssertionPolicy {
    static func resolve(
        preventDisplaySleep: Bool,
        allowDisplaySleepWhenLocked: Bool,
        isScreenLocked: Bool
    ) -> CaffeinateAssertionPlan {
        let shouldDowngrade = preventDisplaySleep && allowDisplaySleepWhenLocked && isScreenLocked
        return CaffeinateAssertionPlan(
            preventDisplay: preventDisplaySleep && !shouldDowngrade,
            downgradedForLock: shouldDowngrade
        )
    }
}

final class HardwareControl {
    static let shared = HardwareControl()

    private let confDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/mackit")

    // MARK: - Native IOKit Caffeinate (Prevent display sleep/lock by default; optional system-only mode)
    private let preventDisplayKey = "MacKit.Caffeinate.PreventDisplaySleep.v1"
    private let alwaysOnPersistKey = "MacKit.Caffeinate.AlwaysOnActive.v1"
    private let allowDisplaySleepWhenLockedKey = "MacKit.Caffeinate.AllowDisplaySleepWhenLocked.v1"

    private var sleepAssertionID: IOPMAssertionID = 0
    private var isAssertionActive: Bool = false
    private var isScreenLocked: Bool = false
    private var downgradedDisplayAssertionForLock: Bool = false
    private var caffeinateTimer: Timer?
    private var caffeinateEndDate: Date?
    var caffeinateRemainingLabel: String = ""
    var onCaffeinateChanged: ((Bool) -> Void)?

    var isCaffeinateOn: Bool { isAssertionActive }

    /// When true (default), manually locking the screen downgrades PreventUserIdleDisplaySleep
    /// to PreventUserIdleSystemSleep so the display can turn off while background tasks stay awake,
    /// and automatically restores display-sleep prevention on unlock.
    var allowDisplaySleepWhenLocked: Bool {
        get {
            if UserDefaults.standard.object(forKey: allowDisplaySleepWhenLockedKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: allowDisplaySleepWhenLockedKey)
        }
        set {
            guard newValue != allowDisplaySleepWhenLocked else { return }
            UserDefaults.standard.set(newValue, forKey: allowDisplaySleepWhenLockedKey)
            if isAssertionActive && isScreenLocked {
                if newValue && preventDisplaySleep && !downgradedDisplayAssertionForLock {
                    handleScreenLocked()
                } else if !newValue && downgradedDisplayAssertionForLock {
                    downgradedDisplayAssertionForLock = false
                    _ = replaceAssertion(preventDisplay: preventDisplaySleep)
                }
            }
        }
    }

    /// When true (default), uses PreventUserIdleDisplaySleep to block display sleep & auto-lock.
    /// When false, uses PreventUserIdleSystemSleep (allows display sleep / auto-lock).
    var preventDisplaySleep: Bool {
        get {
            if UserDefaults.standard.object(forKey: preventDisplayKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: preventDisplayKey)
        }
        set {
            guard newValue != preventDisplaySleep else { return }
            UserDefaults.standard.set(newValue, forKey: preventDisplayKey)
            downgradedDisplayAssertionForLock = false
            if isAssertionActive {
                if let end = caffeinateEndDate {
                    let remain = max(1, Int(ceil(end.timeIntervalSinceNow)))
                    startCaffeinate(seconds: remain)
                } else {
                    startCaffeinate(seconds: 0)
                }
            }
        }
    }

    // MARK: - Live Software Dimmer Overlays (Zero flicker!)
    private var dimmerWindows: [CGDirectDisplayID: NSWindow] = [:]
    private var dimmerValues: [CGDirectDisplayID: Double] = [:]
    private var ddcSupportCache: [CGDirectDisplayID: Bool] = [:]
    private var ddcNativeCache: [CGDirectDisplayID: Bool] = [:]
    private var ddcValues: [CGDirectDisplayID: Double] = [:]
    private var ddcVolumeValues: [CGDirectDisplayID: Double] = [:]
    private var ddcMuteValues: [CGDirectDisplayID: Bool] = [:]
    private var ddcInputValues: [CGDirectDisplayID: UInt16] = [:]
    private var ddcDebounceWork: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private var ddcVolumeDebounceWork: [CGDirectDisplayID: DispatchWorkItem] = [:]

    // MARK: - Clean Mode
    private var cleanWindows: [CleanWindow] = []
    private var cleanActive: Bool = false

    private init() {
        try? FileManager.default.createDirectory(at: confDir, withIntermediateDirectories: true)
        isScreenLocked = Self.querySessionScreenLocked()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.ddcSupportCache.removeAll()
            self.ddcNativeCache.removeAll()
            self.ddcVolumeValues.removeAll()
            self.ddcMuteValues.removeAll()
            self.ddcInputValues.removeAll()
            NativeDDC.shared.invalidateCache()
            self.pruneStaleDimmerWindows()
        }
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleScreenLocked()
        }
        dnc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleScreenUnlocked()
        }
    }

    // MARK: - Caffeinate Control

    private static func querySessionScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool { return locked }
        if let lockedNum = dict["CGSSessionScreenIsLocked"] as? NSNumber { return lockedNum.boolValue }
        return false
    }

    private func replaceAssertion(preventDisplay: Bool) -> Bool {
        let assertionType = (preventDisplay
            ? kIOPMAssertionTypePreventUserIdleDisplaySleep
            : kIOPMAssertionTypePreventUserIdleSystemSleep) as CFString
        let reason = (preventDisplay
            ? "WindowBar Caffeinate (Prevent Display Sleep)"
            : "WindowBar Caffeinate (Prevent System Sleep)") as CFString
        var newID: IOPMAssertionID = 0
        let res = IOPMAssertionCreateWithName(
            assertionType,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &newID
        )
        guard res == kIOReturnSuccess else { return false }
        let oldID = sleepAssertionID
        let hadOld = isAssertionActive
        sleepAssertionID = newID
        isAssertionActive = true
        if hadOld && oldID != 0 {
            IOPMAssertionRelease(oldID)
        }
        return true
    }

    private func handleScreenLocked() {
        isScreenLocked = true
        guard isAssertionActive, preventDisplaySleep, allowDisplaySleepWhenLocked, !downgradedDisplayAssertionForLock else {
            return
        }
        if replaceAssertion(preventDisplay: false) {
            downgradedDisplayAssertionForLock = true
        }
    }

    private func handleScreenUnlocked() {
        isScreenLocked = false
        guard downgradedDisplayAssertionForLock else { return }
        downgradedDisplayAssertionForLock = false
        guard isAssertionActive, preventDisplaySleep else { return }
        _ = replaceAssertion(preventDisplay: true)
    }

    func restoreCaffeinateIfNeeded() {
        if UserDefaults.standard.bool(forKey: alwaysOnPersistKey) && !isAssertionActive {
            startCaffeinate(seconds: 0)
        }
    }

    func toggleCaffeinate() {
        if isAssertionActive {
            stopCaffeinate(clearPersistence: true)
        } else {
            startCaffeinate(seconds: 0)
        }
    }

    func startCaffeinate(seconds: Int) {
        stopCaffeinate(clearPersistence: false)
        isScreenLocked = Self.querySessionScreenLocked()
        let plan = CaffeinateAssertionPolicy.resolve(
            preventDisplaySleep: preventDisplaySleep,
            allowDisplaySleepWhenLocked: allowDisplaySleepWhenLocked,
            isScreenLocked: isScreenLocked
        )
        if replaceAssertion(preventDisplay: plan.preventDisplay) {
            downgradedDisplayAssertionForLock = plan.downgradedForLock
            if seconds > 0 {
                UserDefaults.standard.set(false, forKey: alwaysOnPersistKey)
                caffeinateEndDate = Date().addingTimeInterval(TimeInterval(seconds))
                let mins = max(1, (seconds + 59) / 60)
                caffeinateRemainingLabel = mins >= 60 ? "\(mins / 60)h" : "\(mins)m"
                caffeinateTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: false) { [weak self] _ in
                    self?.stopCaffeinate(clearPersistence: true)
                }
            } else {
                UserDefaults.standard.set(true, forKey: alwaysOnPersistKey)
                caffeinateEndDate = nil
                caffeinateRemainingLabel = "常驻"
            }
            onCaffeinateChanged?(true)
        }
    }

    func stopCaffeinate(clearPersistence: Bool = true) {
        caffeinateTimer?.invalidate()
        caffeinateTimer = nil
        caffeinateEndDate = nil
        downgradedDisplayAssertionForLock = false
        if clearPersistence {
            UserDefaults.standard.set(false, forKey: alwaysOnPersistKey)
        }
        if isAssertionActive {
            IOPMAssertionRelease(sleepAssertionID)
            sleepAssertionID = 0
            isAssertionActive = false
            caffeinateRemainingLabel = ""
            onCaffeinateChanged?(false)
        }
    }

    // MARK: - Built-in Display Brightness (DisplayServices)

    private typealias DSGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DSSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private lazy var dsHandle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
        RTLD_NOW
    )

    func builtinGet(_ display: CGDirectDisplayID) -> Double {
        guard let handle = dsHandle,
              let sym = dlsym(handle, "DisplayServicesGetBrightness") else { return 80 }
        let fn = unsafeBitCast(sym, to: DSGetBrightnessFn.self)
        var val: Float = 0
        guard fn(display, &val) == 0 else { return 80 }
        return Double((val * 100.0).rounded())
    }

    func builtinSet(_ display: CGDirectDisplayID, percent: Double) {
        guard let handle = dsHandle,
              let sym = dlsym(handle, "DisplayServicesSetBrightness") else { return }
        let fn = unsafeBitCast(sym, to: DSSetBrightnessFn.self)
        let clamped = max(0, min(100, percent))
        _ = fn(display, Float(clamped / 100.0))
    }

    // MARK: - Multi-Display Listing & External Brightness

    func listDisplays() -> [DisplayEntry] {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        var result: [DisplayEntry] = []
        for (idx, screen) in NSScreen.screens.enumerated() {
            guard let num = screen.deviceDescription[key] as? NSNumber else { continue }
            let dispID = CGDirectDisplayID(num.uint32Value)
            let isBuiltin = CGDisplayIsBuiltin(dispID) != 0
            let name = screen.localizedName
            let maxPotentialEDR = Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
            let supportsEDR = maxPotentialEDR > 1.05
            let currentBoost = ExtraBrightnessManager.shared.currentBoost(for: dispID)
            if isBuiltin {
                result.append(DisplayEntry(
                    id: dispID,
                    isBuiltin: true,
                    name: name,
                    m1ddcIndex: idx + 1,
                    brightness: builtinGet(dispID),
                    usesDDC: false,
                    volume: nil,
                    isMuted: false,
                    inputSource: nil,
                    supportsEDR: supportsEDR,
                    maxEDRHeadroom: max(1.0, maxPotentialEDR),
                    edrBoost: currentBoost
                ))
            } else {
                let usesDDC = ddcSupportCache[dispID] ?? false
                let val = usesDDC ? (ddcValues[dispID] ?? 100) : (dimmerValues[dispID] ?? 100)
                result.append(DisplayEntry(
                    id: dispID,
                    isBuiltin: false,
                    name: name,
                    m1ddcIndex: idx + 1,
                    brightness: val,
                    usesDDC: usesDDC,
                    volume: usesDDC ? ddcVolumeValues[dispID] : nil,
                    isMuted: ddcMuteValues[dispID] ?? false,
                    inputSource: usesDDC ? ddcInputValues[dispID] : nil,
                    supportsEDR: supportsEDR,
                    maxEDRHeadroom: max(1.0, maxPotentialEDR),
                    edrBoost: currentBoost
                ))
            }
        }
        return result
    }

    func probeExternalDDCAsync(completion: @escaping () -> Void) {
        let displays = listDisplays().filter { !$0.isBuiltin }
        guard !displays.isEmpty else { return }

        let group = DispatchGroup()
        var anyChanged = false

        for d in displays {
            if ddcSupportCache[d.id] != nil { continue }

            // 1. Prefer native Apple Silicon IOAVService DDC (zero subprocess, no m1ddc needed)
            if NativeDDC.shared.isAvailable {
                group.enter()
                NativeDDC.shared.readVCP(displayID: d.id, code: .brightness) { [weak self] val in
                    guard let self else { group.leave(); return }
                    if let val {
                        DispatchQueue.main.async {
                            self.ddcSupportCache[d.id] = true
                            self.ddcNativeCache[d.id] = true
                            self.ddcValues[d.id] = max(0, min(100, val.percent))
                            anyChanged = true
                        }
                        // Probe optional volume, mute, and input source on the same serial DDC queue
                        let auxGroup = DispatchGroup()
                        auxGroup.enter()
                        NativeDDC.shared.readVCP(displayID: d.id, code: .volume) { vol in
                            if let vol {
                                DispatchQueue.main.async {
                                    self.ddcVolumeValues[d.id] = max(0, min(100, vol.percent))
                                }
                            }
                            auxGroup.leave()
                        }
                        auxGroup.enter()
                        NativeDDC.shared.readVCP(displayID: d.id, code: .audioMute) { mute in
                            if let mute {
                                DispatchQueue.main.async {
                                    self.ddcMuteValues[d.id] = (mute.current == 1)
                                }
                            }
                            auxGroup.leave()
                        }
                        auxGroup.enter()
                        NativeDDC.shared.readVCP(displayID: d.id, code: .inputSource) { src in
                            if let src {
                                DispatchQueue.main.async {
                                    self.ddcInputValues[d.id] = src.current & 0xFF
                                }
                            }
                            auxGroup.leave()
                        }
                        auxGroup.notify(queue: .main) {
                            group.leave()
                        }
                    } else {
                        // Fall back to m1ddc if installed
                        self.probeExternalViaM1DDC(d) { ok in
                            if ok { anyChanged = true }
                            group.leave()
                        }
                    }
                }
            } else {
                group.enter()
                probeExternalViaM1DDC(d) { ok in
                    if ok { anyChanged = true }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            if anyChanged { completion() }
        }
    }

    private func probeExternalViaM1DDC(_ d: DisplayEntry, completion: @escaping (Bool) -> Void) {
        guard FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/m1ddc") else {
            DispatchQueue.main.async {
                self.ddcSupportCache[d.id] = false
                completion(false)
            }
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/m1ddc")
            proc.arguments = ["display", "\(d.m1ddcIndex)", "get", "luminance"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if proc.terminationStatus == 0, let v = Double(out) {
                    DispatchQueue.main.async {
                        self.ddcSupportCache[d.id] = true
                        self.ddcNativeCache[d.id] = false
                        self.ddcValues[d.id] = max(0, min(100, v))
                        completion(true)
                    }
                } else {
                    DispatchQueue.main.async {
                        self.ddcSupportCache[d.id] = false
                        completion(false)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.ddcSupportCache[d.id] = false
                    completion(false)
                }
            }
        }
    }

    func brightnessRange(for entry: DisplayEntry) -> ClosedRange<Double> {
        return (entry.isBuiltin || entry.usesDDC) ? (0...100) : (15...100)
    }

    func setDisplayBrightness(_ entry: DisplayEntry, percent: Double) {
        if entry.isBuiltin {
            builtinSet(entry.id, percent: percent)
            return
        }
        if ddcSupportCache[entry.id] == true {
            let clamped = max(0, min(100, percent)).rounded()
            ddcValues[entry.id] = clamped
            clearSoftwareDimmer(displayID: entry.id)

            ddcDebounceWork[entry.id]?.cancel()
            let useNative = ddcNativeCache[entry.id] == true
            let work = DispatchWorkItem {
                if useNative {
                    NativeDDC.shared.writeVCP(displayID: entry.id, code: .brightness, percent: clamped)
                } else {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/m1ddc")
                    proc.arguments = ["display", "\(entry.m1ddcIndex)", "set", "luminance", "\(Int(clamped))"]
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = FileHandle.nullDevice
                    try? proc.run()
                }
            }
            ddcDebounceWork[entry.id] = work
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.05, execute: work)
        } else {
            setSoftwareDimmer(displayID: entry.id, percent: percent)
        }
    }

    func setDisplayVolume(_ entry: DisplayEntry, percent: Double) {
        guard !entry.isBuiltin, ddcSupportCache[entry.id] == true else { return }
        let clamped = max(0, min(100, percent)).rounded()
        ddcVolumeValues[entry.id] = clamped
        if clamped > 0 && ddcMuteValues[entry.id] == true {
            ddcMuteValues[entry.id] = false
            if ddcNativeCache[entry.id] == true {
                NativeDDC.shared.writeVCPRaw(displayID: entry.id, code: .audioMute, value: 2)
            }
        }
        ddcVolumeDebounceWork[entry.id]?.cancel()
        let useNative = ddcNativeCache[entry.id] == true
        let work = DispatchWorkItem {
            if useNative {
                NativeDDC.shared.writeVCP(displayID: entry.id, code: .volume, percent: clamped)
            } else {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/m1ddc")
                proc.arguments = ["display", "\(entry.m1ddcIndex)", "set", "volume", "\(Int(clamped))"]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try? proc.run()
            }
        }
        ddcVolumeDebounceWork[entry.id] = work
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    @discardableResult
    func toggleDisplayMute(_ entry: DisplayEntry) -> Bool {
        guard !entry.isBuiltin, ddcSupportCache[entry.id] == true else { return false }
        let nextMuted = !(ddcMuteValues[entry.id] ?? false)
        ddcMuteValues[entry.id] = nextMuted
        if ddcNativeCache[entry.id] == true {
            NativeDDC.shared.writeVCPRaw(displayID: entry.id, code: .audioMute, value: nextMuted ? 1 : 2)
        } else {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/m1ddc")
            proc.arguments = ["display", "\(entry.m1ddcIndex)", "set", "mute", nextMuted ? "on" : "off"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
        }
        return nextMuted
    }

    func setDisplayInputSource(_ entry: DisplayEntry, source: NativeDDC.InputSource) {
        guard !entry.isBuiltin, ddcSupportCache[entry.id] == true else { return }
        ddcInputValues[entry.id] = source.rawValue
        if ddcNativeCache[entry.id] == true {
            NativeDDC.shared.writeVCPRaw(displayID: entry.id, code: .inputSource, value: source.rawValue)
        } else {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/m1ddc")
            proc.arguments = ["display", "\(entry.m1ddcIndex)", "set", "input", "\(source.rawValue)"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try? proc.run()
        }
    }

    /// Adjusts the primary (built-in preferred, else main) display brightness by `delta` percent.
    /// Used by menu bar scroll-wheel gesture.
    @discardableResult
    func adjustPrimaryBrightness(delta: Double) -> Double? {
        let displays = listDisplays()
        guard let target = displays.first(where: { $0.isBuiltin }) ?? displays.first else { return nil }
        let range = brightnessRange(for: target)
        let next = max(range.lowerBound, min(range.upperBound, (target.brightness + delta).rounded()))
        setDisplayBrightness(target, percent: next)
        return next
    }

    private func setSoftwareDimmer(displayID: CGDirectDisplayID, percent: Double) {
        let clamped = max(15, min(100, percent))
        dimmerValues[displayID] = clamped

        if clamped >= 99.5 {
            clearSoftwareDimmer(displayID: displayID)
            return
        }
        let alpha = CGFloat(100.0 - clamped) / 100.0
        setSoftwareDimmerAlpha(displayID: displayID, alpha: alpha)
    }

    private func setSoftwareDimmerAlpha(displayID: CGDirectDisplayID, alpha: CGFloat) {
        let clampedAlpha = max(0, min(0.85, alpha))
        if clampedAlpha <= 0.005 {
            clearSoftwareDimmer(displayID: displayID)
            return
        }
        if let win = dimmerWindows[displayID] {
            win.backgroundColor = NSColor.black.withAlphaComponent(clampedAlpha)
            return
        }

        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[key] as? NSNumber)?.uint32Value == displayID
        }) else { return }

        let win = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.setFrame(screen.frame, display: true)
        win.backgroundColor = NSColor.black.withAlphaComponent(clampedAlpha)
        win.isOpaque = false
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.sharingType = .none
        win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        win.orderFrontRegardless()
        dimmerWindows[displayID] = win
    }

    private func clearSoftwareDimmer(displayID: CGDirectDisplayID) {
        if let win = dimmerWindows.removeValue(forKey: displayID) {
            win.orderOut(nil)
        }
    }

    private func pruneStaleDimmerWindows() {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let activeIDs = Set(NSScreen.screens.compactMap { screen -> CGDirectDisplayID? in
            (screen.deviceDescription[key] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
        })
        for (dispID, win) in dimmerWindows where !activeIDs.contains(dispID) {
            win.orderOut(nil)
            dimmerWindows.removeValue(forKey: dispID)
        }
    }

    func cleanupDisplayOverlays() {
        for (_, win) in dimmerWindows {
            win.orderOut(nil)
        }
        dimmerWindows.removeAll()
        ExtraBrightnessManager.shared.disableAll()
    }

    // MARK: - Keyboard Backlight (CoreBrightness with Dynamic ID)

    private typealias KBGetIDsFn = @convention(c) (AnyObject, Selector) -> AnyObject?
    private typealias KBGetFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias KBSetCommitFn = @convention(c) (AnyObject, Selector, Float, Int32, Bool, UInt64) -> Bool
    private typealias KBSetAutoFn = @convention(c) (AnyObject, Selector, Bool, UInt64) -> Bool

    private var lastNonZeroKbd: Double = 60

    private lazy var kbClientPair: (AnyObject, UInt64)? = {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil,
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            return nil
        }
        let client = cls.init()
        var kbID: UInt64 = 1
        let idsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
        if client.responds(to: idsSel),
           let imp = class_getMethodImplementation(object_getClass(client), idsSel) {
            let fn = unsafeBitCast(imp, to: KBGetIDsFn.self)
            if let ids = fn(client, idsSel) as? [NSNumber], let first = ids.first {
                kbID = first.uint64Value
            }
        }
        return (client, kbID)
    }()

    func kbdGet() -> Double? {
        guard let (client, kbID) = kbClientPair else { return nil }
        let sel = NSSelectorFromString("brightnessForKeyboard:")
        guard client.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(client), sel) else { return nil }
        let fn = unsafeBitCast(imp, to: KBGetFn.self)
        let val = fn(client, sel, kbID)
        if val < 0 { return nil }
        let pct = Double((val * 100.0).rounded())
        if pct > 0 { lastNonZeroKbd = pct }
        return pct
    }

    func kbdSetAuto(_ enabled: Bool) {
        guard let (client, kbID) = kbClientPair else { return }
        let sel = NSSelectorFromString("enableAutoBrightness:forKeyboard:")
        guard client.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(client), sel) else { return }
        let fn = unsafeBitCast(imp, to: KBSetAutoFn.self)
        _ = fn(client, sel, enabled, kbID)
    }

    func kbdSet(_ percent: Double) {
        guard let (client, kbID) = kbClientPair else { return }
        let clamped = max(0, min(100, percent))
        if clamped > 0 { lastNonZeroKbd = clamped }
        kbdSetAuto(false)
        let sel = NSSelectorFromString("setBrightness:fadeSpeed:commit:forKeyboard:")
        guard client.responds(to: sel),
              let imp = class_getMethodImplementation(object_getClass(client), sel) else { return }
        let fn = unsafeBitCast(imp, to: KBSetCommitFn.self)
        _ = fn(client, sel, Float(clamped / 100.0), 0, true, kbID)
    }

    func kbdToggle() -> Double {
        let cur = kbdGet() ?? 0
        if cur > 0 {
            lastNonZeroKbd = cur
            kbdSet(0)
            return 0
        } else {
            let target = lastNonZeroKbd > 0 ? lastNonZeroKbd : 60
            kbdSet(target)
            return target
        }
    }

    // MARK: - Finder Toggles

    func isDesktopIconsVisible() -> Bool {
        let out = runCapture("/usr/bin/defaults", ["read", "com.apple.finder", "CreateDesktop"])
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "0" || trimmed == "false" { return false }
        return true
    }

    func toggleDesktopIcons() -> Bool {
        let next = !isDesktopIconsVisible()
        _ = runCapture("/usr/bin/defaults", ["write", "com.apple.finder", "CreateDesktop", "-bool", next ? "true" : "false"])
        _ = runCapture("/usr/bin/killall", ["Finder"])
        return next
    }

    func isHiddenFilesVisible() -> Bool {
        let out = runCapture("/usr/bin/defaults", ["read", "com.apple.finder", "AppleShowAllFiles"])
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == "1" || trimmed == "true"
    }

    func toggleHiddenFiles() -> Bool {
        let next = !isHiddenFilesVisible()
        _ = runCapture("/usr/bin/defaults", ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", next ? "true" : "false"])
        _ = runCapture("/usr/bin/killall", ["Finder"])
        return next
    }

    private func runCapture(_ path: String, _ args: [String]) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    // MARK: - Screen Cleaning Mode

    func startCleanMode() {
        guard !cleanActive else { return }
        cleanActive = true
        NSApp.presentationOptions = [
            .hideDock,
            .hideMenuBar,
            .disableProcessSwitching,
            .disableHideApplication
        ]

        cleanWindows = []
        for (idx, screen) in NSScreen.screens.enumerated() {
            let win = CleanWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.onExit = { [weak self] in self?.stopCleanMode() }
            win.setFrame(screen.frame, display: true)
            win.backgroundColor = .black
            win.isOpaque = true
            win.level = .screenSaver
            win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            win.ignoresMouseEvents = false

            if idx == 0 {
                let label = NSTextField(labelWithString: "屏幕清洁模式  ·  连按 3 次 Esc 或按 ⌘Q 退出")
                label.font = NSFont.systemFont(ofSize: 15, weight: .regular)
                label.textColor = NSColor(white: 1.0, alpha: 0.24)
                label.alignment = .center
                label.sizeToFit()
                label.frame = NSRect(
                    x: (screen.frame.width - label.frame.width) / 2,
                    y: 48,
                    width: label.frame.width,
                    height: label.frame.height
                )
                win.contentView?.addSubview(label)
            }

            win.makeKeyAndOrderFront(nil)
            cleanWindows.append(win)
        }

        NSCursor.hide()
        NSApp.activate(ignoringOtherApps: true)
        cleanWindows.first?.makeKey()
    }

    func stopCleanMode() {
        guard cleanActive else { return }
        cleanActive = false
        for w in cleanWindows {
            w.orderOut(nil)
        }
        cleanWindows.removeAll()
        NSCursor.unhide()
        NSApp.presentationOptions = []
    }
}

private final class CleanWindow: NSWindow {
    private var escTimes: [Date] = []
    var onExit: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command),
           event.charactersIgnoringModifiers?.lowercased() == "q" {
            onExit?()
            return
        }
        if event.keyCode == 53 {
            let now = Date()
            escTimes.append(now)
            escTimes = escTimes.filter { now.timeIntervalSince($0) <= 1.5 }
            if escTimes.count >= 3 {
                onExit?()
                return
            }
        }
    }

    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
}
