import ReplayKit
import SwiftUI
import Translation

/// Owns the system broadcast picker so the Start button can open the broadcast sheet itself.
/// In-app ReplayKit capture returns silence for web audio (WebKit plays it in another process),
/// so the system-wide broadcast is the only capture that works for every website.
@MainActor
final class BroadcastLauncher {
    let picker: RPSystemBroadcastPickerView = {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
        v.preferredExtension = "com.example.livecaption.broadcast"
        v.showsMicrophoneButton = false
        return v
    }()

    /// Opens the "Start Broadcast" sheet with the LiveCaption extension preselected.
    func present() {
        for case let button as UIButton in picker.subviews {
            button.sendActions(for: .touchUpInside)
        }
    }
}

struct BroadcastPicker: UIViewRepresentable {
    let launcher: BroadcastLauncher
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView { launcher.picker }
    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {}
}

/// Subtitles anchored to the bottom of the screen, over the web page.
struct CaptionBar: View {
    let pipeline: Pipeline

    private var hint: String? {
        switch pipeline.status {
        case .idle: return nil
        case .preparing: return "Đang chuẩn bị…"
        case .needsLanguagePack(let name): return "Đang tải gói nhận dạng \(name)…"
        case .error(let e): return "Lỗi: \(e)"
        case .listening:
            if !pipeline.audioActive { return "Chưa có âm thanh. Mở ⚙ và bấm nút phát sóng." }
            return pipeline.originalText.isEmpty ? "đang nghe…" : nil
        }
    }

    var body: some View {
        if pipeline.status != .idle {
            VStack(spacing: 4) {
                if let hint {
                    Text(hint).font(.footnote).foregroundStyle(.white.opacity(0.8))
                } else {
                    Text(pipeline.originalText)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                        .truncationMode(.head)
                    if !pipeline.translatedText.isEmpty {
                        Text(pipeline.translatedText)
                            .font(.title3.bold())
                            .foregroundStyle(.white)
                            .lineLimit(3)
                            .truncationMode(.head)
                    }
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.black.opacity(0.7))
            .allowsHitTesting(false)
        }
    }
}

struct SettingsSheet: View {
    let pipeline: Pipeline
    @Binding var source: SourceLanguage
    @Binding var target: TargetLanguage
    let launcher: BroadcastLauncher
    let probe: MediaProbe
    let message: String?
    let start: () -> Void
    let stop: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var running: Bool { pipeline.status != .idle }

    var body: some View {
        NavigationStack {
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
                    Button(running ? "Dừng" : "Bắt đầu") { running ? stop() : start() }
                    HStack {
                        Text("Hộp thoại phát sóng không hiện? Bấm nút này")
                            .font(.footnote)
                        Spacer()
                        BroadcastPicker(launcher: launcher).frame(width: 60, height: 60)
                    }
                    Text("Bấm Bắt đầu, rồi bấm \"Bắt đầu phát sóng\" trong hộp thoại của iOS. Sau đó đóng bảng này và phát video. Đừng bật toàn màn hình của video, phụ đề sẽ bị che.")
                        .font(.footnote)
                }

                Section("Trạng thái") {
                    Text(statusText)
                    Text("Âm thanh: \(pipeline.audioActive ? "đang nhận" : "chưa có") · gói: \(pipeline.stats.chunks) · mất: \(pipeline.stats.dropped) · mức: \(pipeline.audioPeak)")
                        .font(.footnote.monospacedDigit())
                    Text("Dịch: \(pipeline.translationInfo) · gửi: \(pipeline.translationsRequested) · xong: \(pipeline.translationsDone)")
                        .font(.footnote.monospacedDigit())
                    if let message { Text(message).foregroundStyle(.red) }
                }

                Section("Chẩn đoán trang web") {
                    if probe.frames.isEmpty {
                        Text("Chưa thấy video nào. Phát video trên trang rồi mở lại bảng này.").font(.footnote)
                    }
                    ForEach(probe.frames.keys.sorted(), id: \.self) { frame in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(frame).font(.footnote.bold())
                            ForEach(probe.frames[frame] ?? [], id: \.self) { line in
                                Text(line).font(.caption.monospacedDigit())
                            }
                        }
                    }
                }
            }
            .navigationTitle("LiveCaption")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } }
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
}

struct ContentView: View {
    @State private var pipeline = Pipeline()
    @State private var web = WebModel()
    @State private var source: SourceLanguage = .english
    @State private var target: TargetLanguage = .vietnamese
    @State private var launcher = BroadcastLauncher()
    @State private var config: TranslationSession.Configuration?
    @State private var message: String?
    @State private var showSettings = true

    var body: some View {
        VStack(spacing: 0) {
            addressBar
            WebView(model: web)
                .overlay(alignment: .bottom) { CaptionBar(pipeline: pipeline) }
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(pipeline: pipeline, source: $source, target: $target, launcher: launcher, probe: web.probe, message: message, start: start, stop: stop)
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

    private var addressBar: some View {
        HStack(spacing: 10) {
            Button { web.webView.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!web.canGoBack)
            Button { web.webView.goForward() } label: { Image(systemName: "chevron.right") }
                .disabled(!web.canGoForward)
            TextField("Địa chỉ hoặc từ khóa", text: $web.addressText)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit { web.go() }
            Button { web.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
            Button { showSettings = true } label: { Image(systemName: "gearshape") }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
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
        config = TranslationSession.Configuration(source: pair.source.translationLanguage, target: pair.target.translationLanguage)
        Task {
            await pipeline.start(pair: pair)
            if pipeline.status == .listening { launcher.present() }
        }
    }

    private func stop() {
        pipeline.stop()
        config = nil
    }
}
