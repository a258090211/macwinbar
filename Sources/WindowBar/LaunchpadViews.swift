import AppKit

final class LaunchSurface: NSView {
    override var isFlipped: Bool { true }
    var drop: ((CGPoint, Bool) -> Bool)?
    var exit: (() -> Void)?
    var divider: CGFloat? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        if #available(macOS 26, *) {
            Glass.drawSurface(in: bounds, radius: Glass.launchpadRadius, native: true)
        } else {
            Glass.drawSurface(in: bounds, radius: Glass.launchpadRadius)
        }
        if let divider {
            NSColor.separatorColor.setFill()
            CGRect(x: 24, y: divider, width: bounds.width - 48, height: 0.5).fill()
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource is AppTile else { return [] }
        return drop?(convert(sender.draggingLocation, from: nil), false) == true ? .move : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { exit?() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard sender.draggingSource is AppTile else { return false }
        return drop?(convert(sender.draggingLocation, from: nil), true) ?? false
    }
}

final class AppTile: NSButton, NSDraggingSource {
    var launch: (() -> Void)?
    var context: ((NSView) -> Void)?
    var beginDrag: (() -> Void)?
    var endDrag: ((NSDragOperation) -> Void)?
    var entry: Launcher.Entry?
    var selected = false { didSet { if oldValue != selected { needsDisplay = true } } }
    var dim = false { didSet { if oldValue != dim { needsDisplay = true } } }
    private var start: CGPoint?
    var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        isBordered = false
        refusesFirstResponder = true
        focusRingType = .none
        target = self
        action = #selector(pressed)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func pressed() { launch?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func rightMouseDown(with event: NSEvent) { context?(self) }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
        start = event.locationInWindow
        isHighlighted = true
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        isHighlighted = false
        needsDisplay = true
        if bounds.contains(convert(event.locationInWindow, from: nil)) { pressed() }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let entry, let image,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 5 else { return }
        self.start = nil
        isHighlighted = false
        beginDrag?()
        let item = NSDraggingItem(pasteboardWriter: entry.url as NSURL)
        let mouse = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(CGRect(x: mouse.x-25, y: mouse.y-25, width: 50, height: 50), contents: image)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move] : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        endDrag?(operation)
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected || hovered || isHighlighted {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 1), xRadius: 10, yRadius: 10)
            (selected ? NSColor.controlAccentColor : .labelColor)
                .withAlphaComponent(isHighlighted ? 0.2 : selected ? 0.16 : 0.07).setFill()
            path.fill()
            if selected {
                NSColor.controlAccentColor.withAlphaComponent(0.55).setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        }
        let size: CGFloat = isHighlighted ? 54 : 60
        let box = CGRect(x: floor(bounds.midX - size/2), y: (isFlipped ? 32 : bounds.height-32) - size/2,
                         width: size, height: size)
        image?.draw(in: box, from: .zero, operation: .sourceOver, fraction: dim ? 0.35 : 1, respectFlipped: true,
                    hints: [.interpolation: NSImageInterpolation.high.rawValue])
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium),
                                                    .foregroundColor: dim ? NSColor.secondaryLabelColor : NSColor.labelColor,
                                                    .paragraphStyle: paragraph]
        let label = CGRect(x: 3, y: isFlipped ? 62 : bounds.height - 79, width: bounds.width - 6, height: 17)
        (title as NSString).draw(in: label, withAttributes: attrs)
        if entry?.running == true {
            NSColor.labelColor.withAlphaComponent(0.62).setFill()
            NSBezierPath(ovalIn: CGRect(x: bounds.midX - 2, y: isFlipped ? 80 : bounds.height - 84, width: 4, height: 4)).fill()
        }
    }
}

final class PageDot: NSButton {
    var current = false { didSet { if oldValue != current { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(current ? 0.85 : isHighlighted ? 0.55 : 0.25).setFill()
        let w: CGFloat = current ? 13 : 5
        NSBezierPath(roundedRect: CGRect(x: bounds.midX - w/2, y: bounds.midY - 2.5, width: w, height: 5),
                     xRadius: 2.5, yRadius: 2.5).fill()
    }
}
