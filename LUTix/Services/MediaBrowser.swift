import Foundation
import UIKit
import Photos

/// LUMIX 相机存储浏览（UPnP ContentDirectory，对应 Lumitrol 的浏览/下载功能）
/// v6：全部 HTTP 走 WiFiHTTP（NWConnection 绑 WiFi 直发），不再用 URLSession——
/// 普通 URLSession 在「无互联网」热点上会被 iOS 路由劫持（v4 cam.cgi 同款问题），
/// dd.xml / CDS 探测不到，浏览页报「无法访问相机存储」。
struct MediaItem: Identifiable, Hashable {
    let id: String
    let title: String
    let url: URL          // 原图下载地址
    let thumbURL: URL?    // 缩略图（没有时用原图）

    var isVideo: Bool { url.pathExtension.lowercased() == "mov" }
    var isJPEG: Bool { url.pathExtension.lowercased() == "jpg" || url.pathExtension.lowercased() == "jpeg" }
}

@MainActor
final class MediaBrowser: ObservableObject {
    @Published var items: [MediaItem] = []
    @Published var status = ""
    @Published var isLoading = false

    private let host = LumixCamera.host
    private let cdsPort: UInt16 = 60606
    private var orientationCache: [String: Int] = [:]
    private let thumbGate = ThumbnailGate()

    // MARK: - 方向（竖拍照片扶正）

    /// 原图的 EXIF 方向值（1–8）：只读原图前 64KB 的头，不下整张图；失败返回 1。
    /// 相机缩略图常不带方向信息，缩略图按原图的方向转正，竖拍照片在列表里就不再横着。
    func orientation(for item: MediaItem) async -> Int {
        if let v = orientationCache[item.id] { return v }
        var value = 1
        if item.isJPEG, let head = await WiFiHTTP.getPrefix(url: item.url) {
            value = Self.exifOrientation(from: head)
        }
        orientationCache[item.id] = value
        return value
    }

    /// 取扶正后的缩略图：缩略图原始像素 + 原图的 EXIF 方向
    func loadThumbnail(_ item: MediaItem) async -> UIImage? {
        // 网格滚动时会同时发几十个缩略图请求，把相机那台弱服务器冲垮，
        // 还会拖慢「读取相机存储」；限制 4 路并发
        await thumbGate.acquire()
        defer { Task { await thumbGate.release() } }
        guard let data = await WiFiHTTP.get(url: item.thumbURL ?? item.url, timeout: 10) else { return nil }
        let orientation = item.isVideo ? 1 : await orientation(for: item)
        return UIImage.thumbnail(data: data, exifOrientation: orientation)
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

    func browse() async {
        isLoading = true
        defer { isLoading = false }
        items = []
        orientationCache.removeAll()
        status = "正在读取相机存储…"

        // 1. 切到播放模式（走 WiFi 直连；失败也不阻塞，相机可能已经在播放模式）
        _ = await WiFiHTTP.request(host: host, port: 80, method: "GET",
                                   path: "/cam.cgi?mode=camcmd&value=playmode", timeout: 5)

        // 2. 探测 CDS_control 端点（部分固件需要 UDN 路径段）
        var cdsURL: URL?
        if let dd = await WiFiHTTP.get(url: URL(string: "http://\(host):\(cdsPort)/dd.xml")!, timeout: 8),
           let text = String(data: dd, encoding: .utf8),
           let udn = firstMatch("<UDN>([^<]+)</UDN>", in: text) {
            let id = udn.replacingOccurrences(of: "uuid:", with: "")
            let cand = URL(string: "http://\(host):\(cdsPort)/\(id)/Server0/CDS_control")!
            if await WiFiHTTP.reachable(url: cand, timeout: 5) { cdsURL = cand }
        }
        if cdsURL == nil {
            let fallback = URL(string: "http://\(host):\(cdsPort)/Server0/CDS_control")!
            if await WiFiHTTP.reachable(url: fallback, timeout: 5) { cdsURL = fallback }
        }
        guard let cds = cdsURL else {
            status = "无法访问相机存储：请先在「遥控」页连接相机（需连上相机 WiFi 热点）"
            return
        }

        // 3. 根目录 → 各文件夹 → 收集媒体文件
        let root = await browseObject(id: "0", cds: cds)
        var collected: [MediaItem] = root.items
        var incomplete: [String] = []
        if !root.complete { incomplete.append("根目录") }
        // 文件夹按标题排序、全部读（之前只读前 12 个，相机返回顺序不稳时数量忽多忽少）
        for folder in root.containers.sorted(by: { $0.title < $1.title }).prefix(50) {
            let sub = await browseObject(id: folder.id, cds: cds)
            collected.append(contentsOf: sub.items)
            if !sub.complete { incomplete.append(folder.title) }
        }

        // 去重（相机偶尔会在根目录和文件夹里重复返回同一张）
        var seen = Set<String>()
        collected = collected.filter { seen.insert($0.id).inserted }

        collected.sort { $0.title > $1.title }
        items = collected
        if items.isEmpty {
            status = "相机里没有找到照片（若相机在拍摄模式，请回到拍摄再进播放）"
        } else if incomplete.isEmpty {
            status = "共 \(items.count) 个文件"
        } else {
            status = "共 \(items.count) 个文件，\(incomplete.count) 个文件夹没读全，点「读取相机存储」再试一次"
        }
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
            struct ResInfo { let url: URL; let proto: String; let size: Int }
            var resList: [ResInfo] = []
            if let re = try? NSRegularExpression(pattern: "<res([^>]*)>([^<]+)</res>", options: [.caseInsensitive]) {
                let ns = chunk as NSString
                for m in re.matches(in: chunk, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 2 {
                    let attrs = ns.substring(with: m.range(at: 1))
                    let raw = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
                    guard let url = URL(string: raw) else { continue }
                    let proto = firstMatch("protocolInfo=\"([^\"]+)\"", in: attrs) ?? ""
                    let size = Int(firstMatch("size=\"(\\d+)\"", in: attrs) ?? "") ?? 0
                    resList.append(ResInfo(url: url, proto: proto, size: size))
                }
            }

            // 原图：JPG 里最大的那份；缩略图：优先带缩略标记的 res（JPEG_TN/JPEG_SM/thn/thm/thumb），
            // 其次取 JPG 里最小的那份（相机常把小图也放在 res 里），最后才回落到原图。
            // 回落到原图时缩略图等于整张几 MB 的原图下载，是浏览慢的主因。
            let jpgs = resList.filter { $0.url.path.lowercased().hasSuffix(".jpg") || $0.url.path.lowercased().hasSuffix(".jpeg") }
            var download: URL?
            var thumb: URL?
            for r in resList {
                let p = r.url.path.lowercased()
                if p.contains("thn") || p.contains("thm") || p.contains("thumb")
                    || r.proto.contains("JPEG_TN") || r.proto.contains("JPEG_SM") {
                    if thumb == nil { thumb = r.url }
                }
            }
            if let biggest = jpgs.max(by: { $0.size < $1.size }) { download = biggest.url }
            if thumb == nil, let smallest = jpgs.min(by: { $0.size < $1.size }), smallest.url != download {
                thumb = smallest.url
            }
            if thumb == nil { thumb = download }
            if download == nil {
                download = resList.first(where: { $0.url.path.lowercased().hasSuffix(".mov") })?.url
                if thumb == nil { thumb = download }
            }
            if let dl = download {
                result.items.append(MediaItem(id: objID, title: title, url: dl, thumbURL: thumb ?? dl))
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

    // MARK: - 下载保存到相册

    func download(_ item: MediaItem) async -> String {
        status = "下载中：\(item.title)"
        guard let data = await WiFiHTTP.get(url: item.url, timeout: 30) else {
            status = "下载失败：\(item.title)"
            return "下载失败"
        }
        guard item.isJPEG, let img = UIImage(data: data) else {
            status = "仅支持 JPG 照片保存到相册（\(item.title)）"
            return "不支持的格式"
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: img)
            }
            status = "已保存：\(item.title)"
            return "已保存"
        } catch {
            status = "保存失败：\(error.localizedDescription)"
            return "保存失败"
        }
    }

    /// 取原图（供浏览页「套用 LUT」直接递给调色页，不用先存相册再选一次）
    func loadImage(_ item: MediaItem) async -> UIImage? {
        guard let data = await WiFiHTTP.get(url: item.url, timeout: 30) else { return nil }
        return UIImage(data: data)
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
