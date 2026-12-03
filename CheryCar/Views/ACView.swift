import SwiftUI

/// 空调页 v109 整体重做（Lu 定，参照官方空调页构图、用本 App 设计语言）：
/// 上半部车内视角（同模型进座舱，见 InteriorSceneView），下半部一张大玻璃卡
/// ——中央大号温度数字（官方式滚轮观感：左右 ‹ › 步进、两侧半透明
/// 邻值）、底部三钮行（电源 / 前除霜 / 空气净化；v115 删卡头标题行、
/// 电源钮下移至此）。座椅按 Lu 指示不进本页（加热 / 通风留在控制页瓷砖）。
/// 命令面与 v94 一字未改（2026-11-29 08:39 抓包实证，统一端点
/// vehicleCommand/空调字段）：开关走 store.requestAirPower、调温走
/// store.requestAirTemperature（0.5 步进、16–30°、关时步进禁用），
/// 全部经现有 Store.requestAir 队列与 API.airCommand，本次只动展示层。
/// 前除霜 / 空气净化是诚实占位（Lu 2026-11-29 补的规格）：官方有此二钮，
/// 我们的参数未抓包——样式与真钮同套、带「待开放」角标，点击只弹
/// 「参数待抓包，暂不可用」，不发任何命令、不改任何状态，等抓包后接真协议。
/// 空调开时车内视角带出风口气流（展示层，只读 condition 的 空调字段）。
/// v111：卡片本体抽成 ACControlCard 与控制页浮层共用；v114 控制页
/// 改空带面板（点瓷砖相机不动、本卡出现在车模与九宫格之间）；本页
/// （VehicleControlView 入口）保留不动。
struct ACView: View {
    @EnvironmentObject private var store: AppStore
    /// v154：车模下载/缓存状态（内饰视角恒用艾瑞泽8 模型，未就绪
    /// 时先走下载，好了自动换上 3D 视角）
    @ObservedObject private var modelStore = ModelStore.shared
    // 外观订阅（与 CarShowcase 同一组键）：车内视角的车漆 / 内饰 / 氛围灯跟随用户设置
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.graphite.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    @AppStorage("app.paintChoice") private var paintChoice = PaintChoice.silver.rawValue
    @AppStorage("app.interiorTint") private var interiorTint = InteriorTint.original.rawValue
    @AppStorage("app.ambientColor") private var ambientColor = AmbientColor.off.rawValue
    @AppStorage("app.rimColor") private var rimColor = RimColor.silver.rawValue
    @AppStorage("app.caliperColor") private var caliperColor = CaliperColor.original.rawValue

    private var appearance: ModelAppearance {
        ModelAppearance(
            interior: InteriorTint(rawValue: interiorTint) ?? .original,
            ambient: AmbientColor(rawValue: ambientColor) ?? .off,
            rim: RimColor(rawValue: rimColor) ?? .silver,
            caliper: CaliperColor(rawValue: caliperColor) ?? .original)
    }

    private var airRunning: Bool {
        // 官方 官方空调状态枚举：0 = 开启 / 1 = 关闭（与直觉相反）
        store.condStr(K.airState) == "0"
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                interiorHeader(height: geo.size.height * 0.45)
                ACControlCard()
                    .padding(.horizontal, Space.pagePad)
                    .padding(.top, 16)
                    .entrance(1)
                feedback
                    .padding(.top, 12)
                Spacer(minLength: 0)
                Text("数据时间 \(store.condStr(K.time))")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                    .padding(.bottom, 10)
            }
        }
    }

    // MARK: 车内视角页头（底部一条渐变与页面背景衔接）

    private func interiorHeader(height: CGFloat) -> some View {
        // v154：艾瑞泽8 模型改在线下载后，缓存未就绪时先显示
        // 下载占位（自动开下 / 进度 / 重试），就绪后自动换上
        // 车内视角——InteriorSceneView 内部仍按缓存 URL 取模型，
        // 取不到时只是不加模型、不会崩
        Group {
            if case .ready = modelStore.phase(for: .arrizo8) {
                InteriorSceneView(
                    bg: BgPalette.uiColor(choice: bgChoice, customHex: bgCustomHex),
                    paint: (PaintChoice(rawValue: paintChoice) ?? .silver).uiColor,
                    appearance: appearance,
                    airflowOn: airRunning)
            } else {
                interiorDownloadPlaceholder
            }
        }
            .frame(height: height)
            .overlay(alignment: .bottom) {
                LinearGradient(
                    colors: [Color.clear, BgPalette.color(choice: bgChoice, customHex: bgCustomHex)],
                    startPoint: .top, endPoint: .bottom)
                    .frame(height: 42)
                    .allowsHitTesting(false)
            }
            .clipped()
            .entrance(0)
    }

    /// 内饰页头的下载占位（紧凑版，与首页下载卡同一套口径）
    private var interiorDownloadPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "car.side")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Color.dimText)
            switch modelStore.phase(for: .arrizo8) {
            case .downloading(let p):
                ProgressView(value: p)
                    .progressViewStyle(.linear)
                    .tint(Color.mint)
                    .frame(width: 180)
                Text("车模下载中 \(Int((p * 100).rounded()))%")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
            case .failed(let msg):
                Text(msg)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                Button {
                    ModelStore.shared.startDownload(.arrizo8)
                } label: {
                    Text("重试")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.softWhite.opacity(0.12)))
                }
                .buttonStyle(PressableButtonStyle())
            default:
                Text("车模未下载")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                ProgressView()
                    .tint(Color.dimText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { ModelStore.shared.ensure(.arrizo8) }
    }

    // MARK: 执行反馈（真命令走 A 线 doorPhase；占位提示在卡内自带一行）

    @ViewBuilder
    private var feedback: some View {
        VStack(spacing: 6) {
            switch store.doorPhase {
            case .idle:
                EmptyView()
            case .running(let m):
                PhaseFeedbackLine(kind: .running, text: m)
            case .success(let m):
                PhaseFeedbackLine(kind: .success, text: m)
            case .failed(let m):
                PhaseFeedbackLine(kind: .failed, text: m)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: store.doorPhase)
    }
}

/// 空调控制卡（v109 本体，v111 抽出共用）：大温度轮（±0.5 邻值 +
/// ‹ › 步进）+ 底部三钮行（电源 / 前除霜 / 空气净化，同尺寸三格均分），
/// 卡下自带占位提示行。空调页与控制页空带面板（v114）用同一张卡——
/// 命令全部走 store 既有 requestAirPower / requestAirTemperature，
/// 零改动。
/// v113（Lu 实机反馈）：面板收紧 + 改实——整体尺寸按内容压缩
/// （温度轮 62 → 52pt、内边距与行距收紧），背景改近实底
/// （ultraThinMaterial 打底 + 当前底色 0.88 填充），文字图标全不透明。
/// v115 再瘦身（Lu 22:35）：删整个头行——「智能空调」标题、右上角
/// 电源钮、控制页的 ✕ 一并去掉（控制页关面板只剩再点瓷砖 / 点空白
/// 两法）；电源钮下移到底部行与前除霜、空气净化并排三格均分，
/// 改成同构的圆钮 + 标签（标签「电源」），旋转/填充行为不变。
struct ACControlCard: View {
    @EnvironmentObject private var store: AppStore
    /// 占位按钮的本地提示（不走 doorPhase——那是真命令的反馈通道；占位不发
    /// 命令，只在卡下显示一行 note、2.5 秒自动消，与天窗拦截提示同口径）
    @State private var placeholderHint: String?
    @State private var hintTask: Task<Void, Never>?
    /// v165：ASC 线前除霜 / 空气净化的本地开关态（NTSP 车况里
    /// 这两项的狀態字段未实证，按钮态先由本地切换记忆）
    @State private var defrostOn = false
    @State private var purifyOn = false
    /// 电源钮风扇旋转角（开时匀速转，关时无动画归零）
    @State private var fanAngle: Double = 0

    private var airRunning: Bool {
        // 官方 官方空调状态枚举：0 = 开启 / 1 = 关闭（与直觉相反）
        store.condStr(K.airState) == "0"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                tempWheel
                Divider()
                    .overlay(Color.hairline)
                    .padding(.top, 12)
                HStack(spacing: 0) {
                    powerCell
                    // v165：ASC 线前除霜/空气净化已有参数（airControl
                    // 联动字段）→ 真钮（本地开关态）；A 线仍未抓包，
                    // 保持占位钮。
                    // v185：两钮再叠一层按车能力显隐（矩阵确证键
                    // frontDefrost / airPurify，两线共用同一张表）：
                    // 本车权限表没这两项就不显示（真钮与占位钮
                    // 同口径）；无表时同样不显示（fail-closed）
                    if store.capabilityOK([Capabilities.frontDefrost]) {
                        if store.isASC {
                            ascToggleButton(icon: "windshield.front.and.heat.waves", label: "前除霜", isOn: defrostOn) {
                                defrostOn.toggle()
                                store.requestFrontDefrost(on: defrostOn)
                            }
                        } else {
                            placeholderButton(icon: "windshield.front.and.heat.waves", label: "前除霜")
                        }
                    }
                    if store.capabilityOK([Capabilities.airPurify]) {
                        if store.isASC {
                            ascToggleButton(icon: "leaf", label: "空气净化", isOn: purifyOn) {
                                purifyOn.toggle()
                                store.requestAirPurify(on: purifyOn)
                            }
                        } else {
                            placeholderButton(icon: "leaf", label: "空气净化")
                        }
                    }
                }
                .padding(.top, 12)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.bg0.opacity(0.88))
                    .background(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(.ultraThinMaterial)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.14), radius: 12, y: 5)
            if let hint = placeholderHint {
                PhaseFeedbackLine(kind: .note, text: hint)
                    .padding(.top, 10)
            }
        }
        .onChange(of: airRunning) { _, on in
            if on {
                withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) {
                    fanAngle = 360
                }
            } else {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { fanAngle = 0 }
            }
        }
    }

    /// 电源格（v115：从卡头右上角下移到底部行，与占位钮同构）：
    /// 圆钮 + 下方「电源」标签；行为沿旧电源钮——开 = softWhite 实心圆 +
    /// 风扇匀速旋转、关 = 淡填充描边圆，命令走 store.requestAirPower
    private var powerCell: some View {
        Button {
            store.requestAirPower()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: "fan.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(airRunning ? Color.bg0 : Color.softWhite)
                    .rotationEffect(.degrees(fanAngle))
                    .frame(width: 46, height: 46)
                    .background(
                        airRunning ? AnyShapeStyle(Color.softWhite)
                                   : AnyShapeStyle(Color.softWhite.opacity(0.05)),
                        in: Circle())
                    .overlay(
                        Circle().strokeBorder(Color.hairline, lineWidth: airRunning ? 0 : 1)
                    )
                Text("电源")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.titanium)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 温度滚轮（大数字 + 两侧邻值 + ‹ › 步进；语义与 v94 完全一致）

    private var tempWheel: some View {
        HStack(spacing: 0) {
            stepButton(systemName: "chevron.left", delta: -0.5)
            Spacer(minLength: 4)
            ghostTemp(delta: -0.5)
            Text(String(format: "%.1f°", store.airTemperatureValue))
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(Color.softWhite)
                .frame(minWidth: 130)
                .multilineTextAlignment(.center)
            ghostTemp(delta: 0.5)
            Spacer(minLength: 4)
            stepButton(systemName: "chevron.right", delta: 0.5)
        }
        .opacity(airRunning ? 1 : 0.45)
    }

    /// 邻值（滚轮感）：±0.5 的半透明小字；到界（16 / 30）时留空位保持大数字居中
    @ViewBuilder
    private func ghostTemp(delta: Double) -> some View {
        let v = store.airTemperatureValue + delta
        if v >= 16.0, v <= 30.0 {
            Text(String(format: "%.1f°", v))
                .font(.system(size: 16, weight: .light))
                .foregroundStyle(Color.dimText.opacity(0.5))
                .frame(width: 46)
        } else {
            Color.clear.frame(width: 46, height: 1)
        }
    }

    private func stepButton(systemName: String, delta: Double) -> some View {
        Button {
            let next = min(30.0, max(16.0, store.airTemperatureValue + delta))
            if next != store.airTemperatureValue {
                store.requestAirTemperature(next)
            }
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.softWhite)
                .frame(width: 40, height: 40)
                .background(Color.softWhite.opacity(0.08), in: Circle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!airRunning)
    }

    // MARK: ASC 真钮（前除霜 / 空气净化，v165）

    /// 与电源钮同套样式：开态 = 浅色实心圆 + 深色图标；
    /// 开关态由本地 @State 记忆（见 defrostOn 注）
    private func ascToggleButton(icon: String, label: String, isOn: Bool,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(isOn ? Color.bg0 : Color.softWhite)
                    .frame(width: 46, height: 46)
                    .background(
                        isOn ? AnyShapeStyle(Color.softWhite)
                             : AnyShapeStyle(Color.softWhite.opacity(0.05)),
                        in: Circle())
                    .overlay(
                        Circle().strokeBorder(Color.hairline, lineWidth: isOn ? 0 : 1)
                    )
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.titanium)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 占位功能钮（前除霜 / 空气净化：A 线未抓包，诚实占位）

    /// 与真钮同套样式（圆钮 + 标签），靠「待开放」角标与图标降亮区分状态；
    /// 点击只出本地提示，绝不发命令（见类型头注）
    private func placeholderButton(icon: String, label: String) -> some View {
        Button {
            showPlaceholderHint()
        } label: {
            VStack(spacing: 5) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .light))
                        .foregroundStyle(Color.softWhite.opacity(0.70))
                        .frame(width: 46, height: 46)
                        .background(Color.softWhite.opacity(0.05), in: Circle())
                        .overlay(Circle().strokeBorder(Color.hairline, lineWidth: 1))
                    Text("待开放")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(Color.dimText)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(Color.softWhite.opacity(0.10), in: Capsule())
                        .offset(x: 10, y: -3)
                }
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.titanium.opacity(0.8))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func showPlaceholderHint() {
        hintTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            placeholderHint = "参数待抓包，暂不可用"
        }
        hintTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.2)) { placeholderHint = nil }
            }
        }
    }
}
