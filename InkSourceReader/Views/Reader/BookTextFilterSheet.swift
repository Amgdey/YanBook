import SwiftUI
import UIKit

/// Editor sheet presented when long-pressing a paragraph in the reader (or adding/editing a per-book filter rule).
struct ParagraphFilterEditorSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case filter = "过滤（删除）"
        case replace = "替换文字"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss

    let bookName: String
    let initialParagraph: String
    let chapterRawBody: String
    let existingRule: BookTextFilterRule?
    let existingRulesCount: Int
    let onSave: (BookTextFilterRule) -> Void
    let onOpenRuleList: (() -> Void)?

    @State private var mode: Mode
    @State private var pattern: String
    @State private var replacement: String
    @State private var isRegex: Bool
    @State private var copiedHint = false

    init(
        bookName: String,
        initialParagraph: String,
        chapterRawBody: String,
        existingRule: BookTextFilterRule? = nil,
        existingRulesCount: Int = 0,
        onSave: @escaping (BookTextFilterRule) -> Void,
        onOpenRuleList: (() -> Void)? = nil
    ) {
        self.bookName = bookName
        self.initialParagraph = initialParagraph
        self.chapterRawBody = chapterRawBody
        self.existingRule = existingRule
        self.existingRulesCount = existingRulesCount
        self.onSave = onSave
        self.onOpenRuleList = onOpenRuleList

        if let rule = existingRule {
            _mode = State(initialValue: rule.isDeletion ? .filter : .replace)
            _pattern = State(initialValue: rule.pattern)
            _replacement = State(initialValue: rule.replacement)
            _isRegex = State(initialValue: rule.isRegex)
        } else {
            _mode = State(initialValue: .filter)
            _pattern = State(initialValue: initialParagraph)
            _replacement = State(initialValue: "")
            _isRegex = State(initialValue: false)
        }
    }

    private var trimmedPattern: String {
        pattern.trimmingCharacters(in: .newlines)
    }

    private var currentMatchCount: Int {
        BookTextFilterEngine.matchCount(
            pattern: trimmedPattern,
            isRegex: isRegex,
            in: chapterRawBody
        )
    }

    private var isValidToSave: Bool {
        !trimmedPattern.isEmpty && currentMatchCount != -1
    }

    private var previewResult: String? {
        guard !initialParagraph.isEmpty, isValidToSave else { return nil }
        let candidate = BookTextFilterRule(
            pattern: trimmedPattern,
            replacement: mode == .filter ? "" : replacement,
            isRegex: isRegex,
            isEnabled: true
        )
        return BookTextFilterEngine.apply(rules: [candidate], to: initialParagraph)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("操作方式", selection: $mode) {
                        ForEach(Mode.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    TextEditor(text: $pattern)
                        .font(.subheadline)
                        .frame(minHeight: 88, maxHeight: 160)

                    HStack(spacing: 12) {
                        matchBadge
                        Spacer()
                        Button {
                            UIPasteboard.general.string = pattern
                            copiedHint = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.2))
                                copiedHint = false
                            }
                        } label: {
                            Label(copiedHint ? "已复制" : "复制", systemImage: copiedHint ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(pattern.isEmpty)

                        if !pattern.isEmpty {
                            Button("清空") {
                                pattern = ""
                            }
                            .font(.caption)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                } header: {
                    Text("目标文字（可编辑或截取片段）")
                }

                if mode == .replace {
                    Section("替换为") {
                        TextField("输入替换后的文字", text: $replacement, axis: .vertical)
                            .font(.subheadline)
                            .lineLimit(2...5)
                    }
                }

                if let preview = previewResult, preview != initialParagraph {
                    Section("当前段落效果预览") {
                        if preview.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "eye.slash")
                                    .foregroundStyle(.secondary)
                                Text("该段文字将被完整过滤隐藏")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(preview)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .lineLimit(6)
                        }
                    }
                }

                Section {
                    Toggle("使用正则表达式", isOn: $isRegex)
                } footer: {
                    Text("仅对《\(bookName)》生效，自动应用于本书所有章节，删除或停用规则可随时恢复原文。")
                }

                if existingRulesCount > 0, let onOpenRuleList {
                    Section {
                        Button {
                            dismiss()
                            onOpenRuleList()
                        } label: {
                            HStack {
                                Label("管理本书净化规则", systemImage: "line.3.horizontal.decrease.circle")
                                Spacer()
                                Text("\(existingRulesCount) 条")
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(existingRule == nil ? "过滤 / 替换文字" : "编辑净化规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(saveButtonTitle) {
                        let rule = BookTextFilterRule(
                            id: existingRule?.id ?? UUID().uuidString,
                            pattern: trimmedPattern,
                            replacement: mode == .filter ? "" : replacement,
                            isRegex: isRegex,
                            isEnabled: existingRule?.isEnabled ?? true,
                            createdAt: existingRule?.createdAt ?? Date()
                        )
                        onSave(rule)
                        dismiss()
                    }
                    .bold()
                    .disabled(!isValidToSave)
                }
            }
        }
    }

    private var saveButtonTitle: String {
        if existingRule != nil { return "保存" }
        return mode == .filter ? "确认过滤" : "确认替换"
    }

    @ViewBuilder
    private var matchBadge: some View {
        if trimmedPattern.isEmpty {
            Text("请输入要匹配的文字")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if currentMatchCount < 0 {
            Label("正则表达式语法有误", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        } else if currentMatchCount == 0 {
            Text("当前章节未匹配（仍可保存至本书）")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Label("当前章节匹配 \(currentMatchCount) 处", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        }
    }
}

/// Management sheet listing all per-book text filter & replacement rules.
struct BookTextFilterListSheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let bookId: String
    let chapterRawBody: String

    @State private var editingRule: BookTextFilterRule?
    @State private var showAddNew = false
    @State private var showClearConfirm = false

    private var book: BookshelfBook? {
        store.books.first { $0.id == bookId }
    }

    private var rules: [BookTextFilterRule] {
        book?.textFilterRules ?? []
    }

    var body: some View {
        NavigationStack {
            Group {
                if rules.isEmpty {
                    ContentUnavailableView(
                        "暂无净化规则",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text("阅读正文时，长按任意段落即可快速过滤或替换本书中的对应文字，也可点击右上角手动添加。")
                    )
                } else {
                    List {
                        Section {
                            ForEach(rules) { rule in
                                HStack(spacing: 12) {
                                    Button {
                                        editingRule = rule
                                    } label: {
                                        VStack(alignment: .leading, spacing: 5) {
                                            HStack(spacing: 6) {
                                                Text(rule.isDeletion ? "过滤" : "替换")
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        Capsule().fill(rule.isDeletion ? Color.red.opacity(0.14) : Color.blue.opacity(0.14))
                                                    )
                                                    .foregroundStyle(rule.isDeletion ? .red : .blue)

                                                if rule.isRegex {
                                                    Text("正则")
                                                        .font(.caption2.weight(.medium))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                                                        .foregroundStyle(.orange)
                                                }
                                            }

                                            Text(rule.pattern)
                                                .font(.subheadline)
                                                .foregroundStyle(rule.isEnabled ? .primary : .secondary)
                                                .strikethrough(!rule.isEnabled)
                                                .lineLimit(2)

                                            if !rule.isDeletion {
                                                Text("替换为：\(rule.replacement)")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Toggle("", isOn: Binding(
                                        get: { rule.isEnabled },
                                        set: { _ in
                                            store.toggleTextFilterRule(bookId: bookId, ruleId: rule.id)
                                        }
                                    ))
                                    .labelsHidden()
                                }
                            }
                            .onDelete { offsets in
                                let current = rules
                                for idx in offsets where current.indices.contains(idx) {
                                    store.removeTextFilterRule(bookId: bookId, ruleId: current[idx].id)
                                }
                            }
                        } header: {
                            Text("共 \(rules.count) 条规则 · 仅对《\(book?.name ?? "本书")》生效")
                        } footer: {
                            Text("停用或左滑删除规则后，正文将立即恢复原始内容。")
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("本书净化规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        if !rules.isEmpty {
                            Button("清空", role: .destructive) {
                                showClearConfirm = true
                            }
                            .foregroundStyle(.red)
                        }
                        Button {
                            showAddNew = true
                        } label: {
                            Image(systemName: "plus")
                        }
                    }
                }
            }
            .confirmationDialog("清空本书全部 \(rules.count) 条净化规则？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("全部清空", role: .destructive) {
                    store.clearTextFilterRules(bookId: bookId)
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(isPresented: $showAddNew) {
                ParagraphFilterEditorSheet(
                    bookName: book?.name ?? "本书",
                    initialParagraph: "",
                    chapterRawBody: chapterRawBody,
                    existingRule: nil,
                    existingRulesCount: 0,
                    onSave: { rule in
                        store.upsertTextFilterRule(bookId: bookId, rule: rule)
                    }
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $editingRule) { rule in
                ParagraphFilterEditorSheet(
                    bookName: book?.name ?? "本书",
                    initialParagraph: rule.pattern,
                    chapterRawBody: chapterRawBody,
                    existingRule: rule,
                    existingRulesCount: 0,
                    onSave: { updated in
                        store.upsertTextFilterRule(bookId: bookId, rule: updated)
                    }
                )
                .presentationDetents([.medium, .large])
            }
        }
    }
}
