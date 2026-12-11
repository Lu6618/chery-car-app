import SwiftUI
import CoreLocation

/// 首页（对齐参考视频）：纵向布局、大量留白、无卡片盒子。
/// 顶栏（车名→详情 / 设置）→ 油量+续航 → 车辆展示区（3D）
/// → 执行反馈 → 主控制区（左启动 / 中大圆解锁 / 右闪灯鸣笛）。
/// 所有数据来自真实状态接口；控制走 A 线（门锁命令字段 + PIN 流程）。
struct HomeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var store: AppStore
    let go: (ShellPage) -> Void
    /// 首页是否在最前（v50 壳层常驻）：被子页盖住时透传给展示区暂停 3D 渲染
    var isActive: Bool = true
    // 订阅背景色（v53）：v50 首页常驻后不再重建，改主题色时靠这里触发整棵首页重绘，
    // 让前景 token（softWhite / titanium / hairline）跟着新底色翻转；不订阅的子视图会
    // 停在旧主题色上——白底时车控面板白字白图标几乎看不见（Lu 实测）
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.graphite.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"

    /// 自定义车名（v118 设置项）：非空时全 App 显示它，空则真实车名
    ///（解析出口 CarNameDisplay.resolve，首页 / 详情页 / 小组件同口径）
    @AppStorage("app.customCarName") private var customCarName = ""

    // v166：首页更新小提示——订阅更新检查器，静默检查查到新版
    // 时顶栏下出现一条细胶囊（updatePill），点按弹与个人中心
    // 同款的更新说明 sheet；无新版时整条不渲染、布局无变化
    @ObservedObject private var updater = UpdateChecker.shared
    /// 音乐播放器（顶栏入口 + 播放胶囊）：有歌在播时顶栏下出现胶囊
    @ObservedObject private var musicPlayer = MusicPlayer.shared
    @State private var updateSheetInfo: UpdateChecker.Info?
    /// 首页天气（彩云主源 + Open-Meteo 兜底）：动画层 + 胶囊，
    /// 数据仓库自带 30 分钟缓存，拉不到时整块静默隐藏
    @StateObject private var weatherStore = WeatherStore()
    /// 首页天气总开关：关时动画与胶囊都不显示、不拉数据，
    /// 首页与加天气前完全一致
    @AppStorage("app.weatherEnabled") private var weatherEnabled = true
    @AppStorage("app.weatherAnimation") private var weatherAnimation = true
    #if BLUETOOTH_KEYS_ENABLED
    /// 首页蓝牙按钮订阅的钥匙通道（与蓝牙钥匙页共用同一个 shared 实例）。
    @StateObject private var bleChannel = SelfKeyChannel.shared
    /// 已验证会话点按后弹出的会话状态页。
    @State private var bleSessionSheet = false
    /// 未保存蓝牙配置时点按钮的提示。
    @State private var bleConfigAlert = false
    #endif

    /// v201：PRO 导入防砖回退提示——上次启动死在 PRO 导入
    /// 回合里、冷启已由 ProImportGuard 自动把展示车型切回
    /// 默认（自动识别）时，顶栏下出现一条可关胶囊说明情况
    /// （消费一次即清，见 ProImportGuard.consumeNotice）
    @State private var showProFallbackNotice = ProImportGuard.consumeNotice()
    @Environment(\.openURL) private var openURL

    /// 首页控制层展开进度（v118 合并一页）：0 = 收起（现首页）、
    /// 1 = 展开（九宫格升进三按钮的拉长容器、车模上移缩小）。
    /// v120：黑条手柄与拖动整体移除，只剩点击车模（onModelTap →
    /// toggleLayer）0↔1 弹簧切换，此值只由动画事务写
    @State private var layerProgress: CGFloat = 0
    private var layerOpen: Bool { layerProgress > 0.5 }

    /// 空调面板（v119 新呼出，替换 v115–v118 的常设槽位模式）：点
    /// 「空调」瓷砖 → 三按钮与九宫格整组隐藏，ACControlCard 以瓷砖
    /// frame 为锚（matchedGeometry acGrow）从瓷砖里长出来；收起反向
    /// 缩回瓷砖、按钮组淡入恢复。关法只剩单击面板以外的区域（场景
    /// 空白经 CarShowcase 的 onBlankTap、层内空白经 controlLayer 的
    /// 兜底点按）。ACView 独立页保留不动。
    /// v126 落位改顶部（Lu 定）：面板目标 frame 在控制层顶部（hero
    /// 行原位）——层高按面板收拢时靠 bottomStack 的层下补偿（154）
    /// 顶住层顶不下沉，生长动画终点帧静止、只从瓷砖长起落到顶部
    @State private var acPanel = false
    /// 空调面板生长动画的 matchedGeometry 命名空间（本视图持有，
    /// 下传 ControlPanelView 给「空调」瓷砖做源锚点）
    @Namespace private var acNS

    // 演示模式（v71 隐藏模式：双指双击车模进入，纯展示层、不发任何车辆指令）。
    // 手动值不持久化：冷启动恒 false；进模式时按当前真实状态初始化，模型不跳变
    //（v80 引擎盖无真实状态，恒从关初始化）。v236 语义（Lu 定）：
    //动态跟随开关不恢复——演示外恒跟随真实状态；演示内手动部件键
    //恒可点、覆盖生效（旧动态跟随「关」的演示内行为）。
    @State private var demoMode = false
    @State private var demoWindowsOpen = false
    @State private var demoDoorsOpen = false
    @State private var demoMirrorsFolded = false
    @State private var demoSunroofOpen = false
    @State private var demoTrunkOpen = false
    @State private var demoLightsOn = false
    /// 下拉刷新：下拉距离与刷新中状态（刷新车辆 + 天气 + 更新检查）
    @State private var pullDistance: CGFloat = 0
    @State private var isRefreshingAll = false

    /// 下发给模型的演示覆盖：未进演示 = nil（零覆盖，真实状态实时跟随）；
    /// 手动时六项打包成全量快照（车门四门同动、车窗全开 = 下滑 0.78、天窗打开 = 后滑 2）。
    /// v205：氛围灯 / 引擎盖演示项移除（Lu 定）——快照里 hoodOpen
    /// 恒 false（真实快照本就恒关）、ambientOn 恒 nil（不覆盖）
    private var demoOverride: CarModelState? {
        guard demoMode else { return nil }
        return CarModelState(
            doors: [Bool](repeating: demoDoorsOpen, count: 4),
            windows: [Float](repeating: demoWindowsOpen ? 0.78 : 0, count: 4),
            sunroof: demoSunroofOpen ? 2 : 0,
            trunkOpen: demoTrunkOpen,
            hoodOpen: false,
            lightsOn: demoLightsOn,
            mirrorsFolded: demoMirrorsFolded,
            ambientOn: nil)
    }

    /// 进入演示模式：五项按当前真实状态初始化（与 CarShowcase.modelState 同口径），
    /// 车灯一律从关开始（v99，Lu 定：不再由 车锁状态字段 推导，解锁进演示也不亮灯）。
    /// 手动值按真实状态初始化，面板状态词与模型姿态不跳变
    private func enterDemo() {
        guard !demoMode else { return }
        // v154：展示模型未下载完时不进演示——双指双击手势本就
        // 挂在 SceneCarView 上、无模型时根本触发不到，这里是纵深
        // 防御：万一被触发，先开下载、不进演示（不崩、不空转）
        // v199：守卫对象改为当前生效的展示车型（覆盖优先）
        let displayKind = CarModelKind.displayKind(
            carName: store.session?.carName ?? "",
            modelLine: store.session?.modelLine ?? "")
        guard ModelStore.cachedFileURL(for: displayKind) != nil else {
            ModelStore.shared.ensure(displayKind)
            return
        }
        demoDoorsOpen = [K.frontLeftDoor, K.frontRightDoor, K.backLeftDoor, K.backRightDoor]
            .contains { store.condStr($0) == "1" }
        demoWindowsOpen = [K.frontLeftWindowState, K.frontRightWindowState,
                           K.backLeftWindowState, K.backRightWindowState]
            .contains { store.condStr($0) == "1" || store.condStr($0) == "3" }
        demoMirrorsFolded = store.condStr(K.doorLock) == "0"
        let sr = store.condStr(K.sunroofOperateState)
        demoSunroofOpen = sr == "1" || sr == "8" || sr == "6"
        demoTrunkOpen = store.condStr(K.trunkDoor) == "1"
        // 车灯（v99）一律从关初始化，不再由 车锁状态字段 推导（Lu 截图报：解锁时
        // 进演示车灯默认开、模型灯亮着，与预期不符）；演示外跟锁联动逻辑不动
        demoLightsOn = false
        // v118：进演示先收起控制层、关空调面板（演示面板要占底部整块）
        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) { layerProgress = 0 }
        acPanel = false
        withAnimation(.easeInOut(duration: 0.35)) { demoMode = true }
    }

    var body: some View {
        // 首页固定一屏、不滚动：3D 板块铺满全屏做 App 背景（Lu v36 定版），
        // 顶栏 / 状态条 / 控制层全部浮在板块上；拖动旋转模型时不带页面滑动。
        // v118 合并一页：原独立控制页取消——九宫格迁进首页底部控制层，
        // 点车模展开（车模同步上移缩小），再点收起回现首页（v120 口径：
        // 黑条与拖动已删，只剩点击切换）。
        ZStack {
            // 苹果天气式天空背景：全屏最底层，车模场景透明浮在上面；
            // 天气总开关或动画开关关掉时不出现，首页回到原样
            if weatherEnabled, weatherAnimation, let weather = weatherStore.weather {
                WeatherSkyBackground(condition: weather.condition,
                                     isNight: weather.isNight,
                                     active: isActive,
                                     reduceMotion: reduceMotion)
            }
            CarShowcase(liftProgress: Double(layerProgress),
                        onModelTap: { toggleLayer() },
                        isActive: isActive,
                        demoState: demoOverride,
                        // v79 车灯直连通道：演示手动模式（与 demoOverride 非 nil
                        // 同条件）下把 demoLightsOn 原值直送模型，不经快照/diff
                        demoLights: demoMode ? demoLightsOn : nil,
                        onEnterDemo: enterDemo,
                        acPanelOpen: acPanel,
                        onBlankTap: { closeACPanel() },
                        transparentBackground: weatherEnabled
                            && weatherAnimation
                            && weatherStore.weather != nil)
                .ignoresSafeArea()
                .entrance(1)
            VStack(spacing: 0) {
                header
                    .entrance(0)
                // v166：更新小提示（仅有新版时出现）
                if let info = updater.available {
                    updatePill(info)
                        .padding(.top, 8)
                }
                // v201：PRO 防砖回退提示（仅回退发生的那次冷启出现）
                if showProFallbackNotice {
                    proFallbackPill
                        .padding(.top, 8)
                }
                #if BLUETOOTH_KEYS_ENABLED
                // 蓝牙配对码横幅：系统配对框弹出时用户要照着输，码必须挂在顶栏下面
                if let code = bleChannel.pairingCode {
                    blePairingBanner(code: code)
                        .padding(.top, 8)
                }
                #endif
                // 顶部信息槽（v126，Lu 定）：油量状态卡与胎压条同槽互换
                // ——收起态只显油量卡；展开态（layerProgress → 1）胎压条
                // 在同一位置替换油量卡。两条同 ZStack 叠放、槽高恒为两
                // 者较高者，交叉淡化跟 layerProgress 同一条动画曲线，
                // 切换不改变布局高度、下方不跳；进演示自动收起时同理
                // 切回油量卡。内容/样式/数据口径不动。
                ZStack {
                    statusStrip
                        .opacity(1 - Double(layerProgress))
                        .allowsHitTesting(layerProgress < 0.5)
                    tireStrip
                        .opacity(Double(layerProgress))
                        .allowsHitTesting(layerProgress >= 0.5)
                }
                .padding(.top, 10)
                // 天气胶囊：有数据才出现，点按展开详情；占位只吃
                // Spacer 的空间，底部控制层位置不变
                if weatherEnabled, let weather = weatherStore.weather {
                    WeatherCapsuleView(weather: weather)
                        .padding(.top, 10)
                }
                Spacer(minLength: 0)
                if let err = store.refreshError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.redSoft)
                        .padding(.bottom, 12)
                }
                if demoMode {
                    // 演示模式：底部快捷入口与控制层隐藏，换成演示按钮组
                    demoPanel
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                } else {
                    bottomStack
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 10)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .overlay(alignment: .top) { pullRefreshIndicator }
        .simultaneousGesture(pullRefreshGesture)
        .animation(.easeInOut(duration: 0.35), value: demoMode)
        .animation(.easeInOut(duration: 0.35), value: acPanel)
        .animation(.easeInOut(duration: 0.25), value: updater.available)
        .animation(.easeInOut(duration: 0.25), value: showProFallbackNotice)
        // 天气刷新：首页在最前时拉一次，之后每 30 分钟一轮；
        // 离开首页任务自动取消，回来重拉（仓库内有缓存防重复请求）
        .task(id: "\(isActive)-\(weatherEnabled)") {
            guard isActive, weatherEnabled else { return }
            await weatherStore.refresh(carCoordinate: store.coordinate)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30 * 60 * 1_000_000_000)
                if Task.isCancelled { break }
                await weatherStore.refresh(carCoordinate: store.coordinate)
            }
        }
        .sheet(item: $updateSheetInfo) { info in
            updateSheet(info)
        }
        #if BLUETOOTH_KEYS_ENABLED
        .sheet(isPresented: $bleSessionSheet) { bleSessionSheetView }
        .alert("蓝牙配置未保存", isPresented: $bleConfigAlert) {
            Button("去设置") { go(.settings) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请先去「设置 → 蓝牙钥匙」保存当前车辆的本地配置，再点蓝牙按钮连接。")
        }
        #endif
        .onChange(of: layerOpen) { _, open in
            // 收起控制层时面板若还开着，一并收起（防御：任何路径收起
            // 都不留悬空面板）
            if !open { acPanel = false }
        }
        // v98「动态跟随打开后不生效」的修复在数据层：根因不在合并层——跟随开时
        // demoOverride 已为 nil、Coordinator 也确实吃 lastRawState；卡的是全 App
        // 没有前台常驻轮询，condition 自进入演示那刻起冻结，车端实际变化永远到
        // 不了 App。修法是壳层（MainShellView）前台 3 秒常驻轮询 + 回前台立即
        // 补拉，演示跟随直接吃这条数据流：开跟随数秒内镜像真实车况、切开关立即
        // 生效（合并层本来就即时重算），本页不再单独起轮询，免得双路重复拉取。
    }

    // MARK: 顶栏


    // MARK: - 下拉刷新（刷新所有）

    private var pullRefreshIndicator: some View {
        let progress = min(pullDistance / 56, 1)
        return HStack(spacing: 7) {
            if isRefreshingAll {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.softWhite)
            } else {
                Image(systemName: "arrow.down")
                    .font(.system(size: 12, weight: .semibold))
                    .rotationEffect(.degrees(progress >= 1 ? 180 : 0))
            }
            Text(isRefreshingAll ? "刷新中…"
                 : progress >= 1 ? "松开刷新" : "下拉刷新")
                .font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(Color.softWhite)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color.black.opacity(0.35)))
        .overlay(Capsule().strokeBorder(Color.hairline, lineWidth: 1))
        .opacity(isRefreshingAll ? 1 : Double(progress))
        .offset(y: isRefreshingAll ? 54 : pullDistance * 0.6)
        .animation(.easeOut(duration: 0.2), value: isRefreshingAll)
        .allowsHitTesting(false)
    }

    private var pullRefreshGesture: some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                guard !isRefreshingAll else { return }
                let h = value.translation.height
                // 只认竖直下拉，不抢车模横拖旋转
                if h > 0, h > abs(value.translation.width) * 1.6 {
                    pullDistance = min(h * 0.55, 90)
                }
            }
            .onEnded { _ in
                let trigger = pullDistance >= 56 && !isRefreshingAll
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    pullDistance = 0
                }
                if trigger {
                    Task { await refreshAll() }
                }
            }
    }

    /// 刷新所有：连接状态（蓝牙链路检查/补挂重连）+ 车况 +
    /// 定位/天气（强制，绕缓存）+ 更新检查
    private func refreshAll() async {
        guard !isRefreshingAll else { return }
        isRefreshingAll = true
        defer { isRefreshingAll = false }
        #if BLUETOOTH_KEYS_ENABLED
        bleChannel.nudgeDaemon()
        #endif
        async let car: Void = store.refresh()
        async let update: Void = { _ = await updater.manualCheck() }()
        if weatherEnabled {
            await weatherStore.refresh(carCoordinate: store.coordinate,
                                       force: true)
        }
        _ = await (car, update)
        // 车辆坐标可能刚更新，天气再按新坐标对一次地名
        if weatherEnabled {
            await weatherStore.refresh(carCoordinate: store.coordinate)
        }
    }


    private var header: some View {
        HStack(alignment: .center) {
            // 车名模块（v118）：裸文字改圆角卡片容器，点按行为不变（进详情页）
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
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frostedPanel(radius: 14)
                .contentShape(RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(PressableButtonStyle())
            Spacer()
            #if BLUETOOTH_KEYS_ENABLED
            // 蓝牙标志（Lu 定）：只显标志不带文字，未连接灰色、
            // 已连接蓝色，位于音乐按钮左边。点按行为不变：
            // 未连接自动建会话，已验证弹会话状态页。
            bleHomeButton
            #endif
            // 音乐入口：设置键左边
            GlassIconButton(systemName: "music.note") { go(.music) }
            // 设置键：液态玻璃圆钮 + 44pt 命中区（v48，治点不准/点空穿透到 3D 视图）
            GlassIconButton(systemName: "gearshape") { go(.settings) }
        }
    }

    // MARK: 首页蓝牙按钮（自研会话在场模型）

    /// 顶栏蓝牙标志（Lu 定）：圆形玻璃钮只显标志——未连接灰色、
    /// 连接中蓝色呼吸、等待配对琥珀、已验证蓝色带光晕底。
    /// 未连接时点按自动走「扫描→连接→配对→已验证会话」；已验证或连接中
    /// 时点按弹出会话状态页（可断开、可开启常驻）。
    /// 会话在场 = 钥匙在场：会话保持时拉门即开，不发解锁指令。
    #if BLUETOOTH_KEYS_ENABLED
    private var bleHomeButton: some View {
        Button(action: bleButtonTapped) {
            BluetoothMark()
                .fill(bleStatusTint)
                .frame(width: 17, height: 17)
                .frame(width: 40, height: 40)
                .background(
                    bleChannel.isConnectionVerified
                        ? Color(hex: 0x408CFF).opacity(0.25)
                        : Color.tile,
                    in: Circle()
                )
                .overlay(
                    Circle().stroke(
                        bleChannel.isConnectionVerified
                            ? Color(hex: 0x408CFF).opacity(0.55)
                            : Color.hairline,
                        lineWidth: 1
                    )
                )
                .opacity(bleChannel.running && !bleChannel.isConnectionVerified ? 0.55 : 1)
                .animation(
                    bleChannel.running && !bleChannel.isConnectionVerified
                        ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true)
                        : .default,
                    value: bleChannel.running
                )
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }

    private var bleStatusTint: Color {
        if bleChannel.isConnectionVerified { return Color(hex: 0x4DA3FF) }
        if bleChannel.needsPairing || bleChannel.phase == .pairing { return Color.amberSoft }
        if bleChannel.running { return Color(hex: 0x4DA3FF) }
        return Color.dimText
    }

    private func bleButtonTapped() {
        // 已验证或正在连接：弹出会话状态页（可断开、可开常驻）。
        if bleChannel.isConnectionVerified || bleChannel.running {
            bleSessionSheet = true
            return
        }
        startBleFlow()
    }

    /// 自动建会话：有已保存的本地配置才动手；需要系统配对时先跑单次
    /// （配对窗口与配对码都在这一轮里），配对完成后走常驻保持会话。
    private func startBleFlow() {
        let vin = store.session?.vin ?? ""
        guard !vin.isEmpty,
              let profile = DKProfileStore.authorizedProfile(vin: vin) else {
            bleConfigAlert = true
            return
        }
        if bleChannel.needsPairing {
            bleChannel.start(expectedName: profile.bleFullName, vin: vin)
        } else {
            bleChannel.startDaemon(expectedName: profile.bleFullName, vin: vin)
        }
    }

    /// 配对码横幅（与蓝牙钥匙页同款）：系统配对框弹出时用户照着输码，
    /// 所以码出现时就挂在顶栏下面，不等人切页面。
    private func blePairingBanner(code: String) -> some View {
        HStack(spacing: 10) {
            Text(code)
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .textSelection(.enabled)
            VStack(alignment: .leading, spacing: 2) {
                Text("系统配对框弹出时输入这个")
                    .font(.system(size: 12)).foregroundStyle(Color.softWhite)
                if !bleChannel.pairingNonce.isEmpty {
                    Text("新鲜数 \(bleChannel.pairingNonce)")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.dimText)
                }
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.amberSoft.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
    }

    /// 已验证会话的状态页：会话状态、已验证帧数、状态字、放行状态；
    /// 提供「断开会话」与「开启常驻保持」入口。
    private var bleSessionSheetView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("蓝牙钥匙会话")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            VStack(alignment: .leading, spacing: 6) {
                bleSheetRow("会话", bleChannel.isConnectionVerified ? "已验证" : bleChannel.phase.title)
                bleSheetRow("已验证帧", "\(bleChannel.verifiedFrameCount)")
                bleSheetRow("状态字", bleChannel.lastStatusWord ?? "未收到")
                bleSheetRow("放行", bleChannel.vehicleReleased ? "车端已放行（拉门即开）" : "车端未放行")
            }
            .font(.system(size: 14))
            .foregroundStyle(Color.softWhite)
            Text("会话在场 = 钥匙在场：会话保持时拉门即开，不发解锁指令。落锁 = 断开会话后车辆按自身超时落锁（实车观察），本页不显示「已上锁」。")
                .font(.system(size: 12))
                .foregroundStyle(Color.dimText)
            HStack(spacing: 10) {
                if bleChannel.isConnectionVerified, !bleChannel.daemonRunning {
                    Button("开启常驻保持") {
                        let vin = store.session?.vin ?? ""
                        if let profile = DKProfileStore.authorizedProfile(vin: vin) {
                            bleChannel.startDaemon(expectedName: profile.bleFullName, vin: vin)
                        }
                        bleSessionSheet = false
                    }
                    .buttonStyle(.bordered)
                }
                Button("断开会话") {
                    bleChannel.stop()
                    bleSessionSheet = false
                }
                .buttonStyle(.borderedProminent)
                Spacer()
            }
        }
        .padding(20)
        .presentationDetents([.medium])
    }

    private func bleSheetRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Color.dimText)
            Spacer()
            Text(value)
        }
    }
    #endif

    // MARK: PRO 防砖回退提示（v201）

    /// 回退说明胶囊：与更新胶囊同 tokens（tile 底 + hairline
    /// 描边），琥珀色警告三角 + 说明文案 + 右侧关闭钮；点关
    /// 闭即收（待展示标记已在视图创建时消费，不会再出现）
    private var proFallbackPill: some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.amberSoft)
            Text("PRO 车模上次加载异常，已自动切回默认车型，可在设置里重新选择")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.softWhite)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button {
                showProFallbackNotice = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dimText)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frostedPanel(radius: 12)
    }

    // MARK: 更新小提示（v166）

    /// 顶栏下的更新胶囊：薄荷圆点 +「有新版本可用」+ 右侧
    /// 「去更新 ›」；版式与车名卡同 tokens（tile 底 + hairline
    /// 描边），整条可点，点按弹更新说明 sheet
    private func updatePill(_ info: UpdateChecker.Info) -> some View {
        Button {
            updateSheetInfo = info
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(Color.mint)
                    .frame(width: 7, height: 7)
                Text("有新版本可用")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.softWhite)
                Spacer(minLength: 8)
                Text("去更新")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.mint)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.mint)
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            .frostedPanel(radius: 12)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 更新说明 sheet：与个人中心同款（发现新版本 + 服务端
    /// notes 原文 + 去更新 / 暂不更新）
    private func updateSheet(_ info: UpdateChecker.Info) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("发现新版本")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            if !info.notes.isEmpty {
                Text(info.notes)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.softWhite.opacity(0.85))
                    .lineSpacing(4)
            }
            Spacer(minLength: 0)
            if !info.url.isEmpty, let url = URL(string: info.url) {
                Button {
                    updateSheetInfo = nil
                    openURL(url)
                } label: {
                    Text("去更新")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .fill(LinearGradient(colors: [Color(hex: 0x25B465), Color(hex: 0x1D9D57)],
                                                     startPoint: .top, endPoint: .bottom))
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                .buttonStyle(PressableButtonStyle())
            }
            Button {
                updateSheetInfo = nil
            } label: {
                Text("暂不更新")
                    .font(.system(size: 15))
                    .foregroundStyle(Color.dimText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
        }
        .padding(.horizontal, Space.pagePad)
        .padding(.top, 22)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppBackground())
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    /// 展示车名（v118 统一出口）：自定义车名非空优先，否则车辆真实
    /// 车名（经 fullModelName 补全，如「艾瑞泽8高能版2.0T」）
    private var modelName: String {
        CarNameDisplay.resolve(custom: customCarName, real: store.session?.carName)
    }

    // MARK: 顶部胎压条（v118 曾常驻；v126 改与油量状态卡同槽互换：仅展开态显示）

    /// 四轮胎压 + 胎温一条横排（数据与详情页同源：胎压全名键 + 胎温
    /// 短键；缺数据该轮显 —）。样式与状态卡同语言（tile 底 + 发丝描边）
    private var tireStrip: some View {
        HStack(spacing: 0) {
            tireCell("左前", kpaKey: K.leftFrontTyrekPa, barKey: K.lFrontTyre, tempKey: K.lFrontTyreTemp)
            Divider().overlay(Color.hairline).frame(height: 26)
            tireCell("右前", kpaKey: K.rightFrontTyrekPa, barKey: K.rFrontTyre, tempKey: K.rFrontTyreTemp)
            Divider().overlay(Color.hairline).frame(height: 26)
            tireCell("左后", kpaKey: K.leftRearTyrekPa, barKey: K.lRearTyre, tempKey: K.lRearTyreTemp)
            Divider().overlay(Color.hairline).frame(height: 26)
            tireCell("右后", kpaKey: K.rightRearTyrekPa, barKey: K.rRearTyre, tempKey: K.rRearTyreTemp)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frostedPanel(radius: 14)
    }

    private func tireCell(_ label: String, kpaKey: String, barKey: String, tempKey: String) -> some View {
        let p = store.tyreBarText(kpaKey: kpaKey, barKey: barKey)
        let t = store.condStr(tempKey)
        // v171：窄屏机型（390/375pt）与系统大字体下每格只剩八十余
        // pt，原布局内容近 90pt 被截断挤压（Lu 13:22 报）。标签与
        // 单位保完整（fixedSize），数值与胎温可缩放至下限，任何
        // 宽度都不再截断
        return HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(Color.dimText)
                .fixedSize(horizontal: true, vertical: false)
            if p == "-" {
                Text("—")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.dimText)
            } else {
                Text(p)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .layoutPriority(1)
                Text("bar")
                    .font(.system(size: 8))
                    .foregroundStyle(Color.dimText)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if t != "-" {
                Text("\(t)°")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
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
            if store.isHybrid {
                batteryGroup
                    .frame(maxWidth: .infinity)
            } else {
                ecoGroup
                    .frame(maxWidth: .infinity)
            }
            Divider().overlay(Color.hairline).frame(height: 30)
            statusGroup
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
        .frostedPanel(radius: 20)
    }

    private var fuelGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Image(systemName: "fuelpump.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.titanium)
                RollingNumber(text: store.condStr(K.oilSurplus))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("% 油量")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            // v149：量条行右侧加升数（油量% × 55L，一位小数）；
            // 量条相应收窄到 50pt，整行仍居中、与其余三格同高
            HStack(spacing: 5) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.hairline).frame(height: 3.5)
                        if let pct = Double(store.condStr(K.oilSurplus)) {
                            Capsule()
                                .fill(pct < 20 ? Color.amberSoft : Color.mint)
                                .frame(width: g.size.width * CGFloat(min(max(pct, 0), 100)) / 100, height: 3.5)
                        }
                    }
                }
                .frame(width: 50, height: 3.5)
                Text(fuelLitersText)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
                    .frame(width: 34, alignment: .leading)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    // 混动第三格（v169）：电量格与油量格同构（图标 + % + 量条），
    // 量条行右侧换成纯电续航；仅混动 / 纯电车出现，燃油车仍是
    // 平均油耗格（statusStrip 内按 isHybrid 二选一）
    private var batteryGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.mint)
                RollingNumber(text: batteryPercentText)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                Text("% 电量")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 5) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.hairline).frame(height: 3.5)
                        if let pct = store.energy.batteryPercent {
                            Capsule()
                                .fill(pct < 20 ? Color.amberSoft : Color.mint)
                                .frame(width: g.size.width * CGFloat(min(max(pct, 0), 100)) / 100, height: 3.5)
                        }
                    }
                }
                .frame(width: 50, height: 3.5)
                Text(electricRangeText)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.dimText)
                    .frame(width: 38, alignment: .leading)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var batteryPercentText: String {
        guard let p = store.energy.batteryPercent else { return "-" }
        return p == p.rounded() ? String(Int(p)) : String(format: "%.1f", p)
    }

    /// 纯电续航小字（如「85km」；无数据时为空串，占位宽度不变）
    private var electricRangeText: String {
        guard let r = store.energy.electricRangeKm else { return "" }
        return "\(r)km"
    }

    /// 油量升数文本（无数据时为空串，占位宽度不变、版式不跳）
    private var fuelLitersText: String {
        guard let pct = Double(store.condStr(K.oilSurplus)) else { return "" }
        return FuelTank.litersText(percent: pct)
    }

    private var rangeGroup: some View {
        VStack(alignment: .center, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                RollingNumber(text: store.condStr(K.mileageSurplus))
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
                RollingNumber(text: store.condStr(K.averageFuel))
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

    // 第四格：车辆状态。锁车（车锁状态字段=0）且发动机熄火 → 「已驻车」常显（Lu 定）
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
        // v169：充电中优先于驻车/解锁（混动车主最关心的状态）
        if store.energy.charging == true { return "充电中" }
        if store.engineRunning { return "发动机运行中" }
        return store.condStr(K.doorLock) == "0" ? "已驻车" : "已解锁"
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

    // MARK: 底部栈（v118：反馈 → 快捷入口（展开挤掉）→ 控制层；
    // v120：黑条手柄已删，反馈行是全 App 唯一一份（控制层内不再有）

    private var bottomStack: some View {
        VStack(spacing: 0) {
            feedback
            // 播放胶囊（Lu 定）：车辆位置/行程记录快捷行上方，
            // 专管切歌/暂停，点开 CD 播放页，左滑关闭播放
            if musicPlayer.hasCurrent {
                MusicCapsuleView()
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            // 快捷入口行：随展开进度被挤没（高度/间距/透明度同步归零），
            // 展开态由控制层盖住（sheet 式覆盖），收起恢复
            quickNavRow
                .padding(.top, 10 * (1 - layerProgress))
                // v171 修复：frame 高度须把 10pt 顶部间距算进去——此前
                // 总高 46 里被 padding 吃掉 10，按钮实际只剩 36pt，
                // 本体约 44pt，底部圆角被 clipped 裁掉（Lu 13:11 报）
                .frame(height: 56 * (1 - layerProgress))
                .opacity(1 - layerProgress)
                .clipped()
                .allowsHitTesting(layerProgress < 0.5)
            controlLayer
                .padding(.top, 12)
                // v126：面板态层下补偿——面板呼出时层高按面板收拢（展开
                // 362 → 面板 208），差值 154 补在层下：层底抬起、层顶
                // （= 面板落位）保持在 hero 行原位，不再随层高收拢整体
                // 下沉（Lu 04:02 定：落位在控制层顶部）。补偿随 acPanel
                // 走呼出/收起的同一弹簧事务动画
                .padding(.bottom, acPanel ? 154 : 0)
        }
    }

    /// 点击车模切换控制层展开/收起（v120：原黑条手柄 + 拖动手势
    /// 整套删除，Lu 定只保留点击唤出；CarShowcase 的 onModelTap
    /// 回调到这里）。v120 起切换全程无震动（Lu 定，snapLayer 里
    /// 原先那记 .light 触感已去；其他按钮的按压反馈不在此列）
    private func toggleLayer() {
        snapLayer(to: layerOpen ? 0 : 1)
    }

    private func snapLayer(to target: CGFloat) {
        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
            layerProgress = target
        }
        if target == 0 { acPanel = false }
    }

    /// 控制层（v118 合并 / v119 紧凑化）：与三按钮浮岛坞同一个容器——
    /// 展开时容器纵向拉长，三按钮在顶部原位、九宫格紧随其下（v119
    /// 删掉 v118 的 208pt 空调预留槽，Lu 明说不用预留；九宫格瓷砖
    /// 同步收小到定高 58，展开总高从约 600 压到约 350）。
    /// 「两层」感整治（v119，Lu 实机反馈）：审计后本层表面只剩一份——
    /// 容器的一张背景 fill + 一圈描边 + 一次投影；瓷砖去掉各自的投影
    /// （见 TopViewPage），不再有第二张浮面；删槽后坞与格之间也没有
    /// 空带把容器读成两张卡。演示面板是另一模式、不与本层同屏。
    /// 空调面板（v119 生长式呼出）：acPanel 时按钮组整组淡出卸载，
    /// 面板以「空调」瓷砖 frame 为锚（matchedGeometry acGrow）从瓷砖
    /// 里长出来；收起反向缩回、按钮组淡入恢复。v126：面板分支是本
    /// ZStack（.top 对齐）的唯一子视图、落位即层顶（hero 行原位）；
    /// 层高收拢的下沉由 bottomStack 的层下补偿抵消（见彼处注释）
    private var controlLayer: some View {
        ZStack(alignment: .top) {
            if !acPanel {
                VStack(spacing: 0) {
                    heroControls
                    gridZone
                }
                .transition(.opacity)
            } else {
                ACControlCard()
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .contentShape(Rectangle())
                    // 面板自身的点按在此吸收、不穿透到下面的收起兜底；
                    // 卡内按钮（电源/步进）的手势优先级更高、不受影响
                    .onTapGesture { }
                    .matchedGeometryEffect(id: "acGrow", in: acNS, properties: .frame)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 32))
        .onTapGesture {
            // 层内空白（面板以外的区域）单击收起面板；面板关时无操作。
            // 按钮点按优先于容器点按，且面板开时按钮组已卸载、无冲突
            if acPanel { closeACPanel() }
        }
        .frostedPanel(radius: 32)
        .shadow(color: .black.opacity(0.16), radius: 16, y: 8)
    }

    /// 九宫格区（自原控制页整体迁入：9 瓷砖 + 长按换位持久化都在
    /// ControlPanelView 内部）：高度随展开进度开合，收起时裁掉
    private var gridZone: some View {
        ControlPanelView(go: go, onACPanel: { openACPanel() }, acNamespace: acNS)
            .frame(height: gridZoneHeight * layerProgress)
            .opacity(layerProgress)
            .clipped()
            .allowsHitTesting(layerProgress > 0.9)
    }

    /// 九宫格区总高（v119 紧凑 / v120 定格）：顶距 10 + 三行定高
    /// 58×3 + 行距 12×2 + 底距 16（v120 内缩）= 224，恒定——v119
    /// 为控制层内反馈行做的 208/234 伸缩补偿随反馈行删除一并作废
    private var gridZoneHeight: CGFloat { 224 }

    /// 呼出空调面板：从「空调」瓷砖生长（弹簧与缩回同参数）
    private func openACPanel() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.48, dampingFraction: 0.86)) { acPanel = true }
    }

    /// 收起空调面板：反向缩回瓷砖，按钮组随事务淡入恢复
    private func closeACPanel() {
        withAnimation(.spring(response: 0.48, dampingFraction: 0.86)) { acPanel = false }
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
            .frostedPanel(radius: 22)
            .contentShape(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(PressableButtonStyle())
    }

    // MARK: 主控制区（左：闪灯鸣笛 / 中：大圆启动 / 右：解锁-上锁）
    // 启动已接通（A 线 发动机字段 命令，2026-11-28 抓包实证，走 PIN 流程）；闪灯鸣笛
    // v96 接通（A 线 寻车命令，2026-11-29 09:06 抓包实证，走同一套 PIN 流程、
    // 即发即走不轮询），不再是占位。

    private var heroControls: some View {
        HStack(alignment: .center, spacing: 0) {
            // v248 能力门控：Store.controlVisible 按通道分级
            //（STSP 非 listed 不渲染、NTSP 仅 absent 隐藏、
            // A 线恒显——A 线与 NTSP 未知态下三键与旧版一致）
            if store.controlVisible("findCar") {
                sideButton(icon: "speaker.wave.3.fill", label: "闪灯鸣笛") { store.requestFindCar() }
            }
            Spacer()
            if store.controlVisible("engine") {
                bigStartButton
            }
            Spacer()
            if store.controlVisible("lock") {
                lockSideButton
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        // v118：底座背景改由外层 controlLayer 容器统一提供（坞与控制层
        // 是同一个被拉长的容器），这里只留三键本体与内边距
    }

    // MARK: 演示按钮组（v71：Lu 定版式；收进与浮岛坞同风格的容器）
    // v86 行排版（Lu 定）：六个状态键两行（3+3）→ 退出演示模式。
    // v205：第三行「氛围灯｜引擎盖」整行移除（Lu 定，两项演示
    // 功能下线）；v235 开关格已删、v236 部件键恢复可点。
    // v81 定高纪律保留：面板加纵向 fixedSize，高度只随内容、行以固定
    // 行距连续堆叠（v80 用 Color.clear 占位曾把面板撑成近全屏）。

    private var demoPanel: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                demoButton(name: "车窗", word: demoWindowsOpen ? "开" : "关",
                           active: demoWindowsOpen) { demoWindowsOpen.toggle() }
                demoButton(name: "车门", word: demoDoorsOpen ? "开" : "关",
                           active: demoDoorsOpen) { demoDoorsOpen.toggle() }
                demoButton(name: "后视镜", word: demoMirrorsFolded ? "折叠" : "展开",
                           active: demoMirrorsFolded) { demoMirrorsFolded.toggle() }
            }
            HStack(spacing: 10) {
                demoButton(name: "天窗", word: demoSunroofOpen ? "开" : "关",
                           active: demoSunroofOpen) { demoSunroofOpen.toggle() }
                demoButton(name: "后备箱", word: demoTrunkOpen ? "开" : "关",
                           active: demoTrunkOpen) { demoTrunkOpen.toggle() }
                demoButton(name: "车灯", word: demoLightsOn ? "开" : "关",
                           active: demoLightsOn) { demoLightsOn.toggle() }
            }
            // 末行：退出演示模式整行（样式沿用 v86 半宽格同款）
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.35)) { demoMode = false }
                } label: {
                    Text("退出演示模式")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.titanium)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(RoundedRectangle(cornerRadius: 18).fill(Color.softWhite.opacity(0.07)))
                        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.hairline, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 18))
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
        // 纵向定高（v81）：面板只按内容高度，不接受祖先给的拉伸高度
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        // 底座坞与浮岛坞同一套语言（tile 底 + 发丝描边 + 投影）
        .frostedPanel(radius: 32)
        .shadow(color: .black.opacity(0.16), radius: 16, y: 8)
    }

    /// 演示按钮：名称 + 当前状态词（状态词在「开启态」用 mint 标亮）；
    /// v236 起恒可点（演示内手动覆盖生效）
    private func demoButton(name: String, word: String, active: Bool,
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
    }

    /// 大圆主按钮：启动车辆 / 熄火——按当前发动机状态切换（运行判定
    /// 走 Store.engineRunning 正向口径，v196：只有状态字段 == "1"
    /// 才算运行中），走 A 线 PIN 流程；v149（Lu 定）：文案随
    /// 状态翻面——运行中显示「熄火」，与点按动作严格一致（此前
    /// 恒显「启动车辆」，发动机已启动时按钮面与动作打架）。
    private var bigStartButton: some View {
        let running = store.engineRunning
        return Button {
            store.requestEngine(start: !running)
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
                Text(running ? "熄火" : "启动车辆")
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
    /// Store.engineRunning 正向判定，v196）。
    /// v84 治卡顿：v82 用 withAnimation repeatForever 驱动，首页刷新 / 面板
    /// 动画的事务一打断，动画就此停摆、环卡住不动（Lu 实测时不时卡住）。
    /// 改 TimelineView(.animation) 按墙钟时间直接算角度——
    /// angle = (now mod 3.5s) / 3.5s × 360°，不依赖任何动画事务，谁也
    /// 打断不了；isActive = false 时以 paused 停住（省电，环冻在当前角度）。
    private var startFlowRing: some View {
        let tint = store.engineRunning ? Color.mint : Color.softWhite
        let grad = AngularGradient(gradient: Gradient(stops: [
            .init(color: tint.opacity(0), location: 0.0),
            .init(color: tint.opacity(0.30), location: 0.10),
            .init(color: tint, location: 0.19),
            .init(color: tint.opacity(0.30), location: 0.28),
            .init(color: tint.opacity(0), location: 0.38),
            .init(color: tint.opacity(0), location: 1.0),
        ]), center: .center)
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isActive || reduceMotion)) { context in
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
            .rotationEffect(.degrees(reduceMotion ? 0 : angle))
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


/// 蓝牙标志：Material Icons 官方 bluetooth SVG 路径（24×24），
/// SF Symbols 没有蓝牙图标，网上找的 SVG 转成 Shape 填充。
struct BluetoothMark: Shape {
    func path(in rect: CGRect) -> Path {
        // SVG: M17.71 7.71L12 2h-1v7.59L6.41 5 5 6.41 10.59 12 5 17.59
        //      6.41 19 11 14.41V22h1l5.71-5.71L13.41 12l4.3-4.29z
        //      M13 5.83l1.88 1.88L13 9.59V5.83z
        //      M14.88 16.29L13 18.17v-3.76l1.88 1.88z
        let scale = min(rect.width, rect.height) / 24
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * scale, y: rect.minY + y * scale)
        }
        var path = Path()
        let outer: [(Double, Double)] = [
            (17.71, 7.71), (12, 2), (11, 2), (11, 9.59), (6.41, 5),
            (5, 6.41), (10.59, 12), (5, 17.59), (6.41, 19), (11, 14.41),
            (11, 22), (12, 22), (17.71, 16.29), (13.41, 12), (17.71, 7.71),
        ]
        path.move(to: pt(outer[0].0, outer[0].1))
        for p in outer.dropFirst() { path.addLine(to: pt(p.0, p.1)) }
        path.closeSubpath()
        let holeTop: [(Double, Double)] = [(13, 5.83), (14.88, 7.71), (13, 9.59)]
        path.move(to: pt(holeTop[0].0, holeTop[0].1))
        for p in holeTop.dropFirst() { path.addLine(to: pt(p.0, p.1)) }
        path.closeSubpath()
        let holeBottom: [(Double, Double)] = [(14.88, 16.29), (13, 18.17), (13, 14.41)]
        path.move(to: pt(holeBottom[0].0, holeBottom[0].1))
        for p in holeBottom.dropFirst() { path.addLine(to: pt(p.0, p.1)) }
        path.closeSubpath()
        return path
    }
}
