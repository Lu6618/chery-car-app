import Foundation

/// 车况 → Snapshot 映射（v189，hajirui LionMapper / VckMapper
/// 的移植，两通道共用一份、差异点按 FULL-DIG 区分）：
/// - 电量：electricitySurplus 直读（无 65535 哨兵过滤、无
///   clamp、无 soc 回退——他的口径，与 v169 我方映射不同）
/// - 纯电续航：Wltc → plain → Cltc → pureElectricRange
/// - 综合续航：Lion 先 comprehensive 族、Vck 先 fuelMileage 族
/// - 胎压：双键族（短键 bar / 长键 kPa）统一归一——值 >500
///   无效、>5.0 视为 kPa 除以 100、其余为 bar
/// - 空调温度须落进车厢温度范围（<clinit> 候选界 5.0–50.0）
/// - 座椅键族：Lion 主驾带 m 前缀 *2 变体、Vck 主驾无前缀
///   （FULL-DIG §4 的两通道差异）；后排同为 *2 变体
/// - **没有充电状态 / 平均电耗 / 胎温的映射**（他的 Snapshot
///   无此三项，UI 已收口）
enum PCMapper {
    static func snapshot(from body: [String: Any], channel: PCChannel, vehicleId: String) -> PCSnapshot {
        var s = PCSnapshot()
        s.channel = channel
        s.vehicleId = vehicleId

        // 原始字段（字符串化）整表带走，展示层细粒度读
        var raw: [String: String] = [:]
        for (k, v) in body { raw[k] = PCJson.stringify(v) }
        s.rawFields = raw

        func num(_ key: String) -> Double? { PCJson.number(body[key]) }
        func firstNum(_ keys: [String]) -> Double? {
            for k in keys { if let v = num(k) { return v } }
            return nil
        }
        func str(_ key: String) -> String? {
            let v = PCJson.stringify(body[key])
            return v.isEmpty ? nil : v
        }

        // 更新时间：time → acquisitionTime → uploadTime
        s.updatedAt = parseTime(str(K.time) ?? str(PCK.acquisitionTime) ?? str(PCK.uploadTime))

        // 续航
        s.rangeEv = firstNum([K.elecMileageWltc, K.elecMileage, K.elecMileageCltc, K.pureElecRange])
        if channel == .vck {
            s.rangeTotal = firstNum([PCK.fuelMileage, PCK.fuelMileageCltc,
                                     PCK.comprehensiveMileageWltc, PCK.comprehensiveMileage,
                                     PCK.comprehensiveMileageCltc, K.mileageSurplus])
            s.rangeFuel = firstNum([PCK.fuelMileage, PCK.fuelMileageCltc, K.mileageSurplus])
        } else {
            s.rangeTotal = firstNum([PCK.comprehensiveMileageWltc, PCK.comprehensiveMileage,
                                     PCK.comprehensiveMileageCltc, K.mileageSurplus,
                                     PCK.fuelMileage, PCK.fuelMileageCltc])
            s.rangeFuel = firstNum([PCK.fuelMileage, PCK.fuelMileageCltc, K.mileageSurplus])
        }

        // 电量 / 油量 / 电池温度 / 平均油耗
        s.batteryPercent = num(K.elecSurplus)
        s.batteryTemp = num(PCK.batteryTemperature)
        s.fuelPercent = num(K.oilSurplus)
        if let avg = num(K.averageFuel) ?? num(K.avgFuel), avg > 0, avg < 3.4e38 {
            s.averageFuel = avg
        }

        // 胎压（双键族归一）
        s.tirePressures = PCTirePressures(
            frontLeft: tire(body, short: PCK.lFrontTyre, long: K.leftFrontTyrekPa),
            frontRight: tire(body, short: PCK.rFrontTyre, long: K.rightFrontTyrekPa),
            rearLeft: tire(body, short: PCK.lRearTyre, long: K.leftRearTyrekPa),
            rearRight: tire(body, short: PCK.rRearTyre, long: K.rightRearTyrekPa))

        s.odometerKm = num(K.odometer)

        // 定位：(0,0) 视为无
        if let la = num(K.lat), let lo = num(K.lon), !(la == 0 && lo == 0) {
            s.latitude = la
            s.longitude = lo
        }

        // 门锁
        if let dl = str(K.doorLock) { s.doorsLocked = (dl == "0") }

        // 车窗聚合（逐窗状态 → 全关 / 全通风）
        let winKeys = [K.frontLeftWindowState, K.frontRightWindowState,
                       K.backLeftWindowState, K.backRightWindowState]
        let winVals = winKeys.compactMap { str($0) }
        if !winVals.isEmpty {
            let closedSet: Set<String> = ["0", "2", "8", "255", "0xFF"]
            let ventSet: Set<String> = ["1", "9"]
            s.windowsClosed = winVals.allSatisfy { closedSet.contains($0) }
            s.windowsVent = winVals.allSatisfy { ventSet.contains($0) }
        }

        // 天窗
        s.sunroof = PCSunroofState.fromCondition(operate: str(K.sunroofOperateState),
                                                 state: str(K.sunroofState))

        // 尾门：trunkDoor 优先，Lion 另有 liftgateOperateState
        if let td = str(K.trunkDoor) {
            s.trunkOpen = (td == "1")
        } else if let lg = str(PCK.liftgateOperateState) {
            s.trunkOpen = (lg == "1")
        }

        // 空调：airState "0" = 开（两通道同口径，与命令枚举相反）
        if let air = str(K.airState) { s.climateOn = (air == "0") }
        if let t = num(K.lAreaTemp), t >= 5.0, t <= 50.0 { s.climateTemp = t }
        s.cabinTemp = num(PCK.inCarTemperature)

        // 座椅（档位整数；65535 已在客户端层剔除，这里再防一手）
        func seatLevel(_ keys: [String]) -> Int? {
            for k in keys {
                if let v = num(k), v != 65535 { return Int(v) }
            }
            return nil
        }
        let heatDriver: [String] = channel == .vck
            ? [K.dSeatHeatingState] : [PCK.mSeatHeatingState2, K.dSeatHeatingState]
        let ventDriver: [String] = channel == .vck
            ? [K.dSeatVentilateState] : [PCK.mSeatVentilateState2, K.dSeatVentilateState]
        if let v = seatLevel(heatDriver) { s.seatHeat[.driver] = v }
        if let v = seatLevel([K.pSeatHeatingState]) { s.seatHeat[.passenger] = v }
        if let v = seatLevel([PCK.lSeatHeatingState2]) { s.seatHeat[.rearLeft] = v }
        if let v = seatLevel([PCK.rSeatHeatingState2]) { s.seatHeat[.rearRight] = v }
        if let v = seatLevel(ventDriver) { s.seatVent[.driver] = v }
        if let v = seatLevel([K.pSeatVentilateState]) { s.seatVent[.passenger] = v }
        if let v = seatLevel([PCK.lSeatVentilateState2]) { s.seatVent[.rearLeft] = v }
        if let v = seatLevel([PCK.rSeatVentilateState2]) { s.seatVent[.rearRight] = v }

        // 发动机 / 方向盘加热 / 前除霜 / 空气净化 / 哨兵
        if let e = str(K.engineState) { s.engineOn = (e == "1") }
        if let w = str(PCK.steeringWheelState) { s.steeringOn = (w == "1") }
        if let f = str(PCK.fWinHeatingState) { s.frontDefrost = (f == "1") }
        if let a = str(PCK.airPurification) { s.airPurifyOn = (a == "1") }
        if let m = str(K.sentinelMode) { s.sentinelOn = (m == "1") }

        // 本次实际带回的规范字段集
        var present = Set<String>()
        if s.rangeTotal != nil { present.insert("rangeTotal") }
        if s.rangeFuel != nil { present.insert("rangeFuel") }
        if s.rangeEv != nil { present.insert("rangeEv") }
        if s.batteryPercent != nil { present.insert("batteryPercent") }
        if s.fuelPercent != nil { present.insert("fuelPercent") }
        if s.averageFuel != nil { present.insert("averageFuel") }
        if s.odometerKm != nil { present.insert("odometerKm") }
        if s.hasLocation { present.insert("location") }
        if s.doorsLocked != nil { present.insert("doorsLocked") }
        if s.windowsClosed != nil { present.insert("windowsClosed") }
        if s.sunroof != .unknown { present.insert("sunroof") }
        if s.trunkOpen != nil { present.insert("trunkOpen") }
        if s.climateOn != nil { present.insert("climateOn") }
        if !s.seatHeat.isEmpty { present.insert("seatHeat") }
        if s.engineOn != nil { present.insert("engineOn") }
        if s.sentinelOn != nil { present.insert("sentinelOn") }
        s.fields = present

        return s
    }

    /// 单轮胎压归一：短键（bar）优先、长键（kPa）兜底；
    /// 值 >500 无效、>5.0 按 kPa 除以 100、其余即 bar
    private static func tire(_ body: [String: Any], short: String, long: String) -> Double? {
        let v = PCJson.number(body[short]) ?? PCJson.number(body[long])
        guard let v, v > 0, v <= 500 else { return nil }
        return v > 5.0 ? v / 100.0 : v
    }

    /// 车况时间解析：epoch（秒/毫秒）或 "yyyy-MM-dd HH:mm:ss"
    static func parseTime(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        if let v = Double(s) {
            return Date(timeIntervalSince1970: v > 1e12 ? v / 1000 : v)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}
