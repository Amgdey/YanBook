import Foundation

/// CSS selector evaluator supporting tag, #id, .class, [attr], combinators (` `, `>`, `+`, `~`),
/// comma-separated lists, and common pseudo-classes (`:first-child`, `:last-child`, `:nth-child`, `:not`).
public enum CSSSelector {
    public static func select(_ selector: String, in root: HTMLNode) -> [HTMLNode] {
        let groups = splitTopLevel(selector, separator: ",")
        var results: [HTMLNode] = []
        var seen: Set<ObjectIdentifier> = []

        for group in groups {
            let trimmed = group.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let chain = parseChain(trimmed)
            guard !chain.isEmpty else { continue }

            let candidates = root.elementDescendants(includingSelf: root.tagName != nil)
            for node in candidates {
                if matchesChain(node: node, chain: chain, at: chain.count - 1, scopeRoot: root) {
                    let oid = ObjectIdentifier(node)
                    if seen.insert(oid).inserted {
                        results.append(node)
                    }
                }
            }
        }
        return results
    }

    // MARK: - AST

    private enum Combinator {
        case descendant   // space
        case child        // >
        case adjacent     // +
        case generalSibling // ~
    }

    private struct ChainStep {
        var combinatorFromPrev: Combinator?
        var compound: CompoundSelector
    }

    private struct CompoundSelector {
        var tag: String?
        var id: String?
        var classes: [String] = []
        var attributes: [AttrCondition] = []
        var pseudos: [PseudoCondition] = []
    }

    private struct AttrCondition {
        enum Op { case exists, equals, contains, prefix, suffix }
        var name: String
        var op: Op
        var value: String
    }

    private enum PseudoCondition {
        case firstChild
        case lastChild
        case nthChild(Int)
        case not(String)
    }

    // MARK: - Matching

    private static func matchesChain(node: HTMLNode, chain: [ChainStep], at index: Int, scopeRoot: HTMLNode) -> Bool {
        let step = chain[index]
        guard matchesCompound(node: node, compound: step.compound) else { return false }
        if index == 0 { return true }

        guard let combinator = step.combinatorFromPrev else { return true }
        switch combinator {
        case .child:
            guard let parent = node.parent, parent.tagName != nil else { return false }
            return matchesChain(node: parent, chain: chain, at: index - 1, scopeRoot: scopeRoot)

        case .descendant:
            var cursor = node.parent
            while let current = cursor {
                if current.tagName != nil && matchesChain(node: current, chain: chain, at: index - 1, scopeRoot: scopeRoot) {
                    return true
                }
                if current === scopeRoot { break }
                cursor = current.parent
            }
            return false

        case .adjacent:
            guard let prev = previousElementSibling(of: node) else { return false }
            return matchesChain(node: prev, chain: chain, at: index - 1, scopeRoot: scopeRoot)

        case .generalSibling:
            var cursor = previousElementSibling(of: node)
            while let prev = cursor {
                if matchesChain(node: prev, chain: chain, at: index - 1, scopeRoot: scopeRoot) {
                    return true
                }
                cursor = previousElementSibling(of: prev)
            }
            return false
        }
    }

    private static func matchesCompound(node: HTMLNode, compound: CompoundSelector) -> Bool {
        guard let tag = node.tagName else { return false }
        if let expectedTag = compound.tag, expectedTag != "*", expectedTag != tag {
            return false
        }
        if let expectedId = compound.id, node.idAttribute != expectedId {
            return false
        }
        for cls in compound.classes {
            if !node.hasClass(cls) { return false }
        }
        for attr in compound.attributes {
            guard let val = node.attribute(attr.name) else { return false }
            switch attr.op {
            case .exists: break
            case .equals: if val != attr.value { return false }
            case .contains: if !val.contains(attr.value) { return false }
            case .prefix: if !val.hasPrefix(attr.value) { return false }
            case .suffix: if !val.hasSuffix(attr.value) { return false }
            }
        }
        for pseudo in compound.pseudos {
            switch pseudo {
            case .firstChild:
                guard let siblings = node.parent?.elementChildren, siblings.first === node else { return false }
            case .lastChild:
                guard let siblings = node.parent?.elementChildren, siblings.last === node else { return false }
            case .nthChild(let n):
                guard let siblings = node.parent?.elementChildren,
                      n >= 1, n <= siblings.count,
                      siblings[n - 1] === node else { return false }
            case .not(let inner):
                let innerCompound = parseCompound(inner)
                if matchesCompound(node: node, compound: innerCompound) { return false }
            }
        }
        return true
    }

    private static func previousElementSibling(of node: HTMLNode) -> HTMLNode? {
        guard let siblings = node.parent?.elementChildren,
              let idx = siblings.firstIndex(where: { $0 === node }),
              idx > 0 else { return nil }
        return siblings[idx - 1]
    }

    // MARK: - Parsing

    private static func parseChain(_ raw: String) -> [ChainStep] {
        var steps: [ChainStep] = []
        var pendingCombinator: Combinator? = nil
        var token = ""
        var bracketDepth = 0
        var parenDepth = 0
        var inQuote: Character? = nil

        func flushToken() {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            token = ""
            guard !trimmed.isEmpty else { return }
            steps.append(ChainStep(combinatorFromPrev: pendingCombinator, compound: parseCompound(trimmed)))
            pendingCombinator = nil
        }

        for ch in raw {
            if let q = inQuote {
                token.append(ch)
                if ch == q { inQuote = nil }
                continue
            }
            if ch == "\"" || ch == "'" {
                inQuote = ch
                token.append(ch)
                continue
            }
            if ch == "[" { bracketDepth += 1; token.append(ch); continue }
            if ch == "]" { bracketDepth = max(0, bracketDepth - 1); token.append(ch); continue }
            if ch == "(" { parenDepth += 1; token.append(ch); continue }
            if ch == ")" { parenDepth = max(0, parenDepth - 1); token.append(ch); continue }

            if bracketDepth == 0 && parenDepth == 0 {
                if ch == ">" || ch == "+" || ch == "~" {
                    flushToken()
                    switch ch {
                    case ">": pendingCombinator = .child
                    case "+": pendingCombinator = .adjacent
                    case "~": pendingCombinator = .generalSibling
                    default: break
                    }
                    continue
                }
                if ch.isWhitespace {
                    if !token.isEmpty {
                        flushToken()
                        if pendingCombinator == nil {
                            pendingCombinator = .descendant
                        }
                    }
                    continue
                }
            }
            token.append(ch)
        }
        flushToken()
        return steps
    }

    private static func parseCompound(_ raw: String) -> CompoundSelector {
        var compound = CompoundSelector()
        let chars = Array(raw)
        let n = chars.count
        var i = 0

        func readIdentifier() -> String {
            let start = i
            while i < n && !["#", ".", "[", ":", " ", ">", "+", "~"].contains(chars[i]) {
                i += 1
            }
            return String(chars[start..<i])
        }

        if i < n && !["#", ".", "[", ":"].contains(chars[i]) {
            let tag = readIdentifier().lowercased()
            if !tag.isEmpty { compound.tag = tag }
        }

        while i < n {
            let ch = chars[i]
            if ch == "#" {
                i += 1
                compound.id = readIdentifier()
            } else if ch == "." {
                i += 1
                let cls = readIdentifier()
                if !cls.isEmpty { compound.classes.append(cls) }
            } else if ch == "[" {
                i += 1
                let start = i
                while i < n && chars[i] != "]" { i += 1 }
                let inside = String(chars[start..<i]).trimmingCharacters(in: .whitespaces)
                if i < n { i += 1 }
                if let attr = parseAttrCondition(inside) {
                    compound.attributes.append(attr)
                }
            } else if ch == ":" {
                i += 1
                let nameStart = i
                while i < n && chars[i] != "(" && !["#", ".", "[", ":"].contains(chars[i]) {
                    i += 1
                }
                let pseudoName = String(chars[nameStart..<i]).lowercased()
                var arg = ""
                if i < n && chars[i] == "(" {
                    i += 1
                    let argStart = i
                    var depth = 1
                    while i < n && depth > 0 {
                        if chars[i] == "(" { depth += 1 }
                        else if chars[i] == ")" { depth -= 1 }
                        if depth > 0 { i += 1 }
                    }
                    arg = String(chars[argStart..<i]).trimmingCharacters(in: .whitespaces)
                    if i < n { i += 1 }
                }
                switch pseudoName {
                case "first-child": compound.pseudos.append(.firstChild)
                case "last-child": compound.pseudos.append(.lastChild)
                case "nth-child":
                    if let num = Int(arg) { compound.pseudos.append(.nthChild(num)) }
                case "not":
                    if !arg.isEmpty { compound.pseudos.append(.not(arg)) }
                default: break
                }
            } else {
                i += 1
            }
        }
        return compound
    }

    private static func parseAttrCondition(_ inside: String) -> AttrCondition? {
        for (opStr, op) in [("*=", AttrCondition.Op.contains),
                            ("^=", AttrCondition.Op.prefix),
                            ("$=", AttrCondition.Op.suffix),
                            ("=", AttrCondition.Op.equals)] {
            if let range = inside.range(of: opStr) {
                let name = String(inside[..<range.lowerBound]).trimmingCharacters(in: .whitespaces).lowercased()
                var val = String(inside[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                if (val.hasPrefix("\"") && val.hasSuffix("\"")) || (val.hasPrefix("'") && val.hasSuffix("'")) {
                    val = String(val.dropFirst().dropLast())
                }
                return AttrCondition(name: name, op: op, value: val)
            }
        }
        guard !inside.isEmpty else { return nil }
        return AttrCondition(name: inside.lowercased(), op: .exists, value: "")
    }

    private static func splitTopLevel(_ s: String, separator: Character) -> [String] {
        var result: [String] = []
        var current = ""
        var bracket = 0
        var paren = 0
        var quote: Character? = nil

        for ch in s {
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
                continue
            }
            if ch == "\"" || ch == "'" { quote = ch; current.append(ch); continue }
            if ch == "[" { bracket += 1 }
            else if ch == "]" { bracket = max(0, bracket - 1) }
            else if ch == "(" { paren += 1 }
            else if ch == ")" { paren = max(0, paren - 1) }

            if ch == separator && bracket == 0 && paren == 0 {
                result.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        result.append(current)
        return result
    }
}
