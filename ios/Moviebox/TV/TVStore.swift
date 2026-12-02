import Foundation

enum Net {
    static func httpURL(_ raw: String) -> URL? {
        guard let u = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = u.scheme?.lowercased(), ["http", "https"].contains(scheme), u.host != nil else { return nil }; return u
    }
    static func file(_ raw: String, limit: Int = 80 * 1024 * 1024) async throws -> URL {
        guard let url = httpURL(raw) else { throw AppError.message("Enter a valid HTTP or HTTPS URL.") }
        var req = URLRequest(url: url); req.timeoutInterval = 90
        let (file, response) = try await URLSession.shared.download(for: req)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { try? FileManager.default.removeItem(at: file); throw AppError.message("The server did not return this file.") }
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= limit else { try? FileManager.default.removeItem(at: file); throw AppError.message("This file exceeds the import size limit.") }
        return file
    }
}

@MainActor final class TVStore: ObservableObject {
    @Published var state: TVState
    @Published var feeds: [String: GuideFeed] = [:]
    @Published var status = ""
    @Published var busy = false
    @Published var error: String?
    private(set) var programs: [String: [Program]] = [:]
    private(set) var channels: [GuideChannel] = []
    private var matches: [String: String] = [:]
    var stations: [Station] { TVLogic.stations(state) }
    private var job: Task<Void, Never>?
    static let defaultGuide = "https://raw.githubusercontent.com/acidjesuz/EPGTalk/master/US_local_guide.xml.gz"
    static let samsungGuide = "https://raw.githubusercontent.com/matthuisman/i.mjh.nz/master/SamsungTVPlus/us.xml.gz"
    static let presets = [("Samsung", "https://raw.githubusercontent.com/iptv-org/iptv/master/streams/us_samsung.m3u"), ("Fire TV", "https://raw.githubusercontent.com/iptv-org/iptv/master/streams/us_firetv.m3u"), ("US local", "https://raw.githubusercontent.com/iptv-org/iptv/master/streams/us_local.m3u"), ("Canada", "https://iptv-org.github.io/iptv/countries/ca.m3u"), ("USA", "https://iptv-org.github.io/iptv/countries/us.m3u"), ("UK", "https://iptv-org.github.io/iptv/countries/uk.m3u")]
    init() { state = Storage.read("tv.json", as: TVState.self) ?? TVState() }
    func loadGuideCache() async {
        let cached = await Task.detached { Storage.read("guides.json", as: [String: GuideFeed].self) ?? [:] }.value
        feeds = cached; reindex()
        if !state.guides.isEmpty { run { await self.refreshGuides(force: false) } }
    }
    func reindex() {
        var catalogue: [String: GuideChannel] = [:], shows: [String: Program] = [:]
        for feed in feeds.values {
            feed.channels.forEach { catalogue[$0.id] = $0 }
            for show in feed.programs where show.stop > Date().addingTimeInterval(-10800) { shows[show.id] = show }
        }
        channels = catalogue.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let index = GuideIndex(channels)
        matches = Dictionary(uniqueKeysWithValues: stations.compactMap { station in index.match(station, override: state.mappings[station.id]).map { (station.id, $0) } })
        programs = Dictionary(grouping: shows.values, by: \.channel).mapValues { $0.sorted { $0.start < $1.start } }
    }
    func listings(_ station: Station) -> [Program] {
        guard let id = matches[station.id] else { return [] }
        return programs[id] ?? []
    }
    func save() { do { try Storage.save(state, name: "tv.json") } catch { self.error = "Could not save your channel lineup." } }
    func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }; busy = true
        job = Task { defer { busy = false; job = nil }; do { try await operation(); status = "Saved channels are ready." } catch is CancellationError { status = "Cancelled. Saved channels were kept." } catch { self.error = error.localizedDescription; status = "Saved channels were kept." } }
    }
    func cancel() { job?.cancel() }
    func addPlaylist(url: String, name: String) {
        run { let file = try await Net.file(url, limit: 15 * 1024 * 1024); defer { try? FileManager.default.removeItem(at: file) }; try await self.installPlaylist(file: file, name: name.isEmpty ? URL(string: url)?.host ?? "Playlist" : name, location: url, local: false); try await self.rebuildCachedGuides(); await self.refreshGuides(force: false) }
    }
    func installPlaylist(file: URL, name: String, location: String, local: Bool) async throws {
        status = "Reading \(name)…"
        let existing = state.sources.first { $0.location == location && !$0.web }
        let id = existing?.id ?? UUID().uuidString
        let parsed = try await Task.detached {
            guard (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 15 * 1024 * 1024 else { throw AppError.message("Playlist exceeds 15 MB.") }
            return try M3U.parse(String(contentsOf: file, encoding: .utf8), sourceID: id)
        }.value
        try Task.checkCancellation()
        if local { try Data(contentsOf: file).write(to: Storage.directory.appendingPathComponent("playlist-\(id).m3u"), options: .atomic) }
        var source = existing ?? TVSource(id: id, name: name, location: location, local: local)
        source.name = name; source.updated = Date(); source.error = nil
        state.sources.removeAll { $0.id == id }; state.sources.append(source)
        state.streams.removeAll { $0.sourceID == id }; state.streams += parsed.streams
        var guideURLs = parsed.guides
        if state.guides.isEmpty { guideURLs.append(Self.defaultGuide) }
        if location.lowercased().contains("samsung") { guideURLs.append(Self.samsungGuide) }
        for url in guideURLs where !state.guides.contains(where: { $0.location == url }) { state.guides.append(GuideSource(location: url)) }
        reindex(); save()
    }
    func importFiles(_ urls: [URL], guide: Bool) {
        run {
            var failures: [String] = []
            for url in urls {
                try Task.checkCancellation()
                let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    if guide { let source = GuideSource(location: "Imported \(url.lastPathComponent)", local: true); try await self.installGuide(source, file: url) }
                    else { try await self.installPlaylist(file: url, name: url.deletingPathExtension().lastPathComponent, location: UUID().uuidString, local: true) }
                } catch is CancellationError { throw CancellationError() } catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
            }
            if !failures.isEmpty { self.error = failures.joined(separator: "\n") }
            try await self.rebuildCachedGuides()
            await self.refreshGuides(force: false)
        }
    }
    func addGuide(_ url: String) { run { guard Net.httpURL(url) != nil else { throw AppError.message("Enter a guide URL.") }; let source = self.state.guides.first { $0.location == url } ?? GuideSource(location: url); let file = try await Net.file(url); defer { try? FileManager.default.removeItem(at: file) }; try await self.installGuide(source, file: file) } }
    private func installGuide(_ source: GuideSource, file: URL) async throws {
        status = "Reading program listings…"
        let target = Storage.directory.appendingPathComponent("guide-\(source.id).xml")
        let stage = Storage.directory.appendingPathComponent("stage-\(UUID()).xml")
        let lineup = stations, mappings = state.mappings
        defer { try? FileManager.default.removeItem(at: stage) }
        let feed = try await Task.detached {
            try Gzip.expand(file, to: stage)
            return try XMLTV.decode(file: stage, stations: lineup, mappings: mappings)
        }.value
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: target.path) { _ = try FileManager.default.replaceItemAt(target, withItemAt: stage) } else { try FileManager.default.moveItem(at: stage, to: target) }
        var source = source; source.updated = Date(); source.attempted = Date(); source.error = nil
        state.guides.removeAll { $0.id == source.id }; state.guides.append(source)
        feeds[source.id] = feed; reindex(); save()
        let copy = feeds; try await Task.detached { try Storage.save(copy, name: "guides.json") }.value
    }
    func refresh() {
        run {
            for source in self.state.sources.filter({ $0.enabled && !$0.local && !$0.web }) {
                try Task.checkCancellation(); self.status = "Updating \(source.name)…"
                do { let file = try await Net.file(source.location, limit: 15 * 1024 * 1024); defer { try? FileManager.default.removeItem(at: file) }; try await self.installPlaylist(file: file, name: source.name, location: source.location, local: false) }
                catch is CancellationError { throw CancellationError() }
                catch { if let i = self.state.sources.firstIndex(where: { $0.id == source.id }) { self.state.sources[i].error = error.localizedDescription }; self.save() }
            }
            await self.refreshGuides(force: true)
        }
    }
    private func refreshGuides(force: Bool) async {
        let due = state.guides.filter { !$0.local && (force || ($0.updated.map { Date().timeIntervalSince($0) > 86400 } ?? true) && ($0.attempted.map { Date().timeIntervalSince($0) > 1800 } ?? true)) }
        for var source in due {
            if Task.isCancelled { break }
            source.attempted = Date()
            if let i = state.guides.firstIndex(where: { $0.id == source.id }) { state.guides[i].attempted = source.attempted }; save()
            do { let file = try await Net.file(source.location); defer { try? FileManager.default.removeItem(at: file) }; try await installGuide(source, file: file) }
            catch { if let i = state.guides.firstIndex(where: { $0.id == source.id }) { state.guides[i].error = error is CancellationError ? "Cancelled" : error.localizedDescription }; save() }
        }
    }
    func toggleFavorite(_ key: String) { if !state.favorites.insert(key).inserted { state.favorites.remove(key) }; save() }
    func toggleSource(_ id: String) { if let i = state.sources.firstIndex(where: { $0.id == id }) { state.sources[i].enabled.toggle(); reindex(); save(); if state.sources[i].enabled { run { try await self.rebuildCachedGuides() } } } }
    func removeSource(_ id: String) { state.sources.removeAll { $0.id == id }; state.streams.removeAll { $0.sourceID == id }; try? FileManager.default.removeItem(at: Storage.directory.appendingPathComponent("playlist-\(id).m3u")); reindex(); save() }
    func removeGuide(_ id: String) { state.guides.removeAll { $0.id == id }; feeds.removeValue(forKey: id); reindex(); save(); try? Storage.save(feeds, name: "guides.json"); try? FileManager.default.removeItem(at: Storage.directory.appendingPathComponent("guide-\(id).xml")) }
    func map(_ station: Station, channel: String?) {
        state.mappings[station.id] = channel; save()
        run { try await self.rebuildCachedGuides() }
    }
    private func rebuildCachedGuides() async throws {
            for source in self.state.guides {
                let file = Storage.directory.appendingPathComponent("guide-\(source.id).xml"), lineup = self.stations, mappings = self.state.mappings
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                let feed = try await Task.detached { try XMLTV.decode(file: file, stations: lineup, mappings: mappings) }.value
                try Task.checkCancellation(); self.feeds[source.id] = feed
            }
            self.reindex(); let copy = self.feeds; try await Task.detached { try Storage.save(copy, name: "guides.json") }.value
    }
    func website(name: String, url: String, logo: String, epgID: String, group: String, editing: String? = nil) throws {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, Net.httpURL(url) != nil, logo.isEmpty || Net.httpURL(logo) != nil else { throw AppError.message("Enter a channel name and valid HTTP URLs.") }
        let id = editing ?? UUID().uuidString
        let previous = state.streams.first { $0.sourceID == id }
        let enabled = state.sources.first { $0.id == id }?.enabled ?? true
        let wasPreferred = previous.map { state.preferred[$0.stationKey] == $0.id } ?? false
        let stream = TVStream(sourceID: id, epgID: epgID, name: name, url: url, logo: logo, group: group.isEmpty ? "Web channels" : group, web: true)
        state.sources.removeAll { $0.id == id }; state.streams.removeAll { $0.sourceID == id }
        state.sources.append(TVSource(id: id, name: name, location: url, enabled: enabled, web: true, updated: Date()))
        state.streams.append(stream)
        if let old = previous?.stationKey, old != stream.stationKey, !state.streams.contains(where: { $0.stationKey == old }) {
            if state.favorites.remove(old) != nil { state.favorites.insert(stream.stationKey) }
            if let mapping = state.mappings.removeValue(forKey: old) { state.mappings[stream.stationKey] = mapping }
            if let number = state.numbers.removeValue(forKey: old) { state.numbers[stream.stationKey] = number }
            state.preferred.removeValue(forKey: old)
        }
        if wasPreferred { state.preferred[stream.stationKey] = stream.id }
        reindex(); save(); run { try await self.rebuildCachedGuides() }
    }
}
