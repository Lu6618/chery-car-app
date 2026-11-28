import SwiftUI
import CoreLocation

/// 首页（对齐参考视频）：纵向布局、大量留白、无卡片盒子。
/// 顶栏（车名→详情 / 设置）→ 油量+续航 → 车辆展示区（3D）
/// → 执行反馈 → 主控制区（左启动 / 中大圆解锁 / 右闪灯鸣笛）。
/// 所有数据来自真实状态接口；控制走 A 线（doorState + PIN 流程）。
struct HomeView: View {
    @EnvironmentObject private var store: AppStore
    let go: (ShellPage) -> Void
    /// 首页是否在最前（v50 壳层常驻）：被子页盖住时透传给展示区暂停 3D 渲染
    var isActive: Bool = true
    // 订阅背景色（v53）：v50 首页常驻后不再重建，改主题色时靠这里触发整棵首页重绘，
    // 让前景 token（softWhite / titanium / hairline）跟着新底色翻转；不订阅的子视图会
    // 停在旧主题色上——白底时车控面板白字白图标几乎看不见（Lu 实测）
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.white.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    // 同 v53 口径补订背景模式（v84）：切到自定义图片时前景 token 的明暗判定
    // 改走图片采样（BgPalette.isDarkCurrent），本视图不订阅的话整棵首页会
    // 停在旧判定上；此属性只作重绘触发，不直接读值
    @AppStorage("app.stageTheme") private var stageThemeToken = StageTheme.flat.rawValue
    // 只读订阅氛围灯设置色：进演示模式时据此初始化演示氛围灯开关（设置 != 关 = 开）
    @AppStorage("app.ambientColor") private var ambientColorSetting = AmbientColor.off.rawValue

    @State private var topMode = false

    // 演示模式（v71 隐藏模式：双指双击车模进入，纯展示层、不发任何车辆指令）。
    // 内存态不持久化：冷启动恒 false；手动值进模式时按当前真实状态初始化，模型不跳变
    //（v80 引擎盖无真实状态，恒从关初始化）。
    @State private var demoMode = false
    @State private var demoWindowsOpen = false
    @State private var demoDoorsOpen = false
    @State private var demoMirrorsFolded = false
    @State private var demoSunroofOpen = false
    @State private var demoTrunkOpen = false
    @State private var demoHoodOpen = false
    @State private var demoLightsOn = false
    @State private var demoAmbientOn = false
    @State private var demoFollowReal = false

    /// 下发给模型的演示覆盖：未进演示 / 动态跟随开 = nil（零覆盖，真实状态实时跟随）；
    /// 手动时七项打包成全量快照（车门四门同动、车窗全开 = 下滑 0.78、天窗打开 = 后滑 2）。
    /// 氛围灯（v72 追加）走快照里的 ambientOn 字段：仅手动模式下发 true/false，
    /// 其余情形整个快照为 nil、ambientOn 也为 nil = 不覆盖（模型按设置色发光）
    private var demoOverride: CarModelState? {
        guard demoMode, !demoFollowReal else { return nil }
        return CarModelState(
            doors: [Bool](repeating: demoDoorsOpen, count: 4),
            windows: [Float](repeating: demoWindowsOpen ? 0.78 : 0, count: 4),
            sunroof: demoSunroofOpen ? 2 : 0,
            trunkOpen: demoTrunkOpen,
            hoodOpen: demoHoodOpen,
            lightsOn: demoLightsOn,
            mirrorsFolded: demoMirrorsFolded,
            ambientOn: demoAmbientOn)
    }

    /// 进入演示模式：六项按当前真实状态初始化（与 CarShowcase.modelState 同口径），
    /// 动态跟随初始关——进来就是手动玩，进出都不让模型跳变
    private func enterDemo() {
        guard !demoMode else { return }
        demoDoorsOpen = ["frontLeftDoor", "frontRightDoor", "backLeftDoor", "backRightDoor"]
            .contains { store.condStr($0) == "1" }
        demoWindowsOpen = ["frontLeftWindowState", "frontRightWindowState",
                           "backLeftWindowState", "backRightWindowState"]
            .contains { store.condStr($0) == "1" || store.condStr($0) == "3" }
        demoMirrorsFolded = store.condStr("doorLock") == "0"
        let sr = store.condStr("sunroofOperateState")
        demoSunroofOpen = sr == "1" || sr == "8" || sr == "6"
        demoTrunkOpen = store.condStr("trunkDoor") == "1"
        // 引擎盖（v80）无真实状态可读（真车无此功能/上报），恒从关开始
        demoHoodOpen = false
        demoLightsOn = store.condStr("doorLock") == "1"
        // 氛围灯按当前有效状态初始化：设置里氛围灯颜色 != 关 = 当前亮着 = 开
        demoAmbientOn = (AmbientColor(rawValue: ambientColorSetting) ?? .off) != .off
        demoFollowReal = false
        withAnimation(.easeInOut(duration: 0.35)) { demoMode = true }
    }

    var body: some View {
        // 首页固定一屏、不滚动：3D 板块铺满全屏做 App 背景（Lu v36 定版），
        // 顶栏 / 状态 / 按钮全部浮在板块上；拖动旋转模型时不带页面滑动。
        ZStack {
            CarShowcase(onTopModeChange: { topMode = $0 }, isActive: isActive,
                        demoState: demoOverride,
                        // v79 车灯直连通道：演示手动模式（与 demoOverride 非 nil
                        // 同条件）下把 demoLightsOn 原值直送模型，不经快照/diff
                        demoLights: (demoMode && !demoFollowReal) ? demoLightsOn : nil,
                        onEnterDemo: enterDemo)
                .ignoresSafeArea()
                .entrance(1)
            VStack(spacing: 0) {
                // 俯视页不显示顶栏（车辆名称 + 右上角设置按钮都隐藏，Lu v37 定）
                if !topMode {
                    header
                        .entrance(0)
                        .transition(.opacity)
                }
                // 油量/续航只在 3/4 首页显示；俯视模式隐藏
                if !topMode {
                    statusStrip
                        .padding(.top, 22)
                        .entrance(0)
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
                if let err = store.refreshError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.redSoft)
                        .padding(.bottom, 12)
                }
                if topMode {
                    // 俯视模式：底部换成车控面板（淡入 + 上浮，与相机飞行动画同步）；
                    // 演示模式与俯视独立：俯视时演示按钮组不渲染，但手动覆盖继续生效
                    ControlPanelView()
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else if demoMode {
                    // 演示模式：底部五键（快捷入口两枚 + 浮岛坞三枚）隐藏，换成演示按钮组
                    demoPanel
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    VStack(spacing: 0) {
                        feedback
                        quickNavRow
                        heroControls
                            .padding(.top, 12)
                    }
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 10)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .animation(.easeInOut(duration: 0.35), value: topMode)
        .animation(.easeInOut(duration: 0.35), value: demoMode)
    }

    // MARK: 顶栏

    private var header: some View {
        HStack(alignment: .center) {
            Button { go(.detail) } label: {
                HStack(spacing: 6) {
                    Text(modelName)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.dimText)
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            Spacer()
            // 设置键：液态玻璃圆钮 + 44pt 命中区（v48，治点不准/点空穿透到 3D 视图）
            GlassIconButton(systemName: "gearshape") { go(.settings) }
        }
    }

    /// 完整具体车型号（如「艾瑞泽8高能版2.0T」）
    private var modelName: String {
        let raw = store.session?.carName ?? ""
        return raw.isEmpty ? "艾瑞泽8高能版2.0T" : fullModelName(raw)
    }

    // MARK: 油量 + 续航状态卡（Lu v44 美化：整块圆角卡——油量带量条 / 续航 / 驻车状态）

    // v60：整卡等宽平分、各自居中（Lu 定：此前油量组带长量条占近半宽，
    // 平均油耗被挤到右边贴边）。四格 = 油量 / 续航 / 平均油耗 / 车辆状态；
    // 第四格锁车时「已驻车」常显（Lu 定，不再随离线隐藏）。
    private var statusStrip: some View {
        HStack(spacing: 0) {
            fuelGroup
                .frame(maxWidth: .infinity)
            Divider().overlay(Color.hairline).frame(height: 30)
            rangeGroup
                .frame(maxWidth: .infinity)
            Divider().overlay(Color.hairline).frame(height: 30)
            ecoGroup
                .frame(maxWidth: .infinity)
            Divider().overlay(Color.hairline).frame(height: 30)
            statusGroup
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
    }

    private var fuelGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Image(systemName: "fuelpump.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.titanium)
                RollingNumber(text: store.condStr("oilSurplus"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("% 油量")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.hairline).frame(height: 3.5)
                    if let pct = Double(store.condStr("oilSurplus")) {
                        Capsule()
                            .fill(pct < 20 ? Color.amberSoft : Color.mint)
                            .frame(width: g.size.width * CGFloat(min(max(pct, 0), 100)) / 100, height: 3.5)
                    }
                }
            }
            .frame(width: 76, height: 3.5)
        }
    }

    private var rangeGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                RollingNumber(text: store.condStr("mileageSurplus"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("km")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            Text("续航里程")
                .font(.system(size: 10))
                .foregroundStyle(Color.dimText)
        }
    }

    private var ecoGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                RollingNumber(text: store.condStr("averageFuel"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("L/100km")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            Text("平均油耗")
                .font(.system(size: 10))
                .foregroundStyle(Color.dimText)
        }
    }

    // 第四格：车辆状态。锁车（doorLock=0）且发动机熄火 → 「已驻车」常显（Lu 定）
    private var statusGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(spacing: 5) {
                BreathingDot(active: store.isOnline)
                Text(cellStatusText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            Text("车辆状态")
                .font(.system(size: 10))
                .foregroundStyle(Color.dimText)
        }
    }

    private var cellStatusText: String {
        guard store.condition != nil else { return "连接中" }
        let engine = store.condStr("engineState")
        if engine != "0" && engine != "-" { return "发动机运行中" }
        return store.condStr("doorLock") == "0" ? "已驻车" : "已解锁"
    }

    // MARK: 执行反馈（A 线 doorPhase）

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

    // MARK: 快捷入口行（Lu v58 追加：主控制坞上方两枚——车辆位置 / 行程记录）

    private var quickNavRow: some View {
        HStack(spacing: 10) {
            quickNavButton(icon: "location.fill", label: "车辆位置") { go(.location) }
            quickNavButton(icon: "map", label: "行程记录") { go(.trips) }
        }
    }

    private func quickNavButton(icon: String, label: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .light))
                    .foregroundStyle(Color.titanium)
                Text(label)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.softWhite)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color.tile))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 主控制区（左：闪灯鸣笛 / 中：大圆启动 / 右：解锁-上锁）
    // 启动已接通（A 线 engineState 命令，2026-11-28 抓包实证，走 PIN 流程）；闪灯鸣笛已按 Lu 要求
    // 「点亮」（正常亮度、可按压），参数仍待 Lu 抓包后接通，不做假动作。

    private var heroControls: some View {
        HStack(alignment: .center, spacing: 0) {
            sideButton(icon: "speaker.wave.3.fill", label: "闪灯鸣笛") {}
            Spacer()
            bigStartButton
            Spacer()
            lockSideButton
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        // 底座坞（Lu v44 美化）：三键收进一块浮岛面板，填充圆 + 渐变，不再是三个光圈飘着
        .background(RoundedRectangle(cornerRadius: 32).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 32).strokeBorder(Color.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 16, y: 8)
    }

    // MARK: 演示按钮组（v71：Lu 定版式——两行三枚 + 氛围灯/动态跟随 + 退出；收进与浮岛坞同风格的容器）
    // v80 追加第三行：引擎盖（纯演示）+ 两格留空占位，保持三等分网格
    // v81 排版修复：v80 的占位格用 Color.clear——Color 双轴灵活，会让整块面板
    // 变成高度灵活视图，被外层 VStack 给的大高度拉成近全屏（行被撑开、车被
    // 挤没，Lu 截图实锤）。改用与按钮同尺寸的不可见文本格占位（demoBlankCell），
    // 并给面板加纵向 fixedSize 定高：面板高度只随内容、行以固定行距连续堆叠。

    private var demoPanel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                demoButton(name: "车窗", word: demoWindowsOpen ? "开" : "关",
                           active: demoWindowsOpen, dimmed: demoFollowReal) { demoWindowsOpen.toggle() }
                demoButton(name: "车门", word: demoDoorsOpen ? "开" : "关",
                           active: demoDoorsOpen, dimmed: demoFollowReal) { demoDoorsOpen.toggle() }
                demoButton(name: "后视镜", word: demoMirrorsFolded ? "折叠" : "展开",
                           active: demoMirrorsFolded, dimmed: demoFollowReal) { demoMirrorsFolded.toggle() }
            }
            HStack(spacing: 10) {
                demoButton(name: "天窗", word: demoSunroofOpen ? "开" : "关",
                           active: demoSunroofOpen, dimmed: demoFollowReal) { demoSunroofOpen.toggle() }
                demoButton(name: "后备箱", word: demoTrunkOpen ? "开" : "关",
                           active: demoTrunkOpen, dimmed: demoFollowReal) { demoTrunkOpen.toggle() }
                demoButton(name: "车灯", word: demoLightsOn ? "开" : "关",
                           active: demoLightsOn, dimmed: demoFollowReal) { demoLightsOn.toggle() }
            }
            // 第三行（v80 追加）：引擎盖 + 两格留空占位（三等分对齐，不拉宽按钮）。
            // 引擎盖纯演示（真车无远程开机盖），dimmed 规则与其它部件键一致。
            // 占位格必须用 demoBlankCell（同尺寸不可见文本格）——Color.clear
            // 双轴灵活会把面板高度撑爆（v81 修复，见 demoPanel 头注）
            HStack(spacing: 10) {
                demoButton(name: "引擎盖", word: demoHoodOpen ? "开" : "关",
                           active: demoHoodOpen, dimmed: demoFollowReal) { demoHoodOpen.toggle() }
                demoBlankCell
                demoBlankCell
            }
            // 第四行（v72 追加）：氛围灯开关 + 动态跟随并排等宽。
            // 氛围灯的 dimmed 规则与六枚部件按钮一致（动态跟随开时变暗不可点）；
            // 动态跟随：开 = 模型实时跟随车辆真实状态
            HStack(spacing: 10) {
                demoButton(name: "氛围灯", word: demoAmbientOn ? "开" : "关",
                           active: demoAmbientOn, dimmed: demoFollowReal) { demoAmbientOn.toggle() }
                demoButton(name: "动态跟随", word: demoFollowReal ? "开" : "关",
                           active: demoFollowReal) { demoFollowReal.toggle() }
            }
            // 退出演示模式：与「动态跟随」同款胶囊（圆角框 + 浅底 + 发丝描边，居中限宽 170；
            // v72 修正——此前是裸文字没框，Lu 指）
            Button {
                withAnimation(.easeInOut(duration: 0.35)) { demoMode = false }
            } label: {
                Text("退出演示模式")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.titanium)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Color.softWhite.opacity(0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.hairline, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(PressableButtonStyle())
            .frame(maxWidth: 170)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        // 纵向定高（v81）：面板只按内容高度，不接受祖先给的拉伸高度
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        // 底座坞与浮岛坞同一套语言（tile 底 + 发丝描边 + 投影）
        .background(RoundedRectangle(cornerRadius: 32).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 32).strokeBorder(Color.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 16, y: 8)
    }

    /// 演示面板占位格（v81）：与 demoButton 标签同字体、同内边距的不可见格，
    /// 尺寸与真按钮一致且高度不灵活。v80 用 Color.clear 占位翻车：Color 在
    /// 双轴上都接受任意提议尺寸，会让所在行乃至整块面板变成高度灵活视图，
    /// 被外层 VStack 的剩余高度拉伸（面板近全屏、行被撑开）。hidden 的文本
    /// 格保留布局尺寸、不显示、不响应点按。
    private var demoBlankCell: some View {
        HStack(spacing: 5) {
            Text("引擎盖")
                .font(.system(size: 13, weight: .medium))
            Text("关")
                .font(.system(size: 13, weight: .semibold))
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .hidden()
    }

    /// 演示按钮：名称 + 当前状态词（状态词在「开启态」用 mint 标亮）；
    /// dimmed = 动态跟随时六枚部件按钮的 disabled 态（变暗 + 不可点）
    private func demoButton(name: String, word: String, active: Bool, dimmed: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.softWhite)
                Text(word)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(active ? Color.mint : Color.dimText)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.softWhite.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(dimmed)
        .opacity(dimmed ? 0.45 : 1)
    }

    /// 大圆主按钮：启动车辆 / 熄火——按当前发动机状态切换（engineState 为 "0" 或无数据 = 点按启动，
    /// 否则点按熄火），走 A 线 PIN 流程；主文案保持「启动车辆」。
    private var bigStartButton: some View {
        Button {
            let es = store.condStr("engineState")
            store.requestEngine(start: es == "0" || es == "-")
        } label: {
            VStack(spacing: 7) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [Color.softWhite.opacity(0.20), Color.softWhite.opacity(0.05)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 84, height: 84)

                    Circle()
                        .strokeBorder(Color.hairline, lineWidth: 1)
                        .frame(width: 84, height: 84)
                    Image(systemName: "power")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(Color.softWhite)
                }
                // 流光环（v82）：overlay 叠加，不改变按钮尺寸/布局/点击域
                .overlay { startFlowRing }
                Text("启动车辆")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.titanium)
            }
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 启动按钮流光环（v82 样式 / v84 换驱动，Lu 定：更显高级）：AngularGradient
    /// 锥形渐变亮弧（约 1/3 圈、两端渐隐）绕大圆钮以 3.5 秒一圈匀速旋转，环下
    /// 垫一层同色模糊光晕。颜色随发动机状态：未启动 = 银白（softWhite 自适应
    /// token）、运行中 = 薄荷绿（发动机判定与 cellStatusText 同口径：
    /// engineState 非 "0" 且有数据 = 运行中）。
    /// v84 治卡顿：v82 用 withAnimation repeatForever 驱动，首页刷新 / 面板
    /// 动画的事务一打断，动画就此停摆、环卡住不动（Lu 实测时不时卡住）。
    /// 改 TimelineView(.animation) 按墙钟时间直接算角度——
    /// angle = (now mod 3.5s) / 3.5s × 360°，不依赖任何动画事务，谁也
    /// 打断不了；isActive = false 时以 paused 停住（省电，环冻在当前角度）。
    private var startFlowRing: some View {
        let es = store.condStr("engineState")
        let tint = (es != "0" && es != "-") ? Color.mint : Color.softWhite
        let grad = AngularGradient(gradient: Gradient(stops: [
            .init(color: tint.opacity(0), location: 0.0),
            .init(color: tint.opacity(0.30), location: 0.10),
            .init(color: tint, location: 0.19),
            .init(color: tint.opacity(0.30), location: 0.28),
            .init(color: tint.opacity(0), location: 0.38),
            .init(color: tint.opacity(0), location: 1.0),
        ]), center: .center)
        return TimelineView(.animation(paused: !isActive)) { context in
            let angle = context.date.timeIntervalSinceReferenceDate
                .truncatingRemainder(dividingBy: 3.5) / 3.5 * 360
            ZStack {
                // 光晕层：同环加粗 + 模糊，垫在亮弧下面
                Circle()
                    .stroke(grad, lineWidth: 7)
                    .blur(radius: 7)
                    .opacity(0.8)
                Circle()
                    .stroke(grad, lineWidth: 2.5)
            }
            .frame(width: 94, height: 94)
            .rotationEffect(.degrees(angle))
        }
        .frame(width: 94, height: 94)
        .allowsHitTesting(false)
    }

    /// 右侧解锁/上锁按钮：按当前锁状态切换——已锁显示「解锁」、未锁显示「上锁」，走 A 线 PIN 流程
    private var lockSideButton: some View {
        let locked = doorLockText(store) == "已锁"
        return Button {
            store.requestDoor(lock: !locked)
        } label: {
            sideButtonContent(icon: locked ? "lock.open.fill" : "lock.fill",
                              label: locked ? "解锁" : "上锁")
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func sideButton(icon: String, label: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            sideButtonContent(icon: icon, label: label)
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func sideButtonContent(icon: String, label: String) -> some View {
        VStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Color.softWhite.opacity(0.14), Color.softWhite.opacity(0.04)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 58, height: 58)
                Circle()
                    .strokeBorder(Color.hairline, lineWidth: 1)
                    .frame(width: 58, height: 58)
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(Color.softWhite)
            }
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.titanium)
        }
        .frame(width: 76)
    }

}

/// 一次性定位：只为算「我与车的距离」，拒权/失败静默（回退显示地址）。
final class OneShotLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var distanceKm: Double?
    private let manager = CLLocationManager()
    private var target: CLLocationCoordinate2D?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func requestDistance(to coord: CLLocationCoordinate2D) {
        target = coord
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
        default:
            break
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedWhenInUse
            || manager.authorizationStatus == .authorizedAlways {
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let me = locations.last, let target else { return }
        let car = CLLocation(latitude: target.latitude, longitude: target.longitude)
        distanceKm = me.distance(from: car) / 1000.0
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // 静默：地点行回退显示地址
    }
}
