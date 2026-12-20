import SwiftUI

/// 经 WiFi 直连取图的缩略图：AsyncImage 走系统 URLSession，在「无互联网」热点上会被路由劫持拿不到图，
/// v6 起缩略图也走 WiFiHTTP。v10 起经 browser.loadThumbnail 取图：按原图 EXIF 方向扶正，竖拍不再横着。
struct WiFiThumbImage: View {
    let item: MediaItem
    @ObservedObject var browser: MediaBrowser
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else if item.thumbURL == nil {
                Image(systemName: item.isVideo ? "video.fill" : "photo.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: item.id) {
            guard image == nil else { return }
            image = await browser.loadThumbnail(item)
        }
    }
}

struct MediaBrowserView: View {
    @EnvironmentObject private var camera: LumixCamera
    @EnvironmentObject private var browser: MediaBrowser
    @EnvironmentObject private var liveTransfer: LiveTransferService
    @EnvironmentObject private var photoSaver: PhotoSaver
    @State private var selectedItem: MediaItem?
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var batchStatus = ""
    @State private var batchDownloading = false

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 8)]

    private var allSelected: Bool {
        !browser.items.isEmpty && selectedIDs.count == browser.items.count
    }

    var body: some View {
        VStack(spacing: 0) {
            connectionCard
            HStack {
                Button {
                    Task { await browser.browse() }
                } label: {
                    Label("读取相机存储", systemImage: "arrow.triangle.2.circlepath.camera")
                }
                .glassButton(prominent: true)
                .disabled(browser.isLoading)
                Spacer()
                if browser.isLoading { ProgressView() }
            }
            .padding()

            // 实时上传开关与状态（与「我的」页同一个开关）
            HStack(spacing: 8) {
                Toggle(isOn: Binding(
                    get: { liveTransfer.enabled },
                    set: { liveTransfer.setEnabled($0) }
                )) {
                    Label("实时上传", systemImage: "arrow.up.circle.fill")
                        .font(.subheadline.bold())
                }
                .fixedSize()
                Text(liveTransfer.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
            }
            .padding(.horizontal)
            .padding(.bottom, 8)

            if browser.isDownloading {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(browser.downloadStatus)
                            .font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button("取消下载") { browser.cancelDownload() }
                            .glassButton()
                    }
                    if let progress = browser.downloadProgress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView()
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }

            if !browser.status.isEmpty {
                Text(browser.status)
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }

            if !browser.items.isEmpty {
                HStack {
                    if isSelecting {
                        Button(allSelected ? "取消全选" : "全选") { toggleSelectAll() }
                            .glassButton()
                            .disabled(batchDownloading)
                        Text("已选 \(selectedIDs.count) 张")
                            .font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("下载") { downloadSelected() }
                            .glassButton(prominent: true)
                            .disabled(selectedIDs.isEmpty || batchDownloading)
                        Button("取消") { cancelSelecting() }
                            .glassButton()
                            .disabled(batchDownloading)
                    } else {
                        Text("共 \(browser.items.count) 个文件")
                            .font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("选择") { isSelecting = true }
                            .glassButton()
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }

            if !batchStatus.isEmpty {
                Text(batchStatus)
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }

            if browser.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "camera.on.rectangle").font(.largeTitle).foregroundStyle(.secondary)
                    Text("连接相机 WiFi 后点「读取相机存储」\n即可浏览和下载卡里的 JPG / RAW / 视频\n下载会存入相册「\(photoSaver.albumName)」")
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
                                .onTapGesture {
                                    if isSelecting {
                                        toggleSelection(item)
                                    } else {
                                        selectedItem = item
                                    }
                                }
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

    // MARK: - 多选

    private func toggleSelection(_ item: MediaItem) {
        if selectedIDs.contains(item.id) {
            selectedIDs.remove(item.id)
        } else {
            selectedIDs.insert(item.id)
        }
    }

    private func toggleSelectAll() {
        if allSelected {
            selectedIDs.removeAll()
        } else {
            selectedIDs = Set(browser.items.map(\.id))
        }
    }

    private func cancelSelecting() {
        isSelecting = false
        selectedIDs.removeAll()
        batchStatus = ""
    }

    private func downloadSelected() {
        let targets = browser.items.filter { selectedIDs.contains($0.id) }
        guard !targets.isEmpty else {
            batchStatus = "请先选照片"
            return
        }
        Task {
            batchDownloading = true
            batchStatus = await browser.downloadBatch(targets)
            batchDownloading = false
        }
    }

    private func selectionBadge(selected: Bool) -> some View {
        ZStack {
            Circle().fill(.ultraThinMaterial).frame(width: 26, height: 26)
            Circle().fill(selected ? Color.orange.opacity(0.80) : Color.clear).frame(width: 26, height: 26)
            Circle().stroke(Color.white.opacity(0.65), lineWidth: 1).frame(width: 26, height: 26)
            if selected {
                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundColor(.white)
            }
        }
        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
    }

    private func thumbnail(for item: MediaItem) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.quaternary)
            WiFiThumbImage(item: item, browser: browser, contentMode: .fill)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            if item.isVideo {
                Image(systemName: "play.circle.fill")
                    .font(.title2).foregroundColor(.white)
            }
            if item.isRAW {
                Text("RAW")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .foregroundStyle(.white)
                    .background(Color.orange.opacity(0.82), in: RoundedRectangle(cornerRadius: 4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(4)
            }
        }
        .aspectRatio(3/2, contentMode: .fit)
        .overlay(alignment: .topLeading) {
            if isSelecting {
                selectionBadge(selected: selectedIDs.contains(item.id))
                    .padding(6)
            }
        }
        .overlay {
            if isSelecting && selectedIDs.contains(item.id) {
                RoundedRectangle(cornerRadius: 8).stroke(.orange, lineWidth: 3)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Text(item.sizeText.isEmpty ? item.title : "\(item.title) · \(item.sizeText)")
                .font(.system(size: 8, design: .monospaced))
                .padding(3).foregroundStyle(.white)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                .padding(3)
        }
    }
}

/// 相机连接入口：连接/断开、状态、相机屏确认提示
private extension MediaBrowserView {
    var connectionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(camera.connected ? Color.green : Color.gray)
                    .frame(width: 9, height: 9)
                Text(camera.connected ? "已连接相机"
                     : (camera.reconnecting ? "断线自动重连中（第 \(camera.reconnectAttempt)/5 次）…" : "未连接相机"))
                    .font(.subheadline.bold())
                Spacer()
                Button(camera.reconnecting ? "取消重连"
                       : (camera.busy ? "连接中…" : (camera.connected ? "断开" : "连接相机"))) {
                    Task {
                        if camera.connected || camera.reconnecting {
                            await camera.disconnect()
                        } else {
                            await camera.connect()
                        }
                    }
                }
                .glassButton(prominent: !camera.connected)
                .disabled(camera.busy && !camera.reconnecting)
            }
            HStack(spacing: 6) {
                Image(systemName: camera.wifiReady ? "wifi" : "wifi.slash")
                    .foregroundStyle(camera.wifiReady ? .green : .red)
                Text(camera.wifiReady ? "手机已连相机热点"
                     : "手机未连接相机热点：设置 → WLAN → 选 GX9-XXXXXX")
                    .font(.caption)
                    .foregroundStyle(camera.wifiReady ? .green : .red)
            }
            if camera.approvalWaiting {
                Text("⏳ 请在相机屏幕上按「是」确认连接")
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal)
        .padding(.top, 12)
    }
}

struct MediaDetailSheet: View {
    let item: MediaItem
    @ObservedObject var browser: MediaBrowser
    @State private var previewImage: UIImage?
    @Environment(\.dismiss) private var dismiss
    @State private var result = ""

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                if let previewImage {
                    Image(uiImage: previewImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 300)
                } else {
                    WiFiThumbImage(item: item, browser: browser, contentMode: .fit)
                        .frame(maxHeight: 300)
                }
                Text(item.fileName).font(.headline)
                if item.isRAW {
                    Text("RAW 原文件\(item.sizeText.isEmpty ? "" : " · \(item.sizeText)")，下载将原样存入指定相册；预览会尝试解码，解不了请看同名 JPG")
                        .font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if item.isVideo {
                    Text("视频\(item.sizeText.isEmpty ? "" : " · \(item.sizeText)")，流式下载后存入指定相册")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !item.isVideo && previewImage == nil {
                Button {
                    Task {
                        result = item.isRAW ? "正在读取并解码 RAW…" : "正在读取原图…"
                        if let img = await browser.loadPreviewImage(item) {
                            previewImage = img
                            result = ""
                        } else {
                            result = item.isRAW
                                ? "RAW 解码失败（iOS 可能不支持 GX9 的 RW2）：仍可下载原文件存相册"
                                : "读取失败：请确认相机还连着热点"
                        }
                    }
                } label: {
                    Label("预览原图", systemImage: "photo")
                        .frame(maxWidth: .infinity)
                }
                .glassButton()
                }
                Button {
                    Task { result = await browser.download(item) }
                } label: {
                    Label("下载并保存到相册", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true)
                .disabled(browser.isDownloading)
                if browser.isDownloading {
                    if let progress = browser.downloadProgress {
                        ProgressView(value: progress)
                    }
                    Text(browser.downloadStatus)
                        .font(.caption).foregroundStyle(.secondary)
                    Button("取消下载") { browser.cancelDownload() }
                        .glassButton()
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
                        .glassButton()
                }
            }
        }
    }
}
