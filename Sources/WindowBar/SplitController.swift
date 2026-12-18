import AppKit

/// Window identities are attached to cells, independently of taskbar groups.
/// A layout has one write queue even when several handles share an edge.
@MainActor
private final class SplitLink {
    struct Adjustment {
        let seam: SplitSeam
        let point: CGPoint?
    }

    let id = UUID()
    let screen: UInt32
    let slots: [Int: UUID]
    var grid: SplitGrid
    let dividers: [SplitSeam: SplitDivider]
    var minimums = [Int: CGSize]()
    var writing = false
    var mask: SplitResizePreview?
    var pending: Adjustment?
    var mismatch = [UUID: TimeInterval]()
    var suggestOnFirstShow = false

    var members: [UUID] { slots.keys.sorted().compactMap { slots[$0] } }
    var dragging: Bool { dividers.values.contains { $0.handle.dragging } }

    func cancelMask() {
        guard let mask else { return }
        mask.orderOut(nil)
        self.mask = nil
        for divider in dividers.values { divider.hideFeedback() }
    }

    init(screen: UInt32, grid: SplitGrid, slots: [Int: UUID]) {
        self.screen = screen
        self.grid = grid
        self.slots = slots
        let seams = grid.handles(occupied: Set(slots.keys)).keys
        dividers = Dictionary(uniqueKeysWithValues: seams.map { ($0, SplitDivider($0)) })
    }
}

@MainActor
final class SplitController {
    private let index: WindowIndex
    private let actions: WindowActions
    private let launcher: Launcher
    var targets: ([UUID]) -> [WindowTarget] = { _ in [] }
    var group: (UUID) -> UUID? = { _ in nil }
    var grouping: ([UUID]) -> WindowOrder<UUID>.SplitGroup? = { _ in nil }
    var join: ([UUID]) -> Void = { _ in }

    private var panels = [TaskbarPanel]()
    private var displays: [Display] { panels.map(\.display) }
    private var enabled = false
    private var topEnabled = true
    private nonisolated(unsafe) var monitor: Any?
    private var drag: Drag?
    private nonisolated(unsafe) var poll: Timer?
    private nonisolated(unsafe) var watch: Timer?
    private var recent = [UUID]()
    private var links = [SplitLink]()
    private let bar = SnapBar()
    private let preview = SnapPreview()
    // Only explicit placements participate. A matching frame alone never opts in.
    private var tiles = [UUID: Tile]()
    private let notice = SplitNotice()
    private let picker = SplitPicker()
    private let shortcut = SplitJoinButton()
    private var shortcutLink: UUID?
    private var hideShortcut: DispatchWorkItem?
    // An accepted frame can outlive its mouse gesture, never a stop/restart.
    private var session = UUID()
    private var request = UUID()
    private var choosing: Anchor?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private struct Drag {
        var gesture: SnapDrag
        let key: UUID
        let number: CGWindowID
        var hitTitleBar = false
        var cancelled = false
        var moved = false
        let prior: Tile?
    }

    private struct Tile {
        let screen: UInt32
        let area: CGRect
        var frame: CGRect
        let original: CGRect?
        var participating = true
    }

    private struct Peer {
        let target: WindowTarget
        let from: CGRect
        let original: CGRect?
    }

    private struct Anchor {
        let key: UUID
        let zone: SnapZone
        let automatic: Bool
        let newcomer: Bool
        let display: Display
        var original: CGRect
        var frame: CGRect
        let ticket: UUID
        let session: UUID
        var minimumWidth: CGFloat = 1
        // The side-by-side picker uses the actual width accepted by the app.
        var side: SplitSide { zone.index == 0 ? .left : .right }
        var layout: SplitLayout {
            SplitLayout(area: display.workArea, boundary: side == .left ? frame.maxX : frame.minX,
                        leftMin: side == .left ? minimumWidth : 1,
                        rightMin: side == .right ? minimumWidth : 1)
        }
    }

    init(index: WindowIndex, actions: WindowActions, launcher: Launcher) {
        self.index = index
        self.actions = actions
        self.launcher = launcher
        picker.dismissed = { [weak self] in self?.choosing = nil }
        picker.choose = { [weak self] key in self?.choose(key) }
        shortcut.join = { [weak self] in
            guard let self, let link = links.first(where: { $0.id == self.shortcutLink }) else { return }
            self.groupLayout(link)
        }
    }

    deinit {
        poll?.invalidate()
        watch?.invalidate()
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func update(panels: [TaskbarPanel], enabled: Bool, topEnabled: Bool = true) {
        self.panels = panels
        if let focus = index.focused, let w = index.windows.first(where: { $0.element == focus && !$0.minimized }),
           w.id != recent.first {
            recent.removeAll { $0 == w.id }
            recent.insert(w.id, at: 0)
        }
        let live = Set(index.windows.map(\.id))
        recent.removeAll { !live.contains($0) }
        guard enabled else {
            if self.enabled { stop() }
            return
        }
        self.enabled = true
        if self.topEnabled != topEnabled { cancelGesture() }
        self.topEnabled = topEnabled
        tiles = tiles.filter { key, tile in
            live.contains(key) && displays.contains { $0.screenID == tile.screen && $0.workArea == tile.area }
        }
        if let drag, panels.isEmpty || !live.contains(drag.key) { clearDrag() }
        updateMonitor()
        if let anchor = choosing, !live.contains(anchor.key) || !displays.contains(anchor.display) ||
            !index.windows.contains(where: { $0.id == anchor.key && $0.available && !$0.minimized && !$0.fullScreen }) {
            cancelGesture()
        }
        for link in links {
            guard displays.contains(where: { $0.screenID == link.screen && $0.workArea == link.grid.area })
            else { remove(link); continue }
            let missing = Set(link.members).subtracting(live)
            if !missing.isEmpty { detach(missing, from: link); continue }
            if shortcutLink == link.id {
                if let plan = grouping(link.members) { locateShortcut(for: link, extending: plan.extending) }
                else { dismissShortcut() }
            }
        }
    }

    func preferredMember(in ids: [UUID]) -> UUID? { recent.first(where: ids.contains) }

    func cancelGesture() {
        request = UUID()
        for link in links where link.dragging || link.mask != nil {
            for divider in link.dividers.values { divider.handle.cancelDrag() }
            link.cancelMask()
        }
        clearDrag()
        notice.dismiss()
        choosing = nil
        picker.dismiss()
        dismissShortcut()
    }

    func stop() {
        session = UUID()
        cancelGesture()
        enabled = false
        tiles.removeAll()
        for link in links { remove(link) }
        updateMonitor()
    }

    // With the top bar off, menu splits can still be dragged apart.
    private func updateMonitor() {
        let needed = enabled && (topEnabled || !links.isEmpty || !tiles.isEmpty)
        if needed && monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) {
                [weak self] event in
                MainActor.assumeIsolated { self?.mouseEvent(event) }
            }
        } else if !needed, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    func detach(_ key: UUID) {
        tiles[key] = nil
        if let link = link(for: key) { detach([key], from: link) }
        else { updateMonitor() }
    }

    private func detach(_ keys: Set<UUID>, from link: SplitLink) {
        // Keep the remaining occupants in place. A surviving edge still
        // works, but an empty cell or diagonal pair has no input surface.
        let slots = link.slots.filter { !keys.contains($0.value) }
        remove(link, forget: false)
        for key in keys { tiles[key] = nil }
        guard slots.count >= 2 else { return }
        let remaining = SplitLink(screen: link.screen, grid: link.grid, slots: slots)
        remaining.minimums = link.minimums.filter { slots[$0.key] != nil }
        install(remaining)
    }

    private func tile(for key: UUID, at frame: CGRect) -> Tile? {
        guard let tile = tiles[key], SplitLayout.close(tile.frame, frame) else { return nil }
        return tile
    }

    private func retire(_ participants: [UUID]) {
        // A smaller template can displace a window without moving it. It
        // still needs its own drag-out size, but must no longer auto-fill.
        for key in participants {
            if let prior = link(for: key) {
                remove(prior, forget: false)
                for member in prior.members { tiles[member]?.participating = false }
            }
            tiles[key]?.participating = false
        }
    }

    func isLinked(_ key: UUID) -> Bool { link(for: key) != nil }

    private func link(for key: UUID) -> SplitLink? { links.first { $0.members.contains(key) } }

    private func remove(_ link: SplitLink, forget: Bool = true) {
        if shortcutLink == link.id { dismissShortcut() }
        link.cancelMask()
        for divider in link.dividers.values { divider.dismiss() }
        if forget {
            for key in link.members { tiles[key] = nil }
        }
        links.removeAll { $0 === link }
        if links.isEmpty { watch?.invalidate(); watch = nil; updateMonitor() }
    }

    private func refresh(_ members: [WindowTarget]) {
        for pid in Set(members.map(\.window.pid)) { index.refresh(pid: pid) }
    }

    private var pointer: CGPoint {
        let point = NSEvent.mouseLocation
        return CGPoint(x: point.x, y: (panels.first?.display.primaryTop ?? 0) - point.y)
    }

    private func mouseEvent(_ event: NSEvent) {
        guard enabled else { return }
        let point = event.cgEvent?.location ?? pointer
        if event.type == .leftMouseUp { sample(at: point, released: true); return }
        if event.type != .leftMouseDown { cancelGesture(); return }
        beginDrag(at: point)
        guard drag != nil else { return }
        // WindowServer may consume mouseDragged while a title bar is tracked.
        // Only poll during a potential window move, including across apps.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sample(at: self.pointer, released: NSEvent.pressedMouseButtons & 1 == 0)
            }
        }
        timer.tolerance = 0.004
        poll = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func beginDrag(at start: CGPoint) {
        guard enabled else { return }
        request = UUID()
        clearDrag()
        notice.dismiss()
        picker.dismiss()
        guard !panels.isEmpty,
              let hit = WindowServer.surfaces()?.first(where: { $0.frame.contains(start) }),
              hit.layer == 0, hit.frame.insetBy(dx: 3, dy: 3).contains(start), start.y - hit.frame.minY < 112,
              let w = index.windows.first(where: { hit.belongs(to: $0) }),
              w.available, !w.reopenApplication, !w.minimized, !w.fullScreen,
              topEnabled || link(for: w.id) != nil || tiles[w.id] != nil else { return }
        let gesture = SnapDrag(start: start, frame: hit.frame)
        // Freeze the window's own record before any link can be rebuilt.
        let prior = tile(for: w.id, at: hit.frame)
        drag = Drag(gesture: gesture, key: w.id, number: hit.number, prior: prior)

        // macOS clamps an already aligned title bar at the menu bar. A straight
        // upward drag can reach the trigger before the frame moves at all.
        guard topEnabled, displays.contains(where: gesture.canBePinned) else { return }
        let ticket = request
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            var element: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AX.app(w.pid), Float(start.x), Float(start.y), &element) == .success,
                  let element, element == w.element ||
                    (AX.get(element, kAXRoleAttribute) as? String == kAXToolbarRole &&
                     AX.child(element, kAXWindowAttribute) == w.element) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.request == ticket else { return }
                self.drag?.hitTitleBar = true
            }
        }
    }

    private func clearDrag() {
        poll?.invalidate()
        poll = nil
        drag = nil
        if bar.isVisible { bar.orderOut(nil) }
        if preview.isVisible { preview.orderOut(nil) }
    }

    private static func surfaceFrame(for number: CGWindowID) -> CGRect? {
        guard number != 0,
              let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, number) as? [[String: Any]],
              let row = rows.first,
              let raw = row[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: raw)
    }

    func sample(at pt: CGPoint, released: Bool) {
        guard var d = drag else { return }
        guard hypot(pt.x - d.gesture.start.x, pt.y - d.gesture.start.y) >= 6 || d.moved else {
            if released { clearDrag() }
            return
        }
        if CGEventSource.keyState(.combinedSessionState, key: 53) { d.cancelled = true }
        let layout = topEnabled && !d.cancelled ? d.gesture.update(pt, screens: displays) : nil
        if !d.moved && (layout != nil || d.prior != nil || tiles[d.key] != nil),
           let frame = Self.surfaceFrame(for: d.number),
           d.gesture.moved(to: frame, pointer: pt) {
            d.moved = true
            detach(d.key)
        }
        drag = d
        let zone = layout?.selection(at: pt)
        if !released {
            // The pinned-title exception only reveals the strip. A real
            // move is still required before a cell is applied or a link broken.
            let pinned = d.hitTitleBar && (bar.isVisible || d.gesture.start.y - pt.y >= 8)
            if let layout, d.moved || (pinned && d.gesture.canBePinned(to: layout.display)) {
                bar.present(layout, selected: d.moved ? zone : nil)
            } else if bar.isVisible { bar.orderOut(nil) }
            if d.moved, let zone, let screen = layout?.display {
                preview.show(screen.flipped(zone.frame(in: screen.workArea)).insetBy(dx: 5, dy: 5))
            } else if preview.isVisible { preview.orderOut(nil) }
            return
        }
        let armed = bar.isVisible
        clearDrag()
        let selection = armed ? zone : nil
        guard (d.moved && selection != nil) || d.prior?.original != nil,
              let display = displays.first(where: { $0.flipped($0.frame).contains(pt) }) else { return }
        finishDrag(d, at: pt, zone: selection, on: display, ticket: request)
    }

    private func finishDrag(_ drag: Drag, at point: CGPoint, zone: SnapZone?, on display: Display,
                            ticket: UUID, attempt: Int = 0) {
        // A title-bar drag can still own the AX frame at mouse-up. Wait for
        // WindowServer, then validate the same window on every preflight.
        let delays = [0.035, 0.035, 0.065, 0.11]
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[attempt]) { [weak self] in
            guard let self, self.request == ticket, self.displays.contains(display),
                  NSEvent.pressedMouseButtons & 1 == 0,
                  let target = self.targets([drag.key]).first, !target.app.isHidden,
                  !target.window.minimized, !target.window.fullScreen,
                  let row = WindowServer.surfaces()?.first(where: { $0.number == drag.number && $0.layer == 0 }),
                  row.belongs(to: target.window) else { return }
            if !drag.moved {
                // A quick pull may finish before the first changed frame was polled.
                guard drag.gesture.moved(to: row.frame, pointer: point) else { return }
                self.detach(drag.key)
            }
            if let zone {
                self.snap(target, from: row.frame, original: drag.prior?.original ?? drag.gesture.original,
                          zone: zone, on: display, automatic: true, newcomer: drag.prior?.participating != true)
            } else if let old = drag.prior?.original {
                let rect = SplitLayout.detached(old.size, at: point, grab: drag.gesture.grab, in: display.workArea)
                let item = SplitMove(target: target, from: row.frame, to: rect)
                self.actions.placeSplit([item]) { [weak self] result in
                    guard let self, self.request == ticket else { return }
                    if result == .stale && attempt + 1 < delays.count {
                        self.finishDrag(drag, at: point, zone: nil, on: display, ticket: ticket, attempt: attempt + 1)
                    } else {
                        self.refresh([target])
                    }
                }
            }
        }
    }

    private func snap(_ target: WindowTarget, from: CGRect, original: CGRect, zone: SnapZone,
                      on display: Display, automatic: Bool, newcomer: Bool = false) {
        let frame = zone.frame(in: display.workArea)
        let anchor = Anchor(key: target.window.id, zone: zone, automatic: automatic, newcomer: newcomer,
                            display: display, original: original, frame: frame, ticket: request, session: session)
        placeAnchor(anchor, target: target, from: from)
    }

    private func placeAnchor(_ anchor: Anchor, target: WindowTarget, from: CGRect, attempt: Int = 0) {
        let move = SplitMove(target: target, from: from, to: anchor.frame, original: anchor.original)
        actions.placeSplit([move], focus: anchor.key) {
            [weak self] result in
            guard let self, self.enabled, self.displays.contains(anchor.display),
                  self.session == anchor.session, result == .applied || self.request == anchor.ticket else { return }
            switch result {
            case .applied:
                self.refresh([target])
                // A menu split can start after the window reached its first
                // tile but before that placement's completion recorded it.
                // The serial writer has delivered both results in order here.
                var placed = anchor
                if !anchor.automatic, let saved = self.tile(for: anchor.key, at: from)?.original {
                    placed.original = saved
                }
                self.tiles[anchor.key] = Tile(screen: anchor.display.screenID, area: anchor.display.workArea,
                                              frame: anchor.frame, original: placed.original)
                // A new mouse-down cancels follow-up work, never the record
                // of a frame already committed by the AX queue.
                self.updateMonitor()
                guard self.request == anchor.ticket else { return }
                if anchor.automatic { self.fillVacancies(anchor, target: target) }
                else { self.offer(placed) }
            case .stale where attempt < 3:
                // WindowServer can report the release point a few frames before
                // AX. Retry a failed preflight, never relax the write checks.
                let delay = [0.035, 0.065, 0.11][attempt]
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.request == anchor.ticket, self.displays.contains(anchor.display),
                          let current = self.targets([anchor.key]).first,
                          current.window.element == target.window.element, !current.app.isHidden,
                          !current.window.minimized, !current.window.fullScreen,
                          let row = WindowServer.surfaces()?.first(where: { $0.belongs(to: current.window) && $0.layer == 0 }),
                          row.belongs(to: target.window), NSEvent.pressedMouseButtons & 1 == 0 else { return }
                    self.placeAnchor(anchor, target: current, from: row.frame, attempt: attempt + 1)
                }
            case .limited(_, let width) where anchor.zone.template.isPair && anchor.minimumWidth == 1 &&
                width <= anchor.display.workArea.width - 220:
                // The first window can have a minimum width too. Keep that
                // boundary when drawing the picker and placing its partner.
                let layout = SplitLayout(area: anchor.display.workArea, boundary: anchor.layout.boundary,
                    leftMin: anchor.side == .left ? width : 1, rightMin: anchor.side == .right ? width : 1)
                var fitted = anchor
                fitted.frame = layout[anchor.side]
                fitted.minimumWidth = width
                self.placeAnchor(fitted, target: target, from: from, attempt: attempt)
            default:
                self.notice.present(in: anchor.display.flipped(anchor.frame))
            }
        }
    }

    private func fillVacancies(_ anchor: Anchor, target: WindowTarget) {
        let display = anchor.display
        let area = display.workArea
        guard let surfaces = WindowServer.surfaces(), let screen = displays.firstIndex(of: display) else { return }
        let candidates = targets(tiles.keys.filter {
            $0 != anchor.key && tiles[$0]?.participating == true && tiles[$0]?.screen == display.screenID
        })
        var peers = [Peer]()
        var seen = Set<UUID>()
        for row in surfaces where row.layer == 0 {
            guard let other = candidates.first(where: { row.belongs(to: $0.window) }),
                  seen.insert(other.window.id).inserted,
                  !other.app.isHidden, !other.window.minimized, !other.window.fullScreen,
                  let tile = tiles[other.window.id], tile.area == area, link(for: other.window.id)?.writing != true,
                  Display.owner(of: row.frame, among: displays) == screen else { continue }
            guard SplitLayout.close(row.frame, tile.frame) else {
                // A manually moved/resized window is no longer a participant.
                detach(other.window.id)
                continue
            }
            peers.append(Peer(target: other, from: row.frame, original: tile.original))
        }
        let assignments = anchor.zone.vacancies(in: area, occupiedBy: peers.map(\.from))
        guard let first = assignments.first else { return }
        let participants = peers.map { $0.target.window.id }
        if anchor.zone.template.isPair {
            pair(anchor, with: peers[first.peer], replacing: participants)
            return
        }

        let grid = SplitGrid(anchor.zone.template, in: area)
        var slots = [anchor.zone.index: anchor.key]
        var moves = [SplitMove(target: target, from: anchor.frame, to: anchor.frame, original: anchor.original)]
        for assignment in assignments {
            let peer = peers[assignment.peer]
            slots[assignment.cell] = peer.target.window.id
            moves.append(SplitMove(target: peer.target, from: peer.from, to: grid.frames[assignment.cell],
                                   original: peer.original))
        }
        actions.placeSplit(moves, focus: anchor.key, raisePeers: true) { [weak self] result in
            guard let self, self.enabled, self.displays.contains(display),
                  self.session == anchor.session, result == .applied || self.request == anchor.ticket else { return }
            self.refresh(moves.map(\.target))
            guard result == .applied else {
                self.notice.present(in: display.flipped(moves[1].to))
                return
            }
            // Only retire the old layout after the entire replacement succeeded.
            self.retire([anchor.key] + participants)
            for move in moves {
                self.tiles[move.target.window.id] = Tile(screen: display.screenID, area: area,
                                                         frame: move.to, original: move.original)
            }
            guard slots.values.allSatisfy({ self.link(for: $0) == nil }) else { return }
            let link = SplitLink(screen: display.screenID, grid: grid, slots: slots)
            if anchor.newcomer, self.request == anchor.ticket,
               self.grouping(link.members)?.canAutoJoin(anchor.key) == true {
                self.join(link.members)
            }
            link.suggestOnFirstShow = true
            self.install(link)
        }
    }

    private func offer(_ anchor: Anchor) {
        let available = index.windows.filter { w in
            w.id != anchor.key && w.available && !w.fullScreen && !w.minimized && link(for: w.id) == nil
        }
        guard let rows = WindowServer.surfaces(), let screen = displays.firstIndex(of: anchor.display) else { return }
        let candidates = targets(available.map(\.id)).filter { target in
            guard let item = rows.first(where: { $0.layer == 0 && $0.belongs(to: target.window) }) else { return false }
            return Display.owner(of: item.frame, among: displays) == screen
        }
        guard !candidates.isEmpty else { return }
        actions.splitCandidates(candidates) { [weak self] keys in
            guard let self, self.request == anchor.ticket, !keys.isEmpty,
                  self.displays.contains(anchor.display) else { return }
            self.presentOptions(keys, anchor: anchor)
        }
    }

    private func presentOptions(_ ids: [UUID], anchor: Anchor) {
        let ownGroup = group(anchor.key)
        let ranks = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($1, $0) })
        let choices = targets(ids).sorted { lhs, rhs in
            let a = lhs.window.id, b = rhs.window.id
            if let ownGroup, (group(a) == ownGroup) != (group(b) == ownGroup) { return group(a) == ownGroup }
            return ranks[a, default: .max] < ranks[b, default: .max]
        }
        guard !choices.isEmpty else { return }
        let titles = TaskTitle.distinct(choices.map {
            TaskTitle(pid: $0.window.pid, title: $0.window.title.isEmpty ? $0.app.localizedName ?? "窗口" : $0.window.title)
        })
        let options = zip(choices, titles).map { item, title in
            SplitChoice(id: item.window.id, title: title, app: item.app.localizedName ?? "应用",
                        icon: item.app.bundleURL.map(launcher.icon) ?? item.app.icon)
        }
        let rect = anchor.layout[anchor.side.opposite]
        choosing = anchor
        picker.present(options, first: anchor.side, at: anchor.display.flipped(rect))
    }

    private func choose(_ key: UUID) {
        guard let anchor = choosing else { return }
        choosing = nil
        picker.dismiss()
        guard anchor.ticket == request, link(for: key) == nil, link(for: anchor.key) == nil,
              let item = targets([key]).first, !item.window.fullScreen, !item.window.minimized, !item.app.isHidden,
              let row = WindowServer.surfaces()?.first(where: { $0.layer == 0 && $0.belongs(to: item.window) }),
              let screen = displays.firstIndex(of: anchor.display),
              Display.owner(of: row.frame, among: displays) == screen else { return }
        pair(anchor, with: Peer(target: item, from: row.frame, original: tile(for: key, at: row.frame)?.original ?? row.frame))
    }

    private func pair(_ anchor: Anchor, with peer: Peer, replacing: [UUID] = []) {
        let left = anchor.side == .left
        let key = peer.target.window.id
        let pair = SplitPair(screen: anchor.display.screenID, left: left ? anchor.key : key,
                             right: left ? key : anchor.key, beforeLeft: left ? anchor.original : peer.original,
                             beforeRight: left ? peer.original : anchor.original, layout: anchor.layout,
                             leftMin: left ? anchor.minimumWidth : 1, rightMin: left ? 1 : anchor.minimumWidth)
        attach(pair, start: left ? [anchor.frame, peer.from] : [peer.from, anchor.frame], anchor: anchor,
               focus: anchor.automatic ? anchor.key : key, replacing: replacing)
    }

    private func attach(_ pair: SplitPair, start: [CGRect], anchor: Anchor, focus: UUID,
                        replacing: [UUID], retry: Bool = true) {
        let members = targets(pair.members)
        guard members.count == 2 else { return }
        let moves = [
            SplitMove(target: members[0], from: start[0], to: pair.layout[.left], original: pair.beforeLeft),
            SplitMove(target: members[1], from: start[1], to: pair.layout[.right], original: pair.beforeRight)
        ]
        actions.placeSplit(moves, focus: focus, raisePeers: anchor.automatic) { [weak self] result in
            guard let self, self.enabled, self.displays.contains(anchor.display),
                  self.session == anchor.session, result == .applied || self.request == anchor.ticket else { return }
            self.refresh(members)
            if result == .applied {
                self.retire(pair.members + replacing)
                guard pair.members.allSatisfy({ self.link(for: $0) == nil }) else { return }
                self.install(pair)
            } else if retry, case let .limited(index, width) = result, let p = self.adjustLimit(pair, index, width) {
                self.attach(p, start: start, anchor: anchor, focus: focus, replacing: replacing, retry: false)
            } else if anchor.automatic {
                self.notice.present(in: anchor.display.flipped(anchor.layout[anchor.side.opposite]))
            } else {
                NSSound.beep()
                self.offer(anchor)
            }
        }
    }

    private func adjustLimit(_ pair: SplitPair, _ index: Int, _ width: CGFloat) -> SplitPair? {
        var p = pair
        if index == 0 { p.leftMin = width } else { p.rightMin = width }
        guard p.leftMin + p.rightMin <= p.layout.area.width else { return nil }
        p.layout = p.resized(to: p.layout.boundary)
        return p
    }

    /// Immediate live update only. The old build can identify an existing
    /// seam but has no way to export the pre-split frames. Never guess them.
    @discardableResult
    func resumePair(_ ids: [UUID]) -> Bool {
        guard enabled, ids.count == 2, ids[0] != ids[1], ids.allSatisfy({ link(for: $0) == nil }) else { return false }
        let pair = targets(ids)
        guard pair.count == 2, pair.allSatisfy({ $0.live && !$0.window.fullScreen && !$0.window.minimized && !$0.app.isHidden }),
              let surfaces = WindowServer.surfaces(),
              let left = surfaces.first(where: { $0.layer == 0 && $0.belongs(to: pair[0].window) })?.frame,
              let right = surfaces.first(where: { $0.layer == 0 && $0.belongs(to: pair[1].window) })?.frame else { return false }
        for display in displays {
            let layout = SplitLayout(area: display.workArea, boundary: left.maxX)
            guard SplitLayout.close(left, layout[.left]), SplitLayout.close(right, layout[.right]) else { continue }
            install(SplitPair(screen: display.screenID, left: ids[0], right: ids[1],
                              beforeLeft: nil, beforeRight: nil, layout: layout), resuming: true)
            return true
        }
        return false
    }

    private func install(_ pair: SplitPair, resuming: Bool = false) {
        let grid = SplitGrid(columns: pair.layout)
        let link = SplitLink(screen: pair.screen, grid: grid, slots: [0: pair.left, 1: pair.right])
        link.suggestOnFirstShow = !resuming
        link.minimums = [0: CGSize(width: pair.leftMin, height: 1), 1: CGSize(width: pair.rightMin, height: 1)]
        for (i, key) in link.slots {
            tiles[key] = Tile(screen: pair.screen, area: grid.area, frame: grid.frames[i],
                              original: pair.before(key))
        }
        install(link)
    }

    private func install(_ link: SplitLink) {
        guard let screen = displays.first(where: { $0.screenID == link.screen }) else { return }
        links.append(link)
        updateMonitor()
        position(link, on: screen)
        for (seam, divider) in link.dividers {
            divider.handle.preview = { [weak self, weak link] point in
                guard let self, let link else { return }
                self.previewResize(link, seam: seam, point: point)
            }
            divider.handle.adjust = { [weak self, weak link] point in
                guard let link else { return }
                self?.resize(link, .init(seam: seam, point: point))
            }
            divider.handle.hover = { [weak self, weak link] in
                if let link { self?.suggestGroup(link) }
            }
            divider.handle.contextMenu = { [weak self, weak link] in
                guard let self, let link else { return nil }
                let menu = NSMenu()
                self.addControls(to: menu, link: link)
                return menu
            }
        }
        if watch == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkLinks() }
            }
            timer.tolerance = 0.035
            watch = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        checkLinks()
    }

    private func position(_ link: SplitLink, on screen: Display) {
        let handles = link.grid.handles(occupied: Set(link.slots.keys))
        for (seam, divider) in link.dividers {
            if let hit = handles[seam] { divider.position(hit, on: screen, crossing: handles[.center]) }
            else { divider.dismiss() }
        }
    }

    private func checkLinks() {
        if NSEvent.pressedMouseButtons & 1 == 0 {
            for link in links {
                for divider in link.dividers.values where divider.handle.dragging {
                    divider.handle.checkRelease()
                }
            }
        }
        let idle = links.filter { !$0.writing && !$0.dragging }
        guard !idle.isEmpty, let rows = WindowServer.surfaces() else { return }
        for link in idle where links.contains(where: { $0 === link }) {
            guard let screen = displays.first(where: { $0.screenID == link.screen }) else { remove(link); continue }
            let members = targets(link.members)
            var visible = [Int: Int]() // occupied cell -> front-to-back surface index
            var departed = Set<UUID>()
            for (cell, key) in link.slots {
                guard let member = members.first(where: { $0.window.id == key }) else { continue }
                if member.window.fullScreen { departed.insert(key); continue }
                guard !member.app.isHidden, !member.window.minimized,
                      let i = rows.firstIndex(where: { $0.layer == 0 && $0.belongs(to: member.window) }) else {
                    link.mismatch[key] = nil
                    continue
                }
                if SplitLayout.close(rows[i].frame, link.grid.frames[cell]) {
                    visible[cell] = i
                    link.mismatch[key] = nil
                } else if drag?.key != key {
                    // AX can finish before the compositor, including on restore.
                    if let since = link.mismatch[key], now - since > 0.38 { departed.insert(key) }
                    else if link.mismatch[key] == nil { link.mismatch[key] = now }
                }
            }
            if !departed.isEmpty { detach(departed, from: link); continue }

            // A hidden third column need not disable the other two. Never
            // capture clicks over an unrelated foreground window.
            let handles = link.grid.handles(occupied: Set(link.slots.keys))
            for (seam, divider) in link.dividers {
                let affected = link.grid.affected(by: seam).intersection(link.slots.keys)
                let indices = affected.compactMap { visible[$0] }
                guard handles[seam] != nil, !picker.isVisible, indices.count == affected.count, let back = indices.max() else {
                    divider.dismiss()
                    continue
                }
                let hit = screen.flipped(divider.frame)
                let covered = rows.indices.prefix(back).contains { i in
                    !visible.values.contains(i) && rows[i].frame.intersects(hit)
                }
                if covered { divider.dismiss() }
                else if !divider.isVisible { divider.orderFrontRegardless() }
            }
            // Disjoint cells (for example opposite corners) can form a
            // group even though they have no shared edge to draw.
            let separated = link.dividers.isEmpty && visible.count == link.slots.count
            if separated || link.dividers.values.contains(where: \.isVisible) {
                if link.suggestOnFirstShow {
                    link.suggestOnFirstShow = false
                    suggestGroup(link)
                }
            } else if shortcutLink == link.id { dismissShortcut() }
        }
    }

    private func previewResize(_ link: SplitLink, seam: SplitSeam, point: CGPoint?) {
        guard let divider = link.dividers[seam] else { return }
        guard let point else { link.cancelMask(); return }
        guard !link.writing, let screen = displays.first(where: { $0.screenID == link.screen }) else {
            divider.handle.cancelDrag()
            return
        }
        if link.mask == nil {
            let cells = link.grid.affected(by: seam).intersection(link.slots.keys).sorted()
            let members = targets(cells.compactMap { link.slots[$0] })
            guard !cells.isEmpty, members.count == cells.count else {
                divider.handle.cancelDrag()
                return
            }
            let focus = index.focused
            let selected = members.first { $0.window.element == focus }?.window.id
            let choices = members.map {
                SplitChoice(id: $0.window.id, title: $0.window.title, app: $0.app.localizedName ?? "", icon: $0.app.icon)
            }
            link.mask = SplitResizePreview(grid: link.grid, seam: seam,
                                           members: Dictionary(uniqueKeysWithValues: zip(cells, choices)),
                                           focused: selected, on: screen)
        }
        let draft = link.grid.resized(seam, to: point, minimums: link.minimums)
        link.mask?.present(draft, at: point)
        divider.feedback(draft, on: screen, tracking: true)
    }

    // Only releases and explicit resets enter the write queue. Validate every
    // target against the unchanged layout before committing or learning limits.
    private func resize(_ link: SplitLink, _ adjustment: SplitLink.Adjustment) {
        guard links.contains(where: { $0 === link }) else { return }
        if link.writing { link.pending = adjustment; return }
        let next = link.grid.resized(adjustment.seam, to: adjustment.point, minimums: link.minimums)
        let cells = link.slots.keys.sorted().filter { link.grid.frames[$0] != next.frames[$0] }
        guard !cells.isEmpty else { link.cancelMask(); return }
        let members = targets(cells.compactMap { link.slots[$0] })
        guard members.count == cells.count else { link.cancelMask(); return }
        if let mask = link.mask, let point = adjustment.point {
            // The last drag sample and the release can differ. Keep the cover
            // up through the write and any retries for minimum sizes.
            mask.present(next, at: point)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak link, weak mask] in
                guard let link, let mask, link.mask === mask else { return }
                link.cancelMask()
            }
        }
        let moves = zip(cells, members).map { cell, member in
            SplitMove(target: member, from: link.grid.frames[cell], to: next.frames[cell])
        }
        link.writing = true
        let finish: (SplitResult) -> Void = { [weak self, weak link] result in
            guard let self, let link else { return }
            link.writing = false
            guard self.links.contains(where: { $0 === link }),
                  let screen = self.displays.first(where: { $0.screenID == link.screen }) else { return }
            var requested = link.pending
            link.pending = nil
            switch result {
            case .applied:
                link.grid = next
                for (i, key) in link.slots { self.tiles[key]?.frame = next.frames[i] }
                self.position(link, on: screen)
                link.dividers[adjustment.seam]?.feedback(next, on: screen)
                link.mask?.orderOut(nil)
                link.mask = nil
            case let .limited(index, width):
                if self.learnLimit(link, cell: cells[index], width: width) {
                    requested = requested ?? adjustment
                }
            case let .minimumHeight(index, height):
                if self.learnLimit(link, cell: cells[index], height: height) {
                    requested = requested ?? adjustment
                }
            case .stale, .failed:
                requested = nil
                self.checkLinks()
            }
            if let requested { self.resize(link, requested) }
            else { link.cancelMask() }
            if !link.writing && !link.dragging { self.refresh(members) }
        }
        actions.placeSplit(moves) { [weak link] result in
            guard result == .applied, link?.mask != nil else { finish(result); return }
            let deadline = ProcessInfo.processInfo.systemUptime + 0.12
            Self.whenPresented(moves, deadline: deadline) { finish(result) }
        }
    }

    // AX can report success before the compositor shows the new frames.
    // Bound the wait if a window disappears or its app stops responding.
    private static func whenPresented(_ moves: [SplitMove], deadline: TimeInterval, completion: @escaping () -> Void) {
        let rows = WindowServer.surfaces() ?? []
        let ready = moves.allSatisfy { move in
            rows.contains { $0.layer == 0 && $0.belongs(to: move.target.window) && SplitLayout.close($0.frame, move.to) }
        }
        if ready || ProcessInfo.processInfo.systemUptime >= deadline {
            completion()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) {
            whenPresented(moves, deadline: deadline, completion: completion)
        }
    }

    // Only accept limits consistent with the current known-good frame. Every
    // retry must tighten a bound, so a rejecting provider can't loop forever.
    private func learnLimit(_ link: SplitLink, cell: Int, width: CGFloat = 1, height: CGFloat = 1) -> Bool {
        let old = link.minimums[cell] ?? CGSize(width: 1, height: 1)
        let frame = link.grid.frames[cell]
        guard width <= frame.width + 2, height <= frame.height + 2 else { return false }
        let size = CGSize(width: max(old.width, min(width, frame.width)),
                          height: max(old.height, min(height, frame.height)))
        guard size != old, size.width <= frame.width, size.height <= frame.height else { return false }
        link.minimums[cell] = size
        return true
    }

    private func restore(_ link: SplitLink) {
        guard !link.writing, links.contains(where: { $0 === link }) else { return }
        let members = targets(link.members)
        let moves = members.compactMap { member -> SplitMove? in
            guard let tile = tiles[member.window.id], let original = tile.original else { return nil }
            return SplitMove(target: member, from: tile.frame, to: original)
        }
        guard moves.count == link.slots.count else { return }
        link.writing = true
        actions.placeSplit(moves, restoring: true) { [weak self, weak link] result in
            guard let self, let link else { return }
            link.writing = false
            guard self.enabled, self.links.contains(where: { $0 === link }) else { return }
            if result == .applied { self.remove(link) }
            else { NSSound.beep() }
            self.refresh(members)
        }
    }

    private func groupLayout(_ link: SplitLink) {
        dismissShortcut()
        guard links.contains(where: { $0 === link }), grouping(link.members) != nil else { return }
        join(link.members)
    }

    private func suggestGroup(_ link: SplitLink) {
        guard let plan = grouping(link.members) else { return }
        shortcutLink = link.id
        locateShortcut(for: link, extending: plan.extending)
        hideShortcut?.cancel()
        let hide = DispatchWorkItem { [weak self] in self?.dismissShortcut() }
        hideShortcut = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: hide)
    }

    private func locateShortcut(for link: SplitLink, extending: Bool) {
        guard let panel = panels.first(where: { $0.display.screenID == link.screen }) else { return }
        shortcut.present(on: panel.display, bar: panel.frame, count: link.members.count, extending: extending)
    }

    private func dismissShortcut() {
        hideShortcut?.cancel()
        hideShortcut = nil
        shortcutLink = nil
        if shortcut.isVisible { shortcut.orderOut(nil) }
    }

    func addCommands(to menu: NSMenu, for keys: [UUID], on display: Display) {
        guard enabled else { return }
        let matches = links.filter { $0.screen == display.screenID && $0.members.contains(where: keys.contains) }
        for link in matches {
            if matches.count > 1 {
                let title = targets(link.members).map { $0.window.title }.joined(separator: " + ")
                let sub = NSMenu()
                addControls(to: sub, link: link)
                menu.command(title, symbol: "rectangle.split.2x1") { }.submenu = sub
            } else { addControls(to: menu, link: link) }
        }
        guard keys.count == 1, matches.isEmpty, let key = keys.first else { return }
        let sub = NSMenu()
        for side in [SplitSide.left, .right] {
            sub.command("靠" + side.name + "，选择搭档", symbol: side == .left ? "rectangle.lefthalf.filled" : "rectangle.righthalf.filled") {
                [weak self] in
                guard let self, self.enabled, self.link(for: key) == nil,
                      let target = targets([key]).first,
                      !target.window.fullScreen, !target.window.minimized, !target.app.isHidden,
                      let row = WindowServer.surfaces()?.first(where: { $0.layer == 0 && $0.belongs(to: target.window) }),
                      let i = displays.firstIndex(of: display), Display.owner(of: row.frame, among: displays) == i else { return }
                cancelGesture()
                let zone = SnapZone(template: .halves, index: side == .left ? 0 : 1)
                snap(target, from: row.frame, original: tile(for: key, at: row.frame)?.original ?? row.frame,
                     zone: zone, on: display, automatic: false)
            }
        }
        menu.command("分屏", symbol: "rectangle.split.2x1") { }.submenu = sub
    }

    private func addControls(to menu: NSMenu, link: SplitLink) {
        if let plan = grouping(link.members) {
            let title = SplitJoinButton.label(count: link.members.count, extending: plan.extending)
            menu.command(title, symbol: "square.on.square") { [weak self, weak link] in
                if let link { self?.groupLayout(link) }
            }
        }
        let reset: String
        switch link.grid.template {
        case .rows: reset = "上下等分"
        case .thirds: reset = "三列等分"
        case .quarters, .mainLeft, .mainRight: reset = "重置分屏比例"
        default: reset = "左右等分"
        }
        menu.command(reset, symbol: "arrow.counterclockwise") { [weak self, weak link] in
            if let link { self?.resize(link, .init(seam: .center, point: nil)) }
        }
        menu.command("解除联动", symbol: "link") { [weak self, weak link] in
            if let link { self?.remove(link) }
        }
        guard link.members.allSatisfy({ tiles[$0]?.original != nil }) else { return }
        menu.command("还原分屏前布局", symbol: "arrow.uturn.backward") { [weak self, weak link] in
            if let link { self?.restore(link) }
        }
    }
}
