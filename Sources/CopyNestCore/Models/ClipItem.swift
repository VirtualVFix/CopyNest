// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct ClipItem: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var contentRefs: [ContentRef]
    public var primaryType: PrimaryType
    public var sourceBundleID: String?
    public var sourceAppName: String?
    public var sourceDevice: SourceDevice
    public let capturedAt: Date
    public var expiresAt: Date?
    public var pinned: Bool
    public var redacted: Bool
    public var byteSize: Int
    public let contentHash: Data
    public var classifierLabels: Set<ClassifierLabel>
    public var encryption: EncryptionMetadata
    public var cloudSyncState: CloudSyncState
    /// A display name for image/file clips: the original filename for a watched-folder
    /// screenshot, or a synthesized "Image.<ext>" for a clipboard image. nil for text and
    /// anything without a meaningful name. Plaintext metadata, like `sourceAppName`; never
    /// clipboard content.
    public var fileName: String?
    /// feature-17: the plain-text clip's character count (not byte count), written at capture
    /// from the decoded `utf8PlainText` representation. nil for a clip with no plain-text rep
    /// (image-only) or an older row captured before this field existed. Plaintext metadata (like
    /// `byteSize`), used only to size a masked row's hidden-length render; never itself secret.
    public var charCount: Int?
    /// feature-17 (2026-07-05 revision): stored partial-identification fragments, written at
    /// capture ONLY for a secret-shaped row under a non-hideAll style (`SecretMaskPolicy.
    /// storedFragments`). nil/nil for a non-secret row, a hideAll style, an image-only clip, or a
    /// row whose length fails the short-secret guard. Plaintext characters of the secret at rest
    /// (accepted trade-off until SQLCipher, feature-10); NEVER an empty string, only nil.
    public var maskHead: String?
    public var maskTail: String?

    public init(
        id: UUID = UUID(),
        contentRefs: [ContentRef],
        primaryType: PrimaryType,
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        sourceDevice: SourceDevice = .thisMac,
        capturedAt: Date = Date(),
        expiresAt: Date? = nil,
        pinned: Bool = false,
        redacted: Bool = false,
        byteSize: Int,
        contentHash: Data,
        classifierLabels: Set<ClassifierLabel> = [],
        encryption: EncryptionMetadata,
        cloudSyncState: CloudSyncState = .local,
        fileName: String? = nil,
        charCount: Int? = nil,
        maskHead: String? = nil,
        maskTail: String? = nil
    ) {
        self.id = id
        self.contentRefs = contentRefs
        self.primaryType = primaryType
        self.sourceBundleID = sourceBundleID
        self.sourceAppName = sourceAppName
        self.sourceDevice = sourceDevice
        self.capturedAt = capturedAt
        self.expiresAt = expiresAt
        self.pinned = pinned
        self.redacted = redacted
        self.byteSize = byteSize
        self.contentHash = contentHash
        self.classifierLabels = classifierLabels
        self.encryption = encryption
        self.cloudSyncState = cloudSyncState
        self.fileName = fileName
        self.charCount = charCount
        self.maskHead = maskHead
        self.maskTail = maskTail
    }
}

public enum PrimaryType: String, Codable, Hashable, Sendable, CaseIterable {
    case text
    case link
    case image
    case file
    case color
    case code
    case credential
    case personalInfo   // a name / phone / postal address (feature-08); tag-only, user-set TTL
    case other
}

public enum SourceDevice: String, Codable, Hashable, Sendable {
    case thisMac
    case otherMac
    case iPhone
    case iPad
    case handoff = "Handoff"
}

public enum CloudSyncState: String, Codable, Hashable, Sendable {
    case local
    case syncing
    case synced
    case conflict
}

public struct ContentRef: Hashable, Sendable {
    public enum Storage: Hashable, Sendable {
        case inline(Data)
        case blob(URL)
    }

    public let uti: String
    public let storage: Storage
    public let byteSize: Int

    public init(uti: String, storage: Storage, byteSize: Int) {
        self.uti = uti
        self.storage = storage
        self.byteSize = byteSize
    }
}

/// Item-level encryption metadata. Per-payload `nonce`/`tag` are not stored here.
/// They live on each row in the `payloads` table since every ContentRef is sealed
/// independently. This records only the master key the item's payloads were sealed with.
public struct EncryptionMetadata: Hashable, Sendable, Codable {
    public let keyID: UUID

    public init(keyID: UUID) {
        self.keyID = keyID
    }
}
