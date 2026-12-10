#if BLUETOOTH_KEYS_ENABLED
import Foundation
import CoreBluetooth
import ObjectiveC

/// 抓取官方 SDK 与车端之间的 GATT 收发原文。
///
/// 目的只有一个：把「握手请求的 body」这件事从猜变成事实。
/// `IngeekClassicHandshake` 要求调用方给一个 `authenticationPayload`，
/// 而它到底是 `ta_info`、`ta_edf` 还是两者拼接，文档里没有、二进制里也看不到——
/// 只有在真实连接时抓一次写入，才算确定。
///
/// 做法是两处运行时分发替换，全部只读旁路：
/// 1. `-[CBPeripheral writeValue:forCharacteristic:type:]` —— 记录发往车端的帧；
/// 2. `-[CBPeripheral setDelegate:]` —— 拿到 SDK 的委托对象后，给它所在的类
///    注入一个 `peripheral:didUpdateValueForCharacteristic:error:` 包装，
///    记录车端回来的帧，再原样转交给 SDK。
///
/// 不改变任何数据、不拦截、不改写，SDK 的行为与未挂钩时完全一致。
enum BLETrafficTap {

    private static var installed = false
    private static var tappedClasses = Set<ObjectIdentifier>()
    /// 每帧最多记这么多字节。
    ///
    /// 原来是 120，结果 144 字节的状态帧每次都被砍掉尾巴 24 字节 ——
    /// 而离线解密要的正是完整密文（128 密文 + 16 标签），截断等于没抓。
    /// 车端单帧上限 256 左右，这里放到 384，保证不截。
    private static let maxBytes = 384

    static func install() {
        #if DIST_BUILD
        // 发行版不带抓包钩子：它只为逆向/排障存在。
        return
        #else
        guard !installed else { return }
        installed = true

        // ① 发送方向
        let writeSel = #selector(CBPeripheral.writeValue(_:for:type:))
        if let method = class_getInstanceMethod(CBPeripheral.self, writeSel) {
            let original = method_getImplementation(method)
            typealias WriteFn = @convention(c) (CBPeripheral, Selector, Data, CBCharacteristic, CBCharacteristicWriteType) -> Void
            let block: @convention(block) (CBPeripheral, Data, CBCharacteristic, CBCharacteristicWriteType) -> Void = { peripheral, data, characteristic, type in
                log("TX→", characteristic.uuid.uuidString, data, type == .withResponse ? "withResp" : "noResp")
                unsafeBitCast(original, to: WriteFn.self)(peripheral, writeSel, data, characteristic, type)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        // ② 接收方向：先盯住 setDelegate:，拿到委托对象的类再注入
        let delegateSel = NSSelectorFromString("setDelegate:")
        if let method = class_getInstanceMethod(CBPeripheral.self, delegateSel) {
            let original = method_getImplementation(method)
            typealias SetDelegateFn = @convention(c) (CBPeripheral, Selector, CBPeripheralDelegate?) -> Void
            let block: @convention(block) (CBPeripheral, CBPeripheralDelegate?) -> Void = { peripheral, delegate in
                if let delegate { tapDelegateClass(of: delegate) }
                unsafeBitCast(original, to: SetDelegateFn.self)(peripheral, delegateSel, delegate)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
        }

        IngeekVendorBridge.appendTrace("· 已挂钩 GATT 收发抓包")
        #endif
    }

    private static func tapDelegateClass(of delegate: CBPeripheralDelegate) {
        let cls: AnyClass = object_getClass(delegate) ?? type(of: delegate)
        let id = ObjectIdentifier(cls)
        guard !tappedClasses.contains(id) else { return }
        tappedClasses.insert(id)

        let sel = NSSelectorFromString("peripheral:didUpdateValueForCharacteristic:error:")
        guard let method = class_getInstanceMethod(cls, sel) else {
            IngeekVendorBridge.appendTrace("· 委托 \(NSStringFromClass(cls)) 没有 didUpdateValue 实现，跳过")
            return
        }
        let original = method_getImplementation(method)
        typealias RxFn = @convention(c) (AnyObject, Selector, CBPeripheral, CBCharacteristic, Error?) -> Void
        let block: @convention(block) (AnyObject, CBPeripheral, CBCharacteristic, Error?) -> Void = { obj, peripheral, characteristic, error in
            if let data = characteristic.value {
                log("RX←", characteristic.uuid.uuidString, data, error == nil ? "" : "err")
            }
            unsafeBitCast(original, to: RxFn.self)(obj, sel, peripheral, characteristic, error)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
        IngeekVendorBridge.appendTrace("· 已挂钩 \(NSStringFromClass(cls)) 的接收回调")
    }

    private static func log(_ tag: String, _ uuid: String, _ data: Data, _ note: String) {
        let shown = data.count > maxBytes ? data.prefix(maxBytes) : data[...]
        let hex = shown.map { String(format: "%02x", $0) }.joined(separator: " ")
        let tail = data.count > maxBytes ? " …(共 \(data.count)B)" : " (\(data.count)B)"
        let suffix = note.isEmpty ? "" : " [\(note)]"
        IngeekVendorBridge.appendTrace("\(tag) \(uuid.prefix(8)) \(hex)\(tail)\(suffix)")
    }
}

#endif
