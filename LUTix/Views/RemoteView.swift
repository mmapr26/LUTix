import SwiftUI

struct RemoteView: View {
    @StateObject private var camera = LumixCamera()
    @StateObject private var live = LiveViewClient()

    @State private var iso = "auto"
    @State private var ev = EVOption.all[12] // 0 EV
    @State private var aperture: Double = 2.8
    @State private var showGuide = true

    private let isoOptions = ["auto", "100", "200", "400", "800", "1600", "3200", "6400", "12800", "25600"]

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                connectionBar
                liveViewArea
                shutterControls
                parameterControls
                if !camera.stateText.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("相机状态").font(.caption.bold()).foregroundStyle(.secondary)
                        Text(camera.stateText).font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary).lineLimit(6)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                console
            }
            .padding()
        }
        .navigationTitle("相机遥控")
    }

    // MARK: - 连接

    private var connectionBar: some View {
        VStack(spacing: 8) {
            HStack {
                Circle()
                    .fill(camera.connected ? Color.green : Color.gray)
                    .frame(width: 10, height: 10)
                Text(camera.connected ? "已连接" : "未连接")
                Spacer()
                Button(camera.busy ? "连接中…" : (camera.connected ? "断开" : "连接相机")) {
                    Task { await toggleConnection() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(camera.busy)
            }
            // WiFi 体检条：手机是否连着相机热点，一眼可见
            HStack(spacing: 8) {
                Image(systemName: camera.wifiReady ? "wifi" : "wifi.slash")
                    .foregroundStyle(camera.wifiReady ? .green : .red)
                Text(camera.wifiReady ? "手机 WiFi 接口就绪（已连相机热点）" : "手机未连接相机热点：设置 → WLAN → 选 GX9-XXXXXX")
                    .font(.footnote)
                    .foregroundStyle(camera.wifiReady ? .green : .red)
                Spacer()
            }
            .padding(8)
            .background(camera.wifiReady ? Color.green.opacity(0.1) : Color.red.opacity(0.1),
                        in: RoundedRectangle(cornerRadius: 8))
            // 批准提示：握手已发出，等用户在相机屏幕上按「是」
            if camera.approvalWaiting {
                HStack(spacing: 8) {
                    Image(systemName: "hand.tap")
                        .foregroundStyle(.orange)
                    Text("已发送连接请求，请在相机屏幕上按「是」")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    Spacer()
                }
                .padding(8)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
            if showGuide {
                VStack(alignment: .leading, spacing: 4) {
                    Text("① 相机菜单 → 设置 → WiFi → WiFi功能 → 新连接 → 遥控拍摄和查看，等相机显示「等待连接」")
                    Text("② 手机「设置 → WLAN」连接相机热点 GX9-XXXXXX（无互联网选「仍然连接」；看上方体检条变绿）")
                    Text("③ 体检条变绿后点「连接相机」，相机屏幕若弹确认选「是」")
                    Text("④ 拍完的照片在「浏览」页可直接下载")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func toggleConnection() async {
        if camera.connected {
            await camera.stopLiveView()
            live.stop()
            await camera.disconnect()
        } else {
            await camera.connect()
            if camera.connected {
                live.start(port: LumixCamera.liveViewPort)
                await camera.startLiveView()
            }
        }
    }

    // MARK: - 实时取景 + 触屏对焦

    private var liveViewArea: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let img = live.frame {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                            handleTapFocus(at: value.location, in: geo.size, image: img)
                        })
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "viewfinder").font(.largeTitle).foregroundStyle(.gray)
                        Text(live.isStreaming ? "等待画面…" : "连接后开启实时取景")
                            .font(.footnote).foregroundStyle(.gray)
                    }
                }
                if camera.isRecording {
                    Text("● REC")
                        .font(.caption.bold()).foregroundColor(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.red, in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .frame(height: 280)
    }

    /// 把点击位置按比例映射到相机触摸屏坐标系（此处按 640×360 估算，实机若偏移可调）
    private func handleTapFocus(at point: CGPoint, in size: CGSize, image: UIImage) {
        guard camera.connected else { return }
        let fx = point.x / max(size.width, 1)
        let fy = point.y / max(size.height, 1)
        let x = Int((fx * 640).rounded())
        let y = Int((fy * 360).rounded())
        Task { await camera.touchFocus(x: x, y: y) }
    }

    // MARK: - 快门 / 录像

    private var shutterControls: some View {
        HStack(spacing: 44) {
            Button {
                Task { await camera.toggleVideo() }
            } label: {
                Circle()
                    .fill(camera.isRecording ? Color.red : Color.red.opacity(0.15))
                    .frame(width: 56, height: 56)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(camera.isRecording ? Color.white : Color.red)
                            .frame(width: 22, height: 22)
                    )
            }
            .disabled(!camera.connected || camera.busy)

            Button {
                Task { await camera.takePhoto() }
            } label: {
                ZStack {
                    Circle().stroke(.orange, lineWidth: 4).frame(width: 92, height: 92)
                    Circle().fill(.orange).frame(width: 74, height: 74)
                    Image(systemName: "camera").font(.title2).foregroundColor(.white)
                }
            }
            .disabled(!camera.connected || camera.busy)
            .scaleEffect(camera.busy ? 0.92 : 1)
            .animation(.easeInOut(duration: 0.15), value: camera.busy)

            Button {
                Task { await camera.refreshState() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 56, height: 56)
            }
            .disabled(!camera.connected)
        }
    }

    // MARK: - 参数

    private var parameterControls: some View {
        VStack(spacing: 10) {
            HStack {
                Menu("ISO \(iso)") {
                    ForEach(isoOptions, id: \.self) { v in
                        Button(v) {
                            iso = v
                            Task { await camera.setISO(v) }
                        }
                    }
                }
                Spacer()
                Menu("EV \(ev.label)") {
                    ForEach(EVOption.all) { opt in
                        Button(opt.label) {
                            ev = opt
                            Task { await camera.setExposure(opt.value) }
                        }
                    }
                }
            }
            .buttonStyle(.bordered)

            HStack {
                Text("光圈 f/\(String(format: "%.1f", aperture))")
                    .font(.footnote).foregroundStyle(.secondary)
                Slider(value: $aperture, in: 1.7...16, step: 0.1) { editing in
                    if !editing {
                        Task { await camera.setAperture(aperture) }
                    }
                }
            }
            Text("参数仅在使用 A / M 拍摄档且相机未进入菜单时生效；无效时相机会返回 err_reject")
                .font(.caption2).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 控制台

    private var console: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("通信日志").font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(Array(camera.log.prefix(20).enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
