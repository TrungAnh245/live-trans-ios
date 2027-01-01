import Foundation
import Observation

/// A bookmarked or visited page.
struct SavedPage: Codable, Equatable, Identifiable {
    var title: String
    var url: String
    var date: Date
    var id: String { url }
}

/// Pages, newest first, one entry per address, never more than `limit`.
struct PageList: Equatable {
    var pages: [SavedPage] = []
    var limit: Int

    func contains(_ url: String) -> Bool { pages.contains { $0.url == url } }

    mutating func add(title: String, url: String, date: Date) {
        pages.removeAll { $0.url == url }
        pages.insert(SavedPage(title: title, url: url, date: date), at: 0)
        if pages.count > limit { pages.removeLast(pages.count - limit) }
    }

    mutating func remove(_ url: String) { pages.removeAll { $0.url == url } }
}

/// A page list kept between launches.
@MainActor
@Observable
final class PageStore {
    private(set) var list: PageList
    @ObservationIgnored private let key: String

    init(key: String, limit: Int) {
        self.key = key
        var list = PageList(limit: limit)
        if let data = UserDefaults.standard.data(forKey: key), let pages = try? JSONDecoder().decode([SavedPage].self, from: data) {
            list.pages = Array(pages.prefix(limit))
        }
        self.list = list
    }

    func add(title: String, url: String) {
        list.add(title: title, url: url, date: .now)
        save()
    }

    func remove(_ url: String) {
        list.remove(url)
        save()
    }

    func clear() {
        list.pages = []
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(list.pages) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// The browser: its tabs, bookmarks and history.
@MainActor
@Observable
final class Browser {
    private(set) var tabs: [WebModel]
    private(set) var current: WebModel
    /// Windows opened by scripts (mostly adverts) are refused; links the user taps still open a new tab.
    var blockPopups: Bool {
        didSet { UserDefaults.standard.set(blockPopups, forKey: "blockPopups") }
    }
    var blockedPopups = 0
    let bookmarks = PageStore(key: "bookmarks", limit: 500)
    let history = PageStore(key: "history", limit: 300)
    /// Called for every tab (including the first) so its caption hooks can be connected.
    @ObservationIgnored var onTabCreated: ((WebModel) -> Void)?
    /// Called after another tab became the visible one.
    @ObservationIgnored var onSwitch: (() -> Void)?

    init() {
        blockPopups = UserDefaults.standard.object(forKey: "blockPopups") as? Bool ?? true
        let first = WebModel()
        tabs = [first]
        current = first
        attach(first)
    }

    @discardableResult
    func newTab(_ address: String = WebModel.home) -> WebModel {
        let tab = WebModel(address: address)
        tabs.append(tab)
        attach(tab)
        onTabCreated?(tab)
        select(tab)
        return tab
    }

    func select(_ tab: WebModel) {
        guard tab !== current else { return }
        // A hidden tab must not keep playing: its sound would go on without its captions.
        current.webView.pauseAllMediaPlayback()
        current = tab
        onSwitch?()
    }

    func close(_ tab: WebModel) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tab.webView.pauseAllMediaPlayback()
        tab.webView.stopLoading()
        if tabs.count == 1 {
            newTab()
            tabs.removeAll { $0 === tab }
            return
        }
        if tab === current { select(tabs[index == tabs.count - 1 ? index - 1 : index + 1]) }
        tabs.removeAll { $0 === tab }
    }

    private func attach(_ tab: WebModel) {
        tab.onOpenWindow = { [weak self] url, tapped in
            guard let self else { return }
            if tapped || !self.blockPopups {
                self.newTab(url.absoluteString)
            } else {
                self.blockedPopups += 1
            }
        }
        tab.onVisit = { [weak self] title, url in self?.history.add(title: title, url: url.absoluteString) }
    }
}
