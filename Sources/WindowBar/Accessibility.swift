import AppKit
import ApplicationServices

struct WindowControls: Equatable {
    var main = false
    var close = false
    var minimize = false
    var zoom = false
    var independent: Bool { minimize || (close && zoom) }
}

struct TrackedWindow: Equatable {
    let element: AXUIElement
    let pid: pid_t
    let title: String
    var frame: CGRect?
    let minimized: Bool
    let fullScreen: Bool
    var number: CGWindowID?
    var id = UUID()
    var available = true
    // An application entry has no AX window to move, minimize or close.
    var reopenApplication = false
    var controls = WindowControls()
}

struct WindowSnapshot: Equatable {
    var windows: [TrackedWindow]
    var focused: AXUIElement?
}

enum AX {
    static let windowTimeout: Float = 0.12

    static func setTimeout(_ element: AXUIElement, _ seconds: Float = windowTimeout) {
        AXUIElementSetMessagingTimeout(element, seconds)
    }

    static func app(_ pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.15)
        return element
    }

    static func get(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func child(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = get(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func bool(_ element: AXUIElement, _ name: String) -> Bool? {
        (get(element, name) as? NSNumber)?.boolValue
    }

    private static func decode<T>(_ value: Any?, _ type: AXValueType, into variable: inout T) -> Bool {
        guard let value, CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return false }
        return withUnsafeMutablePointer(to: &variable) {
            AXValueGetValue(value as! AXValue, type, $0)
        }
    }

    private static func rect(_ position: Any?, _ size: Any?) -> CGRect? {
        var p = CGPoint.zero
        var s = CGSize.zero
        guard decode(position, .cgPoint, into: &p), decode(size, .cgSize, into: &s),
              p.x.isFinite, p.y.isFinite, s.width.isFinite, s.height.isFinite,
              s.width > 0, s.height > 0 else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func frame(_ window: AXUIElement) -> CGRect? {
        rect(get(window, kAXPositionAttribute), get(window, kAXSizeAttribute))
    }

    private static let fields = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute,
        kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute, "AXFullScreen"
    ]
    private static let fieldsWithControls = fields + [
        kAXMainAttribute, kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute
    ]

    struct WindowInfo {
        let role: String
        let subrole: String?
        let title: String
        let frame: CGRect?
        let minimized: Bool?
        let fullScreen: Bool
        var controls = WindowControls()

        var isTask: Bool {
            guard role == kAXWindowRole else { return false }
            if minimized != true, let frame, frame.width < 32 || frame.height < 24 { return false }
            switch subrole {
            case kAXStandardWindowSubrole, kAXDialogSubrole: return true
            case nil, kAXUnknownSubrole:
                guard !title.isEmpty, let frame else { return false }
                return frame.width >= 150 && frame.height >= 80
            default: return false
            }
        }
    }

    private enum InfoResult { case ok(WindowInfo), skip, transient }

    private static func readInfo(_ window: AXUIElement, readControls: Bool) -> InfoResult {
        let attributes = readControls ? fieldsWithControls : fields
        var values: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(window, attributes as CFArray, [], &values)
        if status == .invalidUIElement || status == .noValue || status == .attributeUnsupported {
            return .skip
        }
        guard status == .success, let attrs = values as? [Any], attrs.count == attributes.count else {
            return .transient
        }
        guard let role = attrs[0] as? String else {
            var code: AXError = .success
            if decode(attrs[0], .axError, into: &code), code == .cannotComplete {
                return .transient
            }
            return .skip
        }
        var controls = WindowControls()
        if readControls {
            // Unsupported attributes are returned as AXValue errors, not buttons.
            func button(_ index: Int) -> Bool {
                CFGetTypeID(attrs[index] as CFTypeRef) == AXUIElementGetTypeID()
            }
            controls = WindowControls(main: (attrs[7] as? NSNumber)?.boolValue == true,
                                      close: button(8), minimize: button(9), zoom: button(10))
        }
        return .ok(WindowInfo(role: role, subrole: attrs[1] as? String,
                              title: (attrs[2] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                              frame: rect(attrs[3], attrs[4]), minimized: (attrs[5] as? NSNumber)?.boolValue,
                              fullScreen: (attrs[6] as? NSNumber)?.boolValue ?? false, controls: controls))
    }

    /// Read all fields in one message. A missing reply during an animation is not a closed window.
    static func info(_ window: AXUIElement, readControls: Bool = false) -> WindowInfo? {
        if case let .ok(info) = readInfo(window, readControls: readControls) { return info }
        return nil
    }

    static func snapshot(_ app: AXUIElement, pid: pid_t, readControls: Bool = false) -> WindowSnapshot? {
        guard let elements = get(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var windows: [TrackedWindow] = []
        for window in elements {
            setTimeout(window)
            let info: WindowInfo
            switch readInfo(window, readControls: readControls) {
            case let .ok(value): info = value
            case .skip: continue
            case .transient: return nil
            }
            guard info.isTask else { continue }
            windows.append(TrackedWindow(element: window, pid: pid, title: info.title, frame: info.frame,
                                         minimized: info.minimized ?? false, fullScreen: info.fullScreen,
                                         number: WindowServer.number(window), controls: info.controls))
        }
        return WindowSnapshot(windows: windows, focused: child(app, kAXFocusedWindowAttribute))
    }
}
