#if BLUETOOTH_KEYS_ENABLED
import Foundation
#if canImport(UIKit)
import CoreBluetooth
import Darwin
import ObjectiveC
import UIKit

/// 用运行时反射的方式调用官方 IngeekDK.framework。
///
/// 这里刻意不 `import IngeekDK`：这份 framework 是二进制的、没有 module map，
/// 引入头文件反而要手工维护上百个方法的声明。ObjC 是动态派发的，
/// 只要类名和 selector 对得上就能调，KVC 负责填 `IngeekConfiguration`。
///
/// 前提：`sdk/vendor/IngeekDK.framework` 与 `sdk/vendor/Ares.framework`
/// 都已链接并嵌入（见 project.pbxproj 的 Embed Frameworks 阶段）。
@MainActor
public final class IngeekVendorBridge: ObservableObject {

    public struct Step: Identifiable {
        public let id = UUID()
        public let title: String
        public let detail: String
        public let ok: Bool
    }

    @Published public private(set) var steps: [Step] = []
    @Published public private(set) var busy = false

    /// 主页那枚蓝牙标志显示的状态。
    ///
    /// 只有这四个值，是因为用户只关心「现在车认不认我这把钥匙」：
    /// - `off` 自动连接没开（灰）
    /// - `searching` 开着，但没扫到本车（蓝，呼吸）
    /// - `connecting` 扫到了，正在握手（蓝，呼吸）
    /// - `linked` 会话在，车端认钥匙 —— 后备箱/车门/启动全放行（绿）
    public enum KeyLinkState: String, Sendable {
        case off, searching, connecting, linked
    }

    @Published public private(set) var linkState: KeyLinkState = .off
    /// 最近一次扫到的本车信号强度，用来在标志上显示「还有多远」。
    @Published public private(set) var linkRSSI: Int?

    /// 主页和探针页共用同一个实例。
    ///
    /// 之前探针页是 `@StateObject private var bridge = IngeekVendorBridge()`，
    /// 每进一次页面就新建一个对象，主页拿不到任何状态。改成单例之后，
    /// 自动连接循环只有一份，主页的标志才能真的跟它对上。
    /// `nonisolated(unsafe)`：构造在 nonisolated init 里完成，之后只在主线程用。
    nonisolated(unsafe) public static let shared = IngeekVendorBridge()

    private var kit: NSObject?

    /// `objc_setAssociatedObject` 的 key，用来把 JSON 挂到动态请求体对象上。
    nonisolated(unsafe) private static var redownloadPayloadKey: UInt8 = 0

    public nonisolated init() {}

    private func log(_ title: String, _ detail: String, ok: Bool) {
        Self.appendTrace("\(ok ? "✓" : "✗") \(title)：\(detail)")
        steps.append(Step(title: title, detail: detail, ok: ok))
    }

    public func reset() {
        steps = []
        kit = nil
    }

    /// 只做「能否加载 / 能否初始化」的最小验证。
    /// 不联网、不扫蓝牙、不发任何指令。
    public func loadAndInitialize() async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        Self.installCrashGuard()

        // 这段二进制只从真机 dump 出来，只有 arm64 设备切片。
        // 在模拟器里 dyld 会报一大串 "incompatible platform (have 'iOS', need 'iOS-simulator')"，
        // 那不是打包问题，先在这里拦掉，省得每次都要读一屏 dyld 原文。
        #if targetEnvironment(simulator)
        log(
            "环境检查",
            "当前是 iOS 模拟器。IngeekDK / Ares 只有 arm64 真机切片，模拟器加载不了。"
                + "请把运行目标换成真机（iPhone 18）再点一次。",
            ok: false
        )
        return
        #endif

        // ① 类是否存在 —— 这一步失败说明 dyld 没把 framework 装进来
        var configClass = NSClassFromString("IngeekConfiguration") as? NSObject.Type
        if configClass == nil {
            // 没有静态链接，需要手动 dlopen。这样即使加载失败也只影响本次点击，
            // 不会让 App 启动就崩。
            let outcome = Self.dlopenVendor()
            if outcome.ok { Self.frameworkLoaded = true }
            log("① 加载 framework", outcome.detail, ok: outcome.ok)
            configClass = NSClassFromString("IngeekConfiguration") as? NSObject.Type
        }
        guard let configClass else {
            log("① 类查找", "找不到 IngeekConfiguration，framework 未加载", ok: false)
            return
        }
        // ⚠️ 埋点必须在任何 init 之前关掉。
        //
        // 这条路径自己 dlopen，绕过了 ensureFrameworkLoaded()，所以以前冷启动直接点
        // 「只取码对表 / 官方通道」时埋点从来没被置空 —— 于是 initSecondStep: 里
        // 一句 startTrackEvent 就把进程打成 SIGBUS。build 220 的崩溃栈正是：
        //   IngeekDK startTrackEvent +350620
        //     ← initSecondStep: +1701172   ← 我们的 loadAndInitialize
        // 和 62~67 那批是同一个崩点，只是换了入口。
        if !Self.trackingNeutralized {
            Self.neutralizeTracking()
            Self.trackingNeutralized = true
        }
        log("① 类查找", "IngeekConfiguration 已加载（埋点已置空）", ok: true)

        // ② 构造配置
        let configuration = configClass.init()
        var filled: [String] = []

        func set(_ key: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            guard Self.safeSet(configuration, key, value) else { return }
            filled.append(key)
        }

        set("appId", IngeekVendorConstants.appID)
        set("baseUrl", IngeekVendorConstants.baseURL)
        set("companyId", IngeekVendorConstants.companyID)
        // path 是「云端接口路由」，不是本地目录。
        // 之前填 Documents 导致 URL 拼成 https://host/var/mobile/.../Documents，
        // 云端回 no Route matched，所有业务 404，access token 也拿不到。
        set("path", IngeekVendorConstants.apiPath)

        do {
            if let session = CherySessionBridge.loadActive() {
                set("appToken", session.sdkToken)
                set("userId", session.dtspUserId)
                set("mobile", session.phone)
            }
        } catch {
            log("② 读取登录态", "\(error)", ok: false)
        }

        if let deviceID = UIDevice.current.identifierForVendor?.uuidString {
            set("deviceId", deviceID)
        }

        log("② 构造配置", filled.isEmpty ? "未填入任何字段" : filled.joined(separator: " / "), ok: !filled.isEmpty)

        // ③ 构造 SDK 实例
        guard let kitClass = NSClassFromString("IngeekDigitalKeyKit") as? NSObject.Type else {
            log("③ 类查找", "找不到 IngeekDigitalKeyKit", ok: false)
            return
        }
        let instance = kitClass.init()
        kit = instance
        log("③ 实例创建", "IngeekDigitalKeyKit 已分配", ok: true)

        // ④ 初始化 —— 这一句会真正跑进 SDK 内部，Ares 替身不够用的话这里会崩
        let selector = NSSelectorFromString("initWithConfiguration:")
        guard instance.responds(to: selector) else {
            log("④ 初始化", "实例不响应 initWithConfiguration:", ok: false)
            return
        }
        mark("调 initWithConfiguration:（SDK 初始化，最易崩的一步）")
        _ = instance.perform(selector, with: configuration)
        log("④ 初始化", "initWithConfiguration: 已返回，未崩溃", ok: true)

        // ⑤ 第二步初始化（SDK 内部会做设备注册/证书准备）
        let second = NSSelectorFromString("initSecondStep")
        if instance.responds(to: second) {
            mark("调 initSecondStep")
            _ = instance.perform(second, with: nil)
            log("⑤ 第二步", "initSecondStep 已返回", ok: true)
        } else {
            log("⑤ 第二步", "SDK 未提供 initSecondStep", ok: true)
        }
    }

    /// 用 ObjC 运行时把真实存在的 selector 与属性列出来。
    ///
    /// 静态反汇编能看出「有哪些方法」，但看不出参数该传什么对象；
    /// 反射能直接拿到属性名，照着 KVC 填就行，比逐个猜类名快得多。
    /// 本方法只读，不发起任何网络或蓝牙动作。
    public func probeInterfaces() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }

        guard kit != nil else {
            log("前提", "请先点上面的「加载并初始化 SDK」", ok: false)
            return
        }

        let singletonNames = ["sharedInstance", "sharedManager", "defaultManager",
                              "instance", "sharedKit", "defaultKit"]
        let verbs = ["enable", "activate", "bind", "command", "user", "token",
                     "key", "connect", "download", "fetch", "check", "update", "slot", "pair"]

        for name in ["IngeekDigitalKeyKit", "IngeekSecureKeyKit"] {
            guard let cls = NSClassFromString(name) else {
                log("类查找 \(name)", "未注册到运行时", ok: false)
                continue
            }
            let classSelectors = Self.selectorNames(of: cls, classMethod: true)
            let hits = classSelectors.filter { singletonNames.contains($0) }
            log(
                "单例入口 \(name)",
                hits.isEmpty ? "未发现（类方法共 \(classSelectors.count) 个：\(Self.clamp(classSelectors.joined(separator: " "), 400))）"
                             : "命中 \(hits.joined(separator: " "))",
                ok: !hits.isEmpty
            )

            let instanceSelectors = Self.selectorNames(of: cls, classMethod: false)
            let interesting = instanceSelectors.filter { selector in
                let lowered = selector.lowercased()
                return verbs.contains { lowered.contains($0) }
            }
            log(
                "关键方法 \(name)（共 \(instanceSelectors.count)）",
                Self.clamp(interesting.joined(separator: "  ")),
                ok: !interesting.isEmpty
            )
        }

        for name in ["VCKUserInfo", "IngeekVehicleProperty", "IngeekVehicleModel",
                     "VCKVehicleInfo", "IngeekKeyStore", "IngeekKeyInfo", "VCKEnableData"] {
            guard let cls = NSClassFromString(name) else { continue }
            let properties = Self.propertyNames(of: cls)
            log("属性 \(name)", properties.isEmpty ? "无属性" : Self.clamp(properties.joined(separator: ", ")), ok: !properties.isEmpty)
            // 崩溃栈里 SDK 取的是「入参 +0x20」处的对象再调 .vin，
            // 打印真实偏移才能判断该传哪个类，省掉一轮猜测。
            let layout = Self.ivarLayout(of: cls)
            log("布局 \(name)", layout.isEmpty ? "无 ivar" : layout, ok: !layout.isEmpty)
        }
    }

    /// 把类的实例变量按偏移列出来，例如 `_vin@8 _bleMac@24`。
    private static func ivarLayout(of cls: AnyClass) -> String {
        var count: UInt32 = 0
        guard let list = class_copyIvarList(cls, &count) else { return "" }
        defer { free(list) }
        var parts: [(Int, String)] = []
        for index in 0..<Int(count) {
            let ivar = list[index]
            let offset = Int(ivar_getOffset(ivar))
            let name = ivar_getName(ivar).map { String(cString: $0) } ?? "?"
            parts.append((offset, "\(name)@\(offset)"))
        }
        return parts.sorted { $0.0 < $1.0 }.map { $0.1 }.joined(separator: " ")
    }

    // MARK: - 落盘日志
    // OLLVM 混淆让静态分析到不了参数类型，只能按最可能的类型试。
    // 万一崩了，内存里的 steps 会一起消失，所以每一步都必须先写文件再执行。

    public nonisolated static var traceFileURL: URL? {
        FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ingeek-probe.log")
    }

    public nonisolated static func readTrace() -> String {
        guard let url = traceFileURL, let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ""
        }
        return text
    }

    /// 只取尾巴：界面里要显示「崩在哪一步」，不需要整份几百 KB 的探针日志。
    ///
    /// 有 💥 记录时从最后一条开始截——那一段才是异常名、reason 和调用栈；
    /// 没有就退回最后 N 个字符，至少能看到崩前最后几个 `→` 步骤。
    public nonisolated static func traceTail(_ limit: Int = 1800) -> String {
        let text = readTrace()
        guard !text.isEmpty else { return "" }
        if let range = text.range(of: "💥", options: .backwards) {
            let from = text[range.lowerBound...]
            return from.count > limit ? String(from.suffix(limit)) : String(from)
        }
        return String(text.suffix(limit))
    }

    public nonisolated static func clearTrace() {
        guard let url = traceFileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 把三处日志合并成一个 txt，供分享面板发出去。
    ///
    /// 人不在电脑前时没法用 devicectl 拉日志，这个入口就是替代方案：
    /// App 探针日志 + Ares 替身日志 + SDK 自己写的 VCKLog，一次带全。
    public nonisolated static func exportDiagnostics() -> URL? {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }

        let stamp = ISO8601DateFormatter().string(from: Date())
        var text = """
        奇瑞数字钥匙 · 诊断日志
        导出时间：\(stamp)
        说明：三段分别来自 App 探针 / Ares 替身 / SDK 自身（VCKLog）。
        注意：SDK 日志里含 vin 与手机号，外发前请留意。

        """

        // 每段最多带 300KB，避免 SDK 反复运行把文件撑大后分享失败。
        func append(_ url: URL, _ title: String) {
            guard let data = try? Data(contentsOf: url), !data.isEmpty else { return }
            let slice = data.count > 300_000 ? data.suffix(300_000) : data[...]
            let body = String(decoding: slice, as: UTF8.self)
            text += "\n\n########## \(title)（\(data.count) 字节）##########\n\(body)"
        }

        append(docs.appendingPathComponent("ingeek-probe.log"), "① App 探针日志")
        append(docs.appendingPathComponent("ares-stub.log"), "② Ares 替身日志")
        append(docs.appendingPathComponent("keychain-audit.txt"), "④ Keychain 审计")
        append(docs.appendingPathComponent("selfkey.log"), "⑤ 自研通道（不加载 SDK）")

        let vckDir = docs.appendingPathComponent("VCKLog")
        if let files = try? fm.contentsOfDirectory(at: vckDir, includingPropertiesForKeys: nil) {
            for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where file.pathExtension == "log" {
                append(file, "③ SDK/\(file.lastPathComponent)")
            }
        }

        let out = docs.appendingPathComponent("chery-dk-诊断日志.txt")
        guard (try? text.write(to: out, atomically: true, encoding: .utf8)) != nil else { return nil }
        return out
    }

    private func note(_ line: String) {
        Self.appendTrace(line)
        steps.append(Step(title: line.hasPrefix("✗") ? "失败" : "·", detail: line, ok: !line.hasPrefix("✗")))
    }

    /// 只在崩溃前把异常原文写进文件。
    ///
    /// ObjC 的 unrecognized selector 会以 NSException 形式抛出，系统随即 abort，
    /// 内存里的东西全丢；这个 hook 能在 abort 之前把 name / reason / 调用栈落盘。
    static func installExceptionHandler() {
        NSSetUncaughtExceptionHandler { exception in
            var text = "💥 未捕获异常 \(exception.name.rawValue)\n"
            text += "   reason=\(exception.reason ?? "(nil)")\n"
            for line in exception.callStackSymbols.prefix(28) {
                text += "   \(line)\n"
            }
            IngeekVendorBridge.writeRaw(text)
        }
    }

    /// 信号级崩溃取证。
    ///
    /// `NSSetUncaughtExceptionHandler` 只拦 ObjC 异常。SDK 里大量是 C/C++ 代码，
    /// 崩起来是 SIGSEGV / SIGABRT / SIGBUS，一个 ObjC 异常处理器根本不会被调用 ——
    /// 这也是之前"闪退但日志什么都没有"的原因。
    static func installCrashGuard() {
        installExceptionHandler()
        for number in [SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE] {
            signal(number, cherySignalHandler)
        }
        appendTrace("· 崩溃取证已挂载（exception + 6 个信号）")
    }

    /// 执行前先落盘。崩溃后日志的最后一行就是崩点。
    private func mark(_ line: String) {
        Self.appendTrace("→ \(line)")
        steps.append(Step(title: "→", detail: line, ok: true))
    }

    /// 安全写 KVC。
    ///
    /// 裸 `setValue:forKey:` 碰到类上没有的 key 会抛 NSUnknownKeyException，
    /// Swift 里 catch 不到，进程直接没 —— build67 在初始化阶段闪退就是这个：
    /// `VCKUserInfo` 上没有 appId / baseUrl / companyId / path / deviceId，
    /// 那段循环却把 8 个 key 全写了一遍。
    @discardableResult
    nonisolated static func safeSet(_ object: NSObject, _ key: String, _ value: Any) -> Bool {
        let capitalized = key.prefix(1).uppercased() + key.dropFirst()
        if object.responds(to: NSSelectorFromString("set\(capitalized):")) {
            object.setValue(value, forKey: key)
            return true
        }
        let className = NSStringFromClass(type(of: object))
        if let ivar = class_getInstanceVariable(type(of: object), "_" + key) {
            // 有 ivar 没 setter：直接按偏移写，比抛异常好。
            object_setIvar(object, ivar, value as AnyObject)
            appendTrace("· \(className) 无 \(key) setter，直写 ivar")
            return true
        }
        appendTrace("· 跳过 \(className) 的 \(key)（无 setter 无 ivar）")
        return false
    }

    nonisolated static func appendTrace(_ line: String) {
        // 发行版也必须落盘：闪退之后内存里的东西全没了，只有文件能说明崩在哪一步。
        // 内容已经过 redact（VIN 只留后 6 位、广播名只留后 4 位），可以直接回传。
        guard let url = traceFileURL else { return }
        rotateTraceIfNeeded(url)
        let text = "[\(stamp())] \(redact(line))\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.synchronize()
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    /// 日志轮转：超过 4 MB 就把当前文件改名成 `.1.log`，只留一份。
    ///
    /// 日志现在对人是常开的（内测要发回来排查），后台一直跑、握手一次刷几十行，
    /// 不轮转一个月能堆到几十 MB，既占空间，导出分享也卡。
    private nonisolated static func rotateTraceIfNeeded(_ url: URL) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = attrs[.size] as? Int, bytes > 4 * 1024 * 1024 else { return }
        let backup = url.deletingPathExtension().appendingPathExtension("1.log")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: url, to: backup)
    }

    /// 日志脱敏：内测版要发给别人，日志里不能有完整 VIN 和完整广播名。
    ///
    /// - 17 位 VIN → 只留后 6 位（`…L02193`）
    /// - `CHR` + 12 位十六进制 → 只留 `CHR…` + 后 4 位（`CHR…8F41`）
    ///
    /// 只做替换，不改行数与时间戳——排查时按时间对齐仍然有效。
    nonisolated static func redact(_ line: String) -> String {
        var out = line
        // VIN：17 位，字母数字，不含 I/O/Q。前后用非字母数字做边界，避免误伤长串。
        out = out.replacingOccurrences(
            of: "(?<![A-Za-z0-9])[A-HJ-NPR-Z0-9]{11}([A-HJ-NPR-Z0-9]{6})(?![A-Za-z0-9])",
            with: "…$1",
            options: .regularExpression
        )
        // CHR + 12 位十六进制
        out = out.replacingOccurrences(
            of: "CHR([0-9A-Fa-f]{8})([0-9A-Fa-f]{4})",
            with: "CHR…$2",
            options: .regularExpression
        )
        return out
    }

    /// 崩溃上下文专用：走 POSIX write，不进 Foundation 的堆。
    ///
    /// signal handler 里用 FileHandle 有可能在 malloc 锁上死锁，表现成「卡死」而不是闪退，
    /// 所以这里直接 open/write/fsync。
    nonisolated static func writeRaw(_ text: String) {
        guard let url = traceFileURL else { return }
        let descriptor = url.path.withCString {
            Darwin.open($0, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        }
        guard descriptor >= 0 else { return }
        text.withCString { pointer in
            _ = Darwin.write(descriptor, pointer, strlen(pointer))
        }
        fsync(descriptor)
        close(descriptor)
    }

    nonisolated private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }

    /// 关掉 SDK 内部的事件埋点。
    ///
    /// 六份崩溃日志（build62~67）的栈完全一致，都是：
    /// ```
    /// objc_release
    ///   ← -[IngeekDigitalKeyKit startTrackEvent]          0x5599c
    ///   ← -[IngeekDigitalKeyKit initSecondStep:]          0x19f534
    ///   ← -[IngeekDigitalKeyKit installTA]                0xe39bc
    ///   ← -[IngeekDigitalKeyKit initWithConfiguration:]   0x270a34
    /// ```
    /// `startTrackEvent` 里实际做的是
    /// `[[VCKEvent sharedInstance] startWithAppId:[[self currentUser] appId]]`，
    /// 崩在 `-[VCKEvent startWithAppId:]` 内部的 objc_release（EXC_BAD_ACCESS）。
    ///
    /// `VCKEvent` 是事件上报（ivars 只有 sessionIds / vehicleProperties，
    /// 方法全是 trackXxx / updateAresConfig 这类），跟钥匙的 BLE 握手、
    /// 指令加解密没有关系。初始化阶段它拿到的用户信息还不完整，
    /// 触发上报必然踩空，所以这里直接把它置空，让 init 走完。
    nonisolated static func neutralizeTracking() {
        var done: [String] = []

        func silence(_ className: String, _ selectorName: String) {
            guard let cls = NSClassFromString(className),
                  let method = class_getInstanceMethod(cls, NSSelectorFromString(selectorName)) else {
                appendTrace("· 埋点：找不到 [\(className) \(selectorName)]")
                return
            }
            // block 的参数个数必须和方法严格一致，否则 imp_implementationWithBlock
            // 生成的签名对不上，调用时直接崩。
            let signature = method_getTypeEncoding(method).map { String(cString: $0) } ?? ""
            // 注意：trackXxx 里有些第一个参数是整数/枚举（例如
            // trackCheckKeyValidityEventWithType:tag:vin:error:），不能统一用
            // `(AnyObject, AnyObject?)`——SDK 传进来 3，Swift thunk 会拿它当对象
            // retain，直接 swift_unknownObjectRetain(3) SIGSEGV。
            // 这里按 selector 的冒号数生成「self + N 个裸指针」的空 block，
            // 既不 retain 任何参数，也不关心参数究竟是对象还是整数。
            let arity = selectorName.filter { $0 == ":" }.count
            let imp: IMP
            switch arity {
            case 0:
                let block: @convention(block) (UnsafeMutableRawPointer?) -> Void = { _ in }
                imp = imp_implementationWithBlock(block)
            case 1:
                let block: @convention(block) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, _ in }
                imp = imp_implementationWithBlock(block)
            case 2:
                let block: @convention(block) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, _, _ in }
                imp = imp_implementationWithBlock(block)
            case 3:
                let block: @convention(block) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, _, _, _ in }
                imp = imp_implementationWithBlock(block)
            case 4:
                let block: @convention(block) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, _, _, _, _ in }
                imp = imp_implementationWithBlock(block)
            default:
                let block: @convention(block) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, _, _, _, _, _ in }
                imp = imp_implementationWithBlock(block)
            }
            method_setImplementation(method, imp)
            done.append("[\(className) \(selectorName)] \(signature)")
        }

        silence("IngeekDigitalKeyKit", "startTrackEvent")
        silence("VCKEvent", "startWithAppId:")
        // 只置空 `startWithAppId:` 是不够的，这是 build78 崩在
        // `VCKEvent trackEvent:sessionKey:params:errorCode: +0xec`（objc_retainAutoreleaseReturnValue）
        // 的原因：startWithAppId 被换成空实现后，VCKEvent 的 strategy / sessionIds 全是 nil，
        // 网络层每发一个请求都会顺手调一次 trackEvent，一进去就 deref 空状态崩掉。
        // 所有 trackXxx 返回类型都是 void，置空不影响任何业务逻辑，也不会改动
        // `ares:encryptedData:`（那是加解密，动它会致命）。
        for name in [
            "trackEvent:",
            "trackEvent:params:",
            "trackEvent:params:errorCode:",
            "trackEvent:sessionKey:params:errorCode:",
            "trackEventWithId:sessionKey:params:errorCode:",
            "trackVehicleStatus:sessionkey:",
            "trackSDKLog:"
        ] {
            silence("VCKEvent", name)
        }
        // BLE 层也有埋点，真连车时会走；同样返回 void，一并关掉，免得后面再踩一次。
        silence("VCKBle", "trackEvent:tag:error:")
        silence("VCKBle", "trackExchangeInformationEvent:writeData:notifyData:error:")
        silence("VCKBle", "trackBleDataInteractionEvent:notifyData:error:")
        // 数字钥匙类自己还有几层 track 包装，它们在拼参数时也会读 VCKEvent 的会话状态，
        // 一起置空，避免「下游关了、上游拼参数时崩」。
        silence("IngeekDigitalKeyKit", "trackEvent:tag:vin:error:")
        silence("IngeekDigitalKeyKit", "trackEvent:extraParam:tag:vin:error:")
        silence("IngeekDigitalKeyKit", "trackVehicleCommandEvent:response:error:")
        silence("IngeekDigitalKeyKit", "trackCheckKeyValidityEventWithType:tag:vin:error:")
        appendTrace("· 埋点已置空：\(done.joined(separator: " / "))")
    }

    /// 确保 framework 已经被 dyld 装入。
    ///
    /// 链接阶段是故意留空的（改用 dlopen，避免启动即崩），所以冷启动后类还不存在。
    /// 任何入口在 NSClassFromString 之前都要先过这一关——否则会出现
    /// 「刚启动就点只读查询 → 取不到单例」，而先点加载按钮就一切正常。
    /// 本进程里厂商框架是否已经被 dlopen 进来。
    ///
    /// 一旦装进来就撤不掉了：它的 CBCentralManager 会一直活着，并且自己找车连。
    /// 自研通道靠这个判断「现在这条链路是不是只有我们在用」——同一个进程里两条路
    /// 一起跑，车端只会认一条（实测：会话建完 3 秒被踢、0 帧），测出来的结果不作数。
    public private(set) static var frameworkLoaded = false
    /// 埋点是否已经置空。只做一次：重复 method_setImplementation 会不停往 trace 里刷。
    nonisolated(unsafe) private static var trackingNeutralized = false

    @discardableResult
    private static func ensureFrameworkLoaded() -> Bool {
        if NSClassFromString("IngeekDigitalKeyKit") != nil {
            frameworkLoaded = true
            return true
        }
        #if targetEnvironment(simulator)
        appendTrace("✗ 模拟器加载不了 arm64 真机切片，换真机")
        return false
        #else
        let outcome = dlopenVendor()
        appendTrace("· 首次调用，\(outcome.detail)")
        if NSClassFromString("IngeekDigitalKeyKit") != nil {
            frameworkLoaded = true
            // 埋点必须赶在 initWithConfiguration: 之前关掉，否则初始化内部就会崩。
            neutralizeTracking()
            trackingNeutralized = true
        }
        return NSClassFromString("IngeekDigitalKeyKit") != nil
        #endif
    }

    // MARK: - 底层调用
    // Swift 的 perform(_:with:) 只接受一个参数、且必须走 NSObject 声明的方法；
    // 这里直接取 IMP 用 C 函数指针调用，参数个数和返回值都不受编译期约束。

    @discardableResult
    private static func callClass(_ cls: AnyClass, _ name: String, _ arg: AnyObject? = nil) -> AnyObject? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getClassMethod(cls, selector) else { return nil }
        let imp = method_getImplementation(method)
        if arg == nil {
            typealias Fn0 = @convention(c) (AnyClass, Selector) -> AnyObject?
            return unsafeBitCast(imp, to: Fn0.self)(cls, selector)
        }
        typealias Fn1 = @convention(c) (AnyClass, Selector, AnyObject?) -> AnyObject?
        return unsafeBitCast(imp, to: Fn1.self)(cls, selector, arg)
    }

    @discardableResult
    private static func callObject(_ receiver: NSObject, _ name: String, _ arg: AnyObject? = nil) -> AnyObject? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: receiver), selector) else { return nil }
        let imp = method_getImplementation(method)
        if arg == nil {
            typealias Fn0 = @convention(c) (AnyObject, Selector) -> AnyObject?
            return unsafeBitCast(imp, to: Fn0.self)(receiver, selector)
        }
        typealias Fn1 = @convention(c) (AnyObject, Selector, AnyObject?) -> AnyObject?
        return unsafeBitCast(imp, to: Fn1.self)(receiver, selector, arg)
    }

    private static func callVoid(_ receiver: NSObject, _ name: String, _ arg: AnyObject? = nil) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: receiver), selector) else { return }
        let imp = method_getImplementation(method)
        if arg == nil {
            typealias Fn0 = @convention(c) (AnyObject, Selector) -> Void
            unsafeBitCast(imp, to: Fn0.self)(receiver, selector)
            return
        }
        typealias Fn1 = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        unsafeBitCast(imp, to: Fn1.self)(receiver, selector, arg)
    }

    /// 调返回 BOOL 的接口。ObjC 的 BOOL 是 signed char，用 Int8 接最稳。
    private static func callFlag(
        _ receiver: NSObject, _ name: String, _ a: AnyObject?, _ b: AnyObject? = nil
    ) -> Int8? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: receiver), selector) else { return nil }
        let imp = method_getImplementation(method)
        if let b {
            typealias Fn2 = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Int8
            return unsafeBitCast(imp, to: Fn2.self)(receiver, selector, a, b)
        }
        typealias Fn1 = @convention(c) (AnyObject, Selector, AnyObject?) -> Int8
        return unsafeBitCast(imp, to: Fn1.self)(receiver, selector, a)
    }

    /// 调无参、返回 BOOL 的接口，例如 `-[IngeekSecureKeyKit initialized]`（`B16@0:8`）。
    ///
    /// 不能用 `callFlag(_, _, nil)` 凑：那样会按「1 个参数」的签名去读 x2，
    /// 虽然 arm64 上被调用方不理踩多余寄存器、通常不炸，但没有必要留这个隐患。
    private static func callBoolNoArg(_ receiver: NSObject, _ name: String) -> Int8? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: receiver), selector) else { return nil }
        typealias Fn0 = @convention(c) (AnyObject, Selector) -> Int8
        return unsafeBitCast(method_getImplementation(method), to: Fn0.self)(receiver, selector)
    }

    /// 调「一个 BOOL 参数、返回 void」的接口。
    /// 注意不能用 `callVoid(_:_:arg as AnyObject)` 凑：BOOL 参数传对象指针进去，
    /// arm64 上会把 x2 当 0/1 看，纯属碰运气。
    private static func setBool(_ receiver: NSObject, _ name: String, _ value: Bool) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: receiver), selector) else { return }
        typealias Fn1 = @convention(c) (AnyObject, Selector, Int8) -> Void
        unsafeBitCast(method_getImplementation(method), to: Fn1.self)(receiver, selector, value ? 1 : 0)
    }

    /// 关掉 SDK 自带的断线重连。
    ///
    /// 实测（12-02 22:11:12 断 → 22:12:15 Connected）它重连一次要 **63 秒**，
    /// 这 63 秒里车端认为钥匙不在场。我们自己的重连只要 2 秒，但两路会抢：
    /// SDK 先占了 central manager，我们再发 `connectVehicleWithProperty:` 就报
    /// `4009 VCKBleAdapter central manager disconnected from us`。
    /// 所以把它关掉，链路节奏完全交给自动循环。
    private nonisolated(unsafe) static var sdkAutoReconnectDisabled = false

    private static func disableSdkAutoReconnect() {
        guard !sdkAutoReconnectDisabled else { return }
        sdkAutoReconnectDisabled = true
        guard let options = findCentralManagerOptions() else {
            appendTrace("· 没找到 VCKCentralManagerOptions 实例，SDK 自动重连保持默认（可能与快速重连抢链路）")
            return
        }
        let before = callBoolNoArg(options, "autoReconnectAfterDisconnect").map(String.init) ?? "?"
        setBool(options, "setAutoReconnectAfterDisconnect:", false)
        let after = callBoolNoArg(options, "autoReconnectAfterDisconnect").map(String.init) ?? "?"
        appendTrace("· SDK 自动重连 autoReconnectAfterDisconnect：\(before) → \(after)（改由自动循环接管重连）")
    }

    /// 把 `VCKCentralManagerOptions` 找出来。
    ///
    /// 二进制里能看到的线索：`T@"VCKCentralManagerOptions",&,N,V_options`（某类持有它）、
    /// `T@"VCKCentralManagerOptions",R,N`（某类只读暴露）。先按最可能的
    /// `VCKBluetoothManager` / `VCKCentralManager` 单例试，拿不到再全量兜底。
    private static func findCentralManagerOptions() -> NSObject? {
        for className in ["VCKBluetoothManager", "VCKCentralManager"] {
            guard let cls = NSClassFromString(className) else { continue }
            for maker in ["sharedInstance", "sharedManager", "defaultManager", "shared"] {
                guard let owner = callClass(cls, maker) as? NSObject else { continue }
                for key in ["options", "centralManagerOptions"] {
                    if let options = callObject(owner, key) as? NSObject,
                       String(describing: type(of: options)).contains("VCKCentralManagerOptions") {
                        appendTrace("· options 来自 \(className).\(key)")
                        return options
                    }
                }
            }
        }
        if let cls = NSClassFromString("VCKCentralManagerOptions") {
            for maker in ["sharedInstance", "shared", "defaultOptions"] {
                if let options = callClass(cls, maker) as? NSObject { return options }
            }
        }
        // 兜底：只在 SDK 自己的命名空间里找单例。
        //
        // 这里原来是对**全运行时三千多个类**挨个发 `sharedInstance` / `defaultManager`，
        // 12-03 14:14 连崩四次就是死在这：某个系统类的 `+defaultManager` 返回的根本不是
        // 有效对象（或是个已释放的），`as? NSObject` 桥接时 ARC 对悬垂指针做 release，
        // 直接在 `-[__NSGenericDeallocHandler release]` 上 EXC_BREAKPOINT。
        // 崩溃栈里 x22 寄存器正是 selector "defaultManager"，x23 指向本函数的 outline 变量，
        // 可以确认就是这一行。
        //
        // 现在三条约束：
        //   ① 类名必须带 SDK 前缀 —— UIKit/Foundation 里叫 shared/defaultManager 的类太多；
        //   ② selector 的返回类型编码首字符必须是 `@`，否则 x0 里是 bool/struct，强转必炸；
        //   ③ 找到就返回，找不到就放弃 —— 关不掉 SDK 自动重连只是省电差一点，不值得为它崩。
        let count = objc_getClassList(nil, 0)
        guard count > 0 else { return nil }
        let buffer = UnsafeMutablePointer<AnyClass>.allocate(capacity: Int(count))
        defer { buffer.deallocate() }
        let real = objc_getClassList(AutoreleasingUnsafeMutablePointer<AnyClass>(buffer), count)
        let namespace = ["VCK", "Ingeek", "IGK"]
        for index in 0..<Int(real) {
            let cls: AnyClass = buffer[index]
            let name = NSStringFromClass(cls)
            guard namespace.contains(where: { name.hasPrefix($0) }) else { continue }
            guard let meta = object_getClass(cls) else { continue }
            for maker in ["sharedInstance", "sharedManager", "defaultManager", "shared"] {
                let selector = NSSelectorFromString(maker)
                guard class_respondsToSelector(meta, selector) else { continue }
                guard let method = class_getClassMethod(cls, selector),
                      let types = method_getTypeEncoding(method),
                      String(cString: types).hasPrefix("@") else { continue }
                guard let candidate = callClass(cls, maker) as? NSObject,
                      String(describing: type(of: candidate)).contains("VCKCentralManagerOptions") else { continue }
                appendTrace("· options 来自 \(name).\(maker)")
                return candidate
            }
        }
        appendTrace("· 兜底扫描没找到 VCKCentralManagerOptions（只扫了 SDK 命名空间）")
        return nil
    }

    /// 把登录态灌进 SDK 单例，然后查一次钥匙状态。
    ///
    /// 这是第一次真正走到业务逻辑：`checkKeyStatus:` 之后的每一步都可能崩，
    /// 所以全部先落盘再执行。
    public func setUserAndCheck(vin: String) async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        note("===== 开始：设置用户并查询（VIN 尾号 \(vin.suffix(4))）=====")
        Self.installCrashGuard()

        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit") else {
            note("✗ 找不到 IngeekDigitalKeyKit（framework 未加载）")
            return
        }
        guard let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ sharedInstance 返回空")
            return
        }
        note("✓ 取得 sharedInstance（不是 init，内部状态才一致）")

        guard await bootstrap(kit: kit) != nil else {
            note("✗ 初始化未完成，跳过查询")
            return
        }

        // checkKeyStatus: 的参数已确认不是 vin 字符串。
        // 真机崩溃栈：IngeekDK+0x132080 处执行 `[x0 vin]`，x0 取自入参对象 +0x20。
        // 传 NSString 时那一格是字符串内部数据，被当成对象再发 vin 就崩了。
        // 改成传 SDK 自己的车辆属性对象。
        if kit.responds(to: NSSelectorFromString("checkKeyStatus:")) {
            if let vehicle = Self.makeVehicleProperty(vin: vin) {
                note("→ 调 checkKeyStatus:（参数=\(type(of: vehicle))）")
                Self.callVoid(kit, "checkKeyStatus:", vehicle)
                note("✓ checkKeyStatus: 返回且未崩溃")
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if let current = Self.callObject(kit, "currentUser") {
                    note("· currentUser 仍在：\(type(of: current))")
                }
            } else {
                note("✗ 没能构造车辆属性对象，跳过")
            }
        } else {
            note("· 实例不响应 checkKeyStatus:")
        }
        note("===== 结束 =====")
    }

    // MARK: - 第二方案：官方通道

    /// 厂商 SDK 自己算出来的配对码。`nil` 表示还没算出来。
    @Published public private(set) var officialPairCode: String?
    /// SDK 自己报的配对状态（`pairStatus`，含义未公开，原样展示）。
    @Published public private(set) var officialPairStatus: String = ""
    /// 官方通道的阶段性结论，UI 直接显示。
    @Published public private(set) var officialNote: String = ""
    private var officialTimer: Timer?
    private var lastOfficialCode: String = ""

    /// 用官方那套握手连一次车，并把 SDK 算出来的配对码显示到界面上。
    ///
    /// 为什么要留这条路：自研 FFF0 链路在 GATT 权限上要求加密，iOS 一访问就发起
    /// 系统配对，而系统框要的那个码我们只能靠广播推。官方 SDK 走的不是 FFF0 ——
    /// 它在**扫描阶段**就开始收车端的配对码广播（`startReceivePairCodeAdvertisement`），
    /// 拿到码之后用应用层协议把配对做成。
    ///
    /// 更关键的一点：BLE 绑定（LTK）属于**设备**，不属于某个 App。只要 SDK 这次
    /// 把车端的配对做成，iOS 会把这条 LTK 存进系统，之后自研链路连同一台车就能
    /// 直接加密通信，不必再弹框、再输码。
    public func runOfficialPairPath(vin: String, bleIdSuffix: String = "") async {
        guard KeyAccessGate.unlocked(vin: vin) else {
            officialNote = "请先完成本机与当前车辆的钥匙授权。"
            return
        }
        guard !busy else { return }
        if SelfKeyChannel.shared.daemonRunning {
            SelfKeyChannel.shared.stopDaemon(releaseToSdk: true)
            note("· 先停掉自研常驻，把蓝牙链路让出来")
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
        Self.installCrashGuard()
        officialPairCode = nil
        officialPairStatus = ""
        lastOfficialCode = ""
        officialNote = "正在初始化官方通道…"

        await loadAndInitialize()

        guard let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            officialNote = "官方模块没加载起来"
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        self.kit = kit

        // 先看清 SDK 到底暴露了哪些配对相关能力，避免盲调把进程打崩。
        for name in ["startReceivePairCodeAdvertisement", "pairCode", "pairStatus",
                     "isPairedWithVin:", "resetPairCodeAndPairedStatus", "writePairCodeToBle:"] {
            let sel = NSSelectorFromString(name)
            note((kit.responds(to: sel) ? "· 有 " : "· 没有 ") + name
                 + "（参数 \(Self.argCount(kit, name))）")
        }

        if kit.responds(to: NSSelectorFromString("resetPairCodeAndPairedStatus")) {
            Self.callVoid(kit, "resetPairCodeAndPairedStatus")
        }
        // 只调无参版本；带参的（可能要传一个 BOOL 或 delegate）不冒险。
        if kit.responds(to: NSSelectorFromString("startReceivePairCodeAdvertisement")),
           Self.argCount(kit, "startReceivePairCodeAdvertisement") == 0 {
            Self.callVoid(kit, "startReceivePairCodeAdvertisement")
            note("✓ 已让 SDK 开始从广播收配对码")
        }
        startOfficialWatch()
        officialNote = "正在连车，码一出来就显示在顶部"

        // 连之前自己扫 3 秒广播，把这次的 passkey 算出来摆到界面上。
        // SDK 的 `pairCode` 在 VCKPeripheral 上，我们读不到；可一旦系统配对框
        // 弹出来，用户必须有数字可填。这一步不碰 SDK，只收广播。
        let snapshot: ([PairCode.Candidate], String, Data) = await withCheckedContinuation { cont in
            var done = false
            BroadcastSniffer.shared.probe(seconds: 3) { list, hex, raw, _ in
                guard !done else { return }
                done = true
                cont.resume(returning: (list, hex, raw))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                guard !done else { return }
                done = true
                cont.resume(returning: ([], "", Data()))
            }
        }
        if let primary = snapshot.0.first {
            let nonce = PairCode.nonce(in: snapshot.2)
            SelfKeyChannel.shared.adoptAdvertisedCode(primary.text, nonce: nonce)
            note("① 这次广播算出的配对码 \(primary.text)（新鲜数 \(nonce)）—— 系统弹框就输它")
        } else {
            note("① 3 秒内没抓到本车广播，码只能等 SDK 自己算")
        }

        await connectVehicle(vin: vin, bleIdSuffix: bleIdSuffix, autoMode: false)
    }

    /// 只取码、不连车：让 SDK 开始收配对码广播，同时我们自己抓同一条广播，
    /// 把「SDK 算出来的码」和「按反汇编还原的四个候选」摆在一起对表。
    ///
    /// 存在的理由：自研链路一直卡在「会话建完车端就不说话」，而现象指向配对没做成。
    /// 配对没做成只有两种可能——码不对，或者码根本没写回去。这个对表用来一次性
    /// 排掉第一种：SDK 的 `pairCode` 就是官方真值，它等于哪个候选，就是那个候选。
    /// 全程只扫不收，不占用链路、不弹系统框。
    public func runPairCodeProbe() async {
        guard let vin = DKProfileStore.active?.vin, KeyAccessGate.unlocked(vin: vin) else {
            officialNote = "请先完成本机与当前车辆的钥匙授权。"
            return
        }
        officialPairCode = nil
        lastOfficialCode = ""
        officialNote = "正在扫广播（8 秒，不连车、不加载 SDK）…"
        note("→ 只取码对表：纯广播，不初始化 SDK")

        // 这一步刻意**不碰 SDK**。
        //
        // 上一版是先 loadAndInitialize（dlopen + initWithConfiguration + initSecondStep），
        // 再调 resetPairCodeAndPairedStatus / startReceivePairCodeAdvertisement —— 那三个
        // selector 全在 VCKBleAdapter 上，IngeekDigitalKeyKit 并没有（反汇编确认）；
        // 在真机上点了就闪退。对表这件事根本不需要 SDK：广播我们自己能收，码我们自己能算。
        // SDK 只在「用官方通道连一次」里加载，那边有完整的前置状态。

        // 必须是同一时刻的广播：新鲜数一换，四个候选全变，拿几分钟前的缓存去对没有意义。
        // 加一条 12 秒兜底：采样器万一没回调，界面也不能永远停在「对表中」。
        let snapshot: ([PairCode.Candidate], String, Data, [Data]) = await withCheckedContinuation { cont in
            var done = false
            BroadcastSniffer.shared.probe(seconds: 8) { list, hex, raw, all in
                guard !done else { return }
                done = true
                cont.resume(returning: (list, hex, raw, all))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                guard !done else { return }
                done = true
                cont.resume(returning: ([], "", Data(), []))
            }
        }

        // SDK 这一列只在本次启动已经初始化过时才读；没初始化就明说，绝不在这里偷偷 init。
        var official = ""
        var sdkLine = "（本次启动没加载 SDK，这一列空着）"
        if let kit, kit.responds(to: NSSelectorFromString("pairCode")) {
            if let text = Self.textOf(Self.callObject(kit, "pairCode")), !text.isEmpty {
                official = text
                officialPairCode = text
                sdkLine = text
            } else {
                sdkLine = "（SDK 已加载，但 pairCode 还是空）"
            }
        }

        var lines: [String] = []
        lines.append("=== 配对码对表 ===")
        lines.append("广播原文 \(snapshot.1.isEmpty ? "（没抓到）" : snapshot.1)")
        if !snapshot.2.isEmpty {
            lines.append("新鲜数 \(PairCode.nonce(in: snapshot.2))")
        }
        lines.append("SDK 的码 \(sdkLine)")

        // 把这一轮收到的每一种报文都列出来。车端会同时发「空包」和「带新鲜数包」，
        // 只看选中的那一条会误导人——上一版就是挑了空包，新鲜数打出 `59 07 00 00`。
        if snapshot.3.count > 1 {
            lines.append("—— 收到的 \(snapshot.3.count) 种报文 ——")
            for (i, one) in snapshot.3.enumerated() {
                let mark = one == snapshot.2 ? "★选中" : "     "
                lines.append("\(mark) 包\(i) \(one.count)B 非零\(BroadcastSniffer.weight(one))个  \(one.map { String(format: "%02x", $0) }.joined(separator: " "))")
                let list = PairCode.candidates(in: one)
                if !list.isEmpty {
                    lines.append("        候选 \(list.map { $0.text }.joined(separator: " / "))")
                }
            }
        }

        if snapshot.0.isEmpty {
            lines.append("我们没算出候选（广播太短或没抓到本车）")
            lines.append("结论：这次没抓到本车广播 —— 走近一点、车别锁死，再点一次")
        } else {
            lines.append("—— 用「★选中」那条算出来的候选 ——")
            for (i, c) in snapshot.0.enumerated() {
                let hit = (!official.isEmpty && official == c.text) ? "   ← 命中" : ""
                lines.append("候选\(i) \(c.label) = \(c.text)\(hit)")
            }
            if official.isEmpty {
                lines.append("结论：先拿候选0 去试写。车端回了「配对完成 81」就是它；回「20 配对没通过」就换候选1/2/3")
            } else if let hit = snapshot.0.first(where: { $0.text == official }) {
                lines.append("结论：官方码 = 候选「\(hit.label)」，我们自己算得出来，码不是问题")
            } else {
                lines.append("结论：官方码在四个候选之外 —— 取法/分支要按这组字节重新对着改")
            }
        }
        let text = lines.joined(separator: "\n")
        officialNote = text
        note(text)
    }

    /// 每 0.4 秒读一次 SDK 的 `pairCode`。它没有公开回调通道，
    /// 而 `setPairCallback:` 的 block 签名未知，硬塞容易崩，轮询属性最稳。
    private func startOfficialWatch() {
        officialTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            guard let self, let kit = self.kit else { return }
            if kit.responds(to: NSSelectorFromString("pairCode")) {
                let raw = Self.callObject(kit, "pairCode")
                if let text = Self.textOf(raw), !text.isEmpty, text != self.lastOfficialCode {
                    self.lastOfficialCode = text
                    self.officialPairCode = text
                    self.note("★ 官方通道算出配对码 \(text)")
                }
            }
            if kit.responds(to: NSSelectorFromString("pairStatus")) {
                let raw = Self.callObject(kit, "pairStatus")
                if let text = Self.textOf(raw), !text.isEmpty {
                    self.officialPairStatus = text
                }
            }
        }
        timer.tolerance = 0.1
        officialTimer = timer
    }

    public func stopOfficialWatch() {
        officialTimer?.invalidate()
        officialTimer = nil
    }

    /// ObjC 方法的参数个数，用来判断某个 selector 能不能无参调用。
    static func argCount(_ receiver: NSObject, _ name: String) -> Int {
        guard let m = class_getInstanceMethod(type(of: receiver), NSSelectorFromString(name)) else { return -1 }
        return max(0, Int(method_getNumberOfArguments(m)) - 2)
    }

    /// 把反射拿到的返回值转成可读文本：NSString / NSNumber / 数字都吃得下。
    static func textOf(_ value: AnyObject?) -> String? {
        switch value {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        case let d as Data: return d.map { String(format: "%02x", $0) }.joined()
        case .none: return nil
        default: return String(describing: value!)
        }
    }

    /// 尝试用 SDK 自己的协议连车（真实 BLE 握手）。
    ///
    /// 与之前手写协议的区别：这次用的是官方那套握手 + 校准数据，
    /// 材料、bleId、会话密钥全由 SDK 自己组。只连不改任何状态，不消耗领料配额。
    public func connectVehicle(vin: String, bleIdSuffix: String = "", autoMode: Bool = false) async {
        guard KeyAccessGate.unlocked(vin: vin) else {
            note("请先完成本机与当前车辆的钥匙授权。")
            return
        }
        if SelfKeyChannel.shared.daemonRunning {
            note("✗ 自研常驻正持有蓝牙链路，这次 SDK 连车已跳过（先关「后台常驻」再试）")
            return
        }
        guard !busy else { return }
        busy = true
        steps = []
        // 冷启动直接点按钮时配置可能还没换到。先在门外确认一次，
        // 拿不到（严格模式）就不要往下走 —— 广播名拼不出来，连也是超时。
        if DKProfileStore.active?.vin != vin {
            note("· 换取钥匙配置…")
            let ok = await DKProfileStore.ensure(vin: vin)
            if !ok && DKProfileStore.strictMode {
                note("✗ 没有可用钥匙配置，终止连接（严格模式）")
                busy = false
                return
            }
        }
        // 握手期间把常驻扫描让出来：SDK 自己也要扫，两路同时扫会互相拖慢，
        // 实测同一台车被两个 central 抢着扫时 connect 阶段能多花一两秒。
        NearbyKeeper.shared.pause()
        // 后台被 BLE 事件叫醒时，系统只给几秒执行时间；握手要 2–5 秒，
        // 不申请的话很容易走到一半被挂起。这个 API 在后台事件里通常能给到 30 秒。
        let bgTask = UIApplication.shared.beginBackgroundTask(withName: "dk-connect")
        defer {
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
            NearbyKeeper.shared.resume()
            busy = false
        }

        note(autoMode ? "===== 自动连接（BLE）VIN 尾号 \(vin.suffix(4)) ====="
                     : "===== 连接车辆（BLE）VIN 尾号 \(vin.suffix(4)) =====")
        Self.installCrashGuard()

        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        // bootstrap 会重建 IngeekConfiguration、重跑 initSecureKeyWithConfiguration:，
        // 自动循环每几秒来一次的话，等于反复把刚建立的会话推倒重来。
        // SDK 进程内只需要初始化一次，之后复用即可。
        if autoMode && Self.bootstrapDone {
            note("· 自动模式：SDK 已初始化过，跳过 bootstrap（避免把会话推倒重来）")
        } else {
            guard await bootstrap(kit: kit) != nil else {
                note("✗ 初始化未完成，连接中止")
                return
            }
            Self.bootstrapDone = true
        }
        guard let vehicle = Self.makeVehicleProperty(vin: vin) else {
            note("✗ 构造车辆对象失败")
            return
        }

        // 配置 bundle 缺失，FeatureManager 全是默认空值，先补已知的几个。
        Self.retainForever(vehicle)
        Self.configureFeatureManager(protocolVersion: 1)
        Self.dumpFeatureManager()
        // 录 SDK 的匹配判断与连接动作，用来区分「没匹配上」还是「匹配上了没连」。
        // Self.installRuntimeHooks() // 闪退排查：先关钩子

        // 先量信号。SDK 的「未搜索到车辆 / Scanning timeout」有两种可能：
        // 名字没匹配上，或者离车太远被信号过滤。日志里带上 RSSI 才能区分。
        let signals = autoMode ? [] : await Self.probeSignal(seconds: 4)
        if !autoMode && signals.isEmpty {
            // 自动模式下这里本来就不探测（上面 call 已经判过近场），
            // 之前无条件打这句，日志里每次自动连接都多一行「没扫到」，纯属误导。
            note("· 信号探测：4 秒内没有扫到任何 CHR 设备（不在车边，或车已休眠）")
        } else if !signals.isEmpty {
            for item in signals.prefix(6) {
                note("· 信号 \(item.0)  \(item.1) dBm")
            }
            if let mine = signals.first(where: { $0.0 == IngeekVendorConstants.bleFullName }) {
                let advice = mine.1 > -70 ? "够近，可以连" : "偏弱，建议贴着车门再试"
                note("· 本车 \(IngeekVendorConstants.bleFullName)：\(mine.1) dBm（\(advice)）")
            } else {
                note("· 没扫到本车 \(IngeekVendorConstants.bleFullName)，这次连接大概率会超时")
            }
        }

        // bleId 是车端广播名去掉 CHR 前缀的那 12 位十六进制。
        //
        // 之前这里用 checkBleId: 的返回值回填，而它在拿不到 vin→ble 映射时会直接
        // 把 vin 返回（日志：connectToVehicle with no existing local digital key）。
        // 于是 SDK 算出的期望广播名成了 "CHR"+vin，和车实际广播的
        // "CHR"+12 位后缀 永远对不上——扫到了、但一个都不连。
        //
        // 只试一种形式。SDK 的扫描窗口是 20 秒（日志实测 21.008s 才报 408），
        // 上一版 10 秒就断开去换第二种写法，等于每次都把窗口砸在中途：
        // 第二次请求刚发出去，第一次的 timeout 才到，读数全废。
        let raw = bleIdSuffix.isEmpty ? IngeekVendorConstants.bleNameSuffix : bleIdSuffix
        // 空串必须挡住：否则 bleId 为空、期望名退化成裸的 "CHR"，
        // 会把附近任何 CHR 设备都当成本车去连，比连不上更糟。
        guard !raw.replacingOccurrences(of: "CHR", with: "").isEmpty else {
            note("✗ 没有可用的广播名（配置未就绪），本次连接取消")
            if autoMode { linkState = .searching }
            busy = false
            return
        }
        let bleId = raw.hasPrefix("CHR") ? String(raw.dropFirst(3)) : raw
        vehicle.setValue(bleId, forKey: "bleId")
        note("· bleId=\(bleId) → 期望广播名 CHR\(bleId)")
        if let policy = vehicle.value(forKey: "secureKeyPolicy") {
            note("· secureKeyPolicy 读回 = \(policy)（必须为 1，否则车端只给轻量认证）")
        } else {
            note("✗ secureKeyPolicy 没读回来，字段可能没设上")
        }
        note("· 连接前状态：\(Self.connectionText(vin: vin, kit: kit))")
        var started = false
        let startedAt = Date()
        for (index, version) in [1, 0].enumerated() {
            if index > 0 {
                // 上一次必须彻底超时（日志实测 21.008 秒）才会有干净窗口。
                // 上一版 10 秒就插手，第二次请求刚发出、第一次的 timeout 才到，读数全废。
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                Self.configureFeatureManager(protocolVersion: version)
                note("· 上一轮没连上，改用 GATT 版本 \(version) 再试一次")
            }
            Self.configureBlePeripheral()
            note("· 连接前状态：\(Self.connectionText(vin: vin, kit: kit))")
            Self.callVoid(kit, "connectVehicleWithProperty:", vehicle)
            note("→ connectVehicleWithProperty: 已发起（GATT \(version)，SDK 自己要扫 20 秒，期间别离开本页）")

            for round in 1...16 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                let text = Self.connectionText(vin: vin, kit: kit)
                note("· \(round * 2)s 状态：\(text)")
                // SDK 的状态字段不代表 BLE 链路是否建立，握手成功要看它自己的日志。
                // 一旦握手成功就收手，别再发第二轮 GATT 0 去打断刚建立的会话。
                if Self.sdkHandshakeSucceeded(since: startedAt) {
                    started = true
                    note("✓ SDK 日志确认握手成功（GATT 版本 \(version)，\(round * 2)s）")
                    break
                }
                // 车端状态帧只在链路真的通了才会推，比 SDK 那几个状态字段可靠。
                if Self.latestVehicleStatusWord() != nil {
                    started = true
                    note("✓ 已收到车端状态帧，链路通了（GATT 版本 \(version)，\(round * 2)s）")
                    break
                }
                if Self.looksConnected(text) {
                    started = true
                    note("✓ 已进入连接流程（GATT 版本 \(version)）")
                    break
                }
            }
            if started { break }
        }
        if !started {
            note("· GATT 1 和 0 两个版本都没进入连接流程（扫到了但不连）")
            // 自动循环下一轮会重试；主页标志停留在「找车」而不是假装已连。
            if autoMode { linkState = .searching }
        } else if autoMode {
            // 自动模式不复现「240 秒盯梢」——会话的存续交给上层的自动循环，
            // 这里只补一次成功那次才有的「握手后 2 秒补参数」，然后就返回。
            linkState = .linked
            // 连上了就把「刚断过」的标记清掉，否则接下来 5 秒循环还当成链路不稳、反复探测。
            Self.lastDisconnectAt = nil
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            Self.configureBlePeripheral()
            Self.callVoid(kit, "updateVehicleProperty:", vehicle)
            // SDK 的 vehicleDictionary 不保证强引用，函数返回后局部变量一释放就踩野指针。
            Self.retainForever(vehicle)
            note("↻ 已补一次 BLE 参数 + updateVehicleProperty:（握手后 2s），会话交给自动循环保持")
        } else {
            await holdSession(kit: kit, vehicle: vehicle)
        }
        // 我们读的 vehicleConnectionStatus 不一定跟 SDK 内部真实连接同步，
        // 所以收尾时把 SDK 自己日志里的结论一并摘出来，避免「其实连上了却判成没连」。
        Self.appendSdkLogDigest()
        note("===== 结束 =====")
    }

    // MARK: - 自动连接（走近即连）

    /// 官方 App 的钥匙体验是「人走到车边，车就认你」，靠的不是发解锁指令，
    /// 而是**手机和车端的认证会话一直存在**：会话在 = 钥匙在场 = 后备箱、车门、启动全都放行。
    /// 我们这边缺的就是这一步 —— 之前每次都要手动点「连接车辆」。
    ///
    /// 这个循环做的正是「自动点那一下」：
    ///   1. 会话还活着（SDK 每 10 秒往自己的日志里写一行，看文件 mtime 就知道）→ 什么都不做；
    ///   2. 会话没了 → 轻量扫一下信号，本车 RSSI ≥ -82 dBm 才算「在车边」；
    ///   3. 在车边就自动 `connectVehicleWithProperty:`，握手成功后车端立刻认钥匙。
    ///
    /// 为什么用 mtime 而不是帧计数：SDK 只在每个会话第一帧打状态字，
    /// 之后的心跳帧不落日志；而它每 10 秒那条 `Vehicle status length error`
    /// 恰好证明「帧还在来」。比任何我们自己猜的状态字段都可靠。
    private nonisolated(unsafe) static var bootstrapDone = false
    private nonisolated(unsafe) static var autoTask: Task<Void, Never>?
    private nonisolated(unsafe) static var autoEnabled = false
    /// 自动循环记住的 VIN / bleId 后缀。后台广播直达时要用（那时拿不到 UI 状态）。
    private nonisolated(unsafe) static var autoVIN: String?
    private nonisolated(unsafe) static var autoBleSuffix: String = ""
    /// 强持有 bridge：页面被销毁时自动连接不能跟着停。
    private nonisolated(unsafe) static var autoBridge: IngeekVendorBridge?

    public var autoConnecting: Bool { Self.autoTask != nil }

    public func startAutoConnect(vin: String, bleIdSuffix: String = "") {
        guard KeyAccessGate.unlocked(vin: vin) else {
            note("未完成本机授权，自动连接不启动。")
            return
        }
        // 自研常驻在跑时，车端只认一条链路，SDK 再起一份只会互相踢。
        // 这一层是硬闸，不管从哪个入口（页面开关、近场唤醒、冷启动恢复）进来的都挡掉。
        if SelfKeyChannel.shared.daemonRunning {
            note("✗ 自研常驻正持有蓝牙链路，SDK 自动连接不启动。要改用 SDK 请先在「自研钥匙」里关掉后台常驻")
            return
        }
        guard Self.autoTask == nil else {
            note("· 自动连接已在运行")
            return
        }
        guard vin.count >= 10 else {
            note("✗ VIN 不完整，自动连接不启动")
            return
        }
        Self.autoEnabled = true
        Self.autoBridge = self
        Self.autoVIN = vin
        Self.autoBleSuffix = bleIdSuffix
        linkState = .searching
        // 记一份 VIN 到磁盘：App 被系统回收后，下一次 BLE 广播把进程拉起来时，
        // didFinishLaunching 拿不到车辆列表（还在加载），只能靠这份缓存先连上。
        UserDefaults.standard.set(vin, forKey: "dkLastVIN")
        note("===== 自动连接已开启 =====")
        note("· 规则：会话失效 → 量信号 → 本车 ≥ \(IngeekVendorConstants.rssiThreshold) dBm 连续两次就自动握手（不用再点按钮）")
        // 常驻近场扫描：这是「锁屏揣兜里走到车边也能连上」的唯一办法。
        // App 进后台后 Task.sleep 会被系统冻住，只有 BLE 事件能把它叫回来；
        // NearbyKeeper 一直挂着扫描，才能在收到广播的那一刻 +1 wakeSeq。
        NearbyKeeper.shared.onNearby = { name, rssi in
            guard name == IngeekVendorConstants.bleFullName else { return }
            Self.wakeSeq &+= 1
            Self.appendTrace("· 近场广播 \(rssi) dBm → 叫醒自动循环")
            // 后台被系统冻住时，autoLoop 的 Task 不一定马上被调度；
            // 广播回调本身是「系统给的执行窗口」，在窗口里直接发起握手才来得及。
            // 这里做三重幂等：会话还活着不动、正在连不动、关了自动连接不动。
            Task { @MainActor in
                guard Self.autoEnabled, !Self.shared.busy else { return }
                if Self.sessionIsAlive(),
                   (Self.lastDisconnectAt.map { Date().timeIntervalSince($0) >= 5 } ?? true) {
                    return
                }
                guard let vin = Self.autoVIN, vin.count >= 10 else { return }
                Self.appendTrace("· 后台近场直达：直接发起握手（不等循环）")
                await Self.shared.connectVehicle(
                    vin: vin,
                    bleIdSuffix: Self.autoBleSuffix,
                    autoMode: true
                )
            }
        }
        NearbyKeeper.shared.start()
        Self.autoTask = Task { [weak self] in
            // 先换配置再进循环：bleSuffix 现在只存在于服务端，
            // 没拿到之前广播名拼不出来，扫也是白扫。
            await Self.prepareProfile(vin: vin, bridge: self)
            await Self.autoLoop(bridge: self, vin: vin, bleIdSuffix: bleIdSuffix)
        }
    }

    /// 检查当前车辆的本地配置。
    private static func prepareProfile(vin: String, bridge: IngeekVendorBridge?) async {
        let ok = await DKProfileStore.ensure(vin: vin)
        if ok {
            let name = IngeekVendorConstants.bleFullName
            bridge?.note("· 钥匙配置已就绪，本车广播名 \(name)")
        } else {
            let why = DKProfileStore.lastFailure ?? "未知原因"
            bridge?.note("⚠️ 钥匙配置不可用（\(why)）")
            if DKProfileStore.strictMode {
                bridge?.note("· 缺少本地配置，不尝试连接。")
            }
        }
    }

    /// 登录态里的 token。服务端靠它判断这个账号对该 VIN 有没有钥匙授权。
    nonisolated static func currentAccessToken() -> String? {
        guard let session = CherySessionBridge.loadActive() else { return nil }
        if !session.accessToken.isEmpty { return session.accessToken }
        if !session.sdkToken.isEmpty { return session.sdkToken }
        return nil
    }

    /// 诊断开关：抓包钩子（默认关）与链路接管（默认关）。
    static let trafficTapKey = "dkTrafficTap"
    static let takeOverLinkKey = "dkTakeOverLink"

    /// 自研通道专用：把链路从 SDK 手里抢过来。
    ///
    /// 只在本次会话有效，不做持久化——否则用户重启 App 后 SDK 的重连仍是被关的，
    /// 钥匙就再也连不上车了。
    public func takeOverLink() {
        Self.disableSdkAutoReconnect()
        // 只关「自动重连」不够：NearbyKeeper 还挂着一个独立的 CBCentralManager 在扫广播，
        // 它会在车边不断叫醒 SDK 去握手，跟我们抢同一条链路。接管时一并停掉。
        NearbyKeeper.shared.stop()
        if Self.autoTask != nil {
            Self.autoTask?.cancel()
            Self.autoTask = nil
            Self.autoEnabled = false
            Self.appendTrace("· 自研接管：已停掉 SDK 自动连接循环与近场扫描")
        }
    }

    /// 自研通道跑完把链路还给 SDK，恢复靠近自动重连。
    public func releaseLink() {
        Self.sdkAutoReconnectDisabled = false
        guard let options = Self.findCentralManagerOptions() else { return }
        Self.setBool(options, "setAutoReconnectAfterDisconnect:", true)
        Self.appendTrace("· 自研通道结束：SDK 自动重连已恢复")
    }

    public func stopAutoConnect() {
        guard Self.autoTask != nil else {
            linkState = .off
            linkRSSI = nil
            return
        }
        Self.autoEnabled = false
        Self.autoTask?.cancel()
        Self.autoTask = nil
        Self.autoBridge = nil
        Self.autoVIN = nil
        NearbyKeeper.shared.onNearby = nil
        NearbyKeeper.shared.stop()
        linkState = .off
        linkRSSI = nil
        note("===== 自动连接已关闭 =====")
    }

    private static func autoLoop(bridge: IngeekVendorBridge?, vin: String, bleIdSuffix: String) async {
        var idleTicks = 0
        var nearHits = 0            // 连续达标次数，用来防抖
        var backoff: Double = 5     // 扫不到时的退避时长，最贵 20 秒，省电
        let target = IngeekVendorConstants.bleFullName
        while autoEnabled && !Task.isCancelled {
            let seq = wakeSeq
            // 刚断的链路算「会话没了」，哪怕 SDK 日志还在 25 秒窗口里也不能当成活着。
            let justDropped = lastDisconnectAt.map { Date().timeIntervalSince($0) < 5 } ?? false
            // ① 会话还活着就不打扰。判据要求「本次进程亲手收到过帧」，见 sessionIsAlive()。
            if !justDropped, sessionIsAlive() {
                idleTicks = 0
                nearHits = 0
                backoff = 5
                bridge?.linkState = .linked
                // 原来是死睡 4 秒：链路断开后最多要等 4 秒才发现，再叠上 25 秒 mtime 判定，
                // 空窗最长能到半分钟。改成分片睡，断链那一刻立刻醒。
                _ = await snooze(seconds: 4, seq: seq)
                continue
            }
            // ② 用户正在手动操作时让路，避免两路同时扫蓝牙打架。
            if let b = bridge, b.busy {
                _ = await snooze(seconds: 2, seq: seq)
                continue
            }
            // ③ 量信号。优先用常驻扫描的缓存：NearbyKeeper 一直在后台扫，
            //    直接读它最近 5 秒的结果，不用再开一路 central 抢带宽、也快得多。
            bridge?.linkState = .searching
            var mine: (String, Int)?
            if let cached = NearbyKeeper.shared.rssi(name: target) {
                mine = (target, cached)
            } else {
                // 缓存没有（刚启动 / 不在广播里）才现场扫。
                // 刚断开说明人就在车边，1 秒足够；平常从远处回来需要 2 秒。
                let signals = await probeSignal(seconds: justDropped ? 1 : 2)
                mine = signals.first { $0.0 == target }
            }
            bridge?.linkRSSI = mine?.1
            guard let mine, mine.1 >= IngeekVendorConstants.rssiThreshold else {
                nearHits = 0
                idleTicks += 1
                if idleTicks % 3 == 1 {
                    let what = mine.map { "\($0.1) dBm（太远）" } ?? "没扫到"
                    bridge?.note("AUTO 不在近场：\(what)，继续等（下次 \(Int(backoff))s 后）")
                }
                _ = await snooze(seconds: backoff, seq: seq)
                // 一直扫不到说明人不在附近，退避拉长，别每 5 秒醒一次白耗电；
                // 一旦近场广播来了，wakeSeq 会把 snooze 提前叫醒，不会漏。
                backoff = min(backoff * 2, 20)
                continue
            }
            idleTicks = 0
            backoff = 5
            // ④ 防抖：连着两次达标才连。电梯口、楼道里常有一个边缘包飘到 -75，
            //    连上去 2 秒就断，反而来回折腾车端。
            nearHits += 1
            if nearHits < 2 {
                _ = await snooze(seconds: 1.5, seq: seq)
                continue
            }
            nearHits = 0
            bridge?.linkState = .connecting
            if justDropped {
                bridge?.note("AUTO 链路刚断（\(mine.1) dBm）→ 立即重连，不等 SDK 自己那 60 秒")
            } else {
                bridge?.note("AUTO 近场 \(mine.1) dBm → 自动握手")
            }
            await bridge?.connectVehicle(vin: vin, bleIdSuffix: bleIdSuffix, autoMode: true)
            _ = await snooze(seconds: 3, seq: seq)
        }
        bridge?.note("· 自动连接循环已退出")
        if !autoEnabled { bridge?.linkState = .off }
    }

    /// 分片睡眠：睡满 `seconds`，或者被 `wakeSeq`（断链 / 近场广播）提前叫醒。
    ///
    /// 返回 true 表示被叫醒，调用方可以直接进入下一轮判断。
    /// 每片 200ms —— 对 BLE 重连来说够快，又不至于空转烧 CPU。
    private static func snooze(seconds: Double, seq: Int) async -> Bool {
        let slice = 0.2
        var left = seconds
        while left > 0 {
            if Task.isCancelled || !autoEnabled { return false }
            if wakeSeq != seq { return true }
            try? await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
            left -= slice
        }
        return false
    }

    /// SDK 原生日志多久没更新了。会话活着时它每 10 秒写一行，所以这个值一直在 0–10 秒。
    private static func sdkLogAge() -> TimeInterval? {
        guard let url = latestSdkLogFile() else { return nil }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mtime = attrs[.modificationDate] as? Date else { return nil }
        return Date().timeIntervalSince(mtime)
    }

    /// 本次进程启动时刻。用来区分「这个会话是我连的」和「上一个进程留下的旧日志」。
    private nonisolated(unsafe) static let processStart = Date()

    /// 「会话还活着吗」——自动循环和近场直达共用这一个判据。
    ///
    /// 12-03 14:14 那次「走到车边没解锁」，根因就在这里：崩溃循环里 SDK 一直在写日志，
    /// 刚重启的进程读到 mtime 只有 1 秒，就判定「会话活着」，于是永远不发起握手。
    /// 但那个会话是上一个进程的、早就随进程一起没了。表现就是：广播一直在报，
    /// 循环却什么都不做，人站在车边车门不开。
    ///
    /// 现在两条件都要求「属于本次进程」：
    ///   ① 本进程的 `didReceiveData` 钩子真的收到过帧（12 秒内，心跳是 10 秒一条）；
    ///   ② 钩子没挂上时退回日志 mtime，但 mtime 必须在本次进程启动之后。
    private static func sessionIsAlive() -> Bool {
        if statusFrameHooked {
            guard let last = lastFrameAt, last > processStart else { return false }
            return Date().timeIntervalSince(last) < 12
        }
        guard let age = sdkLogAge(), age < 25 else { return false }
        guard let url = latestSdkLogFile(),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mtime = attrs[.modificationDate] as? Date else { return false }
        return mtime > processStart
    }

    /// 主动断开会话，用来测试「不动脚也能落锁」。
    ///
    /// 车端锁车的判据不是「你走了多远」，而是**钥匙会话消失**：
    /// 车端一旦收不到手机的认证链路，会按自己的超时（通常十几秒到一分钟）判断钥匙离开并落锁。
    /// 走远只是让链路自然断掉的一种方式，不是唯一方式。所以这里是直接让 SDK 断开。
    ///
    /// 难点在于 SDK 默认会**自动重连**（`VCKCentralManagerOptions.autoReconnectAfterDisconnect`）。
    /// 如果断了立刻连回来，车端看到钥匙还在，就不会锁。所以断开后要继续盯着：
    /// 帧停了 = 真断；又出现 `Handshake session passed` = 它自己连回来了，这次测试作废。
    public func disconnectSession(vin: String) async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        note("===== 主动断开会话 VIN 尾号 \(vin.suffix(4)) =====")
        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        guard let vehicle = Self.makeVehicleProperty(vin: vin) else {
            note("✗ 构造车辆对象失败")
            return
        }

        let before = Self.frameCount
        let startedAt = Date()
        let ageBefore = Self.sdkLogAge().map { String(Int($0)) } ?? "?"
        note("· 断开前累计收到 \(before) 帧，SDK 日志 \(ageBefore) 秒前还在写")

        // `-[IngeekDigitalKeyKit(ConnectVehicle) disconnectVehicleInitiatively:error:]`
        // 反汇编 0x1b42f8：先 `[arg2 vin]` 取车牌，空则直接返回，再在内部走 delegate 回调。
        // 第二个参数是 NSError**，传 NULL 即可。
        var called = false
        if kit.responds(to: NSSelectorFromString("disconnectVehicleInitiatively:error:")) {
            _ = kit.perform(NSSelectorFromString("disconnectVehicleInitiatively:error:"), with: vehicle, with: nil)
            called = true
            note("✓ 已调用 disconnectVehicleInitiatively:error:")
        }
        if !called, kit.responds(to: NSSelectorFromString("disconnectVehicle:")) {
            _ = kit.perform(NSSelectorFromString("disconnectVehicle:"), with: vin as NSString)
            called = true
            note("✓ 已调用 disconnectVehicle:（回退）")
        }
        if !called { note("✗ 没有可用的断开接口") }

        // 判据换成「SDK 日志多久没更新」：车端每 10 秒一帧、SDK 每帧写一行日志。
        // 帧计数只在 didReceiveData:error: 被调到才有意义，日志时间戳不会骗人。
        note("· 盯着 90 秒：SDK 日志超过 25 秒没动静 = 会话真断了")
        var silentTicks = 0
        for tick in 1...45 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let age = Self.sdkLogAge() ?? 999
            if age < 25 {
                silentTicks = 0
                if tick % 5 == 0 { note("· \(tick * 2)s 日志 \(Int(age)) 秒前还在写，会话仍然活着") }
                continue
            }
            silentTicks += 1
            if silentTicks >= 5 {
                note("✓ SDK 日志已 25 秒没更新，会话真的断了——现在看车是否落锁（车灯闪 / 后视镜收）")
                linkState = Self.autoEnabled ? .searching : .off
                break
            }
        }

        if Self.sdkHandshakeSucceeded(since: startedAt) {
            note("⚠ 断开后又出现 Handshake session passed：SDK 自动重连了，车端会认为钥匙还在")
            note("  → 真要落锁得关掉自动重连，或直接把 App 杀掉")
        } else {
            note("· 断开后没有新的握手记录")
        }
        let after = Self.frameCount
        note("· 本轮共收 \(after - before) 帧（断开前累计 \(before)）")
        note("  → 如果车没锁：说明车端不是按「连接存在」判断，而是按它自己的钥匙超时；")
        note("     那就得靠主动上锁指令，而不是指望断连。")
    }

    /// 握手成功之后只剩一件事：让会话活着，等车端自己响应。
    ///
    /// 一、事情的机制（16:56 / 19:33 两次成功都指向同一结论）
    ///   16:56:55.899 `Handshake session passed` → 16:57:04.002 车端状态字变 `10010411`，
    ///   这 8 秒里手机**一个字节都没往车上写**。放行是车端事件触发的（拉门 / 按启动键），
    ///   不是我们发指令换来的。所以手机这边要做的是「别断，等着」。
    ///
    /// 二、上一版读数为什么是错的（必须写下来，否则还会再错一次）
    ///   SDK 只在**每个会话的第一帧**打
    ///   `-[IngeekDigitalKeyKit handleReceiveVehicleStatus:vin:] receive vehicle status:`；
    ///   之后每 10 秒的心跳帧只走 `[BLE] Received raw data`，**不再打状态字**。
    ///   上一版靠轮询那行日志，读到的永远是第一帧的 `10010011`，
    ///   于 19:33 那次明明解锁了（车端在 19:33:52 / 19:34:50 / 19:34:54 多发了三帧），
    ///   却被判成「车端没放行」。
    ///   现在只统计 `didReceiveData:error:` 的真实帧数，并看 SDK 日志多久没更新——
    ///   会话活着时它每 10 秒必写一行，比任何状态字段都可靠。
    ///
    /// 三、保持时长
    ///   19:33 那次解锁发生在连上后约 75 秒（19:34:50），比上一版的 60 秒窗口还晚。
    ///   所以窗口拉到 240 秒，让「走到车边 → 拉门 → 上车 → 按启动」整段都覆盖得到。
    private func holdSession(kit: NSObject, vehicle: NSObject) async {
        note("· 会话保持 240 秒（手动模式的诊断窗口）")
        linkState = .linked
        let deadline = Date().addingTimeInterval(240)
        var tick = 0
        var lastCount = 0
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            tick += 1
            // 复现 16:56 那次成功时的顺序：握手已经建立**之后**才把外设参数和车辆属性
            // 补给 SDK（那次是 App 启动晚于 SDK 后台连上，正好晚 2 秒打进来）。
            if tick == 1 {
                Self.configureBlePeripheral()
                Self.callVoid(kit, "updateVehicleProperty:", vehicle)
                note("↻ 已按成功那次的顺序补一次 BLE 参数 + updateVehicleProperty:（握手后 2s）")
            }
            // 每 30 秒报一次：真实帧数 + SDK 日志多久没更新。
            // 帧数由 didReceiveData:error: 回调直接累加，不再依赖包头匹配。
            if tick % 15 == 0 {
                let age = Self.sdkLogAge().map { String(Int($0)) } ?? "?"
                if Self.frameCount == lastCount {
                    note("HEARTBEAT " + String(tick * 2) + "s frames=" + String(Self.frameCount) + " (SDK log " + age + "s ago)")
                } else {
                    note("HEARTBEAT " + String(tick * 2) + "s frames=" + String(Self.frameCount))
                }
                lastCount = Self.frameCount
                // 主页标志跟着真实会话走：本进程收到过帧才算连着。
                if Self.sessionIsAlive() {
                    linkState = .linked
                } else {
                    linkState = Self.autoEnabled ? .searching : .off
                }
            }
        }
        let age = Self.sdkLogAge().map { String(Int($0)) } ?? "?"
        note("· 240 秒结束，共 \(Self.frameCount) 帧（SDK 日志 \(age) 秒前还在写）")
        if Self.frameCount == 0 {
            note("  → 一帧都没收到：链路没建立，或 App 已退到后台被挂起")
        } else {
            note("  → 有帧 = 会话在 = 车端认这把钥匙，后备箱/车门/启动都应可用")
        }
        if !Self.autoEnabled {
            linkState = .off
            linkRSSI = nil
        }
    }

    /// `"10010411"` → 4 个字节，返回第 3 个（下标 2）。
    /// 放行与否就看这一字节：`10010411` 是 0x04，`10010011` 是 0x00。
    private static func thirdByte(_ word: String) -> UInt8 {
        let hex = Array(word)
        guard hex.count >= 6 else { return 0 }
        let pair = String(hex[4..<6])
        return UInt8(pair, radix: 16) ?? 0
    }

    /// 取 SDK 日志里最近一条 `receive vehicle status` 的第三组字节。
    /// 形如 `bytes = 0x90730204 6b0f6cdf 10010411 02000021 ...`。
    private static func latestVehicleStatusWord() -> String? {
        guard let path = latestSdkLogFile()?.path,
              let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return nil }
        let want = min(size, 60_000)
        guard (try? handle.seek(toOffset: size - want)) != nil,
              let data = try? handle.read(upToCount: Int(want)),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var found: String?
        for line in text.split(separator: "\n") where line.contains("receive vehicle status:") {
            guard let r = line.range(of: "bytes = 0x") else { continue }
            let groups = line[r.upperBound...].split(separator: " ")
            if groups.count >= 3 { found = String(groups[2]) }
        }
        return found
    }

    /// 扫几秒，拿附近 CHR 设备的信号强度。只读。
    private static func probeSignal(seconds: Double) async -> [(String, Int)] {
        await withCheckedContinuation { continuation in
            let probe = BleProbe()
            probeKeeper = probe
            probe.scan(seconds: seconds) { list in
                probeKeeper = nil
                continuation.resume(returning: list)
            }
        }
    }

    /// 探测对象必须有人持有，否则会被提前释放、回调永不触发。
    private nonisolated(unsafe) static var probeKeeper: BleProbe?

    /// 扫出附近所有 CHR 设备，按信号强度排序。
    ///
    /// 给内测者「挑自己那台车」用：每台车的广播名后缀都不一样，
    /// 站在自己车边时，列表里最强的那台就是自己的车。
    /// 扫描期间会暂停常驻扫描，避免两个 central 抢蓝牙。
    public static func scanCheryDevices(seconds: Double = 5) async -> [(name: String, rssi: Int)] {
        NearbyKeeper.shared.pause()
        defer { NearbyKeeper.shared.resume() }
        let raw = await probeSignal(seconds: seconds)
        return raw
            .filter { $0.0.uppercased().hasPrefix("CHR") }
            .map { (name: $0.0.uppercased(), rssi: $0.1) }
            .sorted { $0.rssi > $1.rssi }
    }

    /// SK 状态码里 0/1/3001 都表示「未开始 / 未连上」，其余视为已进入连接流程。
    private static func looksConnected(_ text: String) -> Bool {
        guard let range = text.range(of: "SK状态=") else { return false }
        let digits = text[range.upperBound...].prefix { $0.isNumber }
        guard let value = Int(digits) else { return false }
        return ![0, 1, 3001].contains(value)
    }

    /// 直接给 IngeekFeatureManager 单例补配置。
    ///
    /// 真机日志证明 `checkConnectToVehicle:` 读的是
    /// `[IngeekFeatureManager sharedInstance].blePeripheralPrefix`，
    /// 而不是 SK 层那个 setBlePeripheralProperty:（设了返回 1010 但仍报缺前缀）。
    /// 这些字段本该从 IngeekDK.bundle 里读，bundle 缺失所以全是空。
    private static func configureFeatureManager(protocolVersion: Int = 1) {
        guard let cls = NSClassFromString("IngeekFeatureManager"),
              let manager = callClass(cls, "sharedInstance") as? NSObject else {
            appendTrace("· 取不到 IngeekFeatureManager 单例")
            return
        }
        // 值来自云端车辆档案，与官方 App 下发的同名字段一致。
        let fields: [String: Any] = [
            "blePeripheralPrefix": "CHR",
            "bleMtuSize": 180,
            "bleNameType": 2,
            "bleLocationType": 2,
            "advertisingType": 1,
            // `-[IngeekDigitalKeyKit(EnableKey) enableVirtualkey:]` 的第一道校验就是
            // `if activationMode == 0 { 打 "Need set activetion type." 并 return }`，
            // 反汇编里是 `ldr x0,[featureManager,#0x10]; cbz x0, <报错分支>`。
            // 配置表里对应的键叫 FEATURE_ACTIVATION_MODE，云端下发不到时默认 0，
            // 所以必须手动给一个非 0 值，否则 enableVirtualkey 一个网络请求都不会发。
            //
            // 而这个值不只是「非 0 就行」——它决定了发哪个 operation。
            // 反汇编（0x18986c 起，IngeekDigitalKeyKit 内部的 enable/activate 分发）：
            //   cmp  x21, #1        → b.eq 0x189dd8   走 setActiveType:@"2" + activateVirtualkey: → op 03
            //   and  x8, x21, #~1
            //   cmp  x8,  #2        → b.eq 0x189fac   走 HttpDispatcher.enableVirtualkey:      → op 01
            //   其它值                                 直接 release 返回，什么都不发
            // 实测 activationMode=1 时日志里只有 op 03，op 01 一次都没有，与反汇编完全吻合。
            // 要「让云端发一把钥匙」，必须落在第二支，也就是 2 或 3（x & ~1 == 2）。
            "activationMode": 2,
            // 配置 bundle 缺失时这个字段是 -1，SDK 自己会打
            // "unsupport GATT version: -1"（日志 23:49:17.779）。
            // 反汇编 protocolVersion 的取值分支：值 < 2 才算合法，-2 归零。
            // 车端握手回执里写的通信版本是 1.0，所以优先填 1，失败再退到 0。
            "protocolVersion": protocolVersion
        ]
        var filled: [String] = []
        for (key, value) in fields {
            // 只往确实存在 ivar 的字段写，KVC 碰不到 ivar 会抛异常直接崩溃。
            guard class_getInstanceVariable(cls, "_" + key) != nil else { continue }
            manager.setValue(value, forKey: key)
            filled.append("\(key)=\(value)")
        }
        // activationMode 是 `q`（Int64），KVC 走 NSNumber 有时会落空，再用 setter 兜一次。
        if let setter = class_getInstanceMethod(cls, NSSelectorFromString("setActivationMode:")) {
            typealias Fn = @convention(c) (AnyObject, Selector, Int64) -> Void
            unsafeBitCast(method_getImplementation(setter), to: Fn.self)(
                manager, NSSelectorFromString("setActivationMode:"), 2)
            let readBack = (callLong(manager, cls, "activationMode", nil) ?? -1)
            appendTrace("· activationMode 直设后读回 = \(readBack)（2 = 走 op 01 云端颁发）")
        }
        appendTrace("· 补 FeatureManager：\(filled.sorted().joined(separator: " "))")
    }

    /// 把 FeatureManager 里非空的字段全打出来，看还差哪些配置。
    private static func dumpFeatureManager() {
        guard let cls = NSClassFromString("IngeekFeatureManager"),
              let manager = callClass(cls, "sharedInstance") as? NSObject else { return }
        var lines: [String] = []
        for name in propertyNames(of: cls) where !name.hasPrefix("_") {
            guard let value = manager.value(forKey: name) else { continue }
            let text = clamp(describe(value), 60)
            if text.isEmpty || text == "0" { continue }
            lines.append("\(name)=\(text)")
        }
        appendTrace("· FeatureManager 现有：\(clamp(lines.joined(separator: " "), 900))")
    }

    /// 把 `enableVirtualkey:` 内部的每一道校验先读一遍。
    ///
    /// 反汇编（`-[IngeekDigitalKeyKit(EnableKey) enableVirtualkey:]`）给出的校验顺序：
    /// `initialiezd` → `activationMode` → `blePeripheralPrefix` → `bleNameType` →
    /// `configuredConnectedPeripherals` → `hasNetwork` → 按 `secureKeyPolicy` 分叉到
    /// `enableDigitalKey:` / `enableDigitalKeyWithCertificate:`。
    ///
    /// SDK 一次只报第一道失败的，装一次机只能看见一个坑，所以先全部摊开打出来。
    private static func dumpEnablePreconditions(kit: NSObject) {
        var parts: [String] = []
        if let fmClass = NSClassFromString("IngeekFeatureManager"),
           let fm = callClass(fmClass, "sharedInstance") as? NSObject {
            for name in ["activationMode", "bleNameType", "bleMtuSize", "bleLocationType",
                         "protocolVersion", "pairCodeType", "offlineUsageTime"] {
                let value = callLong(fm, fmClass, name, nil).map(String.init) ?? "nil"
                parts.append("\(name)=\(value)")
            }
            if let prefix = callObject(fm, "blePeripheralPrefix") {
                parts.append("prefix=\(clamp(describe(prefix), 40))")
            } else {
                parts.append("prefix=nil")
            }
        }
        if let kitClass = NSClassFromString("IngeekDigitalKeyKit") {
            if let flag = callBool(kit, kitClass, "initialiezd") {
                parts.append("initialiezd=\(flag)")
            }
            if let flag = callBool(kit, kitClass, "hasNetwork") {
                parts.append("hasNetwork=\(flag)")
            }
        }
        appendTrace("· 开通前置：\(parts.joined(separator: " "))")
    }

    /// 把一个模型对象的属性挨个打出来。用于 op 96 返回的 `IngeekVehicleModelResponse`。
    private static func dumpObjectFields(_ object: AnyObject?, prefix: String) {
        guard let object = object, let nsObject = object as? NSObject else {
            appendTrace("· \(prefix)：对象为空")
            return
        }
        var lines: [String] = []
        for name in propertyNames(of: type(of: object)) where !name.hasPrefix("_") {
            guard let value = nsObject.value(forKey: name) else { continue }
            lines.append("\(name)=\(clamp(describe(value), 600))")
        }
        appendTrace("· \(prefix)：\(clamp(lines.joined(separator: " | "), 1800))")
    }

    /// 设置手机侧的 BLE 外设参数。
    ///
    /// 不设的话 `checkConnectToVehicle:` 会直接报 "Need set ble name prefix." 并放弃连接。
    /// 这几个值不是猜的，来自云端车辆档案里同名的一串字段：
    ///   bleNamePrefix=CHR  bleNameType=2  bleLocationType=2  bleAdvertisingType=1  bleMtuSizeIOS=180
    /// 落进 SDK 时属性名略有差异：bleLocationType → locationType。
    private static func configureBlePeripheral() {
        guard let cls = NSClassFromString("IngeekBlePeripheralProperty") as? NSObject.Type,
              let skClass = NSClassFromString("IngeekSecureKeyKit"),
              let sk = callClass(skClass, "sharedInstance") as? NSObject else {
            appendTrace("· 找不到 IngeekBlePeripheralProperty 或 SK 单例")
            return
        }
        let object = cls.init()
        let allowed = Set(propertyNames(of: cls))
        let fields: [String: Any] = [
            "bleNamePrefix": "CHR",
            "bleNameType": 2,
            "locationType": 2,
            "bleAdvertisingType": 1,
            "bleMtuSize": 180
        ]
        var filled: [String] = []
        for (key, value) in fields where allowed.contains(key) {
            object.setValue(value, forKey: key)
            filled.append("\(key)=\(value)")
        }
        appendTrace("· BLE 外设参数：\(filled.sorted().joined(separator: " "))")
        if let result = callInt(sk, "setBlePeripheralProperty:", object) {
            appendTrace("· setBlePeripheralProperty: 返回 \(result)")
        } else {
            appendTrace("· setBlePeripheralProperty: 不响应或无返回")
        }
    }

    /// 读连接状态。DK 层有 connectVehicleInProcess，SK 层有 vehicleConnectionStatus:。
    private static func connectionText(vin: String, kit: NSObject) -> String {
        var parts: [String] = []
        if let skClass = NSClassFromString("IngeekSecureKeyKit"),
           let sk = callClass(skClass, "sharedInstance") as? NSObject {
            if let busyFlag = callFlag(sk, "connectVehicleInProcess", nil) {
                parts.append("连接中=\(busyFlag != 0 ? "是" : "否")")
            }
            if let status = callInt(sk, "vehicleConnectionStatus:", vin as NSString) {
                parts.append("SK状态=\(status)")
            }
            if let initStatus = callInt(sk, "initializationStatus:", vin as NSString) {
                parts.append("初始化=\(initStatus)")
            }
        }
        if let status = callInt(kit, "statusForUser:", vin as NSString) {
            parts.append("用户状态=\(status)")
        }
        return parts.isEmpty ? "取不到" : parts.joined(separator: " / ")
    }

    /// 调返回 NSInteger 的接口。
    // MARK: - 运行时探针

    private nonisolated(unsafe) static var hooksInstalled = false
    /// `matches:` 有没有真的挂上。
    ///
    /// SDK 自己的匹配恒判 false（名字逐字符一致也 false），现在全靠 hook 里
    /// 「CB 名 == CHR+bleId 就强制放行」续命。这一条只要没挂上，表现就是
    /// 「扫到了却一个都不连」，而且日志里看不出原因 —— 所以必须显式记一笔。
    private nonisolated(unsafe) static var matchesHooked = false

    /// 把 SDK 的关键判断录下来。
    ///
    /// 两处：
    /// ① `matches:` —— `-[VCKBleAdapter handleDiscoverPeripheral:]`（imp 0x1707f0）里
    ///    就是 `if ([名字 matches:<常量模式串>]) { 走连接 }`，模式串是编译进二进制的
    ///    加密常量，静态读不出来，只能运行时抓。
    /// ② `-[CBCentralManager connectPeripheral:options:]` —— 用来判断 SDK 到底有没有
    ///    真的发起连接。日志里「扫到了但不连」这一步必须区分是「没匹配上」还是「匹配上了没连」。
    /// 直接拦 BLE 通知回调，逐帧解车端状态。
    ///
    /// 车端每 10 秒推一帧 117 字节：`90 73 02 04 | 6b 0f xx xx | 10 01 00 11 | 02 00 00 21 ...`
    /// 第 8–11 字节是状态字，第 3 个字节（下标 10）在车端认了钥匙之后会从 0x00 变成 0x04
    /// （16:57:04 那次 `10010411` 就是它）。SDK 自己不解这个字段，只在第一帧打日志，
    /// 所以这里自己解，才能看清「拉门把手 / 按启动键」时车端到底有没有反应。
    ///
    /// 依次调用原始实现，只旁路观察，不改任何字节。
    private static func installStatusFrameHook() {
        guard !statusFrameHooked else { return }
        let sel = NSSelectorFromString("didReceiveData:error:")
        guard let cls = NSClassFromString("VCKBleAdapter"),
              let method = class_getInstanceMethod(cls, sel),
              let typesPtr = method_getTypeEncoding(method) else {
            appendTrace("· 没找到 VCKBleAdapter.didReceiveData:error:，逐帧解码不可用")
            return
        }
        statusFrameHooked = true
        appendTrace("· 已挂钩 VCKBleAdapter.didReceiveData:error:（\(String(cString: typesPtr))）")
        let original = method_getImplementation(method)
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void
        let originalFn = unsafeBitCast(original, to: Fn.self)
        let block: @convention(block) (AnyObject, AnyObject?, AnyObject?) -> Void = { object, data, error in
            originalFn(object, sel, data, error)
            guard let raw = data as? Data, raw.count >= 8 else { return }
            // 一切收到的字节都算「帧」——这里只需要知道链路有没有在传数据。
            //
            // 之前按 `90 73` 包头过滤是错的：BLE 收到的是 GATT 分包
            // （`10 A1 00 90 28 41 …`，150 字节）或 `90 A1 …`（44 字节），
            // 117 字节的 `90 73 02 04 …` 是 SDK 解密之后再拼出来的，
            // 根本不会出现在这个回调里。所以那个过滤条件永远不成立、帧数恒为 0，
            // 上一版据此报「60 秒没收到任何帧」也是假阴性。
            Self.frameCount += 1
            Self.lastFrameAt = Date()
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    /// 逐帧解码用到的状态。写在静态变量里，`holdSession` 直接读。
    private nonisolated(unsafe) static var statusFrameHooked = false
    private nonisolated(unsafe) static var frameCount = 0
    private nonisolated(unsafe) static var lastFrameAt: Date?

    /// 车端状态字解析。
    ///
    /// `didReceiveData:` 收到的是 GATT 分包（150 / 44 字节，还是密文），
    /// 117 字节的明文是 SDK 内部拼出来再交给 `+[IngeekAdapter parse:]` 的。
    /// 所以想看「车端认没认钥匙」，只能挂在 parse 这一层。
    ///
    /// 帧格式：`90 73 02 04 | 6b 0f xx xx | 10 01 00 11 | ...`
    ///   下标 8–11 是状态字。实测下标 10 在车端放行时是 0x04，平时是 0x00
    ///   （12-02 20:15:48、22:07:39 两次拿到 `10 01 04 11`，其余都是 `10 01 00 11`）。
    /// 只在变化时打一行，不刷屏。
    private nonisolated(unsafe) static var parseHooked = false
    private nonisolated(unsafe) static var lastStatusWord = ""
    private nonisolated(unsafe) static var parseDumpTried = false

    private static func installParseHook() {
        guard !parseHooked else { return }
        let sel = NSSelectorFromString("parse:")
        guard let cls = NSClassFromString("IngeekAdapter"),
              let method = class_getClassMethod(cls, sel),
              let typesPtr = method_getTypeEncoding(method) else {
            appendTrace("· 没找到 +[IngeekAdapter parse:]，车端状态字解析不可用")
            return
        }
        parseHooked = true
        appendTrace("· 已挂钩 +[IngeekAdapter parse:]（\(String(cString: typesPtr))）")
        let original = method_getImplementation(method)
        typealias Fn = @convention(c) (AnyClass, Selector, AnyObject?) -> AnyObject?
        let originalFn = unsafeBitCast(original, to: Fn.self)
        let block: @convention(block) (AnyClass, AnyObject?) -> AnyObject? = { cls, argument in
            if let argument { inspectParseArgument(argument) }
            return originalFn(cls, sel, argument)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    /// 从 parse 的入参里把 117 字节车端帧捞出来，读状态字。
    ///
    /// 不假设字段名：入参本身可能就是 NSData，也可能是个包着 config + data 的
    /// 容器对象。容器就遍历它的对象型 ivar，找长度 100–200 的 NSData —— 这个
    /// 区间里只会有车端状态帧，不会误抓别的东西。
    nonisolated private static func inspectParseArgument(_ argument: AnyObject) {
        var frame: Data?
        if let direct = argument as? Data, direct.count >= 100, direct.count <= 200 {
            frame = direct
        } else if let object = argument as? NSObject {
            frame = findFrameData(in: object)
            if frame == nil, !parseDumpTried {
                parseDumpTried = true
                dumpIvars(of: object, label: "parse: 入参")
            }
        }
        guard let data = frame, data.count >= 12 else { return }
        // 状态字位置随配置下发，远端可以改，不用发版
        let offset = IngeekVendorConstants.statusOffset
        let length = max(1, IngeekVendorConstants.statusLength)
        guard offset >= 0, offset + length <= data.count else { return }
        let word = Array(data[offset..<(offset + length)])
        let hex = word.map { String(format: "%02x", $0) }.joined(separator: " ")
        guard hex != lastStatusWord else { return }
        lastStatusWord = hex
        // 约定第 3 个字节是放行位（0x04 = 已放行）
        let flag = word.count > 2 ? word[2] : 0
        let meaning = flag == 0x04 ? "车端已放行" : "车端未放行"
        appendTrace("· 车端状态字 \(hex)（帧 \(data.count) 字节，下标\(offset + 2)=0x\(String(format: "%02x", flag)) \(meaning)）")
    }

    /// 遍历对象自身 + 父类的对象型 ivar，找一段长度像车端帧的 NSData。
    nonisolated private static func findFrameData(in object: NSObject) -> Data? {
        var cls: AnyClass? = type(of: object)
        while let current = cls, current != NSObject.self {
            var count: UInt32 = 0
            if let ivars = class_copyIvarList(current, &count) {
                defer { free(ivars) }
                for index in 0..<Int(count) {
                    let ivar = ivars[index]
                    guard let typePtr = ivar_getTypeEncoding(ivar),
                          String(cString: typePtr).hasPrefix("@") else { continue }
                    guard let value = object_getIvar(object, ivar) else { continue }
                    if let data = value as? Data, data.count >= 100, data.count <= 200 {
                        return data
                    }
                }
            }
            cls = class_getSuperclass(current)
        }
        return nil
    }

    /// 第一次没找到帧时把结构打出来，下一版就知道该取哪个字段。
    nonisolated private static func dumpIvars(of object: NSObject, label: String) {
        var parts: [String] = []
        var cls: AnyClass? = type(of: object)
        while let current = cls, current != NSObject.self {
            var count: UInt32 = 0
            if let ivars = class_copyIvarList(current, &count) {
                defer { free(ivars) }
                for index in 0..<Int(count) {
                    let ivar = ivars[index]
                    guard let namePtr = ivar_getName(ivar) else { continue }
                    let name = String(cString: namePtr)
                    let type = ivar_getTypeEncoding(ivar).map { String(cString: $0) } ?? "?"
                    parts.append("\(NSStringFromClass(current)).\(name):\(type)")
                }
            }
            cls = class_getSuperclass(current)
        }
        appendTrace("· \(label) 类型 \(NSStringFromClass(type(of: object)))，ivar：\(parts.joined(separator: ", "))")
    }

    /// 链路断了就记一笔。自动循环靠它立刻醒来，不再靠「日志 25 秒没更新」慢慢猜。
    ///
    /// 实测（12-02 22:10 / 22:14 两段）：握手后 **63 秒 / 66 秒**必然
    /// `CBErrorDomain Code=6 timed out`，和站多远无关 —— 是车端/链路的固定会话寿命。
    /// 而 SDK 自带的 `autoReconnectAfterDisconnect` 重连一次要 **63 秒**
    /// （22:11:12 断 → 22:12:15 才 Connected），中间这段「钥匙不在场」，
    /// 就是按后备箱没反应的原因。断链当下自己发起握手只要 2 秒，快 30 倍。
    private nonisolated(unsafe) static var disconnectHooked = false
    private nonisolated(unsafe) static var lastDisconnectAt: Date?
    /// 自动循环的「立刻醒来」信号。链路断开、近场广播都会 +1。
    ///
    /// 循环本身在 `snooze` 里分片睡 200ms，每片比一次这个值 —— 变了就说明
    /// 「有事发生，别睡了」。这样既不轮询蓝牙，也不会被 sleep 拖到几十秒后才反应。
    private nonisolated(unsafe) static var wakeSeq = 0

    /// 挂钩 `VCKBleAdapter.didDisconnectCallback:`。
    ///
    /// 这是 CoreBluetooth 链路真正断掉的那一刻，比 mtime、比 `connectionStatus` 都准。
    /// 只旁路观察：改 epoch 让自动循环醒来，原实现照常调用。
    private static func installDisconnectHook() {
        guard !disconnectHooked else { return }
        let sel = NSSelectorFromString("didDisconnectCallback:")
        guard let cls = NSClassFromString("VCKBleAdapter"),
              let method = class_getInstanceMethod(cls, sel),
              let typesPtr = method_getTypeEncoding(method) else {
            appendTrace("· 没找到 VCKBleAdapter.didDisconnectCallback:，断链事件不可用")
            return
        }
        disconnectHooked = true
        appendTrace("· 已挂钩 VCKBleAdapter.didDisconnectCallback:（\(String(cString: typesPtr))）")
        let original = method_getImplementation(method)
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        let originalFn = unsafeBitCast(original, to: Fn.self)
        let block: @convention(block) (AnyObject, AnyObject?) -> Void = { object, error in
            originalFn(object, sel, error)
            Self.lastDisconnectAt = Date()
            Self.wakeSeq &+= 1
            let desc = (error as? NSError).map { "\($0.domain) \($0.code)" } ?? "无 error"
            appendTrace("· BLE 链路断开（\(desc)）→ 自动循环立即接手重连")
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    static func installRuntimeHooks() {
        guard !hooksInstalled else { return }
        hooksInstalled = true
        // `matches:` 不在 NSString 上（上一版挂错对象，报「没找到」），
        // 得先在整个运行时里把实现它的类找出来，再挂钩。
        let matchesSel = NSSelectorFromString("matches:")
        appendTrace("· 开始枚举 matches: 实现类")
        let owners = Self.classesImplementing(matchesSel)
        appendTrace("· 枚举完成，命中 \(owners.count) 个类")
        if owners.isEmpty {
            appendTrace("· 运行时没有任何类实现 matches:")
        }
        for cls in owners {
            guard let method = Self.instanceMethod(cls, matchesSel),
                  let typesPtr = method_getTypeEncoding(method) else { continue }
            let name = Self.className(cls)
            let types = String(cString: typesPtr)
            appendTrace("· 发现 \(name) 实现 matches:（\(types)）")
            // 只挂「BOOL(id,id)」这一种确定形状，其余一律不动。
            guard types == "B24@0:8@16" || types == "c24@0:8@16" else { continue }
            let original = method_getImplementation(method)
            typealias Fn = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
            let originalFn = unsafeBitCast(original, to: Fn.self)
            let block: @convention(block) (AnyObject, AnyObject) -> Bool = { object, argument in
                let result = originalFn(object, matchesSel, argument)
                // SDK 的 matches: 比的是「广播包里 CBAdvertisementDataLocalNameKey」
                // （-[VCKPeripheral name] 只认这一个键），不是 CBPeripheral.name。
                // 车端要是把名字放在别处，SDK 看到的就是空串 → 恒判 false，
                // 表现成「扫到了却不连」。所以这里把它两侧的真实取值全落下来。
                let detail = Self.matchDetail(object: object, argument: argument)
                let key = "\(detail)→\(result)"
                if !Self.loggedMatches.contains(key) {
                    Self.loggedMatches.insert(key)
                    appendTrace("· matches: \(detail) → \(result)")
                }
                if result { return true }
                // 兜底：SDK 自己判 false，但 CBPeripheral 的名字和 bleId 逐字符一致时
                // 认定是同款车，替它放行。目标名只可能来自我们自己的 bleId，不会误连别的车。
                if Self.shouldForceMatch(object: object, argument: argument) {
                    appendTrace("★ matches: 强制放行（CB 名 = CHR+bleId，SDK 自己判了 false）")
                    return true
                }
                return false
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
            appendTrace("· 已挂钩 \(name) 的 matches:")
            Self.matchesHooked = true
        }

        // 匹配上之后 SDK 第一步是 readRSSI:（imp 0x170934），所以这条能区分
        // 「名字没匹配上」和「匹配上了但卡在后面」。
        let rssiSel = NSSelectorFromString("readRSSI")
        if let cls = NSClassFromString("CBPeripheral"),
           let method = class_getInstanceMethod(cls, rssiSel) {
            let original = method_getImplementation(method)
            typealias Fn = @convention(c) (AnyObject, Selector) -> Void
            let originalFn = unsafeBitCast(original, to: Fn.self)
            let block: @convention(block) (AnyObject) -> Void = { peripheral in
                appendTrace("· SDK 发起了 readRSSI（说明名字已匹配）")
                originalFn(peripheral, rssiSel)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
            appendTrace("· 已挂钩 readRSSI")
        }

        let connectSel = NSSelectorFromString("connectPeripheral:options:")
        if let cls = NSClassFromString("CBCentralManager"),
           let method = class_getInstanceMethod(cls, connectSel) {
            let original = method_getImplementation(method)
            typealias Fn = @convention(c) (AnyObject, Selector, AnyObject, AnyObject?) -> Void
            let originalFn = unsafeBitCast(original, to: Fn.self)
            let block: @convention(block) (AnyObject, AnyObject, AnyObject?) -> Void = { manager, peripheral, options in
                appendTrace("· SDK 真的发起了 connectPeripheral")
                originalFn(manager, connectSel, peripheral, options)
            }
            method_setImplementation(method, imp_implementationWithBlock(block))
            appendTrace("· 已挂钩 connectPeripheral:options:")
        } else {
            appendTrace("· 没找到 connectPeripheral:options:，跳过")
        }

        installStatusFrameHook()
        installDisconnectHook()
        installParseHook()
        // 抓一次 SDK ↔ 车端的 GATT 收发原文：握手请求的 body 一直靠猜，
        // 抓到之后自研栈就能按事实实现，不必再试。
        // 抓包钩子会改写 CBPeripheral 的写特征与 delegate 方法。
        // 日常用钥匙时必须保持**零侵入**，否则一次挂钩异常就等于钥匙失灵，
        // 所以默认不装，只有诊断时手动打开。
        if UserDefaults.standard.bool(forKey: Self.trafficTapKey) {
            BLETrafficTap.install()
            appendTrace("· 已按开关安装抓包钩子（诊断模式）")
        }
        if !matchesHooked {
            appendTrace("· ⚠️ matches: 没挂上：SDK 会自己判 false，这次连接很可能「扫到了却不连」")
        }
        // 三件事都要等 framework 真的加载完再做：hooks 挂钩、握手事件、重连开关。
        //
        // 重连开关**不能**在启动时关。SDK 自己负责靠近自动重连；
        // 我们那个 autoLoop 只在调试页手动启动，一旦把 SDK 的关掉、又没人接管，
        // 用户放下手机再回来，钥匙就永远连不上车（表现为"钥匙彻底不能用"）。
        // 只有自研通道要抢链路时，才由 takeOverLink() 临时关掉。
        if UserDefaults.standard.bool(forKey: Self.takeOverLinkKey) {
            disableSdkAutoReconnect()
            appendTrace("· 按开关接管链路：SDK 自动重连已关")
        }
    }

    /// `matches:` 每扫到一个包就回调一次，同一台设备一分钟能刷上百行。
    /// 只保留「首次出现的组合」，日志才看得动。
    private nonisolated(unsafe) static var loggedMatches = Set<String>()

    /// 把 `matches:` 两侧的真实取值拼成一行，用来判断到底是哪一边对不上。
    ///
    /// `-[VCKPeripheral name]` 的实现是
    /// `[_advertisementData objectForKey:CBAdvertisementDataLocalNameKey]`，
    /// 所以「车没在广播包带名字」时它就是 nil —— 这正是「扫到了却不连」的典型成因。
    /// `_cbPeripheral` / `_advertisementData` 是 VCKPeripheral 自己的 ivar，
    /// 直接 `object_getIvar` 读，不触发任何消息发送。
    private static func matchDetail(object: AnyObject, argument: AnyObject) -> String {
        var parts: [String] = []
        if let peripheral = object as? NSObject {
            let localName = (callObject(peripheral, "name") as? String) ?? "<nil>"
            parts.append("本地名=\(localName)")
            if let ivar = class_getInstanceVariable(type(of: peripheral), "_advertisementData"),
               let adv = object_getIvar(peripheral, ivar) as? [String: Any] {
                let keys = adv.keys.sorted().map { $0.replacingOccurrences(of: "kCBAdvData", with: "") }
                parts.append("广播键=[\(keys.joined(separator: ","))]")
                if let data = adv["kCBAdvDataManufacturerData"] as? Data {
                    parts.append("厂商=\(data.prefix(12).map { String(format: "%02X", $0) }.joined())")
                }
            } else {
                parts.append("广播=<取不到>")
            }
            if let ivar = class_getInstanceVariable(type(of: peripheral), "_cbPeripheral"),
               let raw = object_getIvar(peripheral, ivar) as? CBPeripheral {
                parts.append("CB名=\(raw.name ?? "<nil>")")
            } else {
                parts.append("CB=<取不到>")
            }
        }
        if let property = argument as? NSObject {
            parts.append("bleId=\((callObject(property, "bleId") as? String) ?? "<nil>")")
            parts.append("vin尾=\(maskVin((callObject(property, "vin") as? String) ?? ""))")
        }
        return parts.joined(separator: " ")
    }

    /// 只有「CBPeripheral 名字 == CHR + 我们自己的 bleId」才替 SDK 放行。
    ///
    /// 目标名完全来自我们传入的 bleId，别的车不可能撞上，所以不存在连错车的风险。
    private static func shouldForceMatch(object: AnyObject, argument: AnyObject) -> Bool {
        guard let peripheral = object as? NSObject,
              let property = argument as? NSObject,
              let bleId = callObject(property, "bleId") as? String, !bleId.isEmpty else {
            return false
        }
        let target = ("CHR" + bleId).uppercased()
        if let ivar = class_getInstanceVariable(type(of: peripheral), "_cbPeripheral"),
           let raw = object_getIvar(peripheral, ivar) as? CBPeripheral,
           let name = raw.name, name.uppercased() == target {
            return true
        }
        if let name = callObject(peripheral, "name") as? String,
           name.uppercased() == target {
            return true
        }
        return false
    }

    /// 在整个运行时里找出「自己定义」了某个方法的类（排除继承来的）。
    ///
    /// ⚠️ 这里**不能**用 Swift 的 `AnyClass` 去接 `objc_copyClassList` 的元素，
    /// 再直接传给 `class_getInstanceMethod(_:AnyClass!,...)`。
    /// `AnyClass`（`AnyObject.Type`）到 ObjC `Class` 的桥接会插入 `swift_dynamicCast`，
    /// 遍历 iOS 上五万多个类时，只要撞上一个形状特殊的元数据，就会走
    /// `swift_getObjectType` → ObjC 消息转发 → `___forwarding___.cold.4` → `SIGTRAP`。
    /// 真机 15:44:49 / 15:45:21 两次崩溃都是这条，栈签名：
    ///   swift_dynamicCast ← installRuntimeHooks + 308 ← connectVehicle
    ///
    /// 所以这里全程用「裸指针 + C 函数指针」，一个 Swift 类型转换都不做；
    /// 另外只保留 SDK 自己的类（Ingeek* / VCK*），把遍历量和风险都压到最小。
    private static func classesImplementing(_ selector: Selector) -> [UnsafeRawPointer] {
        guard let getMethod = runtimeFn("class_getInstanceMethod", as: ClassGetInstanceMethodFn.self),
              let getSuper = runtimeFn("class_getSuperclass", as: ClassGetSuperclassFn.self),
              let getName = runtimeFn("class_getName", as: ClassGetNameFn.self) else {
            appendTrace("· 取不到运行时函数，跳过枚举")
            return []
        }
        var count: UInt32 = 0
        guard let list = objc_copyClassList(&count) else { return [] }
        defer { free(UnsafeMutableRawPointer(list)) }

        let base = UnsafeRawPointer(list)
        var result: [UnsafeRawPointer] = []
        for index in 0..<Int(count) {
            let address = base.load(fromByteOffset: index * MemoryLayout<UnsafeRawPointer>.size, as: UInt.self)
            guard address != 0, let cls = UnsafeRawPointer(bitPattern: address) else { continue }
            guard let namePointer = getName(cls) else { continue }
            let name = String(cString: namePointer)
            guard name.hasPrefix("Ingeek") || name.hasPrefix("VCK") else { continue }
            guard getMethod(cls, selector) != nil else { continue }
            // 排除「只是继承来的」：父类也实现了同一个 selector 就不算它自己定义。
            if let parent = getSuper(cls), getMethod(parent, selector) != nil { continue }
            result.append(cls)
        }
        return result
    }

    /// 取同名的 C 函数实现，用来绕开 Swift 的桥接。
    private static func runtimeFn<T>(_ name: String, as type: T.Type) -> T? {
        // RTLD_DEFAULT 在 Darwin 上的值是 -2（用 bitPattern 构造，避免依赖 C 宏）。
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(symbol, to: T.self)
    }

    private typealias ClassGetInstanceMethodFn = @convention(c) (UnsafeRawPointer, Selector) -> Method?
    private typealias ClassGetSuperclassFn = @convention(c) (UnsafeRawPointer) -> UnsafeRawPointer?
    private typealias ClassGetNameFn = @convention(c) (UnsafeRawPointer) -> UnsafePointer<CChar>?

    private static func instanceMethod(_ cls: UnsafeRawPointer, _ selector: Selector) -> Method? {
        guard let fn = runtimeFn("class_getInstanceMethod", as: ClassGetInstanceMethodFn.self) else { return nil }
        return fn(cls, selector)
    }

    private static func className(_ cls: UnsafeRawPointer) -> String {
        guard let fn = runtimeFn("class_getName", as: ClassGetNameFn.self),
              let pointer = fn(cls) else { return "<unknown>" }
        return String(cString: pointer)
    }

    // MARK: - 车型配置诊断（不需要车、不需要蓝牙）

    /// 只验证一件事：配置表空掉，是不是就因为缺 `IngeekDK.bundle`。
    ///
    /// 真机日志（00:49:36 / 00:49:41）给的是两条 ERROR：
    ///   `-[IngeekFeatureManager loadBundle] ingeek sdk bundle file is not exist`
    ///   `-[IngeekFeatureManager updateConfigurationWithVehicleModel:] Not found config data ...`
    /// 反汇编确认 FeatureManager 只有两张表：`_feature_multiple_models` 与 `_bleFeaturesMap`。
    /// 这个入口不联网、不开蓝牙，在家点一下就能看出表里到底有没有东西。
    public func probeVehicleConfig(vin: String) async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        note("===== 车型配置诊断（不用去车边）VIN 尾号 \(vin.suffix(4)) =====")
        Self.installCrashGuard()

        // ① 这个 bundle 到底在不在 App 里
        if let path = Bundle.main.path(forResource: "IngeekDK", ofType: "bundle") {
            note("✓ 找到 IngeekDK.bundle")
            let configPath = path + "/ingeek_config"
            if let data = FileManager.default.contents(atPath: configPath) {
                let text = String(data: data, encoding: .utf8) ?? "<二进制 \(data.count) 字节>"
                note("· ingeek_config \(data.count) 字节：\(Self.clamp(text, 200))")
            } else {
                note("✗ bundle 里没有 ingeek_config")
            }
        } else {
            note("✗ App 里没有 IngeekDK.bundle")
        }

        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        guard await bootstrap(kit: kit) != nil else {
            note("✗ 初始化未完成，诊断中止")
            return
        }

        guard let fmClass = NSClassFromString("IngeekFeatureManager"),
              let manager = Self.callClass(fmClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekFeatureManager 单例")
            return
        }

        // 这里不挂任何钩子：纯查询 + 让 SDK 自己拉一次配置。

        // ② 初始化完，两张配置表里有什么
        Self.dumpConfigTables("初始化后")

        // ③ 让 SDK 自己拉一次配置（requestConfiguration 是异步的，要等它回来再看）
        if manager.responds(to: NSSelectorFromString("requestConfiguration")) {
            Self.callVoid(manager, "requestConfiguration", nil)
            note("· requestConfiguration 已发出，等 8 秒看异步结果")
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            Self.dumpConfigTables("requestConfiguration 8 秒后")
        } else {
            note("· 不响应 requestConfiguration")
        }

        // ④ 拿几个候选车型号逐个撞，看哪一只才能命中
        let candidates = [
            "T1G_SQRF4J16C_7DCT_China_Comfortable_TigerFace",
            "T1G_SQRF4J16C",
            "T1G"
        ]
        guard manager.responds(to: NSSelectorFromString("updateConfigurationWithVehicleModel:")) else {
            note("· FeatureManager 不响应 updateConfigurationWithVehicleModel:")
            return
        }
        for model in candidates {
            Self.callVoid(manager, "updateConfigurationWithVehicleModel:", model as NSString)
            Self.dumpConfigTables("撞 \(model)")
        }
        note("· 诊断结束：表里只要有非空内容，说明这条路走得通")
    }

    // MARK: - 配置 JSON 结构探测（纯本地，不联网）

    /// 造一份配置喂给 SDK，看它认不认。
    ///
    /// 静态分析已经确认了解析链路（`processFeatures:` imp 0x26c47c）：
    ///   `[featureData sdkList]` → 逐项取 `key` / `value` → 拿 `key` 与常量 `isEqualToString:`
    ///   → 命中就调 `setBlePeripheralPrefix:` / `setBleNameType:` / `setAdvertisingType:` …
    /// 也就是说 **key 不认识就被忽略，不会抛异常**，所以可以安全地用「猜 key + 看有没有生效」的方式反推。
    ///
    /// 配置模型（`IngeekFeatureData` 的 ivar）：`appId` / `model` / `sdkList` / `commandList` / `vehicleStatus`。
    /// 全程不联网、不开蓝牙、不挂钩子。
    public func probeConfigSchema(vin: String) async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        note("===== 合成配置注入（纯本地，不联网）=====")
        Self.installCrashGuard()

        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        guard await bootstrap(kit: kit) != nil else {
            note("✗ 初始化未完成，探测中止")
            return
        }
        guard let fmClass = NSClassFromString("IngeekFeatureManager"),
              let manager = Self.callClass(fmClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekFeatureManager 单例")
            return
        }

        let model = "T1G_SQRF4J16C_7DCT_China_Comfortable_TigerFace"
        Self.dumpFeatureManager("注入前")

        // ① 先喂一条最小的：只有 model，sdkList 为空。用来确认 JSON 结构对不对。
        let minimal = Self.makeSupportJSON(model: model, fields: [])
        note("· ① 最小配置（\(minimal.count) 字符）")
        mark("调 setSupportJson:（最小配置）")
        if let ok = Self.callFlag(manager, "setSupportJson:", minimal as NSString) {
            note("  setSupportJson: → \(ok)")
        } else {
            note("  ✗ 不响应 setSupportJson:")
        }
        Self.dumpFeatures("① 最小配置后")
        Self.dumpConfigTables("① 最小配置后")

        // ② 再把候选 key 全塞进去。key 不认识会被忽略，所以真名会自己冒出来。
        let candidates: [(String, String)] = [
            ("blePeripheralPrefix", "CHR"),
            ("bleNameType", "2"),
            ("bleLocationType", "2"),
            ("bleMtuSize", "180"),
            ("advertisingType", "1"),
            ("protocolVersion", "1"),
            ("handshakeTimeInterval", "3"),
            ("feature_multiple_models", "1"),
            ("feature_event_tracking_status", "2"),
            ("ble_peripheral_prefix", "CHR"),
            ("ble_name_type", "2"),
            ("protocol_version", "1"),
            ("ble_mtu_size", "180")
        ]
        let full = Self.makeSupportJSON(model: model, fields: candidates)
        note("· ② 全量配置（\(full.count) 字符，\(candidates.count) 个候选 key）")
        mark("调 setSupportJson:（全量配置）")
        if let ok = Self.callFlag(manager, "setSupportJson:", full as NSString) {
            note("  setSupportJson: → \(ok)")
        }
        Self.dumpFeatures("② 全量配置后")
        Self.dumpFeatureManager("② 全量配置后")
        Self.dumpConfigTables("② 全量配置后")

        // ③ 按车型查一次。这一步就是日志里一直报 "Not found config data" 的那个。
        mark("调 updateConfigurationWithVehicleModel:")
        Self.callVoid(manager, "updateConfigurationWithVehicleModel:", model as NSString)
        Self.dumpFeatureManager("③ 按车型查之后")
        Self.dumpConfigTables("③ 按车型查之后")

        note("· 结束：① 能过说明结构对；② 里哪些值真的变了，就是正确的 key 名")
    }

    // MARK: - 走 SDK 正式接口查钥匙（只发网络请求，不用去车边）

    /// 用 SDK 自己的接口问「这台车有没有可用钥匙」。
    ///
    /// 上一版把 `fetchEnabledVirtualkey:success:failure:` 当成 `IngeekDigitalKeyKit` 的方法，
    /// 结果是 `responds(to:)` 通过、`class_getInstanceMethod` 却返回 nil —— 两者矛盾只能说明
    /// 它压根不在这个类上（`otool -oV` 把两个类的接口表混在一起了）。
    ///
    /// 所以这一版不再猜类名：直接扫运行时，问「到底是谁实现了这个 selector」，
    /// 再对每个实现类取单例、必要时先做安全钥匙初始化，然后发请求。
    public func probeKeyState(vin: String) async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        note("===== 查询钥匙状态 v2（运行时定位实现类）=====")
        Self.installCrashGuard()

        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        guard await bootstrap(kit: kit) != nil else {
            note("✗ 初始化未完成，查询中止")
            return
        }

        // ① 先把「谁实现了什么」问清楚，后面所有调用都基于这个结果，不再硬编码类名。
        let ingeekClasses = Self.ingeekClassNames()
        note("· 已加载的 Ingeek 类（\(ingeekClasses.count) 个）：\(Self.clamp(ingeekClasses.joined(separator: ","), 700))")

        let watch = [
            "fetchEnabledVirtualkey:success:failure:",
            "queryLocalKey:",
            "initSecureKeyWithConfiguration:success:failure:",
            "getOwnedSecureKeys:keyStyle:keyStatus:page:success:failure:",
            "downloadKey:",
            "connectVehicle:"
        ]
        for name in watch {
            let owners = Self.classes(implementing: name)
            note("· \(name) ← \(owners.isEmpty ? "没有类实现" : owners.joined(separator: ","))")
        }

        // ② 查询前的只读快照
        Self.dumpKitMaps(kit, "查询前")

        // ③ 本地钥匙：真名带冒号，上一版写成 `queryLocalKey` 所以「不响应」。
        //    参数用一个只填了 vin 的车辆对象，SDK 内部只做查表。
        if kit.responds(to: NSSelectorFromString("queryLocalKey:")),
           let vehicle = Self.makeVehicleProperty(vin: vin) {
            let local = Self.callObject(kit, "queryLocalKey:", vehicle)
            note("· queryLocalKey: = \(Self.clamp(Self.describe(local), 500))")
        } else {
            note("· 数字钥匙类不响应 queryLocalKey:")
        }

        // ④ 对每个实现了 fetchEnabled 的类都试一次。
        //
        // 参数传 nil：SDK 内部会拿它填日志脱敏（`replaceWithStars`），
        // nil 对 objc_msgSend 是安全的（任何取属性都返回 nil），
        // 而猜错类型传个具体对象则会直接崩。
        let owners = Self.classes(implementing: "fetchEnabledVirtualkey:success:failure:")
        var anySent = false
        for className in owners {
            guard let instance = Self.sharedInstance(of: className) else {
                note("· \(className) 取不到单例，跳过")
                continue
            }

            // 安全钥匙类要单独初始化一次，否则内部状态是空的。
            if instance.responds(to: NSSelectorFromString("initSecureKeyWithConfiguration:success:failure:")),
               let config = Self.makeConfiguration() {
                mark("初始化 \(className)（initSecureKeyWithConfiguration:）")
                let started = Self.callWithTwoBlocks(
                    instance, "initSecureKeyWithConfiguration:", arg: config,
                    success: { result in
                        IngeekVendorBridge.appendTrace("✓ \(className) 初始化成功：\(String(describing: result).prefix(400))")
                    },
                    failure: { error in
                        IngeekVendorBridge.appendTrace("✗ \(className) 初始化失败：\(String(describing: error).prefix(400))")
                    }
                )
                note(started ? "· 已发起初始化，等 3 秒" : "✗ 初始化接口调不到")
                if started { try? await Task.sleep(nanoseconds: 3_000_000_000) }
            }

            mark("向 \(className) 查询已启用的虚拟钥匙")
            let sent = Self.callWithTwoBlocks(
                instance, "fetchEnabledVirtualkey:", arg: nil,
                success: { result in
                    IngeekVendorBridge.appendTrace("✓ \(className) fetchEnabled 成功：\(String(describing: result).prefix(900))")
                    if let array = result as? [Any] {
                        IngeekVendorBridge.appendTrace("· 返回 \(array.count) 条")
                        for (index, item) in array.enumerated() where index < 6 {
                            IngeekVendorBridge.appendTrace("  [\(index)] \(String(describing: item).prefix(500))")
                        }
                    }
                },
                failure: { error in
                    IngeekVendorBridge.appendTrace("✗ \(className) fetchEnabled 失败：\(String(describing: error).prefix(400))")
                }
            )
            note(sent ? "· 请求已发出，等 8 秒看回调" : "✗ 调不到 \(className).fetchEnabledVirtualkey:")
            if sent {
                anySent = true
                try? await Task.sleep(nanoseconds: 8_000_000_000)
            }
        }
        if !anySent { note("✗ 所有实现类都没能发出请求") }

        // ⑤ 查询后再看一次：映射表就是这一步的产物
        Self.dumpKitMaps(kit, "查询后")
        if let mapping = Self.callObject(kit, "vin2ble") as? [String: Any], !mapping.isEmpty {
            for (key, value) in mapping {
                note("· 映射 \(Self.maskVin(key)) → \(Self.clamp(Self.describe(value), 120))")
            }
            if let ble = Self.callObject(kit, "getBle:", vin as NSString) {
                note("· getBle: = \(Self.clamp(Self.describe(ble), 200))")
            }
        } else {
            note("· vin2ble 仍为空")
        }

        // ⑥ 状态位。放最后：万一某个接口的参数类型不对，崩在这里也不影响上面的结论。
        guard let vehicle = Self.makeVehicleProperty(vin: vin) else {
            note("✗ 构造车辆对象失败")
            return
        }
        mark("读状态位")
        for name in ["statusForUser:", "canConnectWithLocalKey:"] {
            if let value = Self.callLong(kit, name, vehicle) {
                note("· \(name) → \(value)")
            } else {
                note("· 不响应 \(name)")
            }
        }
        for name in ["needUpdateDigitalKey:", "vehicleEnabled:"] {
            if let flag = Self.callFlag(kit, name, vehicle) {
                note("· \(name) → \(flag != 0)")
            } else {
                note("· 不响应 \(name)")
            }
        }

        note("===== 结束 =====")
    }

    // MARK: - 云端开通（96 → 01 → 03 → 35）

    /// 按官方 App 的真实顺序走一遍「云端颁发一把钥匙」。
    ///
    /// 依据是把 `-[HttpDispatcher ...]` 全部反汇编后拿到的 operation 码：
    ///
    ///   96  queryVehicleModel         查车型配置（bleId / ven 的来源）
    ///   01  enableDigitalKey          **云端颁发钥匙**——这才是「领一把钥匙」的动作
    ///   60  downloadCertificateChain  证书链
    ///   61/62/63/64/65                证书签发、下载、校验
    ///   03  activateVirtualkey        激活
    ///   04  queryKeyActivationStatus  查激活状态
    ///   31  keyRedownload             钥匙重下载（换设备）
    ///   32  replaceDevice             换设备
    ///   06  uploadVehicleInfo         上传车辆信息
    ///
    /// 之前这条链路一次都没走过（只跑过 00 / 97 / 102 / 110），
    /// 所以 35 必然回 0 —— 不是「没有钥匙」，是「从没申请过」。
    ///
    /// 这一步只发查询与开通请求，不碰官方 App 现有的那把手钥匙：
    /// op 01 是「为本机申请」，走不通时会由服务端拒绝，不会删任何东西。
    public func openDigitalKey(vin: String, bleIdSuffix: String = "") async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        note("===== 云端开通（01 颁发 → 03 激活 → 97 复查）=====")
        Self.installCrashGuard()
        Self.appendTrace("===== openDigitalKey 开始 vin=\(Self.maskVin(vin)) =====")

        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        guard await bootstrap(kit: kit) != nil else {
            note("✗ 初始化未完成，开通中止")
            return
        }

        // 配置 bundle 缺失时 FeatureManager 全是空值，先把已知的几项补上。
        Self.configureFeatureManager(protocolVersion: 1)
        Self.dumpFeatureManager()

        guard let vehicle = Self.makeVehicleProperty(vin: vin) else {
            note("✗ 构造车辆对象失败")
            return
        }
        let raw = bleIdSuffix.isEmpty ? IngeekVendorConstants.bleNameSuffix : bleIdSuffix
        let bleId = raw.hasPrefix("CHR") ? String(raw.dropFirst(3)) : raw
        _ = Self.safeSet(vehicle, "bleId", bleId)
        note("· 车辆对象 bleId=\(bleId)（广播名 CHR\(bleId)）")
        // 必须保活：SDK 的 vehicleDictionary 只存了不保证强引用的指针，
        // 函数返回后局部变量一释放，SDK 异步回调就会踩野指针（build75 的 SIGSEGV）。
        Self.retainForever(vehicle)

        let netResult = await Self.probeNetwork()
        note("· 网络自检：\(netResult)")

        // ① 先把 `enableVirtualkey:` 内部的每一道校验都读一遍。
        //    SDK 只会报第一道失败的，一次装机只能看见一个坑，所以全部摊开打出来。
        Self.dumpEnablePreconditions(kit: kit)
        Self.dumpKitMaps(kit, "开通前")

        // ① op 01 云端颁发 —— 整条链上唯一「让服务器给我发一把」的请求。
        //
        //    上一版调的是 `-[IngeekDigitalKeyKit enableVirtualkey:]`，那是高层封装，
        //    内部按 secureKeyPolicy 走 `enableDigitalKey:`，而它发出去的其实是 **op 03（激活）**。
        //    build76 的日志证实了这点：SDK 只发了 03，服务器回 1022「非法权限车辆」，
        //    op 01 从头到尾一次都没出现过。
        //
        //    真正的构造入口在 SecureKeyKit 上（反汇编 0x60388 逐条确认）：
        //    `enableVirtualkey:bleId:ven:` 内部 new 一个请求模型，
        //    依次 `setVin:` / `setBleId:` / `setVen:`，再交给
        //    `enableSecurekey:success:failure:` 去发 op 01。
        //    签名 `v56@0:8@16@24@32@?40@?48` = (vin, bleId, ven, success, failure)。
        //    ven 现在拿不到，先传 nil：SDK 会照实发 null，服务器若需要它会报错，
        //    比我们瞎填一个值更容易判断。
        //
        //    类归属不敢写死：`otool -oV` 会把 IngeekSecureKeyKit 与 IngeekDigitalKeyKit
        //    两张接口表混着输出（这个坑已经踩过两次）。所以两个类都按
        //    `responds(to:)` 问一遍，谁真的实现了就走谁，只发一次。
        var issued = false
        for className in ["IngeekSecureKeyKit", "IngeekDigitalKeyKit"] {
            if issued { break }
            guard let cls = NSClassFromString(className),
                  let inst = Self.callClass(cls, "sharedInstance") as? NSObject else { continue }
            Self.retainForever(inst)
            Self.appendTrace("· \(className).sharedInstance = \(type(of: inst))")

            // 安全钥匙类要单独初始化一次，否则内部状态是空的、请求会被本地拦下。
            // 初始化入口是实例方法还是类方法，静态分析定不下来（otool 分不出 +/-），
            // 所以两种都试：实例能响应就用实例，否则看元类上有没有，有就传类对象。
            let initSel = NSSelectorFromString("initSecureKeyWithConfiguration:success:failure:")
            let initReceiver: AnyObject? = {
                if inst.responds(to: initSel) { return inst }
                if class_getClassMethod(cls, initSel) != nil { return cls }
                return nil
            }()
            if className == "IngeekSecureKeyKit",
               let target = initReceiver,
               let config = Self.makeConfiguration() {
                Self.retainForever(config)
                mark("初始化 SecureKeyKit（\(target === inst ? "实例" : "类")方法 initSecureKeyWithConfiguration:success:failure:）")
                let started = Self.callObjectsWithTwoBlocks(
                    target, "initSecureKeyWithConfiguration:success:failure:", args: [config],
                    success: { result in
                        IngeekVendorBridge.appendTrace("✓ SecureKeyKit 初始化：\(String(describing: result).prefix(300))")
                    },
                    failure: { error in
                        IngeekVendorBridge.appendTrace("✗ SecureKeyKit 初始化失败：\(String(describing: error).prefix(300))")
                    })
                note(started ? "· 已发起初始化，等 5 秒" : "✗ 初始化接口调不到")
                if started { try? await Task.sleep(nanoseconds: 5_000_000_000) }
            }

            guard inst.responds(to: NSSelectorFromString("enableVirtualkey:bleId:ven:success:failure:")) else {
                note("· \(className) 不响应 enableVirtualkey:bleId:ven:")
                continue
            }
            mark("op 01 云端颁发（\(className).enableVirtualkey:bleId:ven:）")
            Self.appendTrace("→ 调 enableVirtualkey:bleId:ven: vin=\(Self.maskVin(vin)) bleId=\(bleId) ven=nil")
            let sent = Self.callObjectsWithTwoBlocks(
                inst, "enableVirtualkey:bleId:ven:success:failure:",
                args: [vin as NSString, bleId as NSString, nil],
                success: { result in
                    IngeekVendorBridge.appendTrace("✓ 01 颁发返回：\(String(describing: result).prefix(1200))")
                    IngeekVendorBridge.dumpObjectFields(result, prefix: "01 返回字段")
                },
                failure: { error in
                    // 失败回调拿到的其实是解析好的 VCKVirtualResponseModel（服务端业务码），
                    // 不是 NSError。字段打出来才能看到 code / msg。
                    IngeekVendorBridge.appendTrace("✗ 01 颁发失败：\(String(describing: error).prefix(600))")
                    IngeekVendorBridge.dumpObjectFields(error, prefix: "01 失败字段")
                })
            note(sent ? "· op 01 已发出（\(className)），等 15 秒看回调与网络" : "✗ \(className) 调用失败")
            if sent { try? await Task.sleep(nanoseconds: 15_000_000_000) }
            issued = sent
        }
        if !issued {
            note("✗ 两个类都不响应 enableVirtualkey:bleId:ven:，op 01 没发出去")
        }
        Self.dumpKitMaps(kit, "01 之后")

        // ② 03 激活这一步**刻意不做**。
        //    build81 实测：`HttpDispatcher.activateVirtualkey:success:failure:` 的入参不是
        //    IngeekVehicleProperty，SDK 内部会对它发 `toJSONString`，直接
        //    NSInvalidArgumentException 崩掉（那就是这次 SIGABRT 的成因）。
        //    而且 03 在 activationMode=1 时已经由 ① 内部发过一次，不需要我们手动补。
        //    真正缺的是 op 01，而 op 01 现在由 activationMode=2 决定走 ① 内部那条分支，
        //    所以这里留空，把 stage 让给日志。

        // ③ op 97 复查：01 之后服务器那边到底有没有多出一条钥匙记录。
        //    纯只读，接口之前已经跑通过（返回 totalCount:0）。
        //    如果这里从 0 变成 1，就说明 01 真的生效了，接下来才有东西可下载。
        if let skClass = NSClassFromString("IngeekSecureKeyKit"),
           let sk = Self.callClass(skClass, "sharedInstance") as? NSObject {
            mark("op 97 钥匙列表复查")
            let sent = Self.sendKeyListQuery(
                sk, skClass, "getKeyListInternal:vinList:keyStyle:keyStatus:page:success:failure:",
                type: 1, vins: [vin] as NSArray, keyStyle: 3, keyStatus: 3, page: 1,
                success: { result in
                    IngeekVendorBridge.appendTrace("✓ 97 列表返回：\(String(describing: result).prefix(900))")
                },
                failure: { error in
                    IngeekVendorBridge.appendTrace("✗ 97 列表失败：\(String(describing: error).prefix(400))")
                })
            note(sent ? "· 已发出，等 6 秒" : "✗ 调不到 getKeyListInternal:")
            if sent { try? await Task.sleep(nanoseconds: 6_000_000_000) }
        }

        Self.dumpKitMaps(kit, "开通后")
        if let local = Self.callObject(kit, "queryLocalKey:", vehicle) {
            note("· queryLocalKey: = \(Self.clamp(Self.describe(local), 400))")
        }
        note("===== 结束 =====")
    }

    // MARK: - op 31 重新下发钥匙材料（受限钥匙唯一能走的路）

    /// 让云端把这把**已经存在**的钥匙材料重新下发给本机。
    ///
    /// 为什么不是 op 01：这个账号是车主授权的使用方，不是车主。
    ///   · `car-manage/list` 返回 3 台车、3 个不同车主（韩姣 / 刘钰超 / 黄永超）
    ///   · op 35 返回 `type=2`（LIMITED 受限钥匙）
    ///   · op 01 无论怎么调都是 1022「非法权限车辆」
    /// 发钥匙的权限在云端只有车主有，这不是参数或设备指纹能绕的。
    ///
    /// 但钥匙本身是活的：`keyId=ea49a72e…`、`status=2`、`needUpdate=0`，
    /// 官方 App 能正常开门。缺的只有一件事——**材料没下发到这台设备**：
    /// 本机 `keytore/ingeek_keystore.ks` 里 `data_store` / `key_alias` 都是 0 条。
    ///
    /// 入口 `-[IngeekSecureKeyKit keyRedownload:success:failure:]`
    /// （imp 0xd7778，签名 `v40@0:8@16@?24@?32`）。反汇编确认它进门就对入参
    /// 发 `toJSONString`、再 `AES256EncryptWithString:` 发 op 31，
    /// 所以入参**必须是模型对象**，传 NSString 会跟 activateVirtualkey: 一样崩。
    public func redownloadKey(vin: String, bleIdSuffix: String = "") async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        note("===== op 31 重新下发钥匙材料 =====")
        Self.installCrashGuard()
        Self.appendTrace("===== redownloadKey 开始 vin=\(Self.maskVin(vin)) =====")

        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        guard await bootstrap(kit: kit) != nil else {
            note("✗ 初始化未完成，下载中止")
            return
        }
        Self.configureFeatureManager(protocolVersion: 1)

        guard let vehicle = Self.makeVehicleProperty(vin: vin) else {
            note("✗ 构造车辆对象失败")
            return
        }
        let raw = bleIdSuffix.isEmpty ? IngeekVendorConstants.bleNameSuffix : bleIdSuffix
        let bleId = raw.hasPrefix("CHR") ? String(raw.dropFirst(3)) : raw
        _ = Self.safeSet(vehicle, "bleId", bleId)
        Self.retainForever(vehicle)
        note("· 车辆对象 vin=\(Self.maskVin(vin)) bleId=\(bleId)")

        let netResult = await Self.probeNetwork()
        note("· 网络自检：\(netResult)")

        // ① 先把 SecureKeyKit 初始化好，否则内部状态是空的、请求会被本地拦下。
        if let skClass = NSClassFromString("IngeekSecureKeyKit"),
           let sk = Self.callClass(skClass, "sharedInstance") as? NSObject {
            Self.retainForever(sk)
            let initSel = NSSelectorFromString("initSecureKeyWithConfiguration:success:failure:")
            let initReceiver: AnyObject? = {
                if sk.responds(to: initSel) { return sk }
                if class_getClassMethod(skClass, initSel) != nil { return skClass }
                return nil
            }()
            if let target = initReceiver, let config = Self.makeConfiguration() {
                Self.retainForever(config)
                mark("初始化 SecureKeyKit")
                let started = Self.callObjectsWithTwoBlocks(
                    target, "initSecureKeyWithConfiguration:success:failure:", args: [config],
                    success: { result in
                        IngeekVendorBridge.appendTrace("✓ SecureKeyKit 初始化：\(String(describing: result).prefix(300))")
                    },
                    failure: { error in
                        IngeekVendorBridge.appendTrace("✗ SecureKeyKit 初始化失败：\(String(describing: error).prefix(300))")
                    })
                note(started ? "· 已发起初始化，等 5 秒" : "✗ 初始化接口调不到")
                if started { try? await Task.sleep(nanoseconds: 5_000_000_000) }
            }
        }

        // ② 构造 op 31 的请求体。
        //
        //    反汇编 `-[HttpDispatcher keyRedownload:success:failure:]`（imp 0xd7778）：
        //    它只对入参调一次 `toJSONString`，然后 `+[VCKEncryption AES256EncryptWithString:]`，
        //    **完全不检查入参是哪个类**。所以字段齐就行，类是什么不重要。
        //
        //    字段是拿服务器问出来的（逐项递进探测，见 op 31 返回码）：
        //      {vin}                               → 3000 deviceId不能为空
        //      {vin, deviceId}                     → 3000 teeUUID不能为空
        //      {vin, deviceId, keyId, teeUUID}     → code 0，resData 里带 df + encKey
        //    也就是说 op 31 只要这 4 个字段。
        //
        //    SDK 里没有任何模型类同时有 vin + keyId + deviceId + teeUUID：
        //    VCKShareKeyDownloadReqData 有 keyId 没 vin，VCKVehicleInfo 有 vin 没 keyId。
        //    所以这里动态造一个类、挂 `toJSONString` 返回拼好的 JSON——唯一不会被字段卡住的做法。
        let teeUUID = Self.resolveTeeId(kit: kit) ?? {
            Self.appendTrace("· 运行时取不到 teeId，改用本机已知 teeUUID 兜底（\(IngeekVendorConstants.teeUUIDFallback.count) 字符）")
            return IngeekVendorConstants.teeUUIDFallback
        }()
        let deviceID = UIDevice.current.identifierForVendor?.uuidString ?? ""
        guard let request = Self.makeRedownloadRequest(
            vin: vin, deviceId: deviceID, keyId: IngeekVendorConstants.keyID, teeUUID: teeUUID) else {
            note("✗ 构造 op 31 请求体失败")
            return
        }
        Self.retainForever(request)
        note("· 请求体已构造：\(Self.clamp(Self.describe(Self.callObject(request, "toJSONString")), 300))")

        // ③ 发 op 31。
        //
        //    上一版撞空的原因找到了：`keyRedownload:success:failure:` 根本不在
        //    IngeekSecureKeyKit / IngeekDigitalKeyKit 上。`otool -oV` 第 17760 行显示
        //    它和 `revokeVirtualKey:`(17766)、`downloadKeyCertificate:`(17808) 同属
        //    **HttpDispatcher** 的方法表——跟 op 01 的 `enableVirtualkey:` 是同一张表。
        //    HttpDispatcher 没有 sharedInstance、全是类方法，所以接收者要传**类对象**，
        //    `object_getClass(类对象)` 拿到元类，`class_getInstanceMethod` 就能命中类方法。
        var sent = false

        // ③' 优先走高层的「分享钥匙下载」：
        //     `-[IngeekSecureKeyKit downloadSharedSecureKey:authCode:success:failure:]`
        //
        //     反汇编 0x24fdc4 确认它内部是：
        //       VCKShareKeyDownloadReqData *req = [VCKShareKeyDownloadReqData new];
        //       [req setKeyId:keyId]; [req setAuthCode:authCode]; [req setDeviceInfo];
        //       [[IngeekDigitalKeyKit sharedInstance] downloadShareKey:req secureKeyPolicy:… certificateInfo:…];
        //     其中 `setDeviceInfo`（无冒号，不是 setter）负责把 deviceId/taUUID/teeUUID 设备指纹填进去。
        //
        //     关键区别：高层这条**会解析响应并把材料落进 keystore**；
        //     直接调 HttpDispatcher 的 keyRedownload 只把原始响应丢回来，不写库——
        //     实测 code 0、vckInfo/encKey/df 都拿到了，但 data_store 仍是 0 行。
        let sharedSel = NSSelectorFromString("downloadSharedSecureKey:authCode:success:failure:")
        if let skClass = NSClassFromString("IngeekSecureKeyKit"),
           let sk = Self.callClass(skClass, "sharedInstance") as? NSObject {
            Self.retainForever(sk)
            if sk.responds(to: sharedSel) {
                mark("op 31 高层下载（downloadSharedSecureKey:authCode:）")
                let t0 = Date()
                // 回调参数按裸指针收：SDK 这条路径的回调不保证是对象，
                // 若签名写成 AnyObject?，thunk 会无条件 swift_unknownObjectRetain → 见 heapCopyBlock 注释。
                sent = Self.callObjectsWithRawBlocks(
                    sk, "downloadSharedSecureKey:authCode:success:failure:",
                    args: [IngeekVendorConstants.keyID as NSString, nil],
                    success: { ptr in
                        let ms = Int(Date().timeIntervalSince(t0) * 1000)
                        IngeekVendorBridge.appendTrace("✓ 高层下载回调成功（\(ms)ms，arg=\(IngeekVendorBridge.shortPointer(ptr))）")
                        IngeekVendorBridge.dumpKeyStore()
                    },
                    failure: { ptr in
                        let ms = Int(Date().timeIntervalSince(t0) * 1000)
                        IngeekVendorBridge.appendTrace("✗ 高层下载回调失败（\(ms)ms，arg=\(IngeekVendorBridge.shortPointer(ptr))）")
                    })
                note(sent ? "· 高层下载已发出（keyId + authCode=nil），等 20 秒" : "✗ 高层下载接口调不到")
                if sent { try? await Task.sleep(nanoseconds: 20_000_000_000) }
            } else {
                note("· IngeekSecureKeyKit 不响应 downloadSharedSecureKey:authCode:")
            }
        }
        if sent {
            Self.dumpKeyStore()
            Self.dumpKitMaps(kit, "高层下载之后")
            Self.dumpTaStore()
            note("===== 结束 =====")
            return
        }

        var receivers: [(String, AnyObject)] = []
        let redownloadSel = NSSelectorFromString("keyRedownload:success:failure:")
        if let dispatcher = NSClassFromString("HttpDispatcher") {
            // otool -oV 分不出 +/-，所以两种都探一遍，别赌。
            let asClassMethod = class_getClassMethod(dispatcher, redownloadSel) != nil
            let asInstanceMethod = class_getInstanceMethod(dispatcher, redownloadSel) != nil
            Self.appendTrace("· HttpDispatcher keyRedownload: 类方法=\(asClassMethod) 实例方法=\(asInstanceMethod)")
            if asClassMethod {
                receivers.append(("HttpDispatcher(类对象)", dispatcher))
            }
            if asInstanceMethod, let inst = (dispatcher as? NSObject.Type)?.init() {
                Self.retainForever(inst)
                receivers.append(("HttpDispatcher(实例)", inst))
            }
        }
        for className in ["IngeekSecureKeyKit", "IngeekDigitalKeyKit"] {
            if let cls = NSClassFromString(className),
               let inst = Self.callClass(cls, "sharedInstance") as? NSObject {
                Self.retainForever(inst)
                receivers.append(("\(className).sharedInstance", inst))
            }
        }
        for (label, receiver) in receivers {
            if sent { break }
            guard receiver.responds(to: redownloadSel) else {
                note("· \(label) 不响应 keyRedownload:")
                continue
            }
            mark("op 31 重新下载（\(label).keyRedownload:）")
            sent = Self.callObjectsWithTwoBlocks(
                receiver, "keyRedownload:success:failure:", args: [request],
                success: { result in
                    IngeekVendorBridge.appendTrace("✓ 31 下载返回：\(String(describing: result).prefix(2000))")
                    IngeekVendorBridge.dumpObjectFields(result, prefix: "31 返回字段")
                },
                failure: { error in
                    IngeekVendorBridge.appendTrace("✗ 31 下载失败：\(String(describing: error).prefix(800))")
                    IngeekVendorBridge.dumpObjectFields(error, prefix: "31 失败字段")
                })
            note(sent ? "· op 31 已发出（\(label)），等 20 秒看回调" : "✗ \(label) 调用失败")
            if sent { try? await Task.sleep(nanoseconds: 20_000_000_000) }
        }

        Self.dumpKeyStore()
        Self.dumpKitMaps(kit, "31 之后")
        Self.dumpTaStore()
        note("===== 结束 =====")
    }

    // MARK: - 本地钥匙自检

    /// 只读自检：材料已经在 TA 存储里了，SDK 到底认不认这把钥匙？
    ///
    /// build101 实测：`downloadSharedSecureKey:authCode:` 回调成功后，
    /// `Documents/ta/<userId>0<vin>_key|_info|_edf` 三个文件被创建，
    /// `_key` 开头是 `INGEEK` + op31 返回的那段 `encKey`（一模一样），
    /// `_info` 里带着有效期 `20261201T135950Z → 20991231T235900Z` 和 VIN。
    /// 也就是说**材料已经落到本机了**。
    ///
    /// 但 `keytore/ingeek_keystore.ks` 的 data_store 仍是 0 行、`vin2ble` 也空。
    /// 那两个东西是「SDK 把钥匙登记进内存 + 别名表」，通常在连接车辆或走证书链时才建立，
    /// 不一定代表钥匙不能用。所以这里不去猜，直接把四个只读接口一次问清：
    ///   queryLocalKey:            同步返回本地钥匙对象（非 nil = SDK 认得）
    ///   secureKeyEnabled:…        钥匙是否可用
    ///   getSharedSecureKeys:…     钥匙列表（受限/分享型走这个）
    ///   vehicleConnectionStatus:  当前连接状态
    public func inspectLocalKey(vin: String, bleIdSuffix: String = "") async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        note("===== 本地钥匙自检（只读）=====")
        Self.installCrashGuard()
        Self.appendTrace("===== inspectLocalKey 开始 vin=\(Self.maskVin(vin)) =====")

        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        Self.retainForever(kit)
        _ = await bootstrap(kit: kit)
        Self.configureFeatureManager(protocolVersion: 1)

        let raw = bleIdSuffix.isEmpty ? IngeekVendorConstants.bleNameSuffix : bleIdSuffix
        let bleId = raw.hasPrefix("CHR") ? String(raw.dropFirst(3)) : raw
        if let vehicle = Self.makeVehicleProperty(vin: vin) {
            _ = Self.safeSet(vehicle, "bleId", bleId)
            Self.retainForever(vehicle)
            note("· 车辆对象 vin=\(Self.maskVin(vin)) bleId=\(bleId)")
        }

        guard let skClass = NSClassFromString("IngeekSecureKeyKit"),
              let sk = Self.callClass(skClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekSecureKeyKit 单例")
            return
        }
        Self.retainForever(sk)

        // ① 同步问本地钥匙。返回非 nil 就说明材料被 SDK 认领了。
        mark("queryLocalKey:（同步，只读）")
        let local = Self.callObject(sk, "queryLocalKey:", vin as NSString)
        if let local {
            Self.appendTrace("✓ queryLocalKey 返回：\(String(describing: local).prefix(600))")
            Self.dumpObjectFields(local, prefix: "本地钥匙字段")
        } else {
            note("· queryLocalKey 返回 nil（SDK 暂时不认为本机持有这把钥匙）")
        }

        // ② 钥匙是否可用。
        mark("secureKeyEnabled:success:failure:")
        let t0 = Date()
        let enabledSent = Self.callObjectsWithRawBlocks(
            sk, "secureKeyEnabled:success:failure:", args: [vin as NSString],
            success: { ptr in
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                IngeekVendorBridge.appendTrace("✓ secureKeyEnabled 成功（\(ms)ms，arg=\(IngeekVendorBridge.shortPointer(ptr))）")
            },
            failure: { ptr in
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                IngeekVendorBridge.appendTrace("✗ secureKeyEnabled 失败（\(ms)ms，arg=\(IngeekVendorBridge.shortPointer(ptr))）")
            })
        note(enabledSent ? "· 已查询钥匙可用性，等 8 秒" : "✗ secureKeyEnabled 接口调不到")
        if enabledSent { try? await Task.sleep(nanoseconds: 8_000_000_000) }

        // ③ 钥匙列表（受限/分享型）。
        //
        // ⚠️ 这里踩过致命坑：`getSharedSecureKeys:success:failure:` 的唯一参数**不是 VIN 字符串**，
        // 而是「查询条件字典」。反汇编链条：
        //   -[IngeekSecureKeyKit getSharedSecureKeys:success:failure:]      (imp 0x1792cc)
        //     └─ -[x0 getKeyListReqDataWithQueryCondition:]                (imp 0x2e4ac0)
        //          └─ 进门第一条就是 objectForKeyedSubscript:@"vinList"，
        //             随后依次读 keyStyle / keyStatus / pageNo / pageSize / pageFlag / startTime / endTime。
        // 类型编码只写 `v40@0:8@16@?24@?32`，`@` 不区分 NSString 和 NSDictionary，
        // 所以先前传 NSString 静态检查全过、真机直接抛
        //   -[NSIndirectTaggedPointerString objectForKeyedSubscript:] → NSInvalidArgumentException → SIGABRT。
        // 传字典后官方逻辑会自动补默认值（代码里有 `cbz` 分支回落到 keyStyle=6 之类的缺省），
        // 所以只给 vinList 就够，其余留空走默认。
        mark("getSharedSecureKeys:success:failure:")
        let t1 = Date()
        let query: NSDictionary = ["vinList": [vin]]
        let listSent = Self.callObjectsWithRawBlocks(
            sk, "getSharedSecureKeys:success:failure:", args: [query],
            success: { ptr in
                let ms = Int(Date().timeIntervalSince(t1) * 1000)
                IngeekVendorBridge.appendTrace("✓ getSharedSecureKeys 成功（\(ms)ms，arg=\(IngeekVendorBridge.shortPointer(ptr))）")
            },
            failure: { ptr in
                let ms = Int(Date().timeIntervalSince(t1) * 1000)
                IngeekVendorBridge.appendTrace("✗ getSharedSecureKeys 失败（\(ms)ms，arg=\(IngeekVendorBridge.shortPointer(ptr))）")
            })
        note(listSent ? "· 已查询钥匙列表，等 8 秒" : "✗ getSharedSecureKeys 接口调不到")
        if listSent { try? await Task.sleep(nanoseconds: 8_000_000_000) }

        // ④ 连接状态（不需要车边，未连接就是 0）。
        if let status = Self.callLong(sk, skClass, "vehicleConnectionStatus:", vin as NSString) {
            note("· vehicleConnectionStatus = \(status)")
        }

        Self.dumpKeyStore()
        Self.dumpKitMaps(kit, "自检之后")
        Self.dumpTaStore()
        note("===== 结束 =====")
    }

    /// 把 `Documents/ta/` 里和这个车相关的文件列出来（材料到底在不在，眼见为实）。
    private static func dumpTaStore() {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("ta")
        guard let items = try? fm.contentsOfDirectory(atPath: dir.path), !items.isEmpty else {
            appendTrace("· Documents/ta 目录为空")
            return
        }
        for name in items.sorted() {
            let path = dir.appendingPathComponent(name)
            var size = 0
            if let attrs = try? fm.attributesOfItem(atPath: path.path),
               let n = attrs[.size] as? Int { size = n }
            appendTrace("· Documents/ta/\(name) = \(size) 字节")
        }
    }

    // MARK: - op 31 辅助

    /// 取设备 TA 的 `teeId`，也就是 op 31 的 `teeUUID`。
    ///
    /// 服务器拿这个值对应的设备 RSA 公钥去加密钥匙材料（返回 `resData.encKey`，头部是 `INGEEK`），
    /// 私钥在 SDK 自己手里。所以必须用 SDK 那份，不能编——编了材料拉下来也解不开。
    ///
    /// 来源（反汇编 0xd6550 附近）：`-[IngeekTAManager ta]` → `-[ta taInfo]` → `-[taInfo teeId]`。
    /// `ta` / `taInfo` 两跳的类归属在 otool 元数据里不唯一，这里把几种可能都探一遍。
    private static func resolveTeeId(kit: NSObject?) -> String? {
        var holders: [(String, NSObject)] = []
        if let cls = NSClassFromString("IngeekTAManager"),
           let manager = callClass(cls, "sharedInstance") as? NSObject {
            retainForever(manager)
            holders.append(("IngeekTAManager", manager))
        }
        if let kit { holders.append(("DigitalKeyKit", kit)) }

        for (label, holder) in holders {
            for taKey in ["ta", "ta_"] {
                guard let ta = callObject(holder, taKey) as? NSObject else { continue }
                retainForever(ta)
                appendTrace("· \(label).\(taKey) → \(NSStringFromClass(type(of: ta)))")
                if let value = callObject(ta, "teeId") as? String, !value.isEmpty {
                    appendTrace("· teeId 取自 \(label).\(taKey).teeId（\(value.count) 字符）")
                    return value
                }
                for infoKey in ["taInfo", "info"] {
                    guard let info = callObject(ta, infoKey) as? NSObject else { continue }
                    retainForever(info)
                    if let value = callObject(info, "teeId") as? String, !value.isEmpty {
                        appendTrace("· teeId 取自 \(label).\(taKey).\(infoKey).teeId（\(value.count) 字符）")
                        return value
                    }
                }
            }
        }
        appendTrace("· 没找到 teeId：候选 \(holders.map(\.0).joined(separator: "/"))")
        return nil
    }

    /// 造一个「能装任意 JSON」的请求体对象。
    ///
    /// `keyRedownload:` 内部只认 `toJSONString`，所以动态建个类挂上这个方法，
    /// 返回我们拼好的 JSON 就行。字段以后要加，改这里即可，不用再找 SDK 的模型类。
    private static func makeRedownloadRequest(
        vin: String, deviceId: String, keyId: String, teeUUID: String
    ) -> NSObject? {
        let payload: [String: Any] = ["vin": vin, "deviceId": deviceId, "keyId": keyId, "teeUUID": teeUUID]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return nil }

        let className = "CheryRedownloadRequest"
        var cls: AnyClass? = NSClassFromString(className)
        if cls == nil {
            guard let newClass = objc_allocateClassPair(NSObject.self, className, 0) else { return nil }
            let getter: @convention(block) (NSObject) -> NSString = { obj in
                (objc_getAssociatedObject(obj, &redownloadPayloadKey) as? String ?? "{}") as NSString
            }
            class_addMethod(newClass, NSSelectorFromString("toJSONString"),
                            imp_implementationWithBlock(getter), "@@:")
            objc_registerClassPair(newClass)
            cls = newClass
        }
        guard let type = cls as? NSObject.Type else { return nil }
        let object = type.init()
        objc_setAssociatedObject(object, &redownloadPayloadKey, json, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return object
    }

    /// 数一下本机钥匙库里到底有没有东西。下载成功的话
    /// `keytore/ingeek_keystore.ks` 的 `data_store` / `key_alias` 会从 0 条变成非 0。
    private static func dumpKeyStore() {
        let fm = FileManager.default
        guard let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("keytore")
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else {
            appendTrace("· keytore 目录不存在")
            return
        }
        if items.isEmpty { appendTrace("· keytore 目录是空的") }
        for item in items {
            let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            appendTrace("· keytore/\(item.lastPathComponent) = \(size) 字节")
        }
    }

    // MARK: - 安全钥匙：查钥匙列表（官方 App 真正走的那条路）

    /// 问服务器「这个账号在这台车上有哪些钥匙」。
    ///
    /// 上一轮的结论要推翻：`fetchEnabledVirtualkey:success:failure:` 那个 selector
    /// 根本不在任何已加载的类上（`otool -oV` 把多张接口表混在一起，解析器被骗了），
    /// 所以日志里一直是「✗ 接口不可用」——**请求从来没真正发出去过**。
    /// 网络层只出现 SDK 自己发的 `00` / `102` / `110` 三个操作，
    /// 由此推出的「SDK 侧没有车辆档案」并不成立，真实情况是「根本没问过」。
    ///
    /// 这一版改用反汇编确认存在的真实接口：
    /// `-[IngeekSecureKeyKit getKeyListInternal:vinList:keyStyle:keyStatus:page:success:failure:]`
    /// 签名 `v72@0:8Q16@24Q32Q40q48@?56@?64`
    /// ——一个枚举 + vin 数组 + 三个数值 + 两个回调块。
    public func probeSecureKeyList(vin: String) async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        note("===== 查钥匙列表（SecureKeyKit 正式接口）=====")
        Self.installCrashGuard()

        // ① 先把数字钥匙初始化好：它负责拿 App-Token，并把 VCKUserInfo 单例填满。
        //    安全钥匙那边读的是同一个单例，所以这一步不能省。
        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        guard let token = await bootstrap(kit: kit) else {
            note("✗ 初始化未完成，查询中止")
            return
        }

        // ② 安全钥匙类
        guard let skClass = NSClassFromString("IngeekSecureKeyKit") else {
            note("✗ 运行时里没有 IngeekSecureKeyKit")
            return
        }
        note("✓ 找到 IngeekSecureKeyKit")

        // 直接把真实的接口清单打出来，省得下次再猜。
        Self.dumpSelectors(skClass, matching: "KeyList", label: "SecureKeyKit 的 KeyList 接口")
        Self.dumpSelectors(skClass, matching: "VinList", label: "SecureKeyKit 的 vinList 接口")

        let sk: NSObject
        if let shared = Self.callClass(skClass, "sharedInstance") as? NSObject {
            sk = shared
            note("✓ 取到 IngeekSecureKeyKit 单例")
        } else if let created = (skClass as? NSObject.Type)?.init() {
            sk = created
            note("· 没有 sharedInstance，改用 init 新建")
        } else {
            note("✗ 造不出 IngeekSecureKeyKit 实例")
            return
        }

        // ③ 初始化。回调里带错误，成功失败都能落盘。
        guard let config = Self.makeConfiguration() else {
            note("✗ 组不出 IngeekConfiguration")
            return
        }
        mark("初始化安全钥匙（initSecureKeyWithConfiguration:）")
        let started = Self.sendWithTwoBlocks(
            sk, skClass, "initSecureKeyWithConfiguration:success:failure:", arg: config,
            success: { result in
                IngeekVendorBridge.appendTrace(
                    "✓ 安全钥匙初始化成功：\(IngeekVendorBridge.clamp(IngeekVendorBridge.describe(result), 500))")
            },
            failure: { error in
                IngeekVendorBridge.appendTrace(
                    "✗ 安全钥匙初始化失败：\(IngeekVendorBridge.clamp(IngeekVendorBridge.describe(error), 500))")
            }
        )
        note(started ? "· 已发起初始化，等 5 秒" : "✗ 找不到 initSecureKeyWithConfiguration:success:failure:")
        if started { try? await Task.sleep(nanoseconds: 5_000_000_000) }

        if let flag = Self.callBool(sk, skClass, "initialized") {
            note("· initialized = \(flag != 0)")
        }

        // 安全钥匙有自己的 token 槽位，补一次，避免它内部还在用旧的空 token。
        if Self.resolve(skClass, "updateAppToken:") != nil {
            Self.sendObject(sk, skClass, "updateAppToken:", token as NSString)
            note("· 已补写 updateAppToken:")
        }

        // ④ 查列表。
        //
        // 关键修正：反汇编 `-styleListWithKeyStyle:` / `-statusListWithKeyStatus:`
        // 发现这两个参数不是枚举值，而是**位掩码**（bit0 → @1，bit1 → @2）。
        // 上一版传 0，SDK 组出来的是空数组，本地直接回 3000「抱歉，您的输入有误」，
        // 连一次 HTTP 都没发出去——所以那次的失败跟账号、钥匙、服务器都无关。
        for mask: UInt64 in [0, 1, 2, 3] {
            let style = Self.callObjectUInt(sk, skClass, "styleListWithKeyStyle:", mask)
            let status = Self.callObjectUInt(sk, skClass, "statusListWithKeyStatus:", mask)
            note("· 掩码 \(mask) → style=\(Self.clamp(Self.describe(style), 40))"
                 + " status=\(Self.clamp(Self.describe(status), 40))")
        }

        // 只在本地校验失败时才会秒回（2ms 量级），所以这里可以放心做小矩阵扫描：
        // 真发出去了就一定有网络往返（前面 op 00 用了 158ms），3 秒足够判定。
        var attempts: [(type: UInt64, style: UInt64, status: UInt64, page: Int64, label: String)] = []
        for type: UInt64 in [0, 1] {
            for pair: (UInt64, UInt64) in [(3, 3), (1, 1)] {
                attempts.append((type, pair.0, pair.1, 1,
                                 "type=\(type) style=\(pair.0) status=\(pair.1) page=1"))
            }
        }
        attempts.append((0, 1, 1, -1, "type=0 style=1 status=1 不分页"))

        var answered = false
        for attempt in attempts {
            let box = NSMutableArray()
            mark("getKeyListInternal:vinList:（\(attempt.label)）")
            let sent = Self.sendKeyListQuery(
                sk, skClass, "getKeyListInternal:vinList:keyStyle:keyStatus:page:success:failure:",
                type: attempt.type, vins: [vin] as NSArray,
                keyStyle: attempt.style, keyStatus: attempt.status, page: attempt.page,
                success: { result in
                    box.add("ok")
                    IngeekVendorBridge.appendTrace(
                        "✓ 钥匙列表返回：\(IngeekVendorBridge.clamp(IngeekVendorBridge.describe(result), 2000))")
                },
                failure: { error in
                    box.add("fail")
                    IngeekVendorBridge.appendTrace(
                        "✗ 钥匙列表失败：\(IngeekVendorBridge.clamp(IngeekVendorBridge.describe(error), 600))")
                }
            )
            guard sent else {
                note("✗ 找不到 getKeyListInternal:vinList:…")
                break
            }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if box.contains("ok") { answered = true; break }
        }

        // 兜底：绕开那三个数值参数，自己拼一份查询条件对象。
        // 属性名是从事类元数据里读出来的，`stytleList` 的拼写错误是 SDK 原文。
        if !answered {
            mark("兜底：自建 VCKGetKeyListReqData → getKeyListInternal:reqData:")
            if let req = Self.makeKeyListReqData(vin: vin) {
                let box = NSMutableArray()
                let sent = Self.sendKeyListWithReqData(
                    sk, skClass, "getKeyListInternal:reqData:success:failure:",
                    type: 0, req: req,
                    success: { result in
                        box.add("ok")
                        IngeekVendorBridge.appendTrace(
                            "✓ reqData 查询返回：\(IngeekVendorBridge.clamp(IngeekVendorBridge.describe(result), 2000))")
                    },
                    failure: { error in
                        box.add("fail")
                        IngeekVendorBridge.appendTrace(
                            "✗ reqData 查询失败：\(IngeekVendorBridge.clamp(IngeekVendorBridge.describe(error), 600))")
                    }
                )
                note(sent ? "· 已发出，等 8 秒" : "✗ 调不到 getKeyListInternal:reqData:")
                if sent { try? await Task.sleep(nanoseconds: 8_000_000_000) }
                if box.contains("ok") { answered = true }
            } else {
                note("✗ 造不出 VCKGetKeyListReqData")
            }
        }
        note(answered ? "· 至少有一次拿到了正常回调" : "· 以上都是本地报错，说明参数仍不对")

        // 再兜一层：数字钥匙类上还有个同族的 `getKeyListFromType:reqData:`。
        // 安全钥匙那边可能是只管「钥匙材料」，列表归数字钥匙这边管，两条都试不吃亏。
        if !answered {
            let box = NSMutableArray()
            mark("数字钥匙类：getKeyListFromType:reqData:success:failure:")
            if let req = Self.makeKeyListReqData(vin: vin),
               Self.sendKeyListWithReqData(
                   kit, kitClass, "getKeyListFromType:reqData:success:failure:",
                   type: 0, req: req,
                   success: { result in
                       box.add("ok")
                       IngeekVendorBridge.appendTrace(
                           "✓ getKeyListFromType 返回：\(IngeekVendorBridge.clamp(IngeekVendorBridge.describe(result), 2000))")
                   },
                   failure: { error in
                       box.add("fail")
                       IngeekVendorBridge.appendTrace(
                           "✗ getKeyListFromType 失败：\(IngeekVendorBridge.clamp(IngeekVendorBridge.describe(error), 600))")
                   }
               ) {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                if box.contains("ok") { answered = true }
            } else {
                note("✗ 数字钥匙类上没有 getKeyListFromType:reqData:")
            }
        }

        // ⑤ 查完再看映射表：SDK 若有车，`vin2ble` 会从空变成有值。
        Self.dumpKitMaps(kit, "查询后")
        if let mapping = Self.callObject(kit, "vin2ble") as? [String: Any], !mapping.isEmpty {
            for (key, value) in mapping {
                note("· 映射 \(Self.maskVin(key)) → \(Self.clamp(Self.describe(value), 160))")
            }
        } else {
            note("· vin2ble 仍为空")
        }

        note("===== 结束 =====")
    }

    // MARK: - 运行时反射

    /// 打印一个类（含 metaclass）上方法名里带某关键字的接口和类型编码。
    ///
    /// 之所以要它：之前两轮都是靠 `otool -oV` 推类归属，结果被「同一套 API 出现在
    /// 多个类的表里」骗了两次。运行时拿到的清单才是准的。
    private static func dumpSelectors(_ cls: AnyClass, matching keyword: String, label: String) {
        var lines: [String] = []
        func collect(_ target: AnyClass, _ scope: String) {
            var count: UInt32 = 0
            guard let list = class_copyMethodList(target, &count) else { return }
            defer { free(list) }
            for index in 0..<Int(count) {
                let method = list[index]
                let name = NSStringFromSelector(method_getName(method))
                guard name.contains(keyword) else { continue }
                let types = method_getTypeEncoding(method).map { String(cString: $0) } ?? "?"
                lines.append("\(scope)\(name) [\(types)]")
            }
        }
        collect(cls, "-")
        if let meta = object_getClass(cls) { collect(meta, "+") }
        appendTrace("· [\(label)] \(lines.count) 个")
        for line in lines.prefix(20) { appendTrace("    \(line)") }
    }

    /// 先按实例方法找，再按类方法找。
    ///
    /// `classMethods` 在 `otool -oV` 里可能是空的，靠静态分析分不清哪个是 `+`、哪个是 `-`，
    /// 所以运行时两个都试一遍。
    private static func resolve(_ cls: AnyClass, _ name: String)
        -> (imp: IMP, sel: Selector, isClass: Bool)? {
        let selector = NSSelectorFromString(name)
        if let method = class_getInstanceMethod(cls, selector) {
            return (method_getImplementation(method), selector, false)
        }
        if let method = class_getClassMethod(cls, selector) {
            return (method_getImplementation(method), selector, true)
        }
        return nil
    }

    /// 「一个对象参数 + 两个 block」，实例方法/类方法都能调。
    @discardableResult
    private static func sendWithTwoBlocks(
        _ target: AnyObject, _ cls: AnyClass, _ name: String, arg: AnyObject?,
        success: @escaping @convention(block) (AnyObject?) -> Void,
        failure: @escaping @convention(block) (AnyObject?) -> Void
    ) -> Bool {
        guard let resolved = resolve(cls, name) else { return false }
        let receiver: AnyObject = resolved.isClass ? (cls as AnyObject) : target
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject, AnyObject) -> Void
        unsafeBitCast(resolved.imp, to: Fn.self)(
            receiver, resolved.sel, arg,
            unsafeBitCast(success, to: AnyObject.self),
            unsafeBitCast(failure, to: AnyObject.self)
        )
        return true
    }

    /// `(Q, @, Q, Q, q, block, block)` 这种七参签名，必须按 C 函数指针调。
    @discardableResult
    private static func sendKeyListQuery(
        _ target: AnyObject, _ cls: AnyClass, _ name: String,
        type: UInt64, vins: NSArray, keyStyle: UInt64, keyStatus: UInt64, page: Int64,
        success: @escaping @convention(block) (AnyObject?) -> Void,
        failure: @escaping @convention(block) (AnyObject?) -> Void
    ) -> Bool {
        guard let resolved = resolve(cls, name) else { return false }
        let receiver: AnyObject = resolved.isClass ? (cls as AnyObject) : target
        typealias Fn = @convention(c) (
            AnyObject, Selector, UInt64, AnyObject, UInt64, UInt64, Int64, AnyObject, AnyObject
        ) -> Void
        unsafeBitCast(resolved.imp, to: Fn.self)(
            receiver, resolved.sel, type, vins, keyStyle, keyStatus, page,
            unsafeBitCast(success, to: AnyObject.self),
            unsafeBitCast(failure, to: AnyObject.self)
        )
        return true
    }

    /// `(Q, block, block)` 之外还要先塞一个对象：`getKeyListInternal:reqData:success:failure:`。
    @discardableResult
    private static func sendKeyListWithReqData(
        _ target: AnyObject, _ cls: AnyClass, _ name: String, type: UInt64, req: NSObject,
        success: @escaping @convention(block) (AnyObject?) -> Void,
        failure: @escaping @convention(block) (AnyObject?) -> Void
    ) -> Bool {
        guard let resolved = resolve(cls, name) else {
            return false
        }
        let receiver: AnyObject = resolved.isClass ? (cls as AnyObject) : target
        typealias Fn = @convention(c) (
            AnyObject, Selector, UInt64, AnyObject, AnyObject, AnyObject
        ) -> Void
        unsafeBitCast(resolved.imp, to: Fn.self)(
            receiver, resolved.sel, type, req,
            unsafeBitCast(success, to: AnyObject.self),
            unsafeBitCast(failure, to: AnyObject.self)
        )
        return true
    }

    /// `(Q)` → 对象。`styleListWithKeyStyle:` / `statusListWithKeyStatus:` 都是这种形状。
    private static func callObjectUInt(
        _ target: AnyObject, _ cls: AnyClass, _ name: String, _ arg: UInt64
    ) -> AnyObject? {
        guard let resolved = resolve(cls, name) else { return nil }
        let receiver: AnyObject = resolved.isClass ? (cls as AnyObject) : target
        typealias Fn = @convention(c) (AnyObject, Selector, UInt64) -> AnyObject?
        return unsafeBitCast(resolved.imp, to: Fn.self)(receiver, resolved.sel, arg)
    }

    /// 自己拼一份 `VCKGetKeyListReqData`，绕开那三个数值参数。
    ///
    /// 属性名是从类元数据里读出来的：pageFlag / pageNo / pageSize /
    /// `stytleList`（这个拼写错误是 SDK 原文）/ statusList / vinList / vin / startTime / endTime。
    private static func makeKeyListReqData(vin: String) -> NSObject? {
        guard let cls = NSClassFromString("VCKGetKeyListReqData") as? NSObject.Type else {
            return nil
        }
        let req = cls.init()
        let fields: [(String, Any)] = [
            ("vinList", [vin] as NSArray),
            ("stytleList", [NSNumber(value: 1), NSNumber(value: 2)] as NSArray),
            ("statusList", [NSNumber(value: 1), NSNumber(value: 2)] as NSArray),
            ("pageFlag", false),
            ("pageNo", NSNumber(value: 0)),
            ("pageSize", NSNumber(value: 20))
        ]
        var accepted = 0
        for (key, value) in fields {
            if safeSet(req, key, value) { accepted += 1 }
        }
        appendTrace("· 自建查询条件写入 \(accepted)/\(fields.count) 个字段")
        return req
    }

    private static func callBool(_ target: AnyObject, _ cls: AnyClass, _ name: String) -> Int8? {
        guard let resolved = resolve(cls, name) else { return nil }
        let receiver: AnyObject = resolved.isClass ? (cls as AnyObject) : target
        typealias Fn = @convention(c) (AnyObject, Selector) -> Int8
        return unsafeBitCast(resolved.imp, to: Fn.self)(receiver, resolved.sel)
    }

    private static func sendObject(
        _ target: AnyObject, _ cls: AnyClass, _ name: String, _ arg: AnyObject?
    ) {
        guard let resolved = resolve(cls, name) else { return }
        let receiver: AnyObject = resolved.isClass ? (cls as AnyObject) : target
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        unsafeBitCast(resolved.imp, to: Fn.self)(receiver, resolved.sel, arg)
    }

    private static func callLong(
        _ target: AnyObject, _ cls: AnyClass, _ name: String, _ arg: AnyObject?
    ) -> Int64? {
        guard let resolved = resolve(cls, name) else { return nil }
        let receiver: AnyObject = resolved.isClass ? (cls as AnyObject) : target
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?) -> Int64
        return unsafeBitCast(resolved.imp, to: Fn.self)(receiver, resolved.sel, arg)
    }

    /// 所有已加载、类名里带 `Ingeek` 的类。
    private static func ingeekClassNames() -> [String] {
        var count: UInt32 = 0
        guard let list = objc_copyClassList(&count) else { return [] }
        defer { free(UnsafeMutableRawPointer(list)) }
        var names: [String] = []
        for index in 0..<Int(count) {
            let name = NSStringFromClass(list[index])
            if name.contains("Ingeek") { names.append(name) }
        }
        return names.sorted()
    }

    /// 扫全运行时，返回真正实现了某个 selector 的类名。
    ///
    /// `otool -oV` 会把不同类的接口表混在一起（上一版就是被这个坑了），
    /// 只有运行时 `class_getInstanceMethod` 的结果才是准的。
    ///
    /// 上一版用 `objc_copyClassList` 枚举进程里全部类再逐个 `class_getInstanceMethod`。
    /// build74 在 iOS 27 上直接踩了 Swift 运行时陷阱（SIGTRAP）：
    /// 崩溃栈 `swift_getObjectType → swift_dynamicCast → classes(implementing:)`，
    /// 位置正好在 `enableVirtualkey:` 之后调 op 35 的那一行。
    /// 原因是 `objc_copyClassList` 返回的类数组里有尚未 realize 的类（被 dlopen 的
    /// IngeekDK / Ares 镜像里的），Swift 侧把元素桥接成 `AnyClass` 时会去 retain，
    /// 碰到坏指针就 trap。同一段代码在 build73 没崩纯属运气，取决于列表顺序。
    ///
    /// 改成白名单直查：我们要找的这几个接口都落在已知类上（运行时逐个验证过），
    /// 没必要为了「发现未知类」去冒这个险。`dumpSelectors` 仍然能列出某类的全部方法。
    private static let knownRuntimeClasses = [
        "IngeekDigitalKeyKit",
        "IngeekSecureKeyKit",
        "IngeekFeatureManager",
        "IngeekCertificateManager",
        "IngeekInternalSessionDelegate",
        "IngeekVehicleManager",
        "IngeekKeyManager",
        "HttpDispatcher",
        "VCKHttpClient"
    ]

    private static func classes(implementing name: String) -> [String] {
        let selector = NSSelectorFromString(name)
        var found: [String] = []
        for className in knownRuntimeClasses {
            guard let cls = NSClassFromString(className) else { continue }
            let hasInstance = class_getInstanceMethod(cls, selector) != nil
            let hasClass = class_getClassMethod(cls, selector) != nil
            if hasInstance || hasClass { found.append(className) }
        }
        return found.sorted()
    }

    private static func sharedInstance(of className: String) -> NSObject? {
        guard let cls = NSClassFromString(className) else { return nil }
        return callClass(cls, "sharedInstance") as? NSObject
    }

    /// 组一份 `IngeekConfiguration`。数字钥匙和安全钥匙两个类都要它。
    private static func makeConfiguration() -> NSObject? {
        guard let session = CherySessionBridge.loadActive() else {
            appendTrace("✗ 组配置失败：没有登录态")
            return nil
        }
        guard let configClass = NSClassFromString("IngeekConfiguration") as? NSObject.Type else {
            appendTrace("✗ 组配置失败：找不到 IngeekConfiguration")
            return nil
        }
        let config = configClass.init()
        let values: [String: Any] = [
            "appId": IngeekVendorConstants.appID,
            "baseUrl": IngeekVendorConstants.baseURL,
            "companyId": IngeekVendorConstants.companyID,
            "appToken": session.sdkToken,
            "userId": session.dtspUserId,
            "mobile": session.phone,
            "path": IngeekVendorConstants.apiPath,
            "deviceId": UIDevice.current.identifierForVendor?.uuidString ?? ""
        ]
        var accepted = 0
        for (key, value) in values where safeSet(config, key, value) { accepted += 1 }
        appendTrace("· 安全钥匙配置写入 \(accepted)/\(values.count) 个字段")
        return config
    }

    /// 打印 SDK 侧的几张表。只读，不触发任何逻辑。
    private static func dumpKitMaps(_ kit: NSObject, _ label: String) {
        for key in ["vin2ble", "vehicleDictionary", "vehicleStatus", "pendingKeys"] {
            if let value = callObject(kit, key) {
                appendTrace("· [\(label)] \(key) = \(clamp(describe(value), 700))")
            } else {
                appendTrace("· [\(label)] \(key) = 空")
            }
        }
    }

    /// VIN 只留头尾，日志外发时少暴露一点。
    private static func maskVin(_ vin: String) -> String {
        vin.count <= 6 ? vin : "\(vin.prefix(3))…\(vin.suffix(4))"
    }

    /// 调「一个对象参数 + 两个 block」的接口。
    ///
    /// `fetchEnabledVirtualkey:success:failure:` 的签名是 `v40@0:8@16@?24@?32`，
    /// Swift 的 `perform` 最多只能塞两个对象，所以直接取 IMP 当 C 函数调。
    private static func callWithTwoBlocks(
        _ receiver: NSObject, _ name: String, arg: AnyObject?,
        success: @escaping @convention(block) (AnyObject?) -> Void,
        failure: @escaping @convention(block) (AnyObject?) -> Void
    ) -> Bool {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: receiver), selector) else { return false }
        let okObject = unsafeBitCast(success, to: AnyObject.self)
        let errObject = unsafeBitCast(failure, to: AnyObject.self)
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject, AnyObject) -> Void
        let imp = method_getImplementation(method)
        unsafeBitCast(imp, to: Fn.self)(receiver, selector, arg, okObject, errObject)
        return true
    }

    // MARK: - block 生命周期（build97 SIGSEGV 的根因）

    /// `_Block_copy` 的函数指针。用 dlsym 拿，避免给 Swift 代码加隐式依赖。
    private typealias BlockCopyFn = @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?

    private static let blockCopyFn: BlockCopyFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_Block_copy") else { return nil }
        return unsafeBitCast(sym, to: BlockCopyFn.self)
    }()

    /// 把 block 显式拷到堆上并永久持有。
    ///
    /// 为什么必须自己拷：build97 崩在
    /// `$syXlSgIegg_AAIeyBy_TR`（reabstraction thunk）+ 0x24 的 `blr x21`。
    /// 那条 thunk 是：
    /// ```
    /// mov  x19, x1                              ; 回调参数
    /// ldp  x21, x20, [x0, #0x20]                ; 从 block 里取（闭包函数指针, 闭包环境）
    /// bl   _swift_retain_x20
    /// mov  x0, x19
    /// bl   _swift_unknownObjectRetain
    /// blr  x21                                  ; ← 崩在这，x21 是垃圾
    /// ```
    /// 而 SDK 在 `0x15e014` 处是 `ldr x8, [x0, #0x10]; blr x8`——
    /// 直接读 block 的 invoke 指针就调用，**没有 `Block_copy`**，
    /// 也就是把我们的 block 裸指针存了下来。
    ///
    /// Swift 的 block 字面量默认在栈上；`redownloadKey` 是 async 函数，
    /// 执行到 `await Task.sleep` 时整个帧会被搬到堆上、栈内存立刻复用，
    /// 于是 120ms 后 SDK 回调进来时，block 头里的 invoke 还在、
    /// 但 0x20 处的闭包环境已经被覆盖 → `blr` 到野地址。
    /// （`keyRedownload:success:failure:` 那条不崩，是因为 SDK 把 block 存进
    /// 请求对象时顺手做了拷贝。）
    ///
    /// 所以：凡是要交给 SDK 的 block，一律先 `_Block_copy` 到堆，再永久持有。
    private static func heapCopyBlock(_ block: AnyObject) -> AnyObject {
        guard let fn = blockCopyFn else {
            retainForever(block)
            return block
        }
        let raw = Unmanaged.passUnretained(block).toOpaque()
        guard let copied = fn(raw) else {
            retainForever(block)
            return block
        }
        // `_Block_copy` 返回 +1；这里不再释放，配合 retainForever 让它活到进程结束。
        let obj = unsafeBitCast(copied, to: AnyObject.self)
        retainForever(obj)
        return obj
    }

    /// 把回调带回来的指针**安全地**描述出来。
    ///
    /// 之前直接 `String(describing: arg)`：只要 SDK 传的不是对象就崩。
    /// 现在只在「确实是堆上的对象」时才去取描述，两道闸：
    /// ① `malloc_size` 认得这块内存（排除小整数、全局地址、栈地址）
    /// ② 首字（isa）能通过 `dladdr` 落到某个已加载镜像里（排除普通结构体）
    /// 两条都过才当对象，否则只打数值，绝不硬解引用。
    static func shortPointer(_ p: UnsafeMutableRawPointer?) -> String {
        guard let p else { return "nil" }
        let addr = UInt(bitPattern: p)
        guard addr > 0x1000, addr & 7 == 0, malloc_size(p) >= 16 else {
            return "\(addr)（非指针值）"
        }
        let isa = p.load(as: UInt.self)
        var info = Dl_info()
        guard isa > 0x10000, dladdr(UnsafeRawPointer(bitPattern: isa), &info) != 0 else {
            return String(format: "0x%llx（堆内存但首字不是类）", addr)
        }
        let obj = Unmanaged<AnyObject>.fromOpaque(p).takeUnretainedValue()
        return String(describing: obj).prefix(600).description
    }

    /// 同 `callObjectsWithTwoBlocks`，但回调参数按**裸指针**接收。
    ///
    /// 有些 SDK 回调会用非对象实参（错误码、结构体指针）回调；一旦闭包签名是
    /// `(AnyObject?)`，thunk 会无条件 `swift_unknownObjectRetain(x1)`，
    /// 传进来的若是小整数就直接 SIGSEGV。裸指针签名不做任何 retain，安全。
    private static func callObjectsWithRawBlocks(
        _ receiver: AnyObject, _ name: String, args: [AnyObject?],
        success: @escaping @convention(block) (UnsafeMutableRawPointer?) -> Void,
        failure: @escaping @convention(block) (UnsafeMutableRawPointer?) -> Void
    ) -> Bool {
        let selector = NSSelectorFromString(name)
        guard let cls = object_getClass(receiver),
              let method = class_getInstanceMethod(cls, selector) else { return false }
        let okObject = heapCopyBlock(unsafeBitCast(success, to: AnyObject.self))
        let errObject = heapCopyBlock(unsafeBitCast(failure, to: AnyObject.self))
        let imp = method_getImplementation(method)
        let a1: AnyObject? = args.count > 0 ? args[0] : nil
        let a2: AnyObject? = args.count > 1 ? args[1] : nil
        let a3: AnyObject? = args.count > 2 ? args[2] : nil
        switch args.count {
        case 0:
            typealias F = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> Void
            unsafeBitCast(imp, to: F.self)(receiver, selector, okObject, errObject)
        case 1:
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject, AnyObject) -> Void
            unsafeBitCast(imp, to: F.self)(receiver, selector, a1, okObject, errObject)
        case 2:
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject, AnyObject) -> Void
            unsafeBitCast(imp, to: F.self)(receiver, selector, a1, a2, okObject, errObject)
        default:
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?, AnyObject, AnyObject) -> Void
            unsafeBitCast(imp, to: F.self)(receiver, selector, a1, a2, a3, okObject, errObject)
        }
        return true
    }

    /// 调「两个对象参数 + 两个 block」的接口，例如
    /// `-[IngeekSecureKeyKit enableVirtualkey:bleId:ven:success:failure:]`（`v56@0:8@16@24@32@?40@?48`）。
    ///
    /// 这是 SDK 自己的「云端颁发」构造入口：内部 new 一个请求模型，
    /// 依次 `setVin:` / `setBleId:` / `setVen:`（反汇编 0x60388 逐条确认），
    /// 再交给 `enableSecurekey:success:failure:` 发 op 01。
    /// 参数个数必须和 SDK 的类型编码严格对齐。
    ///
    /// 这里踩过一个很贵的坑：`enableVirtualkey:bleId:ven:success:failure:` 的编码是
    /// `v56@0:8@16@24@32@?40@?48`，即 **3 个对象 + 2 个 block**。
    /// 先前只传了 2 个对象 + 2 个 block，寄存器整体错位一格，x6 是残留垃圾，
    /// SDK 进门第一件事就是 `objc_retain(x6)` → SIGSEGV（反汇编 0x79354/0x79358 可证）。
    /// 所以改成按参数个数分发，宁可多写几个分支，也不要让参数个数对不上。
    private static func callObjectsWithTwoBlocks(
        _ receiver: AnyObject, _ name: String, args: [AnyObject?],
        success: @escaping @convention(block) (AnyObject?) -> Void,
        failure: @escaping @convention(block) (AnyObject?) -> Void
    ) -> Bool {
        let selector = NSSelectorFromString(name)
        guard let cls = object_getClass(receiver),
              let method = class_getInstanceMethod(cls, selector) else { return false }
        let okObject = heapCopyBlock(unsafeBitCast(success, to: AnyObject.self))
        let errObject = heapCopyBlock(unsafeBitCast(failure, to: AnyObject.self))
        let imp = method_getImplementation(method)
        let a1: AnyObject? = args.count > 0 ? args[0] : nil
        let a2: AnyObject? = args.count > 1 ? args[1] : nil
        let a3: AnyObject? = args.count > 2 ? args[2] : nil
        switch args.count {
        case 0:
            typealias F = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> Void
            unsafeBitCast(imp, to: F.self)(receiver, selector, okObject, errObject)
        case 1:
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject, AnyObject) -> Void
            unsafeBitCast(imp, to: F.self)(receiver, selector, a1, okObject, errObject)
        case 2:
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject, AnyObject) -> Void
            unsafeBitCast(imp, to: F.self)(receiver, selector, a1, a2, okObject, errObject)
        default:
            typealias F = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?, AnyObject, AnyObject) -> Void
            unsafeBitCast(imp, to: F.self)(receiver, selector, a1, a2, a3, okObject, errObject)
        }
        return true
    }

    /// 把对象永久持有，防 SDK 回调时访问已释放的实例。
    ///
    /// build75 的崩溃（SIGSEGV，栈顶 `objc_retainAutoreleaseReturnValue`，
    /// 往下是 `IngeekDigitalKeyKit responseEnableDigitalKey:vin:` 和
    /// `VCKHttpClient handleResponseHandler:...`）就发生在 `===== 结束 =====`
    /// 之后几秒——正是 `openDigitalKey` 返回、局部变量 `vehicle` 被释放的时刻。
    ///
    /// SDK 的 `vehicleDictionary` 会把 `[vin: vehicle]` 记下来（日志里能看到
    /// `<YOUR_VIN> = "<IngeekVehicleProperty: 0x1280131b0>"`），
    /// 但那份引用不是强引用，网络回调一进来就是野指针。所以这里永久持有，
    /// 宁可漏几十字节内存。
    private static var retainedObjects: [AnyObject] = []

    private static func retainForever(_ object: AnyObject) {
        retainedObjects.append(object)
    }

    /// 用系统 URLSession 打一次云端，判断「TLS 错误」到底是网络环境还是代码问题。
    ///
    /// build75 的 SDK 日志里，op 00 / 102 / 110 全部报
    /// `NSURLErrorDomain Code=4000 "TLS错误导致安全连接失败。"`，
    /// 耗时分别 3s / 6s / 9s（翻倍重试后放弃）。而我们自己用 URLSession 发同一域名
    /// 的 op 97 曾经拿到过 HTTP 200。所以每次开通前先自测一次，把两边结果放在一起看。
    private static func probeNetwork() async -> String {
        // 地址从下发配置拼，不再写字面量：发行版里 baseURL 为空时这里直接返回，
        // 也就不会把完整业务地址留在二进制里。
        let raw = IngeekVendorConstants.baseURL + IngeekVendorConstants.apiPath
        guard let url = URL(string: raw), url.host != nil else {
            return raw.isEmpty ? "未配置业务地址（发行版正常现象）" : "URL 非法"
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        request.timeoutInterval = 8
        let started = Date()
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let cost = Int(Date().timeIntervalSince(started) * 1000)
            return "HTTP \(code) / \(cost)ms"
        } catch {
            let cost = Int(Date().timeIntervalSince(started) * 1000)
            return "失败 / \(cost)ms / \(error.localizedDescription)"
        }
    }

    /// 调返回 `long long` 的接口（`q24@0:8@16`）。
    private static func callLong(_ receiver: NSObject, _ name: String, _ arg: AnyObject?) -> Int64? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: receiver), selector) else { return nil }
        typealias Fn1 = @convention(c) (AnyObject, Selector, AnyObject?) -> Int64
        let imp = method_getImplementation(method)
        return unsafeBitCast(imp, to: Fn1.self)(receiver, selector, arg)
    }

    private static func makeSupportJSON(model: String, fields: [(String, String)]) -> String {
        let items = fields.map { pair -> String in
            let key = pair.0.replacingOccurrences(of: "\"", with: "\\\"")
            let value = pair.1.replacingOccurrences(of: "\"", with: "\\\"")
            return "{\"key\":\"\(key)\",\"value\":\"\(value)\",\"comment\":\"\"}"
        }
        let body = items.joined(separator: ",")
        return """
        {"msg":"成功","success":true,"data":[{"appId":"\(IngeekVendorConstants.appID)","model":"\(model)","sdkList":[\(body)],"commandList":[],"vehicleStatus":[]}]}
        """
    }

    /// 生成一份能被 `-[IngeekFeatures initWithData:error:]` 吃进去的车辆功能配置。
    ///
    /// schema（全部来自 SDK 的 ObjC 元数据，不是猜的）：
    /// ```
    /// IngeekFeatures    { msg, success, data: [IngeekFeatureData] }
    /// IngeekFeatureData { appId, model, sdkList:[IngeekFeatureListItem],
    ///                     commandList:[IngeekCommandListItem],
    ///                     vehicleStatus: IngeekVehicleStatusEx }   ← 是对象，不是数组
    /// IngeekVehicleStatusEx { meta: IngeekVehicleMeta, items:[IngeekVehicleStatusItem] }
    /// IngeekVehicleMeta { version, headerLength, length, littleEndian }
    /// ```
    /// 之前诊断里把 `vehicleStatus` 塞成空数组是错的，所以 `vehicleStatusLength` 一直是 0。
    /// `meta.length = 117` 对应车端实推的状态数据长度（SDK 日志里 26 次全是 117 B）。
    ///
    /// ⚠️ 12-02 实测：`vehicleStatusLength` 确实读回 117 了，但
    /// `+[IngeekAdapter parse:]` 仍然报 `config length: 14 bytes`。那个 14 不是
    /// meta.length，而是 `items` 为空时 SDK 只按头部算出来的「字段模板长度」。
    /// 要让这行错消失，得把 117 字节帧的字段表（名/偏移/长度）补齐，需要先反解帧布局。
    /// 而钥匙本身（会话在 = 车端放行）不依赖解析结果，所以这里保持空 items ——
    /// 不要为了消一行日志去动整份配置，setSupportJson 一旦被拒就是全盘连不上。
    /// commandList / items 暂留空：这一步的目的只是让状态长度校验通过、把该车型登记进
    /// featureDataInfo，从而消掉解析错误与随之而来的超时重连；指令表要拿到官方配置再补。
    private static func makeVehicleConfigJSON() -> String {
        let sdkList: [[String: Any]] = [
            ["key": "blePeripheralPrefix", "value": "CHR", "comment": ""],
            ["key": "bleNameType", "value": "2", "comment": ""],
            ["key": "bleLocationType", "value": "2", "comment": ""],
            ["key": "bleMtuSize", "value": "180", "comment": ""],
            ["key": "advertisingType", "value": "1", "comment": ""],
            ["key": "protocolVersion", "value": "0", "comment": ""],
            ["key": "activationMode", "value": "2", "comment": ""]
        ]
        func entry(_ model: String) -> [String: Any] {
            [
                "appId": IngeekVendorConstants.appID,
                "model": model,
                "sdkList": sdkList,
                "commandList": [],
                "vehicleStatus": [
                    "meta": ["version": 0, "headerLength": 0, "length": 117, "littleEndian": true],
                    "items": []
                ]
            ]
        }
        // 两个 model 都登记：JX63_KP02 是真实 modelCode，旧值是 vehicleTypeOutSideCode，
        // SDK 在不同路径上都可能拿来查表，都给上就不会报 "Not found config data"。
        let root: [String: Any] = [
            "msg": "成功", "success": true,
            "data": [entry("JX63_KP02"),
                     entry("T1G_SQRF4J16C_7DCT_China_Comfortable_TigerFace")]
        ]
        guard let bytes = try? JSONSerialization.data(withJSONObject: root),
              let text = String(data: bytes, encoding: .utf8) else { return "" }
        return text
    }

    /// 主包里到底有没有官方 `IngeekDK.bundle`。
    ///
    /// `-[IngeekFeatureManager loadBundle]`（imp 0x91624）第一件事就是
    /// `[[NSBundle mainBundle] pathForResource:@"IngeekDK" ofType:@"bundle"]`，
    /// 拿不到就整段跳过 —— 于是 `featureDataInfo` / `commandToObject` / `vehicleStatus`
    /// 全空：指令取不到 commandValue（"unsupport command enum"），
    /// 车端 117 字节状态帧报 "length error, config length: 0 bytes"。
    /// 网络兜底 `requestConfiguration` 走的是已下线的 `test-dk.ingeek.com:8777`。
    ///
    /// 这里只做只读盘点：bundle 里有哪些文件、`ingeek_config` 里登记了哪些车型。
    static func inspectBundledDKConfig() -> (files: [String], models: [String], bytes: Int)? {
        guard let url = Bundle.main.url(forResource: "IngeekDK", withExtension: "bundle") else { return nil }
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
        var models: [String] = []
        var bytes = 0
        // 官方 bundle 里的配置文件名就是 ingeek_config（无扩展名，内容是 JSON），
        // 也可能存在带上车型/版本后缀的变体，所以按前缀扫。
        for name in files where name.hasPrefix("ingeek_config") {
            let path = url.appendingPathComponent(name).path
            guard let data = fm.contents(atPath: path) else { continue }
            bytes = max(bytes, data.count)
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["data"] as? [[String: Any]] else { continue }
            for item in list {
                if let model = item["model"] as? String, !model.isEmpty, !models.contains(model) {
                    models.append(model)
                }
            }
        }
        return (files, models, bytes)
    }

    /// 打印 `features.data` 里第一条的字段，确认解析到底有没有吃到我们的 JSON。
    private static func dumpFeatures(_ label: String) {
        guard let cls = NSClassFromString("IngeekFeatureManager"),
              let manager = callClass(cls, "sharedInstance") as? NSObject,
              let raw = ivarObject(manager, "features"),
              let features = raw as? NSObject else {
            appendTrace("· [\(label)] features = 空")
            return
        }
        appendTrace("· [\(label)] features = \(clamp(describe(features), 200))")
        guard let data = callObject(features, "data") as? [Any], !data.isEmpty else {
            appendTrace("· [\(label)] features.data 为空")
            return
        }
        appendTrace("· [\(label)] features.data 有 \(data.count) 条")
        if let first = data.first as? NSObject {
            for key in ["model", "appId"] {
                appendTrace("· [\(label)] 条目的 \(key) = \(clamp(describe(callObject(first, key)), 120))")
            }
            if let list = callObject(first, "sdkList") as? [Any] {
                appendTrace("· [\(label)] 条目 sdkList \(list.count) 项")
            }
        }
    }

    /// 打印 FeatureManager 的全部 ivar（不含 setter），用来对比「哪些值被配置改掉了」。
    private static func dumpFeatureManager(_ label: String) {
        guard let cls = NSClassFromString("IngeekFeatureManager"),
              let manager = callClass(cls, "sharedInstance") as? NSObject else { return }
        var count: UInt32 = 0
        guard let list = class_copyIvarList(type(of: manager), &count) else { return }
        defer { free(list) }
        var parts: [String] = []
        for index in 0..<Int(count) {
            guard let ptr = ivar_getName(list[index]) else { continue }
            let name = String(cString: ptr)
            guard let value = ivarObject(manager, name) else { continue }
            let text = clamp(describe(value), 60)
            parts.append("\(name)=\(text)")
        }
        appendTrace("· [\(label)] FeatureManager：\(parts.joined(separator: " "))")
    }

    /// 直接读 ivar。KVC 碰到不存在的 key 会抛 NSUnknownKeyException，这里避开。
    private static func ivarObject(_ object: NSObject, _ name: String) -> AnyObject? {
        guard let ivar = class_getInstanceVariable(type(of: object), "_" + name),
              let encodingPtr = ivar_getTypeEncoding(ivar) else { return nil }
        guard String(cString: encodingPtr).hasPrefix("@") else { return nil }
        let value: Any? = object_getIvar(object, ivar)
        return value as AnyObject?
    }

    /// 打印 FeatureManager 的两张配置表。
    private static func dumpConfigTables(_ label: String) {
        guard let cls = NSClassFromString("IngeekFeatureManager"),
              let manager = callClass(cls, "sharedInstance") as? NSObject else { return }
        for key in ["features", "multipleModels", "bleFeaturesMap"] {
            guard let value = ivarObject(manager, key) else {
                appendTrace("· [\(label)] \(key) = 空")
                continue
            }
            var detail = describe(value)
            if let dict = value as? [String: Any], dict.count > 6 {
                detail = "\(dict.count) 项：" + dict.keys.sorted().prefix(6).joined(separator: ",") + "…"
            }
            appendTrace("· [\(label)] \(key) = \(clamp(detail, 260))")
        }
    }

    /// 把 SDK 自己那份日志里跟「连接结果」有关的行摘到我们的 trace。
    ///
    /// `VCKLog/com.ingeek.secureKeyKit.log1.log` 会写到 1MB 以上，每次拉全量人工翻太慢；
    /// 这里只读尾部 120KB，挑出能直接判定「连没连上 / 认证过没过 / 为什么断」的行。
    /// 只读，不改 SDK 任何状态。
    /// SDK 日志会滚动：log1 写满后新建 log2、log3……固定读 log1 会拿到上一次的旧记录。
    /// 按修改时间取最新的那个，摘要才对得上本次连接。
    private static func latestSdkLogFile() -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let dir = docs.appendingPathComponent("VCKLog")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("com.ingeek.secureKeyKit.log") }
            .max { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da < db
            }
    }

    /// 本次连接发起之后，SDK 日志里有没有出现「握手成功」。
    /// `vehicleConnectionStatus` / SK状态 反映的是控制会话而不是 BLE 链路，
    /// 实测连上并握手成功时它仍是 1/0，所以判断连接要看 SDK 自己的日志。
    private static func sdkHandshakeSucceeded(since: Date) -> Bool {
        guard let path = latestSdkLogFile()?.path,
              let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return false }
        let want = min(size, 40_000)
        guard (try? handle.seek(toOffset: size - want)) != nil,
              let data = try? handle.read(upToCount: Int(want)),
              let text = String(data: data, encoding: .utf8) else { return false }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        let floor = since.addingTimeInterval(-2)
        for line in text.split(separator: "\n") where line.contains("Handshake successfully") {
            // 行首固定是 "[2026-12-02 17:29:49.178]-..."
            let head = line.prefix(20)
            guard head.count == 20,
                  let stamp = fmt.date(from: String(head.dropFirst())) else { continue }
            if stamp >= floor { return true }
        }
        return false
    }

    private static func appendSdkLogDigest() {
        guard let path = latestSdkLogFile()?.path else { return }
        appendTrace("· SDK 日志文件：\(URL(fileURLWithPath: path).lastPathComponent)")
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 0 else { return }
        let want = min(size, 120_000)
        guard (try? handle.seek(toOffset: size - want)) != nil,
              let data = try? handle.read(upToCount: Int(want)),
              let text = String(data: data, encoding: .utf8) else { return }
        let keywords = [
            "Connect to vehicle consume time", "didDisconnectCallback:",
            "Section: Auth", "Section: Session", "Vehicle status length error",
            "BLE connect peripheral failed", "Connect to BLE failed",
            "BLE status: Broken", "receive vehicle status:", "Not found config data",
            "Request lite auth mode", "Handshake successfully", "auto connect to vehicle",
            "update vehicle property", "Start auto connect to vehicle", "Prepare auto connect",
            "startConnectingSlaveBles", "connectWithSlaveBles", "slaveBle", "Handshake auth passed",
            "Handshake session passed", "disable lite mode"
        ]
        let picked = text.split(separator: "\n").filter { line in
            keywords.contains { line.contains($0) }
        }.suffix(18)
        if picked.isEmpty {
            appendTrace("· SDK 日志摘要：尾部 120KB 内无连接相关记录")
            return
        }
        appendTrace("· —— SDK 原生日志摘要（最近 \(picked.count) 条）——")
        for line in picked {
            appendTrace("· SDK | \(clamp(String(line).trimmingCharacters(in: .whitespaces), 220))")
        }
    }

    private static func callInt(_ receiver: NSObject, _ name: String, _ arg: AnyObject? = nil) -> Int64? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: receiver), selector) else { return nil }
        let imp = method_getImplementation(method)
        if let arg {
            typealias Fn1 = @convention(c) (AnyObject, Selector, AnyObject?) -> Int64
            return unsafeBitCast(imp, to: Fn1.self)(receiver, selector, arg)
        }
        typealias Fn0 = @convention(c) (AnyObject, Selector) -> Int64
        return unsafeBitCast(imp, to: Fn0.self)(receiver, selector)
    }

    /// 把登录态灌进 SDK：初始化 + 用户 + token。
    /// 只发 00（本机身份注册），**不会触发 35/31**，所以不消耗领料配额。
    private func bootstrap(kit: NSObject) async -> String? {
        do {
            guard let session = CherySessionBridge.loadActive() else {
                note("✗ 没有登录态，先回主界面刷新一次车辆列表")
                return nil
            }
            let token = session.sdkToken
            let userId = session.dtspUserId
            let phone = session.phone
            note("✓ 登录态：手机尾号 \(phone.suffix(4))，token \(token.count) 字符，userId \(userId)")

            guard let configClass = NSClassFromString("IngeekConfiguration") as? NSObject.Type else {
                note("✗ 找不到 IngeekConfiguration")
                return nil
            }
            let config = configClass.init()
            let values: [String: Any] = [
                "appId": IngeekVendorConstants.appID,
                "baseUrl": IngeekVendorConstants.baseURL,
                "companyId": IngeekVendorConstants.companyID,
                "appToken": token,
                "userId": userId,
                "mobile": phone,
                "path": IngeekVendorConstants.apiPath,
                "deviceId": UIDevice.current.identifierForVendor?.uuidString ?? ""
            ]
            note("· 待填字段：\(values.keys.sorted().joined(separator: "/"))")
            mark("写 IngeekConfiguration（逐字段查 setter）")
            var accepted = 0
            for (key, value) in values where Self.safeSet(config, key, value) { accepted += 1 }
            note("✓ IngeekConfiguration 写入 \(accepted)/\(values.count) 个字段")
            note("· 接口地址：\(IngeekVendorConstants.baseURL)\(IngeekVendorConstants.apiPath)")

            mark("调 initWithConfiguration:（SDK 初始化，最易崩的一步）")
            Self.callVoid(kit, "initWithConfiguration:", config)
            note("✓ initWithConfiguration: 返回")

            // init 内部还要跑 TA 初始化，紧接着调 updateAppToken: 会拿到
            // "Update app token before sdk init"（真机日志已见）。给它一点时间。
            try? await Task.sleep(nanoseconds: 1_500_000_000)

            // updateUser: 内部读 userId / mobile / baseUrl / path，
            // 并直接取 [VCKUserInfo sharedInstance]，所以填单例即可。
            if let userClass = NSClassFromString("VCKUserInfo"),
               let user = Self.callClass(userClass, "sharedInstance") as? NSObject {
                mark("写 VCKUserInfo 单例")
                // VCKUserInfo 只有 userId / mobile / appToken 这几个，
                // 把 8 个 key 全灌进去会抛 NSUnknownKeyException 直接闪退。
                var accepted = 0
                for (key, value) in values where Self.safeSet(user, key, value) { accepted += 1 }
                note("✓ VCKUserInfo 写入 \(accepted)/\(values.count) 个字段")
                mark("调 updateUser:")
                Self.callVoid(kit, "updateUser:", user)
                note("✓ updateUser: 返回")
            }

            if kit.responds(to: NSSelectorFromString("updateAppToken:")) {
                mark("调 updateAppToken:")
                Self.callVoid(kit, "updateAppToken:", token as NSString)
                note("✓ updateAppToken: 返回")
            }

            // —— 安全初始化（这一步缺了，后面全废）——
            //
            // 只调 `initWithConfiguration:` 是不够的：反汇编 0x26fa28 显示它只做
            // 字段校验（appId / userId / baseUrl / mobile）并发出初始化请求，
            // 真正把 `-[IngeekSecureKeyKit initialized]`（读 ivar +0x8 的 bit0）置 YES 的，
            // 是网络回调 `-[IngeekSecureKeyKit didInitDigitalKey:info:]`（imp 0x148ffc）里的
            // block_invoke → `setInitialized:YES`（0xfa64c 是全局唯一调用点）。
            //
            // 而登记这条回调链的唯一入口，就是
            // `-[IngeekSecureKeyKit initSecureKeyWithConfiguration:success:failure:]`（imp 0x424f0）：
            // 它把 success/failure 存起来，再转手调 `[[IngeekDigitalKeyKit sharedInstance] initWithConfiguration:]`。
            // 不经过它，`queryLocalKey:` / `secureKeyEnabled:` / `getSharedSecureKeys:`
            // 一律同步返回 `IngeekDomain 1010「未安全初始化」`（抛点 0x2d9f0）。
            mark("调 initSecureKeyWithConfiguration:（安全初始化，唯一置位入口）")
            let initFlag = InitSignal()
            if let skClass = NSClassFromString("IngeekSecureKeyKit"),
               let sk = Self.callClass(skClass, "sharedInstance") as? NSObject {
                Self.retainForever(sk)
                let t = Date()
                let sent = Self.callObjectsWithRawBlocks(
                    sk, "initSecureKeyWithConfiguration:success:failure:", args: [config],
                    success: { ptr in
                        let ms = Int(Date().timeIntervalSince(t) * 1000)
                        IngeekVendorBridge.appendTrace("✓ initSecureKey 成功（\(ms)ms，arg=\(IngeekVendorBridge.shortPointer(ptr))）")
                        initFlag.ok = true
                    },
                    failure: { ptr in
                        let ms = Int(Date().timeIntervalSince(t) * 1000)
                        IngeekVendorBridge.appendTrace("✗ initSecureKey 失败（\(ms)ms，arg=\(IngeekVendorBridge.shortPointer(ptr))）")
                        initFlag.ok = false
                    })
                if sent {
                    note("· 已发起安全初始化，等回调（最多 20 秒）")
                    for _ in 0..<100 where !initFlag.done {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                    // 即使没收到回调也读一次 initialized，眼见为实。
                    if let flag = Self.callBoolNoArg(sk, "initialized") {
                        note(flag != 0 ? "✓ secureKeyKit.initialized = true" : "✗ secureKeyKit.initialized = false")
                    }
                    if !initFlag.done {
                        note("· 20 秒内没有收到安全初始化回调")
                    }
                } else {
                    note("✗ 取不到 initSecureKeyWithConfiguration:")
                }
            } else {
                note("✗ 取不到 IngeekSecureKeyKit 单例")
            }

            // —— 车辆功能配置（缺这一块，SDK 就解析不了车端状态、也发不出指令）——
            //
            // SDK 启动时 loadBundle 找主包里的 IngeekDK.bundle；
            // requestConfiguration 拉的是 http://test-dk.ingeek.com:8777/idk-config/item/sdk/list/<appId>
            // （实测 502 不可达）。两者都没有，featureDataInfo / commandToObject / vehicleStatus 全空，
            // 车端每 10 秒推来的 117 字节状态在 +[IngeekAdapter parse:] 报
            //   "Vehicle status length error, config length: 0 bytes, data length: 117 bytes"
            // 并伴随连接超时断开 / 自动重连（SDK 原生日志里反复出现）。
            //
            // 只有**没有**官方 bundle 时才退回猜测配置（makeVehicleConfigJSON）：
            // 有真配置就绝不覆盖，猜测值会把 commandList 清空。
            mark("检查 IngeekDK.bundle（SDK 唯一的正常配置来源）")
            var bundledModels: [String] = []
            if let info = Self.inspectBundledDKConfig() {
                note("✓ 已在主包：\(Self.clamp(info.files.joined(separator: " "), 200))")
                if info.bytes > 0 {
                    let list = info.models.isEmpty ? "（没解析出机型）" : info.models.prefix(10).joined(separator: ",")
                    note("  ingeek_config \(info.bytes) 字节 / \(info.models.count) 个机型：\(list)")
                } else {
                    note("  ✗ bundle 里没有可读的 ingeek_config")
                }
                bundledModels = info.models
            } else {
                note("✗ 主包里没有 IngeekDK.bundle —— 只能靠下面的猜测配置")
            }

            if let fmClass = NSClassFromString("IngeekFeatureManager"),
               let manager = Self.callClass(fmClass, "sharedInstance") as? NSObject {
                if bundledModels.isEmpty {
                    mark("注入车辆功能配置（setSupportJson: 猜测值）")
                    let json = Self.makeVehicleConfigJSON()
                    if let ok = Self.callFlag(manager, "setSupportJson:", json as NSString) {
                        note("  setSupportJson: → \(ok != 0 ? "YES" : "NO")（\(json.count) 字符）")
                    } else {
                        note("  ✗ 不响应 setSupportJson:")
                    }
                } else {
                    mark("用官方配置选车型（不覆盖 commandList）")
                }
                // 车型：优先用配置里真有的那个，避免 "Not found config data"。
                // 首选值随下发配置走（不同车可能是不同 modelCode）。
                let preferred = IngeekVendorConstants.vehicleModel
                let model = bundledModels.contains(preferred) ? preferred : (bundledModels.first ?? preferred)
                Self.callVoid(manager, "updateConfigurationWithVehicleModel:", model as NSString)
                note("  选车型 \(model)")
                if let len = Self.callInt(manager, "vehicleStatusLength") {
                    note("  vehicleStatusLength = \(len)（车端实推 117 字节）")
                }
                if let table = Self.ivarObject(manager, "featureDataInfo") {
                    let keys = (table as? [String: Any])?.keys.sorted().joined(separator: ",") ?? "?"
                    note("  featureDataInfo keys = \(Self.clamp(keys, 160))")
                }
                Self.dumpFeatures("bootstrap")
            } else {
                note("  ✗ 取不到 IngeekFeatureManager 单例")
            }
            return token
        } catch {
            note("✗ 读取登录态失败：\(error)")
            return nil
        }
    }

    /// 只读查询本地钥匙状态。**不调 35 / 31**，不会消耗领料配额。
    ///
    /// 目的：确认材料解出来没有、配没配过、bleId 能不能由 vin 推出来。
    /// 这几个接口的形参是 vin 字符串（types 里写明 `@16`），
    /// 和 `checkKeyStatus:` 要车辆对象不是一回事。
    public func queryLocalState(vin: String) async {
        guard !busy else { return }
        busy = true
        steps = []
        defer { busy = false }

        note("===== 只读查询 VIN 尾号 \(vin.suffix(4)) =====")
        Self.installCrashGuard()

        guard Self.ensureFrameworkLoaded(),
              let kitClass = NSClassFromString("IngeekDigitalKeyKit"),
              let kit = Self.callClass(kitClass, "sharedInstance") as? NSObject else {
            note("✗ 取不到 IngeekDigitalKeyKit 单例")
            return
        }
        guard await bootstrap(kit: kit) != nil else {
            note("✗ 初始化未完成，查询中止")
            return
        }

        let v = vin as NSString
        // 这三个的参数确实是 vin 字符串（反汇编里全是 +[NSString isEmpty:]、
        // taKeyId:、dataUsingEncoding: 这类字符串操作）。
        let stringFlags: [(String, String)] = [
            ("isPairedWithVin:", "是否已与车辆配对"),
            ("hasBleId:", "是否已解析出 bleId"),
            ("hasSlotNo:", "是否已分配车端槽位")
        ]
        for (name, label) in stringFlags {
            guard kit.responds(to: NSSelectorFromString(name)) else {
                note("· 不响应 \(name)")
                continue
            }
            if let flag = Self.callFlag(kit, name, v) {
                note("\(flag != 0 ? "✓" : "·") \(label)：\(flag != 0 ? "是" : "否")")
            } else {
                note("· \(name) 无返回")
            }
        }

        // canConnectWithLocalKey: 是个例外。反汇编 IngeekDK+0xa65f0：
        //   [x19 vin] → taKeyId: → keyExisted:
        // x19 就是它收到的参数，所以它要的是车辆对象。
        // 之前传字符串，崩在 `-[NSIndirectTaggedPointerString vin]`。
        if kit.responds(to: NSSelectorFromString("canConnectWithLocalKey:")) {
            if let vehicle = Self.makeVehicleProperty(vin: vin) {
                if let flag = Self.callFlag(kit, "canConnectWithLocalKey:", vehicle) {
                    note("\(flag != 0 ? "✓" : "·") 能否用本地钥匙连接：\(flag != 0 ? "是" : "否")（参数=车辆对象）")
                } else {
                    note("· canConnectWithLocalKey: 无返回")
                }
            } else {
                note("✗ 构造车辆对象失败，跳过 canConnectWithLocalKey:")
            }
        }

        if kit.responds(to: NSSelectorFromString("checkBleId:")) {
            if let ble = Self.callObject(kit, "checkBleId:", v) {
                note("✓ checkBleId: 返回 \(type(of: ble))")
                Self.dumpObject(ble, prefix: "· bleId")
            } else {
                note("· checkBleId: 返回空（vin 推不出 bleId）")
            }
        }

        if kit.responds(to: NSSelectorFromString("queryLocalKey:")) {
            if let key = Self.callObject(kit, "queryLocalKey:", v) {
                note("✓ queryLocalKey: 返回 \(type(of: key))")
                Self.dumpObject(key, prefix: "· 本地钥匙")
                // IngeekReturnValue 只有 error / value 两个字段，直接取 value 更直观
                if let box = key as? NSObject {
                    note("· 本地钥匙 value=\(Self.clamp(Self.describe(box.value(forKey: "value")), 600))")
                    note("· 本地钥匙 error=\(Self.clamp(Self.describe(box.value(forKey: "error")), 200))")
                }
            } else {
                note("· queryLocalKey: 返回空（本机可能没材料）")
            }
        }

        // SDK 内部维护的车辆字典，里面可能带 ven（激活接口 enableSecurekey:bleId:ven: 就缺这个）。
        // 两个都是无参只读属性。
        for name in ["vehicleDictionary", "vin2ble"] {
            guard kit.responds(to: NSSelectorFromString(name)) else { continue }
            if let value = Self.callObject(kit, name) {
                note("✓ \(name)：\(Self.clamp(Self.describe(value), 700))")
            } else {
                note("· \(name) 为空")
            }
        }
        note("===== 结束 =====")
    }

    /// 把一个模型对象的字段摊平打出来，省得反复猜类型。
    private static func dumpObject(_ value: AnyObject, prefix: String) {
        guard let object = value as? NSObject else {
            appendTrace("\(prefix)：\(describe(value))")
            return
        }
        let names = propertyNames(of: type(of: object))
        guard !names.isEmpty else {
            appendTrace("\(prefix)：\(describe(value))")
            return
        }
        var parts: [String] = []
        for name in names {
            if let field = object.value(forKey: name) {
                parts.append("\(name)=\(clamp(describe(field), 60))")
            }
        }
        appendTrace("\(prefix)：\(clamp(parts.joined(separator: " "), 700))")
    }

    private static func describe(_ value: Any?) -> String {
        guard let value else { return "nil" }
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        return String(describing: value)
    }

    /// 组一个 SDK 认的车辆对象。
    ///
    /// `checkKeyStatus:`、`connectVehicleWithProperty:` 这一类接口要的是车辆对象，
    /// 不是 vin 字符串：SDK 内部会对参数取 `.vin`，传字符串必崩（真机已复现）。
    /// 这里只填 SDK 真的声明了的属性，KVC 碰到不存在的 key 会抛异常。
    private static func makeVehicleProperty(vin: String) -> NSObject? {
        guard let cls = NSClassFromString("IngeekVehicleProperty") as? NSObject.Type else {
            appendTrace("✗ 找不到 IngeekVehicleProperty")
            return nil
        }
        let object = cls.init()
        let allowed = Set(propertyNames(of: cls))
        appendTrace("· IngeekVehicleProperty 可用属性：\(allowed.sorted().joined(separator: ","))")

        let fields: [String: Any] = [
            "vin": vin,
            // 车型编码必须是 `JX63_KP02`，之前填的 T1G_SQRF4J16C_7DCT_China_Comfortable_TigerFace 是错的。
            //
            // 两条独立证据：
            //   ① op 96 queryVehicleModel 服务器回答：{"vehicleModel":"JX63_KP02","vin":"<YOUR_VIN>"}
            //   ② car-manage/list 的 customerData 里 modelCode = "JX63_KP02"
            //
            // 而 T1G_SQRF4J16C_7DCT_China_Comfortable_TigerFace 是 `vehicleTypeOutSideCode`
            // （车型对外编码），不是 modelCode。填错会让 SDK 查不到配置表：
            //   [IngeekFeatureManager updateConfigurationWithVehicleModel:] Not found config data with the vehicle model: T1G_…
            // 结果 bleFeaturesMap / commandToObject 全空，等于 SDK 手里没有这台车的能力表。
            "vehicleModel": IngeekVendorConstants.vehicleModel,
            // SDK 自己的高层入口 -[IngeekDigitalKeyKit connectVehicle:withBleId:]
            // （imp 0x1c1590）在构造 IngeekVehicleProperty 后，第一条就是
            // `setSecureKeyPolicy: 1`（0x1c16a8 处 mov w2,#1），再才调
            // connectVehicleWithProperty:。第一次成功解锁那次的 SDK 日志也写着
            // `update vehicle property: ... secureKeyPolicy: 1`。
            // 我们以前没设这个字段，默认 0 → 车端只给轻量认证（requestLiteAuth），
            // 连得上、能读 117 字节状态，但不放行解锁/启动。
            "secureKeyPolicy": 1,
            "bleMac": "F1:C2:A5:D2:12:87",
            "bleNamePrefix": "CHR",
            "vehicleTypeName": "T1G_常规动力",
            "vehicleCode": "QR129"
        ]
        var filled: [String] = []
        for (key, value) in fields where allowed.contains(key) {
            object.setValue(value, forKey: key)
            filled.append(key)
        }
        appendTrace("· 车辆对象已填：\(filled.joined(separator: ","))")
        return object
    }

    private static func selectorNames(of cls: AnyClass, classMethod: Bool) -> [String] {
        let target: AnyClass? = classMethod ? object_getClass(cls) : cls
        guard let target else { return [] }
        var count: UInt32 = 0
        guard let list = class_copyMethodList(target, &count) else { return [] }
        defer { free(list) }
        return (0..<Int(count)).map { NSStringFromSelector(method_getName(list[$0])) }.sorted()
    }

    private static func propertyNames(of cls: AnyClass) -> [String] {
        var count: UInt32 = 0
        guard let list = class_copyPropertyList(cls, &count) else { return [] }
        defer { free(list) }
        return (0..<Int(count)).map { String(cString: property_getName(list[$0])) }.sorted()
    }

    private static func clamp(_ text: String, _ limit: Int = 900) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// 从 App 的 Frameworks 目录加载 IngeekDK。返回是否成功以及 dyld 的错误原文。
    private static func dlopenVendor() -> (ok: Bool, detail: String) {
        guard let frameworks = Bundle.main.privateFrameworksPath else {
            return (false, "取不到 Frameworks 目录")
        }
        let path = frameworks + "/IngeekDK.framework/IngeekDK"
        guard FileManager.default.fileExists(atPath: path) else {
            return (false, "文件不存在：\(path)")
        }
        guard dlopen(path, RTLD_NOW) != nil else {
            let raw = dlerror().map { String(cString: $0) } ?? "未知原因"
            // dyld 会把所有搜索路径逐个列出来，动辄上千字。真机上也只会剩一两条，
            // 这里压到 400 字，保证一屏能看清真正的原因。
            let reason = raw.count > 400 ? String(raw.prefix(400)) + "…" : raw
            return (false, "dlopen 失败：\(reason)")
        }
        return (true, "dlopen 成功")
    }
}

public enum IngeekVendorConstants {

    /// 当前生效的下发配置。`nil` 表示还没换到（冷启动第一秒，或拉取失败）。
    private static var live: DKProfile? { DKProfileStore.active }

    /// 严格模式下拿不到配置就返回空串 —— 广播名拼不出来，扫描永远匹配不上，
    /// 功能等于关闭。这是分享版的保护：别人没有授权账号就换不到配置。
    private static var strict: Bool { DKProfileStore.strictMode }

    // MARK: 兜底值（只在自己调试、且服务端不可达时生效）
    //
    // 发行版一律为空：厂商 SDK 不进包（见 ops/ios.sh 的 inject_vendor），
    // 旧直连路径在 UI 层也全部 #if !DIST_BUILD 掉了，运行时没有调用点。
    // 留着这些字面量只是把 AppId、公司号、账号级 keyId、TA 设备公钥一起
    // 写进 strings 输出——那是发行包里最容易被直接利用的几段。

    #if DIST_BUILD
    private static let fallbackAppID = ""
    private static let fallbackBaseURL = ""
    private static let fallbackCompanyID = ""
    private static let fallbackAPIPath = ""
    #else
    private static let fallbackAppID = "9b1668a095ad05c7"
    private static let fallbackBaseURL = "https://cloudrivechery.mychery.com"
    private static let fallbackCompanyID = "001014006"
    private static let fallbackAPIPath = "/cheryAppData/DKtrans/business"
    #endif

    /// 这个账号在这台车上那把钥匙的 keyId。
    ///
    /// 来源：op 35 queryKeyStatus 返回体解密——
    /// `{"keyId":"<YOUR_AUTHORIZED_KEY_ID>","type":2,"roleId":"ea49a72e…","needUpdate":0,"status":2}`
    /// `type=2` 是 LIMITED（受限/分享钥匙），跟 11-28 官方只读诊断里的
    /// 「记录类型 2=LIMITED、车主手机号匹配 0 条、接收手机号匹配 1 条」完全一致。
    ///
    /// 换了 4 组 deviceId / taUUID 去查，返回的 keyId 始终是这一个——
    /// 说明它是**账号级**的（一个账号在这台车上只有一把），不随设备变化。
    /// 发行版为空，正常从 `live?.keyId`（服务端下发）取。
    #if DIST_BUILD
    private static let fallbackKeyID = ""
    #else
    private static let fallbackKeyID = ""
    #endif

    /// 本机 TA 的设备公钥（`teeUUID`），从 12-02 那次 op 01 的明文报文里抓出来的。
    ///
    /// 只在运行时取不到 `IngeekTAManager.ta.teeId` 时兜底用。它不是随便编的：
    /// 服务器就是拿它加密 op 31 返回的钥匙材料（`resData.encKey` 头部 `INGEEK`），
    /// 对应私钥在 SDK 手里。所以对这台设备这个值是真有效的，换设备就会失效。
    ///
    /// 发行版为空：这段公钥直接暴露「服务器按哪把 TA 公钥封装材料」这条线索，
    /// 而发行版根本不走 dlopen 的 SDK，取不到也不需要兜底。
    #if DIST_BUILD
    public static let teeUUIDFallback = ""
    #else
    public static let teeUUIDFallback = ""
    #endif

    /// 车端 BLE 广播名的后缀（12 位十六进制）。
    ///
    /// 实车广播名 = `bleNamePrefix`(CHR) + 这个后缀。SDK 的连接流程是：
    ///   期望名 = "CHR" + bleId，扫描到同名的外围才发起连接。
    /// 之前我们拿 vin 当 bleId（因为 checkBleId: 无映射时直接回退 vin），
    /// 于是期望名成了 "CHR<YOUR_OWN_VALUE>"，永远匹配不上。
    ///
    /// 值来源：官方 App 那次 iOS 系统配对弹窗（"CHR" + 12 位后缀）。
    /// 具体值已迁到服务端 ops/dk-profiles.json，源码与二进制里都不再保留。
    ///
    /// ## 12-03 起这个值改由服务端按 VIN 下发
    ///
    /// 12-03 起这个值**只从服务端下发**，源码与二进制里都不再保留明文。
    ///
    /// 拿不到配置时这里是空串：广播名拼不出来 → 扫描永不匹配 → 功能自然关闭。
    /// 这正是分享版需要的效果——别人拿到包也没有那条能连上车的名字。
    private static let fallbackBleSuffix = ""

    // MARK: 对外（优先下发配置）

    public static var appID: String { live?.appId ?? fallbackAppID }
    public static var baseURL: String { live?.apiBase ?? fallbackBaseURL }
    public static var companyID: String { live?.companyId ?? fallbackCompanyID }
    public static var apiPath: String { live?.apiPath ?? fallbackAPIPath }
    public static var keyID: String {
        if let k = live?.keyId, !k.isEmpty { return k }
        return fallbackKeyID
    }
    public static var vehicleModel: String { live?.model ?? "JX63_KP02" }

    public static var bleNameSuffix: String {
        if let s = live?.bleSuffix, !s.isEmpty { return s }
        return strict ? "" : fallbackBleSuffix
    }

    /// 车端完整广播名。严格模式下没有配置返回空串（永不可匹配）。
    public static var bleFullName: String {
        if let p = live, !p.bleSuffix.isEmpty { return p.bleFullName }
        return strict ? "" : ("CHR" + fallbackBleSuffix)
    }

    /// RSSI 连接阈值，随配置下发（远端可调，不必发版）。
    public static var rssiThreshold: Int { live?.rssiThreshold ?? -78 }

    /// 状态字在 117 字节帧里的位置。
    public static var statusOffset: Int { live?.statusOffset ?? 8 }
    public static var statusLength: Int { live?.statusLength ?? 4 }
}

/// 崩溃信号处理器。
///
/// 必须是全局函数（不能捕获上下文），才能交给 `signal()` 当 C 函数指针用。
/// 只做三件事：把栈写进日志、恢复默认处理、重新抛出，好让系统照常生成崩溃报告。
private func cherySignalHandler(_ number: Int32) {
    var text = "💥 致命信号 \(number)"
    switch number {
    case SIGSEGV: text += " (SIGSEGV 野指针/野地址)"
    case SIGBUS:  text += " (SIGBUS 对齐/映射错误)"
    case SIGABRT: text += " (SIGABRT 主动 abort，多半是未捕获异常)"
    case SIGILL:  text += " (SIGILL 非法指令)"
    case SIGTRAP: text += " (SIGTRAP Swift 运行时陷阱)"
    case SIGFPE:  text += " (SIGFPE 算术异常)"
    default: break
    }
    text += "\n"
    for line in Thread.callStackSymbols.prefix(30) {
        text += "   \(line)\n"
    }
    IngeekVendorBridge.writeRaw(text)
    signal(number, SIG_DFL)
    raise(number)
}
#endif

/// 安全初始化回调的「信号位」。
///
/// `initSecureKeyWithConfiguration:success:failure:` 的 block 跑在 SDK 自己的网络/队列线程上，
/// 而调用方协程在轮询等待，两个线程都要读写，所以加锁；
/// `@unchecked Sendable` 是明确声明「同步由我自己负责」，不是忽略检查。
final class InitSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var _done = false
    private var _ok: Bool?

    /// 回调是否已经到达（成功或失败都算）。
    var done: Bool {
        lock.lock(); defer { lock.unlock() }
        return _done
    }

    /// 回调结果；赋值即表示回调已到达。
    var ok: Bool? {
        get { lock.lock(); defer { lock.unlock() }; return _ok }
        set { lock.lock(); _ok = newValue; _done = true; lock.unlock() }
    }
}

#endif
