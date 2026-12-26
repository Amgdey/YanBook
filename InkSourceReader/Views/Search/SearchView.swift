import SwiftUI
import BookSourceEngine

enum SearchSourceTypeFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case novel = "文本小说"
    case comic = "图片漫画"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .novel: return "doc.text"
        case .comic: return "photo.on.rectangle"
        }
    }

    func matches(bookSourceType: Int) -> Bool {
        switch self {
        case .all: return true
        case .novel: return bookSourceType == 0
        case .comic: return bookSourceType == 2
        }
    }
}

enum SearchMatchMode: String, CaseIterable, Identifiable {
    case exact = "精准匹配"
    case keyword = "关键字匹配"
    case all = "全部结果"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .exact: return "target"
        case .keyword: return "text.magnifyingglass"
        case .all: return "tray.full"
        }
    }
}

struct AggregatedBook: Identifiable, Hashable {
    var id: String
    var name: String
    var distinctAuthors: [String]
    var results: [SearchBookResult]
    var relevanceScore: Int

    var primary: SearchBookResult { results[0] }

    var primaryAuthorDisplay: String {
        if distinctAuthors.isEmpty {
            return "未知作者"
        }
        return distinctAuthors.joined(separator: " / ")
    }

    var hasMultipleAuthors: Bool {
        distinctAuthors.count > 1
    }
}

struct SourceSearchOutcome: Identifiable {
    let id = UUID()
    let sourceName: String
    let sourceUrl: String
    let rawCount: Int
    let matchedCount: Int
    let elapsedMs: Int64
    let errorMessage: String?
}

struct SearchView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var isSearching = false
    @State private var completedSources = 0
    @State private var totalSources = 0
    @State private var rawResults: [SearchBookResult] = []
    @State private var aggregatedAll: [AggregatedBook] = []
    @State private var displayedBooks: [AggregatedBook] = []
    @State private var filteredOutCount = 0
    @State private var outcomes: [SourceSearchOutcome] = []
    @State private var matchMode: SearchMatchMode = .keyword
    @State private var typeFilter: SearchSourceTypeFilter = .all
    @State private var showDiagnostics = false
    @State private var searchTask: Task<Void, Never>?
    @State private var aggregateThrottleTask: Task<Void, Never>?
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        NavigationStack {
            Group {
                if submittedQuery.isEmpty && !isSearching {
                    idleContent
                } else if displayedBooks.isEmpty && !isSearching {
                    emptySearchResultView
                } else {
                    List(displayedBooks) { group in
                        NavigationLink {
                            BookDetailView(
                                initialResult: group.primary,
                                alternativeResults: group.results
                            )
                        } label: {
                            SearchResultRow(group: group)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    persistentSearchBar
                    searchStatusBar
                    Divider()
                }
                .background(.bar)
            }
            .navigationTitle("全网搜索")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: typeFilter) { _, _ in
                rebuildAggregated()
            }
            .onChange(of: matchMode) { _, _ in
                rebuildAggregated()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active && isSearching {
                    stopSearch()
                }
            }
            .onDisappear {
                aggregateThrottleTask?.cancel()
            }
            .sheet(isPresented: $showDiagnostics) {
                NavigationStack {
                    SearchDiagnosticsSheet(outcomes: outcomes)
                }
            }
        }
    }

    // MARK: - Always-Visible Search Bar

    private var persistentSearchBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField("输入书名、作者或空格分隔关键字", text: $query)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .onSubmit {
                        startSearch(query)
                    }

                if !query.isEmpty {
                    Button {
                        query = ""
                        submittedQuery = ""
                        rawResults = []
                        aggregatedAll = []
                        displayedBooks = []
                        filteredOutCount = 0
                        outcomes = []
                        searchTask?.cancel()
                        isSearching = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )

            Button {
                isSearchFocused = false
                startSearch(query)
            } label: {
                Text("搜索")
                    .font(.appSubheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    // MARK: - Status & Filter Bar

    private var searchStatusBar: some View {
        let usableCount: Int = {
            switch typeFilter {
            case .all: return store.searchableAllCount
            case .novel: return store.searchableNovelCount
            case .comic: return store.searchableComicCount
            }
        }()

        return HStack(spacing: 6) {
            if isSearching {
                ProgressView()
                    .scaleEffect(0.75)
                Text("搜索 \(completedSources)/\(totalSources)")
                    .font(.appCaption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Button("停止") {
                    stopSearch()
                }
                .font(.appCaption2.weight(.semibold))
                .foregroundStyle(.red)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.red.opacity(0.12)))
                .buttonStyle(.plain)
            } else if !submittedQuery.isEmpty {
                let successCount = outcomes.filter { $0.errorMessage == nil && $0.rawCount > 0 }.count
                Button {
                    showDiagnostics = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle")
                        Text("命中 \(displayedBooks.count) 本 · \(successCount)/\(outcomes.count) 源")
                    }
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .buttonStyle(.plain)
            } else {
                Label(
                    usableCount > 0 ? "就绪 \(usableCount) 源" : "无可用\(typeFilter == .all ? "网络" : typeFilter.rawValue)书源",
                    systemImage: usableCount > 0 ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                )
                .font(.appCaption)
                .foregroundStyle(usableCount > 0 ? Color.secondary : Color.orange)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            Menu {
                ForEach(SearchSourceTypeFilter.allCases) { option in
                    Button {
                        typeFilter = option
                    } label: {
                        Label(option.rawValue, systemImage: option == typeFilter ? "checkmark" : option.icon)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: typeFilter.icon)
                    Text(typeFilter.rawValue)
                }
                .font(.appCaption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(typeFilter != .all ? Color.accentColor.opacity(0.15) : Color(.secondarySystemFill))
                )
                .foregroundStyle(typeFilter != .all ? Color.accentColor : .secondary)
            }

            Menu {
                ForEach(SearchMatchMode.allCases) { mode in
                    Button {
                        matchMode = mode
                    } label: {
                        Label(mode.rawValue, systemImage: mode == matchMode ? "checkmark" : mode.icon)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: matchMode.icon)
                    Text(matchMode.rawValue)
                }
                .font(.appCaption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(matchMode != .all ? Color.accentColor.opacity(0.15) : Color(.secondarySystemFill))
                )
                .foregroundStyle(matchMode != .all ? Color.accentColor : .secondary)
            }

            if isSearching {
                Button("停止") {
                    searchTask?.cancel()
                    isSearching = false
                }
                .font(.appCaption)
                .foregroundStyle(.red)
            }
        }
        .frame(height: 28)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    // MARK: - Empty States

    private var emptySearchResultView: some View {
        ContentUnavailableView {
            Label("未找到匹配书籍", systemImage: "magnifyingglass")
        } description: {
            if matchMode != .all && filteredOutCount > 0 {
                Text("书源共返回了 \(filteredOutCount) 本与「\(submittedQuery)」不完全匹配的结果，已按「\(matchMode.rawValue)」过滤。")
            } else if totalSources == 0 {
                Text("当前没有已启用的网络书源，请先前往「书源」标签导入并启用书源。")
            } else {
                Text("已查询 \(totalSources) 个书源，未找到「\(submittedQuery)」。可点击上方统计查看分源诊断。")
            }
        } actions: {
            if matchMode == .exact && filteredOutCount > 0 {
                Button("切换为「关键字匹配」") {
                    matchMode = .keyword
                }
                .buttonStyle(.borderedProminent)
            } else if matchMode != .all && filteredOutCount > 0 {
                Button("显示全部 \(filteredOutCount) 条原始结果") {
                    matchMode = .all
                }
                .buttonStyle(.borderedProminent)
            }
            if !outcomes.isEmpty {
                Button("查看分源诊断") {
                    showDiagnostics = true
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var idleContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !store.searchHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("搜索历史")
                                .font(.appHeadline)
                            Spacer()
                            Button("清空") {
                                store.clearSearchHistory()
                            }
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(store.searchHistory, id: \.self) { term in
                                Button {
                                    query = term
                                    startSearch(term)
                                } label: {
                                    Text(term)
                                        .font(.appCaption)
                                        .lineLimit(1)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(Color(.secondarySystemFill)))
                                        .foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 14) {
                    Text("搜索说明")
                        .font(.appHeadline)

                    VStack(alignment: .leading, spacing: 12) {
                        searchTipRow(
                            icon: "bolt.circle.fill",
                            title: "极速调度与同名聚合",
                            detail: "按书源历史响应速度优先发起 10 路并发检索；同名书籍自动整合到同一卡片，存在不同作者时单独标注。"
                        )
                        Divider()
                        searchTipRow(
                            icon: "text.magnifyingglass",
                            title: "精准匹配与关键字匹配",
                            detail: "支持「精准匹配」「关键字匹配」（可用空格组合多关键词如“凡人 忘语”，并联合匹配简介）及「全部结果」。"
                        )
                        Divider()
                        searchTipRow(
                            icon: "stethoscope",
                            title: "分源诊断",
                            detail: "搜索完成后点击上方命中统计，可查看每个书源的响应耗时、命中数量或失败原因。"
                        )
                    }
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(.secondarySystemBackground))
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 24)
            .padding(.bottom, 28)
        }
    }

    private func searchTipRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24, alignment: .center)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.appSubheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
            }
        }
    }

    // MARK: - Fast Concurrent Search (Prioritized by respondTime)

    private func stopSearch() {
        searchTask?.cancel()
        searchTask = nil
        aggregateThrottleTask?.cancel()
        aggregateThrottleTask = nil
        isSearching = false
        rebuildAggregated()
    }

    private func scheduleThrottledAggregation() {
        guard aggregateThrottleTask == nil else { return }
        aggregateThrottleTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            aggregateThrottleTask = nil
            rebuildAggregated()
        }
    }

    private func startSearch(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        searchTask?.cancel()
        aggregateThrottleTask?.cancel()
        aggregateThrottleTask = nil
        store.recordSearch(trimmed)
        submittedQuery = trimmed
        rawResults = []
        aggregatedAll = []
        displayedBooks = []
        filteredOutCount = 0
        outcomes = []

        // Sort enabled sources by fastest respondTime first, then highest weight,
        // and cap per-search pass at 120 sources to avoid 20-minute cellular/battery drain when 2,000+ sources are enabled.
        let maxSourcesPerSearch = 120
        let sortedCandidates = store.enabledSources
            .filter {
                $0.bookSourceUrl != DemoContentProvider.demoSourceUrl
                    && ($0.searchUrl?.isEmpty == false)
                    && typeFilter.matches(bookSourceType: $0.bookSourceType)
            }
            .sorted { lhs, rhs in
                let lt = store.respondTime(for: lhs.bookSourceUrl)
                let rt = store.respondTime(for: rhs.bookSourceUrl)
                if lt != rt { return lt < rt }
                return lhs.weight > rhs.weight
            }
        let activeSources = Array(sortedCandidates.prefix(maxSourcesPerSearch))

        totalSources = activeSources.count
        completedSources = 0

        guard !activeSources.isEmpty else {
            isSearching = false
            return
        }

        // For multi-word queries like "凡人 忘语", send the first token to book-source APIs
        // so sites that only accept a book title still return results, then match all keywords locally.
        let primaryQuery = trimmed.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? trimmed

        isSearching = true

        searchTask = Task {
            let maxConcurrent = 8
            await withTaskGroup(of: (BookSource, Int64, Result<[SearchBookResult], Error>).self) { group in
                var iterator = activeSources.makeIterator()

                func enqueueNext() {
                    if let nextSource = iterator.next() {
                        group.addTask {
                            let start = Date()
                            do {
                                let items = try await BookSourceService.shared.search(
                                    keyword: primaryQuery,
                                    source: nextSource,
                                    timeout: 6.0
                                )
                                let elapsed = Int64(Date().timeIntervalSince(start) * 1000)
                                return (nextSource, elapsed, .success(items))
                            } catch {
                                let elapsed = Int64(Date().timeIntervalSince(start) * 1000)
                                return (nextSource, elapsed, .failure(error))
                            }
                        }
                    }
                }

                for _ in 0..<min(maxConcurrent, activeSources.count) {
                    enqueueNext()
                }

                for await (source, elapsed, result) in group {
                    if Task.isCancelled { break }
                    completedSources += 1
                    switch result {
                    case .success(let batch):
                        store.updateSourceRespondTime(
                            sourceUrl: source.bookSourceUrl,
                            elapsedMs: batch.isEmpty ? max(elapsed, 8000) : elapsed
                        )
                        let matched = batch.filter {
                            Self.matchScore(result: $0, query: trimmed, mode: matchMode) > 0
                        }.count
                        outcomes.append(SourceSearchOutcome(
                            sourceName: source.bookSourceName,
                            sourceUrl: source.bookSourceUrl,
                            rawCount: batch.count,
                            matchedCount: matched,
                            elapsedMs: elapsed,
                            errorMessage: nil
                        ))
                        if !batch.isEmpty {
                            rawResults.append(contentsOf: batch)
                            scheduleThrottledAggregation()
                        }
                    case .failure(let error):
                        store.updateSourceRespondTime(sourceUrl: source.bookSourceUrl, elapsedMs: 60000)
                        outcomes.append(SourceSearchOutcome(
                            sourceName: source.bookSourceName,
                            sourceUrl: source.bookSourceUrl,
                            rawCount: 0,
                            matchedCount: 0,
                            elapsedMs: elapsed,
                            errorMessage: error.localizedDescription
                        ))
                    }
                    enqueueNext()
                }
            }
            aggregateThrottleTask?.cancel()
            aggregateThrottleTask = nil
            isSearching = false
            rebuildAggregated()
        }
    }

    // MARK: - Same-Title Aggregation & Keyword Matching

    private func rebuildAggregated() {
        let kw = submittedQuery.isEmpty ? query : submittedQuery
        var map: [String: [SearchBookResult]] = [:]
        var order: [String] = []

        for item in rawResults where typeFilter.matches(bookSourceType: item.sourceType) {
            let titleKey = Self.normalizeTitle(item.name)
            guard !titleKey.isEmpty else { continue }
            if map[titleKey] == nil { order.append(titleKey) }
            map[titleKey, default: []].append(item)
        }

        let groups: [AggregatedBook] = order.compactMap { key -> AggregatedBook? in
            guard let items = map[key], !items.isEmpty else { return nil }

            // Pick richest entry as primary (real author + cover + intro)
            let sortedItems = items.sorted { lhs, rhs in
                Self.richnessScore(lhs) > Self.richnessScore(rhs)
            }

            // Collect unique non-placeholder authors (normalized to avoid whitespace/case duplicates)
            var seenAuthors = Set<String>()
            var distinctAuthors: [String] = []
            for entry in sortedItems {
                let cleanedAuthor = Self.replacing(Self.authorPrefixRegex, in: entry.author)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanedAuthor.isEmpty, cleanedAuthor != "未知作者", cleanedAuthor != "未知" else { continue }
                let normA = cleanedAuthor.lowercased()
                if seenAuthors.insert(normA).inserted {
                    distinctAuthors.append(cleanedAuthor)
                }
            }

            // Best relevance score across all sources in this merged title group
            let bestScore = sortedItems
                .map { Self.matchScore(result: $0, query: kw, mode: matchMode) }
                .max() ?? 0

            let displayName = sortedItems[0].name
                .replacingOccurrences(of: "《", with: "")
                .replacingOccurrences(of: "》", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            return AggregatedBook(
                id: key,
                name: displayName.isEmpty ? sortedItems[0].name : displayName,
                distinctAuthors: distinctAuthors,
                results: sortedItems,
                relevanceScore: bestScore
            )
        }
        .sorted { lhs, rhs in
            if lhs.relevanceScore != rhs.relevanceScore {
                return lhs.relevanceScore > rhs.relevanceScore
            }
            return lhs.results.count > rhs.results.count
        }

        aggregatedAll = groups
        if matchMode == .all {
            displayedBooks = groups
            filteredOutCount = 0
        } else {
            let matched = groups.filter { $0.relevanceScore > 0 }
            displayedBooks = matched
            filteredOutCount = max(0, groups.count - matched.count)
        }
    }

    private static func richnessScore(_ item: SearchBookResult) -> Int {
        var score = 0
        if !item.author.isEmpty && item.author != "未知作者" { score += 3 }
        if let cover = item.coverUrl, !cover.isEmpty { score += 2 }
        if let intro = item.intro, !intro.isEmpty { score += 2 }
        if let last = item.lastChapter, !last.isEmpty { score += 1 }
        return score
    }

    static func matchScore(result: SearchBookResult, query: String, mode: SearchMatchMode) -> Int {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 1 }

        let normName = normalizeTitle(result.name)
        let normAuthor = normalizePlain(result.author)
        let normIntro = normalizePlain(result.intro ?? "")

        switch mode {
        case .all:
            let fullKw = normalizePlain(trimmed)
            if normName == fullKw { return 100 }
            if normName.contains(fullKw) { return 70 }
            if normAuthor.contains(fullKw) { return 50 }
            return 1

        case .exact:
            let fullKw = normalizePlain(trimmed)
            if normName == fullKw { return 100 }
            if normName.hasPrefix(fullKw) { return 88 }
            if normName.contains(fullKw) { return 75 }
            if normAuthor == fullKw { return 68 }
            if normAuthor.contains(fullKw) { return 55 }
            return 0

        case .keyword:
            let tokens = trimmed
                .components(separatedBy: CharacterSet.whitespacesAndNewlines)
                .map { normalizePlain($0) }
                .filter { !$0.isEmpty }
            guard !tokens.isEmpty else { return 1 }

            let combined = normName + " " + normAuthor + " " + normIntro

            if tokens.count == 1 {
                let kw = tokens[0]
                if normName == kw { return 100 }
                if normName.hasPrefix(kw) { return 88 }
                if normName.contains(kw) { return 75 }
                if normAuthor == kw { return 68 }
                if normAuthor.contains(kw) { return 58 }
                if kw.count >= 2 && kw.contains(normName) && !normName.isEmpty { return 48 }
                if normIntro.contains(kw) { return 40 }
                // Character-overlap match for fuzzy keyword search
                if kw.count >= 2 {
                    let titleAndAuthor = normName + normAuthor
                    let hits = kw.filter { titleAndAuthor.contains($0) }.count
                    if hits == kw.count { return 35 }
                    if Double(hits) / Double(kw.count) >= 0.66 { return 22 }
                }
                return 0
            } else {
                // Multi-keyword: all tokens must match across title/author/intro
                var score = 0
                for token in tokens {
                    if normName.contains(token) {
                        score += 40
                    } else if normAuthor.contains(token) {
                        score += 30
                    } else if normIntro.contains(token) {
                        score += 15
                    } else if combined.contains(token) {
                        score += 10
                    } else {
                        return 0
                    }
                }
                return score
            }
        }
    }

    private static let authorPrefixRegex = try? NSRegularExpression(pattern: "作者[:：]?")
    private static let whitespaceRegex = try? NSRegularExpression(pattern: "\\s+")
    private static let editionSuffixRegex = try? NSRegularExpression(
        pattern: "[\\(（\\[【](精校|全本|完本|完结|校对|无错|最新|实体|修订)[^\\)）\\]】]*[\\)）\\]】]$"
    )

    private static func replacing(_ regex: NSRegularExpression?, in text: String) -> String {
        guard let regex else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    /// Normalizes a book title so same-named books merge reliably even with brackets or edition tags.
    static func normalizeTitle(_ title: String) -> String {
        var cleaned = title.lowercased()
            .replacingOccurrences(of: "《", with: "")
            .replacingOccurrences(of: "》", with: "")
        cleaned = replacing(whitespaceRegex, in: cleaned)
        cleaned = replacing(editionSuffixRegex, in: cleaned)
        return cleaned
    }

    private static func normalizePlain(_ text: String) -> String {
        let base = text.lowercased()
            .replacingOccurrences(of: "《", with: "")
            .replacingOccurrences(of: "》", with: "")
        return replacing(whitespaceRegex, in: base)
    }
}

private struct SearchResultRow: View {
    @Environment(AppStore.self) private var store
    let group: AggregatedBook

    private var sourceHeaders: [String: String]? {
        store.source(for: group.primary.sourceUrl)?.parsedHeaders
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            BookCoverView(
                title: group.name,
                author: group.primaryAuthorDisplay,
                coverUrl: group.primary.coverUrl,
                referer: group.primary.sourceUrl,
                headers: sourceHeaders
            )
            .frame(width: 60, height: 83)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(group.name)
                        .font(.appHeadline)
                        .lineLimit(1)
                    Spacer()
                    Text("\(group.results.count) 源")
                        .font(.appCaption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        .foregroundStyle(Color.accentColor)
                }

                // Author line with distinct badge if multiple different authors share this book title
                if group.hasMultipleAuthors {
                    HStack(spacing: 5) {
                        Text("多作者")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.orange.opacity(0.18)))
                            .foregroundStyle(.orange)
                        Text(group.primaryAuthorDisplay)
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text(group.primaryAuthorDisplay)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let intro = group.primary.intro, !intro.isEmpty {
                    Text(intro)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Text("来源：\(group.primary.sourceName)\(group.results.count > 1 ? " 等 \(group.results.count) 个书源" : "")")
                    .font(.appCaption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct SearchDiagnosticsSheet: View {
    let outcomes: [SourceSearchOutcome]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(outcomes) { item in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.sourceName)
                        .font(.appSubheadline.weight(.medium))
                    Spacer()
                    Text("\(item.elapsedMs)ms")
                        .font(.appCaption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    if item.errorMessage != nil {
                        Text("失败")
                            .font(.appCaption2.bold())
                            .foregroundStyle(.red)
                    } else if item.matchedCount > 0 {
                        Text("命中 \(item.matchedCount) / 共 \(item.rawCount)")
                            .font(.appCaption2.bold())
                            .foregroundStyle(.green)
                    } else if item.rawCount > 0 {
                        Text("过滤 \(item.rawCount) 条")
                            .font(.appCaption2.bold())
                            .foregroundStyle(.orange)
                    } else {
                        Text("0 结果")
                            .font(.appCaption2)
                            .foregroundStyle(.secondary)
                    }
                }
                if let err = item.errorMessage {
                    Text(err)
                        .font(.appCaption2)
                        .foregroundStyle(.red.opacity(0.85))
                } else {
                    Text(item.sourceUrl)
                        .font(.appCaption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)
        }
        .navigationTitle("分源搜索诊断")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }
}
