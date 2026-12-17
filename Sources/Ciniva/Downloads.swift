import CinivaKit
import Foundation
import Observation

/// A library file kept on this Mac for watching offline.
struct DownloadItem: Codable, Identifiable, Equatable {
    enum State: String, Codable {
        case queued, downloading, paused, done, failed
    }

    let fileId: Int
    var id: Int { fileId }
    let title: String
    let subtitle: String?
    let showId: Int?
    let imagePath: String?
    let ext: String
    var size: Int64
    var received: Int64
    var state: State
    var error: String?
    let added: Date

    var fraction: Double { size > 0 ? min(1, Double(received) / Double(size)) : 0 }

    var request: PlaybackRequest {
        PlaybackRequest(fileId: fileId, title: title, subtitle: subtitle, showId: showId)
    }
}

/// Downloads original files from the server and keeps them in Application Support. One file transfers at a time;
/// an interrupted one continues from where it stopped (HTTP Range), also after the app restarts.
@MainActor
@Observable
final class Downloads {
    static let shared = Downloads()

    private(set) var items: [DownloadItem] = []
    @ObservationIgnored var client: CinivaClient? {
        didSet { pump() }
    }
    @ObservationIgnored private var transfer: Transfer?
    @ObservationIgnored private var lastSave = Date.distantPast

    static let folder: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Ciniva/Downloads", directoryHint: .isDirectory)
    private static var index: URL { folder.appending(path: "index.json") }

    private init() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: Self.index), let saved = try? JSONDecoder().decode([DownloadItem].self, from: data) {
            // A transfer cut off by quitting continues when the app is next connected.
            items = saved.map { var i = $0; if i.state == .downloading { i.state = .queued }; return i }
        }
    }

    var hasPlayable: Bool { items.contains { $0.state == .done } }

    func item(_ fileId: Int) -> DownloadItem? { items.first { $0.fileId == fileId } }

    /// The downloaded file, once complete.
    func localURL(_ fileId: Int) -> URL? {
        guard let i = item(fileId), i.state == .done else { return nil }
        let url = dataURL(i)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The file's details as the server described them when it was downloaded.
    func storedFile(_ fileId: Int) -> MediaFile? {
        guard let data = try? Data(contentsOf: metaURL(fileId)) else { return nil }
        return try? CinivaClient.decodeFile(data)
    }

    func download(fileId: Int, title: String, subtitle: String?, showId: Int?, imagePath: String?) async throws {
        guard item(fileId) == nil, let client else { return }
        let data = try await client.send("GET", "/files/\(fileId)")
        let file = try CinivaClient.decodeFile(data)
        try data.write(to: metaURL(fileId))
        items.append(DownloadItem(
            fileId: fileId, title: title, subtitle: subtitle, showId: showId, imagePath: imagePath,
            ext: file.fileExtension.isEmpty ? "mkv" : file.fileExtension, size: file.size, received: 0,
            state: .queued, error: nil, added: Date()))
        save()
        pump()
    }

    func pause(_ fileId: Int) {
        if transfer?.fileId == fileId { transfer?.cancel(); transfer = nil }
        update(fileId) { if $0.state != .done { $0.state = .paused } }
        pump()
    }

    func resume(_ fileId: Int) {
        update(fileId) { if $0.state != .done { $0.state = .queued; $0.error = nil } }
        pump()
    }

    func remove(_ fileId: Int) {
        if transfer?.fileId == fileId { transfer?.cancel(); transfer = nil }
        guard let i = item(fileId) else { return }
        for url in [dataURL(i), partURL(i), metaURL(fileId)] { try? FileManager.default.removeItem(at: url) }
        items.removeAll { $0.fileId == fileId }
        save()
        pump()
    }

    // MARK: Transfers

    private func pump() {
        guard transfer == nil, let client, let next = items.first(where: { $0.state == .queued }) else { return }
        let part = partURL(next)
        if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
        let have = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? Int64) ?? 0
        update(next.fileId) { $0.state = .downloading; $0.received = have; $0.error = nil }
        let t = Transfer(fileId: next.fileId, url: client.streamURL(fileId: next.fileId), part: part, from: have)
        t.onProgress = { [weak self] received in self?.progressed(next.fileId, received) }
        t.onFinish = { [weak self] error in self?.finished(next.fileId, error) }
        transfer = t
        t.start()
    }

    private func progressed(_ fileId: Int, _ received: Int64) {
        update(fileId) { $0.received = received }
        if Date().timeIntervalSince(lastSave) > 5 { save() }
    }

    private func finished(_ fileId: Int, _ error: String?) {
        guard transfer?.fileId == fileId else { return }
        transfer = nil
        guard let i = item(fileId) else { pump(); return }
        if let error {
            update(fileId) { $0.state = .failed; $0.error = error }
        } else if i.received >= i.size {
            try? FileManager.default.removeItem(at: dataURL(i))
            do {
                try FileManager.default.moveItem(at: partURL(i), to: dataURL(i))
                update(fileId) { $0.state = .done }
            } catch {
                update(fileId) { $0.state = .failed; $0.error = error.localizedDescription }
            }
        } else {
            update(fileId) { $0.state = .failed; $0.error = "The download stopped early." }
        }
        save()
        pump()
    }

    private func update(_ fileId: Int, _ change: (inout DownloadItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.fileId == fileId }) else { return }
        change(&items[i])
    }

    private func save() {
        lastSave = Date()
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: Self.index, options: .atomic) }
    }

    private func dataURL(_ i: DownloadItem) -> URL { Self.folder.appending(path: "\(i.fileId).\(i.ext)") }
    private func partURL(_ i: DownloadItem) -> URL { Self.folder.appending(path: "\(i.fileId).\(i.ext).part") }
    private func metaURL(_ fileId: Int) -> URL { Self.folder.appending(path: "\(fileId).json") }
}

/// One file's transfer: appends what arrives to the part file, starting at `from`.
private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let fileId: Int
    private let url: URL
    private let part: URL
    private var received: Int64
    private var handle: FileHandle?
    private var session: URLSession?
    private var lastReport = Date.distantPast
    private var failure: String?
    @MainActor var onProgress: ((Int64) -> Void)?
    @MainActor var onFinish: ((String?) -> Void)?

    init(fileId: Int, url: URL, part: URL, from: Int64) {
        self.fileId = fileId
        self.url = url
        self.part = part
        received = from
    }

    func start() {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 300
        config.httpAdditionalHeaders = ["User-Agent": CinivaClient.userAgent]
        let s = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        session = s
        var req = URLRequest(url: url)
        if received > 0 { req.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
        s.dataTask(with: req).resume()
    }

    func cancel() {
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse else { return .cancel }
        switch http.statusCode {
        case 206:
            break
        case 200:
            received = 0
            try? FileManager.default.removeItem(at: part)
            FileManager.default.createFile(atPath: part.path, contents: nil)
        default:
            failure = "The server answered HTTP \(http.statusCode)."
            return .cancel
        }
        do {
            let h = try FileHandle(forWritingTo: part)
            try h.seek(toOffset: UInt64(received))
            try h.truncate(atOffset: UInt64(received))
            handle = h
            return .allow
        } catch {
            failure = error.localizedDescription
            return .cancel
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            try handle?.write(contentsOf: data)
        } catch {
            failure = error.localizedDescription
            dataTask.cancel()
            return
        }
        received += Int64(data.count)
        guard Date().timeIntervalSince(lastReport) > 0.5 else { return }
        lastReport = Date()
        let r = received
        Task { @MainActor in self.onProgress?(r) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil
        session.finishTasksAndInvalidate()
        let r = received
        let cancelled = (error as? URLError)?.code == .cancelled && failure == nil
        let message = failure ?? error.map(\.localizedDescription)
        Task { @MainActor in
            self.onProgress?(r)
            if !cancelled { self.onFinish?(message) }
        }
    }
}

/// Progress saved while the server could not be reached, sent once it can.
enum PendingProgress {
    private static let key = "pendingProgress"

    static func store(fileId: Int, positionMs: Int, durationMs: Int) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [Int]] ?? [:]
        all[String(fileId)] = [positionMs, durationMs]
        UserDefaults.standard.set(all, forKey: key)
    }

    static func flush(_ client: CinivaClient) async {
        let all = UserDefaults.standard.dictionary(forKey: key) as? [String: [Int]] ?? [:]
        for (id, v) in all {
            guard let fileId = Int(id), v.count == 2 else { continue }
            if (try? await client.saveProgress(fileId: fileId, positionMs: v[0], durationMs: v[1])) != nil {
                var left = UserDefaults.standard.dictionary(forKey: key) as? [String: [Int]] ?? [:]
                left[id] = nil
                UserDefaults.standard.set(left, forKey: key)
            }
        }
    }
}
