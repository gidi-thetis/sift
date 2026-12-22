import SiftCore
import SwiftUI

/// Filter editor shown in popovers: one facet (column header) or all facets with a tab picker (Filters button).
struct FilterPanelView: View {
    @ObservedObject var filter: FilterState
    let model: BrowserModel
    let facets: [FilterFacet]
    @State private var selected: FilterFacet

    init(filter: FilterState, model: BrowserModel, facets: [FilterFacet], initial: FilterFacet) {
        self.filter = filter
        self.model = model
        self.facets = facets
        _selected = State(initialValue: initial)
    }

    private var showsAll: Bool { facets.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsAll {
                Picker("", selection: $selected) {
                    ForEach(facets) { f in
                        Text(f.shortTitle + (filter.isActive(f) ? " •" : "")).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            HStack {
                Label(selected.title, systemImage: selected.symbolName)
                    .font(.headline)
                Spacer()
                if filter.isActive(selected) {
                    Button("Clear") { filter.clear(selected) }
                        .controlSize(.small)
                }
            }
            section(selected)
            if showsAll {
                Divider()
                HStack(spacing: 16) {
                    Toggle("Show hidden files", isOn: $filter.showHidden)
                    Toggle("Always show folders", isOn: $filter.foldersAlwaysVisible)
                        .help("Folders ignore filters, so you can keep navigating")
                }
                .toggleStyle(.checkbox)
                HStack {
                    Spacer()
                    Button("Clear All Filters") { filter.clearAll() }
                        .disabled(!filter.hasActiveFilters)
                }
            }
        }
        .padding(14)
        .frame(width: showsAll ? 420 : 330)
    }

    @ViewBuilder
    private func section(_ facet: FilterFacet) -> some View {
        let base = model.facetBase(excluding: facet)
        switch facet {
        case .name:
            NameSection(filter: filter, rows: Facets.nameGroups(in: base, selected: filter.nameGroups))
        case .ext:
            ExtensionSection(filter: filter, rows: Facets.extensions(in: base, selected: filter.extensions))
        case .kind:
            CheckList(rows: Facets.kinds(in: base, selected: filter.kinds), selection: $filter.kinds,
                      symbol: { $0.symbolName })
        case .size:
            SizeSection(filter: filter, rows: Facets.sizeBuckets(in: base, selected: filter.sizeBuckets))
        case .modified:
            DateSection(rows: Facets.dateBuckets(in: base, date: \.modified, selected: filter.modifiedBuckets),
                        buckets: $filter.modifiedBuckets, range: $filter.modifiedRange)
        case .created:
            DateSection(rows: Facets.dateBuckets(in: base, date: \.created, selected: filter.createdBuckets),
                        buckets: $filter.createdBuckets, range: $filter.createdRange)
        }
    }
}

// MARK: - Checkbox list with counts

struct CheckList<ID: Hashable>: View {
    let rows: [FacetRow<ID>]
    @Binding var selection: Set<ID>
    var symbol: ((ID) -> String)?
    var maxHeight: CGFloat = 250

    var body: some View {
        if rows.isEmpty {
            Text("Nothing to filter here.")
                .foregroundStyle(.secondary)
                .font(.callout)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(rows) { row in
                        Toggle(isOn: binding(for: row.id)) {
                            HStack(spacing: 6) {
                                if let symbol {
                                    Image(systemName: symbol(row.id))
                                        .frame(width: 16)
                                        .foregroundStyle(.secondary)
                                }
                                Text(row.title)
                                    .lineLimit(1)
                                if !row.subtitle.isEmpty {
                                    Text(row.subtitle)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                Spacer(minLength: 8)
                                Text(Format.count(row.count))
                                    .monospacedDigit()
                                    .foregroundStyle(row.count == 0 ? .tertiary : .secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.checkbox)
                        .frame(height: 20)
                    }
                }
                .padding(.vertical, 2)
                .padding(.trailing, 6)
            }
            .frame(height: min(CGFloat(rows.count) * 22 + 6, maxHeight))
        }
    }

    private func binding(for id: ID) -> Binding<Bool> {
        Binding(
            get: { selection.contains(id) },
            set: { on in
                if on { selection.insert(id) } else { selection.remove(id) }
            }
        )
    }
}

// MARK: - Sections

struct NameSection: View {
    @ObservedObject var filter: FilterState
    let rows: [FacetRow<NameGroup>]

    private var help: String {
        switch filter.patternMode {
        case .glob:
            return "*  any characters   ?  one character   [a-f]  set   {jpg,png}  either\n"
                + ";  separates patterns   !  excludes   **/  any subfolders\n"
                + "Text without wildcards matches anywhere in the name."
        case .regex:
            return "Regular expression, matched anywhere in the name (anchor with ^ and $). "
                + "Include / to match the path relative to this folder."
        case .text:
            return "Matches the text anywhere in the name."
        }
    }

    private var placeholder: String {
        switch filter.patternMode {
        case .glob: return "*.jpg;*.png;!thumb*"
        case .regex: return #"^IMG_\d{4}\.(jpe?g|heic)$"#
        case .text: return "invoice"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(placeholder, text: $filter.pattern)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
            HStack {
                Picker("", selection: $filter.patternMode) {
                    ForEach(PatternMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Toggle("Case sensitive", isOn: $filter.caseSensitive)
                    .toggleStyle(.checkbox)
            }
            if let error = filter.nameMatcher.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.caption)
            }
            Text(help)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Starts with")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            CheckList(rows: rows, selection: $filter.nameGroups)
        }
    }
}

struct ExtensionSection: View {
    @ObservedObject var filter: FilterState
    let rows: [FacetRow<String>]
    @State private var search = ""

    private var shown: [FacetRow<String>] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return rows }
        return rows.filter { $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if rows.count > 8 {
                TextField("Find extension", text: $search)
                    .textFieldStyle(.roundedBorder)
            }
            CheckList(rows: shown, selection: $filter.extensions)
            HStack {
                Picker("", selection: $filter.excludeExtensions) {
                    Text("Show checked").tag(false)
                    Text("Hide checked").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button("Invert") {
                    filter.extensions = Set(rows.map(\.id)).subtracting(filter.extensions)
                }
                .controlSize(.small)
                .disabled(rows.isEmpty)
            }
        }
    }
}

enum SizeUnit: Double, CaseIterable, Identifiable {
    case kb = 1e3, mb = 1e6, gb = 1e9
    var id: Double { rawValue }
    var title: String {
        switch self {
        case .kb: return "KB"
        case .mb: return "MB"
        case .gb: return "GB"
        }
    }
}

struct SizeSection: View {
    @ObservedObject var filter: FilterState
    let rows: [FacetRow<SizeBucket>]
    @State private var unit: SizeUnit = .mb

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CheckList(rows: rows, selection: $filter.sizeBuckets)
            Divider()
            Text("Custom range")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack {
                TextField("min", value: bound(\.min), format: .number)
                    .frame(width: 76)
                Text("to")
                TextField("max", value: bound(\.max), format: .number)
                    .frame(width: 76)
                Picker("", selection: $unit) {
                    ForEach(SizeUnit.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    private func bound(_ key: WritableKeyPath<SizeRange, Int64?>) -> Binding<Double?> {
        Binding(
            get: { filter.sizeRange[keyPath: key].map { Double($0) / unit.rawValue } },
            set: { filter.sizeRange[keyPath: key] = $0.map { Int64(($0 * unit.rawValue).rounded()) } }
        )
    }
}

struct DateSection: View {
    let rows: [FacetRow<DateBucket>]
    @Binding var buckets: Set<DateBucket>
    @Binding var range: DateRange

    private var calendar: Calendar { .current }
    private var today: Date { calendar.startOfDay(for: Date()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CheckList(rows: rows, selection: $buckets)
            Divider()
            Text("Custom range")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Toggle("From", isOn: enabled(\.from, default: daysAgo(7)))
                        .toggleStyle(.checkbox)
                    DatePicker("", selection: date(\.from), displayedComponents: .date)
                        .labelsHidden()
                        .fixedSize()
                        .disabled(range.from == nil)
                }
                GridRow {
                    Toggle("To", isOn: enabled(\.to, default: today))
                        .toggleStyle(.checkbox)
                    DatePicker("", selection: date(\.to), displayedComponents: .date)
                        .labelsHidden()
                        .fixedSize()
                        .disabled(range.to == nil)
                }
            }
            HStack(spacing: 6) {
                preset("7 days") { DateRange(from: daysAgo(6)) }
                preset("30 days") { DateRange(from: daysAgo(29)) }
                preset("This year") {
                    DateRange(from: calendar.dateInterval(of: .year, for: Date())?.start)
                }
                preset("Over a year ago") {
                    DateRange(to: calendar.date(byAdding: .year, value: -1, to: today))
                }
            }
            .controlSize(.small)
            .fixedSize()
        }
    }

    private func daysAgo(_ n: Int) -> Date {
        calendar.date(byAdding: .day, value: -n, to: today)!
    }

    private func preset(_ title: String, _ make: @escaping () -> DateRange) -> some View {
        Button(title) { range = make() }
    }

    private func enabled(_ key: WritableKeyPath<DateRange, Date?>, default value: Date) -> Binding<Bool> {
        Binding(
            get: { range[keyPath: key] != nil },
            set: { range[keyPath: key] = $0 ? (range[keyPath: key] ?? value) : nil }
        )
    }

    private func date(_ key: WritableKeyPath<DateRange, Date?>) -> Binding<Date> {
        Binding(
            get: { range[keyPath: key] ?? today },
            set: { range[keyPath: key] = $0 }
        )
    }
}
