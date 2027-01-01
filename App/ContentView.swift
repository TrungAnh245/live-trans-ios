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
            if pipeline.audioSource == .page {
                return pipeline.pageFragments == 0 && pipeline.stats.chunks == 0 ? "Đang chờ dữ liệu âm thanh từ trang. Phát video, hoặc tải lại trang." : nil
            }
            if !pipeline.audioActive { return "Chưa có âm thanh. Mở ⚙ và bấm nút phát sóng." }
            return pipeline.originalText.isEmpty ? "đang nghe…" : nil
        }
    }

    var body: some View {
        let caption = visibleCaption(original: pipeline.originalText, translated: pipeline.translatedText, source: pipeline.sourceLanguage)
        if pipeline.status != .idle, hint != nil || caption.original != nil || caption.translated != nil {
            VStack(spacing: 4) {
                if let hint {
                    Text(hint).font(.footnote).foregroundStyle(.white.opacity(0.8))
                } else {
                    if let original = caption.original {
                        Text(original)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(2)
                            .truncationMode(.head)
                    }
                    if let translated = caption.translated {
                        Text(translated)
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
    @Binding var audioSource: AudioSource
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

                Section("Nguồn âm thanh") {
                    Picker("Nguồn", selection: $audioSource) {
                        ForEach(AudioSource.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(audioSource == .page
                         ? "Lấy dữ liệu âm thanh ngay từ trang, không cần phát sóng. Phụ đề khớp theo thời gian video. Chỉ chạy với trang nạp video bằng JavaScript (xem mục Chẩn đoán)."
                         : "Thu toàn bộ âm thanh của máy. Chạy với mọi trang, cần bấm bắt đầu phát sóng.")
                        .font(.footnote)
                }
                .disabled(running)

                Section("Điều khiển") {
                    Button(running ? "Dừng" : "Bắt đầu") { running ? stop() : start() }
                    if audioSource == .broadcast {
                        HStack {
                            Text("Hộp thoại phát sóng không hiện? Bấm nút này")
                                .font(.footnote)
                            Spacer()
                            BroadcastPicker(launcher: launcher).frame(width: 60, height: 60)
                        }
                    }
                    Text("Sau khi bấm Bắt đầu, đóng bảng này và phát video. Đừng bật toàn màn hình của video, phụ đề sẽ bị che.")
                        .font(.footnote)
                }

                Section("Trạng thái") {
                    Text(statusText)
                    Text("Âm thanh: \(pipeline.audioActive ? "đang nhận" : "chưa có") · gói: \(pipeline.stats.chunks) · mất: \(pipeline.stats.dropped) · mức: \(pipeline.audioPeak)")
                        .font(.footnote.monospacedDigit())
                    if pipeline.audioSource == .page {
                        Text("Trang: \(pipeline.pageInfo) · câu: \(pipeline.cueCount)")
                            .font(.footnote.monospacedDigit())
                    }
                    Text("Dịch: \(pipeline.translationInfo) · gửi: \(pipeline.translationsRequested) · xong: \(pipeline.translationsDone)")
                        .font(.footnote.monospacedDigit())
                    if let message { Text(message).foregroundStyle(.red) }
                }

                Section("Gửi log về máy tính") {
                    Toggle("Gửi log", isOn: $logEnabled)
                        .onChange(of: logEnabled) { _, on in RemoteLog.shared.setEnabled(on) }
                    TextField("Địa chỉ máy chủ log, ví dụ 100.x.x.x:48650", text: $logServer)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: logServer) { _, value in RemoteLog.shared.configure(address: value) }
                    Button("Gửi thử") {
                        logResult = "Đang gửi…"
                        Task { logResult = await RemoteLog.shared.test(address: logServer) }
                    }
                    if let logResult { Text(logResult).font(.footnote) }
                    Text("Chỉ những gì xảy ra trong lúc bật mới được gửi. Log gồm địa chỉ trang đang xem và chữ nhận dạng được.")
                        .font(.footnote)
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

    @AppStorage(RemoteLog.addressKey) private var logServer = ""
    @AppStorage(RemoteLog.enabledKey) private var logEnabled = false
    @State private var logResult: String?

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
    @State private var browser = Browser()
    @State private var direct = DirectAudio()
    @State private var source: SourceLanguage = .english
    @State private var target: TargetLanguage = .vietnamese
    @State private var launcher = BroadcastLauncher()
    @State private var audioSource: AudioSource = .page
    @State private var config: TranslationSession.Configuration?
    @State private var message: String?
    @State private var showSettings = true
    @State private var showTabs = false
    @State private var pagesKind: PagesKind?
    @FocusState private var addressFocused: Bool

    var body: some View {
        let tab = browser.current
        VStack(spacing: 0) {
            addressBar(tab)
            if tab.loading {
                ProgressView(value: tab.progress).progressViewStyle(.linear).frame(height: 2)
            }
            WebView(model: tab)
                .overlay(alignment: .bottom) { CaptionBar(pipeline: pipeline) }
        }
        .onAppear {
            for tab in browser.tabs { wire(tab) }
            browser.onTabCreated = { wire($0) }
            browser.onSwitch = {
                // The hidden player belongs to the tab that was left.
                direct.stop()
                if pipeline.acceptsPageAudio { browser.current.audio.drain() }
            }
            direct.onAudio = { pcm, start, key in pipeline.ingestPCM(pcm, mediaStart: start, key: key) }
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(pipeline: pipeline, source: $source, target: $target, audioSource: $audioSource, launcher: launcher, probe: tab.probe, message: message, start: start, stop: stop)
        }
        .sheet(isPresented: $showTabs) { TabsSheet(browser: browser) }
        .onChange(of: browser.blockPopups) { _, on in UserDefaults.standard.set(on, forKey: Browser.blockPopupsKey) }
        .sheet(item: $pagesKind) { kind in PagesSheet(browser: browser, kind: kind) }
        // Only used to download a missing translation pack; translating itself runs in Pipeline.
        .onChange(of: pipeline.needsTranslationDownload) { _, needed in
            config = needed
                ? TranslationSession.Configuration(source: source.translationLanguage, target: target.translationLanguage)
                : nil
        }
        .translationTask(config) { session in
            do {
                try await session.prepareTranslation()
                pipeline.translationPackReady()
            } catch {
                pipeline.translationPackFailed(error.localizedDescription)
            }
        }
    }

    /// Connects a tab's caption hooks. Only the visible tab feeds the captions.
    private func wire(_ tab: WebModel) {
        tab.audio.sink = { [weak tab] file, offset, key in
            guard let tab, browser.current === tab, pipeline.acceptsPageAudio else { return false }
            pipeline.ingestPageFragment(file, offset: offset, key: key)
            return true
        }
        tab.audio.onTime = { [weak tab] time, key, file in
            guard let tab, browser.current === tab else { return }
            pipeline.pageTime(time, key: key)
            if let file, pipeline.acceptsPageAudio { direct.update(file, pageTime: time) }
        }
        tab.audio.onReset = { [weak tab] in
            guard let tab, browser.current === tab else { return }
            direct.stop()
            pipeline.resetPage()
        }
    }

    private func addressBar(_ tab: WebModel) -> some View {
        HStack(spacing: 10) {
            Button { tab.webView.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!tab.canGoBack)
            TextField("Địa chỉ hoặc từ khóa", text: Bindable(tab).addressText)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($addressFocused)
                .onChange(of: addressFocused) { _, editing in tab.isEditingAddress = editing }
                .onSubmit { tab.go() }
            Button { showSettings = true } label: { Image(systemName: "captions.bubble") }
            Button { showTabs = true } label: {
                Text("\(browser.tabs.count)")
                    .font(.caption.bold())
                    .frame(width: 22, height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(lineWidth: 1.5))
            }
            Menu {
                Button {
                    if tab.loading { tab.webView.stopLoading() } else { tab.webView.reload() }
                } label: {
                    Label(tab.loading ? "Dừng tải" : "Tải lại", systemImage: tab.loading ? "xmark" : "arrow.clockwise")
                }
                Button { tab.webView.goForward() } label: { Label("Tiến", systemImage: "chevron.right") }
                    .disabled(!tab.canGoForward)
                Button {
                    tab.addressText = WebModel.home
                    tab.go()
                } label: { Label("Trang chủ", systemImage: "house") }
                Divider()
                if let url = tab.currentURL {
                    let saved = browser.bookmarks.list.contains(url.absoluteString)
                    Button {
                        if saved {
                            browser.bookmarks.remove(url.absoluteString)
                        } else {
                            browser.bookmarks.add(title: tab.title.isEmpty ? (url.host ?? url.absoluteString) : tab.title, url: url.absoluteString)
                        }
                    } label: { Label(saved ? "Bỏ dấu trang" : "Thêm dấu trang", systemImage: saved ? "bookmark.fill" : "bookmark") }
                }
                Button { pagesKind = .bookmarks } label: { Label("Dấu trang", systemImage: "book") }
                Button { pagesKind = .history } label: { Label("Lịch sử", systemImage: "clock") }
                Divider()
                if let url = tab.currentURL {
                    ShareLink(item: url) { Label("Chia sẻ", systemImage: "square.and.arrow.up") }
                }
                Button { tab.find() } label: { Label("Tìm trong trang", systemImage: "magnifyingglass") }
                Button { tab.toggleDesktop() } label: {
                    Label(tab.desktop ? "Trang cho điện thoại" : "Trang cho máy tính", systemImage: tab.desktop ? "iphone" : "desktopcomputer")
                }
                Toggle(isOn: Bindable(browser).blockPopups) {
                    Label(browser.blockedPopups > 0 ? "Chặn cửa sổ bật lên (đã chặn \(browser.blockedPopups))" : "Chặn cửa sổ bật lên", systemImage: "rectangle.on.rectangle.slash")
                }
            } label: { Image(systemName: "ellipsis.circle") }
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
        let audioSource = audioSource
        Task {
            await pipeline.start(pair: pair, audioSource: audioSource)
            guard pipeline.status == .listening else { return }
            switch audioSource {
            case .broadcast: launcher.present()
            case .page: browser.current.audio.drain()
            }
        }
    }

    private func stop() {
        direct.stop()
        pipeline.stop()
        config = nil
    }
}
