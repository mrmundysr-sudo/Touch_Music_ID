import SwiftUI
import AVFoundation
import MediaPlayer
import VLCKit

@MainActor final class PlayerModel: ObservableObject {
    let player = VLCMediaPlayer()
    @Published var playing = false
    @Published var progress: Double = 0
    @Published var elapsed = "0:00"
    @Published var duration = "0:00"
    @Published var error: String?
    @Published var audio: [VLCMediaPlayer.Track] = []
    @Published var captions: [VLCMediaPlayer.Track] = []
    @Published var captionEnabled = UserDefaults.standard.bool(forKey: "captions.enabled")
    private var timer: Timer?
    private var request: PlayRequest?
    private var restored = false
    private var proxy: HeaderProxy?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    func open(_ request: PlayRequest) async {
        self.request = request; error = nil; restored = false
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
            guard let original = URL(string: request.source.url), original.isFileURL || Net.httpURL(request.source.url) != nil else { throw AppError.message("This video address is invalid.") }
            var url = original
            if !request.source.headers.isEmpty && !original.isFileURL {
                let service = HeaderProxy()
                proxy = service
                url = try await service.start(source: request.source)
            }
            try Task.checkCancellation()
            guard let media = VLCMedia(url: url) else { throw AppError.message("The playback library could not open this video address.") }
            media.addOption(":network-caching=1500")
            player.media = media; player.play()
            if let subtitle = request.source.subtitle, let url = Net.httpURL(subtitle) { _ = player.addPlaybackSlave(url, type: .subtitle, enforce: captionEnabled) }
            UIApplication.shared.isIdleTimerDisabled = true
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
            let commands = MPRemoteCommandCenter.shared()
            remoteTargets = [
                (commands.playCommand, commands.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.player.play() }; return .success }),
                (commands.pauseCommand, commands.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.player.pause() }; return .success })
            ]
        } catch is CancellationError { proxy?.stop(); proxy = nil }
        catch { self.error = error.localizedDescription }
    }
    private func tick() {
        playing = player.isPlaying; progress = player.position
        elapsed = player.time.stringValue; duration = player.media?.length.stringValue ?? "—"
        audio = player.audioTracks; captions = player.textTracks
        if !restored && player.isSeekable, let request, !request.source.live {
            restored = true
            let seconds = UserDefaults.standard.double(forKey: "position:" + request.key)
            if seconds > 0 { player.time = VLCTime(int: Int32(min(seconds * 1000, Double(Int32.max)))) }
        }
        if !captionEnabled { player.deselectAllTextTracks() }
        else if !captions.isEmpty && !captions.contains(where: \.isSelected) {
            let preferred = UserDefaults.standard.string(forKey: "captions.track")
            (captions.first { $0.trackName == preferred } ?? captions.first)?.isSelectedExclusively = true
        }
        if player.state == .error { error = "This stream could not play. Try another release, refresh the playlist, or cast it to Roku." }
        savePosition()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [MPMediaItemPropertyTitle: request?.title ?? "Touch Moviebox", MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(player.time.intValue) / 1000, MPNowPlayingInfoPropertyPlaybackRate: playing ? 1 : 0]
    }
    func savePosition() {
        if let request, !request.source.live, restored, player.time.intValue > 0 {
            let length = player.media?.length.intValue ?? 0
            if length > 0 && player.time.intValue >= length - 2000 { UserDefaults.standard.removeObject(forKey: "position:" + request.key) }
            else { UserDefaults.standard.set(Double(player.time.intValue) / 1000, forKey: "position:" + request.key) }
        }
    }
    func caption(_ enabled: Bool) { captionEnabled = enabled; UserDefaults.standard.set(enabled, forKey: "captions.enabled"); if !enabled { player.deselectAllTextTracks() } }
    func selectCaption(_ track: VLCMediaPlayer.Track) { caption(true); UserDefaults.standard.set(track.trackName, forKey: "captions.track"); track.isSelectedExclusively = true }
    func toggle() { if player.isPlaying { player.pause() } else { player.play() } }
    func skip(_ seconds: Int) { guard player.isSeekable else { return }; player.time = VLCTime(int: max(0, player.time.intValue + Int32(seconds * 1000))) }
    func stop() {
        savePosition(); timer?.invalidate(); timer = nil; player.stop(); player.drawable = nil; proxy?.stop(); proxy = nil
        remoteTargets.forEach { $0.0.removeTarget($0.1) }; remoteTargets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }
}
struct VLCView: UIViewRepresentable {
    let model: PlayerModel
    func makeUIView(context: Context) -> UIView { let view = UIView(); view.backgroundColor = .black; model.player.drawable = view; return view }
    func updateUIView(_ view: UIView, context: Context) { model.player.drawable = view }
}
struct PlayerScreen: View {
    let request: PlayRequest
    @StateObject private var model = PlayerModel()
    @Environment(\.dismiss) private var dismiss
    @State private var controls = true
    @State private var casting = false
    @State private var external = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VLCView(model: model).ignoresSafeArea().onTapGesture { withAnimation { controls.toggle() } }
            if controls {
                VStack {
                    HStack {
                        Button { dismiss() } label: { Label("Back", systemImage: "chevron.left") }
                        Text(request.title).font(.headline).lineLimit(1)
                        Spacer()
                        Menu {
                            Button("Cast to Roku", systemImage: "tv") { model.player.pause(); casting = true }
                            Menu("Audio") { ForEach(Array(model.audio.enumerated()), id: \.offset) { _, track in Button(track.trackName) { track.isSelectedExclusively = true } } }
                            Menu("Captions") {
                                Toggle("Captions on", isOn: Binding(get: { model.captionEnabled }, set: { model.caption($0) }))
                                ForEach(Array(model.captions.enumerated()), id: \.offset) { _, track in Button(track.trackName) { model.selectCaption(track) } }
                            }
                            if !request.source.url.hasPrefix("file:") { Button("Open in VLC app") { openExternal() } }
                        } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                    }.padding().background(.black.opacity(0.65))
                    Spacer()
                    HStack(spacing: 42) {
                        Button { model.skip(-10) } label: { Image(systemName: "gobackward.10") }
                        Button { model.toggle() } label: { Image(systemName: model.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 64)) }
                        Button { model.skip(10) } label: { Image(systemName: "goforward.10") }
                    }.font(.largeTitle).shadow(radius: 4)
                    Spacer()
                    if let error = model.error { Text(error).padding().background(.black.opacity(0.8)); Button("Retry") { Task { model.stop(); await model.open(request) } }.buttonStyle(.borderedProminent) }
                    if !request.source.live {
                        VStack { Slider(value: Binding(get: { model.progress }, set: { model.player.position = $0 }), in: 0...1); HStack { Text(model.elapsed); Spacer(); Text(model.duration) }.font(.caption.monospacedDigit()) }.padding().background(.black.opacity(0.65))
                    } else { Text("LIVE").font(.caption.bold()).padding().background(.black.opacity(0.65)) }
                }
            }
        }.foregroundStyle(.white).statusBarHidden(!controls)
        .task { await model.open(request) }.onDisappear { model.stop() }
        .sheet(isPresented: $casting) { RokuCastView(source: request.source, title: request.title) }
        .alert("VLC app unavailable", isPresented: $external) { Button("OK", role: .cancel) {} } message: { Text("Install VLC for iOS to open this stream externally. Custom playback headers may require the built-in player.") }
    }
    private func openExternal() {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+#"))
        guard let encoded = request.source.url.addingPercentEncoding(withAllowedCharacters: allowed), let url = URL(string: "vlc-x-callback://x-callback-url/stream?url=" + encoded) else { return }
        model.player.pause(); UIApplication.shared.open(url, options: [:]) { if !$0 { external = true } }
    }
}
