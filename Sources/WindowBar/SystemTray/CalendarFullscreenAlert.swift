import Cocoa
import SwiftUI

/// Multi-screen frosted-glass fullscreen reminder overlay (inspired by Calendr's EventFullScreenWindow).
final class CalendarFullscreenAlertController {
    static let shared = CalendarFullscreenAlertController()

    private var windows: [NSWindow] = []
    private var keyMonitor: Any?

    private init() {}

    func show(event: CalendarEventItem) {
        DispatchQueue.main.async { [weak self] in
            self?.presentOnAllScreens(event: event)
        }
    }

    func dismiss() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let monitor = self.keyMonitor {
                NSEvent.removeMonitor(monitor)
                self.keyMonitor = nil
            }
            for w in self.windows {
                w.orderOut(nil)
            }
            self.windows.removeAll()
        }
    }

    private func presentOnAllScreens(event: CalendarEventItem) {
        dismiss()

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        for screen in screens {
            let panel = FullscreenAlertWindow(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .screenSaver
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.appearance = GlassMaterialSettings.shared.appearanceMode.nsAppearance

            let root = NSVisualEffectView(frame: NSRect(origin: .zero, size: screen.frame.size))
            root.autoresizingMask = [.width, .height]
            root.material = .fullScreenUI
            root.blendingMode = .behindWindow
            root.state = .active

            let swiftUIView = CalendarFullscreenAlertView(
                event: event,
                onJoin: { [weak self] url in
                    NSWorkspace.shared.open(url)
                    self?.dismiss()
                },
                onCopyLink: { url in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                },
                onSnooze: { [weak self] in
                    CalendarDataManager.shared.snoozeEvent(event, minutes: 5)
                    self?.dismiss()
                },
                onDismiss: { [weak self] in
                    self?.dismiss()
                }
            )
            let hosting = NSHostingView(rootView: swiftUIView)
            hosting.frame = root.bounds
            hosting.autoresizingMask = [.width, .height]
            root.addSubview(hosting)

            panel.contentView = root
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            if screen == NSScreen.main {
                panel.makeKey()
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                panel.animator().alphaValue = 1
            }
            windows.append(panel)
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            if ev.keyCode == 53 { // Escape
                self?.dismiss()
                return nil
            }
            return ev
        }
    }
}

private final class FullscreenAlertWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct CalendarFullscreenAlertView: View {
    let event: CalendarEventItem
    let onJoin: (URL) -> Void
    let onCopyLink: (URL) -> Void
    let onSnooze: () -> Void
    let onDismiss: () -> Void

    @State private var copied = false

    private var statusText: String {
        let diff = event.startDate.timeIntervalSinceNow
        if diff <= 0 { return "正在进行" }
        let mins = max(1, Int(ceil(diff / 60)))
        return "\(mins) 分钟后开始"
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.32).ignoresSafeArea()

            VStack(spacing: 20) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color(nsColor: event.color))
                        .frame(width: 10, height: 10)
                    Text(event.calendarTitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                    Text("·")
                        .foregroundColor(.secondary)
                    Text(statusText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(PanelPalette.ink)
                }

                Text(event.title)
                    .font(.system(size: 32, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .frame(maxWidth: 560)

                Text(event.timeLabel)
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.secondary)

                if let loc = event.location, !loc.isEmpty {
                    Label(loc, systemImage: "mappin.and.ellipse")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 480)
                }

                HStack(spacing: 12) {
                    if let link = event.meetingLink {
                        Button {
                            onJoin(link.url)
                        } label: {
                            Label("立即加入 \(link.provider)", systemImage: link.sfSymbol)
                                .font(.system(size: 14, weight: .semibold))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        Button {
                            onCopyLink(link.url)
                            copied = true
                        } label: {
                            Label(copied ? "已复制" : "复制链接", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }

                    Button {
                        onSnooze()
                    } label: {
                        Label("5 分钟后再提醒", systemImage: "clock.arrow.circlepath")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button {
                        onDismiss()
                    } label: {
                        Text("忽略 (Esc)")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 36)
            .background(
                GlobalGlassBackgroundView(cornerRadius: 22)
                    .shadow(color: .black.opacity(0.28), radius: 30, y: 12)
            )
        }
    }
}
