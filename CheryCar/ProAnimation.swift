import Foundation
import SceneKit

/// 官方动画参数表（v199 艾瑞泽8 PRO / v220 瑞虎8 PRO）：官方
/// GLB 自带动画的全量关键帧（离线从 GLB samplers 逐帧实测提
/// 取）。App 不播 USD 时间采样动画——clip 本质是「目标节点
/// local TRS 随轨道时间的绝对值表」，本表解码后由
/// Coordinator 的官方管线分支按车辆状态的 progress 采样驱
/// 动：平移 lerp、旋转 slerp、缩放永不驱动（保留节点导入时
/// 的 rest scale，尤其右门组的镜像 scale 绝不能被动画值
/// 覆盖）。
/// 轨道时间为秒（归一化自首采样点），progress 口径：门 /
/// 后视镜 / 后备箱 0…1、车窗 = 状态比例（0 / 0.26 / 0.78）、
/// 天窗三态映射到轨道时间再除以时长（映射点按车型不同：
/// PRO 0 / 0.3333 / 1.5 秒；瑞虎8 PRO 的官方轨道是滑移 + 同
/// 步微翘的单一耦合运动、无独立翘起停点，取 0 / 0.5 / 1.5）。
/// v220 泛化：参数表按车型各一份（arrizo8pro / tiggo8pro
/// 两个 JSON，clip 名在两表间重叠，必须按当前车型取表）；
/// 一条 clip 可同时驱动多个节点（瑞虎8 PRO 后备箱 = 盖体 +
/// 四段撑杆，各节点独立通道），故 Clip = 时长 + 若干
/// (节点名, 轨道) 绑定；PRO 的 JSON 是单目标形状（clip 级
/// target + channels），解码时统一折成单绑定 Clip。
enum ProAnimationTable {

    /// 一条 clip 里单个目标节点的可驱动轨道（只装 drive=true
    /// 的平移 / 旋转通道；两通道键时各自独立，采样时用同一
    /// 轨道时间）
    struct Track {
        /// clip 时长（秒）：门 / 把手 / 油箱盖 1.0，窗 / 镜 /
        /// 天窗 / 后备箱 1.5
        var duration: Float
        var translationTimes: [Float]
        var translations: [SCNVector3]
        var translationStep: Bool
        var rotationTimes: [Float]
        var rotations: [SCNQuaternion]
        var rotationStep: Bool
    }

    /// 一条 clip：时长 + 目标节点绑定组（PRO 恒单绑定；瑞虎
    /// 8 PRO 后备箱 5 绑定，其余单绑定）
    struct Clip {
        var duration: Float
        var bindings: [(name: String, track: Track)]
    }

    // MARK: JSON 形状（与 *-animation-parameters.json 对齐）

    private struct FileShape: Decodable {
        struct Channel: Decodable {
            let path: String
            let interpolation: String
            let drive: Bool
            let times: [Double]
            let values: [[Double]]
        }
        struct NodeEntry: Decodable {
            struct Target: Decodable { let name: String }
            let target: Target
            let channels: [Channel]
        }
        struct ClipShape: Decodable {
            let name: String
            let durationSeconds: Double
            let channels: [Channel]?     // PRO 形状：单目标
            let nodes: [NodeEntry]?      // v220 形状：多目标
        }
        let clips: [ClipShape]
    }

    /// 按车型缓存的表（按 clip 名索引）：包内 JSON 缺失 / 解
    /// 码失败时为空表——官方管线分支据此整体 no-op（模型静
    /// 态展示，不崩）。非官方车型恒空表
    private static var cache: [CarModelKind: [String: Clip]] = [:]
    private static let cacheLock = NSLock()

    static func clips(for kind: CarModelKind) -> [String: Clip] {
        cacheLock.lock()
        let hit = cache[kind]
        cacheLock.unlock()
        if let hit { return hit }
        let loaded = load(kind)
        cacheLock.lock()
        cache[kind] = loaded
        cacheLock.unlock()
        return loaded
    }

    static func clip(_ name: String, for kind: CarModelKind) -> Clip? {
        clips(for: kind)[name]
    }

    private static func load(_ kind: CarModelKind) -> [String: Clip] {
        let resource: String
        switch kind {
        case .arrizo8pro: resource = "arrizo8pro-animation-parameters"
        case .tiggo8pro: resource = "tiggo8pro-animation-parameters"
        case .tiggo8: resource = "tiggo8-animation-parameters"
        default: return [:]
        }
        guard let url = Bundle.main.url(forResource: resource,
                                        withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(FileShape.self, from: data)
        else { return [:] }
        var out: [String: Clip] = [:]
        for clip in file.clips {
            var bindings: [(name: String, track: Track)] = []
            if let nodes = clip.nodes {
                for entry in nodes {
                    bindings.append((entry.target.name,
                                     makeTrack(clip, entry.channels)))
                }
            } else if let channels = clip.channels {
                // PRO 形状：clip 名即目标节点名
                bindings.append((clip.name, makeTrack(clip, channels)))
            }
            out[clip.name] = Clip(duration: Float(clip.durationSeconds),
                                  bindings: bindings)
        }
        return out
    }

    private static func makeTrack(_ clip: FileShape.ClipShape,
                                  _ channels: [FileShape.Channel]) -> Track {
        var track = Track(duration: Float(clip.durationSeconds),
                          translationTimes: [], translations: [],
                          translationStep: false,
                          rotationTimes: [], rotations: [],
                          rotationStep: false)
        for ch in channels where ch.drive {
            let times = ch.times.map { Float($0) }
            switch ch.path {
            case "translation":
                track.translationTimes = times
                track.translations = ch.values.map {
                    SCNVector3(Float($0[0]), Float($0[1]), Float($0[2]))
                }
                track.translationStep = ch.interpolation == "STEP"
            case "rotation":
                track.rotationTimes = times
                track.rotations = ch.values.map {
                    SCNQuaternion(Float($0[0]), Float($0[1]),
                                  Float($0[2]), Float($0[3]))
                }
                track.rotationStep = ch.interpolation == "STEP"
            default:
                continue  // scale 通道永不驱动（见头注）
            }
        }
        return track
    }

    // MARK: 采样（轨道时间 = progress × duration，秒）

    /// 按 progress（0…1）采样并整套写入节点 local TRS：
    /// position 与 orientation 一起写（天窗 / 后备箱 / 车窗都是
    /// 耦合轨道，只写一项会偏轨）；scale 不碰
    static func apply(_ track: Track, progress: Float, to node: SCNNode) {
        let t = min(max(progress, 0), 1) * track.duration
        if !track.translations.isEmpty {
            node.position = sampleVec(track.translationTimes,
                                      track.translations, at: t,
                                      step: track.translationStep)
        }
        if !track.rotations.isEmpty {
            node.orientation = sampleQuat(track.rotationTimes,
                                          track.rotations, at: t,
                                          step: track.rotationStep)
        }
    }

    /// 键段定位：返回 (下键序号, 段内比例)；STEP 通道比例恒 0
    private static func segment(_ times: [Float], at t: Float, step: Bool)
        -> (Int, Float) {
        guard times.count > 1 else { return (0, 0) }
        if t <= times[0] { return (0, 0) }
        if t >= times[times.count - 1] { return (times.count - 2, step ? 0 : 1) }
        var i = 0
        while i < times.count - 2, times[i + 1] <= t { i += 1 }
        if step { return (i, 0) }
        let span = times[i + 1] - times[i]
        return (i, span > 0 ? (t - times[i]) / span : 0)
    }

    private static func sampleVec(_ times: [Float], _ values: [SCNVector3],
                                  at t: Float, step: Bool) -> SCNVector3 {
        guard !values.isEmpty else { return SCNVector3(0, 0, 0) }
        guard values.count > 1 else { return values[0] }
        let (i, f) = segment(times, at: t, step: step)
        if f <= 0 { return values[i] }
        if f >= 1 { return values[i + 1] }
        let a = values[i], b = values[i + 1]
        return SCNVector3(a.x + (b.x - a.x) * f,
                          a.y + (b.y - a.y) * f,
                          a.z + (b.z - a.z) * f)
    }

    private static func sampleQuat(_ times: [Float], _ values: [SCNQuaternion],
                                   at t: Float, step: Bool) -> SCNQuaternion {
        guard !values.isEmpty else { return SCNQuaternion(0, 0, 0, 1) }
        guard values.count > 1 else { return values[0] }
        let (i, f) = segment(times, at: t, step: step)
        if f <= 0 { return values[i] }
        if f >= 1 { return values[i + 1] }
        return slerp(values[i], values[i + 1], f)
    }

    /// 四元数 slerp（最短弧；近乎平行时退化为归一化 lerp）
    private static func slerp(_ a: SCNQuaternion, _ b: SCNQuaternion,
                              _ f: Float) -> SCNQuaternion {
        var bx = b.x, by = b.y, bz = b.z, bw = b.w
        var dot = a.x * bx + a.y * by + a.z * bz + a.w * bw
        if dot < 0 {  // 取最短弧：翻转一端
            bx = -bx; by = -by; bz = -bz; bw = -bw
            dot = -dot
        }
        if dot > 0.9995 {
            let x = a.x + (bx - a.x) * f, y = a.y + (by - a.y) * f
            let z = a.z + (bz - a.z) * f, w = a.w + (bw - a.w) * f
            let len = sqrt(x * x + y * y + z * z + w * w)
            guard len > 0 else { return a }
            return SCNQuaternion(x / len, y / len, z / len, w / len)
        }
        let theta = acos(min(max(dot, -1), 1))
        let sinTheta = sin(theta)
        let wa = sin((1 - f) * theta) / sinTheta
        let wb = sin(f * theta) / sinTheta
        return SCNQuaternion(a.x * wa + bx * wb, a.y * wa + by * wb,
                             a.z * wa + bz * wb, a.w * wa + bw * wb)
    }
}
