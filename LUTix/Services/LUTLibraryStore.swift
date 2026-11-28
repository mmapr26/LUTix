import Foundation
import UIKit

/// LUT 分类（用于库里的筛选）
enum LUTCategory: String, CaseIterable, Codable {
    case all = "全部"
    case landscape = "风景"
    case portrait = "人像"
    case creative = "创意"
    case mine = "我的上传"
}

/// 库里的一条 LUT（内置预设 + 用户上传统一成一个模型）
struct LibraryLUT: Identifiable {
    let id: String
    let name: String
    let tagline: String
    let category: LUTCategory
    let isBuiltin: Bool
    let fileName: String
}

/// 库里保存的一条用户 LUT 记录（文件存在 Documents/LUTLibrary/ 下，元数据存在同目录 library.json）
struct SavedLUT: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let fileName: String
    let dateAdded: Date
}

/// LUT 库：内置预设 + 用户上传
///
/// 持久化分两层，更新不丢 LUT：
/// - 内置预设：打进安装包的 .cube（LUTix/Presets/），随 App 走，删 App 重装也在，永不丢失。
/// - 用户上传：存在 App 的 Documents/LUTLibrary/，覆盖安装（不用先删 App）就不会丢；
///   若先删 App 再装，Documents 会被清空，所以库里加了「备份」导出，删之前先把 .cube 存到「文件」App，
///   装好再导入即可。
@MainActor
final class LUTLibraryStore: ObservableObject {
    /// 内置预设目录（风格参考富士 / 理光 / 柯达经典胶片色调的致敬近似，非原厂 LUT）
    static let builtins: [LibraryLUT] = [
        LibraryLUT(id: "preset-velvia", name: "Velvia 鲜艳", tagline: "富士 · 鲜艳浓郁，蓝绿浓烈", category: .landscape, isBuiltin: true, fileName: "Velvia.cube"),
        LibraryLUT(id: "preset-kodachrome", name: "Kodachrome 经典", tagline: "柯达 · 暖调浓郁，经典幻灯片", category: .landscape, isBuiltin: true, fileName: "Kodachrome.cube"),
        LibraryLUT(id: "preset-ektar", name: "Ektar 绚丽", tagline: "柯达 · 高饱和，冷调阴影", category: .landscape, isBuiltin: true, fileName: "Ektar.cube"),
        LibraryLUT(id: "preset-classicchrome", name: "Classic Chrome 胶片", tagline: "富士 · 低饱和，温润克制", category: .landscape, isBuiltin: true, fileName: "ClassicChrome.cube"),
        LibraryLUT(id: "preset-portra", name: "Portra 柔肤", tagline: "柯达 · 暖调肤色，柔和细腻", category: .portrait, isBuiltin: true, fileName: "Portra.cube"),
        LibraryLUT(id: "preset-astia", name: "Astia 柔和", tagline: "富士 · 清透自然，肤色干净", category: .portrait, isBuiltin: true, fileName: "Astia.cube"),
        LibraryLUT(id: "preset-gold", name: "Gold 暖金", tagline: "柯达 · 暖金色调，阳光感", category: .portrait, isBuiltin: true, fileName: "Gold.cube"),
        LibraryLUT(id: "preset-acros", name: "Acros 黑白", tagline: "富士 · 细腻黑白，影调丰富", category: .creative, isBuiltin: true, fileName: "Acros.cube"),
        LibraryLUT(id: "preset-bleachbypass", name: "Bleach Bypass 漂白", tagline: "理光 · 低饱和，银盐质感", category: .creative, isBuiltin: true, fileName: "BleachBypass.cube"),
        LibraryLUT(id: "preset-positivefilm", name: "Positive Film 正片", tagline: "理光 · 高反差，浓烈正片", category: .creative, isBuiltin: true, fileName: "PositiveFilm.cube"),
    ]

    @Published private(set) var userLUTs: [SavedLUT] = []
    @Published private(set) var previews: [String: UIImage] = [:]

    /// 全部 LUT：内置预设在前（只保留包里确实能读到的），用户上传在后（按加入时间倒序）
    var allLUTs: [LibraryLUT] {
        let available = Self.builtins.filter { builtinURL(fileName: $0.fileName) != nil }
        let mine = userLUTs.map {
            LibraryLUT(id: $0.id.uuidString, name: $0.name, tagline: "我的上传", category: .mine, isBuiltin: false, fileName: $0.fileName)
        }
        return available + mine
    }

    /// 用户上传的 .cube 文件地址（供「备份」分享用，一次全导出去存到「文件」App）
    var exportURLs: [URL] {
        userLUTs.map { directory.appendingPathComponent($0.fileName) }
    }

    private let directory: URL
    private let metaURL: URL
    private var lutCache: [String: CubeLUT] = [:]

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directory = docs.appendingPathComponent("LUTLibrary", isDirectory: true)
        metaURL = directory.appendingPathComponent("library.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: metaURL),
              let items = try? JSONDecoder().decode([SavedLUT].self, from: data) else { return }
        // 只保留文件还在的记录
        userLUTs = items.filter { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.fileName).path) }
    }

    private func saveMeta() {
        guard let data = try? JSONEncoder().encode(userLUTs) else { return }
        try? data.write(to: metaURL, options: .atomic)
    }

    /// 读出一条 LUT 直接用：内置的从安装包里读，用户上传的从 Documents 读；读不到返回 nil（该条不显示）
    func loadLUT(_ item: LibraryLUT) -> CubeLUT? {
        if let cached = lutCache[item.id] { return cached }
        let lut: CubeLUT?
        if item.isBuiltin {
            guard let url = builtinURL(fileName: item.fileName),
                  let data = try? Data(contentsOf: url) else { return nil }
            lut = try? CubeLUT.load(data: data, name: item.name)
        } else {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(item.fileName)) else { return nil }
            lut = try? CubeLUT.load(data: data, name: item.name)
        }
        if let lut { lutCache[item.id] = lut }
        return lut
    }

    /// 内置预设在包里的位置：优先 Presets/ 子目录，找不到就全包搜
    /// （同步组在包里的目录结构可能因 Xcode 版本而异，两处都找才稳）
    private func builtinURL(fileName: String) -> URL? {
        let name = (fileName as NSString).deletingPathExtension
        if let url = Bundle.main.url(forResource: name, withExtension: "cube", subdirectory: "Presets") { return url }
        if let url = Bundle.main.url(forResource: name, withExtension: "cube") { return url }
        if let urls = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil),
           let url = urls.first(where: { $0.lastPathComponent == fileName }) { return url }
        return nil
    }

    /// 从外部 URL 导入 .cube：先校验是合法 LUT，再拷进库里；同名文件覆盖并排到最前
    func add(from url: URL) -> LibraryLUT? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              (try? CubeLUT.load(data: data, name: url.deletingPathExtension().lastPathComponent)) != nil else { return nil }
        let name = url.deletingPathExtension().lastPathComponent
        let fileName = sanitized(name) + ".cube"
        do {
            try data.write(to: directory.appendingPathComponent(fileName), options: .atomic)
        } catch {
            return nil
        }
        let saved: SavedLUT
        if let idx = userLUTs.firstIndex(where: { $0.fileName == fileName }) {
            saved = SavedLUT(id: userLUTs[idx].id, name: name, fileName: fileName, dateAdded: Date())
            userLUTs[idx] = saved
        } else {
            saved = SavedLUT(id: UUID(), name: name, fileName: fileName, dateAdded: Date())
            userLUTs.append(saved)
        }
        userLUTs.sort { $0.dateAdded > $1.dateAdded }
        saveMeta()
        previews.removeValue(forKey: saved.id.uuidString)
        lutCache.removeValue(forKey: saved.id.uuidString)
        return LibraryLUT(id: saved.id.uuidString, name: saved.name, tagline: "我的上传", category: .mine, isBuiltin: false, fileName: saved.fileName)
    }

    /// 删除一条用户上传的 LUT（内置预设删不掉）
    func remove(_ item: LibraryLUT) {
        guard !item.isBuiltin else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(item.fileName))
        userLUTs.removeAll { $0.id.uuidString == item.id }
        previews.removeValue(forKey: item.id)
        lutCache.removeValue(forKey: item.id)
        saveMeta()
    }

    /// 给每个 LUT 生成一张预览小图（LUT 套在内置测试图上），后台生成、好了就显示在卡片上
    func ensurePreviews() {
        let missing = allLUTs.filter { previews[$0.id] == nil }
        guard !missing.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            let base = await MainActor.run { LUTPreview.testImage() }
            for item in missing {
                let lut = await MainActor.run { self.loadLUT(item) }
                guard let lut,
                      let img = ImageRenderer.gradedImage(source: base, lut: lut, intensity: 1.0, maxPixel: 320) else { continue }
                await MainActor.run { self.previews[item.id] = img }
            }
        }
    }

    private func sanitized(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ."))
        let clean = name.components(separatedBy: allowed.inverted).joined(separator: "_")
        return clean.isEmpty ? "LUT" : clean
    }
}
