import Foundation

/// What went wrong while playing, kept on this device only: most of it passes before anyone can read it off the screen.
/// Reasons and times, never an address or a sign-in.
@MainActor enum Troubles {
    private static let file = Storage.folder(AppInfo.isDemo ? "Demo-Logs" : "Logs").appendingPathComponent("playback.log")
    static func note(_ what: String, _ player: PlayerModel) {
        let mode = switch player.mode { case .direct: "original"; case .converted(let rung): rung.copies ? "repackaged" : "converted \(rung.kbps)" }
        let line = "\(Date().formatted(.iso8601)) \(AppInfo.isDriven ? "test " : "")item \(player.item?.ratingKey ?? "-") at \(Int(player.time)) \(mode) · \(what)\n"
        if AppInfo.isDriven { print("TROUBLE", line, terminator: "") }
        let file = file
        Task.detached(priority: .utility) {
            var kept = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n").suffix(300).map(String.init)
            kept.append(line.trimmingCharacters(in: .newlines))
            try? (kept.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
