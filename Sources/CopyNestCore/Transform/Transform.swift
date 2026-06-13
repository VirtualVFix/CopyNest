// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Stable identifier for a transform, used by rules, the menu, and the "last transform"
/// memory. Built-ins use a "builtin.*" namespace; a user script uses its UUID string.
public struct TransformID: Hashable, Codable, Sendable, RawRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
}

/// The shipped, pure-Swift transforms. Each `apply` is a total or throwing function on a
/// String; NONE constructs a JSContext, so the common paste path never touches JavaScriptCore.
/// Throwing is reserved for inputs that can be malformed (the decoders, JSON re-format); the
/// caller falls back to the untransformed text on a throw.
public enum BuiltinTransform: String, CaseIterable, Sendable {
    case trimWhitespace, stripRichText, straightQuotes
    case jsonPretty, jsonMinify
    case base64Encode, base64Decode, urlDecode

    public var id: TransformID { TransformID("builtin.\(rawValue)") }

    public var title: String {
        switch self {
        case .trimWhitespace: return "Trim & collapse whitespace"
        case .stripRichText:  return "Strip rich text (plain text)"
        case .straightQuotes: return "Smart \u{2192} straight quotes"
        case .jsonPretty:     return "JSON pretty-print"
        case .jsonMinify:     return "JSON minify"
        case .base64Encode:   return "Base64 encode"
        case .base64Decode:   return "Base64 decode"
        case .urlDecode:      return "URL decode"
        }
    }

    public func apply(_ input: String) throws -> String {
        switch self {
        case .trimWhitespace: return Self.trimAndCollapse(input)
        case .stripRichText:  return input            // the plain-text-only write drops rich formats
        case .straightQuotes: return Self.straighten(input)
        case .jsonPretty:     return try Self.reformatJSON(input, pretty: true)
        case .jsonMinify:     return try Self.reformatJSON(input, pretty: false)
        case .base64Encode:   return Data(input.utf8).base64EncodedString()
        case .base64Decode:   return try Self.base64Decode(input)
        case .urlDecode:      return try Self.urlDecode(input)
        }
    }

    /// Trim each line's ends and collapse internal space/tab runs to one space, keeping line
    /// breaks (the ux #12 console-paste case). Pure.
    static func trimAndCollapse(_ input: String) -> String {
        input.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                .joined(separator: " ")
        }.joined(separator: "\n")
    }

    static func straighten(_ input: String) -> String {
        var s = input
        for (curly, straight) in [("\u{201C}", "\""), ("\u{201D}", "\""),
                                  ("\u{2018}", "'"), ("\u{2019}", "'")] {
            s = s.replacingOccurrences(of: curly, with: straight)
        }
        return s
    }

    enum TransformError: Error { case badInput }   // a malformed decoder/JSON input

    static func reformatJSON(_ input: String, pretty: Bool) throws -> String {
        guard let data = input.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { throw TransformError.badInput }
        let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys, .fragmentsAllowed]
                                                            : [.fragmentsAllowed]
        let out = try JSONSerialization.data(withJSONObject: obj, options: opts)
        guard let string = String(data: out, encoding: .utf8) else { throw TransformError.badInput }
        return string
    }

    static func base64Decode(_ input: String) throws -> String {
        guard let data = Data(base64Encoded: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let string = String(data: data, encoding: .utf8)
        else { throw TransformError.badInput }
        return string
    }

    static func urlDecode(_ input: String) throws -> String {
        guard let decoded = input.removingPercentEncoding else { throw TransformError.badInput }
        return decoded
    }
}

/// A user-authored JS transform: `function transform(input) { return ... }`. `enabled` starts
/// false on import (the §4 "imported scripts start disabled" rule); it runs through the
/// sandboxed JSContext only when enabled and explicitly picked or matched by a rule.
public struct UserScript: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var source: String
    public var enabled: Bool

    public init(id: UUID = UUID(), name: String, source: String, enabled: Bool = false) {
        self.id = id
        self.name = name
        self.source = source
        self.enabled = enabled
    }

    public var transformID: TransformID { TransformID(id.uuidString) }
}

/// What the menu, rules, and engine address: a built-in OR a user script. `displayTitle` drives
/// the menu labels; `id` drives rule matching and the "last transform" memory.
public enum Transform: Hashable, Sendable {
    case builtin(BuiltinTransform)
    case userScript(UserScript)

    public var id: TransformID {
        switch self {
        case .builtin(let b): return b.id
        case .userScript(let s): return s.transformID
        }
    }

    public var displayTitle: String {
        switch self {
        case .builtin(let b): return b.title
        case .userScript(let s): return s.name
        }
    }
}
