import Foundation
import Network
import UIKit

/// 接收 LUMIX 实时取景 UDP MJPEG 流
///
/// 协议（社区逆向）：相机把画面按 UDP 分片发到本机端口（startstream 指定），
/// 每个数据报前 4 字节为帧序号（大端），其后为 JPEG 分片；序号变化即上一帧结束。
final class LiveViewClient: ObservableObject {
    @Published var frame: UIImage?
    @Published var isStreaming = false

    private var listener: NWListener?
    private var pending: [UInt32: Data] = [:]
    private var currentSeq: UInt32 = 0
    private var hasCurrent = false
    private let queue = DispatchQueue(label: "lutix.liveview")
    private let jpegSOI: [UInt8] = [0xFF, 0xD8]

    func start(port: UInt16) {
        stop()
        guard let p = NWEndpoint.Port(rawValue: port) else { return }
        do {
            let l = try NWListener(using: .udp, on: p)
            listener = l
            l.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async {
                    self?.isStreaming = (state == .ready)
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                guard let self = self else { return }
                conn.start(queue: self.queue)
                self.receive(conn)
            }
            l.start(queue: queue)
        } catch {
            DispatchQueue.main.async { self.isStreaming = false }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        pending.removeAll()
        hasCurrent = false
        DispatchQueue.main.async {
            self.isStreaming = false
            self.frame = nil
        }
    }

    private func receive(_ conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                self.handle(data)
                self.receive(conn)
            } else {
                conn.cancel()
            }
        }
    }

    private func handle(_ data: Data) {
        guard data.count > 8 else { return }
        let seq = data.prefix(4).withUnsafeBytes { $0.load(as: UInt32.self) }.bigEndian

        // JPEG 从偏移 4 开始（首片带 SOI 标记），中间分片固定偏移 8
        var payload: Data
        if data.dropFirst(4).starts(with: jpegSOI) {
            payload = data.dropFirst(4)
        } else {
            payload = data.dropFirst(8)
        }
        pending[seq, default: Data()].append(contentsOf: payload)

        if hasCurrent && seq != currentSeq {
            if let buf = pending.removeValue(forKey: currentSeq),
               buf.starts(with: jpegSOI), let img = UIImage(data: buf) {
                DispatchQueue.main.async { self.frame = img }
            }
            // 清理过期分片（落后或超前超过 8 个序号的都丢弃），防止内存累积
            pending = pending.filter { seq &- $0.key <= 8 || $0.key &- seq <= 8 }
        }
        currentSeq = seq
        hasCurrent = true
    }
}
