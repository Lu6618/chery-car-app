import Foundation

/// 轨迹点（v189）
struct PCTripPoint: Equatable {
    let lat: Double
    let lon: Double
}

/// 行程记录（v189，hajirui domain/Trip 的 1:1 移植）：字段集
/// 与他的域模型逐项对齐——id / date / startAt / endAt / km /
/// minutes / fuel / avgSpeed / maxSpeed / points / startPlace /
/// endPlace。**没有 elecKwh**（v170 我方的单次用电量候选键
/// 扫描按蓝图删除，他的模型无此字段）
struct PCTripRecord: Equatable, Identifiable {
    let id: String
    let date: String
    let startAt: String
    let endAt: String
    let km: Double
    let minutes: Double
    /// 本程用油量（L）：只在可信时有值（见 mapper 的可信度
    /// 守卫）；nil = 不显示用油量/油耗（与他的 fuelPer100km
    /// 为 nil 时不显示同口径）
    let fuel: Double?
    let avgSpeed: Double?
    let maxSpeed: Double?
    /// 轨迹点（Lion 最近一趟详情补点时由展示层回填，故 var）
    var points: [PCTripPoint]
    let startPlace: PCTripPoint?
    let endPlace: PCTripPoint?

    /// 百公里油耗（他的 Trip.getFuelPer100km 口径）：fuel>0
    /// 且 km>0 时 = fuel/km×100，否则 nil
    var fuelPer100km: Double? {
        guard let fuel, fuel > 0, km > 0 else { return nil }
        return fuel / km * 100
    }
}

/// 行程开关状态（v189，hajirui TripSwitch 口径）
struct PCTripSwitch {
    let switchOn: Bool?
    let positionOn: Bool?
}

/// 行程映射（v189，hajirui TripWireKt.toTrip + 两通道
/// TripRecordMapper 的移植）：双通道共用 toTrip，差异在
/// 入参——idKey（Lion "id" / Vck "keyId"）、minutesOf
/// （Lion 读 runningTime / Vck 读 distance）、speedScale
/// （Lion ×10.0 / Vck ×1.0，字节码确证）、places（Lion 读
/// startPlace/endPlace、Vck 不读）。**无 468.3 哨兵守卫**
/// （他的 mapper 没有，v171 我方归一化按蓝图删除）
enum PCTripMapper {
    static func toTrip(_ r: [String: Any], idKey: String,
                       minutesKey: String, speedScale: Double,
                       places: Bool) -> PCTripRecord? {
        guard let start = PCJson.text(r[K.startTime]), !start.isEmpty else { return nil }
        let end = PCJson.text(r[K.endTime]) ?? ""
        let km = PCJson.number(r[K.mileage]) ?? 0
        let minutes = PCJson.number(r[minutesKey])
            ?? minutesBetween(start, end) ?? 0
        let id = PCJson.text(r[idKey]) ?? "\(start)|\(km)"
        let date = PCJson.text(r[PCK.curDate]) ?? String(start.prefix(10))
        let avg = PCJson.number(r[K.avgSpeed]).map { $0 * speedScale }
        let max = PCJson.number(r[K.maxSpeed]).map { $0 * speedScale }
        let pts: [PCTripPoint] = (r[K.points] as? [[String: Any]] ?? []).compactMap { p in
            guard let la = PCJson.number(p[K.lat]), let lo = PCJson.number(p[K.lon]) else { return nil }
            return PCTripPoint(lat: la, lon: lo)
        }
        return PCTripRecord(
            id: id, date: date, startAt: start, endAt: end,
            km: km, minutes: minutes,
            fuel: credibleFuel(PCJson.number(r[K.fuelConsumption]), km: km),
            avgSpeed: avg, maxSpeed: max, points: pts,
            startPlace: places ? placeOf(PCJson.text(r[PCK.startPlace])) : nil,
            endPlace: places ? placeOf(PCJson.text(r[PCK.endPlace])) : nil)
    }

    /// 用油量可信度守卫（Lu 2026-12-03 定版，针对 v188 真机
    /// bug）：fuelConsumption 在已结算记录里是本程油耗（抓包
    /// 8 条实证，比值 7.3–18.9 L/100km）；但未结算/异常记录
    /// 会带回油箱存量量级的值（49.47 L ≈ 当时存量 49.5 L，
    /// 隐含油耗 499.7 L/100km，物理不可能）。判据：隐含
    /// 百公里油耗 ≤ 50 L/100km（即 fuel ≤ km × 0.5）才可信；
    /// 不可信 → nil（不显示，绝不拿存量冒充本程油耗）。
    /// 抓包 8 条记录最高 18.9，全数通过
    static func credibleFuel(_ raw: Double?, km: Double) -> Double? {
        guard let raw, raw > 0, km > 0 else { return nil }
        guard raw <= km * 0.5 else { return nil }
        return raw
    }

    static func minutesBetween(_ start: String, _ end: String) -> Double? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let a = f.date(from: start), let b = f.date(from: end) else { return nil }
        return b.timeIntervalSince(a) / 60
    }

    /// "lon,lat" 串 → 点（他的 placeOf 口径）
    static func placeOf(_ s: String?) -> PCTripPoint? {
        guard let s else { return nil }
        let parts = s.split(separator: ",")
        guard parts.count == 2, let lo = Double(parts[0]), let la = Double(parts[1]) else { return nil }
        return PCTripPoint(lat: la, lon: lo)
    }
}

/// 行程服务（v189）：按通道分发到 Lion / Vck 的行程端点，
/// 记录统一经 PCTripMapper 映射
enum PCTrips {
    static func dayTrips(creds: StoredCredentials, date: String) async throws -> [PCTripRecord] {
        switch creds.channel {
        case .lion:
            let client = PCLionClient(session: PCLionSession(creds: creds))
            let reply = try await client.driveDay(date: date)
            guard reply.code == "000000" else {
                throw PCError(message: reply.serverMessage.isEmpty
                    ? "行程获取失败 code=\(reply.code)" : reply.serverMessage)
            }
            let list = (reply.bodyObject?[K.dataList] as? [[String: Any]]) ?? []
            return list.compactMap {
                PCTripMapper.toTrip($0, idKey: PCK.id, minutesKey: PCK.runningTime,
                                    speedScale: 10.0, places: true)
            }.filter { !$0.startAt.isEmpty }
        case .vck:
            let client = PCVckClient(creds: creds)
            let raw = try await client.tripsOneDay(date: date)
            return raw.compactMap {
                PCTripMapper.toTrip($0, idKey: K.keyId, minutesKey: PCK.distance,
                                    speedScale: 1.0, places: false)
            }.filter { !$0.startAt.isEmpty }
        default:
            throw PCError(message: "暂不支持该平台车型，车控尚未接入")
        }
    }

    /// 最近一趟详情（Lion）：只读 mileage + points（他的
    /// last() 口径，无车速字段）；补轨迹点用，失败返回 nil
    static func lastDetail(creds: StoredCredentials) async -> (km: Double, points: [PCTripPoint])? {
        guard creds.channel == .lion else { return nil }
        let client = PCLionClient(session: PCLionSession(creds: creds))
        guard let reply = try? await client.driveLastDetail(), reply.code == "000000",
              let body = reply.bodyObject else { return nil }
        let km = PCJson.number(body[K.mileage])
            ?? PCJson.number(body[PCK.distance]) ?? 0
        let pts: [PCTripPoint] = (body[K.points] as? [[String: Any]] ?? []).compactMap { p in
            guard let la = PCJson.number(p[K.lat]), let lo = PCJson.number(p[K.lon]) else { return nil }
            return PCTripPoint(lat: la, lon: lo)
        }
        return (km, pts)
    }

    /// 行程日期列表（Lion）：drive/record {vin} → dataList[].date
    static func dates(creds: StoredCredentials) async throws -> [String] {
        guard creds.channel == .lion else { return [] }
        let client = PCLionClient(session: PCLionSession(creds: creds))
        let reply = try await client.driveDates()
        guard reply.code == "000000" else {
            throw PCError(message: reply.serverMessage.isEmpty
                ? "行程日期获取失败 code=\(reply.code)" : reply.serverMessage)
        }
        let list = (reply.bodyObject?[K.dataList] as? [[String: Any]]) ?? []
        return list.compactMap { PCJson.text($0[PCK.dateField]) }
    }

    static func switchState(creds: StoredCredentials) async throws -> PCTripSwitch {
        switch creds.channel {
        case .lion:
            let client = PCLionClient(session: PCLionSession(creds: creds))
            let reply = try await client.driveState()
            guard reply.code == "000000", let body = reply.bodyObject else {
                throw PCError(message: "行程开关状态获取失败")
            }
            return PCTripSwitch(
                switchOn: PCJson.intOf(body[K.switchState]).map { $0 == 1 },
                positionOn: PCJson.intOf(body[PCK.positionSwitchState]).map { $0 == 1 })
        case .vck:
            let client = PCVckClient(creds: creds)
            let d = try await client.tripSwitchData()
            return PCTripSwitch(
                switchOn: PCJson.intOf(d[K.switchState]).map { $0 == 1 },
                positionOn: PCJson.intOf(d[PCK.positionSwitchState]).map { $0 == 1 })
        default:
            throw PCError(message: "暂不支持该平台车型，车控尚未接入")
        }
    }

    static func setSwitch(creds: StoredCredentials, on: Bool) async throws {
        switch creds.channel {
        case .lion:
            let client = PCLionClient(session: PCLionSession(creds: creds))
            let reply = try await client.driveSet(on: on)
            guard reply.code == "000000" else {
                throw PCError(message: reply.serverMessage.isEmpty
                    ? "行程开关设置失败 code=\(reply.code)" : reply.serverMessage)
            }
        case .vck:
            let client = PCVckClient(creds: creds)
            _ = try await client.tripSwitchOperate(on: on)
        default:
            throw PCError(message: "暂不支持该平台车型，车控尚未接入")
        }
    }
}
