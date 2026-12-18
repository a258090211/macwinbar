import AppKit

@main @MainActor
struct SettingsSmoke {
    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        if let icon = NSImage(contentsOfFile: "build/WindowBar.app/Contents/Resources/WindowBar.icns") {
            NSApp.applicationIconImage = icon
        }
        let settings = SettingsWindow()
        guard let screen = NSScreen.screens.first else { throw CocoaError(.featureUnsupported) }
        let display = Display(frame: screen.frame, visible: screen.visibleFrame.insetBy(dx: 20, dy: 85),
                              primaryTop: screen.frame.maxY)
        let bar = TaskbarPanel.make(display: display)
        let notice = GroupNotice()
        defer { settings.orderOut(nil); bar.orderOut(nil); notice.dismiss() }
        func fixture(_ name: String, _ path: String) -> SettingsState.Item {
            .init(id: URL(fileURLWithPath: path), name: name, icon: NSWorkspace.shared.icon(forFile: path))
        }
        guard let version = NSDictionary(contentsOfFile: "Support/Info.plist")?["CFBundleShortVersionString"] as? String
        else { throw CocoaError(.propertyListReadCorrupt) }
        settings.model.state = SettingsState(
            pins: [fixture("访达", "/System/Library/CoreServices/Finder.app"), fixture("Safari 浏览器", "/Applications/Safari.app"),
                   fixture("设计资料", "/Library")],
            drawer: [fixture("计算器", "/System/Applications/Calculator.app")],
            trusted: true, thumbnails: true, automaticUpdates: true, canCheck: true, version: version)
        settings.appearance = NSAppearance(named: .aqua)
        settings.setContentSize(NSSize(width: 716, height: 536))
        settings.center()
        if CommandLine.arguments.contains("--preview") {
            NSApp.finishLaunching()
            settings.show()
            let end = Date(timeIntervalSinceNow: 0.35)
            while let event = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
                if Date() >= end { break }
            }
        } else { settings.orderFrontRegardless() }
        for (i, page) in SettingsPage.allCases.enumerated() {
            settings.model.page = page
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            precondition(settings.isVisible && screen.visibleFrame.contains(settings.frame))
            try capturePanel(settings, named: "settings-\(i)", radius: 8)
        }
        settings.model.page = .bar
        settings.model.state.compact = true
        settings.appearance = NSAppearance(named: .darkAqua)
        settings.setContentSize(NSSize(width: 660, height: 460))
        try capturePanel(settings, named: "settings-dark", radius: 8)
        settings.orderOut(nil)
        bar.orderFrontRegardless()
        notice.appearance = NSAppearance(named: .aqua)
        notice.present("创建窗口组 · 2 扇", on: bar, preview: true)
        precondition(notice.isVisible && notice.ignoresMouseEvents && !notice.canBecomeKey)
        try capturePanel(notice, named: "group-hint", radius: 22)
        var undos = 0
        notice.present("已创建窗口组", on: bar) { undos += 1 }
        try capturePanel(notice, named: "group-done", radius: 22)
        precondition(!notice.ignoresMouseEvents && notice.frame.minY > bar.frame.maxY)
        func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
        let button = descendants(notice.contentView!).compactMap { $0 as? NSButton }.first { $0.title == "撤销" }
        button?.performClick(nil)
        precondition(undos == 1 && !notice.isVisible)
        notice.appearance = NSAppearance(named: .darkAqua)
        notice.present("已移出，2 扇窗口回到应用抽屉", on: bar) { undos += 1 }
        try capturePanel(notice, named: "group-dark", radius: 22)
        notice.present("窗口暂不可用，已重新检查", on: bar)
        precondition(notice.ignoresMouseEvents && button?.isHidden == true)
        try capturePanel(notice, named: "group-info", radius: 22)
        notice.dismiss()
        if CommandLine.arguments.contains("--preview") {
            let snap = SnapBar()
            let layout = SnapBarLayout(on: display)
            snap.present(layout, selected: layout.tiles.first?.zone)
            try capturePanel(snap, named: "snap-surface", radius: 20)
            snap.orderOut(nil)
            let split = SplitNotice()
            split.present(in: display.visible)
            try capturePanel(split, named: "split-notice", radius: 14)
            split.dismiss()
        }
        print("PASS settings pages, appearance, drag hints, receipt, undo and warning")
    }
}
