import SwiftUI
import BookSourceEngine

enum AppTab: Hashable {
    case bookshelf
    case stats
    case search
    case settings
}

@main
struct InkSourceReaderApp: App {
    @State private var store = AppStore()
    @State private var openURLBanner: String?
    @AppStorage("hasAcceptedLegalAgreement") private var hasAcceptedLegalAgreement = false

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environment(store)
                .preferredColorScheme(store.settings.appAppearance.colorScheme)
                .onOpenURL { url in
                    handleIncomingFile(url)
                }
                .alert("文件导入", isPresented: Binding(
                    get: { openURLBanner != nil },
                    set: { if !$0 { openURLBanner = nil } }
                )) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(openURLBanner ?? "")
                }
                .sheet(isPresented: Binding(
                    get: { !hasAcceptedLegalAgreement },
                    set: { _ in }
                )) {
                    LegalAgreementView(isFirstLaunch: true) {
                        hasAcceptedLegalAgreement = true
                    }
                    .preferredColorScheme(store.settings.appAppearance.colorScheme)
                }
        }
    }

    private func handleIncomingFile(_ url: URL) {
        Task {
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try await Task.detached(priority: .userInitiated) {
                    try Data(contentsOf: url)
                }.value
                let ext = url.pathExtension.lowercased()
                if ext == "epub" {
                    let book = try await store.importLocalBook(data: data, fileName: url.lastPathComponent)
                    openURLBanner = "已将本地 EPUB《\(book.name)》（共 \(book.chapters.count) 章）加入书架"
                    return
                }
                if let report = try? await store.importSourcesAsync(from: data) {
                    openURLBanner = "已从文件导入 \(report.sources.count) 个书源（\(report.format.rawValue)）"
                    return
                }
                if ext == "txt" {
                    let book = try await store.importLocalBook(data: data, fileName: url.lastPathComponent)
                    openURLBanner = "已将本地书籍《\(book.name)》（共 \(book.chapters.count) 章）加入书架"
                    return
                }
                openURLBanner = "未能识别该文件格式"
            } catch {
                openURLBanner = "文件导入失败：\(error.localizedDescription)"
            }
        }
    }
}

struct MainTabView: View {
    @Environment(AppStore.self) private var store
    @State private var selectedTab: AppTab = .bookshelf
    @State private var debugReaderBookId: String?

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("书架", systemImage: "books.vertical", value: .bookshelf) {
                BookshelfView()
            }

            Tab("统计", systemImage: "chart.bar", value: .stats) {
                ReadingStatsView()
            }

            Tab("搜索", systemImage: "magnifyingglass", value: .search) {
                SearchView()
            }

            Tab("设置", systemImage: "gearshape", value: .settings) {
                SettingsView()
            }
        }
        #if DEBUG
        .onAppear {
            let args = ProcessInfo.processInfo.arguments
            if let idx = args.firstIndex(of: "--screenshot-screen"), args.indices.contains(idx + 1) {
                switch args[idx + 1] {
                case "bookshelf": selectedTab = .bookshelf
                case "stats": selectedTab = .stats
                case "search": selectedTab = .search
                case "settings": selectedTab = .settings
                case "reader":
                    if let first = store.books.first {
                        debugReaderBookId = first.id
                    }
                default: break
                }
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { debugReaderBookId != nil },
            set: { if !$0 { debugReaderBookId = nil } }
        )) {
            if let bid = debugReaderBookId {
                ReaderView(bookId: bid)
                    .environment(store)
            }
        }
        #endif
    }
}
