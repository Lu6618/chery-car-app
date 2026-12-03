import AppIntents
import Foundation
import UIKit
import UserNotifications
import WidgetKit

/// 扩展侧执行器（v189 协议全换）：控制中心控件与小组件按钮共用。
/// 蓝图的结构决定——appex 不再自带一份协议复刻（旧 ControlClient
/// 1,598 行整体删除），改与主 App 共用同一份 ProtocolCore 源码：
/// 凭据镜像 v2（PCMirrorStore）→ PCControlEngine（Guard / 票据 /
/// 通道 Plan / 确认状态机）→ 回读 Snapshot 按 WidgetBridge 同
/// 字段集回写快照。本文件只剩扩展侧的呈现编排：能力预检文案、
/// 结果通知、忙碌标记、开关方向判定、快照拼装——口径与 v188
/// 逐项一致。全程在扩展进程后台执行，绝不打开 App（Lu 定）。
enum AppexExecutor {

    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let groupID = "group.8c6ed0795f944b89.5"
    static let snapshotKey = "snapshot.v1"
    /// v111 小组件忙碌标记（App Group）：被点格子的动作标识 + 时间戳，
    /// Provider 渲染时据此把该格画成转圈「执行中」，>60 秒视为陈旧忽略
    static let busyKey = "widgetBusy.v2"
    /// 最近一次小组件动作完成时刻（clearBusy 写）：getTimeline 在
    /// 30 秒内跳过自拉，让完成后的翻面重载不被网络拉取堵住
    static let lastActionKey = "widgetLastAction.v1"
    /// v150 灵动岛终态文案的登记处：run() 是成败文案的唯一汇聚点，
    /// CarActivityRunner 收尾时读它更新活动终态。每次动作开始由
    /// resetOutcome 清空，防读到上一次的残留
    private(set) static var lastOutcome: (success: Bool, message: String)?

    static func resetOutcome() { lastOutcome = nil }
    /// 设置页「执行结果通知」开关（App Group，主 App 写、扩展读，缺省 = 开）
    static let notifyEnabledKey = "notify.enabled.v1"
    /// 桌面小组件的 kind：忙碌标记只影响这一个 kind，mark/clear
    /// 走 reloadTimelines(ofKind:) 定向重载
    static let widgetKind = "CheryCarWidget"

    // MARK: - 凭据镜像（主 App PCMirrorStore 写入，本侧只读）

    static func loadCreds() -> StoredCredentials? {
        guard let m = PCMirrorStore.read(),
              !m.sdkToken.isEmpty, !m.vin.isEmpty, !m.phone.isEmpty else { return nil }
        return m.makeCreds()
    }

    private static func requireCreds() throws -> StoredCredentials {
        guard let creds = loadCreds() else {
            throw Failure(message: "未登录或凭据未同步，请先打开瑞云智行 App")
        }
        return creds
    }

    private static var mirrorPin: String? {
        let pin = PCMirrorStore.read()?.pin
        return (pin?.isEmpty == false) ? pin : nil
    }

    // MARK: - 车况拉取（通道客户端 + 他的 Mapper）

    private static func fetchCondition(_ creds: StoredCredentials) async throws -> PCSnapshot {
        switch creds.channel {
        case .lion:
            let body = try await PCLionClient(session: PCLionSession(creds: creds)).realtimeData()
            return PCMapper.snapshot(from: body, channel: .lion, vehicleId: creds.vehicleId)
        case .vck:
            let body = try await PCVckClient(creds: creds).getCondition()
            return PCMapper.snapshot(from: body, channel: .vck, vehicleId: creds.vehicleId)
        default:
            throw Failure(message: PCGuard.unsupportedText)
        }
    }

    // MARK: - 执行入口（控制中心控件与小组件按钮共用同一套）

    /// 按车能力预检（v185，fail-closed）：镜像能力集里查任一
    /// 键命中才放行；没表与明确不支持都拦下、诚实报错，不发
    /// 命令——与主 App 快捷指令执行器同口径同文案。预检在
    /// PIN 验证之前，不支持就直接报错、不白走一趟验证
    private static func requireCapability(_ creds: StoredCredentials, _ keys: [String]) throws {
        guard let caps = creds.capabilitySet else {
            throw Failure(message: "未获取到本车功能权限，暂不能执行")
        }
        guard keys.contains(where: { caps.contains($0) }) else {
            throw Failure(message: "本车不支持此功能")
        }
    }

    /// 失败统一收口：登记终态文案 + 发结果通知 + 刷控件态，
    /// 返回要抛出的 Failure（前置读车况阶段的失败也走这里，
    /// 与 run 内部失败同口径）
    private static func failOut(_ message: String) -> Failure {
        lastOutcome = (success: false, message: message)
        notify(message)
        reloadControls()
        return Failure(message: message)
    }

    /// 统一执行：会话 → 能力预检 → 引擎执行 → 回写快照。
    /// 成功 / 失败都发一条本地通知送达（v110：扩展内 Intent
    /// 没有任何系统提示面），同时刷新控制中心各控件的开关态；
    /// 失败仍旧原样抛错（控件失败态行为不变）。
    /// optimistic = 本次动作在车况里的目标状态：动作已经确认
    /// 执行，但车况回读（T-BOX 上报）滞后——refreshSnapshot
    /// 据此轮询等上报跟上，跟不上就以动作结果为准覆盖，避免
    /// 把旧状态写回快照让组件「执行成功却纹丝不动」（v137）
    private static func run(_ successMessage: String,
                            optimistic: [String: String] = [:],
                            capability: [String],
                            action: HjAction) async throws {
        do {
            let creds = try requireCreds()
            try requireCapability(creds, capability)
            let engine = PCControlEngine(creds: creds, pinProvider: { mirrorPin })
            do {
                _ = try await engine.execute(action)
            } catch is PCNeedsPinError {
                throw Failure(message: "未预存车控密码，请先打开瑞云智行 App 在设置里预存")
            } catch let e as PCWrongPinError {
                // 扩展侧不清镜像（清预存是主 App 的事，下次打开
                // App 时主链会处理并同步清掉镜像）
                throw Failure(message: e.message)
            } catch let e as PCUnauthorizedError {
                throw Failure(message: e.message)
            } catch is PCSessionExpired {
                throw Failure(message: "登录已过期，请先打开瑞云智行 App")
            } catch let e as PCError {
                throw Failure(message: e.message)
            }
            await refreshSnapshot(creds, optimistic: optimistic)
        } catch let f as Failure {
            lastOutcome = (success: false, message: f.message)
            notify(f.message)
            reloadControls()
            throw f
        } catch {
            let msg = "执行失败：\(error.localizedDescription)"
            lastOutcome = (success: false, message: msg)
            notify(msg)
            reloadControls()
            throw error
        }
        lastOutcome = (success: true, message: successMessage)
        notify(successMessage)
        reloadControls()
    }

    /// 本地通知（立即投递）：标题恒为 App 名，正文是结果文案 / 失败原文。
    /// v111：发送前先读设置页「执行结果通知」开关（App Group，主 App 写，
    /// 缺省 = 开）；关了只跳过通知，执行 / 控件刷新 / 忙碌态都不受影响
    private static func notify(_ text: String) {
        // 开关读序（v160）：组里有 Bool 以组为准；组读不到（自签）
        // 看钥匙串副本，"0" = 关。两处都没有 = 缺省开（原口径）
        if let defaults = UserDefaults(suiteName: groupID),
           let flag = defaults.object(forKey: notifyEnabledKey) as? Bool {
            if !flag { return }
        } else if SharedKeychain.load(account: SharedKeychain.notifyAccount) == "0" {
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "瑞云智行"
        content.body = text
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString,
                                        content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - v111 小组件忙碌标记（点下立刻转圈，只走小组件按钮路径）

    /// 忙碌字典的读写收口（v160）：组与钥匙串双写、读时组优先
    /// 兜底次之（标记只在扩展内自产自读，自签下组不通时靠兜底
    /// 保持转圈呈现，Provider.busyActions 同口径读）
    private static func busyMap() -> [String: Double] {
        if let defaults = UserDefaults(suiteName: groupID),
           let map = defaults.dictionary(forKey: busyKey) as? [String: Double] {
            return map
        }
        if let json = SharedKeychain.load(account: SharedKeychain.busyAccount),
           let data = json.data(using: .utf8),
           let map = (try? JSONSerialization.jsonObject(with: data)) as? [String: Double] {
            return map
        }
        return [:]
    }

    private static func saveBusyMap(_ map: [String: Double]) {
        UserDefaults(suiteName: groupID)?.set(map, forKey: busyKey)
        if let data = try? JSONSerialization.data(withJSONObject: map) {
            SharedKeychain.save(String(decoding: data, as: UTF8.self),
                                account: SharedKeychain.busyAccount)
        }
    }

    static func markBusy(_ action: String) {
        var map = busyMap()
        map[action] = Date().timeIntervalSince1970
        saveBusyMap(map)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    /// 清自己这个动作的忙碌标记并重载（其余动作的标记不动）。
    /// 各小组件 Intent 用 defer 收口——成功 / 失败抛错 / 任务
    /// 取消都必经此地，不残留。同时记一笔完成时刻 lastActionKey
    static func clearBusy(_ action: String) {
        var map = busyMap()
        map.removeValue(forKey: action)
        saveBusyMap(map)
        let now = Date().timeIntervalSince1970
        UserDefaults(suiteName: groupID)?.set(now, forKey: lastActionKey)
        // v160 双写：完成时刻同步进钥匙串兜底（Provider.lastActionAt 同口径读）
        SharedKeychain.save(String(now), account: SharedKeychain.lastActionAccount)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }

    /// 控制中心控件刷新：开关态读快照，动作后逐 kind 通知系统重读
    /// （v141 控件随成对动作合并成开关收敛，kind 列表 11 个含
    /// v184 哨兵；v167 降版适配：iOS 18 以下无控件可刷，整段跳过）
    private static func reloadControls() {
        guard #available(iOS 18.0, *) else { return }
        for kind in ["com.lu6618.cherycar.controls.lock",
                     "com.lu6618.cherycar.controls.air",
                     "com.lu6618.cherycar.controls.engine",
                     "com.lu6618.cherycar.controls.find",
                     "com.lu6618.cherycar.controls.windows",
                     "com.lu6618.cherycar.controls.windowVentilate",
                     "com.lu6618.cherycar.controls.sunroof",
                     "com.lu6618.cherycar.controls.sunroofTilt",
                     "com.lu6618.cherycar.controls.trunk",
                     "com.lu6618.cherycar.controls.seatHeat",
                     "com.lu6618.cherycar.controls.sentinel"] {
            ControlCenter.shared.reloadControls(ofKind: kind)
        }
    }

    // MARK: - 动作（与 v188 逐项同名同文案；命令体换 HjAction）

    static func performLock() async throws {
        try await run("已锁车", optimistic: [K.doorLock: "0"],
                      capability: [PCCapabilities.lock], action: .lock)
    }

    static func performUnlock() async throws {
        try await run("已解锁", optimistic: [K.doorLock: "1"],
                      capability: [PCCapabilities.unlock], action: .unlock)
    }

    static func performEngineStart() async throws {
        try await run("已远程启动", optimistic: [K.engineState: "1"],
                      capability: [PCCapabilities.engineStart], action: .engineStart)
    }

    static func performEngineStop() async throws {
        try await run("已熄火", optimistic: [K.engineState: "0"],
                      capability: [PCCapabilities.engineStop], action: .engineStop)
    }

    /// 寻车不轮询（官方 App 即发即走）：命令被接受即完成
    static func performFindCar() async throws {
        try await run("寻车成功",
                      capability: [PCCapabilities.findCar], action: .findCar(.both))
    }

    /// 车窗三态：statusValue 是执行后四窗状态的目标值（乐观覆盖
    /// 到状态层）；三个方向各有确证能力键，按方向分开查（v185）
    private static func performWindow(action: HjAction, message: String,
                                      statusValue: String, capability: String) async throws {
        let optimistic = Dictionary(uniqueKeysWithValues:
            [K.frontLeftWindowState, K.frontRightWindowState,
             K.backLeftWindowState, K.backRightWindowState].map { ($0, statusValue) })
        try await run(message, optimistic: optimistic,
                      capability: [capability], action: action)
    }

    static func performWindowVentilate() async throws {
        try await performWindow(action: .windowsVent, message: "车窗已通风",
                                statusValue: "1", capability: PCCapabilities.windowVent)
    }

    static func performWindowOpen() async throws {
        try await performWindow(action: .windowsOpen, message: "车窗已打开",
                                statusValue: "3", capability: PCCapabilities.windowOpen)
    }

    static func performWindowClose() async throws {
        try await performWindow(action: .windowsClose, message: "车窗已关闭",
                                statusValue: "2", capability: PCCapabilities.windowClose)
    }

    /// 天窗打开：带官方本地拦截——当前翘起时不发命令，直接以
    /// 「请先关闭天窗」失败反馈收口（与主 App 同口径；判定走
    /// 他的 PCSunroofState 合成）。车况读不到时无从判定，照常下发
    static func performSunroofOpen() async throws {
        if let creds = loadCreds(),
           let snap = try? await fetchCondition(creds),
           snap.sunroof == .tilted {
            throw failOut("请先关闭天窗")
        }
        try await run("天窗已打开", optimistic: [K.sunroofOperateState: "7"],
                      capability: [PCCapabilities.sunroofOpen], action: .sunroofOpen)
    }

    static func performSunroofTilt() async throws {
        try await run("天窗已翘起", optimistic: [K.sunroofOperateState: "1"],
                      capability: [PCCapabilities.sunroofTilt], action: .sunroofTilt)
    }

    static func performSunroofClose() async throws {
        try await run("天窗已关闭", optimistic: [K.sunroofOperateState: "2"],
                      capability: [PCCapabilities.sunroofClose], action: .sunroofClose)
    }

    /// 后备箱解锁：官方不轮询，命令被接受即完成
    static func performTrunkUnlock() async throws {
        try await run("后备箱已解锁", optimistic: [K.trunkDoor: "1"],
                      capability: [PCCapabilities.trunkOpen], action: .trunkOpen)
    }

    /// 主驾座椅加热开/关：他的 seat 动作（driver × heat，
    /// 开 = 2 档）；乐观目标值按状态口径写 "3"（加热发 2 后
    /// 状态回 3 = 最高档，与 v188 一致）
    static func performDriverSeatHeat(on: Bool) async throws {
        try await run(on ? "主驾座椅加热已开" : "主驾座椅加热已关",
                      optimistic: [K.dSeatHeatingState: on ? "3" : "0"],
                      capability: [PCCapabilities.seatHeatDriver],
                      action: .seat(slot: .driver, mode: .heat, level: on ? 2 : 0))
    }

    static func performAir(on: Bool) async throws {
        var temp = 20.0
        if on, let creds = loadCreds(),
           let snap = try? await fetchCondition(creds),
           let t = snap.climateTemp {
            temp = t
        }
        try await run(on ? "空调已开" : "空调已关",
                      optimistic: [K.airState: on ? "0" : "1"],
                      capability: [on ? PCCapabilities.climateOn : PCCapabilities.climateOff],
                      action: on ? .climateOn(temp: temp) : .climateOff)
    }

    /// 空调翻转（小组件按钮用）：现读车况定当前开关，再发反向
    /// 命令。前置读车况不在 run 的通知范围内，失败在这里补发
    /// （与 run 同口径）；performAir 内部的成败由 run 负责
    static func performAirToggle() async throws {
        let isOn: Bool
        do {
            let creds = try requireCreds()
            let snap = try await fetchCondition(creds)
            isOn = snap.climateOn ?? false
        } catch let f as Failure {
            throw failOut(f.message)
        }
        try await performAir(on: !isOn)
    }

    // MARK: - v141 开关合并（成对动作 → 一个开关，方向执行时现判）

    private static func stringify(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    /// 快照里的状态值（本地读快照 JSON）：新鲜车况拉不到时
    /// 退回它判开关方向；字段不存在（旧版快照）返回 ""。
    /// v160：读序 = 组优先、钥匙串兜底（与 Provider.load 同口径）
    private static func snapshotField(_ key: String) -> String {
        if let defaults = UserDefaults(suiteName: groupID),
           let data = defaults.data(forKey: snapshotKey),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return stringify(obj[key])
        }
        if let json = SharedKeychain.load(account: SharedKeychain.snapshotAccount),
           let data = json.data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return stringify(obj[key])
        }
        return ""
    }

    /// v150 开关类小组件 Intent 的灵动岛动作面（标题 + 图标）：
    /// 按 App Group 快照现值定方向，与组件格的 actionLabel /
    /// actionIcon 同口径同源。活动只是反馈面，终态文案以
    /// run() 的实际结果（lastOutcome）为准
    static func toggleFace(_ action: String) -> (title: String, icon: String) {
        switch action {
        case "air":
            return snapshotField(K.airState) == "0"
                ? ("关空调", "snowflake") : ("开空调", "snowflake")
        case "engine":
            let es = snapshotField(K.engineState)
            let running = !es.isEmpty && es != "0" && es != "-"
            return running ? ("熄火", "power") : ("启动", "power")
        case "windows":
            return snapshotField("windowsClosed") == "1"
                ? ("开窗", "arrow.down.to.line") : ("关窗", "arrow.up.to.line")
        case "sunroof":
            let st = snapshotField(K.sunroofOperateState)
            return (st == "7" || st == "1")
                ? ("关天窗", "sun.min") : ("开天窗", "sun.max")
        case "seatHeat":
            return (Int(snapshotField(K.dSeatHeatingState)) ?? 0) > 0
                ? ("加热关", "flame") : ("加热开", "flame.fill")
        case "sentinel":
            return snapshotField(K.sentinelMode) == "1"
                ? ("关哨兵", "eye") : ("开哨兵", "eye.fill")
        default:
            return (action, "circle")
        }
    }

    /// 开关方向判定的前置读：凭据缺失在这里补发通知后原样
    /// 抛出；车况现拉优先、拉不到退快照，由各开关的 decide
    /// 闭包据 (新鲜 Snapshot?, 快照读值) 定方向
    private static func toggleDirection<T>(_ decide: (PCSnapshot?, (String) -> String) -> T) async throws -> T {
        do {
            let creds = try requireCreds()
            let fresh = try? await fetchCondition(creds)
            return decide(fresh, { snapshotField($0) })
        } catch let f as Failure {
            throw failOut(f.message)
        }
    }

    /// 发动机开关：运行中 → 熄火，否则启动
    static func performEngineToggle() async throws {
        let running: Bool = try await toggleDirection { fresh, snap in
            if let fresh { return fresh.engineOn ?? false }
            let es = snap(K.engineState)
            return !es.isEmpty && es != "0" && es != "-"
        }
        if running {
            try await performEngineStop()
        } else {
            try await performEngineStart()
        }
    }

    /// 车窗开关（通风不并入）：四窗全关 → 全开，任一未关 → 全关
    static func performWindowToggle() async throws {
        let closed: Bool = try await toggleDirection { fresh, snap in
            if let fresh { return fresh.windowsClosed ?? false }
            return snap("windowsClosed") == "1"
        }
        if closed {
            try await performWindowOpen()
        } else {
            try await performWindowClose()
        }
    }

    /// 天窗开关（翘起不并入）：关着 / 未知 → 开；开着 / 翘起 → 关
    static func performSunroofToggle() async throws {
        let pose: PCSunroofState = try await toggleDirection { fresh, snap in
            if let fresh { return fresh.sunroof }
            return PCSunroofState.fromCondition(operate: snap(K.sunroofOperateState),
                                                state: snap(K.sunroofState))
        }
        if pose == .closed || pose == .unknown {
            try await performSunroofOpen()
        } else {
            try await performSunroofClose()
        }
    }

    /// 主驾座椅加热开关：状态 > 0 = 开着 → 关，否则开
    static func performSeatHeatToggle() async throws {
        let on: Bool = try await toggleDirection { fresh, snap in
            if let fresh { return (fresh.seatHeat[.driver] ?? 0) > 0 }
            return (Int(snap(K.dSeatHeatingState)) ?? 0) > 0
        }
        try await performDriverSeatHeat(on: !on)
    }

    /// 哨兵模式开/关（控制中心 Toggle 与小组件开关共用）
    static func performSentinel(on: Bool) async throws {
        try await run(on ? "哨兵模式已打开" : "哨兵模式已关闭",
                      optimistic: [K.sentinelMode: on ? "1" : "0"],
                      capability: [on ? PCCapabilities.sentinelOn : PCCapabilities.sentinelOff],
                      action: on ? .sentinelOn : .sentinelOff)
    }

    /// 哨兵模式开关（小组件按钮用）：现读车况定当前开关，再发反向命令
    static func performSentinelToggle() async throws {
        let on: Bool = try await toggleDirection { fresh, snap in
            if let fresh { return fresh.sentinelOn ?? false }
            return snap(K.sentinelMode) == "1"
        }
        try await performSentinel(on: !on)
    }

    // MARK: - 快照回写（与主 App WidgetBridge.write 同字段同口径）

    /// Snapshot → 快照 JSON 字典：取值走 Snapshot 语义字段，
    /// 语义缺失时回退原始字段串（与主 App WidgetBridge 同口径）；
    /// 车名 / 车牌不在车况里，沿用旧快照的值（无旧快照时留空）
    private static func snapshotDict(_ snapshot: PCSnapshot,
                                     optimistic: [String: String] = [:]) -> [String: Any] {
        func s(_ key: String) -> String {
            let v = snapshot.rawFields[key] ?? "-"
            return v.isEmpty ? "-" : v
        }
        func num(_ v: Double?, fallback key: String) -> String {
            guard let v else { return s(key) }
            return v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
        }
        func boolStr(_ v: Bool?, on: String, off: String, fallback key: String) -> String {
            guard let v else { return s(key) }
            return v ? on : off
        }
        var carName = "", plate = ""
        var oldObj: [String: Any]?
        if let oldData = UserDefaults(suiteName: groupID)?.data(forKey: snapshotKey) {
            oldObj = (try? JSONSerialization.jsonObject(with: oldData)) as? [String: Any]
        }
        if oldObj == nil,
           let json = SharedKeychain.load(account: SharedKeychain.snapshotAccount),
           let data = json.data(using: .utf8) {
            oldObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        if let old = oldObj {
            carName = stringify(old["carName"])
            plate = stringify(old["plate"])
        }
        let sunroofOperate: String
        switch snapshot.sunroof {
        case .closed: sunroofOperate = "2"
        case .tilted: sunroofOperate = "1"
        case .open: sunroofOperate = "7"
        case .unknown: sunroofOperate = s(K.sunroofOperateState)
        }
        var dict: [String: Any] = [
            "carName": carName,
            "plate": plate,
            K.oilSurplus: num(snapshot.fuelPercent, fallback: K.oilSurplus),
            K.averageFuel: num(snapshot.averageFuel, fallback: K.averageFuel),
            K.mileageSurplus: num(snapshot.rangeTotal, fallback: K.mileageSurplus),
            K.odometer: num(snapshot.odometerKm, fallback: K.odometer),
            K.airState: boolStr(snapshot.climateOn, on: "0", off: "1", fallback: K.airState),
            K.doorLock: boolStr(snapshot.doorsLocked, on: "0", off: "1", fallback: K.doorLock),
            K.engineState: boolStr(snapshot.engineOn, on: "1", off: "0", fallback: K.engineState),
            K.sunroofOperateState: sunroofOperate,
            K.sunroofState: s(K.sunroofState),
            K.dSeatHeatingState: snapshot.seatHeat[.driver].map { String($0) } ?? s(K.dSeatHeatingState),
            K.sentinelMode: boolStr(snapshot.sentinelOn, on: "1", off: "0", fallback: K.sentinelMode),
            "windowsClosed": snapshot.windowsClosed ?? false,
            K.online: true,
            "updatedAt": Date().timeIntervalSince1970,
        ]
        // 乐观覆盖（动作已确认执行、上报滞后时以动作为准）后
        // 重算 windowsClosed（覆盖可能改了四窗状态字段）
        if !optimistic.isEmpty {
            for (k, v) in optimistic { dict[k] = v }
            let windowKeys = [K.frontLeftWindowState, K.frontRightWindowState,
                              K.backLeftWindowState, K.backRightWindowState]
            dict["windowsClosed"] = windowKeys.allSatisfy {
                ["0", "2", "8", "255", "0xFF"].contains(stringify(dict[$0]))
            }
        }
        return dict
    }

    /// 快照落盘（组 + 钥匙串双写，v160 口径）
    private static func storeSnapshot(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        UserDefaults(suiteName: groupID)?.set(data, forKey: snapshotKey)
        SharedKeychain.save(String(decoding: data, as: UTF8.self),
                            account: SharedKeychain.snapshotAccount)
    }

    /// 动作完成后回读车况并回写快照：带 optimistic 目标时最多
    /// 回读 3 次（间隔 1.5 秒）等 T-BOX 上报跟上；仍跟不上就
    /// 以动作结果为准覆盖对应字段。无目标（寻车）单次回读。
    /// 回读失败静默跳过（动作本身已成）
    static func refreshSnapshot(_ creds: StoredCredentials,
                                optimistic: [String: String] = [:]) async {
        var fetched: PCSnapshot?
        for attempt in 0..<3 {
            if let got = try? await fetchCondition(creds) {
                fetched = got
                let dict = snapshotDict(got)
                let caughtUp = optimistic.allSatisfy { stringify(dict[$0.key]) == $0.value }
                if caughtUp { break }
            }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        guard let snap = fetched else { return }
        storeSnapshot(snapshotDict(snap, optimistic: optimistic))
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// v148 组件自拉（Provider.getTimeline 专用）：单次只读拉取
    /// 最新车况合并写回快照。失败静默返回，调用方回退现有快照
    /// 出 entry。不调 reloadAllTimelines（调用方正在构建
    /// timeline，自触发重载会成环）
    static func refreshSnapshotForTimeline(_ creds: StoredCredentials) async {
        guard let snap = try? await fetchCondition(creds) else { return }
        storeSnapshot(snapshotDict(snap))
    }
}

// MARK: - 小组件按钮 Intent（绝不打开 App）
//
// v150：这 11 个 Intent 的 perform 在 App 进程执行（本文件已是
// 双 target 成员、Intent 遵循 LiveActivityIntent，见文件头注），
// 每个 perform 的骨架不变——markBusy → 灵动岛包装里跑原来的
// performX → defer clearBusy；变的只有宿主与多了一层活动呈现，
// 命令链语义一字未动。


struct LockCarWidgetIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "上锁"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        // v111：进门先落忙碌标记（锁格与解锁共用同一格，标识同为 "lock"），
        // defer 保证成功 / 失败 / 取消都清
        AppexExecutor.markBusy("lock")
        defer { AppexExecutor.clearBusy("lock") }
        try await CarActivityRunner.run(title: "上锁", icon: "lock.fill") {
            try await AppexExecutor.performLock()
        }
        return .result()
    }
}

struct UnlockCarWidgetIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "解锁"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        AppexExecutor.markBusy("lock")
        defer { AppexExecutor.clearBusy("lock") }
        try await CarActivityRunner.run(title: "解锁", icon: "lock.open.fill") {
            try await AppexExecutor.performUnlock()
        }
        return .result()
    }
}


struct AirToggleWidgetIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "空调开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        // 前置读车况阶段也在标记覆盖内（它失败同样要清，defer 一并收口）
        AppexExecutor.markBusy("air")
        defer { AppexExecutor.clearBusy("air") }
        let face = AppexExecutor.toggleFace("air")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await AppexExecutor.performAirToggle()
        }
        return .result()
    }
}


/// 小组件专用发动机开关 Intent（v141）：点按按最新状态翻转，
/// 进门先写忙碌标记 + defer 清理（与 v111 起的小组件分工一致）
struct WidgetEngineToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "发动机开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        AppexExecutor.markBusy("engine")
        defer { AppexExecutor.clearBusy("engine") }
        let face = AppexExecutor.toggleFace("engine")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await AppexExecutor.performEngineToggle()
        }
        return .result()
    }
}

/// 小组件专用车窗开关 Intent（v141）：点按按最新状态翻转
struct WidgetWindowToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "车窗开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        AppexExecutor.markBusy("windows")
        defer { AppexExecutor.clearBusy("windows") }
        let face = AppexExecutor.toggleFace("windows")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await AppexExecutor.performWindowToggle()
        }
        return .result()
    }
}

/// 小组件专用天窗开关 Intent（v141）：点按按最新状态翻转
struct WidgetSunroofToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "天窗开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        AppexExecutor.markBusy("sunroof")
        defer { AppexExecutor.clearBusy("sunroof") }
        let face = AppexExecutor.toggleFace("sunroof")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await AppexExecutor.performSunroofToggle()
        }
        return .result()
    }
}

/// 小组件专用主驾座椅加热开关 Intent（v141）：点按按最新状态翻转
struct WidgetSeatHeatToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "主驾座椅加热开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        AppexExecutor.markBusy("seatHeat")
        defer { AppexExecutor.clearBusy("seatHeat") }
        let face = AppexExecutor.toggleFace("seatHeat")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await AppexExecutor.performSeatHeatToggle()
        }
        return .result()
    }
}

/// 小组件专用寻车 Intent（v111）：同上，只差忙碌标记
struct WidgetFindCarIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "寻车"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        AppexExecutor.markBusy("find")
        defer { AppexExecutor.clearBusy("find") }
        try await CarActivityRunner.run(title: "寻车", icon: "megaphone.fill") {
            try await AppexExecutor.performFindCar()
        }
        return .result()
    }
}

// MARK: - v137 新增动作的小组件 Intent（带忙碌标记版；控制
// 中心用的无标记版已随 v150 拆到 ControlCenterIntents.swift；
// 全部 isDiscoverable = false，不进快捷指令目录——v136 规矩。
// v141：成对的开/关 Intent 已随开关合并删除，这里只剩无对偶
// 的三个动作：车窗通风 / 天窗翘起 / 解锁后备箱）


struct WidgetWindowVentilateIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "车窗通风"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        AppexExecutor.markBusy("winVent")
        defer { AppexExecutor.clearBusy("winVent") }
        try await CarActivityRunner.run(title: "通风", icon: "wind") {
            try await AppexExecutor.performWindowVentilate()
        }
        return .result()
    }
}


struct WidgetSunroofTiltIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "天窗翘起"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        AppexExecutor.markBusy("roofTilt")
        defer { AppexExecutor.clearBusy("roofTilt") }
        try await CarActivityRunner.run(title: "翘起", icon: "sun.haze") {
            try await AppexExecutor.performSunroofTilt()
        }
        return .result()
    }
}


struct WidgetTrunkUnlockIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "解锁后备箱"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        AppexExecutor.markBusy("trunk")
        defer { AppexExecutor.clearBusy("trunk") }
        try await CarActivityRunner.run(title: "后备箱", icon: "car.rear.fill") {
            try await AppexExecutor.performTrunkUnlock()
        }
        return .result()
    }
}

/// 小组件专用哨兵模式开关 Intent（v184）：点按按最新状态翻转，
/// 忙碌标记 "sentinel"（与组件侧 busyID 表一致）
struct WidgetSentinelToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "哨兵模式开关"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    func perform() async throws -> some IntentResult {
        AppexExecutor.markBusy("sentinel")
        defer { AppexExecutor.clearBusy("sentinel") }
        let face = AppexExecutor.toggleFace("sentinel")
        try await CarActivityRunner.run(title: face.title, icon: face.icon) {
            try await AppexExecutor.performSentinelToggle()
        }
        return .result()
    }
}
