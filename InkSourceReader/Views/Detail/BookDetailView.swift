import SwiftUI
import BookSourceEngine

struct BookDetailView: View {
    @Environment(AppStore.self) private var store

    @State private var selectedResult: SearchBookResult
    let alternativeResults: [SearchBookResult]

    @State private var detail: BookDetail?
    @State private var chapters: [ChapterInfo] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showFullToc = false
    @State private var showSourcePicker = false
    @State private var readerBookId: String?
    @State private var detailLoadTask: Task<Void, Never>?

    init(initialResult: SearchBookResult, alternativeResults: [SearchBookResult]) {
        _selectedResult = State(initialValue: initialResult)
        self.alternativeResults = alternativeResults
    }

    private var onShelf: Bool {
        store.isOnBookshelf(bookUrl: selectedResult.bookUrl, name: selectedResult.name, author: selectedResult.author)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                actionButtons

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .font(.appCaption)
                        .foregroundStyle(.orange)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.1)))
                }

                if let intro = detail?.intro ?? selectedResult.intro, !intro.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("简介")
                            .font(.appHeadline)
                        Text(TextSanitizer.clean(intro))
                            .font(.appSubheadline)
                            .foregroundStyle(.secondary)
                            .lineSpacing(4)
                    }
                }

                tocPreviewSection
            }
            .padding()
        }
        .navigationTitle("书籍详情")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            startLoadingDetailAndToc()
        }
        .onChange(of: selectedResult.id) { _, _ in
            startLoadingDetailAndToc()
        }
        .onDisappear {
            detailLoadTask?.cancel()
        }
        .sheet(isPresented: $showFullToc) {
            NavigationStack {
                ChapterListPickerView(chapters: chapters, currentIndex: 0) { idx in
                    showFullToc = false
                    openReader(startingAt: idx)
                }
            }
        }
        .confirmationDialog("切换书源", isPresented: $showSourcePicker, titleVisibility: .visible) {
            ForEach(alternativeResults) { candidate in
                let authorTag = candidate.author.isEmpty ? "" : " · \(candidate.author)"
                Button("\(candidate.sourceName)\(authorTag)\(candidate.id == selectedResult.id ? "（当前）" : "")") {
                    selectedResult = candidate
                }
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { readerBookId != nil },
            set: { if !$0 { readerBookId = nil } }
        )) {
            if let id = readerBookId {
                ReaderView(bookId: id)
                    .environment(store)
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 16) {
            BookCoverView(
                title: detail?.name ?? selectedResult.name,
                author: detail?.author ?? selectedResult.author,
                coverUrl: detail?.coverUrl ?? selectedResult.coverUrl,
                referer: selectedResult.sourceUrl,
                headers: store.source(for: selectedResult.sourceUrl)?.parsedHeaders
            )
            .frame(width: 96, height: 133)

            VStack(alignment: .leading, spacing: 8) {
                Text(detail?.name ?? selectedResult.name)
                    .font(.appTitle3.bold())
                    .lineLimit(2)
                Text(detail?.author ?? selectedResult.author)
                    .font(.appSubheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                let tags = displayTags
                if !tags.isEmpty {
                    FlowTagLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(tags, id: \.text) { tag in
                            Text(tag.text)
                                .font(.appCaption2.weight(tag.isAccent ? .semibold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    Capsule().fill(
                                        tag.isAccent
                                            ? tag.accentColor.opacity(0.16)
                                            : Color(.secondarySystemFill)
                                    )
                                )
                                .foregroundStyle(tag.isAccent ? tag.accentColor : .secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }

                Button {
                    if alternativeResults.count > 1 {
                        showSourcePicker = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "globe")
                        Text(selectedResult.sourceName)
                            .lineLimit(1)
                        if alternativeResults.count > 1 {
                            Text("(\(alternativeResults.count)源可换)")
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private struct DisplayTag {
        let text: String
        let isAccent: Bool
        let accentColor: Color
    }

    private var displayTags: [DisplayTag] {
        var tags: [DisplayTag] = []
        var seen = Set<String>()

        let isComic = selectedResult.sourceType == 2
        let typeLabel = isComic ? "漫画" : "小说"
        tags.append(DisplayTag(text: typeLabel, isAccent: true, accentColor: isComic ? .indigo : .teal))
        seen.insert(typeLabel)

        if let rawKind = detail?.kind ?? selectedResult.kind, !rawKind.isEmpty {
            let cleanedKind = TextSanitizer.clean(rawKind)
            let separators = CharacterSet(charactersIn: ",，、|/·\n\r\t")
            let parts = cleanedKind
                .components(separatedBy: separators)
                .flatMap { $0.components(separatedBy: "  ") }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.count <= 16 }

            for part in parts {
                guard !seen.contains(part) else { continue }
                seen.insert(part)
                tags.append(DisplayTag(text: part, isAccent: false, accentColor: .secondary))
                if tags.count >= 7 { break }
            }
        }

        if let rawWords = detail?.wordCount ?? selectedResult.wordCount {
            let words = TextSanitizer.clean(rawWords).trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty && words.count <= 16 && !seen.contains(words) {
                tags.append(DisplayTag(text: words, isAccent: false, accentColor: .secondary))
            }
        }
        return tags
    }

    private var actionButtons: some View {
        HStack(spacing: 12) {
            Button {
                let book = makeBookshelfBook()
                store.addToBookshelf(book)
            } label: {
                Label(onShelf ? "已在书架" : "加入书架", systemImage: onShelf ? "checkmark" : "plus")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .disabled(onShelf)

            Button {
                openReader(startingAt: nil)
            } label: {
                Label("开始阅读", systemImage: "book.fill")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .disabled(chapters.isEmpty)
        }
    }

    private var tocPreviewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("目录（共 \(chapters.count) 章）")
                    .font(.appHeadline)
                Spacer()
                if !chapters.isEmpty {
                    Button("全部目录") {
                        showFullToc = true
                    }
                    .font(.appSubheadline)
                }
            }

            if isLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在拉取详情与目录...")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("取消加载") {
                        detailLoadTask?.cancel()
                        isLoading = false
                        errorMessage = "已取消目录加载，可切换书源或点击重试"
                    }
                    .font(.appCaption.weight(.medium))
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
                .padding(.vertical, 12)
            } else if chapters.isEmpty {
                HStack {
                    Text("未能解析到章节列表")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("重新加载") {
                        startLoadingDetailAndToc()
                    }
                    .font(.appCaption)
                    .buttonStyle(.bordered)
                }
            } else {
                ForEach(chapters.prefix(8)) { ch in
                    Button {
                        openReader(startingAt: ch.index)
                    } label: {
                        HStack {
                            Text(ch.title)
                                .font(.appSubheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.appCaption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 6)
                    }
                    Divider()
                }
            }
        }
    }

    private func startLoadingDetailAndToc() {
        detailLoadTask?.cancel()
        detailLoadTask = Task {
            await loadDetailAndToc()
        }
    }

    private func loadDetailAndToc() async {
        isLoading = true
        errorMessage = nil
        chapters = []

        guard let source = store.source(for: selectedResult.sourceUrl) else {
            errorMessage = "未找到对应书源"
            isLoading = false
            return
        }

        do {
            let fetchedDetail = try await BookSourceService.shared.fetchBookDetail(
                bookUrl: selectedResult.bookUrl,
                source: source,
                fallbackName: selectedResult.name,
                fallbackAuthor: selectedResult.author
            )
            guard !Task.isCancelled else { return }
            self.detail = fetchedDetail
            let fetchedChapters = try await BookSourceService.shared.fetchChapterList(
                tocUrl: fetchedDetail.tocUrl,
                source: source
            )
            guard !Task.isCancelled else { return }
            self.chapters = fetchedChapters
            self.isLoading = false
        } catch {
            guard !Task.isCancelled else { return }
            self.errorMessage = error.localizedDescription
            self.isLoading = false
        }
    }

    private func makeBookshelfBook(startingAt chapterIndex: Int = 0) -> BookshelfBook {
        if var existing = store.bookshelfBook(
            matching: selectedResult.bookUrl,
            name: selectedResult.name,
            author: selectedResult.author
        ) {
            if !chapters.isEmpty {
                existing.chapters = chapters
                existing.lastChapterTitle = chapters.last?.title
            }
            return existing
        }
        return BookshelfBook(
            name: detail?.name ?? selectedResult.name,
            author: detail?.author ?? selectedResult.author,
            intro: detail?.intro ?? selectedResult.intro,
            kind: detail?.kind ?? selectedResult.kind,
            coverUrl: detail?.coverUrl ?? selectedResult.coverUrl,
            bookUrl: selectedResult.bookUrl,
            tocUrl: detail?.tocUrl ?? selectedResult.bookUrl,
            sourceUrl: selectedResult.sourceUrl,
            sourceName: selectedResult.sourceName,
            sourceType: selectedResult.sourceType,
            lastChapterTitle: chapters.last?.title ?? selectedResult.lastChapter,
            chapters: chapters,
            currentChapterIndex: chapterIndex,
            currentCharOffset: 0
        )
    }

    private func openReader(startingAt index: Int?) {
        var book = makeBookshelfBook(startingAt: index ?? 0)
        if let index {
            book.currentChapterIndex = index
            book.currentCharOffset = 0
        }
        store.addToBookshelf(book)
        readerBookId = book.id
    }
}

struct ChapterListPickerView: View {
    let chapters: [ChapterInfo]
    let currentIndex: Int
    var bookmarks: [BookBookmark] = []
    let onSelect: (Int) -> Void
    var onSelectBookmark: ((BookBookmark) -> Void)? = nil
    var onDeleteBookmark: ((BookBookmark) -> Void)? = nil

    @State private var selectedTab = 0
    @State private var searchText = ""
    @State private var reversed = false
    @Environment(\.dismiss) private var dismiss

    private var displayedChapters: [ChapterInfo] {
        let base = reversed ? Array(chapters.reversed()) : chapters
        guard !searchText.isEmpty else { return base }
        return base.filter { $0.title.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if onSelectBookmark != nil {
                Picker("", selection: $selectedTab) {
                    Text("目录 (\(chapters.count))").tag(0)
                    Text("书签 (\(bookmarks.count))").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }

            if selectedTab == 0 {
                List(displayedChapters) { ch in
                    Button {
                        onSelect(ch.index)
                    } label: {
                        HStack {
                            Text(ch.title)
                                .font(.appSubheadline)
                                .foregroundStyle(ch.index == currentIndex ? Color.accentColor : .primary)
                                .fontWeight(ch.index == currentIndex ? .semibold : .regular)
                            Spacer()
                            if ch.index == currentIndex {
                                Image(systemName: "bookmark.fill")
                                    .foregroundStyle(Color.accentColor)
                                    .font(.appCaption)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索章节")
            } else {
                if bookmarks.isEmpty {
                    ContentUnavailableView(
                        "暂无书签",
                        systemImage: "bookmark",
                        description: Text("阅读正文时点击右上角书签图标即可添加当前页书签。")
                    )
                } else {
                    List {
                        ForEach(bookmarks) { bm in
                            Button {
                                onSelectBookmark?(bm)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(bm.chapterTitle)
                                            .font(.appSubheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(bm.createdAt, style: .date)
                                            .font(.appCaption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    if !bm.excerpt.isEmpty {
                                        Text(bm.excerpt)
                                            .font(.appCaption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    onDeleteBookmark?(bm)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
        }
        .navigationTitle(selectedTab == 0 ? "目录 (\(chapters.count))" : "书签 (\(bookmarks.count))")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("关闭") { dismiss() }
            }
            if selectedTab == 0 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        reversed.toggle()
                    } label: {
                        Image(systemName: reversed ? "arrow.up" : "arrow.down")
                    }
                }
            }
        }
    }
}

/// Wrapping flow layout for book/comic tag chips so tags never crowd or clip on narrow screens.
struct FlowTagLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
            usedWidth = max(usedWidth, currentX - horizontalSpacing)
        }
        let finalWidth = proposal.width ?? usedWidth
        return CGSize(width: finalWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
        }
    }
}
