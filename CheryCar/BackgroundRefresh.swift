import Foundation
import BackgroundTasks

/// 后台刷新（v83，Lu 要求：不开 App 也让小组件数据保持新鲜）。
///
/// 机制：BGAppRefreshTask。App 每次进后台时向系统提交下一次请求
/// （最早 45 分钟后执行）；系统在它判定的时机
/// 把 App 唤醒到后台，给约 30 秒：先排下一次（防链断），再用 Keychain
/// 里持久化的会话走前台同一条拉取链刷新车况，成功后经 WidgetBridge
/// 写小组件快照。
///
/// 会话复用路径（与前台完全一致，不新造登录逻辑）：会话整体存 Keychain
/// （CheryAPI.loadSession，account chery.session.v1），可访问级别是
/// AfterFirstUnlock，锁屏时也能读；AppStore 前台启动也是 loadSession
/// 后直接 CheryAPI.getCondition(sess) 用存量 SDK 令牌字段 拉状态——后台
/// 照抄这两步。SDK 令牌字段 失效等任何失败一律安静收尾：不弹窗、不清
/// 会话，等用户下次打开 App 时前台链路自然处理。
/// 总开关就是系统设置里的「后台 App 刷新」，App 内不另设开关。
enum BackgroundRefresh {
    static let taskID = "com.lu6618.cherycar.refresh"
    /// 两次后台刷新的最短间隔（系统只保证不早于此，实际执行更晚很常见）
    private static let interval: TimeInterval = 45 * 60

    /// 注册处理器：必须在 App 启动完成前调用（CheryCarApp.init 里调）。
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refreshTask)
        }
    }

    /// 提交下一次请求：App 进后台时、以及每次任务开始时各调一次。
    /// 已有待处理请求时重复提交会抛错，静默忽略即可（链还在）。
    /// 注：BGAppRefreshTaskRequest 只有 earliestBeginDate 可设；
    /// requiresNetworkConnectivity / requiresExternalPower 是
    /// BGProcessingTaskRequest 才有的属性，刷新任务用不上——真到
    /// 执行时没网，getCondition 失败安静收尾、链已先行排好下一次。
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        // 先排下一次：哪怕这次失败或被系统提前终止，链条也不断
        schedule()

        let work = Task { @MainActor in
            let ok = await perform()
            task.setTaskCompleted(success: ok)
        }
        task.expirationHandler = {
            // 系统给的时间到：取消在途请求，perform 会走失败分支
            // 并由 work 统一上报 setTaskCompleted(success: false)
            work.cancel()
        }
    }

    /// 实际刷新：读持久化会话 → 通道客户端拉车况 → 写小组件快照。
    /// 全程无 UI、无弹窗；任何失败（含任务被取消）返回 false 安静结束。
    /// v189：会话与拉取链换 ProtocolCore（PCSessionStore +
    /// 通道 Client + Mapper），与前台 refresh 同口径；会话过期
    /// 先走主动续期，续好的凭据落盘 + 同步镜像，前台下次打开
    /// 直接用新令牌
    @MainActor
    private static func perform() async -> Bool {
        guard var creds = PCSessionStore.load() else { return false }
        do {
            if creds.needsRenewal {
                creds = try await PCAuth.ensureFresh(creds)
                PCSessionStore.save(creds)
                SharedCreds.syncSession(creds)
            }
            let snap: PCSnapshot
            switch creds.channel {
            case .lion:
                let body = try await PCLionClient(session: PCLionSession(creds: creds))
                    .realtimeData()
                snap = PCMapper.snapshot(from: body, channel: .lion,
                                         vehicleId: creds.vehicleId)
            case .vck:
                let body = try await PCVckClient(creds: creds).getCondition()
                snap = PCMapper.snapshot(from: body, channel: .vck,
                                         vehicleId: creds.vehicleId)
            default:
                return false
            }
            if Task.isCancelled { return false }
            PCConditionCache.shared.store(snap, vin: creds.vin)
            WidgetBridge.write(snapshot: snap, creds: creds)
            return true
        } catch {
            return false
        }
    }
}
