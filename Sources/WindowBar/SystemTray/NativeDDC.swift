import Cocoa
import CoreGraphics
import Foundation
import IOKit

/// Pure-Swift native Apple Silicon DDC/CI engine using dynamic IOKit `IOAVService` symbols.
/// Zero external CLI dependency (`m1ddc` is no longer required on Apple Silicon).
final class NativeDDC {
    static let shared = NativeDDC()

    enum VCPCode: UInt8 {
        case brightness = 0x10
        case inputSource = 0x60
        case volume = 0x62
        case audioMute = 0x8D
    }

    enum InputSource: UInt16, CaseIterable, Identifiable {
        case dp1 = 0x0F
        case dp2 = 0x10
        case hdmi1 = 0x11
        case hdmi2 = 0x12
        case usbc = 0x1B
        case usbcAlt = 0x19
        case dvi = 0x03
        case vga = 0x01

        var id: UInt16 { rawValue }
        var label: String {
            switch self {
            case .dp1: return "DP 1"
            case .dp2: return "DP 2"
            case .hdmi1: return "HDMI 1"
            case .hdmi2: return "HDMI 2"
            case .usbc: return "USB-C"
            case .usbcAlt: return "USB-C (Alt)"
            case .dvi: return "DVI"
            case .vga: return "VGA"
            }
        }

        static func label(for raw: UInt16) -> String {
            let low = raw & 0xFF
            if let known = InputSource(rawValue: low) {
                return known.label
            }
            return String(format: "源 0x%02X", low)
        }
    }

    struct VCPValue {
        let current: UInt16
        let max: UInt16
        var percent: Double {
            guard max > 0 else { return 0 }
            return Double(current) / Double(max) * 100.0
        }
    }

    // Dynamic IOAVService function pointers
    private typealias CreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias ReadI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias WriteI2CFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private let createWithService: CreateWithServiceFn?
    private let readI2C: ReadI2CFn?
    private let writeI2C: WriteI2CFn?

    /// Serial queue so I2C reads/writes never interleave on the display bus.
    private let queue = DispatchQueue(label: "com.local.mackit.native-ddc", qos: .userInitiated)
    private var serviceCache: [CGDirectDisplayID: CFTypeRef] = [:]
    private var maxValueCache: [CGDirectDisplayID: [UInt8: UInt16]] = [:]
    private var generation: [UInt64: UInt64] = [:]

    var isAvailable: Bool {
        #if arch(arm64)
        return createWithService != nil && readI2C != nil && writeI2C != nil
        #else
        return false
        #endif
    }

    private init() {
        #if arch(arm64)
        let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) ?? dlopen(nil, RTLD_NOW)
        if let h = handle,
           let sCreate = dlsym(h, "IOAVServiceCreateWithService"),
           let sRead = dlsym(h, "IOAVServiceReadI2C"),
           let sWrite = dlsym(h, "IOAVServiceWriteI2C") {
            self.createWithService = unsafeBitCast(sCreate, to: CreateWithServiceFn.self)
            self.readI2C = unsafeBitCast(sRead, to: ReadI2CFn.self)
            self.writeI2C = unsafeBitCast(sWrite, to: WriteI2CFn.self)
        } else {
            self.createWithService = nil
            self.readI2C = nil
            self.writeI2C = nil
        }
        #else
        self.createWithService = nil
        self.readI2C = nil
        self.writeI2C = nil
        #endif
    }

    func invalidateCache() {
        queue.async { [weak self] in
            self?.serviceCache.removeAll()
            self?.maxValueCache.removeAll()
        }
    }

    func readVCP(displayID: CGDirectDisplayID, code: VCPCode, completion: @escaping (VCPValue?) -> Void) {
        guard isAvailable else {
            completion(nil)
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            let val = self.readVCPSync(displayID: displayID, code: code.rawValue)
            if let val, val.max > 0 {
                var map = self.maxValueCache[displayID] ?? [:]
                map[code.rawValue] = val.max
                self.maxValueCache[displayID] = map
            }
            completion(val)
        }
    }

    func writeVCP(displayID: CGDirectDisplayID, code: VCPCode, percent: Double, completion: ((Bool) -> Void)? = nil) {
        guard isAvailable else {
            completion?(false)
            return
        }
        let clampedPct = max(0, min(100, percent))
        let genKey = (UInt64(displayID) << 8) | UInt64(code.rawValue)
        queue.async { [weak self] in
            guard let self else { return }
            let nextGen = (self.generation[genKey] ?? 0) &+ 1
            self.generation[genKey] = nextGen

            let maxVal: UInt16
            if let cached = self.maxValueCache[displayID]?[code.rawValue], cached > 0 {
                maxVal = cached
            } else if let probed = self.readVCPSync(displayID: displayID, code: code.rawValue), probed.max > 0 {
                var map = self.maxValueCache[displayID] ?? [:]
                map[code.rawValue] = probed.max
                self.maxValueCache[displayID] = map
                maxVal = probed.max
            } else {
                maxVal = 100
            }

            // Discard if a newer write arrived while probing
            guard self.generation[genKey] == nextGen else {
                completion?(false)
                return
            }

            let target = UInt16((clampedPct / 100.0 * Double(maxVal)).rounded())
            let ok = self.writeVCPSync(displayID: displayID, code: code.rawValue, value: target)
            completion?(ok)
        }
    }

    func writeVCPRaw(displayID: CGDirectDisplayID, code: VCPCode, value: UInt16, completion: ((Bool) -> Void)? = nil) {
        guard isAvailable else {
            completion?(false)
            return
        }
        let genKey = (UInt64(displayID) << 8) | UInt64(code.rawValue)
        queue.async { [weak self] in
            guard let self else { return }
            let nextGen = (self.generation[genKey] ?? 0) &+ 1
            self.generation[genKey] = nextGen
            let ok = self.writeVCPSync(displayID: displayID, code: code.rawValue, value: value)
            completion?(ok)
        }
    }

    // MARK: - Synchronous I2C Protocol (called on `queue`)

    private func readVCPSync(displayID: CGDirectDisplayID, code: UInt8) -> VCPValue? {
        guard let avService = resolveAVService(for: displayID),
              let writeI2C, let readI2C else { return nil }

        // DDC/CI Get VCP Feature packet: [0x82, 0x01, code, checksum]
        var packet: [UInt8] = [0x82, 0x01, code, 0x00]
        packet[3] = 0x6E ^ 0x51 ^ packet[0] ^ packet[1] ^ packet[2]

        for _ in 0..<2 {
            var sendBuf = packet
            let wr = writeI2C(avService, 0x37, 0x51, &sendBuf, UInt32(sendBuf.count))
            guard wr == kIOReturnSuccess else {
                usleep(20_000)
                continue
            }
            usleep(40_000)

            var reply = [UInt8](repeating: 0, count: 12)
            let rr = readI2C(avService, 0x37, 0x00, &reply, UInt32(reply.count))
            guard rr == kIOReturnSuccess else {
                usleep(20_000)
                continue
            }

            // Validate DDC VCP Feature Reply: reply[2] == 0x02, reply[3] == 0x00 (no error), reply[4] == code
            if reply[2] == 0x02 && reply[3] == 0x00 && reply[4] == code {
                let maxVal = (UInt16(reply[6]) << 8) | UInt16(reply[7])
                let curVal = (UInt16(reply[8]) << 8) | UInt16(reply[9])
                if maxVal > 0 && curVal <= maxVal {
                    return VCPValue(current: curVal, max: maxVal)
                }
            }
            usleep(20_000)
        }
        return nil
    }

    private func writeVCPSync(displayID: CGDirectDisplayID, code: UInt8, value: UInt16) -> Bool {
        guard let avService = resolveAVService(for: displayID),
              let writeI2C else { return false }

        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        // DDC/CI Set VCP Feature packet: [0x84, 0x03, code, hi, lo, checksum]
        var packet: [UInt8] = [0x84, 0x03, code, hi, lo, 0x00]
        packet[5] = 0x6E ^ 0x51 ^ packet[0] ^ packet[1] ^ packet[2] ^ packet[3] ^ packet[4]

        var succeeded = false
        for attempt in 0..<2 {
            var sendBuf = packet
            let wr = writeI2C(avService, 0x37, 0x51, &sendBuf, UInt32(sendBuf.count))
            if wr == kIOReturnSuccess {
                succeeded = true
            }
            if attempt == 0 {
                usleep(10_000)
            }
        }
        return succeeded
    }

    // MARK: - IORegistry External Display -> IOAVService Resolution

    private struct AVServiceCandidate {
        let avService: CFTypeRef
        let vendorID: UInt32
        let productID: UInt32
        let serialNumber: UInt32
    }

    private func resolveAVService(for displayID: CGDirectDisplayID) -> CFTypeRef? {
        if let cached = serviceCache[displayID] {
            return cached
        }
        guard CGDisplayIsBuiltin(displayID) == 0 else { return nil }

        let candidates = discoverExternalAVServices()
        guard !candidates.isEmpty else { return nil }

        let targetVendor = CGDisplayVendorNumber(displayID)
        let targetModel = CGDisplayModelNumber(displayID)
        let targetSerial = CGDisplaySerialNumber(displayID)

        // 1. Exact vendor + product + non-zero serial match
        if targetSerial != 0 {
            let exact = candidates.filter {
                $0.vendorID == targetVendor && $0.productID == targetModel && $0.serialNumber == targetSerial
            }
            if exact.count == 1 {
                serviceCache[displayID] = exact[0].avService
                return exact[0].avService
            }
        }

        // 2. Unique vendor + product match (covers monitors that report serial 0, e.g. Redmi/LG)
        let modelMatches = candidates.filter {
            $0.vendorID == targetVendor && $0.productID == targetModel
        }
        if modelMatches.count == 1 {
            serviceCache[displayID] = modelMatches[0].avService
            return modelMatches[0].avService
        }

        // 3. Unambiguous single external display fallback
        let externalDisplays = NSScreen.screens.compactMap { screen -> CGDirectDisplayID? in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = CGDirectDisplayID(num.uint32Value)
            return CGDisplayIsBuiltin(id) == 0 ? id : nil
        }
        if externalDisplays.count == 1 && candidates.count == 1 && externalDisplays[0] == displayID {
            serviceCache[displayID] = candidates[0].avService
            return candidates[0].avService
        }

        return nil
    }

    private func discoverExternalAVServices() -> [AVServiceCandidate] {
        guard let createWithService else { return [] }
        var results: [AVServiceCandidate] = []
        var seenEntryIDs: Set<UInt64> = []

        // Enumerate both Apple Silicon framebuffer node classes (M1-M3 AppleCLCD2 & M2Pro-M5 IOMobileFramebufferShim)
        let classNames = ["IOMobileFramebufferShim", "AppleCLCD2"]
        for className in classNames {
            var iter: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iter) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iter) }

            while true {
                let entry = IOIteratorNext(iter)
                if entry == 0 { break }
                defer { IOObjectRelease(entry) }

                var entryID: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(entry, &entryID)
                guard seenEntryIDs.insert(entryID).inserted else { continue }

                // Skip built-in displays
                if let loc = stringProperty("Location", entry: entry), loc == "Embedded" { continue }
                if let attrs = dictProperty("DisplayAttributes", entry: entry),
                   let prod = attrs["ProductAttributes"] as? [String: Any] {
                    let vendor = uint32Value(prod["LegacyManufacturerID"]) ?? 0
                    let product = uint32Value(prod["ProductID"]) ?? 0
                    let serial = uint32Value(prod["SerialNumber"]) ?? 0

                    // Find DCPAVServiceProxy descendant or sibling under parent
                    if let avProxy = findAVServiceProxy(near: entry) {
                        defer { IOObjectRelease(avProxy) }
                        if let loc = stringProperty("Location", entry: avProxy), loc == "Embedded" { continue }
                        if let unmanaged = createWithService(kCFAllocatorDefault, avProxy) {
                            let av = unmanaged.takeRetainedValue()
                            results.append(AVServiceCandidate(
                                avService: av,
                                vendorID: vendor,
                                productID: product,
                                serialNumber: serial
                            ))
                        }
                    }
                }
            }
        }

        // Fallback: direct scan of DCPAVServiceProxy with Location == "External"
        if results.isEmpty {
            var iter: io_iterator_t = 0
            if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iter) == KERN_SUCCESS {
                defer { IOObjectRelease(iter) }
                while true {
                    let entry = IOIteratorNext(iter)
                    if entry == 0 { break }
                    defer { IOObjectRelease(entry) }
                    guard stringProperty("Location", entry: entry) == "External" else { continue }
                    if let unmanaged = createWithService(kCFAllocatorDefault, entry) {
                        let av = unmanaged.takeRetainedValue()
                        results.append(AVServiceCandidate(avService: av, vendorID: 0, productID: 0, serialNumber: 0))
                    }
                }
            }
        }

        return results
    }

    private func findAVServiceProxy(near fbEntry: io_registry_entry_t) -> io_service_t? {
        // Walk down children of framebuffer first
        if let found = findDescendant(of: fbEntry, className: "DCPAVServiceProxy", maxDepth: 4) {
            return found
        }
        // Walk up to parent (e.g. AppleCLCD2 -> dispext -> DCPAVServiceProxy)
        var parent: io_registry_entry_t = 0
        if IORegistryEntryGetParentEntry(fbEntry, kIOServicePlane, &parent) == KERN_SUCCESS, parent != 0 {
            defer { IOObjectRelease(parent) }
            if let found = findDescendant(of: parent, className: "DCPAVServiceProxy", maxDepth: 4) {
                return found
            }
        }
        return nil
    }

    private func findDescendant(of root: io_registry_entry_t, className: String, maxDepth: Int) -> io_service_t? {
        guard maxDepth > 0 else { return nil }
        var iter: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(root, kIOServicePlane, &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }

        while true {
            let child = IOIteratorNext(iter)
            if child == 0 { break }
            if IOObjectConformsTo(child, className) != 0 {
                return child // caller releases
            }
            if let nested = findDescendant(of: child, className: className, maxDepth: maxDepth - 1) {
                IOObjectRelease(child)
                return nested
            }
            IOObjectRelease(child)
        }
        return nil
    }

    private func stringProperty(_ key: String, entry: io_registry_entry_t) -> String? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
    }

    private func dictProperty(_ key: String, entry: io_registry_entry_t) -> [String: Any]? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
    }

    private func uint32Value(_ raw: Any?) -> UInt32? {
        if let n = raw as? NSNumber { return n.uint32Value }
        return nil
    }
}
