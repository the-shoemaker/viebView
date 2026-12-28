import Foundation

/// Language codes as servers and files write them ("ger", "deu", "de", "de-CH", "German"), made comparable.
enum Languages {
    /// The bibliographic ISO 639-2 codes that differ from the terminological ones Foundation knows.
    private static let bibliographic = ["ger": "deu", "fre": "fra", "chi": "zho", "dut": "nld", "cze": "ces", "gre": "ell", "per": "fas", "rum": "ron", "slo": "slk",
                                        "wel": "cym", "ice": "isl", "mac": "mkd", "may": "msa", "arm": "hye", "geo": "kat", "baq": "eus", "alb": "sqi", "bur": "mya", "tib": "bod",
                                        "scc": "srp", "scr": "hrv"]
    private static let names: [String: String] = {
        var found: [String: String] = [:]
        for code in Locale.LanguageCode.isoLanguageCodes {
            if let name = Locale(identifier: "en").localizedString(forLanguageCode: code.identifier) { found[name.lowercased()] = code.identifier }
        }
        return found
    }()

    /// Two letters where there are two ("de"), otherwise three. Nil for "und", "unknown" and the like.
    static func canonical(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !text.isEmpty else { return nil }
        if ["und", "unk", "unknown", "mis", "mul", "zxx", "xx", "none", "qaa"].contains(text) { return nil }
        if let named = names[text] { text = named }
        text = String(text.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? Substring(text))
        if let t = bibliographic[text] { text = t }
        let language = Locale.Language(identifier: text)
        if let short = language.languageCode?.identifier(.alpha2) { return short }
        return language.languageCode?.identifier ?? text
    }

    static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a = canonical(a), let b = canonical(b) else { return false }
        return a == b
    }

    /// In the language of the Mac: "German", "Deutsch".
    static func name(_ raw: String?) -> String? {
        guard let code = canonical(raw) else { return nil }
        return Locale.current.localizedString(forLanguageCode: code).map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }

    /// Three letters, for servers that want them.
    static func code(_ raw: String?) -> String? {
        guard let code = canonical(raw) else { return nil }
        return Locale.Language(identifier: code).languageCode?.identifier(.alpha3) ?? code
    }

    /// The languages people pick from in the settings, by name.
    static var choices: [String] {
        let common = ["en", "de", "fr", "es", "it", "pt", "nl", "sv", "da", "no", "fi", "pl", "cs", "hu", "ro", "el", "tr", "ru", "uk", "ar", "he", "hi", "ja", "ko", "zh", "th", "vi", "id"]
        return common.sorted { (name($0) ?? $0).localizedStandardCompare(name($1) ?? $1) == .orderedAscending }
    }

    /// Where a film comes from says which language it was made in, most of the time.
    static func original(countries: [String]) -> String? {
        let map = ["united states": "en", "usa": "en", "united states of america": "en", "united kingdom": "en", "uk": "en", "canada": "en", "australia": "en", "ireland": "en", "new zealand": "en",
                   "germany": "de", "austria": "de", "switzerland": "de", "france": "fr", "belgium": "fr", "spain": "es", "mexico": "es", "argentina": "es", "italy": "it", "japan": "ja",
                   "south korea": "ko", "korea": "ko", "china": "zh", "hong kong": "zh", "taiwan": "zh", "india": "hi", "sweden": "sv", "denmark": "da", "norway": "no", "finland": "fi",
                   "netherlands": "nl", "poland": "pl", "russia": "ru", "brazil": "pt", "portugal": "pt", "turkey": "tr", "iran": "fa", "thailand": "th", "czech republic": "cs", "czechia": "cs",
                   "hungary": "hu", "greece": "el", "israel": "he", "ukraine": "uk", "romania": "ro", "iceland": "is"]
        return countries.lazy.compactMap { map[$0.lowercased()] }.first
    }
}

/// Which languages you understand, and what that means for audio and subtitles.
struct LanguagePrefs: Codable, Equatable, Sendable {
    enum Subtitles: String, Codable, CaseIterable, Sendable, Identifiable {
        /// When the audio is in a language you don't understand, and forced ones (signs, foreign lines) otherwise.
        case smart
        /// Always, in your main language if there are any.
        case always
        case forcedOnly
        case off
        var id: String { rawValue }
        var title: String {
            switch self {
            case .smart: L("When Audio Isn’t Understood")
            case .always: L("Always")
            case .forcedOnly: L("Only Foreign Parts")
            case .off: L("Never")
            }
        }
    }
    enum Audio: String, Codable, CaseIterable, Sendable, Identifiable {
        /// The original, if you understand it; otherwise your languages in order.
        case original
        /// Your languages in order, even if that's a dub.
        case mine
        var id: String { rawValue }
        var title: String { self == .original ? L("Original If Understood") : L("Preferred Language") }
    }

    /// In order: the first is your main language.
    var spoken: [String]
    var audio = Audio.original
    var subtitles = Subtitles.smart
    var preferSDH = false

    static var standard: LanguagePrefs {
        let main = Languages.canonical(Locale.preferredLanguages.first) ?? "en"
        var spoken = Locale.preferredLanguages.compactMap(Languages.canonical)
        if spoken.isEmpty { spoken = [main] }
        return LanguagePrefs(spoken: Array(NSOrderedSet(array: spoken)) as? [String] ?? [main])
    }

    static var current: LanguagePrefs {
        get { UserDefaults.standard.data(forKey: Whose.key("languages")).flatMap { try? JSONDecoder().decode(LanguagePrefs.self, from: $0) } ?? standard }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Whose.key("languages")) }
    }

    func rank(_ language: String?) -> Int? {
        guard let code = Languages.canonical(language) else { return nil }
        return spoken.firstIndex(of: code)
    }
    func understands(_ language: String?) -> Bool { rank(language) != nil }
}

/// What someone chose by hand in a show, kept for its next episodes.
struct TrackMemory: Codable, Equatable, Sendable {
    var audio: String?
    /// Nil: no subtitles were wanted.
    var subtitle: String?
    var forced = false
    var sdh = false

    private static var key: String { Whose.key("showTracks") }
    static func recall(_ show: String?) -> TrackMemory? {
        guard let show, let all = UserDefaults.standard.dictionary(forKey: key) as? [String: Data], let data = all[show] else { return nil }
        return try? JSONDecoder().decode(TrackMemory.self, from: data)
    }
    static func keep(_ memory: TrackMemory, for show: String?) {
        guard let show, let data = try? JSONEncoder().encode(memory) else { return }
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
        all[show] = data
        UserDefaults.standard.set(all, forKey: key)
    }
}

/// Picks audio and subtitles for a file.
enum TrackChoice {
    static func pick(_ streams: [Stream], countries: [String], prefs: LanguagePrefs, memory: TrackMemory?, canShow: (Stream) -> Bool = { _ in true }) -> (audio: Stream?, subtitle: Stream?) {
        let audios = streams.filter { $0.kind == .audio }
        let subs = streams.filter { $0.kind == .subtitle && canShow($0) }
        let audio = pickAudio(audios, countries: countries, prefs: prefs, memory: memory)
        let subtitle = pickSubtitle(subs, audio: audio, prefs: prefs, memory: memory)
        return (audio, subtitle)
    }

    static func pickAudio(_ audios: [Stream], countries: [String], prefs: LanguagePrefs, memory: TrackMemory?) -> Stream? {
        guard !audios.isEmpty else { return nil }
        func best(_ list: [Stream]) -> Stream? {
            // Commentary tracks are never the one you want by default.
            let plain = list.filter { !($0.title ?? "").lowercased().contains("comment") }
            let pool = plain.isEmpty ? list : plain
            return pool.max { a, b in
                (a.isDefault ? 1 : 0, a.channels ?? 2, -(audios.firstIndex(of: a) ?? 0)) < (b.isDefault ? 1 : 0, b.channels ?? 2, -(audios.firstIndex(of: b) ?? 0))
            }
        }
        if let wanted = memory?.audio, let found = best(audios.filter { Languages.same($0.language, wanted) }) { return found }
        if prefs.audio == .original {
            let original = Languages.original(countries: countries) ?? Languages.canonical(audios.first?.language)
            if let original, prefs.understands(original), let found = best(audios.filter { Languages.same($0.language, original) }) { return found }
        }
        for language in prefs.spoken {
            if let found = best(audios.filter { Languages.same($0.language, language) }) { return found }
        }
        return audios.first { $0.isDefault } ?? best(audios)
    }

    static func pickSubtitle(_ subs: [Stream], audio: Stream?, prefs: LanguagePrefs, memory: TrackMemory?) -> Stream? {
        guard !subs.isEmpty else { return nil }
        func best(_ list: [Stream], forced: Bool) -> Stream? {
            let fitting = list.filter { $0.isForced == forced }
            let pool = fitting.isEmpty && !forced ? list.filter { !$0.isForced } : fitting
            return pool.max { a, b in
                let sa = a.isHearingImpaired == prefs.preferSDH ? 1 : 0, sb = b.isHearingImpaired == prefs.preferSDH ? 1 : 0
                return (sa, a.isText ? 1 : 0, a.isDefault ? 1 : 0, -(subs.firstIndex(of: a) ?? 0)) < (sb, b.isText ? 1 : 0, b.isDefault ? 1 : 0, -(subs.firstIndex(of: b) ?? 0))
            }
        }
        func inMine(forced: Bool) -> Stream? {
            for language in prefs.spoken { if let found = best(subs.filter { Languages.same($0.language, language) }, forced: forced) { return found } }
            return nil
        }
        // Forced subtitles carry what's foreign in the film; they come in the audio's language.
        func forced() -> Stream? {
            if let audio, let found = best(subs.filter { Languages.same($0.language, audio.language) }, forced: true) { return found }
            return inMine(forced: true)
        }
        if let memory {
            guard let wanted = memory.subtitle else { return memory.forced ? forced() : nil }
            let same = subs.filter { Languages.same($0.language, wanted) }
            if let found = best(same, forced: memory.forced) { return found }
        }
        let understood = audio == nil || prefs.understands(audio?.language) || Languages.canonical(audio?.language) == nil
        switch prefs.subtitles {
        case .off: return nil
        case .forcedOnly: return forced()
        case .always: return inMine(forced: false) ?? forced()
        case .smart: return understood ? forced() : inMine(forced: false) ?? forced()
        }
    }
}
