import Cocoa
import CoreGraphics
import Foundation
import Metal
import ObjectiveC.runtime
import QuartzCore

// MARK: - 1. System Visual Toggles (Dark Mode / Night Shift / True Tone)

final class SystemVisualController {
    static let shared = SystemVisualController()

    private typealias SLSGetThemeFn = @convention(c) () -> Bool
    private typealias SLSSetThemeFn = @convention(c) (Bool) -> Void

    private var slsGetTheme: SLSGetThemeFn?
    private var slsSetTheme: SLSSetThemeFn?

    private var blueLightClient: NSObject?
    private var trueToneClient: NSObject?

    private struct BlueLightStatus {
        var active: Int8 = 0
        var enabled: Int8 = 0
        var sunSchedulePermitted: Int8 = 0
        var pad0: Int8 = 0
        var mode: Int32 = 0
        var scheduleFromHour: Int32 = 0
        var scheduleFromMinute: Int32 = 0
        var scheduleToHour: Int32 = 0
        var scheduleToMinute: Int32 = 0
        var disableFlags: UInt64 = 0
        var available: Int8 = 0
        var pad1: Int8 = 0
        var pad2: Int8 = 0
        var pad3: Int8 = 0
        var pad4: Int32 = 0
    }

    private init() {
        if let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW) {
            if let sGet = dlsym(sl, "SLSGetAppearanceThemeLegacy") {
                slsGetTheme = unsafeBitCast(sGet, to: SLSGetThemeFn.self)
            }
            if let sSet = dlsym(sl, "SLSSetAppearanceThemeLegacy") {
                slsSetTheme = unsafeBitCast(sSet, to: SLSSetThemeFn.self)
            }
        }

        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        if let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type {
            blueLightClient = cls.init()
        }
        if let cls = NSClassFromString("CBTrueToneClient") as? NSObject.Type {
            trueToneClient = cls.init()
        }
    }

    // MARK: Dark Mode

    var isDarkMode: Bool {
        if let get = slsGetTheme {
            return get()
        }
        let style = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String
        return style?.caseInsensitiveCompare("Dark") == .orderedSame
    }

    func setDarkMode(_ dark: Bool) {
        if let set = slsSetTheme {
            set(dark)
        }
    }

    func toggleDarkMode() {
        setDarkMode(!isDarkMode)
    }

    // MARK: Night Shift (CBBlueLightClient)

    var isNightShiftAvailable: Bool {
        guard let status = readBlueLightStatus() else { return false }
        return status.available != 0
    }

    var isNightShiftEnabled: Bool {
        guard let status = readBlueLightStatus() else { return false }
        return status.enabled != 0
    }

    func setNightShiftEnabled(_ enabled: Bool) {
        guard let client = blueLightClient else { return }
        let sel = NSSelectorFromString("setEnabled:")
        guard client.responds(to: sel), let imp = client.method(for: sel) else { return }
        typealias SetEnabledFn = @convention(c) (AnyObject, Selector, ObjCBool) -> Bool
        let fn = unsafeBitCast(imp, to: SetEnabledFn.self)
        _ = fn(client, sel, ObjCBool(enabled))
    }

    func toggleNightShift() {
        setNightShiftEnabled(!isNightShiftEnabled)
    }

    private func readBlueLightStatus() -> BlueLightStatus? {
        guard let client = blueLightClient else { return nil }
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard client.responds(to: sel), let imp = client.method(for: sel) else { return nil }
        typealias GetStatusFn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool
        let fn = unsafeBitCast(imp, to: GetStatusFn.self)
        var status = BlueLightStatus()
        let ok = withUnsafeMutableBytes(of: &status) { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            return fn(client, sel, base)
        }
        guard ok else { return nil }
        return status
    }

    // MARK: True Tone (CBTrueToneClient)

    var isTrueToneAvailable: Bool {
        guard let client = trueToneClient else { return false }
        return invokeBoolSelector(client, "supported") && invokeBoolSelector(client, "available")
    }

    var isTrueToneEnabled: Bool {
        guard let client = trueToneClient else { return false }
        return invokeBoolSelector(client, "enabled")
    }

    func setTrueToneEnabled(_ enabled: Bool) {
        guard let client = trueToneClient else { return }
        let sel = NSSelectorFromString("setEnabled:")
        guard client.responds(to: sel), let imp = client.method(for: sel) else { return }
        typealias SetEnabledFn = @convention(c) (AnyObject, Selector, ObjCBool) -> Bool
        let fn = unsafeBitCast(imp, to: SetEnabledFn.self)
        _ = fn(client, sel, ObjCBool(enabled))
    }

    func toggleTrueTone() {
        setTrueToneEnabled(!isTrueToneEnabled)
    }

    private func invokeBoolSelector(_ obj: NSObject, _ name: String) -> Bool {
        let sel = NSSelectorFromString(name)
        guard obj.responds(to: sel), let imp = obj.method(for: sel) else { return false }
        typealias BoolFn = @convention(c) (AnyObject, Selector) -> Bool
        let fn = unsafeBitCast(imp, to: BoolFn.self)
        return fn(obj, sel)
    }
}

// MARK: - 2. XDR / HDR Extra Brightness (Zero-idle-GPU EDR Metal Multiply Layer)

final class ExtraBrightnessManager {
    static let shared = ExtraBrightnessManager()

    private struct OverlayHolder {
        let window: NSWindow
        let metalLayer: CAMetalLayer
        var boost: Double
    }

    private let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    private lazy var commandQueue: MTLCommandQueue? = device?.makeCommandQueue()
    private var overlays: [CGDirectDisplayID: OverlayHolder] = [:]

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncOverlayFrames()
        }
    }

    func currentBoost(for displayID: CGDirectDisplayID) -> Double {
        return overlays[displayID]?.boost ?? 1.0
    }

    func setBoost(for displayID: CGDirectDisplayID, boost: Double) {
        guard let screen = screenFor(displayID: displayID) else {
            disable(for: displayID)
            return
        }
        let maxPotential = Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)
        guard maxPotential > 1.05 else {
            disable(for: displayID)
            return
        }

        let clamped = max(1.0, min(maxPotential, boost))
        if clamped <= 1.02 {
            disable(for: displayID)
            return
        }

        guard let device, let commandQueue else { return }

        if var existing = overlays[displayID] {
            existing.boost = clamped
            existing.window.setFrame(screen.frame, display: false)
            renderStaticBoostFrame(layer: existing.metalLayer, commandQueue: commandQueue, boost: clamped)
            overlays[displayID] = existing
            return
        }

        let win = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.setFrame(screen.frame, display: true)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.sharingType = .none
        win.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)) - 1)
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let rootView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        rootView.wantsLayer = true

        let metalLayer = CAMetalLayer()
        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.wantsExtendedDynamicRangeContent = true
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.frame = rootView.bounds
        metalLayer.drawableSize = CGSize(width: 2, height: 2)
        metalLayer.compositingFilter = "multiplyBlendMode"
        metalLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]

        rootView.layer?.addSublayer(metalLayer)
        win.contentView = rootView
        win.orderFrontRegardless()

        renderStaticBoostFrame(layer: metalLayer, commandQueue: commandQueue, boost: clamped)
        overlays[displayID] = OverlayHolder(window: win, metalLayer: metalLayer, boost: clamped)
    }

    func toggleExtraBrightness(for displayID: CGDirectDisplayID) -> Double {
        let cur = currentBoost(for: displayID)
        if cur > 1.02 {
            disable(for: displayID)
            return 1.0
        } else {
            let maxEDR = Double(screenFor(displayID: displayID)?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.6)
            let target = min(maxEDR, 1.6)
            setBoost(for: displayID, boost: target)
            return currentBoost(for: displayID)
        }
    }

    func disable(for displayID: CGDirectDisplayID) {
        if let holder = overlays.removeValue(forKey: displayID) {
            holder.window.orderOut(nil)
        }
    }

    func disableAll() {
        for (_, holder) in overlays {
            holder.window.orderOut(nil)
        }
        overlays.removeAll()
    }

    private func renderStaticBoostFrame(layer: CAMetalLayer, commandQueue: MTLCommandQueue, boost: Double) {
        guard let drawable = layer.nextDrawable(),
              let cmdBuf = commandQueue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: boost, green: boost, blue: boost, alpha: 1.0)
        if let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: pass) {
            encoder.endEncoding()
        }
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    private func syncOverlayFrames() {
        let activeIDs = Set(NSScreen.screens.compactMap { screenID($0) })
        for (dispID, holder) in overlays {
            if !activeIDs.contains(dispID) {
                holder.window.orderOut(nil)
                overlays.removeValue(forKey: dispID)
            } else if let screen = screenFor(displayID: dispID) {
                holder.window.setFrame(screen.frame, display: false)
                holder.metalLayer.frame = NSRect(origin: .zero, size: screen.frame.size)
            }
        }
    }

    private func screenID(_ screen: NSScreen) -> CGDirectDisplayID? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        return CGDirectDisplayID(num.uint32Value)
    }

    private func screenFor(displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { screenID($0) == displayID }
    }
}

// MARK: - 3. HiDPI Smooth Scaling & Live Resolution Switcher

struct DisplayResolutionOption: Identifiable, Equatable {
    let id: String
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
    let isHiDPI: Bool
    let isCurrent: Bool

    var label: String {
        let hz = refreshRate > 0 ? " \(Int(refreshRate.rounded()))Hz" : ""
        return "\(width)×\(height)\(isHiDPI ? " HiDPI" : "")\(hz)"
    }
}

final class HiDPIManager {
    static let shared = HiDPIManager()

    private let overridesRoot = "/Library/Displays/Contents/Resources/Overrides"
    private let markerKey = "MacKitHiDPIOverride"

    private init() {}

    func overridePath(for displayID: CGDirectDisplayID) -> String {
        let vendor = CGDisplayVendorNumber(displayID)
        let model = CGDisplayModelNumber(displayID)
        let dir = String(format: "%@/DisplayVendorID-%x", overridesRoot, vendor)
        return String(format: "%@/DisplayProductID-%x", dir, model)
    }

    func hasMacKitOverride(for displayID: CGDirectDisplayID) -> Bool {
        let path = overridePath(for: displayID)
        guard let dict = NSDictionary(contentsOfFile: path) as? [String: Any] else { return false }
        return (dict[markerKey] as? Bool) == true
    }

    func availableResolutions(for displayID: CGDirectDisplayID) -> [DisplayResolutionOption] {
        let opts: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let allModes = CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode] else { return [] }
        let currentMode = CGDisplayCopyDisplayMode(displayID)

        // Deduplicate by (width, height, isHiDPI), keeping the highest refresh rate (or current mode)
        var bestByKey: [String: (mode: CGDisplayMode, isHiDPI: Bool, isCurrent: Bool)] = [:]
        for mode in allModes {
            guard mode.isUsableForDesktopGUI() else { continue }
            let w = mode.width
            let h = mode.height
            let pw = mode.pixelWidth
            let ph = mode.pixelHeight
            guard w >= 1024 && h >= 600 else { continue }
            let isHiDPI = pw >= w * 2 && ph >= h * 2
            let isCurrent = currentMode.map {
                $0.width == w && $0.height == h && $0.pixelWidth == pw && $0.pixelHeight == ph
            } ?? false

            let key = "\(w)x\(h)_\(isHiDPI ? 1 : 0)"
            if let existing = bestByKey[key] {
                if isCurrent || (!existing.isCurrent && mode.refreshRate > existing.mode.refreshRate) {
                    bestByKey[key] = (mode, isHiDPI, isCurrent)
                }
            } else {
                bestByKey[key] = (mode, isHiDPI, isCurrent)
            }
        }

        // Prefer HiDPI resolutions; also include native 1x if not HiDPI
        let sorted = bestByKey.values.sorted { lhs, rhs in
            if lhs.mode.width != rhs.mode.width { return lhs.mode.width > rhs.mode.width }
            if lhs.isHiDPI != rhs.isHiDPI { return lhs.isHiDPI }
            return lhs.mode.refreshRate > rhs.mode.refreshRate
        }

        // Keep HiDPI modes + current mode + highest native mode (max ~10 entries for clean menu)
        var filtered: [DisplayResolutionOption] = []
        var seenWidths: Set<Int> = []
        for item in sorted {
            if !item.isHiDPI && !item.isCurrent && seenWidths.contains(item.mode.width) {
                continue
            }
            seenWidths.insert(item.mode.width)
            filtered.append(DisplayResolutionOption(
                id: "\(item.mode.width)x\(item.mode.height)_\(item.isHiDPI ? "hi" : "lo")",
                width: item.mode.width,
                height: item.mode.height,
                pixelWidth: item.mode.pixelWidth,
                pixelHeight: item.mode.pixelHeight,
                refreshRate: item.mode.refreshRate,
                isHiDPI: item.isHiDPI,
                isCurrent: item.isCurrent
            ))
        }
        return Array(filtered.prefix(12))
    }

    @discardableResult
    func applyResolution(_ option: DisplayResolutionOption, for displayID: CGDirectDisplayID) -> Bool {
        let opts: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let allModes = CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode] else { return false }

        let matching = allModes.filter {
            $0.isUsableForDesktopGUI()
                && $0.width == option.width
                && $0.height == option.height
                && $0.pixelWidth == option.pixelWidth
                && $0.pixelHeight == option.pixelHeight
        }
        guard let target = matching.max(by: { $0.refreshRate < $1.refreshRate }) else { return false }

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let cfg = config else { return false }
        CGConfigureDisplayWithDisplayMode(cfg, displayID, target, nil)
        return CGCompleteDisplayConfiguration(cfg, .permanently) == .success
    }

    func installSmoothHiDPIOverride(for displayID: CGDirectDisplayID, displayName: String, completion: @escaping (Bool, String) -> Void) {
        guard CGDisplayIsBuiltin(displayID) == 0 else {
            completion(false, "内建屏已原生支持 HiDPI")
            return
        }

        let vendor = CGDisplayVendorNumber(displayID)
        let model = CGDisplayModelNumber(displayID)
        let nativeSize = nativePixelSize(for: displayID)
        let scaleEntries = buildSmoothHiDPIScaleData(nativeWidth: nativeSize.width, nativeHeight: nativeSize.height)

        guard !scaleEntries.isEmpty else {
            completion(false, "无法识别显示器原生分辨率")
            return
        }

        let plistDict: [String: Any] = [
            "DisplayProductID": Int(model),
            "DisplayVendorID": Int(vendor),
            "DisplayProductName": displayName,
            markerKey: true,
            "scale-resolutions": scaleEntries
        ]

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mackit-hidpi-\(vendor)-\(model).plist")
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
            try data.write(to: tmpURL, options: .atomic)
        } catch {
            completion(false, "生成 HiDPI 配置失败：\(error.localizedDescription)")
            return
        }

        let destPath = overridePath(for: displayID)
        let destDir = (destPath as NSString).deletingLastPathComponent
        let backupPath = destPath + ".mackit.bak"

        let shellCmd = """
        mkdir -p '\(destDir)' && \
        if [ -f '\(destPath)' ] && ! grep -q '\(markerKey)' '\(destPath)' 2>/dev/null; then cp '\(destPath)' '\(backupPath)'; fi && \
        cp '\(tmpURL.path)' '\(destPath)' && \
        chmod 644 '\(destPath)' && \
        rm -f '\(tmpURL.path)'
        """

        runPrivilegedShell(shellCmd) { ok, err in
            if ok {
                completion(true, "已写入 HiDPI 配置，重新插拔显示器或重启 Mac 后即可在分辨率列表中启用。")
            } else {
                try? FileManager.default.removeItem(at: tmpURL)
                completion(false, err.isEmpty ? "授权已取消" : err)
            }
        }
    }

    func removeHiDPIOverride(for displayID: CGDirectDisplayID, completion: @escaping (Bool, String) -> Void) {
        let destPath = overridePath(for: displayID)
        let destDir = (destPath as NSString).deletingLastPathComponent
        let backupPath = destPath + ".mackit.bak"

        let shellCmd = """
        if [ -f '\(backupPath)' ]; then mv '\(backupPath)' '\(destPath)'; else rm -f '\(destPath)'; rmdir '\(destDir)' 2>/dev/null || true; fi
        """

        runPrivilegedShell(shellCmd) { ok, err in
            if ok {
                completion(true, "已还原系统默认显示配置，重新插拔显示器或重启后生效。")
            } else {
                completion(false, err.isEmpty ? "授权已取消" : err)
            }
        }
    }

    private func nativePixelSize(for displayID: CGDirectDisplayID) -> (width: Int, height: Int) {
        let opts: CFDictionary = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        if let allModes = CGDisplayCopyAllDisplayModes(displayID, opts) as? [CGDisplayMode],
           let best = allModes.max(by: { ($0.pixelWidth * $0.pixelHeight) < ($1.pixelWidth * $1.pixelHeight) }) {
            return (best.pixelWidth, best.pixelHeight)
        }
        return (CGDisplayPixelsWide(displayID), CGDisplayPixelsHigh(displayID))
    }

    private func buildSmoothHiDPIScaleData(nativeWidth: Int, nativeHeight: Int) -> [Data] {
        guard nativeWidth >= 1280, nativeHeight >= 720 else { return [] }
        let aspect = Double(nativeWidth) / Double(nativeHeight)

        // Generate a smooth ladder of logical widths from ~55% to 100% of native width
        let ratios: [Double] = [1.0, 0.92, 0.85, 0.80, 0.75, 0.70, 0.65, 0.60, 0.55]
        var logicalPairs: [(Int, Int)] = []
        var seen: Set<String> = []

        for r in ratios {
            let rawW = Double(nativeWidth) * r
            // Round to nearest multiple of 16 for clean framebuffer alignment
            let w = max(1280, Int((rawW / 16.0).rounded()) * 16)
            let h = max(720, Int(((Double(w) / aspect) / 2.0).rounded()) * 2)
            let key = "\(w)x\(h)"
            if seen.insert(key).inserted {
                logicalPairs.append((w, h))
            }
        }

        // Encode using Apple's native scale-resolutions format:
        // - 8-byte 2x backing resolution (no flags)
        // - 16-byte 2x HiDPI scaled backing (0x00000009, 0x00200000)
        // - 12-byte 1x logical HiDPI entry (0x00000001)
        var result: [Data] = []
        for (w, h) in logicalPairs {
            result.append(encodeScaleEntry(width: UInt32(w * 2), height: UInt32(h * 2), flags: []))
            result.append(encodeScaleEntry(width: UInt32(w * 2), height: UInt32(h * 2), flags: [0x00000009, 0x00200000]))
            result.append(encodeScaleEntry(width: UInt32(w), height: UInt32(h), flags: [0x00000001]))
        }
        return result
    }

    private func encodeScaleEntry(width: UInt32, height: UInt32, flags: [UInt32]) -> Data {
        var bytes = Data()
        var wBE = width.bigEndian
        var hBE = height.bigEndian
        bytes.append(Data(bytes: &wBE, count: 4))
        bytes.append(Data(bytes: &hBE, count: 4))
        for f in flags {
            var fBE = f.bigEndian
            bytes.append(Data(bytes: &fBE, count: 4))
        }
        return bytes
    }

    private func runPrivilegedShell(_ command: String, completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let escaped = command
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let script = "do shell script \"\(escaped)\" with administrator privileges"
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            let errPipe = Pipe()
            proc.standardError = errPipe
            proc.standardOutput = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                DispatchQueue.main.async {
                    completion(proc.terminationStatus == 0, errStr)
                }
            } catch {
                DispatchQueue.main.async {
                    completion(false, error.localizedDescription)
                }
            }
        }
    }
}
