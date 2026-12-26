import SwiftUI
import UniformTypeIdentifiers
import BookSourceEngine

private struct LongPressedParagraphItem: Identifiable {
    let id = UUID()
    let text: String
}

struct ReaderView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let bookId: String

    @State private var currentChapterIndex = 0
    @State private var sliderChapterValue: Double = 0
    @State private var isDraggingSlider = false
    @State private var chapterLoadTask: Task<Void, Never>?
    @State private var currentContent: ChapterContent?
    @State private var pages: [ReaderPage] = []
    @State private var currentPageIndex = 0
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showHUD = false
    @State private var showToc = false
    @State private var showSettings = false
    @State private var showCacheSheet = false
    @State private var showFilterRulesList = false
    @State private var longPressedParagraph: LongPressedParagraphItem?
    @State private var readingSessionStart: Date?
    @State private var viewportSize: CGSize = .zero
    @State private var lastGeoSize: CGSize = .zero
    @State private var lastSafeArea: EdgeInsets = .init()
    @State private var pendingJumpToLastPage = false
    @State private var toastMessage: String?
    @State private var toastTask: Task<Void, Never>?
    @State private var repaginateDebounceTask: Task<Void, Never>?
    @State private var cachedFilteredBody: String = ""
    @State private var cachedScrollParagraphs: [String] = []
    @State private var paginationRevision: Int = 0
    @State private var pendingRemoteProgress: KOSyncRemoteProgress?
    @State private var pendingWebDAVProgress: AppStore.ResolvedWebDAVProgress?
    @State private var isSyncingProgress = false
    @State private var lastPushedProgressKey: String = ""
    @State private var lastPushedWebDAVKey: String = ""

    private var hasAnyCloudSyncConfigured: Bool {
        (store.syncConfig.webDAV.isConfigured && store.syncConfig.webDAV.enableProgressSync)
            || (store.syncConfig.koSync.isEnabled && store.syncConfig.koSync.isConfigured)
    }

    private var book: BookshelfBook? {
        store.books.first { $0.id == bookId }
    }

    private var settings: ReaderSettings { store.settings }

    private var activeFilterRuleCount: Int {
        book?.textFilterRules.filter(\.isEnabled).count ?? 0
    }

    private var filteredBody: String {
        cachedFilteredBody
    }

    private func refreshFilteredBody() {
        let filtered = BookTextFilterEngine.apply(
            rules: book?.textFilterRules ?? [],
            to: currentContent?.body ?? ""
        )
        cachedFilteredBody = filtered
        cachedScrollParagraphs = filtered
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        ZStack {
            settings.theme.backgroundColor.ignoresSafeArea()

            GeometryReader { geo in
                let textAreaSize = computeTextAreaSize(for: geo.size, safeArea: geo.safeAreaInsets)

                Group {
                    if isLoading {
                        VStack(spacing: 14) {
                            ProgressView()
                                .tint(settings.theme.textColor)
                            Text("正在加载章节...")
                                .font(.appSubheadline)
                                .foregroundStyle(settings.theme.textColor.opacity(0.7))
                            Button("取消加载") {
                                chapterLoadTask?.cancel()
                                isLoading = false
                                errorMessage = "已取消章节加载"
                            }
                            .font(.appCaption.weight(.medium))
                            .buttonStyle(.bordered)
                            .tint(settings.theme.textColor)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
                        }
                    } else if let errorMessage {
                        VStack(spacing: 14) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.largeTitle)
                                .foregroundStyle(settings.theme.textColor.opacity(0.7))
                            Text(errorMessage)
                                .font(.appSubheadline)
                                .foregroundStyle(settings.theme.textColor)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 32)
                            Button("重试加载") {
                                Task { await loadChapter(index: currentChapterIndex, forceRefresh: true) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
                        }
                    } else if let content = currentContent, content.isImageChapter, let book {
                        ComicReaderView(
                            chapterTitle: content.title,
                            imageUrls: content.imageUrls,
                            referer: content.chapterUrl.isEmpty ? book.sourceUrl : content.chapterUrl,
                            headers: store.source(for: book.sourceUrl)?.parsedHeaders,
                            theme: settings.theme,
                            hasPreviousChapter: currentChapterIndex > 0,
                            hasNextChapter: currentChapterIndex + 1 < book.chapters.count,
                            onToggleHUD: {
                                withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
                            },
                            onPreviousChapter: { goToPreviousChapter(jumpToLastPage: false) },
                            onNextChapter: { goToNextChapter() }
                        )
                        .id("comic-\(currentChapterIndex)")
                    } else if settings.pageTurnMode == .scroll {
                        scrollModeView
                    } else if !pages.isEmpty, let book {
                        PagedReaderContainer(
                            bookTitle: book.name,
                            chapterTitle: currentContent?.title ?? book.currentChapterTitle,
                            pages: pages,
                            paginationRevision: paginationRevision,
                            currentPageIndex: currentPageIndex,
                            topSafeInset: geo.safeAreaInsets.top,
                            settings: settings,
                            hasPreviousChapter: currentChapterIndex > 0,
                            hasNextChapter: currentChapterIndex + 1 < book.chapters.count,
                            previousChapterTitle: currentChapterIndex > 0 && book.chapters.indices.contains(currentChapterIndex - 1)
                                ? book.chapters[currentChapterIndex - 1].title
                                : nil,
                            nextChapterTitle: currentChapterIndex + 1 < book.chapters.count
                                ? book.chapters[currentChapterIndex + 1].title
                                : nil,
                            onPageChanged: { newPage in
                                // Keep page-turn state local to avoid mutating AppStore.books
                                // and re-rendering background views / rewriting bookshelf.json on every flip.
                                currentPageIndex = newPage
                            },
                            onRequestNextChapter: { goToNextChapter() },
                            onRequestPreviousChapter: { goToPreviousChapter(jumpToLastPage: true) },
                            onToggleHUD: {
                                if !showHUD {
                                    persistProgress()
                                }
                                withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
                            },
                            onLongPressParagraph: { paragraph in
                                presentParagraphFilter(for: paragraph)
                            },
                            onDismiss: {
                                persistProgress(immediate: true)
                                dismiss()
                            }
                        )
                        .id("\(settings.pageTurnMode.rawValue)-\(currentChapterIndex)")
                        .ignoresSafeArea()
                    }
                }
                .onAppear {
                    lastGeoSize = geo.size
                    lastSafeArea = geo.safeAreaInsets
                    viewportSize = textAreaSize
                    if let book {
                        currentChapterIndex = book.currentChapterIndex
                        sliderChapterValue = Double(book.currentChapterIndex)
                        startLoadingChapter(index: currentChapterIndex)
                    }
                }
                .onChange(of: geo.size) { _, newSize in
                    lastGeoSize = newSize
                    lastSafeArea = geo.safeAreaInsets
                    let area = computeTextAreaSize(for: newSize, safeArea: geo.safeAreaInsets)
                    if area != viewportSize {
                        viewportSize = area
                        repaginate()
                    }
                }
                .onChange(of: geo.safeAreaInsets) { _, newSafeArea in
                    lastSafeArea = newSafeArea
                    let area = computeTextAreaSize(for: geo.size, safeArea: newSafeArea)
                    if area != viewportSize {
                        viewportSize = area
                        repaginate()
                    }
                }
                .onChange(of: store.settings) { oldSettings, newSettings in
                    UIApplication.shared.isIdleTimerDisabled = newSettings.keepScreenAwake
                    let needsRepaginate =
                        oldSettings.fontSize != newSettings.fontSize ||
                        oldSettings.lineSpacing != newSettings.lineSpacing ||
                        oldSettings.paragraphSpacing != newSettings.paragraphSpacing ||
                        oldSettings.letterSpacing != newSettings.letterSpacing ||
                        oldSettings.topMargin != newSettings.topMargin ||
                        oldSettings.bottomMargin != newSettings.bottomMargin ||
                        oldSettings.leftMargin != newSettings.leftMargin ||
                        oldSettings.rightMargin != newSettings.rightMargin ||
                        oldSettings.fontStyle != newSettings.fontStyle ||
                        oldSettings.customFontPostScriptName != newSettings.customFontPostScriptName ||
                        oldSettings.paragraphIndent != newSettings.paragraphIndent ||
                        oldSettings.theme != newSettings.theme ||
                        oldSettings.showHeaderChapter != newSettings.showHeaderChapter ||
                        oldSettings.hasAnyFooterItem != newSettings.hasAnyFooterItem
                    if needsRepaginate {
                        if lastGeoSize.width > 0 {
                            viewportSize = computeTextAreaSize(for: lastGeoSize, safeArea: lastSafeArea)
                        }
                        if showSettings {
                            repaginateDebounceTask?.cancel()
                            repaginateDebounceTask = Task {
                                try? await Task.sleep(for: .milliseconds(45))
                                guard !Task.isCancelled else { return }
                                repaginate()
                            }
                        } else {
                            repaginate()
                        }
                    }
                }
            }

            if showHUD {
                hudOverlay
                    .transition(.opacity)
            }

            if let toastMessage {
                VStack {
                    Spacer()
                    Text(toastMessage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .padding(.bottom, 120)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showHUD)
        .preferredColorScheme(settings.theme.isDark ? .dark : .light)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24, coordinateSpace: .global)
                .onEnded { value in
                    // Left-edge swipe-back for scroll mode, comic mode, and loading/error states
                    // (Paged mode handles this natively via UIScreenEdgePanGestureRecognizer)
                    if value.startLocation.x < 28,
                       value.translation.width > 65,
                       abs(value.translation.height) < 90 {
                        let feedback = UIImpactFeedbackGenerator(style: .light)
                        feedback.impactOccurred()
                        persistProgress(immediate: true)
                        dismiss()
                    }
                }
        )
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = store.settings.keepScreenAwake
            UIDevice.current.isBatteryMonitoringEnabled = store.settings.showFooterBattery
            beginReadingTimer()
        }
        .onDisappear {
            chapterLoadTask?.cancel()
            toastTask?.cancel()
            repaginateDebounceTask?.cancel()
            flushReadingTimer()
            UIApplication.shared.isIdleTimerDisabled = false
            UIDevice.current.isBatteryMonitoringEnabled = false
            persistProgress(immediate: true)
        }
        .onChange(of: store.settings.showFooterBattery) { _, enabled in
            UIDevice.current.isBatteryMonitoringEnabled = enabled
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                UIApplication.shared.isIdleTimerDisabled = store.settings.keepScreenAwake
                UIDevice.current.isBatteryMonitoringEnabled = store.settings.showFooterBattery
                beginReadingTimer()
            } else {
                flushReadingTimer()
                UIApplication.shared.isIdleTimerDisabled = false
                UIDevice.current.isBatteryMonitoringEnabled = false
                persistProgress(immediate: true)
            }
        }
        .alert("检测到坚果云进度", isPresented: Binding(
            get: { pendingWebDAVProgress != nil },
            set: { if !$0 { pendingWebDAVProgress = nil } }
        )) {
            Button("跳转到该位置") {
                if let resolved = pendingWebDAVProgress {
                    applyWebDAVProgress(resolved)
                }
                pendingWebDAVProgress = nil
            }
            Button("保留当前位置", role: .cancel) {
                pendingWebDAVProgress = nil
            }
        } message: {
            if let resolved = pendingWebDAVProgress {
                Text("坚果云记录进度：\(resolved.chapterTitle)（\(resolved.percent)%），是否跳转？")
            }
        }
        .alert("检测到云端阅读进度", isPresented: Binding(
            get: { pendingRemoteProgress != nil },
            set: { if !$0 { pendingRemoteProgress = nil } }
        )) {
            Button("跳转到云端位置") {
                if let remote = pendingRemoteProgress {
                    applyRemoteProgress(remote)
                }
                pendingRemoteProgress = nil
            }
            Button("保留当前位置", role: .cancel) {
                pendingRemoteProgress = nil
            }
        } message: {
            if let remote = pendingRemoteProgress {
                Text("来自「\(remote.device)」的最新进度为 \(String(format: "%.1f%%", remote.percentage * 100))，是否跳转？")
            }
        }
        .sheet(isPresented: $showToc) {
            if let book {
                NavigationStack {
                    ChapterListPickerView(
                        chapters: book.chapters,
                        currentIndex: currentChapterIndex,
                        bookmarks: book.bookmarks,
                        onSelect: { selected in
                            showToc = false
                            showHUD = false
                            startLoadingChapter(index: selected, resetOffset: true)
                        },
                        onSelectBookmark: { bookmark in
                            showToc = false
                            showHUD = false
                            startLoadingChapter(
                                index: bookmark.chapterIndex,
                                resetOffset: false,
                                explicitCharOffset: bookmark.charOffset
                            )
                        },
                        onDeleteBookmark: { bookmark in
                            store.removeBookmark(bookId: bookId, bookmarkId: bookmark.id)
                        }
                    )
                }
            }
        }
        .onChange(of: book?.textFilterRules) { _, _ in
            refreshFilteredBody()
            repaginate()
        }
        .sheet(isPresented: $showSettings) {
            ReaderSettingsSheet()
                .environment(store)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showCacheSheet) {
            ChapterCacheSheet(bookId: bookId, currentChapterIndex: currentChapterIndex)
                .environment(store)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $longPressedParagraph) { item in
            ParagraphFilterEditorSheet(
                bookName: book?.name ?? "本书",
                initialParagraph: item.text,
                chapterRawBody: currentContent?.body ?? "",
                existingRule: nil,
                existingRulesCount: book?.textFilterRules.count ?? 0,
                onSave: { rule in
                    store.upsertTextFilterRule(bookId: bookId, rule: rule)
                    showToast(rule.isDeletion ? "已过滤本书对应文字" : "已替换本书对应文字")
                },
                onOpenRuleList: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showFilterRulesList = true
                    }
                }
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showFilterRulesList) {
            BookTextFilterListSheet(
                bookId: bookId,
                chapterRawBody: currentContent?.body ?? ""
            )
            .environment(store)
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: - Vertical Scroll Mode

    private var scrollModeView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: CGFloat(settings.paragraphSpacing)) {
                Text(currentContent?.title ?? "")
                    .font(settings.resolvedSwiftUIFont(size: CGFloat(settings.fontSize + 5), weight: .semibold))
                    .foregroundStyle(settings.theme.textColor)
                    .padding(.top, 16)

                ForEach(Array(cachedScrollParagraphs.enumerated()), id: \.offset) { _, para in
                    Text((settings.paragraphIndent ? "　　" : "") + para)
                        .font(settings.resolvedSwiftUIFont(size: CGFloat(settings.fontSize)))
                        .foregroundStyle(settings.theme.textColor)
                        .tracking(CGFloat(settings.letterSpacing))
                        .underline(settings.underlineStyle != .none, color: settings.theme.textColor.opacity(0.45))
                        .lineSpacing(CGFloat(settings.lineSpacing))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onLongPressGesture(minimumDuration: 0.45) {
                            let feedback = UIImpactFeedbackGenerator(style: .medium)
                            feedback.impactOccurred()
                            presentParagraphFilter(for: para)
                        }
                }

                HStack(spacing: 16) {
                    Button("上一章") { goToPreviousChapter(jumpToLastPage: false) }
                        .buttonStyle(.bordered)
                        .disabled(currentChapterIndex <= 0)
                    Button("下一章") { goToNextChapter() }
                        .buttonStyle(.borderedProminent)
                        .disabled((book?.chapters.count ?? 0) <= currentChapterIndex + 1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
            }
            .padding(.leading, CGFloat(settings.leftMargin))
            .padding(.trailing, CGFloat(settings.rightMargin))
            .padding(.top, CGFloat(settings.topMargin))
            .padding(.bottom, CGFloat(settings.bottomMargin))
        }
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
        }
    }

    // MARK: - Refined Immersive HUD Overlay

    private var hudSurfaceColor: Color {
        if settings.theme == .pureBlack {
            return Color(red: 0.04, green: 0.04, blue: 0.05).opacity(0.96)
        } else if settings.theme.isDark {
            return Color(red: 0.11, green: 0.11, blue: 0.13).opacity(0.95)
        } else {
            return settings.theme.backgroundColor.opacity(0.96)
        }
    }

    private var hudPrimaryColor: Color {
        settings.theme.isDark ? Color(white: 0.92) : settings.theme.textColor
    }

    private var hudSecondaryColor: Color {
        hudPrimaryColor.opacity(0.55)
    }

    private var hudDividerColor: Color {
        hudPrimaryColor.opacity(0.10)
    }

    private var hudOverlay: some View {
        VStack(spacing: 0) {
            // Refined Top Bar
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button {
                        persistProgress()
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(hudPrimaryColor)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(hudPrimaryColor.opacity(0.08)))
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(book?.name ?? "")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(hudPrimaryColor)
                            .lineLimit(1)
                        Text(currentContent?.title ?? "")
                            .font(.caption2)
                            .foregroundStyle(hudSecondaryColor)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    if hasAnyCloudSyncConfigured {
                        Menu {
                            if store.syncConfig.webDAV.isConfigured && store.syncConfig.webDAV.enableProgressSync {
                                Section("坚果云同步") {
                                    Button {
                                        pullWebDAVChapterProgress(silent: false)
                                    } label: {
                                        Label("拉取坚果云进度", systemImage: "icloud.and.arrow.down")
                                    }
                                    Button {
                                        pushWebDAVChapterProgressIfNeeded(silent: false, force: true)
                                    } label: {
                                        Label("推送进度到坚果云", systemImage: "icloud.and.arrow.up")
                                    }
                                }
                            }
                            if store.syncConfig.koSync.isEnabled && store.syncConfig.koSync.isConfigured {
                                Section("KOReader 云同步") {
                                    Button {
                                        pullCloudProgress(silent: false)
                                    } label: {
                                        Label("拉取 KOSync 进度", systemImage: "arrow.down.circle")
                                    }
                                    Button {
                                        pushCloudProgressIfNeeded(silent: false, force: true)
                                    } label: {
                                        Label("推送 KOSync 进度", systemImage: "arrow.up.circle")
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(isSyncingProgress ? Color.accentColor : hudPrimaryColor)
                                .frame(width: 34, height: 34)
                                .background(Circle().fill(hudPrimaryColor.opacity(0.08)))
                        }
                    }

                    let isBookmarked = isCurrentPageBookmarked
                    Button {
                        handleToggleBookmark()
                    } label: {
                        Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(isBookmarked ? Color.orange : hudPrimaryColor)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(hudPrimaryColor.opacity(0.08)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        showCacheSheet = true
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(hudPrimaryColor)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(hudPrimaryColor.opacity(0.08)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        startLoadingChapter(index: currentChapterIndex, forceRefresh: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(hudPrimaryColor)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(hudPrimaryColor.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 10)

                Rectangle()
                    .fill(hudDividerColor)
                    .frame(height: 0.5)
            }
            .background(hudSurfaceColor.ignoresSafeArea(edges: .top))

            Spacer()
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { showHUD = false }
                }

            // Refined Bottom Dock
            VStack(spacing: 0) {
                Rectangle()
                    .fill(hudDividerColor)
                    .frame(height: 0.5)

                VStack(spacing: 14) {
                    if let book, !book.chapters.isEmpty {
                        let previewIndex = isDraggingSlider
                            ? min(max(0, Int(sliderChapterValue.rounded())), book.chapters.count - 1)
                            : currentChapterIndex
                        let previewTitle = book.chapters.indices.contains(previewIndex)
                            ? book.chapters[previewIndex].title
                            : (currentContent?.title ?? book.currentChapterTitle)
                        let percent = Double(previewIndex + 1) / Double(max(1, book.chapters.count)) * 100

                        HStack {
                            Text(previewTitle)
                                .font(.caption)
                                .foregroundStyle(hudPrimaryColor)
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: "%d / %d · %.1f%%", previewIndex + 1, book.chapters.count, percent))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(hudSecondaryColor)
                        }

                        HStack(spacing: 14) {
                            Button {
                                goToPreviousChapter(jumpToLastPage: false)
                            } label: {
                                Text("上一章")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(currentChapterIndex <= 0 ? hudSecondaryColor.opacity(0.5) : hudPrimaryColor)
                            }
                            .buttonStyle(.plain)
                            .disabled(currentChapterIndex <= 0)

                            Slider(
                                value: $sliderChapterValue,
                                in: 0...Double(max(1, book.chapters.count - 1)),
                                step: 1,
                                onEditingChanged: { editing in
                                    isDraggingSlider = editing
                                    if !editing {
                                        let target = min(max(0, Int(sliderChapterValue.rounded())), book.chapters.count - 1)
                                        if target != currentChapterIndex {
                                            startLoadingChapter(index: target, resetOffset: true)
                                        }
                                    }
                                }
                            )
                            .tint(hudPrimaryColor)

                            Button {
                                goToNextChapter()
                            } label: {
                                Text("下一章")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(currentChapterIndex + 1 >= book.chapters.count ? hudSecondaryColor.opacity(0.5) : hudPrimaryColor)
                            }
                            .buttonStyle(.plain)
                            .disabled(currentChapterIndex + 1 >= book.chapters.count)
                        }
                    }

                    HStack(spacing: 0) {
                        hudButton(icon: "list.bullet", label: "目录") {
                            showToc = true
                        }
                        hudButton(
                            icon: settings.theme.isDark ? "sun.max" : "moon",
                            label: settings.theme.isDark ? "日间" : "夜间"
                        ) {
                            store.updateSettings {
                                $0.theme = $0.theme.isDark ? .parchment : .darkNight
                            }
                        }
                        hudButton(
                            icon: "line.3.horizontal.decrease.circle",
                            label: activeFilterRuleCount > 0 ? "净化(\(activeFilterRuleCount))" : "净化"
                        ) {
                            showFilterRulesList = true
                        }
                        hudButton(icon: "textformat.size", label: "排版") {
                            showSettings = true
                        }
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 12)
            }
            .background(hudSurfaceColor.ignoresSafeArea(edges: .bottom))
        }
    }

    private func hudButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                Text(label)
                    .font(.caption2)
            }
            .foregroundStyle(hudPrimaryColor)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Chapter & Pagination Logic

    private var currentPageRange: NSRange {
        guard pages.indices.contains(currentPageIndex) else { return NSRange(location: 0, length: 0) }
        return pages[currentPageIndex].characterRange
    }

    private var isCurrentPageBookmarked: Bool {
        store.hasBookmark(bookId: bookId, chapterIndex: currentChapterIndex, pageRange: currentPageRange)
    }

    private func handleToggleBookmark() {
        let excerpt: String
        if pages.indices.contains(currentPageIndex) {
            excerpt = pages[currentPageIndex].attributedText.string
        } else {
            excerpt = currentContent?.body ?? ""
        }
        let chapterTitle = currentContent?.title ?? book?.currentChapterTitle ?? "第 \(currentChapterIndex + 1) 章"
        let added = store.toggleBookmark(
            bookId: bookId,
            chapterIndex: currentChapterIndex,
            chapterTitle: chapterTitle,
            pageRange: currentPageRange,
            excerpt: excerpt
        )
        showToast(added ? "已添加书签" : "已移除书签")
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = message
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            if toastMessage == message {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toastMessage = nil
                }
            }
        }
    }

    private func computeTextAreaSize(for totalSize: CGSize, safeArea: EdgeInsets) -> CGSize {
        let width = max(100, totalSize.width - CGFloat(settings.leftMargin + settings.rightMargin))
        let topHeaderHeight: CGFloat = settings.showHeaderChapter ? (2 + 18) : 0
        let bottomFooterHeight: CGFloat = settings.hasAnyFooterItem ? (14 + 16) : 12
        let height = max(
            120,
            totalSize.height + safeArea.bottom
                - topHeaderHeight - CGFloat(settings.topMargin)
                - bottomFooterHeight - CGFloat(settings.bottomMargin)
        )
        return CGSize(width: width, height: height)
    }

    private func startLoadingChapter(
        index: Int,
        forceRefresh: Bool = false,
        resetOffset: Bool = false,
        explicitCharOffset: Int? = nil
    ) {
        chapterLoadTask?.cancel()
        chapterLoadTask = Task {
            await loadChapter(
                index: index,
                forceRefresh: forceRefresh,
                resetOffset: resetOffset,
                explicitCharOffset: explicitCharOffset
            )
        }
    }

    private func loadChapter(
        index: Int,
        forceRefresh: Bool = false,
        resetOffset: Bool = false,
        explicitCharOffset: Int? = nil
    ) async {
        guard let book, book.chapters.indices.contains(index) else { return }
        isLoading = true
        errorMessage = nil
        currentChapterIndex = index
        if !isDraggingSlider {
            sliderChapterValue = Double(index)
        }

        do {
            let content = try await store.loadChapterContent(
                book: book,
                chapterIndex: index,
                forceRefresh: forceRefresh
            )
            guard !Task.isCancelled else { return }
            currentContent = content
            refreshFilteredBody()
            store.recordChapterRead()
            let savedOffset = explicitCharOffset ?? (resetOffset ? 0 : (index == book.currentChapterIndex ? book.currentCharOffset : 0))
            repaginate(targetCharOffset: savedOffset)
            isLoading = false
            persistProgress(immediate: true)

            // Preload next chapter in background
            store.preloadChapter(book: book, chapterIndex: index + 1)
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func presentParagraphFilter(for rawFragment: String) {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "　"))
        let cleaned = rawFragment.trimmingCharacters(in: trimSet)
        guard !cleaned.isEmpty else { return }

        // If a paragraph was split across a page boundary, expand it to the complete paragraph in the current chapter.
        let paragraphs = filteredBody
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: trimSet) }
            .filter { !$0.isEmpty }
        let resolved: String
        if let exact = paragraphs.first(where: { $0 == cleaned }) {
            resolved = exact
        } else if let enclosing = paragraphs.first(where: { $0.contains(cleaned) }) {
            resolved = enclosing
        } else {
            resolved = cleaned
        }

        if showHUD {
            withAnimation(.easeInOut(duration: 0.15)) { showHUD = false }
        }
        longPressedParagraph = LongPressedParagraphItem(text: resolved)
    }

    private func repaginate(targetCharOffset: Int? = nil) {
        guard let content = currentContent, viewportSize.width > 40 else { return }
        let preservedOffset = targetCharOffset ?? (pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].characterRange.location : 0)
        let newPages = TextKitPaginator.paginate(
            title: content.title,
            body: filteredBody,
            pageSize: viewportSize,
            settings: settings
        )
        pages = newPages
        paginationRevision &+= 1
        if pendingJumpToLastPage {
            currentPageIndex = max(0, newPages.count - 1)
            pendingJumpToLastPage = false
        } else {
            currentPageIndex = TextKitPaginator.pageIndex(for: preservedOffset, in: newPages)
        }
    }

    private func goToNextChapter() {
        guard let book, currentChapterIndex + 1 < book.chapters.count else { return }
        startLoadingChapter(index: currentChapterIndex + 1, resetOffset: true)
    }

    private func goToPreviousChapter(jumpToLastPage: Bool) {
        guard currentChapterIndex > 0 else { return }
        pendingJumpToLastPage = jumpToLastPage
        startLoadingChapter(index: currentChapterIndex - 1, resetOffset: true)
    }

    private func beginReadingTimer() {
        if readingSessionStart == nil {
            readingSessionStart = Date()
        }
    }

    private func flushReadingTimer() {
        guard let start = readingSessionStart else { return }
        readingSessionStart = nil
        let elapsed = Int(Date().timeIntervalSince(start))
        store.recordReadingSession(bookId: bookId, seconds: elapsed)
    }

    private func persistProgress(immediate: Bool = false) {
        let offset = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].characterRange.location : 0
        store.updateReadingProgress(bookId: bookId, chapterIndex: currentChapterIndex, charOffset: offset, immediate: immediate)
    }

    // MARK: - Jianguoyun WebDAV Sync (`bookProgress`)

    private func pullWebDAVChapterProgress(silent: Bool) {
        guard !isSyncingProgress else { return }
        guard store.syncConfig.webDAV.isConfigured && store.syncConfig.webDAV.enableProgressSync else { return }
        guard let book, !book.isDemoBook else { return }
        isSyncingProgress = true
        let currentIdx = currentChapterIndex
        let currentOff = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].characterRange.location : book.currentCharOffset

        Task {
            defer { isSyncingProgress = false }
            do {
                guard let resolved = try await store.pullWebDAVProgress(bookId: bookId) else {
                    if !silent { showToast("坚果云暂无该书的进度记录") }
                    return
                }
                let isSameSpot = resolved.chapterIndex == currentIdx && abs(resolved.charOffset - currentOff) < 80
                if silent {
                    if !isSameSpot {
                        pendingWebDAVProgress = resolved
                    }
                } else {
                    if isSameSpot {
                        showToast("已是坚果云最新位置（\(resolved.chapterTitle) · \(resolved.percent)%）")
                    } else {
                        pendingWebDAVProgress = resolved
                    }
                }
            } catch {
                if !silent {
                    showToast("拉取坚果云进度失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func pushWebDAVChapterProgressIfNeeded(silent: Bool, force: Bool = false) {
        guard store.syncConfig.webDAV.isConfigured && store.syncConfig.webDAV.enableProgressSync else { return }
        guard let book, !book.isDemoBook else { return }
        let offset = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].characterRange.location : book.currentCharOffset
        let key = "\(currentChapterIndex):\(offset)"
        if !force && key == lastPushedWebDAVKey { return }
        lastPushedWebDAVKey = key

        let targetBookId = bookId
        let targetChapter = currentChapterIndex
        let title = currentContent?.title ?? book.currentChapterTitle
        let pageIdx = currentPageIndex
        let totalPages = max(1, pages.count)
        let storeRef = store
        Task {
            do {
                let pct = try await storeRef.pushWebDAVProgress(
                    bookId: targetBookId,
                    chapterIndex: targetChapter,
                    chapterTitle: title,
                    charOffset: offset,
                    page: pageIdx,
                    pageCount: totalPages
                )
                if !silent {
                    showToast("已推送进度到坚果云（\(title) · \(pct)%）")
                }
            } catch {
                if !silent {
                    showToast("推送坚果云进度失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func applyWebDAVProgress(_ resolved: AppStore.ResolvedWebDAVProgress) {
        lastPushedWebDAVKey = "\(resolved.chapterIndex):\(resolved.charOffset)"
        startLoadingChapter(
            index: resolved.chapterIndex,
            resetOffset: false,
            explicitCharOffset: resolved.charOffset
        )
        showToast("已精准跳转到「\(resolved.chapterTitle)」（\(resolved.percent)%）")
    }

    // MARK: - KOReader Cloud Sync (KOSync, Event-Driven / Zero-Timer)

    private func pullCloudProgress(silent: Bool) {
        guard !isSyncingProgress else { return }
        guard let book, !book.isDemoBook else { return }
        isSyncingProgress = true
        let currentIdx = currentChapterIndex
        let currentOffset = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].characterRange.location : book.currentCharOffset
        let localPct = KOSyncProgressMapper.computePercentage(book: book, chapterIndex: currentIdx, charOffset: currentOffset)
        let myDeviceId = store.syncConfig.koSync.deviceId

        Task {
            defer { isSyncingProgress = false }
            do {
                guard let remote = try await store.pullKOSyncProgress(bookId: bookId) else {
                    if !silent { showToast("云端暂无该书的阅读进度") }
                    return
                }
                let diff = abs(remote.percentage - localPct)
                if silent {
                    if remote.deviceId != myDeviceId && diff > 0.005 {
                        pendingRemoteProgress = remote
                    }
                } else {
                    if diff <= 0.002 {
                        showToast("已是最新进度（\(String(format: "%.1f%%", remote.percentage * 100))）")
                    } else {
                        pendingRemoteProgress = remote
                    }
                }
            } catch {
                if !silent {
                    showToast("拉取进度失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func pushCloudProgressIfNeeded(silent: Bool, force: Bool = false) {
        guard store.syncConfig.koSync.isEnabled && store.syncConfig.koSync.isConfigured else { return }
        if silent && !store.syncConfig.koSync.autoSyncOnOpenAndClose { return }
        guard let book, !book.isDemoBook else { return }

        let offset = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].characterRange.location : book.currentCharOffset
        let key = "\(currentChapterIndex):\(offset)"
        if !force && key == lastPushedProgressKey { return }
        lastPushedProgressKey = key

        let targetBookId = bookId
        let targetChapter = currentChapterIndex
        let storeRef = store
        Task {
            do {
                let pct = try await storeRef.pushKOSyncProgress(
                    bookId: targetBookId,
                    chapterIndex: targetChapter,
                    charOffset: offset
                )
                if !silent {
                    showToast("已推送进度至云端（\(String(format: "%.1f%%", pct * 100))）")
                }
            } catch {
                if !silent {
                    showToast("推送进度失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func applyRemoteProgress(_ remote: KOSyncRemoteProgress) {
        guard let book else { return }
        let target = KOSyncProgressMapper.resolvePosition(remote: remote, for: book)
        lastPushedProgressKey = "\(target.chapterIndex):\(target.charOffset)"
        startLoadingChapter(
            index: target.chapterIndex,
            resetOffset: false,
            explicitCharOffset: target.charOffset
        )
        let title = book.chapters.indices.contains(target.chapterIndex) ? book.chapters[target.chapterIndex].title : ""
        showToast("已跳转到「\(title.isEmpty ? String(format: "%.1f%%", remote.percentage * 100) : title)」")
    }
}

// MARK: - Reader Typography & Theme Sheet

private struct ReaderSettingsSheet: View {
    @Environment(AppStore.self) private var store
    @State private var showFontImporter = false
    @State private var fontError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("一键排版方案") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(ReaderTypographyPreset.allCases) { preset in
                                let isActive = preset.matches(store.settings)
                                Button {
                                    store.updateSettings { preset.apply(to: &$0) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 4) {
                                            Text(preset.rawValue)
                                                .font(.subheadline.weight(.semibold))
                                            if isActive {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.caption)
                                            }
                                        }
                                        Text(preset.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(isActive ? .white.opacity(0.85) : .secondary)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(isActive ? Color.accentColor : Color(.secondarySystemFill))
                                    )
                                    .foregroundStyle(isActive ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("阅读主题") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(ReaderTheme.allCases) { theme in
                                Button {
                                    store.updateSettings { $0.theme = theme }
                                } label: {
                                    VStack(spacing: 6) {
                                        Circle()
                                            .fill(theme.backgroundColor)
                                            .frame(width: 40, height: 40)
                                            .overlay(
                                                Circle().stroke(
                                                    store.settings.theme == theme ? Color.accentColor : Color(.separator),
                                                    lineWidth: store.settings.theme == theme ? 2.5 : 1
                                                )
                                            )
                                        Text(theme.rawValue)
                                            .font(.appCaption2)
                                            .foregroundStyle(.primary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("字号与行距") {
                    HStack {
                        Text("字号 \(Int(store.settings.fontSize))")
                        Slider(
                            value: Binding(
                                get: { store.settings.fontSize },
                                set: { v in store.updateSettings { $0.fontSize = v.rounded() } }
                            ),
                            in: 14...30,
                            step: 1
                        )
                    }
                    HStack {
                        Text("行距 \(Int(store.settings.lineSpacing))")
                        Slider(
                            value: Binding(
                                get: { store.settings.lineSpacing },
                                set: { v in store.updateSettings { $0.lineSpacing = v.rounded() } }
                            ),
                            in: 4...20,
                            step: 1
                        )
                    }
                    HStack {
                        Text("段距 \(Int(store.settings.paragraphSpacing))")
                        Slider(
                            value: Binding(
                                get: { store.settings.paragraphSpacing },
                                set: { v in store.updateSettings { $0.paragraphSpacing = v.rounded() } }
                            ),
                            in: 4...24,
                            step: 1
                        )
                    }
                    HStack {
                        Text(String(format: "字距 %.1f", store.settings.letterSpacing))
                        Slider(
                            value: Binding(
                                get: { store.settings.letterSpacing },
                                set: { v in store.updateSettings { $0.letterSpacing = (v * 10).rounded() / 10 } }
                            ),
                            in: 0...3.0,
                            step: 0.2
                        )
                    }
                }

                Section("正文下划线") {
                    Picker("下划线样式", selection: Binding(
                        get: { store.settings.underlineStyle },
                        set: { v in store.updateSettings { $0.underlineStyle = v } }
                    )) {
                        ForEach(TextUnderlineStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)

                    if store.settings.underlineStyle != .none {
                        HStack {
                            Text(String(format: "下划线偏移 %.1f", store.settings.underlineOffset))
                            Slider(
                                value: Binding(
                                    get: { store.settings.underlineOffset },
                                    set: { v in store.updateSettings { $0.underlineOffset = (v * 2).rounded() / 2 } }
                                ),
                                in: 0...8.0,
                                step: 0.5
                            )
                        }
                    }
                }

                Section("页面四周边距") {
                    HStack {
                        Text("上边距 \(Int(store.settings.topMargin))")
                        Slider(
                            value: Binding(
                                get: { store.settings.topMargin },
                                set: { v in store.updateSettings { $0.topMargin = v.rounded() } }
                            ),
                            in: 0...48,
                            step: 2
                        )
                    }
                    HStack {
                        Text("下边距 \(Int(store.settings.bottomMargin))")
                        Slider(
                            value: Binding(
                                get: { store.settings.bottomMargin },
                                set: { v in store.updateSettings { $0.bottomMargin = v.rounded() } }
                            ),
                            in: 0...48,
                            step: 2
                        )
                    }
                    HStack {
                        Text("左边距 \(Int(store.settings.leftMargin))")
                        Slider(
                            value: Binding(
                                get: { store.settings.leftMargin },
                                set: { v in store.updateSettings { $0.leftMargin = v.rounded() } }
                            ),
                            in: 8...48,
                            step: 2
                        )
                    }
                    HStack {
                        Text("右边距 \(Int(store.settings.rightMargin))")
                        Slider(
                            value: Binding(
                                get: { store.settings.rightMargin },
                                set: { v in store.updateSettings { $0.rightMargin = v.rounded() } }
                            ),
                            in: 8...48,
                            step: 2
                        )
                    }
                }

                Section("页眉与页脚显示") {
                    Toggle("显示章节名", isOn: Binding(
                        get: { store.settings.showHeaderChapter },
                        set: { v in store.updateSettings { $0.showHeaderChapter = v } }
                    ))
                    Toggle("显示时间", isOn: Binding(
                        get: { store.settings.showFooterTime },
                        set: { v in store.updateSettings { $0.showFooterTime = v } }
                    ))
                    Toggle("显示设备电量", isOn: Binding(
                        get: { store.settings.showFooterBattery },
                        set: { v in store.updateSettings { $0.showFooterBattery = v } }
                    ))
                    Toggle("显示页数", isOn: Binding(
                        get: { store.settings.showFooterPage },
                        set: { v in store.updateSettings { $0.showFooterPage = v } }
                    ))
                }

                Section("翻页模式") {
                    Picker("翻页模式", selection: Binding(
                        get: { store.settings.pageTurnMode },
                        set: { v in store.updateSettings { $0.pageTurnMode = v } }
                    )) {
                        ForEach(PageTurnMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("正文字体") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(ReaderFontStyle.allCases) { style in
                                let selected = store.settings.customFontPostScriptName == nil && store.settings.fontStyle == style
                                Button {
                                    store.updateSettings {
                                        $0.fontStyle = style
                                        $0.customFontPostScriptName = nil
                                    }
                                } label: {
                                    Text(style.rawValue)
                                        .font(Font(style.uiFont(size: 13)))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(selected ? Color.accentColor : Color(.secondarySystemFill)))
                                        .foregroundStyle(selected ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }

                            ForEach(store.customFonts) { custom in
                                let selected = store.settings.customFontPostScriptName == custom.postScriptName
                                Button {
                                    store.updateSettings { $0.customFontPostScriptName = custom.postScriptName }
                                } label: {
                                    Text(custom.displayName)
                                        .font(.custom(custom.postScriptName, size: 13))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(selected ? Color.accentColor : Color(.secondarySystemFill)))
                                        .foregroundStyle(selected ? .white : .primary)
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                showFontImporter = true
                            } label: {
                                Label("导入字体", systemImage: "plus")
                                    .font(.appCaption.weight(.medium))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Capsule().stroke(Color.accentColor, lineWidth: 1))
                                    .foregroundStyle(Color.accentColor)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("排版设置")
            .navigationBarTitleDisplayMode(.inline)
            .fileImporter(
                isPresented: $showFontImporter,
                allowedContentTypes: [
                    UTType(filenameExtension: "ttf") ?? .font,
                    UTType(filenameExtension: "otf") ?? .font,
                    UTType(filenameExtension: "ttc") ?? .font,
                    .font
                ],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    do {
                        _ = try store.importCustomFont(from: url)
                    } catch {
                        fontError = error.localizedDescription
                    }
                case .failure(let error):
                    fontError = error.localizedDescription
                }
            }
            .alert("导入字体失败", isPresented: Binding(
                get: { fontError != nil },
                set: { if !$0 { fontError = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(fontError ?? "")
            }
        }
    }
}
