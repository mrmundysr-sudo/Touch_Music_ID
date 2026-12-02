import Foundation

enum XMLTV {
    static func date(_ text: String) -> Date? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = cleaned.count > 14 ? "yyyyMMddHHmmss Z" : "yyyyMMddHHmmss"
        return formatter.date(from: cleaned)
    }
    static func decode(file: URL, stations: [Station], mappings: [String: String], now: Date = Date()) throws -> GuideFeed {
        let channelsPass = Reader(channelsOnly: true, wanted: [], now: now)
        try channelsPass.read(file)
        guard !channelsPass.channels.isEmpty else { throw AppError.message("No XMLTV channels found.") }
        let index = GuideIndex(channelsPass.channels)
        let wanted = Set(stations.compactMap { index.match($0, override: mappings[$0.id]) })
        let programPass = Reader(channelsOnly: false, wanted: wanted, now: now)
        try programPass.read(file)
        return GuideFeed(channels: channelsPass.channels, programs: programPass.programs)
    }
    private final class Reader: NSObject, XMLParserDelegate {
        let channelsOnly: Bool; let wanted: Set<String>; let now: Date
        var channels: [GuideChannel] = [], programs: [Program] = []
        var channel: GuideChannel?, program: Program?, element = "", text = "", counts: [String: Int] = [:]
        var started = Date(), failed = false
        init(channelsOnly: Bool, wanted: Set<String>, now: Date) { self.channelsOnly = channelsOnly; self.wanted = wanted; self.now = now }
        func read(_ file: URL) throws {
            guard let stream = InputStream(url: file) else { throw AppError.message("Could not open guide.") }
            let parser = XMLParser(stream: stream); parser.delegate = self; parser.shouldResolveExternalEntities = false
            guard parser.parse(), !failed else { throw AppError.message("The guide is invalid, cancelled, or exceeded its two-minute limit.") }
        }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes attrs: [String: String]) {
            if Date().timeIntervalSince(started) > 120 || Thread.current.isCancelled { failed = true; parser.abortParsing(); return }
            element = name; text = ""
            if name == "channel" && channelsOnly, let id = attrs["id"] { channel = GuideChannel(id: id, name: id) }
            if name == "icon", channel != nil { channel?.logo = attrs["src"] ?? "" }
            if name == "programme" && !channelsOnly, let id = attrs["channel"], wanted.contains(id),
               let start = attrs["start"].flatMap(XMLTV.date), let stop = attrs["stop"].flatMap(XMLTV.date),
               stop > now.addingTimeInterval(-10800), start < now.addingTimeInterval(172800), stop > start,
               programs.count < 300000, counts[id, default: 0] < 512 {
                program = Program(channel: id, title: "", description: "", start: start, stop: stop)
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if text.count < 1024 { text += String(string.prefix(1024 - text.count)) } }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
            if name == "display-name", channel != nil, channel?.name == channel?.id { channel?.name = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            if name == "channel", let item = channel { if channels.count < 50000 { channels.append(item) }; channel = nil }
            if name == "title", program?.title.isEmpty == true { program?.title = String(text.prefix(512)) }
            if name == "desc", program != nil { program?.description = String(text.prefix(240)) }
            if name == "programme", let item = program { programs.append(item); counts[item.channel, default: 0] += 1; program = nil }
            text = ""
        }
    }
}

enum Gzip {
    static func expand(_ input: URL, to output: URL) throws {
        guard let file = gzopen(input.path, "rb") else { throw AppError.message("Could not open compressed guide.") }
        defer { gzclose(file) }
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let out = try FileHandle(forWritingTo: output); defer { try? out.close() }
        var buffer = [UInt8](repeating: 0, count: 65536), total = 0
        while true {
            let count = buffer.withUnsafeMutableBytes { gzread(file, $0.baseAddress, UInt32($0.count)) }
            if count == 0 { break }
            guard count > 0 else { throw AppError.message("This gzip guide is damaged.") }
            total += Int(count); guard total <= 256 * 1024 * 1024 else { throw AppError.message("Expanded guide exceeds 256 MB.") }
            try out.write(contentsOf: Data(buffer.prefix(Int(count))))
        }
    }
}
