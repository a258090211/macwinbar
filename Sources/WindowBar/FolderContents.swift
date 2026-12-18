import Foundation

struct FolderEntry: Equatable, Sendable {
    let url: URL
    let name: String
    let isFolder: Bool
    let modified: Date?
    let created: Date?
    let bytes: Int?
    let parent: String

    static func browsable(_ url: URL, _ values: URLResourceValues) -> Bool {
        values.isDirectory == true && values.isPackage != true &&
            values.isSymbolicLink != true && url.pathExtension.lowercased() != "app"
    }

    init(url: URL, values: URLResourceValues, parent: String) {
        self.url = url
        name = url.lastPathComponent
        isFolder = Self.browsable(url, values)
        modified = values.contentModificationDate
        created = values.creationDate
        bytes = values.isRegularFile == true ? values.fileSize : nil
        self.parent = parent
    }
}

enum FolderSort: String, CaseIterable, Sendable {
    case name, modified, created

    var title: String {
        switch self {
        case .name: return "名称"
        case .modified: return "修改时间"
        case .created: return "创建时间"
        }
    }

    func precedes(_ a: FolderEntry, _ b: FolderEntry) -> Bool {
        if self == .name {
            if a.isFolder != b.isFolder { return a.isFolder }
        } else {
            let dateA = self == .modified ? a.modified : a.created
            let dateB = self == .modified ? b.modified : b.created
            if dateA != dateB { return (dateA ?? .distantPast) > (dateB ?? .distantPast) }
        }
        let order = a.name.localizedStandardCompare(b.name)
        return order == .orderedSame ? a.url.path < b.url.path : order == .orderedAscending
    }
}

/// One snapshot, with no persistent index or file contents. Only a search
/// explicitly scoped to subfolders can descend beyond the current directory.
struct FolderContents: Sendable {
    var items: [FolderEntry]
    var incomplete: Bool

    private struct Filter {
        let words: [String]
        init(_ query: String) { words = query.split(whereSeparator: \.isWhitespace).map(String.init) }

        func matches(_ name: String) -> Bool {
            words.allSatisfy { name.localizedStandardContains($0) }
        }
    }

    /// During long searches, deliver new matches in discovery order. The returned
    /// snapshot always contains every match, including any already delivered.
    static func read(_ directory: URL, query: String = "", recursive: Bool = false,
                     onBatch: (([FolderEntry]) -> Void)? = nil) throws -> FolderContents {
        let filter = Filter(query)
        let descend = recursive && !filter.words.isEmpty
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isRegularFileKey, .isSymbolicLinkKey,
                                         .fileSizeKey, .contentModificationDateKey, .creationDateKey]
        var result = FolderContents(items: [], incomplete: false)
        var delivered = 0
        var nextUpdate = ContinuousClock.now + .milliseconds(150)

        // Walking one level at a time keeps packages and symbolic links opaque,
        // and distinguishes a failed root from an inaccessible nested folder.
        var pending = [(directory, "")]
        while let (current, parent) = pending.popLast() {
            try Task.checkCancellation()
            let children: [URL]
            do {
                children = try FileManager.default.contentsOfDirectory(at: current,
                    includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            } catch {
                if current == directory { throw error }
                result.incomplete = true
                continue
            }
            for url in children {
                try Task.checkCancellation()
                guard let values = try? url.resourceValues(forKeys: keys) else {
                    result.incomplete = true
                    continue
                }
                if descend, FolderEntry.browsable(url, values) {
                    let path = parent.isEmpty ? url.lastPathComponent : parent + "/" + url.lastPathComponent
                    pending.append((url, path))
                }
                if filter.words.isEmpty || filter.matches(url.lastPathComponent) {
                    result.items.append(FolderEntry(url: url, values: values, parent: parent))
                }
                if let onBatch, delivered < result.items.count,
                   result.items.count - delivered >= 2048 || ContinuousClock.now >= nextUpdate {
                    onBatch(Array(result.items[delivered...]))
                    delivered = result.items.count
                    nextUpdate = .now + .milliseconds(150)
                }
            }
        }
        return result
    }

    func matching(_ query: String) -> [FolderEntry] {
        let filter = Filter(query)
        if filter.words.isEmpty { return items }
        return items.filter { filter.matches($0.name) }
    }

    static func failureMessage(_ error: Error) -> String {
        switch (error as NSError).code {
        case NSFileReadNoPermissionError: return "没有读取权限，请在访达中检查权限"
        case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return "找不到这个文件夹，可能已移动或改名"
        default: return "暂时无法读取这个文件夹"
        }
    }
}
