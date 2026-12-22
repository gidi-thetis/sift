import Combine
import Foundation

// MARK: - Facets

public enum FilterFacet: String, CaseIterable, Identifiable, Sendable {
    case name, ext, kind, size, modified, created

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .name: return "Name"
        case .ext: return "Extension"
        case .kind: return "Type"
        case .size: return "Size"
        case .modified: return "Date Modified"
        case .created: return "Date Created"
        }
    }

    public var shortTitle: String {
        switch self {
        case .name: return "Name"
        case .ext: return "Ext"
        case .kind: return "Type"
        case .size: return "Size"
        case .modified: return "Modified"
        case .created: return "Created"
        }
    }

    public var symbolName: String {
        switch self {
        case .name: return "textformat"
        case .ext: return "doc.badge.ellipsis"
        case .kind: return "square.grid.2x2"
        case .size: return "internaldrive"
        case .modified: return "calendar"
        case .created: return "calendar.badge.plus"
        }
    }
}

public struct DateRange: Equatable, Sendable {
    public var from: Date?
    public var to: Date?
    public init(from: Date? = nil, to: Date? = nil) {
        self.from = from
        self.to = to
    }
    public var isActive: Bool { from != nil || to != nil }
}

public struct SizeRange: Equatable, Sendable {
    public var min: Int64?
    public var max: Int64?
    public init(min: Int64? = nil, max: Int64? = nil) {
        self.min = min
        self.max = max
    }
    public var isActive: Bool { min != nil || max != nil }
}

/// Windows Explorer's size groups.
public enum SizeBucket: Int, CaseIterable, Identifiable, Sendable, Comparable {
    case empty, tiny, small, medium, large, huge, gigantic

    public var id: Int { rawValue }
    public static func < (a: SizeBucket, b: SizeBucket) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .empty: return "Empty"
        case .tiny: return "Tiny"
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .huge: return "Huge"
        case .gigantic: return "Gigantic"
        }
    }

    public var rangeDescription: String {
        switch self {
        case .empty: return "0 bytes"
        case .tiny: return "under 16 KB"
        case .small: return "16 KB – 1 MB"
        case .medium: return "1 – 128 MB"
        case .large: return "128 MB – 1 GB"
        case .huge: return "1 – 4 GB"
        case .gigantic: return "over 4 GB"
        }
    }

    public static func of(_ size: Int64) -> SizeBucket {
        switch size {
        case ...0: return .empty
        case ..<16_000: return .tiny
        case ..<1_000_000: return .small
        case ..<128_000_000: return .medium
        case ..<1_000_000_000: return .large
        case ..<4_000_000_000: return .huge
        default: return .gigantic
        }
    }
}

/// Windows Explorer's relative date groups.
public enum DateBucket: Int, CaseIterable, Identifiable, Sendable, Comparable {
    case today, yesterday, earlierThisWeek, lastWeek, earlierThisMonth, lastMonth, earlierThisYear, older

    public var id: Int { rawValue }
    public static func < (a: DateBucket, b: DateBucket) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .earlierThisWeek: return "Earlier this week"
        case .lastWeek: return "Last week"
        case .earlierThisMonth: return "Earlier this month"
        case .lastMonth: return "Last month"
        case .earlierThisYear: return "Earlier this year"
        case .older: return "A long time ago"
        }
    }
}

public struct DateBucketizer: Sendable {
    private let bounds: [(DateBucket, Date)]

    public init(now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? today
        let lastWeek = calendar.date(byAdding: .day, value: -7, to: week)!
        let month = calendar.dateInterval(of: .month, for: now)?.start ?? today
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: month)!
        let year = calendar.dateInterval(of: .year, for: now)?.start ?? today
        bounds = [
            (.today, today), (.yesterday, yesterday), (.earlierThisWeek, week), (.lastWeek, lastWeek),
            (.earlierThisMonth, month), (.lastMonth, lastMonth), (.earlierThisYear, year),
        ]
    }

    public func bucket(for date: Date) -> DateBucket {
        for (bucket, start) in bounds where date >= start { return bucket }
        return .older
    }
}

/// First-character groups (Windows "Name" column filter).
public enum NameGroup: Int, CaseIterable, Identifiable, Sendable, Comparable {
    case digits, aToH, iToP, qToZ, other

    public var id: Int { rawValue }
    public static func < (a: NameGroup, b: NameGroup) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .digits: return "0 – 9"
        case .aToH: return "A – H"
        case .iToP: return "I – P"
        case .qToZ: return "Q – Z"
        case .other: return "Other"
        }
    }

    public static func of(_ name: String) -> NameGroup {
        guard let first = name.first else { return .other }
        let folded = String(first).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard let s = folded.unicodeScalars.first else { return .other }
        switch s {
        case "0"..."9": return .digits
        case "a"..."h": return .aToH
        case "i"..."p": return .iToP
        case "q"..."z": return .qToZ
        default: return .other
        }
    }
}

// MARK: - Filter state

/// All filter criteria for one browser window. Observable so both AppKit and SwiftUI can follow it.
public final class FilterState: ObservableObject {
    @Published public var pattern = ""
    @Published public var patternMode: PatternMode = .glob
    @Published public var caseSensitive = false
    @Published public var nameGroups: Set<NameGroup> = []
    @Published public var extensions: Set<String> = []
    /// When true the checked extensions are hidden instead of shown.
    @Published public var excludeExtensions = false
    @Published public var kinds: Set<FileKind> = []
    @Published public var sizeBuckets: Set<SizeBucket> = []
    @Published public var sizeRange = SizeRange()
    @Published public var modifiedBuckets: Set<DateBucket> = []
    @Published public var modifiedRange = DateRange()
    @Published public var createdBuckets: Set<DateBucket> = []
    @Published public var createdRange = DateRange()
    // Preferences (not cleared by "Clear all")
    @Published public var showHidden = false
    @Published public var foldersAlwaysVisible = true

    public init() {}

    public func isActive(_ facet: FilterFacet) -> Bool {
        switch facet {
        case .name: return !pattern.trimmingCharacters(in: .whitespaces).isEmpty || !nameGroups.isEmpty
        case .ext: return !extensions.isEmpty
        case .kind: return !kinds.isEmpty
        case .size: return !sizeBuckets.isEmpty || sizeRange.isActive
        case .modified: return !modifiedBuckets.isEmpty || modifiedRange.isActive
        case .created: return !createdBuckets.isEmpty || createdRange.isActive
        }
    }

    public var activeFacets: [FilterFacet] { FilterFacet.allCases.filter(isActive) }
    public var hasActiveFilters: Bool { !activeFacets.isEmpty }

    public func clear(_ facet: FilterFacet) {
        switch facet {
        case .name:
            if !pattern.isEmpty { pattern = "" }
            if !nameGroups.isEmpty { nameGroups = [] }
        case .ext:
            if !extensions.isEmpty { extensions = [] }
            if excludeExtensions { excludeExtensions = false }
        case .kind:
            if !kinds.isEmpty { kinds = [] }
        case .size:
            if !sizeBuckets.isEmpty { sizeBuckets = [] }
            if sizeRange.isActive { sizeRange = SizeRange() }
        case .modified:
            if !modifiedBuckets.isEmpty { modifiedBuckets = [] }
            if modifiedRange.isActive { modifiedRange = DateRange() }
        case .created:
            if !createdBuckets.isEmpty { createdBuckets = [] }
            if createdRange.isActive { createdRange = DateRange() }
        }
    }

    public func clearAll() {
        for facet in FilterFacet.allCases { clear(facet) }
    }

    public var nameMatcher: NameMatcher {
        NameMatcher(pattern: pattern, mode: patternMode, caseSensitive: caseSensitive)
    }

    public func snapshot(recursive: Bool, now: Date = Date(), calendar: Calendar = .current) -> FilterSnapshot {
        FilterSnapshot(state: self, recursive: recursive, now: now, calendar: calendar)
    }

    /// Short human description for the filter chips ("Ext: jpg, png").
    public func summary(_ facet: FilterFacet) -> String? {
        guard isActive(facet) else { return nil }
        func list(_ items: [String], max: Int = 3) -> String {
            items.count <= max ? items.joined(separator: ", ")
                : items.prefix(max).joined(separator: ", ") + " +\(items.count - max)"
        }
        var parts: [String] = []
        switch facet {
        case .name:
            let p = pattern.trimmingCharacters(in: .whitespaces)
            if !p.isEmpty { parts.append(patternMode == .glob ? p : "\(patternMode.title.lowercased()) \(p)") }
            if !nameGroups.isEmpty { parts.append(list(nameGroups.sorted().map(\.title))) }
        case .ext:
            let names = extensions.sorted().map { $0.isEmpty ? "(none)" : $0 }
            parts.append((excludeExtensions ? "not " : "") + list(names))
        case .kind:
            parts.append(list(kinds.sorted().map(\.title)))
        case .size:
            if !sizeBuckets.isEmpty { parts.append(list(sizeBuckets.sorted().map(\.title))) }
            if let r = Self.describe(sizeRange) { parts.append(r) }
        case .modified:
            if !modifiedBuckets.isEmpty { parts.append(list(modifiedBuckets.sorted().map(\.title), max: 2)) }
            if let r = Self.describe(modifiedRange) { parts.append(r) }
        case .created:
            if !createdBuckets.isEmpty { parts.append(list(createdBuckets.sorted().map(\.title), max: 2)) }
            if let r = Self.describe(createdRange) { parts.append(r) }
        }
        return "\(facet.shortTitle): " + parts.joined(separator: " · ")
    }

    static func describe(_ r: SizeRange) -> String? {
        switch (r.min, r.max) {
        case let (min?, max?): return "\(Format.size(min)) – \(Format.size(max))"
        case let (min?, nil): return "≥ \(Format.size(min))"
        case let (nil, max?): return "≤ \(Format.size(max))"
        default: return nil
        }
    }

    static func describe(_ r: DateRange) -> String? {
        switch (r.from, r.to) {
        case let (from?, to?): return "\(Format.day(from)) – \(Format.day(to))"
        case let (from?, nil): return "since \(Format.day(from))"
        case let (nil, to?): return "until \(Format.day(to))"
        default: return nil
        }
    }
}

/// Immutable, pre-compiled copy of a `FilterState`, cheap to evaluate per item.
public struct FilterSnapshot: @unchecked Sendable {
    public let matcher: NameMatcher
    let nameGroups: Set<NameGroup>
    let extensions: Set<String>
    let excludeExtensions: Bool
    let kinds: Set<FileKind>
    let sizeBuckets: Set<SizeBucket>
    let sizeRange: SizeRange
    let modifiedBuckets: Set<DateBucket>
    let modifiedFrom: Date?, modifiedTo: Date?
    let createdBuckets: Set<DateBucket>
    let createdFrom: Date?, createdTo: Date?
    let showHidden: Bool
    let bucketizer: DateBucketizer
    /// Folders skip every filter (except "hidden") — keeps navigation possible while filtering.
    public let foldersBypass: Bool

    init(state s: FilterState, recursive: Bool, now: Date, calendar: Calendar) {
        matcher = s.nameMatcher
        nameGroups = s.nameGroups
        extensions = s.extensions
        excludeExtensions = s.excludeExtensions
        kinds = s.kinds
        sizeBuckets = s.sizeBuckets
        sizeRange = s.sizeRange
        modifiedBuckets = s.modifiedBuckets
        createdBuckets = s.createdBuckets
        (modifiedFrom, modifiedTo) = Self.interval(s.modifiedRange, calendar)
        (createdFrom, createdTo) = Self.interval(s.createdRange, calendar)
        showHidden = s.showHidden
        bucketizer = DateBucketizer(now: now, calendar: calendar)
        foldersBypass = s.foldersAlwaysVisible && !recursive
    }

    /// Converts a day range into [start of `from`, start of the day after `to`).
    static func interval(_ r: DateRange, _ cal: Calendar) -> (Date?, Date?) {
        let from = r.from.map { cal.startOfDay(for: $0) }
        let to = r.to.map { cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: $0))! }
        return (from, to)
    }

    public func matches(_ item: FileItem, excluding facet: FilterFacet? = nil) -> Bool {
        if !showHidden && item.isHidden { return false }
        if foldersBypass && item.isDirectory && facet == nil { return true }

        if facet != .name {
            if !matcher.isEmpty && !matcher.matches(name: item.name, relativePath: item.relativePath) { return false }
            if !nameGroups.isEmpty && !nameGroups.contains(NameGroup.of(item.name)) { return false }
        }
        if facet != .ext && !extensions.isEmpty {
            if item.isDirectory {
                if !excludeExtensions { return false }
            } else if extensions.contains(item.ext) == excludeExtensions {
                return false
            }
        }
        if facet != .kind && !kinds.isEmpty && !kinds.contains(item.kind) { return false }
        if facet != .size {
            if !sizeBuckets.isEmpty {
                guard let s = item.size, sizeBuckets.contains(SizeBucket.of(s)) else { return false }
            }
            if sizeRange.isActive {
                guard let s = item.size else { return false }
                if let min = sizeRange.min, s < min { return false }
                if let max = sizeRange.max, s > max { return false }
            }
        }
        if facet != .modified
            && !Self.dateMatches(item.modified, modifiedBuckets, modifiedFrom, modifiedTo, bucketizer) {
            return false
        }
        if facet != .created
            && !Self.dateMatches(item.created, createdBuckets, createdFrom, createdTo, bucketizer) {
            return false
        }
        return true
    }

    private static func dateMatches(_ date: Date?, _ buckets: Set<DateBucket>, _ from: Date?, _ to: Date?,
                                    _ bucketizer: DateBucketizer) -> Bool {
        if buckets.isEmpty && from == nil && to == nil { return true }
        guard let date else { return false }
        if !buckets.isEmpty && !buckets.contains(bucketizer.bucket(for: date)) { return false }
        if let from, date < from { return false }
        if let to, date >= to { return false }
        return true
    }
}

// MARK: - Facet counting (for the checkbox lists)

public struct FacetRow<ID: Hashable>: Identifiable {
    public let id: ID
    public let title: String
    public let subtitle: String
    public let count: Int
    public init(id: ID, title: String, subtitle: String = "", count: Int) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.count = count
    }
}

public enum Facets {
    public static func extensions(in items: [FileItem], selected: Set<String>) -> [FacetRow<String>] {
        var counts: [String: (count: Int, desc: String)] = [:]
        for item in items where !item.isDirectory {
            counts[item.ext, default: (0, item.typeDescription)].count += 1
        }
        for s in selected where counts[s] == nil { counts[s] = (0, "") }
        return counts
            .map { FacetRow(id: $0.key, title: $0.key.isEmpty ? "(no extension)" : "." + $0.key,
                            subtitle: $0.value.desc, count: $0.value.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.title < $1.title }
    }

    public static func kinds(in items: [FileItem], selected: Set<FileKind>) -> [FacetRow<FileKind>] {
        var counts: [FileKind: Int] = [:]
        for item in items { counts[item.kind, default: 0] += 1 }
        return FileKind.allCases
            .filter { counts[$0] != nil || selected.contains($0) }
            .map { FacetRow(id: $0, title: $0.title, count: counts[$0] ?? 0) }
    }

    public static func nameGroups(in items: [FileItem], selected: Set<NameGroup>) -> [FacetRow<NameGroup>] {
        var counts: [NameGroup: Int] = [:]
        for item in items { counts[NameGroup.of(item.name), default: 0] += 1 }
        return NameGroup.allCases
            .filter { counts[$0] != nil || selected.contains($0) }
            .map { FacetRow(id: $0, title: $0.title, count: counts[$0] ?? 0) }
    }

    public static func sizeBuckets(in items: [FileItem], selected: Set<SizeBucket>) -> [FacetRow<SizeBucket>] {
        var counts: [SizeBucket: Int] = [:]
        for item in items { if let s = item.size { counts[SizeBucket.of(s), default: 0] += 1 } }
        return SizeBucket.allCases
            .filter { counts[$0] != nil || selected.contains($0) }
            .map { FacetRow(id: $0, title: $0.title, subtitle: $0.rangeDescription, count: counts[$0] ?? 0) }
    }

    public static func dateBuckets(in items: [FileItem], date: KeyPath<FileItem, Date?>,
                                   selected: Set<DateBucket>, now: Date = Date()) -> [FacetRow<DateBucket>] {
        let bucketizer = DateBucketizer(now: now)
        var counts: [DateBucket: Int] = [:]
        for item in items { if let d = item[keyPath: date] { counts[bucketizer.bucket(for: d), default: 0] += 1 } }
        return DateBucket.allCases
            .filter { counts[$0] != nil || selected.contains($0) }
            .map { FacetRow(id: $0, title: $0.title, count: counts[$0] ?? 0) }
    }
}

// MARK: - Formatting

public enum Format {
    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    private static let numberFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

    public static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "" }
        return byteFormatter.string(fromByteCount: bytes)
    }

    public static func date(_ date: Date?) -> String {
        guard let date else { return "" }
        return dateTimeFormatter.string(from: date)
    }

    public static func day(_ date: Date) -> String { dayFormatter.string(from: date) }

    public static func count(_ n: Int) -> String {
        numberFormatter.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    public static func items(_ n: Int) -> String { "\(count(n)) item\(n == 1 ? "" : "s")" }
}
