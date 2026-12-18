import AppKit
import ScreenCaptureKit

/// Never resolve a preview by title. A tracked window and the WindowServer
/// window backing it can change independently (for example, tab switches).
struct ThumbnailSource: Hashable {
    let id: UUID
    let pid: pid_t
    let number: CGWindowID
}

enum GroupThumbnails {
    static func size(for frame: CGRect) -> CGSize? {
        guard frame.width.isFinite, frame.height.isFinite, frame.width >= 1, frame.height >= 1 else { return nil }
        let scale = min(448 / frame.width, 280 / frame.height, 2)
        return CGSize(width: max(2, (frame.width * scale).rounded()), height: max(2, (frame.height * scale).rounded()))
    }

    /// A single pass over the visible cards. The panel owns the images and
    /// cancels the pass when it closes or the visible window identities change.
    static func load(_ sources: [ThumbnailSource], receive: @MainActor (ThumbnailSource, CGImage) -> Void) async {
        // A minimized window can still supply its last frame. Asking for the
        // individual SCWindow never requires activating or restoring it.
        guard !sources.isEmpty, !Task.isCancelled, CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        else { return }
        let windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        for source in sources {
            if Task.isCancelled { return }
            guard let window = windows[source.number], window.owningApplication?.processID == source.pid,
                  let size = size(for: window.frame) else { continue }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.preservesAspectRatio = true
            config.scalesToFit = true
            if #available(macOS 14.2, *) { config.includeChildWindows = false }
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
                  !Task.isCancelled else { continue }
            await receive(source, image)
        }
    }
}
