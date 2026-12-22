import Foundation
import UniformTypeIdentifiers

/// Broad categories used by the "Type" filter (Windows-style "kind" grouping).
public enum FileKind: String, CaseIterable, Identifiable, Sendable, Comparable {
    case folder, image, video, audio, document, code, archive, application, other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .folder: return "Folders"
        case .image: return "Images"
        case .video: return "Videos"
        case .audio: return "Audio"
        case .document: return "Documents"
        case .code: return "Code"
        case .archive: return "Archives"
        case .application: return "Applications"
        case .other: return "Other"
        }
    }

    public var symbolName: String {
        switch self {
        case .folder: return "folder"
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "music.note"
        case .document: return "doc.text"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .archive: return "archivebox"
        case .application: return "app"
        case .other: return "doc"
        }
    }

    public static func < (lhs: FileKind, rhs: FileKind) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    private static let documentIdentifiers: Set<String> = [
        "com.microsoft.word.doc",
        "org.openxmlformats.wordprocessingml.document",
        "com.apple.iwork.pages.sffpages",
        "com.apple.iwork.pages.pages",
        "org.oasis-open.opendocument.text",
    ]

    public static func classify(type: UTType?, isDirectory: Bool) -> FileKind {
        if isDirectory { return .folder }
        guard let t = type else { return .other }
        if t.conforms(to: .application) || t.conforms(to: .applicationBundle) { return .application }
        if t.conforms(to: .image) { return .image }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return .video }
        if t.conforms(to: .audio) { return .audio }
        if t.conforms(to: .pdf) || t.conforms(to: .presentation) || t.conforms(to: .spreadsheet)
            || t.conforms(to: .epub) || t.conforms(to: .rtf) || t.conforms(to: .rtfd)
            || documentIdentifiers.contains(t.identifier) || t.conforms(to: .compositeContent) {
            return .document
        }
        if t.conforms(to: .sourceCode) || t.conforms(to: .script) || t.conforms(to: .shellScript)
            || t.conforms(to: .json) || t.conforms(to: .xml) || t.conforms(to: .yaml)
            || t.conforms(to: .propertyList) || t.conforms(to: .html) || t.conforms(to: .makefile) {
            return .code
        }
        if t.conforms(to: .archive) || t.conforms(to: .diskImage) { return .archive }
        if t.conforms(to: .text) { return .document }
        return .other
    }
}
