#if BLUETOOTH_KEYS_ENABLED
#if canImport(UIKit)
import Foundation
import CoreBluetooth

/// 常驻近场扫描。
///
/// 和 `BleProbe` 最大的区别：**这个不销毁**。
///
/// 之前每次判断「能不能连」都是新建一个 `CBCentralManager`、扫 3–4 秒、再丢掉。
/// 两个问题：
/// 1. 新建 central 要 0.5–2 秒才 poweredOn，等于每次都从冷启动开始；
/// 2. 更麻烦的是**后台**——App 进后台后，没有活跃的 BLE 扫描/连接就收不到
///    系统投递的蓝牙事件，我们那个 `autoLoop` 的 `Task.sleep` 会跟着被冻住。
///    揣兜里走到车边，循环根本没在跑，自然「不自动连」。
///
/// 这个对象活到 App 结束：一直 `scanForPeripherals`（允许重复包），
/// `bluetooth-central` 后台模式保证锁屏后仍能收到广播并唤醒 App。
/// 它只做两件事：
/// ① `rssi(name:)` 给自动循环当「现在能不能连」的判据，省掉一次现场扫描；
/// ② RSSI 越过阈值时回调一次 `onNearby`，把冻住的循环叫醒。
final class NearbyKeeper: NSObject, CBCentralManagerDelegate {

    static let shared = NearbyKeeper()

    /// 车端广播名前缀。只认自家的车，别的一律不看。
    /// 从下发配置读，严格模式下没有配置时为空串 —— 任何广播都不会唤醒。
    private var prefix: String { DKProfileStore.active?.blePrefix ?? (DKProfileStore.strictMode ? "" : "CHR") }
    /// 低于这个值不叫醒循环。默认 -78，大约对应贴着车 2–3 米
    /// （实测车边 -68 ~ -78，楼上是 -98 ~ -101），比原来的 -82 收紧一点，少在楼上白连。
    /// 随配置下发，远端可调。
    private var wakeThreshold: Int { IngeekVendorConstants.rssiThreshold }
    /// 两次唤醒之间至少隔这么久，避免一个广播包一次把循环刷爆。
    private let wakeCooldown: TimeInterval = 8

    private var central: CBCentralManager?
    private var started = false
    private(set) var scanning = false

    private var rssiByName: [String: Int] = [:]
    private var seenAt: [String: Date] = [:]
    private var lastWake = Date.distantPast

    /// 发现本车且信号够强时回调（主线程）。
    var onNearby: ((String, Int) -> Void)?

    func start() {
        if central == nil {
            // RestoreIdentifier 是「被系统杀掉后还能被 BLE 事件拉起来」的前提：
            // 没有它，App 一被回收就彻底静默，走到车边也不会连。
            central = CBCentralManager(
                delegate: self,
                queue: .main,
                options: [
                    CBCentralManagerOptionShowPowerAlertKey: false,
                    CBCentralManagerOptionRestoreIdentifierKey: "cn.local.CheryControl.nearby"
                ]
            )
        }
        started = true
        beginScanIfReady()
    }

    /// 握手期间让路：SDK 自己也要扫，两路同时扫会互相拖慢、拉长握手时间。
    func pause() {
        guard scanning else { return }
        central?.stopScan()
        scanning = false
    }

    /// 握手结束，恢复扫描。
    func resume() {
        started = true
        beginScanIfReady()
    }

    /// 停止并忘掉状态（用户关掉自动连接时用）。
    func stop() {
        started = false
        pause()
        rssiByName.removeAll()
        seenAt.removeAll()
    }

    /// 最近一次扫到的 RSSI。`fresh` 秒内没见过就当没扫到。
    func rssi(name: String, fresh: TimeInterval = 5) -> Int? {
        guard let at = seenAt[name], Date().timeIntervalSince(at) <= fresh else { return nil }
        return rssiByName[name]
    }

    /// 最近一次见到本车的时间，不管信号强弱。
    func lastSeen(name: String) -> Date? { seenAt[name] }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else {
            scanning = false
            return
        }
        beginScanIfReady()
    }

    /// 系统在后台把 App 拉起来时走这里。此时 central 已经存在，接着扫即可。
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        started = true
        scanning = false
        beginScanIfReady()
    }

    private func beginScanIfReady() {
        guard started, central?.state == .poweredOn, !scanning else { return }
        central?.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        scanning = true
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name
            ?? ""
        // 空 prefix 时 hasPrefix("") 恒真，会把满街设备都当成本车。
        // 严格模式没有配置就彻底不唤醒。
        guard !prefix.isEmpty, name.uppercased().hasPrefix(prefix) else { return }
        let value = RSSI.intValue
        // 127 / 0 是 CoreBluetooth 的「无效读数」，别拿去算距离。
        guard value < 0, value > -110 else { return }

        rssiByName[name] = value
        seenAt[name] = Date()

        guard value >= wakeThreshold,
              Date().timeIntervalSince(lastWake) >= wakeCooldown else { return }
        lastWake = Date()
        onNearby?(name, value)
    }
}
#endif

#endif
