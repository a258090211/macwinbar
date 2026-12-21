import AppKit
import Darwin
import Foundation
import IOKit

// MARK: - Enums & Snapshots (referencing a258090211/mackit SystemMonitor)

enum MemoryPressureLevel: String, Equatable, Sendable {
    case normal
    case warning
    case critical

    var label: String? {
        switch self {
        case .normal: return nil
        case .warning: return "内存紧张"
        case .critical: return "内存告急"
        }
    }
}

enum FanControlPreset: String, CaseIterable, Identifiable, Sendable {
    case auto
    case quiet
    case balanced
    case cooling
    case max

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .auto: return "自动"
        case .quiet: return "静音"
        case .balanced: return "均衡"
        case .cooling: return "强冷"
        case .max: return "全速"
        }
    }

    var menuTitle: String {
        switch self {
        case .auto: return "自动（系统温控）"
        case .quiet: return "静音（2000 RPM）"
        case .balanced: return "均衡（3500 RPM）"
        case .cooling: return "强冷（5200 RPM）"
        case .max: return "全速"
        }
    }

    var targetRPM: Int? {
        switch self {
        case .auto: return nil
        case .quiet: return 2000
        case .balanced: return 3500
        case .cooling: return 5200
        case .max: return -1
        }
    }

    static func matching(isManual: Bool, targetRPM: Int, maxRPM: Int) -> FanControlPreset {
        guard isManual else { return .auto }
        if targetRPM <= 2300 { return .quiet }
        if targetRPM <= 4200 { return .balanced }
        if targetRPM < maxRPM - 400 { return .cooling }
        return .max
    }
}

enum PowerModePreset: String, CaseIterable, Identifiable, Sendable {
    case low
    case auto
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: return "低电量"
        case .auto: return "自动"
        case .high: return "高功率"
        }
    }
}

enum TaskbarMetricKind: String, CaseIterable, Identifiable, Sendable {
    case cpu
    case memory
    case temp
    case fan
    case gpu
    case disk
    case network

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "内存"
        case .temp: return "温度"
        case .fan: return "风扇"
        case .gpu: return "GPU"
        case .disk: return "磁盘"
        case .network: return "网速"
        }
    }

    static let defaultEnabled: [TaskbarMetricKind] = [.cpu, .memory, .temp, .network]
}

struct FanSnapshot: Identifiable, Equatable, Sendable {
    let id: Int
    var actualRPM: Int
    var minRPM: Int
    var maxRPM: Int
    var targetRPM: Int
    var manual: Bool

    var ratio: Double {
        let span = max(1, maxRPM - minRPM)
        return max(0, min(1, Double(actualRPM - minRPM) / Double(span)))
    }
}

struct SystemMetricsSnapshot: Equatable, Sendable {
    var cpuTotal: Double = 0
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var cpuHistory: [Double] = []

    var memoryUsedGB: Double = 0
    var memoryTotalGB: Double = 0
    var memoryRatio: Double = 0
    var memoryPressure: MemoryPressureLevel = .normal
    var memoryHistory: [Double] = []

    var cpuTempC: Double?
    var tempHistory: [Double] = []

    var gpuPercent: Double?
    var gpuHistory: [Double] = []

    var diskFreeGB: Double = 0
    var diskTotalGB: Double = 0
    var diskUsedPercent: Double = 0
    var diskHistory: [Double] = []

    var uploadBytesPerSec: Double = 0
    var downloadBytesPerSec: Double = 0
    var localIP: String = ""
    var netHistory: [Double] = []

    var fans: [FanSnapshot] = []
    var fanHistory: [Double] = []

    // Battery deep telemetry (AppleSmartBattery)
    var hasBattery = false
    var batteryPercent: Int = 0
    var batteryIsCharging = false
    var batteryExternalConnected = false
    var batteryFullyCharged = false
    var batteryPowerWatts: Double = 0
    var systemPowerInWatts: Double = 0
    var systemLoadWatts: Double = 0
    var adapterMaxWatts: Int = 0
    var batteryCycleCount: Int?
    var batteryHealthPercent: Int?
    var isLowPowerMode = false

    var maxFanRPM: Int { fans.map(\.actualRPM).max() ?? 0 }
    var primaryFan: FanSnapshot? { fans.first }
    var fanIsManual: Bool { fans.contains(where: \.manual) }
    var fanMinRPM: Int { fans.first?.minRPM ?? 1200 }
    var fanMaxRPM: Int { fans.first?.maxRPM ?? 7200 }
    var fanTargetRPM: Int { fans.first?.targetRPM ?? 0 }

    static func formatSpeed(_ bytesPerSec: Double) -> String {
        let bps = max(0, bytesPerSec)
        if bps < 1024 { return "\(Int(bps)) B/s" }
        let kb = bps / 1024
        if kb < 1024 { return String(format: kb < 10 ? "%.1f KB/s" : "%.0f KB/s", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: mb < 10 ? "%.2f MB/s" : "%.1f MB/s", mb) }
        return String(format: "%.2f GB/s", mb / 1024)
    }

    static func formatCompactRate(_ bytesPerSec: Double) -> String {
        let bps = max(0, bytesPerSec)
        if bps < 1024 { return "0K" }
        let kb = bps / 1024
        if kb < 1000 { return String(format: "%.0fK", kb) }
        let mb = kb / 1024
        if mb < 10 { return String(format: "%.1fM", mb) }
        return String(format: "%.0fM", mb)
    }

    static func formatGB(_ gb: Double) -> String {
        gb >= 100 ? String(format: "%.0f GB", gb) : String(format: "%.1f GB", gb)
    }

    static func formatWatts(_ w: Double) -> String {
        abs(w) < 10 ? String(format: "%.1fW", abs(w)) : String(format: "%.0fW", abs(w))
    }
}

// MARK: - Apple Silicon Thermal Sensor via IOHIDEventSystem (referencing mackit)

private enum IOHIDThermalReader {
    private typealias CreateClientFn = @convention(c) (CFAllocator?) -> CFTypeRef?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> CFArray?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> CFTypeRef?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> CFTypeRef?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, UInt32) -> Double

    private struct API: @unchecked Sendable {
        let createClient: CreateClientFn
        let setMatching: SetMatchingFn
        let copyServices: CopyServicesFn
        let copyProperty: CopyPropertyFn
        let copyEvent: CopyEventFn
        let getFloat: GetFloatFn
    }

    private static let api: API? = {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        func sym<T>(_ name: String, as type: T.Type) -> T? {
            guard let ptr = dlsym(handle, name) else { return nil }
            return unsafeBitCast(ptr, to: T.self)
        }
        guard let c = sym("IOHIDEventSystemClientCreate", as: CreateClientFn.self),
              let m = sym("IOHIDEventSystemClientSetMatching", as: SetMatchingFn.self),
              let s = sym("IOHIDEventSystemClientCopyServices", as: CopyServicesFn.self),
              let p = sym("IOHIDServiceClientCopyProperty", as: CopyPropertyFn.self),
              let e = sym("IOHIDServiceClientCopyEvent", as: CopyEventFn.self),
              let f = sym("IOHIDEventGetFloatValue", as: GetFloatFn.self) else { return nil }
        return API(createClient: c, setMatching: m, copyServices: s, copyProperty: p, copyEvent: e, getFloat: f)
    }()

    static func readTemperature() -> Double? {
        guard let api, let client = api.createClient(kCFAllocatorDefault) else { return nil }
        let matching: [String: Any] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]
        api.setMatching(client, matching as CFDictionary)
        guard let services = api.copyServices(client) as? [AnyObject] else { return nil }

        var primary: [Double] = []
        var secondary: [Double] = []
        for svc in services {
            guard let name = api.copyProperty(svc, "Product" as CFString) as? String,
                  let event = api.copyEvent(svc, 15, 0, 0) else { continue }
            let val = api.getFloat(event, UInt32(15 << 16))
            guard val.isFinite, val > 15, val < 120 else { continue }
            if name.hasPrefix("pACC MTR Temp Sensor") || name.hasPrefix("eACC MTR Temp Sensor") {
                primary.append(val)
            } else if name.hasPrefix("PMU tdie") || name.hasPrefix("SOC MTR Temp Sensor") {
                secondary.append(val)
            }
        }
        let chosen = !primary.isEmpty ? primary : secondary
        guard !chosen.isEmpty else { return nil }
        return chosen.reduce(0, +) / Double(chosen.count)
    }
}

// MARK: - AppleSMC Bridge (referencing mackit & exelban/stats)

final class SMCBridge {
    private struct KeyData {
        struct Vers {
            var major: CUnsignedChar = 0
            var minor: CUnsignedChar = 0
            var build: CUnsignedChar = 0
            var reserved: CUnsignedChar = 0
            var release: CUnsignedShort = 0
        }
        struct LimitData {
            var version: UInt16 = 0
            var length: UInt16 = 0
            var cpuPLimit: UInt32 = 0
            var gpuPLimit: UInt32 = 0
            var memPLimit: UInt32 = 0
        }
        struct KeyInfo {
            var dataSize: IOByteCount32 = 0
            var dataType: UInt32 = 0
            var dataAttributes: UInt8 = 0
        }
        typealias Bytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                           UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                           UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                           UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
        var key: UInt32 = 0
        var vers = Vers()
        var pLimitData = LimitData()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: Bytes = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private struct Value {
        var key: String
        var dataSize: UInt32 = 0
        var dataType: String = ""
        var bytes: [UInt8] = Array(repeating: 0, count: 32)
        init(_ key: String) { self.key = key }
    }

    private var conn: io_connect_t = 0

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
        conn = connection
    }

    deinit {
        if conn != 0 { IOServiceClose(conn) }
    }

    private static func fourCC(_ str: String) -> UInt32 {
        str.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func fromFourCC(_ code: UInt32) -> String {
        let scalars = [24, 16, 8, 0].compactMap { UnicodeScalar((code >> $0) & 0xff) }
        return String(String.UnicodeScalarView(scalars))
    }

    private func call(_ input: inout KeyData, _ output: inout KeyData) -> kern_return_t {
        var outSize = MemoryLayout<KeyData>.stride
        return IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<KeyData>.stride, &output, &outSize)
    }

    private func read(_ val: inout Value) -> kern_return_t {
        guard val.key.count == 4 else { return kIOReturnBadArgument }
        var input = KeyData()
        var output = KeyData()
        input.key = Self.fourCC(val.key)
        input.data8 = 9
        var kr = call(&input, &output)
        guard kr == kIOReturnSuccess, output.result == 0 else { return kr == kIOReturnSuccess ? kIOReturnNotFound : kr }
        val.dataSize = output.keyInfo.dataSize
        val.dataType = Self.fromFourCC(output.keyInfo.dataType)
        guard val.dataSize > 0, val.dataSize <= 32 else { return kIOReturnNotFound }

        input.keyInfo.dataSize = val.dataSize
        input.data8 = 5
        kr = call(&input, &output)
        guard kr == kIOReturnSuccess, output.result == 0 else { return kr == kIOReturnSuccess ? kIOReturnError : kr }
        withUnsafeBytes(of: output.bytes) { raw in
            for i in 0..<min(32, Int(val.dataSize)) { val.bytes[i] = raw[i] }
        }
        return kIOReturnSuccess
    }

    private func write(_ val: Value) -> kern_return_t {
        guard val.key.count == 4, val.dataSize > 0, val.dataSize <= 32 else { return kIOReturnBadArgument }
        var input = KeyData()
        var output = KeyData()
        input.key = Self.fourCC(val.key)
        input.data8 = 6
        input.keyInfo.dataSize = val.dataSize
        withUnsafeMutableBytes(of: &input.bytes) { dst in
            for i in 0..<min(32, Int(val.dataSize)) { dst[i] = val.bytes[i] }
        }
        let kr = call(&input, &output)
        if kr != kIOReturnSuccess { return kr }
        return output.result == 0 ? kIOReturnSuccess : kIOReturnNotPrivileged
    }

    private func writeWithRetry(_ val: Value, attempts: Int = 10, delayMicros: UInt32 = 50_000) -> Bool {
        for _ in 0..<attempts {
            if write(val) == kIOReturnSuccess { return true }
            usleep(delayMicros)
        }
        return false
    }

    func readNumber(_ key: String) -> Double? {
        var val = Value(key)
        guard read(&val) == kIOReturnSuccess else { return nil }
        switch val.dataType {
        case "ui8 ": return Double(val.bytes[0])
        case "ui16": return Double((UInt16(val.bytes[0]) << 8) | UInt16(val.bytes[1]))
        case "ui32":
            let v = (UInt32(val.bytes[0]) << 24) | (UInt32(val.bytes[1]) << 16)
                | (UInt32(val.bytes[2]) << 8) | UInt32(val.bytes[3])
            return Double(v)
        case "flt ":
            guard val.dataSize >= 4 else { return nil }
            let f: Float = val.bytes.withUnsafeBytes { $0.load(fromByteOffset: 0, as: Float.self) }
            return f.isFinite ? Double(f) : nil
        case "fpe2":
            return Double((Int(val.bytes[0]) << 6) + (Int(val.bytes[1]) >> 2))
        case "sp78":
            let raw = (Int16(val.bytes[0]) << 8) | Int16(val.bytes[1])
            return Double(raw) / 256.0
        default:
            return nil
        }
    }

    func readFans() -> [FanSnapshot] {
        guard let countVal = readNumber("FNum") else { return [] }
        let count = max(0, min(4, Int(countVal.rounded())))
        var result: [FanSnapshot] = []
        for i in 0..<count {
            let actual = Int((readNumber("F\(i)Ac") ?? 0).rounded())
            let minR = Int((readNumber("F\(i)Mn") ?? 1200).rounded())
            let maxR = max(minR + 100, Int((readNumber("F\(i)Mx") ?? 7200).rounded()))
            let target = Int((readNumber("F\(i)Tg") ?? Double(actual)).rounded())
            let mode = Int((readNumber("F\(i)Md") ?? 0).rounded())
            result.append(FanSnapshot(id: i, actualRPM: actual, minRPM: minR, maxRPM: maxR,
                                      targetRPM: target, manual: mode == 1))
        }
        return result
    }

    func readSMCTemperature() -> Double? {
        let keys = ["TC0P", "TC0D", "TC0E", "TC0F", "Tp09", "Tp0T", "Tp01", "Tp05"]
        var readings: [Double] = []
        for k in keys {
            if let v = readNumber(k), v > 10, v < 120 { readings.append(v) }
        }
        guard !readings.isEmpty else { return nil }
        return readings.reduce(0, +) / Double(readings.count)
    }

    func setAllFansAuto() -> Bool {
        var ftst = Value("Ftst")
        if read(&ftst) == kIOReturnSuccess, ftst.dataSize > 0, ftst.bytes[0] != 0 {
            ftst.bytes[0] = 0
            _ = writeWithRetry(ftst)
        }
        let count = max(0, min(4, Int((readNumber("FNum") ?? 0).rounded())))
        guard count > 0 else { return false }
        var ok = true
        for id in 0..<count {
            var modeVal = Value("F\(id)Md")
            if read(&modeVal) == kIOReturnSuccess {
                modeVal.bytes[0] = 0
                ok = writeWithRetry(modeVal) && ok
            }
            var targetVal = Value("F\(id)Tg")
            if read(&targetVal) == kIOReturnSuccess {
                for i in 0..<min(4, Int(targetVal.dataSize)) { targetVal.bytes[i] = 0 }
                _ = writeWithRetry(targetVal)
            }
        }
        return ok
    }

    func setAllFansManual(rpm: Int?) -> Bool {
        let count = max(0, min(4, Int((readNumber("FNum") ?? 0).rounded())))
        guard count > 0 else { return false }

        var ftst = Value("Ftst")
        if read(&ftst) == kIOReturnSuccess, ftst.dataSize > 0, ftst.bytes[0] != 1 {
            ftst.bytes[0] = 1
            _ = writeWithRetry(ftst, attempts: 20, delayMicros: 50_000)
        }

        var ok = true
        for id in 0..<count {
            let minR = Int((readNumber("F\(id)Mn") ?? 1200).rounded())
            let maxR = max(minR, Int((readNumber("F\(id)Mx") ?? 7200).rounded()))
            let clamped = rpm.map { max(minR, min(maxR, $0)) } ?? maxR
            var modeVal = Value("F\(id)Md")
            guard read(&modeVal) == kIOReturnSuccess else { ok = false; continue }
            modeVal.bytes[0] = 1
            guard writeWithRetry(modeVal) else { ok = false; continue }

            var targetVal = Value("F\(id)Tg")
            guard read(&targetVal) == kIOReturnSuccess else { ok = false; continue }
            if targetVal.dataType == "flt " {
                var f = Float(clamped)
                let bytes = withUnsafeBytes(of: &f, Array.init)
                for i in 0..<4 { targetVal.bytes[i] = bytes[i] }
            } else {
                let shifted = clamped << 2
                targetVal.bytes[0] = UInt8((shifted >> 8) & 0xff)
                targetVal.bytes[1] = UInt8(shifted & 0xff)
            }
            ok = writeWithRetry(targetVal) && ok
        }
        return ok
    }

    /// Invoked via `WindowBar --smc-fan <auto|max|set <rpm>|powermode <low|auto|high>>`.
    static func runCLI(_ args: [String]) -> Int32 {
        guard let cmd = args.first else { return 2 }
        if cmd == "powermode" {
            guard args.count >= 2 else { return 2 }
            func pmset(_ a: [String]) -> Int32 {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                p.arguments = a
                try? p.run()
                p.waitUntilExit()
                return p.terminationStatus
            }
            switch args[1].lowercased() {
            case "low": return pmset(["-a", "lowpowermode", "1"])
            case "auto":
                let rc = pmset(["-a", "lowpowermode", "0"])
                _ = pmset(["-a", "powermode", "0"])
                return rc
            case "high":
                _ = pmset(["-a", "lowpowermode", "0"])
                return pmset(["-a", "powermode", "2"])
            default: return 2
            }
        }
        guard let smc = SMCBridge() else { return 1 }
        switch cmd {
        case "auto":
            return smc.setAllFansAuto() ? 0 : 1
        case "max":
            return smc.setAllFansManual(rpm: nil) ? 0 : 1
        case "set":
            guard args.count >= 2, let rpm = Int(args[1]) else { return 2 }
            return smc.setAllFansManual(rpm: rpm) ? 0 : 1
        default:
            return 2
        }
    }
}

// MARK: - On-Demand System Monitor & Fan/Power Controller

@MainActor
final class SystemMonitor {
    nonisolated private static let historyCapacity = 14
    nonisolated private static let installedHelperPath = "/usr/local/bin/windowbar-fan-ctl"
    nonisolated private static let fallbackHelperPaths = [
        "/usr/local/bin/windowbar-fan-ctl",
        "/usr/local/bin/mackit-fan-ctl",
        "/usr/local/bin/pock-fan-ctl"
    ]

    private(set) var snapshot = SystemMetricsSnapshot()
    private(set) var fanBusy = false
    private(set) var fanError: String?
    private(set) var helperAuthorized = false
    private(set) var taskbarMetrics: [TaskbarMetricKind] = TaskbarMetricKind.defaultEnabled
    var onChange: (() -> Void)?

    private static let taskbarMetricsKey = "taskbarMonitorMetrics"
    private let queue = DispatchQueue(label: "local.windowbar.sysmon", qos: .utility)
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0
    private var activeClients = 0
    private var ambientSampling = false
    private var sleeping = false
    private var isSampling = false

    nonisolated(unsafe) private var pressureSource: DispatchSourceMemoryPressure?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    private final class SamplerState: @unchecked Sendable {
        var prevCPU: (user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)?
        var prevNet: (inBytes: UInt64, outBytes: UInt64, time: TimeInterval)?
        var lastDiskTime: TimeInterval = 0
        var cachedDisk: (freeGB: Double, totalGB: Double, usedPct: Double) = (0, 0, 0)
        var smc: SMCBridge?
        var smcChecked = false
        var cpuHistory: [Double] = []
        var memoryHistory: [Double] = []
        var tempHistory: [Double] = []
        var gpuHistory: [Double] = []
        var diskHistory: [Double] = []
        var netHistory: [Double] = []
        var fanHistory: [Double] = []
    }
    private let state = SamplerState()

    init() {
        helperAuthorized = Self.findAuthorizedHelper(forPowerMode: false) != nil
        snapshot.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        if let saved = UserDefaults.standard.stringArray(forKey: Self.taskbarMetricsKey) {
            taskbarMetrics = saved.compactMap(TaskbarMetricKind.init(rawValue:))
        }
        installObservers()
    }

    deinit {
        timer?.invalidate()
        pressureSource?.cancel()
        for token in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
    }

    private func installObservers() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let mask = src.data
                let level: MemoryPressureLevel = mask.contains(.critical) ? .critical : (mask.contains(.warning) ? .warning : .normal)
                if self.snapshot.memoryPressure != level {
                    self.snapshot.memoryPressure = level
                    self.onChange?()
                }
            }
        }
        src.resume()
        pressureSource = src

        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(true) }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(true) }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(false) }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSleeping(false) }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.snapshot.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                self.onChange?()
            }
        })
    }

    private func setSleeping(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        updateTimer()
    }

    func setAmbientSampling(_ enabled: Bool) {
        guard ambientSampling != enabled else { return }
        ambientSampling = enabled
        updateTimer()
    }

    func toggleTaskbarMetric(_ kind: TaskbarMetricKind) {
        if taskbarMetrics.contains(kind) {
            taskbarMetrics.removeAll { $0 == kind }
        } else {
            let wanted = Set(taskbarMetrics + [kind])
            taskbarMetrics = TaskbarMetricKind.allCases.filter { wanted.contains($0) }
        }
        UserDefaults.standard.set(taskbarMetrics.map(\.rawValue), forKey: Self.taskbarMetricsKey)
        updateTimer()
        onChange?()
    }

    func retainSampling() {
        activeClients += 1
        helperAuthorized = Self.findAuthorizedHelper(forPowerMode: false) != nil
        updateTimer()
    }

    func releaseSampling() {
        activeClients = max(0, activeClients - 1)
        updateTimer()
    }

    func stop() {
        activeClients = 0
        ambientSampling = false
        timer?.invalidate()
        timer = nil
        timerInterval = 0
    }

    private func updateTimer() {
        guard !sleeping else {
            timer?.invalidate()
            timer = nil
            timerInterval = 0
            return
        }
        let targetInterval: TimeInterval
        if activeClients > 0 {
            targetInterval = 1.5
        } else if ambientSampling && !taskbarMetrics.isEmpty {
            targetInterval = 2.5
        } else {
            timer?.invalidate()
            timer = nil
            timerInterval = 0
            return
        }
        if timer != nil && abs(timerInterval - targetInterval) < 0.05 { return }
        timer?.invalidate()
        timerInterval = targetInterval
        sample()
        let t = Timer.scheduledTimer(withTimeInterval: targetInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        t.tolerance = targetInterval * 0.2
        timer = t
    }

    var barGlyph: MonitorBarGlyph {
        guard !taskbarMetrics.isEmpty else { return MonitorBarGlyph() }
        let s = snapshot
        var cells: [MonitorBarGlyph.Cell] = []
        for kind in taskbarMetrics {
            switch kind {
            case .cpu:
                let pct = Int((s.cpuTotal * 100).rounded())
                let tone: MonitorBarGlyph.Cell.Tone = pct >= 88 ? .critical : (pct >= 70 ? .warn : .normal)
                cells.append(.init(top: "CPU", bottom: "\(pct)%", bottomTone: tone, minWidth: 29))
            case .memory:
                let pct = Int((s.memoryRatio * 100).rounded())
                let tone: MonitorBarGlyph.Cell.Tone = s.memoryPressure == .critical || pct >= 88 ? .critical
                    : (s.memoryPressure == .warning || pct >= 75 ? .warn : .normal)
                cells.append(.init(top: "MEM", bottom: "\(pct)%", bottomTone: tone, minWidth: 29))
            case .temp:
                if let t = s.cpuTempC {
                    let deg = Int(t.rounded())
                    let tone: MonitorBarGlyph.Cell.Tone = deg >= 85 ? .critical : (deg >= 72 ? .warn : .normal)
                    cells.append(.init(top: "TMP", bottom: "\(deg)°", bottomTone: tone, minWidth: 27))
                }
            case .fan:
                if !s.fans.isEmpty {
                    let rpm = s.maxFanRPM
                    let text = rpm >= 1000 ? String(format: "%.1fk", Double(rpm) / 1000.0) : "\(rpm)"
                    let tone: MonitorBarGlyph.Cell.Tone = s.fanIsManual ? .warn : .normal
                    cells.append(.init(top: s.fanIsManual ? "FAN*" : "FAN", bottom: text,
                                       topTone: s.fanIsManual ? .warn : .normal, bottomTone: tone, minWidth: 32))
                }
            case .gpu:
                if let g = s.gpuPercent {
                    let pct = Int(g.rounded())
                    let tone: MonitorBarGlyph.Cell.Tone = pct >= 88 ? .critical : (pct >= 70 ? .warn : .normal)
                    cells.append(.init(top: "GPU", bottom: "\(pct)%", bottomTone: tone, minWidth: 29))
                }
            case .disk:
                if s.diskTotalGB > 0 {
                    let pct = Int(s.diskUsedPercent.rounded())
                    let tone: MonitorBarGlyph.Cell.Tone = pct >= 92 ? .critical : (pct >= 80 ? .warn : .normal)
                    cells.append(.init(top: "DSK", bottom: "\(pct)%", bottomTone: tone, minWidth: 29))
                }
            case .network:
                let up = "↑\(SystemMetricsSnapshot.formatCompactRate(s.uploadBytesPerSec))"
                let down = "↓\(SystemMetricsSnapshot.formatCompactRate(s.downloadBytesPerSec))"
                let upTone: MonitorBarGlyph.Cell.Tone = s.uploadBytesPerSec >= 1_048_576 ? .accent : .normal
                let downTone: MonitorBarGlyph.Cell.Tone = s.downloadBytesPerSec >= 1_048_576 ? .accent : .normal
                cells.append(.init(top: up, bottom: down, topTone: upTone, bottomTone: downTone, isDualMetric: true, minWidth: 40))
            }
        }
        return MonitorBarGlyph(cells: cells, manualFan: s.fanIsManual)
    }

    var barTooltip: String {
        let s = snapshot
        var parts = [
            "CPU \(Int((s.cpuTotal * 100).rounded()))%",
            String(format: "内存 %.1f/%.0f GB", s.memoryUsedGB, s.memoryTotalGB)
        ]
        if let t = s.cpuTempC { parts.append("温度 \(Int(t.rounded()))°C") }
        if !s.fans.isEmpty {
            parts.append("风扇 \(s.maxFanRPM) RPM\(s.fanIsManual ? "（手动）" : "")")
        }
        parts.append("↓\(SystemMetricsSnapshot.formatCompactRate(s.downloadBytesPerSec))/s ↑\(SystemMetricsSnapshot.formatCompactRate(s.uploadBytesPerSec))/s")
        return parts.joined(separator: " · ")
    }

    func sample() {
        guard !isSampling else { return }
        isSampling = true
        let state = self.state
        let pressure = snapshot.memoryPressure
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        queue.async { [weak self] in
            let next = Self.collect(state: state, pressure: pressure, lowPower: lowPower)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isSampling = false
                    if self.snapshot != next {
                        self.snapshot = next
                        self.onChange?()
                    }
                }
            }
        }
    }

    // MARK: - Fan & Power Mode Controls

    func applyFanPreset(_ preset: FanControlPreset) {
        switch preset {
        case .auto: runHelperCommand(["auto"], isPowerMode: false)
        case .max: runHelperCommand(["max"], isPowerMode: false)
        case .quiet, .balanced, .cooling:
            if let rpm = preset.targetRPM { runHelperCommand(["set", "\(rpm)"], isPowerMode: false) }
        }
    }

    func setFanAutoAll() {
        applyFanPreset(.auto)
    }

    func setFanManual(rpm: Int) {
        runHelperCommand(["set", "\(rpm)"], isPowerMode: false)
    }

    func setPowerMode(_ mode: PowerModePreset) {
        runHelperCommand(["powermode", mode.rawValue], isPowerMode: true)
    }

    func authorizeHelper() {
        guard !fanBusy else { return }
        guard let bundled = Self.bundledHelperPath() else {
            fanError = "未找到内置控制助手（请使用 ./build.sh 打包运行）"
            onChange?()
            return
        }
        fanBusy = true
        fanError = nil
        onChange?()
        queue.async { [weak self] in
            let result = Self.installHelperAndRun(bundled: bundled, args: nil)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.fanBusy = false
                    self.helperAuthorized = Self.findAuthorizedHelper(forPowerMode: false) != nil
                    self.fanError = result.error
                    self.onChange?()
                }
            }
        }
    }

    private func runHelperCommand(_ cliArgs: [String], isPowerMode: Bool) {
        guard !fanBusy else { return }
        fanBusy = true
        fanError = nil
        onChange?()
        let exePath = Bundle.main.executablePath ?? CommandLine.arguments.first ?? ""
        let bundled = Self.bundledHelperPath()
        queue.async { [weak self] in
            var outcome: (ok: Bool, error: String?) = (false, nil)
            if let helper = Self.findAuthorizedHelper(forPowerMode: isPowerMode) {
                let res = Self.exec(helper, args: cliArgs)
                if res.status == 0 {
                    outcome = (true, nil)
                } else if isPowerMode, res.stderr.contains("usage:"), let bundled {
                    // Older installed helper lacks powermode; upgrade helper once.
                    outcome = Self.installHelperAndRun(bundled: bundled, args: cliArgs)
                } else {
                    outcome = (false, Self.friendlyError(res.stderr))
                }
            } else if let bundled {
                outcome = Self.installHelperAndRun(bundled: bundled, args: cliArgs)
            } else {
                // Loose `swift run` fallback: invoke bundled executable with --smc-fan via osascript.
                outcome = Self.runViaOsascript(exePath: exePath, args: ["--smc-fan"] + cliArgs)
            }

            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.fanBusy = false
                    self.helperAuthorized = Self.findAuthorizedHelper(forPowerMode: false) != nil
                    self.fanError = outcome.ok ? nil : outcome.error
                    self.snapshot.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                    self.onChange?()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                        MainActor.assumeIsolated { self?.sample() }
                    }
                }
            }
        }
    }

    nonisolated private static func bundledHelperPath() -> String? {
        if let p = Bundle.main.path(forResource: "windowbar-fan-ctl", ofType: nil),
           FileManager.default.isExecutableFile(atPath: p) {
            return p
        }
        return nil
    }

    nonisolated private static func isAuthorizedSetuidRoot(_ path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        return st.st_uid == 0 && (st.st_mode & S_ISUID) != 0 && (st.st_mode & S_IXOTH) != 0
    }

    nonisolated private static func findAuthorizedHelper(forPowerMode: Bool) -> String? {
        let candidates = forPowerMode
            ? [installedHelperPath, "/usr/local/bin/mackit-fan-ctl"]
            : fallbackHelperPaths
        return candidates.first { isAuthorizedSetuidRoot($0) }
    }

    nonisolated private static func exec(_ path: String, args: [String]) -> (status: Int32, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let err = Pipe()
        proc.standardError = err
        proc.standardOutput = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            let text = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (proc.terminationStatus, text)
        } catch {
            return (1, error.localizedDescription)
        }
    }

    nonisolated private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated private static func installHelperAndRun(bundled: String, args: [String]?) -> (ok: Bool, error: String?) {
        let dst = installedHelperPath
        var cmd = "mkdir -p /usr/local/bin && cp -f \(shellQuote(bundled)) \(shellQuote(dst)) && chown root:wheel \(shellQuote(dst)) && chmod 4755 \(shellQuote(dst))"
        if let args, !args.isEmpty {
            cmd += " && \(shellQuote(dst)) " + args.map(shellQuote).joined(separator: " ")
        }
        return runRawAdminShell(cmd)
    }

    nonisolated private static func runViaOsascript(exePath: String, args: [String]) -> (ok: Bool, error: String?) {
        let cmd = ([exePath] + args).map(shellQuote).joined(separator: " ")
        return runRawAdminShell(cmd)
    }

    nonisolated private static func runRawAdminShell(_ shellCmd: String) -> (ok: Bool, error: String?) {
        let escaped = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        let res = exec("/usr/bin/osascript", args: ["-e", script])
        if res.status == 0 { return (true, nil) }
        if res.stderr.contains("-128") || res.stderr.localizedCaseInsensitiveContains("cancel") {
            return (false, "已取消授权")
        }
        return (false, friendlyError(res.stderr))
    }

    nonisolated private static func friendlyError(_ stderr: String) -> String {
        if stderr.contains("no fans") { return "当前设备未检测到物理风扇" }
        return "操作未生效（当前机型或系统未允许写入）"
    }

    // MARK: - Low-Level Samplers

    nonisolated private static func append(_ arr: inout [Double], _ value: Double) {
        arr.append(max(0, min(1, value)))
        if arr.count > historyCapacity { arr.removeFirst(arr.count - historyCapacity) }
    }

    nonisolated private static func collect(state: SamplerState, pressure: MemoryPressureLevel, lowPower: Bool) -> SystemMetricsSnapshot {
        var snap = SystemMetricsSnapshot()
        snap.memoryPressure = pressure
        snap.isLowPowerMode = lowPower

        let cpu = readCPU(state: state)
        snap.cpuTotal = cpu.total
        snap.cpuUser = cpu.user
        snap.cpuSystem = cpu.sys
        append(&state.cpuHistory, cpu.total)
        snap.cpuHistory = state.cpuHistory

        let mem = readMemory()
        snap.memoryUsedGB = mem.usedGB
        snap.memoryTotalGB = mem.totalGB
        snap.memoryRatio = mem.ratio
        append(&state.memoryHistory, mem.ratio)
        snap.memoryHistory = state.memoryHistory

        let now = ProcessInfo.processInfo.systemUptime
        if now - state.lastDiskTime >= 15 || state.cachedDisk.totalGB == 0 {
            state.cachedDisk = readDisk()
            state.lastDiskTime = now
        }
        snap.diskFreeGB = state.cachedDisk.freeGB
        snap.diskTotalGB = state.cachedDisk.totalGB
        snap.diskUsedPercent = state.cachedDisk.usedPct
        append(&state.diskHistory, state.cachedDisk.usedPct / 100.0)
        snap.diskHistory = state.diskHistory

        if let gpu = readGPU() {
            snap.gpuPercent = gpu
            append(&state.gpuHistory, gpu / 100.0)
            snap.gpuHistory = state.gpuHistory
        }

        let net = readNetwork(state: state)
        snap.uploadBytesPerSec = net.up
        snap.downloadBytesPerSec = net.down
        snap.localIP = net.ip
        let combined = net.up + net.down
        let netNorm = combined <= 1024 ? 0 : min(1, log10(combined / 1024.0) / 4.3)
        append(&state.netHistory, netNorm)
        snap.netHistory = state.netHistory

        if !state.smcChecked {
            state.smc = SMCBridge()
            state.smcChecked = true
        }
        let temp = IOHIDThermalReader.readTemperature() ?? state.smc?.readSMCTemperature()
        if let temp {
            snap.cpuTempC = temp
            append(&state.tempHistory, (temp - 25.0) / 70.0)
            snap.tempHistory = state.tempHistory
        }
        if let smc = state.smc {
            let fans = smc.readFans()
            snap.fans = fans
            if let maxRPM = fans.map(\.maxRPM).max(), maxRPM > 0 {
                let actual = fans.map(\.actualRPM).max() ?? 0
                append(&state.fanHistory, Double(actual) / Double(maxRPM))
                snap.fanHistory = state.fanHistory
            }
        }

        readBatteryTelemetry(into: &snap)
        return snap
    }

    nonisolated private static func readCPU(state: SamplerState) -> (total: Double, user: Double, sys: Double) {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount)
        guard kr == KERN_SUCCESS, let info else { return (0, 0, 0) }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        var u: UInt64 = 0, s: UInt64 = 0, i: UInt64 = 0, n: UInt64 = 0
        for core in 0..<Int(count) {
            let base = core * Int(CPU_STATE_MAX)
            u &+= UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_USER)])) & 0xffffffff
            s &+= UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_SYSTEM)])) & 0xffffffff
            i &+= UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_IDLE)])) & 0xffffffff
            n &+= UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_NICE)])) & 0xffffffff
        }
        defer { state.prevCPU = (u, s, i, n) }
        guard let prev = state.prevCPU else { return (0, 0, 0) }
        let du = u &- prev.user
        let ds = s &- prev.sys
        let di = i &- prev.idle
        let dn = n &- prev.nice
        let totalTicks = du &+ ds &+ di &+ dn
        guard totalTicks > 0 else { return (0, 0, 0) }
        let userPct = Double(du &+ dn) / Double(totalTicks)
        let sysPct = Double(ds) / Double(totalTicks)
        return (min(1, userPct + sysPct), min(1, userPct), min(1, sysPct))
    }

    nonisolated private static func readMemory() -> (usedGB: Double, totalGB: Double, ratio: Double) {
        let totalBytes = Double(ProcessInfo.processInfo.physicalMemory)
        let totalGB = totalBytes / 1_073_741_824.0
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, totalGB, 0) }
        var pageSize: vm_size_t = 16384
        host_page_size(mach_host_self(), &pageSize)
        // Matches Activity Monitor: (internal - purgeable) + wired + compressed.
        let activeOrInternal: UInt64 = stats.internal_page_count > stats.purgeable_count
            ? UInt64(stats.internal_page_count - stats.purgeable_count)
            : UInt64(stats.active_count)
        let usedPages = activeOrInternal + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        let usedBytes = Double(usedPages) * Double(pageSize)
        let usedGB = min(totalGB, usedBytes / 1_073_741_824.0)
        return (usedGB, totalGB, totalGB > 0 ? min(1, usedGB / totalGB) : 0)
    }

    nonisolated private static func readGPU() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var best: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = props?.takeRetainedValue() as? [String: Any],
                  let perf = dict["PerformanceStatistics"] as? [String: Any] else { continue }
            let raw = (perf["Device Utilization %"] as? NSNumber)?.doubleValue
                ?? (perf["GPU Activity(%)"] as? NSNumber)?.doubleValue
            if let raw, raw.isFinite {
                let clamped = max(0, min(100, raw))
                best = max(best ?? 0, clamped)
            }
        }
        return best
    }

    nonisolated private static func readDisk() -> (freeGB: Double, totalGB: Double, usedPct: Double) {
        let root = URL(fileURLWithPath: "/")
        guard let values = try? root.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]) else { return (0, 0, 0) }
        let total = Double(values.volumeTotalCapacity ?? 0) / 1_000_000_000.0
        let freeBytes = values.volumeAvailableCapacityForImportantUsage.map(Double.init)
            ?? values.volumeAvailableCapacity.map(Double.init) ?? 0
        let free = freeBytes / 1_000_000_000.0
        let usedPct = total > 0 ? max(0, min(100, (total - free) / total * 100.0)) : 0
        return (free, total, usedPct)
    }

    nonisolated private static func readNetwork(state: SamplerState) -> (up: Double, down: Double, ip: String) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (0, 0, "") }
        defer { freeifaddrs(ifaddr) }

        var inBytes: UInt64 = 0
        var outBytes: UInt64 = 0
        var ip = ""
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0 && (flags & IFF_LOOPBACK) == 0
            if isUp, let namePtr = current.pointee.ifa_name {
                let name = String(cString: namePtr)
                if name.hasPrefix("en") || name.hasPrefix("pdp_ip") {
                    if let addr = current.pointee.ifa_addr {
                        let family = Int32(addr.pointee.sa_family)
                        if family == AF_LINK, let data = current.pointee.ifa_data {
                            let ifData = data.assumingMemoryBound(to: if_data.self).pointee
                            inBytes &+= UInt64(ifData.ifi_ibytes)
                            outBytes &+= UInt64(ifData.ifi_obytes)
                        } else if family == AF_INET, ip.isEmpty, name.hasPrefix("en") {
                            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                                           nil, 0, NI_NUMERICHOST) == 0 {
                                ip = String(cString: host)
                            }
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        let now = ProcessInfo.processInfo.systemUptime
        defer { state.prevNet = (inBytes, outBytes, now) }
        guard let prev = state.prevNet, now - prev.time > 0.1 else { return (0, 0, ip) }
        let dt = now - prev.time
        let down = inBytes >= prev.inBytes ? Double(inBytes - prev.inBytes) / dt : 0
        let up = outBytes >= prev.outBytes ? Double(outBytes - prev.outBytes) / dt : 0
        return (up, down, ip)
    }

    nonisolated private static func readBatteryTelemetry(into snap: inout SystemMetricsSnapshot) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return }
        guard (dict["BatteryInstalled"] as? Bool) != false else { return }
        snap.hasBattery = true
        let cur = (dict["CurrentCapacity"] as? Int) ?? 0
        let maxCap = max(1, (dict["MaxCapacity"] as? Int) ?? 100)
        snap.batteryPercent = min(100, max(0, Int((Double(cur) / Double(maxCap) * 100.0).rounded())))
        snap.batteryIsCharging = (dict["IsCharging"] as? Bool) == true
        snap.batteryExternalConnected = (dict["ExternalConnected"] as? Bool) == true
        snap.batteryFullyCharged = (dict["FullyCharged"] as? Bool) == true
        snap.batteryCycleCount = dict["CycleCount"] as? Int
        let design = dict["DesignCapacity"] as? Int
        let rawMax = (dict["AppleRawMaxCapacity"] as? Int) ?? (dict["NominalChargeCapacity"] as? Int)
        if let design, design > 0, let rawMax, rawMax > 0 {
            snap.batteryHealthPercent = min(100, Int((Double(rawMax) / Double(design) * 100.0).rounded()))
        }
        if let adapter = dict["AdapterDetails"] as? [String: Any], let w = adapter["Watts"] as? Int {
            snap.adapterMaxWatts = w
        }
        let voltageMV = (dict["Voltage"] as? NSNumber)?.doubleValue ?? 0
        let amperageMA = ((dict["InstantAmperage"] as? NSNumber) ?? (dict["Amperage"] as? NSNumber))?.int64Value ?? 0
        let battWatts = voltageMV * Double(amperageMA) / 1_000_000.0
        snap.batteryPowerWatts = battWatts
        var sysInWatts: Double = 0
        if let telemetry = dict["PowerTelemetryData"] as? [String: Any],
           let sysInMW = (telemetry["SystemPowerIn"] as? NSNumber)?.doubleValue {
            sysInWatts = sysInMW / 1000.0
        }
        snap.systemPowerInWatts = sysInWatts
        if snap.batteryExternalConnected && sysInWatts > 0.1 {
            snap.systemLoadWatts = max(0, sysInWatts - max(0, battWatts))
        } else {
            snap.systemLoadWatts = abs(battWatts)
        }
    }
}
