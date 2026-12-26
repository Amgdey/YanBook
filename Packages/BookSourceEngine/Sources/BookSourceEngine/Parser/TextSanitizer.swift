import Foundation

/// Cleans literal escape sequences (`\n`, `\r`, `\t`), malformed `<br/>` / `br/`,
/// residual HTML tags, and HTML entities from book intros and chapter bodies.
public enum TextSanitizer {
    public static func clean(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }

        var text = raw

        // 1. Decode HTML entities first (handles &lt;br/&gt; etc.)
        text = HTMLParser.decodeEntities(text)

        // 2. Replace literal escaped newlines / tabs (e.g., JSON double-escaped `\n`)
        text = text
            .replacingOccurrences(of: "\\r\\n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "\n")
            .replacingOccurrences(of: "\\t", with: " ")

        // 3. Convert HTML line-break / paragraph tags and malformed `br/` into newlines
        let breakPatterns = [
            "(?i)<\\s*br\\s*/?\\s*>",
            "(?i)<\\s*/\\s*(p|div|li|h[1-6])\\s*>",
            "(?i)<\\s*(p|div)[^>]*>",
            "(?i)(?:^|\\s)br\\s*/(?=\\s|$|[^a-zA-Z0-9])",
            "(?i)br/"
        ]
        for pattern in breakPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "\n")
            }
        }

        // 4. Strip any remaining residual HTML tags
        if let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>") {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = tagRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }

        // 5. Decode entities once more in case of double-encoded entities (&amp;nbsp;)
        text = HTMLParser.decodeEntities(text)

        // 6. Normalize line endings, trim each paragraph, and drop blank lines
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        return lines.joined(separator: "\n")
    }
}
