import Foundation
import Network

/// 一次性 HTTP 事务：绑定 WiFi 接口直发请求，绕开 iOS 对「无互联网」热点的路由劫持
final class WiFiHTTPTransaction {
    private let conn: NWConnection
    private let continuation: CheckedContinuation<String, Never>
    private let path: String
    private let host: String
    private let lock = NSLock()
    private var done = false
    private var buffer = Data()
    private var timer: DispatchSourceTimer?

    init(conn: NWConnection, path: String, host: String, continuation: CheckedContinuation<String, Never>) {
        self.conn = conn
        self.path = path
        self.host = host
        self.continuation = continuation
    }

    func start(queue: DispatchQueue, timeout: Double) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + timeout)
        t.setEventHandler { [weak self] in
            self?.finish("error: 超时——手机 WiFi 未连接相机热点（192.168.54.1 不可达）")
        }
        t.resume()
        timer = t

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self else { return }
            switch state {
            case .ready:
                let req = "GET \(self.path) HTTP/1.1\r\nHost: \(self.host)\r\nUser-Agent: LUTix\r\nConnection: close\r\n\r\n"
                self.conn.send(content: req.data(using: .utf8), completion: .contentProcessed { error in
                    if let error = error {
                        self.finish("error: 发送失败 \(error)")
                    }
                })
                self.receiveLoop()
            case .waiting(let err):
                // WiFi 接口不可用时 NWConnection 会卡在 waiting，必须立即报错而不是傻等超时
                self.finish("error: WiFi 通道不可用，请求根本没发出去（\(err)）→ 手机未连接相机热点")
            case .failed(let err):
                self.finish("error: \(err)（WiFi 未连上相机热点？）")
            case .cancelled:
                self.finish(self.extractBody() ?? "error: 连接被取消")
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func receiveLoop() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty { self.buffer.append(data) }
            if isComplete || error != nil {
                if let body = self.extractBody() {
                    self.finish(body)
                } else {
                    self.finish("error: \(error?.localizedDescription ?? "无响应数据")")
                }
            } else {
                self.receiveLoop()
            }
        }
    }

    private func extractBody() -> String? {
        guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let body = buffer.subdata(in: range.upperBound..<buffer.count)
        if body.isEmpty { return buffer.isEmpty ? nil : String(data: buffer, encoding: .utf8) }
        return String(data: body, encoding: .utf8)
    }

    func finish(_ result: String) {
        lock.lock()
        let already = done
        done = true
        lock.unlock()
        guard !already else { return }
        timer?.cancel()
        conn.cancel()
        continuation.resume(returning: result)
    }
}

/// LUMIX WiFi 遥控客户端（cam.cgi 协议，社区逆向，GX9 实测可用）
/// 协议参考：github.com/cleverfox/lumixproto、hadim/lumitrol
@MainActor
final class LumixCamera: ObservableObject {
    static let host = "192.168.54.1"
    static let liveViewPort: UInt16 = 49152

    @Published var connected = false
    @Published var busy = false
    @Published var isRecording = false
    @Published var stateText = ""
    @Published var log: [String] = []
    /// WiFi 接口是否可用（手机连着相机热点时为 true）
    @Published var wifiReady = false
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)

    /// LUMIX 认可的通用客户端 UUID（社区通用值，最后一段是 430C6）
    private let clientUUID = "4D454930-0100-1000-8001-02FA000430C6"
    private let reqQueue = DispatchQueue(label: "lutix.http")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = path.status == .satisfied
            Task { @MainActor in
                guard let self = self, self.wifiReady != ok else { return }
                self.wifiReady = ok
                self.appendLog(ok ? "📶 WiFi 接口就绪" : "📴 WiFi 接口消失：手机已断开相机热点")
            }
        }
        monitor.start(queue: DispatchQueue(label: "lutix.path"))
    }

    private func appendLog(_ s: String) {
        log.insert(s, at: 0)
        if log.count > 150 { log.removeLast(log.count - 150) }
    }

    /// 通过 WiFi 接口直发 HTTP GET，返回响应体
    func request(_ query: String) async -> String {
        let path = "/cam.cgi?" + query
        appendLog("→ \(query)")
        guard wifiReady else {
            let msg = "✗ 手机未连接相机热点（WiFi 接口不可用）：请到 设置→WLAN 连接 GX9-XXXXXX"
            appendLog(msg)
            return "error: \(msg)"
        }
        let result: String = await withCheckedContinuation { continuation in
            let params = NWParameters.tcp
            params.requiredInterfaceType = .wifi   // 关键：强制走 WiFi，杜绝蜂窝劫持
            let conn = NWConnection(host: NWEndpoint.Host(Self.host), port: 80, using: params)
            let tx = WiFiHTTPTransaction(conn: conn, path: path, host: Self.host, continuation: continuation)
            tx.start(queue: reqQueue, timeout: 5)
        }
        appendLog("← \(result.prefix(400))")
        return result
    }

    // MARK: - 连接

    func connect() async {
        busy = true
        defer { busy = false }
        // 先做体检：WiFi 接口不可用就别浪费时间敲相机了
        var r = ""
        for wait in 1...10 {
            if wifiReady { break }
            if wait == 1 { appendLog("⏳ 等待手机连上相机热点…（设置→WLAN→GX9-XXXXXX）") }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        guard wifiReady else {
            appendLog("✗ 10 秒内没等到相机热点，连接取消。请先连 WiFi 再点连接相机")
            return
        }
        // 刚连上相机热点时路由需要一两秒稳定，自动重试 3 次
        for attempt in 1...3 {
            r = await request("mode=accctrl&type=req_acc&value=\(clientUUID)&value2=LUTix")
            if r.contains("ok") && !r.contains("Forbidden") { break }
            if r.contains("Forbidden") { break }   // 相机明确拒绝，重试无意义
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
        // 相机成功时返回 <camrply><result>ok…；失败时返回 403 Forbidden 页面
        connected = r.contains("ok") && !r.contains("Forbidden")
        if connected {
            _ = await request("mode=setsetting&type=device_name&value=LUTix")
            await refreshState()
            appendLog("✅ 握手成功，遥控就绪")
        } else if r.contains("Forbidden") {
            appendLog("连接被相机拒绝（403）：请在相机屏幕上确认允许本设备连接")
        } else {
            appendLog("连接失败：请确认手机 WLAN 已连接相机热点（GX9-XXXXXX）")
        }
    }

    func disconnect() async {
        _ = await request("mode=camcmd&value=playmode")
        connected = false
    }

    func refreshState() async {
        stateText = await request("mode=getstate")
    }

    // MARK: - 拍摄

    func takePhoto() async {
        busy = true
        defer { busy = false }
        _ = await request("mode=camcmd&value=recmode")
        let r = await request("mode=camcmd&value=snapshot")
        if r.contains("err_busy") { appendLog("相机忙，稍后再试") }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        _ = await request("mode=camcmd&value=playmode")
    }

    func toggleVideo() async {
        busy = true
        defer { busy = false }
        if isRecording {
            _ = await request("mode=camcmd&value=video_recstop")
            isRecording = false
            _ = await request("mode=camcmd&value=playmode")
        } else {
            _ = await request("mode=camcmd&value=recmode")
            let r = await request("mode=camcmd&value=video_recstart")
            isRecording = !r.contains("err")
        }
    }

    // MARK: - 参数

    func setISO(_ v: String) async {
        _ = await request("mode=setsetting&type=iso&value=\(v)")
    }

    func setExposure(_ v: String) async {
        _ = await request("mode=setsetting&type=exposure&value=\(v)")
    }

    func setAperture(_ f: Double) async {
        _ = await request("mode=setsetting&type=focal&value=\(Int((f * 256).rounded()))/256")
    }

    // MARK: - 实时取景 / 触屏对焦

    func startLiveView() async {
        _ = await request("mode=startstream&value=\(Self.liveViewPort)")
    }

    func stopLiveView() async {
        _ = await request("mode=stopstream")
    }

    /// 触屏对焦：坐标为相机触摸屏坐标系下的 x/y
    func touchFocus(x: Int, y: Int) async {
        _ = await request("mode=camctrl&type=touch_trace&value=start&value2=\(x)/\(y)")
        _ = await request("mode=camctrl&type=touch_trace&value=stop&value2=\(x)/\(y)")
    }
}

// MARK: - EV 选项

struct EVOption: Identifiable, Hashable {
    let label: String
    let value: String
    var id: String { value }

    static let all: [EVOption] = (-12...12).map { i in
        let value = (i % 3 == 0) ? String(i / 3) : "\(i)/3"
        let label = i == 0 ? "0" : (i > 0 ? "+" : "") + value
        return EVOption(label: label, value: value)
    }
}
