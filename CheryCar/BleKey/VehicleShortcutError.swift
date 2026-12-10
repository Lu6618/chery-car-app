import Foundation

// 从 zhilian 的 VehicleShortcutPolicy.swift 只抽出错误类型。
// VehicleShortcutPolicy 其余部分依赖 CheryVehicleSDK 的 Vehicle/VehicleSnapshot，本仓库不移植。
public struct VehicleShortcutError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
