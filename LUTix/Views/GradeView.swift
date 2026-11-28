import SwiftUI
import PhotosUI
import Photos
import UniformTypeIdentifiers

struct GradeView: View {
    @EnvironmentObject private var gradeStore: GradeStore

    @State private var pickerItem: PhotosPickerItem?
    @State private var showPhotoFileImporter = false
    @State private var showLUTFileImporter = false

    @State private var photo: UIImage?
    @State private var graded: UIImage?
    @State private var lut: CubeLUT?
    @State private var intensity: Double = 1.0
    @State private var showOriginal = false
    @State private var message: String?
    @State private var renderTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 14) {
            previewArea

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
                .buttonStyle(.borderedProminent)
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
                .buttonStyle(.borderedProminent)
                .disabled(graded == nil)
            }
            .buttonStyle(.bordered)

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
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    photo = img
                    message = nil
                    scheduleRender()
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
        .fileImporter(isPresented: $showPhotoFileImporter, allowedContentTypes: [.image]) { result in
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
    }

    // MARK: - 预览

    private var previewArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(.quaternary)
            if let base = photo {
                let display = showOriginal ? base : (graded ?? base)
                Image(uiImage: display)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 60,
                                        pressing: { pressing in showOriginal = pressing },
                                        perform: {})
                    .overlay(alignment: .top) {
                        if showOriginal {
                            Text("原图").font(.caption.bold())
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(.black.opacity(0.6), in: Capsule())
                                .foregroundColor(.white).padding(.top, 8)
                        }
                    }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.plus").font(.largeTitle).foregroundStyle(.secondary)
                    Text("从相册选图，或插上读卡器从「文件 / SD卡」直接读卡里的照片")
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(.horizontal)
                }
            }
        }
        .frame(maxHeight: 420)
    }

    // MARK: - 加载

    private func loadPhoto(from url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "rw2" || ext == "raw" {
            message = "暂不支持 RAW（.RW2）。请用相机直出 JPG，或设为 RAW+JPG 后取 JPG。"
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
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
        } catch {
            message = "LUT 导入失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 渲染（带防抖）

    private func scheduleRender() {
        renderTask?.cancel()
        guard let src = photo else { graded = nil; return }
        let l = lut
        let k = intensity
        renderTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            if Task.isCancelled { return }
            let result = await Task.detached(priority: .userInitiated) {
                ImageRenderer.gradedImage(source: src, lut: l, intensity: k)
            }.value
            if !Task.isCancelled { graded = result }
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
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAsset(from: img)
                }
                message = "已保存到相册"
            } catch {
                message = "保存失败：\(error.localizedDescription)"
            }
        }
    }
}
