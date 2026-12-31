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
    @State private var translationError: String?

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
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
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
                if let translationError { Text(translationError).foregroundStyle(.red) }
                if let e = pip.lastError { Text(e).foregroundStyle(.red) }
            }
        }
        .translationTask(config) { session in
            do {
                try await session.prepareTranslation()
                translationError = nil
            } catch {
                translationError = "Chưa có gói dịch: \(error.localizedDescription)"
            }
            for await text in pipeline.translationStream {
                do {
                    let response = try await session.translate(text)
                    pipeline.setTranslated(response.targetText, for: text)
                    translationError = nil
                } catch {
                    translationError = "Dịch lỗi: \(error.localizedDescription)"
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
