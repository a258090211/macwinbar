import AppKit

/// Preview the real floating panel over an opaque, synthetic background.
final class Backdrop: NSView {
    var dark = false
    override func draw(_ dirtyRect: NSRect) {
        if CommandLine.arguments.contains("testdetail") {
            let colors: [NSColor] = [.systemIndigo, .systemBlue, .systemCyan, .systemMint, .systemOrange, .systemPink, .systemPurple, .systemIndigo]
            NSGradient(colors: colors)?.draw(in: bounds, angle: 12)
            for i in 0...16 {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: CGFloat(i)*80 - 185, y: -5))
                path.line(to: NSPoint(x: CGFloat(i)*80 + 24, y: bounds.height+5))
                path.lineWidth = CGFloat(i%3 + 1)*2
                NSColor.white.withAlphaComponent(0.7).setStroke()
                path.stroke()
            }
            for i in [1,4,6,9,13] {
                let attrs: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize: 13),.foregroundColor:NSColor.black]
                ("Taskbar text" as NSString).draw(at: CGPoint(x:i*65,y:50),withAttributes:attrs)
            }
            return
        }
        let colors: [UInt32] = dark ? [0x161632, 0x143883, 0x006685, 0x33316b, 0x5e2858]
                                    : [0x6578e3, 0x0f99ee, 0x22c8db, 0x66c7cd, 0xff997f, 0xb87fef]
        let palette = colors.map { value in
            NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        NSGradient(colors: palette)?.draw(in: bounds, angle: 12)
        // Varying edge detail makes the effect of the material visible in a static preview.
        let w = bounds.width, h = bounds.height
        for i in 0..<4 {
            let y = CGFloat(i) * h * 0.15
            let path = NSBezierPath()
            path.move(to: .zero)
            path.line(to: CGPoint(x: 0, y: h * 0.42 + y))
            path.curve(to: CGPoint(x: w, y: h * 1.4 - y),
                       controlPoint1: CGPoint(x: w * 0.43, y: y - h * 1.4),
                       controlPoint2: CGPoint(x: w * 0.49, y: h * 1.55 - y))
            path.line(to: CGPoint(x: w, y: 0))
            path.close()
            let color: NSColor = i.isMultiple(of: 2) ? .systemBlue : .white
            NSGradient(starting: color.withAlphaComponent(0.03),
                       ending: color.withAlphaComponent(dark ? 0.10 : 0.23))?.draw(in: path, angle: 78)
        }
    }
}

@main
struct Preview {
    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let args = CommandLine.arguments
        let width = CGFloat(Int(args[1])!)
        let compact = args.contains("small")
        let pad = args.contains("launchpad")
        let tray = args.contains("drawer")
        let height: CGFloat = pad ? 616 : tray ? 352 : compact ? 94 : 116
        guard let screen = NSScreen.screens.first else { exit(2) }
        let target = CGRect(x: floor(screen.frame.midX - width/2), y: 168, width: width, height: height)
        guard screen.frame.contains(target) else { exit(2) }
        let window = NSWindow(contentRect: target, styleMask: .borderless, backing: .buffered, defer: false)
        let background = Backdrop(frame: CGRect(origin: .zero, size: target.size))
        background.dark = args[2] == "dark"
        window.contentView = background
        window.hasShadow = false
        window.isOpaque = true
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: background.dark ? .darkAqua : .aqua)
        let suite = "local.windowbar.preview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }
        let launcher = Launcher(defaults: defaults)
        let ids = ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal", "com.apple.Notes",
                   "com.apple.Preview", "com.apple.dt.Xcode", "com.apple.mail", "com.apple.iCal"]
        let urls = ids.map { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
            ?? URL(fileURLWithPath: "/System/Applications/Calendar.app") }
        let pins = urls.prefix(2).map { BarItem(id: .pin($0), title: "", icon: launcher.icon($0)) }
        let docs: [(Int, String)] = [(0,"设计素材"),(1,"Swift 文档"),(5,"Xcode + 终端"),(3,"本周计划"),
                                    (4,"项目提案.pdf"),(6,"收件箱"),(7,"十二月"),(1,"新标签页")]
        var tasks = docs.enumerated().map { index, entry in
            BarItem(id: .task(UUID()), title: entry.1, icon: launcher.icon(urls[entry.0]),
                    active: index == 1, minimized: index == 4, applications: [urls[entry.0]])
        }
        tasks[2].members = [5,2,1].map { launcher.icon(urls[$0]) }
        tasks[2].applications = [5,2,1].map { urls[$0] }
        tasks[3].badge = "8"
        tasks[5].badge = "25"
        let permission = args.contains("permission")
        let count = args.contains("all") ? tasks.count : 5
        var items = Array(tasks.prefix(count))
        let inputs = items.indices.compactMap { i -> WindowLabels.Input? in
            guard !items[i].isFolder, case let .task(id) = items[i].id else { return nil }
            let app = docs[i].0
            return .init(id: id, application: ids[app], name: launcher.name(urls[app]), title: items[i].title, display: 0)
        }
        var labels = WindowLabels()
        let mode: TitleMode = args.contains("always") ? .always : args.contains("initials") ? .iconOnly : .automatic
        let captions = labels.resolve(inputs, mode: mode, now: 0)
        for i in items.indices {
            if case let .task(id) = items[i].id { items[i].caption = captions[id] ?? .icon }
        }
        let clock = BarItem(id: .clock, title: "10:26")
        let h: CGFloat = compact ? 44 : 54
        let visible = target.insetBy(dx: 0, dy: (pad || tray) ? 10 : (height-h)/2 - (compact ? 6 : 8))
        let sample = Display(compact: compact, frame: screen.frame, visible: visible, primaryTop: screen.frame.maxY)
        let floating = TaskbarPanel.make(display: sample)
        floating.render(pins: pins, tasks: items, needsPermission: permission, clock: clock, compact: compact)
        let strip = floating.strip
        window.level = .init(rawValue: NSWindow.Level.floating.rawValue - 1)
        floating.level = .floating
        floating.appearance = window.appearance
        floating.ignoresMouseEvents = true
        let launchpad = Launchpad(launcher: launcher)
        window.orderFrontRegardless()
        floating.orderFrontRegardless()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.22))
        if pad {
            let demo = [0, 1, 3, 7, 6, 2].map { i in
                Launcher.Entry(url: urls[i], name: launcher.name(urls[i]), running: [0, 1, 3].contains(i))
            }
            let entries = demo + launcher.applications(running: []).filter { entry in
                entry.url.path.hasPrefix("/System/Applications/") && !demo.contains { $0.url.path == entry.url.path }
            }
            defaults.set(demo.map { $0.url.path }, forKey: "launchpadFavorites")
            launchpad.appearance = window.appearance
            launchpad.toggle(from: floating, button: strip, entries: entries)
            if args.contains("search") {
                func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
                let field = descendants(launchpad.contentView!).compactMap { $0 as? NSSearchField }.first!
                field.stringValue = "js"
                launchpad.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            }
        }
        let drawer = Drawer()
        if tray {
            let sample = [(2, "终端", "本地会话"), (6, "邮件", "收件箱"), (7, "日历", "十二月")]
            let rows = sample.map { i, app, document in
                DrawerEntry(url: urls[i], task: nil, title: document, detail: app, image: launcher.icon(urls[i]),
                            badge: i == 6 ? "25" : nil)
            }
            let button = strip.subviews.compactMap { $0 as? BarButton }.first(where: { $0.item.id == .drawer })!
            drawer.appearance = window.appearance
            drawer.toggle(from: floating, at: button, entries: rows)
        }
        let join = SplitJoinButton()
        if args.contains("join") {
            join.ignoresMouseEvents = true
            join.present(on: sample, bar: floating.frame, count: 3, extending: false)
        }
        if args.contains("hover") {
            strip.subviews.compactMap { $0 as? BarButton }.first(where: { $0.item.isFolder })?.hovering = true
        }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        guard window.isVisible && floating.isVisible && target == window.frame else { exit(2) }
        let region = "\(Int(target.minX)),\(Int(screen.frame.maxY-target.maxY)),\(Int(target.width)),\(Int(target.height))"
        capture.arguments = ["-x","-R",region,args[3]]
        try capture.run()
        capture.waitUntilExit()
        join.orderOut(nil)
        launchpad.dismiss()
        drawer.dismiss()
        window.orderOut(nil)
        if capture.terminationStatus != 0 { exit(1) }
    }
}
