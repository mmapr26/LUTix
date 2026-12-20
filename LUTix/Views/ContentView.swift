import SwiftUI

/// 跨 tab 递照片：浏览页「套用 LUT」把原图递给调色页，并自动切过去
@MainActor
final class GradeStore: ObservableObject {
    @Published var incomingPhoto: UIImage?
    @Published var incomingToken = 0

    func send(_ image: UIImage) {
        incomingPhoto = image
        incomingToken += 1
    }
}

struct ContentView: View {
    @StateObject private var gradeStore = GradeStore()
    @StateObject private var lutLibrary = LUTLibraryStore()
    // v13：相机/浏览/实时上传提升为全局共享（实时上传要同时用相机状态与浏览下载，
    // 各 tab 各自建实例会互相打架）
    @StateObject private var camera = LumixCamera()
    @StateObject private var browser = MediaBrowser()
    @StateObject private var liveTransfer = LiveTransferService()
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            RemoteView()
                .tabItem { Label("遥控", systemImage: "camera.fill") }
                .tag(0)
            MediaBrowserView()
                .tabItem { Label("浏览", systemImage: "photo.on.rectangle.angled") }
                .tag(1)
            GradeView()
                .tabItem { Label("调色", systemImage: "camera.filters") }
                .tag(2)
            SettingsView()
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
                .tag(3)
        }
        .tint(.orange)
        .preferredColorScheme(.light)
        .environmentObject(gradeStore)
        .environmentObject(lutLibrary)
        .environmentObject(camera)
        .environmentObject(browser)
        .environmentObject(liveTransfer)
        .environmentObject(PhotoSaver.shared)
        .onChange(of: gradeStore.incomingToken) { _ in tab = 2 }
        .onAppear {
            liveTransfer.configure(camera: camera, browser: browser)
        }
    }
}

#Preview {
    ContentView()
}
