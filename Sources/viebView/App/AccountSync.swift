import CryptoKit
import SwiftUI

/// The accounts you've added, on all your devices: other people who watch here, accounts whose films are together with yours, and Seerr.
/// They're kept beside the settings, with your first account on its server, but locked: whoever can look into the server or its logs sees nothing.
/// A new device can't open them by itself. It shows a code, and a device that can already open them hands it the key once you allow it.
@MainActor @Observable final class AccountSync {
    static let shared = AccountSync()

    struct Account: Codable, Equatable, Identifiable {
        enum Role: String, Codable { case person, together, requests }
        var id: String
        var role: Role
        var name: String
        var picture: URL?
        /// Plex: the sign-in. Jellyfin: the server with the sign-in. Seerr: how it was linked.
        var token: String?
        var server: MediaServer?
        var requests: String?
        /// Removed on all devices.
        var gone = false
        var opens: Bool { !gone && (token != nil || server != nil || requests != nil) }
    }
    /// Another device that would like the accounts.
    struct Asker: Equatable, Identifiable { let id: String, name: String, code: String, key: Data }
    enum State: Equatable { case none, waiting(code: String), refused, open }

    private(set) var state = State.none
    private(set) var askers: [Asker] = []

    /// Nobody is waiting for anybody.
    var isSettled: Bool { if case .waiting = state { return false }; return askers.isEmpty }

    // MARK: What this device remembers

    private let defaults = UserDefaults.standard
    /// All of it belongs to the first person here.
    private func place(_ name: String) -> String { Whose.key(name, of: "") }
    private func list(_ name: String) -> Set<String> { Set(defaults.stringArray(forKey: place(name)) ?? []) }
    private func keep(_ list: Set<String>, _ name: String) { defaults.set(list.isEmpty ? nil : list.sorted(), forKey: place(name)) }
    /// Here and in the vault; removed here only; to be removed everywhere.
    private var known: Set<String> { get { list("syncKnown") } set { keep(newValue, "syncKnown") } }
    private var declined: Set<String> { get { list("syncDeclined") } set { keep(newValue, "syncDeclined") } }
    private var leaving: Set<String> { get { list("syncLeaving") } set { keep(newValue, "syncLeaving") } }
    /// Devices answered here, with the very key they asked with.
    private var answers: [String: String] { get { defaults.dictionary(forKey: place("syncAnswers")) as? [String: String] ?? [:] } set { defaults.set(newValue, forKey: place("syncAnswers")) } }
    /// The Seerr link that was last the same here and there.
    private var agreed: String { get { defaults.string(forKey: place("syncLink")) ?? "" } set { if newValue != agreed { defaults.set(newValue, forKey: place("syncLink")) } } }
    private static func digest(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(9).map { String(format: "%02x", $0) }.joined() }
    private var device: String {
        if let id = defaults.string(forKey: place("syncDevice")) { return id }
        let new = String(UUID().uuidString.lowercased().prefix(12))
        defaults.set(new, forKey: place("syncDevice"))
        return new
    }
    /// The demo has no business in the Keychain.
    private func secret(_ name: String) -> String? { AppInfo.isDemo ? defaults.string(forKey: place(name)) : Keychain.read(place(name)) }
    private func keep(secret: String?, _ name: String) { if AppInfo.isDemo { defaults.set(secret, forKey: place(name)) } else { Keychain.write(secret, place(name)) } }

    /// This device's own, only for being handed the other one.
    private func own() -> Curve25519.KeyAgreement.PrivateKey {
        if let kept = secret("syncOwn").flatMap({ Data(base64Encoded: $0) }), let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: kept) { return key }
        let new = Curve25519.KeyAgreement.PrivateKey()
        keep(secret: new.rawRepresentation.base64EncodedString(), "syncOwn")
        return new
    }
    /// What opens the vault with this number.
    private func key(_ vault: String) -> SymmetricKey? {
        guard let kept = secret("syncKey"), kept.hasPrefix(vault + ":"), let data = Data(base64Encoded: String(kept.dropFirst(vault.count + 1))) else { return nil }
        return SymmetricKey(data: data)
    }
    private func keep(_ key: SymmetricKey, _ vault: String) { keep(secret: vault + ":" + key.withUnsafeBytes { Data($0) }.base64EncodedString(), "syncKey") }

    // MARK: Exchanging

    /// What came of one look: what to add and remove here, once the server has kept the rest.
    struct Outcome { var gives = false; var comes: [Account] = []; var goes: [String] = [] }

    /// Reads and changes what's on the server, as far as it's about accounts. `mine`: what's signed in here.
    func exchange(_ theirs: inout [String: SettingsSync.Entry], mine: [Account]) -> Outcome {
        var out = Outcome()
        let me = device, at = Date().timeIntervalSince1970
        func table(_ name: String) -> [String: Any]? { theirs[name]?.value as? [String: Any] }
        func put(_ name: String, _ value: [String: Any]?) { theirs[name] = value.map { SettingsSync.Entry(at: at, value: $0) }; out.gives = true }

        var vault = table("vault")?["id"] as? String
        var all: [Account] = []
        if let id = vault, let sealed = table("vault")?["b"] as? Data {
            if key(id) == nil, let answer = table("key." + me) {
                if answer["no"] != nil { set(.refused, []); return out }
                if let key = Self.unwrap(answer, with: own(), vault: id) { keep(key, id) }
                put("key." + me, nil); put("device." + me, nil)
            }
            guard let key = key(id), let opened = Self.open(sealed, key, id) else {
                let mine = own().publicKey.rawRepresentation
                if table("device." + me)?["k"] as? Data != mine { put("device." + me, ["n": Self.deviceName, "k": mine]) }
                set(.waiting(code: Self.code(mine, id)), [])
                return out
            }
            all = opened
            for i in all.indices where all[i].requests.map(Seerr.isTest) == true { all[i].requests = nil }
        } else { vault = nil }

        let before = all
        for i in all.indices where leaving.contains(all[i].id) && !all[i].gone { all[i] = Account(id: all[i].id, role: all[i].role, name: "", gone: true) }
        let gone = Set(all.filter(\.gone).map(\.id))
        for account in mine {
            guard let i = all.firstIndex(where: { $0.id == account.id }) else { all.append(account); continue }
            if all[i].gone {
                // Removed on another device; unless it was signed in here again since.
                if known.contains(account.id) { out.goes.append(account.id) } else { all[i] = account }
            } else if !all[i].opens { all[i] = account }
            else if account.role == .requests, let mine = account.requests, let theirs = all[i].requests.map(Seerr.tidied), mine != theirs {
                // Linked anew, here or on another device: the new one counts. Each linked by itself from the start: each keeps its own.
                if Self.digest(theirs) == agreed { all[i] = account } else if Self.digest(mine) == agreed { out.comes.append(all[i]) }
            }
        }
        let here = Set(mine.map(\.id))
        declined.subtract(here)
        if let now = all.first(where: { $0.role == .requests && $0.opens })?.requests.map(Seerr.tidied), out.comes.contains(where: { $0.role == .requests }) || !here.contains("requests") || mine.contains(where: { $0.requests == now }) { agreed = Self.digest(now) }
        out.comes += all.filter { $0.opens && !here.contains($0.id) && !declined.contains($0.id) && !leaving.contains($0.id) }
        known = here.intersection(all.filter(\.opens).map(\.id)).union(known.intersection(gone))
        // Nothing to share, nothing to keep.
        guard !all.isEmpty else { set(.none, []); return out }

        let id = vault ?? String(UUID().uuidString.lowercased().prefix(12))
        let key = key(id) ?? { let new = SymmetricKey(size: .bits256); keep(new, id); return new }()
        if vault == nil || all != before {
            guard let sealed = Self.seal(all, key, id) else { return out }
            put("vault", ["id": id, "b": sealed])
        }
        // Who else would like to have them.
        if theirs["device." + me] != nil { put("device." + me, nil) }
        var asking: [Asker] = []
        for name in theirs.keys.sorted() where name.hasPrefix("device.") {
            let other = String(name.dropFirst(7))
            guard let ask = table(name), let theirKey = ask["k"] as? Data, theirKey.count == 32 else { continue }
            switch answers[other] {
            case "yes " + theirKey.base64EncodedString():
                if let wrapped = Self.wrap(key, for: theirKey, vault: id) { put("key." + other, wrapped); put(name, nil) }
            case "no " + theirKey.base64EncodedString(): put("key." + other, ["no": true]); put(name, nil)
            default: asking.append(Asker(id: other, name: String((ask["n"] as? String ?? L("A device")).prefix(40)), code: Self.code(theirKey, id), key: theirKey))
            }
        }
        set(.open, asking)
        return out
    }
    /// The server has it all.
    func kept() { if !leaving.isEmpty { leaving = [] } }

    private func set(_ new: State, _ asking: [Asker]) {
        if state != new || askers != asking { withAnimation(.smooth(duration: 0.3)) { state = new; askers = asking } }
        // Asked once by itself; after that it's in Settings › Accounts. Not over a film.
        guard let one = asking.first(where: { !shown.contains($0.code) }), !PlayerModel.shared.isOpen, Navigator.shared.prompt == nil, !AppInfo.isDriven else { return }
        shown.insert(one.code)
        Navigator.shared.prompt = .ask(question(one))
    }
    @ObservationIgnored private var shown: Set<String> = []
    func question(_ one: Asker) -> Question {
        shown.insert(one.code)
        return Question(title: "Use your accounts on “\(one.name)” too?", message: "Only allow this if it’s your own device and it shows the code \(one.code) right now.", verb: "Allow", destroys: false) { self.answer(one, true) }
    }

    func answer(_ one: Asker, _ yes: Bool) {
        answers[one.id] = (yes ? "yes " : "no ") + one.key.base64EncodedString()
        withAnimation(.smooth(duration: 0.3)) { askers.removeAll { $0.id == one.id } }
        SettingsSync.shared.now()
    }
    /// After a no: with a new key, so it's a new question.
    func askAgain() { keep(secret: nil, "syncOwn"); startOver = .asking; SettingsSync.shared.now() }
    /// No other device left that could open it: what's kept is thrown away, and starts again with what's signed in here.
    func beginAnew() { startOver = .vault; SettingsSync.shared.now() }
    private enum Over { case asking, vault }
    @ObservationIgnored private var startOver: Over?
    /// Before a look at what's on the server.
    func prepare(_ theirs: inout [String: SettingsSync.Entry]) -> Bool {
        guard let what = startOver else { return false }
        startOver = nil
        theirs["key." + device] = nil; theirs["device." + device] = nil
        if what == .vault {
            for name in theirs.keys where name == "vault" || name.hasPrefix("key.") { theirs[name] = nil }
            state = .none
        }
        return true
    }

    // MARK: Removing

    func isShared(_ id: String) -> Bool { SettingsSync.shared.isOn && state == .open && known.contains(id) }
    /// It's being removed here. True if other devices go on using the same sign-in, so the server mustn't be told to end it.
    @discardableResult func letGo(_ id: String, everywhere: Bool = false) -> Bool {
        guard known.contains(id) else { return false }
        known.remove(id)
        if everywhere { leaving.insert(id) } else { declined.insert(id) }
        return !everywhere
    }

    /// Removed for all, from another device: nothing to remember.
    func forget(_ id: String) { known.remove(id) }

    // MARK: Locks

    private static func seal(_ all: [Account], _ key: SymmetricKey, _ vault: String) -> Data? {
        guard let plain = try? JSONEncoder().encode(all), let packed = try? (plain as NSData).compressed(using: .lzfse) as Data else { return nil }
        return try? ChaChaPoly.seal(packed, using: key, authenticating: Data(vault.utf8)).combined
    }
    private static func open(_ sealed: Data, _ key: SymmetricKey, _ vault: String) -> [Account]? {
        guard let box = try? ChaChaPoly.SealedBox(combined: sealed), let packed = try? ChaChaPoly.open(box, using: key, authenticating: Data(vault.utf8)),
              let plain = try? (packed as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return try? JSONDecoder().decode([Account].self, from: plain)
    }
    private static func between(_ secret: SharedSecret, _ asker: Data, _ giver: Data, _ vault: String) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(vault.utf8), sharedInfo: Data("GlassFin accounts".utf8) + asker + giver, outputByteCount: 32)
    }
    private static func wrap(_ key: SymmetricKey, for asker: Data, vault: String) -> [String: Any]? {
        let once = Curve25519.KeyAgreement.PrivateKey(), mine = once.publicKey.rawRepresentation
        guard let their = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: asker), let secret = try? once.sharedSecretFromKeyAgreement(with: their),
              let box = try? ChaChaPoly.seal(key.withUnsafeBytes { Data($0) }, using: between(secret, asker, mine, vault)).combined else { return nil }
        return ["e": mine, "b": box]
    }
    private static func unwrap(_ answer: [String: Any], with own: Curve25519.KeyAgreement.PrivateKey, vault: String) -> SymmetricKey? {
        guard let giver = answer["e"] as? Data, let sealed = answer["b"] as? Data, let their = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: giver),
              let secret = try? own.sharedSecretFromKeyAgreement(with: their), let box = try? ChaChaPoly.SealedBox(combined: sealed),
              let data = try? ChaChaPoly.open(box, using: between(secret, own.publicKey.rawRepresentation, giver, vault)) else { return nil }
        return SymmetricKey(data: data)
    }
    /// The same six digits on both devices, or somebody else is asking.
    private static func code(_ key: Data, _ vault: String) -> String {
        let number = SHA256.hash(data: key + Data(vault.utf8)).prefix(4).reduce(0) { $0 << 8 | Int($1) } % 1_000_000
        let text = String(format: "%06d", number)
        return text.prefix(3) + " " + text.suffix(3)
    }
    private static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? Platform.device
        #else
        Platform.device
        #endif
    }
}
