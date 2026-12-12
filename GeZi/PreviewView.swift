import SwiftUI
import AVKit

struct PreviewView: View {
    let file: LocalFile
    @Environment(\.dismiss) private var dismiss
    @State private var showShare = false

    private var ext: String {
        (file.name as NSString).pathExtension.lowercased()
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                content
            }
            .navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showShare = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: [file.url])
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if ["mp4", "mov", "m4v", "avi", "mkv", "webm"].contains(ext) {
            VideoPlayer(player: AVPlayer(url: file.url))
                .ignoresSafeArea(edges: .bottom)
        } else if let image = UIImage(contentsOfFile: file.url.path) {
            ScrollView([.horizontal, .vertical]) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: UIScreen.main.bounds.width)
            }
        } else if ["txt", "md", "json", "log", "csv", "xml", "srt", "ass"].contains(ext),
                  let text = try? String(contentsOf: file.url, encoding: .utf8) {
            ScrollView {
                Text(text)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "doc.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.white.opacity(0.7))
                Text("这种格式 App 内打不开")
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                Text("点右上角分享，用其他 App 打开")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
    }
}
