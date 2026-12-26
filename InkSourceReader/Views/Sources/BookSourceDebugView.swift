import SwiftUI
import BookSourceEngine

struct BookSourceDebugView: View {
    let source: BookSource
    @Environment(\.dismiss) private var dismiss

    @State private var keyword = "凡人"
    @State private var logs: [SourceDebugLog] = []
    @State private var isRunning = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("输入测试关键词", text: $keyword)
                    .textFieldStyle(.roundedBorder)
                Button(isRunning ? "运行中" : "开始调试") {
                    runDebug()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRunning || keyword.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding()

            Divider()

            if logs.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "terminal")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("点击「开始调试」按顺序校验：搜索 → 详情 → 目录 → 首章正文")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(logs) { log in
                            HStack(alignment: .top, spacing: 8) {
                                Text(log.stage)
                                    .font(.appCaption2.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(badgeColor(log.level).opacity(0.18)))
                                    .foregroundStyle(badgeColor(log.level))
                                Text(log.message)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle("书源调试")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }

    private func runDebug() {
        logs = []
        isRunning = true
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            await BookSourceService.shared.debugSource(source, keyword: kw) { entry in
                Task { @MainActor in
                    logs.append(entry)
                }
            }
            isRunning = false
        }
    }

    private func badgeColor(_ level: SourceDebugLog.Level) -> Color {
        switch level {
        case .info: return .blue
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}
