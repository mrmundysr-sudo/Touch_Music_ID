import Foundation
import SwiftUI

enum Storage {
    static var directory: URL {
        let path = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Moviebox", isDirectory: true)
        try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }
    static func read<T: Decodable>(_ name: String, as: T.Type) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
    static func save<T: Encodable>(_ value: T, name: String) throws {
        try JSONEncoder().encode(value).write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}
@MainActor final class Library: ObservableObject {
    @Published var saved: [CatalogItem] = []
    @Published var recent: [CatalogItem] = []
    @Published var error: String?
    init() {
        saved = Storage.read("saved.json", as: [CatalogItem].self) ?? []
        recent = Storage.read("recent.json", as: [CatalogItem].self) ?? []
    }
    func toggle(_ item: CatalogItem) {
        if saved.contains(where: { $0.id == item.id }) { saved.removeAll { $0.id == item.id } } else { saved.insert(item, at: 0) }
        persist()
    }
    func watched(_ item: CatalogItem) { recent.removeAll { $0.id == item.id }; recent.insert(item, at: 0); recent = Array(recent.prefix(200)); persist() }
    func clearRecent() { recent = []; persist() }
    private func persist() { do { try Storage.save(saved, name: "saved.json"); try Storage.save(recent, name: "recent.json") } catch { self.error = "Could not save your library: \(error.localizedDescription)" } }
}

struct Poster: View {
    var url: String?; var title: String
    var body: some View {
        AsyncImage(url: URL(string: url ?? "")) { image in image.resizable().scaledToFill() } placeholder: {
            ZStack { Color(.secondarySystemBackground); Image(systemName: "film.stack").font(.largeTitle).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity).aspectRatio(2/3, contentMode: .fit).clipped().clipShape(RoundedRectangle(cornerRadius: 14)).accessibilityLabel(title)
    }
}

struct CatalogGrid: View {
    var items: [CatalogItem]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 14)], spacing: 20) {
            ForEach(items) { item in
                NavigationLink { DetailView(item: item) } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        Poster(url: item.poster, title: item.title)
                        Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text([item.year, item.mediaType.capitalized].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
            }
        }
    }
}
