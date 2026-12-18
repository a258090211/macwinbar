import AppKit

/// WeChat can expose a picker or a media viewer's backing surface as a
/// standard, app-titled AX window. Resolve these before assigning task IDs.
enum WeChatWindows {
    private enum Kind: Int {
        // Preference when multiple AX handles share one native window.
        case picker, generic, document, media

        init(_ raw: String) {
            if raw.isEmpty { self = .generic; return }
            // Ignore unread counts, whitespace and punctuation in app labels.
            let label = raw.lowercased().filter(\.isLetter)
            switch label {
            case "微信", "wechat", "weixin": self = .generic
            case "表情", "选择表情", "表情选择器", "表情面板", "emoji", "emojipicker", "stickers":
                self = .picker
            case "图片视频", "图片和视频", "图片与视频", "图片及视频", "照片和视频",
                 "photosandvideos", "imagesandvideos", "mediaviewer": self = .media
            default: self = .document
            }
        }
    }

    private static func close(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 2) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance &&
        abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    private static func matchesAny(_ frame: CGRect, in frames: [CGRect]) -> Bool {
        frames.contains { close($0, frame) }
    }

    private struct Candidate {
        let window: TrackedWindow
        let kind: Kind
        let known: Bool
        var compact: Bool {
            guard let frame = window.frame else { return false }
            return frame.width <= 520 && frame.height <= 520
        }
        var area: CGFloat { (window.frame?.width ?? 0) * (window.frame?.height ?? 0) }
        var protected: Bool { window.minimized || window.fullScreen }
        // Focus alone is unreliable: a popup can take it from its owner.
        func lessLikelyMain(than other: Self, viewerFrames: [CGRect]) -> Bool {
            if known != other.known { return other.known }
            if protected != other.protected { return other.protected }
            let backsViewer = window.frame.map { WeChatWindows.matchesAny($0, in: viewerFrames) } ?? false
            let peerBacksViewer = other.window.frame.map { WeChatWindows.matchesAny($0, in: viewerFrames) } ?? false
            if backsViewer != peerBacksViewer { return backsViewer }
            let controls = window.controls, peer = other.window.controls
            if controls.independent != peer.independent { return peer.independent }
            if compact != other.compact { return compact }
            if controls.main != peer.main { return peer.main }
            return area < other.area
        }
    }

    static func filter(_ snapshot: WindowSnapshot, previous: WindowSnapshot) -> WindowSnapshot {
        guard !snapshot.windows.isEmpty else { return snapshot }
        let prior = previous.windows.filter { !$0.reopenApplication }
        let handles = Set(prior.map(\.element))
        let numbers = Set(prior.compactMap(\.number))
        var byNumber: [CGWindowID: Int] = [:]
        var candidates: [Candidate] = []
        for window in snapshot.windows {
            let known = handles.contains(window.element) || window.number.map(numbers.contains) == true
            let next = Candidate(window: window, kind: Kind(window.title), known: known)
            if let id = window.number, let i = byNumber[id] {
                // Two AX handles can describe the same native window. Prefer a
                // named content window over its generic wrapper.
                let current = candidates[i]
                if next.kind.rawValue > current.kind.rawValue ||
                    (current.kind == next.kind && handles.contains(window.element) && !handles.contains(current.window.element)) {
                    candidates[i] = next
                }
            } else {
                if let id = window.number { byNumber[id] = candidates.count }
                candidates.append(next)
            }
        }
        let viewerFrames = candidates.compactMap { $0.kind == .media ? $0.window.frame : nil }
        let primary = candidates.filter { $0.kind == .generic }.max {
            $0.lessLikelyMain(than: $1, viewerFrames: viewerFrames)
        }
        let hasOwner = candidates.contains { $0.kind == .document && ($0.known || $0.window.controls.main) }
        let missingMain = primary?.known != true && prior.contains { Kind($0.title) == .generic }
        let kept = candidates.filter { item in
            if item.protected { return true }
            switch item.kind {
            case .media, .document:
                return true
            case .picker:
                if item.compact && (primary != nil || hasOwner || missingMain) && !item.known { return false }
                return item.window.controls.independent || (!item.compact && item.window.controls.close)
            case .generic:
                guard item.window.element == primary?.window.element else { return false }
                if item.known { return true }
                if (hasOwner || missingMain) && item.compact && !item.window.controls.independent { return false }
                if item.window.controls.independent && !missingMain { return true }
                // An unnamed overlay can also accompany the viewer without
                // the main window being listed (for example after hiding it).
                if item.window.frame.map({ matchesAny($0, in: viewerFrames) }) == true { return false }
                return !missingMain || viewerFrames.isEmpty || item.window.controls.independent
            }
        }.map(\.window)
        var focus = snapshot.focused
        if let focused = focus, !kept.contains(where: { $0.element == focused }),
           let panel = snapshot.windows.first(where: { $0.element == focused }) {
            let alias = panel.number.flatMap { id in kept.first { $0.number == id } }
            let owner = kept.first { $0.controls.main } ?? kept.first { $0.element == previous.focused }
            focus = (alias ?? owner ?? kept.first)?.element
        }
        return WindowSnapshot(windows: kept, focused: focus)
    }
}
