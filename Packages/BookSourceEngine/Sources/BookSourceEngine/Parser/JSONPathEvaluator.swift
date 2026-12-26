import Foundation

/// Lightweight JSONPath evaluator for JSON-API book sources (`$.data.list[*]`, `$..books`, `$.result[0].name`).
public enum JSONPathEvaluator {
    public static func evaluate(_ path: String, on object: Any) -> [Any] {
        var trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@json:") {
            trimmed = String(trimmed.dropFirst(6))
        }
        if trimmed == "$" || trimmed.isEmpty {
            return [object]
        }
        if trimmed.hasPrefix("$.") {
            trimmed = String(trimmed.dropFirst(2))
        } else if trimmed.hasPrefix("$") {
            trimmed = String(trimmed.dropFirst(1))
        }

        let tokens = tokenize(trimmed)
        var current: [Any] = [object]

        for token in tokens {
            var next: [Any] = []
            switch token {
            case .recursive(let key):
                for item in current {
                    collectRecursive(item, key: key, into: &next)
                }
            case .property(let key):
                for item in current {
                    if let dict = item as? [String: Any], let val = dict[key] {
                        next.append(val)
                    }
                }
            case .wildcard:
                for item in current {
                    if let arr = item as? [Any] {
                        next.append(contentsOf: arr)
                    } else if let dict = item as? [String: Any] {
                        next.append(contentsOf: dict.values)
                    }
                }
            case .index(let idx):
                for item in current {
                    if let arr = item as? [Any] {
                        let resolved = idx < 0 ? arr.count + idx : idx
                        if arr.indices.contains(resolved) {
                            next.append(arr[resolved])
                        }
                    }
                }
            case .slice(let start, let end):
                for item in current {
                    if let arr = item as? [Any] {
                        let lo = max(0, start ?? 0)
                        let hi = min(arr.count, end ?? arr.count)
                        if lo < hi {
                            next.append(contentsOf: arr[lo..<hi])
                        }
                    }
                }
            }
            current = next
        }
        return current
    }

    public static func stringify(_ value: Any) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return n.boolValue ? "true" : "false"
            }
            return n.stringValue
        }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value),
           let s = String(data: data, encoding: .utf8) {
            return s
        }
        return "\(value)"
    }

    private enum Token {
        case property(String)
        case recursive(String)
        case wildcard
        case index(Int)
        case slice(Int?, Int?)
    }

    private static func tokenize(_ path: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(path)
        let n = chars.count
        var i = 0

        while i < n {
            if chars[i] == "." {
                if i + 1 < n && chars[i + 1] == "." {
                    i += 2
                    let start = i
                    while i < n && chars[i] != "." && chars[i] != "[" { i += 1 }
                    let key = String(chars[start..<i])
                    if !key.isEmpty { tokens.append(.recursive(key)) }
                    continue
                }
                i += 1
                continue
            }
            if chars[i] == "[" {
                i += 1
                let start = i
                while i < n && chars[i] != "]" { i += 1 }
                let inside = String(chars[start..<i]).trimmingCharacters(in: .whitespaces)
                if i < n { i += 1 }

                if inside == "*" {
                    tokens.append(.wildcard)
                } else if inside.contains(":") {
                    let parts = inside.components(separatedBy: ":")
                    let s = parts.first.flatMap { Int($0) }
                    let e = parts.count > 1 ? Int(parts[1]) : nil
                    tokens.append(.slice(s, e))
                } else if let idx = Int(inside) {
                    tokens.append(.index(idx))
                } else {
                    let cleaned = inside.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                    if !cleaned.isEmpty { tokens.append(.property(cleaned)) }
                }
                continue
            }
            let start = i
            while i < n && chars[i] != "." && chars[i] != "[" { i += 1 }
            let key = String(chars[start..<i])
            if key == "*" {
                tokens.append(.wildcard)
            } else if !key.isEmpty {
                tokens.append(.property(key))
            }
        }
        return tokens
    }

    private static func collectRecursive(_ object: Any, key: String, into out: inout [Any]) {
        if let dict = object as? [String: Any] {
            if let v = dict[key] { out.append(v) }
            for (_, value) in dict {
                collectRecursive(value, key: key, into: &out)
            }
        } else if let arr = object as? [Any] {
            for item in arr {
                collectRecursive(item, key: key, into: &out)
            }
        }
    }
}
