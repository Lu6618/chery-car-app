import SwiftUI
import UIKit

/// 车模诊断导出（v181 建，v182 加渲染矩阵，v188 矩阵升 v3）：
/// 设置页「模型缓存」里的「导出车模诊断」入口驱动。把本机已
/// 下载的每个车模在后台队列逐个离屏加载、按首页同管线重建
/// 外观（实现在 CarShowcase.diagnosticReport），把每个 geometry
/// 节点的「导入后节点名 / 分类键 / 原始材质名 / 命中分支 /
/// 重建后材质参数」汇总成一份 txt；再用同一份建场代码离屏
/// 渲染一组对照图（CarShowcase.diagnosticRenderMatrix，v3 起
/// 变异对象按分支记录收集、集合清单并入 txt），txt 与 PNG
/// 落临时目录后一起交系统分享面板发回。
///
/// 为什么要这份东西：PRO 的玻璃与内饰镀铬、虎八后玻璃在
/// 178–180 三轮都是「离线镜像验过、真机落空」——离线只能看到
/// USD 原名，SceneKit 导入后的真实节点名 / 材质名与最终参数
/// 只有真机自己知道。本导出让 App 把真机现场原样交出来，后续
/// 修复照着真数据定点打，不再盲改。
enum ModelDiagnostics {
    struct ExportError: Error {
        let message: String
    }

    /// 分享面板的 Identifiable 载荷（.sheet(item:) 用）：
    /// v182 起 = 诊断 txt + 渲染矩阵 PNG 一组文件
    struct ShareItem: Identifiable {
        let id = UUID()
        let urls: [URL]
    }

    /// 后台生成诊断 txt 与渲染矩阵图；completion 恒在主队列回调。
    /// 没有任何已下载车模 / 全部加载失败 / 写盘失败 → failure
    /// 带中文原因，设置页直接弹给用户
    static func export(paint: UIColor, appearance: ModelAppearance,
                       completion: @escaping (Result<[URL], ExportError>) -> Void) {
        let kinds = CarModelKind.allCases.filter {
            ModelStore.cachedFileURL(for: $0) != nil
        }
        guard !kinds.isEmpty else {
            completion(.failure(ExportError(
                message: "本机还没有已下载的车模，请先在本页上方下载至少一个车模，再导出诊断。")))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var text = header(paint: paint, appearance: appearance)
            var okCount = 0
            var imageURLs: [URL] = []
            let stamp: String = {
                let df = DateFormatter()
                df.dateFormat = "yyyyMMdd-HHmmss"
                return df.string(from: Date())
            }()
            for kind in kinds {
                guard let url = ModelStore.cachedFileURL(for: kind) else { continue }
                do {
                    text += try CarShowcase.diagnosticReport(
                        kind: kind, fileURL: url, paint: paint,
                        appearance: appearance)
                    text += "\n"
                    okCount += 1
                } catch {
                    text += "\n============================================================\n"
                    text += "模型：\(kind.displayName)（kind=\(kind.rawValue)）——加载失败：\(error.localizedDescription)\n"
                    continue
                }
                // 渲染矩阵 v3（v188）：与 txt 同批产出、一起
                // 分享；note（含玻璃收集集合清单）并入 txt 自证
                let matrix = CarShowcase.diagnosticRenderMatrix(
                    kind: kind, fileURL: url, paint: paint,
                    appearance: appearance)
                let shots = matrix.shots
                text += matrix.note + "\n"
                if !shots.isEmpty {
                    text += "渲染矩阵（\(kind.displayName)）："
                        + shots.map { "\($0.name).png" }.joined(separator: "、")
                        + "\n"
                    for shot in shots {
                        guard let data = shot.image.pngData() else { continue }
                        let u = FileManager.default.temporaryDirectory
                            .appendingPathComponent("\(shot.name)-\(stamp).png")
                        if (try? data.write(to: u)) != nil {
                            imageURLs.append(u)
                        }
                    }
                }
            }
            guard okCount > 0 else {
                DispatchQueue.main.async {
                    completion(.failure(ExportError(
                        message: "已下载的车模全部加载失败，无法生成诊断。请删除车模缓存后重新下载再试。")))
                }
                return
            }
            let fileURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("车模诊断-\(stamp).txt")
            do {
                try text.write(to: fileURL, atomically: true, encoding: .utf8)
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(ExportError(
                        message: "诊断文件写入失败：\(error.localizedDescription)")))
                }
                return
            }
            DispatchQueue.main.async {
                completion(.success([fileURL] + imageURLs))
            }
        }
    }

    /// 文件头：App 版本 / 导出时间 / 用户当前外观设置（重建的
    /// 输入口径，与各车型段头里的 effective 值对照看）
    private static func header(paint: UIColor, appearance: ModelAppearance) -> String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        paint.getRed(&r, green: &g, blue: &b, alpha: &a)
        var text = """
        瑞云智行 · 车模诊断导出（v188）
        App 版本：\(short) (\(build))
        导出时间：\(df.string(from: Date()))
        用户外观设置：车漆 color(\(String(format: "%.3f", r)),\(String(format: "%.3f", g)),\(String(format: "%.3f", b))) · 内饰=\(appearance.interior.rawValue) · 氛围灯=\(appearance.ambient.rawValue) · 轮毂=\(appearance.rim.rawValue) · 卡钳=\(appearance.caliper.rawValue)
        说明：每个已下载车模按首页同管线（归一化 → 捕获原始材质 → 外观重建）离屏跑一遍，逐几何节点记录 SceneKit 导入后的真实节点名、分类键、原始材质名、命中的分类分支与重建后的材质参数。
        渲染矩阵 v3（v188，随本 txt 一起分享的 diag-*.png）：同一台手机上用与组件车图同一份建场代码离屏渲染——A 原样复刻；F 玻璃换教材式最小材质（diffuse 近黑 + transparency 0.5、无反射、单面）；G 隐藏全部玻璃几何。变异对象由 rebuildAppearance 按分支记录收集（不再过滤猜），各车型段内附收集集合清单（节点键/变异前 transparency/单双面）自证落点。角度 top=俯视、rear=后 3/4。艾瑞泽8 只出 A（真机已验正常的对照基线）。
        """
        // v186：功能权限拉取的脱敏摘要（设置页「功能权限」
        // 行同源）——按钮显隐问题排查时先看这一段：拉没拉
        // 到表、服务端回了什么码、响应什么形态、多少条目
        if let s = UserDefaults.standard.string(forKey: "diag.permissionSummary"),
           !s.isEmpty {
            text += "\n\n== 功能权限（v186）==\n最近一次拉取：\(s)\n"
        }
        return text
    }
}

/// 系统分享面板（UIActivityViewController 的 SwiftUI 包装）：
/// v182 起分享一组文件（诊断 txt + 渲染矩阵 PNG）
struct ModelShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController,
                                context: Context) {}
}
