import Foundation
import JavaScriptCore

/// Represents an item returned by a list rule (either an HTML element, a JSON value, or raw text).
public enum RuleContext {
    case html(HTMLNode, raw: String)
    case json(Any, raw: String)
    case text(String)

    public static func from(raw: String) -> RuleContext {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) ||
           (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
           let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            return .json(obj, raw: raw)
        }
        return .html(HTMLParser.parse(raw), raw: raw)
    }

    public var rawString: String {
        switch self {
        case .html(let node, _): return node.outerHTML
        case .json(let obj, _): return JSONPathEvaluator.stringify(obj)
        case .text(let s): return s
        }
    }
}

/// Core Legado 3.0 rule evaluator supporting Default (`@`), CSS (`@css:`), XPath (`@XPath:` / `//`),
/// JSONPath (`@json:` / `$.`), Regex (`##pat##rep`), Combinators (`||`, `&&`), and JavaScript (`@js:` / `<js>`).
public final class RuleAnalyzer {
    public let context: RuleContext
    public let baseUrl: String

    public init(content: String, baseUrl: String) {
        self.context = RuleContext.from(raw: content)
        self.baseUrl = baseUrl
    }

    public init(context: RuleContext, baseUrl: String) {
        self.context = context
        self.baseUrl = baseUrl
    }

    // MARK: - Public API

    /// Evaluates a rule that produces a list of sub-contexts (e.g., `bookList`, `chapterList`).
    public func getElements(_ rule: String?) -> [RuleContext] {
        guard let rawRule = rule?.trimmingCharacters(in: .whitespacesAndNewlines), !rawRule.isEmpty else {
            return []
        }

        // Handle `||` fallback
        let orParts = splitCombinator(rawRule, operator: "||")
        if orParts.count > 1 {
            for part in orParts {
                let items = getElements(part)
                if !items.isEmpty { return items }
            }
            return []
        }

        // Handle `&&` concat
        let andParts = splitCombinator(rawRule, operator: "&&")
        if andParts.count > 1 {
            return andParts.flatMap { getElements($0) }
        }

        // Strip leading `-` (Legado reverse list flag)
        var working = rawRule
        var shouldReverse = false
        if working.hasPrefix("-") {
            shouldReverse = true
            working = String(working.dropFirst()).trimmingCharacters(in: .whitespaces)
        } else if working.hasPrefix("+") {
            working = String(working.dropFirst()).trimmingCharacters(in: .whitespaces)
        }

        var results: [RuleContext] = []

        if working.hasPrefix("@json:") || working.hasPrefix("$.") || working.hasPrefix("$[") {
            if case .json(let obj, _) = context {
                let matches = JSONPathEvaluator.evaluate(working, on: obj)
                results = matches.flatMap { item -> [RuleContext] in
                    if let arr = item as? [Any] {
                        return arr.map { .json($0, raw: JSONPathEvaluator.stringify($0)) }
                    }
                    return [.json(item, raw: JSONPathEvaluator.stringify(item))]
                }
            }
        } else if working.hasPrefix("@XPath:") || working.hasPrefix("//") || working.hasPrefix("./") {
            let expr = working.hasPrefix("@XPath:") ? String(working.dropFirst(7)) : working
            if case .html(let root, _) = context {
                switch XPathEvaluator.evaluate(expr, in: root) {
                case .nodes(let nodes):
                    results = nodes.map { .html($0, raw: $0.outerHTML) }
                case .strings(let strs):
                    results = strs.map { .text($0) }
                }
            }
        } else if working.hasPrefix("@css:") {
            let expr = String(working.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if case .html(let root, _) = context {
                results = CSSSelector.select(expr, in: root).map { .html($0, raw: $0.outerHTML) }
            }
        } else {
            // Default Legado rule or plain CSS
            switch context {
            case .html(let root, _):
                let nodes = evaluateDefaultNodes(working, in: root)
                results = nodes.map { .html($0, raw: $0.outerHTML) }
            case .json(let obj, _):
                let matches = JSONPathEvaluator.evaluate(working, on: obj)
                results = matches.map { .json($0, raw: JSONPathEvaluator.stringify($0)) }
            case .text(let s):
                results = [.text(s)]
            }
        }

        return shouldReverse ? results.reversed() : results
    }

    /// Evaluates a rule that produces a single string value (e.g., `name`, `author`, `bookUrl`, `content`).
    public func getString(_ rule: String?, isUrl: Bool = false) -> String {
        guard let rawRule = rule?.trimmingCharacters(in: .whitespacesAndNewlines), !rawRule.isEmpty else {
            return ""
        }

        // Check for embedded JS (`@js:` or `<js>...</js>`)
        let (mainRule, jsCode) = splitJavaScript(rawRule)

        // Evaluate the non-JS part first
        var value: String
        if mainRule.isEmpty {
            value = context.rawString
        } else {
            value = evaluateStringWithoutJS(mainRule)
        }

        // Execute JS post-processing if present
        if let js = jsCode, !js.isEmpty {
            value = evaluateJS(js, result: value)
        }

        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if isUrl && !value.isEmpty {
            return Self.resolveURL(value, baseUrl: baseUrl)
        }
        return value
    }

    // MARK: - String Rule Evaluation

    private func evaluateStringWithoutJS(_ rawRule: String) -> String {
        // Handle `||` fallback
        let orParts = splitCombinator(rawRule, operator: "||")
        if orParts.count > 1 {
            for part in orParts {
                let val = evaluateStringWithoutJS(part).trimmingCharacters(in: .whitespacesAndNewlines)
                if !val.isEmpty { return val }
            }
            return ""
        }

        // Handle `&&` concat
        let andParts = splitCombinator(rawRule, operator: "&&")
        if andParts.count > 1 {
            return andParts
                .map { evaluateStringWithoutJS($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }

        // Split regex replacement suffix `##pattern##replacement`
        let (selectorRule, regexRule) = splitRegexReplacement(rawRule)

        var extracted = ""
        if selectorRule.hasPrefix("@json:") || selectorRule.hasPrefix("$.") || selectorRule.hasPrefix("$[") {
            if case .json(let obj, _) = context {
                let vals = JSONPathEvaluator.evaluate(selectorRule, on: obj)
                extracted = vals.map { JSONPathEvaluator.stringify($0) }.joined(separator: "\n")
            }
        } else if selectorRule.hasPrefix("@XPath:") || selectorRule.hasPrefix("//") || selectorRule.hasPrefix("./") {
            let expr = selectorRule.hasPrefix("@XPath:") ? String(selectorRule.dropFirst(7)) : selectorRule
            if case .html(let root, _) = context {
                switch XPathEvaluator.evaluate(expr, in: root) {
                case .nodes(let nodes):
                    extracted = nodes.map { $0.textContent }.joined(separator: "\n")
                case .strings(let strs):
                    extracted = strs.joined(separator: "\n")
                }
            }
        } else if selectorRule.hasPrefix("@css:") {
            let cssBody = String(selectorRule.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if case .html(let root, _) = context {
                extracted = evaluateCSSWithExtractor(cssBody, in: root)
            }
        } else if selectorRule.hasPrefix(":") {
            // Pure regex extraction `:pattern`
            let pattern = String(selectorRule.dropFirst())
            extracted = extractByRegex(pattern, in: context.rawString)
        } else {
            switch context {
            case .html(let root, _):
                extracted = evaluateDefaultString(selectorRule, in: root)
            case .json(let obj, _):
                let vals = JSONPathEvaluator.evaluate(selectorRule, on: obj)
                extracted = vals.map { JSONPathEvaluator.stringify($0) }.joined(separator: "\n")
            case .text(let s):
                extracted = s
            }
        }

        if let regex = regexRule {
            extracted = applyRegexReplacement(regex, to: extracted)
        }
        return extracted
    }

    // MARK: - Default Legado `@`-chained Rules

    private func evaluateDefaultNodes(_ rule: String, in root: HTMLNode) -> [HTMLNode] {
        let steps = rule.components(separatedBy: "@").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var current: [HTMLNode] = [root]

        for step in steps {
            if isExtractorToken(step) {
                break
            }
            var next: [HTMLNode] = []
            for node in current {
                next.append(contentsOf: evaluateSingleDefaultStep(step, in: node))
            }
            current = next
            if current.isEmpty { break }
        }
        return current
    }

    private func evaluateDefaultString(_ rule: String, in root: HTMLNode) -> String {
        let steps = rule.components(separatedBy: "@").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !steps.isEmpty else { return root.textContent }

        var extractor: String? = nil
        var nodeSteps = steps
        if let last = steps.last, isExtractorToken(last) {
            extractor = last
            nodeSteps = Array(steps.dropLast())
        }

        var nodes: [HTMLNode] = [root]
        for step in nodeSteps {
            var next: [HTMLNode] = []
            for node in nodes {
                next.append(contentsOf: evaluateSingleDefaultStep(step, in: node))
            }
            nodes = next
            if nodes.isEmpty { return "" }
        }

        return extract(extractor ?? "text", from: nodes)
    }

    private func evaluateCSSWithExtractor(_ body: String, in root: HTMLNode) -> String {
        // Support `@css:div.book > a@href` or `@css:div.book > a@text`
        if let atRange = body.range(of: "@", options: .backwards) {
            let tail = String(body[body.index(after: atRange.lowerBound)...]).trimmingCharacters(in: .whitespaces)
            if isExtractorToken(tail) {
                let selector = String(body[..<atRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let nodes = CSSSelector.select(selector, in: root)
                return extract(tail, from: nodes)
            }
        }
        let nodes = CSSSelector.select(body, in: root)
        return extract("text", from: nodes)
    }

    private func evaluateSingleDefaultStep(_ step: String, in root: HTMLNode) -> [HTMLNode] {
        // Handle index/exclusion suffix: e.g., `tag.dd!0:5`, `class.item.0`, `tag.a.-1`
        let (baseStep, indexSpec, excludeSpec) = parseStepModifiers(step)
        var matched: [HTMLNode] = []

        if baseStep == "children" {
            matched = root.elementChildren
        } else if baseStep.hasPrefix("id.") {
            let idVal = String(baseStep.dropFirst(3))
            matched = root.elementDescendants(includingSelf: root.tagName != nil).filter { $0.idAttribute == idVal }
        } else if baseStep.hasPrefix("class.") {
            let clsVal = String(baseStep.dropFirst(6))
            let reqClasses = clsVal.split(separator: " ").map(String.init)
            matched = root.elementDescendants(includingSelf: root.tagName != nil).filter { node in
                reqClasses.allSatisfy { node.hasClass($0) }
            }
        } else if baseStep.hasPrefix("tag.") {
            let tagVal = String(baseStep.dropFirst(4)).lowercased()
            matched = root.elementDescendants(includingSelf: root.tagName != nil).filter { $0.tagName == tagVal }
        } else if baseStep.hasPrefix("text.") {
            let needle = String(baseStep.dropFirst(5))
            matched = root.elementDescendants(includingSelf: root.tagName != nil).filter { $0.textContent.contains(needle) }
        } else {
            // Treat as CSS selector directly (Legado supports plain CSS in default rules!)
            matched = CSSSelector.select(baseStep, in: root)
        }

        if let excl = excludeSpec {
            matched = applyIndexFilter(matched, spec: excl, exclude: true)
        }
        if let incl = indexSpec {
            matched = applyIndexFilter(matched, spec: incl, exclude: false)
        }
        return matched
    }

    private func parseStepModifiers(_ step: String) -> (base: String, include: String?, exclude: String?) {
        // Exclusion with `!`
        if let bang = step.firstIndex(of: "!") {
            let base = String(step[..<bang])
            let excl = String(step[step.index(after: bang)...])
            return (base, nil, excl)
        }
        // Legado `.0` or `.-1` suffix on `tag.div.0`, `class.book.1`, `id.x.0`, OR shorthand `a.0`, `td.1`, `h4.-1`
        let parts = step.components(separatedBy: ".")
        if parts.count >= 2, let last = parts.last, Int(last) != nil {
            let base = parts.dropLast().joined(separator: ".")
            if !base.isEmpty {
                return (base, last, nil)
            }
        }
        // Bracket index `[0]` or `[0:5]` (only if not CSS attribute `[attr=val]`)
        if let open = step.lastIndex(of: "["), step.hasSuffix("]") {
            let inside = String(step[step.index(after: open)..<step.index(before: step.endIndex)])
            if !inside.contains("=") && (Int(inside) != nil || inside.contains(":")) {
                let base = String(step[..<open])
                return (base, inside, nil)
            }
        }
        return (step, nil, nil)
    }

    private func applyIndexFilter(_ nodes: [HTMLNode], spec: String, exclude: Bool) -> [HTMLNode] {
        guard !nodes.isEmpty else { return [] }
        var targetIndices = Set<Int>()
        let parts = spec.components(separatedBy: ",")
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.contains(":") {
                let bounds = trimmed.components(separatedBy: ":")
                let rawStart = Int(bounds[0]) ?? 0
                let rawEnd = bounds.count > 1 ? (Int(bounds[1]) ?? nodes.count) : nodes.count
                let start = rawStart < 0 ? max(0, nodes.count + rawStart) : min(nodes.count, rawStart)
                let end = rawEnd < 0 ? max(0, nodes.count + rawEnd) : min(nodes.count, rawEnd)
                if start < end {
                    for idx in start..<end { targetIndices.insert(idx) }
                }
            } else if let idx = Int(trimmed) {
                let resolved = idx < 0 ? nodes.count + idx : idx
                if nodes.indices.contains(resolved) {
                    targetIndices.insert(resolved)
                }
            }
        }

        if exclude {
            return nodes.enumerated().compactMap { targetIndices.contains($0.offset) ? nil : $0.element }
        } else {
            return nodes.enumerated().compactMap { targetIndices.contains($0.offset) ? $0.element : nil }
        }
    }

    private func isExtractorToken(_ token: String) -> Bool {
        let lower = token.lowercased()
        let known: Set<String> = [
            "text", "textnodes", "owntext", "html", "all",
            "href", "src", "data-src", "data-original", "title", "alt", "content", "value"
        ]
        if known.contains(lower) { return true }
        // Single lowercase identifier without `.`, `#`, `[`, ` `, `>`
        if !token.contains(".") && !token.contains("#") && !token.contains("[") && !token.contains(" ") && !token.contains(">") {
            return lower.hasPrefix("data-")
        }
        return false
    }

    private func extract(_ extractor: String, from nodes: [HTMLNode]) -> String {
        switch extractor.lowercased() {
        case "text":
            return nodes.map { $0.textContent }.joined(separator: "\n")
        case "textnodes":
            return nodes.flatMap { $0.textNodes }.joined(separator: "\n")
        case "owntext":
            return nodes.map { $0.ownText }.joined(separator: "\n")
        case "html":
            return nodes.map { $0.innerHTML }.joined(separator: "\n")
        case "all":
            return nodes.map { $0.outerHTML }.joined(separator: "\n")
        default:
            return nodes.compactMap { $0.attribute(extractor) }.first ?? ""
        }
    }

    // MARK: - Regex & JS Helpers

    private struct RegexReplacement {
        var pattern: String
        var replacement: String
        var firstOnly: Bool
    }

    private func splitRegexReplacement(_ rule: String) -> (String, RegexReplacement?) {
        guard let firstRange = rule.range(of: "##") else {
            return (rule, nil)
        }
        let selector = String(rule[..<firstRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        let rest = String(rule[firstRange.upperBound...])
        if let secondRange = rest.range(of: "##") {
            let pattern = String(rest[..<secondRange.lowerBound])
            var rep = String(rest[secondRange.upperBound...])
            var firstOnly = false
            if rep.hasSuffix("###") {
                firstOnly = true
                rep = String(rep.dropLast(3))
            }
            return (selector, RegexReplacement(pattern: pattern, replacement: rep, firstOnly: firstOnly))
        } else {
            return (selector, RegexReplacement(pattern: rest, replacement: "", firstOnly: false))
        }
    }

    private func applyRegexReplacement(_ spec: RegexReplacement, to text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: spec.pattern, options: [.dotMatchesLineSeparators]) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if spec.firstOnly {
            if let match = regex.firstMatch(in: text, range: range),
               let swiftRange = Range(match.range, in: text) {
                let replacement = regex.replacementString(for: match, in: text, offset: 0, template: spec.replacement)
                var mutable = text
                mutable.replaceSubrange(swiftRange, with: replacement)
                return mutable
            }
            return text
        }
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: spec.replacement)
    }

    private func extractByRegex(_ pattern: String, in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return ""
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return "" }
        let targetRange = match.numberOfRanges > 1 ? match.range(at: 1) : match.range
        return Range(targetRange, in: text).map { String(text[$0]) } ?? ""
    }

    private func splitJavaScript(_ rule: String) -> (main: String, js: String?) {
        if let range = rule.range(of: "@js:") {
            var main = String(rule[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            // 香色闺阁 chains JS post-processing with `|@js:` — strip the trailing single pipe
            if main.hasSuffix("|") && !main.hasSuffix("||") {
                main = String(main.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let js = String(rule[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (main, js)
        }
        if let start = rule.range(of: "<js>"), let end = rule.range(of: "</js>") {
            let main = String(rule[..<start.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let js = String(rule[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (main, js)
        }
        return (rule, nil)
    }

    private func evaluateJS(_ code: String, result: String) -> String {
        guard let jsContext = JSContext() else { return result }
        jsContext.exceptionHandler = { _, _ in }
        jsContext.setObject(result, forKeyedSubscript: "result" as NSString)
        jsContext.setObject(baseUrl, forKeyedSubscript: "baseUrl" as NSString)
        jsContext.setObject(["httpHeaders": [String: String]()], forKeyedSubscript: "config" as NSString)

        let base64Decode: @convention(block) (String) -> String = { input in
            guard let data = Data(base64Encoded: input), let str = String(data: data, encoding: .utf8) else {
                return input
            }
            return str
        }
        let base64Encode: @convention(block) (String) -> String = { input in
            Data(input.utf8).base64EncodedString()
        }
        let javaShim: [String: Any] = [
            "base64Decode": unsafeBitCast(base64Decode, to: AnyObject.self),
            "base64Encode": unsafeBitCast(base64Encode, to: AnyObject.self)
        ]
        jsContext.setObject(javaShim, forKeyedSubscript: "java" as NSString)

        // 香色闺阁 JS rules use top-level `return ...;` statements; wrap them in an IIFE so JSC evaluates them cleanly.
        let scriptToRun: String
        if code.range(of: #"\breturn\b"#, options: .regularExpression) != nil {
            scriptToRun = "(function(){\n\(code)\n})()"
        } else {
            scriptToRun = code
        }

        let evaluated = jsContext.evaluateScript(scriptToRun)
        if let str = evaluated?.toString(), str != "undefined", str != "null" {
            return str
        }
        return result
    }

    private func splitCombinator(_ rule: String, operator op: String) -> [String] {
        // Avoid splitting inside JS blocks
        if rule.contains("@js:") || rule.contains("<js>") {
            return [rule]
        }
        return rule.components(separatedBy: op)
    }

    // MARK: - URL Resolution

    public static func resolveURL(_ href: String, baseUrl: String) -> String {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return trimmed
        }
        if trimmed.hasPrefix("//") {
            let scheme = baseUrl.hasPrefix("http://") ? "http:" : "https:"
            return scheme + trimmed
        }
        let cleanBase = SourceHTTPClient.stripFragment(from: baseUrl)
        guard let base = URL(string: cleanBase),
              let resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL else {
            return trimmed
        }
        return resolved.absoluteString
    }
}
