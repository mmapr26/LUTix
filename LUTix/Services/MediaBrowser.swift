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

    // MARK: - 浏览

    func browse() async {
        isLoading = true
        defer { isLoading = false }
        items = []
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
        for folder in root.containers.prefix(12) {
            let sub = await browseObject(id: folder.id, cds: cds)
            collected.append(contentsOf: sub.items)
        }

        collected.sort { $0.title > $1.title }
        items = collected
        status = items.isEmpty ? "相机里没有找到照片（若相机在拍摄模式，请回到拍摄再进播放）" : "共 \(items.count) 个文件"
    }

    private struct BrowseResult {
        var items: [MediaItem] = []
        var containers: [(id: String, title: String)] = []
    }

    private func browseObject(id: String, cds: URL) async -> BrowseResult {
        var result = BrowseResult()
        var start = 0
        while true {
            let soap = """
            <?xml version="1.0" encoding="utf-8"?>
            <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
            <s:Body>
            <u:Browse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1">
            <ObjectID>\(id)</ObjectID>
            <BrowseFlag>BrowseDirectChildren</BrowseFlag>
            <Filter>*</Filter>
            <StartingIndex>\(start)</StartingIndex>
            <RequestedCount>50</RequestedCount>
            <SortCriteria/>
            </u:Browse>
            </s:Body>
            </s:Envelope>
            """
            guard let r = await WiFiHTTP.request(host: host, port: cdsPort, method: "POST", path: cds.path,
                                                 headers: ["Content-Type": "text/xml; charset=\"utf-8\"",
                                                           "SOAPACTION": "\"urn:schemas-upnp-org:service:ContentDirectory:1#Browse\""],
                                                 body: soap.data(using: .utf8), timeout: 15),
                  r.status == 200,
                  let text = String(data: r.data, encoding: .utf8) else { break }
            let didl = unescape(firstMatch("<Result>([^<]*)</Result>", in: text) ?? "")

            parseDIDL(didl, into: &result)

            let returned = Int(firstMatch("<NumberReturned>([^<]+)</NumberReturned>", in: text) ?? "0") ?? 0
            let total = Int(firstMatch("<TotalMatches>([^<]+)</TotalMatches>", in: text) ?? "0") ?? 0
            start += max(returned, 1)
            if returned == 0 || start >= total || start > 2000 { break }
        }
        return result
    }

    private func parseDIDL(_ didl: String, into result: inout BrowseResult) {
        for chunk in didl.components(separatedBy: "<item") {
            guard chunk.contains("</item>") else { continue }
            let title = firstMatch("<dc:title>([^<]*)</dc:title>", in: chunk) ?? ""
            let objID = firstMatch("id=\"([^\"]+)\"", in: chunk) ?? title
            let resURLs = matches("<res[^>]*>([^<]+)</res>", in: chunk)
            let protos = matches("<res[^>]*protocolInfo=\"([^\"]+)\"[^>]*>[^<]+</res>", in: chunk)

            // 选原始文件：优先 JPG；缩略图选带缩略标记的 res
            var download: URL?
            var thumb: URL?
            for (i, raw) in resURLs.enumerated() {
                guard let url = URL(string: raw.trimmingCharacters(in: .whitespaces)) else { continue }
                let proto = i < protos.count ? protos[i] : ""
                let path = url.path.lowercased()
                if path.contains("thn") || path.contains("thumb") || proto.contains("JPEG_SM") {
                    if thumb == nil { thumb = url }
                } else if path.hasSuffix(".jpg") || path.hasSuffix(".jpeg") {
                    if download == nil { download = url }
                    if thumb == nil { thumb = url }
                } else if path.hasSuffix(".mov") && download == nil {
                    download = url
                }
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
