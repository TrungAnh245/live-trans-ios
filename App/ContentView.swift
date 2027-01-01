import ReplayKit
import SwiftUI
import Translation

struct BroadcastPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
        v.preferredExtension = "com.example.livecaption.broadcast"
        v.showsMicrophoneButton = false
        return v
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

struct ContentView: View {
    @State private var pipeline = Pipeline()
    @State private var pip = CaptionPiP()
    @State private var keepAlive = KeepAlive()
    @State private var source: SourceLanguage = .english
    @State private var target: TargetLanguage = .vietnamese
    @State private var config: TranslationSession.Configuration?
    @State private var message: String?

    private var running: Bool { pipeline.status != .idle }

    var body: some View {
        Form {
            Section("Ngôn ngữ") {
                Picker("Âm thanh", selection: $source) {
                    ForEach(SourceLanguage.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Picker("Dịch sang", selection: $target) {
                    ForEach(TargetLanguage.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            .disabled(running)

            Section("Điều khiển") {
                Button(running ? "Dừng" : "1. Bắt đầu nghe") { running ? stop() : start() }
                HStack {
                    Text("2. Bắt đầu phát sóng màn hình")
                    Spacer()
                    BroadcastPicker().frame(width: 60, height: 60)
                }
                Text("3. Mở app video. Phụ đề nổi trong cửa sổ nhỏ.").font(.footnote)
            }

            Section("Phụ đề") {
                CaptionLayerView(layer: pip.displayLayer)
                    .aspectRatio(CaptionRenderer.size.width / CaptionRenderer.size.height, contentMode: .fit)
                Text(pipeline.originalText.isEmpty ? "—" : pipeline.originalText).foregroundStyle(.secondary)
                Text(pipeline.translatedText.isEmpty ? "—" : pipeline.translatedText).font(.title3.bold())
            }

            Section("Trạng thái") {
                Text(statusText)
                Text("Âm thanh: \(pipeline.audioActive ? "đang nhận" : "chưa có") · gói: \(pipeline.stats.chunks) · mất: \(pipeline.stats.dropped)")
                    .font(.footnote.monospacedDigit())
                if running {
                    Text("Đã chạy: \(Int(Date().timeIntervalSince(pipeline.stats.startedAt))) giây").font(.footnote.monospacedDigit())
                }
                if let message { Text(message).foregroundStyle(.red) }
                Text("Dịch: \(pipeline.translationInfo) · gửi: \(pipeline.translationsRequested) · xong: \(pipeline.translationsDone)")
                    .font(.footnote.monospacedDigit())
                if let e = pip.lastError { Text(e).foregroundStyle(.red) }
            }
        }
        .translationTask(config) { session in
            let stream = pipeline.makeTranslationStream()
            let availability = await LanguageAvailability().status(from: source.translationLanguage, to: target.translationLanguage)
            switch availability {
            case .installed: pipeline.translationInfo = "gói dịch đã cài"
            case .supported: pipeline.translationInfo = "gói dịch chưa tải, đang chờ tải…"
            case .unsupported: pipeline.translationInfo = "cặp ngôn ngữ này máy không hỗ trợ dịch"
            @unknown default: pipeline.translationInfo = "không rõ trạng thái gói dịch"
            }
            do {
                try await session.prepareTranslation()
                pipeline.translationInfo = "sẵn sàng"
            } catch {
                pipeline.translationInfo = "chuẩn bị lỗi: \(error.localizedDescription)"
            }
            for await text in stream {
                do {
                    let response = try await session.translate(text)
                    pipeline.setTranslated(response.targetText, for: text)
                    pipeline.translationInfo = "đang dịch"
                } catch {
                    pipeline.translationInfo = "dịch lỗi: \(error.localizedDescription)"
                }
            }
        }
    }

    private var statusText: String {
        switch pipeline.status {
        case .idle: "Chưa chạy"
        case .preparing: "Đang chuẩn bị…"
        case .listening: "Đang nghe…"
        case .needsLanguagePack(let name): "Đang tải gói nhận dạng \(name)…"
        case .error(let e): "Lỗi: \(e)"
        }
    }

    private func start() {
        message = nil
        let pair: LanguagePair
        do {
            pair = try LanguagePair(source: source, target: target)
        } catch {
            message = "Ngôn ngữ âm thanh và ngôn ngữ dịch phải khác nhau"
            return
        }
        do { try keepAlive.start() } catch { message = "Không bật được âm thanh nền: \(error.localizedDescription)" }
        pip.textProvider = { [pipeline] in
            let o = pipeline.originalText, t = pipeline.translatedText
            return o.isEmpty && t.isEmpty ? ("", "đang nghe…") : (o, t)
        }
        pip.start()
        config = TranslationSession.Configuration(source: pair.source.translationLanguage, target: pair.target.translationLanguage)
        Task { await pipeline.start(pair: pair) }
    }

    private func stop() {
        pipeline.stop()
        pip.stop()
        keepAlive.stop()
        config = nil
    }
}
