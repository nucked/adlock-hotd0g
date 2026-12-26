# 内置规则（`docs/RULES.md`）

AdLock 的内置扫描规则全部放在一个 JSON 数据文件里，Swift 代码只负责匹配逻辑：

| 位置 | 说明 |
|---|---|
| `Sources/Rules/ad_rules.json` | **规则数据源文件**（唯一要改的地方） |
| `AdLock.app/ad_rules.json` | 构建后被打包进 App Bundle 的那份（Xcode 同步组自动复制） |
| `Sources/AdRulesData.swift` | `AdRuleData`（JSON 的 Codable 镜像）与 `loadBundled()` |
| `Sources/AdRules.swift` | 分类、路径校验等逻辑 + 少量固定 OS 常量（`sentinelName`、容器根）；从运行时快照取当前生效规则 |
| `Sources/RulePacks.swift` | 第三方规则包：解析/校验/合并、`RulePackStore`、`RuleRuntime` 快照 |
| `scripts/check-rules.py` | 改完 JSON 后的校验脚本；构建脚本也会自动跑 |
| `docs/example-rule-pack.json` | 可在 App 内导入的第三方 JSON 模板 |

改**内置**的 `Sources/Rules/ad_rules.json` 需要**重新构建 / 签名 / 安装**。
App 里「自定义 → 第三方规则包」导入的 JSON **不用重装**，见下面
[「App 内导入第三方规则包」](#app-内导入第三方规则包不用重装)。

```sh
python3 scripts/check-rules.py          # 校验（也可以传文件路径）
bash scripts/build-unsigned-ipa.sh      # 构建（会自动再跑一次校验）
```

> 内置文件当前是 **`schemaVersion 2`**。旧版（v1，所有字段平铺在顶层）已废弃；
> 代码只认 `schemaVersion == 2`。严格 JSON：没有注释、不能有尾逗号、不能重复 key。

See [App 内导入第三方规则包](#app-内导入第三方规则包不用重装) for runtime rule packs
(imported in the app, no rebuild).

---

## App 内导入第三方规则包（不用重装）

「自定义」页底部有 **第三方规则包** 区块：

- 点 **导入第三方规则 JSON…** 从「文件」里选 `.json`（可多选）；也可以把 `.json`
  直接放进 **文件 → AdLock → RulePacks/**（即 `Documents/RulePacks/`）。
- 导入前会先校验格式；通过后文件存入 `Documents/RulePacks/`。列表显示每个包的条数，
  解析失败的包标红并给出原因，不会影响其它包和内置规则。
- 左滑「删除」删掉包文件。改了/删了要重新点「扫描」（导入后如果已有扫描结果会自动重扫）。
- 规则在**启动**时、进入「自定义」页时、以及**每次扫描前**都会重新读取
  `Documents/RulePacks/` 并合并；不需要重新签名或重装 App。
- 删除规则包不会自动恢复已经锁定的目录；有已锁条目时先在扫描列表里恢复再删。

### 第三方 JSON 格式

跟内置文件相同的 `schemaVersion: 2`，但**只允许**下面这些分区：

| 分区 | 是否必填 |
|---|---|
| `schemaVersion` | 必填，必须是 `2` |
| `about` | 可选，说明文字 |
| `directoryGroups` | 可选：加通用广告目录名（`category` + `names`） |
| `configFiles` | 可选：`names` / `patternExtensions` |
| `apps` | 可选：`<bundleID>` → `{name?, paths?}` |

- **不要带** `scan` / `protection` / `heuristics`：这三块只有内置文件能改，第三方包里出现会被拒
  （安全边界不能被导入包改掉）。
- 至少得有一条规则（目录名 / 配置文件名 / App 路径），否则也拒绝。
- `directoryGroups[].names` 的目录名和 `configFiles.names` 的文件名允许使用原始大小写；导入时统一转成小写匹配，标签内容不变。同一规则包中大小写不同但折叠后相同的名称仍会被判为重复；
  内置规则文件继续使用小写 key；
  `apps` 的 bundle id 要含点；`paths[].relativePath` 必须是相对容器根的安全路径
  （无前导 `/`、无 `..`）。schemaVersion 不是 2、字段类型不对、顶层有未知字段都会拒绝。

最小示例（给一个 App 加一条开屏路径 + 一个通用目录名）：

```json
{
  "schemaVersion": 2,
  "about": "第三方规则包示例",
  "directoryGroups": [
    { "category": "第三方", "names": { "foo_ad_cache": "Foo 开屏广告缓存" } }
  ],
  "apps": {
    "com.example.foo": {
      "name": "Foo",
      "paths": [
        { "relativePath": "Library/Caches/SplashAd", "label": "Foo 开屏广告" }
      ]
    }
  }
}
```

仓库里还有一份可导入的模板：`docs/example-rule-pack.json`。

### 合并规则（后写的覆盖先写的）

`Documents/RulePacks/` 下的 `.json` 按文件名排序依次合并到内置规则之上：

- `directoryGroups`：追加；同名目录名以靠后的标签为准（也可以覆盖内置的标签）。
- `configFiles.names`：同名覆盖；`patternExtensions`：取并集。
- `apps`：按 bundle id **忽略大小写**合并到已有条目：给了 `name` 就覆盖名字；`paths` 追加，
  同一个 `relativePath` 就更新它的标签，其余原有路径保留。新 App 没给 `name` 时显示名用 bundle id。
- `scan` / `protection` / `heuristics`：永远保持内置，不受第三方包影响。
- 一个包内部重复的目录名 / 同一 App 的重复路径会被拒绝；跨包或和内置同名则是「覆盖」。
- 导入的包可以在「日志」页看到每个包的生效情况及解析失败原因。


---

## 一眼看懂的骨架

```json
{
  "schemaVersion": 2,
  "about": "说明文字（可选，不影响逻辑）",

  "scan":       { "shallowRoots": [...], "shallowMaxDepth": 3, "appGroupRootMaxDepth": 2 },
  "protection": { "protectedIdentifiers": [...], "ignoredAppGroupPrefixes": [...],
                  "neverTouchNames": [...], "forbiddenTargetNames": [...],
                  "forbiddenRelativeRoots": [...] },
  "heuristics": { "directoryNameModifiers": [...], "adTokens": ["ad","ads"],
                  "splashTokens": ["splash","launch"] },

  "directoryGroups": [
    { "category": "快手 / Kwai", "names": { "ksadsdk": "快手广告 SDK (KSAdSDK)" } },
    { "category": "应用自有广告缓存目录名", "names": { "wbad_cache": "微博开屏广告缓存 (wbad_cache)" } }
  ],

  "configFiles": { "patternExtensions": ["json","plist"],
                   "names": { "splash_ad.json": "开屏广告配置 (JSON)" } },

  "apps": {
    "com.sina.weibo": {
      "name": "微博",
      "paths": [
        { "relativePath": "Library/Caches/wbad_cache", "label": "微博开屏广告缓存 (wbad_cache)" }
      ]
    },
    "com.smzdm.client.ios": { "name": "什么值得买" }
  }
}
```

### 顶层字段一览

| 字段 | 类型 | 作用 |
|---|---|---|
| `schemaVersion` | int | 必须是 `2` |
| `about` | string（可选） | 说明文字，不参与逻辑 |
| `scan` | object | 扫描范围/深度 |
| `protection` | object | 安全边界：哪些容器/目录不碰 |
| `heuristics` | object | 启发式分类用的 token 列表 |
| `directoryGroups` | array | **通用广告目录名**，按厂商分组，`category` + `names`（小写目录名 → 标签） |
| `configFiles` | object | **单文件广告配置**：`names`（小写文件名 → 标签）、`patternExtensions`（启发式允许的扩展名） |
| `apps` | object | **按 App 的记录**：bundle id → `{name, paths}` |

### 子字段说明

**`scan`**

| 字段 | 作用 |
|---|---|
| `shallowRoots` | 每个容器里要浅扫的子目录：`Documents`、`Library/Caches`、`Library/Application Support`、`tmp` |
| `shallowMaxDepth` | 上述目录往下最多匹配几层（子文件 = 第 1 层），默认 3 |
| `appGroupRootMaxDepth` | AppGroup 容器从根开始扫几层，默认 2 |

**`protection`**（安全边界，一般不要动）

| 字段 | 作用 |
|---|---|
| `protectedIdentifiers` | **整个容器都不扫**的 bundle id（系统 App 等） |
| `ignoredAppGroupPrefixes` | AppGroup 标识前缀命中就跳过（代理/VPN 等共享组） |
| `neverTouchNames` | 目录名在这个表里就**不匹配也不往下进**（如 `webkit`、`snapshots`） |
| `forbiddenTargetNames` | 路径最后一段是这些名字就**不允许作为锁目标**（如 `documents`、`caches`） |
| `forbiddenRelativeRoots` | 不能整体锁的相对路径（如 `library/caches`；`""` 表示容器根） |

**`heuristics`**（通常不用动）

- `directoryNameModifiers` + `adTokens`：目录名按 `_ - . 空格` 和 camelCase 切成 token，
  只要含一个 `adTokens`（`ad`/`ads`）且含一个 modifier（`sdk`/`splash`/`launch`/`cache`/…），
  就命中，标签为「广告缓存目录 (原名)」。
- `splashTokens` + `adTokens`：单文件名 token 同时有 ad 和 splash/launch，且扩展名在
  `configFiles.patternExtensions` 里 → 「开屏广告配置 (原名)」。
- 这些 token 全部按小写比较。

**`apps`** 里每个条目：

```json
"com.sina.weibo": {
  "name": "微博",
  "paths": [
    { "relativePath": "Library/Caches/wbad_cache", "label": "微博开屏广告缓存 (wbad_cache)" }
  ]
}
```

| 字段 | 作用 |
|---|---|
| `name` | 显示名；bundle id 的大小写随意（`AdRules.displayName` 查找时统一转小写） |
| `paths`（可选） | 该 App 专属的候选路径；**相对容器根**，例如 `Library/Caches/...`；只有路径真实存在才会出现在扫描结果 |
| `paths[].label` | 界面标签（必填，中文） |

- `paths` 可以省略（例如 `com.smzdm.client.ios` 只有 `name`，用于白名单/显示名）。
- `relativePath` 不要以 `/` 开头、不要 `..`、不要写成绝对路径（容器 UUID 会变；绝对路径只能在 App 的「自定义」页加）。
- 同一个 App 下 `relativePath` 不要重复。同一个目录名不要出现在两个 `directoryGroups` 里。
- bundle id 查找用原样大小写；找不到时会**忽略大小写**再查一次。

---

## 常见添加：改哪里？

### 1. 通用广告缓存目录名（任何 App 里都会匹配）

在 `directoryGroups` 的**对应厂商分类**的 `names` 里加一行（key 全小写）：

```json
{ "category": "应用自有广告缓存目录名",
  "names": {
    "wbad_cache": "微博开屏广告缓存 (wbad_cache)",
    "wbad_data_cache": "微博广告数据缓存 (wbad_data_cache)",
    "new_sdk_cache": "新广告 SDK 缓存"
  } }
```

- 匹配是**目录名全等**（把磁盘上的名字转小写后比对），查不到才走 `heuristics`。
- 新厂商就新增一个 group 对象，`category` 分类名不能重复（它只影响 JSON 可读性，
  加载时所有 group 的 `names` 会合并成一张表）。
- 例：`wbad_cache` 切成 `wbad` + `cache`，没有 `ad` token，所以启发式认不出，
  **必须**显式写进 `directoryGroups`（微博的真实缓存就是这样加进去的）。

### 2. 某个 App 的专属路径（只对该 bundle id 生效）

在 `apps` 里找/新建该 bundle id 的条目，往 `paths` 数组加：

```json
"com.sina.weibo": {
  "name": "微博",
  "paths": [
    { "relativePath": "Library/Caches/wbad_cache", "label": "微博开屏广告缓存 (wbad_cache)" }
  ]
}
```

- *新 App* 就新增一个 `"bundle.id": { "name": "App 名", "paths": [...] }`。
- 别忘了 `name`；只写 `name` 不写 `paths` 也行（只用于显示名）。

### 3. 单个广告配置文件（JSON / plist）

在 `configFiles.names` 里加**含扩展名的小写文件名**：

```json
"configFiles": {
  "patternExtensions": ["json", "plist"],
  "names": { "splash_ad.json": "开屏广告配置 (JSON)" }
}
```

另外启发式：文件名 token 同时有 ad 和 splash/launch，且扩展名在 `patternExtensions` 里，也会命中。

### 4. 改 App 显示名

改 `apps.<bundle id>.name`。

---

## 改完怎么确认

1. `python3 scripts/check-rules.py` 输出 `OK: ...`（并列出各组条数）。
2. 构建；确认 `AdLock.app/ad_rules.json` 在 Bundle 里。
3. 安装后打开 App → 看「日志」页首行 `规则已载入：目录名 91，配置文件名 15，专属 App 27（69 条路径）`（有第三方包时会再列每个包）。
4. 点「扫描」。新加的目录/路径应出现在对应 App 的条目里。
5. 若 App 启动即崩并提示「内置规则文件 … 解析失败」：JSON 有语法/字段问题，跑校验脚本看细节。

> 条数会随你加规则变化；上面的数字是当前文件的值。

## 和「自定义路径」「白名单」的区别

- **本文件**：随 App 打包的内置规则，改完要重装。
- App 里的「自定义」页：运行时保存在 UserDefaults 的
  `com.muzifafa.adlock.customPaths.v1`，填**绝对路径**，只对当前容器 UUID 有效。
- 白名单（`com.muzifafa.adlock.whitelistRules.v1`）：排除某个 App/路径不让锁，默认为空，由用户在 App 内手动添加。
