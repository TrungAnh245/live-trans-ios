import SwiftUI

struct TabsSheet: View {
    let browser: Browser
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(browser.tabs) { tab in
                    HStack {
                        Button {
                            browser.select(tab)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tab.title.isEmpty ? "Tab mới" : tab.title).lineLimit(1)
                                Text(tab.currentURL?.host ?? tab.addressText).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .foregroundStyle(.primary)
                        if tab === browser.current { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        Button { browser.close(tab) } label: { Image(systemName: "xmark.circle.fill") }
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .navigationTitle("Tab (\(browser.tabs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Tab mới") {
                        browser.newTab()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } }
            }
        }
    }
}

enum PagesKind: String, CaseIterable, Identifiable {
    var id: String { rawValue }
    case bookmarks = "Dấu trang"
    case history = "Lịch sử"
}

struct PagesSheet: View {
    let browser: Browser
    @State var kind: PagesKind
    @Environment(\.dismiss) private var dismiss

    private var store: PageStore { kind == .bookmarks ? browser.bookmarks : browser.history }

    var body: some View {
        NavigationStack {
            List {
                if store.list.pages.isEmpty {
                    Text(kind == .bookmarks ? "Chưa có dấu trang. Thêm từ menu ⋯ khi đang xem một trang." : "Chưa có lịch sử.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(store.list.pages) { page in
                    Button {
                        if let url = URL(string: page.url) { browser.current.open(url) }
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(page.title).lineLimit(1)
                            Text(page.url).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .foregroundStyle(.primary)
                }
                .onDelete { offsets in
                    for url in offsets.map({ store.list.pages[$0].url }) { store.remove(url) }
                }
            }
            .safeAreaInset(edge: .top) {
                Picker("", selection: $kind) {
                    ForEach(PagesKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(.bar)
            }
            .navigationTitle(kind.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if kind == .history, !store.list.pages.isEmpty {
                        Button("Xoá hết", role: .destructive) { store.clear() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Xong") { dismiss() } }
            }
        }
    }
}
