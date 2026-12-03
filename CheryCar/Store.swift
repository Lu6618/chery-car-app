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

/// 全局状态：调用时机与 Scripting 原型 index.tsx 保持一致
/// （进 App 自动拉状态、控制成功后自动刷新、PIN 验证后 10 分钟免输）。
/// 临时输入的 PIN 只在内存中短暂存在、验证完成立即丢弃；车控令牌 同样只存内存。
/// 设置页可主动预存 PIN（PinVault，本机钥匙串），执行时自动验证免输；退出登录时一并清除。
@MainActor
final class AppStore: ObservableObject {
    @Published var session: Session?
    @Published var condition: [String: Any]?
    @Published var isLoggingIn = false
    @Published var isRefreshing = false
    @Published var loginError: String?
    @Published var refreshError: String?
    /// 未授权态（v155）：授权服务明确拒绝（403）后置位，值为服务端
    /// message 原文。置位期间：轮询 refresh 直接跳过（不再每 3 秒打
    /// 一次必拒的请求）、全部控制入口拦截。v156 起进门改硬门：置位
    /// 即停在独立未授权页（RootView 不实例化主界面），不再用首页
    /// 横幅呈现。清除时机：回前台 / 门页「重新检查」时走 授权预检接口
    /// 复检通过，或退出登录
    @Published var unauthorizedMessage: String?
    /// 拒绝原因码（v157）：与 unauthorizedMessage 并行发布，值为
    /// 服务端 error 字段（unauthorized / disabled / expired /
    /// device_mismatch）；门页按它分流——未授权/过期走自助授权
    /// 二维码分支，停用/设备不一致走联系管理员分支。服务端没给
    /// 码时为 nil，门页按联系管理员分支兜底（message 照常展示）
    @Published var unauthorizedReason: String?
    /// 进门放行（v156 硬门）：本次启动已通过授权核对（实时通过或
    /// 离线宽限）才为 true；RootView 据此决定是否实例化主界面。
    /// 与 unauthorizedMessage 的关系：被拒 = message 非空且本值
    /// false；核对未下结论（首检中 / 服务不可达且无宽限记录）=
    /// message 为空且本值 false，门页呈核对中态可重试
    @Published var authPassed = false
    /// 上次实时通过记录（v156 离线宽限依据）：成功 check 时把
    /// 时刻 + 手机号一并落盘；宽限只认「同一手机号、24 小时内」
    /// 的记录，换账号登录不串。退出登录不清除（记录按手机号
    /// 隔离，留着给同一账号下次冷启动抖动时兜底）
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

    private var jtwToken: String?
    private var jtwUntil: Date?
    private var pendingLock: Bool?
    private var pendingEngine: Bool?
    private var pendingWindow: WindowAction?
    private var pendingFindCar = false
    private var pendingTrunk = false
    private var pendingSunroof: (op: String, name: String)?
    private var pendingAirOrders: [AirOrder]?
    private var pendingAirLabel = ""
    private var pendingSentinel: Bool?
    private var pendingTheft: Bool?
    /// 防盗提醒当前状态（v184）：不在车况里，靠专用 GET 回读
    /// （仅 A 线，见 refreshTheftRemind）；nil = 尚未读到，瓷砖
    /// 显示未知面、不臆测翻面
    @Published var theftRemindOn: Bool?
    private var theftVin = ""
    private var theftFetching = false

    init() {
        session = CheryAPI.loadSession()
        // v149：签到展示先用本地缓存顶上（积分/连续天数/今日已签），
        // 前台自动流随后用服务端值刷新
        let ud = UserDefaults.standard
        if let p = ud.object(forKey: "checkin.points") as? Int { checkin.points = p }
        if let s = ud.object(forKey: "checkin.streak") as? Int { checkin.streak = s }
        if ud.string(forKey: "checkin.successDay") == Self.checkinDayString(Date()) {
            checkin.phase = .signed
        }
        if let session {
            // v97 回填：本版之前登录的用户镜像还是空的，启动时把存量
            // 会话 + 预存 PIN 同步一次，控制中心 / 小组件按钮立刻可用
            SharedCreds.syncSession(session)
            SharedCreds.syncPin(PinVault.load())
            Task {
                // v155：冷启动先过授权预检——未授权直接落未授权态，
                // 不去打必然被拒的车况（refresh 内部也会被未授权态拦下）
                // v156：放行（含离线宽限）后才补拉车况；停在门页时
                // 不打任何车况请求
                await recheckAuthorization()
                if authPassed, unauthorizedMessage == nil { await refresh() }
            }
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
            // v155：登录成功先过授权预检——未授权直接落未授权态，
            // 不再往下打车况与签到
            // v156：硬门——未放行（被拒或服务不可达且无宽限记录）
            // 同样停在这里，界面停在门页等复检
            await recheckAuthorization()
            guard authPassed, unauthorizedMessage == nil else { return }
            await refresh()
            autoCheckinIfNeeded()
        } catch {
            loginError = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    func logout() {
        CheryAPI.clearSession()
        PinVault.delete()
        // v185：能力集补拉的节流状态随会话清（能力集本身在
        // 会话里、已随 clearSession 一并清掉）
        lastCapAttemptAt = nil
        // v161：ASC wakeup 的「本进程已发」标记随会话清除，
        // 换账号/换车重新登录后按新 VIN 再发一次
        LionAPI.resetWakeup()
        session = nil
        condition = nil
        unauthorizedMessage = nil
        unauthorizedReason = nil
        authPassed = false
        jtwToken = nil
        jtwUntil = nil
        pinVerified = false
        doorPhase = .idle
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

    /// 自动签到入口：每次进前台（CheryCarApp 的 scenePhase）与
    /// 登录成功后调用。今天已成功（本地记录）→ 直接呈已签、不
    /// 打接口；上次失败距今 <30 分钟 → 节流跳过（不刷接口，也
    /// 不锁死一整天：满 30 分钟后下次进前台再试）。执行全程
    /// 异步，绝不阻塞启动与首页；失败不弹窗，只把状态留在
    /// checkin 里供个人中心入口呈现与手动重试
    func autoCheckinIfNeeded() {
        guard session != nil else { return }
        let ud = UserDefaults.standard
        if ud.string(forKey: "checkin.successDay") == Self.checkinDayString(Date()) {
            if checkin.phase != .signed { checkin.phase = .signed }
            return
        }
        if let last = ud.object(forKey: "checkin.lastAttempt") as? Double,
           Date().timeIntervalSince1970 - last < 1800 { return }
        runCheckinFlow()
    }

    /// 手动签到/重试（个人中心签到入口点击）：不受 30 分钟节流
    /// 限制；流程内部仍先查服务端状态，已签只记录不重复调
    func manualCheckin() {
        guard session != nil, !checkinRunning else { return }
        runCheckinFlow()
    }

    /// 个人中心打开时刷新展示（只读）：查服务端三件套更新积分/
    /// 连续天数/今日状态，不触发签到（签到归自动流与手动按钮）。
    /// 服务端说已签 → 顺手落本地成功记录，自动流今天不再跑
    func refreshCheckinDisplay() {
        guard let sess = session, !checkinRunning else { return }
        let token = sess.accessToken
        Task { [weak self] in
            guard let self else { return }
            let st = await CheryAPI.fetchCheckinStatus(token: token)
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

    /// 签到主流程（自动/手动共用）：先查服务端状态——已签（如
    /// 已在官方 App 签过）只落记录、不重复调签到；未签才调
    /// 签到事件码；签后再刷一次积分数。失败一律记尝试时间（自动
    /// 流据此节流）+ 状态置 failed，原因原样保留
    private func runCheckinFlow() {
        guard let sess = session, !checkinRunning else { return }
        checkinRunning = true
        checkin.phase = .checking
        let token = sess.accessToken
        Task { [weak self] in
            guard let self else { return }
            defer { checkinRunning = false }
            let st = await CheryAPI.fetchCheckinStatus(token: token)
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
                let r = try await CheryAPI.performCheckin(token: token)
                if r.ok {
                    markCheckinSuccess()
                    checkin.phase = .signed
                    checkin.message = nil
                    let st2 = await CheryAPI.fetchCheckinStatus(token: token)
                    mergeCheckinStatus(st2)
                } else {
                    noteCheckinFailure(r.message.isEmpty ? "签到失败" : r.message)
                }
            } catch {
                noteCheckinFailure((error as? APIError)?.message ?? "签到失败，请稍后重试")
            }
        }
    }

    private func mergeCheckinStatus(_ st: CheryAPI.CheckinStatus) {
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

    /// 落未授权态：只记第一次的原因（轮询与命令可能并发撞上 403，
    /// 文案以服务端首次返回为准，不来回跳）；同时清掉普通刷新错误，
    /// 界面只在门页一处呈现；放行标记一并收回——已在主界面内撞上
    /// 403 时 RootView 随即换回门页（v156 硬门）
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
    /// 明确拒绝 → 落未授权态停门页；服务不可达 → 不下结论，只在
    /// 「本机存有同一手机号 24 小时内的通过记录」时离线宽限放行
    /// （防授权服务抖动把机主锁在门外），无记录则维持现状——门
    /// 页保持核对中态可重试、已在主界面内不踢出
    func recheckAuthorization() async {
        guard let sess = session else { return }
        switch await CheryAPI.checkAuthorization(sess) {
        case .passed(let expiresAt):
            recordAuthPass(phone: sess.phone)
            unauthorizedMessage = nil
            unauthorizedReason = nil
            authPassed = true
            // v177：到期自动提醒按本次下发的到期时间重排
            //（续期自动跟新日期；长期 / 关通知开关时内部收敛）
            AuthExpiryReminder.reschedule(expiresAt: expiresAt)
        case .denied(let msg, let reason):
            noteUnauthorized(msg, reason: reason)
        case .unreachable:
            if !authPassed, unauthorizedMessage == nil,
               hasFreshAuthPass(phone: sess.phone) {
                authPassed = true
            }
        }
    }

    // MARK: - 状态

    /// silent = 前台常驻轮询用（v98）：失败不写 refreshError、不弹错，免得轮询
    /// 把偶发网络抖动刷成界面红字；手动 / 进页刷新照旧呈现错误。
    /// 取消类错误（宿主 Task 被取消）一律静默——其 localizedDescription 是
    /// 一句「cancelled」，曾被当失败展示（v98 Lu 报，见 isCancellation）。
    func refresh(silent: Bool = false) async {
        guard let sess = session, !isRefreshing else { return }
        // v155：未授权态下轮询直接停——每 3 秒打一次必拒请求是无谓
        // 风暴；恢复走 recheckAuthorization（回前台 / 横幅按钮）
        guard unauthorizedMessage == nil else { return }
        isRefreshing = true
        if !silent { refreshError = nil }
        defer { isRefreshing = false }
        do {
            // v161 双通道分发：ASC 车走 lioncloud 实时状态（映射后
            // 的字典与 A 线同形，下游无感知）；A 线行为零改动。
            // ASC 首次刷新顺手补发 wakeup（官方 App 进车辆页的
            // 唤醒动作，失败不挡状态，见 LionAPI.wakeupIfNeeded）
            if sess.channel == .asc {
                LionAPI.wakeupIfNeeded(sess)
                condition = try await LionAPI.getCondition(sess)
            } else {
                condition = try await CheryAPI.getCondition(sess)
            }
        } catch {
            // v168 通道自愈：A 线回 620「请先进行车辆绑定」= 这辆车
            // 不在 cloudrive 名下——登录时 platform 字段缺失/异型
            // 导致通道误判的车会在这里探活 NTSP，通了就翻转会话
            // 通道并落盘（含凭据镜像），用户无感、后续控制/行程/
            // 组件全部走对线。探活节流 120 秒，免得真故障时每
            // 3 秒轮询双倍打请求
            if sess.channel == .cloudrive,
               let ae = error as? APIError, ae.message.contains("resultCode=620"),
               lastChannelProbeAt.map({ Date().timeIntervalSince($0) > 120 }) ?? true,
               let healed = await probeAndFlipToASC(sess) {
                condition = healed
                // v185：通道刚翻转，能力集顺手按新通道补拉
                Task { await ensureCapabilities() }
                return
            }
            if let u = error as? UnauthorizedError {
                noteUnauthorized(u.message, reason: u.reason)
            } else if !silent, !isCancellation(error) {
                refreshError = (error as? APIError)?.message ?? error.localizedDescription
            }
        }
        // v185：能力集随状态刷新节奏补拉（已有表 / 节流中时
        // 内部直接返回，不新增请求）；独立 Task 跑，不拖住
        // 3 秒轮询的收尾
        if session != nil, unauthorizedMessage == nil {
            Task { await ensureCapabilities() }
        }
    }

    /// v168 通道探活节流戳（见 refresh 内自愈逻辑）
    private var lastChannelProbeAt: Date?

    /// v168：探活 NTSP 并翻转会话通道。通了才翻——改 channel /
    /// platform、落盘（saveSession 连带刷新凭据镜像，小组件与
    /// 控制中心跟着走对线）、补一次 wakeup，返回 NTSP 状态字典；
    /// 探不通返回 nil，会话原样不动、原 620 照常呈现
    private func probeAndFlipToASC(_ sess: Session) async -> [String: Any]? {
        lastChannelProbeAt = Date()
        var s2 = sess
        s2.channel = .asc
        s2.platform = 0
        // v185：通道变了，能力集按新通道重拉（旧通道的表作废）
        s2.capabilities = nil
        guard let c = try? await LionAPI.getCondition(s2) else { return nil }
        session = s2
        CheryAPI.saveSession(s2)
        LionAPI.wakeupIfNeeded(s2)
        return c
    }

    // MARK: - 按车能力集（v185）

    /// 当前会话的能力键集（nil = 还没拉到权限表）。真源在
    /// 会话里（落盘 + 镜像），这里只是读口
    var capabilitySet: Set<String>? { session?.capabilities.map { Set($0) } }

    /// 有映射功能的显隐 / 放行判定（fail-closed，Lu 定）：
    /// 无表 → false；有表 → 任一键命中即 true（开关类控件
    /// 传开/关两键、任一有权限即显示，执行侧再按方向细查）
    func capabilityOK(_ keys: [String]) -> Bool {
        Capabilities.supported(capabilitySet, anyOf: keys)
    }

    /// 无确证映射的功能（防盗提醒 / 一键升温：27 键矩阵里
    /// 没有对应键）的显隐口径：以「权限表存在」为最低背书
    /// ——有表才显示、无表同样藏（fail-closed 精神下不给
    /// 无背书的功能留例外；Lu 可一句话翻转本口径）
    var unmappedFeatureVisible: Bool { capabilitySet != nil }

    private var capFetchInFlight = false
    private var lastCapAttemptAt: Date?

    /// v186 权限拉取状态（设置页「功能权限」行）：拉不到表
    /// 时把结果摆在明面上——状态 + 脱敏摘要（通道 / 结果
    /// 码 / 响应形态 / 条目数），不再像 v185 那样静默失败、
    /// 只能盲猜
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

    /// 设置页「功能权限」行的状态文案：已获取 N 项（N =
    /// 权限条目数）/ 获取中 / 获取失败 / 未获取
    var permissionStatusText: String {
        if capFetchState == .fetching { return "获取中…" }
        if capabilitySet != nil {
            if let entries = session?.permissionEntries {
                return "已获取 \(entries) 项"
            }
            return "已获取 \(capabilitySet?.count ?? 0) 项"
        }
        if capFetchState == .failed { return "获取失败" }
        return "未获取"
    }

    /// 设置页「重新获取」按钮：绕过 60 秒节流强制重拉
    /// （已有表也刷新，服务端权限变更后不用等重登）
    func retryCapabilities() {
        Task { await ensureCapabilities(force: true) }
    }

    /// 能力集补拉（挂在 refresh 成功之后顺手跑，不新增请求
    /// 节奏）：已有表直接返回；没有才拉——旧会话先回填
    /// vehicleId（存量 accessToken 拉车辆列表，过期先续期
    /// 再试，见 backfillVehicleMeta），再按通道拉权限表
    /// 派生能力集。失败保持 nil、60 秒节流后随下一次
    /// refresh 重试；成功写回会话（以钥匙串里的最新会话
    /// 为底合并，防把 999 续期刚换的令牌覆盖回去）并落盘
    /// （saveSession 连带把能力集同步进凭据镜像）。
    /// force=true（设置页手动「重新获取」）时绕过节流、
    /// 已有表也重拉；重拉失败保留旧表不清空
    func ensureCapabilities(force: Bool = false) async {
        guard let sess = session else { return }
        if sess.capabilities != nil, !force {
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
        var current = sess
        if current.vehicleId.isEmpty,
           let filled = await CheryAPI.backfillVehicleMeta(current) {
            // 回填期间会话可能已被换掉（退出/重登），只认同 VIN
            guard session?.vin == filled.vin else {
                capFetchState = session?.capabilities != nil ? .loaded : .idle
                return
            }
            session = filled
            current = filled
        }
        let result = current.channel == .asc
            ? await LionAPI.fetchPermissionIds(current)
            : await CheryAPI.fetchPermissionIds(current)
        guard let ids = result.ids, !ids.isEmpty else {
            recordCapSummary(result.summary)
            // 已有表时重拉失败不清空旧表，状态按旧表呈现
            capFetchState = session?.capabilities != nil ? .loaded : .failed
            return
        }
        var target = CheryAPI.loadSession() ?? current
        guard target.vin == current.vin else {
            recordCapSummary(result.summary)
            capFetchState = .failed
            return
        }
        let derived = Capabilities.derive(grantedIds: ids)
        target.capabilities = derived.sorted()
        target.permissionEntries = ids.count
        session = target
        CheryAPI.saveSession(target)
        recordCapSummary("\(result.summary)，派生能力 \(derived.count) 项")
        capFetchState = .loaded
    }

    /// 取消类错误判定：连点、切页、视图重建、PIN 流程切换等让宿主 Task 被取消时，
    /// 在途的 URLSession 调用抛 URLError.cancelled、协程检查点抛 CancellationError，
    /// 两者的 localizedDescription 都是光秃秃一句「cancelled」——不是车端失败，
    /// 绝不能进失败文案（v98 Lu 在车控界面实测弹过）。
    func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let e = error as? URLError, e.code == .cancelled { return true }
        return false
    }

    /// 命令流程统一失败收尾：取消 → 静默回 idle；真错误（网络失败、车端
    /// 失败原因字段、628 等）→ 照旧 setTerminalPhase 原样呈现，口径不变
    private func failOrSilence(_ error: Error) {
        if isCancellation(error) {
            doorPhase = .idle
        } else if let u = error as? UnauthorizedError {
            // v155：未授权不是车端失败——落未授权态由横幅呈现，不把
            // 服务端 message 塞进 doorPhase 失败反馈反复弹
            noteUnauthorized(u.message, reason: u.reason)
            doorPhase = .idle
        } else {
            setTerminalPhase(.failed((error as? APIError)?.message ?? error.localizedDescription), clearAfter: 4)
        }
    }

    // MARK: - 行程记录（按天，官方 行程接口）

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

    /// 行程取数分发（v161）：ASC 车走 lioncloud 的
    /// 行程按日接口（LionAPI 已把记录归一到 A 线同形，
    /// 主键 keyId 补齐），其余解析两线共用；A 线行为零改动
    private static func fetchTrips(sess: Session, date: String) async throws -> [[String: Any]] {
        if sess.channel == .asc {
            return try await LionAPI.getTrips(sess, date: date)
        }
        return try await CheryAPI.getTrips(sess, date: date)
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
            let raw = try await Self.fetchTrips(sess: sess, date: f.string(from: day))
            // 无行程的日子官方返回占位（轨迹点为空对象、无开始时间），过滤掉
            var built: [TripRecord] = raw.compactMap { t in
                let start = tripStr(t[K.startTime])
                guard !start.isEmpty else { return nil }
                let pts: [TripPoint] = (t[K.points] as? [[String: Any]] ?? []).compactMap { p in
                    guard let lat = Double(tripStr(p[K.lat])),
                          let lon = Double(tripStr(p[K.lon])) else { return nil }
                    return TripPoint(lat: lat, lon: lon)
                }
                // v170：单次用电量候选键排队取第一个数值合理的
                // （0 < v ≤ 150，kWh 量级）；混动行程才可能命中，
                // 燃油车记录无这些键、电量恒 0、界面不显示
                var elec = 0.0
                for k in [K.elecConsume, K.electricityConsumption, K.elecConsumption,
                          K.powerConsumption, K.electricConsume, K.electricityConsume] {
                    if let v = Double(tripStr(t[k])), v > 0, v <= 150 { elec = v; break }
                }
                return TripRecord(id: tripStr(t[K.keyId]),
                                  startTime: start,
                                  endTime: tripStr(t[K.endTime]),
                                  mileageKm: Double(tripStr(t[K.mileage])) ?? 0,
                                  fuelL: Double(tripStr(t[K.fuelConsumption])) ?? 0,
                                  elecKwh: elec,
                                  avgSpeed: tripStr(t[K.avgSpeed]),
                                  maxSpeed: tripStr(t[K.maxSpeed]),
                                  points: pts)
            }
            // v183：ASC 线用最近一趟行程详情补轨迹点（按日记录的
            // points 可能为空，详情接口有完整轨迹）。详情响应没有
            // 时间字段，同一性只能靠里程核对：仅当查看的是今天、
            // 最新一趟轨迹为空、且详情里程与该趟里程差 ≤0.15 km
            // 时才补，对不上宁可不补；详情无车速字段，速度一概
            // 不动（见 LionAPI.fetchLastTripDetail 注释）
            if sess.channel == .asc, Calendar.current.isDateInToday(day), !built.isEmpty,
               let detail = await LionAPI.fetchLastTripDetail(sess),
               let detailKm = Double(tripStr(detail[K.mileage])),
               let idx = built.indices.max(by: { built[$0].startTime < built[$1].startTime }),
               built[idx].points.isEmpty,
               abs(built[idx].mileageKm - detailKm) <= 0.15 {
                let detailPts: [TripPoint] = (detail[K.points] as? [[String: Any]] ?? []).compactMap { p in
                    guard let lat = Double(tripStr(p[K.lat])),
                          let lon = Double(tripStr(p[K.lon])) else { return nil }
                    return TripPoint(lat: lat, lon: lon)
                }
                if !detailPts.isEmpty {
                    let t = built[idx]
                    built[idx] = TripRecord(id: t.id, startTime: t.startTime, endTime: t.endTime,
                                            mileageKm: t.mileageKm, fuelL: t.fuelL, elecKwh: t.elecKwh,
                                            avgSpeed: t.avgSpeed, maxSpeed: t.maxSpeed, points: detailPts)
                }
            }
            trips = built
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
                    let raw = (try? await Self.fetchTrips(sess: sess, date: key)) ?? []
                    let has = raw.contains { !((($0[K.startTime] as? String) ?? "").isEmpty) }
                    return (key, has)
                }
            }
            var out: [(String, Bool)] = []
            for await pair in group { out.append(pair) }
            return out
        }
        for (key, has) in marks { tripDayMarks[key] = has }
    }

    // MARK: - 车控（上锁 / 解锁 / 启动 / 熄火 / 车窗 / 空调-座椅 / 天窗 / 寻车）

    /// 车窗动作：命令 车窗命令字段 值与反馈文案成对（抓包实证，见 CheryAPI.windowCommand）。
    /// 注意命令枚举与状态枚举不同（状态 2=关闭、命令关闭="0"），别混。
    enum WindowAction {
        case ventilate  // 命令 "1"，状态 1=通风
        case close      // 命令 "0"，状态 2=关闭
        case open       // 命令 "3"，状态 3=打开（全开）
        var commandValue: String {
            switch self {
            case .ventilate: return "1"
            case .close: return "0"
            case .open: return "3"
            }
        }
        var name: String {
            switch self {
            case .ventilate: return "车窗通风"
            case .close: return "车窗关闭"
            case .open: return "车窗全开"
            }
        }
    }

    /// 车窗四态（v171 跨车型统一口径，与天窗同病同治）：Lu 车实测
    /// 2=关/1=通风/3=全开/5、6=动作中；跨车型参考实现另实证关
    /// {0,8,255}、通风 {9}、全开为开度码 {10…15}。旧实现只认
    /// {1,3}：报开度码的车型窗开着也翻不了面、详情不显示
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

    /// 四窗是否有任一处于通风：车窗通风开关语义与瓷砖高亮口径
    var windowsVentilating: Bool { windowPoses.contains(.ventilating) }

    /// 四窗是否有任一全开：开车窗开关语义与瓷砖高亮口径
    var windowsFullyOpen: Bool { windowPoses.contains(.opened) }

    /// 四窗是否有任一处于已知非关闭状态（通风/全开/动作中；
    /// 无数据不算）：v149 开车窗瓷砖翻面口径（Lu 定：非全关
    /// 显示「关车窗」、点按关闭；全关或无数据显示「开车窗」、
    /// 点按全开）
    var windowsAnyNotClosed: Bool {
        windowPoses.contains { $0 == .ventilating || $0 == .opened || $0 == .moving }
    }

    /// 天窗状态（状态 天窗字段 实测枚举：2=关闭、1=翘起、7=已打开、3/5=动作中；
    /// 与命令枚举同名不同义，别混——命令 "2"=翘起、"1"=打开、"0"=关闭）
    var sunroofStatus: String { condStr(K.sunroofOperateState) }

    /// 天窗三态（v171 跨车型统一口径，全 App 唯一判定源）：operate
    /// 字段各车型固件取值不一——Lu 车实测 2=关/1=翘/7=开，跨车型
    /// 参考实现（car_plus 同平台多车型解析）另实证同字段 6=开、
    /// 3=开、8=翘；operate 缺失/不识别时回落 sunroofState 字段的
    /// 另一套枚举（0/1/255=关、12=翘、其余开度码=开）。旧实现只认
    /// {2,1,7}：有的车型打开后 operate 停在 6/3 或只报 state，
    /// 首页天窗按钮永不切换成「关天窗」（Lu 13:31 报），详情页
    /// 文案（sunroofText）却早已是宽口径——两处不一致即此症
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

    /// 空调是否开着（状态枚举 官方空调状态枚举：0=开 / 1=关，与命令枚举相反，别混）
    var airOn: Bool { condStr(K.airState) == "0" }

    /// 后备箱是否已解锁/打开（状态 后备箱状态字段 实测枚举：0=关闭、1=已解锁/打开，
    /// 2026-11-29 抓包时间线实证；SDK 旧记 1=开 / 2=关 与实测不符，以实测为准）：
    /// 车控页「开后备箱」瓷砖高亮口径
    var trunkOpen: Bool { condStr(K.trunkDoor) == "1" }

    /// 哨兵模式是否开着（v184）：车况回读键 sentinelMode == "1"
    /// （A 线 Vck 映射器与 Lion rt/data 同名同义，hajirui
    /// FULL-DIG §4.1 确证）；瓷砖翻面与高亮都以此回读为准
    var sentinelOn: Bool { condStr(K.sentinelMode) == "1" }

    /// 当前目标温度：以状态 驾驶位温度读数 为准（抓包实证开空调后 l/rAreaTemp 跟到命令温度）；
    /// 无值时兜底 20.0（抓包里 Lu 的常用温度带）
    var airTemperatureValue: Double { Double(condStr(K.lAreaTemp)) ?? 20.0 }
    private var airTemperatureText: String { String(format: "%.1f", airTemperatureValue) }

    /// 座椅状态（>0 为开；加热状态档位发 "2" 后回 3=最高档，命令只做开关两档）
    var driverSeatHeatingOn: Bool { (Int(condStr(K.dSeatHeatingState)) ?? 0) > 0 }
    var passengerSeatHeatingOn: Bool { (Int(condStr(K.pSeatHeatingState)) ?? 0) > 0 }
    var anySeatHeatingOn: Bool { driverSeatHeatingOn || passengerSeatHeatingOn }
    var driverSeatVentilatingOn: Bool { (Int(condStr(K.dSeatVentilateState)) ?? 0) > 0 }
    var passengerSeatVentilatingOn: Bool { (Int(condStr(K.pSeatVentilateState)) ?? 0) > 0 }

    /// 一单空调/座椅命令（字段与抓包一一对应；seatKey 非空时本单带一个座椅字段）
    struct AirOrder {
        var on: Bool
        var temperature: String
        var seatKey: String? = nil
        var seatValue: String? = nil
        /// v165：ASC 线 airControl 的联动字段（前除霜 / 空气净化，
        /// (字段名, 值)）；A 线执行路径不读此字段
        var ascExtra: [(String, String)] = []
    }

    /// 当前会话是否 ASC（platform=0）线（ACView 前除霜/空气净化
    /// 按钮按此决定真钮还是占位钮）
    var isASC: Bool { session?.channel == .asc }

    /// A 线座椅字段名 → NTSP seatControl 字段名（v165）
    private func ascSeatField(_ aLineKey: String) -> String {
        switch aLineKey {
        case K.dSeatHeatingState: return K.mSeatHeating
        case K.pSeatHeatingState: return K.pSeatHeating
        case K.dSeatVentilateState: return K.mSeatAiry
        case K.pSeatVentilateState: return K.pSeatAiry
        default: return aLineKey
        }
    }

    private var pinStillValid: Bool {
        if let until = jtwUntil, Date() < until, jtwToken != nil { return true }
        pinVerified = false
        return false
    }

    // MARK: - 控制确认（v118 设置开关 app.controlConfirm，默认关）

    /// 待确认的离散命令：确认前只暂存、不发任何请求；点「确认」后
    /// 把暂存动作原样执行（PIN 门等全部在确认之后，与开关关闭时一致）
    struct PendingConfirm: Identifiable {
        let id = UUID()
        let name: String            // 动作名，弹窗标题 =「确认{name}」
        let run: () -> Void         // 确认后原样执行的原流程
    }

    @Published var pendingConfirm: PendingConfirm?

    /// 统一拦截点：全部离散命令的 request* 公开入口先过此门——
    /// 开关开 → 暂存 + 弹确认；关 → 直接执行。例外：空调温度步进
    /// requestAirTemperature 不经此门（连续调节）；快捷指令 / 控制
    /// 中心 / 小组件走扩展内执行、不经 AppStore，不受此开关影响
    private func confirmGate(_ name: String, _ run: @escaping () -> Void) {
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

    /// 点上锁/解锁（控制确认开时先弹确认）：PIN 有效期内直接执行；预存了 PIN 就静默自动验证；都没有才弹 PIN 输入
    func requestDoor(lock: Bool) {
        confirmGate(lock ? "上锁" : "解锁") { [weak self] in self?.performDoor(lock: lock) }
    }

    private func performDoor(lock: Bool) {
        guard session != nil else { return }
        // v155：未授权态下控制全拦（在 PIN 门之前，横幅已呈现原因）
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        if pinStillValid {
            Task { await executeDoor(lock: lock) }
        } else if let saved = PinVault.load() {
            pendingLock = lock
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(saved)
        } else {
            pendingLock = lock
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 点启动/熄火（控制确认开时先弹确认）：与 requestDoor 完全同一套 PIN 门（有效期内直接执行；预存 PIN 静默验证；都没有才弹 PIN 输入）
    func requestEngine(start: Bool) {
        confirmGate(start ? "启动" : "熄火") { [weak self] in self?.performEngine(start: start) }
    }

    private func performEngine(start: Bool) {
        guard session != nil else { return }
        // v155：未授权态下控制全拦（在 PIN 门之前，横幅已呈现原因）
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        // v165：ASC 线已接入 NTSP 全控制（LionAPI），不再占位——
        // 分发在各 execute* 内的 channel 分支（与 executeDoor 同构）
        if pinStillValid {
            Task { await executeEngine(start: start) }
        } else if let saved = PinVault.load() {
            pendingEngine = start
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(saved)
        } else {
            pendingEngine = start
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 点车窗（通风 / 关闭 / 全开，开关语义由调用方按当前状态决定 action；控制确认开时先弹确认）：与 requestEngine 同一套 PIN 门
    func requestWindow(_ action: WindowAction) {
        let confirmName: String
        switch action {
        case .ventilate: confirmName = "车窗通风"
        case .close: confirmName = "关闭车窗"
        case .open: confirmName = "开车窗"
        }
        confirmGate(confirmName) { [weak self] in self?.performWindow(action) }
    }

    private func performWindow(_ action: WindowAction) {
        guard session != nil else { return }
        // v155：未授权态下控制全拦（在 PIN 门之前，横幅已呈现原因）
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        // v165：ASC 线已接入 NTSP 全控制（LionAPI），不再占位——
        // 分发在各 execute* 内的 channel 分支（与 executeDoor 同构）
        if pinStillValid {
            Task { await executeWindow(action) }
        } else if let saved = PinVault.load() {
            pendingWindow = action
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(saved)
        } else {
            pendingWindow = action
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 点寻车（闪灯鸣笛，控制确认开时先弹确认）：与 requestWindow 同一套 PIN 门；执行不轮询结果接口，
    /// 命令被接受即反馈成功（官方 App 即发即走，2026-11-29 09:06 抓包实证）
    func requestFindCar() {
        confirmGate("寻车") { [weak self] in self?.performFindCar() }
    }

    private func performFindCar() {
        guard session != nil else { return }
        // v155：未授权态下控制全拦（在 PIN 门之前，横幅已呈现原因）
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        // v165：ASC 线已接入 NTSP 全控制（LionAPI），不再占位——
        // 分发在各 execute* 内的 channel 分支（与 executeDoor 同构）
        if pinStillValid {
            Task { await executeFindCar() }
        } else if let saved = PinVault.load() {
            pendingFindCar = true
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(saved)
        } else {
            pendingFindCar = true
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 点后备箱（解锁，控制确认开时先弹确认）：与 requestFindCar 同一套 PIN 门；执行不轮询结果接口，
    /// 命令被接受即反馈成功（官方 App 不轮询、靠刷车况确认，2026-11-29 抓包实证）
    func requestTrunk() {
        confirmGate("开后备箱") { [weak self] in self?.performTrunk() }
    }

    private func performTrunk() {
        guard session != nil else { return }
        // v155：未授权态下控制全拦（在 PIN 门之前，横幅已呈现原因）
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        // v165：ASC 线已接入 NTSP 全控制（LionAPI），不再占位——
        // 分发在各 execute* 内的 channel 分支（与 executeDoor 同构）
        if pinStillValid {
            Task { await executeTrunk() }
        } else if let saved = PinVault.load() {
            pendingTrunk = true
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(saved)
        } else {
            pendingTrunk = true
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 点哨兵模式（控制确认开时先弹确认）：与 requestTrunk 同一套
    /// PIN 门；双线都有确证参数（A 线 sentinelSwitch / ASC
    /// sentinel/mode），分发在 executeSentinel 的 channel 分支
    func requestSentinel(on: Bool) {
        confirmGate(on ? "打开哨兵模式" : "关闭哨兵模式") { [weak self] in self?.performSentinel(on: on) }
    }

    private func performSentinel(on: Bool) {
        guard session != nil else { return }
        // v155：未授权态下控制全拦（在 PIN 门之前，横幅已呈现原因）
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        if pinStillValid {
            Task { await executeSentinel(on: on) }
        } else if let saved = PinVault.load() {
            pendingSentinel = on
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(saved)
        } else {
            pendingSentinel = on
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 点防盗提醒（控制确认开时先弹确认）：与 requestSentinel 同
    /// 一套 PIN 门。仅 A 线——ASC 侧 theftAlarm/setSwitch 参数未
    /// 确证（FULL-DIG §2.2 载荷栏为空），瓷砖在 ASC 车上不出现、
    /// 本入口不会被 ASC 会话调到（快捷指令侧同口径诚实报错）
    func requestTheftRemind(on: Bool) {
        confirmGate(on ? "打开防盗提醒" : "关闭防盗提醒") { [weak self] in self?.performTheftRemind(on: on) }
    }

    private func performTheftRemind(on: Bool) {
        guard session != nil else { return }
        // v155：未授权态下控制全拦（在 PIN 门之前，横幅已呈现原因）
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        if pinStillValid {
            Task { await executeTheftRemind(on: on) }
        } else if let saved = PinVault.load() {
            pendingTheft = on
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(saved)
        } else {
            pendingTheft = on
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 防盗提醒状态回读（v184，仅 A 线）：进控制面板时与每次
    /// 操作确认后调；GET 失败 / 读不到保持现值（未知面），不臆测
    /// 翻面。换车（vin 变）先清旧值，避免上一辆车的状态串台
    func refreshTheftRemind() async {
        guard let sess = session, sess.channel != .asc else { return }
        if theftVin != sess.vin {
            theftVin = sess.vin
            theftRemindOn = nil
        }
        guard !theftFetching else { return }
        theftFetching = true
        defer { theftFetching = false }
        if let v = try? await CheryAPI.theftRemindGet(sess) {
            theftRemindOn = v
        }
    }

    /// 点天窗（op = 命令值："1" 打开 / "2" 翘起 / "0" 关闭，name 用于反馈文案；
    /// 控制确认开时先弹确认，确认名按 op 取）：与 requestWindow 同一套 PIN 门
    func requestSunroof(op: String, name: String) {
        let confirmName = op == "1" ? "开天窗" : (op == "2" ? "天窗翘起" : "关天窗")
        confirmGate(confirmName) { [weak self] in self?.performSunroof(op: op, name: name) }
    }

    private func performSunroof(op: String, name: String) {
        guard session != nil else { return }
        // v155：未授权态下控制全拦（在 PIN 门之前，横幅已呈现原因）
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        // v165：ASC 线已接入 NTSP 全控制（LionAPI），不再占位——
        // 分发在各 execute* 内的 channel 分支（与 executeDoor 同构）
        if pinStillValid {
            Task { await executeSunroof(op: op, name: name) }
        } else if let saved = PinVault.load() {
            pendingSunroof = (op, name)
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(saved)
        } else {
            pendingSunroof = (op, name)
            pinError = nil
            pinSheetPresented = true
        }
    }

    /// 天窗翘起时点「开天窗」：照官方 App 本地拦截——不发命令、不走 PIN，直接提示先关闭
    /// （2026-11-29 抓包实证：官方 App 是本地拦截，抓包里没有对应的服务端 失败原因字段）
    func notifySunroofTiltedBlock() {
        if case .running = doorPhase { return }
        setTerminalPhase(.failed("请先关闭天窗"), clearAfter: 2.5)
    }

    /// 座椅单的基础块照当时空调语境带全（抓包实证的是空调开着时的语境）：
    /// 空调开 → 空调字段 "1" + 当前目标温度；空调关 → 空调字段 "0" + 温度 "0"（同关空调单），
    /// 避免只切座椅时顺带把空调打开
    private func seatOrder(key: String, on: Bool) -> AirOrder {
        AirOrder(on: airOn, temperature: airOn ? airTemperatureText : "0",
                 seatKey: key, seatValue: on ? "2" : "0")
    }

    /// 空调开关（AC 页按钮与车控页瓷砖共用，控制确认开时先弹确认）：开时带当前目标温度，关时温度位传 "0"
    func requestAirPower() {
        confirmGate(airOn ? "关空调" : "开空调") { [weak self] in self?.performAirPower() }
    }

    private func performAirPower() {
        if airOn {
            enqueueAir([AirOrder(on: false, temperature: "0")], label: "空调关闭")
        } else {
            enqueueAir([AirOrder(on: true, temperature: airTemperatureText)], label: "空调开启")
        }
    }

    /// 前除霜（v165：仅 ASC 线有参数——airControl 的
    /// frontDefrosting 字段；A 线仍未抓包，ACView 对 A 线保持
    /// 占位钮、不会调到这里）。除霜按官方语义联动开空调
    func requestFrontDefrost(on: Bool) {
        confirmGate(on ? "开前除霜" : "关前除霜") { [weak self] in
            guard let self else { return }
            let order = AirOrder(on: true, temperature: self.airTemperatureText,
                                 ascExtra: [(K.frontDefrosting, on ? "1" : "0")])
            self.enqueueAir([order], label: on ? "前除霜开启" : "前除霜关闭")
        }
    }

    /// 空气净化（v165：仅 ASC 线——airControl 的
    /// airPurControlType 字段）：不联动空调开关，基础块照
    /// 当前空调状态带（与 seatOrder 同思路）
    func requestAirPurify(on: Bool) {
        confirmGate(on ? "开空气净化" : "关空气净化") { [weak self] in
            guard let self else { return }
            let order = AirOrder(on: self.airOn,
                                 temperature: self.airOn ? self.airTemperatureText : "0",
                                 ascExtra: [(K.airPurControlType, on ? "1" : "0")])
            self.enqueueAir([order], label: on ? "空气净化开启" : "空气净化关闭")
        }
    }

    /// 调温（空调开着时）：发一单开命令带新目标温度（步进/范围由调用方钳制）
    func requestAirTemperature(_ value: Double) {
        let t = String(format: "%.1f", value)
        enqueueAir([AirOrder(on: true, temperature: t)], label: "温度调至 \(t)°")
    }

    /// 单个座椅开关（key = 抓包字段名，name 用于反馈文案；控制确认开时先弹确认）
    func requestSeat(key: String, on: Bool, name: String) {
        confirmGate(on ? "开\(name)" : "关\(name)") { [weak self] in
            self?.performSeat(key: key, on: on, name: name)
        }
    }

    private func performSeat(key: String, on: Bool, name: String) {
        enqueueAir([seatOrder(key: key, on: on)], label: "\(name)\(on ? "开启" : "关闭")")
    }

    /// 座椅加热（车控页瓷砖，控制确认开时先弹确认）：主+副驾一起开关，照官方顺序先主驾后副驾、两单顺序执行
    func requestSeatHeatPair(on: Bool) {
        confirmGate(on ? "开座椅加热" : "关座椅加热") { [weak self] in
            self?.performSeatHeatPair(on: on)
        }
    }

    private func performSeatHeatPair(on: Bool) {
        enqueueAir([seatOrder(key: K.dSeatHeatingState, on: on),
                    seatOrder(key: K.pSeatHeatingState, on: on)],
                   label: "座椅加热\(on ? "开启" : "关闭")")
    }

    /// 空调/座椅统一入口：与 requestWindow 同一套 PIN 门
    /// （有效期内直接执行；预存 PIN 静默验证；都没有才弹 PIN 输入）
    private func enqueueAir(_ orders: [AirOrder], label: String) {
        guard session != nil else { return }
        // v155：未授权态下控制全拦（在 PIN 门之前，横幅已呈现原因）
        guard unauthorizedMessage == nil else { return }
        if case .running = doorPhase { return }
        // v165：ASC 线已接入 NTSP 全控制（LionAPI），不再占位——
        // 分发在各 execute* 内的 channel 分支（与 executeDoor 同构）
        if pinStillValid {
            Task { await executeAir(orders, label: label) }
        } else if let saved = PinVault.load() {
            pendingAirOrders = orders
            pendingAirLabel = label
            doorPhase = .running("正在验证车控密码…")
            submitSavedPinWithGate(saved)
        } else {
            pendingAirOrders = orders
            pendingAirLabel = label
            pinError = nil
            pinSheetPresented = true
        }
    }

    func cancelPin() {
        pendingLock = nil
        pendingEngine = nil
        pendingWindow = nil
        pendingFindCar = false
        pendingTrunk = false
        pendingSunroof = nil
        pendingAirOrders = nil
        pendingSentinel = nil
        pendingTheft = nil
        pinSheetPresented = false
        pinError = nil
    }

    /// 预存 PIN 的验证入口（v171）：验证方式（设置 app.verifyMethod）
    /// 为面容且本机面容可用时，先过面容——通过才静默提交预存 PIN，
    /// 失败/取消回退弹 PIN sheet 手动输入（各 request* 入口的挂起
    /// 指令原样保留，sheet 提交后照常续跑）；控制密码方式与旧行为
    /// 一致，直接静默提交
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
            // v171：面容模式下手动输对一次即预存 PIN，之后走面容+
            // 静默验证、不必每次手输；控制密码模式不自动预存（预存
            // 仍由设置页「车控密码」主动保存，语义不变）
            if !silent,
               UserDefaults.standard.string(forKey: "app.verifyMethod") == "face" {
                PinVault.save(pin)
            }
            pinSheetPresented = false
            if let lock = pendingLock {
                pendingLock = nil
                pendingEngine = nil
                pendingWindow = nil
                pendingFindCar = false
                pendingSunroof = nil
                pendingAirOrders = nil
                pendingTrunk = false
                pendingSentinel = nil
                pendingTheft = nil
                await executeDoor(lock: lock)
            } else if let start = pendingEngine {
                pendingEngine = nil
                pendingLock = nil
                pendingWindow = nil
                pendingFindCar = false
                pendingSunroof = nil
                pendingAirOrders = nil
                pendingTrunk = false
                pendingSentinel = nil
                pendingTheft = nil
                await executeEngine(start: start)
            } else if let action = pendingWindow {
                pendingWindow = nil
                pendingLock = nil
                pendingEngine = nil
                pendingFindCar = false
                pendingSunroof = nil
                pendingAirOrders = nil
                pendingTrunk = false
                pendingSentinel = nil
                pendingTheft = nil
                await executeWindow(action)
            } else if let roof = pendingSunroof {
                pendingSunroof = nil
                pendingLock = nil
                pendingEngine = nil
                pendingWindow = nil
                pendingFindCar = false
                pendingAirOrders = nil
                pendingTrunk = false
                pendingSentinel = nil
                pendingTheft = nil
                await executeSunroof(op: roof.op, name: roof.name)
            } else if let orders = pendingAirOrders {
                let label = pendingAirLabel
                pendingAirOrders = nil
                pendingLock = nil
                pendingEngine = nil
                pendingWindow = nil
                pendingFindCar = false
                pendingSunroof = nil
                pendingTrunk = false
                pendingSentinel = nil
                pendingTheft = nil
                await executeAir(orders, label: label)
            } else if pendingFindCar {
                pendingFindCar = false
                pendingLock = nil
                pendingEngine = nil
                pendingWindow = nil
                pendingSunroof = nil
                pendingAirOrders = nil
                pendingTrunk = false
                pendingSentinel = nil
                pendingTheft = nil
                await executeFindCar()
            } else if pendingTrunk {
                pendingTrunk = false
                pendingSentinel = nil
                pendingTheft = nil
                pendingLock = nil
                pendingEngine = nil
                pendingWindow = nil
                pendingFindCar = false
                pendingSunroof = nil
                pendingAirOrders = nil
                await executeTrunk()
            } else if let on = pendingSentinel {
                pendingSentinel = nil
                pendingLock = nil
                pendingEngine = nil
                pendingWindow = nil
                pendingFindCar = false
                pendingSunroof = nil
                pendingAirOrders = nil
                pendingTrunk = false
                pendingTheft = nil
                await executeSentinel(on: on)
            } else if let on = pendingTheft {
                pendingTheft = nil
                pendingLock = nil
                pendingEngine = nil
                pendingWindow = nil
                pendingFindCar = false
                pendingSunroof = nil
                pendingAirOrders = nil
                pendingTrunk = false
                pendingSentinel = nil
                await executeTheftRemind(on: on)
            }
        } catch {
            if isCancellation(error) {
                // 取消不是密码错：不清预存 PIN、不弹 pinError，静默清挂起收尾
                cancelPin()
                doorPhase = .idle
            } else if silent {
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
        // v161：ASC 线走 lioncloud 锁车接口（受理后轮询状态
        // 比对门锁状态确认，见 LionAPI.lockAndConfirm）；jtwToken
        // 与 A 线共用同一份 PIN 流程的产物。确认成功后把轮询
        // 带回的车况直接落盘呈现，与 A 线 refresh 后同效
        if sess.channel == .asc {
            do {
                let cond = try await LionAPI.lockAndConfirm(sess, lock: lock, jtwToken: jtwToken)
                condition = cond
                setTerminalPhase(.success("\(name)成功"), clearAfter: 2.5)
            } catch {
                failOrSilence(error)
            }
            return
        }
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
            failOrSilence(error)
        }
    }

    /// 启动/熄火执行：轮询带 失败原因字段——result=1 且有 失败原因字段 是终局失败（如「车内有钥匙，无法远控」），
    /// 立即停轮询并原样展示；1008 无数据由 findResultDetail 转成未出结果，继续轮询到上限。
    private func executeEngine(start: Bool) async {
        guard let sess = session else { return }
        let name = start ? "启动" : "熄火"
        doorPhase = .running("\(name)指令已下发，等待车辆执行…")
        // v165：ASC 线走 NTSP engineControl（状态轮询确认）
        if sess.channel == .asc {
            do {
                let cond = try await LionAPI.engine(sess, start: start, jtwToken: jtwToken)
                condition = cond
                setTerminalPhase(.success("\(name)成功"), clearAfter: 2.5)
            } catch {
                failOrSilence(error)
            }
            return
        }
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
            failOrSilence(error)
        }
    }

    /// 车窗通风/关闭/全开执行：轮询与失败呈现与 executeEngine 同口径（失败原因字段 原样展示、1008 继续轮询）
    private func executeWindow(_ action: WindowAction) async {
        guard let sess = session else { return }
        let name = action.name
        doorPhase = .running("\(name)指令已下发，等待车辆执行…")
        // v165：ASC 线走 NTSP windowControl（controlType 与 A 线
        // 命令值不同系：通风 "2" / 全开 "1" / 关闭 "0"；四窗状态
        // 轮询确认，目标状态值与 A 线状态枚举同值域）
        if sess.channel == .asc {
            let ct: String, target: String
            switch action {
            case .ventilate: ct = "2"; target = "1"
            case .open: ct = "1"; target = "3"
            case .close: ct = "0"; target = "2"
            }
            do {
                let cond = try await LionAPI.window(sess, controlType: ct, statusTarget: target, jtwToken: jtwToken)
                condition = cond
                setTerminalPhase(.success("\(name)成功"), clearAfter: 2.5)
            } catch {
                failOrSilence(error)
            }
            return
        }
        do {
            let seq = try await CheryAPI.windowCommand(sess, state: action.commandValue)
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
            failOrSilence(error)
        }
    }

    /// 寻车执行：不轮询结果接口（官方 App 即发即走，抓包实证）——命令被接受
    /// （200 + 序号）即成功反馈；非 200 时 findCarCommand 已把服务端 结果消息字段
    /// 原样放进 APIError（如连发时的「远控正在执行，请稍后重试」），这里直接展示
    private func executeFindCar() async {
        guard let sess = session else { return }
        doorPhase = .running("寻车指令已下发…")
        // v165：ASC 线走 NTSP findCar（受理即成功，同 A 线口径）
        if sess.channel == .asc {
            do {
                try await LionAPI.findCar(sess, jtwToken: jtwToken)
                setTerminalPhase(.success("寻车成功"), clearAfter: 2.5)
            } catch {
                failOrSilence(error)
            }
            return
        }
        do {
            _ = try await CheryAPI.findCarCommand(sess)
            setTerminalPhase(.success("寻车成功"), clearAfter: 2.5)
        } catch {
            failOrSilence(error)
        }
    }

    /// 后备箱执行：不轮询结果接口（官方 App 不轮询、靠刷车况确认，抓包实证）——
    /// 命令被接受（200 + 序号）即成功反馈，随后刷新一次车况让瓷砖高亮跟上；
    /// 非 200 时 trunkCommand 已把服务端 结果消息字段 原样放进 APIError，直接展示
    private func executeTrunk() async {
        guard let sess = session else { return }
        doorPhase = .running("后备箱解锁指令已下发…")
        // v165：ASC 线走 NTSP tailgateControl 开尾门（受理即
        // 成功 + 刷车况，与 A 线后备箱同口径）
        if sess.channel == .asc {
            do {
                try await LionAPI.tailgate(sess, open: true, jtwToken: jtwToken)
                setTerminalPhase(.success("后备箱已解锁"), clearAfter: 2.5)
                await refresh()
            } catch {
                failOrSilence(error)
            }
            return
        }
        do {
            _ = try await CheryAPI.trunkCommand(sess)
            setTerminalPhase(.success("后备箱已解锁"), clearAfter: 2.5)
            await refresh()
        } catch {
            failOrSilence(error)
        }
    }

    /// 哨兵模式执行（v184）：A 线走 sentinelSwitch + 结果轮询
    /// （失败原因字段原样展示、1008 继续轮询，与 executeEngine
    /// 同口径），确认后 refresh 让瓷砖按车况 sentinelMode 回读
    /// 翻面；ASC 线走 LionAPI.sentinel（vc 受理 + rt/data 回读
    /// 比对确认，确认帧车况直接落盘）
    private func executeSentinel(on: Bool) async {
        guard let sess = session else { return }
        doorPhase = .running("\(on ? "打开" : "关闭")哨兵模式指令已下发，等待车辆执行…")
        if sess.channel == .asc {
            do {
                let cond = try await LionAPI.sentinel(sess, on: on, jtwToken: jtwToken)
                condition = cond
                setTerminalPhase(.success(on ? "哨兵模式已打开" : "哨兵模式已关闭"), clearAfter: 2.5)
            } catch {
                failOrSilence(error)
            }
            return
        }
        do {
            let seq = try await CheryAPI.sentinelCommand(sess, on: on)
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
                setTerminalPhase(.success(on ? "哨兵模式已打开" : "哨兵模式已关闭"), clearAfter: 2.5)
                await refresh()
            } else if let failureMsg {
                setTerminalPhase(.failed(failureMsg), clearAfter: 4)
            } else {
                setTerminalPhase(.failed("执行结果未确认"), clearAfter: 4)
            }
        } catch {
            failOrSilence(error)
        }
    }

    /// 防盗提醒执行（v184，仅 A 线）：SET 走 vehicleCommand +
    /// 结果轮询（同 executeSentinel 口径）；确认成功后立刻 GET
    /// 回读状态刷新瓷砖面（翻面以 GET 值为准，不用命令结果
    /// 臆测）
    private func executeTheftRemind(on: Bool) async {
        guard let sess = session else { return }
        doorPhase = .running("\(on ? "打开" : "关闭")防盗提醒指令已下发，等待车辆执行…")
        do {
            let seq = try await CheryAPI.theftRemindSet(sess, on: on)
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
                setTerminalPhase(.success(on ? "防盗提醒已打开" : "防盗提醒已关闭"), clearAfter: 2.5)
                await refreshTheftRemind()
            } else if let failureMsg {
                setTerminalPhase(.failed(failureMsg), clearAfter: 4)
            } else {
                setTerminalPhase(.failed("执行结果未确认"), clearAfter: 4)
            }
        } catch {
            failOrSilence(error)
        }
    }

    /// 天窗执行：轮询与失败呈现与 executeWindow 同口径（失败原因字段 原样展示、1008 继续轮询）
    private func executeSunroof(op: String, name: String) async {
        guard let sess = session else { return }
        doorPhase = .running("\(name)指令已下发，等待车辆执行…")
        // v165：ASC 线走 NTSP skylightControl（状态轮询确认）
        if sess.channel == .asc {
            do {
                let cond = try await LionAPI.sunroof(sess, op: op, jtwToken: jtwToken)
                condition = cond
                setTerminalPhase(.success("\(name)成功"), clearAfter: 2.5)
            } catch {
                failOrSilence(error)
            }
            return
        }
        do {
            let seq = try await CheryAPI.sunroofCommand(sess, op: op)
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
            failOrSilence(error)
        }
    }

    /// 空调/座椅执行：可多单顺序执行（如座椅加热主+副驾两单），每单轮询与失败呈现
    /// 与 executeWindow 同口径（失败原因字段 原样展示、1008 继续轮询、上限 10 次）；
    /// 任一单终局失败或未确认即停，不再继续后面的单
    private func executeAir(_ orders: [AirOrder], label: String) async {
        guard let sess = session else { return }
        doorPhase = .running("\(label)指令已下发，等待车辆执行…")
        // v165：ASC 线翻译成 NTSP——座椅单走 seatControl（独立
        // 接口，不带 A 线的空调语境），其余走 airControl（联动
        // 字段在 ascExtra）；受理即成功口径（NTSP 空调状态表示
        // 未实证，不做状态比对），完成后刷一次车况
        if sess.channel == .asc {
            do {
                for order in orders {
                    if let seatKey = order.seatKey {
                        try await LionAPI.seat(sess,
                                               fields: [(ascSeatField(seatKey), order.seatValue ?? "0")],
                                               jtwToken: jtwToken)
                    } else {
                        try await LionAPI.air(sess, on: order.on, temperature: order.temperature,
                                              extra: order.ascExtra.map { ($0.0, $0.1 as Any) },
                                              jtwToken: jtwToken)
                    }
                }
                setTerminalPhase(.success("\(label)成功"), clearAfter: 2.5)
                await refresh()
            } catch {
                failOrSilence(error)
            }
            return
        }
        do {
            for order in orders {
                let seq = try await CheryAPI.airCommand(
                    sess, on: order.on, temperature: order.temperature,
                    seat: order.seatKey.map { (key: $0, value: order.seatValue ?? "0") })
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
                if let failureMsg { throw APIError(message: failureMsg) }
                if !confirmed { throw APIError(message: "执行结果未确认") }
            }
            setTerminalPhase(.success("\(label)成功"), clearAfter: 2.5)
            await refresh()
        } catch {
            failOrSilence(error)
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

    // MARK: - 胎压（双键名家族容错，v174）

    /// 胎压归一到 bar：长键家族（leftFrontTyrekPa，值 kPa）与短键
    /// 家族（lFrontTyre，值 bar）随车型/通道而异——瑞虎 8 Pro 冠军版
    /// 只有短键（2026-12-01 抓包实证，只显温度不显胎压即此因）；
    /// A9L 两套都有且一致（286 kPa ↔ 2.9 bar）。按量级判单位：
    /// >20 视为 kPa、0.8–6 视为 bar，其余（0、255、65535 哨兵）无效。
    func tyreBar(kpaKey: String, barKey: String) -> Double? {
        for key in [kpaKey, barKey] {
            let raw = condStr(key)
            guard raw != "-", let v = Double(raw) else { continue }
            if v > 20 && v < 400 { return v / 100 }
            if v >= 0.8 && v <= 6 { return v }
        }
        return nil
    }

    /// 首页胎压条：bar 一位小数；无数据 "-"
    func tyreBarText(kpaKey: String, barKey: String) -> String {
        guard let b = tyreBar(kpaKey: kpaKey, barKey: barKey) else { return "-" }
        return String(format: "%.1f", b)
    }

    /// 详情页胎压格：kPa 整数（与既有展示单位一致）；无数据 "-"
    func tyreKPaText(kpaKey: String, barKey: String) -> String {
        guard let b = tyreBar(kpaKey: kpaKey, barKey: barKey) else { return "-" }
        return String(Int((b * 100).rounded()))
    }

    // MARK: - 混动 / 纯电能源（v169）

    /// 能源数据（电量 / 纯电续航 / 平均电耗 / 充电状态）：字段名随
    /// 车型与通道变化，按 chery-linker 实证的候选序容错取第一个
    /// 有效值；哨兵（如 65535）与越界值一律视为无数据。燃油车
    /// 没有这些字段 → 全 nil → 界面与从前完全一致
    struct VehicleEnergy {
        var batteryPercent: Double?
        var electricRangeKm: Int?
        var avgElectricity: Double?
        var charging: Bool?
        var gunConnected: Bool?
        /// 充电状态文案：充电中 > 已插枪 > 未插枪；判不出不显示
        var chargeText: String? {
            if charging == true { return "充电中" }
            if gunConnected == true { return "已插枪" }
            if gunConnected == false { return "未插枪" }
            return nil
        }
    }

    private func condNum(_ keys: [String]) -> Double? {
        for k in keys {
            let s = condStr(k)
            if s != "-", let v = Double(s) { return v }
        }
        return nil
    }

    private func condBool(_ keys: [String]) -> Bool? {
        for k in keys {
            switch condStr(k).lowercased() {
            case "1", "true", "yes", "on": return true
            case "0", "false", "no", "off": return false
            default: continue
            }
        }
        return nil
    }

    var energy: VehicleEnergy {
        var e = VehicleEnergy()
        if let p = condNum([K.elecSurplus, K.battPercent, K.soc]), (0...100).contains(p) {
            e.batteryPercent = p
        }
        if let r = condNum([K.elecMileageCltc, K.elecMileage, K.elecMileageWltc, K.pureElecRange]),
           r >= 0, r <= 2000 {
            e.electricRangeKm = Int(r)
        }
        if let a = condNum([K.averageElectricity]), a > 0, a < 100 {
            e.avgElectricity = a
        }
        e.gunConnected = condBool([K.chargingGun])
        if condStr(K.chargingFlag) == "1" {
            e.charging = true
        } else {
            e.charging = condBool([K.chargingKey, K.isChargingKey])
        }
        return e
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

    var isOnline: Bool { condStr(K.online) == "1" }

    var coordinate: CLLocationCoordinate2D? {
        let latS = condStr(K.lat), lonS = condStr(K.lon)
        guard let lat = Double(latS), let lon = Double(lonS),
              (-90...90).contains(lat), (-180...180).contains(lon),
              !(lat == 0 && lon == 0) else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}
