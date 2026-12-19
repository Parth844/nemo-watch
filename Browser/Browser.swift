// Browser.swift — native Apple Watch browser, shared by Nemo and the standalone WristBrowser app.
// Pages render on the watch itself in watchOS's built-in WebKit view. This is the browser
// around it: address/search bar, tabs, bookmarks and history, all saved on the watch.
import SwiftUI
import AuthenticationServices
import AVFoundation
import AVKit

// MARK: - Model

struct Site: Codable, Identifiable, Hashable {
    var id = UUID()
    var url: URL
    var title: String
    var visited = Date()
}

@MainActor @Observable
final class BrowserStore {
    /// One store per app, so the open web page's session outlives any screen.
    static let shared = BrowserStore()

    private(set) var tabs: [Site] = []
    private(set) var bookmarks: [Site] = []
    private(set) var history: [Site] = []
    var playing: Site?   // video currently open in the native player
    @ObservationIgnored private var session: ASWebAuthenticationSession?

    private struct Saved: Codable {
        var tabs: [Site]
        var bookmarks: [Site]
        var history: [Site]
    }
    private static let key = "browser.state"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            tabs = saved.tabs
            bookmarks = saved.bookmarks
            history = saved.history
        } else {
            bookmarks = [
                Site(url: URL(string: "https://www.google.com")!, title: "Google"),
                Site(url: URL(string: "https://en.m.wikipedia.org")!, title: "Wikipedia"),
            ]
        }
    }

    /// A URL if the input looks like one, otherwise a Google search.
    static func site(from input: String) -> Site? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text),
           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return Site(url: url, title: url.host() ?? text)
        }
        if !text.contains(" "), text.contains("."), let url = URL(string: "https://\(text)") {
            return Site(url: url, title: url.host() ?? text)
        }
        var search = URLComponents(string: "https://www.google.com/search")!
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        return search.url.map { Site(url: $0, title: "🔍 \(text)") }
    }

    private static let videoTypes: Set<String> = ["mp4", "m4v", "mov", "m3u8"]

    /// Direct video files and HLS streams.
    static func isVideo(_ url: URL) -> Bool {
        videoTypes.contains(url.pathExtension.lowercased())
    }

    func open(_ site: Site) {
        var site = site
        site.visited = Date()

        tabs.removeAll { $0.url == site.url }
        tabs.insert(site, at: 0)
        if tabs.count > 10 { tabs.removeLast(tabs.count - 10) }

        history.removeAll { $0.url == site.url }
        history.insert(Site(url: site.url, title: site.title), at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        save()

        // The watch's web view can't play video, so direct video links go to the native player.
        if Self.isVideo(site.url) {
            playing = site
            return
        }

        // Opens the page in watchOS's own WebKit view: real layout, JavaScript, forms,
        // link taps and Digital Crown scrolling. Cookies are kept, so logins stick.
        let page = ASWebAuthenticationSession(url: site.url, callbackURLScheme: nil) { _, _ in }
        page.prefersEphemeralWebBrowserSession = false
        session = page
        page.start()
    }

    func closeTab(_ site: Site) {
        tabs.removeAll { $0.id == site.id }
        save()
    }

    func isBookmarked(_ site: Site) -> Bool {
        bookmarks.contains { $0.url == site.url }
    }

    func toggleBookmark(_ site: Site) {
        if isBookmarked(site) {
            bookmarks.removeAll { $0.url == site.url }
        } else {
            bookmarks.append(Site(url: site.url, title: site.title))
        }
        save()
    }

    func clearHistory() {
        history.removeAll()
        save()
    }

    private func save() {
        let saved = Saved(tabs: tabs, bookmarks: bookmarks, history: history)
        UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: Self.key)
    }
}

// MARK: - Screens

/// The browser's home screen. Place it inside a NavigationStack (the history button pushes).
struct BrowserView: View {
    @Environment(BrowserStore.self) private var store
    @State private var address = ""

    var body: some View {
        @Bindable var bindable = store
        List {
            TextField("Search or website", text: $address)
                .onSubmit {
                    if let site = BrowserStore.site(from: address) { store.open(site) }
                    address = ""
                }

            if !store.tabs.isEmpty {
                Section("Tabs") {
                    ForEach(store.tabs) { site in
                        SiteRow(site: site)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { store.closeTab(site) } label: {
                                    Label("Close", systemImage: "xmark")
                                }
                            }
                    }
                }
            }

            Section("Bookmarks") {
                ForEach(store.bookmarks) { site in
                    SiteRow(site: site)
                }
            }
        }
        .navigationTitle("Browser")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { BrowserHistoryView() } label: {
                    Image(systemName: "clock")
                }
                .accessibilityLabel("History")
            }
        }
        .sheet(item: $bindable.playing) { site in
            BrowserVideoView(url: site.url)
        }
    }
}

struct BrowserHistoryView: View {
    @Environment(BrowserStore.self) private var store

    var body: some View {
        List {
            ForEach(store.history) { site in
                SiteRow(site: site)
            }
            if !store.history.isEmpty {
                Button("Clear History", role: .destructive) { store.clearHistory() }
            }
        }
        .navigationTitle("History")
        .overlay {
            if store.history.isEmpty {
                Text("No history yet").foregroundStyle(.secondary)
            }
        }
    }
}

/// Tap to open. Swipe right to bookmark or unbookmark.
struct SiteRow: View {
    @Environment(BrowserStore.self) private var store
    let site: Site

    var body: some View {
        Button { store.open(site) } label: {
            VStack(alignment: .leading) {
                Text(site.title).lineLimit(1)
                Text(site.url.host() ?? site.url.absoluteString)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .swipeActions(edge: .leading) {
            Button { store.toggleBookmark(site) } label: {
                Label("Bookmark", systemImage: store.isBookmarked(site) ? "star.slash" : "star")
            }
            .tint(.yellow)
        }
    }
}

/// Native video player for direct links (.mp4, .m4v, .mov) and HLS streams (.m3u8).
struct BrowserVideoView: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .ignoresSafeArea()
            .onAppear {
                let player = AVPlayer(url: url)
                self.player = player
                player.play()
            }
            .onDisappear { player?.pause() }
    }
}
