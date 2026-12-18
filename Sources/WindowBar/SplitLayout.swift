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
        let target = (boundary ?? middle).rounded()
        if leftMin + rightMin > area.width {
            self.boundary = min(area.maxX, max(area.minX, target))
        } else {
            self.boundary = min(area.maxX - rightMin, max(area.minX + leftMin, target))
        }
    }

    subscript(side: SplitSide) -> CGRect {
        var rect = area
        if side == .left { rect.size.width = boundary - area.minX }
        else { rect.origin.x = boundary; rect.size.width = area.maxX - boundary }
        return rect
    }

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

/// The bar, on-screen preview and AX writes all use the same top-left geometry.
/// Split on shared boundaries so an odd pixel never disappears between tiles.
enum SnapTemplate: CaseIterable {
    case halves, wideLeft, wideRight, thirds, rows, mainLeft, mainRight, quarters

    var isPair: Bool { self == .halves || self == .wideLeft || self == .wideRight }

    func frames(in area: CGRect) -> [CGRect] {
        func columns(at x: CGFloat) -> [CGRect] {
            let split = SplitLayout(area: area, boundary: x)
            return [split[.left], split[.right]]
        }
        func rows(_ rect: CGRect) -> [CGRect] {
            let parts = rect.divided(atDistance: floor(rect.height / 2), from: .minYEdge)
            return [parts.slice, parts.remainder]
        }
        let third = (area.width / 3).rounded()
        let left = area.minX + third, right = area.maxX - third
        let halves = columns(at: floor(area.midX))
        switch self {
        case .halves: return halves
        case .wideLeft: return columns(at: right)
        case .wideRight: return columns(at: left)
        case .thirds:
            return [columns(at: left)[0], CGRect(x: left, y: area.minY, width: right - left, height: area.height),
                    columns(at: right)[1]]
        case .rows: return rows(area)
        case .mainLeft: return [halves[0]] + rows(halves[1])
        case .mainRight: return rows(halves[0]) + [halves[1]]
        case .quarters: return rows(area).flatMap { rect in
            let parts = rect.divided(atDistance: floor(rect.width / 2), from: .minXEdge)
            return [parts.slice, parts.remainder]
        }
        }
    }
}

/// A continuous cut moves as one, even when it crosses another cut.
/// Cell indices follow SnapTemplate.frames, in AX top-left coordinates.
enum SplitSeam: Hashable {
    case column, secondColumn, row, center

    var vertical: Bool { self == .column || self == .secondColumn }
}

struct SplitGrid: Equatable {
    let template: SnapTemplate
    let area: CGRect
    private(set) var frames: [CGRect]

    init(_ template: SnapTemplate, in area: CGRect) {
        self.template = template
        self.area = area
        frames = template.frames(in: area)
    }

    init(columns: SplitLayout) {
        template = .halves
        area = columns.area
        frames = [columns[.left], columns[.right]]
    }

    /// Each tuple is one segment between two neighbors, leading side first.
    private func neighbors(_ seam: SplitSeam) -> [(Int, Int)] {
        switch (template, seam) {
        case (.halves, .column), (.wideLeft, .column), (.wideRight, .column),
             (.thirds, .column), (.rows, .row), (.mainRight, .row): return [(0, 1)]
        case (.thirds, .secondColumn), (.mainLeft, .row): return [(1, 2)]
        case (.mainLeft, .column): return [(0, 1), (0, 2)]
        case (.mainRight, .column): return [(0, 2), (1, 2)]
        case (.quarters, .column): return [(0, 1), (2, 3)]
        case (.quarters, .row): return [(0, 2), (1, 3)]
        default: return []
        }
    }

    func affected(by seam: SplitSeam) -> Set<Int> {
        if seam == .center { return Set(frames.indices) }
        return Set(neighbors(seam).flatMap { [$0.0, $0.1] })
    }

    /// A partial layout only exposes handles between occupied cells. Never
    /// put an input-blocking panel over the unused part of a screen.
    func handles(occupied: Set<Int>) -> [SplitSeam: CGRect] {
        var result = [SplitSeam: CGRect]()
        for seam in [SplitSeam.column, .secondColumn, .row] {
            var span = CGRect.null
            for (a, b) in neighbors(seam) where occupied.contains(a) && occupied.contains(b) {
                let first = frames[a], second = frames[b]
                if seam.vertical {
                    let top = max(first.minY, second.minY)
                    span = span.union(CGRect(x: first.maxX - 6, y: top, width: 12,
                                             height: min(first.maxY, second.maxY) - top))
                } else {
                    let left = max(first.minX, second.minX)
                    span = span.union(CGRect(x: left, y: first.maxY - 6,
                                             width: min(first.maxX, second.maxX) - left, height: 12))
                }
            }
            guard !span.isNull else { continue }
            let hit = span.insetBy(dx: seam.vertical ? 0 : 8, dy: seam.vertical ? 8 : 0)
            if !hit.isEmpty { result[seam] = hit }
        }
        if template == .quarters, occupied.count == 4 {
            result[.center] = CGRect(x: frames[0].maxX - 10, y: frames[0].maxY - 10, width: 20, height: 20)
        }
        return result
    }

    /// A nil point resets the two neighbors to equal sizes. The center grip
    /// (and the menu's reset command) can adjust both axes in one transaction.
    func resized(_ seam: SplitSeam, to point: CGPoint?, minimums: [Int: CGSize] = [:]) -> Self {
        var grid = self
        if seam == .center {
            if template == .thirds {
                let initial = template.frames(in: area)
                let middle = minimums[1]?.width ?? 1
                let left = min(area.maxX - middle - (minimums[2]?.width ?? 1),
                               max(area.minX + (minimums[0]?.width ?? 1), initial[0].maxX))
                // Make room for the middle column before moving the left cut.
                if left > frames[0].maxX {
                    grid.move(.secondColumn, to: max(left + middle, initial[1].maxX), minimums: minimums)
                }
                grid.move(.column, to: left, minimums: minimums)
                grid.move(.secondColumn, to: initial[1].maxX, minimums: minimums)
            } else {
                grid.move(.column, to: point?.x, minimums: minimums)
                grid.move(.row, to: point?.y, minimums: minimums)
            }
        } else {
            grid.move(seam, to: seam.vertical ? point?.x : point?.y, minimums: minimums)
        }
        return grid
    }

    private mutating func move(_ seam: SplitSeam, to value: CGFloat?, minimums: [Int: CGSize]) {
        let segments = neighbors(seam)
        guard let first = segments.first else { return }
        let vertical = seam.vertical
        let a = frames[first.0], b = frames[first.1]
        let lower = vertical ? a.minX : a.minY
        let upper = vertical ? b.maxX : b.maxY
        func minimum(_ i: Int) -> CGFloat {
            guard let size = minimums[i] else { return 1 }
            return max(1, vertical ? size.width : size.height)
        }
        let leading = Set(segments.map { $0.0 }), trailing = Set(segments.map { $0.1 })
        let minEdge = lower + (leading.map(minimum).max() ?? 1)
        let maxEdge = upper - (trailing.map(minimum).max() ?? 1)
        guard minEdge <= maxEdge else { return }
        let cut = min(maxEdge, max(minEdge, value?.rounded() ?? floor((lower + upper) / 2)))
        for i in leading {
            if vertical { frames[i].size.width = cut - lower }
            else { frames[i].size.height = cut - lower }
        }
        for i in trailing {
            if vertical {
                frames[i].origin.x = cut
                frames[i].size.width = upper - cut
            } else {
                frames[i].origin.y = cut
                frames[i].size.height = upper - cut
            }
        }
    }

    func feedback(for seam: SplitSeam) -> String {
        let width = max(1, area.width)
        let height = max(1, area.height)
        let x = Int((100 * frames[0].width / width).rounded())
        let y = Int((100 * (template == .mainLeft ? frames[1] : frames[0]).height / height).rounded())
        if template == .thirds {
            let last = Int((100 * frames[2].width / width).rounded())
            return "\(x)% / \(100 - x - last)% / \(last)%"
        }
        if seam == .center { return "\(x)%  ×  \(y)%" }
        let percent = seam.vertical ? x : y
        return "\(percent)%  /  \(100 - percent)%"
    }
}

struct SnapZone: Equatable {
    let template: SnapTemplate
    let index: Int

    func frame(in area: CGRect) -> CGRect { template.frames(in: area)[index] }

    /// Reserve the drop target first. Keep partners already in the right place,
    /// then prefer the strongest overlap and finally the closest vacant cell.
    /// Input order (front to back) breaks ties. Excess windows stay untouched.
    func vacancies(in area: CGRect, occupiedBy peers: [CGRect]) -> [(peer: Int, cell: Int)] {
        let cells = template.frames(in: area)
        var free = cells.indices.filter { $0 != index }
        var waiting = Array(peers.indices)
        var result: [(peer: Int, cell: Int)] = []
        while !free.isEmpty && !waiting.isEmpty {
            var best = (peer: 0, cell: 0)
            var score = (-CGFloat.infinity, -CGFloat.infinity)
            for peer in waiting {
                let before = peers[peer]
                for cell in free {
                    let after = cells[cell]
                    let intersection = before.intersection(after)
                    let overlap = intersection.isNull ? 0 : intersection.width * intersection.height
                    let union = before.width * before.height + after.width * after.height - overlap
                    let distance: CGFloat = hypot(before.midX - after.midX, before.midY - after.midY)
                    let rank = (overlap / max(1, union), -distance)
                    if rank > score { best = (peer, cell); score = rank }
                }
            }
            result.append(best)
            free.removeAll { $0 == best.cell }
            waiting.removeAll { $0 == best.peer }
        }
        return result
    }
}

struct SnapBarLayout: Equatable {
    struct Tile: Equatable {
        let zone: SnapZone
        let rect: CGRect
    }

    let display: Display
    let frame: CGRect
    let tiles: [Tile]

    init(on display: Display) {
        self.display = display
        let area = display.workArea
        let templates = SnapTemplate.allCases
        let perRow = area.width < 680 ? 4 : templates.count
        let rowCount = (templates.count + perRow - 1) / perRow
        let gap: CGFloat = 14, pad: CGFloat = 16
        let w = max(1, min(96, floor((area.width - 24 - pad * 2 + gap) / CGFloat(perRow)) - gap))
        let h = min(64, max(50, (w * 2 / 3).rounded()))
        let width = pad * 2 + (w + gap) * CGFloat(perRow) - gap
        let height = pad * 2 + (h + gap) * CGFloat(rowCount) - gap
        let bar = CGRect(x: floor(area.midX - width / 2), y: area.minY + 10, width: width, height: height)
        frame = bar
        tiles = templates.enumerated().flatMap { i, template in
            let x = bar.minX + pad + CGFloat(i % perRow) * (w + gap)
            let y = bar.minY + pad + CGFloat(i / perRow) * (h + gap)
            return template.frames(in: CGRect(x: x, y: y, width: w, height: h)).enumerated().map {
                Tile(zone: SnapZone(template: template, index: $0.offset), rect: $0.element)
            }
        }
    }

    func selection(at point: CGPoint) -> SnapZone? {
        tiles.first { $0.rect.contains(point) }?.zone
    }
}

struct SnapDrag {
    let start: CGPoint
    let original: CGRect
    private var active: SnapBarLayout?

    init(start: CGPoint, frame: CGRect) {
        self.start = start
        original = frame
    }

    var grab: CGPoint {
        CGPoint(x: min(1, max(0, (start.x - original.minX) / original.width)),
                y: max(0, start.y - original.minY))
    }

    func canBePinned(to screen: Display) -> Bool {
        abs(original.minY - screen.workArea.minY) <= 5 && grab.y <= 40 &&
        screen.flipped(screen.frame).contains(start)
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

    mutating func update(_ point: CGPoint, screens: [Display]) -> SnapBarLayout? {
        guard let screen = screens.first(where: { $0.flipped($0.frame).contains(point) }) else {
            active = nil
            return nil
        }
        // Keep the path from anywhere along the menu bar to the targets open.
        // Crossing a screen boundary or moving down past the bar disarms it.
        if let active, active.display == screen, point.y <= active.frame.maxY + 12 { return active }
        let top = screen.flipped(screen.frame).minY
        active = point.y <= max(top + 12, screen.workArea.minY + 4) ? SnapBarLayout(on: screen) : nil
        return active
    }
}

struct SplitPair {
    let screen: UInt32
    let left: UUID
    let right: UUID
    let beforeLeft: CGRect?
    let beforeRight: CGRect?
    var layout: SplitLayout
    var leftMin: CGFloat = 1
    var rightMin: CGFloat = 1

    var members: [UUID] { [left, right] }
    func before(_ key: UUID) -> CGRect? { key == left ? beforeLeft : beforeRight }

    func resized(to boundary: CGFloat?) -> SplitLayout {
        SplitLayout(area: layout.area, boundary: boundary, leftMin: leftMin, rightMin: rightMin)
    }
}
