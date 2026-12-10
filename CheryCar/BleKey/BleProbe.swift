#if BLUETOOTH_KEYS_ENABLED
#if canImport(UIKit)
import Foundation
import CoreBluetooth

/// 只读的信号探测。
///
/// 目的很单纯：SDK 报「未搜索到车辆 / Scanning timeout」时，无法区分是
/// 「名字没匹配上」还是「离车太远被信号过滤」。这个探测在连接前先扫几秒，
/// 把附近 CHR 设备的 RSSI 写进日志，用来客观判断手机离车多远。
///
/// 只扫描、不连接、不读写任何特征值。
final class BleProbe: NSObject, CBCentralManagerDelegate {

    private var central: CBCentralManager?
    private var found: [String: (name: String, rssi: Int)] = [:]
    private var completion: (([(String, Int)]) -> Void)?
    private var finished = false

    func scan(seconds: Double, completion: @escaping ([(String, Int)]) -> Void) {
        self.completion = completion
        found = [:]
        finished = false
        central = CBCentralManager(delegate: self, queue: .main)

        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.stop()
        }
    }

    private func stop() {
        guard !finished else { return }
        finished = true
        central?.stopScan()
        let list = found.values.sorted { $0.rssi > $1.rssi }.map { ($0.name, $0.rssi) }
        central = nil
        completion?(list)
        completion = nil
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { return }
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name
            ?? ""
        guard name.uppercased().hasPrefix("CHR") else { return }
        let value = RSSI.intValue
        // 保留每台设备见过的最强信号
        if let old = found[peripheral.identifier.uuidString], old.rssi >= value { return }
        found[peripheral.identifier.uuidString] = (name, value)
    }
}
#endif

#endif
