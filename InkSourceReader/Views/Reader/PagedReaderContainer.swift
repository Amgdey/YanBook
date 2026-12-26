import SwiftUI
import UIKit

/// UIKit `UIPageViewController` bridge supporting `.pageCurl` (仿真) and `.scroll` (平移: tap = instant, drag = slide),
/// plus native left-screen-edge swipe-back to exit the reader.
struct PagedReaderContainer: UIViewControllerRepresentable {
    let bookTitle: String
    let chapterTitle: String
    let pages: [ReaderPage]
    let paginationRevision: Int
    let currentPageIndex: Int
    let topSafeInset: CGFloat
    let settings: ReaderSettings
    let hasPreviousChapter: Bool
    let hasNextChapter: Bool
    let previousChapterTitle: String?
    let nextChapterTitle: String?
    let onPageChanged: (Int) -> Void
    let onRequestNextChapter: () -> Void
    let onRequestPreviousChapter: () -> Void
    let onToggleHUD: () -> Void
    let onLongPressParagraph: (String) -> Void
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let style: UIPageViewController.TransitionStyle =
            settings.pageTurnMode == .curl ? .pageCurl : .scroll
        let pvc = UIPageViewController(
            transitionStyle: style,
            navigationOrientation: .horizontal,
            options: nil
        )
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator
        pvc.view.backgroundColor = settings.theme.backgroundUIColor

        // Left screen-edge pan gesture to swipe back and exit the reader
        let edgePan = UIScreenEdgePanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleEdgePan(_:))
        )
        edgePan.edges = .left
        pvc.view.addGestureRecognizer(edgePan)

        // Prevent internal _UIQueuingScrollView from adjusting vertical insets or stealing left-edge swipe-back
        for subview in pvc.view.subviews {
            if let scrollView = subview as? UIScrollView {
                scrollView.contentInsetAdjustmentBehavior = .never
                scrollView.alwaysBounceVertical = false
                scrollView.isDirectionalLockEnabled = true
                scrollView.panGestureRecognizer.require(toFail: edgePan)
            }
        }
        for existingGesture in pvc.gestureRecognizers {
            existingGesture.require(toFail: edgePan)
        }

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.45
        longPress.cancelsTouchesInView = true
        longPress.require(toFail: edgePan)
        pvc.view.addGestureRecognizer(longPress)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.require(toFail: edgePan)
        tap.require(toFail: longPress)
        pvc.view.addGestureRecognizer(tap)

        context.coordinator.pageViewController = pvc
        context.coordinator.displayPage(at: currentPageIndex, animated: false)
        return pvc
    }

    func updateUIViewController(_ uiViewController: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        let oldRevision = coordinator.parent.paginationRevision
        let oldSettings = coordinator.parent.settings
        let oldTopInset = coordinator.parent.topSafeInset
        let oldHasPrev = coordinator.parent.hasPreviousChapter
        let oldHasNext = coordinator.parent.hasNextChapter
        coordinator.parent = self
        uiViewController.view.backgroundColor = settings.theme.backgroundUIColor

        let contentOrLayoutChanged = (
            oldRevision != paginationRevision ||
            oldSettings != settings ||
            oldTopInset != topSafeInset ||
            oldHasPrev != hasPreviousChapter ||
            oldHasNext != hasNextChapter
        )
        let currentDisplayed = (uiViewController.viewControllers?.first as? ReaderPageViewController)?.pageIndex

        if contentOrLayoutChanged {
            // Reset UIPageViewController's internal adjacent page cache so old pages from before
            // a font-size / typography-preset change can never appear as duplicate/stale next pages.
            coordinator.isTransitioning = false
            uiViewController.dataSource = nil
            uiViewController.dataSource = coordinator
            coordinator.displayPage(at: currentPageIndex, animated: false)
        } else if !coordinator.isTransitioning, currentDisplayed != currentPageIndex {
            coordinator.displayPage(at: currentPageIndex, animated: false)
        }
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: PagedReaderContainer
        weak var pageViewController: UIPageViewController?
        var isTransitioning = false

        init(_ parent: PagedReaderContainer) {
            self.parent = parent
        }

        func makePageVC(for index: Int) -> ReaderPageViewController? {
            guard parent.pages.indices.contains(index) else { return nil }
            return ReaderPageViewController(
                page: parent.pages[index],
                bookTitle: parent.bookTitle,
                chapterTitle: parent.chapterTitle,
                topSafeInset: parent.topSafeInset,
                settings: parent.settings
            )
        }

        func displayPage(at index: Int, animated: Bool, direction: UIPageViewController.NavigationDirection = .forward) {
            guard !isTransitioning,
                  let pvc = pageViewController,
                  let vc = makePageVC(for: index) else { return }
            if animated {
                isTransitioning = true
                pvc.setViewControllers([vc], direction: direction, animated: true) { [weak self] _ in
                    self?.isTransitioning = false
                }
            } else {
                pvc.setViewControllers([vc], direction: direction, animated: false)
            }
        }

        @objc func handleEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard let view = gesture.view else { return }
            let translation = gesture.translation(in: view)
            let velocity = gesture.velocity(in: view)

            switch gesture.state {
            case .changed:
                let dx = max(0, translation.x)
                view.transform = CGAffineTransform(translationX: dx * 0.35, y: 0)
            case .ended:
                if translation.x > 65 || velocity.x > 420 {
                    let feedback = UIImpactFeedbackGenerator(style: .light)
                    feedback.impactOccurred()
                    UIView.animate(withDuration: 0.16, animations: {
                        view.transform = CGAffineTransform(translationX: view.bounds.width, y: 0)
                    }, completion: { [weak self] _ in
                        view.transform = .identity
                        self?.parent.onDismiss()
                    })
                } else {
                    UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut]) {
                        view.transform = .identity
                    }
                }
            case .cancelled, .failed:
                UIView.animate(withDuration: 0.18) {
                    view.transform = .identity
                }
            default:
                break
            }
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began,
                  !isTransitioning,
                  let pvc = pageViewController,
                  let currentVC = pvc.viewControllers?.first as? ReaderPageViewController else { return }
            let ptInPage = gesture.location(in: currentVC.view)
            guard let paragraph = currentVC.paragraphText(atPointInSelf: ptInPage),
                  !paragraph.isEmpty else { return }
            let feedback = UIImpactFeedbackGenerator(style: .medium)
            feedback.impactOccurred()
            parent.onLongPressParagraph(paragraph)
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard !isTransitioning, let view = gesture.view else { return }
            let location = gesture.location(in: view)
            let ratio = location.x / max(view.bounds.width, 1)

            if ratio < 0.30 {
                turnToPreviousPage()
            } else if ratio > 0.70 {
                turnToNextPage()
            } else {
                parent.onToggleHUD()
            }
        }

        private func turnToPreviousPage() {
            guard !isTransitioning else { return }
            if parent.currentPageIndex > 0 {
                let target = parent.currentPageIndex - 1
                // In `.slide` mode, tap switches pages instantaneously (no animation), while drag slides smoothly.
                let shouldAnimate = parent.settings.pageTurnMode == .curl
                displayPage(at: target, animated: shouldAnimate, direction: .reverse)
                parent.onPageChanged(target)
            } else {
                parent.onRequestPreviousChapter()
            }
        }

        private func turnToNextPage() {
            guard !isTransitioning else { return }
            if parent.currentPageIndex + 1 < parent.pages.count {
                let target = parent.currentPageIndex + 1
                // In `.slide` mode, tap switches pages instantaneously (no animation), while drag slides smoothly.
                let shouldAnimate = parent.settings.pageTurnMode == .curl
                displayPage(at: target, animated: shouldAnimate, direction: .forward)
                parent.onPageChanged(target)
            } else {
                parent.onRequestNextChapter()
            }
        }

        // MARK: UIPageViewControllerDataSource

        func pageViewController(
            _ pageViewController: UIPageViewController,
            willTransitionTo pendingViewControllers: [UIViewController]
        ) {
            isTransitioning = true
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let current = viewController as? ReaderPageViewController else { return nil }
            if current.pageIndex > 0 {
                return makePageVC(for: current.pageIndex - 1)
            }
            if parent.hasPreviousChapter {
                return ChapterBoundaryViewController(
                    direction: .previous,
                    targetTitle: parent.previousChapterTitle,
                    theme: parent.settings.theme
                )
            }
            return nil
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let current = viewController as? ReaderPageViewController else { return nil }
            if current.pageIndex + 1 < parent.pages.count {
                return makePageVC(for: current.pageIndex + 1)
            }
            if parent.hasNextChapter {
                return ChapterBoundaryViewController(
                    direction: .next,
                    targetTitle: parent.nextChapterTitle,
                    theme: parent.settings.theme
                )
            }
            return nil
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            isTransitioning = false
            guard completed, let active = pageViewController.viewControllers?.first else { return }
            if let current = active as? ReaderPageViewController {
                parent.onPageChanged(current.pageIndex)
            } else if let boundary = active as? ChapterBoundaryViewController {
                switch boundary.direction {
                case .previous:
                    parent.onRequestPreviousChapter()
                case .next:
                    parent.onRequestNextChapter()
                }
            }
        }
    }
}

/// Custom `UITextView` that renders pixel-sharp line underlines (solid/dashed/dotted/double)
/// at an exact user-configurable vertical offset without affecting TextKit pagination.
final class ReaderTextView: UITextView {
    var underlineStyleMode: TextUnderlineStyle = .none
    var underlineVerticalOffset: CGFloat = 2.0
    var underlineStrokeColor: UIColor = .secondaryLabel
    var lineSpacingPoints: CGFloat = 9.0

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        guard underlineStyleMode != .none,
              let ctx = UIGraphicsGetCurrentContext(),
              attributedText.length > 0 else { return }

        let totalGlyphs = layoutManager.numberOfGlyphs
        guard totalGlyphs > 0 else { return }

        ctx.saveGState()
        ctx.setStrokeColor(underlineStrokeColor.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1.0)

        switch underlineStyleMode {
        case .none:
            break
        case .solid, .double:
            ctx.setLineDash(phase: 0, lengths: [])
        case .dashed:
            ctx.setLineDash(phase: 0, lengths: [6, 3])
        case .dotted:
            ctx.setLineDash(phase: 0, lengths: [1.5, 3])
        }

        let insetOrigin = CGPoint(x: textContainerInset.left, y: textContainerInset.top)
        let fullGlyphRange = NSRange(location: 0, length: totalGlyphs)

        layoutManager.enumerateLineFragments(forGlyphRange: fullGlyphRange) { [weak self] _, usedRect, _, _, _ in
            guard let self,
                  usedRect.width.isFinite, usedRect.height.isFinite,
                  usedRect.minX.isFinite, usedRect.maxY.isFinite,
                  usedRect.width > 4 else { return }
            // `usedRect.maxY` includes trailing lineSpacing on non-final lines; anchor near baseline + user offset
            let baseY = insetOrigin.y + usedRect.maxY - min(self.lineSpacingPoints * 0.65, usedRect.height * 0.25) + self.underlineVerticalOffset
            let startX = insetOrigin.x + usedRect.minX
            let endX = insetOrigin.x + usedRect.maxX

            ctx.beginPath()
            ctx.move(to: CGPoint(x: startX, y: baseY))
            ctx.addLine(to: CGPoint(x: endX, y: baseY))
            ctx.strokePath()

            if self.underlineStyleMode == .double {
                let secondY = baseY + 2.5
                ctx.beginPath()
                ctx.move(to: CGPoint(x: startX, y: secondY))
                ctx.addLine(to: CGPoint(x: endX, y: secondY))
                ctx.strokePath()
            }
        }

        ctx.restoreGState()
    }
}

/// Single rendered page backed by a non-scrolling `ReaderTextView`.
final class ReaderPageViewController: UIViewController {
    let pageIndex: Int
    private let page: ReaderPage
    private let bookTitle: String
    private let chapterTitle: String
    private let topSafeInset: CGFloat
    private let settings: ReaderSettings
    private weak var readerTextView: ReaderTextView?

    init(page: ReaderPage, bookTitle: String, chapterTitle: String, topSafeInset: CGFloat, settings: ReaderSettings) {
        self.pageIndex = page.pageIndex
        self.page = page
        self.bookTitle = bookTitle
        self.chapterTitle = chapterTitle
        self.topSafeInset = topSafeInset
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = settings.theme.backgroundUIColor

        let lMargin = CGFloat(settings.leftMargin)
        let rMargin = CGFloat(settings.rightMargin)
        let tMargin = CGFloat(settings.topMargin)
        let bMargin = CGFloat(settings.bottomMargin)

        // Explicitly construct with TextKit 1 (`NSLayoutManager`) so rendering metrics match
        // `TextKitPaginator` pixel-for-pixel (prevents TextKit 2 from clipping bottom lines).
        let textStorage = NSTextStorage(attributedString: page.attributedText)
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = false
        let textContainer = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        textContainer.lineFragmentPadding = 0
        textContainer.widthTracksTextView = true
        textContainer.heightTracksTextView = false
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)

        let textView = ReaderTextView(frame: .zero, textContainer: textContainer)
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = false
        textView.isScrollEnabled = false
        textView.contentInsetAdjustmentBehavior = .never
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.underlineStyleMode = settings.underlineStyle
        textView.underlineVerticalOffset = CGFloat(settings.underlineOffset)
        textView.underlineStrokeColor = settings.theme.textUIColor
        textView.lineSpacingPoints = CGFloat(settings.lineSpacing)
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        self.readerTextView = textView

        var constraints: [NSLayoutConstraint] = [
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: lMargin),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -rMargin)
        ]

        // Anchor directly to view.topAnchor + explicit topSafeInset so off-screen pages never jump vertically
        if settings.showHeaderChapter {
            let headerLabel = UILabel()
            headerLabel.text = page.pageIndex == 0 ? bookTitle : chapterTitle
            headerLabel.font = UIFont.systemFont(ofSize: 12)
            headerLabel.textColor = settings.theme.secondaryTextUIColor
            headerLabel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(headerLabel)

            constraints.append(contentsOf: [
                headerLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: topSafeInset + 2),
                headerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: lMargin),
                headerLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -rMargin),
                headerLabel.heightAnchor.constraint(equalToConstant: 18),
                textView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: tMargin)
            ])
        } else {
            constraints.append(textView.topAnchor.constraint(equalTo: view.topAnchor, constant: topSafeInset + tMargin))
        }

        // Optional Bottom Footer (Time / Battery on left, Page number on right)
        if settings.hasAnyFooterItem {
            let footerContainer = UIView()
            footerContainer.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(footerContainer)

            let leftLabel = UILabel()
            leftLabel.text = Self.buildLeftFooterText(
                showTime: settings.showFooterTime,
                showBattery: settings.showFooterBattery
            )
            leftLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            leftLabel.textColor = settings.theme.secondaryTextUIColor
            leftLabel.translatesAutoresizingMaskIntoConstraints = false

            let rightLabel = UILabel()
            rightLabel.text = settings.showFooterPage ? "\(page.pageIndex + 1) / \(page.totalPages)" : ""
            rightLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            rightLabel.textColor = settings.theme.secondaryTextUIColor
            rightLabel.textAlignment = .right
            rightLabel.translatesAutoresizingMaskIntoConstraints = false

            footerContainer.addSubview(leftLabel)
            footerContainer.addSubview(rightLabel)

            constraints.append(contentsOf: [
                footerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: lMargin),
                footerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -rMargin),
                footerContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
                footerContainer.heightAnchor.constraint(equalToConstant: 16),

                leftLabel.leadingAnchor.constraint(equalTo: footerContainer.leadingAnchor),
                leftLabel.centerYAnchor.constraint(equalTo: footerContainer.centerYAnchor),

                rightLabel.trailingAnchor.constraint(equalTo: footerContainer.trailingAnchor),
                rightLabel.centerYAnchor.constraint(equalTo: footerContainer.centerYAnchor),

                textView.bottomAnchor.constraint(equalTo: footerContainer.topAnchor, constant: -bMargin)
            ])
        } else {
            constraints.append(textView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -(12 + bMargin)))
        }

        NSLayoutConstraint.activate(constraints)
    }

    /// Resolves the paragraph text under a touch point in `self.view` coordinates.
    func paragraphText(atPointInSelf point: CGPoint) -> String? {
        guard let textView = readerTextView,
              let fullText = textView.text,
              !fullText.isEmpty else { return nil }

        let ptInTextView = view.convert(point, to: textView)
        guard textView.bounds.insetBy(dx: -12, dy: -12).contains(ptInTextView) else {
            return nil
        }

        let clampedPoint = CGPoint(
            x: min(max(0, ptInTextView.x - textView.textContainerInset.left), max(0, textView.bounds.width - 1)),
            y: min(max(0, ptInTextView.y - textView.textContainerInset.top), max(0, textView.bounds.height - 1))
        )

        textView.layoutManager.ensureLayout(for: textView.textContainer)
        var fraction: CGFloat = 0
        let rawIndex = textView.layoutManager.characterIndex(
            for: clampedPoint,
            in: textView.textContainer,
            fractionOfDistanceBetweenInsertionPoints: &fraction
        )

        let nsText = fullText as NSString
        guard nsText.length > 0 else { return nil }
        let safeIndex = min(max(0, rawIndex), nsText.length - 1)
        let paraRange = nsText.paragraphRange(for: NSRange(location: safeIndex, length: 0))
        guard paraRange.location != NSNotFound, paraRange.length > 0 else { return nil }

        let rawParagraph = nsText.substring(with: paraRange)
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "　"))
        let cleaned = rawParagraph.trimmingCharacters(in: trimSet)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static func buildLeftFooterText(showTime: Bool, showBattery: Bool) -> String {
        var parts: [String] = []
        if showTime {
            parts.append(timeFormatter.string(from: Date()))
        }
        if showBattery {
            let level = UIDevice.current.batteryLevel
            if level >= 0 {
                parts.append("电量 \(Int((level * 100).rounded()))%")
            } else {
                parts.append("电量 --%")
            }
        }
        return parts.joined(separator: "  ·  ")
    }
}

/// Lightweight transition page shown when swiping past the first or last page of a chapter.
/// Completing the swipe onto this view controller triggers loading the adjacent chapter.
final class ChapterBoundaryViewController: UIViewController {
    enum Direction {
        case previous
        case next
    }

    let direction: Direction
    private let targetTitle: String?
    private let theme: ReaderTheme

    init(direction: Direction, targetTitle: String?, theme: ReaderTheme) {
        self.direction = direction
        self.targetTitle = targetTitle
        self.theme = theme
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = theme.backgroundUIColor

        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        let hintLabel = UILabel()
        hintLabel.text = direction == .next ? "下一章" : "上一章"
        hintLabel.font = UIFont.systemFont(ofSize: 13, weight: .medium)
        hintLabel.textColor = theme.secondaryTextUIColor
        stack.addArrangedSubview(hintLabel)

        if let targetTitle, !targetTitle.isEmpty {
            let titleLabel = UILabel()
            titleLabel.text = targetTitle
            titleLabel.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
            titleLabel.textColor = theme.textUIColor.withAlphaComponent(0.85)
            titleLabel.textAlignment = .center
            titleLabel.numberOfLines = 2
            stack.addArrangedSubview(titleLabel)
        }

        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -32)
        ])
    }
}
