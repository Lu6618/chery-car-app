import Foundation

/// 从「当前车辆 + 车辆列表原始条目」自动拼出一份蓝牙钥匙配置。
///
/// 只做三件事，一件都不多做：
/// 1. 从车辆列表条目里抽 `customerData` 的 `bleMac` / `pairCodeType` / `bleNameType`；
/// 2. 用 `bleMac` 派生广播名后缀，**再和实车广播名核对**（对不上就报错，不硬写）；
/// 3. 产出一份能直接保存的 `BleKeyConfig`，并把每一步的判断写成 notes 给人看。
///
/// 刻意不做的：不从后缀反推原始 ID、不猜 `pairCodeType`、不编 VIN。
enum BleKeyConfigBuilder {

    struct Draft {
        var config: BleKeyConfig
        var notes: [String]
        var problems: [String]
        var rawEntryFound: Bool
        /// 原始条目留着，供二次构建（补上实车广播名后重新产出）使用
        var rawEntry: [String: Any]? = nil
    }

    /// 从一条车辆列表条目里抽蓝牙字段。`customerData` 既可能是 JSON 字符串
    /// 也可能是对象（服务端两种都下发过），两种都收。
    static func bleFields(from entry: [String: Any]) -> (raw: String?, pairCodeType: Int?, bleNameType: Int?) {
        var sources: [[String: Any]] = [entry]
        if let cd = parseCustomerData(entry["customerData"]) { sources.append(cd) }

        func firstString(_ keys: [String]) -> String? {
            for source in sources {
                for key in keys {
                    if let s = source[key] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty {
                        return s
                    }
                }
            }
            return nil
        }
        func firstInt(_ key: String) -> Int? {
            for source in sources {
                if let n = source[key] as? NSNumber { return n.intValue }
                if let s = source[key] as? String, let v = Int(s.trimmingCharacters(in: .whitespaces)) { return v }
            }
            return nil
        }

        return (
            firstString(["bleMac", "rawBLEIdentifier", "bleId", "bleID"]),
            firstInt("pairCodeType"),
            firstInt("bleNameType")
        )
    }

    private static func parseCustomerData(_ any: Any?) -> [String: Any]? {
        if let d = any as? [String: Any] { return d }
        if let s = any as? String, let data = s.data(using: .utf8) {
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        return nil
    }

    /// 已知字段 → 配置。`advertisedName` 给实车广播名（如 `CHR48F4634D1002`）时才做核对；
    /// 不给就只填派生值并标注「未与实车核对」。
    static func build(vin: String,
                      entry: [String: Any]?,
                      advertisedName: String? = nil,
                      exp: TimeInterval? = nil) -> Draft {
        var notes: [String] = []
        var problems: [String] = []
        var config = BleKeyConfig()
        config.vin = vin.uppercased()
        config.blePrefix = "CHR"

        guard let entry else {
            problems.append("车辆列表里没找到这台车（VIN 不匹配）")
            return Draft(config: config, notes: notes, problems: problems, rawEntryFound: false, rawEntry: nil)
        }

        let fields = bleFields(from: entry)
        if let raw = fields.raw, let normalized = BleKeyCore.normalizeId(raw) {
            config.rawBLEIdentifier = normalized
            notes.append("原始 BLE ID 来自 customerData.bleMac：\(normalized)")
        } else {
            problems.append("条目里没有可用的 bleMac（原始 BLE ID），这一步必须服务端给，不能拿广播名后缀替代")
        }

        if let pair = fields.pairCodeType {
            config.pairCodeType = pair
            if pair != 2 {
                notes.append("服务端 pairCodeType = \(pair)；本实现只验证了 2，配对码可能对不上")
            }
        } else {
            notes.append("条目里没有 pairCodeType；按配置里的 2 计算，若车端不是类型 2，配对码会失效")
        }

        if let nameType = fields.bleNameType {
            if nameType == 2 {
                notes.append("bleNameType = 2")
            } else {
                // 实车广播名已经用真实算法核对过；服务端这个字段与名字派生未必对应，
                // 所以只作说明，等后缀核对结果来定真假
                notes.append("服务端 bleNameType = \(nameType)（不是 2）；稍后用实车广播名核对后缀，通过就按类型 2 继续")
            }
        } else {
            notes.append("条目里没有 bleNameType（不阻塞，但少一重交叉校验）")
        }

        // 后缀：优先实车广播名，其次用原始 ID 派生
        if let name = advertisedName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            let suffix = name.uppercased().hasPrefix(config.blePrefix)
                ? String(name.uppercased().dropFirst(config.blePrefix.count))
                : name.uppercased()
            config.bleSuffix = suffix
            if let derived = BleKeyCore.derivedSuffix(forRaw: config.rawBLEIdentifier) {
                if derived == suffix {
                    notes.append("实车广播名 \(config.blePrefix)\(suffix) 与原始 ID 派生值一致 ✓")
                } else {
                    problems.append("实车广播名后缀 \(suffix) 与原始 ID 派生值 \(derived) 不一致")
                }
            }
        } else if let derived = BleKeyCore.derivedSuffix(forRaw: config.rawBLEIdentifier) {
            config.bleSuffix = derived
            notes.append("后缀用原始 ID 派生值 \(derived)；连接前仍建议与实车广播名核对一次")
        } else {
            problems.append("原始 ID 无效，算不出广播名后缀")
        }

        config.exp = exp ?? (Date().timeIntervalSince1970 + 365 * 24 * 3600)
        notes.append("有效期至 \(Self.dateText(config.exp))（可自行改 exp）")

        if config.bleSuffix.count != 12 { problems.append("后缀不是 12 位十六进制") }
        return Draft(config: config, notes: notes, problems: problems, rawEntryFound: true, rawEntry: entry)
    }

    /// 走一次车辆列表接口，自动挑出当前 VIN 的条目。
    /// 复用 `API` 里已与抓包对齐的两段实现（明文段 / 加密段）。
    static func auto(vin: String, advertisedName: String? = nil) async -> Draft {
        guard let sess = CheryAPI.loadSession(), !sess.vin.isEmpty else {
            var c = BleKeyConfig(); c.vin = vin.uppercased()
            return Draft(config: c, notes: [], problems: ["还没有登录会话，先登录再试"], rawEntryFound: false)
        }
        do {
            let list = try await CheryAPI.vehicleListRaw(sess)
            let hit = list.first { entry in
                let v = (entry["vin"] as? String) ?? ""
                return v.uppercased() == vin.uppercased()
            }
            if let hit {
                return build(vin: vin, entry: hit, advertisedName: advertisedName)
            }
            return build(vin: vin, entry: nil)
        } catch {
            var c = BleKeyConfig(); c.vin = vin.uppercased()
            return Draft(config: c, notes: [],
                         problems: ["车辆列表取不到：\((error as? LocalizedError)?.errorDescription ?? "\(error)")"],
                         rawEntryFound: false)
        }
    }


    /// 一键 + 实车核对：先按接口生成，再扫 5 秒广播比对后缀，并把配对码预览算出来。
    ///
    /// 三种结果：
    /// - 扫到同名后缀 → 后缀以实车为准（并已校验一致），附配对码预览
    /// - 扫到别的 CHR 设备但后缀不符 → 报问题，不保存
    /// - 什么都没扫到 → 保留派生后缀，明确标注"未与实车核对"
    static func autoScanned(vin: String, prefix: String = "CHR", seconds: Double = 5) async -> Draft {
        var draft = await auto(vin: vin)
        guard !draft.config.rawBLEIdentifier.isEmpty else { return draft }   // 连原始 ID 都没有，扫了也没用

        let samples = await BleKeyScanOnce().run(prefix: prefix, seconds: seconds)
        let derived = draft.config.bleSuffix

        if samples.isEmpty {
            draft.notes.append("5 秒内没扫到 \(prefix) 广播（蓝牙未开 / 不在车边 / 未授权）；后缀仍是派生值，连接前请再核对一次")
            return draft
        }

        if let hit = samples.first(where: { $0.suffix.caseInsensitiveCompare(derived) == .orderedSame }) {
            // 用实车广播名重建一次，build 里会做自洽校验
            draft = build(vin: vin, entry: draft.rawEntry, advertisedName: hit.name)
            draft.notes.append("实车广播 \(hit.name) 命中（RSSI \(hit.rssi)）")
            let fresh = hit.manufacturer.map { $0.prefix(4) } ?? Data()
            let nonceIsZero = fresh.count == 4 && fresh.allSatisfy { $0 == 0x00 }

            // 只有在「算法类型已确认 + 新鲜数有效」时才给预览；
            // 否则宁可说"算不了"，也不给一个看起来像真的假码。
            if fresh.count != 4 {
                draft.notes.append("这条广播没带厂商数据，配对码等连接时再算")
            } else if nonceIsZero {
                draft.problems.append("这轮广播的新鲜数是全零，算出的码没有意义（多为精简包或抓早了），站近一点重扫")
            } else if !draft.problems.isEmpty {
                draft.notes.append("新鲜数 \(BleKeyCore.hex(fresh))；配置还有问题，先不计算配对码预览")
            } else if let code = try? BleKeyCore.pairCode(rawId: draft.config.rawBLEIdentifier,
                                                          advertisement: hit.manufacturer ?? Data(),
                                                          pairCodeType: draft.config.pairCodeType) {
                let le = BleKeyCore.littleEndian(code.text).map { BleKeyCore.hex($0) } ?? "-"
                draft.notes.append("本轮新鲜数 \(BleKeyCore.hex(fresh))")
                draft.notes.append("配对码 主选 \(code.text) · 原始 ID · 类型 2（裸写 FFF1 = \(le)）")
                // 备选：有些车端实现用广播名后缀当输入（不合文档，但实测探针就这么算过）
                if let alt = try? BleKeyCore.pairCode(rawId: draft.config.bleSuffix,
                                                      advertisement: hit.manufacturer ?? Data(),
                                                      pairCodeType: draft.config.pairCodeType),
                   alt.text != code.text {
                    draft.notes.append("配对码 备选 \(alt.text) · 广播名后缀口径（不合文档，主选不通过时再试）")
                }
            } else {
                draft.notes.append("这条广播算不出确定码（可能落入随机兜底），连接时会重新取")
            }
            return draft
        }

        // 有 CHR 设备但后缀全不匹配
        let seen = samples.prefix(3).map { "\($0.suffix)(\($0.rssi))" }.joined(separator: "、")
        draft.problems.append("扫到的广播后缀与派生值不一致：派生 \(derived)，实车 \(seen)")
        draft.notes.append("检查是否站在本车旁边；若实车确实是 \(seen)，说明原始 ID 取错了")
        return draft
    }

    static func dateText(_ epoch: TimeInterval) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: epoch))
    }
}