// SPDX-License-Identifier: GPL-3.0-or-later
// AdLock — built-in rule data model, loaded from the bundled ad_rules.json.
//
// The rule tables live in Sources/Rules/ad_rules.json (copied into the app
// bundle as ad_rules.json). Edit that JSON to add or change rules — no Swift
// change is needed. See docs/RULES.md for the schema and examples.
//
// schemaVersion 2 layout:
//   scan / protection / heuristics  — global switches and safety lists
//   directoryGroups                  — generic ad directory names, grouped by vendor
//   configFiles                      — single-file splash config rules
//   apps                             — per-bundle display name + relative paths

import Foundation

/// One per-app candidate path inside an app's data container.
struct AdRulePerAppPath: Decodable, Sendable, Equatable {
    let relativePath: String
    let label: String
}

/// Codable mirror of Sources/Rules/ad_rules.json (schemaVersion 2).
struct AdRuleData: Decodable {
    struct Scan: Decodable {
        let shallowRoots: [String]
        let shallowMaxDepth: Int
        let appGroupRootMaxDepth: Int
    }

    struct Protection: Decodable {
        let protectedIdentifiers: [String]
        let ignoredAppGroupPrefixes: [String]
        let neverTouchNames: [String]
        let forbiddenTargetNames: [String]
        let forbiddenRelativeRoots: [String]
    }

    /// Token lists used by the (code-defined) classification heuristics.
    struct Heuristics: Decodable {
        /// Directory names are matched when they contain an `adTokens` token
        /// plus one of these modifier tokens.
        let directoryNameModifiers: [String]
        let adTokens: [String]
        let splashTokens: [String]
    }

    /// One labelled group of generic ad directory names, e.g. "快手 / Kwai".
    struct DirectoryGroup: Decodable {
        let category: String
        let names: [String: String]
    }

    struct ConfigFiles: Decodable {
        let names: [String: String]
        let patternExtensions: [String]
    }

    /// One app: display name + (optional) per-app paths relative to the app's
    /// data container root.
    struct App: Decodable {
        let name: String
        let paths: [AdRulePerAppPath]?
    }

    let schemaVersion: Int
    let about: String?
    let scan: Scan
    let protection: Protection
    let heuristics: Heuristics
    let directoryGroups: [DirectoryGroup]
    let configFiles: ConfigFiles
    let apps: [String: App]
}

extension AdRuleData {
    static let resourceName = "ad_rules"
    static let resourceExtension = "json"
    static let supportedSchemaVersion = 2

    static func load(from url: URL) throws -> AdRuleData {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(AdRuleData.self, from: data)
    }

    /// Loads the rule file bundled in the app (`ad_rules.json`).
    ///
    /// A missing/invalid file is a packaging error, so it fails loudly
    /// instead of silently scanning with an empty rule set.
    static func loadBundled(bundle: Bundle = .main) -> AdRuleData {
        guard let url = bundle.url(forResource: resourceName, withExtension: resourceExtension) else {
            fatalError("AdLock: 缺少内置规则文件 \(resourceName).\(resourceExtension)；请确认它随 App Bundle 打包（见 docs/RULES.md）。")
        }
        do {
            let ruleData = try load(from: url)
            guard ruleData.schemaVersion == supportedSchemaVersion else {
                fatalError("AdLock: 内置规则文件 schemaVersion=\(ruleData.schemaVersion)，本版只支持 \(supportedSchemaVersion)。")
            }
            return ruleData
        } catch {
            fatalError("AdLock: 内置规则文件 \(url.lastPathComponent) 解析失败：\(error)")
        }
    }

    // MARK: - Flattened lookup tables used by AdRules

    /// All directory names from every category merged into one name table.
    /// Duplicate names across categories are rejected by scripts/check-rules.py.
    var adDirectoryNames: [String: String] {
        directoryGroups.reduce(into: [:]) { table, group in
            for (name, label) in group.names {
                table[name] = label
            }
        }
    }

    /// bundle id → per-app paths. Apps without `paths` are omitted.
    var perAppPaths: [String: [AdRulePerAppPath]] {
        var table: [String: [AdRulePerAppPath]] = [:]
        for (identifier, app) in apps {
            if let paths = app.paths, !paths.isEmpty {
                table[identifier] = paths
            }
        }
        return table
    }

    /// bundle id (lowercased) → display name.
    var displayNames: [String: String] {
        apps.reduce(into: [:]) { table, entry in
            table[entry.key.lowercased()] = entry.value.name
        }
    }
}
