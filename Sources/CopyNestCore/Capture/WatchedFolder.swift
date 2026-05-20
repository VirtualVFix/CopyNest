import Foundation

public struct WatchedFolder: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var displayName: String
    public var bookmarkData: Data
    public var isSystemDefault: Bool

    public init(id: UUID = UUID(), displayName: String, bookmarkData: Data, isSystemDefault: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.bookmarkData = bookmarkData
        self.isSystemDefault = isSystemDefault
    }
}
