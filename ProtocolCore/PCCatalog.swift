import Foundation

/// 目录参数值（v191，第三步）：catalogPlan 的四型参数
/// （Str / IntVal / Num / Bool，FULL-DIG §3.9 的 ParamValue 口径）
enum PCCatalogValue: Equatable {
    case string(String)
    case int(Int)
    case number(Double)
    case bool(Bool)

    var raw: Any {
        switch self {
        case .string(let s): return s
        case .int(let i): return i
        case .number(let d): return d
        case .bool(let b): return b
        }
    }

    /// allowedValues 比对用的字符串形态
    var stringForm: String {
        switch self {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .number(let d):
            return d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d)
        case .bool(let b): return b ? "true" : "false"
        }
    }
}

/// 目录字段声明（control_catalog.json 的 fields 一项）
struct PCCatalogField: Equatable {
    enum Kind: Equatable {
        case string, integer, number, bool

        init?(jsonType: String) {
            switch jsonType {
            case "string": self = .string
            case "integer": self = .integer
            case "number", "double": self = .number
            case "bool", "boolean": self = .bool
            default: return nil
            }
        }
    }

    let name: String
    let kind: Kind
    let required: Bool
    let allowedValues: [String]?
}

/// 目录条目（control_catalog.json 的 controls 一项）
struct PCCatalogEntry: Equatable, Identifiable {
    let id: String
    let label: String
    let category: String
    let path: String
    let dangerous: Bool
    /// 条目级权限门控（仅 vehicle_standby 非空：2261/2262/2263）
    let permissionIds: [String]
    /// 目录常量（声明序）：下发时填入同名字段、用户不可覆盖
    let constants: [(String, PCCatalogValue)]
    /// 字段声明（声明序）
    let fields: [PCCatalogField]
    let liveVerified: Bool

    static func == (a: PCCatalogEntry, b: PCCatalogEntry) -> Bool { a.id == b.id }

    func field(_ name: String) -> PCCatalogField? { fields.first { $0.name == name } }

    func constant(_ name: String) -> PCCatalogValue? {
        constants.first { $0.0 == name }?.1
    }

    /// 显隐（他的目录门控 + Lu fail-closed 口径）：无
    /// permissionIds 的条目恒可见；有门控的条目须权限表已
    /// 拉到（grantedIds 非 nil）且 id 全集命中才显示
    func visible(grantedIds: Set<String>?) -> Bool {
        if permissionIds.isEmpty { return true }
        guard let grantedIds else { return false }
        return permissionIds.allSatisfy { grantedIds.contains($0) }
    }
}

/// 长尾目录（v191，第三步）：hajirui control_catalog.json
/// 29 条资产（1.0.4 与 1.0.5 逐字节相同，md5 72be74d8…）
/// 随包 + CatalogCommandPlanKt.catalogPlan 校验链的 1:1 移植
/// （FULL-DIG §3.9 / §8；校验文案逐字取自 1.0.4 字节码串池）。
/// 仅 Lion 通道：条目经 HjAction.catalog 进 PCLionPlan →
/// 本文件的 plan() 组装 → PCLionClient.control 通用包装
/// {clientType, vin, seq} 下发 → 同一 Lion 确认机收尾。
enum PCCatalog {
    /// 公共保留字段集（<clinit> 定版）：目录常量不得占用、
    /// 用户参数不得覆盖
    static let reservedFields: Set<String> = [K.clientType, K.seq, K.vin]

    // MARK: - 资产加载

    static let entries: [PCCatalogEntry] = loadEntries()

    static func entry(_ id: String) -> PCCatalogEntry? {
        entries.first { $0.id == id }
    }

    static func label(for id: String) -> String {
        entry(id)?.label ?? id
    }

    /// 分类（资产声明序）：energy / body / cabin / assist
    static var categories: [String] {
        var seen: [String] = []
        for e in entries where !seen.contains(e.category) { seen.append(e.category) }
        return seen
    }

    static func entries(in category: String) -> [PCCatalogEntry] {
        entries.filter { $0.category == category }
    }

    private static func loadEntries() -> [PCCatalogEntry] {
        guard let url = Bundle.main.url(forResource: "control_catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = PCJson.parseObject(data),
              let controls = root["controls"] as? [String: Any] else { return [] }
        let raw = String(data: data, encoding: .utf8) ?? ""
        // 条目声明序 = id 在原文中的出现序
        func rawPos(_ id: String) -> String.Index {
            raw.range(of: "\"\(id)\"")?.lowerBound ?? raw.endIndex
        }
        let ids = controls.keys.sorted { rawPos($0) < rawPos($1) }
        var out: [PCCatalogEntry] = []
        for id in ids {
            guard let d = controls[id] as? [String: Any] else { continue }
            // 本条目在原文中的块范围（供字段/常量声明序扫描）
            let blockStart = raw.range(of: "\"\(id)\"")?.lowerBound ?? raw.startIndex
            let nextId = ids.drop(while: { $0 != id }).dropFirst().first
            let blockEnd = nextId.flatMap { raw.range(of: "\"\($0)\"", range: blockStart..<raw.endIndex)?.lowerBound } ?? raw.endIndex
            let block = raw[blockStart..<blockEnd]
            let fieldsMark = block.range(of: "\"fields\"")?.lowerBound

            func order(of name: String, in region: Substring?) -> Int {
                guard let region, let r = region.range(of: "\"\(name)\"") else { return Int.max }
                return region.distance(from: region.startIndex, to: r.lowerBound)
            }

            // 常量（constants 区在 fields 区之前）
            var constants: [(String, PCCatalogValue)] = []
            if let cmap = d["constants"] as? [String: Any] {
                let region = fieldsMark.map { block[block.startIndex..<$0] } ?? block[block.startIndex..<block.endIndex]
                for name in cmap.keys.sorted(by: { order(of: $0, in: region) < order(of: $1, in: region) }) {
                    if let v = catalogValue(cmap[name]) { constants.append((name, v)) }
                }
            }
            // 字段（fields 区内按声明序）
            var fields: [PCCatalogField] = []
            if let fmap = d["fields"] as? [String: Any] {
                let region = fieldsMark.map { block[$0..<block.endIndex] } ?? block[block.startIndex..<block.endIndex]
                for name in fmap.keys.sorted(by: { order(of: $0, in: region) < order(of: $1, in: region) }) {
                    guard let fd = fmap[name] as? [String: Any],
                          let kind = PCCatalogField.Kind(jsonType: PCJson.stringify(fd["type"]))
                    else { continue }
                    fields.append(PCCatalogField(
                        name: name, kind: kind,
                        required: (fd["required"] as? Bool) ?? false,
                        allowedValues: (fd["allowedValues"] as? [Any])?.map { PCJson.stringify($0) }))
                }
            }
            out.append(PCCatalogEntry(
                id: id,
                label: PCJson.stringify(d["label"]),
                category: PCJson.stringify(d["category"]),
                path: PCJson.stringify(d["path"]),
                dangerous: (d["dangerous"] as? Bool) ?? false,
                permissionIds: (d["permissionIds"] as? [Any])?.map { PCJson.stringify($0) } ?? [],
                constants: constants,
                fields: fields,
                liveVerified: (d["liveVerified"] as? Bool) ?? false))
        }
        return out
    }

    private static func catalogValue(_ v: Any?) -> PCCatalogValue? {
        switch v {
        case let s as String: return .string(s)
        case let b as Bool: return .bool(b)
        case let n as NSNumber:
            return Double(n.int64Value) == n.doubleValue ? .int(n.intValue) : .number(n.doubleValue)
        default: return nil
        }
    }

    // MARK: - catalogPlan 校验链（FULL-DIG §3.9 逐条）

    /// 校验 + 组装下发体（不含公共字段——公共包装
    /// {clientType, vin, seq} 由 PCLionClient.control 统一加）：
    /// 返回 (path, 声明字段（声明序）+ 常量 的有序键值对）
    static func plan(id: String, params: [String: PCCatalogValue]) throws -> (path: String, fields: [(String, Any)]) {
        guard let entry = entry(id) else {
            throw PCError(message: "未收录的长尾车控指令：\(id)")
        }
        // 路径白名单：仅 /asc/ 或 /sacs/ 前缀
        guard entry.path.hasPrefix("/asc/") || entry.path.hasPrefix("/sacs/") else {
            throw PCError(message: "目录路径不在允许范围内：\(entry.path)")
        }
        // 目录常量不得占用公共字段
        for (name, _) in entry.constants where reservedFields.contains(name) {
            throw PCError(message: "目录常量不能占用公共字段：\(name)")
        }
        // 用户参数：不得覆盖公共字段 / 目录常量；必须是声明过的字段
        for name in params.keys where reservedFields.contains(name) {
            throw PCError(message: "参数不能覆盖公共字段：\(name)")
        }
        for name in params.keys where entry.constant(name) != nil {
            throw PCError(message: "参数不能覆盖目录常量：\(name)")
        }
        let undeclared = params.keys.filter { entry.field($0) == nil }.sorted()
        if !undeclared.isEmpty {
            throw PCError(message: "目录里没有这些字段：\(undeclared.joined(separator: ", "))")
        }
        // 取值合并：声明字段（用户值）→ 常量填充/覆盖
        var values: [String: PCCatalogValue] = [:]
        for f in entry.fields {
            if let v = params[f.name] {
                try checkType(f, v)
                values[f.name] = v
            }
        }
        for (name, v) in entry.constants { values[name] = v }
        // 必填（合并常量后判定：sacs 的 code 由常量满足）
        for f in entry.fields where f.required && values[f.name] == nil {
            throw PCError(message: "缺少必填字段：\(f.name)")
        }
        // 枚举约束（对最终值判定）
        for f in entry.fields {
            guard let allowed = f.allowedValues, let v = values[f.name] else { continue }
            if !allowed.contains(v.stringForm) {
                throw PCError(message: "字段 \(f.name) 只能取 \(allowed.joined(separator: "/"))")
            }
        }
        // 组装：声明字段按声明序（有值才带），其后追加未被
        // 字段覆盖的常量（本资产 29 条的常量均为已声明字段，
        // 此支为口径完备）
        var pairs: [(String, Any)] = []
        var emitted = Set<String>()
        for f in entry.fields {
            if let v = values[f.name] {
                pairs.append((f.name, v.raw))
                emitted.insert(f.name)
            }
        }
        for (name, v) in entry.constants where !emitted.contains(name) {
            pairs.append((name, v.raw))
        }
        return (entry.path, pairs)
    }

    /// 类型必配（四型）：文案由字节码串池的片段拼成——
    /// 「字段 X 需要整数 / 需要 true 或 false / 需要有限数字」、
    /// 「字段 X 的数值必须是有限数」；字符串型不匹配走
    /// 「参数格式不匹配」
    private static func checkType(_ f: PCCatalogField, _ v: PCCatalogValue) throws {
        switch (f.kind, v) {
        case (.string, .string), (.integer, .int), (.bool, .bool):
            return
        case (.number, .int):
            return
        case (.number, .number(let d)):
            if !d.isFinite {
                throw PCError(message: "字段 \(f.name) 的数值必须是有限数")
            }
            return
        case (.integer, _):
            throw PCError(message: "字段 \(f.name) 需要整数")
        case (.bool, _):
            throw PCError(message: "字段 \(f.name) 需要 true 或 false")
        case (.number, _):
            throw PCError(message: "字段 \(f.name) 需要有限数字")
        case (.string, _):
            throw PCError(message: "参数格式不匹配")
        }
    }
}
