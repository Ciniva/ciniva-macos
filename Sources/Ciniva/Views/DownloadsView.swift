import CinivaKit
import SwiftUI

/// Files kept on this Mac for watching offline.
struct DownloadsView: View {
    @Environment(AppModel.self) private var model
    private let downloads = Downloads.shared

    var body: some View {
        Group {
            if downloads.items.isEmpty {
                ContentUnavailableView(
                    "No downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Download a movie or episode from its page to watch it without a connection to the server.")
                )
            } else {
                List {
                    ForEach(downloads.items.sorted { $0.added > $1.added }) { row($0) }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Downloads")
    }

    private func row(_ i: DownloadItem) -> some View {
        HStack(spacing: 14) {
            RemoteImage(url: model.client?.imageURL(i.imagePath, size: "w300"))
                .frame(width: 120, height: 68)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(i.title).font(.headline).lineLimit(1)
                if let s = i.subtitle { Text(s).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                switch i.state {
                case .done:
                    Text(ByteCountFormatter.string(fromByteCount: i.size, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                case .failed:
                    Text(i.error ?? "Failed").font(.caption).foregroundStyle(.red).lineLimit(2)
                default:
                    ProgressView(value: i.fraction).tint(accent).frame(maxWidth: 320)
                    Text(statusText(i)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            switch i.state {
            case .done:
                Button { model.play(i.request) } label: { Label("Play", systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent).tint(accent)
            case .downloading, .queued:
                Button("Pause") { downloads.pause(i.fileId) }
            case .paused, .failed:
                Button(i.state == .failed ? "Retry" : "Resume") { downloads.resume(i.fileId) }
                    .disabled(model.phase != .ready)
            }
            Button(role: .destructive) { downloads.remove(i.fileId) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help(i.state == .done ? "Delete the downloaded file" : "Cancel and delete")
        }
        .padding(.vertical, 4)
    }

    private func statusText(_ i: DownloadItem) -> String {
        let got = ByteCountFormatter.string(fromByteCount: i.received, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: i.size, countStyle: .file)
        let what = i.state == .queued ? "Waiting" : i.state == .paused ? "Paused" : "Downloading"
        return "\(what) · \(got) of \(total) · \(Int(i.fraction * 100))%"
    }
}

/// Shown when the server can't be reached but some files are downloaded.
struct OfflineView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            DownloadsView()
                .safeAreaInset(edge: .top) {
                    HStack {
                        Image(systemName: "wifi.slash")
                        Text(model.errorMessage ?? "The server can't be reached.").lineLimit(2)
                        Spacer()
                        Button("Try Again") { Task { await model.bootstrap() } }
                    }
                    .font(.callout)
                    .padding(10)
                    .background(.orange.opacity(0.2))
                }
        }
    }
}

/// Download, or show the progress of, one library file.
struct DownloadButton: View {
    @Environment(AppModel.self) private var model
    let fileId: Int
    let title: String
    let subtitle: String?
    var showId: Int?
    var imagePath: String?
    var compact = false
    @State private var starting = false

    var body: some View {
        let item = Downloads.shared.item(fileId)
        Group {
            switch item?.state {
            case nil:
                button("Download", "arrow.down.circle") { start() }.disabled(starting)
            case .done:
                Menu {
                    Button("Delete Download", role: .destructive) { Downloads.shared.remove(fileId) }
                } label: {
                    label("Downloaded", "checkmark.circle.fill")
                }
                .menuIndicator(compact ? .hidden : .visible)
                .fixedSize()
            case .failed:
                button("Retry Download", "exclamationmark.arrow.circlepath") { Downloads.shared.resume(fileId) }
            default:
                Menu {
                    if item?.state == .paused {
                        Button("Resume") { Downloads.shared.resume(fileId) }
                    } else {
                        Button("Pause") { Downloads.shared.pause(fileId) }
                    }
                    Button("Cancel Download", role: .destructive) { Downloads.shared.remove(fileId) }
                } label: {
                    if compact {
                        Image(systemName: "arrow.down.circle.dotted")
                    } else {
                        Text("Downloading \(Int((item?.fraction ?? 0) * 100))%").monospacedDigit()
                    }
                }
                .menuIndicator(compact ? .hidden : .visible)
                .fixedSize()
            }
        }
        .help(helpText(item))
    }

    private func helpText(_ item: DownloadItem?) -> String {
        switch item?.state {
        case nil: return "Download to watch offline"
        case .done: return "Downloaded for offline viewing"
        default: return "Downloading \(Int((item?.fraction ?? 0) * 100))%"
        }
    }

    @ViewBuilder private func button(_ text: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        if compact {
            Button(action: action) { Image(systemName: symbol).font(.title2).foregroundStyle(.secondary) }.buttonStyle(.plain)
        } else {
            Button(action: action) { Label(text, systemImage: symbol) }
        }
    }

    @ViewBuilder private func label(_ text: String, _ symbol: String) -> some View {
        if compact {
            Image(systemName: symbol).foregroundStyle(accent)
        } else {
            Label(text, systemImage: symbol)
        }
    }

    private func start() {
        starting = true
        Task {
            defer { starting = false }
            do {
                try await Downloads.shared.download(fileId: fileId, title: title, subtitle: subtitle, showId: showId, imagePath: imagePath)
            } catch {
                model.toast("Could not start the download: \(error.localizedDescription)", .error)
            }
        }
    }
}
