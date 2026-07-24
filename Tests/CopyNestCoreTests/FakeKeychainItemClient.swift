// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// Test infrastructure for fix-20 (master key store hardening), section E.
//
// This is the in-memory fake Keychain client the plan's H test list runs against: a two-domain dict
// with a scriptable per-operation status queue and an operation log. It lets every factory-precedence,
// creation-race, corrupt-item, and data-protection-migration behavior become a deterministic unit test
// with no dependency on the host's hardware, signing state, or real keychain contents.
//
// It references the production API fix-20 section E/D/A introduces but has not built yet, so until the
// green step lands that API this file (and every test that uses it) fails to COMPILE — the recorded
// red for those cases. The shapes pinned here (green finalizes exact signatures in G step 2):
//
//   enum KeychainDomain { case dataProtection, legacyFile }          // E
//   struct ItemCoordinates { let service: String; let account: String }  // E
//   struct KeyItemRecord { let value: Data; let generic: Data }       // E (value bytes + keyID bytes)
//   enum ItemPresence { case present, absent, error(OSStatus) }       // E
//   enum KeychainClientError: Error { case status(OSStatus) }         // E (client throws OSStatus-carrying)
//   protocol KeychainItemClient { fetch / presence / add / delete }   // E
//   MasterKeyStoreFactory.make(client:probe:wrap:)                    // A (committed-state precedence)
//   MasterKeyStoreFactory.wrappedCoordinates / .rawCoordinates        // A (production coords, one place)
//   KeychainMasterKeyStore(client:coordinates:)                       // B/E (defaults removed)
//   SecureEnclaveMasterKeyStore(client:wrap:wrappedCoordinates:rawCoordinates:)  // B/C/E
//   KeyItemCorruption + `corruptItem` case on both error enums        // D
//   KeychainGuard.isForbiddenTestConstruction(service:account:environment:)  // E
//   SystemKeychainItemClient()                                        // E (real SecItem* wrapper)

#if canImport(Security)
import Foundation
import Security
import CryptoKit
@testable import CopyNestCore

// MARK: - fixtures (literal keys / keyIDs, per H's determinism rule)

enum MasterKeyFixture {
    /// A fixed 32-byte master key (literal bytes, no randomness).
    static let keyBytes = Data((0..<32).map { UInt8($0) })
    static var key: SymmetricKey { SymmetricKey(data: keyBytes) }
    /// A fixed keyID and its `kSecAttrGeneric` byte encoding.
    static let keyID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    static var keyIDGeneric: Data { Data(keyID.uuidString.utf8) }

    /// A second fixed key/keyID for "the winner is a different committed item" race fixtures.
    static let winnerKeyBytes = Data((0..<32).map { UInt8(255 - $0) })
    static var winnerKey: SymmetricKey { SymmetricKey(data: winnerKeyBytes) }
    static let winnerKeyID = UUID(uuidString: "99999999-8888-7777-6666-555555555555")!
    static var winnerKeyIDGeneric: Data { Data(winnerKeyID.uuidString.utf8) }

    /// A committed wrapped item (via `FakeKeyWrap`) holding the fixture master key + keyID — the shape
    /// most migration tests seed into a domain before exercising `SecureEnclaveMasterKeyStore`.
    static func wrappedRecord() throws -> KeyItemRecord {
        KeyItemRecord(value: try FakeKeyWrap().wrap(keyBytes), generic: keyIDGeneric)
    }

    /// Both Keychain domains, iterated together wherever a race/collision must be scripted on each.
    static let bothDomains: [KeychainDomain] = [.dataProtection, .legacyFile]
}

// MARK: - probe spy (A: the probe must be consulted in exactly one cell)

/// Counts how many times the factory calls the SE capability probe and returns a scripted result.
/// Pass `spy.probe` as the factory's `probe:` closure and assert `callCount` per precedence cell.
final class ProbeSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let result: Bool

    init(returning result: Bool) { self.result = result }

    var callCount: Int { lock.lock(); defer { lock.unlock() }; return count }

    func probe() -> Bool {
        lock.lock(); count += 1; lock.unlock()
        return result
    }
}

// MARK: - the fake client

/// In-memory two-domain Keychain client with an operation log and per-operation status scripting.
/// `add` models securityd's add-only atomicity: a second add on an occupied coordinate throws
/// `errSecDuplicateItem`, which is exactly what B's duplicate-refetch reconciliation converges on.
final class FakeKeychainItemClient: KeychainItemClient, @unchecked Sendable {
    enum OpKind: Equatable { case presence, fetch, add, delete }

    struct Op: Equatable {
        let kind: OpKind
        let service: String
        let account: String
        let domain: KeychainDomain
    }

    private let lock = NSLock()
    private var items: [String: KeyItemRecord] = [:]
    private var log: [Op] = []
    private var presenceOverride: [String: ItemPresence] = [:]
    private var addStatusQueue: [String: [OSStatus]] = [:]
    private var fetchStatusQueue: [String: [OSStatus]] = [:]
    private var deleteStatusQueue: [String: [OSStatus]] = [:]
    private var fetchRecordQueue: [String: [KeyItemRecord?]] = [:]
    private var addCollision: [String: KeyItemRecord] = [:]

    private func key(_ c: ItemCoordinates, _ d: KeychainDomain) -> String {
        "\(d)|\(c.service)|\(c.account)"
    }

    // MARK: KeychainItemClient

    func presence(_ coords: ItemCoordinates, domain: KeychainDomain) -> ItemPresence {
        lock.lock(); defer { lock.unlock() }
        log.append(Op(kind: .presence, service: coords.service, account: coords.account, domain: domain))
        let k = key(coords, domain)
        if let forced = presenceOverride[k] { return forced }
        return items[k] != nil ? .present : .absent
    }

    func fetch(_ coords: ItemCoordinates, domain: KeychainDomain) throws -> KeyItemRecord? {
        lock.lock(); defer { lock.unlock() }
        log.append(Op(kind: .fetch, service: coords.service, account: coords.account, domain: domain))
        let k = key(coords, domain)
        if let status = dequeue(&fetchStatusQueue, k), status != errSecSuccess {
            throw KeychainClientError.status(status)
        }
        if var q = fetchRecordQueue[k], !q.isEmpty {
            let r = q.removeFirst()
            fetchRecordQueue[k] = q
            return r   // a scripted read-back (e.g. a divergent DP verify)
        }
        return items[k]
    }

    func add(_ record: KeyItemRecord, _ coords: ItemCoordinates, domain: KeychainDomain) throws {
        lock.lock(); defer { lock.unlock() }
        log.append(Op(kind: .add, service: coords.service, account: coords.account, domain: domain))
        let k = key(coords, domain)
        if let status = dequeue(&addStatusQueue, k), status != errSecSuccess {
            throw KeychainClientError.status(status)
        }
        // Race model: a concurrent winner committed between this caller's fetch-miss and this add.
        // The winner becomes the committed item and the add collides, exactly as securityd would.
        if let winner = addCollision[k] {
            addCollision[k] = nil
            items[k] = winner
            throw KeychainClientError.status(errSecDuplicateItem)
        }
        // Add-only: an occupied coordinate rejects the add the way securityd does.
        if items[k] != nil { throw KeychainClientError.status(errSecDuplicateItem) }
        items[k] = record
    }

    func delete(_ coords: ItemCoordinates, domain: KeychainDomain) throws {
        lock.lock(); defer { lock.unlock() }
        log.append(Op(kind: .delete, service: coords.service, account: coords.account, domain: domain))
        let k = key(coords, domain)
        // A scripted delete failure models securityd refusing the delete: the item is LEFT in place
        // (a failed delete does not remove anything), which is exactly the "legacy delete failed after a
        // passing verify" crash shape — both domains stay populated for the next launch to converge.
        if let status = dequeue(&deleteStatusQueue, k), status != errSecSuccess {
            throw KeychainClientError.status(status)
        }
        items[k] = nil
    }

    private func dequeue(_ queue: inout [String: [OSStatus]], _ k: String) -> OSStatus? {
        guard var q = queue[k], !q.isEmpty else { return nil }
        let s = q.removeFirst()
        queue[k] = q
        return s
    }

    // MARK: test scripting / inspection (bypass the log, used only by tests)

    /// Seed a committed item directly (a pre-existing install, a crash-interrupted state, a winner).
    func seed(_ record: KeyItemRecord, _ coords: ItemCoordinates, domain: KeychainDomain) {
        lock.lock(); defer { lock.unlock() }
        items[key(coords, domain)] = record
    }

    /// Read the committed item without logging an op (assertion helper).
    func peek(_ coords: ItemCoordinates, domain: KeychainDomain) -> KeyItemRecord? {
        lock.lock(); defer { lock.unlock() }
        return items[key(coords, domain)]
    }

    /// Read the committed item from whichever domain holds it (DP preferred), domain-agnostic.
    func peekAny(_ coords: ItemCoordinates) -> KeyItemRecord? {
        peek(coords, domain: .dataProtection) ?? peek(coords, domain: .legacyFile)
    }

    /// Services that received an `add` op (mint / migration write), across both domains.
    var addedServices: [String] { ops(.add).map(\.service) }

    /// Force `presence` to return a specific answer (used for the `error(OSStatus)` indeterminate cell).
    func overridePresence(_ presence: ItemPresence, _ coords: ItemCoordinates, domain: KeychainDomain) {
        lock.lock(); defer { lock.unlock() }
        presenceOverride[key(coords, domain)] = presence
    }

    /// Script the next `add` on this coordinate to throw the given status (e.g. duplicate, -34018).
    func scriptAddStatus(_ status: OSStatus, _ coords: ItemCoordinates, domain: KeychainDomain) {
        lock.lock(); defer { lock.unlock() }
        addStatusQueue[key(coords, domain), default: []].append(status)
    }

    /// Script the next `fetch` on this coordinate to throw the given status (e.g. -34018 on a DP read).
    func scriptFetchStatus(_ status: OSStatus, _ coords: ItemCoordinates, domain: KeychainDomain) {
        lock.lock(); defer { lock.unlock() }
        fetchStatusQueue[key(coords, domain), default: []].append(status)
    }

    /// Script the next `delete` on this coordinate to throw the given status, leaving the item in place.
    /// Models a legacy-delete failure after a passing DP verify (the migration's last, best-effort step).
    func scriptDeleteStatus(_ status: OSStatus, _ coords: ItemCoordinates, domain: KeychainDomain) {
        lock.lock(); defer { lock.unlock() }
        deleteStatusQueue[key(coords, domain), default: []].append(status)
    }

    /// Script the next `fetch` on this coordinate to return a specific record (or nil), overriding the
    /// stored value. Used to model a DP verify read-back that diverges from what was written.
    func scriptFetchReturns(_ record: KeyItemRecord?, _ coords: ItemCoordinates, domain: KeychainDomain) {
        lock.lock(); defer { lock.unlock() }
        fetchRecordQueue[key(coords, domain), default: []].append(record)
    }

    /// Model a first-creation race: the next `add` on this coordinate collides because `winner` has
    /// just been committed by a concurrent caller. The winner becomes the committed item and the add
    /// throws `errSecDuplicateItem`, so the racing store's duplicate-refetch must return the winner.
    func scriptAddCollision(winner: KeyItemRecord, _ coords: ItemCoordinates, domain: KeychainDomain) {
        lock.lock(); defer { lock.unlock() }
        addCollision[key(coords, domain)] = winner
    }

    var operations: [Op] { lock.lock(); defer { lock.unlock() }; return log }

    func ops(_ kind: OpKind) -> [Op] { operations.filter { $0.kind == kind } }

    /// True iff any recorded op writes (add) a value outside the data-protection domain.
    func hasWriteOutside(_ domain: KeychainDomain) -> Bool {
        operations.contains { $0.kind == .add && $0.domain != domain }
    }
}
#endif
