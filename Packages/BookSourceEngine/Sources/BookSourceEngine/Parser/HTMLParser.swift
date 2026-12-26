import Foundation

/// Lightweight, forgiving HTML DOM node designed for book-source scraping.
public final class HTMLNode {
    public enum Kind: Equatable {
        case document
        case element(String)
        case text(String)
    }

    public let kind: Kind
    public var attributes: [String: String]
    public private(set) weak var parent: HTMLNode?
    public private(set) var children: [HTMLNode] = []

    public init(kind: Kind, attributes: [String: String] = [:]) {
        self.kind = kind
        self.attributes = attributes
    }

    public var tagName: String? {
        if case .element(let tag) = kind { return tag }
        return nil
    }

    public var idAttribute: String? {
        attributes["id"]
    }

    public var classList: [String] {
        guard let cls = attributes["class"] else { return [] }
        return cls.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    public func hasClass(_ name: String) -> Bool {
        classList.contains(name)
    }

    public func attribute(_ name: String) -> String? {
        attributes[name.lowercased()]
    }

    public func appendChild(_ child: HTMLNode) {
        child.parent = self
        children.append(child)
    }

    public var elementChildren: [HTMLNode] {
        children.filter {
            if case .element = $0.kind { return true }
            return false
        }
    }

    /// Direct text children concatenated.
    public var ownText: String {
        children.compactMap { node -> String? in
            if case .text(let s) = node.kind { return s }
            return nil
        }.joined()
    }

    /// Direct text nodes as cleaned lines.
    public var textNodes: [String] {
        var parts: [String] = []
        for child in children {
            switch child.kind {
            case .text(let s):
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
            case .element(let tag) where tag == "br":
                parts.append("\n")
            default:
                break
            }
        }
        return parts
    }

    /// Full text content, converting `<br>` and block-level tags into line breaks for readable novel chapters.
    public var textContent: String {
        var buffer = ""
        collectText(into: &buffer)
        return buffer
    }

    private func collectText(into buffer: inout String) {
        switch kind {
        case .text(let s):
            buffer.append(s)
        case .document:
            for child in children { child.collectText(into: &buffer) }
        case .element(let tag):
            if tag == "script" || tag == "style" { return }
            if tag == "br" {
                buffer.append("\n")
                return
            }
            let isBlock = HTMLParser.blockTags.contains(tag)
            if isBlock && !buffer.isEmpty && !buffer.hasSuffix("\n") {
                buffer.append("\n")
            }
            for child in children {
                child.collectText(into: &buffer)
            }
            if isBlock && !buffer.hasSuffix("\n") {
                buffer.append("\n")
            }
        }
    }

    public var innerHTML: String {
        children.map { $0.outerHTML }.joined()
    }

    public var outerHTML: String {
        switch kind {
        case .document:
            return innerHTML
        case .text(let s):
            return s
        case .element(let tag):
            var result = "<\(tag)"
            for (k, v) in attributes.sorted(by: { $0.key < $1.key }) {
                result += " \(k)=\"\(v)\""
            }
            if HTMLParser.voidTags.contains(tag) {
                return result + " />"
            }
            result += ">"
            result += innerHTML
            result += "</\(tag)>"
            return result
        }
    }

    public func descendants(includingSelf: Bool = false) -> [HTMLNode] {
        var out: [HTMLNode] = []
        if includingSelf { out.append(self) }
        func walk(_ node: HTMLNode) {
            for child in node.children {
                out.append(child)
                walk(child)
            }
        }
        walk(self)
        return out
    }

    public func elementDescendants(includingSelf: Bool = false) -> [HTMLNode] {
        descendants(includingSelf: includingSelf).filter { $0.tagName != nil }
    }
}

/// Forgiving HTML parser built for real-world Chinese novel sites.
public enum HTMLParser {
    static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input",
        "link", "meta", "param", "source", "track", "wbr"
    ]

    static let blockTags: Set<String> = [
        "p", "div", "section", "article", "header", "footer", "main", "aside",
        "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "dd", "dt", "dl",
        "tr", "blockquote", "pre", "hr"
    ]

    private static let rawTextTags: Set<String> = ["script", "style", "textarea", "title"]

    public static func parse(_ html: String) -> HTMLNode {
        let root = HTMLNode(kind: .document)
        var stack: [HTMLNode] = [root]

        let chars = Array(html.unicodeScalars)
        let count = chars.count
        var i = 0

        func scalarAt(_ idx: Int) -> UnicodeScalar { chars[idx] }

        func appendText(_ raw: String) {
            guard !raw.isEmpty else { return }
            let decoded = decodeEntities(raw)
            stack.last?.appendChild(HTMLNode(kind: .text(decoded)))
        }

        while i < count {
            if scalarAt(i) == "<" {
                // Comment <!-- ... -->
                if i + 3 < count,
                   scalarAt(i + 1) == "!",
                   scalarAt(i + 2) == "-",
                   scalarAt(i + 3) == "-" {
                    i += 4
                    while i + 2 < count {
                        if scalarAt(i) == "-" && scalarAt(i + 1) == "-" && scalarAt(i + 2) == ">" {
                            i += 3
                            break
                        }
                        i += 1
                    }
                    continue
                }

                // DOCTYPE or processing instruction <! ... > or <? ... >
                if i + 1 < count, (scalarAt(i + 1) == "!" || scalarAt(i + 1) == "?") {
                    while i < count && scalarAt(i) != ">" { i += 1 }
                    if i < count { i += 1 }
                    continue
                }

                // Closing tag </tag>
                if i + 1 < count, scalarAt(i + 1) == "/" {
                    i += 2
                    let nameStart = i
                    while i < count && scalarAt(i) != ">" && !isWhitespace(scalarAt(i)) {
                        i += 1
                    }
                    let closeTag = stringFrom(chars, nameStart, i).lowercased()
                    while i < count && scalarAt(i) != ">" { i += 1 }
                    if i < count { i += 1 }

                    // Pop up to matching open tag (if present in stack)
                    if let matchIndex = stack.lastIndex(where: { $0.tagName == closeTag }), matchIndex > 0 {
                        stack.removeSubrange(matchIndex..<stack.count)
                    }
                    continue
                }

                // Opening tag <tag attr="val">
                if i + 1 < count, isTagStart(scalarAt(i + 1)) {
                    i += 1
                    let nameStart = i
                    while i < count && isTagChar(scalarAt(i)) { i += 1 }
                    let tagName = stringFrom(chars, nameStart, i).lowercased()

                    var attrs: [String: String] = [:]
                    var selfClosing = false

                    while i < count {
                        while i < count && isWhitespace(scalarAt(i)) { i += 1 }
                        if i >= count { break }
                        if scalarAt(i) == ">" {
                            i += 1
                            break
                        }
                        if scalarAt(i) == "/" {
                            selfClosing = true
                            i += 1
                            if i < count && scalarAt(i) == ">" {
                                i += 1
                                break
                            }
                            continue
                        }

                        // Attribute name
                        let attrStart = i
                        while i < count && scalarAt(i) != "=" && scalarAt(i) != ">" && scalarAt(i) != "/" && !isWhitespace(scalarAt(i)) {
                            i += 1
                        }
                        let attrName = stringFrom(chars, attrStart, i).lowercased()
                        while i < count && isWhitespace(scalarAt(i)) { i += 1 }

                        var attrValue = ""
                        if i < count && scalarAt(i) == "=" {
                            i += 1
                            while i < count && isWhitespace(scalarAt(i)) { i += 1 }
                            if i < count && (scalarAt(i) == "\"" || scalarAt(i) == "'") {
                                let quote = scalarAt(i)
                                i += 1
                                let valStart = i
                                while i < count && scalarAt(i) != quote { i += 1 }
                                attrValue = decodeEntities(stringFrom(chars, valStart, i))
                                if i < count { i += 1 }
                            } else {
                                let valStart = i
                                while i < count && !isWhitespace(scalarAt(i)) && scalarAt(i) != ">" {
                                    i += 1
                                }
                                attrValue = decodeEntities(stringFrom(chars, valStart, i))
                            }
                        }

                        if !attrName.isEmpty {
                            attrs[attrName] = attrValue
                        }
                    }

                    // Auto-close implicit tags like <p> inside <p>, <li> inside <li>, <dd> inside <dd>
                    if (tagName == "p" || tagName == "li" || tagName == "dd" || tagName == "dt"),
                       let topTag = stack.last?.tagName, topTag == tagName {
                        stack.removeLast()
                    }

                    let node = HTMLNode(kind: .element(tagName), attributes: attrs)
                    stack.last?.appendChild(node)

                    if !selfClosing && !voidTags.contains(tagName) {
                        if rawTextTags.contains(tagName) {
                            // Consume raw text until </tagName>
                            let rawStart = i
                            let needle = "</\(tagName)"
                            let needleScalars = Array(needle.unicodeScalars)
                            while i < count {
                                if scalarAt(i) == "<" && matchesCaseInsensitive(chars, at: i, needle: needleScalars) {
                                    break
                                }
                                i += 1
                            }
                            let rawContent = stringFrom(chars, rawStart, i)
                            if !rawContent.isEmpty {
                                node.appendChild(HTMLNode(kind: .text(rawContent)))
                            }
                            while i < count && scalarAt(i) != ">" { i += 1 }
                            if i < count { i += 1 }
                        } else {
                            stack.append(node)
                        }
                    }
                    continue
                }

                // Stray '<'
                appendText("<")
                i += 1
            } else {
                let textStart = i
                while i < count && scalarAt(i) != "<" { i += 1 }
                appendText(stringFrom(chars, textStart, i))
            }
        }

        return root
    }

    public static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        result.reserveCapacity(text.count)

        let scalars = Array(text.unicodeScalars)
        let n = scalars.count
        var i = 0

        while i < n {
            if scalars[i] == "&" {
                var j = i + 1
                while j < n && j - i <= 12 && scalars[j] != ";" && scalars[j] != "&" {
                    j += 1
                }
                if j < n && scalars[j] == ";" {
                    let entity = stringFrom(scalars, i + 1, j)
                    if let decoded = decodeSingleEntity(entity) {
                        result.append(decoded)
                        i = j + 1
                        continue
                    }
                }
            }
            result.unicodeScalars.append(scalars[i])
            i += 1
        }
        return result
    }

    private static func decodeSingleEntity(_ entity: String) -> String? {
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
            if let code = UInt32(entity.dropFirst(2), radix: 16), let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return nil
        }
        if entity.hasPrefix("#") {
            if let code = UInt32(entity.dropFirst(1)), let scalar = UnicodeScalar(code) {
                return String(scalar)
            }
            return nil
        }
        switch entity {
        case "nbsp": return " "
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "mdash": return "—"
        case "ndash": return "–"
        case "hellip": return "…"
        case "ldquo": return "“"
        case "rdquo": return "”"
        case "lsquo": return "‘"
        case "rsquo": return "’"
        case "copy": return "©"
        case "ensp": return " "
        case "emsp": return "　"
        default: return nil
        }
    }

    private static func isWhitespace(_ s: UnicodeScalar) -> Bool {
        s == " " || s == "\n" || s == "\r" || s == "\t"
    }

    private static func isTagStart(_ s: UnicodeScalar) -> Bool {
        (s >= "a" && s <= "z") || (s >= "A" && s <= "Z")
    }

    private static func isTagChar(_ s: UnicodeScalar) -> Bool {
        isTagStart(s) || (s >= "0" && s <= "9") || s == "-" || s == "_" || s == ":"
    }

    private static func stringFrom(_ scalars: [UnicodeScalar], _ start: Int, _ end: Int) -> String {
        guard start < end else { return "" }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars[start..<end])
        return String(view)
    }

    private static func matchesCaseInsensitive(_ scalars: [UnicodeScalar], at index: Int, needle: [UnicodeScalar]) -> Bool {
        guard index + needle.count <= scalars.count else { return false }
        for offset in 0..<needle.count {
            let a = Character(scalars[index + offset]).lowercased()
            let b = Character(needle[offset]).lowercased()
            if a != b { return false }
        }
        return true
    }
}
