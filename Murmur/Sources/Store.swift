import SwiftUI
import AVFoundation
import MediaPlayer

struct Song: Codable, Identifiable { var id = UUID(); let file, title, artist: String }
struct Entry: Codable, Identifiable { var id = UUID(); var song: UUID?; let title, artist: String }
struct Playlist: Codable, Identifiable { var id = UUID(); var name: String; var entries: [Entry] = [] }
struct QItem: Identifiable { let id = UUID(); let song: UUID; let order: Int }
struct Library: Codable { var songs: [Song] = []; var playlists: [Playlist] = [] }

let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
func path(_ name: String) -> URL { docs.appendingPathComponent(name) }
func key(_ s: String) -> String {
    let base = s.components(separatedBy: CharacterSet(charactersIn: "([")).first ?? s
    return base.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber }
}

@MainActor
final class Store: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var lib = Library() { didSet { try? JSONEncoder().encode(lib).write(to: path("library.json"), options: .atomic) } }
    @Published var queue: [QItem] = []
    @Published var pos = 0
    @Published var playing = false
    @Published var shuffle = false
    @Published var loop = 0 // 0 off, 1 all, 2 one
    @Published var note: String?
    var audio: AVAudioPlayer?
    var current: Song? { queue.indices.contains(pos) ? song(queue[pos].song) : nil }
    func song(_ id: UUID?) -> Song? { lib.songs.first { $0.id == id } }
    func match(_ e: Entry) -> Song? {
        if let s = song(e.song) { return s }
        return lib.songs.first { key($0.title) == key(e.title) && (key(e.artist).contains(key($0.artist)) || $0.artist == "Unknown artist") }
    }

    override init() {
        super.init()
        if let d = try? Data(contentsOf: path("library.json")), let l = try? JSONDecoder().decode(Library.self, from: d) { lib = l }
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.playing = self?.audio?.isPlaying ?? false }
        }
        let r = MPRemoteCommandCenter.shared()
        r.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.setPlaying(true) }; return .success }
        r.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.setPlaying(false) }; return .success }
        r.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.next() }; return .success }
        r.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.previous() }; return .success }
        r.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(e.positionTime) }
            return .success
        }
    }

    func importAudio(_ urls: [URL]) async {
        var failed = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let file = UUID().uuidString + "." + url.pathExtension
            do {
                try FileManager.default.copyItem(at: url, to: path(file))
                _ = try AVAudioPlayer(contentsOf: path(file))
            } catch { failed += 1; try? FileManager.default.removeItem(at: path(file)); continue }
            let meta = (try? await AVURLAsset(url: path(file)).load(.commonMetadata)) ?? []
            var title = url.deletingPathExtension().lastPathComponent, artist = "Unknown artist"
            for m in meta {
                if m.commonKey == .commonKeyTitle, let v = try? await m.load(.stringValue) { title = v }
                if m.commonKey == .commonKeyArtist, let v = try? await m.load(.stringValue) { artist = v }
                if m.commonKey == .commonKeyArtwork, let v = try? await m.load(.dataValue) { try? v.write(to: path(file + ".art")) }
            }
            lib.songs.append(Song(file: file, title: title, artist: artist))
        }
        if failed > 0 { note = "\(failed) file(s) couldn’t be imported. They may be protected or unsupported." }
    }

    func importCSV(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { note = "Couldn’t read that file."; return }
        var rows: [[String]] = [], row: [String] = [], cell = "", quoted = false
        for c in text {
            if c == "\"" { quoted.toggle() }
            else if c == "," && !quoted { row.append(cell); cell = "" }
            else if c.isNewline && !quoted { row.append(cell); rows.append(row); row = []; cell = "" }
            else { cell.append(c) }
        }
        if !cell.isEmpty || !row.isEmpty { row.append(cell); rows.append(row) }
        let head = rows.first ?? []
        guard let t = head.firstIndex(where: { $0.hasSuffix("Track Name") }),
              let a = head.firstIndex(where: { $0.hasPrefix("Artist Name") })
        else { note = "This isn’t an Exportify CSV."; return }
        let entries = rows.dropFirst().filter { $0.count > max(t, a) }.map { Entry(title: $0[t], artist: $0[a]) }
        lib.playlists.append(Playlist(name: url.deletingPathExtension().lastPathComponent, entries: entries))
    }

    func play(_ songs: [Song], at i: Int) {
        var items = songs.enumerated().map { QItem(song: $1.id, order: $0) }
        guard items.indices.contains(i) else { return }
        if shuffle {
            let first = items.remove(at: i)
            queue = [first] + items.shuffled(); pos = 0
        } else { queue = items; pos = i }
        start()
    }
    func start() {
        guard let s = current else { return }
        audio = try? AVAudioPlayer(contentsOf: path(s.file))
        audio?.delegate = self
        setPlaying(true)
    }
    func setPlaying(_ on: Bool) {
        if on { try? AVAudioSession.sharedInstance().setActive(true); audio?.play() } else { audio?.pause() }
        playing = audio?.isPlaying ?? false
        updateLockScreen()
    }
    func seek(_ t: Double) { audio?.currentTime = t; updateLockScreen() }
    func next() {
        if pos + 1 < queue.count { pos += 1; start() }
        else if loop == 1 { pos = 0; start() }
        else { setPlaying(false) }
    }
    func previous() {
        if (audio?.currentTime ?? 0) > 3 || pos == 0 { seek(0) } else { pos -= 1; start() }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully ok: Bool) {
        Task { @MainActor in if loop == 2 { start() } else { next() } }
    }
    func toggleShuffle() {
        shuffle.toggle()
        guard pos + 1 < queue.count else { return }
        let rest = queue[(pos + 1)...]
        queue = Array(queue[...pos]) + (shuffle ? rest.shuffled() : rest.sorted { $0.order < $1.order })
    }
    func enqueue(_ s: Song, next: Bool) {
        if current == nil { play([s], at: 0); return }
        queue.insert(QItem(song: s.id, order: queue.count), at: next ? pos + 1 : queue.count)
    }
    func delete(_ s: Song) {
        if current?.id == s.id { audio?.stop(); audio = nil; playing = false; queue = []; pos = 0 }
        let before = queue.prefix(pos).filter { $0.song == s.id }.count
        queue.removeAll { $0.song == s.id }; pos -= before
        lib.songs.removeAll { $0.id == s.id }
        try? FileManager.default.removeItem(at: path(s.file))
        try? FileManager.default.removeItem(at: path(s.file + ".art"))
    }
    private func updateLockScreen() {
        guard let s = current, let a = audio else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: s.title, MPMediaItemPropertyArtist: s.artist,
            MPMediaItemPropertyPlaybackDuration: a.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: a.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: a.isPlaying ? 1.0 : 0.0]
    }
}
