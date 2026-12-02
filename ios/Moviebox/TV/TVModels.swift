import Foundation

struct TVSource: Codable, Identifiable {
    var id = UUID().uuidString; var name: String; var location: String
    var local = false; var enabled = true; var web = false; var updated: Date?; var error: String?
}
struct TVStream: Codable, Identifiable, Hashable {
    var sourceID: String; var epgID = ""; var name: String; var url: String; var logo = ""; var group = ""
    var headers: [[String]] = []; var web = false
    var id: String { sourceID + "|" + url }
    var stationKey: String { epgID.isEmpty ? "name:" + TVLogic.normalized(name) : "epg:" + TVLogic.canonical(epgID) }
}
struct Station: Identifiable {
    var id: String; var streams: [TVStream]
    var name: String { streams[0].name }
    var logo: String { streams.first { !$0.logo.isEmpty }?.logo ?? "" }
    var group: String { streams.first { !$0.group.isEmpty }?.group ?? "" }
}
struct GuideSource: Codable, Identifiable { var id = UUID().uuidString; var location: String; var local = false; var updated: Date?; var attempted: Date?; var error: String? }
struct GuideChannel: Codable, Identifiable { var id: String; var name: String; var logo = "" }
struct Program: Codable, Identifiable {
    var channel: String; var title: String; var description: String; var start: Date; var stop: Date
    var id: String { channel + ":" + String(start.timeIntervalSince1970) }
}
struct GuideFeed: Codable { var channels: [GuideChannel] = []; var programs: [Program] = [] }
struct TVState: Codable {
    var sources: [TVSource] = []; var streams: [TVStream] = []; var guides: [GuideSource] = []
    var favorites: Set<String> = []; var mappings: [String: String] = [:]; var preferred: [String: String] = [:]; var numbers: [String: String] = [:]
}
enum TVLogic {
    static func canonical(_ id: String) -> String { id.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"(?i)@(sd|hd|fhd|uhd|4k|1080p|720p)$"#, with: "", options: .regularExpression).lowercased() }
    static func normalized(_ name: String) -> String { name.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression).replacingOccurrences(of: #"(?i)\((\d+p|4k|hd|sd|fhd|uhd)\)"#, with: "", options: .regularExpression).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).filter { $0.isLetter || $0.isNumber } }
    static func stations(_ state: TVState) -> [Station] {
        let enabled = Set(state.sources.filter(\.enabled).map(\.id))
        let groups = Dictionary(grouping: state.streams.filter { enabled.contains($0.sourceID) }, by: \.stationKey)
        return groups.map { Station(id: $0.key, streams: $0.value) }.sorted {
            let a = state.numbers[$0.id] ?? $0.name, b = state.numbers[$1.id] ?? $1.name
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }
    static func matched(_ station: Station, channels: [GuideChannel], mappings: [String: String]) -> String? {
        GuideIndex(channels).match(station, override: mappings[station.id])
    }
}
struct GuideIndex {
    let ids: Set<String>
    let aliases: [String: [String]], names: [String: [String]]
    let markets: [String: [(String, String)]]
    private static let network = try! NSRegularExpression(pattern: #"^(?:us\s*-?\s*)?(abc|nbc|cbs|fox|cw|pbs|univision|telemundo|unimas)\b"#, options: .caseInsensitive)
    static func prefix(_ name: String) -> (String, String)? {
        let ns = name as NSString
        guard let m = network.firstMatch(in: name, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (ns.substring(with: m.range(at: 1)).lowercased(), TVLogic.normalized(ns.substring(from: m.range.location + m.range.length)))
    }
    init(_ channels: [GuideChannel]) {
        ids = Set(channels.map(\.id))
        aliases = Dictionary(grouping: channels, by: { TVLogic.canonical($0.id) }).mapValues { Array(Set($0.map(\.id))) }
        names = Dictionary(grouping: channels, by: { TVLogic.normalized($0.name) }).mapValues { Array(Set($0.map(\.id))) }
        var indexed: [String: [(String, String)]] = [:]
        for channel in channels { if let (network, market) = Self.prefix(channel.name), market.count >= 4 { indexed[network, default: []].append((market, channel.id)) } }
        markets = indexed
    }
    func match(_ station: Station, override: String?) -> String? {
        if let override { return ids.contains(override) ? override : nil }
        let wanted = station.streams.map(\.epgID).filter { !$0.isEmpty }
        let exact = Set(wanted.filter { ids.contains($0) }); if exact.count == 1 { return exact.first }
        let alias = Set(wanted.flatMap { aliases[TVLogic.canonical($0)] ?? [] }); if alias.count == 1 { return alias.first }
        let clean = TVLogic.normalized(station.name), named = names[clean] ?? []
        if !named.isEmpty { return named.count == 1 ? named[0] : nil }
        guard let (network, _) = Self.prefix(station.name) else { return nil }
        let local = Set((markets[network] ?? []).filter { clean.contains($0.0) }.map(\.1))
        return local.count == 1 ? local.first : nil
    }
}
enum M3U {
    static func attributes(_ line: String) -> [String: String] {
        let regex = try! NSRegularExpression(pattern: #"([\w-]+)\s*=\s*"([^"]*)""#)
        let ns = line as NSString
        return regex.matches(in: line, range: NSRange(location: 0, length: ns.length)).reduce(into: [:]) { $0[ns.substring(with: $1.range(at: 1)).lowercased()] = ns.substring(with: $1.range(at: 2)) }
    }
    static func parse(_ text: String, sourceID: String) throws -> (streams: [TVStream], guides: [String]) {
        guard text.utf8.count <= 15 * 1024 * 1024 else { throw AppError.message("Playlist exceeds 15 MB.") }
        var streams: [TVStream] = [], guides: [String] = [], info: [String: String] = [:], name = "", group = "", headers: [String: String] = [:]
        var seen = Set<String>()
        for raw in text.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")).components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXTM3U") {
                let attrs = attributes(line)
                for key in ["x-tvg-url", "url-tvg"] { guides += (attrs[key] ?? "").split(separator: ",").map(String.init).filter { Net.httpURL($0) != nil } }
            } else if line.hasPrefix("#EXTINF:") {
                info = attributes(line); name = title(line)
                group = info["group-title"] ?? ""; headers = [:]
            } else if line.hasPrefix("#EXTGRP:") { group = String(line.dropFirst(8)) }
            else if line.hasPrefix("#EXTVLCOPT:") {
                let pair = line.dropFirst(11).split(separator: "=", maxSplits: 1).map(String.init)
                if pair.count == 2, let key = ["http-user-agent": "User-Agent", "http-referrer": "Referer", "http-referer": "Referer", "http-origin": "Origin"][pair[0]] { headers[key] = pair[1] }
            } else if line.hasPrefix("#KODIPROP:") && (line.contains("stream_headers=") || line.contains("manifest_headers=")) {
                addHeaders(String(line.split(separator: "=", maxSplits: 1).last ?? ""), to: &headers)
            } else if !line.isEmpty && !line.hasPrefix("#") {
                let parts = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                let link = String(parts[0]); if parts.count > 1 { addHeaders(String(parts[1]), to: &headers) }
                if Net.httpURL(link) != nil && seen.insert(link).inserted {
                    streams.append(TVStream(sourceID: sourceID, epgID: info["tvg-id"] ?? "", name: name.isEmpty ? (info["tvg-name"] ?? URL(string: link)?.lastPathComponent ?? "Channel") : name, url: link, logo: info["tvg-logo"] ?? "", group: group, headers: headers.sorted { $0.key < $1.key }.map { [$0.key, $0.value] }))
                }
                info = [:]; name = ""; group = ""; headers = [:]
                guard streams.count <= 50000 else { throw AppError.message("Playlist exceeds 50,000 channels.") }
            }
        }
        guard !streams.isEmpty else { throw AppError.message("No HTTP video channels found in this playlist.") }
        return (streams, Array(Set(guides)))
    }
    private static func addHeaders(_ raw: String, to headers: inout [String: String]) {
        for part in raw.split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { headers[pair[0].removingPercentEncoding ?? pair[0]] = pair[1].replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? pair[1] }
        }
    }
    private static func title(_ line: String) -> String {
        var quoted = false
        for i in line.indices {
            if line[i] == "\"" { quoted.toggle() }
            if line[i] == "," && !quoted { return String(line[line.index(after: i)...]) }
        }
        return ""
    }
}
