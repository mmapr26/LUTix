import SwiftUI
import PhotosUI

/// 经 WiFi 直连取图的缩略图：AsyncImage 走系统 URLSession，在「无互联网」热点上会被路由劫持拿不到图，
/// v6 起缩略图也走 WiFiHTTP。
struct WiFiThumbImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            guard let url, image == nil else { return }
            if let data = await WiFiHTTP.get(url: url, timeout: 10),
               let img = UIImage(data: data) {
                image = img
            }
        }
    }
}

struct MediaBrowserView: View {
    @StateObject private var browser = MediaBrowser()
    @State private var selectedItem: MediaItem?

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 8)]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    Task { await browser.browse() }
                } label: {
                    Label("读取相机存储", systemImage: "arrow.triangle.2.circlepath.camera")
                }
                .buttonStyle(.borderedProminent)
                .disabled(browser.isLoading)
                Spacer()
                if browser.isLoading { ProgressView() }
            }
            .padding()

            if !browser.status.isEmpty {
                Text(browser.status)
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }

            if browser.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "camera.on.rectangle").font(.largeTitle).foregroundStyle(.secondary)
                    Text("连接相机 WiFi 后点「读取相机存储」\n即可浏览和下载卡里的 JPG 照片")
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Text("提示：浏览会自动把相机切到播放模式")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(browser.items) { item in
                            thumbnail(for: item)
                                .onTapGesture { selectedItem = item }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 20)
                }
            }
        }
        .navigationTitle("浏览")
        .sheet(item: $selectedItem) { item in
            MediaDetailSheet(item: item, browser: browser)
        }
    }

    private func thumbnail(for item: MediaItem) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary)
            WiFiThumbImage(url: item.thumbURL, contentMode: .fill)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            if item.isVideo {
                Image(systemName: "play.circle.fill")
                    .font(.title2).foregroundColor(.white)
            }
        }
        .aspectRatio(3/2, contentMode: .fit)
        .overlay(alignment: .bottomTrailing) {
            Text(item.title)
                .font(.system(size: 8, design: .monospaced))
                .padding(3).foregroundStyle(.white)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                .padding(3)
        }
    }
}

struct MediaDetailSheet: View {
    let item: MediaItem
    @ObservedObject var browser: MediaBrowser
    @EnvironmentObject private var gradeStore: GradeStore
    @Environment(\.dismiss) private var dismiss
    @State private var result = ""

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                WiFiThumbImage(url: item.thumbURL, contentMode: .fit)
                    .frame(maxHeight: 300)
                Text(item.title).font(.headline)
                Button {
                    Task {
                        result = "正在读取原图…"
                        if let img = await browser.loadImage(item) {
                            gradeStore.send(img)
                            dismiss()
                        } else {
                            result = "读取失败：请确认相机还连着热点"
                        }
                    }
                } label: {
                    Label("套用 LUT 调色", systemImage: "camera.filters")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button {
                    Task { result = await browser.download(item) }
                } label: {
                    Label("下载并保存到相册", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(item.isVideo)
                if item.isVideo {
                    Text("视频暂不支持保存到相册（格式限制），可在预览中查看")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !result.isEmpty {
                    Text(result).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
