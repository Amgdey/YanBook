import SwiftUI
import BookSourceEngine

enum SourceCheckMode: String, CaseIterable, Identifiable {
    case connectivity = "连通性检测"
    case fullFunctional = "功能性检测"
    var id: String { rawValue }
}

private enum SourceCheckResultFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case passed = "正常"
    case failed = "失效"
    var id: String { rawValue }
}

private struct SourceCheckOutcome: Identifiable, Sendable {
    let id: String // bookSourceUrl
    let name: String
    let url: String
    let passed: Bool
    let elapsedMs: Int64
    let summary: String
}

/// Unified batch book-source health checker supporting both fast connectivity checks
/// and full end-to-end functional checks (Search -> Detail -> TOC -> Chapter 1 Content).
struct BookSourceHealthCheckSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    /// Optional explicit subset of source URLs (e.g. from batch selection or current filter).
    let targetSourceUrls: [String]?

    @State private var mode: SourceCheckMode = .connectivity
    @State private var testKeyword = "凡人"
    @State private var onlyEnabled = true
    @State private var isChecking = false
    @State private var checkTask: Task<Void, Never>?
    @State private var totalToCheck = 0
    @State private var completedCount = 0
    @State private var outcomes: [SourceCheckOutcome] = []
    @State private var resultFilter: SourceCheckResultFilter = .all
    @State private var showDeleteFailedConfirm = false
    @State private var actionBanner: String?

    private var candidateSources: [BookSource] {
        let base: [BookSource]
        if let targetSourceUrls, !targetSourceUrls.isEmpty {
            let set = Set(targetSourceUrls)
            base = store.sources.filter { set.contains($0.bookSourceUrl) }
        } else {
            base = store.sources
        }
        return base.filter { src in
            guard src.bookSourceUrl != DemoContentProvider.demoSourceUrl else { return false }
            if onlyEnabled && !src.enabled { return false }
            return true
        }
    }

    private var passedCount: Int {
        outcomes.filter(\.passed).count
    }

    private var failedOutcomes: [SourceCheckOutcome] {
        outcomes.filter { !$0.passed }
    }

    private var filteredOutcomes: [SourceCheckOutcome] {
        switch resultFilter {
        case .all: return outcomes
        case .passed: return outcomes.filter(\.passed)
        case .failed: return failedOutcomes
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("检测模式", selection: $mode) {
                        ForEach(SourceCheckMode.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(isChecking)

                    if mode == .fullFunctional {
                        HStack {
                            Text("测试关键词")
                            Spacer()
                            TextField("如：凡人、斗破", text: $testKeyword)
                                .multilineTextAlignment(.trailing)
                                .autocorrectionDisabled()
                                .disabled(isChecking)
                        }
                    }

                    if targetSourceUrls == nil {
                        Toggle("仅检测已启用书源", isOn: $onlyEnabled)
                            .disabled(isChecking)
                    }

                    HStack {
                        Text("待检测书源")
                        Spacer()
                        Text("\(candidateSources.count) 个")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } footer: {
                    Text(
                        mode == .connectivity
                            ? "快速检测书源站点是否可连通（HTTP 2xx/3xx），适合大批量初筛。"
                            : "完整测试 搜索 → 详情 → 目录 → 首章正文 全流程，耗时较长但结果更准确。"
                    )
                }

                Section {
                    if isChecking {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: Double(completedCount), total: Double(max(1, totalToCheck)))
                            HStack {
                                Text("已检测 \(completedCount) / \(totalToCheck)")
                                    .font(.caption.monospacedDigit())
                                Spacer()
                                Text("正常 \(passedCount) · 失效 \(failedOutcomes.count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)

                        Button("停止检测", role: .destructive) {
                            checkTask?.cancel()
                            isChecking = false
                        }
                    } else {
                        Button {
                            startHealthCheck()
                        } label: {
                            Label(outcomes.isEmpty ? "开始检测" : "重新检测", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(candidateSources.isEmpty)
                    }
                }

                if !failedOutcomes.isEmpty && !isChecking {
                    Section("失效书源快捷处理（\(failedOutcomes.count) 个）") {
                        Button {
                            let urls = Set(failedOutcomes.map(\.url))
                            store.setSourcesEnabled(urls, enabled: false)
                            actionBanner = "已批量禁用 \(urls.count) 个失效书源"
                        } label: {
                            Label("一键禁用全部失效书源", systemImage: "minus.circle")
                        }

                        Button(role: .destructive) {
                            showDeleteFailedConfirm = true
                        } label: {
                            Label("一键删除全部失效书源", systemImage: "trash")
                        }
                    }
                }

                if let actionBanner {
                    Section {
                        Label(actionBanner, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }

                if !outcomes.isEmpty {
                    Section {
                        Picker("结果筛选", selection: $resultFilter) {
                            Text("全部 (\(outcomes.count))").tag(SourceCheckResultFilter.all)
                            Text("正常 (\(passedCount))").tag(SourceCheckResultFilter.passed)
                            Text("失效 (\(failedOutcomes.count))").tag(SourceCheckResultFilter.failed)
                        }
                        .pickerStyle(.segmented)

                        ForEach(filteredOutcomes) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(item.passed ? Color.green : Color.red)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(item.name)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Spacer()
                                        Text("\(item.elapsedMs) ms")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(item.summary)
                                        .font(.caption)
                                        .foregroundStyle(item.passed ? Color.secondary : Color.red)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        Text("检测结果")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("统一书源检测")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        checkTask?.cancel()
                        dismiss()
                    }
                }
            }
            .onDisappear {
                checkTask?.cancel()
            }
            .confirmationDialog(
                "确认永久删除 \(failedOutcomes.count) 个失效书源？",
                isPresented: $showDeleteFailedConfirm,
                titleVisibility: .visible
            ) {
                Button("删除 \(failedOutcomes.count) 个失效书源", role: .destructive) {
                    let urls = Set(failedOutcomes.map(\.url))
                    store.deleteSources(urls: urls)
                    outcomes.removeAll { urls.contains($0.url) }
                    actionBanner = "已删除 \(urls.count) 个失效书源"
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func startHealthCheck() {
        let targets = candidateSources
        guard !targets.isEmpty else { return }

        checkTask?.cancel()
        isChecking = true
        actionBanner = nil
        outcomes = []
        totalToCheck = targets.count
        completedCount = 0

        let checkMode = mode
        let keyword = testKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "凡人" : testKeyword.trimmingCharacters(in: .whitespacesAndNewlines)

        checkTask = Task {
            let maxConcurrent = 6
            var iterator = targets.makeIterator()

            await withTaskGroup(of: SourceCheckOutcome.self) { group in
                func enqueueNext() {
                    if let src = iterator.next() {
                        group.addTask {
                            await Self.evaluateSource(src, mode: checkMode, keyword: keyword)
                        }
                    }
                }

                for _ in 0..<min(maxConcurrent, targets.count) {
                    enqueueNext()
                }

                for await outcome in group {
                    if Task.isCancelled { break }
                    completedCount += 1
                    outcomes.append(outcome)
                    store.updateSourceRespondTime(
                        sourceUrl: outcome.url,
                        elapsedMs: outcome.passed ? outcome.elapsedMs : 60_000
                    )
                    enqueueNext()
                }
            }

            isChecking = false
        }
    }

    nonisolated private static func evaluateSource(
        _ source: BookSource,
        mode: SourceCheckMode,
        keyword: String
    ) async -> SourceCheckOutcome {
        let start = Date()
        do {
            switch mode {
            case .connectivity:
                let resp = try await SourceHTTPClient.shared.fetch(
                    urlRule: source.bookSourceUrl,
                    baseUrl: source.bookSourceUrl,
                    headers: source.parsedHeaders,
                    timeout: 5.0
                )
                let ms = Int64(Date().timeIntervalSince(start) * 1000)
                if resp.statusCode < 400 && !resp.body.isEmpty {
                    return SourceCheckOutcome(
                        id: source.bookSourceUrl,
                        name: source.bookSourceName,
                        url: source.bookSourceUrl,
                        passed: true,
                        elapsedMs: ms,
                        summary: "站点连通正常（HTTP \(resp.statusCode)）"
                    )
                } else {
                    return SourceCheckOutcome(
                        id: source.bookSourceUrl,
                        name: source.bookSourceName,
                        url: source.bookSourceUrl,
                        passed: false,
                        elapsedMs: ms,
                        summary: "站点异常（HTTP \(resp.statusCode)）"
                    )
                }

            case .fullFunctional:
                let results = try await BookSourceService.shared.search(
                    keyword: keyword,
                    source: source,
                    timeout: 6.0
                )
                guard let first = results.first else {
                    let ms = Int64(Date().timeIntervalSince(start) * 1000)
                    return SourceCheckOutcome(
                        id: source.bookSourceUrl,
                        name: source.bookSourceName,
                        url: source.bookSourceUrl,
                        passed: false,
                        elapsedMs: ms,
                        summary: "搜索返回 0 条结果"
                    )
                }
                let detail = try await BookSourceService.shared.fetchBookDetail(
                    bookUrl: first.bookUrl,
                    source: source,
                    fallbackName: first.name,
                    fallbackAuthor: first.author
                )
                let chapters = try await BookSourceService.shared.fetchChapterList(
                    tocUrl: detail.tocUrl,
                    source: source
                )
                guard let firstChapter = chapters.first else {
                    let ms = Int64(Date().timeIntervalSince(start) * 1000)
                    return SourceCheckOutcome(
                        id: source.bookSourceUrl,
                        name: source.bookSourceName,
                        url: source.bookSourceUrl,
                        passed: false,
                        elapsedMs: ms,
                        summary: "搜索命中 \(results.count) 本，但目录解析为 0 章"
                    )
                }
                let content = try await BookSourceService.shared.fetchChapterContent(
                    chapterUrl: firstChapter.url,
                    title: firstChapter.title,
                    source: source
                )
                let ms = Int64(Date().timeIntervalSince(start) * 1000)
                if content.isImageChapter {
                    return SourceCheckOutcome(
                        id: source.bookSourceUrl,
                        name: source.bookSourceName,
                        url: source.bookSourceUrl,
                        passed: true,
                        elapsedMs: ms,
                        summary: "功能正常 · 搜 \(results.count) 本 / \(chapters.count) 话 / 首话 \(content.imageUrls.count) 图"
                    )
                } else if content.body.count >= 20 {
                    return SourceCheckOutcome(
                        id: source.bookSourceUrl,
                        name: source.bookSourceName,
                        url: source.bookSourceUrl,
                        passed: true,
                        elapsedMs: ms,
                        summary: "功能正常 · 搜 \(results.count) 本 / \(chapters.count) 章 / 首章 \(content.body.count) 字"
                    )
                } else {
                    return SourceCheckOutcome(
                        id: source.bookSourceUrl,
                        name: source.bookSourceName,
                        url: source.bookSourceUrl,
                        passed: false,
                        elapsedMs: ms,
                        summary: "目录正常（\(chapters.count) 章），但首章正文为空"
                    )
                }
            }
        } catch {
            let ms = Int64(Date().timeIntervalSince(start) * 1000)
            return SourceCheckOutcome(
                id: source.bookSourceUrl,
                name: source.bookSourceName,
                url: source.bookSourceUrl,
                passed: false,
                elapsedMs: ms,
                summary: error.localizedDescription
            )
        }
    }
}
