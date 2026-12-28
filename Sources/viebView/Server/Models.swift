import Foundation

/// Any library entry: a film, a show, one of its seasons or episodes, a collection or a playlist.
struct Item: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case movie, show, season, episode, collection, playlist, video, other }

    var kind: Kind
    var ratingKey: String
    var key: String
    var title: String
    var titleSort: String?
    var originalTitle: String?
    /// Season of an episode, show of a season.
    var parentTitle: String?
    var parentRatingKey: String?
    /// Show of an episode.
    var grandparentTitle: String?
    var grandparentRatingKey: String?
    /// Poster (2:3), or still for an episode.
    var thumb: String?
    /// Backdrop (16:9).
    var art: String?
    /// The show's poster, for episodes and seasons.
    var showThumb: String?
    var showArt: String?
    /// Clear logo with the title, if the server has one.
    var logo: String?
    /// Episode number, or season number.
    var index: Int?
    /// Season number of an episode.
    var parentIndex: Int?
    /// Milliseconds.
    var duration: Double?
    var year: Int?
    var released: String?
    var addedAt: Int?
    var updatedAt: Int?
    var lastViewedAt: Int?
    /// Milliseconds in, where you stopped.
    var viewOffset: Double?
    var viewCount: Int?
    /// Episodes of a show or season, items of a collection.
    var leafCount: Int?
    var viewedLeafCount: Int?
    /// Seasons of a show.
    var childCount: Int?
    var contentRating: String?
    var studio: String?
    /// Critics, 0–10.
    var rating: Double?
    /// Audiences, 0–10.
    var audienceRating: Double?
    /// "rottentomatoes://image.rating.ripe", "imdb://image.rating" and so on: where the scores come from.
    var ratingImage: String?
    var audienceRatingImage: String?
    /// Yours, 0–10: twice the stars.
    var userRating: Double?
    /// Jellyfin's heart, which is something else than its rating.
    var isFavorite: Bool? = nil
    var summary: String?
    var tagline: String?
    var genres: [String] = []
    var directors: [String] = []
    var writers: [String] = []
    var countries: [String] = []
    var cast: [Person] = []
    /// Directors and writers with picture and number, where the server gives them: `id` is "director:" or "writer:" and the number.
    var crew: [Person]? = nil
    var subtype: String?
    var smart = false
    var media: [Media] = []
    var markers: [Marker] = []
    var chapters: [Chapter] = []
    /// Which library it belongs to.
    var library: String?
    /// Which server it's on.
    var server: String?
    /// Only the summary list came with it; the rest needs a call for the item itself.
    var isPartial = false
    /// The Movie Database's number for it, which Seerr asks by.
    var tmdb: Int?
    /// Plex's own name for the film or show ("plex://movie/…"), the same on every server: the watchlist goes by it.
    var guid: String? = nil
    /// The same for an episode's or season's show.
    var showGuid: String? = nil
    /// An episode's season has a poster of its own.
    var seasonThumb: String? = nil
    /// A show's specials: how many, and how many of them seen. They're taken out of the numbers above: a show counts as watched without them.
    var aside: [Int]? = nil

    mutating func setAside(_ count: Int, seen: Int) {
        guard kind == .show, aside == nil, count > 0, let all = leafCount, all > count else { return }
        aside = [count, seen]
        leafCount = all - count
        viewedLeafCount = min(all - count, max(0, (viewedLeafCount ?? 0) - seen))
    }

    var id: String { (server.map { $0 + "/" } ?? "") + ratingKey }
    func on(_ server: String) -> Item { var item = self; item.server = server; return item }
    var seconds: Double { (duration ?? media.first?.duration ?? 0) / 1000 }
    var sortKey: String { titleSort ?? title }

    var isWatched: Bool {
        switch kind {
        case .show, .season, .collection: (leafCount ?? 0) > 0 && (viewedLeafCount ?? 0) >= (leafCount ?? 0)
        default: (viewCount ?? 0) > 0
        }
    }
    /// Jellyfin's hearts used to be kept as the highest rating.
    var withHeart: Item {
        guard userRating == 10, isFavorite == nil else { return self }
        var item = self; item.userRating = nil; item.isFavorite = true; return item
    }
    /// Watched, and not in the middle of it once more: what a tick means. Begun again, it shows how far you are, like any other.
    var isTicked: Bool {
        switch kind {
        case .show, .season, .collection: isWatched
        default: isWatched && progress == nil
        }
    }
    var unwatchedCount: Int { max(0, (leafCount ?? 0) - (viewedLeafCount ?? 0)) }
    /// Begun and not finished: how far, as a share.
    var progress: Double? {
        guard let viewOffset, viewOffset > 0, let duration = duration ?? media.first?.duration, duration > 0 else { return nil }
        return min(1, viewOffset / duration)
    }
    var resumeSeconds: Double? { progress != nil ? (viewOffset ?? 0) / 1000 : nil }

    var showName: String { kind == .episode ? grandparentTitle ?? "" : kind == .season ? parentTitle ?? "" : title }
    var showID: String? { kind == .episode ? grandparentRatingKey : kind == .season ? parentRatingKey : kind == .show ? ratingKey : nil }
    /// "Season 3", "Specials".
    static func season(_ n: Int) -> String { n == 0 ? L("Specials") : L("Season \(n)") }
    /// Servers name seasons in a language of their own. A plain "Staffel 3" or "Season 3" follows the app's; a name of its own stays.
    static func seasonName(_ name: String?) -> String? {
        guard let name else { return nil }
        if ["Specials", "Extras", "Spezial"].contains(name) { return season(0) }
        let words = name.split(separator: " ")
        guard words.count == 2, ["Season", "Staffel", "Saison", "Stagione", "Temporada", "Seizoen"].contains(words[0]), let n = Int(words[1]) else { return name }
        return season(n)
    }
    /// "S2 · E5"
    var episodeLabel: String? {
        guard kind == .episode else { return nil }
        switch (parentIndex, index) {
        case let (s?, e?): return "S\(s) · E\(e)"
        case let (nil, e?): return L("Episode \(e)")
        default: return released.map { String($0.prefix(10)) }
        }
    }
    /// For posters: a film's or a show's own, a season's, or the show's for an episode.
    var poster: String? { kind == .episode ? showThumb ?? thumb : thumb ?? showThumb }
    var backdrop: String? { art ?? showArt }
    var best: Media? { media.first }
    var resolutionLabel: String? { best?.resolutionLabel }
}

struct Person: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var role: String?
    var thumb: String?
    /// What they do and their number: "director" and "123" for those behind the camera, nothing and the number for everyone else.
    var job: (kind: String?, number: String) {
        let bits = id.split(separator: ":", maxSplits: 1).map(String.init)
        return bits.count == 2 && (bits[0] == "director" || bits[0] == "writer") ? (bits[0], bits[1]) : (nil, id)
    }
    /// Known by name only: there's nothing to ask the server for.
    var isNameOnly: Bool { job.kind != nil && job.number == name }
}

struct Marker: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case intro, credits, commercial, recap, preview }
    var kind: Kind
    /// Seconds.
    var start: Double
    var end: Double
    /// The last one: credits that run to the end.
    var isFinal = false
    /// Found by ear: where they end is only where the music stops being the same.
    var isHeard: Bool? = nil
    /// Its end seen in the pictures: a scene follows (see `SceneSpotter`).
    var isSeen: Bool? = nil

    /// Without what can't be credits: servers now and then take a scene in the middle of a film for them.
    static func believable(_ markers: [Marker], duration: Double?) -> [Marker] {
        guard let duration, duration > 60 else { return markers }
        return markers.filter { $0.kind != .credits || $0.start > duration * 0.8 || ($0.start > duration * 0.4 && duration - $0.start < 1200) }
    }

    /// What comes between two parts of the credits, or after them: a scene more. Named by a chapter, or where the server leaves a gap.
    static func scenes(in markers: [Marker], chapters: [Chapter], duration: Double) -> [ClosedRange<Double>] {
        guard duration > 60 else { return [] }
        let words = ["post credit", "postcredit", "mid credit", "midcredit", "after credit", "after the credit", "during the credit", "credit scene", "credits scene", "stinger"]
        var found = chapters.filter { chapter in
            let title = chapter.title.lowercased().replacingOccurrences(of: "-", with: " ")
            return chapter.start > duration / 2 && chapter.end > chapter.start + 3 && words.contains(where: title.contains)
        }.map { $0.start...min($0.end, max($0.start, duration)) }
        // Of another cut, they lie somewhere else altogether.
        let credits = believable(markers, duration: duration).filter { $0.kind == .credits && $0.start < duration && $0.end > $0.start }.sorted { $0.start < $1.start }
        guard let last = credits.last else { return found }
        var gaps = zip(credits, credits.dropFirst()).compactMap { $1.start - $0.end >= 8 && $1.start - $0.end <= 900 ? $0.end...$1.start : nil }
        // The last few seconds are often only a studio's sign.
        if !last.isFinal, last.isHeard != true, duration - last.end >= (last.isSeen == true ? 8 : 15), duration - last.end <= 600, !markers.contains(where: { $0.kind == .preview && $0.start >= last.end - 5 }) { gaps.append(last.end...duration) }
        found += gaps.filter { gap in !found.contains { $0.overlaps(gap) } }
        return found.sorted { $0.lowerBound < $1.lowerBound }
    }
    /// Where the last credits begin, with nothing after them. Not known: half a minute before the end.
    static func ending(_ markers: [Marker], after scenes: [ClosedRange<Double>], duration: Double) -> Double {
        let over = scenes.last?.upperBound ?? 0
        if over > duration - 5 { return .infinity }
        let credits = believable(markers, duration: duration).filter { $0.kind == .credits && $0.start < duration }.sorted { $0.start < $1.start }
        guard let last = credits.last, last.isFinal || last.end > duration - 15 else { return max(over, duration - 30) }
        return credits.first { $0.start >= max(over - 1, duration * 0.4) }?.start ?? max(over, last.start)
    }

    /// Where the server has found no intro or credits itself, the file's own chapters often name them.
    static func named(in chapters: [Chapter], besides known: [Marker], duration: Double) -> [Marker] {
        let words: [(Kind, [String])] = [
            (.recap, ["recap", "previously on", "previously"]),
            (.intro, ["intro", "introduction", "opening", "opening credits", "opening titles", "main title", "main titles", "title sequence", "titles", "theme song", "vorspann"]),
            (.credits, ["credits", "end credits", "closing credits", "end titles", "ending", "outro", "abspann"]),
        ]
        return words.flatMap { kind, names -> [Marker] in
            guard !known.contains(where: { $0.kind == kind }) else { return [] }
            return chapters.compactMap { chapter in
                guard names.contains(chapter.title.lowercased().trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))) else { return nil }
                let length = chapter.end - chapter.start
                // A chapter called Intro that takes ten minutes is the beginning of the story.
                guard length > 5, kind == .credits ? chapter.start > duration / 2 : length < 240 && chapter.start < duration / 2 else { return nil }
                return Marker(kind: kind, start: chapter.start, end: chapter.end, isFinal: kind == .credits && chapter.end > duration - 5)
            }
        }
    }
}

struct Chapter: Codable, Hashable, Sendable {
    var title: String
    var start: Double
    var end: Double
    var thumb: String?
}

/// One version of a film: a file (rarely more), with its streams.
struct Media: Codable, Hashable, Sendable, Identifiable {
    var id: String
    /// Milliseconds.
    var duration: Double?
    /// kbit/s
    var bitrate: Int?
    var width: Int?
    var height: Int?
    var container: String?
    var videoCodec: String?
    var audioCodec: String?
    var audioChannels: Int?
    var videoResolution: String?
    var frameRate: String?
    /// "HDR10", "Dolby Vision", "HLG" or nil.
    var hdr: String?
    var title: String?
    var parts: [Part] = []

    var part: Part? { parts.first }
    var resolutionLabel: String? {
        guard let width, let height else { return videoResolution.map { $0.lowercased() == "4k" ? "4K" : $0.uppercased() == "SD" ? "SD" : "\($0)p" } }
        if width >= 3200 || height >= 1800 { return "4K" }
        if width >= 1700 || height >= 1000 { return "1080p" }
        if width >= 1200 || height >= 700 { return "720p" }
        return height >= 560 ? "576p" : "SD"
    }
    var label: String {
        var bits = [resolutionLabel, hdr, videoCodec.map(Media.codecName)].compactMap { $0 }
        if let audioCodec { bits.append(Media.codecName(audioCodec) + (audioChannels.map { " " + Stream.channelName($0) } ?? "")) }
        return bits.joined(separator: " · ")
    }
    static func codecName(_ codec: String) -> String {
        switch codec.lowercased() {
        case "h264", "avc": "H.264"
        case "hevc", "h265": "HEVC"
        case "av1": "AV1"
        case "vp9": "VP9"
        case "mpeg4", "msmpeg4v3", "xvid", "divx": "MPEG-4"
        case "mpeg2video": "MPEG-2"
        case "vc1": "VC-1"
        case "eac3": "Dolby Digital+"
        case "ac3": "Dolby Digital"
        case "truehd": "TrueHD"
        case "dca", "dts": "DTS"
        case "aac": "AAC"
        case "flac": "FLAC"
        case "opus": "Opus"
        case "mp3": "MP3"
        default: codec.uppercased()
        }
    }
}

struct Part: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var key: String
    var size: Int64?
    var container: String?
    var duration: Double?
    var file: String?
    var streams: [Stream] = []
    /// Plex: scrub pictures exist for this file.
    var hasPreviews = false
    /// Jellyfin: scrub pictures as tile sheets.
    var tiles: Tiles?

    struct Tiles: Codable, Hashable, Sendable {
        var width: Int, height: Int, columns: Int, rows: Int, count: Int
        /// Seconds between pictures.
        var interval: Double
    }
}

/// A video, audio or subtitle track as the server describes it.
struct Stream: Codable, Hashable, Sendable, Identifiable {
    enum Kind: Int, Codable, Sendable { case video = 1, audio = 2, subtitle = 3 }
    var id: String
    var kind: Kind
    /// Position in the file: what the demuxer calls it. Nil for subtitles in a file of their own.
    var index: Int?
    var codec: String?
    /// ISO 639-2 ("eng", "ger"), as both servers keep it.
    var language: String?
    var title: String?
    var displayTitle: String?
    var isDefault = false
    var isForced = false
    var isHearingImpaired = false
    var isSelected = false
    var channels: Int?
    var bitrate: Int?
    var width: Int?
    var height: Int?
    /// A subtitle file beside the video: where to get it.
    var key: String?
    var dovi: Int?
    var hdr: String?
    /// Everything else the server says about it, for the full details: profile, bit depth, colour, sample rate and so on.
    var facts: [String: String]? = nil

    var isExternal: Bool { key != nil && index == nil }
    var isText: Bool { !["pgs", "hdmv_pgs_subtitle", "dvd_subtitle", "dvdsub", "vobsub", "dvb_subtitle", "dvbsub"].contains(codec?.lowercased() ?? "") }
    /// Pictures from a DVD, which come with an index of their own.
    var isDisc: Bool { ["dvd_subtitle", "dvdsub", "vobsub"].contains(codec?.lowercased() ?? "") }
    var languageName: String { Languages.name(language) ?? title ?? displayTitle ?? L("Unknown") }
    static func channelName(_ n: Int) -> String {
        switch n { case 1: "Mono"; case 2: "Stereo"; case 6: "5.1"; case 7: "6.1"; case 8: "7.1"; default: L("\(n) ch") }
    }
    /// What the menu shows: "English · Dolby Digital 5.1", "German · Forced".
    var menuTitle: String {
        var bits = [languageName]
        switch kind {
        case .audio:
            if let codec { bits.append(Media.codecName(codec) + (channels.map { " " + Stream.channelName($0) } ?? "")) }
            if let title, !title.isEmpty, title != languageName, !bits[1...].contains(where: { title.contains($0) }) { bits.append(title) }
        case .subtitle:
            if isForced { bits.append(L("Forced")) }
            if isHearingImpaired { bits.append("SDH") }
            if let title, !title.isEmpty, title.lowercased() != languageName.lowercased(), !isForced || !title.lowercased().contains("forced") { bits.append(title) }
            if let codec, !isText { bits.append(codec.lowercased().contains("pgs") ? "PGS" : L("Picture")) }
        case .video:
            if let hdr { bits = [hdr] }
        }
        return bits.joined(separator: " · ")
    }
}

struct Library: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case movies, shows, mixed }
    var id: String
    var title: String
    var kind: Kind
}

// MARK: - Decoding JSON

/// Servers mix numbers, strings and missing fields, so everything is read leniently: one odd entry
/// never takes a whole list down.
struct PlexRecord: Decodable {
    struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ s: String) { stringValue = s }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private let c: KeyedDecodingContainer<Key>
    init(from decoder: Decoder) throws { c = try decoder.container(keyedBy: Key.self) }

    func string(_ k: String) -> String? {
        if let s = try? c.decode(String.self, forKey: Key(k)) { return s.isEmpty ? nil : s }
        if let i = try? c.decode(Int.self, forKey: Key(k)) { return String(i) }
        return nil
    }
    func number(_ k: String) -> Double? {
        (try? c.decode(Double.self, forKey: Key(k))) ?? (try? c.decode(String.self, forKey: Key(k))).flatMap(Double.init)
    }
    func int(_ k: String) -> Int? { number(k).flatMap { $0.isFinite ? Int($0.rounded()) : nil } }
    func bool(_ k: String) -> Bool { (try? c.decode(Bool.self, forKey: Key(k))) ?? (int(k) == 1) }
    func strings(_ k: String) -> [String] { (try? c.decode([String].self, forKey: Key(k))) ?? [] }
    func records(_ k: String) -> [PlexRecord] { (try? c.decode([PlexRecord].self, forKey: Key(k))) ?? [] }
    func record(_ k: String) -> PlexRecord? { try? c.decode(PlexRecord.self, forKey: Key(k)) }
    func has(_ k: String) -> Bool { c.contains(Key(k)) }
}

extension Item {
    /// What `Artwork` loads: which server, and the picture's path on it.
    func image(_ path: String?, wide: Bool = false, square: Bool = false) -> String? {
        guard let path else { return nil }
        if path.hasPrefix("http") { return path }
        return (server ?? "") + "|" + path + (wide ? "#wide" : square ? "#square" : "")
    }
    var posterImage: String? { image(poster) }
    var backdropImage: String? { image(backdrop, wide: true) }
    /// An episode's own picture, or the backdrop.
    var stillImage: String? { image(kind == .episode ? thumb ?? art : art ?? thumb, wide: true) }
    /// For an episode whose own picture is missing or blank: the show's backdrop.
    var stillFallback: String? { kind == .episode ? image(showArt ?? art, wide: true) : nil }
}
