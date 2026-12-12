import Foundation
import MarkdownUI

/// Kept as source until the background parser runs; TeX must never round-trip through Markdown.
struct MathExpression: Hashable {
    let source: String
    let tex: String
    let display: Bool
}

/// A lexical protection pass, before cmark handles the actual Markdown grammar.
/// Code, destinations and TeX are protected from forum mention/image preprocessing.
struct MarkdownSource {
    enum Kind { case code, destination, definition, image, math(MathExpression) }
    struct Span { let range: Range<String.Index>; let kind: Kind }
    let source: String
    let spans: [Span]
    private let linkLabels: [Range<String.Index>]

    init(_ source: String) {
        self.source = source
        var spans: [Span] = []
        var i = source.startIndex
        let bracketEnds = matchingBracketEnds(in: source)
        var linkLabels: [Range<String.Index>] = []
        var literalRanges = Self.literalBlockRanges(in: source)[...]

        func endOfLine(_ start: String.Index) -> String.Index {
            source[start...].firstIndex(of: "\n") ?? source.endIndex
        }
        func advanceLine(_ end: String.Index) -> String.Index {
            end < source.endIndex ? source.index(after: end) : end
        }
        func has(_ value: String, at index: String.Index) -> Bool { source[index...].hasPrefix(value) }
        func runEnd(_ start: String.Index, character: Character) -> String.Index {
            var end = start
            while end < source.endIndex, source[end] == character { end = source.index(after: end) }
            return end
        }
        func beginsBlankLine(after newline: String.Index) -> Bool {
            let line = source.index(after: newline)
            return line == source.endIndex || source[line..<endOfLine(line)].allSatisfy { $0.isWhitespace }
        }
        while i < source.endIndex {
            while let first = literalRanges.first, first.upperBound <= i {
                literalRanges = literalRanges.dropFirst()
            }
            if let first = literalRanges.first, first.contains(i) {
                spans.append(Span(range: i..<first.upperBound, kind: .code))
                i = first.upperBound
                continue
            }
            let lineStart = i == source.startIndex || source[source.index(before: i)] == "\n"
            if lineStart {
                let lineEnd = endOfLine(i)
                let line = String(source[i..<lineEnd])
                if line.range(of: #"^ {0,3}\[[^\]]+\]:"#, options: .regularExpression) != nil {
                    spans.append(Span(range: i..<lineEnd, kind: .definition)); i = advanceLine(lineEnd); continue
                }
            }
            if source[i] == "`" {
                let openingEnd = runEnd(i, character: "`")
                let count = source.distance(from: i, to: openingEnd)
                var next = openingEnd
                var closing: String.Index?
                let limit = literalRanges.first?.lowerBound ?? source.endIndex
                while next < limit {
                    if source[next].isNewline && beginsBlankLine(after: next) { break }
                    if source[next] == "`" {
                        let end = runEnd(next, character: "`")
                        if source.distance(from: next, to: end) == count { closing = end; break }
                        next = end
                    } else { next = source.index(after: next) }
                }
                if let closing { spans.append(Span(range: i..<closing, kind: .code)); i = closing; continue }
                i = openingEnd; continue
            }
            // Links can contain math in their labels. A floor reference inside a link
            // label must remain part of that link instead of becoming a second tap target.
            let isImage = has("![", at: i)
            if isImage || source[i] == "[" {
                let bracket = isImage ? source.index(after: i) : i
                if let labelEnd = bracketEnds[bracket] {
                    var end = labelEnd
                    if labelEnd < source.endIndex, source[labelEnd] == "(" || source[labelEnd] == "[",
                       let destinationEnd = bracketEnds[labelEnd] {
                        end = destinationEnd
                        if !isImage { linkLabels.append(bracket..<labelEnd) }
                    }
                    if isImage {
                        spans.append(Span(range: i..<end, kind: .image))
                        i = end
                        continue
                    }
                }
            }
            if has("https://", at: i) || has("http://", at: i) {
                var next = i
                while next < source.endIndex, !source[next].isWhitespace, source[next] != ">", source[next] != "]" {
                    next = source.index(after: next)
                }
                spans.append(Span(range: i..<next, kind: .destination)); i = next; continue
            }
            if has("](", at: i) || has("][", at: i),
               let end = bracketEnds[source.index(after: i)] {
                spans.append(Span(range: i..<end, kind: .destination))
                i = end
                continue
            }
            if source[i] == "<" {
                let pattern = #"^(?:<!--[\s\S]*?-->|</?[A-Za-z][A-Za-z0-9-]*(?:\s+[A-Za-z_:][A-Za-z0-9_.:-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)*\s*/?>|<[A-Za-z][A-Za-z0-9+.-]{1,31}:[^<>\s]*>|<[^<>\s@]+@[^<>\s@]+>)"#
                if let range = source.range(of: pattern, options: .regularExpression, range: i..<source.endIndex) {
                    spans.append(Span(range: range, kind: .destination)); i = range.upperBound; continue
                }
            }
            let delimiter: (String, String, Bool)?
            if has("$$", at: i) { delimiter = ("$$", "$$", true) }
            else if has("$", at: i), i == source.startIndex || !source[source.index(before: i)].isNumber {
                delimiter = ("$", "$", false)
            }
            else if has(#"\("#, at: i) { delimiter = (#"\("#, #"\)"#, false) }
            else if has(#"\["#, at: i) { delimiter = (#"\["#, #"\]"#, true) }
            else { delimiter = nil }
            if let (opening, closing, display) = delimiter {
                let start = source.index(i, offsetBy: opening.count)
                var next = start
                var end: String.Index?
                let dollarInline = opening == "$"
                if !(dollarInline && (start == source.endIndex || source[start].isWhitespace)) {
                    let limit = literalRanges.first?.lowerBound ?? source.endIndex
                    while next < limit {
                        if source[next].isNewline && (!display || beginsBlankLine(after: next)) { break }
                        if has(closing, at: next) {
                            let after = source.index(next, offsetBy: closing.count)
                            let valid = !dollarInline || (next > start && !source[source.index(before: next)].isWhitespace
                                && (after == source.endIndex || !source[after].isNumber))
                            if valid { end = after }
                            break
                        }
                        if source[next] == "\\" {
                            next = source.index(after: next)
                            if next < limit, !source[next].isNewline { next = source.index(after: next) }
                        } else { next = source.index(after: next) }
                    }
                }
                if let end {
                    let bodyEnd = source.index(end, offsetBy: -closing.count)
                    var tex = String(source[start..<bodyEnd])
                    if display, tex.contains("\n") {
                        let lineStart = source[..<i].lastIndex(of: "\n").map { source.index(after: $0) } ?? source.startIndex
                        let prefix = source[lineStart..<i]
                        let quoteDepth = prefix.prefix { $0 == ">" || $0 == " " || $0 == "\t" }.filter { $0 == ">" }.count
                        if quoteDepth > 0 {
                            let lines = tex.components(separatedBy: "\n")
                            let continued = lines.dropFirst().compactMap { stripQuotePrefix($0, depth: quoteDepth) }
                            guard continued.count == lines.count - 1 else {
                                i = start
                                continue
                            }
                            tex = ([lines[0]] + continued).joined(separator: "\n")
                        }
                    }
                    guard !tex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        i = end
                        continue
                    }
                    let expression = MathExpression(source: String(source[i..<end]), tex: tex, display: display)
                    spans.append(Span(range: i..<end, kind: .math(expression)))
                    i = end
                    continue
                }
                // An unmatched double dollar cannot reopen as a single dollar.
                if display { i = start; continue }
            }
            if source[i] == "\\" {
                let escape = i
                i = source.index(after: i)
                if i < source.endIndex {
                    let escaped = source[i]
                    i = source.index(after: i)
                    if escaped == "#" { spans.append(Span(range: escape..<i, kind: .code)) }
                }
            } else { i = source.index(after: i) }
        }
        self.spans = spans
        self.linkLabels = linkLabels
    }

    func protects(_ range: Range<String.Index>) -> Bool {
        spans.contains { $0.range.overlaps(range) }
    }

    func protectsMention(_ range: Range<String.Index>) -> Bool {
        protects(range) || linkLabels.contains { $0.overlaps(range) }
    }

    private static func literalBlockRanges(in source: String) -> [Range<String.Index>] {
        // Plain prose needs no preliminary cmark parse. Only these characters can
        // introduce a fence, an indented code block or a raw HTML block.
        guard source.contains("```") || source.contains("~~~") || source.contains("    ")
                || source.contains("\t") || source.contains("<") else { return [] }
        let lines = MarkdownContent.literalBlockLines(in: source)
        guard !lines.isEmpty else { return [] }
        var starts = [source.startIndex]
        for i in source.indices where source[i] == "\n" { starts.append(source.index(after: i)) }
        starts.append(source.endIndex)
        return lines.rangeView.compactMap { range in
            guard range.lowerBound > 0, range.upperBound - 1 < starts.count else { return nil }
            return starts[range.lowerBound - 1]..<starts[range.upperBound - 1]
        }
    }

    func replacingMath(_ replacement: (MathExpression) -> String) -> String {
        var result = ""
        var start = source.startIndex
        for span in spans {
            guard case .math(let expression) = span.kind else { continue }
            result += source[start..<span.range.lowerBound]
            result += replacement(expression)
            start = span.range.upperBound
        }
        return result + source[start...]
    }

    func attachingMath() -> (markdown: String, expressions: [String: MathExpression]) {
        let namespace = UUID().uuidString
        var expressions: [String: MathExpression] = [:]
        let markdown = replacingMath { expression in
            let scheme = expression.display ? "markdown-block" : "markdown-inline"
            let url = "\(scheme)://math/\(namespace)/\(expressions.count)"
            expressions[url] = expression
            // Character references keep table pipes and every Markdown delimiter
            // out of the label's syntax. cmark decodes the original accessibility text.
            let alt = expression.source.unicodeScalars.map { scalar in
                scalar.isASCII && !CharacterSet.alphanumerics.contains(scalar)
                    ? "&#\(scalar.value);" : String(scalar)
            }.joined()
            return "![\(alt)](\(url))"
        }
        return (markdown, expressions)
    }
}

/// Index balanced punctuation once. An unfinished or deeply nested label must not
/// make the scanner search the rest of the post again at every opening bracket.
private func matchingBracketEnds(in source: String) -> [String.Index: String.Index] {
    guard source.contains("["), source.contains("]") else { return [:] }
    var labels: [String.Index] = []
    var parentheses: [String.Index] = []
    var ends: [String.Index: String.Index] = [:]
    var escaped = false
    for i in source.indices {
        if escaped { escaped = false; continue }
        switch source[i] {
        case "\\": escaped = true
        case "[": labels.append(i)
        case "(": parentheses.append(i)
        case "]":
            if let start = labels.popLast() { ends[start] = source.index(after: i) }
        case ")":
            if let start = parentheses.popLast() { ends[start] = source.index(after: i) }
        default: break
        }
    }
    return ends
}

private func stripQuotePrefix(_ line: String, depth: Int) -> String? {
    var rest = line[...]
    for _ in 0..<depth {
        rest = rest.drop(while: { $0 == " " || $0 == "\t" })
        guard rest.first == ">" else { return nil }
        rest = rest.dropFirst()
        if rest.first == " " || rest.first == "\t" { rest = rest.dropFirst() }
    }
    return String(rest)
}
