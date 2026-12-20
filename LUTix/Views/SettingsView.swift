import SwiftUI

/// 「我的」页：保存相册选择（v13）、版本与检查更新（AltStore 安装）。
struct SettingsView: View {
    @StateObject private var checker = UpdateChecker()
    @EnvironmentObject private var photoSaver: PhotoSaver
    @EnvironmentObject private var liveTransfer: LiveTransferService
    @State private var albums: [PhotoSaver.AlbumInfo] = []
    @State private var newAlbumName = ""
    @State private var albumMessage = ""
    @State private var loadingAlbums = false

    var body: some View {
        NavigationView {
            List {
                Section("保存相册") {
                    HStack {
                        Text("当前指定相册")
                        Spacer()
                        Text("「\(photoSaver.albumName)」")
                            .foregroundColor(.secondary)
                    }
                    Text("下载、实时上传、套 LUT 导出、视频和 RAW 都存入这个相册。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Text(photoSaver.authStatusText)
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    if albums.isEmpty {
                        Button(loadingAlbums ? "正在读取相册…" : "选择已有相册") {
                            Task { await loadAlbums() }
                        }
                        .glassButton()
                        .disabled(loadingAlbums)
                    } else {
                        ForEach(albums) { album in
                            Button {
                                photoSaver.selectAlbum(id: album.id, name: album.name)
                                albumMessage = "已设为保存相册「\(album.name)」"
                            } label: {
                                HStack {
                                    Text(album.name)
                                        .foregroundColor(.primary)
                                    Spacer()
                                    if album.id == photoSaver.albumID {
                                        Image(systemName: "checkmark")
                                            .foregroundColor(.orange)
                                    }
                                }
                            }
                        }
                        Button("刷新相册列表") {
                            Task { await loadAlbums() }
                        }
                        .glassButton()
                        .disabled(loadingAlbums)
                    }

                    HStack {
                        TextField("新相册名（如 GX9）", text: $newAlbumName)
                            .textInputAutocapitalization(.never)
                        Button("新建并使用") {
                            Task {
                                albumMessage = await photoSaver.createAlbum(name: newAlbumName)
                                newAlbumName = ""
                                await loadAlbums()
                            }
                        }
                        .glassButton(prominent: true)
                        .disabled(newAlbumName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    if !albumMessage.isEmpty {
                        Text(albumMessage)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

                Section("实时上传") {
                    Toggle(isOn: Binding(
                        get: { liveTransfer.enabled },
                        set: { liveTransfer.setEnabled($0) }
                    )) {
                        Text("实时上传")
                    }
                    Text(liveTransfer.statusText)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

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
                    .glassButton()
                    .disabled(checker.state == .checking)
                }

                Section("更新方式（AltStore）") {
                    Text("有新版时点「下载安装包」，Safari 下好 IPA 后打开 AltStore，点左上角「+」导入这个 IPA 覆盖安装（数据和 LUT 库都在）。安装和续期时手机要和开着 AltServer 的 Mac 连同一个 Wi-Fi；免费签名 7 天到期，在同一 Wi-Fi 下 AltStore 会自动续。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                if case .updateAvailable(let version, let notes, let ipaURL) = checker.state {
                    Section("发现新版 v\(version)") {
                        Text(notes)
                            .font(.footnote)
                        Button("下载安装包") { checker.openDownload(ipaURL) }
                        .glassButton(prominent: true)
                    }
                } else if checker.state == .upToDate {
                    Section { Text("已经是最新版").foregroundColor(.secondary) }
                } else if case .failed(let message) = checker.state {
                    Section { Text(message).foregroundColor(.secondary) }
                }
            }
            .navigationTitle("我的")
            .onAppear { photoSaver.refreshAuthText() }
        }
    }

    private func loadAlbums() async {
        loadingAlbums = true
        albums = await photoSaver.listAlbums()
        loadingAlbums = false
        if albums.isEmpty {
            albumMessage = "没读到相册：需要给 LUTix「所有照片」权限（设置 → 隐私与安全性 → 照片）。不授权也能保存，会先存「最近项目」。"
        }
    }
}
