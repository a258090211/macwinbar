import AppKit
import AudioToolbox
import Carbon
import CoreAudio
import CoreWLAN
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import Network

struct AudioOutputDevice: Identifiable, Equatable, Sendable {
    let id: AudioDeviceID
    let name: String
    let symbol: String
    let isDefault: Bool
}

struct BatterySnapshot: Equatable, Sendable {
    var present = false
    var level: Double = 1
    var charging = false
    var pluggedIn = false
    var charged = false
    var lowPower = false
    var timeRemainingMinutes: Int?
    // On-demand details sampled only when the control panel is open.
    var cycleCount: Int?
    var healthPercent: Int?
    var adapterWatts: Int?

    var percent: Int { Int((max(0, min(1, level)) * 100).rounded()) }

    var symbol: String {
        guard present else { return "powerplug.fill" }
        if charging { return "battery.100percent.bolt" }
        switch percent {
        case 88...100: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    var summaryText: String {
        guard present else { return "交流电源" }
        var parts = ["电池 \(percent)%"]
        if charging { parts.append("充电中") }
        else if charged && pluggedIn { parts.append("已充满") }
        else if pluggedIn { parts.append("已接电源") }
        if lowPower { parts.append("低电量模式") }
        return parts.joined(separator: " · ")
    }

    var statusLine: String {
        guard present else { return "使用外接电源供电" }
        var status: String
        if charging {
            status = "正在充电"
            if let m = timeRemainingMinutes, m > 0 { status += " · 约 \(Self.format(minutes: m))充满" }
        } else if charged && pluggedIn {
            status = "已充满"
        } else if pluggedIn {
            status = "已接电源，未在充电"
        } else {
            status = "使用电池"
            if let m = timeRemainingMinutes, m > 0 { status += " · 剩余约 \(Self.format(minutes: m))" }
        }
        if lowPower { status += " · 低电量模式" }
        return status
    }

    var detailLine: String? {
        guard present else { return nil }
        var parts: [String] = []
        if let healthPercent { parts.append("最大容量 \(healthPercent)%") }
        if let cycleCount { parts.append("循环 \(cycleCount) 次") }
        if let adapterWatts, adapterWatts > 0, pluggedIn { parts.append("适配器 \(adapterWatts) W") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func format(minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h > 0 && m > 0 { return "\(h) 小时 \(m) 分钟" }
        if h > 0 { return "\(h) 小时" }
        return "\(m) 分钟"
    }
}

struct NetworkSnapshot: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case wifi(bars: Int)
        case hotspot
        case wired
        case wifiOff
        case offline
        case noInternet
    }

    var kind: Kind = .offline
    var hasWiFi = false
    var wifiOn = false

    var glyph: StatusGlyph.Network {
        switch kind {
        case .wifi(let bars): return .wifi(bars)
        case .hotspot: return .hotspot
        case .wired: return .wired
        case .wifiOff: return .wifiOff
        case .offline: return .offline
        case .noInternet: return .noInternet
        }
    }

    var title: String {
        switch kind {
        case .wifi: return "Wi-Fi"
        case .hotspot: return "个人热点"
        case .wired: return "以太网"
        case .wifiOff: return "Wi-Fi"
        case .offline: return hasWiFi ? "Wi-Fi" : "网络"
        case .noInternet: return "无互联网连接"
        }
    }

    var subtitle: String {
        switch kind {
        case .wifi(let bars):
            return bars >= 3 ? "已连接 · 信号良好" : bars == 2 ? "已连接 · 信号一般" : "已连接 · 信号较弱"
        case .hotspot: return "已通过个人热点连接"
        case .wired: return "已通过有线网络连接"
        case .wifiOff: return "已关闭"
        case .offline: return "未连接"
        case .noInternet: return "已连接但无法访问互联网"
        }
    }

    var symbol: String {
        switch kind {
        case .wifi: return "wifi"
        case .hotspot: return "personalhotspot"
        case .wired: return "network"
        case .wifiOff, .offline: return "wifi.slash"
        case .noInternet: return "wifi.exclamationmark"
        }
    }

    var summaryText: String {
        switch kind {
        case .wifi: return "Wi-Fi 已连接"
        case .hotspot: return "个人热点"
        case .wired: return "以太网已连接"
        case .wifiOff: return "Wi-Fi 已关闭"
        case .offline: return "未连接网络"
        case .noInternet: return "无互联网"
        }
    }
}

struct AudioSnapshot: Equatable, Sendable {
    var volume: Double = 0.5
    var muted = false
    var canControl = true
    var deviceName = ""
    var deviceID: AudioDeviceID = kAudioObjectUnknown
    var outputs: [AudioOutputDevice] = []
    var inputDeviceID: AudioDeviceID = kAudioObjectUnknown
    var inputDeviceName = ""
    var inputMuted = false
    var canMuteInput = false
    var inputs: [AudioOutputDevice] = []

    var percent: Int { Int((max(0, min(1, volume)) * 100).rounded()) }

    var symbol: String {
        if muted || !canControl || percent == 0 { return "speaker.slash.fill" }
        if percent < 34 { return "speaker.wave.1.fill" }
        if percent < 67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    var summaryText: String {
        if !canControl { return "音量不可调" }
        return muted ? "已静音" : "音量 \(percent)%"
    }
}

struct BrightnessSnapshot: Equatable, Sendable {
    var available = false
    var level: Double = 0.75

    var percent: Int { Int((max(0, min(1, level)) * 100).rounded()) }
}

struct InputSourceSnapshot: Equatable, Sendable {
    var id = ""
    var name = ""
    var shortLabel = "A"
    var canCycle = false

    static func badge(for id: String, name: String) -> String {
        let lower = (id + " " + name).lowercased()
        if lower.contains("pinyin") || name.contains("拼音") { return "拼" }
        if lower.contains("wubi") || name.contains("五笔") { return "五" }
        if lower.contains("shuangpin") || name.contains("双拼") { return "双" }
        if lower.contains("scim") || lower.contains("tcim") || lower.contains("chinese") || name.contains("中文") { return "中" }
        if lower.contains("japanese") || lower.contains("kotoeri") || name.contains("日") { return "あ" }
        if lower.contains("korean") || name.contains("韩") { return "한" }
        if lower.contains("abc") || lower.contains("us") || lower.contains("british") { return "A" }
        if let first = name.trimmingCharacters(in: .whitespacesAndNewlines).first {
            return String(first).uppercased()
        }
        return "A"
    }
}

struct SystemStatusSnapshot: Equatable, Sendable {
    var battery = BatterySnapshot()
    var network = NetworkSnapshot()
    var audio = AudioSnapshot()
    var brightness = BrightnessSnapshot()
    var inputSource = InputSourceSnapshot()
    var keepAwake = false

    var glyph: StatusGlyph {
        StatusGlyph(
            hasBattery: battery.present,
            batteryLevel: battery.level,
            charging: battery.charging,
            pluggedIn: battery.pluggedIn,
            lowPower: battery.lowPower,
            network: network.glyph,
            volume: audio.volume,
            muted: audio.muted,
            canControlVolume: audio.canControl,
            micMuted: audio.inputMuted,
            keepAwake: keepAwake
        )
    }

    var tooltip: String {
        [network.summaryText, audio.summaryText, battery.present ? battery.summaryText : nil]
            .compactMap { $0 }
            .joined(separator: " · ") + "\n点击打开快捷控制 · 滚轮调节音量"
    }
}

/// Lightweight, event-driven system status monitor (battery, network, audio).
/// Uses only public frameworks and never requests Location or Bluetooth permissions.
/// Detailed metrics (battery health/cycles, full audio output list) are sampled on demand.
@MainActor
final class SystemStatus {
    private(set) var snapshot = SystemStatusSnapshot()
    var onChange: (() -> Void)?
    private(set) var started = false
    private var panelOpen = false

    private let queue = DispatchQueue(label: "local.windowbar.systemstatus", qos: .utility)
    nonisolated(unsafe) private var powerSource: CFRunLoopSource?
    nonisolated(unsafe) private var powerObserver: NSObjectProtocol?
    nonisolated(unsafe) private var inputObserver: NSObjectProtocol?
    nonisolated(unsafe) private var sleepAssertion: IOPMAssertionID = 0
    private var pathMonitor: NWPathMonitor?
    private var detailTimer: Timer?
    private var lastPath: NWPath?
    private lazy var cleaning = CleaningOverlay()

    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var deviceListListener: AudioObjectPropertyListenerBlock?
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var muteListener: AudioObjectPropertyListenerBlock?
    private var observedDevice: AudioDeviceID = kAudioObjectUnknown

    deinit {
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        if let powerObserver { NotificationCenter.default.removeObserver(powerObserver) }
        if let inputObserver { DistributedNotificationCenter.default().removeObserver(inputObserver) }
        if sleepAssertion != 0 { IOPMAssertionRelease(sleepAssertion) }
        pathMonitor?.cancel()
    }

    func start() {
        guard !started else { return }
        started = true
        installPowerMonitor()
        installNetworkMonitor()
        installAudioMonitor()
        installInputSourceMonitor()
        refreshAll(includeDetails: panelOpen)
    }

    func stop() {
        guard started else { return }
        started = false
        detailTimer?.invalidate()
        detailTimer = nil
        cleaning.stop()
        releaseKeepAwake()
        if let powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes)
            self.powerSource = nil
        }
        if let powerObserver {
            NotificationCenter.default.removeObserver(powerObserver)
            self.powerObserver = nil
        }
        if let inputObserver {
            DistributedNotificationCenter.default().removeObserver(inputObserver)
            self.inputObserver = nil
        }
        pathMonitor?.cancel()
        pathMonitor = nil
        lastPath = nil
        removeAudioListeners()
    }

    func setPanelOpen(_ open: Bool) {
        guard panelOpen != open else { return }
        panelOpen = open
        detailTimer?.invalidate()
        detailTimer = nil
        if open && started {
            refreshAll(includeDetails: true)
            let timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshAll(includeDetails: true) }
            }
            timer.tolerance = 5
            detailTimer = timer
        }
    }

    var barItems: [BarItem] {
        let g = snapshot.glyph
        let netHelp = "\(snapshot.network.summaryText)\n点击打开快捷控制 · 右键切换网络"
        let deviceSuffix = snapshot.audio.deviceName.isEmpty ? "" : " · \(snapshot.audio.deviceName)"
        let micSuffix = snapshot.audio.inputMuted ? " · 麦克风已静音" : ""
        let audioHelp = "\(snapshot.audio.summaryText)\(deviceSuffix)\(micSuffix)\n点击打开快捷控制 · 滚轮调节音量"
        let awakeSuffix = snapshot.keepAwake ? " · 防休眠已开启" : ""
        let powerHelp = "\(snapshot.battery.summaryText)\(awakeSuffix)\n点击打开快捷控制 · 右键电源选项"
        return [
            BarItem(id: .netStatus, title: "网络", help: netHelp, statusGlyph: g),
            BarItem(id: .audioStatus, title: "声音", help: audioHelp, statusGlyph: g),
            BarItem(id: .powerStatus, title: snapshot.battery.present ? "电池" : "控制中心", help: powerHelp, statusGlyph: g)
        ]
    }

    // MARK: - Actions

    func setVolume(_ value: Double) {
        let clamped = Float(max(0, min(1, value)))
        let device = snapshot.audio.deviceID
        guard device != kAudioObjectUnknown, snapshot.audio.canControl else { return }
        queue.async { [weak self] in
            if clamped > 0.001 { Self.writeMute(false, on: device) }
            Self.writeVolume(clamped, on: device)
            let audio = Self.readAudio(includeOutputs: true)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.updateAudio(audio) }
            }
        }
    }

    func stepVolume(delta: Double) {
        guard snapshot.audio.canControl else { return }
        let base = snapshot.audio.muted && delta > 0 ? 0 : snapshot.audio.volume
        let next = max(0, min(1, (base + delta)))
        if next <= 0.001 {
            setMuted(true)
        } else {
            setVolume(next)
        }
    }

    func toggleMute() {
        setMuted(!snapshot.audio.muted)
    }

    func setMuted(_ muted: Bool) {
        let device = snapshot.audio.deviceID
        guard device != kAudioObjectUnknown, snapshot.audio.canControl else { return }
        queue.async { [weak self] in
            Self.writeMute(muted, on: device)
            let audio = Self.readAudio(includeOutputs: true)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.updateAudio(audio) }
            }
        }
    }

    func selectOutput(_ id: AudioDeviceID) {
        guard id != kAudioObjectUnknown else { return }
        queue.async { [weak self] in
            var target = id
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                       UInt32(MemoryLayout<AudioDeviceID>.size), &target)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.attachDeviceListeners(to: id)
                    self?.refreshAudio()
                }
            }
        }
    }

    func selectInput(_ id: AudioDeviceID) {
        guard id != kAudioObjectUnknown else { return }
        queue.async { [weak self] in
            var target = id
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                       UInt32(MemoryLayout<AudioDeviceID>.size), &target)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.refreshAudio() }
            }
        }
    }

    func toggleMicMute() {
        let device = snapshot.audio.inputDeviceID
        guard device != kAudioObjectUnknown, snapshot.audio.canMuteInput else { return }
        let nextMuted = !snapshot.audio.inputMuted
        queue.async { [weak self] in
            Self.writeInputMute(nextMuted, on: device)
            let audio = Self.readAudio(includeOutputs: true)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.updateAudio(audio) }
            }
        }
    }

    func setBrightness(_ value: Double) {
        let clamped = Float(max(0.02, min(1, value)))
        guard snapshot.brightness.available else { return }
        var next = snapshot
        next.brightness.level = Double(clamped)
        commit(next)
        queue.async {
            Self.writeBrightness(clamped)
        }
    }

    func toggleKeepAwake() {
        if sleepAssertion != 0 {
            releaseKeepAwake()
        } else {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypeNoDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "WindowBar 防休眠" as CFString,
                &id
            )
            if result == kIOReturnSuccess {
                sleepAssertion = id
                var next = snapshot
                next.keepAwake = true
                commit(next)
            }
        }
    }

    private func releaseKeepAwake() {
        if sleepAssertion != 0 {
            IOPMAssertionRelease(sleepAssertion)
            sleepAssertion = 0
        }
        if snapshot.keepAwake {
            var next = snapshot
            next.keepAwake = false
            commit(next)
        }
    }

    func cycleInputSource() {
        let list = Self.selectableInputSources()
        guard list.count > 1 else { return }
        let currentID = snapshot.inputSource.id
        let nextIndex: Int
        if let idx = list.firstIndex(where: { $0.id == currentID }) {
            nextIndex = (idx + 1) % list.count
        } else {
            nextIndex = 0
        }
        TISSelectInputSource(list[nextIndex].source)
        refreshInputSource()
    }

    func startCleaning() {
        cleaning.start()
    }

    static func sleepDisplay() {
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            task.arguments = ["displaysleepnow"]
            try? task.run()
        }
    }

    static func openActivityMonitor() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    func setWiFiPower(_ on: Bool) {
        let path = lastPath
        queue.async { [weak self] in
            if let iface = CWWiFiClient.shared().interface() {
                try? iface.setPower(on)
            }
            let net = Self.readNetwork(path: path)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.updateNetwork(net) }
            }
        }
    }

    static func openSettings(_ pane: String) {
        guard let url = URL(string: pane) else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Refresh

    private func refreshAll(includeDetails: Bool) {
        let path = lastPath
        let inputSrc = Self.readInputSource()
        queue.async { [weak self] in
            let battery = Self.readBattery(includeDetails: includeDetails)
            let network = Self.readNetwork(path: path)
            let audio = Self.readAudio(includeOutputs: includeDetails)
            let brightness = Self.readBrightness()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.started else { return }
                    var next = self.snapshot
                    next.battery = battery
                    next.network = network
                    next.audio = audio
                    next.brightness = brightness
                    next.inputSource = inputSrc
                    next.keepAwake = self.sleepAssertion != 0
                    self.attachDeviceListeners(to: audio.deviceID)
                    self.commit(next)
                }
            }
        }
    }

    private func refreshInputSource() {
        guard started else { return }
        var next = snapshot
        next.inputSource = Self.readInputSource()
        commit(next)
    }

    private func refreshBattery() {
        let details = panelOpen
        queue.async { [weak self] in
            let battery = Self.readBattery(includeDetails: details)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.started else { return }
                    var next = self.snapshot
                    next.battery = battery
                    self.commit(next)
                }
            }
        }
    }

    private func refreshNetwork(path: NWPath?) {
        queue.async { [weak self] in
            let network = Self.readNetwork(path: path)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.updateNetwork(network) }
            }
        }
    }

    private func refreshAudio() {
        let details = panelOpen
        queue.async { [weak self] in
            let audio = Self.readAudio(includeOutputs: details)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.updateAudio(audio) }
            }
        }
    }

    private func updateNetwork(_ network: NetworkSnapshot) {
        guard started else { return }
        var next = snapshot
        next.network = network
        commit(next)
    }

    private func updateAudio(_ audio: AudioSnapshot) {
        guard started else { return }
        attachDeviceListeners(to: audio.deviceID)
        var next = snapshot
        next.audio = audio
        commit(next)
    }

    private func commit(_ next: SystemStatusSnapshot) {
        guard next != snapshot else { return }
        snapshot = next
        onChange?()
    }

    // MARK: - Power Monitoring

    private func installPowerMonitor() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let monitor = Unmanaged<SystemStatus>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refreshBattery() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerSource = source
        }
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshBattery() }
        }
    }

    nonisolated private static func readBattery(includeDetails: Bool) -> BatterySnapshot {
        var snap = BatterySnapshot()
        snap.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return snap
        }
        for item in list {
            guard let desc = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey as String] as? String) == (kIOPSInternalBatteryType as String),
                  (desc[kIOPSIsPresentKey as String] as? Bool) != false else { continue }
            snap.present = true
            let current = (desc[kIOPSCurrentCapacityKey as String] as? Int) ?? 0
            let maxCap = max(1, (desc[kIOPSMaxCapacityKey as String] as? Int) ?? 100)
            snap.level = Double(current) / Double(maxCap)
            snap.charging = (desc[kIOPSIsChargingKey as String] as? Bool) == true
            snap.charged = (desc[kIOPSIsChargedKey as String] as? Bool) == true
            snap.pluggedIn = (desc[kIOPSPowerSourceStateKey as String] as? String) == (kIOPSACPowerValue as String)
            let key = snap.charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
            if let minutes = desc[key as String] as? Int, minutes > 0, minutes < 6000 {
                snap.timeRemainingMinutes = minutes
            }
            break
        }
        if includeDetails && snap.present {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            if service != 0 {
                defer { IOObjectRelease(service) }
                var props: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                   let dict = props?.takeRetainedValue() as? [String: Any] {
                    snap.cycleCount = dict["CycleCount"] as? Int
                    let design = dict["DesignCapacity"] as? Int
                    let rawMax = (dict["AppleRawMaxCapacity"] as? Int) ?? (dict["MaxCapacity"] as? Int)
                    if let design, design > 0, let rawMax, rawMax > 0 {
                        snap.healthPercent = min(100, Int((Double(rawMax) / Double(design) * 100).rounded()))
                    }
                    if let adapter = dict["AdapterDetails"] as? [String: Any] {
                        snap.adapterWatts = adapter["Watts"] as? Int
                    }
                }
            }
        }
        return snap
    }

    // MARK: - Network Monitoring (no SSID read -> no Location permission)

    private func installNetworkMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.started else { return }
                    self.lastPath = path
                    self.refreshNetwork(path: path)
                }
            }
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
    }

    nonisolated private static func readNetwork(path: NWPath?) -> NetworkSnapshot {
        var snap = NetworkSnapshot()
        let iface = CWWiFiClient.shared().interface()
        snap.hasWiFi = iface != nil
        snap.wifiOn = iface?.powerOn() == true

        if let path {
            if path.status == .satisfied {
                if path.usesInterfaceType(.wiredEthernet) {
                    snap.kind = .wired
                } else if path.usesInterfaceType(.wifi) {
                    if path.isExpensive {
                        snap.kind = .hotspot
                    } else {
                        let rssi = iface?.rssiValue() ?? -55
                        let bars = rssi >= -55 ? 3 : rssi >= -72 ? 2 : 1
                        snap.kind = .wifi(bars: bars)
                    }
                } else if path.usesInterfaceType(.cellular) {
                    snap.kind = .hotspot
                } else {
                    snap.kind = .wired
                }
            } else {
                if snap.hasWiFi && !snap.wifiOn {
                    snap.kind = .wifiOff
                } else if path.status == .requiresConnection || (snap.wifiOn && iface != nil && iface?.interfaceMode() != CWInterfaceMode.none) {
                    snap.kind = .noInternet
                } else {
                    snap.kind = .offline
                }
            }
        } else if snap.hasWiFi && !snap.wifiOn {
            snap.kind = .wifiOff
        }
        return snap
    }

    // MARK: - CoreAudio Monitoring

    private func installAudioMonitor() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.refreshAudio() }
            }
        }
        defaultDeviceListener = defBlock
        AudioObjectAddPropertyListenerBlock(system, &defaultAddr, queue, defBlock)

        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.panelOpen else { return }
                    self.refreshAudio()
                }
            }
        }
        deviceListListener = listBlock
        AudioObjectAddPropertyListenerBlock(system, &listAddr, queue, listBlock)

        var inputAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let inputBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.panelOpen else { return }
                    self.refreshAudio()
                }
            }
        }
        defaultInputListener = inputBlock
        AudioObjectAddPropertyListenerBlock(system, &inputAddr, queue, inputBlock)
    }

    private func attachDeviceListeners(to device: AudioDeviceID) {
        guard device != observedDevice else { return }
        detachDeviceListeners()
        guard device != kAudioObjectUnknown else { return }
        observedDevice = device

        var volAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let volBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.refreshAudio() }
            }
        }
        volumeListener = volBlock
        AudioObjectAddPropertyListenerBlock(device, &volAddr, queue, volBlock)

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        let muteBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.refreshAudio() }
            }
        }
        muteListener = muteBlock
        AudioObjectAddPropertyListenerBlock(device, &muteAddr, queue, muteBlock)
    }

    private func detachDeviceListeners() {
        guard observedDevice != kAudioObjectUnknown else { return }
        let device = observedDevice
        observedDevice = kAudioObjectUnknown
        if let volumeListener {
            var volAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(device, &volAddr, queue, volumeListener)
            self.volumeListener = nil
        }
        if let muteListener {
            var muteAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(device, &muteAddr, queue, muteListener)
            self.muteListener = nil
        }
    }

    private func removeAudioListeners() {
        detachDeviceListeners()
        let system = AudioObjectID(kAudioObjectSystemObject)
        if let defaultDeviceListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(system, &addr, queue, defaultDeviceListener)
            self.defaultDeviceListener = nil
        }
        if let deviceListListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(system, &addr, queue, deviceListListener)
            self.deviceListListener = nil
        }
        if let defaultInputListener {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(system, &addr, queue, defaultInputListener)
            self.defaultInputListener = nil
        }
    }

    nonisolated private static func defaultDevice(selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device)
        return status == noErr ? device : kAudioObjectUnknown
    }

    nonisolated private static func defaultOutputDevice() -> AudioDeviceID {
        defaultDevice(selector: kAudioHardwarePropertyDefaultOutputDevice)
    }

    nonisolated private static func defaultInputDevice() -> AudioDeviceID {
        defaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice)
    }

    nonisolated private static func canMuteInput(on device: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &addr)
            && AudioObjectIsPropertySettable(device, &addr, &settable) == noErr
            && settable.boolValue
    }

    nonisolated private static func readInputMute(on device: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &muted) == noErr && muted != 0
    }

    nonisolated private static func writeInputMute(_ muted: Bool, on device: AudioDeviceID) {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(device, &addr),
              AudioObjectIsPropertySettable(device, &addr, &settable) == noErr,
              settable.boolValue else { return }
        var val: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &val)
    }

    nonisolated private static func readVolume(on device: AudioDeviceID) -> Float? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(device, &addr) {
            var vol: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &vol) == noErr {
                return vol
            }
        }
        return nil
    }

    nonisolated private static func writeVolume(_ value: Float, on device: AudioDeviceID) {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(device, &addr),
              AudioObjectIsPropertySettable(device, &addr, &settable) == noErr,
              settable.boolValue else { return }
        var vol = Float32(value)
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &vol)
    }

    nonisolated private static func readMute(on device: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &muted) == noErr && muted != 0
    }

    nonisolated private static func writeMute(_ muted: Bool, on device: AudioDeviceID) {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(device, &addr),
              AudioObjectIsPropertySettable(device, &addr, &settable) == noErr,
              settable.boolValue else { return }
        var val: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &val)
    }

    nonisolated private static func deviceName(_ device: AudioDeviceID) -> String {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &cfName) == noErr,
              let name = cfName?.takeRetainedValue() as String? else { return "" }
        return name
    }

    nonisolated private static func deviceSymbol(_ device: AudioDeviceID, name: String) -> String {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &transport)
        let lower = name.lowercased()
        if lower.contains("airpods") { return "airpodspro" }
        if lower.contains("headphone") || lower.contains("耳机") || lower.contains("ear") { return "headphones" }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "display"
        case kAudioDeviceTransportTypeUSB:
            return "hifispeaker"
        default:
            return "speaker.wave.2"
        }
    }

    nonisolated private static func hasStreams(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return false }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.contains { $0.mNumberChannels > 0 }
    }

    nonisolated private static func readAudio(includeOutputs: Bool) -> AudioSnapshot {
        var snap = AudioSnapshot()
        let def = defaultOutputDevice()
        snap.deviceID = def
        if def != kAudioObjectUnknown {
            snap.deviceName = deviceName(def)
            if let vol = readVolume(on: def) {
                snap.volume = Double(vol)
                snap.canControl = true
            } else {
                snap.canControl = false
            }
            snap.muted = readMute(on: def)
        } else {
            snap.canControl = false
        }

        let defIn = defaultInputDevice()
        snap.inputDeviceID = defIn
        if defIn != kAudioObjectUnknown {
            snap.inputDeviceName = deviceName(defIn)
            snap.canMuteInput = canMuteInput(on: defIn)
            snap.inputMuted = snap.canMuteInput && readInputMute(on: defIn)
        }

        if includeOutputs {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var size: UInt32 = 0
            if AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
               size > 0 {
                let count = Int(size) / MemoryLayout<AudioDeviceID>.size
                var ids = [AudioDeviceID](repeating: 0, count: count)
                if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr {
                    snap.outputs = ids.compactMap { id in
                        guard hasStreams(id, scope: kAudioDevicePropertyScopeOutput) else { return nil }
                        let name = deviceName(id)
                        guard !name.isEmpty else { return nil }
                        return AudioOutputDevice(id: id, name: name, symbol: deviceSymbol(id, name: name), isDefault: id == def)
                    }
                    snap.inputs = ids.compactMap { id in
                        guard hasStreams(id, scope: kAudioDevicePropertyScopeInput) else { return nil }
                        let name = deviceName(id)
                        guard !name.isEmpty else { return nil }
                        return AudioOutputDevice(id: id, name: name, symbol: "mic", isDefault: id == defIn)
                    }
                }
            }
        }
        return snap
    }

    // MARK: - Built-in Display Brightness (optional, dynamic lookup)

    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    nonisolated(unsafe) private static let displayServicesHandle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
        RTLD_LAZY
    )
    nonisolated private static let getBrightnessFn: GetBrightnessFn? = {
        guard let h = displayServicesHandle, let sym = dlsym(h, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(sym, to: GetBrightnessFn.self)
    }()
    nonisolated private static let setBrightnessFn: SetBrightnessFn? = {
        guard let h = displayServicesHandle, let sym = dlsym(h, "DisplayServicesSetBrightness") else { return nil }
        return unsafeBitCast(sym, to: SetBrightnessFn.self)
    }()

    nonisolated private static func builtinDisplayID() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    nonisolated private static func readBrightness() -> BrightnessSnapshot {
        guard let display = builtinDisplayID(), let getFn = getBrightnessFn, setBrightnessFn != nil else {
            return BrightnessSnapshot(available: false, level: 0)
        }
        var level: Float = 0
        guard getFn(display, &level) == 0 else { return BrightnessSnapshot(available: false, level: 0) }
        return BrightnessSnapshot(available: true, level: Double(max(0, min(1, level))))
    }

    nonisolated private static func writeBrightness(_ level: Float) {
        guard let display = builtinDisplayID(), let setFn = setBrightnessFn else { return }
        _ = setFn(display, level)
    }

    // MARK: - Input Source (Carbon TIS, main thread only)

    private func installInputSourceMonitor() {
        inputObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshInputSource() }
        }
    }

    private static func tisString(_ source: TISInputSource, _ key: CFString) -> String {
        guard let raw = TISGetInputSourceProperty(source, key) else { return "" }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    private static func selectableInputSources() -> [(id: String, name: String, source: TISInputSource)] {
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource as Any,
            kTISPropertyInputSourceIsSelectCapable: true,
            kTISPropertyInputSourceIsEnabled: true
        ]
        guard let raw = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource] else {
            return []
        }
        return raw.compactMap { src in
            let id = tisString(src, kTISPropertyInputSourceID)
            let name = tisString(src, kTISPropertyLocalizedName)
            guard !id.isEmpty else { return nil }
            return (id, name, src)
        }
    }

    private static func readInputSource() -> InputSourceSnapshot {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return InputSourceSnapshot()
        }
        let id = tisString(current, kTISPropertyInputSourceID)
        let name = tisString(current, kTISPropertyLocalizedName)
        let count = selectableInputSources().count
        return InputSourceSnapshot(
            id: id,
            name: name,
            shortLabel: InputSourceSnapshot.badge(for: id, name: name),
            canCycle: count > 1
        )
    }
}
