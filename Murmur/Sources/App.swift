import SwiftUI
import UniformTypeIdentifiers
let ink = Color(red: 0.10, green: 0.07, blue: 0.19)
let coral = Color(red: 1.0, green: 0.45, blue: 0.40)
let amber = Color(red: 1.0, green: 0.76, blue: 0.38)
let dusk = LinearGradient(colors: [Color(red: 0.28, green: 0.13, blue: 0.34), ink], startPoint: .top, endPoint: .center)
extension View {
    @ViewBuilder func fontDesign16() -> some View {
        if #available(iOS 16.1, *) { fontDesign(.rounded) } else { self }
    }
}

@main
struct MurmurApp: App {
    @StateObject var store = Store()
    var body: some Scene {
        WindowGroup {
            TabView {
                Screen { Songs() }.tabItem { Label("Songs", systemImage: "music.note") }
                Screen { Playlists() }.tabItem { Label("Playlists", systemImage: "music.note.list") }
            }
            .environmentObject(store).tint(coral).preferredColorScheme(.dark).fontDesign16()
            .alert(store.note ?? "", isPresented: Binding(get: { store.note != nil }, set: { if !$0 { store.note = nil } })) { Button("OK") {} }
        }
    }
}

struct Screen<Content: View>: View {
    @EnvironmentObject var store: Store
    @ViewBuilder var content: Content
    @State private var full = false
    var body: some View {
        NavigationStack { content.scrollContentBackground(.hidden).background(dusk.ignoresSafeArea()) }
            .safeAreaInset(edge: .bottom) {
                if let s = store.current {
                    HStack(spacing: 12) {
                        Cover(song: s, size: 44)
                        Text(s.title).font(.subheadline.bold()).lineLimit(1)
                        Spacer()
                        Button { store.setPlaying(!store.playing) } label: {
                            Image(systemName: store.playing ? "pause.fill" : "play.fill").font(.title2).frame(width: 44, height: 44)
                        }
                    }
                    .padding(8).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(8)
                    .onTapGesture { full = true }
                }
            }
            .sheet(isPresented: $full) { NowPlaying() }
    }
}

struct Cover: View {
    let song: Song?
    let size: CGFloat
    var body: some View {
        Group {
            if let s = song, let img = UIImage(contentsOfFile: path(s.file + ".art").path) {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [coral, amber], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
        .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size / 6))
    }
}

struct Row: View {
    let song: Song?
    let title, artist: String
    var body: some View {
        HStack(spacing: 14) {
            Cover(song: song, size: 50).opacity(song == nil ? 0.3 : 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.semibold))
                Text(song == nil ? "Missing: \(artist)" : artist).font(.footnote).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer()
        }.contentShape(Rectangle())
    }
}

struct QueueMenu: View {
    @EnvironmentObject var store: Store
    let song: Song
    var body: some View {
        Button("Play next") { store.enqueue(song, next: true) }
        Button("Add to queue") { store.enqueue(song, next: false) }
        Menu("Add to playlist") {
            ForEach($store.lib.playlists) { $p in
                Button(p.name) { p.entries.append(Entry(song: song.id, title: song.title, artist: song.artist)) }
            }
        }
    }
}

struct Songs: View {
    @EnvironmentObject var store: Store
    @State private var picking = false
    @State private var text = ""
    var body: some View {
        let shown = store.lib.songs.filter { text.isEmpty || ($0.title + $0.artist).localizedCaseInsensitiveContains(text) }
        List {
            if store.lib.songs.isEmpty { Text("Tap + to import music from Files.").listRowBackground(Color.clear) }
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, s in
                Row(song: s, title: s.title, artist: s.artist)
                    .onTapGesture { store.play(shown, at: i) }
                    .contextMenu {
                        QueueMenu(song: s)
                        Button("Delete song", role: .destructive) { store.delete(s) }
                    }
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain).navigationTitle("Your songs").searchable(text: $text)
        .toolbar { Button { picking = true } label: { Image(systemName: "plus") } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.audio], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { Task { await store.importAudio(urls) } }
        }
    }
}

struct Playlists: View {
    @EnvironmentObject var store: Store
    @State private var picking = false
    @State private var naming = false
    @State private var name = ""
    var body: some View {
        List {
            ForEach($store.lib.playlists) { $p in
                NavigationLink(p.name) { Detail(list: $p) }.listRowBackground(Color.clear)
            }
            .onDelete { store.lib.playlists.remove(atOffsets: $0) }
            Button("New playlist") { name = ""; naming = true }.listRowBackground(Color.clear)
            Button("Import Spotify CSV") { picking = true }.listRowBackground(Color.clear)
        }
        .listStyle(.plain).navigationTitle("Playlists")
        .alert("New playlist", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Create") { if !name.isEmpty { store.lib.playlists.append(Playlist(name: name)) } }
            Button("Cancel", role: .cancel) {}
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.commaSeparatedText]) { r in
            if case .success(let url) = r { store.importCSV(url) }
        }
    }
}

struct Detail: View {
    @EnvironmentObject var store: Store
    @Binding var list: Playlist
    var body: some View {
        let found = list.entries.compactMap { e in store.match(e).map { (e.id, $0) } }
        List {
            Text("\(found.count) of \(list.entries.count) songs on this phone").foregroundStyle(.secondary).listRowBackground(Color.clear)
            ForEach(list.entries) { e in
                let s = store.match(e)
                Row(song: s, title: e.title, artist: e.artist)
                    .onTapGesture {
                        if let i = found.firstIndex(where: { $0.0 == e.id }) { store.play(found.map { $0.1 }, at: i) }
                    }
                    .contextMenu { if let s { QueueMenu(song: s) } }
                    .listRowBackground(Color.clear)
            }
            .onDelete { list.entries.remove(atOffsets: $0) }
            .onMove { list.entries.move(fromOffsets: $0, toOffset: $1) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(dusk.ignoresSafeArea())
        .navigationTitle(list.name).toolbar { EditButton() }
    }
}

struct NowPlaying: View {
    @EnvironmentObject var store: Store
    @State private var showQueue = false
    var body: some View {
        VStack(spacing: 24) {
            ZStack {
                Circle().fill(.black)
                ForEach(1..<5) { i in Circle().stroke(.white.opacity(0.08)).padding(CGFloat(i) * 12) }
                Cover(song: store.current, size: 150).clipShape(Circle())
                Circle().fill(ink).frame(width: 14)
            }
            .frame(width: 270, height: 270).shadow(color: coral.opacity(store.playing ? 0.5 : 0.1), radius: 40)
            Text(store.current?.title ?? "Nothing playing").font(.title2.bold()).lineLimit(2)
            Text(store.current?.artist ?? "").foregroundStyle(.secondary)
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                Slider(value: Binding(get: { store.audio?.currentTime ?? 0 }, set: { store.seek($0) }),
                       in: 0...max(store.audio?.duration ?? 1, 1)).tint(amber)
            }
            HStack(spacing: 34) {
                Button { store.toggleShuffle() } label: { Image(systemName: "shuffle").foregroundStyle(store.shuffle ? amber : .gray) }
                Button { store.previous() } label: { Image(systemName: "backward.fill") }
                Button { store.setPlaying(!store.playing) } label: {
                    Image(systemName: store.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 70))
                }
                Button { store.next() } label: { Image(systemName: "forward.fill") }
                Button { store.loop = (store.loop + 1) % 3 } label: {
                    Image(systemName: store.loop == 2 ? "repeat.1" : "repeat").foregroundStyle(store.loop > 0 ? amber : .gray)
                }
            }.font(.title2)
            Button("Up next") { showQueue = true }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity).background(dusk.ignoresSafeArea())
        .sheet(isPresented: $showQueue) { Queue() }
    }
}

struct Queue: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let start = min(store.pos + 1, store.queue.count)
        let upcoming = Array(store.queue[start...])
        func save(_ new: [QItem]) { store.queue = Array(store.queue[..<start]) + new }
        return NavigationStack {
            List {
                ForEach(upcoming) { q in
                    if let s = store.song(q.song) { Row(song: s, title: s.title, artist: s.artist) }
                }
                .onDelete { var u = upcoming; u.remove(atOffsets: $0); save(u) }
                .onMove { var u = upcoming; u.move(fromOffsets: $0, toOffset: $1); save(u) }
            }
            .navigationTitle("Up next").toolbar { EditButton() }
        }
    }
}
