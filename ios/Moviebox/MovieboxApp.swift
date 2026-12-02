import SwiftUI
import UIKit
import WebKit

final class MovieboxDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) { DownloadManager.backgroundCompletion = completionHandler; DownloadManager.shared.activate() }
}
@main struct MovieboxApp: App {
    @UIApplicationDelegateAdaptor(MovieboxDelegate.self) private var delegate
    @StateObject private var library = Library()
    @StateObject private var tv = TVStore()
    var body: some Scene {
        WindowGroup {
            TabView {
                NavigationStack { BrowseView() }.tabItem { Label("Discover", systemImage: "film.stack") }
                NavigationStack { LiveTVView() }.tabItem { Label("Live TV", systemImage: "tv") }
                NavigationStack { LibraryView() }.tabItem { Label("Library", systemImage: "bookmark") }
                NavigationStack { DownloadsView() }.tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
                NavigationStack { SettingsView() }.tabItem { Label("Settings", systemImage: "gearshape") }
            }.tint(.mint).preferredColorScheme(.dark).environmentObject(library).environmentObject(tv)
                .alert("Library", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) { Button("OK") { library.error = nil } } message: { Text(library.error ?? "") }
                .onAppear { var url = Storage.directory; var values = URLResourceValues(); values.isExcludedFromBackup = true; try? url.setResourceValues(values); DownloadManager.shared.activate() }
        }
    }
}
struct LibraryView: View {
    @EnvironmentObject private var library: Library
    @State private var tab = "Saved"
    var body: some View { ScrollView { VStack { Picker("Library", selection: $tab) { Text("Saved").tag("Saved"); Text("Recently watched").tag("Recent") }.pickerStyle(.segmented); if (tab == "Saved" ? library.saved : library.recent).isEmpty { ContentUnavailableView(tab == "Saved" ? "Your saved titles" : "Recently watched", systemImage: "bookmark", description: Text("Movies and shows you save or watch appear here.")) }; CatalogGrid(items: tab == "Saved" ? library.saved : library.recent) }.padding() }.navigationTitle("Library") }
}
struct SettingsView: View {
    @EnvironmentObject private var library: Library
    @AppStorage("hideHindi") private var hideHindi = true
    @AppStorage("captions.enabled") private var captions = false
    @State private var clear = false
    var body: some View {
        Form {
            Section("Playback") { Toggle("Hide Hindi releases", isOn: $hideHindi); Toggle("Captions on when available", isOn: $captions); Text("Caption and audio tracks depend on the selected source. DRM, provider access rules, and Roku codec support still apply.").font(.caption).foregroundStyle(.secondary) }
            Section("Your data") { Button("Clear recently watched", role: .destructive) { library.clearRecent() }; Button("Clear website sign-ins", role: .destructive) { clear = true }; Text("Library, playlists, downloads, and Roku addresses stay on this device. No analytics or app account.").font(.caption).foregroundStyle(.secondary) }
            Section("About") { Text("Touch Moviebox · iOS 1.0"); NavigationLink("Credits and playback notes") { CreditsView() } }
        }.navigationTitle("Settings")
        .confirmationDialog("Clear website cookies and sign-ins?", isPresented: $clear) { Button("Clear website data", role: .destructive) { WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {} } }
    }
}
struct CreditsView: View {
    var body: some View {
        List {
            Section("MovieBox engine") { Text("Uses the same original MovieBox-Tui provider engine as Android. Upstream copyright and MIT / Apache-2.0 licenses are retained."); Link("Original MovieBox-Tui source", destination: URL(string: "https://github.com/mesamirh/MovieBox-Tui")!) }
            Section("VideoLAN") { Text("Playback uses VLCKit, licensed under LGPL 2.1 or later, with bundled codec libraries under their respective licenses. This app dynamically links the official VLCKit framework."); Link("VLCKit source and license", destination: URL(string: "https://github.com/videolan/vlckit")!); Text("VLCKit revision: e596c1935260207d8e5d5c5ff91989576d2381dc") }
            Section("Roku") { Text("Roku networking and receiver commands reuse Mundy Morning Studios' Couchcast iOS implementation. Install the existing Couchcast Receiver on your Roku before casting.") }
            Section("Playback notes") { Text("VLC supports many direct, HLS, DASH, and MKV streams; codec and server restrictions can still prevent playback. Streams with custom headers use a loopback-only bridge that rewrites HLS and DASH segment links. Live or adaptive playlists are not downloadable as single video files. Website players keep their own ads, logins, and playback controls.") }
            Section("Included licenses") { ForEach(["Moviebox-MIT", "Engine-APACHE", "VLCKit-LGPL"], id: \.self) { name in NavigationLink(name) { ScrollView { Text((try? String(contentsOf: Bundle.main.url(forResource: name, withExtension: "txt") ?? URL(fileURLWithPath: "/missing"), encoding: .utf8)) ?? "License is available at the linked upstream source.").font(.caption.monospaced()).padding() }.navigationTitle(name) } } }
        }.navigationTitle("Credits")
    }
}
