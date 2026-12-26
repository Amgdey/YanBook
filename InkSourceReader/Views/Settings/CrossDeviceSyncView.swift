import SwiftUI

struct CrossDeviceSyncView: View {
    @Environment(AppStore.self) private var store

    @State private var webDAVStatus: String?
    @State private var isTestingWebDAV = false

    @State private var koStatus: String?
    @State private var isTestingKO = false
    @State private var isRegisteringKO = false

    var body: some View {
        Form {
            Section {
                TextField("服务器地址", text: Binding(
                    get: { store.syncConfig.webDAV.serverURL },
                    set: { v in store.updateSyncConfig { $0.webDAV.serverURL = v } }
                ))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                TextField("坚果云账号（邮箱）", text: Binding(
                    get: { store.syncConfig.webDAV.username },
                    set: { v in store.updateSyncConfig { $0.webDAV.username = v } }
                ))
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                SecureField("坚果云应用密码（非登录密码）", text: Binding(
                    get: { store.syncConfig.webDAV.password },
                    set: { v in store.updateSyncConfig { $0.webDAV.password = v } }
                ))

                TextField("同步目录", text: Binding(
                    get: { store.syncConfig.webDAV.remoteFolder },
                    set: { v in store.updateSyncConfig { $0.webDAV.remoteFolder = v } }
                ))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                Toggle("坚果云进度同步（bookProgress）", isOn: Binding(
                    get: { store.syncConfig.webDAV.enableProgressSync },
                    set: { v in store.updateSyncConfig { $0.webDAV.enableProgressSync = v } }
                ))

                Button {
                    testWebDAV()
                } label: {
                    HStack {
                        Label("测试连接并初始化目录", systemImage: "network")
                        Spacer()
                        if isTestingWebDAV {
                            ProgressView()
                        }
                    }
                }
                .disabled(isTestingWebDAV || !store.syncConfig.webDAV.isConfigured)

                NavigationLink {
                    WebDAVBrowserView(folderPath: store.syncConfig.webDAV.normalizedRemoteFolder)
                } label: {
                    Label("浏览坚果云书库（下载 TXT / EPUB）", systemImage: "icloud.and.arrow.down")
                }
                .disabled(!store.syncConfig.webDAV.isConfigured)

                if let webDAVStatus {
                    Text(webDAVStatus)
                        .font(.caption)
                        .foregroundStyle(webDAVStatus.contains("成功") ? .green : .red)
                }
            } header: {
                Text("坚果云 WebDAV（书籍双向同步）")
            } footer: {
                Text("在坚果云网页端「安全选项 → 第三方应用管理」添加应用密码后填入。书架长按书籍可一键上传到坚果云，也可从坚果云目录下载导入 TXT / EPUB。")
            }

            Section {
                Toggle("启用 KOReader 进度同步", isOn: Binding(
                    get: { store.syncConfig.koSync.isEnabled },
                    set: { v in store.updateSyncConfig { $0.koSync.isEnabled = v } }
                ))

                TextField("同步服务器", text: Binding(
                    get: { store.syncConfig.koSync.serverURL },
                    set: { v in store.updateSyncConfig { $0.koSync.serverURL = v } }
                ))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                TextField("用户名", text: Binding(
                    get: { store.syncConfig.koSync.username },
                    set: { v in store.updateSyncConfig { $0.koSync.username = v } }
                ))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

                SecureField("密码", text: Binding(
                    get: { store.syncConfig.koSync.password },
                    set: { v in store.updateSyncConfig { $0.koSync.password = v } }
                ))

                TextField("本机设备名", text: Binding(
                    get: { store.syncConfig.koSync.deviceName },
                    set: { v in store.updateSyncConfig { $0.koSync.deviceName = v } }
                ))

                Picker("书籍匹配方式", selection: Binding(
                    get: { store.syncConfig.koSync.hashMode },
                    set: { v in store.updateSyncConfig { $0.koSync.hashMode = v } }
                )) {
                    ForEach(KOSyncHashMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        registerKOSync()
                    } label: {
                        HStack {
                            Text("注册新账号")
                            if isRegisteringKO { ProgressView().scaleEffect(0.8) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isRegisteringKO || isTestingKO || !store.syncConfig.koSync.isConfigured)

                    Button {
                        verifyKOSync()
                    } label: {
                        HStack {
                            Text("验证登录")
                            if isTestingKO { ProgressView().scaleEffect(0.8) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isTestingKO || isRegisteringKO || !store.syncConfig.koSync.isConfigured)
                }
                .padding(.vertical, 4)

                if let koStatus {
                    Text(koStatus)
                        .font(.caption)
                        .foregroundStyle(koStatus.contains("成功") ? .green : .red)
                }
            } header: {
                Text("KOReader 云同步（免费阅读进度同步）")
            } footer: {
                Text("\(store.syncConfig.koSync.hashMode.shortHint)。仅在阅读页右上角手动点击同步时触发，不自动弹窗、无后台轮询，更省电。")
            }
        }
        .navigationTitle("云同步")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func testWebDAV() {
        isTestingWebDAV = true
        webDAVStatus = nil
        let cfg = store.syncConfig.webDAV
        Task {
            do {
                let msg = try await WebDAVSyncService.shared.testConnection(config: cfg)
                webDAVStatus = msg
            } catch {
                webDAVStatus = error.localizedDescription
            }
            isTestingWebDAV = false
        }
    }

    private func registerKOSync() {
        isRegisteringKO = true
        koStatus = nil
        let cfg = store.syncConfig.koSync
        Task {
            do {
                try await KOSyncService.shared.register(config: cfg)
                store.updateSyncConfig { $0.koSync.isEnabled = true }
                koStatus = "注册成功，可在其他支持 KOReader 云同步的设备上使用同一账号密码登录"
            } catch {
                koStatus = error.localizedDescription
            }
            isRegisteringKO = false
        }
    }

    private func verifyKOSync() {
        isTestingKO = true
        koStatus = nil
        let cfg = store.syncConfig.koSync
        Task {
            do {
                try await KOSyncService.shared.verifyAuth(config: cfg)
                store.updateSyncConfig { $0.koSync.isEnabled = true }
                koStatus = "登录验证成功，KOReader 进度同步已就绪"
            } catch {
                koStatus = error.localizedDescription
            }
            isTestingKO = false
        }
    }
}

// MARK: - WebDAV Remote Book Browser

struct WebDAVBrowserView: View {
    @Environment(AppStore.self) private var store

    let folderPath: String

    @State private var items: [WebDAVRemoteItem] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var downloadingPath: String?
    @State private var statusBanner: String?

    var body: some View {
        List {
            if isLoading {
                HStack {
                    Spacer()
                    ProgressView("正在读取坚果云目录...")
                    Spacer()
                }
                .padding(.vertical, 24)
            } else if let errorMessage {
                VStack(alignment: .leading, spacing: 8) {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.red)
                    Button("重试") {
                        Task { await loadItems() }
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 8)
            } else if items.isEmpty {
                ContentUnavailableView(
                    "目录为空",
                    systemImage: "folder",
                    description: Text("当前目录没有 TXT 或 EPUB 电子书，你可以在书架长按书籍上传到坚果云。")
                )
            } else {
                ForEach(items) { item in
                    if item.isDirectory {
                        NavigationLink {
                            WebDAVBrowserView(folderPath: item.remotePath)
                        } label: {
                            Label(item.name, systemImage: "folder.fill")
                        }
                    } else {
                        let alreadyImported = store.books.contains {
                            $0.webDAVRemotePath == item.remotePath || $0.localFileName == item.name
                        }
                        HStack(spacing: 12) {
                            Image(systemName: item.fileExtension == "epub" ? "book.closed.fill" : "doc.text.fill")
                                .foregroundStyle(item.fileExtension == "epub" ? Color.accentColor : Color.secondary)
                                .frame(width: 24)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(2)
                                HStack(spacing: 8) {
                                    Text(item.fileExtension.uppercased())
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                                    if item.contentLength > 0 {
                                        Text(ByteCountFormatter.string(fromByteCount: item.contentLength, countStyle: .file))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    if alreadyImported {
                                        Text("已在书架")
                                            .font(.caption2)
                                            .foregroundStyle(.green)
                                    }
                                }
                            }

                            Spacer()

                            if downloadingPath == item.remotePath {
                                ProgressView()
                            } else {
                                Button(alreadyImported ? "重下" : "导入") {
                                    downloadItem(item)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(downloadingPath != nil)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle(folderPath.isEmpty ? "坚果云根目录" : (folderPath as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await loadItems()
        }
        .task {
            await loadItems()
        }
        .alert("坚果云导入", isPresented: Binding(
            get: { statusBanner != nil },
            set: { if !$0 { statusBanner = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(statusBanner ?? "")
        }
    }

    private func loadItems() async {
        isLoading = true
        errorMessage = nil
        do {
            items = try await WebDAVSyncService.shared.listItems(
                config: store.syncConfig.webDAV,
                folderPath: folderPath
            )
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func downloadItem(_ item: WebDAVRemoteItem) {
        downloadingPath = item.remotePath
        Task {
            do {
                let book = try await store.pullBookFromWebDAV(item)
                statusBanner = "已导入《\(book.name)》（共 \(book.chapters.count) 章）到书架"
            } catch {
                statusBanner = "下载导入失败：\(error.localizedDescription)"
            }
            downloadingPath = nil
        }
    }
}
