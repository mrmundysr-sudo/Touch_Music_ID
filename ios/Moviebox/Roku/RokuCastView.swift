import SwiftUI

enum RokuSourcePolicy {
    static func address(_ value: String) -> Bool {
        let p = value.split(separator: ".", omittingEmptySubsequences: false)
        return p.count == 4 && p.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } && (Int($0).map { (0...255).contains($0) } ?? false) } && LocalNetwork.isPrivate(value)
    }
    static func headers(_ source: PlaybackSource) throws -> (String?, String?) {
        guard Net.httpURL(source.url) != nil else { throw AppError.message("Roku casting needs a direct HTTP video source.") }
        let values = source.headerMap.reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
        guard values.keys.allSatisfy({ ["referer", "user-agent", "origin"].contains($0) }), values.values.allSatisfy({ !$0.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) }) else { throw AppError.message("This source needs headers the Roku receiver cannot send. Choose another source or play it on the phone.") }
        if let origin = values["origin"] {
            guard let ref = values["referer"].flatMap(Net.httpURL), let host = ref.host else { throw AppError.message("This source needs a custom Origin header.") }
            let expected = "\(ref.scheme ?? "https")://\(host)" + (ref.port.map { ":\($0)" } ?? "")
            guard origin == expected else { throw AppError.message("This source needs a custom Origin header.") }
        }
        return (values["referer"], values["user-agent"])
    }
}
struct RokuCastView: View {
    let source: PlaybackSource; let title: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("roku.ip") private var ip = ""
    @State private var rooms: [Room] = []
    @State private var status = "Ready"
    @State private var busy = false
    @State private var target: String?
    @State private var work: Task<Void, Never>?
    private let ecp = ECPClient()
    var body: some View {
        NavigationStack {
            Form {
                Section { Text(title).font(.headline); Text("Keep your iPhone and Roku on the same Wi-Fi. The Roku needs the existing Couchcast Receiver installed. Allow local network access when iPhone asks.").font(.subheadline) }
                Section("Choose a Roku") {
                    TextField("Local IP, e.g. 192.168.1.50", text: $ip).keyboardType(.decimalPad)
                    Button("Find Rokus on Wi-Fi", systemImage: "wifi") { scan() }.disabled(busy)
                    ForEach(rooms) { room in Button { ip = room.ip } label: { HStack { VStack(alignment: .leading) { Text(room.name); Text(room.ip).font(.caption).foregroundStyle(.secondary) }; Spacer(); if ip == room.ip { Image(systemName: "checkmark.circle.fill") } } } }
                    Text("Discovery checks nearby addresses on your Wi-Fi network. If your Roku isn't found, use its IP from Settings → Network → About.").font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Button("Play on Roku", systemImage: "tv") { cast() }.disabled(busy || !RokuSourcePolicy.address(ip))
                    if busy { ProgressView() }
                    Text(status).font(.subheadline)
                }
                if let target {
                    Section("Roku controls") {
                        HStack { Button("Rewind") { key(target, "Rev") }; Spacer(); Button("Play / Pause") { key(target, "Play") }; Spacer(); Button("Forward") { key(target, "Fwd") } }
                        Button("Stop on Roku", role: .destructive) { key(target, "Back") }
                    }
                }
                Section { Text("Closing this screen leaves direct Roku playback running. Network control is under Roku Settings → System → Advanced system settings → Control by mobile apps.").font(.caption).foregroundStyle(.secondary) }
            }.navigationTitle("Cast to Roku").toolbar { Button("Done") { dismiss() } }
        }.onDisappear { work?.cancel() }
    }
    private func scan() {
        guard let local = LocalNetwork.wifiIPv4() else { status = "Connect to Wi-Fi or enter the Roku's local IP manually."; return }
        busy = true; status = "Looking for Rokus…"
        work = Task { defer { busy = false }; rooms = await RokuScanner().scan(localIP: local); if !Task.isCancelled { status = rooms.isEmpty ? "No Roku found. Check iPhone Settings → Privacy & Security → Local Network, or enter the Roku IP manually." : "Choose your Roku above." } }
    }
    private func cast() {
        busy = true
        work = Task {
            defer { busy = false }
            do {
                let (referer, userAgent) = try RokuSourcePolicy.headers(source)
                status = "Checking Roku and receiver…"
                guard let apps = await ecp.apps(ip) else { status = "Could not reach Roku. Check its IP, local network permission, and network control."; return }
                guard apps.contains(where: { $0.id == "dev" && $0.name.lowercased().contains("couchcast") }) else { status = "Couchcast Receiver is missing. Install it using Couchcast's setup, then try again."; return }
                try Task.checkCancellation(); target = ip; status = "Sending video; waiting for Roku playback…"
                let result = await ReceiverPlayer(ecp: ecp).play(ip: ip, url: source.url, format: ReceiverPlayer.formatFor(source.url) ?? "mp4", referer: referer, userAgent: userAgent)
                guard !Task.isCancelled else { return }
                switch result.result {
                case .playing: status = "Playing directly on Roku. You can close this screen."
                case .stoppedEarly: status = "Roku started but stopped. Try another release or codec."
                case .receiverOpenNotConfirmed: status = "Receiver opened, but playback was not confirmed. Check the TV or try another source."
                case .notStarted: status = "Roku did not start playback. Check the receiver or choose another source."
                case .sendFailed: status = "Roku did not accept the video. Check network control."
                }
            } catch is CancellationError {} catch { status = error.localizedDescription }
        }
    }
    private func key(_ ip: String, _ key: String) {
        Task { let ok = await ecp.key(ip, key); status = ok ? "Control sent to Roku." : "Could not reach Roku."; if ok && key == "Back" { target = nil } }
    }
}
