import AppKit
import ApplicationServices

/// Full-screen black overlay for wiping the display and keyboard.
/// When Accessibility is granted, temporarily swallows key events; holding Esc
/// for ~0.8s (or double-clicking the screen) exits immediately.
@MainActor
final class CleaningOverlay {
    private var windows: [NSWindow] = []
    private var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var keyMonitor: Any?
    private var escStart: TimeInterval?
    private var escTimer: Timer?
    private(set) var isActive = false

    deinit {
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let eventTap { CGEvent.tapEnable(tap: eventTap, enable: false) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    func start() {
        guard !isActive else { return }
        isActive = true
        let lockingKeys = AXIsProcessTrusted()
        for screen in NSScreen.screens {
            let win = CleaningWindow(screen: screen, lockingKeys: lockingKeys) { [weak self] in
                self?.stop()
            }
            win.makeKeyAndOrderFront(nil)
            windows.append(win)
        }
        NSApp.activate()
        if lockingKeys {
            installEventTap()
        } else {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 { self?.stop(); return nil }
                return event
            }
        }
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        escStart = nil
        escTimer?.invalidate()
        escTimer = nil
        if let tapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes)
            self.tapSource = nil
        }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            self.eventTap = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        for win in windows { win.orderOut(nil) }
        windows.removeAll()
    }

    private func installEventTap() {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
        let ref = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let overlay = Unmanaged<CleaningOverlay>.fromOpaque(userInfo).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MainActor.assumeIsolated {
                        if let tap = overlay.eventTap, overlay.isActive {
                            CGEvent.tapEnable(tap: tap, enable: true)
                        }
                    }
                    return Unmanaged.passUnretained(event)
                }
                let code = event.getIntegerValueField(.keyboardEventKeycode)
                if code == 53 {
                    MainActor.assumeIsolated {
                        if type == .keyDown { overlay.handleEscDown() }
                        else if type == .keyUp { overlay.handleEscUp() }
                    }
                }
                return nil
            },
            userInfo: ref
        ) else { return }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        tapSource = source
    }

    private func handleEscDown() {
        guard escStart == nil else { return }
        escStart = ProcessInfo.processInfo.systemUptime
        escTimer?.invalidate()
        escTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.escStart != nil else { return }
                self.stop()
            }
        }
    }

    private func handleEscUp() {
        escStart = nil
        escTimer?.invalidate()
        escTimer = nil
    }
}

private final class CleaningWindow: NSPanel {
    private let onExit: () -> Void
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(screen: NSScreen, lockingKeys: Bool, onExit: @escaping () -> Void) {
        self.onExit = onExit
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = true
        backgroundColor = .black
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = CleaningView(frame: CGRect(origin: .zero, size: screen.frame.size),
                                hint: lockingKeys ? "清洁模式 · 键盘已锁定\n长按 Esc 或双击屏幕退出" : "清洁模式\n按 Esc 或双击屏幕退出",
                                onExit: onExit)
        contentView = view
    }

    override func cancelOperation(_ sender: Any?) { onExit() }
}

private final class CleaningView: NSView {
    private let onExit: () -> Void

    init(frame: NSRect, hint: String, onExit: @escaping () -> Void) {
        self.onExit = onExit
        super.init(frame: frame)
        let label = NSTextField(wrappingLabelWithString: hint)
        label.alignment = .center
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.32)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 360)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 { onExit() }
    }
}
