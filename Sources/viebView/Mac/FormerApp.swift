import Foundation
import Security

/// Until 1.21 the Mac app went by another identifier, and settings, downloads and sign-ins lie under it. The first start under the new one takes
/// a copy of them along, once. Nothing of the old is changed or deleted: the old app would still find everything.
enum FormerApp {
    private static let id = "app.glassfin.GlassFin", mine = "ch.nsbmedia.viebview", done = "tookOver"

    /// First of all, before anything reads a setting. Only in the app itself: a test copy has an identifier of its own and starts empty.
    static func takeOver() {
        let defaults = UserDefaults.standard
        guard Bundle.main.bundleIdentifier == mine, !AppInfo.isDemo, !AppInfo.isDriven, !defaults.bool(forKey: done) else { return }
        let new = defaults.persistentDomain(forName: mine) ?? [:]
        for (key, value) in defaults.persistentDomain(forName: id) ?? [:] where new[key] == nil { defaults.set(value, forKey: key) }
        copyFolder()
        signIns()
        defaults.set(true, forKey: done)
    }

    /// Downloads, what's kept of the libraries, recognized intros. On the same disk a copy takes no space and no time.
    private static func copyFolder() {
        let files = FileManager.default, support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = support.appendingPathComponent("GlassFin"), new = support.appendingPathComponent(AppInfo.folder), half = support.appendingPathComponent(AppInfo.folder + ".part")
        guard files.fileExists(atPath: old.path) else { return }
        // Test copies use the same folder and leave empty ones behind. Those mustn't keep the downloads from coming along.
        if let all = files.enumerator(at: new, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) {
            for case let url as URL in all where (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true { return }
            try? files.removeItem(at: new)
        }
        try? files.removeItem(at: half)
        // Under its name only once it's whole: stopped halfway, the next start begins again.
        if (try? files.copyItem(at: old, to: half)) != nil { try? files.moveItem(at: half, to: new) }
    }

    /// macOS asks for the Mac's password for every single thing one app wants out of another's keychain. So they're only taken along when
    /// scripts/dev/hand-over.sh has put them all into one first; then it's asked once. Without it you sign in again.
    private static func signIns() {
        let one: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: id, kSecAttrAccount: "hand-over"]
        guard SecItemCopyMatching(one as CFDictionary, nil) == errSecSuccess else { return }
        var result: CFTypeRef?
        guard SecItemCopyMatching(one.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let all = try? JSONDecoder().decode([String: String].self, from: data) else { return }
        for (account, value) in all where Keychain.read(account) == nil { Keychain.write(value, account) }
    }
}
