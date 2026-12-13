import Foundation

/// The branded 1200×630 picture for a link: a tile with the file's icon (or its cover art
/// or first page), its kind and size, its name, and who it's from. Drawn as SVG, which
/// `vips` turns into the JPEG.
enum PreviewCard {
    static let width = 1200
    static let height = 630

    /// Characters per line of the name at its size, and how many lines it gets.
    static let lineLength = 20
    static let maxLines = 3

    struct Content {
        /// The file or folder's name; nil for the card that says nothing about the link.
        var name: String?
        /// "WAV AUDIO · 4 MB"
        var label: String
        var footer: String
        /// An icon in `/icons.svg`.
        var icon: String
        /// Cover art or a first page, already small: PNG or JPEG bytes.
        var art: Data?
        var artType = "image/png"
    }

    static func svg(_ content: Content, resources: String) -> String {
        let night = "#0F1228", night2 = "#1B234F", ink = "#FFF6E6", ink2 = "#B7B2AD", highlight = "#FFC25A"
        let lines = self.lines(content.name ?? "Shared privately from Attic")
        let fontSize = 52, lineHeight = 62
        let blockHeight = 30 + 26 + lines.count * lineHeight
        let top = 300 - blockHeight / 2
        let font = "Inter, 'Inter Variable', 'DejaVu Sans', sans-serif"

        var tile: String
        if let art = content.art {
            tile = """
            <image x="110" y="135" width="360" height="360" preserveAspectRatio="xMidYMid meet" \
            href="data:\(content.artType);base64,\(art.base64EncodedString())"/>
            """
        } else {
            tile = """
            <g transform="translate(194 219) scale(8)" fill="none" stroke="\(highlight)" stroke-width="1.25" \
            stroke-linecap="round" stroke-linejoin="round">\(self.iconBody(content.icon, resources: resources))</g>
            """
        }
        tile = """
        <rect x="90" y="115" width="400" height="400" rx="40" fill="#FFFFFF" fill-opacity="0.07" \
        stroke="#FFFFFF" stroke-opacity="0.12" stroke-width="2"/>
        \(tile)
        """

        var text = """
        <text x="560" y="\(top + 26)" font-family="\(font)" font-size="24" font-weight="600" \
        letter-spacing="2" fill="\(highlight)">\(self.escape(content.label.uppercased()))</text>
        """
        for (index, line) in lines.enumerated() {
            let baseline: Int = top + 48 + fontSize + index * lineHeight
            text += """

            <text x="558" y="\(baseline)" font-family="\(font)" \
            font-size="\(fontSize)" font-weight="700" fill="\(ink)">\(self.escape(line))</text>
            """
        }

        return """
        <svg xmlns="http://www.w3.org/2000/svg" width="\(self.width)" height="\(self.height)" viewBox="0 0 \(self.width) \(self.height)">
        <defs>
        <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="\(night)"/><stop offset="1" stop-color="\(night2)"/></linearGradient>
        <radialGradient id="glow" cx="290" cy="330" r="420" gradientUnits="userSpaceOnUse"><stop offset="0" stop-color="#FF9A3D" stop-opacity="0.22"/><stop offset="1" stop-color="#FF9A3D" stop-opacity="0"/></radialGradient>
        </defs>
        <rect width="\(self.width)" height="\(self.height)" fill="url(#bg)"/>
        <rect width="\(self.width)" height="\(self.height)" fill="url(#glow)"/>
        \(tile)
        \(text)
        \(self.mark(resources: resources, x: 560, y: 478, size: 56))
        <text x="630" y="516" font-family="\(font)" font-size="26" font-weight="500" fill="\(ink2)">\(self.escape(content.footer))</text>
        </svg>
        """
    }

    /// The name broken into lines at spaces, dashes, underscores and dots, with the middle
    /// cut out (keeping the extension) when it's too long for the card.
    static func lines(_ name: String) -> [String] {
        var text = name.replacingOccurrences(of: "\n", with: " ")
        let room = self.lineLength * self.maxLines - 2
        if text.count > room {
            let tail = 9
            text = String(text.prefix(room - tail - 1)) + "…" + String(text.suffix(tail))
        }
        var lines: [String] = []
        var current = ""
        var word = ""
        func flushWord() {
            while word.count > self.lineLength {
                if !current.isEmpty { lines.append(current); current = "" }
                lines.append(String(word.prefix(self.lineLength)))
                word = String(word.dropFirst(self.lineLength))
            }
            if current.count + word.count > self.lineLength, !current.isEmpty {
                lines.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            }
            current += word
            word = ""
        }
        for character in text {
            word.append(character)
            if " -_.".contains(character) { flushWord() }
        }
        flushWord()
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(current.trimmingCharacters(in: .whitespaces)) }
        if lines.count > self.maxLines {
            lines = Array(lines.prefix(self.maxLines))
            lines[self.maxLines - 1] = String(lines[self.maxLines - 1].prefix(self.lineLength - 1)) + "…"
        }
        return lines.isEmpty ? [""] : lines
    }

    static func escape(_ text: String) -> String {
        var result = ""
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            default:
                // Control characters aren't allowed in XML at all.
                if character.unicodeScalars.allSatisfy({ $0.value >= 0x20 || $0 == "\t" }) { result.append(character) }
            }
        }
        return result
    }

    /// The paths inside an icon's `<symbol>` in `/icons.svg`.
    static func iconBody(_ name: String, resources: String) -> String {
        guard let sprite = try? String(contentsOfFile: resources + "Public/icons.svg", encoding: .utf8),
              let id = sprite.range(of: "id=\"\(name)\""),
              let start = sprite[id.upperBound...].firstIndex(of: ">"),
              let end = sprite[start...].range(of: "</symbol>")
        else { return #"<path d="M6.5 3.5h7l4 4v12a1 1 0 0 1-1 1h-10a1 1 0 0 1-1-1v-15a1 1 0 0 1 1-1Z"/>"# }
        return String(sprite[sprite.index(after: start)..<end.lowerBound])
    }

    /// Attic's mark for a dark background.
    static func mark(resources: String, x: Int, y: Int, size: Int) -> String {
        guard let svg = try? String(contentsOfFile: resources + "Public/mark-on-dark.svg", encoding: .utf8),
              let open = svg.range(of: "<svg"),
              let openEnd = svg[open.upperBound...].firstIndex(of: ">"),
              let close = svg.range(of: "</svg>", options: .backwards)
        else { return "" }
        let body = svg[svg.index(after: openEnd)..<close.lowerBound]
        return #"<svg x="\#(x)" y="\#(y)" width="\#(size)" height="\#(size)" viewBox="152 156 720 710">\#(body)</svg>"#
    }
}
