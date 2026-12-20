import Foundation
import Photos
import UIKit

/// v13：所有保存入口的统一出口（单张/批量下载、实时上传、单张套 LUT 导出、视频、RAW）。
///
/// 指定相册：默认相册名「GX9」，用户可在「我的」页选择已有相册或新建；
/// 选择以 localIdentifier + 名称持久化在 UserDefaults，重启/覆盖安装不丢。
///
/// 权限降级（绝不丢图）：存入指定相册需要 readWrite 完整授权；
/// 只有「仅添加」/受限授权时，照片先存「最近项目」并在结果文案里明确说明；
/// 连添加权限都没有时，文件兜底存进 App 的 Documents/LUTixDownloads 并告知路径。
@MainActor
final class PhotoSaver: ObservableObject {
    static let shared = PhotoSaver()

    struct SaveResult {
        let message: String
        /// true = 已进指定相册；false = 降级存了「最近项目」或 App 文件夹
        let savedToAlbum: Bool
    }

    struct AlbumInfo: Identifiable, Hashable {
        let id: String          // PHAssetCollection.localIdentifier
        let name: String
    }

    @Published private(set) var albumName: String
    @Published private(set) var albumID: String?
    @Published private(set) var authStatusText = ""

    private enum Keys {
        static let albumID = "lutix.album.localIdentifier"
        static let albumName = "lutix.album.name"
    }

    private init() {
        let d = UserDefaults.standard
        albumName = d.string(forKey: Keys.albumName) ?? "GX9"
        albumID = d.string(forKey: Keys.albumID)
        refreshAuthText()
    }

    // MARK: - 相册选择（「我的」页用）

    func selectAlbum(id: String?, name: String) {
        albumID = id
        albumName = name
        let d = UserDefaults.standard
        d.set(name, forKey: Keys.albumName)
        if let id { d.set(id, forKey: Keys.albumID) } else { d.removeObject(forKey: Keys.albumID) }
    }

    /// 列出已有相册（需要 readWrite 授权；未授权时先请求）
    func listAlbums() async -> [AlbumInfo] {
        let status = await requestReadWrite()
        refreshAuthText()
        guard status == .authorized || status == .limited else { return [] }
        var result: [AlbumInfo] = []
        let collections = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        collections.enumerateObjects { collection, _, _ in
            if let title = collection.localizedTitle, !title.isEmpty {
                result.append(AlbumInfo(id: collection.localIdentifier, name: title))
            }
        }
        return result.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    /// 新建相册并设为指定相册；失败返回说明文案
    func createAlbum(name: String) async -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "相册名不能为空" }
        let status = await requestReadWrite()
        refreshAuthText()
        guard status == .authorized else {
            return "需要完整的照片权限才能新建相册，请到 设置 → 隐私与安全性 → 照片 里给 LUTix 选「所有照片」"
        }
        if let existing = fetchAlbumByTitle(trimmed) {
            selectAlbum(id: existing.localIdentifier, name: trimmed)
            return "相册「\(trimmed)」已存在，已设为保存相册"
        }
        do {
            var placeholderID: String?
            try await PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: trimmed)
                placeholderID = req.placeholderForCreatedAssetCollection.localIdentifier
            }
            selectAlbum(id: placeholderID, name: trimmed)
            return "已新建相册「\(trimmed)」并设为保存相册"
        } catch {
            return "新建相册失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 保存（统一入口）

    /// 保存 JPEG/PNG 等图片 Data（原始字节，不重编码，保 EXIF）
    func savePhotoData(_ data: Data, filename: String) async -> SaveResult {
        await save(resourceType: .photo, data: data, fileURL: nil, filename: filename)
    }

    /// 保存已下载到临时文件的照片/RAW 原文件（保原文件名与 EXIF）
    func savePhotoFile(_ fileURL: URL, filename: String) async -> SaveResult {
        await save(resourceType: .photo, data: nil, fileURL: fileURL, filename: filename)
    }

    /// 保存视频文件（mp4/mov）
    func saveVideoFile(_ fileURL: URL, filename: String) async -> SaveResult {
        await save(resourceType: .video, data: nil, fileURL: fileURL, filename: filename)
    }

    /// 调色导出：UIImage 编码为 JPEG Data 后走统一入口
    func saveGradedImage(_ image: UIImage) async -> SaveResult {
        guard let data = image.jpegData(compressionQuality: 0.95) else {
            return SaveResult(message: "保存失败：图片编码失败", savedToAlbum: false)
        }
        let stamp = Self.fileStamp()
        return await savePhotoData(data, filename: "LUTix-\(stamp).jpg")
    }

    private func save(resourceType: PHAssetResourceType, data: Data?, fileURL: URL?, filename: String) async -> SaveResult {
        let status = await requestReadWrite()
        refreshAuthText()

        // 1) 有完整授权：尝试进指定相册（相册不存在就按名创建）
        if status == .authorized, let album = await resolveAlbum() {
            do {
                try await performSave(resourceType: resourceType, data: data, fileURL: fileURL,
                                      filename: filename, album: album)
                return SaveResult(message: "已保存到相册「\(albumName)」：\(filename)", savedToAlbum: true)
            } catch {
                // 进相册失败不丢图：落到下面存「最近项目」
            }
        }

        // 2) 降级存「最近项目」：完整/受限/仅添加授权都可以
        let addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .authorized || status == .limited || addStatus == .authorized {
            do {
                try await performSave(resourceType: resourceType, data: data, fileURL: fileURL,
                                      filename: filename, album: nil)
                if status == .authorized {
                    return SaveResult(message: "已保存到「最近项目」（相册「\(albumName)」暂时不可用）：\(filename)",
                                      savedToAlbum: false)
                }
                return SaveResult(message: "已保存到「最近项目」：\(filename)。照片权限不是「所有照片」，暂时进不了指定相册「\(albumName)」，可在 设置 → 隐私与安全性 → 照片 里改",
                                  savedToAlbum: false)
            } catch {
                // 系统拒绝该资源（例如 RW2 不被相册支持）：落到文件兜底
                if let kept = keepInAppFolder(data: data, fileURL: fileURL, filename: filename) {
                    return SaveResult(message: "相册不接受该文件（\(error.localizedDescription)），原文件已存到 App 文件夹 LUTixDownloads/\(kept)，可在「文件」App 里取",
                                      savedToAlbum: false)
                }
                return SaveResult(message: "保存失败：\(error.localizedDescription)", savedToAlbum: false)
            }
        }

        // 3) 没有任何照片权限：请求一次「仅添加」，还不行就存 App 文件夹
        let requested = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        if requested == .authorized {
            do {
                try await performSave(resourceType: resourceType, data: data, fileURL: fileURL,
                                      filename: filename, album: nil)
                return SaveResult(message: "已保存到「最近项目」：\(filename)。给 LUTix「所有照片」权限后才能存入指定相册「\(albumName)」",
                                  savedToAlbum: false)
            } catch {
                if let kept = keepInAppFolder(data: data, fileURL: fileURL, filename: filename) {
                    return SaveResult(message: "保存到相册失败（\(error.localizedDescription)），原文件已存到 App 文件夹 LUTixDownloads/\(kept)",
                                      savedToAlbum: false)
                }
                return SaveResult(message: "保存失败：\(error.localizedDescription)", savedToAlbum: false)
            }
        }
        if let kept = keepInAppFolder(data: data, fileURL: fileURL, filename: filename) {
            return SaveResult(message: "没有照片权限，原文件已存到 App 文件夹 LUTixDownloads/\(kept)，可在「文件」App 里取；授权后可存入相册「\(albumName)」",
                              savedToAlbum: false)
        }
        return SaveResult(message: "保存失败：没有照片权限，请到 设置 → 隐私与安全性 → 照片 里给 LUTix 授权",
                          savedToAlbum: false)
    }

    private func performSave(resourceType: PHAssetResourceType, data: Data?, fileURL: URL?,
                             filename: String, album: PHAssetCollection?) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = filename
            options.shouldMoveFile = false
            if let data {
                request.addResource(with: resourceType, data: data, options: options)
            } else if let fileURL {
                request.addResource(with: resourceType, fileURL: fileURL, options: options)
            }
            if let album, let placeholder = request.placeholderForCreatedAsset,
               let change = PHAssetCollectionChangeRequest(for: album) {
                change.addAssets([placeholder] as NSArray)
            }
        }
    }

    // MARK: - 相册解析

    /// 按持久化的 localIdentifier 找相册；找不到按名称找；再找不到按名称新建
    private func resolveAlbum() async -> PHAssetCollection? {
        if let albumID {
            let found = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil)
            if let collection = found.firstObject {
                if let title = collection.localizedTitle, title != albumName {
                    selectAlbum(id: collection.localIdentifier, name: title)
                }
                return collection
            }
        }
        if let byTitle = fetchAlbumByTitle(albumName) {
            selectAlbum(id: byTitle.localIdentifier, name: albumName)
            return byTitle
        }
        do {
            var placeholderID: String?
            try await PHPhotoLibrary.shared().performChanges { [albumName] in
                let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumName)
                placeholderID = req.placeholderForCreatedAssetCollection.localIdentifier
            }
            if let placeholderID {
                selectAlbum(id: placeholderID, name: albumName)
                return PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [placeholderID], options: nil).firstObject
            }
        } catch {
            return nil
        }
        return nil
    }

    private func fetchAlbumByTitle(_ title: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle == %@", title)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options).firstObject
    }

    // MARK: - 权限与兜底

    @discardableResult
    func requestReadWrite() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current == .notDetermined {
            return await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        return current
    }

    func refreshAuthText() {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized:
            authStatusText = "照片权限：所有照片（可存入指定相册）"
        case .limited:
            authStatusText = "照片权限：选定的照片（进不了指定相册，会先存「最近项目」）"
        case .denied, .restricted:
            authStatusText = "照片权限：未授权（保存会兜底到 App 文件夹）"
        case .notDetermined:
            authStatusText = "照片权限：尚未询问，第一次保存时会弹窗"
        @unknown default:
            authStatusText = "照片权限：未知状态"
        }
    }

    /// 兜底：把原文件留到 Documents/LUTixDownloads，返回文件名
    private func keepInAppFolder(data: Data?, fileURL: URL?, filename: String) -> String? {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let dir = docs.appendingPathComponent("LUTixDownloads", isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var dest = dir.appendingPathComponent(filename)
            if fm.fileExists(atPath: dest.path) {
                let base = dest.deletingPathExtension().lastPathComponent
                let ext = dest.pathExtension
                dest = dir.appendingPathComponent(ext.isEmpty ? "\(base)-\(Self.fileStamp())" : "\(base)-\(Self.fileStamp()).\(ext)")
            }
            if let data {
                try data.write(to: dest)
            } else if let fileURL {
                try fm.copyItem(at: fileURL, to: dest)
            } else {
                return nil
            }
            return dest.lastPathComponent
        } catch {
            return nil
        }
    }

    private static func fileStamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}
