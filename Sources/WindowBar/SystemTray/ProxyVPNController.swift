import AppKit
import Foundation
import SystemConfiguration

// MARK: - Proxy & VPN Models

enum ProxyRunMode: String, CaseIterable, Identifiable {
    case rule
    case global
    case direct

    var id: String { rawValue }
    var label: String {
        switch self {
        case .rule: return "规则"
        case .global: return "全局"
        case .direct: return "直连"
        }
    }
}

struct ProxyNodeItem: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let type: String
    let delayMs: Int?
    let isSelected: Bool
}

struct ProxyGroupItem: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let current: String
    let nodes: [ProxyNodeItem]
}

struct SystemProxySnapshot: Equatable {
    var httpEnabled: Bool = false
    var httpsEnabled: Bool = false
    var socksEnabled: Bool = false
    var host: String = ""
    var port: Int = 0

    var isAnyEnabled: Bool { httpEnabled || httpsEnabled || socksEnabled }

    var summary: String {
        guard isAnyEnabled else { return "已关闭" }
        if !host.isEmpty && port > 0 { return "\(host):\(port)" }
        return "已开启"
    }
}

// MARK: - YAML Helper for Auto-Detecting Local Clash / Mihomo Controller

enum ClashConfigParser {
    static func extractControllerAndSecret(from text: String) -> (endpoint: String?, secret: String?) {
        var endpoint: String? = nil
        var secret: String? = nil
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("external-controller:") {
                let val = stripQuotes(String(line.dropFirst("external-controller:".count)))
                if !val.isEmpty {
                    if val.hasPrefix(":") {
                        endpoint = "http://127.0.0.1\(val)"
                    } else if val.hasPrefix("http://") || val.hasPrefix("https://") {
                        endpoint = val
                    } else {
                        endpoint = "http://\(val)"
                    }
                }
            } else if line.hasPrefix("secret:") {
                let val = stripQuotes(String(line.dropFirst("secret:".count)))
                if !val.isEmpty { secret = val }
            }
        }
        return (endpoint, secret)
    }

    private static func stripQuotes(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hashIdx = s.firstIndex(of: "#") {
            s = String(s[..<hashIdx]).trimmingCharacters(in: .whitespaces)
        }
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast())
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Native Proxy / VPN Controller

final class ProxyVPNController: ObservableObject {
    static let shared = ProxyVPNController()

    @Published private(set) var detectedClientName: String? = nil
    @Published private(set) var detectedClientBundleID: String? = nil
    @Published private(set) var systemProxy = SystemProxySnapshot()
    @Published private(set) var apiConnected: Bool = false
    @Published private(set) var activeEndpoint: String = ""
    @Published private(set) var mode: ProxyRunMode = .rule
    @Published private(set) var tunEnabled: Bool = false
    @Published private(set) var groups: [ProxyGroupItem] = []
    @Published var selectedGroupName: String = ""
    @Published private(set) var isTestingDelays: Bool = false
    @Published private(set) var statusMessage: String = ""

    @Published var customEndpoint: String {
        didSet { UserDefaults.standard.set(customEndpoint, forKey: "proxyCustomEndpoint") }
    }
    @Published var customSecret: String {
        didSet { UserDefaults.standard.set(customSecret, forKey: "proxyCustomSecret") }
    }

    private let workQueue = DispatchQueue(label: "windowbar.proxy.work", qos: .userInitiated)
    private var resolvedSecret: String = ""
    private var activeUnixSocketPath: String? = nil

    private static var knownUnixSocketPaths: [String] {
        let uid = getuid()
        return [
            "/var/run/clash-verge-service/users/\(uid)/verge-mihomo.sock",
            "/tmp/verge/verge-mihomo.sock",
            "/tmp/mihomo.sock"
        ]
    }

    private static let knownClients: [(bundleID: String, name: String)] = [
        ("io.github.clash-verge-rev.clash-verge-rev", "Clash Verge"),
        ("com.clash-verge.app", "Clash Verge"),
        ("com.follow.clash", "FlClash"),
        ("party.mihomo.app", "Mihomo Party"),
        ("com.west2online.ClashX", "ClashX"),
        ("com.west2online.ClashXPro", "ClashX Pro"),
        ("com.nssurge.surge-mac", "Surge"),
        ("net.yanue.V2rayU", "V2rayU"),
        ("io.nekohasekai.sfa", "sing-box"),
        ("com.tailscale.ipn.macos", "Tailscale")
    ]

    private static let knownConfigPaths: [String] = [
        "~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml",
        "~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/config.yaml",
        "~/.config/clash/config.yaml",
        "~/.config/mihomo/config.yaml",
        "~/Library/Application Support/mihomo-party/work/config.yaml"
    ]

    private init() {
        self.customEndpoint = UserDefaults.standard.string(forKey: "proxyCustomEndpoint") ?? ""
        self.customSecret = UserDefaults.standard.string(forKey: "proxyCustomSecret") ?? ""
        refresh()
    }

    var selectedGroup: ProxyGroupItem? {
        if let found = groups.first(where: { $0.name == selectedGroupName }) {
            return found
        }
        return groups.first
    }

    var quickSummary: String {
        if apiConnected {
            let node = selectedGroup?.current ?? ""
            if !node.isEmpty {
                return "\(mode.label) · \(node)"
            }
            return "\(mode.label)模式"
        }
        if systemProxy.isAnyEnabled {
            return "系统代理 \(systemProxy.summary)"
        }
        if let name = detectedClientName {
            return "\(name)（直连）"
        }
        return "未连接"
    }

    var isProxyActive: Bool {
        if apiConnected {
            return mode != .direct && (systemProxy.isAnyEnabled || tunEnabled)
        }
        return systemProxy.isAnyEnabled
    }

    func refresh() {
        workQueue.async { [weak self] in
            guard let self else { return }
            let sys = Self.readSystemProxy()
            let (clientName, clientBundle) = Self.detectRunningClient()
            DispatchQueue.main.async {
                self.systemProxy = sys
                self.detectedClientName = clientName
                self.detectedClientBundleID = clientBundle
            }
            self.probeAndSyncAPI()
        }
    }

    func openClientApp() {
        if let bundle = detectedClientBundleID,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
            return
        }
        for client in Self.knownClients {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: client.bundleID) {
                NSWorkspace.shared.openApplication(at: url, configuration: .init())
                return
            }
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Mode / TUN / Node / System Proxy Actions

    func setMode(_ newMode: ProxyRunMode) {
        guard apiConnected else { return }
        DispatchQueue.main.async { self.mode = newMode }
        workQueue.async { [weak self] in
            guard let self else { return }
            let ok = self.apiRequest(method: "PATCH", path: "/configs", body: ["mode": newMode.rawValue]) != nil
            DispatchQueue.main.async {
                if !ok { self.statusMessage = "切换模式失败" }
                else { self.statusMessage = "" }
            }
            self.probeAndSyncAPI()
        }
    }

    func setTunEnabled(_ enabled: Bool) {
        guard apiConnected else { return }
        DispatchQueue.main.async { self.tunEnabled = enabled }
        workQueue.async { [weak self] in
            guard let self else { return }
            let ok = self.apiRequest(method: "PATCH", path: "/configs", body: ["tun": ["enable": enabled]]) != nil
            DispatchQueue.main.async {
                if !ok { self.statusMessage = "切换 TUN 失败（可能需要客户端服务权限）" }
                else { self.statusMessage = "" }
            }
            self.probeAndSyncAPI()
        }
    }

    private static let pathSegmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/?#")
        return set
    }()

    func selectNode(_ nodeName: String, inGroup groupName: String) {
        guard apiConnected else { return }
        // Optimistic immediate UI update
        DispatchQueue.main.async {
            if let idx = self.groups.firstIndex(where: { $0.name == groupName }) {
                let old = self.groups[idx]
                let updatedNodes = old.nodes.map {
                    ProxyNodeItem(name: $0.name, type: $0.type, delayMs: $0.delayMs, isSelected: $0.name == nodeName)
                }
                self.groups[idx] = ProxyGroupItem(name: old.name, current: nodeName, nodes: updatedNodes)
            }
        }
        workQueue.async { [weak self] in
            guard let self else { return }
            let encoded = groupName.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? groupName
            let ok = self.apiRequest(method: "PUT", path: "/proxies/\(encoded)", body: ["name": nodeName]) != nil
            DispatchQueue.main.async {
                if !ok { self.statusMessage = "切换节点失败" }
                else { self.statusMessage = "" }
            }
            self.probeAndSyncAPI()
        }
    }

    func testGroupDelays(groupName: String) {
        guard apiConnected,
              let group = groups.first(where: { $0.name == groupName }) else { return }
        DispatchQueue.main.async {
            self.isTestingDelays = true
            self.statusMessage = "正在测速…"
        }
        workQueue.async { [weak self] in
            guard let self else { return }
            let groupSync = DispatchGroup()
            for node in group.nodes.prefix(20) {
                groupSync.enter()
                let encoded = node.name.addingPercentEncoding(withAllowedCharacters: Self.pathSegmentAllowed) ?? node.name
                let path = "/proxies/\(encoded)/delay?timeout=3000&url=http://www.gstatic.com/generate_204"
                DispatchQueue.global(qos: .utility).async {
                    _ = self.apiRequest(method: "GET", path: path, body: nil, timeout: 3.5)
                    groupSync.leave()
                }
            }
            groupSync.wait()
            DispatchQueue.main.async {
                self.isTestingDelays = false
                self.statusMessage = ""
            }
            self.probeAndSyncAPI()
        }
    }

    func toggleSystemProxy() {
        let nextEnabled = !systemProxy.isAnyEnabled
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let service = Self.activeNetworkServiceName() else {
                DispatchQueue.main.async { self.statusMessage = "未找到活动网络接口" }
                return
            }
            let stateArg = nextEnabled ? "on" : "off"
            _ = Self.runCommand("/usr/sbin/networksetup", ["-setwebproxystate", service, stateArg])
            _ = Self.runCommand("/usr/sbin/networksetup", ["-setsecurewebproxystate", service, stateArg])
            _ = Self.runCommand("/usr/sbin/networksetup", ["-setsocksfirewallproxystate", service, stateArg])
            let updated = Self.readSystemProxy()
            DispatchQueue.main.async {
                self.systemProxy = updated
                self.statusMessage = ""
            }
        }
    }

    // MARK: - API Discovery & Sync

    private func candidateEndpoints() -> [(endpoint: String, secret: String)] {
        var list: [(String, String)] = []
        let trimmedCustom = customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCustom.isEmpty {
            let normalized = trimmedCustom.hasPrefix("http://") || trimmedCustom.hasPrefix("https://")
                ? trimmedCustom
                : "http://\(trimmedCustom)"
            list.append((normalized, customSecret))
        }
        for path in Self.knownConfigPaths {
            let expanded = (path as NSString).expandingTildeInPath
            if let content = try? String(contentsOfFile: expanded, encoding: .utf8) {
                let parsed = ClashConfigParser.extractControllerAndSecret(from: content)
                if let ep = parsed.endpoint {
                    list.append((ep, parsed.secret ?? customSecret))
                }
            }
        }
        for port in [9097, 9090, 9091, 9099] {
            list.append(("http://127.0.0.1:\(port)", customSecret))
        }
        var seen = Set<String>()
        return list.filter { seen.insert($0.0).inserted }
    }

    private func probeAndSyncAPI() {
        var matchedUnix: String? = nil
        var matchedEndpoint: String? = nil
        var matchedSecret: String = ""
        var configsJSON: [String: Any]? = nil

        // 1. Try previously active or well-known Unix Domain Sockets (Clash Verge Rev default)
        let unixCandidates = ([activeUnixSocketPath].compactMap { $0 } + Self.knownUnixSocketPaths)
        var seenUnix = Set<String>()
        for sockPath in unixCandidates where seenUnix.insert(sockPath).inserted {
            guard FileManager.default.fileExists(atPath: sockPath) else { continue }
            if let data = Self.unixSocketHTTPRequest(socketPath: sockPath, method: "GET", path: "/configs", secret: customSecret, body: nil, timeout: 1.0),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                matchedUnix = sockPath
                matchedSecret = customSecret
                configsJSON = json
                break
            }
        }

        // 2. Fallback to loopback TCP endpoints
        if configsJSON == nil {
            if !activeEndpoint.isEmpty,
               let data = apiRequest(base: activeEndpoint, secret: resolvedSecret, method: "GET", path: "/configs", body: nil, timeout: 1.0),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                matchedEndpoint = activeEndpoint
                matchedSecret = resolvedSecret
                configsJSON = json
            } else {
                for candidate in candidateEndpoints() {
                    guard let url = URL(string: candidate.endpoint),
                          let host = url.host,
                          host == "127.0.0.1" || host == "localhost" || host == "::1" else { continue }
                    if let data = apiRequest(base: candidate.endpoint, secret: candidate.secret, method: "GET", path: "/configs", body: nil, timeout: 0.6),
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        matchedEndpoint = candidate.endpoint
                        matchedSecret = candidate.secret
                        configsJSON = json
                        break
                    }
                }
            }
        }

        guard let cfg = configsJSON else {
            DispatchQueue.main.async {
                self.apiConnected = false
                self.activeEndpoint = ""
                self.activeUnixSocketPath = nil
                self.groups = []
            }
            return
        }

        activeUnixSocketPath = matchedUnix
        activeEndpoint = matchedEndpoint ?? (matchedUnix.map { "unix://\($0)" } ?? "")
        resolvedSecret = matchedSecret

        let modeStr = (cfg["mode"] as? String ?? "rule").lowercased()
        let parsedMode = ProxyRunMode(rawValue: modeStr) ?? .rule
        let tunDict = cfg["tun"] as? [String: Any]
        let parsedTun = (tunDict?["enable"] as? Bool) ?? false

        var parsedGroups: [ProxyGroupItem] = []
        if let pData = apiRequest(method: "GET", path: "/proxies", body: nil, timeout: 1.5),
           let root = try? JSONSerialization.jsonObject(with: pData) as? [String: Any],
           let proxies = root["proxies"] as? [String: [String: Any]] {
            // Preserve the exact config-file group order from GLOBAL.all (matches Clash Verge UI)
            let globalOrder = (proxies["GLOBAL"]?["all"] as? [String]) ?? []
            var orderIndex: [String: Int] = [:]
            for (idx, name) in globalOrder.enumerated() where orderIndex[name] == nil {
                orderIndex[name] = idx
            }

            for (groupName, dict) in proxies {
                let type = (dict["type"] as? String) ?? ""
                guard type == "Selector",
                      let allNames = dict["all"] as? [String],
                      !allNames.isEmpty else { continue }
                let now = (dict["now"] as? String) ?? ""
                let nodes: [ProxyNodeItem] = allNames.map { nodeName in
                    let nDict = proxies[nodeName]
                    let nType = (nDict?["type"] as? String) ?? ""
                    let history = nDict?["history"] as? [[String: Any]]
                    let lastDelay = history?.last?["delay"] as? Int
                    return ProxyNodeItem(
                        name: nodeName,
                        type: nType,
                        delayMs: (lastDelay ?? 0) > 0 ? lastDelay : nil,
                        isSelected: nodeName == now
                    )
                }
                parsedGroups.append(ProxyGroupItem(name: groupName, current: now, nodes: nodes))
            }
            parsedGroups.sort { lhs, rhs in
                if lhs.name == "GLOBAL" { return false }
                if rhs.name == "GLOBAL" { return true }
                let li = orderIndex[lhs.name] ?? Int.max
                let ri = orderIndex[rhs.name] ?? Int.max
                if li != ri { return li < ri }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }

        let endpointDisplay = activeEndpoint
        DispatchQueue.main.async {
            self.apiConnected = true
            self.activeEndpoint = endpointDisplay
            self.mode = parsedMode
            self.tunEnabled = parsedTun
            self.groups = parsedGroups
            if self.selectedGroupName.isEmpty || !parsedGroups.contains(where: { $0.name == self.selectedGroupName }) {
                self.selectedGroupName = parsedGroups.first?.name ?? ""
            }
        }
    }

    private func apiRequest(method: String, path: String, body: [String: Any]?, timeout: TimeInterval = 2.0) -> Data? {
        if let sockPath = activeUnixSocketPath {
            return Self.unixSocketHTTPRequest(socketPath: sockPath, method: method, path: path, secret: resolvedSecret, body: body, timeout: timeout)
        }
        return apiRequest(base: activeEndpoint, secret: resolvedSecret, method: method, path: path, body: body, timeout: timeout)
    }

    /// Minimal native POSIX AF_UNIX HTTP/1.1 client for Clash Verge / Mihomo Unix Domain Sockets.
    private static func unixSocketHTTPRequest(
        socketPath: String,
        method: String,
        path: String,
        secret: String,
        body: [String: Any]?,
        timeout: TimeInterval
    ) -> Data? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var tv = timeval(tv_sec: Int(max(1, ceil(timeout))), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in pathBytes.enumerated() { raw[i] = b }
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else { return nil }

        let bodyData: Data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        var header = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n"
        if !secret.isEmpty { header += "Authorization: Bearer \(secret)\r\n" }
        if !bodyData.isEmpty {
            header += "Content-Type: application/json\r\nContent-Length: \(bodyData.count)\r\n"
        }
        header += "\r\n"

        var payload = Data(header.utf8)
        payload.append(bodyData)

        let sentAll = payload.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < payload.count {
                let n = send(fd, base.advanced(by: offset), payload.count - offset, 0)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        guard sentAll else { return nil }

        var response = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            response.append(buf, count: n)
        }
        guard let sep = response.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerText = String(data: response[..<sep.lowerBound], encoding: .utf8) ?? ""
        let firstLine = headerText.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, let code = Int(parts[1]), (200...299).contains(code) else { return nil }

        let rawBody = response[sep.upperBound...]
        if headerText.lowercased().contains("transfer-encoding: chunked") {
            return decodeChunked(Data(rawBody))
        }
        return Data(rawBody)
    }

    private static func decodeChunked(_ data: Data) -> Data {
        var out = Data()
        var idx = data.startIndex
        let crlf = Data("\r\n".utf8)
        while idx < data.endIndex {
            guard let lineEnd = data.range(of: crlf, in: idx..<data.endIndex) else { break }
            let lenStr = String(data: data[idx..<lineEnd.lowerBound], encoding: .utf8)?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let chunkLen = Int(lenStr, radix: 16), chunkLen > 0 else { break }
            let chunkStart = lineEnd.upperBound
            let chunkEnd = min(data.endIndex, chunkStart + chunkLen)
            out.append(data[chunkStart..<chunkEnd])
            idx = min(data.endIndex, chunkEnd + 2)
        }
        return out
    }

    private func apiRequest(base: String, secret: String, method: String, path: String, body: [String: Any]?, timeout: TimeInterval) -> Data? {
        guard !base.isEmpty, let url = URL(string: base + path) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let sem = DispatchSemaphore(value: 0)
        var result: Data? = nil
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                result = data ?? Data()
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + timeout + 0.2)
        return result
    }

    // MARK: - System Proxy & Client Detection

    private static func readSystemProxy() -> SystemProxySnapshot {
        guard let dict = SCDynamicStoreCopyProxies(nil) as? [String: Any] else {
            return SystemProxySnapshot()
        }
        let httpOn = (dict[kSCPropNetProxiesHTTPEnable as String] as? Int ?? 0) != 0
        let httpsOn = (dict[kSCPropNetProxiesHTTPSEnable as String] as? Int ?? 0) != 0
        let socksOn = (dict[kSCPropNetProxiesSOCKSEnable as String] as? Int ?? 0) != 0

        var host = ""
        var port = 0
        if httpOn {
            host = (dict[kSCPropNetProxiesHTTPProxy as String] as? String) ?? ""
            port = (dict[kSCPropNetProxiesHTTPPort as String] as? Int) ?? 0
        } else if httpsOn {
            host = (dict[kSCPropNetProxiesHTTPSProxy as String] as? String) ?? ""
            port = (dict[kSCPropNetProxiesHTTPSPort as String] as? Int) ?? 0
        } else if socksOn {
            host = (dict[kSCPropNetProxiesSOCKSProxy as String] as? String) ?? ""
            port = (dict[kSCPropNetProxiesSOCKSPort as String] as? Int) ?? 0
        }
        return SystemProxySnapshot(httpEnabled: httpOn, httpsEnabled: httpsOn, socksEnabled: socksOn, host: host, port: port)
    }

    private static func detectRunningClient() -> (String?, String?) {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for client in knownClients where running.contains(client.bundleID) {
            return (client.name, client.bundleID)
        }
        return (nil, nil)
    }

    private static func activeNetworkServiceName() -> String? {
        guard let out = runCommand("/usr/sbin/networksetup", ["-listallnetworkservices"]) else { return nil }
        let lines = out.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        for preferred in ["Wi-Fi", "Ethernet", "USB 10/100/1000 LAN"] {
            if lines.contains(preferred) { return preferred }
        }
        return lines.first { !$0.isEmpty && !$0.hasPrefix("*") && !$0.contains("asterisk") }
    }

    private static func runCommand(_ path: String, _ args: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
