import Foundation

enum SplitSide: Equatable {
    case left, right

    var opposite: Self { self == .left ? .right : .left }
    var name: String { self == .left ? "左" : "右" }
}

struct SplitLayout: Equatable {
    let area: CGRect
    let boundary: CGFloat

    init(area: CGRect, boundary: CGFloat? = nil, leftMin: CGFloat = 1, rightMin: CGFloat = 1) {
        self.area = area
        let middle = floor(area.midX)
        self.boundary = min(area.maxX - rightMin, max(area.minX + leftMin, (boundary ?? middle).rounded()))
    }

    subscript(side: SplitSide) -> CGRect {
        var rect = area
        if side == .left { rect.size.width = boundary - area.minX }
        else { rect.origin.x = boundary; rect.size.width = area.maxX - boundary }
        return rect
    }

    var percent: Int { Int((100 * (boundary - area.minX) / area.width).rounded()) }

    // WindowServer and AX may round a Retina frame on opposite sides of a point.
    static func close(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance && abs(lhs.minY - rhs.minY) <= tolerance &&
        abs(lhs.maxX - rhs.maxX) <= tolerance && abs(lhs.maxY - rhs.maxY) <= tolerance
    }

    static func detached(_ original: CGSize, at point: CGPoint, grab: CGPoint, in area: CGRect) -> CGRect {
        let w = min(area.width, original.width), h = min(area.height, original.height)
        let x = min(area.maxX - w, max(area.minX, point.x - w * grab.x))
        let y = min(area.maxY - h, max(area.minY, point.y - grab.y))
        return CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h)
    }
}

/// All gesture and layout coordinates use AX's primary-display top-left origin.
struct EdgeDrag {
    let start: CGPoint
    let original: CGRect
    private var candidate: Edge?
    private var since: TimeInterval = 0

    struct Edge: Equatable {
        let screen: UInt32
        let side: SplitSide
    }

    init(start: CGPoint, frame: CGRect) {
        self.start = start
        original = frame
    }

    var grab: CGPoint {
        CGPoint(x: min(1, max(0, (start.x - original.minX) / original.width)),
                y: max(0, start.y - original.minY))
    }

    func moved(to current: CGRect, pointer: CGPoint) -> Bool {
        let dx = current.minX - original.minX, dy = current.minY - original.minY
        // Real movement is required. A pointer drag alone can be text selection,
        // a file drag or a resize. WindowServer may lag a fast pointer slightly.
        guard hypot(dx, dy) >= 6, abs(current.width - original.width) < 3,
              abs(current.height - original.height) < 3 else { return false }
        let px = pointer.x - start.x, py = pointer.y - start.y
        return hypot(px, py) >= 6 && dx * px + dy * py > 0
    }

    mutating func update(_ point: CGPoint, screens: [Display], now: TimeInterval) -> Edge? {
        guard let screen = screens.first(where: { $0.flipped($0.frame).contains(point) }) else {
            candidate = nil
            return nil
        }
        let frame = screen.flipped(screen.frame)
        let work = screen.workArea
        let side: SplitSide = point.x < frame.midX ? .left : .right
        let edge = Edge(screen: screen.screenID, side: side)
        // A title bar at the top of the usable area can be only 16 pt
        // below the menu. Keep the menu and the actual screen corners free.
        // Once armed, tolerate a small inward motion during mouse-up.
        let distance = min(point.x - frame.minX, frame.maxX - point.x)
        let across = CGPoint(x: side == .left ? frame.minX - 1 : frame.maxX + 1, y: point.y)
        let seam = screens.contains(where: { $0.flipped($0.frame).contains(across) })
        let armed = candidate == edge && (!seam || now - since >= 0.24)
        guard point.y >= max(frame.minY + 8, work.minY + 4), point.y < work.maxY - 20,
              distance <= (armed ? 32 : 12) else {
            candidate = nil
            return nil
        }
        if candidate != edge { candidate = edge; since = now }
        if seam && now - since < 0.24 { return nil }
        return edge
    }

    static func nativeHalf(_ rect: CGRect, on display: Display, side: SplitSide) -> Bool {
        // Accept the optional system tile margin. Quarter tiles must never offer a partner.
        let half = SplitLayout(area: display.flipped(display.visible))[side]
        return SplitLayout.close(rect, half, tolerance: 32)
    }
}

struct SplitPair {
    let id = UUID()
    let screen: UInt32
    let left: UUID
    let right: UUID
    let beforeLeft: CGRect
    let beforeRight: CGRect
    var layout: SplitLayout
    var leftMin: CGFloat = 1
    var rightMin: CGFloat = 1

    var members: [UUID] { [left, right] }
    func before(_ key: UUID) -> CGRect { key == left ? beforeLeft : beforeRight }

    func resized(to boundary: CGFloat?) -> SplitLayout {
        SplitLayout(area: layout.area, boundary: boundary, leftMin: leftMin, rightMin: rightMin)
    }
}
