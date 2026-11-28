import Foundation

/// 库里保存的一条 LUT 记录（文件存在 Documents/LUTLibrary/ 下，元数据存在同目录 library.json）
struct SavedLUT: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let fileName: String
    let dateAdded: Date
}

/// LUT 库：.cube 文件 + 元数据都存在 App 的 Documents 目录，重启还在，删 App 才丢
@MainActor
final class LUTLibraryStore: ObservableObject {
    @Published private(set) var luts: [SavedLUT] = []

    private let directory: URL
    private let metaURL: URL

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
        luts = items.filter { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.fileName).path) }
    }

    private func saveMeta() {
        guard let data = try? JSONEncoder().encode(luts) else { return }
        try? data.write(to: metaURL, options: .atomic)
    }

    /// 从外部 URL 导入 .cube：先校验是合法 LUT，再拷进库里；同名文件覆盖并排到最前
    func add(from url: URL) -> SavedLUT? {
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
        if let idx = luts.firstIndex(where: { $0.fileName == fileName }) {
            luts[idx] = SavedLUT(id: luts[idx].id, name: name, fileName: fileName, dateAdded: Date())
        } else {
            luts.append(SavedLUT(id: UUID(), name: name, fileName: fileName, dateAdded: Date()))
        }
        luts.sort { $0.dateAdded > $1.dateAdded }
        saveMeta()
        return luts.first(where: { $0.fileName == fileName })
    }

    /// 从库里读出一条 LUT（直接用，不用再上传）
    func loadLUT(_ item: SavedLUT) -> CubeLUT? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(item.fileName)) else { return nil }
        return try? CubeLUT.load(data: data, name: item.name)
    }

    func remove(_ item: SavedLUT) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(item.fileName))
        luts.removeAll { $0.id == item.id }
        saveMeta()
    }

    private func sanitized(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ."))
        let clean = name.components(separatedBy: allowed.inverted).joined(separator: "_")
        return clean.isEmpty ? "LUT" : clean
    }
}
