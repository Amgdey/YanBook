import Foundation

/// Pragmatic XPath evaluator tailored for Legado and Xiangse book source rules.
/// Supports `//`, `/`, `.`, `*`, `[@attr='val']`, `[contains(@attr,'val')]`, `[n]`, `[last()]`,
/// `/text()`, `/@attr`, and union `|`.
public enum XPathEvaluator {
    public enum Result {
        case nodes([HTMLNode])
        case strings([String])
    }

    public static func evaluate(_ expression: String, in root: HTMLNode) -> Result {
        let unions = expression.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if unions.count > 1 {
            var allNodes: [HTMLNode] = []
            var allStrings: [String] = []
            for part in unions where !part.isEmpty {
                switch evaluateSingle(part, in: root) {
                case .nodes(let n): allNodes.append(contentsOf: n)
                case .strings(let s): allStrings.append(contentsOf: s)
                }
            }
            return allStrings.isEmpty ? .nodes(allNodes) : .strings(allStrings)
        }
        return evaluateSingle(expression.trimmingCharacters(in: .whitespacesAndNewlines), in: root)
    }

    private static func evaluateSingle(_ expr: String, in root: HTMLNode) -> Result {
        let clean = expr
        if clean.hasPrefix("string(") && clean.hasSuffix(")") {
            let inner = String(clean.dropFirst(7).dropLast())
            let innerRes = evaluateSingle(inner, in: root)
            switch innerRes {
            case .strings(let s): return .strings([s.joined()])
            case .nodes(let n): return .strings([n.map { $0.textContent }.joined()])
            }
        }

        let steps = tokenizeSteps(clean)
        var currentNodes: [HTMLNode] = [root]

        for (idx, step) in steps.enumerated() {
            if step.token == "text()" {
                let texts = currentNodes.flatMap { node -> [String] in
                    let t = node.textContent.trimmingCharacters(in: .whitespacesAndNewlines)
                    return t.isEmpty ? [] : [t]
                }
                return .strings(texts)
            }
            if step.token.hasPrefix("@") {
                let attrName = String(step.token.dropFirst())
                let vals = currentNodes.compactMap { $0.attribute(attrName) }
                return .strings(vals)
            }
            if step.token == "." {
                continue
            }
            if step.token == ".." {
                currentNodes = currentNodes.compactMap { $0.parent }
                continue
            }

            let (tagName, predicates) = parseTagAndPredicates(step.token)
            var nextNodes: [HTMLNode] = []
            var seen: Set<ObjectIdentifier> = []

            for base in currentNodes {
                let candidates: [HTMLNode]
                if step.isDescendant {
                    candidates = base.elementDescendants(includingSelf: idx == 0 && base.tagName != nil)
                } else {
                    candidates = base.elementChildren
                }
                var matched = candidates.filter { node in
                    tagName == "*" || node.tagName == tagName
                }
                for predicate in predicates {
                    matched = applyPredicate(predicate, to: matched)
                }
                for node in matched {
                    let oid = ObjectIdentifier(node)
                    if seen.insert(oid).inserted {
                        nextNodes.append(node)
                    }
                }
            }
            currentNodes = nextNodes
        }

        return .nodes(currentNodes)
    }

    private struct Step {
        var isDescendant: Bool
        var token: String
    }

    private static func tokenizeSteps(_ expr: String) -> [Step] {
        var steps: [Step] = []
        let chars = Array(expr)
        let n = chars.count
        var i = 0

        while i < n {
            var isDescendant = false
            if chars[i] == "/" {
                if i + 1 < n && chars[i + 1] == "/" {
                    isDescendant = true
                    i += 2
                } else {
                    i += 1
                }
            }
            let start = i
            var bracket = 0
            var quote: Character? = nil
            while i < n {
                let ch = chars[i]
                if let q = quote {
                    if ch == q { quote = nil }
                    i += 1
                    continue
                }
                if ch == "'" || ch == "\"" { quote = ch; i += 1; continue }
                if ch == "[" { bracket += 1 }
                else if ch == "]" { bracket = max(0, bracket - 1) }
                else if ch == "/" && bracket == 0 { break }
                i += 1
            }
            let token = String(chars[start..<i]).trimmingCharacters(in: .whitespaces)
            if !token.isEmpty {
                steps.append(Step(isDescendant: isDescendant, token: token))
            }
        }
        return steps
    }

    private static func parseTagAndPredicates(_ token: String) -> (String, [String]) {
        guard let firstBracket = token.firstIndex(of: "[") else {
            return (token.lowercased(), [])
        }
        let tag = String(token[..<firstBracket]).lowercased()
        var predicates: [String] = []
        var rest = token[firstBracket...]
        while let open = rest.firstIndex(of: "[") {
            rest = rest[rest.index(after: open)...]
            var depth = 1
            var cursor = rest.startIndex
            while cursor < rest.endIndex && depth > 0 {
                if rest[cursor] == "[" { depth += 1 }
                else if rest[cursor] == "]" { depth -= 1 }
                if depth > 0 { cursor = rest.index(after: cursor) }
            }
            predicates.append(String(rest[..<cursor]).trimmingCharacters(in: .whitespaces))
            if cursor < rest.endIndex {
                rest = rest[rest.index(after: cursor)...]
            } else {
                break
            }
        }
        return (tag.isEmpty ? "*" : tag, predicates)
    }

    private static func applyPredicate(_ pred: String, to nodes: [HTMLNode]) -> [HTMLNode] {
        // 1-based index: [1], [2]
        if let idx = Int(pred) {
            let zeroBased = idx - 1
            return nodes.indices.contains(zeroBased) ? [nodes[zeroBased]] : []
        }
        if pred == "last()" {
            return nodes.last.map { [$0] } ?? []
        }
        // position() > N
        if pred.hasPrefix("position()") {
            let cleaned = pred.replacingOccurrences(of: " ", with: "")
            if cleaned.hasPrefix("position()>"), let num = Int(cleaned.dropFirst("position()>".count)) {
                return num < nodes.count ? Array(nodes.dropFirst(num)) : []
            }
        }
        // contains(@attr, 'val')
        if pred.hasPrefix("contains(") && pred.hasSuffix(")") {
            let inner = String(pred.dropFirst(9).dropLast())
            let parts = inner.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 {
                let target = parts[0]
                let needle = stripQuotes(parts[1])
                return nodes.filter { node in
                    if target.hasPrefix("@") {
                        return node.attribute(String(target.dropFirst()))?.contains(needle) == true
                    } else if target == "." || target == "text()" {
                        return node.textContent.contains(needle)
                    }
                    return false
                }
            }
        }
        // @attr='val' or @attr="val"
        if pred.hasPrefix("@") {
            if let eq = pred.firstIndex(of: "=") {
                let attr = String(pred[pred.index(after: pred.startIndex)..<eq]).trimmingCharacters(in: .whitespaces)
                let val = stripQuotes(String(pred[pred.index(after: eq)...]).trimmingCharacters(in: .whitespaces))
                return nodes.filter { $0.attribute(attr) == val }
            } else {
                let attr = String(pred.dropFirst()).trimmingCharacters(in: .whitespaces)
                return nodes.filter { $0.attribute(attr) != nil }
            }
        }
        return nodes
    }

    private static func stripQuotes(_ s: String) -> String {
        if (s.hasPrefix("'") && s.hasSuffix("'")) || (s.hasPrefix("\"") && s.hasSuffix("\"")) {
            return String(s.dropFirst().dropLast())
        }
        return s
    }
}
