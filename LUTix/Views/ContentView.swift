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
        .onChange(of: gradeStore.incomingToken) { _ in tab = 2 }
    }
}

#Preview {
    ContentView()
}
