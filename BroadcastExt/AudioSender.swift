import Foundation
import Network

final class AudioSender: @unchecked Sendable {
    private var conn: NWConnection?
    private let queue = DispatchQueue(label: "audio.sender")
    private let lock = NSLock()
    private var seq: UInt32 = 0

    func start() {
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: AudioBridge.port)!, using: .udp)
        c.start(queue: queue)
        conn = c
    }

    func stop() {
        conn?.cancel()
        conn = nil
    }

    func send(_ pcm: Data) {
        var offset = 0
        while offset < pcm.count {
            let end = min(offset + AudioBridge.maxPayloadBytes, pcm.count)
            lock.lock(); let s = seq; seq &+= 1; lock.unlock()
            var packet = Data()
            var be = s.bigEndian
            withUnsafeBytes(of: &be) { packet.append(contentsOf: $0) }
            packet.append(pcm.subdata(in: offset..<end))
            conn?.send(content: packet, completion: .contentProcessed { _ in })
            offset = end
        }
    }
}
