import Foundation
import Network

/// 经 WiFi 接口直发原始 HTTP 的一次性请求（Data 版），绕开 iOS 对「无互联网」热点的路由劫持。
/// 与 LumixCamera 的 WiFiHTTPTransaction 同一原理：NWParameters.requiredInterfaceType = .wifi；
/// 事务必须被强持有直到 finish（v4 卡死的根因），这里用 selfRetain 自持，用完即放。
/// 供 MediaBrowser（UPnP 浏览/下载/缩略图）使用；cam.cgi 命令仍走 LumixCamera。
enum WiFiHTTP {

    /// 返回 (HTTP 状态码, 响应体)。连接失败/超时返回 nil。
    /// maxBytes：只取响应体的前 maxBytes 字节就收工（读 JPEG 头里的 EXIF 用），
    /// 服务器不支持 Range 时收到 maxBytes 就主动断开，不会把整张原图下下来。
    static func request(host: String, port: UInt16, method: String = "GET", path: String,
                        headers: [String: String] = [:], body: Data? = nil,
                        timeout: Double = 8, maxBytes: Int? = nil) async -> (status: Int, data: Data)? {
        await withCheckedContinuation { continuation in
            let tx = Transaction(host: host, port: port, method: method, path: path,
                                 headers: headers, body: body, timeout: timeout,
                                 maxBytes: maxBytes) { result in
                continuation.resume(returning: result)
            }
            tx.start()
        }
    }

    /// 只取响应体的前 maxBytes 字节（读 JPEG 头里的 EXIF 用）
    static func getPrefix(url: URL, maxBytes: Int = 65536, timeout: Double = 8) async -> Data? {
        guard let host = url.host else { return nil }
        let port = UInt16(url.port ?? 80)
        var path = url.path.isEmpty ? "/" : url.path
        if let q = url.query { path += "?" + q }
        guard let r = await request(host: host, port: port, method: "GET", path: path,
                                    headers: ["Range": "bytes=0-\(maxBytes - 1)"],
                                    timeout: timeout, maxBytes: maxBytes),
              r.status == 200 || r.status == 206 else { return nil }
        return r.data
    }

    /// 用完整 URL 发 GET，200 才返回 body，其他返回 nil。
    static func get(url: URL, timeout: Double = 8) async -> Data? {
        guard let host = url.host else { return nil }
        let port = UInt16(url.port ?? 80)
        var path = url.path.isEmpty ? "/" : url.path
        if let q = url.query { path += "?" + q }
        guard let r = await request(host: host, port: port, method: "GET", path: path, timeout: timeout),
              r.status == 200 else { return nil }
        return r.data
    }

    /// 任意 HTTP 响应都算「通」（探测端点用，GET 到 SOAP 控制地址常回 405/500 也算通）；
    /// 只有连不上/超时才返回 false。
    static func reachable(url: URL, timeout: Double = 5) async -> Bool {
        guard let host = url.host else { return false }
        let port = UInt16(url.port ?? 80)
        var path = url.path.isEmpty ? "/" : url.path
        if let q = url.query { path += "?" + q }
        return await request(host: host, port: port, method: "GET", path: path, timeout: timeout) != nil
    }


    /// v13：流式下载到文件（视频/RAW/原图统一走这里，大文件不进内存）。
    /// progress 回报 (已收字节, 总字节?)；idleTimeout 是「无数据」超时（大视频只要还在传就不算超时）。
    /// 任务被取消时立即断开连接并返回 false，临时文件由调用方清理。
    static func downloadToFile(url: URL, destination: URL, idleTimeout: Double = 30,
                               progress: @escaping (Int64, Int64?) -> Void) async -> Bool {
        guard let host = url.host else { return false }
        let port = UInt16(url.port ?? 80)
        var path = url.path.isEmpty ? "/" : url.path
        if let q = url.query { path += "?" + q }
        let tx = FileTransaction(host: host, port: port, path: path, destination: destination,
                                 idleTimeout: idleTimeout, progress: progress)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                tx.start { ok in continuation.resume(returning: ok) }
            }
        } onCancel: {
            tx.cancel()
        }
    }

    private final class Transaction {
        private let host: String
        private let port: UInt16
        private let method: String
        private let path: String
        private let headers: [String: String]
        private let body: Data?
        private let timeout: Double
        private let maxBytes: Int?
        private let onDone: ((status: Int, data: Data)?) -> Void

        private var conn: NWConnection?
        private var buffer = Data()
        private var timer: DispatchSourceTimer?
        private var done = false
        private let lock = NSLock()
        private var selfRetain: Transaction?

        init(host: String, port: UInt16, method: String, path: String,
             headers: [String: String], body: Data?, timeout: Double,
             maxBytes: Int? = nil,
             onDone: @escaping ((status: Int, data: Data)?) -> Void) {
            self.host = host
            self.port = port
            self.method = method
            self.path = path
            self.headers = headers
            self.body = body
            self.timeout = timeout
            self.maxBytes = maxBytes
            self.onDone = onDone
        }

        func start() {
            selfRetain = self
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { finish(nil); return }
            let params = NWParameters.tcp
            params.requiredInterfaceType = .wifi
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            self.conn = conn
            let queue = DispatchQueue(label: "lutix.wifihttp")
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now() + timeout)
            t.setEventHandler { [weak self] in self?.finish(nil) }
            t.resume()
            timer = t
            conn.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    var lines = ["\(self.method) \(self.path) HTTP/1.1",
                                 "Host: \(self.host)",
                                 "User-Agent: LUTix",
                                 "Connection: close"]
                    for (k, v) in self.headers { lines.append("\(k): \(v)") }
                    if let body = self.body { lines.append("Content-Length: \(body.count)") }
                    let head = lines.joined(separator: "\r\n") + "\r\n\r\n"
                    var req = Data(head.utf8)
                    if let body = self.body { req.append(body) }
                    self.conn?.send(content: req, completion: .contentProcessed { [weak self] error in
                        if error != nil { self?.finish(nil) }
                    })
                    self.receiveLoop()
                case .waiting:
                    // 刚切热点时路由可能短暂未就绪，等定时器兜底，别立刻判死刑
                    break
                case .failed, .cancelled:
                    self.finish(nil)
                default:
                    break
                }
            }
            conn.start(queue: queue)
        }

        private func receiveLoop() {
            conn?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self = self else { return }
                if let data = data, !data.isEmpty { self.buffer.append(data) }
                if let result = self.prefixResult() { self.finish(result); return }
                if let result = self.completeResult() { self.finish(result); return }
                if isComplete || error != nil {
                    self.finish(self.resultFromClosedConnection())
                } else {
                    self.receiveLoop()
                }
            }
        }

        /// 只要前 maxBytes 字节 body 就够了（读 EXIF 头）：一到量就收工断开
        private func prefixResult() -> (status: Int, data: Data)? {
            guard let max = maxBytes, let (status, _, body) = splitResponse(), body.count >= max else { return nil }
            return (status, Data(body.prefix(max)))
        }

        /// 按 Content-Length 判收全；chunked 或无 Content-Length 时返回 nil（继续等连接关闭）
        private func completeResult() -> (status: Int, data: Data)? {
            guard let (status, header, body) = splitResponse() else { return nil }
            if header.lowercased().contains("transfer-encoding: chunked") { return nil }
            guard let lengthLine = header.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }) else { return nil }
            let length = Int(lengthLine.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
            guard body.count >= length else { return nil }
            return (status, Data(body.prefix(length)))
        }

        /// 连接已关闭时的兜底：有 Content-Length 按它截，没有就把已收到的 body 全给出去；chunked 则解块
        private func resultFromClosedConnection() -> (status: Int, data: Data)? {
            guard let (status, header, body) = splitResponse() else { return nil }
            if header.lowercased().contains("transfer-encoding: chunked") {
                return (status, dechunk(body))
            }
            if let lengthLine = header.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }),
               let length = Int(lengthLine.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) {
                return (status, Data(body.prefix(length)))
            }
            return (status, body)
        }

        private func splitResponse() -> (status: Int, header: String, body: Data)? {
            guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let head = String(data: buffer.subdata(in: 0..<range.lowerBound), encoding: .utf8) ?? ""
            let lines = head.components(separatedBy: "\r\n")
            let parts = lines.first?.split(separator: " ") ?? []
            let status = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            return (status, head, buffer.subdata(in: range.upperBound..<buffer.count))
        }

        private func dechunk(_ data: Data) -> Data {
            var out = Data()
            var idx = data.startIndex
            while idx < data.endIndex {
                guard let lineEnd = data[idx...].range(of: Data("\r\n".utf8)) else { break }
                let sizeHex = String(data: data[idx..<lineEnd.lowerBound], encoding: .utf8)?.trimmingCharacters(in: .whitespaces) ?? ""
                guard let size = Int(sizeHex, radix: 16), size > 0 else { break }
                let chunkStart = lineEnd.upperBound
                let chunkEnd = data.index(chunkStart, offsetBy: size, limitedBy: data.endIndex) ?? data.endIndex
                out.append(data[chunkStart..<chunkEnd])
                idx = data.index(chunkEnd, offsetBy: 2, limitedBy: data.endIndex) ?? data.endIndex
            }
            return out
        }

        private func finish(_ result: (status: Int, data: Data)?) {
            lock.lock()
            let already = done
            done = true
            lock.unlock()
            guard !already else { return }
            timer?.cancel()
            conn?.cancel()
            conn = nil
            onDone(result)
            selfRetain = nil
        }
    }
}

/// v13：流式落盘事务。与 Transaction 同一原理（NWConnection 绑 WiFi、自持防提前释放），
/// 区别是响应体边收边写文件，不在内存里攒整份 Data。
/// 支持 Content-Length 与 chunked 两种响应；进度按已写字节回报。
private final class FileTransaction {
    private let host: String
    private let port: UInt16
    private let path: String
    private let destination: URL
    private let idleTimeout: Double
    private let progress: (Int64, Int64?) -> Void

    private var conn: NWConnection?
    private var fileHandle: FileHandle?
    private var onDone: ((Bool) -> Void)?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "lutix.wifihttp.file")
    private let lock = NSLock()
    private var done = false
    private var started = false
    private var cancelledBeforeStart = false
    private var selfRetain: FileTransaction?

    private var headerBuffer = Data()
    private var headerParsed = false
    private var status = 0
    private var contentLength: Int64?
    private var isChunked = false
    private var received: Int64 = 0
    private var chunkBuffer = Data()
    private var lastProgressAt = Date.distantPast

    init(host: String, port: UInt16, path: String, destination: URL,
         idleTimeout: Double, progress: @escaping (Int64, Int64?) -> Void) {
        self.host = host
        self.port = port
        self.path = path
        self.destination = destination
        self.idleTimeout = idleTimeout
        self.progress = progress
    }

    func start(onDone: @escaping (Bool) -> Void) {
        lock.lock()
        started = true
        let wasCancelled = cancelledBeforeStart
        lock.unlock()
        if wasCancelled {
            onDone(false)
            return
        }
        self.onDone = onDone
        selfRetain = self
        let fm = FileManager.default
        try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: destination.path, contents: nil)
        fileHandle = try? FileHandle(forWritingTo: destination)
        guard fileHandle != nil, let nwPort = NWEndpoint.Port(rawValue: port) else {
            finish(false)
            return
        }
        armIdleTimer()
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        self.conn = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                let req = "GET \(self.path) HTTP/1.1\r\nHost: \(self.host)\r\nUser-Agent: LUTix\r\nConnection: close\r\n\r\n"
                self.conn?.send(content: req.data(using: .utf8), completion: .contentProcessed { error in
                    if error != nil { self.finish(false) }
                })
                self.receiveLoop()
            case .waiting:
                break
            case .failed, .cancelled:
                self.finish(self.isCompleteBody)
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    func cancel() {
        lock.lock()
        if !started {
            // 任务在下载开始前就被取消：记下标记，start 时立刻回报，避免 continuation 悬挂
            cancelledBeforeStart = true
            lock.unlock()
            return
        }
        lock.unlock()
        finish(false)
    }

    private var isCompleteBody: Bool {
        guard status == 200 else { return false }
        if let contentLength { return received >= contentLength }
        // chunked 只能靠 0 长度块判收全，连接提前断开算失败（防截断文件存进相册）
        if isChunked { return false }
        return headerParsed
    }

    private func armIdleTimer() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + idleTimeout)
        t.setEventHandler { [weak self] in self?.finish(false) }
        t.resume()
        timer = t
    }

    private func receiveLoop() {
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 262144) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data, !data.isEmpty {
                self.armIdleTimer()
                self.consume(data)
                if self.isDone { return }
            }
            if isComplete || error != nil {
                self.finish(self.isCompleteBody)
            } else {
                self.receiveLoop()
            }
        }
    }

    private var isDone: Bool {
        lock.lock()
        defer { lock.unlock() }
        return done
    }

    private func consume(_ data: Data) {
        if !headerParsed {
            headerBuffer.append(data)
            guard let range = headerBuffer.range(of: Data("\r\n\r\n".utf8)) else {
                if headerBuffer.count > 65536 { finish(false) }
                return
            }
            let head = String(data: headerBuffer.subdata(in: 0..<range.lowerBound), encoding: .utf8) ?? ""
            let lines = head.components(separatedBy: "\r\n")
            let parts = lines.first?.split(separator: " ") ?? []
            status = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            for line in lines.dropFirst() {
                let lower = line.lowercased()
                if lower.hasPrefix("content-length:") {
                    contentLength = Int64(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces))
                } else if lower.hasPrefix("transfer-encoding:") && lower.contains("chunked") {
                    isChunked = true
                }
            }
            headerParsed = true
            guard status == 200 else {
                finish(false)
                return
            }
            let rest = headerBuffer.subdata(in: range.upperBound..<headerBuffer.count)
            headerBuffer = Data()
            if !rest.isEmpty { consumeBody(rest) }
            return
        }
        consumeBody(data)
    }

    private func consumeBody(_ data: Data) {
        if isChunked {
            chunkBuffer.append(data)
            drainChunks()
        } else {
            write(data)
            if let contentLength, received >= contentLength {
                finish(true)
            }
        }
    }

    /// chunked 解码：边到边解，只留未凑齐的一块在内存里
    private func drainChunks() {
        while true {
            guard let lineEnd = chunkBuffer.range(of: Data("\r\n".utf8)) else { return }
            let sizeText = String(data: chunkBuffer.subdata(in: 0..<lineEnd.lowerBound), encoding: .utf8) ?? ""
            let sizeHex = sizeText.split(separator: ";").first.map(String.init) ?? ""
            guard let size = Int(sizeHex.trimmingCharacters(in: .whitespaces), radix: 16) else {
                finish(false)
                return
            }
            if size == 0 {
                finish(true)
                return
            }
            let chunkStart = lineEnd.upperBound
            let chunkEnd = chunkStart + size
            guard chunkBuffer.count >= chunkEnd + 2 else { return }
            write(chunkBuffer.subdata(in: chunkStart..<chunkEnd))
            chunkBuffer.removeSubrange(0..<(chunkEnd + 2))
        }
    }

    private func write(_ data: Data) {
        guard !data.isEmpty else { return }
        try? fileHandle?.write(contentsOf: data)
        received += Int64(data.count)
        let now = Date()
        if now.timeIntervalSince(lastProgressAt) >= 0.25 {
            lastProgressAt = now
            progress(received, contentLength)
        }
    }

    private func finish(_ ok: Bool) {
        lock.lock()
        let already = done
        done = true
        lock.unlock()
        guard !already else { return }
        timer?.cancel()
        conn?.cancel()
        conn = nil
        try? fileHandle?.close()
        fileHandle = nil
        if ok { progress(received, contentLength) }
        let callback = onDone
        onDone = nil
        callback?(ok)
        selfRetain = nil
    }
}
