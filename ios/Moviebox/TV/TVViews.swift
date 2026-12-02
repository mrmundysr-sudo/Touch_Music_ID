import SwiftUI
import UniformTypeIdentifiers

struct LiveTVView: View {
    @EnvironmentObject private var tv: TVStore
    @State private var query = ""
    @State private var group = "All"
    @State private var sourceID = "All"
    @State private var layout = "Guide"
    @State private var favorites = false
    @State private var playing: PlayRequest?
    @State private var website: TVStream?
    @State private var selected: Station?
    @State private var pendingStream: TVStream?
    @State private var detail: Program?
    @State private var detailStation: Station?
    @State private var offset = 0
    var filtered: [Station] {
        tv.stations.filter { station in
            (!favorites || tv.state.favorites.contains(station.id)) && (group == "All" || station.streams.contains { $0.group == group }) && (sourceID == "All" || station.streams.contains { $0.sourceID == sourceID }) && (query.isEmpty || station.name.localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Layout", selection: $layout) { Text("Guide").tag("Guide"); Text("Channels").tag("Channels") }.pickerStyle(.segmented)
                Button { favorites.toggle() } label: { Image(systemName: favorites ? "star.fill" : "star") }.accessibilityLabel("Favorites only")
                Menu {
                    Picker("Group", selection: $group) { Text("All groups").tag("All"); ForEach(Array(Set(tv.stations.flatMap { $0.streams.map(\.group) }.filter { !$0.isEmpty })).sorted(), id: \.self) { Text($0).tag($0) } }
                    Picker("Playlist", selection: $sourceID) { Text("All playlists").tag("All"); ForEach(tv.state.sources.filter(\.enabled)) { Text($0.name).tag($0.id) } }
                } label: { Image(systemName: "line.3.horizontal.decrease.circle") }
            }.padding(.horizontal).padding(.vertical, 8)
            if tv.busy { HStack { ProgressView(); Text(tv.status).font(.caption); Spacer(); Button("Cancel") { tv.cancel() } }.padding(.horizontal).padding(.bottom, 8) }
            if filtered.isEmpty { ContentUnavailableView("Your channels", systemImage: "tv", description: Text("Add a playlist or website channel using Playlists. Saved channels stay available while guides update.")); Spacer() }
            else if layout == "Channels" {
                List(filtered) { station in
                    HStack {
                        AsyncImage(url: URL(string: station.logo)) { $0.resizable().scaledToFit() } placeholder: { Image(systemName: "tv") }.frame(width: 42, height: 42)
                        Button { watch(station) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text((tv.state.numbers[station.id].map { $0 + " · " } ?? "") + station.name).font(.headline)
                                Text(tv.listings(station).first { $0.start <= Date() && $0.stop > Date() }?.title ?? "Program information unavailable").font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain)
                        Spacer()
                        Button { tv.toggleFavorite(station.id) } label: { Image(systemName: tv.state.favorites.contains(station.id) ? "star.fill" : "star") }.buttonStyle(.borderless)
                        Button { selected = station } label: { Image(systemName: "ellipsis") }.buttonStyle(.borderless)
                    }.contextMenu { Button("Channel options") { selected = station }; Button("Watch live") { watch(station) } }
                }
            } else { guide }
        }.navigationTitle("Live TV").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "Find a channel")
        .toolbar { ToolbarItemGroup(placement: .topBarTrailing) { Button { tv.refresh() } label: { Image(systemName: "arrow.clockwise") }.disabled(tv.busy); NavigationLink("Playlists") { PlaylistView() } } }
        .task { if tv.feeds.isEmpty { await tv.loadGuideCache() } }
        .sheet(item: $selected, onDismiss: { if let stream = pendingStream { pendingStream = nil; play(stream) } }) { station in StationOptions(station: station) { stream in pendingStream = stream; selected = nil } }
        .sheet(item: $website) { stream in WebsiteView(url: URL(string: stream.url)!, title: stream.name) }
        .sheet(item: $detail) { program in NavigationStack { List { Text(program.title).font(.title2.bold()); Text(program.start.formatted(date: .abbreviated, time: .shortened) + " – " + program.stop.formatted(date: .omitted, time: .shortened)); Text(program.description.isEmpty ? "No description available." : program.description); if program.start > Date() { Text("Watch opens this channel's current live stream.").font(.caption).foregroundStyle(.secondary) }; Button("Watch live") { detail = nil; if let detailStation { watch(detailStation) } } }.toolbar { Button("Done") { detail = nil } }.navigationTitle(detailStation?.name ?? "Program") } }
        .fullScreenCover(item: $playing) { PlayerScreen(request: $0) }
        .alert("Live TV", isPresented: Binding(get: { tv.error != nil }, set: { if !$0 { tv.error = nil } })) { Button("OK", role: .cancel) { tv.error = nil } } message: { Text(tv.error ?? "") }
    }
    private var guide: some View {
        TimelineView(.periodic(from: Date(), by: 60)) { context in
            let start = Date(timeIntervalSince1970: floor(context.date.timeIntervalSince1970 / 1800) * 1800).addingTimeInterval(Double(offset) * 3600)
            let end = start.addingTimeInterval(6 * 3600)
            VStack(spacing: 0) {
                HStack { Button { offset = max(-3, offset - 6) } label: { Image(systemName: "chevron.left") }; Spacer(); Text(start.formatted(date: .abbreviated, time: .shortened)).font(.caption); Spacer(); Button("Now") { offset = 0 }; Button { offset = min(42, offset + 6) } label: { Image(systemName: "chevron.right") } }.padding(.horizontal).padding(.vertical, 8)
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 0) { Text("Channel").frame(width: 140); ForEach(0..<6) { h in Text(start.addingTimeInterval(Double(h) * 3600).formatted(date: .omitted, time: .shortened)).font(.caption.monospacedDigit()).frame(width: 140, alignment: .leading) } }.frame(height: 28)
                        ForEach(filtered) { station in
                            HStack(spacing: 0) {
                                Button { watch(station) } label: { VStack(alignment: .leading) { Text(tv.state.numbers[station.id] ?? "").font(.caption); Text(station.name).font(.subheadline.bold()).lineLimit(2); if station.streams.allSatisfy(\.web) { Text("WEB").font(.caption2).foregroundStyle(.mint) } }.padding(8).frame(width: 140, height: 76, alignment: .leading) }.buttonStyle(.plain).contextMenu { Button("Channel options") { selected = station }; Button("Favorite") { tv.toggleFavorite(station.id) } }
                                ZStack(alignment: .leading) {
                                    Color(.secondarySystemBackground)
                                    let programs = tv.listings(station).filter { $0.stop > start && $0.start < end }
                                    if programs.isEmpty { Text("No listings · tap channel to watch").font(.caption).foregroundStyle(.secondary).padding(12) }
                                    ForEach(programs) { program in
                                        let left = max(0, program.start.timeIntervalSince(start) / 3600 * 140)
                                        let width = min(840 - left, program.stop.timeIntervalSince(max(start, program.start)) / 3600 * 140)
                                        Button { detailStation = station; detail = program } label: { VStack(alignment: .leading, spacing: 4) { Text(program.title).font(.caption.bold()).lineLimit(2); Text(program.start.formatted(date: .omitted, time: .shortened)).font(.caption2) }.padding(6).frame(width: max(1, width - 2), height: 72, alignment: .leading).background(program.start <= context.date && program.stop > context.date ? Color.mint.opacity(0.25) : Color(.tertiarySystemBackground)).clipShape(RoundedRectangle(cornerRadius: 5)) }.buttonStyle(.plain).offset(x: left)
                                    }
                                }.frame(width: 840, height: 76)
                            }
                        }
                    }.padding(.horizontal)
                }
            }
        }
    }
    private func watch(_ station: Station) { if let preferred = tv.state.preferred[station.id], let stream = station.streams.first(where: { $0.id == preferred }) { play(stream) } else if station.streams.count == 1 { play(station.streams[0]) } else { selected = station } }
    private func play(_ stream: TVStream) { if stream.web { website = stream } else { playing = PlayRequest(source: PlaybackSource(url: stream.url, headers: stream.headers, live: true), title: stream.name, key: "tv:" + stream.stationKey) } }
}

extension Station { /* Identifiable already supplies sheet identity. */ }
struct StationOptions: View {
    var station: Station; var play: (TVStream) -> Void
    @EnvironmentObject private var tv: TVStore
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var guideSearch = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("Sources") { ForEach(station.streams) { stream in
                    HStack { Button((stream.web ? "🌐 " : "▶ ") + (tv.state.sources.first { $0.id == stream.sourceID }?.name ?? "Source")) { play(stream) }; Spacer(); Button { tv.state.preferred[station.id] = stream.id; tv.save() } label: { Image(systemName: tv.state.preferred[station.id] == stream.id ? "star.fill" : "star") } }.buttonStyle(.borderless)
                } }
                Section {
                    Button(tv.state.favorites.contains(station.id) ? "Remove favorite" : "Add to favorites") { tv.toggleFavorite(station.id) }
                    HStack { TextField("Channel number", text: $number).keyboardType(.decimalPad); Button("Save") { tv.state.numbers = tv.state.numbers.filter { $0.value != number || $0.key == station.id }; tv.state.numbers[station.id] = number.isEmpty ? nil : number; tv.save() } }
                }
                Section("Match guide channel") {
                    TextField("Search guide channels", text: $guideSearch)
                    Button("Automatic matching") { tv.map(station, channel: nil) }.disabled(tv.busy)
                    Button("No guide mapping") { tv.map(station, channel: "-") }.disabled(tv.busy)
                    ForEach(tv.channels.filter { guideSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(guideSearch) }.prefix(200)) { channel in Button(channel.name + " · " + channel.id) { tv.map(station, channel: channel.id) }.disabled(tv.busy) }
                }
            }.navigationTitle(station.name).toolbar { Button("Done") { dismiss() } }.onAppear { number = tv.state.numbers[station.id] ?? "" }
        }
    }
}

struct PlaylistView: View {
    @EnvironmentObject private var tv: TVStore
    @State private var kind: String?
    @State private var importGuide = false
    @State private var importer = false
    @State private var editing: TVSource?
    var body: some View {
        List {
            Section("Add channels") {
                Button("Playlist URL", systemImage: "link") { kind = "playlist" }
                Button("Import playlist files", systemImage: "doc") { importGuide = false; importer = true }
                Button("Website channel", systemImage: "globe") { kind = "website" }
                Menu("Quick add") { ForEach(TVStore.presets, id: \.0) { preset in Button(preset.0) { tv.addPlaylist(url: preset.1, name: preset.0) } } }
            }.disabled(tv.busy)
            Section("Your playlists") { ForEach(tv.state.sources) { source in VStack(alignment: .leading) {
                Toggle(source.name, isOn: Binding(get: { tv.state.sources.first { $0.id == source.id }?.enabled ?? false }, set: { _ in tv.toggleSource(source.id) })).disabled(tv.busy)
                Text("\(tv.state.streams.filter { $0.sourceID == source.id }.count) channels · \(source.web ? "Website channel" : source.local ? "Imported file" : "URL playlist")").font(.caption).foregroundStyle(.secondary)
                if let error = source.error { Text(error).font(.caption).foregroundStyle(.orange) }
                Button(source.web ? "Edit website" : "Rename") { editing = source }
            }.swipeActions { Button("Remove", role: .destructive) { tv.removeSource(source.id) }.disabled(tv.busy) } } }
            Section("Program listings · XMLTV") {
                Button("Guide URL") { kind = "guide" }; Button("Import guide files") { importGuide = true; importer = true }
                Button("Use US local guide") { tv.addGuide(TVStore.defaultGuide) }; Button("Use Samsung TV Plus guide") { tv.addGuide(TVStore.samsungGuide) }
                ForEach(tv.state.guides) { guide in VStack(alignment: .leading) { Text(guide.local ? guide.location : URL(string: guide.location)?.host ?? "Guide"); if let date = guide.updated { Text("Updated " + date.formatted()).font(.caption).foregroundStyle(.secondary) }; if let error = guide.error { Text(error).font(.caption).foregroundStyle(.orange) } }.swipeActions { Button("Remove", role: .destructive) { tv.removeGuide(guide.id) } } }
            }.disabled(tv.busy)
            if tv.busy { Section { ProgressView(tv.status); Button("Cancel update") { tv.cancel() } } }
            Section { Text("Channels and listings are saved locally. Refresh updates URL sources; imported files stay until replaced or removed. Large guide imports continue while this screen remains active; iOS may suspend the app when it leaves the foreground.").font(.caption).foregroundStyle(.secondary) }
        }.navigationTitle("Playlists").toolbar { Button("Refresh") { tv.refresh() }.disabled(tv.busy) }
        .sheet(isPresented: Binding(get: { kind != nil }, set: { if !$0 { kind = nil } })) { SourceForm(kind: kind ?? "playlist") { kind = nil } }
        .sheet(item: $editing) { source in SourceForm(kind: source.web ? "website" : "rename", editing: source) { editing = nil } }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in do { tv.importFiles(try result.get(), guide: importGuide) } catch { tv.error = error.localizedDescription } }
    }
}
struct SourceForm: View {
    var kind: String; var editing: TVSource?; var done: () -> Void
    @EnvironmentObject private var tv: TVStore
    @State private var name = ""
    @State private var url = ""
    @State private var logo = ""
    @State private var epg = ""
    @State private var group = ""
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                if kind != "guide" { TextField("Name", text: $name) }
                if kind != "rename" { TextField("HTTP or HTTPS URL", text: $url).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled() }
                if kind == "website" { TextField("Logo URL (optional)", text: $logo).textInputAutocapitalization(.never); TextField("Guide ID (optional)", text: $epg); TextField("Group", text: $group); Text("Opens the website's player. Some sites need you to tap Play or sign in.").font(.caption) }
                if let error { Text(error).foregroundStyle(.orange) }
            }.navigationTitle(kind == "guide" ? "Add guide" : kind == "website" ? "Website channel" : kind == "rename" ? "Rename playlist" : "Add playlist")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) }; ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(kind == "rename" ? name.trimmingCharacters(in: .whitespaces).isEmpty : Net.httpURL(url) == nil) } }
            .onAppear { if let editing { name = editing.name; url = editing.location; if let stream = tv.state.streams.first(where: { $0.sourceID == editing.id }) { logo = stream.logo; epg = stream.epgID; group = stream.group } } }
        }
    }
    private func save() {
        do {
            if kind == "guide" { tv.addGuide(url) }
            else if kind == "rename", let editing, let i = tv.state.sources.firstIndex(where: { $0.id == editing.id }) { tv.state.sources[i].name = name.trimmingCharacters(in: .whitespaces); tv.save() }
            else if kind == "website" { try tv.website(name: name, url: url, logo: logo, epgID: epg, group: group, editing: editing?.id) }
            else { tv.addPlaylist(url: url, name: name) }
            done()
        } catch { self.error = error.localizedDescription }
    }
}
