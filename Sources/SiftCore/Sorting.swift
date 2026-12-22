import Foundation

public enum SortKey: String, CaseIterable, Sendable {
    case name, modified, created, size, kind, ext, folder

    public var title: String {
        switch self {
        case .name: return "Name"
        case .modified: return "Date Modified"
        case .created: return "Date Created"
        case .size: return "Size"
        case .kind: return "Type"
        case .ext: return "Extension"
        case .folder: return "Folder"
        }
    }
}

public struct SortSpec: Equatable, Sendable {
    public var key: SortKey
    public var ascending: Bool
    public var foldersFirst: Bool

    public init(key: SortKey = .name, ascending: Bool = true, foldersFirst: Bool = true) {
        self.key = key
        self.ascending = ascending
        self.foldersFirst = foldersFirst
    }

    public func areInIncreasingOrder(_ a: FileItem, _ b: FileItem) -> Bool {
        if foldersFirst && a.isDirectory != b.isDirectory { return a.isDirectory }
        let result = compare(a, b)
        if result == .orderedSame {
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return ascending ? result == .orderedAscending : result == .orderedDescending
    }

    private func compare(_ a: FileItem, _ b: FileItem) -> ComparisonResult {
        switch key {
        case .name: return a.name.localizedStandardCompare(b.name)
        case .modified: return Self.compare(a.modified, b.modified)
        case .created: return Self.compare(a.created, b.created)
        case .size: return Self.compare(a.size, b.size)
        case .kind: return a.typeDescription.localizedStandardCompare(b.typeDescription)
        case .ext: return a.ext.localizedStandardCompare(b.ext)
        case .folder: return a.relativeDir.localizedStandardCompare(b.relativeDir)
        }
    }

    private static func compare<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
        switch (a, b) {
        case let (x?, y?): return x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame)
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        }
    }
}

public extension Array where Element == FileItem {
    func sorted(using spec: SortSpec) -> [FileItem] {
        sorted(by: spec.areInIncreasingOrder)
    }
}

/// Keyboard movement in a wrapping thumbnail grid (Windows Explorer behaviour):
/// Left/Right walk the items in reading order, so the end of a row continues on the next row.
public enum GridMove: Equatable, Sendable {
    case left, right, up, down, home, end
    case pageUp(rows: Int), pageDown(rows: Int)
}

public enum GridNavigator {
    public static func target(from current: Int?, move: GridMove, count: Int, columns: Int) -> Int? {
        guard count > 0 else { return nil }
        let cols = Swift.max(1, columns)
        guard let cur = current, cur >= 0, cur < count else {
            return move == .end ? count - 1 : 0
        }
        let lastRow = (count - 1) / cols
        switch move {
        case .left:
            return Swift.max(0, cur - 1)
        case .right:
            return Swift.min(count - 1, cur + 1)
        case .up:
            return cur - cols >= 0 ? cur - cols : cur
        case .down:
            if cur + cols < count { return cur + cols }
            // Partial last row below us: land on the last item, like Explorer.
            return cur / cols < lastRow ? count - 1 : cur
        case .home:
            return 0
        case .end:
            return count - 1
        case let .pageUp(rows):
            let t = cur - Swift.max(1, rows) * cols
            return t >= 0 ? t : cur % cols
        case let .pageDown(rows):
            let t = cur + Swift.max(1, rows) * cols
            if t < count { return t }
            return Swift.min(count - 1, lastRow * cols + cur % cols)
        }
    }
}
