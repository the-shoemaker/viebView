import Foundation

/// Everything the search in the settings can lead to, on this device right now: a page, or a single setting on it. Made anew for each search,
/// since what's there depends on the settings themselves, the servers and the shelves. Finding and getting there is done by Parts/PartNav.swift.
/// The titles are the ones on the pages, the other words are English and German, whatever language the app is in.
/// A test ("findall") opens all of them and says which ones don't arrive.
@MainActor enum SettingsEntries {
    static var all: [PartEntry] {
        let defaults = UserDefaults.standard, store = LibraryStore.shared
        func on(_ key: String, _ standard: Bool = true) -> Bool { defaults.object(forKey: key) == nil ? standard : defaults.bool(forKey: key) }
        var all: [PartEntry] = []

        func page(_ part: SettingsPart, _ also: String) { all.append(PartEntry(part.title, page: part.id, also: also)) }
        /// `spot`: the row's name, if it isn't its title. `needs`: what has to be on for it to show, from the outside in.
        func add(_ part: SettingsPart, _ section: LocalizedStringResource?, _ title: LocalizedStringResource, _ also: String, spot: String? = nil,
                 needs: [(LocalizedStringResource, Bool)] = [], sheet: (@MainActor () -> Void)? = nil) {
            let missing = needs.first { !$0.1 }?.0
            all.append(PartEntry(title, page: part.id, section: section, also: also, spot: spot ?? title.name, needs: missing.map { ($0, $0.name) }, sheet: sheet))
        }

        // General
        page(.general, "app, behaviour, behavior, basics, Allgemeines, Verhalten, Grundlagen")
        add(.general, nil, "Haptic Feedback", "vibration, vibrate, taptic, trackpad, buzz, Vibration, vibrieren, rütteln")
        add(.general, nil, "Warn When a Server Is Unreachable", "show when the server can't be reached, offline badge, outage, connection, no connection, Ausfall, Verbindung, keine Verbindung, Warnung, nicht erreichbar")
        add(.general, "Permissions", "Notifications", "permission, allow, alerts, banner, tell me, Berechtigungen, erlauben, Benachrichtigungen, Hinweise, melden", spot: "permission notifications")
        add(.general, nil, "Show Welcome Again", "intro, introduction, first start, tour, start screen, Einführung, Begrüssung, erster Start, Startbildschirm", spot: "welcome")

        // Accounts
        page(.accounts, "password, people, users, profiles, family, plex home, login, sign in, switch user, who is watching, Passwort, Personen, Benutzer, Profile, Familie, Anmeldung, anmelden, Benutzer wechseln, wer schaut")
        add(.accounts, "Who’s Watching", "Add Person", "new person, new user, add profile, another person, family member, sign in, neue Person, neuer Benutzer, Profil hinzufügen, Familienmitglied, anmelden")
        if People.shared.all.count > 1 { add(.accounts, "Who’s Watching", "Remove Person", "reset person, delete person, delete profile, sign out, log out, Person löschen, Profil löschen, abmelden", spot: "People") }
        add(.accounts, "Merged Accounts", "Merge Another Account", "add another account, together with yours, merge accounts, combine, friend’s server, shared server, second account, plex account, jellyfin account, weiteres Konto, Konten verbinden, Server von Freunden, geteilter Server, zweites Konto")
        if store.usedServers.count > 1 {
            let combines = store.combines
            add(.accounts, "Several Servers", "Default Server", "main server, preferred server, first server, Hauptserver, bevorzugter Server")
            add(.accounts, "Several Servers", "Combine Libraries", "one library for all, merge libraries, combine, duplicates, twice, same film, eine Mediathek für alle, zusammenlegen, doppelt, Duplikate, derselbe Film")
            add(.accounts, "Several Servers", "Preferred Copy", "play from, which server, preferred copy, best version, source, abspielen von, welcher Server, beste Fassung, Quelle", needs: [("Combine Libraries", combines)])
            add(.accounts, "Several Servers", "Sync Progress Between Servers", "keep progress the same everywhere, sync watched, sync progress, scrobble, resume position, Fortschritt überall gleich, gesehen abgleichen, Position", needs: [("Combine Libraries", combines)])
        }
        let same = SettingsSync.shared.isOn
        add(.accounts, "Your Devices", "Sync Accounts and Settings", "same on all your devices, sync, synchronise, synchronize, cloud, icloud, transfer settings, backup, iphone, mac, auf allen Geräten gleich, synchronisieren, abgleichen, Einstellungen übertragen, Sicherung")
        add(.accounts, "Your Devices", "What’s Synced", "what's the same, which settings are synced, sync list, per device, was ist gleich, welche Einstellungen, pro Gerät", spot: "WhatsTheSame", needs: [("Sync Accounts and Settings", same)])

        // Servers
        page(.library, "password, login, sign in, account, libraries, plex, jellyfin, media server, sources, sections, Passwort, Anmeldung, Konto, Bibliotheken, Mediatheken, Medienserver, Quellen")
        for server in store.servers {
            for library in store.libraries[server.id] ?? [] { add(.library, .ready(server.name), .ready(library.title), "library, show library, hide library, Mediathek, Bibliothek, einblenden, ausblenden", spot: "library/" + server.id + "/" + library.id) }
        }
        if store.hasPlex { add(.library, nil, "Sign Out of Plex", "log out, logout, disconnect, abmelden, ausloggen, trennen") } else { add(.library, nil, "Sign In with Plex", "log in, login, connect, anmelden, einloggen, verbinden") }
        add(.library, nil, "Add Jellyfin Server", "connect server, new server, emby, address, log in, Server verbinden, neuer Server, Adresse, anmelden")
        add(.library, nil, "Reload Library", "refresh, rescan, scan, update, missing films, new films not showing, aktualisieren, neu einlesen, fehlende Filme, neue Filme")

        // Requests
        page(.requests, "seerr, overseerr, jellyseerr, wish, ask for a film, order films, Wunsch, Wünsche, Film wünschen, anfragen")
        if Seerr.shared.isLinked {
            add(.requests, nil, "Address", "seerr server, url, overseerr, jellyseerr, Adresse")
            if Platform.isTouch { add(.requests, nil, "Show Requests Tab", "hide requests, tab bar, Anfragen ausblenden, Tableiste, Reiter") }
            add(.requests, nil, "Notify When a Request Arrives", "when a request becomes available, notify, notification, alert, request arrived, Mitteilung, Benachrichtigung, Anfrage angekommen")
            add(.requests, nil, "Unlink Seerr", "disconnect, remove, sign out, log out, trennen, entfernen, abmelden")
        } else {
            add(.requests, .ready("Seerr"), "Address", "seerr server, url, overseerr, jellyseerr, link, connect, cloudflare, access, authelia, authentik, login page, service token, Adresse, verbinden, Anmeldeseite")
            add(.requests, .ready("Seerr"), "Sign In With", "api key, plex account, jellyfin account, login method, Schlüssel, Plex-Konto, Jellyfin-Konto, Anmeldeart")
        }

        // Next Up & Skipping
        let autoplay = on("autoplayNext")
        page(.next, "next episode, up next, autoplay, skip intro, continue watching, on deck, binge, nächste Folge, automatisch abspielen, Vorspann überspringen, Weiterschauen")
        add(.next, "Next Episode", "Autoplay Next Episode", "play next episode automatically, autoplay, auto play, binge, continue playing, keep playing, nächste Folge automatisch, weiterspielen")
        add(.next, "Next Episode", "Countdown", "up next timer, seconds until next, delay, wait, Sekunden bis zur nächsten, Verzögerung, warten", needs: [("Autoplay Next Episode", autoplay)])
        add(.next, "Next Episode", "Show Next Episode During Credits", "up next, small picture, end credits, preview next, kleines Bild, Abspann, Vorschau")
        add(.next, "Next Episode", "Ask If You’re Still Watching", "are you still there, fell asleep, inactivity, stop playing, noch da, eingeschlafen, Untätigkeit", needs: [("Autoplay Next Episode", autoplay)])
        add(.next, "Next Episode", "Ask After", "after, episodes in a row, still watching, Folgen am Stück, noch da", needs: [("Autoplay Next Episode", autoplay), ("Ask If You’re Still Watching", on("askStillWatching", false))])
        add(.next, "Skipping", "Intros", "skip intro, opening, title sequence, theme song, automatically skip, adverts, ads, commercials, Vorspann, Titelmelodie, überspringen, Werbung")
        add(.next, "Skipping", "Recaps", "skip recap, previously on, last time, summary of last episode, automatically skip, was bisher geschah, Zusammenfassung, überspringen")
        add(.next, "Skipping", "Credits", "skip credits, outro, end titles, automatically skip, Abspann, überspringen")
        add(.next, "Skipping", "Detect What Isn’t Marked", "detect missing intros and credits, recaps, previously on, Rückblick, find them where the server doesn't, detect intros, missing skip button, no skip intro, listen, sound, Vorspann erkennen, Knopf fehlt, Ton vergleichen", needs: [("Intros", PlaybackPrefs.introSkip != .off || PlaybackPrefs.creditsSkip != .off)])
        add(.next, "Continue Watching", "Remove After", "keep for, how long, days, weeks, remove old, clean up, on deck, behalten, wie lange, Tage, Wochen, aufräumen")
        add(.next, "Continue Watching", "Maximum Shown", "at most, how many, limit, number, maximum, on deck, höchstens, wie viele, Anzahl")
        add(.next, "Continue Watching", "Include Rewatched Shows", "follow shows you watch again, rewatch, rewatching, watch again, second time, unwatched, nochmals schauen, zweites Mal, wieder schauen")

        // Player
        page(.playback, "playback, video player, controls, Wiedergabe, Videoplayer, Steuerung")
        add(.playback, nil, "Skip Back", "rewind, jump back, seconds, left arrow, back button, zurückspulen, Sekunden, Pfeil links")
        add(.playback, nil, "Skip Ahead", "fast forward, jump forward, seconds, right arrow, vorspulen, Sekunden, Pfeil rechts")
        add(.playback, nil, "Undo Button After Skipping", "return button, go back after jumping, back to, undo seek, slip, zurück zur Stelle, Sprung rückgängig")
        add(.playback, nil, "Rewind When Resuming", "rewind after a break, resume earlier, go back after pause, few seconds back, nach einer Pause, ein paar Sekunden zurück")
        add(.playback, nil, "Hide Controls While Paused", "hide buttons, pause screen, still picture, overlay, Knöpfe ausblenden, Standbild, Pause")
        if Platform.isTouch {
            add(.playback, nil, "Pause When Leaving the App", "pause when you leave, background playback, lock screen, locked, keep playing, picture in picture, pip, Hintergrund, Sperrbildschirm, weiterspielen, Bild in Bild")
            if Platform.isHandset { add(.playback, nil, "Allow Portrait", "watch upright too, portrait, vertical, rotation, rotate, orientation, landscape, sideways, rotation lock, Hochformat, hochkant, drehen, Querformat, Ausrichtungssperre") }
            add(.playback, nil, "Swipe for Brightness and Volume", "gestures, slide, edge, loudness, dim, Gesten, streichen, Rand, Helligkeit, Lautstärke")
        }

        // Picture & Sound
        page(.picture, "video, audio, image, screen, Bild, Ton, Bildschirm")
        add(.picture, "Picture", "Glow in the Black Bars", "ambient light, ambilight, ambient mode, letterbox, background colour, background color, Umgebungslicht, schwarze Balken, Hintergrundfarbe")
        if !Platform.isTouch { add(.picture, "Picture", "Use the Notch Area in Full Screen", "camera, fullscreen, menu bar, black strip, macbook, Kamera, Vollbild, Menüleiste, schwarzer Streifen, Aussparung") }
        add(.picture, "Picture", .ready("HDR"), "dolby vision, hdr10, hlg, tone mapping, brightness, high dynamic range, washed out colours, colors, Helligkeit, blasse Farben", spot: "HDR")
        add(.picture, "Sound", "Surround Sound", "surround sound when available, 5.1, 7.1, dolby atmos, spatial audio, speakers, channels, stereo, Raumklang, Lautsprecher, Kanäle, 3D-Audio")
        add(.picture, "Sound", "Normalize Volume", "even out loudness, normalise volume, normalize, too quiet, too loud, night mode, dialogue, volume differences, replaygain, Lautstärke angleichen, zu leise, zu laut, Nachtmodus, Dialoge")

        // Languages & Subtitles
        page(.languages, "captions, cc, dubbed, dub, original version, Untertitel, synchronisiert, Originalfassung")
        add(.languages, "Languages You Understand", "Add Language", "preferred language, german, english, french, spanish, italian, japanese, main language, Sprache hinzufügen, Deutsch, Englisch, Französisch, Spanisch, Italienisch, Japanisch, Hauptsprache")
        add(.languages, nil, "Audio", "original language, dubbed, dub, synchronised, spoken language, audio track, Originalsprache, synchronisiert, gesprochene Sprache, Tonspur")
        add(.languages, nil, "Subtitles", "captions, cc, automatic subtitles, always on, turn off subtitles, forced, foreign parts, automatische Untertitel, immer, ausschalten, fremdsprachige Stellen")
        add(.languages, nil, "Use the File’s Own Style", "ass, ssa, anime, styled subtitles, subtitle font, subtitle colour, signs, plain subtitles, Schriftart der Untertitel, Farbe der Untertitel, Schilder, schlichte Untertitel")
        add(.languages, nil, "Subtitle Size", "size, subtitle size, caption size, bigger subtitles, larger text, font size, small text, grössere Untertitel, Schriftgrösse, kleine Schrift")
        add(.languages, nil, "Prefer Hard-of-Hearing Subtitles", "prefer subtitles for the hard of hearing, sdh, deaf, accessibility, closed captions, sound descriptions, Hörgeschädigte, gehörlos, Bedienungshilfen, Geräusche")

        // Quality
        page(.quality, "bitrate, resolution, bandwidth, transcode, conversion, Bitrate, Auflösung, Bandbreite, umwandeln")
        add(.quality, "Streaming", "Wi-Fi and Ethernet", "wifi, wlan, home network, original quality, 4k, 1080p, bitrate, streaming quality, direct play, Heimnetz, Originalqualität, Kabel")
        add(.quality, "Streaming", "Mobile Data", "cellular, 5g, lte, hotspot, save data, data usage, bitrate, streaming quality, mobiles Internet, Daten sparen, Datenverbrauch")

        // Downloads
        let auto = on("autoDownload", false), loadsOriginal = (defaults.string(forKey: "downloadQuality") ?? DownloadQuality.original.rawValue) == DownloadQuality.original.rawValue
        page(.downloads, "offline, save, storage, take along, travel, flight, herunterladen, Speicher, mitnehmen, Reise, Flug")
        add(.downloads, nil, "Used by Downloads", "storage used, size, space, disk, belegter Speicher, Grösse, Platz")
        add(.downloads, nil, "Free Space", "free on this device, storage left, disk space, room, full, freier Speicher, Platz, voll")
        if !Downloads.shared.list.isEmpty { add(.downloads, nil, "Remove All Downloads", "delete downloads, clear, free up space, alle löschen, Platz schaffen") }
        add(.downloads, nil, "Download Quality", "download quality, smaller files, file size, 1080p, 720p, original, kleinere Dateien, Dateigrösse")
        add(.downloads, nil, Platform.isTouch ? "Download on Mobile Data" : "Download on Mobile Hotspots", "cellular, 5g, lte, hotspot, wifi only, data usage, mobiles Internet, nur WLAN, Datenverbrauch")
        add(.downloads, nil, "Play Downloads Even When Online", "prefer downloads to streaming, play downloaded version, use local copy, geladene Fassung abspielen, lokale Kopie", needs: [("Download Quality", !loadsOriginal)])
        add(.downloads, nil, "Download Next Episodes Automatically", "download what's next to watch, smart downloads, auto download, automatically, next episodes, nächste Folgen laden, automatisch herunterladen")
        add(.downloads, nil, "Episodes Ahead", "how many episodes, smart downloads, wie viele Folgen, im Voraus", needs: [("Download Next Episodes Automatically", auto)])
        add(.downloads, nil, "Include Films in Progress", "films you've begun, movies, started films, smart downloads, angefangene Filme", needs: [("Download Next Episodes Automatically", auto)])
        add(.downloads, nil, "Storage Limit", "use at most, storage limit, gigabytes, gb, maximum space, höchstens, Speicherlimit, Platz", needs: [("Download Next Episodes Automatically", auto)])
        add(.downloads, nil, "Delete After Watching", "remove watched, delete after watching, clean up, automatically delete, storage, Gesehenes löschen, aufräumen, automatisch löschen")
        add(.downloads, nil, "Include Manual Downloads", "also what i downloaded myself, delete my downloads, manual downloads, selbst geladene, eigene Downloads", needs: [("Delete After Watching", defaults.object(forKey: "downloadsKeepWatched") as? Double ?? 1 >= 0)])
        add(.downloads, nil, "Notify When Finished", "notify, alert, notification, download done, Mitteilung, Benachrichtigung, fertig")
        add(.downloads, "Offline", "Offline Mode", "airplane mode, flight, no internet, without server, plane, Flugmodus, Flug, kein Internet, ohne Server")
        add(.downloads, "Offline", "Offline Badge", "show a badge while offline, connection sign, outage, no connection, Zeichen, Verbindung, Ausfall")
        add(.downloads, "Offline", "Mark Downloaded Items", "mark what's downloaded, download badge, arrow, symbol on posters, Geladenes markieren, Pfeil, Zeichen auf Postern")

        #if os(macOS)
        // Keyboard
        page(.keys, "shortcuts, hotkeys, keys, key bindings, keybinds, Tastatur, Tasten, Kurzbefehle, Tastenkürzel")
        for action in PlayerAction.allCases { add(.keys, nil, .ready(action.title), ["shortcut, hotkey, key, Taste, Kurzbefehl", Shortcuts.shared.key(action)?.label ?? "", keyWords[action] ?? ""].joined(separator: ", "), spot: "key/" + action.rawValue) }
        // Sidebar
        page(.sidebar, "menu, navigation, left side, hide entries, customise, customize, Menü, linke Seite, Einträge ausblenden, anpassen")
        for part in SidebarLayout.Part.allCases { for entry in SidebarLayout.shared.all(part) { add(.sidebar, .ready(part.title), .ready(entry.title), "sidebar entry, hide, show, Eintrag, ausblenden, einblenden", spot: "side/" + entry.id) } }
        #endif

        // Appearance
        page(.appearance, "theme, design, look, colours, colors, Aussehen, Farben")
        add(.appearance, nil, "Theme", "look, dark mode, light mode, theme, night, system, bright, black, Design, Dunkelmodus, dunkel, hell, Nacht, schwarz")
        add(.appearance, nil, "Accent Color", "colour, tint, highlight color, blue, green, orange, theme, Farbe, blau, grün")
        add(.appearance, nil, "Poster Size", "cover size, bigger posters, smaller posters, grid, columns, thumbnails, zoom, grössere Poster, kleinere Poster, Raster, Spalten")

        // Home
        let layout = HomeLayout.shared
        page(.home, "start page, shelves, front page, big picture, rows, main page, Startseite, Regale, grosses Bild, Reihen")
        for shelf in layout.all { add(.home, "Shelves", .ready(shelf.title), "shelf, row, hide, show, move, order, Regal, Reihe, ausblenden, einblenden, verschieben, Reihenfolge", spot: "shelf/" + shelf.id) }
        add(.home, nil, "Add Shelf", "new shelf, own shelf, custom row, genre shelf, neues Regal, eigenes Regal, eigene Reihe")
        if let hero = layout.all.first(where: { $0.kind == .hero }) {
            add(.home, .ready(hero.title), "First Picture", "opens on, big picture, hero, featured, discover, first picture, banner, erstes Bild, grosses Bild", sheet: { layout.changing = hero })
        }
        if let shelf = layout.all.first(where: { $0.hasLook && $0.kind != .watchlist }) {
            add(.home, .ready(shelf.title), "Show As", "posters or pictures, wide pictures, shelf look, layout, landscape, Poster oder Bilder, breite Bilder, Darstellung", sheet: { layout.changing = shelf })
            add(.home, .ready(shelf.title), "How Many on a Shelf", "at most, limit, number, shelf length, höchstens, Anzahl, wie viele", spot: "Maximum Shown", sheet: { layout.changing = shelf })
        }
        for (title, also) in [("From", "library of a shelf, source, Mediathek eines Regals, Quelle"), ("Genre", "comedy, drama, action, horror, category, Komödie, Kategorie"), ("Order", "sort, sorting, newest, rating, random, sortieren, neueste, Bewertung, zufällig"), ("Unwatched Only", "unwatched, unseen, new to me, ungesehen, nicht gesehen")] as [(LocalizedStringResource, String)] {
            add(.home, "New Shelf", title, also, sheet: { layout.adding = true })
        }

        // Films & Shows
        page(.pages, "movies, series, tv, details, information, posters, badges, Serien, Filme, Angaben, Poster, Zeichen")
        add(.pages, "Show on Posters", "Critic and Audience Ratings", "ratings, stars, imdb, rotten tomatoes, tmdb, critics, score, Bewertungen, Kritiker, Publikum, Sterne")
        add(.pages, nil, "Your Ratings", "my ratings, own rating, rate, stars, favourites, favorites, eigene Bewertung, bewerten, Sterne, Lieblinge")
        add(.pages, "Show on Posters", "Year", "year under posters, release date, release year, Jahr, Erscheinungsjahr")
        add(.pages, "Show on Posters", "Watched Marks and Episode Counts", "watched marks and episodes left, checkmark, tick, seen, unwatched count, badge, number, Häkchen, gesehen, Anzahl Folgen")
        add(.pages, "Show on Posters", "4K, HDR and Atmos Badges", "4k hdr and sound badges, format, resolution, uhd, atmos, dolby, quality label, Auflösung, Zeichen")
        add(.pages, nil, "Blur Unwatched Episodes", "hide spoilers of unwatched episodes, hide spoilers, blur, spoiler, summaries, thumbnails, hide pictures, Spoiler ausblenden, unscharf, verschwommen, Bilder verstecken")
        add(.pages, nil, "Online Trailers", "trailers from the internet, trailer, extras, online, youtube, previews, Trailer aus dem Internet, Vorschau")
        add(.pages, nil, "Play Theme Music", "theme song, title music, background music, theme tune, Titelmusik, Titelmelodie, Hintergrundmusik")
        add(.pages, nil, "Theme Volume", "theme music volume, quieter, louder, Lautstärke, leiser, lauter", needs: [("Play Theme Music", on("themeMusic", false))])

        // About
        page(.about, "version, update, support, contact, \(AppInfo.version), Über, Kontakt, Info")
        all.append(PartEntry("Privacy", page: "about/privacy", also: "data, tracking, Datenschutz, Daten"))
        all.append(PartEntry("Acknowledgements", page: "about/credits", also: "credits, licences, licenses, open source, Lizenzen, Mitwirkende"))
        all.append(PartEntry("All Release Notes", page: "about/releases", also: "what’s new, changelog, news, versions, Neuigkeiten, Versionen, was ist neu"))
        #if os(macOS)
        if Updater.isPossible {
            all.append(PartEntry("Updates", page: "about", also: "check for updates, new version, update now, upgrade, sparkle, nach Updates suchen, neue Version, aktualisieren", spot: "updates"))
            all.append(PartEntry("Check Automatically", page: "about", section: "Updates", also: "automatic updates, look for updates by itself, auto update, automatisch nach Updates suchen", spot: "updates.automatic"))
            all.append(PartEntry("Download and Install Automatically", page: "about", section: "Updates", also: "install updates by itself, automatic installation, Updates von selbst installieren, automatisch installieren", spot: "updates.installs"))
        }
        #endif
        all.append(PartEntry("Website", page: "about", also: "homepage, web page, nsbmedia, Webseite, Internetseite", spot: "website"))
        all.append(PartEntry("Source Code", page: "about", also: "github, open source, code, Quellcode, Quelltext", spot: "source"))
        all.append(PartEntry("Help and Feedback", page: "about", also: "support, contact, problem, Hilfe, Kontakt, melden", spot: "support"))
        #if os(macOS)
        all.append(PartEntry("Quit viebView", page: "about", also: "close, exit, beenden, schliessen", spot: "quit"))
        #endif
        return all
    }

    #if os(macOS)
    private static let keyWords: [PlayerAction: String] = [
        .playPause: "space, pause, Leertaste", .back: "rewind, zurückspulen", .ahead: "fast forward, vorspulen", .volumeUp: "volume up, sound, Lautstärke", .volumeDown: "volume down, sound, Lautstärke", .mute: "silent, sound off, stumm, Ton aus",
        .fullScreen: "fullscreen, Vollbild", .fillScreen: "zoom, crop, aspect ratio, black bars, zuschneiden, schwarze Balken", .miniPlayer: "small player, picture in picture, kleiner Player, Bild in Bild", .returnBack: "undo jump, return, Sprung zurück",
        .skipPart: "skip, recap, überspringen, Vorspann", .subtitles: "captions, cc, Untertitel", .slower: "speed, Tempo", .faster: "speed, Tempo", .details: "stats, statistics, technical, bitrate, technische Angaben", .insights: "cast, actors, x-ray, Besetzung, Schauspieler",
        .frameBack: "single frame, frame by frame, Einzelbild", .frameAhead: "single frame, frame by frame, Einzelbild",
    ]
    #endif
}
