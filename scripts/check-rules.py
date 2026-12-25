#!/usr/bin/env python3
"""Validate AdLock's built-in rule data: Sources/Rules/ad_rules.json.

Run after editing the rule JSON:

    python3 scripts/check-rules.py

The build script also runs this automatically. Exit code 0 = valid.
Schema: ad_rules.json schemaVersion 2 (see docs/RULES.md).
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_PATH = ROOT / "Sources" / "Rules" / "ad_rules.json"

EXPECTED_KEYS = {
    "schemaVersion",
    "about",
    "scan",
    "protection",
    "heuristics",
    "directoryGroups",
    "configFiles",
    "apps",
}
REQUIRED_KEYS = EXPECTED_KEYS - {"about"}

SCAN_KEYS = {"shallowRoots", "shallowMaxDepth", "appGroupRootMaxDepth"}
PROTECTION_KEYS = {
    "protectedIdentifiers",
    "ignoredAppGroupPrefixes",
    "neverTouchNames",
    "forbiddenTargetNames",
    "forbiddenRelativeRoots",
}
HEURISTIC_KEYS = {"directoryNameModifiers", "adTokens", "splashTokens"}
CONFIG_FILE_KEYS = {"names", "patternExtensions"}
APP_KEYS = {"name", "paths"}
PATH_KEYS = {"relativePath", "label"}


class DuplicateKeyError(ValueError):
    def __init__(self, key: str):
        super().__init__(f"重复的 key: {key!r}（JSON 里同一个 key 只能出现一次）")
        self.key = key


def _no_duplicate_keys(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise DuplicateKeyError(key)
        out[key] = value
    return out


def _check_keys(errors, where, actual, expected, required=None):
    if not isinstance(actual, dict):
        errors.append(f"{where}: 必须是对象")
        return False
    missing = (expected if required is None else required) - set(actual)
    unknown = set(actual) - expected
    if missing:
        errors.append(f"{where}: 缺少字段 {', '.join(sorted(missing))}")
    if unknown:
        errors.append(f"{where}: 未知字段 {', '.join(sorted(unknown))}（拼写错误?）")
    return True


def _check_str(errors, where, value, allow_empty=False, lowercase=False, no_slash=False):
    if not isinstance(value, str):
        errors.append(f"{where}: 必须是字符串")
        return False
    if not value and not allow_empty:
        errors.append(f"{where}: 不能为空")
        return False
    if value.strip() != value:
        errors.append(f"{where}: 首尾不能有空白")
    if lowercase and value != value.lower():
        errors.append(f"{where}: 必须全小写（现在是 {value.lower()!r}）")
    if no_slash and "/" in value:
        errors.append(f"{where}: 不能包含 /")
    return True


def _check_string_list(errors, where, value, *, allow_empty=False, lowercase=False):
    if not isinstance(value, list):
        errors.append(f"{where}: 必须是字符串数组")
        return False
    seen = set()
    for i, item in enumerate(value):
        key = f"{where}[{i}]"
        if not _check_str(errors, key, item, allow_empty=allow_empty, lowercase=lowercase):
            continue
        if item in seen:
            errors.append(f"{key}: 重复的条目 {item!r}")
        seen.add(item)
    return True


def _check_string_map(errors, where, value, *, lowercase=False):
    """A name -> label table (directory names, file names)."""
    if not isinstance(value, dict):
        errors.append(f"{where}: 必须是对象 (name -> label)")
        return set()
    for key, label in value.items():
        item = f"{where}[{key!r}]"
        _check_str(errors, item + " (key)", key, lowercase=lowercase, no_slash=True)
        _check_str(errors, item, label)
    return set(value)


def _check_paths(errors, where, paths, forbidden_roots):
    if not isinstance(paths, list):
        errors.append(f"{where}: 必须是数组")
        return 0
    seen = set()
    for i, item in enumerate(paths):
        p = f"{where}[{i}]"
        if not _check_keys(errors, p, item, PATH_KEYS):
            continue
        rel = item.get("relativePath")
        label = item.get("label")
        _check_str(errors, p + ".label", label)
        if not _check_str(errors, p + ".relativePath", rel):
            continue
        if rel.startswith("/"):
            errors.append(f"{p}.relativePath: 必须是相对容器根的路径，不能以 / 开头")
        if any(part in ("", "..") for part in rel.split("/")):
            errors.append(f"{p}.relativePath: 不能有空段或 ..: {rel!r}")
        if rel.lower() in forbidden_roots:
            errors.append(f"{p}.relativePath: {rel!r} 在 forbiddenRelativeRoots 里，不能作为锁目标")
        if rel.lower() in seen:
            errors.append(f"{p}.relativePath: 同一个 App 下重复的路径 {rel!r}")
        seen.add(rel.lower())
    return len(paths)


def check(path: Path) -> int:
    errors: list[str] = []
    try:
        with path.open("r", encoding="utf-8") as handle:
            data = json.load(handle, object_pairs_hook=_no_duplicate_keys)
    except FileNotFoundError:
        print(f"ERROR: 找不到规则文件 {path}", file=sys.stderr)
        return 1
    except DuplicateKeyError as exc:
        print(f"ERROR: {path}: {exc}", file=sys.stderr)
        return 1
    except json.JSONDecodeError as exc:
        print(f"ERROR: {path}: JSON 语法错误: {exc}", file=sys.stderr)
        return 1

    if not _check_keys(errors, "顶层", data, EXPECTED_KEYS, required=REQUIRED_KEYS):
        _report(errors, path)
        return 1

    if data.get("schemaVersion") != 2:
        errors.append("schemaVersion 必须为 2（v1 的扁平格式已废弃；见 docs/RULES.md）")
    if "about" in data and not isinstance(data["about"], str):
        errors.append("about 必须是字符串")

    # --- scan ---------------------------------------------------------------
    scan = data.get("scan")
    if _check_keys(errors, "scan", scan, SCAN_KEYS):
        _check_string_list(errors, "scan.shallowRoots", scan.get("shallowRoots"))
        for key in ("shallowMaxDepth", "appGroupRootMaxDepth"):
            value = scan.get(key)
            if not isinstance(value, int) or isinstance(value, bool) or value < 1:
                errors.append(f"scan.{key}: 必须是 >= 1 的整数")

    # --- protection ---------------------------------------------------------
    protection = data.get("protection")
    if _check_keys(errors, "protection", protection, PROTECTION_KEYS):
        for key in PROTECTION_KEYS:
            # forbiddenRelativeRoots 里的 "" 表示容器根，是有意义的条目。
            _check_string_list(errors, f"protection.{key}", protection.get(key),
                               allow_empty=(key == "forbiddenRelativeRoots"))
    forbidden_roots = set(protection.get("forbiddenRelativeRoots", [])) if isinstance(protection, dict) else set()

    # --- heuristics ---------------------------------------------------------
    heuristics = data.get("heuristics")
    if _check_keys(errors, "heuristics", heuristics, HEURISTIC_KEYS):
        for key in HEURISTIC_KEYS:
            _check_string_list(errors, f"heuristics.{key}", heuristics.get(key), lowercase=True)

    # --- directoryGroups ----------------------------------------------------
    groups = data.get("directoryGroups")
    directory_count = 0
    all_dir_keys: dict[str, str] = {}
    if not isinstance(groups, list) or not groups:
        errors.append("directoryGroups: 必须是非空数组")
        groups = []
    seen_categories = set()
    for i, group in enumerate(groups):
        where = f"directoryGroups[{i}]"
        if not _check_keys(errors, where, group, {"category", "names"}):
            continue
        category = group.get("category")
        _check_str(errors, where + ".category", category)
        if isinstance(category, str):
            if category in seen_categories:
                errors.append(f"{where}.category: 分类名重复 {category!r}")
            seen_categories.add(category)
        names = group.get("names")
        keys = _check_string_map(errors, where + ".names", names, lowercase=True)
        directory_count += len(keys)
        for key in keys:
            if key in all_dir_keys:
                errors.append(f"{where}.names[{key!r}]: 目录名与 {all_dir_keys[key]} 重复")
            else:
                all_dir_keys[key] = category or where

    # --- configFiles --------------------------------------------------------
    config_files = data.get("configFiles")
    config_count = 0
    if _check_keys(errors, "configFiles", config_files, CONFIG_FILE_KEYS):
        config_count = len(_check_string_map(errors, "configFiles.names",
                                              config_files.get("names"), lowercase=True))
        for i, ext in enumerate(config_files.get("patternExtensions", [])):
            _check_str(errors, f"configFiles.patternExtensions[{i}]", ext, lowercase=True)
            if isinstance(ext, str) and ext.startswith("."):
                errors.append(f"configFiles.patternExtensions[{i}]: 不要带前导点: {ext!r}")

    # --- apps ---------------------------------------------------------------
    apps = data.get("apps")
    app_count = paths_total = path_apps = 0
    if not isinstance(apps, dict):
        errors.append("apps: 必须是对象 (bundle id -> {name, paths})")
    else:
        for bundle_id, app in apps.items():
            where = f"apps[{bundle_id!r}]"
            if not isinstance(bundle_id, str) or "." not in bundle_id:
                errors.append(f"{where}: 不像一个 bundle id")
                continue
            app_count += 1
            # paths 是可选的：只写 name 的 App 就是「只用来显示名字」的条目。
            if not _check_keys(errors, where, app, APP_KEYS, required={"name"}):
                continue
            _check_str(errors, where + ".name", app.get("name"))
            paths = app.get("paths", [])
            if paths is not None:
                paths_total += _check_paths(errors, where + ".paths", paths, forbidden_roots)
                if paths:
                    path_apps += 1

    _report(errors, path)
    if errors:
        return 1

    print(f"OK: {path}")
    print(f"  schemaVersion: {data['schemaVersion']}")
    print(f"  directoryGroups: {len(groups)} 组 / {directory_count} 个目录名")
    print(f"  configFiles: {config_count} 个文件名")
    print(f"  apps: {app_count} 个（{path_apps} 个带专属路径，共 {paths_total} 条路径）")
    print(f"  scan: shallowRoots={scan['shallowRoots']}  shallowMaxDepth={scan['shallowMaxDepth']}"
          f"  appGroupRootMaxDepth={scan['appGroupRootMaxDepth']}")
    return 0


def _report(errors, path: Path) -> None:
    if errors:
        print(f"FAIL: {path}: {len(errors)} 个问题", file=sys.stderr)
        for message in errors:
            print(f"  - {message}", file=sys.stderr)


def main() -> int:
    target = Path(sys.argv[1]).expanduser().resolve() if len(sys.argv) > 1 else DEFAULT_PATH
    return check(target)


if __name__ == "__main__":
    raise SystemExit(main())
