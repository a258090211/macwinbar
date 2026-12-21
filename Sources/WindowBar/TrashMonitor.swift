import AppKit
import Darwin
import Foundation

/// Zero-polling native Trash monitor using kqueue (DispatchSource) + CoreTypes 512px artwork.
/// Never requires Full Disk Access: falls back to `stat` entry count when directory listing is restricted.
@MainActor
final class TrashMonitor {
    private(set) var isFull = false
    var onChange: (() -> Void)?

    private let trashURL: URL
    private let queue = DispatchQueue(label: "local.windowbar.trash", qos: .utility)
    nonisolated(unsafe) private var source: DispatchSourceFileSystemObject?
    nonisolated(unsafe) private var descriptor: CInt = -1
    nonisolated(unsafe) private var wakeObserver: NSObjectProtocol?

    static let emptyIcon: NSImage = {
        let path = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/TrashIcon.icns"
        return NSImage(contentsOfFile: path)
            ?? NSImage(systemSymbolName: "trash", accessibilityDescription: "废纸篓")
            ?? NSImage()
    }()

    static let fullIcon: NSImage = {
        let path = "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/FullTrashIcon.icns"
        return NSImage(contentsOfFile: path)
            ?? NSImage(systemSymbolName: "trash.fill", accessibilityDescription: "废纸篓")
            ?? NSImage()
    }()

    var icon: NSImage { isFull ? Self.fullIcon : Self.emptyIcon }

    init() {
        trashURL = (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: false))
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    }

    deinit {
        source?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    func start() {
        guard source == nil else { refresh(); return }
        let fd = Darwin.open(trashURL.path, O_EVTONLY)
        if fd >= 0 {
            descriptor = fd
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .extend, .attrib],
                queue: queue
            )
            src.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in self?.refresh() }
            }
            src.setCancelHandler {
                Darwin.close(fd)
            }
            src.resume()
            source = src
        }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    func stop() {
        source?.cancel()
        source = nil
        descriptor = -1
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    func refresh() {
        let path = trashURL.path
        queue.async { [weak self] in
            let full = Self.detectFull(at: path)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isFull != full else { return }
                    self.isFull = full
                    self.onChange?()
                }
            }
        }
    }

    func openInFinder() {
        NSWorkspace.shared.open(trashURL)
    }

    func recycle(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    func emptyTrash(confirm: (NSAlert) -> NSApplication.ModalResponse) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确定要永久抹掉废纸篓中的项目吗？"
        alert.informativeText = "此操作无法撤销。"
        alert.addButton(withTitle: "清倒废纸篓")
        alert.addButton(withTitle: "取消")
        guard confirm(alert) == .alertFirstButtonReturn else { return }
        queue.async { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", "tell application \"Finder\" to empty trash"]
            try? proc.run()
            proc.waitUntilExit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    nonisolated static func detectFull(at path: String) -> Bool {
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: path) {
            return entries.contains { $0 != ".DS_Store" && !$0.isEmpty }
        }
        // Without Full Disk Access, APFS `stat.st_nlink` reports directory child count + 2 (`.` and `..`).
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return false }
        var count = max(0, Int(st.st_nlink) - 2)
        var ds = stat()
        if count > 0, Darwin.lstat(path + "/.DS_Store", &ds) == 0 {
            count -= 1
        }
        return count > 0
    }
}
