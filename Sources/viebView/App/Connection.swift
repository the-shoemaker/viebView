import CryptoKit
import Foundation
import Network
import Observation

/// What the device is connected to.
@MainActor @Observable
final class Connection {
    static let shared = Connection()
    private(set) var isOnline = true
    /// Mobile data, or a hotspot that uses it.
    private(set) var isMobile = false
    private let monitor = NWPathMonitor()
    private var place: String?
    private var settling: Task<Void, Never>?

    private init() {
        monitor.pathUpdateHandler = { path in
            let online = path.status != .unsatisfied, mobile = path.isExpensive || path.isConstrained
            // Another Wi-Fi counts as a change too.
            let place = (path.availableInterfaces.first?.name ?? "") + path.gateways.map { "\($0)" }.sorted().joined()
            Task { @MainActor in Connection.shared.update(online, mobile, place) }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    private func update(_ online: Bool, _ mobile: Bool, _ place: String) {
        let isFirst = self.place == nil, moved = self.place != place
        guard moved || online != isOnline || mobile != isMobile else { return }
        self.place = place
        if isOnline != online { isOnline = online; if online { PictureWave.shared.again() } }
        if isMobile != mobile { isMobile = mobile }
        LibraryStore.shared.offlineChanged()
        guard !isFirst else { return }
        Throughput.shared.forget()
        // Networks take a moment to settle, and changes come in bursts.
        settling?.cancel()
        settling = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, isOnline else { return }
            NetworkFile.wakeAll()
            await LibraryStore.shared.reconnect()
            PlayerModel.shared.connectionReturned()
        }
    }
}

/// Folders for things that should survive, unlike the system's cache folder, which iOS empties when it likes.
enum Storage {
    static func folder(_ name: String, movingFrom old: URL? = nil) -> URL {
        let files = FileManager.default
        var dir = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(AppInfo.folder, isDirectory: true).appendingPathComponent(name, isDirectory: true)
        if !files.fileExists(atPath: dir.path) {
            try? files.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let old, files.fileExists(atPath: old.path) { try? files.moveItem(at: old, to: dir) }
            try? files.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        // Everything in here can be loaded again, so backups needn't carry it.
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }
    /// A short, safe file name for any key.
    static func fileName(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    static var free: Int64 {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? .max
    }
}
