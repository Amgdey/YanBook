import SwiftUI

struct ReadingStatsView: View {
    @Environment(AppStore.self) private var store
    @State private var showResetConfirm = false

    private var stats: ReadingStats { store.readingStats }

    private var novelCount: Int {
        store.books.filter { !store.isComicBook($0) }.count
    }

    private var comicCount: Int {
        store.books.filter { store.isComicBook($0) }.count
    }

    private var totalBookmarks: Int {
        store.books.reduce(0) { $0 + $1.bookmarks.count }
    }

    private var rankedBooks: [(book: BookshelfBook, seconds: Int)] {
        store.books
            .compactMap { book -> (BookshelfBook, Int)? in
                let sec = stats.bookSeconds[book.id] ?? 0
                return sec > 0 ? (book, sec) : nil
            }
            .sorted { $0.1 > $1.1 }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    summaryGrid
                    weeklyChartCard
                    bookshelfOverviewCard
                    topBooksCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("阅读统计")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if stats.totalSeconds > 0 || stats.totalChaptersRead > 0 {
                        Menu {
                            Button("重置阅读统计", role: .destructive) {
                                showResetConfirm = true
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
            }
            .confirmationDialog(
                "确认清空全部阅读时长与章节统计？",
                isPresented: $showResetConfirm,
                titleVisibility: .visible
            ) {
                Button("清空统计", role: .destructive) {
                    store.resetReadingStats()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    // MARK: - 2x2 Summary Cards

    private var summaryGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            metricCard(
                title: "今日阅读",
                value: ReadingStats.formatDuration(stats.todaySeconds),
                icon: "sun.max.fill",
                tint: .orange
            )
            metricCard(
                title: "累计阅读",
                value: ReadingStats.formatDuration(stats.totalSeconds),
                icon: "clock.fill",
                tint: .blue
            )
            metricCard(
                title: "连续阅读",
                value: "\(stats.currentStreakDays) 天",
                icon: "flame.fill",
                tint: .red
            )
            metricCard(
                title: "已读章节",
                value: "\(stats.totalChaptersRead) 章",
                icon: "book.pages.fill",
                tint: .teal
            )
        }
    }

    private func metricCard(title: String, value: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    // MARK: - Last 7 Days Bar Chart

    private var weeklyChartCard: some View {
        let points = stats.last7DaysPoints()
        let maxSec = max(60, points.map(\.seconds).max() ?? 60)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("近 7 天阅读趋势")
                    .font(.appHeadline)
                Spacer()
                Text("活跃 \(stats.activeReadingDays) 天")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .bottom, spacing: 10) {
                ForEach(points) { point in
                    let ratio = CGFloat(point.seconds) / CGFloat(maxSec)
                    let isToday = point.label == "今天"
                    let mins = point.seconds / 60

                    VStack(spacing: 6) {
                        Text(mins > 0 ? "\(mins)m" : (point.seconds > 0 ? "<1m" : ""))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(height: 14)

                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isToday ? Color.accentColor : Color.accentColor.opacity(0.35))
                            .frame(height: max(4, ratio * 96))

                        Text(point.label)
                            .font(.system(size: 11, weight: isToday ? .semibold : .regular))
                            .foregroundStyle(isToday ? .primary : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 136, alignment: .bottom)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    // MARK: - Bookshelf Overview

    private var bookshelfOverviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("书架与书签")
                .font(.appHeadline)

            HStack(spacing: 0) {
                miniStatItem(label: "书架藏书", value: "\(store.books.count)")
                Divider().frame(height: 28)
                miniStatItem(label: "小说", value: "\(novelCount)")
                Divider().frame(height: 28)
                miniStatItem(label: "漫画", value: "\(comicCount)")
                Divider().frame(height: 28)
                miniStatItem(label: "书签", value: "\(totalBookmarks)")
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    private func miniStatItem(label: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.primary)
            Text(label)
                .font(.appCaption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Book Reading Time Ranking

    private var topBooksCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("书籍阅读时长排行")
                .font(.appHeadline)

            if rankedBooks.isEmpty {
                Text("打开书架中的任意书籍开始阅读后，这里会自动统计每本书的阅读时长与进度。")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(Array(rankedBooks.prefix(10).enumerated()), id: \.element.book.id) { idx, entry in
                    HStack(spacing: 12) {
                        Text("\(idx + 1)")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(idx < 3 ? Color.accentColor : .secondary)
                            .frame(width: 20)

                        BookCoverView(
                            title: entry.book.name,
                            author: entry.book.author,
                            coverUrl: entry.book.coverUrl,
                            referer: entry.book.sourceUrl,
                            headers: store.source(for: entry.book.sourceUrl)?.parsedHeaders
                        )
                        .frame(width: 36, height: 50)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.book.name)
                                .font(.appSubheadline.weight(.medium))
                                .lineLimit(1)
                            Text("进度 \(Int((entry.book.progressRatio * 100).rounded()))% · \(entry.book.author)")
                                .font(.appCaption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Text(ReadingStats.formatDuration(entry.seconds))
                            .font(.appCaption.weight(.medium).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }
                    if idx < min(rankedBooks.count, 10) - 1 {
                        Divider()
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }
}
