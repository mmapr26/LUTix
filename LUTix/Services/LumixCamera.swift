import Foundation
import Network

/// 一次性 HTTP 事务：绑定 WiFi 接口直发请求，绕开 iOS 对「无互联网」热点的路由劫持
/// 注意：调用方必须强持有本对象直到 finish，否则 NWConnection 会被提前释放，
/// 请求根本发不出去、continuation 永远不恢复——v4 卡死（日志停在 →、按钮一直灰）的根因。
final class WiFiHTTPTransaction {
    private let conn: NWConnection
    private let continuation: CheckedContinuation<String, Never>
    private let path: String
    private let host: String
    private let onFinish: (() -> Void)?
    private let lock = NSLock()
    private var done = false
    private var buffer = Data()
    private var timer: DispatchSourceTimer?

    init(conn: NWConnection, path: String, host: String, continuation: CheckedContinuation<String, Never>, onFinish: (() -> Void)? = nil) {
        self.conn = conn
        self.path = path
        self.host = host
        self.continuation = continuation
        self.onFinish = onFinish
    }

    func start(queue: DispatchQueue, timeout: Double) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + timeout)
        t.setEventHandler { [weak self] in
            self?.finish("error: 超时——相机无响应（热点还在吗？相机显示「等待连接」吗？）")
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
            case .waiting:
                // 刚切热点时路由可能短暂未就绪，.waiting 常是瞬态的：
                // 不要立刻判死刑，等定时器兜底（v4 在这里立即失败，刚连上热点就误杀）。
                break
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
            // 相机若不主动断开连接，isComplete 永远等不到：按 Content-Length 判 body 收全就立即返回
            if let body = self.completeBody() {
                self.finish(body)
                return
            }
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

    /// 按 Content-Length 判断 body 是否已收全；无 Content-Length 时返回 nil（继续等连接关闭）
    private func completeBody() -> String? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let header = String(data: buffer.subdata(in: 0..<headerEnd.lowerBound), encoding: .utf8) ?? ""
        guard let lengthLine = header.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }) else { return nil }
        let length = Int(lengthLine.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
        let bodyData = buffer.subdata(in: headerEnd.upperBound..<buffer.count)
        guard bodyData.count >= length else { return nil }
        return String(data: bodyData.prefix(length), encoding: .utf8)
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
        onFinish?()
        continuation.resume(returning: result)
    }
}

/// LUMIX WiFi 遥控客户端（cam.cgi 协议，社区逆向，GX9 实测可用）
/// 协议参考：github.com/cleverfox/lumixproto、hadim/lumitrol，
/// 握手轮询语义按 lumix-remote（sapoepsilon/lumix-remote）实测：相机收到 req_acc 后
/// 先回 ok_under_research（屏上弹确认），用户在相机上按「是」后才回 ok,⋯，须 1 秒轮询等批准。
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
    /// 握手已发出、正在等用户在相机屏幕上按「是」
    @Published var approvalWaiting = false
    /// v13：断线自动重连进行中（UI 显示状态；手动断开后不会自动重连）
    @Published var reconnecting = false
    @Published var reconnectAttempt = 0
    /// 重连成功回调（实时上传据此立刻补传）
    var onReconnected: (() -> Void)?
    /// 用户想要保持连接（点过连接且没手动断开）；热点回来时据此自动重连
    private var wantsConnection = false
    private var reconnectTask: Task<Void, Never>?
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    /// 在途 HTTP 事务强引用：NWConnection 必须有人一直拿着，否则请求发不出去（见文件头注释）
    private var activeTransaction: WiFiHTTPTransaction?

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
                if !ok && self.connected {
                    self.connected = false
                    self.appendLog("连接已断开，热点回来后将自动重连")
                }
                if ok && self.wantsConnection && !self.connected && !self.busy {
                    self.startReconnect()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "lutix.path"))
    }

    private func appendLog(_ s: String) {
        log.insert(s, at: 0)
        if log.count > 150 { log.removeLast(log.count - 150) }
    }

    /// 通过 WiFi 接口直发 HTTP GET，返回响应体
    func request(_ query: String, timeout: Double = 8, quiet: Bool = false) async -> String {
        let path = "/cam.cgi?" + query
        if !quiet { appendLog("→ \(query)") }
        guard wifiReady else {
            let msg = "✗ 手机未连接相机热点（WiFi 接口不可用）：请到 设置→WLAN 连接 GX9-XXXXXX"
            if !quiet { appendLog(msg) }
            return "error: \(msg)"
        }
        let result: String = await withCheckedContinuation { continuation in
            let params = NWParameters.tcp
            params.requiredInterfaceType = .wifi   // 关键：强制走 WiFi，杜绝蜂窝劫持
            let conn = NWConnection(host: NWEndpoint.Host(Self.host), port: 80, using: params)
            let tx = WiFiHTTPTransaction(conn: conn, path: path, host: Self.host, continuation: continuation) { [weak self] in
                Task { @MainActor in self?.activeTransaction = nil }
            }
            // 强持有事务直到它 finish，否则 NWConnection 提前释放、请求永不发出（v4 根因）
            self.activeTransaction = tx
            tx.start(queue: reqQueue, timeout: timeout)
        }
        if !quiet { appendLog("← \(result.prefix(400))") }
        return result
    }

    // MARK: - 连接

    /// 手动连接（用户点「连接」）
    func connect() async {
        wantsConnection = true
        reconnectTask?.cancel()
        reconnecting = false
        _ = await connectInternal(approvalTimeout: 60, requestTimeout: 8)
    }

    /// 断线自动重连：退避重试（2/4/8/16/30 秒），最多 5 次，不无限刷屏。
    /// 相机屏确认等待走 approvalWaiting，UI 上看得见；手动断开会取消这里。
    private func startReconnect() {
        guard wantsConnection, !connected, reconnectTask == nil else { return }
        reconnecting = true
        reconnectTask = Task { [weak self] in
            let delays: [UInt64] = [2, 4, 8, 16, 30]
            for (index, delay) in delays.enumerated() {
                guard let self = self, !Task.isCancelled, self.wantsConnection, !self.connected else { break }
                self.reconnectAttempt = index + 1
                self.appendLog("🔄 自动重连第 \(index + 1)/\(delays.count) 次（等相机热点/确认）…")
                if await self.connectInternal(approvalTimeout: 25, requestTimeout: 3) {
                    self.appendLog("✅ 自动重连成功")
                    self.onReconnected?()
                    break
                }
                if index < delays.count - 1 {
                    try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                }
            }
            if let self = self {
                if !self.connected && self.wantsConnection {
                    self.appendLog("自动重连 5 次未成功，已停下；确认相机显示「等待连接」后手动点「连接」")
                }
                self.reconnecting = false
                self.reconnectAttempt = 0
                self.reconnectTask = nil
            }
        }
    }

    /// 握手本体：轮询 req_acc 等相机屏确认。连续无响应 3 次判相机不在场、提前放弃
    /// （自动重连时手机可能连的是家里 WiFi，不能每轮都干等满窗口）。
    @discardableResult
    private func connectInternal(approvalTimeout: Double, requestTimeout: Double) async -> Bool {
        busy = true
        defer { busy = false; approvalWaiting = false }
        // 先做体检：WiFi 接口不可用就别浪费时间敲相机了
        for wait in 1...10 {
            if wifiReady { break }
            if wait == 1 { appendLog("⏳ 等待手机连上相机热点…（设置→WLAN→GX9-XXXXXX）") }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        guard wifiReady else {
            appendLog("✗ 10 秒内没等到相机热点，连接取消。请先连 WiFi 再点连接相机")
            return false
        }
        // 握手轮询：相机收到 req_acc 后先回 ok_under_research（屏上弹确认），
        // 用户在相机上按「是」后才回 ok,⋯。单次请求应很快返回，靠 1 秒轮询等批准。
        // 成功体为纯文本 ok,<相机名>,remote,encrypted；XML 的 <result>ok</result> 是其他命令的格式。
        let deadline = Date().addingTimeInterval(approvalTimeout)
        var granted = false
        var firstPoll = true
        var consecutiveErrors = 0
        while Date() < deadline {
            if Task.isCancelled { return false }
            let r = await request("mode=accctrl&type=req_acc&value=\(clientUUID)&value2=LUTix",
                                  timeout: requestTimeout, quiet: !firstPoll)
            firstPoll = false
            let body = r.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasPrefix("ok,") || body == "ok" { granted = true; break }
            if body.hasPrefix("ok_under_research") {
                consecutiveErrors = 0
                if !approvalWaiting {
                    approvalWaiting = true
                    appendLog("⏳ 相机正在等确认：请在相机屏幕上按「是」")
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                continue
            }
            if r.contains("Forbidden") {
                appendLog("连接被相机拒绝（403）：请在相机屏幕上确认允许本设备连接")
                return false
            }
            if body.contains("err_user_refused") {
                appendLog("相机拒绝了连接：请在相机上重新发起连接并按「是」")
                return false
            }
            // 超时/无响应：相机可能刚切到等待界面，等 1 秒再试；
            // 但连续 3 次无响应多半是相机不在这个 WiFi 上，提前放弃本轮
            consecutiveErrors += 1
            if consecutiveErrors >= 3 {
                appendLog("相机无响应（热点对吗？相机显示「等待连接」吗？）")
                return false
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        approvalWaiting = false
        guard granted else {
            // 放弃时通知相机取消等待，别让它一直挂着确认框
            _ = await request("mode=accctrl&type=req_acc_can&value=\(clientUUID)", timeout: 5, quiet: true)
            appendLog("连接超时（相机未确认）：请确认相机显示「等待连接」，再点一次连接相机")
            return false
        }
        connected = true
        _ = await request("mode=setsetting&type=device_name&value=LUTix")
        await refreshState()
        appendLog("✅ 握手成功，遥控就绪")
        return true
    }

    func disconnect() async {
        wantsConnection = false
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnecting = false
        reconnectAttempt = 0
        _ = await request("mode=camcmd&value=playmode")
        connected = false
    }

    /// 实时上传切到播放模式读完卡后，把相机切回拍摄模式并重启取景流（尽量少打断遥控）
    func restoreRemoteMode() async {
        guard connected, !isRecording else { return }
        _ = await request("mode=camcmd&value=recmode", quiet: true)
        await startLiveView()
    }

    func refreshState() async {
        stateText = await request("mode=getstate")
    }

    // MARK: - 拍摄

    func takePhoto() async {
        // 与实时上传/手动下载互斥：传图切播放模式时拍照排队，避免模式打架
        await CameraGate.shared.acquire(.shoot)
        busy = true
        _ = await request("mode=camcmd&value=recmode")
        let r = await request("mode=camcmd&value=snapshot")
        if r.contains("err_busy") { appendLog("相机忙，稍后再试") }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        _ = await request("mode=camcmd&value=playmode")
        busy = false
        await CameraGate.shared.release(.shoot)
    }

    func toggleVideo() async {
        busy = true
        defer { busy = false }
        if isRecording {
            _ = await request("mode=camcmd&value=video_recstop")
            isRecording = false
            await CameraGate.shared.setRecording(false)
            await CameraGate.shared.release(.recording)
            _ = await request("mode=camcmd&value=playmode")
        } else {
            // 录像整段持门：期间实时上传/浏览不切模式打断录像
            guard await CameraGate.shared.tryAcquire(.recording) else {
                appendLog("相机正忙（传图/浏览中），稍后再录像")
                return
            }
            _ = await request("mode=camcmd&value=recmode")
            let r = await request("mode=camcmd&value=video_recstart")
            isRecording = !r.contains("err")
            await CameraGate.shared.setRecording(isRecording)
            if !isRecording {
                await CameraGate.shared.release(.recording)
            }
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
