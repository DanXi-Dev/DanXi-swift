import Foundation
import MarkdownUI
import DanXiKit

struct FloorPresentation: Identifiable {
    init(floor: Floor, storey: Int, floors: [Floor] = []) {
        self.floor = floor
        self.storey = storey
        self.content = FloorContent(floor.content, mentions: floor.mentions, floors: floors)
    }

    let id = UUID()
    let content: FloorContent
    var replyTo: Int? { content.replyTo }
    var imageURLs: [URL] { content.imageURLs }

    let floor: Floor
    let storey: Int
}

enum FloorMention {
    case local(Floor)
    case remote(Mention)

    var floorId: Int {
        switch self {
        case .local(let floor): floor.id
        case .remote(let mention): mention.floorId
        }
    }
}

/// Normalizes downloaded floor content to Unix LF line endings before other preprocessing.
///
/// The forum API may return CRLF line endings. Treating CR and LF as separate delimiters inserts
/// blank lines when the content is rejoined, which breaks the consecutive rows required by
/// Markdown tables. Replacing CRLF first also prevents it from being converted into two LF characters.
func normalizeLineEndings(content: String) -> String {
    content
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
}

/// This is a temporary fix for issue #201 by removing deep quotes
private func limitQuoteDepth(_ content: String) -> String {
    guard content.contains(">>>>") else { return content }
    let protected = MarkdownSource(content)
    var result = content
    for match in content.matches(of: /(?m)^>{4,}/).reversed() where !protected.protects(match.range) {
        result.replaceSubrange(match.range, with: ">>>")
    }
    return result
}

/// Keep the body in one Markdown document so a reference cannot break a list,
/// blockquote, emphasis span, or a link definition elsewhere in the floor.
struct FloorContent {
    private struct Reference {
        let range: Range<String.Index>
        let mention: FloorMention
        let url: String
    }

    private let source: String
    private let references: [Reference]
    let leadingMention: FloorMention?
    let document: MarkdownDocument?
    let mentionsByURL: [String: FloorMention]
    let replyTo: Int?
    let imageURLs: [URL]

    init(_ content: String, mentions: [Mention] = [], floors: [Floor] = []) {
        let source = limitQuoteDepth(normalizeLineEndings(content: content))
        self.source = source
        let protected = MarkdownSource(source)
        var references: [Reference] = []
        var replyTo: Int?
        for match in source.matches(of: /(?<prefix>#{1,2})(?<id>\d+)/) {
            let start = match.range.lowerBound
            if start > source.startIndex, source[source.index(before: start)] == "#" { continue }
            guard !protected.protectsMention(match.range), let id = Int(match.id) else { continue }
            let mention: FloorMention
            if match.prefix == "##" {
                if replyTo == nil { replyTo = id }
                if let floor = floors.first(where: { $0.id == id }) { mention = .local(floor) }
                else if let posted = mentions.first(where: { $0.floorId == id }) { mention = .remote(posted) }
                else { continue }
            } else {
                guard let posted = mentions.first(where: { $0.holeId == id }) else { continue }
                mention = .remote(posted)
            }
            let kind = match.prefix == "##" ? "floor" : "hole"
            references.append(Reference(range: match.range, mention: mention, url: "danxi-mention://\(kind)/\(id)"))
        }
        self.references = references
        self.replyTo = replyTo

        var bodyStart = source.startIndex
        var bodyReferences = references[...]
        if let first = references.first, source[..<first.range.lowerBound].allSatisfy(\.isWhitespace) {
            leadingMention = first.mention
            bodyStart = first.range.upperBound
            bodyReferences = bodyReferences.dropFirst()
        } else {
            leadingMention = nil
        }
        var body = ""
        var mentionsByURL: [String: FloorMention] = [:]
        for reference in bodyReferences {
            body += source[bodyStart..<reference.range.lowerBound]
            body += "![\(source[reference.range])](\(reference.url))"
            mentionsByURL[reference.url] = reference.mention
            bodyStart = reference.range.upperBound
        }
        body += source[bodyStart...]
        self.document = body.allSatisfy(\.isWhitespace) ? nil : MarkdownDocument(body)
        self.mentionsByURL = mentionsByURL
        if source.contains("![") {
            let imageSources = MarkdownContent.imageSources(in: protected.replacingMath { _ in "x" })
            self.imageURLs = imageSources.compactMap { value in
                guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
                      scheme == "https" || scheme == "http" else { return nil }
                return url
            }
        } else {
            self.imageURLs = []
        }
    }

    func copyText(mentionLabel: (FloorMention) -> String) -> String {
        var text = source
        for reference in references.reversed() {
            text.replaceSubrange(reference.range, with: mentionLabel(reference.mention))
        }
        return replaceMarkdownTags(text)
    }
}

extension Floor {
    var collapse: Bool {
        deleted || !fold.isEmpty
    }
}
