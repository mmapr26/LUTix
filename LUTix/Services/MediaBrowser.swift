import Foundation
import UIKit
import Photos

/// LUMIX 相机存储浏览（UPnP ContentDirectory，对应 Lumitrol 的浏览/下载功能）
/// v6：全部 HTTP 走 WiFiHTTP（NWConnection 绑 WiFi 直发），不再用 URLSession——
/// 普通 URLSession 在「无互联网」热点上会被 iOS 路由劫持（v4 cam.cgi 同款问题），
/// dd.xml / CDS 探测不到，浏览页报「无法访问相机存储」。
///
/// v13：认 RAW(.rw2) 与视频(mp4/mov)；下载统一流式落盘再经 PhotoSaver 存指定相册；
/// CDS 端点缓存、缩略图内存+磁盘缓存、方向缓存持久化、文件夹按最新优先增量发布。
struct MediaItem: Identifiable, Hashable {
    enum Kind: String {
        case jpeg, raw, video
    }

    let id: String
    let title: String
    let url: URL          // 原文件下载地址
    let thumbURL: URL?    // 缩略图（RAW/视频无相机缩略图时为 nil，界面显示占位）
    let kind: Kind
    let size: Int64       // DIDL 里报的字节数，0 = 未知

    var isVideo: Bool { kind == .video }
    var isJPEG: Bool { kind == .jpeg }
    var isRAW: Bool { kind == .raw }

    /// 保存到相册时用的原文件名（优先 URL 里的真实文件名）
    var fileName: String {
        let fromURL = url.lastPathComponent
        if fromURL.contains(".") { return fromURL }
        let ext: String
        switch kind {
        case .jpeg: ext = "jpg"
        case .raw: ext = "rw2"
        case .video: ext = "mp4"
        }
        return "\(title).\(ext)"
    }

    /// 不带扩展名的基名（RAW+JPG 配对判断用，如 P1000123）
    var baseName: String {
        (fileName as NSString).deletingPathExtension.uppercased()
    }

    var sizeText: String {
        guard size > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

@MainActor
final class MediaBrowser: ObservableObject {
    @Published var items: [MediaItem] = []
    @Published var status = ""
    @Published var isLoading = false
    /// 当前下载进度 0–1（总大小未知时为 nil），与速度文案
    @Published var downloadProgress: Double?
    @Published var downloadStatus = ""
    @Published var isDownloading = false

    private let host = LumixCamera.host
    private let cdsPort: UInt16 = 60606
    private var orientationCache: [String: Int] = [:]
    private let thumbGate = ThumbnailGate()
    private let thumbMemoryCache = NSCache<NSString, UIImage>()
    private var cachedCDSURL: URL?
    private var downloadTask: Task<String, Never>?
    private var progressMark: (date: Date, bytes: Int64)?

    private enum Keys {
        static let orientation = "lutix.orientationCache"
        static let cdsPath = "lutix.cds.path"
    }

    init() {
        thumbMemoryCache.countLimit = 300
        if let saved = UserDefaults.standard.dictionary(forKey: Keys.orientation) as? [String: Int] {
            orientationCache = saved
        }
        if let path = UserDefaults.standard.string(forKey: Keys.cdsPath) {
            cachedCDSURL = URL(string: "http://\(host):\(cdsPort)\(path)")
        }
    }

    // MARK: - 方向（竖拍照片扶正）

    /// 原图的 EXIF 方向值（1–8）：只读原图前 64KB 的头，不下整张图；失败返回 1。
    /// 相机缩略图常不带方向信息，缩略图按原图的方向转正，竖拍照片在列表里就不再横着。
    /// v13：方向缓存持久化，重启后不用逐张重读头。
    func orientation(for item: MediaItem) async -> Int {
        if let v = orientationCache[item.id] { return v }
        var value = 1
        if item.isJPEG, let head = await WiFiHTTP.getPrefix(url: item.url) {
            value = Self.exifOrientation(from: head)
        }
        orientationCache[item.id] = value
        if orientationCache.count > 1000 {
            orientationCache = Dictionary(uniqueKeysWithValues: Array(orientationCache.suffix(800)))
        }
        UserDefaults.standard.set(orientationCache, forKey: Keys.orientation)
        return value
    }

    /// 取扶正后的缩略图：内存缓存 → 磁盘缓存 → 相机（4 路并发上限，防冲垮相机服务器）
    func loadThumbnail(_ item: MediaItem) async -> UIImage? {
        let key = item.id as NSString
        if let cached = thumbMemoryCache.object(forKey: key) { return cached }
        if let disk = loadThumbFromDisk(item) {
            thumbMemoryCache.setObject(disk, forKey: key)
            return disk
        }
        // RAW/视频没有相机缩略图时绝不下整个原文件当缩略图，返回 nil 显示占位
        guard let thumbURL = item.thumbURL else { return nil }
        await thumbGate.acquire()
        defer { Task { await thumbGate.release() } }
        if let cached = thumbMemoryCache.object(forKey: key) { return cached }
        guard let data = await WiFiHTTP.get(url: thumbURL, timeout: 10) else { return nil }
        let orientation = item.isJPEG ? await orientation(for: item) : 1
        guard let image = UIImage.thumbnail(data: data, exifOrientation: orientation) else { return nil }
        thumbMemoryCache.setObject(image, forKey: key)
        saveThumbToDisk(item, data: data)
        return image
    }

    private var thumbDiskDir: URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = caches.appendingPathComponent("LUTixThumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func thumbDiskURL(_ item: MediaItem) -> URL? {
        // 文件名用 id 清洗后的形式，避免 id 里有斜杠等非法字符
        let safe = item.id.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "_" }
        return thumbDiskDir?.appendingPathComponent(String(safe) + ".jpg")
    }

    private func loadThumbFromDisk(_ item: MediaItem) -> UIImage? {
        guard let url = thumbDiskURL(item),
              let data = try? Data(contentsOf: url) else { return nil }
        let orientation = orientationCache[item.id] ?? 1
        return UIImage.thumbnail(data: data, exifOrientation: orientation)
    }

    private func saveThumbToDisk(_ item: MediaItem, data: Data) {
        guard let url = thumbDiskURL(item) else { return }
        try? data.write(to: url)
        pruneThumbDisk()
    }

    /// 磁盘缩略图上限约 500 个，超了删最旧的
    private func pruneThumbDisk() {
        guard let dir = thumbDiskDir,
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        guard files.count > 500 else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a < b
        }
        for file in sorted.prefix(files.count - 500) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// 从 JPEG 头里读 EXIF 方向值（1–8），读不到返回 1
    static func exifOrientation(from jpeg: Data) -> Int {
        let b = [UInt8](jpeg.prefix(65536))
        guard b.count > 4, b[0] == 0xFF, b[1] == 0xD8 else { return 1 }
        var i = 2
        while i + 4 <= b.count {
            guard b[i] == 0xFF else { break }
            let marker = b[i + 1]
            if marker == 0xDA || marker == 0xD9 { break }
            let len = (Int(b[i + 2]) << 8) | Int(b[i + 3])
            guard len >= 2, i + 2 + len <= b.count else { break }
            if marker == 0xE1, len >= 8,
               b[i + 4] == 0x45, b[i + 5] == 0x78, b[i + 6] == 0x69, b[i + 7] == 0x66,
               b[i + 8] == 0, b[i + 9] == 0 {
                return tiffOrientation(b, base: i + 10)
            }
            i += 2 + len
        }
        return 1
    }

    private static func tiffOrientation(_ b: [UInt8], base: Int) -> Int {
        guard base + 8 <= b.count else { return 1 }
        let little = b[base] == 0x49 && b[base + 1] == 0x49
        func u16(_ off: Int) -> Int {
            guard off + 2 <= b.count else { return 0 }
            return little ? Int(b[off]) | (Int(b[off + 1]) << 8) : (Int(b[off]) << 8) | Int(b[off + 1])
        }
        func u32(_ off: Int) -> Int {
            guard off + 4 <= b.count else { return 0 }
            if little {
                return Int(b[off]) | (Int(b[off + 1]) << 8) | (Int(b[off + 2]) << 16) | (Int(b[off + 3]) << 24)
            }
            return (Int(b[off]) << 24) | (Int(b[off + 1]) << 16) | (Int(b[off + 2]) << 8) | Int(b[off + 3])
        }
        guard u16(base + 2) == 42 else { return 1 }
        let ifd = base + u32(base + 4)
        guard ifd + 2 <= b.count else { return 1 }
        let count = u16(ifd)
        for n in 0..<count {
            let e = ifd + 2 + n * 12
            guard e + 12 <= b.count else { break }
            if u16(e) == 0x0112, u16(e + 2) == 3, u32(e + 4) >= 1 {
                return u16(e + 8)
            }
        }
        return 1
    }

    // MARK: - 浏览

    /// 手动浏览：切播放模式，文件夹按最新优先逐个读、边读边显示（不用等全部读完）
    func browse() async {
        await CameraGate.shared.acquire(.browse)
        defer { Task { await CameraGate.shared.release(.browse) } }
        isLoading = true
        defer { isLoading = false }
        status = "正在读取相机存储…"
        guard let collected = await collectItems(maxFolders: 50, switchToPlayMode: true, publishIncrementally: true) else {
            status = "无法访问相机存储：请先在「遥控」页连接相机（需连上相机 WiFi 热点）"
            return
        }
        items = collected.items
        if items.isEmpty {
            status = "相机里没有找到照片（若相机在拍摄模式，请回到拍摄再进播放）"
        } else if collected.complete {
            status = "共 \(items.count) 个文件"
        } else {
            status = "共 \(items.count) 个文件，\(collected.incompleteCount) 个文件夹没读全，点「读取相机存储」再试一次"
        }
    }

    /// 实时上传轮询用：只扫最新两个文件夹，不动浏览页列表。
    /// 先不切模式直接试 CDS（若相机在拍摄模式也能读，就不打断取景）；
    /// 读不到再切播放模式重试。调用方须已持有 CameraGate。
    /// 返回 nil = 这轮没读到（断线/相机忙），下轮再试。
    /// complete=false 表示有文件夹没读全：实时上传记基线时必须等读全，
    /// 否则没扫到的旧照片会被当成新照片传一遍。
    func scanLatest() async -> (items: [MediaItem], complete: Bool)? {
        if let result = await collectItems(maxFolders: 2, switchToPlayMode: false, publishIncrementally: false),
           result.complete || !result.items.isEmpty {
            return (result.items, result.complete)
        }
        guard let result = await collectItems(maxFolders: 2, switchToPlayMode: true, publishIncrementally: false) else {
            return nil
        }
        return (result.items, result.complete)
    }

    private struct CollectResult {
        var items: [MediaItem] = []
        var complete = true
        var incompleteCount = 0
    }

    private func collectItems(maxFolders: Int, switchToPlayMode: Bool,
                              publishIncrementally: Bool) async -> CollectResult? {
        if switchToPlayMode {
            _ = await WiFiHTTP.request(host: host, port: 80, method: "GET",
                                       path: "/cam.cgi?mode=camcmd&value=playmode", timeout: 5)
        }
        // CDS 端点先用缓存（免每次 dd.xml 探测）；缓存失效时清掉重新探测再试一次
        for attempt in 0..<2 {
            guard let cds = await resolveCDS(forceProbe: attempt == 1) else { continue }
            let root = await browseObject(id: "0", cds: cds)
            if !root.complete && root.items.isEmpty && root.containers.isEmpty && attempt == 0 && cachedCDSURL != nil {
                cachedCDSURL = nil
                UserDefaults.standard.removeObject(forKey: Keys.cdsPath)
                continue
            }
            var result = CollectResult()
            var collected: [MediaItem] = root.items
            if !root.complete { result.complete = false; result.incompleteCount += 1 }
            // 文件夹按标题倒序 = 最新文件夹优先（DCIM 目录名递增），先读最新的
            let folders = root.containers.sorted(by: { $0.title > $1.title }).prefix(maxFolders)
            for folder in folders {
                let sub = await browseObject(id: folder.id, cds: cds)
                collected.append(contentsOf: sub.items)
                if !sub.complete { result.complete = false; result.incompleteCount += 1 }
                if publishIncrementally {
                    items = Self.dedupSorted(collected)
                    status = "正在读取相机存储…已找到 \(items.count) 个文件"
                }
            }
            result.items = Self.dedupSorted(collected)
            return result
        }
        return nil
    }

    private static func dedupSorted(_ collected: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        let unique = collected.filter { seen.insert($0.id).inserted }
        return unique.sorted { $0.title > $1.title }
    }

    /// CDS_control 端点：优先缓存；forceProbe 时走 dd.xml 探测（部分固件需要 UDN 路径段）
    private func resolveCDS(forceProbe: Bool) async -> URL? {
        if !forceProbe, let cachedCDSURL {
            return cachedCDSURL
        }
        if let dd = await WiFiHTTP.get(url: URL(string: "http://\(host):\(cdsPort)/dd.xml")!, timeout: 8),
           let text = String(data: dd, encoding: .utf8),
           let udn = firstMatch("<UDN>([^<]+)</UDN>", in: text) {
            let id = udn.replacingOccurrences(of: "uuid:", with: "")
            let cand = URL(string: "http://\(host):\(cdsPort)/\(id)/Server0/CDS_control")!
            if await WiFiHTTP.reachable(url: cand, timeout: 5) {
                cacheCDS(cand)
                return cand
            }
        }
        let fallback = URL(string: "http://\(host):\(cdsPort)/Server0/CDS_control")!
        if await WiFiHTTP.reachable(url: fallback, timeout: 5) {
            cacheCDS(fallback)
            return fallback
        }
        return nil
    }

    private func cacheCDS(_ url: URL) {
        cachedCDSURL = url
        UserDefaults.standard.set(url.path, forKey: Keys.cdsPath)
    }

    private struct BrowseResult {
        var items: [MediaItem] = []
        var containers: [(id: String, title: String)] = []
        var total = 0
        var complete = true
    }

    private func browseObject(id: String, cds: URL) async -> BrowseResult {
        var result = BrowseResult()
        var start = 0
        while true {
            // 单页失败只重读这一页（之前是整文件夹重读 3 遍，又慢又治不好）
            guard let text = await soapPage(id: id, start: start, cds: cds) else {
                result.complete = false
                break
            }
            let didl = unescape(firstMatch("<Result>([^<]*)</Result>", in: text) ?? "")
            parseDIDL(didl, into: &result)
            let returned = Int(firstMatch("<NumberReturned>([^<]+)</NumberReturned>", in: text) ?? "0") ?? 0
            let total = Int(firstMatch("<TotalMatches>([^<]+)</TotalMatches>", in: text) ?? "0") ?? 0
            result.total = total
            start += max(returned, 1)
            if returned == 0 || start >= total || start > 2000 { break }
            // 给相机那台弱 HTTP 服务器喘口气，连续猛攻会被它丢连接
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return result
    }

    /// 单页 SOAP 请求：响应必须收全（以 </s:Envelope> 结尾）才算数；
    /// 相机中途断连接会返回截断的半截响应，之前是当完整用的，数量就忽多忽少。
    /// 截断/超时只重读这一页，最多 3 次；每页改要 100 条，少发请求
    private func soapPage(id: String, start: Int, cds: URL, attempts: Int = 3) async -> String? {
        let soap = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body>
        <u:Browse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1">
        <ObjectID>\(id)</ObjectID>
        <BrowseFlag>BrowseDirectChildren</BrowseFlag>
        <Filter>*</Filter>
        <StartingIndex>\(start)</StartingIndex>
        <RequestedCount>100</RequestedCount>
        <SortCriteria/>
        </u:Browse>
        </s:Body>
        </s:Envelope>
        """
        for attempt in 0..<attempts {
            if let r = await WiFiHTTP.request(host: host, port: cdsPort, method: "POST", path: cds.path,
                                             headers: ["Content-Type": "text/xml; charset=\"utf-8\"",
                                                       "SOAPACTION": "\"urn:schemas-upnp-org:service:ContentDirectory:1#Browse\""],
                                             body: soap.data(using: .utf8), timeout: 15),
               r.status == 200,
               let text = String(data: r.data, encoding: .utf8),
               text.contains("</s:Envelope>") {
                return text
            }
            if attempt < attempts - 1 { try? await Task.sleep(nanoseconds: 200_000_000) }
        }
        return nil
    }

    private func parseDIDL(_ didl: String, into result: inout BrowseResult) {
        for chunk in didl.components(separatedBy: "<item") {
            guard chunk.contains("</item>") else { continue }
            let title = firstMatch("<dc:title>([^<]*)</dc:title>", in: chunk) ?? ""
            let objID = firstMatch("id=\"([^\"]+)\"", in: chunk) ?? title
            // 逐个 <res> 解析（属性和地址一一对应，不靠两个数组对位）
            struct ResInfo { let url: URL; let proto: String; let size: Int64 }
            var resList: [ResInfo] = []
            if let re = try? NSRegularExpression(pattern: "<res([^>]*)>([^<]+)</res>", options: [.caseInsensitive]) {
                let ns = chunk as NSString
                for m in re.matches(in: chunk, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 2 {
                    let attrs = ns.substring(with: m.range(at: 1))
                    let raw = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    guard let url = URL(string: raw) else { continue }
                    let proto = firstMatch("protocolInfo=\"([^\"]+)\"", in: attrs) ?? ""
                    let size = Int64(firstMatch("size=\"(\\d+)\"", in: attrs) ?? "") ?? 0
                    resList.append(ResInfo(url: url, proto: proto, size: size))
                }
            }

            func ext(_ r: ResInfo) -> String { r.url.pathExtension.lowercased() }
            let jpgs = resList.filter { ext($0) == "jpg" || ext($0) == "jpeg" }
            let raws = resList.filter { ext($0) == "rw2" }
            let videos = resList.filter { ext($0) == "mp4" || ext($0) == "mov" }

            // 缩略图：优先带缩略标记的 res（JPEG_TN/JPEG_SM/thn/thm/thumb），
            // 其次取 JPG 里最小的那份（相机常把小图也放在 res 里）。
            // 回落到原图时缩略图等于整张几 MB 的原图下载，是浏览慢的主因。
            var thumb: URL?
            for r in resList {
                let p = r.url.path.lowercased()
                if p.contains("thn") || p.contains("thm") || p.contains("thumb")
                    || r.proto.contains("JPEG_TN") || r.proto.contains("JPEG_SM") {
                    if thumb == nil { thumb = r.url }
                }
            }
            let biggestJPG = jpgs.max(by: { $0.size < $1.size })
            if thumb == nil, let smallest = jpgs.min(by: { $0.size < $1.size }), smallest.url != biggestJPG?.url {
                thumb = smallest.url
            }

            // 一个 DIDL item 可能同时带 JPG+RW2（RAW+JPG 配对）：
            // 拆成两个 MediaItem 分别下载/标识，id 用后缀区分，实时上传靠基名配对。
            if let jpg = biggestJPG {
                result.items.append(MediaItem(id: objID + "#jpg", title: title, url: jpg.url,
                                              thumbURL: thumb ?? jpg.url, kind: .jpeg, size: jpg.size))
            }
            if let raw = raws.max(by: { $0.size < $1.size }) {
                result.items.append(MediaItem(id: objID + "#rw2", title: title, url: raw.url,
                                              thumbURL: thumb, kind: .raw, size: raw.size))
            }
            if let video = videos.max(by: { $0.size < $1.size }) {
                result.items.append(MediaItem(id: objID + "#video", title: title, url: video.url,
                                              thumbURL: thumb, kind: .video, size: video.size))
            }
        }
        for chunk in didl.components(separatedBy: "<container") {
            guard chunk.contains("</container>") else { continue }
            let title = firstMatch("<dc:title>([^<]*)</dc:title>", in: chunk) ?? ""
            let objID = firstMatch("id=\"([^\"]+)\"", in: chunk) ?? ""
            if !objID.isEmpty {
                result.containers.append((objID, title))
            }
        }
    }

    // MARK: - 下载保存（流式落盘 → PhotoSaver 存指定相册）

    /// 下载结果是否算成功（进指定相册、「最近项目」或 App 文件夹兜底都算，不重复重试）
    static func isSaveSuccess(_ message: String) -> Bool {
        message.hasPrefix("已保存") || message.contains("原文件已存到")
    }

    /// 单张下载（手动入口）：过互斥门排队，可被 cancelDownload 取消
    func download(_ item: MediaItem) async -> String {
        let task = Task { () -> String in
            await CameraGate.shared.acquire(.manualDownload)
            if Task.isCancelled {
                await CameraGate.shared.release(.manualDownload)
                return "已取消"
            }
            let result = await self.downloadInternal(item)
            await CameraGate.shared.release(.manualDownload)
            return result
        }
        downloadTask = task
        let result = await task.value
        if downloadTask == task { downloadTask = nil }
        return result
    }

    /// 批量下载（手动入口）：整批持门逐张下（含视频/RAW），进度文案报第几张
    func downloadBatch(_ targets: [MediaItem]) async -> String {
        guard !targets.isEmpty else { return "请先选照片" }
        let task = Task { () -> String in
            await CameraGate.shared.acquire(.manualDownload)
            var done = 0
            var failed = 0
            for (index, item) in targets.enumerated() {
                if Task.isCancelled { break }
                self.downloadStatus = "正在下载 \(index + 1)/\(targets.count)：\(item.fileName)"
                let result = await self.downloadInternal(item)
                if Self.isSaveSuccess(result) { done += 1 } else { failed += 1 }
            }
            await CameraGate.shared.release(.manualDownload)
            if Task.isCancelled {
                return "已取消下载（已保存 \(done) 个）"
            }
            return failed == 0
                ? "已保存 \(done) 个（指定相册「\(PhotoSaver.shared.albumName)」，降级情况见上方提示）"
                : "已保存 \(done) 个，\(failed) 个失败（见上方提示）"
        }
        downloadTask = task
        let result = await task.value
        if downloadTask == task { downloadTask = nil }
        return result
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }

    /// 下载本体：调用方须已持有 CameraGate（手动/批量/实时上传共用，避免嵌套抢门自锁）
    func downloadInternal(_ item: MediaItem) async -> String {
        isDownloading = true
        downloadProgress = nil
        progressMark = nil
        downloadStatus = "下载中：\(item.fileName)"
        status = downloadStatus
        defer {
            isDownloading = false
            downloadProgress = nil
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("LUTixDL", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let tmpFile = tmpDir.appendingPathComponent("\(UUID().uuidString)-\(item.fileName)")
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        let ok = await WiFiHTTP.downloadToFile(url: item.url, destination: tmpFile, idleTimeout: 30) { [weak self] received, total in
            Task { @MainActor in
                self?.reportProgress(item: item, received: received, total: total)
            }
        }
        if Task.isCancelled {
            downloadStatus = "已取消：\(item.fileName)"
            status = downloadStatus
            return "已取消"
        }
        guard ok else {
            downloadStatus = "下载失败：\(item.fileName)（相机还连着热点吗？）"
            status = downloadStatus
            return "下载失败"
        }

        let result: PhotoSaver.SaveResult
        if item.isVideo {
            result = await PhotoSaver.shared.saveVideoFile(tmpFile, filename: item.fileName)
        } else {
            result = await PhotoSaver.shared.savePhotoFile(tmpFile, filename: item.fileName)
        }
        downloadStatus = result.message
        status = result.message
        return result.message
    }

    private func reportProgress(item: MediaItem, received: Int64, total: Int64?) {
        let now = Date()
        var speedText = ""
        if let mark = progressMark, now.timeIntervalSince(mark.date) >= 0.5 {
            let bytesPerSec = Double(received - mark.bytes) / now.timeIntervalSince(mark.date)
            if bytesPerSec > 0 {
                speedText = " · " + ByteCountFormatter.string(fromByteCount: Int64(bytesPerSec), countStyle: .file) + "/s"
            }
            progressMark = (now, received)
        } else if progressMark == nil {
            progressMark = (now, received)
        }
        if let total, total > 0 {
            downloadProgress = min(1, Double(received) / Double(total))
            downloadStatus = "下载中 \(Int((downloadProgress ?? 0) * 100))%：\(item.fileName)\(speedText)"
        } else {
            downloadProgress = nil
            let got = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
            downloadStatus = "下载中（已收 \(got)）：\(item.fileName)\(speedText)"
        }
        status = downloadStatus
    }

    /// 取原图供调色页（浏览页「套用 LUT」）：JPG 直读，RAW 流式落盘后尝试解码
    func loadImage(_ item: MediaItem) async -> UIImage? {
        await CameraGate.shared.acquire(.manualDownload)
        defer { Task { await CameraGate.shared.release(.manualDownload) } }
        switch item.kind {
        case .jpeg:
            guard let data = await WiFiHTTP.get(url: item.url, timeout: 30) else { return nil }
            return UIImage(data: data)
        case .raw:
            let tmpFile = FileManager.default.temporaryDirectory
                .appendingPathComponent("LUTixDL-\(UUID().uuidString).rw2")
            defer { try? FileManager.default.removeItem(at: tmpFile) }
            guard await WiFiHTTP.downloadToFile(url: item.url, destination: tmpFile,
                                                idleTimeout: 30, progress: { _, _ in }) else { return nil }
            return await Task.detached(priority: .userInitiated) {
                RawDecoder.decode(fileURL: tmpFile)
            }.value
        case .video:
            return nil
        }
    }

    // MARK: - 工具

    private func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    private func firstMatch(_ pattern: String, in text: String) -> String? {
        matches(pattern, in: text).first
    }

    private func matches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length))
            .compactMap { m in
                m.numberOfRanges > 1 ? ns.substring(with: m.range(at: 1)) : nil
            }
    }
}

/// 缩略图并发上限（async 信号量）：同时在跑的缩略图请求超过上限时排队
actor ThumbnailGate {
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func acquire() async {
        if running < 4 { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        running -= 1
        if let w = waiters.first { waiters.removeFirst(); running += 1; w.resume() }
    }
}
