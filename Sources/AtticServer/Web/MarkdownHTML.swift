import Foundation
import Markdown

/// Turns Markdown into HTML for a file's preview. A Markdown file is someone else's content,
/// so this writes only its own small set of tags: every piece of text is escaped, raw HTML in
/// the file is shown as text, links go only to http, https and mailto addresses, and images
/// become their alt text so opening a file never loads anything from another site.
struct MarkdownHTML: MarkupVisitor {
    typealias Result = String

    static func render(_ source: String) -> String {
        var writer = MarkdownHTML()
        return writer.visit(Document(parsing: source))
    }

    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }

    /// Only addresses that can't run script or reach into this site.
    static func safeLink(_ destination: String?) -> String? {
        guard let destination = destination?.trimmingCharacters(in: .whitespaces), !destination.isEmpty else { return nil }
        if destination.hasPrefix("#") { return destination }
        guard let url = URL(string: destination), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return destination
    }

    private mutating func children(_ markup: any Markup) -> String {
        markup.children.map { self.visit($0) }.joined()
    }

    mutating func defaultVisit(_ markup: any Markup) -> String { self.children(markup) }

    // Blocks
    mutating func visitDocument(_ document: Document) -> String { self.children(document) }
    mutating func visitParagraph(_ paragraph: Paragraph) -> String { "<p>\(self.children(paragraph))</p>\n" }
    mutating func visitHeading(_ heading: Heading) -> String {
        let level = min(max(heading.level, 1), 6)
        return "<h\(level)>\(self.children(heading))</h\(level)>\n"
    }
    mutating func visitBlockQuote(_ blockQuote: BlockQuote) -> String { "<blockquote>\n\(self.children(blockQuote))</blockquote>\n" }
    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) -> String { "<hr>\n" }
    mutating func visitCodeBlock(_ codeBlock: CodeBlock) -> String {
        let language = (codeBlock.language ?? "").filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "+" }
        let label = language.isEmpty ? "" : "<span class=\"md-lang\">\(Self.escape(language))</span>"
        return "<pre class=\"md-code\">\(label)<code>\(Self.escape(codeBlock.code))</code></pre>\n"
    }
    mutating func visitHTMLBlock(_ html: HTMLBlock) -> String { "<pre class=\"md-code\"><code>\(Self.escape(html.rawHTML))</code></pre>\n" }
    mutating func visitUnorderedList(_ list: UnorderedList) -> String {
        let tasks = list.listItems.contains { $0.checkbox != nil }
        return "<ul\(tasks ? " class=\"md-tasks\"" : "")>\n\(self.children(list))</ul>\n"
    }
    mutating func visitOrderedList(_ list: OrderedList) -> String {
        let start = list.startIndex == 1 ? "" : " start=\"\(list.startIndex)\""
        return "<ol\(start)>\n\(self.children(list))</ol>\n"
    }
    mutating func visitListItem(_ item: ListItem) -> String {
        // A one-paragraph item reads better without the paragraph's spacing.
        var body = self.children(item)
        if item.childCount == 1, item.child(at: 0) is Paragraph {
            body = String(body.dropFirst("<p>".count).dropLast("</p>\n".count))
        }
        switch item.checkbox {
        case .checked: return "<li><input type=\"checkbox\" checked disabled> \(body)</li>\n"
        case .unchecked: return "<li><input type=\"checkbox\" disabled> \(body)</li>\n"
        case nil: return "<li>\(body)</li>\n"
        }
    }

    // Tables
    mutating func visitTable(_ table: Table) -> String {
        let alignments = table.columnAlignments
        let writer = self
        func cells(_ row: some Markup, tag: String) -> String {
            row.children.enumerated().map { index, cell in
                var writer = writer
                var align = ""
                if index < alignments.count, let alignment = alignments[index] {
                    switch alignment {
                    case .left: align = " style=\"text-align:left\""
                    case .center: align = " style=\"text-align:center\""
                    case .right: align = " style=\"text-align:right\""
                    }
                }
                return "<\(tag)\(align)>\(writer.children(cell))</\(tag)>"
            }.joined()
        }
        let head = "<thead><tr>\(cells(table.head, tag: "th"))</tr></thead>"
        let rows = table.body.rows.map { "<tr>\(cells($0, tag: "td"))</tr>" }.joined(separator: "\n")
        return "<div class=\"md-table\"><table>\(head)<tbody>\(rows)</tbody></table></div>\n"
    }

    // Inline
    mutating func visitText(_ text: Markdown.Text) -> String { Self.escape(text.string) }
    mutating func visitEmphasis(_ emphasis: Emphasis) -> String { "<em>\(self.children(emphasis))</em>" }
    mutating func visitStrong(_ strong: Strong) -> String { "<strong>\(self.children(strong))</strong>" }
    mutating func visitStrikethrough(_ strikethrough: Strikethrough) -> String { "<del>\(self.children(strikethrough))</del>" }
    mutating func visitInlineCode(_ inlineCode: InlineCode) -> String { "<code>\(Self.escape(inlineCode.code))</code>" }
    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) -> String { "<code>\(Self.escape(inlineHTML.rawHTML))</code>" }
    mutating func visitLineBreak(_ lineBreak: LineBreak) -> String { "<br>\n" }
    mutating func visitSoftBreak(_ softBreak: SoftBreak) -> String { "\n" }
    mutating func visitLink(_ link: Markdown.Link) -> String {
        let text = self.children(link)
        guard let href = Self.safeLink(link.destination) else { return text }
        let external = href.hasPrefix("#") ? "" : " target=\"_blank\" rel=\"noopener noreferrer nofollow\""
        return "<a href=\"\(Self.escape(href))\"\(external)>\(text)</a>"
    }
    mutating func visitImage(_ image: Markdown.Image) -> String {
        let alt = image.plainText.isEmpty ? "image" : image.plainText
        return "<span class=\"md-image\" title=\"Images aren’t loaded in previews\">\(Self.escape(alt))</span>"
    }
    mutating func visitSymbolLink(_ symbolLink: SymbolLink) -> String { "<code>\(Self.escape(symbolLink.destination ?? ""))</code>" }
    mutating func visitBlockDirective(_ blockDirective: BlockDirective) -> String { self.children(blockDirective) }
}
