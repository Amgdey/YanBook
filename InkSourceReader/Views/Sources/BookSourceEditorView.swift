import SwiftUI
import BookSourceEngine

struct BookSourceEditorView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var draft: BookSource
    @State private var editRawJSON = false
    @State private var rawJSONText = ""
    @State private var jsonError: String?
    @State private var showDebugger = false

    init(source: BookSource) {
        _draft = State(initialValue: source)
    }

    var body: some View {
        Group {
            if editRawJSON {
                VStack(alignment: .leading, spacing: 8) {
                    if let jsonError {
                        Text(jsonError)
                            .font(.appCaption)
                            .foregroundStyle(.red)
                    }
                    TextEditor(text: $rawJSONText)
                        .font(.system(.caption, design: .monospaced))
                }
                .padding()
            } else {
                structuredForm
            }
        }
        .navigationTitle(draft.bookSourceName.isEmpty ? "编辑书源" : draft.bookSourceName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("取消") { dismiss() }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showDebugger = true
                } label: {
                    Image(systemName: "play.circle")
                }
                Button(editRawJSON ? "表单" : "JSON") {
                    toggleMode()
                }
                Button("保存") {
                    if saveDraft() {
                        dismiss()
                    }
                }
                .bold()
            }
        }
        .sheet(isPresented: $showDebugger) {
            NavigationStack {
                BookSourceDebugView(source: draft)
            }
        }
    }

    private var structuredForm: some View {
        Form {
            Section("基本信息") {
                TextField("书源名称", text: $draft.bookSourceName)
                TextField("书源域名 (bookSourceUrl)", text: $draft.bookSourceUrl)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("分组 (逗号分隔)", text: binding(\.bookSourceGroup))
                Toggle("启用书源", isOn: $draft.enabled)
                TextField("搜索地址 (searchUrl)", text: binding(\.searchUrl))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section("搜索规则 (ruleSearch)") {
                ruleField("书籍列表 (bookList)", text: searchBinding(\.bookList))
                ruleField("书名 (name)", text: searchBinding(\.name))
                ruleField("作者 (author)", text: searchBinding(\.author))
                ruleField("简介 (intro)", text: searchBinding(\.intro))
                ruleField("详情链接 (bookUrl)", text: searchBinding(\.bookUrl))
                ruleField("封面链接 (coverUrl)", text: searchBinding(\.coverUrl))
            }

            Section("详情规则 (ruleBookInfo)") {
                ruleField("书名 (name)", text: infoBinding(\.name))
                ruleField("作者 (author)", text: infoBinding(\.author))
                ruleField("简介 (intro)", text: infoBinding(\.intro))
                ruleField("目录链接 (tocUrl)", text: infoBinding(\.tocUrl))
                ruleField("封面链接 (coverUrl)", text: infoBinding(\.coverUrl))
            }

            Section("目录规则 (ruleToc)") {
                ruleField("章节列表 (chapterList)", text: tocBinding(\.chapterList))
                ruleField("章节名称 (chapterName)", text: tocBinding(\.chapterName))
                ruleField("章节链接 (chapterUrl)", text: tocBinding(\.chapterUrl))
            }

            Section("正文规则 (ruleContent)") {
                ruleField("正文内容 (content)", text: contentBinding(\.content))
                ruleField("下一页链接 (nextContentUrl)", text: contentBinding(\.nextContentUrl))
            }

            if let comment = draft.bookSourceComment, !comment.isEmpty {
                Section("备注") {
                    Text(comment)
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func ruleField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.appCaption2)
                .foregroundStyle(.secondary)
            TextField(label, text: text)
                .font(.system(.subheadline, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private func toggleMode() {
        if !editRawJSON {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(draft), let str = String(data: data, encoding: .utf8) {
                rawJSONText = str
            }
            jsonError = nil
            editRawJSON = true
        } else {
            if let data = rawJSONText.data(using: .utf8),
               let parsed = try? JSONDecoder().decode(BookSource.self, from: data) {
                draft = parsed
                jsonError = nil
                editRawJSON = false
            } else {
                jsonError = "JSON 格式有误，请修正后再切换"
            }
        }
    }

    private func saveDraft() -> Bool {
        if editRawJSON {
            guard let data = rawJSONText.data(using: .utf8),
                  let parsed = try? JSONDecoder().decode(BookSource.self, from: data) else {
                jsonError = "JSON 格式有误，无法保存"
                return false
            }
            draft = parsed
        }
        guard !draft.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        store.upsertSource(draft)
        return true
    }

    private func binding(_ keyPath: WritableKeyPath<BookSource, String?>) -> Binding<String> {
        Binding(
            get: { draft[keyPath: keyPath] ?? "" },
            set: { draft[keyPath: keyPath] = $0.isEmpty ? nil : $0 }
        )
    }

    private func searchBinding(_ keyPath: WritableKeyPath<SearchRule, String?>) -> Binding<String> {
        Binding(
            get: { draft.ruleSearch?[keyPath: keyPath] ?? "" },
            set: {
                var rule = draft.ruleSearch ?? SearchRule()
                rule[keyPath: keyPath] = $0.isEmpty ? nil : $0
                draft.ruleSearch = rule
            }
        )
    }

    private func infoBinding(_ keyPath: WritableKeyPath<BookInfoRule, String?>) -> Binding<String> {
        Binding(
            get: { draft.ruleBookInfo?[keyPath: keyPath] ?? "" },
            set: {
                var rule = draft.ruleBookInfo ?? BookInfoRule()
                rule[keyPath: keyPath] = $0.isEmpty ? nil : $0
                draft.ruleBookInfo = rule
            }
        )
    }

    private func tocBinding(_ keyPath: WritableKeyPath<TocRule, String?>) -> Binding<String> {
        Binding(
            get: { draft.ruleToc?[keyPath: keyPath] ?? "" },
            set: {
                var rule = draft.ruleToc ?? TocRule()
                rule[keyPath: keyPath] = $0.isEmpty ? nil : $0
                draft.ruleToc = rule
            }
        )
    }

    private func contentBinding(_ keyPath: WritableKeyPath<ContentRule, String?>) -> Binding<String> {
        Binding(
            get: { draft.ruleContent?[keyPath: keyPath] ?? "" },
            set: {
                var rule = draft.ruleContent ?? ContentRule()
                rule[keyPath: keyPath] = $0.isEmpty ? nil : $0
                draft.ruleContent = rule
            }
        )
    }
}
