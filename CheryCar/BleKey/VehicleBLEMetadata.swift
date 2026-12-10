#if BLUETOOTH_KEYS_ENABLED
import CoreFoundation
import Foundation

/// 云端车辆资料里的蓝牙字段（只读）。不依赖 CheryVehicleSDK：输入是
/// App 现有车辆列表接口返回的原始字典（`CheryAPI.vehicleListRaw`）。
///
/// 语义与 zhilian 的同名类型一致：只接受当前选中车辆（VIN 必须一致）的
/// 记录及其 customerData；两个来源冲突时整条记录作废；至少要有一个
/// 蓝牙字段，否则返回 nil。这只是资料，不是授权证明、不是已激活的钥匙。
/// 车辆列表里没有的字段（服务地址、AppId、应用指纹、请求密钥）这里
/// 永远填不出来，仍需用户从自己的互操作配置里提供。
struct VehicleBLEMetadata: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let vin: String
    let rawIdentifier: String?
    let pairCodeType: Int?
    let bleNameType: Int?
    let modelCode: String?

    /// 在车辆列表里找当前 VIN 的那一行并解析。找不到该车、或该行没有
    /// 任何蓝牙字段时返回 nil；绝不替用户挑另一辆车。
    init?(rows: [[String: Any]], expectedVIN: String) {
        guard let vin = Self.canonicalVIN(expectedVIN) else { return nil }
        guard let row = rows.first(where: { Self.vin(in: $0) == vin }) else { return nil }
        self.init(row, expectedVIN: vin)
    }

    init?(_ row: [String: Any], expectedVIN: String) {
        guard let vin = Self.canonicalVIN(expectedVIN),
              let rowVIN = Self.vin(in: row), rowVIN == vin else { return nil }
        var sources = [row]
        switch row["customerData"] {
        case let customer as [String: Any]:
            sources.append(customer)
        case let text as String:
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let data = text.data(using: .utf8),
                      let customer = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
                sources.append(customer)
            }
        case nil:
            break
        default:
            return nil
        }
        for source in sources.dropFirst() {
            if let declared = source["vin"], !(declared is NSNull) {
                guard let nestedVIN = Self.vin(in: source), nestedVIN == vin else { return nil }
            }
        }
        do {
            let raw = try Self.uniqueStrings(sources, keys: ["bleMac", "rawBLEIdentifier"], normalize: Self.identifier)
            let pairType = try Self.uniqueIntegers(sources, key: "pairCodeType")
            let nameType = try Self.uniqueIntegers(sources, key: "bleNameType")
            let model = try Self.uniqueStrings(sources, keys: ["modelCode", "vehicleModel"], normalize: Self.model)
            guard raw != nil || pairType != nil || nameType != nil || model != nil else { return nil }
            self.vin = vin
            rawIdentifier = raw
            pairCodeType = pairType
            bleNameType = nameType
            modelCode = model
        } catch {
            return nil
        }
    }

    var description: String { "VehicleBLEMetadata([redacted])" }
    var debugDescription: String { description }

    private enum Invalid: Error { case field, conflict }

    private static func uniqueStrings(_ sources: [[String: Any]], keys: [String],
                                      normalize: (String) -> String?) throws -> String? {
        var result: String?
        for source in sources {
            for key in keys {
                guard let value = source[key], !(value is NSNull) else { continue }
                guard let text = value as? String else { throw Invalid.field }
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                guard let normalized = normalize(text) else { throw Invalid.field }
                if let result, result != normalized { throw Invalid.conflict }
                result = normalized
            }
        }
        return result
    }

    private static func uniqueIntegers(_ sources: [[String: Any]], key: String) throws -> Int? {
        var result: Int?
        for source in sources {
            guard let value = source[key], !(value is NSNull) else { continue }
            let integer: Int
            if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
               number.doubleValue.isFinite, number.doubleValue == Double(number.intValue) {
                integer = number.intValue
            } else if let text = value as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty { continue }
                guard trimmed.utf8.allSatisfy({ (48...57).contains($0) }), let exact = Int(trimmed) else { throw Invalid.field }
                integer = exact
            } else {
                throw Invalid.field
            }
            if let result, result != integer { throw Invalid.conflict }
            result = integer
        }
        return result
    }

    private static func vin(in source: [String: Any]) -> String? {
        guard let value = source["vin"] as? String else { return nil }
        return canonicalVIN(value)
    }

    private static func canonicalVIN(_ text: String) -> String? {
        guard text.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard value.range(of: "^[A-HJ-NPR-Z0-9]{17}$", options: .regularExpression) != nil else { return nil }
        return value
    }

    private static func identifier(_ text: String) -> String? {
        guard text.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if value.hasPrefix("0X") { value.removeFirst(2) }
        if value.contains(":") || value.contains("-") {
            let separator: Character = value.contains(":") ? ":" : "-"
            let octets = value.split(separator: separator, omittingEmptySubsequences: false)
            guard octets.count == 6, octets.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
            value = octets.joined()
        }
        guard value.count == 12, value.allSatisfy(\.isHexDigit) else { return nil }
        return value
    }

    private static func model(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 256,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return value
    }
}
#endif
