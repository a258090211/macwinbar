import Cocoa
import CoreAudio
import CoreLocation
import CoreWLAN
import IOBluetooth

// MARK: - Wi-Fi Controller (CoreWLAN)

struct WiFiNetworkEntry: Identifiable, Equatable {
    var id: String { ssid }
    let ssid: String
    let rssi: Int
    let isSecure: Bool
    let isCurrent: Bool
    let channel: Int
}

final class WiFiController: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = WiFiController()

    @Published private(set) var isAvailable: Bool = false
    @Published private(set) var isPoweredOn: Bool = false
    @Published private(set) var currentSSID: String? = nil
    @Published private(set) var currentRSSI: Int = 0
    @Published private(set) var networks: [WiFiNetworkEntry] = []
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var statusMessage: String = ""
    @Published private(set) var needsLocationPermission: Bool = false

    private let client = CWWiFiClient.shared()
    private let scanQueue = DispatchQueue(label: "windowbar.wifi.scan", qos: .userInitiated)
    private var locationManager: CLLocationManager?
    private var lastNetworksCache: [CWNetwork] = []

    private override init() {
        super.init()
        refresh()
    }

    var interface: CWInterface? { client.interface() }

    func refresh() {
        guard let iface = interface else {
            DispatchQueue.main.async {
                self.isAvailable = false
                self.isPoweredOn = false
                self.currentSSID = nil
            }
            return
        }
        let powered = iface.powerOn()
        let ssid = iface.ssid()
        let rssi = iface.rssiValue()
        let auth = CLLocationManager().authorizationStatus
        let needsLoc = powered && (ssid == nil) && (auth != .authorized && auth != .authorizedAlways)
        DispatchQueue.main.async {
            self.isAvailable = true
            self.isPoweredOn = powered
            self.currentSSID = ssid
            self.currentRSSI = rssi
            self.needsLocationPermission = needsLoc
        }
    }

    func requestLocationPermission() {
        DispatchQueue.main.async {
            let mgr = self.locationManager ?? CLLocationManager()
            mgr.delegate = self
            self.locationManager = mgr
            mgr.requestWhenInUseAuthorization()
            mgr.startUpdatingLocation()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                mgr.stopUpdatingLocation()
                self.refresh()
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        refresh()
    }

    func setPower(_ on: Bool) {
        guard let iface = interface else { return }
        scanQueue.async { [weak self] in
            do {
                try iface.setPower(on)
                DispatchQueue.main.async {
                    self?.statusMessage = ""
                    self?.refresh()
                    if on { self?.scanNetworks() }
                    else { self?.networks = [] }
                }
            } catch {
                DispatchQueue.main.async {
                    self?.statusMessage = "切换 Wi-Fi 失败：\(error.localizedDescription)"
                    self?.refresh()
                }
            }
        }
    }

    func scanNetworks() {
        guard let iface = interface, iface.powerOn() else {
            DispatchQueue.main.async { self.networks = [] }
            return
        }
        DispatchQueue.main.async {
            self.isScanning = true
            self.statusMessage = ""
        }
        scanQueue.async { [weak self] in
            guard let self else { return }
            do {
                let found = try iface.scanForNetworks(withName: nil)
                let current = iface.ssid()
                var bySSID: [String: CWNetwork] = [:]
                for net in found {
                    guard let name = net.ssid, !name.isEmpty else { continue }
                    if let existing = bySSID[name] {
                        if net.rssiValue > existing.rssiValue { bySSID[name] = net }
                    } else {
                        bySSID[name] = net
                    }
                }
                self.lastNetworksCache = Array(bySSID.values)
                let entries = bySSID.values.map { net -> WiFiNetworkEntry in
                    let name = net.ssid ?? ""
                    let secure = !net.supportsSecurity(.none)
                    return WiFiNetworkEntry(
                        ssid: name,
                        rssi: net.rssiValue,
                        isSecure: secure,
                        isCurrent: (current != nil && name == current),
                        channel: net.wlanChannel?.channelNumber ?? 0
                    )
                }.sorted { lhs, rhs in
                    if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
                    return lhs.rssi > rhs.rssi
                }
                DispatchQueue.main.async {
                    self.networks = entries
                    self.isScanning = false
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.isScanning = false
                    self.statusMessage = "扫描失败：\(error.localizedDescription)"
                }
            }
        }
    }

    func connect(ssid: String, password: String? = nil) {
        guard let iface = interface else { return }
        guard let target = lastNetworksCache.first(where: { $0.ssid == ssid }) else {
            DispatchQueue.main.async { self.statusMessage = "未找到网络 \(ssid)，请刷新重试" }
            return
        }
        DispatchQueue.main.async { self.statusMessage = "正在连接 \(ssid)…" }
        scanQueue.async { [weak self] in
            do {
                try iface.associate(to: target, password: password)
                DispatchQueue.main.async {
                    self?.statusMessage = "已连接 \(ssid)"
                    self?.refresh()
                    self?.scanNetworks()
                }
            } catch {
                DispatchQueue.main.async {
                    self?.statusMessage = "连接 \(ssid) 失败：\(error.localizedDescription)"
                    self?.refresh()
                }
            }
        }
    }

    func openSystemWiFiSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Bluetooth Controller (IOBluetooth)

struct BluetoothDeviceEntry: Identifiable, Equatable {
    let id: String // addressString
    let name: String
    let isConnected: Bool
    let batteryPercent: Int?
    let symbolName: String
}

final class BluetoothController: ObservableObject {
    static let shared = BluetoothController()

    @Published private(set) var isPoweredOn: Bool = false
    @Published private(set) var devices: [BluetoothDeviceEntry] = []
    @Published private(set) var busyAddress: String? = nil
    @Published private(set) var statusMessage: String = ""

    private typealias GetPowerFn = @convention(c) () -> Int32
    private typealias SetPowerFn = @convention(c) (Int32) -> Void
    private var getPowerFn: GetPowerFn?
    private var setPowerFn: SetPowerFn?
    private let workQueue = DispatchQueue(label: "windowbar.bluetooth.work", qos: .userInitiated)

    private init() {
        if let handle = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY) {
            if let sym = dlsym(handle, "IOBluetoothPreferenceGetControllerPowerState") {
                getPowerFn = unsafeBitCast(sym, to: GetPowerFn.self)
            }
            if let sym = dlsym(handle, "IOBluetoothPreferenceSetControllerPowerState") {
                setPowerFn = unsafeBitCast(sym, to: SetPowerFn.self)
            }
        }
        refresh()
    }

    var connectedCount: Int {
        devices.filter(\.isConnected).count
    }

    func refresh() {
        let power: Bool
        if let fn = getPowerFn {
            power = fn() != 0
        } else {
            power = IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON
        }

        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let mapped: [BluetoothDeviceEntry] = paired.compactMap { dev in
            guard let addr = dev.addressString, !addr.isEmpty else { return nil }
            let name = (dev.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = name.isEmpty ? addr : name
            let connected = dev.isConnected()
            let battery = Self.extractBattery(dev)
            let icon = Self.symbolForDevice(dev, name: displayName)
            return BluetoothDeviceEntry(
                id: addr,
                name: displayName,
                isConnected: connected,
                batteryPercent: battery,
                symbolName: icon
            )
        }.sorted { lhs, rhs in
            if lhs.isConnected != rhs.isConnected { return lhs.isConnected }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        DispatchQueue.main.async {
            self.isPoweredOn = power
            self.devices = mapped
        }
    }

    func setPower(_ on: Bool) {
        if let fn = setPowerFn {
            fn(on ? 1 : 0)
            DispatchQueue.main.async {
                self.isPoweredOn = on
                self.statusMessage = ""
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.refresh()
            }
        } else {
            openSystemBluetoothSettings()
        }
    }

    func toggleConnection(address: String) {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice],
              let dev = paired.first(where: { $0.addressString == address }) else { return }
        let currentlyConnected = dev.isConnected()
        DispatchQueue.main.async {
            self.busyAddress = address
            self.statusMessage = currentlyConnected ? "正在断开 \(dev.name ?? address)…" : "正在连接 \(dev.name ?? address)…"
        }
        workQueue.async { [weak self] in
            let status: IOReturn
            if currentlyConnected {
                status = dev.closeConnection()
            } else {
                status = dev.openConnection()
            }
            DispatchQueue.main.async {
                self?.busyAddress = nil
                if status == kIOReturnSuccess {
                    self?.statusMessage = ""
                } else {
                    self?.statusMessage = currentlyConnected ? "断开失败" : "连接失败，请确认设备已开机"
                }
                self?.refresh()
            }
        }
    }

    func openSystemBluetoothSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func extractBattery(_ dev: IOBluetoothDevice) -> Int? {
        for key in ["batteryPercentSingle", "batteryPercentCombined", "batteryPercentLeft", "batteryPercentRight"] {
            if dev.responds(to: NSSelectorFromString(key)),
               let val = dev.value(forKey: key) as? Int, val > 0 && val <= 100 {
                return val
            }
        }
        return nil
    }

    private static func symbolForDevice(_ dev: IOBluetoothDevice, name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("headphone") || lower.contains("beats") || lower.contains("wh-1000") || lower.contains("耳机") {
            return "headphones"
        }
        if lower.contains("keyboard") || lower.contains("键盘") || lower.contains("hhkb") || lower.contains("keychron") {
            return "keyboard"
        }
        if lower.contains("mouse") || lower.contains("mx master") || lower.contains("mx anywhere") || lower.contains("鼠标") {
            return "computermouse"
        }
        if lower.contains("trackpad") || lower.contains("触控板") { return "trackpad" }
        if lower.contains("speaker") || lower.contains("homepod") || lower.contains("音箱") { return "hifispeaker" }
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("ipad") { return "ipad" }
        let major = dev.deviceClassMajor
        if major == 0x04 { return "headphones" }
        if major == 0x05 { return "keyboard" }
        return "dot.radiowaves.left.and.right"
    }
}

// MARK: - Audio Controller (CoreAudio)

struct AudioOutputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let name: String
    let isDefault: Bool
    let symbolName: String
}

final class AudioController: ObservableObject {
    static let shared = AudioController()

    @Published private(set) var volume: Float = 0.5
    @Published private(set) var isMuted: Bool = false
    @Published private(set) var outputDevices: [AudioOutputDevice] = []
    @Published private(set) var defaultOutputName: String = "扬声器"
    @Published private(set) var canControlVolume: Bool = true

    private var defaultDeviceListenerInstalled = false

    private init() {
        refresh()
        installDefaultOutputListener()
    }

    var volumeSymbol: String {
        if isMuted || volume <= 0.001 { return "speaker.slash.fill" }
        if volume < 0.34 { return "speaker.wave.1.fill" }
        if volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    func refresh() {
        let defaultID = getDefaultOutputDeviceID()
        let devices = listOutputDevices(defaultID: defaultID)
        let vol = readVolume(deviceID: defaultID)
        let muted = readMute(deviceID: defaultID)
        let name = devices.first(where: \.isDefault)?.name ?? "扬声器"

        DispatchQueue.main.async {
            self.outputDevices = devices
            self.defaultOutputName = name
            if let vol {
                self.volume = vol
                self.canControlVolume = true
            } else {
                self.canControlVolume = false
            }
            self.isMuted = muted
        }
    }

    func setVolume(_ newVolume: Float) {
        let clamped = max(0, min(1, newVolume))
        let deviceID = getDefaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else { return }

        var value = Float32(clamped)
        let size = UInt32(MemoryLayout<Float32>.size)

        var wrote = false
        for element: AudioObjectPropertyElement in [
            kAudioObjectPropertyElementMain, 1, 2
        ] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                var settable: DarwinBoolean = false
                if AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr && settable.boolValue {
                    if AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &value) == noErr {
                        wrote = true
                    }
                }
            }
        }
        if clamped > 0.005 && isMuted {
            setMuted(false)
        }
        DispatchQueue.main.async {
            if wrote { self.volume = clamped }
        }
    }

    func setMuted(_ muted: Bool) {
        let deviceID = getDefaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else { return }
        var val: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &addr) {
            AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &val)
        }
        DispatchQueue.main.async {
            self.isMuted = muted
        }
    }

    func toggleMute() {
        setMuted(!isMuted)
    }

    func selectOutputDevice(_ deviceID: AudioDeviceID) {
        var id = deviceID
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.refresh()
        }
    }

    private func getDefaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        return deviceID
    }

    private func readVolume(deviceID: AudioDeviceID) -> Float? {
        guard deviceID != kAudioObjectUnknown else { return nil }
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                var val: Float32 = 0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &val) == noErr {
                    return max(0, min(1, Float(val)))
                }
            }
        }
        return nil
    }

    private func readMute(deviceID: AudioDeviceID) -> Bool {
        guard deviceID != kAudioObjectUnknown else { return false }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var val: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &val) == noErr else { return false }
        return val != 0
    }

    private func listOutputDevices(defaultID: AudioDeviceID) -> [AudioOutputDevice] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return [] }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var ids = Array(repeating: AudioDeviceID(0), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &dataSize, &ids) == noErr else {
            return []
        }

        var result: [AudioOutputDevice] = []
        for id in ids {
            guard hasOutputStreams(deviceID: id) else { continue }
            let name = deviceName(deviceID: id)
            let symbol = symbolForAudioDevice(name: name)
            result.append(AudioOutputDevice(id: id, name: name, isDefault: id == defaultID, symbolName: symbol))
        }
        return result
    }

    private func hasOutputStreams(deviceID: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr && size > 0
    }

    private func deviceName(deviceID: AudioDeviceID) -> String {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &cfName) == noErr,
           let str = cfName?.takeRetainedValue() as String? {
            return str
        }
        return "音频设备"
    }

    private func symbolForAudioDevice(name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("headphone") || lower.contains("beats") || lower.contains("耳机") { return "headphones" }
        if lower.contains("display") || lower.contains("hdmi") || lower.contains("monitor") || lower.contains("lg") || lower.contains("dell") || lower.contains("studio") {
            return "display"
        }
        return "speaker.wave.2.fill"
    }

    private func installDefaultOutputListener() {
        guard !defaultDeviceListenerInstalled else { return }
        defaultDeviceListenerInstalled = true
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main) { [weak self] _, _ in
            self?.refresh()
        }
    }
}
