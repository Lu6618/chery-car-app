import Foundation

/// 凭据镜像的主 App 侧入口（v189）：实现已随协议全换进
/// ProtocolCore 的 PCMirrorStore（主 App 与扩展共用同一份
/// 源码，蓝图的结构决定）；本文件只保留 v188 以来的调用名，
/// 让 PinVault / AppStore 的同步点不用改口径。
/// 镜像形态见 PCMirror.swift（shared.creds.v2）。
enum SharedCreds {
    static let groupID = PCMirrorStore.groupID
    static let key = PCMirrorStore.defaultsKey

    /// 同步会话字段（保留已镜像的 PIN）
    static func syncSession(_ creds: StoredCredentials) {
        PCMirrorStore.sync(creds: creds)
    }

    /// 同步预存 PIN（nil / 空 = 清除 PIN 字段，保留会话字段）
    static func syncPin(_ pin: String?) {
        PCMirrorStore.syncPin(pin)
    }

    /// 清空整个镜像（退出登录时调用，绝不留残凭据给扩展）
    static func clearAll() {
        PCMirrorStore.clear()
    }
}
