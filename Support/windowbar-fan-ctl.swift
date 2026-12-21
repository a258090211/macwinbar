//
//  windowbar-fan-ctl.swift
//  Standalone minimal AppleSMC fan & power-mode CLI for Apple Silicon & Intel Macs.
//  Adapted from a258090211/mackit Helper/mackit-fan-ctl.swift.
//  Usage:
//    windowbar-fan-ctl status
//    windowbar-fan-ctl auto
//    windowbar-fan-ctl max
//    windowbar-fan-ctl set <rpm>
//    windowbar-fan-ctl powermode <low|auto|high>
//

import Foundation
import Darwin
import IOKit

if geteuid() == 0 && getuid() != 0 {
    _ = setuid(0)
}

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

private final class SMCClient {
    private var conn: io_connect_t = 0

    init?() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != 0 else { return nil }
        defer { IOObjectRelease(svc) }
        guard IOServiceOpen(svc, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
    }

    deinit {
        if conn != 0 { IOServiceClose(conn) }
    }

    private func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    func keyInfo(_ key: String) -> (type: String, size: UInt32)? {
        guard key.utf8.count == 4 else { return nil }
        var i = SMCParamStruct()
        var o = SMCParamStruct()
        i.key = fourCC(key)
        i.data8 = 9
        var sz = MemoryLayout<SMCParamStruct>.stride
        guard IOConnectCallStructMethod(conn, 2, &i, sz, &o, &sz) == KERN_SUCCESS, o.result == 0 else {
            return nil
        }
        let dt = o.keyInfo.dataType
        let ts = String(
            bytes: [UInt8((dt >> 24) & 0xff), UInt8((dt >> 16) & 0xff), UInt8((dt >> 8) & 0xff), UInt8(dt & 0xff)],
            encoding: .ascii
        ) ?? ""
        return (ts, o.keyInfo.dataSize)
    }

    func read(_ key: String) -> (type: String, bytes: [UInt8])? {
        guard let info = keyInfo(key) else { return nil }
        var i = SMCParamStruct()
        var o = SMCParamStruct()
        i.key = fourCC(key)
        i.keyInfo.dataSize = info.size
        i.data8 = 5
        var sz = MemoryLayout<SMCParamStruct>.stride
        guard IOConnectCallStructMethod(conn, 2, &i, sz, &o, &sz) == KERN_SUCCESS, o.result == 0 else {
            return nil
        }
        let raw = withUnsafeBytes(of: &o.bytes) { Array($0.prefix(Int(min(32, info.size)))) }
        return (info.type, raw)
    }

    @discardableResult
    func write(_ key: String, bytes: [UInt8]) -> kern_return_t {
        var i = SMCParamStruct()
        var o = SMCParamStruct()
        i.key = fourCC(key)
        i.data8 = 6
        i.keyInfo.dataSize = UInt32(bytes.count)
        withUnsafeMutableBytes(of: &i.bytes) { dst in
            for (idx, b) in bytes.enumerated() where idx < 32 {
                dst[idx] = b
            }
        }
        var sz = MemoryLayout<SMCParamStruct>.stride
        let kr = IOConnectCallStructMethod(conn, 2, &i, sz, &o, &sz)
        if kr != KERN_SUCCESS { return kr }
        return o.result == 0 ? KERN_SUCCESS : KERN_FAILURE
    }

    func readFloatOrFPE2(_ key: String) -> Double? {
        guard let res = read(key) else { return nil }
        if res.type == "flt ", res.bytes.count == 4 {
            return Double(res.bytes.withUnsafeBytes { $0.load(as: Float.self) })
        }
        if res.type == "fpe2", res.bytes.count == 2 {
            let raw = (UInt16(res.bytes[0]) << 8) | UInt16(res.bytes[1])
            return Double(raw) / 4.0
        }
        return nil
    }

    func writeTargetRPM(fanIndex: Int, rpm: Double) -> kern_return_t {
        let key = "F\(fanIndex)Tg"
        guard let info = keyInfo(key) else { return KERN_FAILURE }
        if info.type == "flt " && info.size == 4 {
            var f = Float(rpm)
            let bytes = withUnsafeBytes(of: &f) { Array($0) }
            return write(key, bytes: bytes)
        }
        if info.type == "fpe2" && info.size == 2 {
            let v = UInt16(max(0, min(16383, Int(rpm * 4.0))))
            return write(key, bytes: [UInt8((v >> 8) & 0xff), UInt8(v & 0xff)])
        }
        return KERN_FAILURE
    }
}

let args = Array(CommandLine.arguments.dropFirst())
let command = args.first ?? "status"

if command == "powermode" {
    guard args.count >= 2 else {
        fputs("usage: windowbar-fan-ctl powermode <low|auto|high>\n", stderr)
        exit(64)
    }
    let modeArg = args[1].lowercased()
    func runPmset(_ pmArgs: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = pmArgs
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }
    switch modeArg {
    case "low":
        exit(runPmset(["-a", "lowpowermode", "1"]))
    case "auto":
        let rc = runPmset(["-a", "lowpowermode", "0"])
        _ = runPmset(["-a", "powermode", "0"])
        exit(rc)
    case "high":
        _ = runPmset(["-a", "lowpowermode", "0"])
        exit(runPmset(["-a", "powermode", "2"]))
    default:
        fputs("usage: windowbar-fan-ctl powermode <low|auto|high>\n", stderr)
        exit(64)
    }
}

guard let smc = SMCClient() else {
    fputs("error: failed to open AppleSMC\n", stderr)
    exit(1)
}

let fanCount = Int(smc.read("FNum")?.bytes.first ?? 0)
guard fanCount > 0 else {
    fputs("error: no fans detected\n", stderr)
    exit(1)
}

switch command {
case "status":
    let mode = Int(smc.read("F0Md")?.bytes.first ?? 0)
    let actual = Int((smc.readFloatOrFPE2("F0Ac") ?? 0).rounded())
    let target = Int((smc.readFloatOrFPE2("F0Tg") ?? 0).rounded())
    let minRPM = Int((smc.readFloatOrFPE2("F0Mn") ?? 1200).rounded())
    let maxRPM = Int((smc.readFloatOrFPE2("F0Mx") ?? 7200).rounded())
    print("mode=\(mode) actual=\(actual) target=\(target) min=\(minRPM) max=\(maxRPM)")

case "auto":
    if smc.keyInfo("Ftst") != nil {
        _ = smc.write("Ftst", bytes: [0])
    }
    var lastErr: kern_return_t = KERN_SUCCESS
    for idx in 0..<fanCount {
        let kr = smc.write("F\(idx)Md", bytes: [0])
        if kr != KERN_SUCCESS { lastErr = kr }
    }
    if lastErr != KERN_SUCCESS {
        fputs("error: failed to set auto mode (kr=\(lastErr))\n", stderr)
        exit(2)
    }

case "max", "set":
    let requested: Double?
    if command == "max" {
        requested = nil
    } else {
        guard args.count >= 2, let parsed = Double(args[1]) else {
            fputs("usage: windowbar-fan-ctl set <rpm>\n", stderr)
            exit(64)
        }
        requested = parsed
    }

    if smc.keyInfo("Ftst") != nil {
        _ = smc.write("Ftst", bytes: [1])
    }

    var lastErr: kern_return_t = KERN_SUCCESS
    for idx in 0..<fanCount {
        let minRPM = smc.readFloatOrFPE2("F\(idx)Mn") ?? 1200
        let maxRPM = smc.readFloatOrFPE2("F\(idx)Mx") ?? 7200
        let clamped = requested.map { min(maxRPM, max(minRPM, $0)) } ?? maxRPM
        let krMode = smc.write("F\(idx)Md", bytes: [1])
        if krMode != KERN_SUCCESS {
            lastErr = krMode
            continue
        }
        let krTarget = smc.writeTargetRPM(fanIndex: idx, rpm: clamped)
        if krTarget != KERN_SUCCESS { lastErr = krTarget }
    }
    if lastErr != KERN_SUCCESS {
        fputs("error: failed to set manual fan speed (kr=\(lastErr))\n", stderr)
        exit(2)
    }

default:
    fputs("usage: windowbar-fan-ctl [status|auto|max|set <rpm>|powermode <low|auto|high>]\n", stderr)
    exit(64)
}
