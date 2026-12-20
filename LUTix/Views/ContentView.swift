import SwiftUI

struct ContentView: View {
    // 相机连接/浏览/实时上传全局共享（实时上传要同时用相机状态与浏览下载，
    // 各 tab 各自建实例会互相打架）
    @StateObject private var camera = LumixCamera()
    @StateObject private var browser = MediaBrowser()
    @StateObject private var liveTransfer = LiveTransferService()
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            MediaBrowserView()
                .tabItem { Label("浏览", systemImage: "photo.on.rectangle.angled") }
                .tag(0)
            SettingsView()
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
                .tag(1)
        }
        .tint(.orange)
        .preferredColorScheme(.light)
        .environmentObject(camera)
        .environmentObject(browser)
        .environmentObject(liveTransfer)
        .environmentObject(PhotoSaver.shared)
        .onAppear {
            liveTransfer.configure(camera: camera, browser: browser)
        }
    }
}

#Preview {
    ContentView()
}
