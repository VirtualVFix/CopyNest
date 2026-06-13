// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// feature-06: the user-JS sandbox and its execution-time-limit watchdog, run through the
/// REAL `TransformEngine` (a fake could not prove either). These cases lock the security
/// core of the JS path:
///   - a runaway `while(true)` is INTERRUPTED within the watchdog budget and surfaces as a
///     throw, so the engine never hangs the app (the done-criterion). Proven by the call
///     RETURNING with a thrown error, not by any sleep; the XCTest timeout is a backstop
///     only, never the assertion.
///   - the sandbox adds NO host objects: there is no `fetch` / `require` / `process`, because
///     JavaScriptCore ships none and the engine adds none. The scripts prove the negatives.
///   - output is validated: a non-string return is rejected, a missing `transform` throws
///     (no silent nil), and a script that throws surfaces a captured message, not a crash.
/// `enabled` is irrelevant at this layer (the engine runs whatever Transform it is handed);
/// the disabled-by-default gate is the store's job and is covered in TransformStoreTests.
final class TransformEngineSandboxTests: XCTestCase {

    /// Wrap a JS source string as a runnable user-script Transform. `enabled: true` only so
    /// the value reads naturally; the engine does not consult it on a direct `apply`.
    private func script(_ source: String) -> Transform {
        .userScript(UserScript(name: "test", source: source, enabled: true))
    }

    // 1. THE happy path actually runs JavaScript: uppercasing proves the JSContext evaluated
    // the source, found transform(input), and returned its (string) result.
    func testUserScriptTransformsInput() async throws {
        let engine = TransformEngine()
        let out = try await engine.apply(script("function transform(i){ return i.toUpperCase() }"), to: "abc")
        XCTAssertEqual(out, "ABC")
    }

    // 2. THE watchdog proof: a non-terminating script is aborted within the budget and the
    // call RETURNS by throwing. The generous timeout is only a backstop; the assertion is on
    // the throw (if the watchdog failed, this would hang and the timeout would FAIL the test).
    func testRunawayScriptIsAbortedWithinBudget() async throws {
        let engine = TransformEngine()
        let started = Date()
        await XCTAssertThrowsErrorAsync(
            try await engine.apply(script("function transform(i){ while(true){} }"), to: "x"),
            "a runaway script must be aborted (throw), never hang"
        )
        // Sanity (not the assertion): the abort lands near the watchdog budget, not after a
        // multi-second stall. Loose bound so a busy CI box never flakes; the THROW above is
        // the real proof the watchdog fired.
        XCTAssertLessThan(Date().timeIntervalSince(started), 5.0,
                          "the abort happened promptly, in watchdog territory, not a long hang")
    }

    // 3. No network: the sandbox has no `fetch` global (a clipboard transform cannot exfiltrate).
    func testNoFetchGlobal() async throws {
        let engine = TransformEngine()
        let out = try await engine.apply(
            script("function transform(i){ return typeof fetch === 'undefined' ? 'ok' : 'LEAK' }"),
            to: "x"
        )
        XCTAssertEqual(out, "ok", "fetch must not exist in the sandbox")
    }

    // 4. No module system: `require` is undefined (no loading host/Node modules).
    func testNoRequireGlobal() async throws {
        let engine = TransformEngine()
        let out = try await engine.apply(
            script("function transform(i){ return typeof require === 'undefined' ? 'ok' : 'LEAK' }"),
            to: "x"
        )
        XCTAssertEqual(out, "ok", "require must not exist in the sandbox")
    }

    // 5. No process/host object: `process` is undefined (no env, no filesystem reach).
    func testNoProcessGlobal() async throws {
        let engine = TransformEngine()
        let out = try await engine.apply(
            script("function transform(i){ return typeof process === 'undefined' ? 'ok' : 'LEAK' }"),
            to: "x"
        )
        XCTAssertEqual(out, "ok", "process must not exist in the sandbox")
    }

    // 6. Output validation: a non-string return is rejected (notAString), so the caller falls
    // back to the original rather than coercing an object/number onto the pasteboard.
    func testNonStringReturnIsRejected() async throws {
        let engine = TransformEngine()
        await XCTAssertThrowsErrorAsync(
            try await engine.apply(script("function transform(i){ return {a:1} }"), to: "x")
        ) { error in
            guard case .notAString = error as? TransformEngine.EngineError else {
                return XCTFail("expected notAString, got \(error)")
            }
        }
    }

    // 7. A script with no transform(input) function throws (no silent nil result).
    func testMissingTransformFunctionThrows() async throws {
        let engine = TransformEngine()
        await XCTAssertThrowsErrorAsync(
            try await engine.apply(script("var notTransform = 1"), to: "x"),
            "a script that defines no transform(input) must throw"
        )
    }

    // 8. A script that throws surfaces as scriptThrew with the message captured (and, per the
    // engine's contract, that message is never logged; it feeds the original-paste fallback).
    func testScriptExceptionSurfacesAsThrow() async throws {
        let engine = TransformEngine()
        await XCTAssertThrowsErrorAsync(
            try await engine.apply(script("function transform(i){ throw new Error('boom') }"), to: "x")
        ) { error in
            guard case .scriptThrew(let message) = error as? TransformEngine.EngineError else {
                return XCTFail("expected scriptThrew, got \(error)")
            }
            XCTAssertTrue(message.contains("boom"), "the JS exception message is captured: \(message)")
        }
    }
}

/// async-throwing counterparts of `XCTAssertThrowsError`: XCTest's built-in is sync-only, so
/// these await the autoclosure and fail if it does NOT throw. The `errorHandler` runs on the
/// caught error for the cases that assert a specific EngineError.
func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ errorHandler: (Error) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail(message.isEmpty ? "expected an error to be thrown" : message, file: file, line: line)
    } catch {
        errorHandler(error)
    }
}
