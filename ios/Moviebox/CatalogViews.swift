import SwiftUI

@MainActor final class BrowseModel: ObservableObject {
    @Published var items: [CatalogItem] = []
    @Published var busy = false
    @Published var error: String?
    @Published var more = false
    var page = 1, generation = 0
    func load(query: String, provider: String, append: Bool = false) async {
        generation += 1; let token = generation
        busy = true; error = nil
        defer { if generation == token { busy = false } }
        guard !query.isEmpty || provider == "moviebox" else { items = []; more = false; return }
        let nextPage = append ? page + 1 : 1
        do {
            let result: [CatalogItem] = try await Engine.shared.call(["op": query.isEmpty ? "home" : "search", "provider": provider, "query": query, "page": nextPage])
            guard generation == token, !Task.isCancelled else { return }
            let merged = append ? items + result : result
            var seen = Set<String>(); items = merged.filter { seen.insert($0.id).inserted }
            page = nextPage; more = ["moviebox", "dramachi"].contains(provider) && !result.isEmpty
        } catch is CancellationError {} catch { if generation == token { self.error = error.localizedDescription } }
    }
}
struct BrowseView: View {
    @StateObject private var model = BrowseModel()
    @State private var query = ""
    @State private var submitted = ""
    @State private var provider = "moviebox"
    @AppStorage("hideHindi") private var hideHindi = true
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack { Text("Find your next watch").font(.title2.bold()); Spacer(); Picker("Provider", selection: $provider) { ForEach(Providers.all, id: \.1) { Text($0.0).tag($0.1) } } }
                Toggle("Hide Hindi releases", isOn: $hideHindi).font(.subheadline)
                if model.busy && model.items.isEmpty { ProgressView("Finding something good…").frame(maxWidth: .infinity).padding(50) }
                if let error = model.error { Text(error).foregroundStyle(.orange); Button("Retry") { reload() } }
                CatalogGrid(items: model.items.filter { !hideHindi || !CatalogFilter.hides($0.title) })
                if !model.busy && model.items.isEmpty { ContentUnavailableView("Find something to watch", systemImage: "magnifyingglass", description: Text(provider == "moviebox" ? "Try a different title or provider." : "Enter a title to search this provider.")) }
                if model.more { Button { Task { await model.load(query: submitted, provider: provider, append: true) } } label: { if model.busy { ProgressView() } else { Text("Load more") } }.buttonStyle(.bordered).disabled(model.busy).frame(maxWidth: .infinity) }
            }.padding()
        }.navigationTitle("Touch Moviebox")
        .searchable(text: $query, prompt: "Movies and shows")
        .onSubmit(of: .search) { submitted = query.trimmingCharacters(in: .whitespacesAndNewlines); reload() }
        .onChange(of: provider) { _ in reload() }
        .task { if model.items.isEmpty { await model.load(query: submitted, provider: provider) } }
        .refreshable { await model.load(query: submitted, provider: provider) }
    }
    private func reload() { Task { await model.load(query: submitted, provider: provider) } }
}

struct DetailView: View {
    let item: CatalogItem
    @EnvironmentObject private var library: Library
    @State private var details: MediaDetails?
    @State private var error: String?
    @State private var busy = false
    @State private var releases: [Release] = []
    @State private var showReleases = false
    @State private var season = 0
    @State private var episode = 0
    @State private var playing: PlayRequest?
    @State private var pendingPlay: PlayRequest?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 20) {
                    Poster(url: details?.poster_url ?? item.poster, title: item.title).frame(width: 140)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(details?.title ?? item.title).font(.title2.bold())
                        Text([details?.year ?? item.year, details?.duration, details?.imdb_rating.map { "IMDb \($0)" }].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
                        Button { library.toggle(details?.catalog ?? item) } label: { Label(library.saved.contains(where: { $0.id == item.id }) ? "Saved" : "Save", systemImage: library.saved.contains(where: { $0.id == item.id }) ? "bookmark.fill" : "bookmark") }.buttonStyle(.bordered)
                    }
                }
                if let details {
                    if !details.genres.isEmpty { Text(details.genres.joined(separator: " · ")).font(.subheadline).foregroundStyle(.mint) }
                    Text(details.description ?? "No description available.")
                    if let stars = details.stars, !stars.isEmpty { Text("Cast: " + stars).font(.subheadline).foregroundStyle(.secondary) }
                    if let director = details.director, !director.isEmpty { Text("Director: " + director).font(.subheadline).foregroundStyle(.secondary) }
                    if !details.dubs.isEmpty {
                        Menu("Audio versions") { ForEach(details.dubs) { dub in NavigationLink(dub.label.isEmpty ? dub.language : dub.label) { DetailView(item: CatalogItem(mediaID: MediaID(provider: details.id.provider, value: dub.subject_id), title: details.title, mediaType: details.media_type, year: details.year, poster: details.poster_url)) } } }
                    }
                    if details.seasons.isEmpty {
                        Button("Choose release", systemImage: "play.fill") { findReleases(season: 0, episode: 0) }.buttonStyle(.borderedProminent).disabled(busy)
                    } else {
                        Picker("Season", selection: $season) { ForEach(details.seasons) { Text("Season \($0.number)").tag($0.number) } }.pickerStyle(.menu)
                        ForEach(details.seasons.first(where: { $0.number == season })?.episodes ?? []) { ep in
                            Button { findReleases(season: ep.season, episode: ep.number) } label: {
                                HStack(alignment: .top) { Image(systemName: "play.circle.fill").font(.title2); VStack(alignment: .leading) { Text("\(ep.number). \(ep.title ?? "Episode \(ep.number)")").font(.headline); if let overview = ep.overview { Text(overview).font(.caption).foregroundStyle(.secondary).lineLimit(3) } }; Spacer() }.padding(.vertical, 8)
                            }.buttonStyle(.plain).disabled(busy)
                        }
                    }
                }
                if busy { ProgressView("Preparing…") }
                if let error { Text(error).foregroundStyle(.orange); Button("Retry details") { Task { await load() } } }
            }.padding()
        }.navigationTitle("Details").navigationBarTitleDisplayMode(.inline).task(id: item.id) { await load() }
        .sheet(isPresented: $showReleases, onDismiss: { playing = pendingPlay; pendingPlay = nil }) {
            NavigationStack {
                List(releases) { release in NavigationLink { ReleaseView(release: release, item: details?.catalog ?? item, season: season, episode: episode) { request in pendingPlay = request; library.watched(details?.catalog ?? item); showReleases = false } } label: { VStack(alignment: .leading, spacing: 5) { Text(release.label).font(.headline); Text(release.filename).font(.caption).foregroundStyle(.secondary); if let size = release.size_bytes { Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file)).font(.caption) } } } }.navigationTitle("Choose a release").toolbar { Button("Done") { showReleases = false } }
            }
        }.fullScreenCover(item: $playing) { PlayerScreen(request: $0) }
    }
    private func load() async {
        busy = true; error = nil; defer { busy = false }
        do { let value: MediaDetails = try await Engine.shared.call(["op": "details", "provider": item.mediaID.provider, "id": item.mediaID.value]); details = value; season = value.seasons.first?.number ?? 0 } catch { self.error = error.localizedDescription }
    }
    private func findReleases(season: Int, episode: Int) {
        self.season = season; self.episode = episode; busy = true; error = nil
        Task { defer { busy = false }; do { releases = try await Engine.shared.call(["op": "releases", "provider": item.mediaID.provider, "id": item.mediaID.value, "season": season, "episode": episode]); if releases.isEmpty { error = "No releases found. Try another provider." } else { showReleases = true } } catch { self.error = error.localizedDescription } }
    }
}

struct ReleaseView: View {
    let release: Release; let item: CatalogItem; let season: Int; let episode: Int
    var play: (PlayRequest) -> Void
    @State private var source: PlaybackSource?
    @State private var subtitles: [Subtitle] = []
    @State private var chosenSubtitle = ""
    @State private var busy = false
    @State private var message: String?
    @State private var casting = false
    var title: String { item.title + (episode > 0 ? " S\(season) E\(episode)" : "") }
    var key: String { item.id + ":\(season):\(episode)" }
    var body: some View {
        List {
            Section { Text(release.filename); Text(release.label).foregroundStyle(.secondary) }
            if busy { ProgressView("Preparing source…") }
            if let message { Text(message).foregroundStyle(.orange) }
            Section {
                Button("Play in Touch Moviebox", systemImage: "play.fill") { if var source { source.subtitle = chosenSubtitle.isEmpty ? nil : chosenSubtitle; if !chosenSubtitle.isEmpty { UserDefaults.standard.set(true, forKey: "captions.enabled") }; play(PlayRequest(source: source, title: title, key: key)) } }.disabled(source == nil || busy)
                Button("Cast to Roku", systemImage: "tv") { casting = true }.disabled(source == nil || busy)
                Button("Download for offline", systemImage: "arrow.down.circle") { download() }.disabled(busy)
                Button("Find subtitle languages", systemImage: "captions.bubble") { captions() }.disabled(busy || release.resource_id == nil || item.mediaID.provider != "moviebox")
                if !subtitles.isEmpty { Picker("Subtitle language", selection: $chosenSubtitle) { Text("None").tag(""); ForEach(subtitles) { Text($0.name).tag($0.url) } } }
            }
            if source == nil && !busy { Button("Retry source") { Task { await resolve() } } }
        }.navigationTitle("Ready to watch?").task { await resolve() }
        .sheet(isPresented: $casting) { if let source { RokuCastView(source: source, title: title) } }
    }
    private func resolved(download: Bool = false) async throws -> PlaybackSource { try await Engine.shared.call(["op": "resolve", "provider": release.provider, "release": release.object, "download": download]) }
    private func resolve() async { busy = true; defer { busy = false }; do { source = try await resolved(); message = nil } catch { message = error.localizedDescription } }
    private func download() { busy = true; Task { defer { busy = false }; do { let downloadSource = try await resolved(download: true); try DownloadManager.shared.add(source: downloadSource, title: title); message = "Download started. Find it in Downloads." } catch { message = error.localizedDescription } } }
    private func captions() { busy = true; Task { defer { busy = false }; do { subtitles = try await Engine.shared.call(["op": "captions", "provider": item.mediaID.provider, "id": item.mediaID.value, "resource_id": release.resource_id ?? "", "season": season, "episode": episode]); if subtitles.isEmpty { message = "No additional subtitles available." } } catch { message = error.localizedDescription } } }
}
