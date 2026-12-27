import Cocoa
import Darwin
import Foundation
import IOKit

// MARK: - System Monitor Configuration

enum MenuBarMetricKind: String, CaseIterable, Codable, Identifiable {
    case cpu
    case memory
    case temperature
    case fan
    case battery
    case gpu
    case disk
    case network

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "内存"
        case .temperature: return "温度"
        case .fan: return "风扇"
        case .battery: return "电池"
        case .gpu: return "GPU"
        case .disk: return "磁盘"
        case .network: return "网速"
        }
    }
}

struct SystemMonitorConfig: Codable, Equatable {
    var showCPU: Bool = true
    var showMemory: Bool = true
    var showTemperature: Bool = true
    var showFan: Bool = true
    var showBattery: Bool = true
    var showDisk: Bool = false
    var showGPU: Bool = false
    var showNetwork: Bool = false
    var stackedMenuBar: Bool = true
    var graphicalBar: Bool = true
    var refreshInterval: Double = 2.0
    var metricOrder: [MenuBarMetricKind] = MenuBarMetricKind.allCases

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        showCPU = try c.decodeIfPresent(Bool.self, forKey: .showCPU) ?? true
        showMemory = try c.decodeIfPresent(Bool.self, forKey: .showMemory) ?? true
        showTemperature = try c.decodeIfPresent(Bool.self, forKey: .showTemperature) ?? true
        showFan = try c.decodeIfPresent(Bool.self, forKey: .showFan) ?? true
        showBattery = try c.decodeIfPresent(Bool.self, forKey: .showBattery) ?? true
        showDisk = try c.decodeIfPresent(Bool.self, forKey: .showDisk) ?? false
        showGPU = try c.decodeIfPresent(Bool.self, forKey: .showGPU) ?? false
        showNetwork = try c.decodeIfPresent(Bool.self, forKey: .showNetwork) ?? false
        stackedMenuBar = try c.decodeIfPresent(Bool.self, forKey: .stackedMenuBar) ?? true
        graphicalBar = try c.decodeIfPresent(Bool.self, forKey: .graphicalBar) ?? true
        refreshInterval = try c.decodeIfPresent(Double.self, forKey: .refreshInterval) ?? 2.0
        let decodedOrder = try c.decodeIfPresent([MenuBarMetricKind].self, forKey: .metricOrder) ?? []
        var normalized: [MenuBarMetricKind] = []
        for item in decodedOrder where !normalized.contains(item) {
            normalized.append(item)
        }
        for item in MenuBarMetricKind.allCases where !normalized.contains(item) {
            normalized.append(item)
        }
        metricOrder = normalized
    }

    func isEnabled(_ kind: MenuBarMetricKind) -> Bool {
        switch kind {
        case .cpu: return showCPU
        case .memory: return showMemory
        case .temperature: return showTemperature
        case .fan: return showFan
        case .battery: return showBattery
        case .gpu: return showGPU
        case .disk: return showDisk
        case .network: return showNetwork
        }
    }

    mutating func setEnabled(_ enabled: Bool, for kind: MenuBarMetricKind) {
        switch kind {
        case .cpu: showCPU = enabled
        case .memory: showMemory = enabled
        case .temperature: showTemperature = enabled
        case .fan: showFan = enabled
        case .battery: showBattery = enabled
        case .gpu: showGPU = enabled
        case .disk: showDisk = enabled
        case .network: showNetwork = enabled
        }
    }

    mutating func moveMetric(_ kind: MenuBarMetricKind, by delta: Int) {
        guard let idx = metricOrder.firstIndex(of: kind) else { return }
        let target = idx + delta
        guard target >= 0 && target < metricOrder.count else { return }
        metricOrder.swapAt(idx, target)
    }

    mutating func resetMetricOrder() {
        metricOrder = MenuBarMetricKind.allCases
    }
}

// MARK: - Fan Presets

enum FanControlPreset: String, CaseIterable, Identifiable {
    case auto
    case quiet
    case balanced
    case cooling
    case max

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto:     return "自动 (系统温控)"
        case .quiet:    return "静音 (2000)"
        case .balanced: return "均衡 (3500)"
        case .cooling:  return "强冷 (5200)"
        case .max:      return "全速"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto:     return "自动"
        case .quiet:    return "静音"
        case .balanced: return "均衡"
        case .cooling:  return "强冷"
        case .max:      return "全速"
        }
    }

    var targetRPM: Int? {
        switch self {
        case .auto:     return nil
        case .quiet:    return 2000
        case .balanced: return 3500
        case .cooling:  return 5200
        case .max:      return -1
        }
    }

    static func matching(isManual: Bool, targetRPM: Int, maxRPM: Double) -> FanControlPreset {
        guard isManual else { return .auto }
        if targetRPM <= 2300 { return .quiet }
        if targetRPM <= 4200 { return .balanced }
        if Double(targetRPM) < maxRPM - 400 { return .cooling }
        return .max
    }
}

// MARK: - Native System Metrics Collector

final class SystemMetricsCollector {

    struct Snapshot {
        var cpuPercent: Int = 0
        var cpuHistory: [Double] = []

        var memoryPercent: Int = 0
        var memoryUsedGB: Double = 0
        var memoryTotalGB: Double = 0
        var memoryHistory: [Double] = []

        var temperatureCelsius: Double? = nil
        var tempHistory: [Double] = []

        var fanRPM: Int? = nil
        var fanTargetRPM: Int = 0
        var fanMinRPM: Double = 1200
        var fanMaxRPM: Double = 7200
        var fanIsManual: Bool = false
        var fanHistory: [Double] = []

        var diskFreeGB: Double = 0
        var diskTotalGB: Double = 0
        var diskUsedPercent: Int = 0
        var diskHistory: [Double] = []

        var gpuPercent: Int? = nil
        var gpuHistory: [Double] = []

        var netUpBytesPerSec: Double = 0
        var netDownBytesPerSec: Double = 0
        var netHistory: [Double] = []

        var batteryPercent: Int? = nil
        var batteryIsCharging: Bool = false
        var batteryExternalConnected: Bool = false
        var batteryFullyCharged: Bool = false
        var batteryPowerWatts: Double = 0       // +charging, -discharging (from battery Voltage * Amperage)
        var systemPowerInWatts: Double = 0      // live wall/adapter input power (from PowerTelemetryData.SystemPowerIn)
        var systemLoadWatts: Double = 0         // estimated system load (input - battery charge, or |discharge|)
        var adapterMaxWatts: Int = 0            // e.g. 65W PD charger
        var batteryCycleCount: Int = 0
        var batteryHealthPercent: Int = 0
        var batteryHistory: [Double] = []
    }

    static let historyCapacity = 14

    private var prevCPUTicks: [UInt32] = []
    private let totalMemoryBytes: UInt64
    private let pageSizeBytes: UInt64

    private var smcConnection: io_connect_t = 0
    private var cachedFanCount: Int?
    private var cachedFanMinRPM: Double?
    private var cachedFanMaxRPM: Double?

    private var hidClient: AnyObject?
    private let hidAPI = IOHIDThermalAPI()

    private var lastDiskCheckTime: CFAbsoluteTime = 0
    private var cachedDisk: (freeGB: Double, totalGB: Double, usedPercent: Int) = (0, 0, 0)

    private var prevNetSample: (time: CFAbsoluteTime, ibytes: UInt64, obytes: UInt64)?

    private(set) var latest = Snapshot()

    init() {
        var memSize: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &memSize, &size, nil, 0)
        self.totalMemoryBytes = memSize

        var vmPageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &vmPageSize)
        self.pageSizeBytes = UInt64(vmPageSize > 0 ? vmPageSize : 16384)

        openSMC()
        setupHIDThermalClient()

        _ = readCPUUsage()
        _ = readNetworkRates()
    }

    deinit {
        if smcConnection != 0 {
            IOServiceClose(smcConnection)
            smcConnection = 0
        }
    }

    @discardableResult
    func sample(allMetrics: Bool, config: SystemMonitorConfig) -> Snapshot {
        var snap = latest

        if allMetrics || config.showCPU {
            let cpu = readCPUUsage()
            snap.cpuPercent = Int((cpu * 100).rounded())
            snap.cpuHistory = appendHistory(snap.cpuHistory, value: cpu)
        }

        if allMetrics || config.showMemory {
            let mem = readMemoryUsage()
            snap.memoryUsedGB = mem.usedGB
            snap.memoryTotalGB = mem.totalGB
            snap.memoryPercent = Int((mem.ratio * 100).rounded())
            snap.memoryHistory = appendHistory(snap.memoryHistory, value: mem.ratio)
        }

        if allMetrics || config.showTemperature {
            if let temp = readTemperatureCelsius() {
                snap.temperatureCelsius = temp
                let normalized = min(1.0, max(0.0, (temp - 25.0) / 70.0))
                snap.tempHistory = appendHistory(snap.tempHistory, value: normalized)
            }
        }

        if allMetrics || config.showFan {
            if let fan = readFanSpeed() {
                snap.fanRPM = fan.rpm
                snap.fanTargetRPM = fan.targetRPM
                snap.fanMinRPM = fan.minRPM
                snap.fanMaxRPM = fan.maxRPM
                snap.fanIsManual = fan.isManual
                let ratio = fan.maxRPM > 0 ? min(1.0, max(0.0, Double(fan.rpm) / fan.maxRPM)) : 0
                snap.fanHistory = appendHistory(snap.fanHistory, value: ratio)
            }
        }

        if allMetrics || config.showDisk {
            let disk = readDiskUsage()
            snap.diskFreeGB = disk.freeGB
            snap.diskTotalGB = disk.totalGB
            snap.diskUsedPercent = disk.usedPercent
            let ratio = min(1.0, max(0.0, Double(disk.usedPercent) / 100.0))
            snap.diskHistory = appendHistory(snap.diskHistory, value: ratio)
        }

        if allMetrics || config.showGPU {
            if let gpu = readGPUUsage() {
                snap.gpuPercent = gpu
                snap.gpuHistory = appendHistory(snap.gpuHistory, value: Double(gpu) / 100.0)
            }
        }

        if allMetrics || config.showNetwork {
            let net = readNetworkRates()
            snap.netUpBytesPerSec = net.up
            snap.netDownBytesPerSec = net.down
            let combined = net.up + net.down
            let norm = combined <= 1024 ? 0.0 : min(1.0, log10(combined / 1024.0) / 4.3)
            snap.netHistory = appendHistory(snap.netHistory, value: max(0, norm))
        }

        if allMetrics || config.showBattery {
            if let bat = readBatteryInfo() {
                snap.batteryPercent = bat.percent
                snap.batteryIsCharging = bat.isCharging
                snap.batteryExternalConnected = bat.externalConnected
                snap.batteryFullyCharged = bat.fullyCharged
                snap.batteryPowerWatts = bat.batteryPowerWatts
                snap.systemPowerInWatts = bat.systemPowerInWatts
                snap.systemLoadWatts = bat.systemLoadWatts
                snap.adapterMaxWatts = bat.adapterMaxWatts
                snap.batteryCycleCount = bat.cycleCount
                snap.batteryHealthPercent = bat.healthPercent
                let watts = bat.externalConnected
                    ? max(abs(bat.batteryPowerWatts), bat.systemPowerInWatts)
                    : abs(bat.batteryPowerWatts)
                let maxScale = max(45.0, Double(bat.adapterMaxWatts))
                let norm = min(1.0, max(0.05, watts / maxScale))
                snap.batteryHistory = appendHistory(snap.batteryHistory, value: norm)
            }
        }

        latest = snap
        return snap
    }

    private func appendHistory(_ history: [Double], value: Double) -> [Double] {
        let clamped = min(1.0, max(0.0, value))
        if history.count >= Self.historyCapacity {
            var next = Array(history.dropFirst(history.count - Self.historyCapacity + 1))
            next.append(clamped)
            return next
        }
        return history + [clamped]
    }

    // MARK: - 1. CPU

    private func readCPUUsage() -> Double {
        var numCPUsU: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUsU,
            &cpuInfo,
            &numCPUInfo
        )
        guard kr == KERN_SUCCESS, let info = cpuInfo else { return 0 }
        defer {
            let byteCount = vm_size_t(Int(numCPUInfo) * MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteCount)
        }

        let count = Int(numCPUInfo)
        var currentTicks = [UInt32](repeating: 0, count: count)
        for i in 0..<count {
            currentTicks[i] = UInt32(bitPattern: info[i])
        }

        guard prevCPUTicks.count == count else {
            prevCPUTicks = currentTicks
            return 0
        }

        var busyDelta: UInt64 = 0
        var totalDelta: UInt64 = 0
        let cores = Int(numCPUsU)
        let stride = Int(CPU_STATE_MAX)

        for core in 0..<cores {
            let base = core * stride
            let user = UInt64(currentTicks[base + Int(CPU_STATE_USER)] &- prevCPUTicks[base + Int(CPU_STATE_USER)])
            let system = UInt64(currentTicks[base + Int(CPU_STATE_SYSTEM)] &- prevCPUTicks[base + Int(CPU_STATE_SYSTEM)])
            let nice = UInt64(currentTicks[base + Int(CPU_STATE_NICE)] &- prevCPUTicks[base + Int(CPU_STATE_NICE)])
            let idle = UInt64(currentTicks[base + Int(CPU_STATE_IDLE)] &- prevCPUTicks[base + Int(CPU_STATE_IDLE)])

            busyDelta += user + system + nice
            totalDelta += user + system + nice + idle
        }

        prevCPUTicks = currentTicks
        guard totalDelta > 0 else { return 0 }
        return min(1.0, max(0.0, Double(busyDelta) / Double(totalDelta)))
    }

    // MARK: - 2. Memory

    private func readMemoryUsage() -> (usedGB: Double, totalGB: Double, ratio: Double) {
        guard totalMemoryBytes > 0 else { return (0, 0, 0) }
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let kr = withUnsafeMutablePointer(to: &stats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0, 0) }

        let activeOrInternal: UInt64
        if stats.internal_page_count > stats.purgeable_count {
            activeOrInternal = UInt64(stats.internal_page_count - stats.purgeable_count)
        } else {
            activeOrInternal = UInt64(stats.active_count)
        }
        let usedPages = activeOrInternal + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        let usedBytes = min(totalMemoryBytes, usedPages * pageSizeBytes)

        let totalGB = Double(totalMemoryBytes) / 1_073_741_824.0
        let usedGB = Double(usedBytes) / 1_073_741_824.0
        let ratio = Double(usedBytes) / Double(totalMemoryBytes)
        return (usedGB, totalGB, min(1.0, max(0.0, ratio)))
    }

    // MARK: - 3. Temperature

    private func setupHIDThermalClient() {
        guard let create = hidAPI.create,
              let setMatching = hidAPI.setMatching else { return }
        if let client = create(kCFAllocatorDefault)?.takeRetainedValue() {
            let match: NSDictionary = [
                "PrimaryUsagePage": 0xff00,
                "PrimaryUsage": 5
            ]
            setMatching(Unmanaged.passUnretained(client).toOpaque(), match as CFDictionary)
            self.hidClient = client
        }
    }

    private func readTemperatureCelsius() -> Double? {
        if let appleSiliconTemp = readAppleSiliconTemperature() {
            return appleSiliconTemp
        }
        for key in ["TC0P", "TC0D", "TC0E", "TC0F"] {
            if let value = readSMCFloatOrSP78(key), value > 10, value < 120 {
                return value
            }
        }
        return nil
    }

    private func readAppleSiliconTemperature() -> Double? {
        guard let client = hidClient,
              let copyServices = hidAPI.copyServices,
              let copyProp = hidAPI.copyProperty,
              let copyEvent = hidAPI.copyEvent,
              let getFloat = hidAPI.getFloatValue else { return nil }

        let clientPtr = Unmanaged.passUnretained(client).toOpaque()
        guard let cfArray = copyServices(clientPtr)?.takeRetainedValue() as? [AnyObject] else {
            return nil
        }

        var cpuClusterTemps: [Double] = []
        var fallbackDieTemps: [Double] = []

        for service in cfArray {
            let svcPtr = Unmanaged.passUnretained(service).toOpaque()
            let name = (copyProp(svcPtr, "Product" as CFString)?.takeRetainedValue() as? String) ?? ""
            guard let event = copyEvent(svcPtr, 15, 0, 0)?.takeRetainedValue() else { continue }
            let celsius = getFloat(Unmanaged.passUnretained(event).toOpaque(), 15 << 16)
            guard celsius > 15.0, celsius < 120.0 else { continue }

            if name.hasPrefix("pACC MTR Temp Sensor") || name.hasPrefix("eACC MTR Temp Sensor") {
                cpuClusterTemps.append(celsius)
            } else if name.hasPrefix("PMU tdie") || name.hasPrefix("SOC MTR Temp Sensor") {
                fallbackDieTemps.append(celsius)
            }
        }

        let chosen = !cpuClusterTemps.isEmpty ? cpuClusterTemps : fallbackDieTemps
        guard !chosen.isEmpty else { return nil }
        return chosen.reduce(0, +) / Double(chosen.count)
    }

    // MARK: - 4. Fan Speed

    private func openSMC() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        var conn: io_connect_t = 0
        if IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS {
            smcConnection = conn
        }
    }

    private func readFanSpeed() -> (rpm: Int, targetRPM: Int, minRPM: Double, maxRPM: Double, isManual: Bool)? {
        guard smcConnection != 0 else { return nil }

        if cachedFanCount == nil {
            if let fnum = readSMC(key: "FNum"), !fnum.bytes.isEmpty {
                cachedFanCount = Int(fnum.bytes[0])
            } else {
                cachedFanCount = 0
            }
        }
        guard let count = cachedFanCount, count > 0 else { return nil }

        if cachedFanMinRPM == nil {
            cachedFanMinRPM = readSMCFloatOrFPE2("F0Mn") ?? 1200.0
        }
        if cachedFanMaxRPM == nil {
            cachedFanMaxRPM = readSMCFloatOrFPE2("F0Mx") ?? 7200.0
        }

        var maxCurrent: Double = 0
        for idx in 0..<min(count, 4) {
            if let rpm = readSMCFloatOrFPE2("F\(idx)Ac") {
                maxCurrent = max(maxCurrent, rpm)
            }
        }
        let target = Int((readSMCFloatOrFPE2("F0Tg") ?? 0).rounded())
        let modeByte = readSMC(key: "F0Md")?.bytes.first ?? 0
        let isManual = (modeByte == 1)
        return (
            Int(maxCurrent.rounded()),
            target,
            cachedFanMinRPM ?? 1200.0,
            cachedFanMaxRPM ?? 7200.0,
            isManual
        )
    }

    // MARK: - 5. Disk

    private func readDiskUsage() -> (freeGB: Double, totalGB: Double, usedPercent: Int) {
        let now = CFAbsoluteTimeGetCurrent()
        if cachedDisk.totalGB > 0, now - lastDiskCheckTime < 15.0 {
            return cachedDisk
        }
        lastDiskCheckTime = now

        let rootURL = URL(fileURLWithPath: "/")
        if let values = try? rootURL.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeTotalCapacityKey
        ]), let total = values.volumeTotalCapacity, total > 0 {
            let availInt64 = values.volumeAvailableCapacityForImportantUsage
                ?? Int64(values.volumeAvailableCapacity ?? 0)
            let freeBytes = max(0, min(Int64(total), availInt64))
            let usedBytes = max(0, Int64(total) - freeBytes)

            let freeGB = Double(freeBytes) / 1_000_000_000.0
            let totalGB = Double(total) / 1_000_000_000.0
            let usedPercent = Int((Double(usedBytes) / Double(total) * 100.0).rounded())
            cachedDisk = (freeGB, totalGB, usedPercent)
        }
        return cachedDisk
    }

    // MARK: - 6. GPU

    private func readGPUUsage() -> Int? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOAccelerator"),
            &iterator
        ) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var maxUtil: Int?
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = props?.takeRetainedValue() as? [String: Any],
                  let stats = dict["PerformanceStatistics"] as? [String: Any] else {
                continue
            }
            if let util = (stats["Device Utilization %"] as? Int) ?? (stats["GPU Activity(%)"] as? Int) {
                maxUtil = max(maxUtil ?? 0, min(100, max(0, util)))
            }
        }
        return maxUtil
    }

    // MARK: - 7. Network

    private func readNetworkRates() -> (up: Double, down: Double) {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return (0, 0) }
        defer { freeifaddrs(first) }

        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let iface = current.pointee
            cursor = iface.ifa_next

            let flags = Int32(iface.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = iface.ifa_addr,
                  Int32(addr.pointee.sa_family) == AF_LINK,
                  let namePtr = iface.ifa_name,
                  let dataPtr = iface.ifa_data else { continue }

            let name = String(cString: namePtr)
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }

            let netData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
            totalIn &+= UInt64(netData.ifi_ibytes)
            totalOut &+= UInt64(netData.ifi_obytes)
        }

        let now = CFAbsoluteTimeGetCurrent()
        defer { prevNetSample = (now, totalIn, totalOut) }

        guard let prev = prevNetSample else { return (0, 0) }
        let dt = now - prev.time
        guard dt > 0.1, totalIn >= prev.ibytes, totalOut >= prev.obytes else { return (0, 0) }

        return (
            up: Double(totalOut - prev.obytes) / dt,
            down: Double(totalIn - prev.ibytes) / dt
        )
    }

    // MARK: - 8. Battery & Charging Power (IOKit AppleSmartBattery)

    private struct BatteryInfo {
        let percent: Int
        let isCharging: Bool
        let externalConnected: Bool
        let fullyCharged: Bool
        let batteryPowerWatts: Double
        let systemPowerInWatts: Double
        let systemLoadWatts: Double
        let adapterMaxWatts: Int
        let cycleCount: Int
        let healthPercent: Int
    }

    private func readBatteryInfo() -> BatteryInfo? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        let currentCap = (dict["CurrentCapacity"] as? Int) ?? 0
        let maxCap = (dict["MaxCapacity"] as? Int) ?? 100
        let percent = maxCap > 0 ? min(100, max(0, Int((Double(currentCap) / Double(maxCap) * 100.0).rounded()))) : currentCap

        let isCharging = (dict["IsCharging"] as? Bool) ?? false
        let externalConnected = (dict["ExternalConnected"] as? Bool) ?? false
        let fullyCharged = (dict["FullyCharged"] as? Bool) ?? false

        // Voltage in mV, InstantAmperage / Amperage in signed mA (may arrive as UInt64 bit pattern on 64-bit)
        let voltageMV = Double((dict["Voltage"] as? Int) ?? 0)
        let rawAmpNum = (dict["InstantAmperage"] as? NSNumber) ?? (dict["Amperage"] as? NSNumber)
        let ampMA = Double(rawAmpNum?.int64Value ?? 0)
        let batteryWatts = (voltageMV * ampMA) / 1_000_000.0

        var sysPowerInWatts = 0.0
        if let telemetry = dict["PowerTelemetryData"] as? [String: Any],
           let powerInMW = (telemetry["SystemPowerIn"] as? NSNumber)?.doubleValue, powerInMW > 0 {
            sysPowerInWatts = powerInMW / 1000.0
        }

        let systemLoadWatts: Double
        if externalConnected && sysPowerInWatts > 0.1 {
            systemLoadWatts = max(0, sysPowerInWatts - max(0, batteryWatts))
        } else {
            systemLoadWatts = abs(batteryWatts)
        }

        var adapterWatts = 0
        if let adapter = dict["AdapterDetails"] as? [String: Any],
           let w = (adapter["Watts"] as? NSNumber)?.intValue {
            adapterWatts = w
        }

        let cycleCount = (dict["CycleCount"] as? Int) ?? 0
        let designCap = (dict["DesignCapacity"] as? Int) ?? 0
        let rawMaxCap = (dict["AppleRawMaxCapacity"] as? Int) ?? (dict["NominalChargeCapacity"] as? Int) ?? 0
        let healthPercent: Int
        if designCap > 0 && rawMaxCap > 0 {
            healthPercent = min(100, max(0, Int((Double(rawMaxCap) / Double(designCap) * 100.0).rounded())))
        } else {
            healthPercent = 0
        }

        return BatteryInfo(
            percent: percent,
            isCharging: isCharging,
            externalConnected: externalConnected,
            fullyCharged: fullyCharged,
            batteryPowerWatts: batteryWatts,
            systemPowerInWatts: sysPowerInWatts,
            systemLoadWatts: systemLoadWatts,
            adapterMaxWatts: adapterWatts,
            cycleCount: cycleCount,
            healthPercent: healthPercent
        )
    }

    // MARK: - SMC Helpers

    private typealias SMCBytes32 = (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    )

    private struct SMCVersion {
        var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct SMCPLimitData {
        var version: UInt16 = 0, length: UInt16 = 0
        var cpuPLimit: UInt32 = 0, gpuPLimit: UInt32 = 0, memPLimit: UInt32 = 0
    }

    private struct SMCKeyInfoData {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    private struct SMCParamStruct {
        var key: UInt32 = 0
        var vers = SMCVersion()
        var pLimitData = SMCPLimitData()
        var keyInfo = SMCKeyInfoData()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: SMCBytes32 = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    private func readSMC(key: String) -> (type: String, bytes: [UInt8])? {
        guard smcConnection != 0, key.utf8.count == 4 else { return nil }
        let fourCC = key.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }

        var input = SMCParamStruct()
        var output = SMCParamStruct()
        input.key = fourCC
        input.data8 = 9 // kSMCGetKeyInfo

        var outSize = MemoryLayout<SMCParamStruct>.stride
        guard IOConnectCallStructMethod(
            smcConnection, 2, &input, MemoryLayout<SMCParamStruct>.stride, &output, &outSize
        ) == KERN_SUCCESS, output.result == 0 else { return nil }

        let dtype = output.keyInfo.dataType
        let dsize = Int(min(32, output.keyInfo.dataSize))
        let typeStr = String(
            bytes: [
                UInt8((dtype >> 24) & 0xff),
                UInt8((dtype >> 16) & 0xff),
                UInt8((dtype >> 8) & 0xff),
                UInt8(dtype & 0xff)
            ],
            encoding: .ascii
        ) ?? ""

        input.keyInfo.dataSize = output.keyInfo.dataSize
        input.data8 = 5 // kSMCReadKey
        outSize = MemoryLayout<SMCParamStruct>.stride
        guard IOConnectCallStructMethod(
            smcConnection, 2, &input, MemoryLayout<SMCParamStruct>.stride, &output, &outSize
        ) == KERN_SUCCESS, output.result == 0 else { return nil }

        let raw = withUnsafeBytes(of: &output.bytes) { Array($0.prefix(dsize)) }
        return (typeStr, raw)
    }

    private func readSMCFloatOrFPE2(_ key: String) -> Double? {
        guard let res = readSMC(key: key) else { return nil }
        if res.type == "flt ", res.bytes.count == 4 {
            let val = res.bytes.withUnsafeBytes { $0.load(as: Float.self) }
            return Double(val)
        }
        if res.type == "fpe2", res.bytes.count == 2 {
            let raw = (UInt16(res.bytes[0]) << 8) | UInt16(res.bytes[1])
            return Double(raw) / 4.0
        }
        return nil
    }

    private func readSMCFloatOrSP78(_ key: String) -> Double? {
        guard let res = readSMC(key: key) else { return nil }
        if res.type == "flt ", res.bytes.count == 4 {
            return Double(res.bytes.withUnsafeBytes { $0.load(as: Float.self) })
        }
        if res.type == "sp78", res.bytes.count == 2 {
            let signed = Int16(bitPattern: (UInt16(res.bytes[0]) << 8) | UInt16(res.bytes[1]))
            return Double(signed) / 256.0
        }
        return nil
    }
}

private struct IOHIDThermalAPI {
    typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    typealias SetMatchingFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Void
    typealias CopyServicesFn = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
    typealias CopyPropertyFn = @convention(c) (UnsafeMutableRawPointer, CFString) -> Unmanaged<AnyObject>?
    typealias CopyEventFn = @convention(c) (UnsafeMutableRawPointer, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    typealias GetFloatFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Double

    let create: CreateFn?
    let setMatching: SetMatchingFn?
    let copyServices: CopyServicesFn?
    let copyProperty: CopyPropertyFn?
    let copyEvent: CopyEventFn?
    let getFloatValue: GetFloatFn?

    init() {
        let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)
        create = handle.flatMap { dlsym($0, "IOHIDEventSystemClientCreate") }
            .map { unsafeBitCast($0, to: CreateFn.self) }
        setMatching = handle.flatMap { dlsym($0, "IOHIDEventSystemClientSetMatching") }
            .map { unsafeBitCast($0, to: SetMatchingFn.self) }
        copyServices = handle.flatMap { dlsym($0, "IOHIDEventSystemClientCopyServices") }
            .map { unsafeBitCast($0, to: CopyServicesFn.self) }
        copyProperty = handle.flatMap { dlsym($0, "IOHIDServiceClientCopyProperty") }
            .map { unsafeBitCast($0, to: CopyPropertyFn.self) }
        copyEvent = handle.flatMap { dlsym($0, "IOHIDServiceClientCopyEvent") }
            .map { unsafeBitCast($0, to: CopyEventFn.self) }
        getFloatValue = handle.flatMap { dlsym($0, "IOHIDEventGetFloatValue") }
            .map { unsafeBitCast($0, to: GetFloatFn.self) }
    }
}

// MARK: - Fan Controller (reuses existing setuid pock-fan-ctl or installs mackit-fan-ctl)

final class FanController: ObservableObject {
    static let shared = FanController()

    static let installedHelperPath = "/usr/local/bin/mackit-fan-ctl"
    static let legacyPockHelperPath = "/usr/local/bin/pock-fan-ctl"

    private let queue = DispatchQueue(label: "com.local.mackit.fan-ctl", qos: .userInitiated)
    private let lock = NSLock()
    private var _inFlight = false

    @Published private(set) var isBusy: Bool = false
    @Published private(set) var lastError: String? = nil
    @Published private(set) var isAuthorized: Bool = false

    private init() {
        isAuthorized = activeAuthorizedHelperPath != nil
    }

    var bundledHelperPath: String? {
        Bundle.main.path(forResource: "mackit-fan-ctl", ofType: nil)
            ?? "/Applications/MacKit.app/Contents/Resources/mackit-fan-ctl"
    }

    private func isSetuidRootExecutable(_ path: String) -> Bool {
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        return (st.st_uid == 0) && ((st.st_mode & S_ISUID) != 0) && ((st.st_mode & S_IXOTH) != 0)
    }

    /// Prefers `/usr/local/bin/mackit-fan-ctl`, and seamlessly falls back to an already-authorized `/usr/local/bin/pock-fan-ctl`.
    var activeAuthorizedHelperPath: String? {
        if isSetuidRootExecutable(Self.installedHelperPath) { return Self.installedHelperPath }
        if isSetuidRootExecutable(Self.legacyPockHelperPath) { return Self.legacyPockHelperPath }
        return nil
    }

    func refreshAuthStatus() {
        let auth = activeAuthorizedHelperPath != nil
        if Thread.isMainThread {
            isAuthorized = auth
        } else {
            DispatchQueue.main.async { self.isAuthorized = auth }
        }
    }

    func applyPreset(_ preset: FanControlPreset, completion: ((Bool, String?) -> Void)? = nil) {
        switch preset {
        case .auto:
            runHelper(arguments: ["auto"], completion: completion)
        case .max:
            runHelper(arguments: ["max"], completion: completion)
        default:
            if let rpm = preset.targetRPM, rpm > 0 {
                runHelper(arguments: ["set", "\(rpm)"], completion: completion)
            }
        }
    }

    func setManualRPM(_ rpm: Int, completion: ((Bool, String?) -> Void)? = nil) {
        runHelper(arguments: ["set", "\(rpm)"], completion: completion)
    }

    enum PowerMode: String, CaseIterable, Identifiable {
        case low
        case auto
        case high

        var id: String { rawValue }
        var label: String {
            switch self {
            case .low: return "低电量"
            case .auto: return "自动"
            case .high: return "高功率"
            }
        }
    }

    func setPowerMode(_ mode: PowerMode, completion: ((Bool, String?) -> Void)? = nil) {
        let args = ["powermode", mode.rawValue]
        // Only MacKit's own helper supports `powermode`; upgrade/install if missing or legacy.
        if isSetuidRootExecutable(Self.installedHelperPath) {
            guard acquireFlightLock() else { return }
            setBusy(true)
            queue.async { [weak self] in
                guard let self else { return }
                let (ok, err) = self.executeDirect(executable: Self.installedHelperPath, arguments: args)
                self.releaseFlightLock()
                // If an older mackit-fan-ctl binary rejected `powermode` with exit 64, reinstall & run once
                if !ok, let err, err.contains("usage:") {
                    guard let src = self.bundledHelperPath, FileManager.default.fileExists(atPath: src) else {
                        self.finish(ok: false, error: err, completion: completion)
                        return
                    }
                    let installPart = self.installHelperShellCommand(source: src)
                    let execPart = ([Self.installedHelperPath] + args).map(self.shellEscape).joined(separator: " ")
                    self.runWithAdminPrivileges(shellCommand: "\(installPart) && \(execPart)", completion: completion)
                    return
                }
                self.finish(ok: ok, error: err, completion: completion)
            }
            return
        }

        guard let src = bundledHelperPath, FileManager.default.fileExists(atPath: src) else {
            completion?(false, "未找到内置控制程序 mackit-fan-ctl")
            return
        }
        let installPart = installHelperShellCommand(source: src)
        let execPart = ([Self.installedHelperPath] + args).map(shellEscape).joined(separator: " ")
        runWithAdminPrivileges(shellCommand: "\(installPart) && \(execPart)", completion: completion)
    }

    func installPasswordlessHelper(completion: ((Bool, String?) -> Void)? = nil) {
        guard let src = bundledHelperPath, FileManager.default.fileExists(atPath: src) else {
            completion?(false, "未找到内置风扇控制程序 mackit-fan-ctl")
            return
        }
        runWithAdminPrivileges(shellCommand: installHelperShellCommand(source: src), completion: completion)
    }

    private func acquireFlightLock() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !_inFlight else { return false }
        _inFlight = true
        return true
    }

    private func releaseFlightLock() {
        lock.lock()
        _inFlight = false
        lock.unlock()
    }

    private func runHelper(arguments: [String], completion: ((Bool, String?) -> Void)? = nil) {
        if let helper = activeAuthorizedHelperPath {
            guard acquireFlightLock() else { return }
            setBusy(true)
            queue.async { [weak self] in
                guard let self else { return }
                let (ok, err) = self.executeDirect(executable: helper, arguments: arguments)
                self.releaseFlightLock()
                self.finish(ok: ok, error: err, completion: completion)
            }
            return
        }

        guard let src = bundledHelperPath, FileManager.default.fileExists(atPath: src) else {
            completion?(false, "未找到内置风扇控制程序 mackit-fan-ctl")
            return
        }
        let installPart = installHelperShellCommand(source: src)
        let execPart = ([Self.installedHelperPath] + arguments).map(shellEscape).joined(separator: " ")
        runWithAdminPrivileges(shellCommand: "\(installPart) && \(execPart)", completion: completion)
    }

    private func installHelperShellCommand(source src: String) -> String {
        let dst = Self.installedHelperPath
        return "mkdir -p /usr/local/bin && cp -f \(shellEscape(src)) \(shellEscape(dst)) && chown root:wheel \(shellEscape(dst)) && chmod 4755 \(shellEscape(dst))"
    }

    private func runWithAdminPrivileges(shellCommand: String, completion: ((Bool, String?) -> Void)? = nil) {
        guard acquireFlightLock() else { return }
        setBusy(true)

        queue.async { [weak self] in
            guard let self else { return }
            let escapedForAppleScript = shellCommand
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let script = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"
            let (ok, err) = self.executeDirect(executable: "/usr/bin/osascript", arguments: ["-e", script])
            self.releaseFlightLock()

            let displayErr: String?
            if ok {
                displayErr = nil
            } else if let err, err.contains("-128") || err.localizedCaseInsensitiveContains("canceled") {
                displayErr = "已取消授权"
            } else {
                displayErr = err
            }
            self.finish(ok: ok, error: displayErr, completion: completion)
        }
    }

    private func executeDirect(executable: String, arguments: [String]) -> (Bool, String?) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments

        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = Pipe()

        do {
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0 {
                return (true, nil)
            }
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            let msg = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (false, msg?.isEmpty == false ? msg : "执行失败 (exit \(proc.terminationStatus))")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private func setBusy(_ busy: Bool) {
        DispatchQueue.main.async {
            self.isBusy = busy
        }
    }

    private func finish(ok: Bool, error: String?, completion: ((Bool, String?) -> Void)?) {
        DispatchQueue.main.async {
            self.isBusy = false
            self.lastError = ok ? nil : error
            self.isAuthorized = self.activeAuthorizedHelperPath != nil
            completion?(ok, error)
        }
    }

    private func shellEscape(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

// MARK: - Formatting Helpers

enum MetricFormatters {
    static func formatRPM(_ rpm: Int) -> String {
        if rpm <= 0 { return "0" }
        if rpm >= 1000 {
            return String(format: "%.1fk", Double(rpm) / 1000.0)
        }
        return "\(rpm)"
    }

    static func formatRate(_ bytesPerSec: Double) -> String {
        if bytesPerSec < 1024 {
            return "0K"
        } else if bytesPerSec < 1_048_576 {
            return String(format: "%.0fK", bytesPerSec / 1024.0)
        } else if bytesPerSec < 10_485_760 {
            return String(format: "%.1fM", bytesPerSec / 1_048_576.0)
        } else {
            return String(format: "%.0fM", bytesPerSec / 1_048_576.0)
        }
    }

    static func formatWatts(_ watts: Double, signed: Bool = false) -> String {
        let absW = abs(watts)
        let num = absW >= 10 ? String(format: "%.0fW", absW) : String(format: "%.1fW", absW)
        if !signed { return num }
        if watts > 0.2 { return "+\(num)" }
        if watts < -0.2 { return "-\(num)" }
        return "0W"
    }
}

// MARK: - Observable Store

enum MemoryPressureLevel: Equatable {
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

final class SystemMonitorStore: ObservableObject {
    static let shared = SystemMonitorStore()

    private let storageKey = "MacKit.SystemMonitorConfig.v1"
    private let collector = SystemMetricsCollector()
    private let sampleQueue = DispatchQueue(label: "com.local.mackit.monitor.sample", qos: .utility)
    private var timer: Timer?
    private var isDisplayAsleep = false
    private var isSampling = false
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    @Published var config: SystemMonitorConfig {
        didSet {
            saveConfig()
            restartTimer()
            sampleNow(allMetrics: isPopoverOpen)
            onMenuBarNeedsUpdate?()
        }
    }

    @Published private(set) var snapshot = SystemMetricsCollector.Snapshot()
    @Published private(set) var memoryPressure: MemoryPressureLevel = .normal
    @Published private(set) var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled

    var isPopoverOpen: Bool = false {
        didSet {
            if isPopoverOpen {
                isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                sampleNow(allMetrics: true)
            }
        }
    }

    var onMenuBarNeedsUpdate: (() -> Void)?

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(SystemMonitorConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = SystemMonitorConfig()
        }
        setupLifecycleAndEvents()
        sampleNow(allMetrics: true)
        restartTimer()
    }

    private func setupLifecycleAndEvents() {
        // 1. Pause polling while screen/system sleeps to save energy
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isDisplayAsleep = true
            self?.timer?.invalidate()
            self?.timer = nil
        }
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isDisplayAsleep = true
            self?.timer?.invalidate()
            self?.timer = nil
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isDisplayAsleep = false
            self?.sampleNow(allMetrics: self?.isPopoverOpen ?? false)
            self?.restartTimer()
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isDisplayAsleep = false
            self?.sampleNow(allMetrics: self?.isPopoverOpen ?? false)
            self?.restartTimer()
        }

        // 2. Event-driven Low Power Mode observer (zero polling)
        NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }

        // 3. Event-driven Memory Pressure monitor (zero polling)
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src else { return }
            let mask = src.data
            if mask.contains(.critical) {
                self.memoryPressure = .critical
            } else if mask.contains(.warning) {
                self.memoryPressure = .warning
            } else {
                self.memoryPressure = .normal
            }
        }
        src.resume()
        self.memoryPressureSource = src
    }

    private func saveConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    func restartTimer() {
        timer?.invalidate()
        timer = nil
        guard !isDisplayAsleep else { return }
        let interval = max(1.0, min(10.0, config.refreshInterval))
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, !self.isDisplayAsleep else { return }
            self.sampleNow(allMetrics: self.isPopoverOpen)
        }
    }

    func sampleNow(allMetrics: Bool = true) {
        guard !isSampling else { return }
        isSampling = true
        let cfg = config
        sampleQueue.async { [weak self] in
            guard let self else { return }
            let snap = self.collector.sample(allMetrics: allMetrics, config: cfg)
            DispatchQueue.main.async {
                self.isSampling = false
                self.snapshot = snap
                self.onMenuBarNeedsUpdate?()
            }
        }
    }
}
