import Foundation
import SwiftUI

struct DownloadRecord: Codable, Identifiable {
    var id: String; var title: String; var filename: String; var taskID: Int
    var received: Int64 = 0; var expected: Int64 = 0; var state = "Downloading"; var error: String?
    var file: URL { Storage.directory.appendingPathComponent("Downloads", isDirectory: true).appendingPathComponent(filename) }
    var complete: Bool { state == "Ready" }
}
final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = DownloadManager()
    @Published var records: [DownloadRecord] = []
    @Published var error: String?
    static var backgroundCompletion: (() -> Void)?
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: "com.mundymorning.moviebox.downloads")
        c.sessionSendsLaunchEvents = true; c.isDiscretionary = false; c.timeoutIntervalForResource = 24 * 3600
        return URLSession(configuration: c, delegate: self, delegateQueue: nil)
    }()
    override init() {
        super.init()
        records = Storage.read("downloads.json", as: [DownloadRecord].self) ?? []
        try? FileManager.default.createDirectory(at: Storage.directory.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        session.getAllTasks { tasks in
            DispatchQueue.main.async {
                let ids = Set(tasks.map(\.taskIdentifier))
                for i in self.records.indices where !self.records[i].complete && !ids.contains(self.records[i].taskID) && self.records[i].state == "Downloading" { self.records[i].state = "Interrupted"; self.records[i].error = "Choose the release again to retry." }
                self.save()
            }
        }
    }
    func activate() { _ = session }
    private func save() { do { try Storage.save(records, name: "downloads.json") } catch { self.error = "Could not save download records." } }
    func add(source: PlaybackSource, title: String) throws {
        guard let url = Net.httpURL(source.url) else { throw AppError.message("This source cannot be downloaded.") }
        guard !source.live && !["m3u8", "mpd"].contains(url.pathExtension.lowercased()) else { throw AppError.message("Live and adaptive streams cannot be saved as a single video file. Choose a direct-file release.") }
        var request = URLRequest(url: url)
        for (key, value) in source.headerMap {
            guard !key.contains("\r") && !key.contains("\n") && !value.contains("\r") && !value.contains("\n") else { throw AppError.message("This source has invalid playback headers.") }
            request.setValue(value, forHTTPHeaderField: key)
        }
        let id = UUID().uuidString
        let ext = ["mp4", "m4v", "mkv", "mov", "avi", "webm", "ts"].contains(url.pathExtension.lowercased()) ? url.pathExtension.lowercased() : "mp4"
        let task = session.downloadTask(with: request); task.taskDescription = id
        records.insert(DownloadRecord(id: id, title: title, filename: "\(id).\(ext)", taskID: task.taskIdentifier), at: 0); save(); task.resume()
    }
    func cancel(_ record: DownloadRecord) { session.getAllTasks { $0.filter { $0.taskIdentifier == record.taskID }.forEach { $0.cancel() } } }
    func remove(_ record: DownloadRecord) {
        cancel(record); try? FileManager.default.removeItem(at: record.file); records.removeAll { $0.id == record.id }; save()
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskDescription
        DispatchQueue.main.async { if let i = self.records.firstIndex(where: { $0.id == id }) { self.records[i].received = totalBytesWritten; self.records[i].expected = totalBytesExpectedToWrite } }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        let response = downloadTask.response as? HTTPURLResponse
        let mime = response?.mimeType?.lowercased() ?? ""
        guard let response, (200..<300).contains(response.statusCode), !mime.contains("html"), !mime.contains("mpegurl"), !mime.contains("dash+xml") else {
            DispatchQueue.main.async { if let i = self.records.firstIndex(where: { $0.id == id }) { self.records[i].state = "Failed"; self.records[i].error = "The server returned an error or adaptive playlist instead of a video."; self.save() } }; return
        }
        // Copy the temporary file before returning from the delegate callback.
        let staged = Storage.directory.appendingPathComponent("download-stage-\(id)")
        do {
            try FileManager.default.moveItem(at: location, to: staged)
            DispatchQueue.main.async {
                guard let i = self.records.firstIndex(where: { $0.id == id }) else { try? FileManager.default.removeItem(at: staged); return }
                do { try FileManager.default.moveItem(at: staged, to: self.records[i].file); self.records[i].state = "Ready"; self.records[i].error = nil; self.save() }
                catch { self.records[i].state = "Failed"; self.records[i].error = "Could not save the video. Check available storage."; self.save() }
            }
        } catch { DispatchQueue.main.async { self.error = "Could not save downloaded video." } }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }; let id = task.taskDescription
        DispatchQueue.main.async { if let i = self.records.firstIndex(where: { $0.id == id }), !self.records[i].complete { self.records[i].state = (error as NSError).code == NSURLErrorCancelled ? "Cancelled" : "Failed"; self.records[i].error = "Download did not finish. Choose the release again to retry."; self.save() } }
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) { DispatchQueue.main.async { Self.backgroundCompletion?(); Self.backgroundCompletion = nil } }
}

struct DownloadsView: View {
    @ObservedObject var manager = DownloadManager.shared
    @State private var playing: PlayRequest?
    var body: some View {
        List {
            if manager.records.isEmpty { ContentUnavailableView("Your offline library", systemImage: "arrow.down.circle", description: Text("Choose Download for offline from a movie or episode release.")) }
            ForEach(manager.records) { record in
                VStack(alignment: .leading, spacing: 8) {
                    Text(record.title).font(.headline)
                    Text(record.error ?? record.state).font(.caption).foregroundStyle(.secondary)
                    if record.state == "Downloading" { ProgressView(value: record.expected > 0 ? Double(record.received) / Double(record.expected) : nil); Text(ByteCountFormatter.string(fromByteCount: record.received, countStyle: .file)).font(.caption) }
                    HStack {
                        if record.complete {
                            Button("Play", systemImage: "play.fill") { playing = PlayRequest(source: PlaybackSource(url: record.file.absoluteString), title: record.title, key: "download:\(record.id)") }
                            ShareLink(item: record.file) { Label("Share", systemImage: "square.and.arrow.up") }
                        } else if record.state == "Downloading" { Button("Cancel") { manager.cancel(record) } }
                    }.buttonStyle(.bordered)
                }.swipeActions { Button("Delete", role: .destructive) { manager.remove(record) } }
            }
        }.navigationTitle("Downloads").fullScreenCover(item: $playing) { PlayerScreen(request: $0) }
    }
}
