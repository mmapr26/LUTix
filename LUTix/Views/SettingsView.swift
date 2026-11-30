import SwiftUI

/// LUTix v12：新增「我的」页。只做两件事：显示当前版本、检查更新。
/// 接线（ContentView 加一个 tab 即可，见同目录 INTEGRATION.md）：
///   SettingsView().tabItem { Label("我的", systemImage: "person.crop.circle") }.tag(3)
struct SettingsView: View {
    @StateObject private var checker = UpdateChecker()

    var body: some View {
        NavigationView {
            List {
                Section("版本") {
                    HStack {
                        Text("当前版本")
                        Spacer()
                        Text("v\(checker.currentVersion)")
                            .foregroundColor(.secondary)
                    }
                    Button("检查更新") {
                        Task { await checker.check(showUpToDateToast: true) }
                    }
                    .disabled(checker.state == .checking)
                }

                Section("更新方式") {
                    Text("有新版时点「下载」，Safari 下好安装包后，在「文件」里分享到 SideStore 安装，不用连电脑。7 天有效期到了，在 SideStore 里点一下「刷新」就行，也不用连电脑。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                if case .updateAvailable(let version, let notes, let ipaURL) = checker.state {
                    Section("发现新版 v\(version)") {
                        Text(notes)
                            .font(.footnote)
                        Button("下载安装包") { checker.openDownload(ipaURL) }
                    }
                } else if checker.state == .upToDate {
                    Section { Text("已经是最新版").foregroundColor(.secondary) }
                } else if case .failed(let message) = checker.state {
                    Section { Text(message).foregroundColor(.secondary) }
                }
            }
            .navigationTitle("我的")
        }
    }
}
