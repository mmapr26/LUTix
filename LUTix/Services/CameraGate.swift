import Foundation

/// v13：相机操作互斥门。
///
/// GX9 的拍摄（recmode）与读卡（playmode + UPnP CDS）是两个模式，
/// 实时上传轮询、手动浏览、手动下载、遥控拍照、录像如果同时发命令会互相打架
/// （切模式、冲垮相机那台弱 HTTP 服务器）。所有占用相机的操作先过这道门：
/// - 实时上传轮询用 tryAcquire：门忙就跳过这一轮，5 秒后再试，不排队抢。
/// - 手动浏览/下载/拍照用 acquire：排队等门空出来再执行（FIFO）。
/// - 录像期间 recording 标志为 true，实时上传直接跳过（录像中切 playmode 会打断录像）。
actor CameraGate {
    static let shared = CameraGate()

    enum Owner: String {
        case browse = "手动浏览"
        case manualDownload = "手动下载"
        case liveTransfer = "实时上传"
        case shoot = "遥控拍照"
        case recording = "录像"
    }

    private var current: Owner?
    private var waiters: [(owner: Owner, continuation: CheckedContinuation<Void, Never>)] = []
    private(set) var isRecording = false

    var currentOwnerName: String? { current?.rawValue }
    var isBusy: Bool { current != nil }

    /// 抢不到就返回 false（实时上传轮询用）
    func tryAcquire(_ owner: Owner) -> Bool {
        guard current == nil else { return false }
        current = owner
        return true
    }

    /// 排队等到门空出来（手动操作用）；同一 owner 重入直接放行，避免自锁
    func acquire(_ owner: Owner) async {
        if current == nil || current == owner {
            current = owner
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append((owner: owner, continuation: continuation))
        }
    }

    func release(_ owner: Owner) {
        guard current == owner else { return }
        if let next = waiters.first {
            waiters.removeFirst()
            current = next.owner
            next.continuation.resume()
        } else {
            current = nil
        }
    }

    func setRecording(_ value: Bool) {
        isRecording = value
    }
}
