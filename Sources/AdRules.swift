// SPDX-License-Identifier: GPL-3.0-or-later
// AdLock (com.muzifafa.adlock) — splash-ad cache locking only. No MobileGestalt.
//
// Provenance: the rule *concepts* (ad-SDK directory names, per-app splash
// paths, sentinel + 0555/0444 locking, whitelist/custom-path model) are
// derived from Erosion-CN's AdCacheBlockerView.swift (GPL-3.0,
// github.com/Kianuni/Erosion-CN) as audited in AUDIT.md. This file is an
// original re-implementation written for AdLock; no upstream code is copied
// verbatim. Directory/file names below are factual identifiers of third-party
// ad SDKs and apps.

import Foundation

/// Splash-ad rulebook: classification helpers plus the decoded rule data
/// loaded from Sources/Rules/ad_rules.json. All name matching is
/// case-insensitive; exact-match JSON keys are stored lowercased.
enum AdRules {

    /// Rule data lives in Sources/Rules/ad_rules.json and is loaded from the
    /// app bundle (`ad_rules.json`). Edit the JSON to add rules; this enum
    /// holds the matching logic plus a few fixed OS constants.

    // MARK: - Fixed OS locations (not rule data)

    /// Sentinel file written inside a locked directory so the parent cannot
    /// simply rmdir/removeItem the (otherwise empty) directory away.
    static let sentinelName = ".erosion_adlock"

    static let appContainersRoot = "/private/var/mobile/Containers/Data/Application"
    static let appGroupContainersRoot = "/private/var/mobile/Containers/Shared/AppGroup"

    // MARK: - Effective rule data (built-in JSON + imported rule packs)

    /// Current effective snapshot: the bundled `ad_rules.json` with every
    /// valid third-party rule pack (Documents/RulePacks) merged on top.
    /// Swapped by RulePackStore.reload(); read through the thread-safe
    /// RuleRuntime so background scans see a consistent set of tables.
    private static var snapshot: AdRuleSnapshot { RuleRuntime.shared.current }

    /// Effective rule data (flattened view of the snapshot).
    static var data: AdRuleData { snapshot.data }

    /// Codable type is AdRulePerAppPath (kept under the old name here).
    typealias PerAppPath = AdRulePerAppPath

    /// Standard subdirectories shallow-scanned inside every container.
    static var shallowScanRoots: [String] { snapshot.shallowScanRoots }
    /// How deep below a shallow-scan root generic matching may descend.
    /// Root children are depth 1.
    static var shallowScanMaxDepth: Int { snapshot.shallowScanMaxDepth }
    /// AppGroup container roots are also scanned directly (depth 1..2),
    /// skipping the standard top-level subdirectories handled separately.
    static var appGroupRootScanMaxDepth: Int { snapshot.appGroupRootScanMaxDepth }

    // MARK: - Protection lists

    /// Containers that are never scanned or touched, by identifier.
    static var protectedIdentifiers: Set<String> { snapshot.protectedIdentifiers }

    /// AppGroup identifier prefixes that are never scanned (system groups and
    /// proxy/VPN tools whose shared containers must not be disturbed).
    static var ignoredAppGroupPrefixes: [String] { snapshot.ignoredAppGroupPrefixes }

    /// Directory names we never match and never descend into: launch
    /// snapshots, WebKit/cookie stores, user downloads, databases, etc.
    static var neverTouchNames: Set<String> { snapshot.neverTouchNames }

    /// Last-component names that may never be a lock target themselves
    /// (container roots and other dangerous roots), even via custom paths.
    static var forbiddenTargetNames: Set<String> { snapshot.forbiddenTargetNames }

    /// Relative paths (inside a container) that are dangerous roots and may
    /// never be locked as a whole.
    static var forbiddenRelativeRoots: Set<String> { snapshot.forbiddenRelativeRoots }

    // MARK: - Heuristic token lists (data.heuristics)

    static var directoryNameModifiers: Set<String> { snapshot.directoryNameModifiers }
    static var adTokens: Set<String> { snapshot.adTokens }
    static var splashTokens: Set<String> { snapshot.splashTokens }

    // MARK: - Generic ad-SDK directory names

    /// Lowercased directory name -> Chinese label shown in the UI.
    /// Flattened from every group in the effective directoryGroups.
    static var adDirectoryNames: [String: String] { snapshot.adDirectoryNames }

    // MARK: - Single-file splash/ad configs

    /// Lowercased exact file name -> label.
    static var adConfigFileNames: [String: String] { snapshot.adConfigFileNames }

    /// Extensions eligible for the pattern-based single-file match
    /// (name tokens contain splash/launch + ad). Deliberately narrow so
    /// images and media are never matched.
    static var adConfigPatternExtensions: Set<String> { snapshot.adConfigPatternExtensions }

    // MARK: - Per-app built-in paths

    /// Bundle ID -> candidate relative paths inside that app's data container.
    /// Only reported when the path actually exists on disk.
    static var perAppPaths: [String: [PerAppPath]] { snapshot.perAppPaths }

    // MARK: - Display names (fallback is the identifier itself)

    static var displayNames: [String: String] { snapshot.displayNames }

    static func displayName(forIdentifier identifier: String, isAppGroup: Bool) -> String {
        let displayNames = snapshot.displayNames
        if isAppGroup {
            let candidate = identifier.hasPrefix("group.")
                ? String(identifier.dropFirst("group.".count))
                : identifier
            if let name = displayNames[candidate.lowercased()] {
                return "[共享组] \(name) (\(identifier))"
            }
            return "[共享组] \(identifier)"
        }
        if let name = displayNames[identifier.lowercased()] {
            return "\(name) (\(identifier))"
        }
        return identifier
    }

    // MARK: - Classification

    /// Returns a label if a directory name looks like an ad/SDK cache.
    /// Exact table first; otherwise a token-based heuristic requiring an
    /// "ad"/"ads" token plus a splash/launch/cache/sdk-style modifier, so
    /// names merely containing the letters "ad" (e.g. "Downloads") never hit.
    static func classifyDirectory(name: String) -> String? {
        let snap = snapshot
        let lower = name.lowercased()
        if snap.neverTouchNames.contains(lower) { return nil }
        if let label = snap.adDirectoryNames[lower] { return label }
        let tokens = boundaryTokens(name)
        guard tokens.contains(where: { snap.adTokens.contains($0) }) else { return nil }
        if tokens.contains(where: { snap.directoryNameModifiers.contains($0) }) {
            return "广告缓存目录 (\(name))"
        }
        return nil
    }

    /// Returns a label if a file name looks like a splash/ad config file.
    static func classifyConfigFile(name: String) -> String? {
        let snap = snapshot
        let lower = name.lowercased()
        if let label = snap.adConfigFileNames[lower] { return label }
        let ext = (lower as NSString).pathExtension
        guard snap.adConfigPatternExtensions.contains(ext) else { return nil }
        let stem = (lower as NSString).deletingPathExtension
        let tokens = boundaryTokens(stem)
        let hasAd = tokens.contains(where: { snap.adTokens.contains($0) })
        let hasSplash = tokens.contains(where: { snap.splashTokens.contains($0) })
        if hasAd && hasSplash {
            return "开屏广告配置 (\(name))"
        }
        return nil
    }

    /// Splits a name on `_`, `-`, `.`, spaces and ASCII camelCase boundaries.
    static func boundaryTokens(_ raw: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        let scalars = Array(raw.unicodeScalars)
        for i in scalars.indices {
            let s = scalars[i]
            if s == "_" || s == "-" || s == "." || s == " " {
                if !current.isEmpty {
                    tokens.append(current.lowercased())
                    current = ""
                }
                continue
            }
            let isUpper = s.value >= 65 && s.value <= 90
            if isUpper, !current.isEmpty {
                let prev = scalars[i - 1]
                let prevIsLower = prev.value >= 97 && prev.value <= 122
                let nextIsLower = i + 1 < scalars.count
                    && scalars[i + 1].value >= 97 && scalars[i + 1].value <= 122
                if prevIsLower || nextIsLower {
                    tokens.append(current.lowercased())
                    current = ""
                }
            }
            current.unicodeScalars.append(s)
        }
        if !current.isEmpty { tokens.append(current.lowercased()) }
        return tokens
    }

    /// Minimal still-valid payload written into a locked single config file,
    /// so parsers see an empty config instead of corrupt data.
    static func minimalPayload(forFileName name: String) -> Data {
        switch (name as NSString).pathExtension.lowercased() {
        case "json":
            return Data("{}".utf8)
        case "plist":
            let empty: [String: Any] = [:]
            if let data = try? PropertyListSerialization.data(
                fromPropertyList: empty, format: .xml, options: 0) {
                return data
            }
            return Data()
        case "xml":
            return Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><root/>".utf8)
        default:
            return Data()
        }
    }

    /// Whether a container identifier must be skipped entirely.
    static func shouldSkipContainer(identifier: String, isAppGroup: Bool, selfBundleID: String) -> Bool {
        let snap = snapshot
        let lower = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        if lower == selfBundleID.lowercased() { return true }
        if lower == "group.\(selfBundleID.lowercased())" { return true }
        if snap.protectedIdentifiers.contains(lower) { return true }
        if isAppGroup {
            return snap.ignoredAppGroupPrefixes.contains { lower.hasPrefix($0) }
        }
        return lower.hasPrefix("com.apple.")
    }
}

// MARK: - Path canonicalization & container math (pure string logic)

enum AdPath {

    /// Canonical form used everywhere in AdLock: `/private/var/...`,
    /// standardized, no trailing slash (except root).
    static func canonical(_ raw: String) -> String {
        var p = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).standardizingPath
        if p == "/var" {
            p = "/private/var"
        } else if p.hasPrefix("/var/") {
            p = "/private" + p
        }
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    struct ContainerRef: Sendable, Equatable {
        /// e.g. /private/var/mobile/Containers/Data/Application/<UUID>
        let rootPath: String
        let isAppGroup: Bool
        /// Path relative to the container root; empty for the root itself.
        let relativePath: String
    }

    /// If `path` is a container root or lives inside one, describe it.
    /// Returns nil for anything outside the two container trees.
    static func containerRef(forPath raw: String) -> ContainerRef? {
        let p = canonical(raw)
        for (base, isGroup) in [(AdRules.appContainersRoot, false),
                                (AdRules.appGroupContainersRoot, true)] {
            if p == base { return nil } // the parent of all containers
            guard p.hasPrefix(base + "/") else { continue }
            let rest = String(p.dropFirst(base.count + 1))
            let parts = rest.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard let uuid = parts.first, !uuid.isEmpty else { return nil }
            let root = base + "/" + uuid
            let rel = parts.dropFirst().joined(separator: "/")
            return ContainerRef(rootPath: root, isAppGroup: isGroup, relativePath: rel)
        }
        return nil
    }

    static func lastComponent(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    static func parentPath(_ path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    static func joining(_ base: String, _ component: String) -> String {
        (base as NSString).appendingPathComponent(component)
    }

    /// Plausible Bundle/AppGroup identifier: dotted, no spaces or slashes.
    static func looksLikeIdentifier(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 3, t.count <= 200, t.contains(".") else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        return t.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}
