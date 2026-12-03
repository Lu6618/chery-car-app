import Foundation
import CoreLocation

/// 每日签到展示状态（v149）：个人中心页头签到入口读它——
/// phase 是今日签到状态，points/streak 为最近一次查到的积分
/// 与连续签到天数，message 放失败原因/服务端原文（只在个人
/// 中心呈现，不弹窗）
struct CheckinInfo: Equatable {
    enum Phase: Equatable { case unknown, checking, unsigned, signed, failed }
    var phase: Phase = .unknown
    var points: Int?
    var streak: Int?
    var message: String?
}

/// 全局状态（v189 协议全换）：车控协议全部走 ProtocolCore
/// （通道 Client / Plan / Mapper / 确认状态机 / 会话），本类只
/// 剩界面状态与流程编排——授权门、PIN 门、控制确认、签到、
/// 到期提醒的口径与 v188 逐项一致。临时输入的 PIN 只在内存
/// 中短暂存在、验证完成立即丢弃；车控票据由 PCTicketStore
/// 按手机号缓存。设置页可主动预存 PIN（PinVault，本机钥匙
/// 串），执行时自动验证免输；退出登录时一并清除。
@MainActor
final class AppStore: ObservableObject {
    /// 当前会话（新形态 StoredCredentials；老会话由
    /// PCSessionStore.load 在首启时无感迁移，蓝图 §5）
    @Published private(set) var creds: StoredCredentials?
    /// v188 视图层的会话读口别名（字段口径见 StoredCredentials
    /// 的计算属性：carName / plate / modelLine / capabilities 等）
    var session: StoredCredentials? { creds }
    /// 当前车况快照（他的 Snapshot 模型，蓝图 §1）：视图字段
    /// 读取走 condStr（rawFields）与各语义属性（climateOn 等）
    @Published var snapshot: PCSnapshot?
    @Published var isLoggingIn = false
    @Published var isRefreshing = false
    @Published var loginError: String?
    @Published var refreshError: String?
    /// 未授权态（v155）：授权服务明确拒绝（403）后置位，值为服务端
    /// message 原文。置位期间：轮询 refresh 直接跳过、全部控制
    /// 入口拦截。v156 起进门改硬门：置位即停在独立未授权页
    @Published var unauthorizedMessage: String?
    /// 拒绝原因码（v157）：unauthorized / disabled / expired /
    /// device_mismatch；门页按它分流呈现（v182 起 unauthorized
    /// 走「已停止对外开放」关闭分支）
    @Published var unauthorizedReason: String?
    /// 进门放行（v156 硬门）：本次启动已通过授权核对（实时通过或
    /// 离线宽限）才为 true；RootView 据此决定是否实例化主界面
    @Published var authPassed = false
    /// 上次实时通过记录（v156 离线宽限依据）：同一手机号、24 小时内
    private static let lastAuthPassAtKey = "auth.lastPassAt"
    private static let lastAuthPassPhoneKey = "auth.lastPassPhone"
    private func recordAuthPass(phone: String) {
        let ud = UserDefaults.standard
        ud.set(Date().timeIntervalSince1970, forKey: Self.lastAuthPassAtKey)
        ud.set(phone, forKey: Self.lastAuthPassPhoneKey)
    }
    private func hasFreshAuthPass(phone: String) -> Bool {
        let ud = UserDefaults.standard
        guard ud.string(forKey: Self.lastAuthPassPhoneKey) == phone else { return false }
        let t = ud.double(forKey: Self.lastAuthPassAtKey)
        return t > 0 && Date().timeIntervalSince1970 - t < 24 * 3600
    }

    enum DoorPhase: Equatable {
        case idle
        case running(String)
        case success(String)
        case failed(String)
    }
    @Published var doorPhase: DoorPhase = .idle
    /// 每日签到状态（v149，逻辑见文件后部签到段）
    @Published var checkin = CheckinInfo()
    private var checkinRunning = false
    @Published var pinSheetPresented = false
    @Published var pinError: String?
    @Published var pinVerifying = false
    /// PIN 已验证且在有效期内（仅 UI 提示用）
    @Published var pinVerified = false

    /// 控制引擎（随会话重建；票据缓存是进程级单例，不随引擎丢）
    private var engine: PCControlEngine?
    /// PIN 门挂起的动作（验证通过后原样续跑）
    private var pendingAction: PendingAction?

    /// 一组待执行动作 + 反馈文案（座椅加热对 = 两条 seat 动作
    /// 顺序执行，其余均为单条）
    struct PendingAction {
        var actions: [HjAction]
        var runningText: String
        var successText: String
        var refreshAfter: Bool = true
    }

    /// 待确认的离散命令（v118 控制确认）：确认前只暂存、不发
    /// 任何请求；点「确认」后把暂存动作原样执行
    struct PendingConfirm: Identifiable {
        let id = UUID()
        let name: String            // 动作名，弹窗标题 =「确认{name}」
        let run: () -> Void         // 确认后原样执行的原流程
    }
    @Published var pendingConfirm: PendingConfirm?
    /// 终态反馈自动消失的代次戳（防旧计时器误清新状态）
    private var doorPhaseStamp = 0

    init() {
        creds = PCSessionStore.load()
        rebuildEngine()
        // v149：签到展示先用本地缓存顶上（积分/连续天数/今日已签），
        // 前台自动流随后用服务端值刷新
        let ud = UserDefaults.standard
        if let p = ud.object(forKey: "checkin.points") as? Int { checkin.points = p }
        if let s = ud.object(forKey: "checkin.streak") as? Int { checkin.streak = s }
        if ud.string(forKey: "checkin.successDay") == Self.checkinDayString(Date()) {
            checkin.phase = .signed
        }
        if let creds {
            // 存量会话 + 预存 PIN 同步一次镜像，控制中心 / 小组件
            // 按钮立刻可用（v97 口径，镜像形态已换 v2）
            SharedCreds.syncSession(creds)
            SharedCreds.syncPin(PinVault.load())
            Task {
                // 冷启动先过授权预检——未授权直接落未授权态，
                // 不去打必然被拒的车况；放行后才补拉车况
                await recheckAuthorization()
                if authPassed, unauthorizedMessage == nil { await refresh() }
            }
        }
    }

    /// 会话落定统一入口：存盘 + 镜像同步 + 引擎重建
    private func applyCreds(_ newCreds: StoredCredentials) {
        creds = newCreds
        PCSessionStore.save(newCreds)
        SharedCreds.syncSession(newCreds)
        rebuildEngine()
    }

    private func rebuildEngine() {
        guard let creds else { engine = nil; return }
        engine = PCControlEngine(creds: creds, pinProvider: { PinVault.load() })
    }

    /// 引擎执行后可能已续期换令牌：把引擎侧的最新凭据收回来
    private func syncCredsFromEngine() {
        guard let engine, let current = creds, engine.creds != current else { return }
        applyCreds(engine.creds)
    }

    // MARK: - 登录

    /// 短信发码（v194：滑块硬门）——票据由登录页滑块组件
    /// 现拿现用，本层只透传给 PCAuth 组装官方形状 body
    func sendSms(phone: String, ticket: String, randstr: String) async -> String? {
        do {
            return try await PCAuth.sendSms(phone: phone, ticket: ticket, randstr: randstr)
        } catch {
            return errText(error)
        }
    }

    func login(phone: String, code: String) async {
        isLoggingIn = true
        loginError = nil
        defer { isLoggingIn = false }
        do {
            let newCreds = try await PCAuth.loginWithSms(phone: phone, code: code,
                                                         deviceId: AccountServices.deviceId)
            await finishLogin(newCreds)
        } catch {
            loginError = errText(error)
        }
    }

    /// 密码登录（他的第二档，FULL-DIG §5.3）：secret 协商 +
    /// AES/CBC 加密后换令牌，后续与短信登录同流
    func loginWithPassword(phone: String, password: String) async {
        isLoggingIn = true
        loginError = nil
        defer { isLoggingIn = false }
        do {
            let newCreds = try await PCAuth.loginWithPassword(phone: phone, password: password)
            await finishLogin(newCreds)
        } catch {
            loginError = errText(error)
        }
    }

    // MARK: - 智云登录（v190 第二步：T15 独立登录分支）

    /// 智云发短信（920 服务码）：成功返回「验证码已发送」，
    /// 失败返回错误文案（与 sendSms 同口径，视图层共用）
    func sendZhiyunSms(phone: String) async -> String? {
        do {
            return try await PCZhiyunAuth.sendSms(phone: phone)
        } catch {
            return errText(error)
        }
    }

    /// 智云短信登录（921+105 两段 → 900 拉车组装凭据），
    /// 后续与主登录同流（授权硬门 → 车况 → 签到）
    func loginZhiyun(phone: String, code: String) async {
        isLoggingIn = true
        loginError = nil
        defer { isLoggingIn = false }
        do {
            let newCreds = try await PCZhiyunAuth.login(phone: phone, code: code)
            await finishLogin(newCreds)
        } catch {
            loginError = errText(error)
        }
    }

    /// 智云设备验证码（107 请求）：新设备首次登录被要求
    /// 设备校验时用；成功返回「设备验证码已发送」
    func sendZhiyunDeviceCode(phone: String) async -> String? {
        do {
            return try await PCZhiyunAuth.sendDeviceCode(phone: phone)
        } catch {
            return errText(error)
        }
    }

    /// 智云设备校验（108）：成功返回「设备已验证」，之后仍
    /// 走短信验证码登录主链
    func verifyZhiyunDevice(phone: String, code: String) async -> String? {
        do {
            return try await PCZhiyunAuth.verifyDevice(phone: phone, code: code)
        } catch {
            return errText(error)
        }
    }

    /// 登录成功后的共同收尾：落盘 → 授权预检（硬门）→ 放行才
    /// 拉车况 + 自动签到
    private func finishLogin(_ newCreds: StoredCredentials) async {
        applyCreds(newCreds)
        await recheckAuthorization()
        guard authPassed, unauthorizedMessage == nil else { return }
        await refresh()
        autoCheckinIfNeeded()
    }

    func logout() {
        let oldVin = creds?.vin
        if let phone = creds?.phone { PCTicketStore.shared.clear(phone: phone) }
        PCZhiyunTicketStore.clear()
        PCSessionStore.clear()
        SharedCreds.clearAll()
        PinVault.delete()
        PCLionClient.resetWakeup()
        lastCapAttemptAt = nil
        creds = nil
        engine = nil
        snapshot = nil
        if let oldVin { PCConditionCache.shared.remove(vin: oldVin) }
        unauthorizedMessage = nil
        unauthorizedReason = nil
        authPassed = false
        pinVerified = false
        doorPhase = .idle
        pendingAction = nil
        // v149：签到状态与缓存随账号清除，换账号不串
        checkin = CheckinInfo()
        let ud = UserDefaults.standard
        for k in ["checkin.successDay", "checkin.lastAttempt", "checkin.points", "checkin.streak"] {
            ud.removeObject(forKey: k)
        }
    }

    // MARK: - 每日签到（v149）

    /// 本地日期串（设备时区）：签到按自然日判断，跨天自动重置
    private static func checkinDayString(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// 自动签到入口：每次进前台与登录成功后调用。今天已成功
    /// （本地记录）→ 直接呈已签、不打接口；上次失败距今 <30
    /// 分钟 → 节流跳过。执行全程异步，失败不弹窗，只把状态
    /// 留在 checkin 里供个人中心入口呈现与手动重试
    func autoCheckinIfNeeded() {
        guard creds != nil else { return }
        let ud = UserDefaults.standard
        if ud.string(forKey: "checkin.successDay") == Self.checkinDayString(Date()) {
            if checkin.phase != .signed { checkin.phase = .signed }
            return
        }
        if let last = ud.object(forKey: "checkin.lastAttempt") as? Double,
           Date().timeIntervalSince1970 - last < 1800 { return }
        runCheckinFlow()
    }

    /// 手动签到/重试（个人中心签到入口点击）：不受 30 分钟节流限制
    func manualCheckin() {
        guard creds != nil, !checkinRunning else { return }
        runCheckinFlow()
    }

    /// 个人中心打开时刷新展示（只读）：查服务端三件套更新积分/
    /// 连续天数/今日状态，不触发签到
    func refreshCheckinDisplay() {
        guard let creds, !checkinRunning else { return }
        let token = creds.accessToken
        Task { [weak self] in
            guard let self else { return }
            let st = await AccountServices.fetchCheckinStatus(token: token)
            mergeCheckinStatus(st)
            if st.signedToday == true {
                markCheckinSuccess()
                checkin.phase = .signed
            } else if st.reachable {
                if checkin.phase != .signed { checkin.phase = .unsigned }
            } else if checkin.phase == .unknown {
                checkin.phase = .failed
                checkin.message = "签到状态查询失败，请检查网络或重新登录"
            }
        }
    }

    /// 签到主流程（自动/手动共用）：先查服务端状态——已签只落
    /// 记录、不重复调签到；未签才调签到事件码；签后再刷一次积分数
    private func runCheckinFlow() {
        guard let creds, !checkinRunning else { return }
        checkinRunning = true
        checkin.phase = .checking
        let token = creds.accessToken
        Task { [weak self] in
            guard let self else { return }
            defer { checkinRunning = false }
            let st = await AccountServices.fetchCheckinStatus(token: token)
            mergeCheckinStatus(st)
            if st.signedToday == true {
                markCheckinSuccess()
                checkin.phase = .signed
                checkin.message = nil
                return
            }
            guard st.reachable else {
                noteCheckinFailure("签到状态查询失败，请检查网络或重新登录")
                return
            }
            do {
                let r = try await AccountServices.performCheckin(token: token)
                if r.ok {
                    markCheckinSuccess()
                    checkin.phase = .signed
                    checkin.message = nil
                    let st2 = await AccountServices.fetchCheckinStatus(token: token)
                    mergeCheckinStatus(st2)
                } else {
                    noteCheckinFailure(r.message.isEmpty ? "签到失败" : r.message)
                }
            } catch {
                noteCheckinFailure(errText(error))
            }
        }
    }

    private func mergeCheckinStatus(_ st: AccountServices.CheckinStatus) {
        let ud = UserDefaults.standard
        if let p = st.points {
            checkin.points = p
            ud.set(p, forKey: "checkin.points")
        }
        if let s = st.streak {
            checkin.streak = s
            ud.set(s, forKey: "checkin.streak")
        }
    }

    private func markCheckinSuccess() {
        UserDefaults.standard.set(Self.checkinDayString(Date()),
                                  forKey: "checkin.successDay")
    }

    private func noteCheckinFailure(_ message: String) {
        UserDefaults.standard.set(Date().timeIntervalSince1970,
                                  forKey: "checkin.lastAttempt")
        checkin.phase = .failed
        checkin.message = message
    }

    // MARK: - 授权（v155）

    /// 落未授权态：只记第一次的原因；放行标记一并收回——已在
    /// 主界面内撞上 403 时 RootView 随即换回门页（v156 硬门）
    private func noteUnauthorized(_ message: String, reason: String? = nil) {
        if unauthorizedMessage == nil {
            unauthorizedMessage = message
            unauthorizedReason = reason
        }
        authPassed = false
        refreshError = nil
    }

    /// 授权复检：登录成功 / 冷启动 / 回前台 / 门页手动重试时调用。
    /// 三态处理（v156）：实时通过 → 记宽限记录、清未授权态、放行；
    /// 明确拒绝 → 落未授权态停门页；服务不可达 → 只在「本机存有
    /// 同一手机号 24 小时内的通过记录」时离线宽限放行
    func recheckAuthorization() async {
        guard let creds else { return }
        switch await AccountServices.checkAuthorization(creds) {
        case .passed(let expiresAt):
            recordAuthPass(phone: creds.phone)
            unauthorizedMessage = nil
            unauthorizedReason = nil
            authPassed = true
            // v177：到期自动提醒按本次下发的到期时间重排
            AuthExpiryReminder.reschedule(expiresAt: expiresAt)
        case .denied(let msg, let reason):
            noteUnauthorized(msg, reason: reason)
        case .unreachable:
            if !authPassed, unauthorizedMessage == nil,
               hasFreshAuthPass(phone: creds.phone) {
                authPassed = true
            }
        }
    }

    // MARK: - 状态

    /// silent = 前台常驻轮询用（v98）：失败不写 refreshError、不弹错。
    /// 通道分发按他的 Channel 路由（platform 0 → Lion / 1 → Vck，
    /// 其余平台本步返回未接入文案）；会话过期先走他的主动续期
    /// （renewThenDerive）再拉。v168 的 620 通道自愈删除——全换
    /// 口径下通道由登录时的 platform 决定，不再事后翻转
    func refresh(silent: Bool = false) async {
        guard let creds, !isRefreshing else { return }
        // v155：未授权态下轮询直接停；恢复走 recheckAuthorization
        guard unauthorizedMessage == nil else { return }
        isRefreshing = true
        if !silent { refreshError = nil }
        defer { isRefreshing = false }
        do {
            var current = creds
            if current.needsRenewal {
                current = try await PCAuth.ensureFresh(current)
                applyCreds(current)
            }
            let snap: PCSnapshot
            switch current.channel {
            case .lion:
                let client = PCLionClient(session: PCLionSession(creds: current))
                // 官方 App 进车辆页的唤醒动作（进程内按 VIN 只发
                // 一次，失败不挡状态）
                Task { await client.wakeupIfNeeded(iccid: current.currentVehicle?.iccid ?? "",
                                                   sn: current.currentVehicle?.sn ?? "") }
                let body = try await client.realtimeData()
                snap = PCMapper.snapshot(from: body, channel: .lion,
                                         vehicleId: current.vehicleId)
            case .vck:
                let client = PCVckClient(creds: current)
                let body = try await client.getCondition()
                snap = PCMapper.snapshot(from: body, channel: .vck,
                                         vehicleId: current.vehicleId)
            case .zhiyun:
                // v190 第二步：智云 911 车况 → 专属映射（子集
                // 字段，他的 ZhiyunConditionMapper 口径）
                let client = PCZhiyunClient(session: PCZhiyunSession(creds: current))
                let reply = await client.vehicleState(vin: current.vin)
                guard reply.ok, let data = reply.dataObject else {
                    throw PCError(message: reply.displayMessage)
                }
                snap = PCZhiyunMapper.snapshot(from: data,
                                               vehicleId: current.vehicleId)
            default:
                throw PCError(message: PCGuard.unsupportedText)
            }
            snapshot = snap
            PCConditionCache.shared.store(snap, vin: current.vin)
            WidgetBridge.write(app: self)
        } catch {
            if let u = error as? PCUnauthorizedError {
                noteUnauthorized(u.message, reason: u.reason)
            } else if error is PCSessionExpired {
                if !silent { refreshError = "登录已过期，请重新登录" }
            } else if !silent, !isCancellation(error) {
                refreshError = errText(error)
            }
        }
        // 能力集随状态刷新节奏补拉（已有表 / 节流中时内部直接
        // 返回，不新增请求）；独立 Task 跑，不拖住轮询收尾
        if self.creds != nil, unauthorizedMessage == nil {
            Task { await ensureCapabilities() }
        }
    }

    // MARK: - 按车能力集（v185；v189 换他的构造）

    /// 当前会话的能力键集（nil = 还没拉到权限表）。真源在
    /// 会话里（落盘 + 镜像），这里只是读口
    var capabilitySet: Set<String>? { creds?.capabilitySet }

    /// 有映射功能的显隐 / 放行判定（fail-closed，Lu 定）：
    /// 无表 → false；有表 → 任一键命中即 true
    func capabilityOK(_ keys: [String]) -> Bool {
        PCCapabilities.supported(capabilitySet, anyOf: keys)
    }

    /// 无确证映射的功能（一键升温：27 键矩阵里没有对应键）
    /// 的显隐口径：以「权限表存在」为最低背书——有表才显示
    var unmappedFeatureVisible: Bool { capabilitySet != nil }

    /// 权限条目 id 原始集（v191，catalog 条目级门控用；
    /// nil = 还没拉到权限表，fail-closed）
    var grantedPermissionIdSet: Set<String>? { creds?.permissionIdSet }

    private var capFetchInFlight = false
    private var lastCapAttemptAt: Date?

    /// 权限拉取状态（设置页「功能权限」行，v186）：拉不到表时
    /// 把结果摆在明面上——状态 + 脱敏摘要，不再静默失败
    enum CapFetchState: Equatable {
        case idle, fetching, loaded, failed
    }
    @Published private(set) var capFetchState: CapFetchState = .idle
    /// 最近一次拉取的脱敏摘要；同时落 UserDefaults 供车模
    /// 诊断导出引用（键 diag.permissionSummary）
    @Published private(set) var capFetchSummary: String =
        UserDefaults.standard.string(forKey: "diag.permissionSummary") ?? ""

    private func recordCapSummary(_ s: String) {
        capFetchSummary = s
        UserDefaults.standard.set(s, forKey: "diag.permissionSummary")
    }

    /// 设置页「功能权限」行的状态文案
    var permissionStatusText: String {
        if capFetchState == .fetching { return "获取中…" }
        if capabilitySet != nil {
            if let entries = creds?.permissionEntries {
                return "已获取 \(entries) 项"
            }
            return "已获取 \(capabilitySet?.count ?? 0) 项"
        }
        if capFetchState == .failed { return "获取失败" }
        return "未获取"
    }

    /// 设置页「重新获取」按钮：绕过 60 秒节流强制重拉
    func retryCapabilities() {
        Task { await ensureCapabilities(force: true) }
    }

    /// 能力集补拉（挂在 refresh 之后顺手跑）：已有表直接返回；
    /// 没有才拉——vehicleId 缺失先回填车辆列表（令牌过期先
    /// 续期再试），再按他的构造拉权限表（permissionsBody =
    /// {vin, vehicleId, roleTypes}，FULL-DIG §2.2）派生能力集。
    /// 失败保持 nil、60 秒节流后随下一次 refresh 重试；成功
    /// 写回会话落盘（连带刷新凭据镜像）
    func ensureCapabilities(force: Bool = false) async {
        guard let creds else { return }
        if creds.capabilities != nil, !force {
            if capFetchState == .idle { capFetchState = .loaded }
            return
        }
        guard !capFetchInFlight else { return }
        if !force, let last = lastCapAttemptAt,
           Date().timeIntervalSince(last) < 60 { return }
        capFetchInFlight = true
        lastCapAttemptAt = Date()
        capFetchState = .fetching
        defer { capFetchInFlight = false }
        var current = creds
        if current.vehicleId.isEmpty {
            if let filled = await backfillVehicleMeta(current) {
                guard self.creds?.vin == filled.vin else {
                    capFetchState = self.creds?.capabilities != nil ? .loaded : .idle
                    return
                }
                applyCreds(filled)
                current = filled
            }
        }
        let roles = PCCapabilities.authTypes(autMethod: current.autMethod)
        let result: PCPermissionFetchResult
        switch current.channel {
        case .lion:
            result = await PCLionClient(session: PCLionSession(creds: current))
                .permissions(vehicleId: current.vehicleId, roleTypes: roles)
        case .vck:
            result = await PCVckClient(creds: current)
                .permissions(vehicleId: current.vehicleId, roleTypes: roles)
        case .zhiyun:
            // v190：智云 972 权限 → 同一递归收集 + 27 键矩阵
            // 派生（他的 derive 分发里 platform=3 落 Lion 表）
            let client = PCZhiyunClient(session: PCZhiyunSession(creds: current))
            let reply = await client.permissions(vin: current.vin)
            if reply.ok {
                let ids = PCCapabilities.collectPermissionIds(from: reply.json)
                if ids.count >= PCCapabilities.minPlausibleEntries {
                    result = PCPermissionFetchResult(
                        ids: ids, summary: "Zhiyun 成功：resultCode=\(reply.resultCode)，条目 \(ids.count)")
                } else {
                    result = PCPermissionFetchResult(
                        ids: nil, summary: "Zhiyun 失败：条目 \(ids.count) 不足可信下限")
                }
            } else {
                result = PCPermissionFetchResult(
                    ids: nil, summary: "Zhiyun 失败：\(reply.displayMessage)")
            }
        default:
            recordCapSummary("通道未接入，无权限表")
            capFetchState = .failed
            return
        }
        guard let ids = result.ids, !ids.isEmpty else {
            recordCapSummary(result.summary)
            // 已有表时重拉失败不清空旧表，状态按旧表呈现
            capFetchState = self.creds?.capabilities != nil ? .loaded : .failed
            return
        }
        guard var target = PCSessionStore.load(), target.vin == current.vin else {
            recordCapSummary(result.summary)
            capFetchState = .failed
            return
        }
        let derived = PCCapabilities.derive(grantedIds: ids)
        target.capabilities = derived.sorted()
        target.permissionEntries = ids.count
        target.permissionIds = ids.sorted()
        applyCreds(target)
        recordCapSummary("\(result.summary)，派生能力 \(derived.count) 项")
        capFetchState = .loaded
    }

    /// vehicleId 回填：拉消费端车辆列表按 VIN 合并（vehicleId /
    /// 车型元数据）；accessToken 过期先续期再试一次（他的
    /// renewThenDerive）。会话被换掉（退出/重登）时以 VIN 不符
    /// 由调用方丢弃
    private func backfillVehicleMeta(_ creds: StoredCredentials) async -> StoredCredentials? {
        var current = creds
        var vehicles = try? await PCAuth.fetchVehicles(accessToken: current.accessToken)
        if vehicles == nil, let renewed = try? await PCAuth.renewThenDerive(current) {
            current = renewed
            vehicles = try? await PCAuth.fetchVehicles(accessToken: current.accessToken)
        }
        guard let vehicles, let mine = vehicles.first(where: { $0.vin == current.vin })
        else { return nil }
        if let idx = current.vehicles.firstIndex(where: { $0.vin == current.vin }) {
            let old = current.vehicles[idx]
            var merged = mine
            // 展示字段以既有会话为准（列表重拉不该冲掉车名口径）
            if merged.vehicleName.isEmpty { merged.vehicleName = old.vehicleName }
            if merged.modelLine == nil { merged.modelLine = old.modelLine }
            current.vehicles[idx] = merged
        } else {
            current.vehicles.append(mine)
        }
        return current
    }

    /// 取消类错误判定：宿主 Task 被取消时 URLSession 抛
    /// URLError.cancelled、协程检查点抛 CancellationError，
    /// 两者的 localizedDescription 都是光秃秃一句「cancelled」，
    /// 不是车端失败，绝不能进失败文案（v98 Lu 实测）
    func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let e = error as? URLError, e.code == .cancelled { return true }
        return false
    }

    /// 错误文案统一出口：我方错误类型取 message 原文，其余取
    /// localizedDescription。PC* 错误全量在此有分支（且类型
    /// 本身已挂 LocalizedError 双保险）——v191 时代 PCWrongPin
    /// Error 没分支、没 LocalizedError，手动输 PIN 被拒时
    /// PIN sheet 直接显示默认 NSError 文案（Lu 真机实报）
    func errText(_ error: Error) -> String {
        if let e = error as? PCWrongPinError { return e.userText }
        if let e = error as? PCError { return e.message }
        if let e = error as? APIError { return e.message }
        if let e = error as? PCUnauthorizedError { return e.message }
        if let e = error as? PCSessionExpired { return e.message }
        if error is PCNeedsPinError { return "需要输入车控密码" }
        return error.localizedDescription
    }

    /// 命令流程统一失败收尾：取消 → 静默回 idle；未授权 → 落
    /// 未授权态（不塞进 doorPhase 反复弹）；真错误 → 原样呈现
    private func failOrSilence(_ error: Error) {
        if isCancellation(error) {
            doorPhase = .idle
        } else if let u = error as? PCUnauthorizedError {
            noteUnauthorized(u.message, reason: u.reason)
            doorPhase = .idle
        } else {
            setTerminalPhase(.failed(errText(error)), clearAfter: 4)
        }
    }

    // MARK: - 行程记录（按天，他的 TripRecord 映射）

    @Published var trips: [PCTripRecord] = []
    @Published var tripsLoading = false
    @Published var tripsError: String?
    @Published var tripsDay: Date?
    /// 周表小点：yyyy-MM-dd → 当天是否有行程
    @Published var tripDayMarks: [String: Bool] = [:]

    func loadTrips(day: Date) async {
        guard let creds else { return }
        tripsLoading = true
        tripsError = nil
        tripsDay = day
        defer { tripsLoading = false }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        do {
            var built = try await PCTrips.dayTrips(creds: creds, date: f.string(from: day))
            // Lion 最近一趟详情补轨迹点（他的 last() 口径：详情
            // 只读 mileage + points，无车速字段）：仅当查看的是
            // 今天、最新一趟轨迹为空、且详情里程与该趟里程差
            // ≤0.15 km 时才补，对不上宁可不补（v183 口径保留，
            // 属展示层拼装、非协议行为）
            if creds.channel == .lion, Calendar.current.isDateInToday(day), !built.isEmpty,
               let detail = await PCTrips.lastDetail(creds: creds),
               let idx = built.indices.max(by: { built[$0].startAt < built[$1].startAt }),
               built[idx].points.isEmpty,
               abs(built[idx].km - detail.km) <= 0.15, !detail.points.isEmpty {
                built[idx].points = detail.points
            }
            trips = built
            tripDayMarks[f.string(from: day)] = !trips.isEmpty
        } catch {
            tripsError = errText(error)
            trips = []
        }
    }

    /// 周表打点：查所给日期所在周（周一~周日）每天是否有行程。
    /// 已查过的天不重复请求；未来日期不查。每天一次请求，并行发
    func loadWeekMarks(around day: Date) async {
        guard let creds else { return }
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
                    let raw = (try? await PCTrips.dayTrips(creds: creds, date: key)) ?? []
                    return (key, !raw.isEmpty)
                }
            }
            var out: [(String, Bool)] = []
            for await pair in group { out.append(pair) }
            return out
        }
        for (key, has) in marks { tripDayMarks[key] = has }
    }
}

// MARK: - 车控编排（v189：request* 只做确认门 + PIN 门，执行全走 PCControlEngine）

extension AppStore {
    /// 车窗动作（UI 语义，映射到他的 windowsVent/windowsOpen/windowsClose）
    enum WindowAction {
        case ventilate
        case close
        case open
        var name: String {
            switch self {
            case .ventilate: return "车窗通风"
            case .close: return "车窗关闭"
            case .open: return "车窗全开"
            }
        }
        var hjAction: HjAction {
            switch self {
            case .ventilate: return .windowsVent
            case .close: return .windowsClose
            case .open: return .windowsOpen
            }
        }
    }

    /// 车窗四态（显示层口径，v171 跨车型统一判定，与协议层
    /// Snapshot.windowsClosed 的聚合分开：瓷砖翻面看这里）
    enum WindowPose { case closed, ventilating, opened, moving, unknown }

    nonisolated static func windowPose(_ v: String) -> WindowPose {
        switch v {
        case "0", "2", "8", "255", "0xFF": return .closed
        case "1", "9": return .ventilating
        case "3", "10", "11", "12", "13", "14", "15": return .opened
        case "5", "6": return .moving
        default: return .unknown
        }
    }

    private var windowPoses: [WindowPose] {
        [K.frontLeftWindowState, K.frontRightWindowState,
         K.backLeftWindowState, K.backRightWindowState]
            .map { Self.windowPose(condStr($0)) }
    }

    var windowsVentilating: Bool { windowPoses.contains(.ventilating) }
    var windowsFullyOpen: Bool { windowPoses.contains(.opened) }
    var windowsAnyNotClosed: Bool {
        windowPoses.contains { $0 == .ventilating || $0 == .opened || $0 == .moving }
    }

    /// 天窗状态原始值（状态字段实测枚举，与命令枚举同名不同义）
    var sunroofStatus: String { condStr(K.sunroofOperateState) }

    /// 天窗三态（显示层口径，v171 跨车型统一判定，全 App 唯一
    /// 判定源；协议层另有 PCSunroofState 供 Snapshot 语义）
    enum SunroofPose { case closed, tilted, opened, unknown }

    nonisolated static func sunroofPose(op: String, st: String) -> SunroofPose {
        switch op {
        case "2": return .closed
        case "1", "8": return .tilted
        case "3", "6", "7": return .opened
        default: break
        }
        switch st {
        case "0", "1", "255", "0xFF": return .closed
        case "12": return .tilted
        case "-": return .unknown
        default: return .opened
        }
    }

    var sunroofPose: SunroofPose {
        Self.sunroofPose(op: condStr(K.sunroofOperateState),
                         st: condStr(K.sunroofState))
    }
    var sunroofClosed: Bool { sunroofPose == .closed }
    var sunroofTilted: Bool { sunroofPose == .tilted }
    var sunroofOpened: Bool { sunroofPose == .opened }

    /// 空调是否开着（Snapshot 语义：两通道同口径 airState=="0" 为开）
    var airOn: Bool { snapshot?.climateOn ?? (condStr(K.airState) == "0") }

    /// 后备箱是否已解锁/打开（瓷砖高亮口径）
    var trunkOpen: Bool { snapshot?.trunkOpen ?? (condStr(K.trunkDoor) == "1") }

    /// 哨兵模式是否开着（Snapshot 回读，瓷砖翻面与高亮以此为准）
    var sentinelOn: Bool { snapshot?.sentinelOn ?? (condStr(K.sentinelMode) == "1") }

    /// 当前目标温度（Snapshot.climateTemp；无值兜底 20.0）
    var airTemperatureValue: Double { snapshot?.climateTemp ?? 20.0 }

    /// 座椅状态（>0 为开；档位语义见他的 seat 动作 level 0–3）
    var driverSeatHeatingOn: Bool { (Int(condStr(K.dSeatHeatingState)) ?? 0) > 0 }
    var passengerSeatHeatingOn: Bool { (Int(condStr(K.pSeatHeatingState)) ?? 0) > 0 }
    var anySeatHeatingOn: Bool { driverSeatHeatingOn || passengerSeatHeatingOn }
    var driverSeatVentilatingOn: Bool { (Int(condStr(K.dSeatVentilateState)) ?? 0) > 0 }
    var passengerSeatVentilatingOn: Bool { (Int(condStr(K.pSeatVentilateState)) ?? 0) > 0 }

    /// 当前会话是否 Lion（platform=0）线
    var isASC: Bool { creds?.channel == .lion }

    // MARK: 控制确认（v118 设置开关 app.controlConfirm，默认关）

    /// 统一拦截点：全部离散命令的 request* 公开入口先过此门——
    /// 开关开 → 暂存 + 弹确认；关 → 直接执行。例外：空调温度步进
    /// requestAirTemperature 不经此门（连续调节）；快捷指令 / 控制
    /// 中心 / 小组件走扩展内执行、不经 AppStore，不受此开关影响
    func confirmGate(_ name: String, _ run: @escaping () -> Void) {
        if UserDefaults.standard.bool(forKey: "app.controlConfirm") {
            pendingConfirm = PendingConfirm(name: name, run: run)
        } else {
            run()
        }
    }

    /// 确认弹窗点「确认」：取出待执行动作原样执行
    func approveConfirm() {
        let pending = pendingConfirm
        pendingConfirm = nil
        pending?.run()
    }

    /// 确认弹窗点「取消」：什么都不发
    func cancelConfirm() {
        pendingConfirm = nil
    }

    // MARK: PIN 门

    private var ticketValid: Bool {
        guard let creds,
              let t = PCTicketStore.shared.ticket(phone: creds.phone) else {
            if pinVerified { pinVerified = false }
            return false
        }
        if t.isValid { return true }
        pinVerified = false
        return false
    }

    /// 全部车控的统一入口：票据有效 → 直接执行；预存了 PIN →
    /// 静默验证（面容模式先过面容，v171）；都没有 → 挂起动作
    /// 弹 PIN 输入。未授权态在 PIN 门之前拦截（v155）
    func gateAndRun(_ pending: PendingAction) {
        guard creds != nil else { return }
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        if ticketValid {
            Task { await runPending(pending) }
        } else if let saved = PinVault.load() {
            pendingAction = pending
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(saved)
        } else {
            pendingAction = pending
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 强制验密门（v191，catalog dangerous 条目专用）：他的
    /// 口径——危险动作「需要先验证车控密码」，不吃现行票据
    /// 缓存：先清票据，再走一次显性验证（面容模式先过面容
    /// 再静默提交预存 PIN；其余情形一律弹 PIN sheet 手动
    /// 输入，哪怕本机存有 PIN 也不静默带过）
    func gateAndRunVerified(_ pending: PendingAction) {
        guard let creds else { return }
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        PCTicketStore.shared.clear(phone: creds.phone)
        pendingAction = pending
        let method = UserDefaults.standard.string(forKey: "app.verifyMethod") ?? "pin"
        if method == "face", Biometrics.available, PinVault.load() != nil {
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(PinVault.load()!)
        } else {
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 实验功能区执行入口（v191）：普通条目走常规 PIN 门；
    /// dangerous 条目走强制验密门（他的「需验密」口径）
    func runCatalog(_ entry: PCCatalogEntry, params: [String: PCCatalogValue]) {
        let pending = PendingAction(
            actions: [.catalog(entry.id, params)],
            runningText: "\(entry.label)指令已下发，等待车辆执行…",
            successText: "\(entry.label)执行成功")
        if entry.dangerous {
            gateAndRunVerified(pending)
        } else {
            gateAndRun(pending)
        }
    }

    /// 预存 PIN 的验证入口（v171）：验证方式为面容且本机面容
    /// 可用时先过面容——通过才静默提交预存 PIN，失败/取消回退
    /// 弹 PIN sheet 手动输入（挂起指令原样保留）
    private func submitSavedPinWithGate(_ saved: String) {
        let method = UserDefaults.standard.string(forKey: "app.verifyMethod") ?? "pin"
        guard method == "face", Biometrics.available else {
            Task { await submitPin(saved, silent: true) }
            return
        }
        Task {
            if await Biometrics.verify(reason: "验证面容以控制车辆") {
                await submitPin(saved, silent: true)
            } else {
                pinError = nil
                pinSheetPresented = true
            }
        }
    }

    /// 提交 PIN：验证成功后立刻执行挂起的指令。临时输入的 PIN 用完即弃；
    /// silent = 用预存 PIN 静默验证——失败说明密码已改：清除预存、回退
    /// 弹 sheet 手动输入（不盲重试）。格式口径换他的：必须 6 位数字
    func submitPin(_ pin: String, silent: Bool = false) async {
        guard creds != nil, let engine else { return }
        guard PCControlPassword.isPinFormat(pin) else {
            pinError = "车控密码必须是 6 位数字"
            return
        }
        pinVerifying = true
        pinError = nil
        defer { pinVerifying = false }
        do {
            _ = try await engine.validPin(pin)
            syncCredsFromEngine()
            pinVerified = true
            // v171：面容模式下手动输对一次即预存 PIN，之后走面容+
            // 静默验证、不必每次手输；控制密码模式不自动预存
            if !silent,
               UserDefaults.standard.string(forKey: "app.verifyMethod") == "face" {
                PinVault.save(pin)
            }
            pinSheetPresented = false
            if let pending = pendingAction {
                pendingAction = nil
                await runPending(pending)
            }
        } catch {
            if isCancellation(error) {
                cancelPin()
                doorPhase = .idle
            } else if let u = error as? PCUnauthorizedError {
                noteUnauthorized(u.message, reason: u.reason)
                doorPhase = .idle
            } else if silent {
                PinVault.delete()
                doorPhase = .idle
                pinError = "已保存的车控密码不正确（可能已修改），已清除，请重新输入"
                pinSheetPresented = true
            } else {
                pinError = errText(error)
            }
        }
    }

    func cancelPin() {
        pendingAction = nil
        pinSheetPresented = false
        pinError = nil
    }

    /// 执行一组动作（顺序）：引擎内部完成 Guard / 票据 / 通道
    /// Plan / 确认状态机；成功后优先落引擎带回的确认快照，
    /// 没有再走 refresh（口径与 v188 的「确认后刷车况」一致）
    private func runPending(_ pending: PendingAction) async {
        guard let engine else { return }
        doorPhase = .running(pending.runningText)
        do {
            var lastSnap: PCSnapshot?
            for action in pending.actions {
                if let s = try await engine.execute(action) { lastSnap = s }
            }
            syncCredsFromEngine()
            if let lastSnap {
                snapshot = lastSnap
                if let vin = creds?.vin { PCConditionCache.shared.store(lastSnap, vin: vin) }
                WidgetBridge.write(app: self)
            }
            setTerminalPhase(.success(pending.successText), clearAfter: 2.5)
            if pending.refreshAfter { await refresh() }
        } catch let e as PCNeedsPinError {
            // 票据在门内失效（极少）：回 PIN 门重走，动作不丢
            _ = e
            pendingAction = pending
            pinError = nil
            pinSheetPresented = true
            doorPhase = .idle
        } catch let e as PCWrongPinError {
            // 引擎用预存 PIN 静默验证被拒：预存已不可信，清掉回手动输入
            PinVault.delete()
            pendingAction = pending
            pinError = e.message
            pinSheetPresented = true
            doorPhase = .idle
        } catch {
            failOrSilence(error)
        }
    }

    /// 终态反馈（成功/失败）到时自动消失（Lu v27 实测要求）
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

    // MARK: request* 入口（确认门 → PIN 门 → 引擎）

    func requestDoor(lock: Bool) {
        confirmGate(lock ? "上锁" : "解锁") { [weak self] in
            self?.gateAndRun(PendingAction(
                actions: [lock ? .lock : .unlock],
                runningText: "\(lock ? "上锁" : "解锁")指令已下发，等待车辆执行…",
                successText: "\(lock ? "上锁" : "解锁")成功"))
        }
    }

    func requestEngine(start: Bool) {
        confirmGate(start ? "启动" : "熄火") { [weak self] in
            self?.gateAndRun(PendingAction(
                actions: [start ? .engineStart : .engineStop],
                runningText: "\(start ? "启动" : "熄火")指令已下发，等待车辆执行…",
                successText: "\(start ? "启动" : "熄火")成功"))
        }
    }

    func requestWindow(_ action: WindowAction) {
        let confirmName: String
        switch action {
        case .ventilate: confirmName = "车窗通风"
        case .close: confirmName = "关闭车窗"
        case .open: confirmName = "开车窗"
        }
        confirmGate(confirmName) { [weak self] in
            self?.gateAndRun(PendingAction(
                actions: [action.hjAction],
                runningText: "\(action.name)指令已下发，等待车辆执行…",
                successText: "\(action.name)成功"))
        }
    }

    /// 寻车：命令被接受即反馈成功（官方 App 即发即走），不刷车况
    func requestFindCar() {
        confirmGate("寻车") { [weak self] in
            self?.gateAndRun(PendingAction(
                actions: [.findCar(.both)],
                runningText: "寻车指令已下发…",
                successText: "寻车成功",
                refreshAfter: false))
        }
    }

    /// 后备箱：照旧口径发开尾门（他的 trunkOpen 动作）
    func requestTrunk() {
        confirmGate("开后备箱") { [weak self] in
            self?.gateAndRun(PendingAction(
                actions: [.trunkOpen],
                runningText: "后备箱解锁指令已下发…",
                successText: "后备箱已解锁"))
        }
    }

    func requestSentinel(on: Bool) {
        confirmGate(on ? "打开哨兵模式" : "关闭哨兵模式") { [weak self] in
            self?.gateAndRun(PendingAction(
                actions: [on ? .sentinelOn : .sentinelOff],
                runningText: "\(on ? "打开" : "关闭")哨兵模式指令已下发，等待车辆执行…",
                successText: on ? "哨兵模式已打开" : "哨兵模式已关闭"))
        }
    }

    /// 天窗（op = 命令值："1" 打开 / "2" 翘起 / "0" 关闭）
    func requestSunroof(op: String, name: String) {
        let confirmName = op == "1" ? "开天窗" : (op == "2" ? "天窗翘起" : "关天窗")
        let action: HjAction = op == "1" ? .sunroofOpen : (op == "2" ? .sunroofTilt : .sunroofClose)
        confirmGate(confirmName) { [weak self] in
            self?.gateAndRun(PendingAction(
                actions: [action],
                runningText: "\(name)指令已下发，等待车辆执行…",
                successText: "\(name)成功"))
        }
    }

    /// 天窗翘起时点「开天窗」：照官方 App 本地拦截——不发命令、
    /// 不走 PIN，直接提示先关闭（抓包实证）
    func notifySunroofTiltedBlock() {
        if case .running = doorPhase { return }
        setTerminalPhase(.failed("请先关闭天窗"), clearAfter: 2.5)
    }

    /// 空调开关：开带当前目标温度，关走他的 climateOff
    func requestAirPower() {
        confirmGate(airOn ? "关空调" : "开空调") { [weak self] in
            guard let self else { return }
            if self.airOn {
                self.gateAndRun(PendingAction(
                    actions: [.climateOff],
                    runningText: "空调关闭指令已下发，等待车辆执行…",
                    successText: "空调关闭成功"))
            } else {
                self.gateAndRun(PendingAction(
                    actions: [.climateOn(temp: self.airTemperatureValue)],
                    runningText: "空调开启指令已下发，等待车辆执行…",
                    successText: "空调开启成功"))
            }
        }
    }

    /// 前除霜（他的 defrostFront 动作；Vck 通道无此 Plan，
    /// 执行时由引擎按他的口径回未接入文案）
    func requestFrontDefrost(on: Bool) {
        confirmGate(on ? "开前除霜" : "关前除霜") { [weak self] in
            self?.gateAndRun(PendingAction(
                actions: [.defrostFront(on: on)],
                runningText: "\(on ? "开" : "关")前除霜指令已下发，等待车辆执行…",
                successText: on ? "前除霜开启成功" : "前除霜关闭成功"))
        }
    }

    /// 空气净化（他的 airPurify 动作；Vck 通道同上）
    func requestAirPurify(on: Bool) {
        confirmGate(on ? "开空气净化" : "关空气净化") { [weak self] in
            self?.gateAndRun(PendingAction(
                actions: [.airPurify(on: on)],
                runningText: "\(on ? "开" : "关")空气净化指令已下发，等待车辆执行…",
                successText: on ? "空气净化开启成功" : "空气净化关闭成功"))
        }
    }

    /// 调温（空调开着时）：他的 climateTemp 动作，不经确认门（连续调节）
    func requestAirTemperature(_ value: Double) {
        gateAndRun(PendingAction(
            actions: [.climateTemp(value)],
            runningText: "温度调至 \(String(format: "%.1f", value))°指令已下发，等待车辆执行…",
            successText: "温度调至 \(String(format: "%.1f", value))°成功"))
    }

    /// 单个座椅开关（key = 状态字段名，映射到他的 seat 动作
    /// slot × mode；开 = 2 档，与旧口径一致）
    func requestSeat(key: String, on: Bool, name: String) {
        confirmGate(on ? "开\(name)" : "关\(name)") { [weak self] in
            guard let self, let seat = Self.seatAction(forKey: key, on: on) else { return }
            self.gateAndRun(PendingAction(
                actions: [seat],
                runningText: "\(name)\(on ? "开启" : "关闭")指令已下发，等待车辆执行…",
                successText: "\(name)\(on ? "开启" : "关闭")成功"))
        }
    }

    /// 座椅加热（车控页瓷砖）：主+副驾两条 seat 动作顺序执行
    func requestSeatHeatPair(on: Bool) {
        confirmGate(on ? "开座椅加热" : "关座椅加热") { [weak self] in
            self?.gateAndRun(PendingAction(
                actions: [.seat(slot: .driver, mode: .heat, level: on ? 2 : 0),
                          .seat(slot: .passenger, mode: .heat, level: on ? 2 : 0)],
                runningText: "座椅加热\(on ? "开启" : "关闭")指令已下发，等待车辆执行…",
                successText: "座椅加热\(on ? "开启" : "关闭")成功"))
        }
    }

    /// 状态字段名 → 他的 seat 动作（后排座椅在 UI 层没有入口，
    /// 返回 nil 的 key 不发）
    private static func seatAction(forKey key: String, on: Bool) -> HjAction? {
        let level = on ? 2 : 0
        switch key {
        case K.dSeatHeatingState: return .seat(slot: .driver, mode: .heat, level: level)
        case K.pSeatHeatingState: return .seat(slot: .passenger, mode: .heat, level: level)
        case K.dSeatVentilateState: return .seat(slot: .driver, mode: .vent, level: level)
        case K.pSeatVentilateState: return .seat(slot: .passenger, mode: .vent, level: level)
        default: return nil
        }
    }

    // MARK: - 状态字段读取（对应原型 g() / doorText / winText）

    func condStr(_ key: String) -> String {
        guard let v = snapshot?.rawFields[key], !v.isEmpty else { return "-" }
        return v
    }

    // MARK: - 胎压（v189：走他的 Snapshot 归一——双键名家族在
    // Mapper 里已归一到 bar，本处只按角位取；他的模型无胎温，
    // 详情页胎温文案已随 UI 收口删除）

    /// 角位键（视图传的 barKey 是短键家族字段名）→ Snapshot 角位名
    private func tyreCorner(_ barKey: String) -> String? {
        switch barKey {
        case K.lFrontTyre: return "frontLeft"
        case K.rFrontTyre: return "frontRight"
        case K.lRearTyre: return "rearLeft"
        case K.rRearTyre: return "rearRight"
        default: return nil
        }
    }

    func tyreBar(kpaKey: String, barKey: String) -> Double? {
        guard let corner = tyreCorner(barKey) else { return nil }
        return snapshot?.tirePressures[corner] ?? nil
    }

    /// 首页胎压条：bar 一位小数；无数据 "-"
    func tyreBarText(kpaKey: String, barKey: String) -> String {
        guard let b = tyreBar(kpaKey: kpaKey, barKey: barKey) else { return "-" }
        return String(format: "%.1f", b)
    }

    /// 详情页胎压格：kPa 整数；无数据 "-"
    func tyreKPaText(kpaKey: String, barKey: String) -> String {
        guard let b = tyreBar(kpaKey: kpaKey, barKey: barKey) else { return "-" }
        return String(Int((b * 100).rounded()))
    }

    // MARK: - 混动 / 纯电能源（v189：他的 Snapshot 只有电量与
    // 纯电续航——充电状态 / 平均电耗不在他的模型里，UI 已收口）

    struct VehicleEnergy {
        var batteryPercent: Double?
        var electricRangeKm: Int?
    }

    var energy: VehicleEnergy {
        VehicleEnergy(batteryPercent: snapshot?.batteryPercent,
                      electricRangeKm: snapshot?.rangeEv.map { Int($0) })
    }

    /// 是否混动 / 纯电（有电量或纯电续航数据即是）
    var isHybrid: Bool {
        energy.batteryPercent != nil || energy.electricRangeKm != nil
    }

    func doorText(_ v: String) -> String {
        v == "0" ? "关闭" : v == "1" ? "打开" : v
    }

    func winText(_ v: String) -> String {
        v == "2" ? "关闭" : v == "1" ? "打开" : v
    }

    var isOnline: Bool {
        if snapshot?.rawFields[K.online] != nil { return condStr(K.online) == "1" }
        return snapshot != nil
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let lat = snapshot?.latitude, let lon = snapshot?.longitude,
              (-90...90).contains(lat), (-180...180).contains(lon),
              !(lat == 0 && lon == 0) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}
