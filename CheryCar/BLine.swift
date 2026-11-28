import Foundation

/// B 线（lioncloud /asc/v1/vc）控制层 —— 本版新增，不改 A 线 AppStore 的任何方法语义。
///
/// 行为约定（refs-control-spec.md §4/§5）：
/// - 下发成功码 A00079 = 已受理（不代表车辆已执行）→ 约 5 秒后回查状态
///   （A 线 refresh + rt/data）比对目标字段，确认到了才报「状态已确认」；
/// - A00082 = 已有指令正在下发 → 失败行提示稍后再试；
/// - 其余失败 → 失败行展示服务端 msg；
/// - lockControl 在 B 线任何失败时自动回退 A 线 AppStore.requestDoor
///   （doorState + PIN 流程），并在反馈行注明回退；
/// - 服务端回「车辆不存在」= 此车未在 ASC 子系统注册（Lu 的车实测，2026-11-28）：
///   置 ascUnavailable 后锁类直走 A 线、其余 B 线功能直接报「未注册」不再发请求。
/// - rt/data（/asd/v1/rt/data）只取 doorLock 等同名字段补强展示，失败静默。
@MainActor
final class BLineStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running(String)
        case success(String)
        case failed(String)
    }

    @Published var phase: Phase = .idle
    /// 最近一次 rt/data 车况（字段与 A 线 condition 同名）；拉取失败时保持旧值
    @Published var rtCondition: [String: Any]?
    /// B 线（ASC 子系统）未注册此车（服务端回「车辆不存在」）：置位后锁类直走 A 线，
    /// 其余 B 线功能直接提示未注册，不再发无用请求
    @Published var ascUnavailable = false

    private var busy = false

    // MARK: - 字段读取（rt/data 优先，缺失回退 A 线 condition）

    func str(_ key: String, fallback app: AppStore) -> String {
        if let v = rtCondition?[key] {
            if let s = v as? String, !s.isEmpty { return s }
            if let n = v as? NSNumber { return n.stringValue }
        }
        return app.condStr(key)
    }

    /// 车门锁状态文本：doorLock 0 = 已锁 / 1 = 未锁（规范 §5 解析器实测口径）
    func doorLockText(_ app: AppStore) -> String {
        switch str("doorLock", fallback: app) {
        case "0": return "已锁"
        case "1": return "未锁"
        default: return "-"
        }
    }

    func refreshRt(_ app: AppStore) async {
        guard let sess = app.session else { return }
        do {
            rtCondition = try await AscAPI.rtData(sess)
        } catch let f as AscFailure {
            // rt/data 同样回「车辆不存在」时提前置位，面板不必等用户点一次控制才置灰
            if f.message.contains("车辆不存在") { ascUnavailable = true }
        } catch {}
    }

    // MARK: - 通用下发流程

    /// confirm: 回查后判断目标状态是否达成（达成 → 「状态已确认」）
    private func perform(_ app: AppStore, name: String, feature: String,
                         fields: [(String, AscAPI.FieldValue)],
                         confirm: ((BLineStore, AppStore) -> Bool)? = nil,
                         onAuthFailure: ((AscFailure) -> Void)? = nil) {
        guard let sess = app.session, !busy else { return }
        if ascUnavailable {
            if let onAuthFailure {
                onAuthFailure(AscFailure(code: "", message: "车辆不存在", httpStatus: 0))
            } else {
                phase = .failed("此车未在 B 线注册，该功能暂不可用")
            }
            return
        }
        busy = true
        phase = .running("\(name)指令下发中 · B 线…")
        Task {
            defer { busy = false }
            do {
                let code = try await AscAPI.sendControl(sess, feature: feature, fields: fields)
                if code == "A00082" {
                    phase = .failed("已有指令正在下发，请稍后再试 · B 线")
                    return
                }
                phase = .running("\(name)已下发，等待车辆执行…")
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                await app.refresh()
                await refreshRt(app)
                if let confirm, confirm(self, app) {
                    phase = .success("\(name)成功 · B 线（状态已确认）")
                } else {
                    phase = .success("\(name)已下发 · B 线")
                }
            } catch let f as AscFailure {
                if f.message.contains("车辆不存在") { ascUnavailable = true }
                if let onAuthFailure {
                    // 锁类：B 线任何失败都回退 A 线（PIN 流程），不让用户手动重试
                    phase = .idle
                    onAuthFailure(f)
                } else if ascUnavailable {
                    phase = .failed("此车未在 B 线注册，该功能暂不可用")
                } else {
                    phase = .failed("\(f.message) · B 线")
                }
            } catch {
                if let onAuthFailure {
                    phase = .idle
                    onAuthFailure(AscFailure(code: "", message: error.localizedDescription, httpStatus: 0))
                } else {
                    phase = .failed("\(error.localizedDescription) · B 线")
                }
            }
        }
    }

    // MARK: - 六个控制

    /// 车门锁：lockType 0 = 上锁 / 1 = 解锁。鉴权类失败回退 A 线（PIN 流程）。
    func lock(_ app: AppStore, lock: Bool) {
        perform(app, name: lock ? "上锁" : "解锁", feature: "lockControl",
                fields: [("lockType", .int(lock ? 0 : 1))],
                confirm: { b, a in b.str("doorLock", fallback: a) == (lock ? "0" : "1") },
                onAuthFailure: { [weak self] f in
                    self?.phase = .failed(f.message.contains("车辆不存在")
                        ? "此车未在 B 线注册，已回退 A 线（走 PIN 流程）"
                        : "B 线失败，已回退 A 线（走 PIN 流程）")
                    app.requestDoor(lock: lock)
                })
    }

    /// 后备箱：controlType 1 = 开 / 2 = 关，按当前 trunkDoor 状态决定方向。
    func tailgate(_ app: AppStore) {
        let isOpen = str("trunkDoor", fallback: app) != "0"
            && str("trunkDoor", fallback: app) != "-"
        perform(app, name: isOpen ? "关闭后备箱" : "打开后备箱", feature: "tailgateControl",
                fields: [("controlType", .int(isOpen ? 2 : 1))],
                confirm: { b, a in
                    let now = b.str("trunkDoor", fallback: a)
                    return isOpen ? now == "0" : (now != "0" && now != "-")
                })
    }

    /// 寻车：state = 3（鸣笛寻车）。无状态回查字段，只报已下发。
    func findCar(_ app: AppStore) {
        perform(app, name: "寻车鸣笛", feature: "findCar",
                fields: [("state", .int(3))])
    }

    /// 车窗通风：controlType = 2（已知唯一动作，全开/全关参数未解出）。
    func windowVent(_ app: AppStore) {
        perform(app, name: "车窗通风", feature: "windowControl",
                fields: [("controlType", .int(2))])
    }

    /// 开启空调：{airControlType: 1, airType: 0}（已知唯一组合；关闭组合未知，不做假关）。
    func airOn(_ app: AppStore) {
        perform(app, name: "开启空调", feature: "airControl",
                fields: [("airControlType", .int(1)), ("airType", .int(0))])
    }
}
