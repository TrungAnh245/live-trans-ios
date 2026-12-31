import Foundation
import Network

final class AudioReceiver: @unchecked Sendable {
    var onChunk: (@Sendable (Data) -> Void)?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "audio.receiver")
    private let lock = NSLock()
    private var _chunks = 0
    private var _dropped = 0
    private var lastSeq: UInt32?

    var stats: (chunks: Int, dropped: Int) {
        lock.lock(); defer { lock.unlock() }
        return (_chunks, _dropped)
    }

    func start() throws {
        lock.lock(); _chunks = 0; _dropped = 0; lastSeq = nil; lock.unlock()
        let params = NWParameters.udp
        params.requiredInterfaceType = .loopback
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: AudioBridge.port)!)
        l.newConnectionHandler = { [weak self] c in
            c.start(queue: self?.queue ?? .main)
            self?.receive(c)
        }
        l.start(queue: queue)
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data, data.count > AudioBridge.headerBytes { self?.handle(data) }
            if error == nil { self?.receive(c) }
        }
    }

    private func handle(_ data: Data) {
        let seq = data.prefix(AudioBridge.headerBytes).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian
        lock.lock()
        if let last = lastSeq, seq > last + 1 { _dropped += Int(seq - last - 1) }
        lastSeq = seq
        _chunks += 1
        lock.unlock()
        onChunk?(Data(data.dropFirst(AudioBridge.headerBytes)))
    }
}
