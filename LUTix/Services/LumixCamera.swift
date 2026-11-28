import Foundation

/// LUMIX WiFi 遥控客户端（cam.cgi 协议，社区逆向，GX9 实测可用）
/// 协议参考：github.com/cleverfox/lumixproto、hadim/lumitrol
@MainActor
final class LumixCamera: ObservableObject {
    static let host = "192.168.54.1"
    static let liveViewPort: UInt16 = 49152
    private let base = URL(string: "http://192.168.54.1")!

    @Published var connected = false
    @Published var busy = false
    @Published var isRecording = false
    @Published var stateText = ""
    @Published var log: [String] = []

    private let session: URLSession
    /// LUMIX 认可的通用客户端 UUID（社区通用值）
    private let clientUUID = "4D454930-0100-1000-8001-02FA000430C6"

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 12
        // 只走 WiFi：防止 iOS 在相机热点「无互联网」时把请求偷偷路由到蜂窝网络
        cfg.allowsCellularAccess = false
        session = URLSession(configuration: cfg)
    }

    private func appendLog(_ s: String) {
        log.insert(s, at: 0)
        if log.count > 150 { log.removeLast(log.count - 150) }
    }

    func request(_ query: String) async -> String {
        var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        comps.query = query
        guard let url = comps.url else { return "error: bad url" }
        do {
            let (data, _) = try await session.data(from: url)
            let body = String(data: data, encoding: .utf8) ?? "(二进制)"
            appendLog("→ \(query)\n← \(body)")
            return body
        } catch {
            appendLog("→ \(query)\n✗ \(error.localizedDescription)")
            return "error: \(error.localizedDescription)"
        }
    }

    // MARK: - 连接

    func connect() async {
        busy = true
        defer { busy = false }
        let r = await request("mode=accctrl&type=req_acc&value=\(clientUUID)&value2=LUTix")
        // 相机成功时返回 <camrply><result>ok</result>…，失败时返回 403 Forbidden 页面
        connected = r.contains("ok") && !r.contains("Forbidden")
        if connected {
            _ = await request("mode=setsetting&type=device_name&value=LUTix")
            await refreshState()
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
