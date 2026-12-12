import SwiftUI

struct LibraryView: View {
    @State private var files: [LocalFile] = []
    @State private var preview: LocalFile?
    @State private var showShare = false
    @State private var shareURL: URL?

    private var dir: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("下载", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.bg.ignoresSafeArea()

                if files.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "folder")
                            .font(.system(size: 40))
                            .foregroundStyle(Theme.ink3.opacity(0.6))
                        Text("下载完成的文件会出现这里")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.ink2)
                        Text("也可以在系统「文件」App 里找到本 App 的文件夹")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.ink3)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 40)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            CardBox {
                                VStack(spacing: 0) {
                                    ForEach(files) { file in
                                        row(file)
                                        if file.id != files.last?.id {
                                            Divider().overlay(Theme.line)
                                        }
                                    }
                                }
                            }
                            HStack {
                                Text("合计 \(files.count) 个文件 · \(ByteText.string(files.reduce(0) { $0 + $1.size }))")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.ink3)
                                Spacer()
                            }
                            .padding(.horizontal, 4)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 28)
                    }
                }
            }
            .navigationTitle("文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        reload()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear(perform: reload)
            .sheet(item: $preview) { file in
                PreviewView(file: file)
            }
            .sheet(isPresented: $showShare) {
                if let url = shareURL {
                    ShareSheet(items: [url])
                }
            }
        }
    }

    private func row(_ file: LocalFile) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon(file.name))
                .font(.system(size: 16))
                .foregroundStyle(Theme.brand)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                Text(ByteText.string(file.size))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink3)
            }
            Spacer(minLength: 6)
            Button {
                shareURL = file.url
                showShare = true
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture { preview = file }
    }

    private func icon(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if ["mp4", "mov", "m4v", "avi", "mkv", "webm"].contains(ext) { return "play.rectangle.fill" }
        if ["jpg", "jpeg", "png", "gif", "heic", "webp", "bmp"].contains(ext) { return "photo.fill" }
        if ["mp3", "flac", "m4a", "wav", "aac", "ogg"].contains(ext) { return "music.note" }
        if ["zip", "rar", "7z", "tar", "gz"].contains(ext) { return "archivebox.fill" }
        if ext == "pdf" { return "doc.richtext.fill" }
        return "doc.fill"
    }

    private func reload() {
        var list: [LocalFile] = []
        let keys: [URLResourceKey] = [.fileSizeKey, .isDirectoryKey]
        if let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) {
            for url in urls {
                let values = try? url.resourceValues(forKeys: Set(keys))
                let isDir = values?.isDirectory ?? false
                let size = Int64(values?.fileSize ?? 0)
                list.append(LocalFile(name: url.lastPathComponent, url: url, size: size, isDirectory: isDir))
            }
        }
        files = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
