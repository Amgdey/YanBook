import SwiftUI
import UniformTypeIdentifiers
import BookSourceEngine

struct BookshelfView: View {
    @Environment(AppStore.self) private var store
    @State private var isGridView = true
    @State private var activeBook: BookshelfBook?
    @State private var detailBook: BookshelfBook?
    @State private var switchSourceBook: BookshelfBook?
    @State private var isRefreshing = false
    @State private var isScrapingCover = false
    @State private var busyOverlayText = ""
    @State private var showTXTImporter = false
    @State private var showWebDAVBrowser = false
    @State private var noticeTitle = "提示"
    @State private var importNotice: String?

    private static let supportedBookTypes: [UTType] = {
        var types: [UTType] = [.plainText]
        if let epub = UTType(filenameExtension: "epub") {
            types.append(epub)
        }
        return types
    }()

    private let gridColumns = [
        GridItem(.adaptive(minimum: 100, maximum: 130), spacing: 16)
    ]

    var body: some View {
        NavigationStack {
            Group {
                if store.books.isEmpty {
                    emptyState
                } else if isGridView {
                    gridContent
                } else {
                    listContent
                }
            }
            .navigationTitle("书架")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showTXTImporter = true
                        } label: {
                            Label("导入本地书籍（TXT / EPUB）", systemImage: "doc.badge.plus")
                        }
                        Button {
                            if store.syncConfig.webDAV.isConfigured {
                                showWebDAVBrowser = true
                            } else {
                                noticeTitle = "坚果云同步"
                                importNotice = "请先前往「设置 → 云同步」填写坚果云账号与应用密码。"
                            }
                        } label: {
                            Label("从坚果云拉取书籍", systemImage: "icloud.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("导入或拉取书籍")

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isGridView.toggle()
                        }
                    } label: {
                        Image(systemName: isGridView ? "list.bullet" : "square.grid.3x3")
                    }
                }
            }
            .fileImporter(
                isPresented: $showTXTImporter,
                allowedContentTypes: Self.supportedBookTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    Task {
                        let granted = url.startAccessingSecurityScopedResource()
                        defer { if granted { url.stopAccessingSecurityScopedResource() } }
                        do {
                            let book = try await store.importLocalBook(from: url)
                            noticeTitle = "本地书籍导入"
                            importNotice = "已导入《\(book.name)》（共 \(book.chapters.count) 章）"
                        } catch {
                            noticeTitle = "本地书籍导入"
                            importNotice = "导入失败：\(error.localizedDescription)"
                        }
                    }
                case .failure(let error):
                    noticeTitle = "本地书籍导入"
                    importNotice = "导入失败：\(error.localizedDescription)"
                }
            }
            .sheet(isPresented: $showWebDAVBrowser) {
                NavigationStack {
                    WebDAVBrowserView(folderPath: store.syncConfig.webDAV.normalizedRemoteFolder)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("完成") { showWebDAVBrowser = false }
                            }
                        }
                }
                .environment(store)
            }
            .alert(noticeTitle, isPresented: Binding(
                get: { importNotice != nil },
                set: { if !$0 { importNotice = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(importNotice ?? "")
            }
            .overlay {
                if isScrapingCover {
                    ZStack {
                        Color.black.opacity(0.25).ignoresSafeArea()
                        ProgressView(busyOverlayText)
                            .padding(20)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            .refreshable {
                await store.refreshBookshelf()
            }
            .fullScreenCover(item: $activeBook) { book in
                ReaderView(bookId: book.id)
                    .environment(store)
            }
            .sheet(item: $detailBook) { book in
                NavigationStack {
                    BookshelfBookInfoSheet(book: book) {
                        detailBook = nil
                        activeBook = book
                    }
                    .environment(store)
                }
            }
            .sheet(item: $switchSourceBook) { book in
                NavigationStack {
                    SwitchBookSourceSheet(book: book)
                        .environment(store)
                }
            }
        }
    }

    @ViewBuilder
    private func typeBadge(isComic: Bool) -> some View {
        Text(isComic ? "漫画" : "小说")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(isComic ? Color.indigo.opacity(0.90) : Color.teal.opacity(0.88))
            )
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "书架空空如也",
            systemImage: "books.vertical",
            description: Text("前往「设置 → 书源管理」导入 Legado 或香色闺阁书源，再通过「搜索」添加你喜欢的书籍。")
        )
    }

    private var gridContent: some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, spacing: 20) {
                ForEach(store.books) { book in
                    let isComic = store.isComicBook(book)
                    Button {
                        activeBook = book
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack {
                                BookCoverView(
                                    title: book.name,
                                    author: book.author,
                                    coverUrl: book.coverUrl,
                                    referer: book.sourceUrl,
                                    headers: store.source(for: book.sourceUrl)?.parsedHeaders
                                )
                            }
                            .overlay(alignment: .topTrailing) {
                                if book.unreadCount > 0 {
                                    Text("\(book.unreadCount)")
                                        .font(.appCaption2.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.accentColor))
                                        .padding(5)
                                }
                            }
                            .overlay(alignment: .bottomLeading) {
                                typeBadge(isComic: isComic)
                                    .padding(5)
                            }
                            Text(book.name)
                                .font(.appSubheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(book.currentChapterTitle)
                                .font(.appCaption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { bookContextMenu(for: book) }
                }
            }
            .padding(16)
        }
    }

    private var listContent: some View {
        List {
            ForEach(store.books) { book in
                let isComic = store.isComicBook(book)
                Button {
                    activeBook = book
                } label: {
                    HStack(spacing: 14) {
                        BookCoverView(
                            title: book.name,
                            author: book.author,
                            coverUrl: book.coverUrl,
                            referer: book.sourceUrl,
                            headers: store.source(for: book.sourceUrl)?.parsedHeaders
                        )
                        .frame(width: 58, height: 80)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                typeBadge(isComic: isComic)
                                Text(book.name)
                                    .font(.appHeadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                if book.unreadCount > 0 {
                                    Text("未读 \(book.unreadCount) 章")
                                        .font(.appCaption2)
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            Text("\(book.author) · \(book.sourceName)")
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("读至：\(book.currentChapterTitle)")
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let last = book.lastChapterTitle {
                                Text("最新：\(last)")
                                    .font(.appCaption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .contextMenu { bookContextMenu(for: book) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        store.removeFromBookshelf(book)
                    } label: {
                        Label("移除", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private func bookContextMenu(for book: BookshelfBook) -> some View {
        Button {
            activeBook = book
        } label: {
            Label("继续阅读", systemImage: "book.fill")
        }
        Button {
            Task {
                busyOverlayText = "正在刮削《\(book.name)》封面..."
                isScrapingCover = true
                let ok = await store.manuallyScrapeCover(for: book.id)
                isScrapingCover = false
                noticeTitle = "封面刮削"
                importNotice = ok
                    ? "已成功更新《\(book.name)》封面。"
                    : "未在豆瓣找到《\(book.name)》的匹配封面，请稍后再试。"
            }
        } label: {
            Label("手动刮削封面", systemImage: "photo.badge.arrow.down")
        }
        if !book.isDemoBook {
            Button {
                Task {
                    busyOverlayText = "正在上传《\(book.name)》到坚果云..."
                    isScrapingCover = true
                    do {
                        let msg = try await store.pushBookToWebDAV(bookId: book.id)
                        noticeTitle = "坚果云同步"
                        importNotice = msg
                    } catch {
                        noticeTitle = "坚果云同步"
                        importNotice = error.localizedDescription
                    }
                    isScrapingCover = false
                }
            } label: {
                Label("上传到坚果云", systemImage: "icloud.and.arrow.up")
            }
        }
        if !book.isDemoBook && !book.isLocalBook {
            Button {
                switchSourceBook = book
            } label: {
                Label("切换书源", systemImage: "arrow.triangle.2.circlepath")
            }
        }
        Button {
            detailBook = book
        } label: {
            Label("书籍信息", systemImage: "info.circle")
        }
        Button(role: .destructive) {
            store.removeFromBookshelf(book)
        } label: {
            Label("移出书架", systemImage: "trash")
        }
    }
}

private struct BookshelfBookInfoSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let book: BookshelfBook
    let onRead: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 16) {
                    BookCoverView(title: book.name, author: book.author, coverUrl: book.coverUrl)
                        .frame(width: 92)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.name)
                            .font(.appTitle3.bold())
                        Text("作者：\(book.author)")
                            .font(.appSubheadline)
                            .foregroundStyle(.secondary)
                        Text("当前书源：\(book.sourceName)")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                        Text("共 \(book.chapters.count) 章 · 已读第 \(book.currentChapterIndex + 1) 章")
                            .font(.appCaption)
                            .foregroundStyle(Color.accentColor)
                    }
                }

                if let intro = book.intro, !intro.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("简介")
                            .font(.appHeadline)
                        Text(intro)
                            .font(.appSubheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Button(action: onRead) {
                    Text("继续阅读")
                        .font(.appHeadline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding()
        }
        .navigationTitle("书籍详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }
}

/// Searches enabled sources for the same book and allows one-tap source switching with cancel controls.
private struct SwitchBookSourceSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let book: BookshelfBook

    @State private var candidates: [SearchBookResult] = []
    @State private var isSearching = true
    @State private var completedCount = 0
    @State private var totalCount = 0
    @State private var switchingSourceName: String?
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var switchTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            if isSearching {
                HStack(spacing: 8) {
                    ProgressView()
                        .scaleEffect(0.8)
                    Text("正在搜索可用书源 \(completedCount)/\(totalCount)...")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("停止") {
                        searchTask?.cancel()
                        isSearching = false
                    }
                    .font(.appCaption)
                    .foregroundStyle(.red)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.bar)
                Divider()
            }

            if let errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(12)
                .background(Color.orange.opacity(0.1))
            }

            if candidates.isEmpty && !isSearching {
                ContentUnavailableView(
                    "未找到其他可用书源",
                    systemImage: "arrow.triangle.2.circlepath",
                    description: Text("未能从已启用书源中匹配到《\(book.name)》，可稍后重试或导入更多书源。")
                )
            } else {
                List(candidates) { item in
                    let isCurrent = item.sourceUrl == book.sourceUrl
                    let differentAuthor = !item.author.isEmpty && item.author != "未知作者" &&
                        !book.author.isEmpty && book.author != "未知作者" &&
                        item.author.lowercased() != book.author.lowercased()
                    Button {
                        performSwitch(to: item)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(item.sourceName)
                                    .font(.appSubheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                if isCurrent {
                                    Text("当前")
                                        .font(.appCaption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.accentColor.opacity(0.16)))
                                        .foregroundStyle(Color.accentColor)
                                }
                                if differentAuthor {
                                    Text("不同作者：\(item.author)")
                                        .font(.appCaption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.orange.opacity(0.16)))
                                        .foregroundStyle(.orange)
                                }
                                Spacer()
                            }
                            if let last = item.lastChapter, !last.isEmpty {
                                Text("最新：\(last)")
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else {
                                Text("作者：\(item.author)")
                                    .font(.appCaption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .disabled(switchingSourceName != nil)
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("切换书源 · \(book.name)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("关闭") {
                    searchTask?.cancel()
                    switchTask?.cancel()
                    dismiss()
                }
            }
            if !isSearching {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("重新搜索") {
                        startSourceSearch()
                    }
                }
            }
        }
        .overlay {
            if let sourceName = switchingSourceName {
                ZStack {
                    Color.black.opacity(0.3).ignoresSafeArea()
                    VStack(spacing: 14) {
                        ProgressView()
                        Text("正在切换至「\(sourceName)」并拉取目录...")
                            .font(.appSubheadline)
                            .multilineTextAlignment(.center)
                        Button("取消切换", role: .destructive) {
                            switchTask?.cancel()
                            switchingSourceName = nil
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(22)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 36)
                }
            }
        }
        .onAppear {
            startSourceSearch()
        }
        .onDisappear {
            searchTask?.cancel()
            switchTask?.cancel()
        }
    }

    private func startSourceSearch() {
        searchTask?.cancel()
        candidates = []
        errorMessage = nil

        let targetTitle = SearchView.normalizeTitle(book.name)
        let activeSources = store.enabledSources
            .filter {
                $0.bookSourceUrl != DemoContentProvider.demoSourceUrl
                    && ($0.searchUrl?.isEmpty == false)
            }
            .sorted { $0.respondTime < $1.respondTime }

        totalCount = activeSources.count
        completedCount = 0

        guard !activeSources.isEmpty else {
            isSearching = false
            return
        }

        isSearching = true
        searchTask = Task {
            let maxConcurrent = 10
            await withTaskGroup(of: (BookSource, [SearchBookResult]).self) { group in
                var iterator = activeSources.makeIterator()

                func enqueueNext() {
                    if let src = iterator.next() {
                        group.addTask {
                            let items = (try? await BookSourceService.shared.search(
                                keyword: book.name,
                                source: src,
                                timeout: 6.5
                            )) ?? []
                            return (src, items)
                        }
                    }
                }

                for _ in 0..<min(maxConcurrent, activeSources.count) {
                    enqueueNext()
                }

                for await (_, items) in group {
                    if Task.isCancelled { break }
                    completedCount += 1
                    let matched = items.filter { SearchView.normalizeTitle($0.name) == targetTitle }
                    if let first = matched.first, !candidates.contains(where: { $0.sourceUrl == first.sourceUrl }) {
                        candidates.append(first)
                    }
                    enqueueNext()
                }
            }
            isSearching = false
        }
    }

    private func performSwitch(to target: SearchBookResult) {
        switchTask?.cancel()
        errorMessage = nil
        switchingSourceName = target.sourceName
        switchTask = Task {
            do {
                try await store.switchSource(for: book.id, to: target)
                guard !Task.isCancelled else { return }
                switchingSourceName = nil
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                switchingSourceName = nil
                errorMessage = "换源失败：\(error.localizedDescription)"
            }
        }
    }
}
