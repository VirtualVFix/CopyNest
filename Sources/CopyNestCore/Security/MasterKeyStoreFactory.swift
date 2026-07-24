// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import Foundation

/// The single decision point for which master-key store backs the app, and the one place the
/// production Keychain identifiers exist (fix-20 section E, every store init either takes a coordinate
/// explicitly or is guarded against these strings).
///
/// `make()` inspects COMMITTED Keychain state before any Secure-Enclave capability probe (fix-20
/// section A): a durable committed choice always outranks a live probe that can blip, closing finding 1
/// (a probe blip silently orphaning SE-wrapped history). The probe is consulted only in the genuinely
/// fresh cell, where it decides which store creates the first key.
public enum MasterKeyStoreFactory {
    static let productionWrappedCoordinates = ItemCoordinates(service: "ai.copynest.MasterKey.wrapped", account: "primary")
    static let productionRawCoordinates = ItemCoordinates(service: "ai.copynest.MasterKey", account: "primary")
    static var productionCoordinates: [ItemCoordinates] { [productionWrappedCoordinates, productionRawCoordinates] }

    /// Exposed for tests to seed the fake client symbolically, without spelling production strings.
    static var wrappedCoordinates: ItemCoordinates { productionWrappedCoordinates }
    static var rawCoordinates: ItemCoordinates { productionRawCoordinates }

    public static func make() -> MasterKeyStoring {
        make(client: SystemKeychainItemClient(), probe: SecureEnclaveProbe.isAvailable, wrap: SecureEnclaveKeyWrap())
    }

    /// The committed-state precedence table (fix-20 section A). W/R presence is checked via
    /// metadata-only reads (never `kSecReturnData`); an indeterminate `error(status)` on either
    /// coordinate is NOT absence; it routes to the SE store, whose own read hits the same fault and
    /// fails loud, rather than risk minting over unreadable committed state.
    static func make(client: KeychainItemClient, probe: () -> Bool, wrap: KeyWrapping) -> MasterKeyStoring {
        func routeToSE() -> MasterKeyStoring { makeSEStore(client: client, wrap: wrap) }
        switch combinedPresence(client, productionWrappedCoordinates) {
        case .present, .error:
            return routeToSE()
        case .absent:
            switch combinedPresence(client, productionRawCoordinates) {
            case .present, .error:
                return routeToSE()
            case .absent:
                return probe() ? routeToSE() : makeSoftwareStore(client: client)
            }
        }
    }

    private static func makeSEStore(client: KeychainItemClient, wrap: KeyWrapping) -> SecureEnclaveMasterKeyStore {
        SecureEnclaveMasterKeyStore(client: client, wrap: wrap,
                                     wrappedCoordinates: productionWrappedCoordinates,
                                     rawCoordinates: productionRawCoordinates)
    }

    private static func makeSoftwareStore(client: KeychainItemClient) -> KeychainMasterKeyStore {
        KeychainMasterKeyStore(client: client, coordinates: productionRawCoordinates)
    }

    /// DP presence first. Empirically (fix-20 audit correction) an unsigned process's DP presence read
    /// returns `errSecItemNotFound` (-25300) -> `.absent`, NOT `.error(errSecMissingEntitlement)`; only
    /// a DP ADD returns -34018. So the `.absent` arm below must also fall through to the tombstone, not
    /// only the `.error` arm (kept for the -34018-on-reads shape possible on other OS builds).
    private static func combinedPresence(_ client: KeychainItemClient, _ coords: ItemCoordinates) -> ItemPresence {
        switch client.presence(coords, domain: .dataProtection) {
        case .present:
            return .present
        case .absent:
            return legacyThenTombstonePresence(client, coords)
        case .error(let status):
            if isDataProtectionUnreachable(status) {
                switch client.presence(tombstoneCoordinates(for: coords), domain: .legacyFile) {
                case .present: return .present   // committed state this process cannot read is not absence
                case .error(let tombStatus): return .error(tombStatus)   // indeterminate tombstone read: not absence either (A4)
                case .absent: return client.presence(coords, domain: .legacyFile)
                }
            }
            return .error(status)
        }
    }

    /// DP is absent: fall to legacy, then (only if legacy is ALSO absent) the tombstone. A present or
    /// error tombstone answer is returned as-is; the caller already routes `.error` the same as
    /// `.present` (fail loud downstream, decision A4), so an indeterminate tombstone read can never be
    /// read as a fresh install either.
    private static func legacyThenTombstonePresence(_ client: KeychainItemClient, _ coords: ItemCoordinates) -> ItemPresence {
        let legacy = client.presence(coords, domain: .legacyFile)
        if legacy != .absent { return legacy }
        return client.presence(tombstoneCoordinates(for: coords), domain: .legacyFile)
    }
}
#endif
