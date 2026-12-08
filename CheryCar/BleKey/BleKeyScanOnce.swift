import Foundation
import CoreBluetooth

/// 一次性广播采样：扫 `seconds` 秒，把「名字 + 厂商数据 + RSSI」收回来。
///
/// 用途只有一个：在保存配置前，用**实车广播**核对派生出来的后缀，
/// 顺便把配对码先算一遍（连接后车端就停广播，届时算不了）。
///
/// 不做的事：不连接、不订阅、不写任何东西；扫完立刻关掉扫描。
@MainActor
final class BleKeyScanOnce: NSObject {

    struct Sample {
        let name: String          // 广播名，如 CHR48F4634D1002
        let suffix: String        // 去掉前缀后的 12 位 hex
        let rssi: Int
        let manufacturer: Data?   // 厂商数据（前 4 字节是这一轮的新鲜数）
    }

    private var central: CBCentralManager?
    private var continuation: CheckedContinuation<[Sample], Never>?
    private var samples: [String: Sample] = [:]
    private var prefix = "CHR"
    private var rssiFloor = -95
    private var finishTask: Task<Void, Never>?

    /// 扫一轮。没权限 / 蓝牙没开 / 车不在附近 → 返回空数组，调用方自己写文案。
    func run(prefix: String = "CHR", seconds: Double = 5, rssiFloor: Int = -95) async -> [Sample] {
        self.prefix = prefix.uppercased()
        self.rssiFloor = rssiFloor
        samples.removeAll()

        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        }

        return await withCheckedContinuation { cont in
            continuation = cont
            // 等 manager 起来；已经 poweredOn 的直接开扫
            if central?.state == .poweredOn { startScan() }
            finishTask?.cancel()
            finishTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.finish()
            }
        }
    }

    private func startScan() {
        guard let central, central.state == .poweredOn else { return }
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    private func finish() {
        central?.stopScan()
        finishTask?.cancel()
        finishTask = nil
        let list = Array(samples.values).sorted { $0.rssi > $1.rssi }
        let cont = continuation
        continuation = nil
        cont?.resume(returning: list)
    }

    private func absorb(name: String, rssi: Int, manufacturer: Data?) {
        // 127 是 CoreBluetooth 表示"RSSI 不可用"的哨兵值，不是真的强信号
        guard !name.isEmpty, rssi != 127, rssi >= rssiFloor else { return }
        let upper = name.uppercased()
        guard upper.hasPrefix(prefix) else { return }
        let suffix = String(upper.dropFirst(prefix.count))
        guard suffix.count == 12, suffix.allSatisfy(\.isHexDigit) else { return }

        // 同一台车会反复上报精简包/完整包：优先保留带厂商数据、RSSI 更好的那条
        if let old = samples[suffix] {
            let oldHasData = (old.manufacturer?.count ?? 0) > 0
            let newHasData = (manufacturer?.count ?? 0) > 0
            if oldHasData && !newHasData { return }
            if oldHasData == newHasData && old.rssi >= rssi { return }
        }
        samples[suffix] = Sample(name: upper, suffix: suffix, rssi: rssi, manufacturer: manufacturer)
    }
}

extension BleKeyScanOnce: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor [weak self] in
            guard let self else { return }
            if state == .poweredOn {
                self.startScan()
            } else if state == .unauthorized || state == .poweredOff || state == .unsupported {
                self.finish()   // 交给调用方按"没扫到"处理
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let mf = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let rssi = RSSI.intValue
        Task { @MainActor [weak self] in
            self?.absorb(name: name, rssi: rssi, manufacturer: mf)
        }
    }
}