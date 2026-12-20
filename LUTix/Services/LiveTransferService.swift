import Foundation
import UIKit

/// v13：实时上传——连着相机热点时，拍完自动把新照片传到手机存入指定相册。
///
/// 设计要点：
/// - 开启时先扫一遍最新文件夹记基线（现有文件 ID 全部记为已知），只传开启后新拍的；
///   每次手动重新开启都重新记基线，关掉期间拍的不会被补传。
/// - 已知/已传 ID 持久化（UserDefaults，上限 2000 条截断），App 重启、断线重连、
///   回前台后只补传没传过的，不重复。
/// - 每约 5 秒轮询最新两个文件夹；先不切模式试读 CDS，读不到才切播放模式，
///   传完把相机切回拍摄模式并重启取景流，尽量少打断遥控（真机效果待验证）。
/// - 与手动浏览/下载/拍照/录像过 CameraGate 互斥：门忙或录像中就跳过这一轮。
/// - 只自动传 JPG；同名 RAW 配对（P1000123.RW2 + .JPG）一并传。视频不自动传（太大），
///   仍可在浏览页手动下载。
/// - App 进后台暂停轮询（iOS 后台限制），回前台立刻补传。
@MainActor
final class LiveTransferService: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var statusText = "实时上传未开启"
    @Published private(set) var transferredCount = 0
    @Published private(set) var isTransferring = false

    private weak var camera: LumixCamera?
    private weak var browser: MediaBrowser?
    private var pollTask: Task<Void, Never>?
    private var appActive = true
    private var baselinePending = false
    private var knownIDs: [String] = []
    private var knownSet: Set<String> = []

    private enum Keys {
        static let enabled = "lutix.liveTransfer.enabled"
        static let knownIDs = "lutix.liveTransfer.knownIDs"
        static let baselineEstablished = "lutix.liveTransfer.baselineEstablished"
    }
    private let knownCap = 2000

    init() {
        let d = UserDefaults.standard
        knownIDs = d.stringArray(forKey: Keys.knownIDs) ?? []
        knownSet = Set(knownIDs)
        enabled = d.bool(forKey: Keys.enabled)
        // App 重启时开关还开着：不重新记基线，关 App 期间新拍的要补传；
        // 但从没建立过基线（第一次开就杀了 App）则先记基线，免得把旧图全传一遍
        baselinePending = enabled && !d.bool(forKey: Keys.baselineEstablished)
        if enabled {
            statusText = "实时上传已开启，等待连接相机热点…"
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.setAppActive(true) }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.setAppActive(false) }
        }
    }

    func configure(camera: LumixCamera, browser: MediaBrowser) {
        self.camera = camera
        self.browser = browser
        camera.onReconnected = { [weak self] in
            Task { @MainActor in self?.kick() }
        }
        if enabled { startPolling() }
    }

    /// 用户拨动开关。开启时重新记基线：只传开启之后新拍的。
    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Keys.enabled)
        if on {
            baselinePending = true
            transferredCount = 0
            statusText = "实时上传已开启，正在记录相机现有照片（只传之后新拍的）…"
            startPolling()
            kick()
        } else {
            pollTask?.cancel()
            pollTask = nil
            isTransferring = false
            statusText = "实时上传未开启"
        }
    }

    func setAppActive(_ active: Bool) {
        appActive = active
        if active && enabled {
            statusText = "实时上传已开启，正在检查有没有漏传的照片…"
            kick()
        }
    }

    /// 立刻跑一轮（回前台/重连成功/刚开启时用，不等 5 秒轮询）
    func kick() {
        guard enabled else { return }
        if pollTask == nil { startPolling() }
        Task { await pollOnce() }
    }

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self = self, self.enabled else { break }
                await self.pollOnce()
            }
            self?.pollTask = nil
        }
    }

    private func pollOnce() async {
        guard enabled, appActive, let camera, let browser else { return }
        guard camera.wifiReady else {
            statusText = "实时上传已开启，等待连接相机热点…"
            return
        }
        if camera.isRecording {
            statusText = "录像中，实时上传暂停（录完自动继续）"
            return
        }
        // 门忙（手动浏览/下载/拍照/录像）就跳过这轮，不排队抢相机
        guard await CameraGate.shared.tryAcquire(.liveTransfer) else { return }
        defer { Task { await CameraGate.shared.release(.liveTransfer) } }
        if await CameraGate.shared.isRecording { return }

        guard let scan = await browser.scanLatest() else {
            statusText = "实时上传已开启，暂时读不到相机存储（相机显示「等待连接」吗？），稍后自动重试"
            return
        }

        let scanned = scan.items
        // 基线：现有文件全部记为已知，一张都不传（没读全就等下轮，防旧图误传）
        if baselinePending {
            guard scan.complete else {
                statusText = "实时上传已开启，正在记录相机现有照片…"
                return
            }
            for item in scanned { remember(item.id) }
            baselinePending = false
            UserDefaults.standard.set(true, forKey: Keys.baselineEstablished)
            statusText = "实时上传已开启，已记录现有 \(scanned.count) 个文件，之后新拍的自动传到相册「\(PhotoSaver.shared.albumName)」"
            await camera.restoreRemoteMode()
            return
        }

        // 新文件：JPG 必传；RAW 只在同名 JPG 也是新文件时配对一并传；视频不自动传
        let fresh = scanned.filter { !knownSet.contains($0.id) }
        let freshJPGBases = Set(fresh.filter { $0.isJPEG }.map { $0.baseName })
        let targets = fresh
            .filter { $0.isJPEG || ($0.isRAW && freshJPGBases.contains($0.baseName)) }
            .sorted { $0.title < $1.title }   // 先拍的先传

        if targets.isEmpty {
            statusText = transferredCount > 0
                ? "实时上传已开启，已自动传 \(transferredCount) 个文件，等待新照片…"
                : "实时上传已开启，等待新照片…"
            await camera.restoreRemoteMode()
            return
        }

        isTransferring = true
        var doneThisRound = 0
        for (index, item) in targets.enumerated() {
            if !enabled || Task.isCancelled { break }
            statusText = "实时上传中 \(index + 1)/\(targets.count)：\(item.fileName)"
            let result = await browser.downloadInternal(item)
            if MediaBrowser.isSaveSuccess(result) {
                remember(item.id)
                transferredCount += 1
                doneThisRound += 1
            } else {
                // 失败不记已知，下轮轮询自动重试（断线补传靠这个）
                statusText = "实时上传失败：\(item.fileName)，稍后自动重试"
            }
        }
        isTransferring = false
        if doneThisRound > 0 {
            statusText = "实时上传已开启，已自动传 \(transferredCount) 个文件到相册「\(PhotoSaver.shared.albumName)」"
        }
        await camera.restoreRemoteMode()
    }

    private func remember(_ id: String) {
        guard !knownSet.contains(id) else { return }
        knownSet.insert(id)
        knownIDs.append(id)
        if knownIDs.count > knownCap {
            let dropped = knownIDs.prefix(knownIDs.count - knownCap)
            knownSet.subtract(dropped)
            knownIDs.removeFirst(knownIDs.count - knownCap)
        }
        UserDefaults.standard.set(knownIDs, forKey: Keys.knownIDs)
    }
}
