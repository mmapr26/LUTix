import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct GradeView: View {
    @EnvironmentObject private var gradeStore: GradeStore
    @EnvironmentObject private var lutLibrary: LUTLibraryStore

    @State private var pickerItem: PhotosPickerItem?
    @State private var showPhotoFileImporter = false
    @State private var showLUTFileImporter = false
    @State private var lutToDelete: LibraryLUT?
    @State private var lutCategory: LUTCategory = .all
    @State private var activeLUTID: String?

    @State private var photo: UIImage?
    @State private var graded: UIImage?
    @State private var lut: CubeLUT?
    @State private var intensity: Double = 1.0
    @State private var showOriginal = false
    @State private var message: String?
    @State private var renderTask: Task<Void, Never>?
    @State private var renderSeq = 0
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var previewSize: CGSize = .zero

    var body: some View {
        VStack(spacing: 14) {
            previewArea

            if photo != nil {
                zoomControls
            }

            lutLibrarySection

            if let lut = lut {
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "wand.and.stars")
                            .foregroundColor(.orange)
                        Text(lut.name).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Text("\(Int(intensity * 100))%").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Slider(value: $intensity, in: 0...1)
                        .onChange(of: intensity) { _ in scheduleRender() }
                }
                .padding(10)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            } else {
                Button {
                    showLUTFileImporter = true
                } label: {
                    Label("导入 .cube LUT", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true)
            }

            HStack(spacing: 10) {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("相册", systemImage: "photo")
                }
                Button {
                    showPhotoFileImporter = true
                } label: {
                    Label("文件 / SD卡", systemImage: "externaldrive")
                }
                Button {
                    showLUTFileImporter = true
                } label: {
                    Label(lut == nil ? "LUT" : "换 LUT", systemImage: "wand.and.stars")
                }
                Spacer()
                Button {
                    saveToAlbum()
                } label: {
                    Label("保存", systemImage: "square.and.arrow.down")
                }
                .glassButton(prominent: true)
                .disabled(graded == nil)
            }
            .glassButton()

            if let message = message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .background(Color(.systemGroupedBackground))
        .navigationTitle("LUT 调色")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: pickerItem) { newItem in
            guard let item = newItem else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    let img = UIImage(data: data) ?? RawDecoder.decode(data: data)
                    if let img {
                        photo = img
                        message = nil
                        scheduleRender()
                    } else {
                        message = "照片读取失败（RAW 可能不被 iOS 支持，请用同名 JPG 调色）"
                    }
                } else {
                    message = "照片读取失败"
                }
            }
        }
        .onChange(of: gradeStore.incomingToken) { _ in
            // 浏览页「套用 LUT」递过来的原图：直接载入并渲染
            if let img = gradeStore.incomingPhoto {
                photo = img
                message = nil
                scheduleRender()
            }
        }
        .fileImporter(isPresented: $showPhotoFileImporter,
                      allowedContentTypes: [.image, .rawImage, UTType(filenameExtension: "rw2") ?? .data]) { result in
            switch result {
            case .success(let url):
                loadPhoto(from: url)
            case .failure(let error):
                message = error.localizedDescription
            }
        }
        .fileImporter(isPresented: $showLUTFileImporter,
                      allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data]) { result in
            switch result {
            case .success(let url):
                loadLUT(from: url)
            case .failure(let error):
                message = error.localizedDescription
            }
        }
        .alert(item: $lutToDelete) { item in
            Alert(
                title: Text("删除 LUT「\(item.name)」？"),
                message: Text("将从 LUT 库中移除该文件，此操作不可恢复。"),
                primaryButton: .destructive(Text("删除")) {
                    lutLibrary.remove(item)
                    if activeLUTID == item.id {
                        lut = nil
                        activeLUTID = nil
                        scheduleRender()
                    }
                },
                secondaryButton: .cancel()
            )
        }
        .onAppear { lutLibrary.ensurePreviews() }
    }

    // MARK: - LUT 库

    private var lutLibrarySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("LUT 库")
                    .font(.subheadline.bold())
                Text("\(lutLibrary.allLUTs.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                // 备份：把自己上传的 LUT 一次全导出去存到「文件」App，
                // 万一删 App 重装，装好再导入就回来了
                if !lutLibrary.exportURLs.isEmpty {
                    ShareLink(items: lutLibrary.exportURLs) {
                        Label("备份", systemImage: "square.and.arrow.up")
                            .font(.footnote)
                    }
                    .glassButton()
                }
                Button {
                    showLUTFileImporter = true
                } label: {
                    Label("导入", systemImage: "plus")
                        .font(.footnote)
                }
                .glassButton()
            }

            // 分类筛选
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LUTCategory.allCases, id: \.self) { cat in
                        let isActive = lutCategory == cat
                        Button {
                            lutCategory = cat
                        } label: {
                            Text(cat.rawValue)
                                .font(.footnote)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .glassCapsule(tint: isActive ? Color.orange : nil)
                                .foregroundColor(isActive ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 网格：每张卡是真实预览（LUT 套在测试图上的效果）+ 名字 + 风格说明
            let items = lutLibrary.allLUTs.filter { lutCategory == .all || $0.category == lutCategory }
            if items.isEmpty {
                Text(lutCategory == .mine ? "还没有上传的 LUT，点右上角「导入」" : "这个分类下还没有 LUT")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(items) { item in
                        lutCard(item)
                    }
                }
            }
        }
    }

    private func lutCard(_ item: LibraryLUT) -> some View {
        let isActive = activeLUTID == item.id
        return Button {
            applyLibraryLUT(item)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    if let preview = lutLibrary.previews[item.id] {
                        Image(uiImage: preview)
                            .resizable()
                            .aspectRatio(16 / 10, contentMode: .fill)
                            .frame(height: 64)
                            .clipped()
                    } else {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.gray.opacity(0.15))
                            .frame(height: 64)
                    }
                    if isActive {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.orange)
                            .background(Color.white, in: Circle())
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                HStack(spacing: 4) {
                    Text(item.name)
                        .font(.footnote.bold())
                        .lineLimit(1)
                    Spacer()
                    Text(item.isBuiltin ? "内置" : "我的")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .glassCapsule(tint: item.isBuiltin ? Color.gray : Color.orange)
                        .foregroundColor(item.isBuiltin ? .secondary : .orange)
                }
                Text(item.tagline)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(8)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isActive ? Color.orange : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
        .onLongPressGesture {
            // 只有自己上传的能长按删除，内置预设删不掉
            if !item.isBuiltin {
                lutToDelete = item
            }
        }
    }

    /// 从库里取 LUT 直接应用到当前照片；没照片时只选 LUT，等照片载入后自动用这个 LUT
    private func applyLibraryLUT(_ item: LibraryLUT) {
        guard let loaded = lutLibrary.loadLUT(item) else {
            message = "LUT 读取失败：\(item.name)"
            return
        }
        lut = loaded
        activeLUTID = item.id
        intensity = 1.0
        message = "已应用「\(item.name)」"
        scheduleRender()
    }

    // MARK: - 预览

    private var previewArea: some View {
        GeometryReader { geo in
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(.quaternary)
                if let base = photo {
                    let display = showOriginal ? base : (graded ?? base)
                    Image(uiImage: display)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .scaleEffect(scale)
                        .offset(offset)
                        .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 60,
                                            pressing: { pressing in showOriginal = pressing },
                                            perform: {})
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    showOriginal = false
                                    scale = min(max(lastScale * value, 1), 4)
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                    clampOffset()
                                }
                        )
                        .simultaneousGesture(
                            DragGesture()
                                .onChanged { value in
                                    showOriginal = false
                                    offset = clampedOffset(CGSize(width: lastOffset.width + value.translation.width,
                                                                  height: lastOffset.height + value.translation.height))
                                }
                                .onEnded { _ in
                                    lastOffset = offset
                                    clampOffset()
                                }
                        )
                        .onTapGesture(count: 2) { resetZoom() }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.badge.plus").font(.largeTitle).foregroundStyle(.secondary)
                        Text("从相册选图，或插上读卡器从「文件 / SD卡」直接读卡里的照片")
                            .font(.footnote).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center).padding(.horizontal)
                    }
                }
            }
            .overlay(alignment: .top) {
                if showOriginal {
                    Text("原图").font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .glassCapsule(dark: true)
                        .foregroundColor(.white).padding(.top, 8)
                }
            }
            .onAppear { previewSize = geo.size }
            .onChange(of: geo.size) { previewSize = $0 }
        }
        .frame(maxHeight: 420)
    }

    // MARK: - 放大 / 裁切

    private var canCrop: Bool {
        scale > 1.001 || abs(offset.width) > 1 || abs(offset.height) > 1
    }

    private var zoomControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button { zoomBy(-0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                    .glassButton()
                    .disabled(scale <= 1.001)
                Text("\(Int(scale * 100))%")
                    .font(.footnote.monospacedDigit())
                    .frame(minWidth: 44)
                    .onTapGesture { resetZoom() }
                Button { zoomBy(0.5) } label: { Image(systemName: "plus.magnifyingglass") }
                    .glassButton()
                    .disabled(scale >= 3.999)
                Spacer()
                Button("裁切为当前画面") { cropToVisible() }
                    .glassButton(prominent: true)
                    .disabled(!canCrop)
            }
            Text("双指捏合放大，拖动平移，双击还原；放大后点「裁切」只保留当前画面")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var displayImageSize: CGSize? {
        (graded ?? photo)?.size
    }

    private func maxOffset() -> CGSize {
        guard let imgSize = displayImageSize, previewSize.width > 0 else { return .zero }
        let fit = min(previewSize.width / imgSize.width, previewSize.height / imgSize.height)
        let dispW = imgSize.width * fit, dispH = imgSize.height * fit
        return CGSize(
            width: max(0, (dispW * scale - previewSize.width) / 2),
            height: max(0, (dispH * scale - previewSize.height) / 2)
        )
    }

    private func clampedOffset(_ value: CGSize) -> CGSize {
        let m = maxOffset()
        return CGSize(
            width: min(max(value.width, -m.width), m.width),
            height: min(max(value.height, -m.height), m.height)
        )
    }

    private func clampOffset() {
        offset = clampedOffset(offset)
        lastOffset = offset
    }

    private func resetZoom() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
    }

    private func zoomBy(_ delta: CGFloat) {
        scale = min(max(scale + delta, 1), 4)
        lastScale = scale
        clampOffset()
    }

    /// 按当前画面裁切原图：只保留预览框里看得见的那部分，裁完重新套 LUT
    private func cropToVisible() {
        guard let src = photo?.normalized(), let cg = src.cgImage else { return }
        let imgW = src.size.width, imgH = src.size.height
        guard imgW > 0, imgH > 0, previewSize.width > 0, previewSize.height > 0 else { return }
        let fit = min(previewSize.width / imgW, previewSize.height / imgH)
        let dispW = imgW * fit, dispH = imgH * fit
        let cx = previewSize.width / 2 + offset.width
        let cy = previewSize.height / 2 + offset.height
        let halfW = dispW * scale / 2, halfH = dispH * scale / 2
        let vx0 = max(0, cx - halfW), vx1 = min(previewSize.width, cx + halfW)
        let vy0 = max(0, cy - halfH), vy1 = min(previewSize.height, cy + halfH)
        guard vx1 > vx0, vy1 > vy0 else { return }
        let px = CGFloat(cg.width) / imgW
        let rect = CGRect(
            x: (vx0 - (cx - halfW)) / (dispW * scale) * imgW * px,
            y: (vy0 - (cy - halfH)) / (dispH * scale) * imgH * px,
            width: (vx1 - vx0) / (dispW * scale) * imgW * px,
            height: (vy1 - vy0) / (dispH * scale) * imgH * px
        ).integral
        guard let cropped = cg.cropping(to: rect) else { return }
        photo = UIImage(cgImage: cropped, scale: src.scale, orientation: .up)
        graded = nil
        resetZoom()
        scheduleRender()
    }

    // MARK: - 加载

    private func loadPhoto(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.lowercased()
        if ext == "rw2" || ext == "raw" {
            // v13：尝试解码 RAW 调色；解不了明确提示，不影响原文件下载存相册
            message = "正在解码 RAW…"
            Task {
                let data = try? Data(contentsOf: url)
                let img = await Task.detached(priority: .userInitiated) {
                    data.flatMap { RawDecoder.decode(data: $0) }
                }.value
                if let img {
                    photo = img
                    message = "RAW 已解码，可套 LUT 调色"
                    scheduleRender()
                } else {
                    message = "RAW 解码失败（iOS 可能不支持 GX9 的 RW2）：请用相机直出 JPG，或设为 RAW+JPG 后取 JPG 调色"
                }
            }
            return
        }
        if let img = UIImage(contentsOfFile: url.path) {
            photo = img
            message = nil
            scheduleRender()
        } else {
            message = "无法读取该图片文件"
        }
    }

    private func loadLUT(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            lut = try CubeLUT.load(data: data, name: url.deletingPathExtension().lastPathComponent)
            intensity = 1.0
            scheduleRender()
            // 顺手存进 LUT 库，下次直接从库里点选，不用重复上传；导完直接应用
            if let saved = lutLibrary.add(from: url) {
                activeLUTID = saved.id
                message = "已导入并应用「\(saved.name)」"
                lutLibrary.ensurePreviews()
            }
        } catch {
            message = "LUT 导入失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 渲染（带防抖）

    /// 渲染串行化：滑杆一拖会连发几十次渲染，并发跑会同时占几份全分辨率内存还互相抢，
    /// 之前就是这么闪退的；一次只跑一个，取消的直接丢掉，只用最新一次的结果
    private actor RenderQueue {
        func run(_ work: @escaping () -> UIImage?) throws -> UIImage? {
            try Task.checkCancellation()
            return work()
        }
    }
    private static let renderQueue = RenderQueue()

    private func scheduleRender() {
        renderSeq += 1
        let seq = renderSeq
        renderTask?.cancel()
        guard let src = photo else { graded = nil; return }
        let l = lut
        let k = intensity
        renderTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            if Task.isCancelled { return }
            let result = try? await Self.renderQueue.run {
                ImageRenderer.gradedImage(source: src, lut: l, intensity: k)
            }
            if let result = result, !Task.isCancelled, seq == renderSeq {
                graded = result
            }
        }
    }

    // MARK: - 保存（全分辨率）

    private func saveToAlbum() {
        guard let src = photo else { return }
        let l = lut
        let k = intensity
        Task {
            let full = await Task.detached(priority: .userInitiated) {
                ImageRenderer.gradedImage(source: src, lut: l, intensity: k, maxPixel: 10000)
            }.value
            let img = full ?? src
            let result = await PhotoSaver.shared.saveGradedImage(img)
            message = result.message
        }
    }
}
