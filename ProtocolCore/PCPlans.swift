import Foundation

/// 期望工厂（v189）：动作 → 回读谓词 + 标签（他的 Expectation
/// 口径：温度容差 0.2℃、座椅比档位、天窗比 settle 态）
enum PCExpectations {
    static func make(_ action: HjAction) -> PCExpectation? {
        switch action {
        case .lock:
            return PCExpectation(label: "车已锁") { $0.doorsLocked == true }
        case .unlock:
            return PCExpectation(label: "车已解锁") { $0.doorsLocked == false }
        case .engineStart:
            return PCExpectation(label: "发动机已启动") { $0.engineOn == true }
        case .engineStop:
            return PCExpectation(label: "发动机已熄火") { $0.engineOn == false }
        case .windowsClose:
            return PCExpectation(label: "车窗已关闭") { $0.windowsClosed == true }
        case .windowsOpen:
            return PCExpectation(label: "车窗已打开") { $0.windowsClosed == false }
        case .windowsVent:
            return PCExpectation(label: "车窗已通风") { $0.windowsVent == true }
        case .sunroofClose:
            return PCExpectation(label: "天窗已关闭") { $0.sunroof == .closed }
        case .sunroofOpen:
            return PCExpectation(label: "天窗已打开") { $0.sunroof == .open }
        case .sunroofTilt:
            return PCExpectation(label: "天窗已翘起") { $0.sunroof == .tilted }
        case .trunkOpen:
            return PCExpectation(label: "尾门已打开") { $0.trunkOpen == true }
        case .trunkClose:
            return PCExpectation(label: "尾门已关闭") { $0.trunkOpen == false }
        case .climateOn(let t), .climateTemp(let t):
            return PCExpectation(label: "空调已达设定") { s in
                s.climateOn == true && (s.climateTemp == nil || abs((s.climateTemp ?? t) - t) <= 0.2)
            }
        case .climateOff:
            return PCExpectation(label: "空调已关闭") { $0.climateOn == false }
        case .defrostFront(let on):
            return PCExpectation(label: "前除霜状态已更新") { $0.frontDefrost == on }
        case .airPurify(let on):
            return PCExpectation(label: "空气净化状态已更新") { $0.airPurifyOn == on }
        case .seat(let slot, let mode, let level):
            return PCExpectation(label: "座椅已达目标档位") { s in
                let v = (mode == .heat ? s.seatHeat : s.seatVent)[slot]
                return level <= 0 ? (v == nil || v == 0) : (v == level)
            }
        case .steeringHeat:
            return PCExpectation(label: "方向盘加热已开启") { $0.steeringOn == true }
        case .steeringOff:
            return PCExpectation(label: "方向盘加热已关闭") { $0.steeringOn == false }
        case .sentinelOn:
            return PCExpectation(label: "哨兵模式已开启") { $0.sentinelOn == true }
        case .sentinelOff:
            return PCExpectation(label: "哨兵模式已关闭") { $0.sentinelOn == false }
        case .findCar, .flash, .catalog:
            return nil
        }
    }
}

private func fmtTemp(_ t: Double) -> String { String(format: "%.1f", t) }

// MARK: - Lion Plan（FULL-DIG §3.2 字段型别逐字：clientType /
// lockType / controlType(发动机/尾门/天窗/方向盘/哨兵) 为 Int；
// 车窗 controlType 与空调族为 String；座椅档位 Int + times Int）

struct PCLionPlanItem {
    let path: String
    let fields: [(String, Any)]
    let expectation: PCExpectation?
}

enum PCLionPlan {
    static func plan(_ action: HjAction, snapshot: PCSnapshot?) throws -> PCLionPlanItem {
        let exp = PCExpectations.make(action)
        switch action {
        case .lock:
            return .init(path: K.ascLockControlPath, fields: [(K.lockType, 0)], expectation: exp)
        case .unlock:
            return .init(path: K.ascLockControlPath, fields: [(K.lockType, 1)], expectation: exp)
        case .engineStart:
            return .init(path: K.ascEngineControlPath,
                         fields: [(K.controlType, 1), (K.times, 15)], expectation: exp)
        case .engineStop:
            return .init(path: K.ascEngineControlPath,
                         fields: [(K.controlType, 0)], expectation: exp)
        case .windowsClose:
            return .init(path: K.ascWindowControlPath, fields: [(K.controlType, "0")], expectation: exp)
        case .windowsOpen:
            return .init(path: K.ascWindowControlPath, fields: [(K.controlType, "1")], expectation: exp)
        case .windowsVent:
            return .init(path: K.ascWindowControlPath, fields: [(K.controlType, "2")], expectation: exp)
        case .sunroofClose:
            return .init(path: K.ascSkylightControlPath,
                         fields: [(K.skylightType, 0), (K.controlType, 0)], expectation: exp)
        case .sunroofOpen:
            return .init(path: K.ascSkylightControlPath,
                         fields: [(K.skylightType, 0), (K.controlType, 1)], expectation: exp)
        case .sunroofTilt:
            return .init(path: K.ascSkylightControlPath,
                         fields: [(K.skylightType, 0), (K.controlType, 2)], expectation: exp)
        case .trunkOpen:
            return .init(path: K.ascTailgateControlPath, fields: [(K.controlType, 1)], expectation: exp)
        case .trunkClose:
            return .init(path: K.ascTailgateControlPath, fields: [(K.controlType, 0)], expectation: exp)
        case .findCar(let mode):
            let v = mode == .both ? 1 : (mode == .flash ? 2 : 3)
            return .init(path: K.ascFindCarPath, fields: [(K.controlType, v)], expectation: nil)
        case .flash:
            return .init(path: K.ascFindCarPath, fields: [(K.controlType, 2)], expectation: nil)
        case .climateOn(let t), .climateTemp(let t):
            return .init(path: K.ascAirControlPath,
                         fields: [(K.airType, "1"), (K.airControlType, "1"),
                                  (K.temperature, fmtTemp(t)), (K.times, "15")],
                         expectation: exp)
        case .climateOff:
            return .init(path: K.ascAirControlPath,
                         fields: [(K.airType, "0"), (K.airControlType, "0"),
                                  (K.temperature, fmtTemp(snapshot?.climateTemp ?? 25.0)),
                                  (K.times, "15")],
                         expectation: exp)
        case .defrostFront(let on):
            return .init(path: PCK.ascFrontWindshieldControlPath,
                         fields: [(PCK.frontWindshieldHeat, on ? "1" : "0"), (K.times, 15)],
                         expectation: exp)
        case .airPurify(let on):
            let acOn = snapshot?.climateOn == true
            return .init(path: K.ascAirControlPath,
                         fields: [(K.airType, acOn ? "1" : "0"),
                                  (K.airControlType, acOn ? "1" : "0"),
                                  (K.temperature, fmtTemp(snapshot?.climateTemp ?? 25.0)),
                                  (K.times, "15"),
                                  (PCK.airPurControlType, on ? "1" : "0")],
                         expectation: exp)
        case .seat(let slot, let mode, let level):
            guard (0...3).contains(level) else {
                throw PCError(message: "座椅档位只能是 0–3（收到 \(level)）")
            }
            let key: String
            switch (slot, mode) {
            case (.driver, .heat): key = K.mSeatHeating
            case (.passenger, .heat): key = K.pSeatHeating
            case (.rearLeft, .heat): key = PCK.blSeatHeating
            case (.rearRight, .heat): key = PCK.brSeatHeating
            case (.driver, .vent): key = K.mSeatAiry
            case (.passenger, .vent): key = K.pSeatAiry
            case (.rearLeft, .vent): key = PCK.blSeatAiry
            case (.rearRight, .vent): key = PCK.brSeatAiry
            }
            return .init(path: K.ascSeatControlPath,
                         fields: [(key, level), (K.times, 15)], expectation: exp)
        case .steeringHeat:
            return .init(path: K.ascSteeringWheelControlPath, fields: [(K.controlType, 1)], expectation: exp)
        case .steeringOff:
            return .init(path: K.ascSteeringWheelControlPath, fields: [(K.controlType, 0)], expectation: exp)
        case .sentinelOn:
            return .init(path: K.ascSentinelModePath, fields: [(K.controlType, 1)], expectation: exp)
        case .sentinelOff:
            return .init(path: K.ascSentinelModePath, fields: [(K.controlType, 0)], expectation: exp)
        case .catalog(let id, let params):
            // 第三步：catalogPlan 校验链组装（路径白名单 /
            // 字段 / 类型 / 必填 / 枚举 / 防覆盖，PCCatalog）；
            // 目录动作无 Expectation——走同一 Lion 确认机，
            // 终局 Ok/LegacyOk 即成（他的口径）
            let built = try PCCatalog.plan(id: id, params: params)
            return .init(path: built.path, fields: built.fields, expectation: nil)
        }
    }
}

// MARK: - Vck Plan（FULL-DIG §3.6 + 我方抓包实证的字段形状：
// 信封命令走 vehicleCommand + remoteResult 轮询；寻车为受理
// 即成功；座椅借空调端点联动字段下发（抓包口径）

struct PCVckPlanItem {
    enum Confirm {
        case pollResult
        case accepted
    }

    let path: String
    let pairs: [(String, Any)]
    let confirm: Confirm
    let expectation: PCExpectation?
}

enum PCVckPlan {
    static func plan(_ action: HjAction, snapshot: PCSnapshot?,
                     userId: String, vin: String) throws -> PCVckPlanItem {
        let exp = PCExpectations.make(action)
        let tail: [(String, Any)] = [(K.userId, userId), (K.vin, vin)]
        switch action {
        case .lock:
            return .init(path: PCK.pDoor, pairs: [(K.doorState, "0")] + tail,
                         confirm: .pollResult, expectation: exp)
        case .unlock:
            return .init(path: PCK.pDoor, pairs: [(K.doorState, "1")] + tail,
                         confirm: .pollResult, expectation: exp)
        case .engineStart:
            return .init(path: PCK.pEngine,
                         pairs: [(K.engineState, "1"), (K.engineTime, "15")] + tail,
                         confirm: .pollResult, expectation: exp)
        case .engineStop:
            return .init(path: PCK.pEngine,
                         pairs: [(K.engineState, "0"), (K.engineTime, "15")] + tail,
                         confirm: .pollResult, expectation: exp)
        case .windowsClose:
            return .init(path: PCK.pWindow, pairs: tail + [(K.windowState, "0")],
                         confirm: .pollResult, expectation: exp)
        case .windowsOpen:
            return .init(path: PCK.pWindow, pairs: tail + [(K.windowState, "3")],
                         confirm: .pollResult, expectation: exp)
        case .windowsVent:
            return .init(path: PCK.pWindow, pairs: tail + [(K.windowState, "1")],
                         confirm: .pollResult, expectation: exp)
        case .sunroofClose:
            return sunroof(op: "0", tail: tail, exp: exp)
        case .sunroofOpen:
            return sunroof(op: "1", tail: tail, exp: exp)
        case .sunroofTilt:
            return sunroof(op: "2", tail: tail, exp: exp)
        case .trunkOpen:
            return .init(path: PCK.pLiftgate, pairs: tail + [(PCK.liftgateOperateState, "1")],
                         confirm: .pollResult, expectation: exp)
        case .trunkClose:
            return .init(path: PCK.pLiftgate, pairs: tail + [(PCK.liftgateOperateState, "0")],
                         confirm: .pollResult, expectation: exp)
        case .findCar:
            return .init(path: PCK.pFind, pairs: tail, confirm: .accepted, expectation: nil)
        case .flash:
            throw PCError(message: "当前车型（老车控通道）的寻车不支持单独闪灯或鸣笛")
        case .climateOn(let t), .climateTemp(let t):
            return .init(path: PCK.pAir,
                         pairs: airPairs(on: true, temp: fmtTemp(t), seat: nil) + tail,
                         confirm: .pollResult, expectation: exp)
        case .climateOff:
            return .init(path: PCK.pAir,
                         pairs: airPairs(on: false, temp: "0", seat: nil) + tail,
                         confirm: .pollResult, expectation: exp)
        case .defrostFront, .airPurify:
            throw PCError(message: "当前车型（老车控通道）暂未接入这项车控")
        case .seat(let slot, let mode, let level):
            let key: String
            switch (slot, mode) {
            case (.driver, .heat): key = K.mSeatHeating
            case (.passenger, .heat): key = K.pSeatHeating
            case (.driver, .vent): key = K.mSeatAiry
            case (.passenger, .vent): key = K.pSeatAiry
            case (.rearLeft, _), (.rearRight, _):
                throw PCError(message: "当前车型（老车控通道）暂未接入这项车控")
            }
            let acOn = snapshot?.climateOn == true
            let temp = acOn ? fmtTemp(snapshot?.climateTemp ?? 25.0) : "0"
            return .init(path: PCK.pAir,
                         pairs: airPairs(on: acOn, temp: temp,
                                         seat: (key, level > 0 ? "2" : "0")) + tail,
                         confirm: .pollResult, expectation: exp)
        case .steeringHeat:
            return .init(path: PCK.pSteering,
                         pairs: tail + [(K.switchState, 1), (PCK.gearState, 1), (PCK.continuedTime, 4)],
                         confirm: .pollResult, expectation: exp)
        case .steeringOff:
            return .init(path: PCK.pSteering,
                         pairs: tail + [(K.switchState, 0), (PCK.gearState, 0), (PCK.continuedTime, 4)],
                         confirm: .pollResult, expectation: exp)
        case .sentinelOn:
            return .init(path: PCK.pSentinel, pairs: tail + [(K.switchState, 1)],
                         confirm: .pollResult, expectation: exp)
        case .sentinelOff:
            return .init(path: PCK.pSentinel, pairs: tail + [(K.switchState, 0)],
                         confirm: .pollResult, expectation: exp)
        case .catalog(let id, _):
            // Vck 无 catalogPlan（Guard 层已按老车控通道口径
            // 拒绝，此处为兜底）
            throw PCError(message: "未收录的长尾车控指令：\(id)")
        }
    }

    private static func sunroof(op: String, tail: [(String, Any)],
                                exp: PCExpectation?) -> PCVckPlanItem {
        .init(path: PCK.pSunroof,
              pairs: [(K.sunroofOperateState, op), (K.sunroofState, "11"),
                      (K.sunroofType, "0")] + tail,
              confirm: .pollResult, expectation: exp)
    }

    private static func airPairs(on: Bool, temp: String,
                                 seat: (key: String, value: String)?) -> [(String, Any)] {
        var pairs: [(String, Any)] = [(K.airState, on ? "1" : "0"),
                                      (K.airTemperature, temp),
                                      (K.airTime, "15"),
                                      (K.airType, "1")]
        if let seat { pairs.append((seat.key, seat.value)) }
        return pairs
    }
}
