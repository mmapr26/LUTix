import SwiftUI

struct RemoteView: View {
    @EnvironmentObject private var camera: LumixCamera
    @EnvironmentObject private var liveTransfer: LiveTransferService
    @StateObject private var live = LiveViewClient()

    @State private var iso = "auto"
    @State private var ev = EVOption.all[12] // 0 EV
    @State private var aperture: Double = 2.8
    @State private var showGuide = true
    @State private var showConsole = false

    private let isoOptions = ["auto", "100", "200", "400", "800", "1600", "3200", "6400", "12800", "25600"]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                cameraCard
                liveTransferCard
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
                    .padding(12)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                }
                consoleSection
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("遥控拍摄")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - 相机卡片（Lumix Lab 风格：机身 + 状态 + 连接按钮）

    private var cameraCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.black.opacity(0.06))
                        .frame(width: 44, height: 44)
                    Image(systemName: "camera.fill").font(.title3).foregroundColor(.black)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("LUMIX GX9").font(.headline)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(camera.connected ? Color.green : Color.gray)
                            .frame(width: 8, height: 8)
                        Text(camera.connected ? "已连接 · WiFi 遥控" : (camera.reconnecting ? "断线自动重连中（第 \(camera.reconnectAttempt)/5 次）…" : "未连接"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(camera.reconnecting ? "取消重连" : (camera.busy ? "连接中…" : (camera.connected ? "断开" : "连接"))) {
                    Task { await toggleConnection() }
                }
                .glassButton(prominent: true)
                .disabled(camera.busy && !camera.reconnecting)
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
            DisclosureGroup("连接步骤", isExpanded: $showGuide) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("① 相机菜单 → 设置 → WiFi → WiFi功能 → 新连接 → 遥控拍摄和查看，等相机显示「等待连接」")
                    Text("② 手机「设置 → WLAN」连接相机热点 GX9-XXXXXX（无互联网选「仍然连接」；看上方体检条变绿）")
                    Text("③ 体检条变绿后点「连接」，相机屏幕若弹确认选「是」")
                    Text("④ 拍完的照片在「浏览」页可直接下载")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            }
            .font(.footnote)
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
    }

    private func toggleConnection() async {
        if camera.connected || camera.reconnecting {
            // 手动断开/取消重连后不再自动重连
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

    // MARK: - 实时上传（v13）

    private var liveTransferCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { liveTransfer.enabled },
                set: { liveTransfer.setEnabled($0) }
            )) {
                Label("实时上传", systemImage: "arrow.up.circle.fill")
                    .font(.subheadline.bold())
            }
            Text(liveTransfer.statusText)
                .font(.footnote)
                .foregroundStyle(liveTransfer.enabled ? .primary : .secondary)
            Text("开启后新拍的 JPG 自动传到指定相册（同名 RAW 一并传，视频不自动传）。传图时相机短暂切到播放模式，取景画面可能停几秒；App 切后台暂停，回前台自动补传。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
        .onChange(of: camera.connected) { connected in
            // 自动重连成功后恢复实时取景
            if connected {
                live.start(port: LumixCamera.liveViewPort)
                Task { await camera.startLiveView() }
            }
        }
    }

    // MARK: - 实时取景 + 触屏对焦（取景框角标 + 底部参数 HUD）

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
                viewfinderCorners
                if camera.isRecording {
                    Text("● REC")
                        .font(.caption.bold()).foregroundColor(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .glassCapsule(tint: .red)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(10)
                }
                if camera.connected {
                    HStack(spacing: 6) {
                        hudChip("ISO \(iso)")
                        hudChip("EV \(ev.label)")
                        hudChip(String(format: "f/%.1f", aperture))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
        .frame(height: 300)
    }

    /// 取景框四角的角标线
    private var viewfinderCorners: some View {
        GeometryReader { g in
            let w: CGFloat = 26, l: CGFloat = 3, m: CGFloat = 10
            Path { p in
                p.move(to: CGPoint(x: m, y: m + w)); p.addLine(to: CGPoint(x: m, y: m)); p.addLine(to: CGPoint(x: m + w, y: m))
                p.move(to: CGPoint(x: g.size.width - m - w, y: m)); p.addLine(to: CGPoint(x: g.size.width - m, y: m)); p.addLine(to: CGPoint(x: g.size.width - m, y: m + w))
                p.move(to: CGPoint(x: m, y: g.size.height - m - w)); p.addLine(to: CGPoint(x: m, y: g.size.height - m)); p.addLine(to: CGPoint(x: m + w, y: g.size.height - m))
                p.move(to: CGPoint(x: g.size.width - m - w, y: g.size.height - m)); p.addLine(to: CGPoint(x: g.size.width - m, y: g.size.height - m)); p.addLine(to: CGPoint(x: g.size.width - m, y: g.size.height - m - w))
            }
            .stroke(Color.white.opacity(0.65), style: StrokeStyle(lineWidth: l, lineCap: .round, lineJoin: .round))
        }
    }

    private func hudChip(_ text: String) -> some View {
        Text(text)
            .font(.caption2.monospaced())
            .padding(.horizontal, 8).padding(.vertical, 4)
            .glassCapsule(dark: true)
            .foregroundColor(.white)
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

    // MARK: - 快门 / 录像（白色快门键，像真相机）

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
                    Circle().stroke(Color.primary.opacity(0.30), lineWidth: 4).frame(width: 92, height: 92)
                    Circle().fill(.ultraThinMaterial).frame(width: 74, height: 74)
                        .overlay(Circle().stroke(Color.white.opacity(0.65), lineWidth: 1))
                        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                }
            }
            .disabled(!camera.connected || camera.busy)
            .scaleEffect(camera.busy ? 0.92 : 1)
            .animation(.easeInOut(duration: 0.15), value: camera.busy)

            Button {
                Task { await camera.refreshState() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .foregroundColor(.black)
                    .frame(width: 56, height: 56)
                    .glassCircle()
            }
            .disabled(!camera.connected)
        }
    }

    // MARK: - 参数（深色胶囊）

    private var parameterControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                paramMenu("ISO \(iso)") {
                    ForEach(isoOptions, id: \.self) { v in
                        Button(v) {
                            iso = v
                            Task { await camera.setISO(v) }
                        }
                    }
                }
                paramMenu("EV \(ev.label)") {
                    ForEach(EVOption.all) { opt in
                        Button(opt.label) {
                            ev = opt
                            Task { await camera.setExposure(opt.value) }
                        }
                    }
                }
                Spacer()
            }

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

    private func paramMenu<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        Menu(title) { content() }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassCapsule()
    }

    // MARK: - 控制台（默认收起）

    private var consoleSection: some View {
        DisclosureGroup("通信日志", isExpanded: $showConsole) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(camera.log.prefix(20).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.top, 4)
        }
        .font(.caption.bold())
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
