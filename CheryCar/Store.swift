import Foundation
import CoreLocation

/// 全局状态：调用时机与 Scripting 原型 index.tsx 保持一致
/// （进 App 自动拉状态、控制成功后自动刷新、PIN 验证后 10 分钟免输）。
/// 临时输入的 PIN 只在内存中短暂存在、验证完成立即丢弃；jtwToken 同样只存内存。
/// 设置页可主动预存 PIN（PinVault，本机钥匙串），执行时自动验证免输；退出登录时一并清除。
@MainActor
final class AppStore: ObservableObject {
    @Published var session: Session?
    @Published var condition: [String: Any]?
    @Published var isLoggingIn = false
    @Published var isRefreshing = false
    @Published var loginError: String?
    @Published var refreshError: String?

    enum DoorPhase: Equatable {
        case idle
        case running(String)
        case success(String)
        case failed(String)
    }
    @Published var doorPhase: DoorPhase = .idle
    @Published var pinSheetPresented = false
    @Published var pinError: String?
    @Published var pinVerifying = false
    /// PIN 已验证且在有效期内（仅 UI 提示用）
    @Published var pinVerified = false

    private var jtwToken: String?
    private var jtwUntil: Date?
    private var pendingLock: Bool?
    private var pendingEngine: Bool?
    private var pendingWindow: Bool?

    init() {
        session = CheryAPI.loadSession()
        if session != nil {
            Task { await refresh() }
        }
    }

    // MARK: - 登录

    func sendSms(phone: String) async -> String? {
        do {
            return try await CheryAPI.sendSms(phone: phone)
        } catch {
            return (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func login(phone: String, code: String) async {
        isLoggingIn = true
        loginError = nil
        defer { isLoggingIn = false }
        do {
            let sess = try await CheryAPI.loginAndBootstrap(phone: phone, code: code)
            session = sess
            await refresh()
        } catch {
            loginError = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func logout() {
        CheryAPI.clearSession()
        PinVault.delete()
        session = nil
        condition = nil
        jtwToken = nil
        jtwUntil = nil
        pinVerified = false
        doorPhase = .idle
    }

    // MARK: - 状态

    func refresh() async {
        guard let sess = session, !isRefreshing else { return }
        isRefreshing = true
        refreshError = nil
        defer { isRefreshing = false }
        do {
            condition = try await CheryAPI.getCondition(sess)
        } catch {
            refreshError = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    // MARK: - 行程记录（按天，官方 vehicleTripRecord/oneDay）

    @Published var trips: [TripRecord] = []
    @Published var tripsLoading = false
    @Published var tripsError: String?
    @Published var tripsDay: Date?
    /// 周表小点：yyyy-MM-dd → 当天是否有行程（查过的才有值；loadTrips 成功时顺带回填）
    @Published var tripDayMarks: [String: Bool] = [:]

    private func tripStr(_ v: Any?) -> String {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }

    func loadTrips(day: Date) async {
        guard let sess = session else { return }
        tripsLoading = true
        tripsError = nil
        tripsDay = day
        defer { tripsLoading = false }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        do {
            let raw = try await CheryAPI.getTrips(sess, date: f.string(from: day))
            // 无行程的日子官方返回占位 [{"points":[{}]}]（无 startTime），过滤掉
            trips = raw.compactMap { t in
                let start = tripStr(t["startTime"])
                guard !start.isEmpty else { return nil }
                let pts: [TripPoint] = (t["points"] as? [[String: Any]] ?? []).compactMap { p in
                    guard let lat = Double(tripStr(p["lat"])),
                          let lon = Double(tripStr(p["lon"])) else { return nil }
                    return TripPoint(lat: lat, lon: lon)
                }
                return TripRecord(id: tripStr(t["keyId"]),
                                  startTime: start,
                                  endTime: tripStr(t["endTime"]),
                                  mileageKm: Double(tripStr(t["mileage"])) ?? 0,
                                  fuelL: Double(tripStr(t["fuelConsumption"])) ?? 0,
                                  avgSpeed: tripStr(t["avgSpeed"]),
                                  maxSpeed: tripStr(t["maxSpeed"]),
                                  points: pts)
            }
            tripDayMarks[f.string(from: day)] = !trips.isEmpty
        } catch {
            tripsError = (error as? APIError)?.message ?? error.localizedDescription
            trips = []
        }
    }

    /// 周表打点：查所给日期所在周（周一~周日）每天是否有行程，结果存 tripDayMarks。
    /// 已查过的天不重复请求；未来日期不查。每天一次 oneDay 请求，并行发。
    func loadWeekMarks(around day: Date) async {
        guard let sess = session else { return }
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        guard let interval = cal.dateInterval(of: .weekOfYear, for: day) else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let today = cal.startOfDay(for: Date())
        let days: [Date] = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: interval.start) }
        let todo: [String] = days.filter { $0 <= today }.map { f.string(from: $0) }
            .filter { tripDayMarks[$0] == nil }
        if todo.isEmpty { return }
        let marks = await withTaskGroup(of: (String, Bool).self, returning: [(String, Bool)].self) { group in
            for key in todo {
                group.addTask {
                    let raw = (try? await CheryAPI.getTrips(sess, date: key)) ?? []
                    let has = raw.contains { !((($0["startTime"] as? String) ?? "").isEmpty) }
                    return (key, has)
                }
            }
            var out: [(String, Bool)] = []
            for await pair in group { out.append(pair) }
            return out
        }
        for (key, has) in marks { tripDayMarks[key] = has }
    }

    // MARK: - 车控（上锁 / 解锁 / 启动 / 熄火 / 车窗通风-关闭）

    /// 四窗是否有任一处于通风（状态 1 = 通风，LdkWindowState）：车窗通风开关语义与瓷砖高亮口径
    var windowsVentilating: Bool {
        ["frontLeftWindowState", "frontRightWindowState",
         "backLeftWindowState", "backRightWindowState"]
            .contains { condStr($0) == "1" }
    }

    private var pinStillValid: Bool {
        if let until = jtwUntil, Date() < until, jtwToken != nil { return true }
        pinVerified = false
        return false
    }

    /// 点上锁/解锁：PIN 有效期内直接执行；预存了 PIN 就静默自动验证；都没有才弹 PIN 输入
    func requestDoor(lock: Bool) {
        guard session != nil else { return }
        if case .running = doorPhase { return }
        if pinStillValid {
            Task { await executeDoor(lock: lock) }
        } else if let saved = PinVault.load() {
            pendingLock = lock
            doorPhase = .running("正在验证车控密码…")
            Task { await submitPin(saved, silent: true) }
        } else {
            pendingLock = lock
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 点启动/熄火：与 requestDoor 完全同一套 PIN 门（有效期内直接执行；预存 PIN 静默验证；都没有才弹 PIN 输入）
    func requestEngine(start: Bool) {
        guard session != nil else { return }
        if case .running = doorPhase { return }
        if pinStillValid {
            Task { await executeEngine(start: start) }
        } else if let saved = PinVault.load() {
            pendingEngine = start
            doorPhase = .running("正在验证车控密码…")
            Task { await submitPin(saved, silent: true) }
        } else {
            pendingEngine = start
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 点车窗通风/关闭（开关语义由调用方按当前状态决定 ventilate）：与 requestEngine 同一套 PIN 门
    func requestWindow(ventilate: Bool) {
        guard session != nil else { return }
        if case .running = doorPhase { return }
        if pinStillValid {
            Task { await executeWindow(ventilate: ventilate) }
        } else if let saved = PinVault.load() {
            pendingWindow = ventilate
            doorPhase = .running("正在验证车控密码…")
            Task { await submitPin(saved, silent: true) }
        } else {
            pendingWindow = ventilate
            pinError = nil
            pinSheetPresented = true
        }
    }

    func cancelPin() {
        pendingLock = nil
        pendingEngine = nil
        pendingWindow = nil
        pinSheetPresented = false
        pinError = nil
    }

    /// 提交 PIN：验证成功后立刻执行挂起的指令。临时输入的 PIN 用完即弃；
    /// silent = 用预存 PIN 静默验证——失败说明密码已改：清除预存、回退弹 sheet 手动输入（不盲重试）。
    func submitPin(_ pin: String, silent: Bool = false) async {
        guard let sess = session else { return }
        guard pin.range(of: #"^\d{4,8}$"#, options: .regularExpression) != nil else {
            pinError = "PIN 为 4–8 位数字"
            return
        }
        pinVerifying = true
        pinError = nil
        defer { pinVerifying = false }
        do {
            let key = try await CheryAPI.getPublicKey(sess)
            let r = try await CheryAPI.pinValid(sess, pin: pin, publicKeyB64: key)
            jtwToken = r.jtwToken
            jtwUntil = Date().addingTimeInterval(TimeInterval(r.expiresIn) / 1000 - 30)
            pinVerified = true
            pinSheetPresented = false
            if let lock = pendingLock {
                pendingLock = nil
                pendingEngine = nil
                pendingWindow = nil
                await executeDoor(lock: lock)
            } else if let start = pendingEngine {
                pendingEngine = nil
                pendingLock = nil
                pendingWindow = nil
                await executeEngine(start: start)
            } else if let ventilate = pendingWindow {
                pendingWindow = nil
                pendingLock = nil
                pendingEngine = nil
                await executeWindow(ventilate: ventilate)
            }
        } catch {
            if silent {
                PinVault.delete()
                doorPhase = .idle
                pinError = "已保存的车控密码不正确（可能已修改），已清除，请重新输入"
                pinSheetPresented = true
            } else {
                pinError = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
    }

    private func executeDoor(lock: Bool) async {
        guard let sess = session else { return }
        let name = lock ? "上锁" : "解锁"
        doorPhase = .running("\(name)指令已下发，等待车辆执行…")
        do {
            let seq = try await CheryAPI.doorCommand(sess, lock: lock)
            var result = -1
            for _ in 0..<10 {
                await CheryAPI.sleep(ms: 2000)
                result = try await CheryAPI.findResult(sess, seq: seq)
                if result == 0 { break }
            }
            if result == 0 {
                setTerminalPhase(.success("\(name)成功"), clearAfter: 2.5)
                await refresh()
            } else {
                setTerminalPhase(.failed("执行结果未确认（result=\(result)）"), clearAfter: 4)
            }
        } catch {
            setTerminalPhase(.failed((error as? APIError)?.message ?? error.localizedDescription), clearAfter: 4)
        }
    }

    /// 启动/熄火执行：轮询带 codeMsg——result=1 且有 codeMsg 是终局失败（如「车内有钥匙，无法远控」），
    /// 立即停轮询并原样展示；1008 无数据由 findResultDetail 转成未出结果，继续轮询到上限。
    private func executeEngine(start: Bool) async {
        guard let sess = session else { return }
        let name = start ? "启动" : "熄火"
        doorPhase = .running("\(name)指令已下发，等待车辆执行…")
        do {
            let seq = try await CheryAPI.engineCommand(sess, start: start)
            var confirmed = false
            var failureMsg: String?
            for _ in 0..<10 {
                await CheryAPI.sleep(ms: 2000)
                let detail = try await CheryAPI.findResultDetail(sess, seq: seq)
                if detail.result == 0 { confirmed = true; break }
                if detail.result == 1, let msg = detail.codeMsg {
                    failureMsg = msg
                    break
                }
            }
            if confirmed {
                setTerminalPhase(.success("\(name)成功"), clearAfter: 2.5)
                await refresh()
            } else if let failureMsg {
                setTerminalPhase(.failed(failureMsg), clearAfter: 4)
            } else {
                setTerminalPhase(.failed("执行结果未确认"), clearAfter: 4)
            }
        } catch {
            setTerminalPhase(.failed((error as? APIError)?.message ?? error.localizedDescription), clearAfter: 4)
        }
    }

    /// 车窗通风/关闭执行：轮询与失败呈现与 executeEngine 同口径（codeMsg 原样展示、1008 继续轮询）
    private func executeWindow(ventilate: Bool) async {
        guard let sess = session else { return }
        let name = ventilate ? "车窗通风" : "车窗关闭"
        doorPhase = .running("\(name)指令已下发，等待车辆执行…")
        do {
            let seq = try await CheryAPI.windowCommand(sess, ventilate: ventilate)
            var confirmed = false
            var failureMsg: String?
            for _ in 0..<10 {
                await CheryAPI.sleep(ms: 2000)
                let detail = try await CheryAPI.findResultDetail(sess, seq: seq)
                if detail.result == 0 { confirmed = true; break }
                if detail.result == 1, let msg = detail.codeMsg {
                    failureMsg = msg
                    break
                }
            }
            if confirmed {
                setTerminalPhase(.success("\(name)成功"), clearAfter: 2.5)
                await refresh()
            } else if let failureMsg {
                setTerminalPhase(.failed(failureMsg), clearAfter: 4)
            } else {
                setTerminalPhase(.failed("执行结果未确认"), clearAfter: 4)
            }
        } catch {
            setTerminalPhase(.failed((error as? APIError)?.message ?? error.localizedDescription), clearAfter: 4)
        }
    }

    /// 终态反馈（成功/失败）到时自动消失，免得一直挂在界面上（Lu v27 实测「解锁成功」不消失）
    private var doorPhaseStamp = 0
    private func setTerminalPhase(_ phase: DoorPhase, clearAfter seconds: Double) {
        doorPhase = phase
        doorPhaseStamp += 1
        let stamp = doorPhaseStamp
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, self.doorPhaseStamp == stamp else { return }
            self.doorPhase = .idle
        }
    }

    // MARK: - 状态字段读取（对应原型 g() / doorText / winText）

    func condStr(_ key: String) -> String {
        guard let v = condition?[key] else { return "-" }
        if let s = v as? String { return s.isEmpty ? "-" : s }
        if let n = v as? NSNumber { return n.stringValue }
        return "-"
    }

    func doorText(_ v: String) -> String {
        v == "0" ? "关闭" : v == "1" ? "打开" : v
    }

    func winText(_ v: String) -> String {
        v == "2" ? "关闭" : v == "1" ? "打开" : v
    }

    var isOnline: Bool { condStr("online") == "1" }

    var coordinate: CLLocationCoordinate2D? {
        let latS = condStr("lat"), lonS = condStr("lon")
        guard let lat = Double(latS), let lon = Double(lonS),
              (-90...90).contains(lat), (-180...180).contains(lon),
              !(lat == 0 && lon == 0) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}
