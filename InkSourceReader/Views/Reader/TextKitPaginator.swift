import UIKit
import BookSourceEngine

struct ReaderPage: Equatable {
    let pageIndex: Int
    let totalPages: Int
    let characterRange: NSRange
    let attributedText: NSAttributedString
}

/// TextKit-based paginator that slices a chapter into exact viewport-fitted pages
/// while preserving character offsets across font/margin changes.
enum TextKitPaginator {

    static func buildAttributedChapter(
        title: String,
        body: String,
        settings: ReaderSettings
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()

        // Chapter title styling
        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineSpacing = 6
        titleParagraph.paragraphSpacing = CGFloat(settings.paragraphSpacing + 8)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: settings.resolvedUIFont(size: CGFloat(settings.fontSize + 5), weight: .semibold),
            .foregroundColor: settings.theme.textUIColor,
            .paragraphStyle: titleParagraph
        ]
        result.append(NSAttributedString(string: "\(title)\n", attributes: titleAttrs))

        // Body paragraphs
        let bodyParagraph = NSMutableParagraphStyle()
        bodyParagraph.lineSpacing = CGFloat(settings.lineSpacing)
        bodyParagraph.paragraphSpacing = CGFloat(settings.paragraphSpacing)
        bodyParagraph.alignment = .justified
        bodyParagraph.lineBreakMode = .byCharWrapping

        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: settings.resolvedUIFont(size: CGFloat(settings.fontSize)),
            .foregroundColor: settings.theme.textUIColor,
            .paragraphStyle: bodyParagraph,
            .kern: CGFloat(settings.letterSpacing)
        ]

        let cleanedBody = TextSanitizer.clean(body)
        let prefix = settings.paragraphIndent ? "　　" : ""
        let paragraphs = cleanedBody
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { line -> String in
                if settings.paragraphIndent && !line.hasPrefix("　　") {
                    return prefix + line
                }
                return line
            }

        let joinedBody = paragraphs.joined(separator: "\n")
        result.append(NSAttributedString(string: joinedBody, attributes: bodyAttrs))
        return result
    }

    static func paginate(
        title: String,
        body: String,
        pageSize: CGSize,
        settings: ReaderSettings
    ) -> [ReaderPage] {
        guard pageSize.width.isFinite, pageSize.height.isFinite,
              pageSize.width > 40, pageSize.height > 60 else { return [] }

        let attributed = buildAttributedChapter(title: title, body: body, settings: settings)
        guard attributed.length > 0 else {
            return [ReaderPage(pageIndex: 0, totalPages: 1, characterRange: NSRange(location: 0, length: 0), attributedText: attributed)]
        }

        let textStorage = NSTextStorage(attributedString: attributed)
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        textStorage.addLayoutManager(layoutManager)

        // Small vertical safety margin prevents sub-pixel clipping of descenders on the final line
        let containerSize = CGSize(
            width: floor(pageSize.width),
            height: max(80, floor(pageSize.height) - 4)
        )

        var ranges: [NSRange] = []
        var glyphIndex = 0
        let totalGlyphs = layoutManager.numberOfGlyphs
        let maxPageCount = 500

        while glyphIndex < totalGlyphs && ranges.count < maxPageCount {
            let container = NSTextContainer(size: containerSize)
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)

            let glyphRange = layoutManager.glyphRange(for: container)
            guard glyphRange.length > 0 else { break }

            var charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            guard charRange.location != NSNotFound,
                  NSMaxRange(charRange) <= attributed.length else { break }

            // Guarantee strictly non-overlapping sequential character ranges across pages
            if let previous = ranges.last {
                let prevEnd = NSMaxRange(previous)
                if charRange.location < prevEnd {
                    let delta = prevEnd - charRange.location
                    if delta >= charRange.length {
                        let nextGlyph = NSMaxRange(glyphRange)
                        if nextGlyph <= glyphIndex { break }
                        glyphIndex = nextGlyph
                        continue
                    }
                    charRange = NSRange(location: prevEnd, length: charRange.length - delta)
                }
            }

            ranges.append(charRange)
            let nextGlyph = NSMaxRange(glyphRange)
            if nextGlyph <= glyphIndex { break }
            glyphIndex = nextGlyph
        }

        if ranges.isEmpty {
            ranges = [NSRange(location: 0, length: attributed.length)]
        }

        let nsFull = attributed.string as NSString
        let total = ranges.count
        return ranges.enumerated().map { idx, range in
            // Trim a single leading newline on continuation pages so it doesn't push the bottom line off-screen
            var displayRange = range
            if idx > 0, displayRange.length > 1, nsFull.character(at: displayRange.location) == 0x0A {
                displayRange = NSRange(location: displayRange.location + 1, length: displayRange.length - 1)
            }
            return ReaderPage(
                pageIndex: idx,
                totalPages: total,
                characterRange: range,
                attributedText: attributed.attributedSubstring(from: displayRange)
            )
        }
    }

    static func pageIndex(for charOffset: Int, in pages: [ReaderPage]) -> Int {
        guard !pages.isEmpty else { return 0 }
        if charOffset <= 0 { return 0 }
        for page in pages {
            if charOffset >= page.characterRange.location &&
               charOffset < NSMaxRange(page.characterRange) {
                return page.pageIndex
            }
        }
        return pages.count - 1
    }
}
