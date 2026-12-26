import SwiftUI
import UIKit
import UniformTypeIdentifiers
import BookSourceEngine

/// Lightweight value model for list cells so SwiftUI never diffs full `BookSource` rule trees during scrolling.
private struct BookSourceRowModel: Identifiable, Equatable {
    let id: String // bookSourceUrl
    let name: String
    let url: String
    let firstGroup: String?
    var enabled: Bool
}

private struct ExportFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct BookSourceListView: View {
    @Environment(AppStore.self) private var store

    @State private var searchText = ""
    @State private var debouncedSearchText = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var selectedGroup: String? = nil

    // Cached lightweight rows & incremental paging window for silky-smooth 120fps scrolling with 2,500+ sources
    @State private var filteredRows: [BookSourceRowModel] = []
    @State private var filteredEnabledCount: Int = 0
    @State private var displayLimit: Int = 100
    private let pageStep: Int = 100

    @State private var showURLImport = false
    @State private var showTextImport = false
    @State private var showFileImporter = false
    @State private var urlInput = ""
    @State private var textInput = ""
    @State private var isBusy = false
    @State private var busyMessage = "正在解析书源..."
    @State private var importAlertTitle = ""
    @State private var importAlertMessage = ""
    @State private var showImportAlert = false
    @State private var exportItem: ExportFileItem?
    @State private var showHealthCheck = false
    @State private var healthCheckTargetUrls: [String]? = nil
    @State private var editingSource: BookSource?
    @State private var isCreatingNew = false
    @State private var isBatchManaging = false
    @State private var selectedSourceUrls: Set<String> = []
    @State private var showBatchDeleteConfirm = false

    private var isFiltered: Bool {
        selectedGroup != nil || !debouncedSearchText.isEmpty
    }

    private var visibleRows: ArraySlice<BookSourceRowModel> {
        filteredRows.prefix(displayLimit)
    }

    var body: some View {
        List {
            Section {
                ForEach(visibleRows) { row in
                    BookSourceRowCell(
                        row: row,
                        isBatchManaging: isBatchManaging,
                        isSelected: isBatchManaging && selectedSourceUrls.contains(row.id),
                        onTap: {
                            if isBatchManaging {
                                toggleSelection(row.id)
                            } else if let full = store.source(for: row.id) {
                                editingSource = full
                            }
                        },
                        onToggleEnabled: {
                            handleToggleRow(url: row.id)
                        }
                    )
                    .equatable()
                }
                .onDelete { offsets in
                    guard !isBatchManaging else { return }
                    let current = Array(visibleRows)
                    let urls = Set(offsets.compactMap { current.indices.contains($0) ? current[$0].id : nil })
                    store.deleteSources(urls: urls)
                }

                if displayLimit < filteredRows.count {
                    HStack {
                        Spacer()
                        ProgressView()
                            .scaleEffect(0.8)
                        Text("已加载 \(displayLimit) / \(filteredRows.count) · 继续滑动加载更多")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .listRowSeparator(.hidden)
                    .onAppear {
                        displayLimit = min(filteredRows.count, displayLimit + pageStep)
                    }
                }
            } header: {
                Text("共 \(filteredRows.count) 个书源 · 已启用 \(filteredEnabledCount) 个")
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                sourceSearchBar
                if !store.sourceGroups.isEmpty {
                    groupFilterBar
                }
                Divider()
            }
            .background(.bar)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if isBatchManaging {
                batchActionBar
            }
        }
        .navigationTitle(isBatchManaging ? "已选 \(selectedSourceUrls.count) 项" : "书源管理")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isBatchManaging)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if isBatchManaging {
                    let allVisibleUrls = Set(filteredRows.map(\.id))
                    let allSelected = !allVisibleUrls.isEmpty && allVisibleUrls.isSubset(of: selectedSourceUrls)
                    Button(allSelected ? "取消全选" : "全选") {
                        if allSelected {
                            selectedSourceUrls.subtract(allVisibleUrls)
                        } else {
                            selectedSourceUrls.formUnion(allVisibleUrls)
                        }
                    }
                }
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                if isBatchManaging {
                    Button("完成") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isBatchManaging = false
                            selectedSourceUrls.removeAll()
                        }
                    }
                    .bold()
                } else {
                    Menu {
                        Button {
                            selectedSourceUrls.removeAll()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isBatchManaging = true
                            }
                        } label: {
                            Label("批量管理", systemImage: "checklist")
                        }
                        Button {
                            healthCheckTargetUrls = isFiltered ? filteredRows.map(\.id) : nil
                            showHealthCheck = true
                        } label: {
                            Label("统一书源检测", systemImage: "stethoscope")
                        }
                        .disabled(store.sources.isEmpty)
                        Divider()
                        Button {
                            handleExport(urls: nil)
                        } label: {
                            Label("导出全部书源 (.json)", systemImage: "square.and.arrow.up")
                        }
                        .disabled(store.sources.isEmpty)

                        if isFiltered && !filteredRows.isEmpty {
                            Button {
                                handleExport(urls: Set(filteredRows.map(\.id)))
                            } label: {
                                Label("导出当前筛选 (\(filteredRows.count) 源)", systemImage: "square.and.arrow.up.on.square")
                            }
                        }
                        Divider()
                        Button("全部启用") { store.setAllSourcesEnabled(true) }
                        Button("全部禁用") { store.setAllSourcesEnabled(false) }
                        Divider()
                        Button("新建空白书源") {
                            isCreatingNew = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }

                    Menu {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("本地文件 (.json / .txt / .xbs)", systemImage: "doc.badge.plus")
                        }
                        Button {
                            showURLImport = true
                        } label: {
                            Label("网络链接导入", systemImage: "link")
                        }
                        Button {
                            if let paste = UIPasteboard.general.string, !paste.isEmpty {
                                textInput = paste
                            }
                            showTextImport = true
                        } label: {
                            Label("剪贴板 / JSON 粘贴导入", systemImage: "doc.on.clipboard")
                        }
                    } label: {
                        Label("导入书源", systemImage: "plus")
                    }
                }
            }
        }
        .onAppear {
            rebuildFilteredRows(resetWindow: false)
        }
        .onChange(of: store.sourcesRevision) { _, _ in
            rebuildFilteredRows(resetWindow: false)
        }
        .onChange(of: selectedGroup) { _, _ in
            rebuildFilteredRows(resetWindow: true)
        }
        .onChange(of: searchText) { _, newValue in
            searchDebounceTask?.cancel()
            searchDebounceTask = Task {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                debouncedSearchText = newValue
                rebuildFilteredRows(resetWindow: true)
            }
        }
        .onDisappear {
            searchDebounceTask?.cancel()
        }
        .confirmationDialog(
            "确认删除选中的 \(selectedSourceUrls.count) 个书源？",
            isPresented: $showBatchDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除 \(selectedSourceUrls.count) 个书源", role: .destructive) {
                store.deleteSources(urls: selectedSourceUrls)
                selectedSourceUrls.removeAll()
            }
            Button("取消", role: .cancel) {}
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [
                .json,
                .plainText,
                .data,
                UTType(filenameExtension: "xbs") ?? .data
            ],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .alert("网络链接导入", isPresented: $showURLImport) {
            TextField("https://.../bookSource.json 或 .xbs", text: $urlInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) {}
            Button("导入") {
                Task { await handleURLImport() }
            }
        } message: {
            Text("支持 Legado 3.0 JSON 订阅链接或香色闺阁 .xbs 链接")
        }
        .sheet(isPresented: $showTextImport) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 12) {
                    Text("粘贴 Legado 3.0 JSON 或香色闺阁 JSON 书源内容：")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $textInput)
                        .font(.system(.caption, design: .monospaced))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color(.separator), lineWidth: 1)
                        )
                }
                .padding()
                .navigationTitle("粘贴导入书源")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("取消") { showTextImport = false }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("导入") {
                            showTextImport = false
                            handleTextImport(textInput)
                        }
                        .bold()
                        .disabled(textInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .sheet(item: $editingSource) { source in
            NavigationStack {
                BookSourceEditorView(source: source)
                    .environment(store)
            }
        }
        .sheet(isPresented: $isCreatingNew) {
            NavigationStack {
                BookSourceEditorView(source: BookSource(bookSourceUrl: "https://", bookSourceName: "新建书源"))
                    .environment(store)
            }
        }
        .sheet(item: $exportItem) { item in
            ActivityShareSheet(activityItems: [item.url])
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showHealthCheck) {
            BookSourceHealthCheckSheet(targetSourceUrls: healthCheckTargetUrls)
                .environment(store)
        }
        .alert(importAlertTitle, isPresented: $showImportAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importAlertMessage)
        }
        .overlay {
            if isBusy {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    ProgressView(busyMessage)
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    // MARK: - Fast Cached Filtering & Row Mutation

    private func rebuildFilteredRows(resetWindow: Bool) {
        let query = debouncedSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = selectedGroup
        var rows: [BookSourceRowModel] = []
        rows.reserveCapacity(store.sources.count)
        var enabledCount = 0

        for source in store.sources {
            if let group {
                guard let rawGrp = source.bookSourceGroup,
                      rawGrp.contains(group),
                      source.groups.contains(group) else {
                    continue
                }
            }
            if !query.isEmpty {
                let matchName = source.bookSourceName.localizedCaseInsensitiveContains(query)
                let matchUrl = source.bookSourceUrl.localizedCaseInsensitiveContains(query)
                let matchGroup = (source.bookSourceGroup ?? "").localizedCaseInsensitiveContains(query)
                if !(matchName || matchUrl || matchGroup) {
                    continue
                }
            }
            if source.enabled { enabledCount += 1 }
            let firstGrp: String?
            if let raw = source.bookSourceGroup, !raw.isEmpty {
                firstGrp = raw.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: true)
                    .first.map { String($0).trimmingCharacters(in: .whitespaces) }
            } else {
                firstGrp = nil
            }
            rows.append(BookSourceRowModel(
                id: source.bookSourceUrl,
                name: source.bookSourceName,
                url: source.bookSourceUrl,
                firstGroup: firstGrp,
                enabled: source.enabled
            ))
        }

        filteredRows = rows
        filteredEnabledCount = enabledCount
        if resetWindow {
            displayLimit = pageStep
        } else {
            displayLimit = max(pageStep, min(displayLimit, max(pageStep, rows.count)))
        }
    }

    private func handleToggleRow(url: String) {
        if let localIdx = filteredRows.firstIndex(where: { $0.id == url }) {
            filteredRows[localIdx].enabled.toggle()
            filteredEnabledCount += filteredRows[localIdx].enabled ? 1 : -1
        }
        store.toggleSource(url: url)
    }

    // MARK: - Export

    private func handleExport(urls: Set<String>?) {
        busyMessage = "正在生成导出文件..."
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let fileURL = try await store.exportSourcesFile(urls: urls)
                exportItem = ExportFileItem(url: fileURL)
            } catch {
                importAlertTitle = "导出失败"
                importAlertMessage = error.localizedDescription
                showImportAlert = true
            }
        }
    }

    // MARK: - Subviews

    private var batchActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Button {
                    store.setSourcesEnabled(selectedSourceUrls, enabled: true)
                } label: {
                    Label("启用", systemImage: "checkmark.circle")
                        .font(.appCaption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .disabled(selectedSourceUrls.isEmpty)

                Button {
                    store.setSourcesEnabled(selectedSourceUrls, enabled: false)
                } label: {
                    Label("禁用", systemImage: "minus.circle")
                        .font(.appCaption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .disabled(selectedSourceUrls.isEmpty)

                Button {
                    healthCheckTargetUrls = Array(selectedSourceUrls)
                    showHealthCheck = true
                } label: {
                    Label("检测", systemImage: "stethoscope")
                        .font(.appCaption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .disabled(selectedSourceUrls.isEmpty)

                Button {
                    handleExport(urls: selectedSourceUrls)
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                        .font(.appCaption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .disabled(selectedSourceUrls.isEmpty)

                Button(role: .destructive) {
                    showBatchDeleteConfirm = true
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.appCaption.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(selectedSourceUrls.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .background(.bar)
    }

    private func toggleSelection(_ url: String) {
        if selectedSourceUrls.contains(url) {
            selectedSourceUrls.remove(url)
        } else {
            selectedSourceUrls.insert(url)
        }
    }

    private var sourceSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索书源名称、域名或分组", text: $searchText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    debouncedSearchText = ""
                    rebuildFilteredRows(resetWindow: true)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, store.sourceGroups.isEmpty ? 8 : 4)
    }

    private var groupFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                filterChip(title: "全部", isSelected: selectedGroup == nil) {
                    selectedGroup = nil
                }
                ForEach(store.sourceGroups, id: \.self) { group in
                    filterChip(title: group, isSelected: selectedGroup == group) {
                        selectedGroup = (selectedGroup == group) ? nil : group
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .frame(height: 40)
    }

    private func filterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.appCaption.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground))
                )
                .foregroundStyle(isSelected ? .white : .primary)
        }
    }

    // MARK: - Import Handlers

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            busyMessage = "正在解析书源..."
            isBusy = true
            Task {
                defer { isBusy = false }
                let granted = url.startAccessingSecurityScopedResource()
                defer { if granted { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try await Task.detached(priority: .userInitiated) {
                        try Data(contentsOf: url)
                    }.value
                    let report = try await store.importSourcesAsync(from: data)
                    presentReport(report)
                } catch {
                    presentError(error)
                }
            }
        case .failure(let error):
            presentError(error)
        }
    }

    private func handleURLImport() async {
        busyMessage = "正在下载并解析书源..."
        isBusy = true
        defer { isBusy = false }
        do {
            let report = try await store.importSources(fromURLString: urlInput)
            urlInput = ""
            presentReport(report)
        } catch {
            presentError(error)
        }
    }

    private func handleTextImport(_ text: String) {
        busyMessage = "正在解析书源..."
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let report = try await store.importSourcesAsync(fromText: text)
                textInput = ""
                presentReport(report)
            } catch {
                presentError(error)
            }
        }
    }

    private func presentReport(_ report: SourceImportReport) {
        importAlertTitle = "导入成功"
        var msg = "识别格式：\(report.format.rawValue)\n成功导入 \(report.sources.count) 个书源。"
        if !report.warnings.isEmpty {
            msg += "\n\n注意：\n" + report.warnings.prefix(3).joined(separator: "\n")
        }
        importAlertMessage = msg
        showImportAlert = true
    }

    private func presentError(_ error: Error) {
        importAlertTitle = "导入失败"
        importAlertMessage = error.localizedDescription
        showImportAlert = true
    }
}

// MARK: - Equatable Row Cell (prevents unnecessary redraws while scrolling)

private struct BookSourceRowCell: View, Equatable {
    let row: BookSourceRowModel
    let isBatchManaging: Bool
    let isSelected: Bool
    let onTap: () -> Void
    let onToggleEnabled: () -> Void

    static func == (lhs: BookSourceRowCell, rhs: BookSourceRowCell) -> Bool {
        lhs.row == rhs.row
            && lhs.isBatchManaging == rhs.isBatchManaging
            && lhs.isSelected == rhs.isSelected
    }

    var body: some View {
        HStack(spacing: 12) {
            if isBatchManaging {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }

            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(row.name)
                            .font(.appSubheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let grp = row.firstGroup, !grp.isEmpty {
                            Text(grp)
                                .font(.appCaption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color(.secondarySystemFill)))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(row.url)
                        .font(.appCaption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isBatchManaging {
                Toggle("", isOn: Binding(
                    get: { row.enabled },
                    set: { _ in onToggleEnabled() }
                ))
                .labelsHidden()
            } else {
                Text(row.enabled ? "已启用" : "已禁用")
                    .font(.appCaption2)
                    .foregroundStyle(row.enabled ? .green : .secondary)
            }
        }
    }
}

// MARK: - Native Share Sheet for Exporting Book Sources

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
