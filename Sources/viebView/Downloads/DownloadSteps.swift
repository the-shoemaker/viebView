#if DEV
import Foundation

/// The steps of VIEBVIEW_SHOW that try out downloads, the same on every device.
enum DownloadSteps {
    @MainActor static func run(_ parts: [String]) async -> Bool {
        let store = LibraryStore.shared, nav = Navigator.shared, arg = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "dl":
            // dl:<rk>[:quality]
            if let client = store.anyClient, let item = try? await client.item(arg) { Downloads.shared.add(item, quality: DownloadQuality(rawValue: parts.count > 2 ? parts[2] : "") ?? .original) }
        case "dlshow":
            // dlshow:<rk>:all|unwatched|<n>
            if let client = store.anyClient, let item = try? await client.item(arg) {
                let which = parts.count > 2 ? parts[2] : "all"
                Downloads.shared.add(item, scope: which == "all" ? .all : which == "unwatched" ? .unwatched : .next(Int(which) ?? 2), quality: .original)
            }
        case "dls":
            let all = Downloads.shared
            print("DOWNLOADS \(all.list.count) mine \(all.list.filter { all.isMine($0) }.map(\.item.ratingKey)) packs \(all.packs.count) pending \(all.pending.count) hold \(all.holdUp ?? "-") speed \(Int((all.speed ?? 0) / 1000)) kB/s offline \(store.showsDownloads)")
            for d in all.list { print("  \(d.item.ratingKey) \(d.item.title) \(d.state) \(Int(all.progress(d) * 100)) % got \(d.got.count)/\(d.pieceCount) stretches \(d.stretches.map { "\($0.offset)+\($0.seconds)" }) \(d.converts ? "converted" : "original") \(d.origin) subs \(d.subtitles.count) prev \(d.previews?.files.count ?? 0) comp \(d.hasCompanions) at \(d.item.viewOffset ?? 0) seen \(d.item.viewCount ?? 0) \(all.troubles[d.id] ?? "")") }
        // wants:102,501: these are on the watchlist; wants:none empties it.
        case "wants": let ids = arg.split(separator: ",").map(String.init); Watchlist.shared.pretend(store.sources.flatMap { store.items($0) ?? [] }.filter { ids.contains($0.ratingKey) })
        // What the top of Home has to choose from, and what stands in the way of the rest.
        case "choices":
            let going = HomePage.last?.going ?? [], begun = Begun(going)
            print("CHOICES suggested \(Suggestions.list().map { "\($0.ratingKey)\($0.kind == .movie ? "f" : "s")" }) going \(going.map { "\($0.ratingKey) \($0.showName)" })")
            for s in store.sources.flatMap({ store.items($0) ?? [] }) where s.kind == .show { print("CHOICES \(s.ratingKey) \(s.title) seen \(s.viewedLeafCount ?? -1)/\(s.leafCount ?? -1) watched \(s.isWatched) begun \(begun.has(s)) poster \(s.posterImage != nil) reach \(store.isWithinReach(s)) progress \(s.progress != nil)") }
        case "dlwait":
            let until = Date().addingTimeInterval(Double(arg) ?? 30)
            while Date() < until, Downloads.shared.list.contains(where: { !$0.isDone && $0.problem == nil }) { try? await Task.sleep(for: .milliseconds(200)) }
        case "dlrm": if let d = Downloads.shared.list.first(where: { $0.item.ratingKey == arg }) { Downloads.shared.remove(d.item) } else if arg == "all" { Downloads.shared.removeAll() }
        case "dlpause": Downloads.shared.isPaused = arg != "off"
        case "dlplan": Downloads.shared.plan(after: 0)
        case "downloads": 
            #if os(macOS)
            nav.choose(.downloads)
            #else
            nav.place = .library; nav.open(.downloads)
            #endif
        case "offline": store.offlineMode = arg != "off"
        case "gone": store.pretendUnreachable(arg != "off")
        case "ask":
            // ask:<what>: what the pages would be told right now.
            if let client = store.client(store.sources.first?.server) {
                let what = (try? await (arg == "begun" ? client.continueWatching() : arg == "next" ? client.nextUp() : arg.hasPrefix("e") ? client.episodes(ofShow: String(arg.dropFirst())) : client.children(arg))) ?? []
                print("ASK \(arg) \(type(of: client)): \(what.map { "\($0.title) \($0.leafCount.map { "\($0)" } ?? "") \(Int($0.resumeSeconds ?? 0))" })")
            }
            for s in store.sources { print("ASK list \(s.library.title): \(store.items(s)?.count ?? -1)") }
        case "copies":
            let player = PlayerModel.shared
            print("COPIES of \(player.item?.id ?? "-"): \(player.copies.map(\.id)) audio \(player.audioTracks.compactMap(\.language)) + \(player.elsewhere(.audio).map { "\($0.stream.language ?? "?") @\($0.place)" }) subs \(player.subtitleTracks.compactMap(\.language)) + \(player.elsewhere(.subtitle).map { "\($0.stream.language ?? "?") @\($0.place)" })")
        case "elsewhere": if let one = PlayerModel.shared.elsewhere(parts.count > 2 ? .subtitle : .audio).first(where: { Languages.same($0.stream.language, arg) }) { PlayerModel.shared.select(one) } else { print("ELSEWHERE none") }
        case "match": PlayerModel.shared.matchSubtitles()
        case "matched": print("MATCHING \(String(describing: PlayerModel.shared.matching)) delay \(PlayerModel.shared.subtitleDelay) \(PlayerModel.shared.subtitle?.menuTitle ?? "-")")
        case "sync": SettingsSync.shared.isOn = arg != "off"; if arg == "now" { SettingsSync.shared.now() }
        case "shuffles": print("SHUFFLES \(KeptShuffles.shared.told)")
        case "notesize": if let text = try? await store.wire(store.mainServer)?.notes() { print("NOTES \(text.count) letters") } else { print("NOTES none") }
        case "accounts": print("ACCOUNTS \(AccountSync.shared.state) asking \(AccountSync.shared.askers.map { $0.name + " " + $0.code }) people \(People.shared.all.map(\.name)) together \(store.more.map(\.name)) films \(store.shown.map { store.items($0)?.count ?? -1 })")
        case "allow": for one in AccountSync.shared.askers { AccountSync.shared.answer(one, arg != "no") }
        case "askagain": AccountSync.shared.askAgain()
        case "anew": AccountSync.shared.beginAnew()
        case "signin": await store.pretendAccount(arg)
        case "leave":
            // leave:<name>[:all]
            let all = parts.count > 2
            if let one = store.more.first(where: { $0.name == arg }) { store.leave(one, everywhere: all) }
            else if let one = People.shared.all.first(where: { $0.name == arg }) { store.remove(one, everywhere: all) }
        case "pin": LibraryPins.shared.toggle(arg); print("PINS \(LibraryPins.shared.ids)")
        case "pins": print("PINS \(LibraryPins.shared.ids) plays \(store.playsFrom) shelves \(HomeLayout.shared.all.map { $0.hidden ? "(\($0.id))" : $0.id }) sync \(SettingsSync.shared.state)")
        case "libs": print("LIBS servers \(store.usedServers.count) merging \(store.isMerging) all \(store.sources.map { "\($0.library.title):\(store.known($0)?.count ?? -1)" }) shown \(store.shown.map { "\($0.library.title):\(store.items($0)?.count ?? -1)+\(store.guests(of: $0).count)" })")
        case "offtest":
            // offtest:<text>: what the servers answer from all their libraries, and what's left of it without those that are off.
            for server in store.usedServers {
                guard let client = store.client(server) else { continue }
                let begun = (try? await client.continueWatching()) ?? [], next = (try? await client.nextUp()) ?? [], history = (try? await client.history()) ?? [], found = (try? await client.search(arg)) ?? []
                let one = store.sources.first { $0.server == server }.flatMap { store.items($0)?.first }
                let like = one == nil ? [] : (try? await client.similar(one!.ratingKey)) ?? []
                for (name, all) in [("begun", begun), ("next", next), ("history", history), ("search", found), ("similar", like)] {
                    let left = await store.onlyOn(all)
                    func kinds(_ items: [Item]) -> String { Dictionary(grouping: items) { "\($0.kind.rawValue)/\($0.library ?? "?")" }.map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ") }
                    print("OFFTEST \(name): \(all.count) [\(kinds(all))] -> \(left.count) [\(kinds(left))]")
                }
            }
        case "libraryoff": for server in store.servers { for library in store.libraries[server.id] ?? [] where server.id + "/" + library.id == arg || library.id == arg { store.set(library, on: server, to: false) } }
        case "merge": store.combines = arg != "off"
        case "main": store.defaultServer = arg
        case "playsfrom": store.playsFrom = Copies.Choice(rawValue: arg) ?? .best
        case "lost": store.pretendUnreachable(arg != "off", only: parts.count > 2 ? parts[2] : nil)
        case "places":
            for server in store.usedServers { for item in (try? await store.client(server)?.continueWatching()) ?? [] { print("PLACE \(item.id) \(item.title) \(Int(item.resumeSeconds ?? 0)) seen \(item.viewCount ?? 0)") } }
        case "who":
            // who:<name>[:pin]: someone else watches. "who" alone: who there is.
            await store.loadUsers()
            if let one = WatcherChoice.all.first(where: { $0.name == arg }) { one.choose(pin: parts.count > 2 ? parts[2] : nil) }
            print("WHO \(WatcherChoice.all.map { $0.name + ($0.isMe ? "*" : "") }) sources \(store.sources.map(\.id)) lists \(store.sources.map { store.items($0)?.count ?? -1 })")
        case "whorm": if let one = People.shared.all.first(where: { $0.name == arg }) { store.remove(one) }; print("PEOPLE \(People.shared.all.map(\.name)) now \(People.shared.me.name)")
        case "seen":
            // seen:<rk>[:on|off]
            if let client = store.anyClient, let item = try? await client.item(arg) {
                if parts.count > 2 { store.setWatched(item, parts[2] == "on") }
                print("SEEN \(item.title) watched \(store.fresh(item).isWatched) count \(item.viewCount ?? 0) at \(Int(item.resumeSeconds ?? 0))")
            }
        default: return false
        }
        return true
    }
}
#endif
