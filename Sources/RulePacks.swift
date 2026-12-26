// SPDX-License-Identifier: GPL-3.0-or-later
// AdLock — third-party rule packs imported at runtime.
//
// A rule pack is a JSON file in Documents/RulePacks/ (visible in the Files
// app via UIFileSharingEnabled, or imported with the in-app file picker).
// It uses the same schemaVersion 2 sections as Sources/Rules/ad_rules.json,
// but every rule section is optional. Only the additive rule sections are
// accepted from third-party files:
//
//   schemaVersion (required, 2)
//   about          (optional)
//   directoryGroups / configFiles / apps   (any subset)
//
// scan / protection / heuristics are built-in only and are rejected if a
// third-party file tries to change them.

import Foundation

// MARK: - Errors

enum RulePackError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        }
    }
}

// MARK: - Overlay model

/// A partial third-party rule pack. All rule sections are optional so a pack
/// can add just one directory name, one config file name, or one app path.
struct AdRuleOverlay: Decodable {
    struct ConfigFiles: Decodable {
        let names: [String: String]?
        let patternExtensions: [String]?
    }

    struct App: Decodable {
        let name: String?
        let paths: [AdRulePerAppPath]?
    }

    let schemaVersion: Int
    let about: String?
    let directoryGroups: [AdRuleData.DirectoryGroup]?
    let configFiles: ConfigFiles?
    let apps: [String: App]?

    private static let allowedTopKeys: Set<String> = [
        "schemaVersion", "about", "directoryGroups", "configFiles", "apps"
    ]

    static func parse(_ data: Data) throws -> AdRuleOverlay {
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw RulePackError.invalid("不是合法 JSON：\(error.localizedDescription)")
        }
        guard let object = json as? [String: Any] else {
            throw RulePackError.invalid("顶层必须是 JSON 对象")
        }
        let unknown = object.keys.filter { !allowedTopKeys.contains($0) }.sorted()
        if !unknown.isEmpty {
            throw RulePackError.invalid(
                "不支持的顶层字段：\(unknown.joined(separator: ", "))。"
                + "第三方规则包只允许 schemaVersion / about / directoryGroups / configFiles / apps"
                + "（scan / protection / heuristics 只有内置文件能改）。")
        }

        let overlay: AdRuleOverlay
        do {
            overlay = try JSONDecoder().decode(AdRuleOverlay.self, from: data)
        } catch {
            throw RulePackError.invalid("字段不符合 schemaVersion 2：\(Self.describe(error))")
        }
        try overlay.validate()
        return overlay
    }

    private static func describe(_ error: Error) -> String {
        guard let decodingError = error as? DecodingError else {
            return error.localizedDescription
        }
        func path(_ codingPath: [CodingKey]) -> String {
            let parts = codingPath.map { key in
                if let index = key.intValue { return "[\(index)]" }
                return key.stringValue
            }
            return parts.isEmpty ? "顶层" : parts.joined(separator: ".")
        }
        switch decodingError {
        case .keyNotFound(let key, let context):
            return "\(path(context.codingPath)) 缺少字段 \(key.stringValue)"
        case .typeMismatch(_, let context):
            return "\(path(context.codingPath)) 类型不对：\(context.debugDescription)"
        case .valueNotFound(_, let context):
            return "\(path(context.codingPath)) 不能为 null"
        case .dataCorrupted(let context):
            return "\(path(context.codingPath)) 数据无效：\(context.debugDescription)"
        @unknown default:
            return decodingError.localizedDescription
        }
    }

    // MARK: Validation

    func validate() throws {
        guard schemaVersion == AdRuleData.supportedSchemaVersion else {
            throw RulePackError.invalid(
                "schemaVersion 必须是 \(AdRuleData.supportedSchemaVersion)，这份是 \(schemaVersion)")
        }

        var directoryCount = 0
        if let groups = directoryGroups {
            var seen = Set<String>()
            for (index, group) in groups.enumerated() {
                let whereError = "directoryGroups[\(index)]"
                if group.category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw RulePackError.invalid("\(whereError).category 不能为空")
                }
                for (name, label) in group.names {
                    try Self.validateTableEntry(name: name, label: label,
                                                where: "\(whereError).names")
                    let canonicalName = name.lowercased()
                    if !seen.insert(canonicalName).inserted {
                        throw RulePackError.invalid("directoryGroups 里目录名重复：\(name)")
                    }
                    directoryCount += 1
                }
            }
        }

        var configCount = 0
        if let configFiles {
            var seenNames = Set<String>()
            for (name, label) in configFiles.names ?? [:] {
                try Self.validateTableEntry(name: name, label: label, where: "configFiles.names")
                let canonicalName = name.lowercased()
                if !seenNames.insert(canonicalName).inserted {
                    throw RulePackError.invalid("configFiles.names 里文件名重复：\(name)")
                }
                configCount += 1
            }
            for (index, ext) in (configFiles.patternExtensions ?? []).enumerated() {
                guard !ext.isEmpty, ext == ext.lowercased(), !ext.hasPrefix("."),
                      !ext.contains("/") else {
                    throw RulePackError.invalid(
                        "configFiles.patternExtensions[\(index)] 应为不带点的小写扩展名：\(ext)")
                }
            }
        }

        var pathCount = 0
        if let apps {
            for (identifier, app) in apps {
                guard !identifier.isEmpty, identifier.contains("."),
                      identifier.trimmingCharacters(in: .whitespacesAndNewlines) == identifier else {
                    throw RulePackError.invalid("apps 里的 bundle id 不像一个 bundle id：\(identifier)")
                }
                if let name = app.name, name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw RulePackError.invalid("apps[\(identifier)].name 不能为空字符串")
                }
                guard app.name != nil || app.paths != nil else {
                    throw RulePackError.invalid("apps[\(identifier)] 至少要有 name 或 paths")
                }
                var seenPaths = Set<String>()
                for (index, path) in (app.paths ?? []).enumerated() {
                    let whereError = "apps[\(identifier)].paths[\(index)]"
                    let rel = path.relativePath
                    guard !rel.isEmpty, !rel.hasPrefix("/"),
                          !rel.split(separator: "/", omittingEmptySubsequences: false).contains(".."),
                          rel.trimmingCharacters(in: .whitespacesAndNewlines) == rel else {
                        throw RulePackError.invalid(
                            "\(whereError).relativePath 必须是相对容器根的安全路径：\(rel)")
                    }
                    guard !path.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw RulePackError.invalid("\(whereError).label 不能为空")
                    }
                    if !seenPaths.insert(rel.lowercased()).inserted {
                        throw RulePackError.invalid("apps[\(identifier)].paths 里路径重复：\(rel)")
                    }
                    pathCount += 1
                }
            }
        }

        if directoryCount == 0 && configCount == 0 && pathCount == 0 {
            throw RulePackError.invalid("没有任何可用的规则（directoryGroups / configFiles.names / apps.paths 都是空的）")
        }
    }

    private static func validateTableEntry(name: String, label: String, where whereError: String) throws {
        guard !name.isEmpty, !name.contains("/"),
              name.trimmingCharacters(in: .whitespacesAndNewlines) == name else {
            throw RulePackError.invalid(
                "\(whereError) 的 key 必须是不含 / 且首尾无空格的名称：\(name)")
        }
        guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RulePackError.invalid("\(whereError)[\(name)] 的标签不能为空")
        }
    }

    // MARK: Counts (for the UI list)

    var directoryNameCount: Int {
        (directoryGroups ?? []).reduce(0) { $0 + $1.names.count }
    }
    var configFileNameCount: Int { (configFiles?.names ?? [:]).count }
    var appCount: Int { (apps ?? [:]).count }
    var pathCount: Int {
        (apps ?? [:]).values.reduce(0) { $0 + ($1.paths?.count ?? 0) }
    }
}

// MARK: - Merging

extension AdRuleData {
    /// Returns effective rules = built-in data with the imported overlays
    /// applied in order (later packs win on conflicts).
    ///
    /// - `scan` / `protection` / `heuristics` always stay as bundled.
    /// - directoryGroups are appended; flattening lets a later pack override a
    ///   label for the same directory name.
    /// - configFiles.names are overridden; patternExtensions are unioned.
    /// - apps match case-insensitively by bundle id. `name` is replaced when
    ///   the pack provides it; paths are appended (same relativePath -> the
    ///   pack's label replaces the old label).
    func applying(_ overlays: [AdRuleOverlay]) -> AdRuleData {
        var groups = directoryGroups
        var configNames = configFiles.names
        var configExtensions = configFiles.patternExtensions
        var appTable = apps

        for overlay in overlays {
            // Match directory names case-insensitively, just like the on-disk
            // lookup. Keep canonical lowercase keys so mixed-case JSON names
            // (for example CachedSplashData.json) still match correctly.
            groups.append(contentsOf: (overlay.directoryGroups ?? []).map { group in
                AdRuleData.DirectoryGroup(
                    category: group.category,
                    names: Dictionary(group.names.map { ($0.key.lowercased(), $0.value) },
                                      uniquingKeysWith: { _, later in later }))
            })

            if let extra = overlay.configFiles {
                for (name, label) in extra.names ?? [:] {
                    configNames[name.lowercased()] = label
                }
                for ext in extra.patternExtensions ?? [] where !configExtensions.contains(ext) {
                    configExtensions.append(ext)
                }
            }

            for (rawIdentifier, extra) in overlay.apps ?? [:] {
                let existingKey = appTable.keys.first {
                    $0.caseInsensitiveCompare(rawIdentifier) == .orderedSame
                }
                let key = existingKey ?? rawIdentifier
                var app = appTable[key] ?? AdRuleData.App(name: rawIdentifier, paths: nil)

                if let name = extra.name, !name.isEmpty {
                    app = AdRuleData.App(name: name, paths: app.paths)
                }
                if let extraPaths = extra.paths {
                    var paths = app.paths ?? []
                    for path in extraPaths {
                        if let index = paths.firstIndex(where: {
                            $0.relativePath.caseInsensitiveCompare(path.relativePath) == .orderedSame
                        }) {
                            paths[index] = path
                        } else {
                            paths.append(path)
                        }
                    }
                    app = AdRuleData.App(name: app.name, paths: paths)
                }
                appTable[key] = app
            }
        }

        return AdRuleData(schemaVersion: schemaVersion,
                          about: about,
                          scan: scan,
                          protection: protection,
                          heuristics: heuristics,
                          directoryGroups: groups,
                          configFiles: AdRuleData.ConfigFiles(names: configNames,
                                                             patternExtensions: configExtensions),
                          apps: appTable)
    }
}

// MARK: - Effective rule snapshot

/// Immutable, pre-flattened lookup tables for the currently effective rules
/// (built-in + imported rule packs). Rebuilt and swapped on reload.
struct AdRuleSnapshot: Sendable {
    let data: AdRuleData
    let shallowScanRoots: [String]
    let shallowScanMaxDepth: Int
    let appGroupRootScanMaxDepth: Int
    let protectedIdentifiers: Set<String>
    let ignoredAppGroupPrefixes: [String]
    let neverTouchNames: Set<String>
    let forbiddenTargetNames: Set<String>
    let forbiddenRelativeRoots: Set<String>
    let directoryNameModifiers: Set<String>
    let adTokens: Set<String>
    let splashTokens: Set<String>
    let adDirectoryNames: [String: String]
    let adConfigFileNames: [String: String]
    let adConfigPatternExtensions: Set<String>
    let perAppPaths: [String: [AdRulePerAppPath]]
    let displayNames: [String: String]

    init(_ data: AdRuleData) {
        self.data = data
        self.shallowScanRoots = data.scan.shallowRoots
        self.shallowScanMaxDepth = data.scan.shallowMaxDepth
        self.appGroupRootScanMaxDepth = data.scan.appGroupRootMaxDepth
        self.protectedIdentifiers = Set(data.protection.protectedIdentifiers)
        self.ignoredAppGroupPrefixes = data.protection.ignoredAppGroupPrefixes
        self.neverTouchNames = Set(data.protection.neverTouchNames)
        self.forbiddenTargetNames = Set(data.protection.forbiddenTargetNames)
        self.forbiddenRelativeRoots = Set(data.protection.forbiddenRelativeRoots)
        self.directoryNameModifiers = Set(data.heuristics.directoryNameModifiers)
        self.adTokens = Set(data.heuristics.adTokens)
        self.splashTokens = Set(data.heuristics.splashTokens)
        self.adDirectoryNames = data.adDirectoryNames
        self.adConfigFileNames = data.configFiles.names
        self.adConfigPatternExtensions = Set(data.configFiles.patternExtensions)
        self.perAppPaths = data.perAppPaths
        self.displayNames = data.displayNames
    }
}

/// Thread-safe holder for the effective rule snapshot read by AdRules.
final class RuleRuntime: @unchecked Sendable {
    static let shared = RuleRuntime()
    static let builtin: AdRuleData = AdRuleData.loadBundled()

    private let lock = NSLock()
    private var snapshot: AdRuleSnapshot

    private init() {
        snapshot = AdRuleSnapshot(Self.builtin)
    }

    var current: AdRuleSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    func replace(with data: AdRuleData) {
        lock.lock()
        snapshot = AdRuleSnapshot(data)
        lock.unlock()
    }

    /// Restores the built-in-only rule snapshot (tests / last resort).
    func resetToBuiltin() {
        replace(with: Self.builtin)
    }
}

// MARK: - Rule pack store

/// One imported (or failed) rule pack, shown in the 自定义 tab.
struct RulePackInfo: Identifiable, Equatable {
    /// File name inside Documents/RulePacks (e.g. `weibo-extra.json`).
    let id: String
    let directoryCount: Int
    let configFileCount: Int
    let appCount: Int
    let pathCount: Int
    /// nil when the pack loaded successfully.
    let error: String?

    var isOK: Bool { error == nil }

    var summary: String {
        if let error { return "解析失败：\(error)" }
        return "目录名 \(directoryCount) · 配置名 \(configFileCount) · App \(appCount) · 路径 \(pathCount)"
    }
}

/// Reads/imports/deletes third-party rule packs in Documents/RulePacks and
/// rebuilds the effective AdRules snapshot after every change.
final class RulePackStore {
    static let shared = RulePackStore()
    static let folderName = "RulePacks"

    private let fileManager = FileManager.default

    /// Documents/RulePacks (visible in the Files app: UIFileSharingEnabled).
    var folderURL: URL {
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        return documents.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    /// Reads every *.json in Documents/RulePacks, merges valid packs over the
    /// built-in rules, swaps the runtime snapshot, and returns the UI list.
    /// Invalid packs are reported with their error and skipped — they never
    /// prevent valid packs (or the built-in rules) from being used.
    @discardableResult
    func reload() -> [RulePackInfo] {
        try? fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let contents = (try? fileManager.contentsOfDirectory(at: folderURL,
                                                               includingPropertiesForKeys: nil,
                                                               options: [.skipsHiddenFiles])) ?? []
        let urls = contents
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var overlays: [AdRuleOverlay] = []
        var infos: [RulePackInfo] = []
        for url in urls {
            do {
                let data = try Data(contentsOf: url)
                let overlay = try AdRuleOverlay.parse(data)
                overlays.append(overlay)
                infos.append(RulePackInfo(id: url.lastPathComponent,
                                          directoryCount: overlay.directoryNameCount,
                                          configFileCount: overlay.configFileNameCount,
                                          appCount: overlay.appCount,
                                          pathCount: overlay.pathCount,
                                          error: nil))
            } catch {
                infos.append(RulePackInfo(id: url.lastPathComponent,
                                          directoryCount: 0,
                                          configFileCount: 0,
                                          appCount: 0,
                                          pathCount: 0,
                                          error: error.localizedDescription))
            }
        }
        let effective = RuleRuntime.builtin.applying(overlays)
        RuleRuntime.shared.replace(with: effective)
        return infos
    }

    /// Validates and copies a picked file into Documents/RulePacks. Re-import
    /// of a file with the same name overwrites the old copy. Throws with a
    /// user-facing message when the JSON is not a valid rule pack.
    func importPack(from url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        _ = try AdRuleOverlay.parse(data)             // validate before storing
        let name = url.lastPathComponent
        guard name.lowercased().hasSuffix(".json") else {
            throw RulePackError.invalid("只支持 .json 规则包：\(name)")
        }
        try fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
        try data.write(to: folderURL.appendingPathComponent(name), options: .atomic)
    }

    /// Removes a pack file by its UI id (the file name). Rules from that pack
    /// disappear at the next snapshot rebuild; locked targets are NOT restored
    /// automatically.
    func removePack(id: String) throws {
        let target = folderURL.appendingPathComponent(id)
        guard target.pathExtension.lowercased() == "json",
              target.deletingLastPathComponent().standardizedFileURL == folderURL.standardizedFileURL else {
            throw RulePackError.invalid("规则包文件名无效：\(id)")
        }
        try fileManager.removeItem(at: target)
    }
}
