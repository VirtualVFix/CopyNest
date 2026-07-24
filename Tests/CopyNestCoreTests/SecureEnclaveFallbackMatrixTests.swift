// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 coverage (thin spot 1, audit LOW 5): the SecureEnclaveMasterKeyStore software-fallback matrix,
// one arm per case, driven through the fake client. The single protective claim under all of it: NO
// `.keychain` engine error and NO `.corruptItem` may ever reach the software-mint path (finding 1
// through the wrap-error / DP door), and NO unwrap failure ever falls back: `wrap.unwrap()` only ever
// runs on a record already durable in the Keychain (either the steady-state item, or the one this
// launch's `wrappedEngine.create` just committed), so a fallback there would mint a SECOND key and
// orphan whatever gets sealed under it once a later launch unwraps the committed item successfully.
//
//   route to software-legacy fallback:  .keyCreateFailed / .wrapFailed / .accessControl carrying -34018
//                                        or errSecUnimplemented, thrown from wrap() BEFORE the item commits
//   propagate LOUD (never fallback):     .keychain(status), .corruptItem, any non-fallback wrap status,
//                                        and EVERY .unwrapFailed, pre-commit steady-state or post-commit
//                                        create/migrate, unwrap failures always fail loud (LOW 5)

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class SecureEnclaveFallbackMatrixTests: XCTestCase {
    private var client: FakeKeychainItemClient!
    private var wrappedCoords: ItemCoordinates!
    private var rawCoords: ItemCoordinates!

    override func setUp() {
        super.setUp()
        client = FakeKeychainItemClient()
        let suffix = UUID().uuidString
        wrappedCoords = ItemCoordinates(service: "ai.copynest.test.wrapped.\(suffix)", account: "primary")
        rawCoords = ItemCoordinates(service: "ai.copynest.test.raw.\(suffix)", account: "primary")
    }

    private func seStore(wrap: KeyWrapping) -> SecureEnclaveMasterKeyStore {
        SecureEnclaveMasterKeyStore(client: client, wrap: wrap,
                                    wrappedCoordinates: wrappedCoords, rawCoordinates: rawCoords)
    }

    /// A wrap that throws a chosen `SecureEnclaveWrapError` shape (carrying an OSStatus through a CFError,
    /// exactly as the real permanent-SE-key path does) so each fallback-recognition arm is drivable.
    private struct ShapedFailingWrap: KeyWrapping {
        enum Shape { case keyCreate, wrapFailed, unwrapFailed, accessControl }
        let shape: Shape
        let status: OSStatus
        /// When true, `wrap` succeeds (reversible fake) and only `unwrap` throws: the "wrapped fine, then
        /// unwrap died" create-arm shape that still routes to fallback.
        var wrapSucceeds = false

        func wrap(_ keyMaterial: Data) throws -> Data {
            if wrapSucceeds { return try FakeKeyWrap().wrap(keyMaterial) }
            throw Self.make(shape, status)
        }
        func unwrap(_ wrapped: Data) throws -> Data { throw Self.make(shape, status) }

        static func make(_ shape: Shape, _ status: OSStatus) -> Error {
            let cf = CFErrorCreate(kCFAllocatorDefault, NSOSStatusErrorDomain as CFString, CFIndex(status), nil)
            switch shape {
            case .keyCreate: return SecureEnclaveWrapError.keyCreateFailed(cf)
            case .wrapFailed: return SecureEnclaveWrapError.wrapFailed(cf)
            case .unwrapFailed: return SecureEnclaveWrapError.unwrapFailed(cf)
            case .accessControl: return SecureEnclaveWrapError.accessControl(cf)
            }
        }
    }

    // MARK: - arms that DO fall back to the software store (create / migrate path)

    func testWrapFailedMissingEntitlementFallsBackToSoftware() throws {
        let (key, _) = try seStore(wrap: ShapedFailingWrap(shape: .wrapFailed, status: errSecMissingEntitlement))
            .loadOrCreate()
        XCTAssertEqual(key.bitCount, 256, "a .wrapFailed(-34018) on the create arm degrades to a working software key")
        XCTAssertNotNil(client.peekAny(rawCoords), "the software fallback minted the raw key")
        XCTAssertNil(client.peekAny(wrappedCoords), "no wrapped item is written on the fallback path")
    }

    func testAccessControlMissingEntitlementFallsBackToSoftware() throws {
        // .accessControl shares the osStatus(from:) branch; a distinct enum case must still fall back.
        let (key, _) = try seStore(wrap: ShapedFailingWrap(shape: .accessControl, status: errSecMissingEntitlement))
            .loadOrCreate()
        XCTAssertEqual(key.bitCount, 256)
        XCTAssertNotNil(client.peekAny(rawCoords))
    }

    // MARK: - arms that PROPAGATE LOUD (never fall back, never mint over history)

    func testUnwrapFailedAfterCreateCommitFailsLoudNoSecondMint() {
        // FLIPPED (fix-20 audit LOW 5): wrap succeeds and wrappedEngine.create DURABLY commits the item
        // to the Keychain; the post-commit unwrap then throws a status that WOULD trigger fallback
        // pre-commit. A software fallback here would mint a SECOND, different raw key while the just-
        // committed wrapped item sits unwrappable; the next launch that CAN unwrap it returns the
        // ORIGINAL key and cleans up the raw coordinate, orphaning everything sealed under the fallback
        // key in between. This must fail loud instead, with no second mint.
        XCTAssertThrowsError(try seStore(wrap: ShapedFailingWrap(shape: .unwrapFailed,
                                                                 status: errSecUnimplemented, wrapSucceeds: true))
            .loadOrCreate(), "a post-commit unwrap failure must fail loud, never fall back to a second mint")
        XCTAssertNotNil(client.peekAny(wrappedCoords), "the wrapped item committed before the unwrap failed stays in place")
        XCTAssertNil(client.peekAny(rawCoords), "no software fallback key is minted over the committed wrapped item")
    }

    func testWrapFailedNonFallbackStatusPropagatesAndNeverMints() {
        // A wrap fault whose status is NOT -34018 / errSecUnimplemented is a real fault, not a capability
        // gap: it must surface, never be papered over by a software mint.
        XCTAssertThrowsError(try seStore(wrap: ShapedFailingWrap(shape: .wrapFailed, status: errSecParam))
            .loadOrCreate())
        XCTAssertNil(client.peekAny(rawCoords), "a non-fallback wrap fault must not mint a software key")
        XCTAssertNil(client.peekAny(wrappedCoords))
    }

    func testKeychainEngineErrorOnCreateArmPropagatesAndNeverMints() {
        // The headline protective claim: a real Keychain OS error surfacing from the engine's add is
        // `.keychain(status)`, which osStatus(from:) does NOT decode, so isSoftwareFallbackError is false:
        // it must fail loud, never mint a fresh software key over unreadable committed state.
        client.scriptAddStatus(errSecInteractionNotAllowed, wrappedCoords, domain: .dataProtection)

        XCTAssertThrowsError(try seStore(wrap: FakeKeyWrap()).loadOrCreate()) { error in
            guard case SecureEnclaveWrapError.keychain(let status) = error else {
                return XCTFail("a .keychain engine error must propagate as-is, got \(type(of: error))")
            }
            XCTAssertEqual(status, errSecInteractionNotAllowed)
        }
        XCTAssertNil(client.peekAny(rawCoords), "a .keychain error must never route to the software-mint fallback")
        XCTAssertNil(client.peekAny(wrappedCoords))
    }

    func testCorruptRawItemOnPeekArmPropagatesAndNeverFallsBack() {
        // A corrupt raw item found on the create/migrate arm's peek throws `.corruptItem`, which is not a
        // fallback error: it must surface as the SE store's own corruptItem, not be swallowed into a
        // software mint (which would resurrect finding 1 through the wrap-error door).
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: Data()), rawCoords, domain: .legacyFile)

        XCTAssertThrowsError(try seStore(wrap: FakeKeyWrap()).loadOrCreate()) { error in
            guard case SecureEnclaveWrapError.corruptItem(let corruption) = error else {
                return XCTFail("a corrupt raw item must propagate as SE corruptItem, got \(type(of: error))")
            }
            XCTAssertEqual(corruption, .missingKeyID, "the field-shape name, never bytes")
        }
        XCTAssertTrue(client.addedServices.isEmpty, "a corrupt item is never treated as absent and re-minted over")
    }

    func testSteadyStateUnwrapFailureFailsLoudEvenOnFallbackShapedStatus() {
        // A committed wrapped item exists. Its unwrap fails with -34018, a status that WOULD trigger the
        // software fallback on a create arm, yet the steady-state branch is deliberately outside the
        // fallback do/catch, so it must FAIL LOUD, never mint a new key over the orphaned wrapped history.
        let blob = try! FakeKeyWrap().wrap(MasterKeyFixture.keyBytes)
        client.seed(KeyItemRecord(value: blob, generic: MasterKeyFixture.keyIDGeneric), wrappedCoords, domain: .dataProtection)
        let failing = FailingKeyWrap(status: errSecMissingEntitlement, failsOnWrap: false)

        XCTAssertThrowsError(try seStore(wrap: failing).loadOrCreate(),
                             "a wrapped item that will not unwrap must fail loud, never fall back to a mint")
        XCTAssertNil(client.peekAny(rawCoords), "no software key is minted on the steady-state unwrap-failure path")
        XCTAssertEqual(client.peek(wrappedCoords, domain: .dataProtection)?.value, blob, "the wrapped item is left untouched")
    }
}
#endif
