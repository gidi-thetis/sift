import Foundation

public enum PatternMode: String, CaseIterable, Identifiable, Sendable {
    case glob, regex, text
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .glob: return "Glob"
        case .regex: return "Regex"
        case .text: return "Text"
        }
    }
}

/// Glob → regular expression translation.
///
/// Supported syntax: `*` (any run of characters except `/`), `?` (one character),
/// `[abc]`, `[a-z]`, `[!abc]` (sets), `{jpg,png}` (alternatives, nestable),
/// `**` (anything including `/`; `**/` also matches zero folders) and `\x` escapes.
public enum Glob {
    public static func hasWildcards(_ s: String) -> Bool {
        s.contains { "*?[{".contains($0) }
    }

    /// Splits `a;b;c` on top-level semicolons (not inside `{}` or `[]`).
    public static func split(_ s: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var braces = 0
        var inBracket = false
        for ch in s {
            switch ch {
            case "[" where !inBracket:
                inBracket = true; current.append(ch)
            case "]" where inBracket:
                inBracket = false; current.append(ch)
            case "{" where !inBracket:
                braces += 1; current.append(ch)
            case "}" where !inBracket && braces > 0:
                braces -= 1; current.append(ch)
            case ";" where !inBracket && braces == 0:
                parts.append(current); current = ""
            default:
                current.append(ch)
            }
        }
        parts.append(current)
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public static func toRegex(_ glob: String) -> String {
        let c = Array(glob)
        var out = "^"
        var i = 0
        var depth = 0
        while i < c.count {
            let ch = c[i]
            switch ch {
            case "*":
                if i + 1 < c.count, c[i + 1] == "*" {
                    i += 1
                    if i + 1 < c.count, c[i + 1] == "/" {
                        i += 1
                        out += "(?:.*/)?"
                    } else {
                        out += ".*"
                    }
                } else {
                    out += "[^/]*"
                }
            case "?":
                out += "[^/]"
            case "[":
                var j = i + 1
                if j < c.count, c[j] == "!" || c[j] == "^" { j += 1 }
                if j < c.count, c[j] == "]" { j += 1 }
                while j < c.count, c[j] != "]" { j += 1 }
                if j >= c.count {
                    out += "\\["
                } else {
                    var body = String(c[(i + 1)..<j])
                    var negate = false
                    if body.hasPrefix("!") || body.hasPrefix("^") {
                        negate = true
                        body.removeFirst()
                    }
                    var escaped = ""
                    for b in body {
                        if "\\[]&~^".contains(b) { escaped += "\\" }
                        escaped.append(b)
                    }
                    out += "[" + (negate ? "^" : "") + escaped + "]"
                    i = j
                }
            case "{":
                depth += 1
                out += "(?:"
            case "}" where depth > 0:
                depth -= 1
                out += ")"
            case "," where depth > 0:
                out += "|"
            case "\\":
                if i + 1 < c.count {
                    i += 1
                    out += NSRegularExpression.escapedPattern(for: String(c[i]))
                } else {
                    out += "\\\\"
                }
            default:
                out += NSRegularExpression.escapedPattern(for: String(ch))
            }
            i += 1
        }
        out += String(repeating: ")", count: depth)
        return out + "$"
    }
}

/// Compiled name/path pattern.
///
/// * glob: `;`-separated globs, any of which may match; a leading `!` excludes.
///   A glob without wildcards matches as a substring ("invoice" finds "2024 invoice.pdf").
///   Globs containing `/` are matched against the path relative to the browsed folder.
/// * regex: one ICU regular expression, searched anywhere in the name (path if it contains `/`).
/// * text: plain substring.
public struct NameMatcher: @unchecked Sendable {
    enum Rule {
        case substring(String, matchPath: Bool)
        case regex(NSRegularExpression, matchPath: Bool)
    }

    let includes: [Rule]
    let excludes: [Rule]
    let caseSensitive: Bool
    public let error: String?

    public var isEmpty: Bool { includes.isEmpty && excludes.isEmpty }

    public init(pattern: String, mode: PatternMode, caseSensitive: Bool) {
        self.caseSensitive = caseSensitive
        let trimmed = pattern.trimmingCharacters(in: .whitespaces)
        var includes: [Rule] = []
        var excludes: [Rule] = []
        var problem: String?
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]

        if !trimmed.isEmpty {
            switch mode {
            case .text:
                includes = [.substring(trimmed, matchPath: false)]
            case .regex:
                do {
                    let re = try NSRegularExpression(pattern: trimmed, options: options)
                    includes = [.regex(re, matchPath: trimmed.contains("/"))]
                } catch {
                    problem = "Invalid regular expression"
                }
            case .glob:
                for token in Glob.split(trimmed) {
                    var t = token
                    var negate = false
                    if t.hasPrefix("!") {
                        negate = true
                        t.removeFirst()
                        t = t.trimmingCharacters(in: .whitespaces)
                    }
                    guard !t.isEmpty else { continue }
                    let matchPath = t.contains("/")
                    let rule: Rule
                    if Glob.hasWildcards(t) {
                        do {
                            rule = .regex(try NSRegularExpression(pattern: Glob.toRegex(t), options: options),
                                          matchPath: matchPath)
                        } catch {
                            problem = "Invalid pattern: \(t)"
                            continue
                        }
                    } else {
                        rule = .substring(t, matchPath: matchPath)
                    }
                    if negate { excludes.append(rule) } else { includes.append(rule) }
                }
            }
        }
        self.includes = includes
        self.excludes = excludes
        self.error = problem
    }

    public func matches(name: String, relativePath: String) -> Bool {
        if !includes.isEmpty && !includes.contains(where: { test($0, name, relativePath) }) { return false }
        if excludes.contains(where: { test($0, name, relativePath) }) { return false }
        return true
    }

    private func test(_ rule: Rule, _ name: String, _ path: String) -> Bool {
        switch rule {
        case let .substring(s, matchPath):
            let target = matchPath ? path : name
            let opts: String.CompareOptions = caseSensitive ? [] : [.caseInsensitive, .diacriticInsensitive]
            return target.range(of: s, options: opts) != nil
        case let .regex(re, matchPath):
            let target = matchPath ? path : name
            let range = NSRange(location: 0, length: (target as NSString).length)
            return re.firstMatch(in: target, options: [], range: range) != nil
        }
    }
}
