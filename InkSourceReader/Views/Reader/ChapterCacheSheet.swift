import SwiftUI
import BookSourceEngine

/// Batch chapter caching & cache deletion sheet presented from the Reader HUD.
struct ChapterCacheSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let bookId: String
    let currentChapterIndex: Int

    @State private var cachedCount = 0
    @State private var cachedBytes: Int64 = 0
    @State private var isCaching = false
    @State private var cacheTask: Task<Void, Never>?
    @State private var totalToProcess = 0
    @State private var completedCount = 0
    @State private var newlyCachedCount = 0
    @State private var skippedCount = 0
    @State private var failedCount = 0
    @State private var statusBanner: String?
    @State private var showDeleteConfirm = false

    private var book: BookshelfBook? {
        store.books.first { $0.id == bookId }
    }

    private var isLocalOrDemo: Bool {
        guard let book else { return true }
        return book.isDemoBook || book.isLocalBook
    }

    private var totalChapters: Int {
        book?.chapters.count ?? 0
    }

    private var remainingFromCurrent: Int {
        max(0, totalChapters - currentChapterIndex)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("当前缓存状态") {
                    HStack {
                        Label("已缓存章节", systemImage: "internaldrive")
                        Spacer()
                        Text("\(cachedCount) / \(totalChapters) 章")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    HStack {
                        Label("占用空间", systemImage: "doc.text")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: cachedBytes, countStyle: .file))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                if isLocalOrDemo {
                    Section {
                        Text("本地导入或内置示例书籍内容已在本地，无需离线缓存。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        cacheOptionButton(
                            title: "缓存后 50 章",
                            subtitle: rangeDescription(from: currentChapterIndex, count: 50),
                            icon: "arrow.down.circle"
                        ) {
                            startCaching(indices: targetIndices(from: currentChapterIndex, count: 50))
                        }

                        cacheOptionButton(
                            title: "缓存后 100 章",
                            subtitle: rangeDescription(from: currentChapterIndex, count: 100),
                            icon: "arrow.down.circle.fill"
                        ) {
                            startCaching(indices: targetIndices(from: currentChapterIndex, count: 100))
                        }

                        cacheOptionButton(
                            title: "缓存全部章节",
                            subtitle: "共 \(totalChapters) 章（自动跳过已缓存）",
                            icon: "tray.and.arrow.down.fill"
                        ) {
                            startCaching(indices: Array(0..<totalChapters))
                        }
                    } header: {
                        Text("选择缓存范围")
                    } footer: {
                        Text("已缓存的章节会自动跳过，4 路并发下载以兼顾速度与省电。")
                    }
                    .disabled(isCaching || totalChapters == 0)

                    if isCaching {
                        Section("缓存进度") {
                            VStack(alignment: .leading, spacing: 8) {
                                ProgressView(value: Double(completedCount), total: Double(max(1, totalToProcess)))
                                HStack {
                                    Text("已完成 \(completedCount) / \(totalToProcess) 章")
                                        .font(.caption.monospacedDigit())
                                    Spacer()
                                    Text("新增 \(newlyCachedCount) · 跳过 \(skippedCount) · 失败 \(failedCount)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)

                            Button("取消缓存", role: .destructive) {
                                cacheTask?.cancel()
                                isCaching = false
                                statusBanner = "已取消缓存（本次新增 \(newlyCachedCount) 章）"
                                refreshStats()
                            }
                        }
                    }

                    if let statusBanner, !isCaching {
                        Section {
                            Label(statusBanner, systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除本书全部缓存", systemImage: "trash")
                        }
                        .disabled(isCaching || cachedCount == 0)
                    } footer: {
                        Text("仅删除本书已下载的离线章节正文，不会移除书架记录、书签与阅读进度。")
                    }
                }
            }
            .navigationTitle("离线缓存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        cacheTask?.cancel()
                        dismiss()
                    }
                }
            }
            .onAppear {
                refreshStats()
            }
            .onDisappear {
                cacheTask?.cancel()
            }
            .confirmationDialog(
                "确认删除《\(book?.name ?? "本书")》的 \(cachedCount) 章离线缓存？",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("删除缓存", role: .destructive) {
                    store.clearChapterCache(for: bookId)
                    statusBanner = "已删除本书离线缓存"
                    refreshStats()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func cacheOptionButton(
        title: String,
        subtitle: String,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.vertical, 2)
        }
    }

    private func targetIndices(from start: Int, count: Int) -> [Int] {
        guard totalChapters > 0 else { return [] }
        let safeStart = min(max(0, start), totalChapters - 1)
        let end = min(totalChapters, safeStart + count)
        return Array(safeStart..<end)
    }

    private func rangeDescription(from start: Int, count: Int) -> String {
        guard totalChapters > 0 else { return "暂无章节" }
        let safeStart = min(max(0, start), totalChapters - 1)
        let actualCount = min(count, totalChapters - safeStart)
        return "第 \(safeStart + 1) 章起，共 \(actualCount) 章"
    }

    private func refreshStats() {
        let stats = store.cachedChapterStats(for: bookId)
        cachedCount = stats.count
        cachedBytes = stats.bytes
    }

    private func startCaching(indices: [Int]) {
        guard let book, !indices.isEmpty else { return }
        cacheTask?.cancel()
        isCaching = true
        statusBanner = nil
        totalToProcess = indices.count
        completedCount = 0
        newlyCachedCount = 0
        skippedCount = 0
        failedCount = 0

        let storeRef = store
        cacheTask = Task {
            let maxConcurrent = 4
            var iterator = indices.makeIterator()

            await withTaskGroup(of: CacheOutcome.self) { group in
                @MainActor
                func enqueueNext() {
                    if let idx = iterator.next() {
                        let alreadyCached = storeRef.isChapterCached(bookId: book.id, chapterIndex: idx)
                        if alreadyCached {
                            group.addTask { .skipped }
                        } else {
                            group.addTask {
                                do {
                                    _ = try await storeRef.loadChapterContent(book: book, chapterIndex: idx, forceRefresh: false)
                                    return .downloaded
                                } catch {
                                    return .failed
                                }
                            }
                        }
                    }
                }

                for _ in 0..<min(maxConcurrent, indices.count) {
                    enqueueNext()
                }

                for await outcome in group {
                    if Task.isCancelled { break }
                    completedCount += 1
                    switch outcome {
                    case .downloaded: newlyCachedCount += 1
                    case .skipped: skippedCount += 1
                    case .failed: failedCount += 1
                    }
                    if completedCount % 5 == 0 || completedCount == totalToProcess {
                        refreshStats()
                    }
                    enqueueNext()
                }
            }

            isCaching = false
            refreshStats()
            if !Task.isCancelled {
                statusBanner = "缓存完成：新增 \(newlyCachedCount) 章，跳过 \(skippedCount) 章\(failedCount > 0 ? "，失败 \(failedCount) 章" : "")"
            }
        }
    }

    private enum CacheOutcome {
        case downloaded
        case skipped
        case failed
    }
}
