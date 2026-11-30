import Foundation
import UIKit

/// LUTix v12：手机上检查更新。不装新包、不走电脑。
///
/// 原理：点「我的」页里的「检查更新」就拉一次
/// https://mmapr26.github.io/lutix/version.json，比对 MARKETING_VERSION。
/// 有新版就弹提示，点「下载」用 Safari 打开 ipa 链接，
/// 在「文件」里点分享 → SideStore（或 AltStore）安装，全程手机上完成。
/// 注意：App 自己不能替换自己，安装那一步必须由 SideStore/TestFlight 做，
/// 所以这个检查器只是「发现新版 + 一键拿到安装包」，不是自动升级。
@MainActor
final class UpdateChecker: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case updateAvailable(version: String, notes: String, ipaURL: URL)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    /// 公开托管在 mmapr26.github.io（公开仓库，和 Firebase 备考站不抢部署）
    static let versionURL = URL(string: "https://mmapr26.github.io/lutix/version.json")!

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    func check(showUpToDateToast: Bool = false) async {
        state = .checking
        do {
            let (data, response) = try await URLSession.shared.data(from: Self.versionURL)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let manifest = try JSONDecoder().decode(Manifest.self, from: data)
            if isNewer(manifest.version, than: currentVersion),
               let ipaURL = URL(string: manifest.ipa_url) {
                state = .updateAvailable(version: manifest.version, notes: manifest.notes, ipaURL: ipaURL)
            } else {
                state = showUpToDateToast ? .upToDate : .idle
            }
        } catch {
            state = .failed("检查更新失败，请连上网再试")
        }
    }

    /// 打开 ipa 下载链接（Safari 下载到「文件」，再分享到 SideStore 安装）
    func openDownload(_ url: URL) {
        UIApplication.shared.open(url)
    }

    private func isNewer(_ remote: String, than local: String) -> Bool {
        let r = remote.split(separator: ".").compactMap { Int($0) }
        let l = local.split(separator: ".").compactMap { Int($0) }
        for i in 0..<max(r.count, l.count) {
            let rv = i < r.count ? r[i] : 0
            let lv = i < l.count ? l[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }

    private struct Manifest: Decodable {
        let version: String
        let notes: String
        let ipa_url: String
    }
}
