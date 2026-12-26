import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum SettingsFileImportMode {
    case font
    case backup
}

private struct BackupShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var showCacheCleared = false
    @State private var showFileImporter = false
    @State private var fileImportMode: SettingsFileImportMode = .font
    @State private var showLegalSheet = false
    @State private var isProcessingBackup = false
    @State private var backupBusyText = "正在导出配置..."
    @State private var backupShareItem: BackupShareItem?
    @State private var noticeTitle = "提示"
    @State private var noticeMessage: String?

    private var syncSummaryText: String {
        let hasWebDAV = store.syncConfig.webDAV.isConfigured
        let hasKO = store.syncConfig.koSync.isEnabled && store.syncConfig.koSync.isConfigured
        switch (hasWebDAV, hasKO) {
        case (true, true): return "坚果云 + KOSync"
        case (true, false): return "已配置坚果云"
        case (false, true): return "已启用 KOSync"
        case (false, false): return "未配置"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("书源与同步") {
                    NavigationLink {
                        BookSourceListView()
                    } label: {
                        HStack {
                            Label("书源管理", systemImage: "globe")
                            Spacer()
                            Text("已启用 \(store.enabledSourceCount) / \(store.sources.count)")
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    NavigationLink {
                        CrossDeviceSyncView()
                    } label: {
                        HStack {
                            Label("云同步", systemImage: "arrow.triangle.2.circlepath.circle")
                            Spacer()
                            Text(syncSummaryText)
                                .font(.appCaption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("外观与显示") {
                    Picker("App 深色模式", selection: Binding(
                        get: { store.settings.appAppearance },
                        set: { newVal in store.updateSettings { $0.appAppearance = newVal } }
                    )) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("阅读偏好") {
                    Picker("默认阅读主题", selection: Binding(
                        get: { store.settings.theme },
                        set: { newVal in store.updateSettings { $0.theme = newVal } }
                    )) {
                        ForEach(ReaderTheme.allCases) { theme in
                            Text(theme.rawValue).tag(theme)
                        }
                    }

                    Picker("翻页方式", selection: Binding(
                        get: { store.settings.pageTurnMode },
                        set: { newVal in store.updateSettings { $0.pageTurnMode = newVal } }
                    )) {
                        ForEach(PageTurnMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    Toggle("阅读时保持屏幕常亮", isOn: Binding(
                        get: { store.settings.keepScreenAwake },
                        set: { newVal in store.updateSettings { $0.keepScreenAwake = newVal } }
                    ))

                    Toggle("段首缩进两字符", isOn: Binding(
                        get: { store.settings.paragraphIndent },
                        set: { newVal in store.updateSettings { $0.paragraphIndent = newVal } }
                    ))
                }

                Section {
                    ForEach(ReaderFontStyle.allCases) { style in
                        Button {
                            store.updateSettings {
                                $0.fontStyle = style
                                $0.customFontPostScriptName = nil
                            }
                        } label: {
                            HStack {
                                Text(style.rawValue)
                                    .font(Font(style.uiFont(size: 16)))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if store.settings.customFontPostScriptName == nil && store.settings.fontStyle == style {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }

                    ForEach(store.customFonts) { font in
                        Button {
                            store.updateSettings {
                                $0.customFontPostScriptName = font.postScriptName
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(font.displayName)
                                        .font(.custom(font.postScriptName, size: 16))
                                        .foregroundStyle(.primary)
                                    Text(font.fileName)
                                        .font(.appCaption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if store.settings.customFontPostScriptName == font.postScriptName {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.deleteCustomFont(font)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }

                    Button {
                        fileImportMode = .font
                        showFileImporter = true
                    } label: {
                        Label("导入自定义字体 (.ttf / .otf / .ttc)", systemImage: "plus.circle")
                    }
                } header: {
                    Text("正文字体")
                }

                Section {
                    Button {
                        handleExportBackup()
                    } label: {
                        Label("导出全部配置与数据 (.json)", systemImage: "square.and.arrow.up")
                    }
                    .disabled(isProcessingBackup)

                    Button {
                        fileImportMode = .backup
                        showFileImporter = true
                    } label: {
                        Label("导入恢复配置与数据 (.json)", systemImage: "square.and.arrow.down")
                    }
                    .disabled(isProcessingBackup)
                } header: {
                    Text("配置备份与恢复")
                } footer: {
                    Text("包含书架与阅读进度、书签、本书净化规则、全部书源、阅读统计及排版设置，可用于换机或重装恢复。")
                }

                Section("存储与缓存") {
                    Button(role: .destructive) {
                        store.clearChapterCache()
                        showCacheCleared = true
                    } label: {
                        Label("清除已缓存章节正文", systemImage: "trash")
                    }
                }

                Section("关于") {
                    Button {
                        showLegalSheet = true
                    } label: {
                        HStack {
                            Label("用户协议与免责声明", systemImage: "doc.text")
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.appCaption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    HStack {
                        Text("版本")
                        Spacer()
                        Text("1.1.0")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("设置")
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: fileImportMode == .font
                    ? [
                        UTType(filenameExtension: "ttf") ?? .font,
                        UTType(filenameExtension: "otf") ?? .font,
                        UTType(filenameExtension: "ttc") ?? .font,
                        .font
                    ]
                    : [.json, .plainText, .data],
                allowsMultipleSelection: false
            ) { result in
                switch fileImportMode {
                case .font:
                    handleFontImport(result)
                case .backup:
                    handleBackupImport(result)
                }
            }
            .alert("缓存已清除", isPresented: $showCacheCleared) {
                Button("好", role: .cancel) {}
            }
            .sheet(isPresented: $showLegalSheet) {
                LegalAgreementView(isFirstLaunch: false)
                    .preferredColorScheme(store.settings.appAppearance.colorScheme)
            }
            .sheet(item: $backupShareItem) { item in
                SettingsShareSheet(activityItems: [item.url])
                    .ignoresSafeArea()
            }
            .alert(noticeTitle, isPresented: Binding(
                get: { noticeMessage != nil },
                set: { if !$0 { noticeMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(noticeMessage ?? "")
            }
            .overlay {
                if isProcessingBackup {
                    ZStack {
                        Color.black.opacity(0.25).ignoresSafeArea()
                        ProgressView(backupBusyText)
                            .padding(20)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
        }
    }

    private func handleFontImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            do {
                let record = try store.importCustomFont(from: url)
                noticeTitle = "自定义字体"
                noticeMessage = "已成功导入并启用字体：\(record.displayName)"
            } catch {
                noticeTitle = "自定义字体"
                noticeMessage = "导入失败：\(error.localizedDescription)"
            }
        case .failure(let error):
            noticeTitle = "自定义字体"
            noticeMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    private func handleExportBackup() {
        backupBusyText = "正在打包全部配置..."
        isProcessingBackup = true
        Task {
            defer { isProcessingBackup = false }
            do {
                let fileURL = try await store.exportFullBackupFile()
                backupShareItem = BackupShareItem(url: fileURL)
            } catch {
                noticeTitle = "导出失败"
                noticeMessage = error.localizedDescription
            }
        }
    }

    private func handleBackupImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            backupBusyText = "正在恢复配置与数据..."
            isProcessingBackup = true
            Task {
                defer { isProcessingBackup = false }
                let granted = url.startAccessingSecurityScopedResource()
                defer { if granted { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try await Task.detached(priority: .userInitiated) {
                        try Data(contentsOf: url)
                    }.value
                    let summary = try await store.importFullBackup(from: data)
                    var parts: [String] = []
                    if summary.restoredSettings { parts.append("阅读与外观设置") }
                    if summary.booksCount > 0 { parts.append("\(summary.booksCount) 本书架书籍") }
                    if summary.sourcesCount > 0 { parts.append("\(summary.sourcesCount) 个书源") }
                    if summary.restoredStatsDays > 0 { parts.append("\(summary.restoredStatsDays) 天阅读统计") }
                    noticeTitle = "配置恢复成功"
                    noticeMessage = "已成功导入：" + (parts.isEmpty ? "基础配置" : parts.joined(separator: "、")) + "。"
                } catch {
                    noticeTitle = "配置导入失败"
                    noticeMessage = error.localizedDescription
                }
            }
        case .failure(let error):
            noticeTitle = "配置导入失败"
            noticeMessage = error.localizedDescription
        }
    }
}

private struct SettingsShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
