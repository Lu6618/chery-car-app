import Foundation
import SwiftUI

/// 走近自动连：断开就重连，指数退避，用户手动停就真的停。
///
/// 刻意不做的两件事（都要你在 App 层决定）：
/// 1. **后台常驻扫描**：iOS 不允许长时间高频扫。想走近自动解锁就配
///    `CBCentralManagerOptionRestoreIdentifierKey` + `willRestoreState`，
///    参考 Apple「Core Bluetooth Background Processing」；本类只负责"断了就重连"。
/// 2. **自动执行指令**：拿到已验证会话后要不要自动解锁，是产品决定，
///    这里只把 `session.isVerified` 暴露出去。
@MainActor
final class BleKeyAutoConnect: ObservableObject {

    @Published private(set) var attempts = 0
    @Published private(set) var lastError: String?
    @Published private(set) var isArmed = false

    private let session: BleKeySession
    private var config: BleKeyConfig?
    private var material: BleKeySession.Material?
    private var loop: Task<Void, Never>?
    private var userStopped = false

    init(session: BleKeySession) {
        self.session = session
    }

    /// 布防：从此以后只要会话掉了就按退避重连（2s → 4s → 8s → … → 上限 30s）。
    func arm(config: BleKeyConfig, material: BleKeySession.Material) {
        self.config = config
        self.material = material
        userStopped = false
        attempts = 0
        lastError = nil
        isArmed = true
        session.start(expectedName: config.fullName.uppercased(), vin: config.vin, pairCode: nil, material: material)
        startLoop()
    }

    /// 用户主动断开：不再自动重连，直到下次 arm。
    func disarm() {
        userStopped = true
        isArmed = false
        loop?.cancel()
        loop = nil
        session.stop()
    }

    private func startLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                guard self.isArmed, !self.userStopped else { return }
                guard let config = self.config, let material = self.material else { return }

                switch self.session.phase {
                case .failed:
                    self.attempts += 1
                    let backoff = min(30, 1 << min(self.attempts, 5))   // 2,4,8,16,32→30
                    self.lastError = self.session.detail
                    self.session.start(expectedName: config.fullName.uppercased(), vin: config.vin,
                                       pairCode: self.session.pairCode,
                                       material: material)
                    try? await Task.sleep(nanoseconds: UInt64(backoff) * 1_000_000_000)
                case .idle, .finished:
                    self.session.start(expectedName: config.fullName.uppercased(), vin: config.vin,
                                       pairCode: self.session.pairCode,
                                       material: material)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                default:
                    // 扫描/连接/握手中/会话中：不打扰
                    continue
                }
            }
        }
    }

    /// 场景钩子：App 回到前台时可以调一次，立刻补一轮（不必等退避）。
    func nudge() {
        guard isArmed, !userStopped, let config = config, let material = material else { return }
        if session.phase == .failed || session.phase == .idle || session.phase == .finished {
            session.start(expectedName: config.fullName.uppercased(), vin: config.vin,
                          pairCode: session.pairCode,
                          material: material)
        }
    }
}