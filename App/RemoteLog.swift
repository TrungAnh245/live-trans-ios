import Foundation

/// Where log lines go: "host", "host:port" or a full http address. Nil when the text is not usable.
func logServerURL(from text: String) -> URL? {
    var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, !t.contains(" ") else { return nil }
    if !t.lowercased().hasPrefix("http://") && !t.lowercased().hasPrefix("https://") { t = "http://" + t }
    guard var parts = URLComponents(string: t), let host = parts.host, !host.isEmpty else { return nil }
    if parts.port == nil { parts.port = RemoteLog.defaultPort }
    parts.path = "/log"
    parts.query = nil
    return parts.url
}

/// Sends diagnostic lines to a log server the user set in the settings (their own computer). Off when no address is set.
final class RemoteLog: @unchecked Sendable {
    static let shared = RemoteLog()
    static let addressKey = "logServer"
    static let enabledKey = "logEnabled"
    static let defaultPort = 48650

    private let lock = NSLock()
    private var lines: [String] = []
    private var url: URL?
    private var enabled = false
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private init() {
        url = logServerURL(from: UserDefaults.standard.string(forKey: Self.addressKey) ?? "")
        enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        Task.detached { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(1))
                await self?.flush()
            }
        }
    }

    func configure(address: String) {
        let u = logServerURL(from: address)
        lock.lock(); url = u; if u == nil { lines = [] }; lock.unlock()
    }

    /// Lines are kept only while this is on; lines already kept are still sent after it goes off.
    func setEnabled(_ on: Bool) {
        lock.lock(); enabled = on; lock.unlock()
    }

    func log(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        guard enabled, url != nil else { return }
        lines.append(formatter.string(from: Date()) + " " + text)
        if lines.count > 3000 { lines.removeFirst(lines.count - 3000) }
    }

    private func flush() async {
        lock.lock()
        let target = url
        let batch = lines
        lines = []
        lock.unlock()
        guard let target, !batch.isEmpty else { return }
        _ = try? await post(batch.joined(separator: "\n"), to: target)
    }

    private func post(_ text: String, to target: URL) async throws -> Int {
        var request = URLRequest(url: target)
        request.httpMethod = "POST"
        request.timeoutInterval = 5
        request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await URLSession.shared.upload(for: request, from: Data(text.utf8))
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    /// Sends one line right away and says whether the server answered.
    func test(address: String) async -> String {
        guard let target = logServerURL(from: address) else { return "Địa chỉ không hợp lệ" }
        do {
            let code = try await post(formatter.string(from: Date()) + " test từ app", to: target)
            return code == 200 ? "Đã gửi được" : "Máy chủ trả mã \(code)"
        } catch {
            return "Không gửi được: \(error.localizedDescription)"
        }
    }
}

func rlog(_ text: @autoclosure () -> String) { RemoteLog.shared.log(text()) }
