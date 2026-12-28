import Foundation

/// What the desktop widget shows. The app writes it whenever the headphones' state changes and
/// the sandboxed widget extension reads it (it has a read-only exception for this folder).
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public struct Level: Codable, Equatable, Sendable {
        public var percent: Int
        public var isCharging: Bool
        public init(percent: Int, isCharging: Bool) {
            self.percent = percent
            self.isCharging = isCharging
        }
    }

    public var deviceName: String
    public var isConnected: Bool
    public var isHeadphones: Bool
    public var left: Level?
    public var right: Level?
    public var caseLevel: Level?
    /// `AmbientSoundMode.rawValue`, nil when the model has no sound modes.
    public var ambientMode: UInt8?
    public var availableModes: [UInt8]
    public var equalizerName: String?
    /// Only built-in EQ names are translated. Older snapshots lack this distinction.
    public var equalizerNameIsKey: Bool?
    public var updated: Date

    public init(deviceName: String, isConnected: Bool, isHeadphones: Bool, left: Level?, right: Level?, caseLevel: Level?,
                ambientMode: UInt8?, availableModes: [UInt8], equalizerName: String?, updated: Date, equalizerNameIsKey: Bool? = nil) {
        self.deviceName = deviceName
        self.isConnected = isConnected
        self.isHeadphones = isHeadphones
        self.left = left
        self.right = right
        self.caseLevel = caseLevel
        self.ambientMode = ambientMode
        self.availableModes = availableModes
        self.equalizerName = equalizerName
        self.updated = updated
        self.equalizerNameIsKey = equalizerNameIsKey
    }

    public static let placeholder = WidgetSnapshot(
        deviceName: "soundcore R60i NC", isConnected: true, isHeadphones: false,
        left: Level(percent: 90, isCharging: false), right: Level(percent: 80, isCharging: false),
        caseLevel: Level(percent: 60, isCharging: true), ambientMode: 0, availableModes: [0, 1, 2],
        equalizerName: "Acoustic", updated: .now, equalizerNameIsKey: true)

    /// Compares all fields except `updated`.
    public func contentEquals(_ other: WidgetSnapshot) -> Bool {
        isConnected == other.isConnected &&
        isHeadphones == other.isHeadphones &&
        ambientMode == other.ambientMode &&
        left == other.left &&
        right == other.right &&
        caseLevel == other.caseLevel &&
        availableModes == other.availableModes &&
        equalizerName == other.equalizerName &&
        equalizerNameIsKey == other.equalizerNameIsKey &&
        deviceName == other.deviceName
    }

    /// `~/Library/Application Support/Kyomei/widget.json` in the user's real home, which
    /// is also correct from inside the widget's sandbox container.
    public static let fileURL: URL = {
        let home = realHomeDirectory() ?? NSHomeDirectory()
        return URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Application Support/\(Brand.asciiName)/widget.json")
    }()

    private static func realHomeDirectory() -> String? {
        let uid = getuid()
        let suggested = sysconf(_SC_GETPW_R_SIZE_MAX)
        var bufSize = suggested > 0 ? Int(suggested) : 4096
        while bufSize <= 65_536 {
            var pwd = passwd()
            var result: UnsafeMutablePointer<passwd>?
            var buffer = [CChar](repeating: 0, count: bufSize)
            let outcome: (rc: Int32, path: String?) = buffer.withUnsafeMutableBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return (ENOMEM, nil) }
                let rc = getpwuid_r(uid, &pwd, base, bufSize, &result)
                guard rc == 0, result != nil, let dir = pwd.pw_dir else { return (rc, nil) }
                return (0, String(cString: dir))
            }
            if outcome.rc == 0 { return outcome.path }
            if outcome.rc != ERANGE { return nil }
            bufSize *= 2
        }
        return nil
    }

    public static func load() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }

    public func save() throws {
        let url = Self.fileURL
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(self)
        do {
            try data.write(to: url, options: .atomic)
        } catch where Self.isMissingDirectoryError(error) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    }

    private static func isMissingDirectoryError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == CocoaError.fileNoSuchFile.rawValue {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(ENOENT) {
            return true
        }
        return false
    }

    private static let cachedAmbientURLs: [URL] = (0...2).map {
        URL(string: "\(Brand.urlScheme)://ambient/\($0)")!
    }

    /// URL the widget opens to switch sound mode through the app.
    public static func ambientURL(_ mode: UInt8) -> URL {
        if Int(mode) < cachedAmbientURLs.count { return cachedAmbientURLs[Int(mode)] }
        return URL(string: "\(Brand.urlScheme)://ambient/\(mode)")!
    }
    public static let openURL = URL(string: "\(Brand.urlScheme)://open")!
}
