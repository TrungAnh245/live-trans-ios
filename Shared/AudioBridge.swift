import Foundation

/// Wire format between the broadcast extension and the app (loopback UDP).
/// Packet = 4-byte big-endian sequence number + Int16 little-endian mono 16 kHz PCM.
enum AudioBridge {
    static let appGroup = "group.com.example.livecaption"
    static let port: UInt16 = 48613
    static let maxPayloadBytes = 8000
    static let headerBytes = 4
    static let sampleRate = 16000.0
}
