import SwiftUI

/// 空调页 v109 整体重做（Lu 定，参照官方空调页构图、用本 App 设计语言）：
/// 上半部车内视角（同模型进座舱，见 InteriorSceneView），下半部一张大玻璃卡
/// ——「智能空调」标题 + 电源钮、中央大号温度数字（官方式滚轮观感：左右
/// ‹ › 步进、两侧半透明邻值）、底部功能行。座椅按 Lu 指示不进本页
/// （加热 / 通风留在控制页瓷砖）。
/// 命令面与 v94 一字未改（2026-11-29 08:39 抓包实证，统一端点
/// vehicleCommand/airState）：开关走 store.requestAirPower、调温走
/// store.requestAirTemperature（0.5 步进、16–30°、关时步进禁用），
/// 全部经现有 Store.requestAir 队列与 API.airCommand，本次只动展示层。
/// 前除霜 / 空气净化是诚实占位（Lu 2026-11-29 补的规格）：官方有此二钮，
/// 我们的参数未抓包——样式与真钮同套、带「待开放」角标，点击只弹
/// 「参数待抓包，暂不可用」，不发任何命令、不改任何状态，等抓包后接真协议。
/// 空调开时车内视角带出风口气流（展示层，只读 condition 的 airState）。
/// v111：卡片本体抽成 ACControlCard 与控制页浮层共用；v114 控制页
/// 改空带面板（点瓷砖相机不动、本卡出现在车模与九宫格之间）；本页
/// （VehicleControlView 入口）保留不动。
struct ACView: View {
    @EnvironmentObject private var store: AppStore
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
        // 官方 LdkAirState：0 = 开启 / 1 = 关闭（与直觉相反）
        store.condStr("airState") == "0"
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
                Text("数据时间 \(store.condStr("time"))")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                    .padding(.bottom, 10)
            }
        }
    }

    // MARK: 车内视角页头（底部一条渐变与页面背景衔接）

    private func interiorHeader(height: CGFloat) -> some View {
        InteriorSceneView(
            bg: BgPalette.uiColor(choice: bgChoice, customHex: bgCustomHex),
            paint: (PaintChoice(rawValue: paintChoice) ?? .silver).uiColor,
            appearance: appearance,
            airflowOn: airRunning)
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

/// 空调控制卡（v109 本体，v111 抽出共用）：「智能空调」+ 电源风扇钮 +
/// 大温度轮（±0.5 邻值 + ‹ › 步进）+ 前除霜 / 空气净化诚实占位行，
/// 卡下自带占位提示行。空调页与控制页空带面板（v114）用同一张卡——
/// 命令全部走 store 既有 requestAirPower / requestAirTemperature，
/// 零改动。onClose 仅控制页注入（卡头多一个 ✕），空调页不传、卡头原样。
/// v113（Lu 实机反馈）：面板收紧 + 改实——原卡近半屏高、玻璃太透，
/// 中控台从面板里透出来衬得温度数字与标签读不清；整体尺寸按内容
/// 压缩（温度轮 62 → 52pt、内边距与行距收紧），背景改近实底
/// （ultraThinMaterial 打底 + 当前底色 0.88 填充），文字图标全不透明。
struct ACControlCard: View {
    @EnvironmentObject private var store: AppStore
    /// 占位按钮的本地提示（不走 doorPhase——那是真命令的反馈通道；占位不发
    /// 命令，只在卡下显示一行 note、2.5 秒自动消，与天窗拦截提示同口径）
    @State private var placeholderHint: String?
    @State private var hintTask: Task<Void, Never>?
    /// 电源钮风扇旋转角（开时匀速转，关时无动画归零）
    @State private var fanAngle: Double = 0
    /// 关闭回调（v114）：控制页空带面板注入时卡头出 ✕；空调页不传
    var onClose: (() -> Void)? = nil

    private var airRunning: Bool {
        // 官方 LdkAirState：0 = 开启 / 1 = 关闭（与直觉相反）
        store.condStr("airState") == "0"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    Text("智能空调")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                    Spacer()
                    powerButton
                    if let onClose {
                        Button { onClose() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.titanium)
                                .frame(width: 42, height: 42)
                                .background(Color.softWhite.opacity(0.07), in: Circle())
                                .overlay(Circle().strokeBorder(Color.hairline, lineWidth: 1))
                        }
                        .buttonStyle(PressableButtonStyle())
                        .padding(.leading, 10)
                    }
                }
                tempWheel
                    .padding(.top, 14)
                Divider()
                    .overlay(Color.hairline)
                    .padding(.top, 14)
                HStack(spacing: 24) {
                    placeholderButton(icon: "windshield.front.and.heat.waves", label: "前除霜")
                    placeholderButton(icon: "leaf", label: "空气净化")
                    Spacer()
                }
                .padding(.top, 12)
            }
            .padding(16)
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

    /// 电源钮：开 = softWhite 实心圆 + 风扇匀速旋转；关 = 淡填充描边圆
    private var powerButton: some View {
        Button {
            store.requestAirPower()
        } label: {
            Image(systemName: "fan.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(airRunning ? Color.bg0 : Color.softWhite)
                .rotationEffect(.degrees(fanAngle))
                .frame(width: 42, height: 42)
                .background(
                    airRunning ? AnyShapeStyle(Color.softWhite)
                               : AnyShapeStyle(Color.softWhite.opacity(0.07)),
                    in: Circle())
                .overlay(
                    Circle().strokeBorder(Color.hairline, lineWidth: airRunning ? 0 : 1)
                )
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

    // MARK: 占位功能钮（前除霜 / 空气净化：未抓包，诚实占位）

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
