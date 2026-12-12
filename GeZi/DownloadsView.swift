import SwiftUI

struct DownloadsView: View {
    @EnvironmentObject private var center: DownloadCenter

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.bg.ignoresSafeArea()

                if center.items.isEmpty {
                    emptyView
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(center.items) { item in
                                itemCard(item)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 28)
                    }
                }
            }
            .navigationTitle("下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        center.clearFinished()
                    } label: {
                        Text("清空完成")
                            .font(.system(size: 13))
                    }
                }
            }
        }
    }

    private var emptyView: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 40))
                .foregroundStyle(Theme.ink3.opacity(0.6))
            Text("还没有下载任务")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.ink2)
            Text("去「解析」页贴一条夸克或 UC 的分享链接")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.ink3)
        }
    }

    private func itemCard(_ item: DownloadItem) -> some View {
        CardBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name)
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            Text(statusText(item))
                            Text("·")
                            Text("\(ByteText.string(center.progressBytes[item.id] ?? item.doneBytes)) / \(item.displaySize)")
                            if item.status == .running, let speed = center.speeds[item.id], speed > 0 {
                                Text("·")
                                Text(ByteText.speed(speed))
                                    .foregroundStyle(Theme.brand)
                            }
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink3)
                    }
                    Spacer(minLength: 0)
                }

                ProgressView(value: min(1, progressValue(item)))
                    .tint(item.status == .failed ? Theme.danger : Theme.brand)

                if !item.message.isEmpty {
                    Text(item.message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Text(String(format: "%.0f%%", min(1, progressValue(item)) * 100))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.ink3)
                    Spacer(minLength: 0)
                    if item.status == .running || item.status == .waiting {
                        PillButton(text: "暂停", filled: false) { center.pause(id: item.id) }
                    } else if item.status == .paused || item.status == .failed {
                        PillButton(text: "继续", filled: false) { center.resume(id: item.id) }
                    }
                    Button {
                        center.remove(id: item.id)
                    } label: {
                        Text("删除")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.ink3)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func progressValue(_ item: DownloadItem) -> Double {
        if item.totalBytes > 0 {
            let bytes = center.progressBytes[item.id] ?? item.doneBytes
            return Double(min(bytes, item.totalBytes)) / Double(item.totalBytes)
        }
        return item.status == .finished ? 1 : 0
    }

    private func statusText(_ item: DownloadItem) -> String {
        switch item.status {
        case .waiting: return "排队中"
        case .running: return "下载中"
        case .paused: return "已暂停"
        case .finished: return "已完成"
        case .failed: return "失败"
        }
    }
}
