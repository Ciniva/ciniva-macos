import CinivaKit
import SwiftUI

/// Every file on disk and what it is matched to; unmatched or wrongly matched files are fixed from here.
struct FilesView: View {
    @Environment(AppModel.self) private var model
    @State private var files: [LibraryFile] = []
    @State private var loading = true
    @State private var error: String?
    @State private var tab = Tab.needsMatch
    @State private var filter = ""
    @State private var selection = Set<Int>()
    @State private var matching: [LibraryFile]?

    private enum Tab: Hashable { case needsMatch, all }

    private var shown: [LibraryFile] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return files.filter { f in
            (tab == .all || f.needsMatch)
                && (q.isEmpty || f.path.lowercased().contains(q) || (f.matchLabel ?? "").lowercased().contains(q))
        }
    }

    private var folders: [(String, [LibraryFile])] {
        var order: [String] = []
        var groups: [String: [LibraryFile]] = [:]
        for f in shown {
            if groups[f.folder] == nil { order.append(f.folder) }
            groups[f.folder, default: []].append(f)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Show", selection: $tab) {
                    Text("Needs a match (\(files.filter(\.needsMatch).count))").tag(Tab.needsMatch)
                    Text("All files (\(files.count))").tag(Tab.all)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                TextField("Filter by file, title or show", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                Spacer()
                Button("Match \(selection.isEmpty ? "Selected" : "\(selection.count) Selected")") {
                    matching = files.filter { selection.contains($0.id) }
                }
                .disabled(selection.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Text(tab == .needsMatch
                 ? "These files couldn't be matched to TMDB automatically. Select files from the same movie or show and match them together; your choice is remembered across rescans."
                 : "Every file on disk and what it is matched to. Fix a wrong match for one file, a selection or a whole folder; your choice is remembered across rescans.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            Divider()
            content
        }
        .navigationTitle("Files")
        .task { await load() }
        .onChange(of: tab) { selection = [] }
        .sheet(item: Binding(get: { matching.map(MatchBatch.init) }, set: { matching = $0?.files })) { batch in
            MatchSheet(files: batch.files) { changed in
                matching = nil
                if changed { Task { await load() } }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if loading && files.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error {
            Text(error).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if shown.isEmpty {
            ContentUnavailableView(
                tab == .needsMatch && filter.isEmpty ? "Everything is matched" : "No files",
                systemImage: tab == .needsMatch && filter.isEmpty ? "checkmark.circle" : "magnifyingglass",
                description: Text(tab == .needsMatch && filter.isEmpty ? "Files the scanner can't identify show up here." : "No files match that filter.")
            )
        } else {
            List(selection: $selection) {
                ForEach(folders, id: \.0) { folder, list in
                    Section {
                        ForEach(list) { f in row(f).tag(f.id) }
                    } header: {
                        HStack {
                            Text(folder.replacingOccurrences(of: "/media/", with: "")).lineLimit(1).truncationMode(.middle)
                            Text("\(list.count)").foregroundStyle(.secondary)
                            Spacer()
                            Button("Match Folder") { matching = list }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func row(_ f: LibraryFile) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(f.fileName).lineLimit(1).truncationMode(.middle).help(f.path)
                HStack(spacing: 6) {
                    if f.kind == "extra" {
                        Text("Extra (not shown in the library)").foregroundStyle(.secondary)
                    } else if let m = f.matchLabel {
                        Text(m)
                    } else {
                        Text(f.guessLabel).foregroundStyle(.secondary)
                    }
                    if f.manual {
                        Text("MANUAL")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                .font(.callout)
                .lineLimit(1)
                let note = [f.matchNote, f.duration.map(Fmt.clock), ByteCountFormatter.string(fromByteCount: f.size, countStyle: .file)]
                    .compactMap { $0 }.joined(separator: " · ")
                Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button(f.matchLabel == nil ? "Match" : "Fix Match") { matching = [f] }
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            files = try await model.call { try await $0.libraryFiles() }
            error = nil
            selection = selection.filter { id in files.contains { $0.id == id } }
        } catch {
            self.error = "Could not load files: \(error.localizedDescription)"
        }
    }
}

private struct MatchBatch: Identifiable {
    let files: [LibraryFile]
    var id: [Int] { files.map(\.id) }
}

/// Search TMDB and match one or more files to a movie, or to episodes of a show.
struct MatchSheet: View {
    @Environment(AppModel.self) private var model
    let onDone: (Bool) -> Void

    @State private var files: [LibraryFile]
    @State private var kind: MatchKind
    @State private var query: String
    @State private var year: String
    @State private var hits: [TmdbHit] = []
    @State private var chosen: TmdbHit?
    @State private var searching = false
    @State private var searchError: String?
    @State private var numbers: [Int: (season: Int, episode: Int)]
    @State private var startSeason = 1
    @State private var startEpisode = 1
    @State private var working = false
    @State private var status: String?
    @State private var failures: [String] = []
    @State private var changed = false

    init(files: [LibraryFile], onDone: @escaping (Bool) -> Void) {
        let sorted = files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        self.onDone = onDone
        _files = State(initialValue: sorted)
        let first = sorted.first
        let isMovie = first?.movie != nil || (first?.episodes.isEmpty != false && first?.guess?.kind == "movie")
        _kind = State(initialValue: isMovie ? .movie : .tv)
        let title = first?.movie?.title ?? first?.episodes.first?.show ?? first?.guess?.title ?? first?.guess?.show ?? ""
        _query = State(initialValue: title)
        let y = first?.movie?.year ?? first?.episodes.first?.year ?? first?.guess?.year
        _year = State(initialValue: y.map(String.init) ?? "")
        var n: [Int: (Int, Int)] = [:]
        for (i, f) in sorted.enumerated() {
            if let e = f.episodes.first {
                n[f.id] = (e.season, e.episode)
            } else {
                n[f.id] = (f.guess?.season ?? 1, f.guess?.episodes?.first ?? i + 1)
            }
        }
        _numbers = State(initialValue: n)
        _startSeason = State(initialValue: n[sorted.first?.id ?? -1]?.0 ?? 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(files.count == 1 ? "Match File" : "Match \(files.count) Files").font(.title2.bold())
            Text(files.count == 1 ? files[0].path : files[0].folder)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Picker("Kind", selection: $kind) {
                Text("Movie").tag(MatchKind.movie)
                Text("Show").tag(MatchKind.tv)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            HStack {
                TextField("Title", text: $query).onSubmit(search)
                TextField("Year", text: $year).frame(width: 70).onSubmit(search)
                Button("Search", action: search).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .textFieldStyle(.roundedBorder)
            results
            if kind == .tv { numbering }
            else if files.count > 1 { Text("All \(files.count) files become versions of the same movie.").font(.callout).foregroundStyle(.secondary) }
            if let status { Text(status).font(.callout) }
            if !failures.isEmpty {
                ScrollView { Text(failures.joined(separator: "\n")).font(.caption).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 80)
            }
            HStack {
                Spacer()
                Button("Cancel") { onDone(changed) }.keyboardShortcut(.cancelAction)
                Button(chosen.map { "Match to \($0.title)" } ?? "Pick a Result", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(chosen == nil || working)
            }
        }
        .padding(20)
        .frame(width: 640, height: kind == .tv ? 680 : 560)
        .task { search() }
        .onChange(of: kind) { chosen = nil; search() }
    }

    private var results: some View {
        Group {
            if searching {
                ProgressView().frame(maxWidth: .infinity, minHeight: 160)
            } else if let searchError {
                Text(searchError).foregroundStyle(.red).frame(maxWidth: .infinity, minHeight: 160)
            } else if hits.isEmpty {
                Text("No results. Try another title or remove the year.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 160)
            } else {
                List(hits, selection: Binding(get: { chosen?.id }, set: { id in chosen = hits.first { $0.id == id } })) { hit in
                    HStack(alignment: .top, spacing: 10) {
                        RemoteImage(url: model.client?.imageURL(hit.posterPath, size: "w92"))
                            .frame(width: 40, height: 60)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hit.title).font(.headline) + Text(hit.year.map { " (\($0))" } ?? "").foregroundStyle(.secondary)
                            if let o = hit.originalTitle, o != hit.title { Text(o).font(.caption).foregroundStyle(.secondary) }
                            if let o = hit.overview, !o.isEmpty { Text(o).font(.caption).lineLimit(2).foregroundStyle(.secondary) }
                            Text("TMDB \(hit.id)").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    .tag(hit.id)
                }
                .listStyle(.bordered)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var numbering: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Season")
                TextField("", value: $startSeason, format: .number).frame(width: 44)
                Text("from episode")
                TextField("", value: $startEpisode, format: .number).frame(width: 44)
                Button("Number in Order") {
                    for (i, f) in files.enumerated() { numbers[f.id] = (startSeason, startEpisode + i) }
                }
            }
            .textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(files) { f in
                        HStack {
                            Text(f.fileName).lineLimit(1).truncationMode(.middle).help(f.path)
                            Spacer()
                            Text("S")
                            TextField("", value: binding(f.id, \.season), format: .number).frame(width: 44)
                            Text("E")
                            TextField("", value: binding(f.id, \.episode), format: .number).frame(width: 44)
                        }
                        .font(.callout)
                    }
                }
                .textFieldStyle(.roundedBorder)
            }
            .frame(maxHeight: 160)
        }
    }

    private func binding(_ id: Int, _ part: WritableKeyPath<(season: Int, episode: Int), Int>) -> Binding<Int> {
        Binding(get: { numbers[id]?[keyPath: part] ?? 1 }, set: { v in
            var n = numbers[id] ?? (1, 1)
            n[keyPath: part] = v
            numbers[id] = n
        })
    }

    private func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { hits = []; return }
        let y = Int(year.trimmingCharacters(in: .whitespaces))
        searching = true
        searchError = nil
        Task {
            defer { searching = false }
            do {
                hits = try await model.call { try await $0.tmdbSearch(q, kind: kind, year: y) }
                if let c = chosen, !hits.contains(c) { chosen = nil }
            } catch {
                searchError = error.localizedDescription
            }
        }
    }

    private func submit() {
        guard let chosen else { return }
        working = true
        failures = []
        Task {
            var ok = 0
            for (i, f) in files.enumerated() {
                status = "Matching \(i + 1) of \(files.count)…"
                let n = numbers[f.id]
                do {
                    let matched = try await model.call {
                        try await $0.match(fileId: f.id, kind: kind, tmdbId: chosen.id, season: n?.season, episode: n?.episode)
                    }
                    if matched { ok += 1 } else {
                        failures.append(kind == .tv ? "\(f.fileName): no S\(n?.season ?? 0)E\(n?.episode ?? 0) on TMDB" : "\(f.fileName): not found")
                    }
                } catch {
                    failures.append("\(f.fileName): \(error.localizedDescription)")
                }
            }
            working = false
            if ok > 0 { changed = true }
            if failures.isEmpty {
                model.toast("Matched \(ok) file\(ok == 1 ? "" : "s") to \(chosen.title)")
                onDone(true)
            } else {
                status = "\(ok) matched, \(failures.count) failed:"
            }
        }
    }
}
