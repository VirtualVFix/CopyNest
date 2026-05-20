import Foundation

public struct AppSettings: Codable, Hashable, Sendable {
    public var maxItems: Int
    public var maxImageBytes: Int
    public var maxInlineTextBytes: Int
    public var autoPasteEnabled: Bool
    public var requireTouchIDOnOpen: Bool
    public var requireTouchIDForCredentials: Bool
    public var maskWhileRecording: Bool
    public var idleLockSeconds: Int
    public var categoryTTLs: [PrimaryType: TTLOption]
    public var deniedBundleIDs: Set<String>
    public var syncEnabled: Bool
    public var syncedCategories: Set<PrimaryType>
    public var pollingIdleHz: Double
    public var pollingBoostHz: Double
    public var pollingBoostSeconds: TimeInterval
    public var screenshotAutoCaptureEnabled: Bool
    public var watchedFolders: [WatchedFolder]

    public static let defaultDeniedBundleIDs: Set<String> = [
        "com.agilebits.onepassword7",
        "com.agilebits.onepassword-osx-helper",
        "com.bitwarden.desktop",
        "com.dashlane.dashlanephonefinal",
        "org.keepassxc.keepassxc",
        "com.apple.Passwords"
    ]

    public static let `default` = AppSettings(
        maxItems: 25,
        maxImageBytes: 10 * 1024 * 1024,
        maxInlineTextBytes: 4 * 1024 * 1024,
        autoPasteEnabled: true,
        requireTouchIDOnOpen: false,
        requireTouchIDForCredentials: true,
        maskWhileRecording: true,
        idleLockSeconds: 300,
        categoryTTLs: [
            .text: .days(7),
            .link: .days(30),
            .image: .hours(24),
            .code: .days(7),
            .credential: .seconds(60),
            .color: .forever,
            .file: .days(30),
            .other: .days(7)
        ],
        deniedBundleIDs: defaultDeniedBundleIDs,
        syncEnabled: false,
        syncedCategories: [.text, .link, .image, .code, .color],
        pollingIdleHz: 1.0,
        pollingBoostHz: 4.0,
        pollingBoostSeconds: 5.0,
        screenshotAutoCaptureEnabled: false,
        watchedFolders: []
    )
}

public enum TTLOption: Codable, Hashable, Sendable {
    case seconds(Int)
    case minutes(Int)
    case hours(Int)
    case days(Int)
    case forever

    public func ttl() -> TimeInterval? {
        switch self {
        case .seconds(let s): return TimeInterval(s)
        case .minutes(let m): return TimeInterval(m * 60)
        case .hours(let h): return TimeInterval(h * 3600)
        case .days(let d): return TimeInterval(d * 86400)
        case .forever: return nil
        }
    }
}
