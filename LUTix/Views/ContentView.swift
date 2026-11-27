import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            GradeView()
                .tabItem { Label("调色", systemImage: "camera.filters") }
            RemoteView()
                .tabItem { Label("遥控", systemImage: "camera.fill") }
            MediaBrowserView()
                .tabItem { Label("浏览", systemImage: "photo.on.rectangle.angled") }
        }
        .tint(.orange)
    }
}

#Preview {
    ContentView()
}
