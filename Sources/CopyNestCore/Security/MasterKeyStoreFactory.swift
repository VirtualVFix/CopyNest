// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import Foundation

/// The single decision point: the Secure-Enclave-backed store on Apple-silicon / T2 hardware, the
/// existing software `KeychainMasterKeyStore` on older Intel (no SE). The branch is a hardware check
/// (`isAvailable()`), not an OS-version one — every API both stores use is below the 15.0 floor.
public enum MasterKeyStoreFactory {
    public static func make() -> MasterKeyStoring {
        make(isAvailable: SecureEnclaveMasterKeyStore.isAvailable())
    }

    /// Selection split out so a test can force the branch without depending on the host's hardware.
    static func make(isAvailable: Bool) -> MasterKeyStoring {
        isAvailable ? SecureEnclaveMasterKeyStore() : KeychainMasterKeyStore()
    }
}
#endif
