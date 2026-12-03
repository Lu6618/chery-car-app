import SwiftUI

/// 车控面板（ControlPanelView）：v118 起住在首页控制层内（点车模
/// 展开——v120 起黑条与拖动已删、三按钮容器拉长后九宫格升入其下
/// 半部；v120 本面板自带反馈行删除、九宫格加内边距）——原「俯视模式下原地
/// 切换」的独立控制页已取消，本文件只剩面板本体，文件名沿用旧名
///（工程是文件系统同步，改名无收益）。以下为面板的历史口径注：
/// 解锁 / 上锁 / 启动-熄火已接通（A 线，PIN 流程），但入口只留首页——v88 应 Lu 要求
/// 删掉本页的重复瓷砖。车窗通风/关闭 v93 接通（2026-11-29 抓包实证，开关语义：
/// 通风中点按 = 关闭，否则 = 通风；高亮按真实通风状态）。空调 / 座椅加热 /
/// 座椅通风 v94 接通（2026-11-29 08:39 抓包实证，统一端点 空调字段：空调 = 开/关
/// 切换、高亮按状态 空调字段==0；座椅加热 = 主+副驾一起开关、高亮按任一加热开；
/// 座椅通风 = 主驾通风开关、高亮按 主驾通风字段>0）。天窗 v95 接通
/// （2026-11-29 08:59 抓包实证：开天窗 = 关闭→打开 / 已打开→关闭 / 翘起→本地拦截
/// 提示「请先关闭天窗」；天窗翘起 = 关闭→翘起 / 翘起或已打开→关闭；高亮按状态
/// 天窗字段——开天窗按 7=已打开、天窗翘起按 1=翘起）。寻车 / 开车窗
/// v96 接通（2026-11-29 09:06 抓包实证：寻车 = 寻车命令、即发即走不轮询；
/// 开车窗 = 车窗命令字段 "3" 全开，未全开时发 "3"、全开时发 "0" 关闭，高亮按
/// 任一窗状态 3=打开）。后备箱 v98 接通（2026-11-29 10:13 抓包实证：
/// 后备箱命令、载荷只有 {用户标识, 车辆标识}、官方不轮询结果接口；高亮按状态
/// 后备箱状态字段==1，实测枚举 0=关闭 / 1=已解锁）。至此 9 块瓷砖全部接通真命令。
/// v89：瓷砖可长按拖动换位（顺序持久化 app.controlTileOrder），瓷砖整体收小一档。
/// v109：「空调」瓷砖改跳转空调页（ShellPage.ac）——Lu 指出瓷砖纯开关调不了
/// 温度；高亮仍按 空调字段 显示。小组件 / 控制中心 / 快捷指令的空调开关不动。
/// v111 曾改原地钻入内饰；v114 再改定（Lu 22:00）：点「空调」相机完全
/// 不动，空调卡直接出现在车模与九宫格之间的空带里——开合经 onACPanel
/// 交给 HomeView（收法：再点一次瓷砖、点场景空白；v115 起卡上无 ✕）；
/// onACPanel 为 nil 时（防御）才回退 v109 的跳页。
/// VehicleControlView 的空调页入口不变、仍跳 ShellPage.ac。
/// v114 分布（Lu 22:05）：九宫格在车模下方区域内纵向均匀铺开——行列
/// 间距统一 12pt、三行等高填满可用高度，不再贴底抱团。v115 定格
/// （Lu 22:35）：九宫格永久保持面板打开时的让位态、留白恒 40%，
/// 面板槽位常设，开关面板不再有布局动画（详见 HomeView）。
/// v119（Lu 实机修正单）：槽位模式正式作废——点「空调」= 按钮组全隐、
/// 面板以本页「空调」瓷砖为锚（matchedGeometry acGrow，命名空间由
/// HomeView 下传 acNamespace）从瓷砖里长出来占满控制层，收起缩回；
/// 关法只剩单击面板以外的区域。九宫格改定高紧凑：三行各 58pt、
/// 瓷砖内容收紧；瓷砖去掉各自投影（控制层只留容器一份表面，治
/// 「两层」感）。
struct ControlPanelView: View {
    @EnvironmentObject private var store: AppStore
    /// 页间导航（MainShellView 的 navigate 经 HomeView 下传）
    let go: (ShellPage) -> Void
    /// 空调瓷砖的面板呼出回调（v114 起 HomeView 注入，v119 改生长式）：
    /// 非 nil 时优先于跳页；面板打开期间瓷砖随按钮组整组隐藏，本回调
    /// 只负责「开」，收起走点按面板以外区域
    var onACPanel: (() -> Void)? = nil
    /// 空调面板生长动画的 matchedGeometry 命名空间（v119，HomeView
    /// 持有并下传）：「空调」瓷砖以它做源锚点，面板在 HomeView 侧以
    /// 同 id 做目标
    var acNamespace: Namespace.ID? = nil
    // 订阅背景色（v53）：主题色变化时本面板直接重绘，前景 token 跟着翻转（同 HomeView 的修复）
    @AppStorage("app.bgChoice") private var bgChoice = BgChoice.graphite.rawValue
    @AppStorage("app.bgCustomHex") private var bgCustomHex = "#8FB8DD"
    /// 瓷砖顺序（v89）：逗号分隔的瓷砖 ID，缺失/异常回默认序；新瓷砖不在表中时按默认序补到末尾
    @AppStorage("app.controlTileOrder") private var tileOrderRaw = ""

    /// 当前所选背景是否深色（v184 磨砂瓷砖的衬色方向判定，与
    /// Color token 的翻转口径同一来源 BgPalette）
    private var darkBg: Bool { BgPalette.isDark(choice: bgChoice, customHex: bgCustomHex) }

    /// 一块瓷砖的静态定义（ID 供排序持久化与拖放交换）
    private struct TileSpec: Identifiable {
        let id: String
        let icon: String
        let label: String
    }

    /// 默认顺序（v88 定版的 9 块 + v184 新增哨兵模式 / 防盗提醒
    /// 2 块，补在末尾——存量用户的已存顺序里没有这两块，按
    /// orderedTiles 的补尾规则自动出现在最后，不动其既有排布）
    private static let tileSpecs: [TileSpec] = [
        TileSpec(id: "ac", icon: "fan.fill", label: "空调"),
        TileSpec(id: "find", icon: "speaker.wave.3.fill", label: "寻车"),
        TileSpec(id: "trunk", icon: "car.rear.fill", label: "开后备箱"),
        TileSpec(id: "vent", icon: "wind", label: "车窗通风"),
        TileSpec(id: "window", icon: "car.window.right", label: "开车窗"),
        TileSpec(id: "sunroof", icon: "sun.max.fill", label: "开天窗"),
        TileSpec(id: "sunroofTilt", icon: "chevron.up.square.fill", label: "天窗翘起"),
        TileSpec(id: "seatHeat", icon: "flame.fill", label: "座椅加热"),
        TileSpec(id: "seatVent", icon: "snowflake", label: "座椅通风"),
        TileSpec(id: "sentinel", icon: "eye.fill", label: "哨兵模式"),
        TileSpec(id: "theft", icon: "bell.fill", label: "防盗提醒"),
    ]

    /// 当前顺序：持久化序优先（只收录仍存在的 ID），未收录的按默认序补尾。
    /// v184 通道显隐（与 ACView 前除霜/空气净化的按通道做法一致）：
    /// 防盗提醒只有 A 线有确证参数，ASC 车上整块不出现（哨兵模式
    /// 双线都有、恒显示）；过滤在排序之前做，持久化序里残留的
    /// theft 在 ASC 上被 byID 自然滤掉、回 A 线车又原样出现。
    /// v185 能力显隐叠加在通道过滤之上（tileVisible）：本车
    /// 权限表不支持的瓷砖整块不出现；过滤只决定「当前显示
    /// 序」，持久化序不动——能力恢复（补拉到表 / 换车）时
    /// 瓷砖按原排序位置自动回来
    private var orderedTiles: [TileSpec] {
        let specs = Self.tileSpecs.filter {
            ($0.id != "theft" || !store.isASC) && tileVisible($0.id)
        }
        let byID = Dictionary(uniqueKeysWithValues: specs.map { ($0.id, $0) })
        var seen = Set<String>()
        var out: [TileSpec] = []
        for id in tileOrderRaw.split(separator: ",") {
            let key = String(id)
            if let spec = byID[key], seen.insert(key).inserted { out.append(spec) }
        }
        for spec in specs where !seen.contains(spec.id) { out.append(spec) }
        return out
    }

    /// 瓷砖 ↔ 能力键映射（v185，映射只认 hajirui 27 键矩阵的
    /// 确证对应，见 Capabilities）：开关型瓷砖传开/关两键、
    /// 任一命中即显示（执行方向由状态决定，两向都得有权限
    /// 才完整，但只剩单向权限时藏掉整块更误事——与矩阵
    /// ANY 语义同精神）；seatHeat 瓷砖是主+副驾成对开关，
    /// 任一座有加热权限即显示。防盗提醒在矩阵里无对应键
    /// （无映射），按 Store.unmappedFeatureVisible 口径：
    /// 有权限表才显示
    private func tileVisible(_ id: String) -> Bool {
        switch id {
        case "ac": return store.capabilityOK([Capabilities.climateOn, Capabilities.climateOff])
        case "find": return store.capabilityOK([Capabilities.findCar])
        case "trunk": return store.capabilityOK([Capabilities.trunkOpen])
        case "vent": return store.capabilityOK([Capabilities.windowVent])
        case "window": return store.capabilityOK([Capabilities.windowOpen, Capabilities.windowClose])
        case "sunroof": return store.capabilityOK([Capabilities.sunroofOpen, Capabilities.sunroofClose])
        case "sunroofTilt": return store.capabilityOK([Capabilities.sunroofTilt])
        case "seatHeat": return store.capabilityOK([Capabilities.seatHeatDriver, Capabilities.seatHeatPassenger])
        case "seatVent": return store.capabilityOK([Capabilities.seatVentDriver])
        case "sentinel": return store.capabilityOK([Capabilities.sentinelOn, Capabilities.sentinelOff])
        case "theft": return store.unmappedFeatureVisible
        default: return store.unmappedFeatureVisible
        }
    }

    /// 拖放落位：把 draggedID 与 targetID 在当前序里交换并写回持久化
    private func swapTiles(_ draggedID: String, with targetID: String) {
        guard draggedID != targetID else { return }
        var ids = orderedTiles.map(\.id)
        guard let from = ids.firstIndex(of: draggedID),
              let to = ids.firstIndex(of: targetID) else { return }
        ids.swapAt(from, to)
        tileOrderRaw = ids.joined(separator: ",")
    }

    var body: some View {
        // v120：本面板内的执行反馈行删除——与 HomeView bottomStack
        // 的反馈行同源（doorPhase）重复渲染（截图里两排同文），全
        // App 只保留 HomeView 那一处；随之 HomeView 侧为它做的高度
        // 补偿（208/234）也已作废。九宫格在控制层内加内边距（左右
        // 与底部各 16，与三按钮区边距同语言），不再贴层边
        controlGrid
            .padding(.top, 10)
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            // v184：防盗提醒状态不在车况里，进面板时 GET 回读一次
            // （仅 A 线，Store 内按通道拦截；操作确认后另有回读）
            .task { await store.refreshTheftRemind() }
    }

    // MARK: 全部控制项（3×3，长按拖动换位）

    /// 九宫格（v114 手动 3×3 行列栈 / v119 定高紧凑）：行列间距统一
    /// 12pt、三行各定高 58pt（v119，Lu 定：瓷砖缩小、整体更矮，把
    /// 空间让给车模；不再随可用高度拉伸）。长按拖动换位（v89）的
    /// 承载与拖放/点按逻辑零改动
    private var controlGrid: some View {
        VStack(spacing: 12) {
            ForEach(Array(tileRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 12) {
                    ForEach(row) { spec in
                        tile(icon: tileFace(spec).icon, label: tileFace(spec).label,
                             indicator: tileIndicator(spec.id)) {
                            tileAction(spec.id)
                        }
                            .frame(height: 58)
                            // v119：仅「空调」瓷砖挂生长动画的源锚点
                            // （命名空间缺省时为空操作）
                            .modifier(ACTileAnchor(tileID: spec.id, namespace: acNamespace))
                            // v89：长按拖起、拖到目标瓷砖上松手即交换位置（顺序持久化）；
                            // 短按仍是原来的瓷砖点按，动作逻辑零改动
                            .draggable(spec.id)
                            .dropDestination(for: String.self) { dropped, _ in
                                guard let draggedID = dropped.first else { return false }
                                swapTiles(draggedID, with: spec.id)
                                return true
                            } isTargeted: { _ in }
                    }
                }
            }
        }
    }

    /// 当前顺序按每行 3 块切行（A 线 11 块 = 3+3+3+2；ASC 无
    /// 防盗瓷砖 10 块 = 3+3+3+1，切行逻辑本身与块数无关）
    private var tileRows: [[TileSpec]] {
        let tiles = orderedTiles
        return stride(from: 0, to: tiles.count, by: 3).map {
            Array(tiles[$0..<min($0 + 3, tiles.count)])
        }
    }

    /// 瓷砖按钮面（v149，Lu 定：与小组件开关同款逻辑——按钮面 =
    /// 点下去将执行的动作，由当前真实状态驱动，命令确认并刷新到
    /// 新状态后随状态翻面，不做点击即翻的乐观翻面）：开车窗↔关
    /// 车窗（非全关即关面）、开天窗↔关天窗（已打开为关面；翘起
    /// 时仍是开面、点按走既有本地拦截）、天窗翘起↔关闭翘起
    /// （翘起或已打开为关面，与动作口径一致）、座椅加热/通风
    /// 开↔关（图标随文案换：加热开面实心火苗、关面空心）。
    /// 单向例外（保持原面）：寻车/开后备箱（无关闭命令）、空调
    /// （打开面板不是直控）、车窗通风（模式键，未在 Lu 清单内）
    private func tileFace(_ spec: TileSpec) -> (icon: String, label: String) {
        switch spec.id {
        case "window":
            return store.windowsAnyNotClosed
                ? (spec.icon, "关车窗") : (spec.icon, "开车窗")
        case "sunroof":
            return store.sunroofOpened
                ? (spec.icon, "关天窗") : (spec.icon, "开天窗")
        case "sunroofTilt":
            return (store.sunroofTilted || store.sunroofOpened)
                ? ("chevron.down.square.fill", "关闭翘起")
                : (spec.icon, "天窗翘起")
        case "seatHeat":
            return store.anySeatHeatingOn
                ? ("flame", "关座椅加热") : ("flame.fill", "开座椅加热")
        case "seatVent":
            return store.driverSeatVentilatingOn
                ? (spec.icon, "关座椅通风") : (spec.icon, "开座椅通风")
        case "sentinel":
            // v184：面以车况回读 sentinelMode 为准（开着 → 关面
            // 空心眼，与 seatHeat 的开=实心/关=空心同语言）
            return store.sentinelOn
                ? ("eye", "关哨兵模式") : ("eye.fill", "开哨兵模式")
        case "theft":
            // v184：面以 GET 回读值为准；尚未读到（nil）显示
            // 中性面，点按先回读（见 tileAction），不臆测
            if let on = store.theftRemindOn {
                return on ? ("bell", "关防盗提醒") : ("bell.fill", "开防盗提醒")
            }
            return (spec.icon, spec.label)
        default:
            return (spec.icon, spec.label)
        }
    }

    /// 瓷砖高亮口径：全部按真实状态（vent=任一窗通风、window=任一窗全开、ac=空调开、
    /// seatHeat=任一座椅加热开、seatVent=主驾通风开、sunroof=天窗已打开、
    /// sunroofTilt=天窗翘起、trunk=后备箱已解锁 后备箱状态字段==1），
    /// 寻车无状态可读，不高亮
    private func tileIndicator(_ id: String) -> Bool {
        switch id {
        case "trunk": return store.trunkOpen
        case "vent": return store.windowsVentilating
        case "window": return store.windowsFullyOpen
        case "ac": return store.airOn
        case "seatHeat": return store.anySeatHeatingOn
        case "seatVent": return store.driverSeatVentilatingOn
        case "sunroof": return store.sunroofOpened
        case "sunroofTilt": return store.sunroofTilted
        case "sentinel": return store.sentinelOn
        case "theft": return store.theftRemindOn == true
        default: return false
        }
    }

    /// 瓷砖动作：全部已抓包实证接真动作（vent v93、ac/seatHeat/seatVent v94、
    /// sunroof/sunroofTilt v95、find/window v96、trunk v98）
    private func tileAction(_ id: String) {
        switch id {
        case "trunk":
            store.requestTrunk()
        case "find":
            store.requestFindCar()
        case "vent":
            store.requestWindow(store.windowsVentilating ? .close : .ventilate)
        case "window":
            // 开车窗（v149 翻面口径）：非全关→关闭（"0"）；全关或
            // 无数据→全开（"3"），与按钮面严格一致（此前是未全开
            // →全开，通风/半开时与「关车窗」面会打架）
            store.requestWindow(store.windowsAnyNotClosed ? .close : .open)
        case "ac":
            // v119：呼出空调面板（HomeView 接管生长动画）；无回调才跳页兜底
            if let onACPanel { onACPanel() } else { go(.ac) }
        case "seatHeat":
            store.requestSeatHeatPair(on: !store.anySeatHeatingOn)
        case "seatVent":
            store.requestSeat(key: K.dSeatVentilateState,
                              on: !store.driverSeatVentilatingOn, name: "主驾座椅通风")
        case "sunroof":
            // 开天窗：关闭→打开；已打开→关闭；翘起→照官方 App 本地拦截，
            // 不发命令、直接提示「请先关闭天窗」
            if store.sunroofTilted {
                store.notifySunroofTiltedBlock()
            } else if store.sunroofOpened {
                store.requestSunroof(op: "0", name: "天窗关闭")
            } else {
                store.requestSunroof(op: "1", name: "天窗打开")
            }
        case "sunroofTilt":
            // 天窗翘起：关闭→翘起；翘起 / 已打开→关闭
            if store.sunroofTilted || store.sunroofOpened {
                store.requestSunroof(op: "0", name: "天窗关闭")
            } else {
                store.requestSunroof(op: "2", name: "天窗翘起")
            }
        case "sentinel":
            // v184：按回读状态发反向命令（翻面在命令确认 +
            // 车况刷新后随 sentinelOn 变，不做乐观翻面）
            store.requestSentinel(on: !store.sentinelOn)
        case "theft":
            // v184：已读到状态 → 发反向 SET；还没读到 → 点按
            // 只触发一次 GET 回读（不拿未知态猜方向发命令）
            if let on = store.theftRemindOn {
                store.requestTheftRemind(on: !on)
            } else {
                Task { await store.refreshTheftRemind() }
            }
        default:
            break
        }
    }

    /// 瓷砖样式（v86 与首页统一，Lu 定）：旧版只有一条 hairline 描边、无
    /// 填充，与首页按钮（渐变填充圆/坞）不是一个语言。改按首页口径：
    /// softWhite 同色系深浅渐变填充（topLeading → bottomTrailing，与首页
    /// 大圆钮 0.20→0.05 / 侧圆钮 0.14→0.04 同族）、圆角 18、hairline
    /// 极淡描边；图标 .light + 标签与首页侧钮同族。双态（indicator =
    /// 当前状态命中，如已解锁/已锁）只靠填充加深区分（0.24→0.09 vs
    /// 常规 0.10→0.03），不引入新颜色；原状态小横条保留。只改样式：
    /// 网格布局、动作与状态逻辑一律不动。
    /// v89：整体收小一档。v114：曾加纵向拉伸随行高填满。
    /// v119（Lu 定）：定高 58 紧凑版——图标 22→19（框高 25→21）、
    /// 标签 12→11、行距 5→3、竖向内边距 9→6；**去掉瓷砖各自的投影**
    /// （v86 起的 shadow 0.14/r10/y4）：控制层只留容器一份投影，
    /// 瓷砖不再读作浮在层上的第二张面（治「两层」感）。
    /// v184（Lu 定）：全部瓷砖统一改磨砂玻璃面——底换原生
    /// ultraThinMaterial（与 GlassDisc 的降版回退同材质语言），
    /// 叠三层保可读性：①瓷砖子树强制 colorScheme 与所选背景
    /// 同向——Material 按环境外观渲染、与系统外观走，若不强制，
    /// 系统深色 + 用户浅底（或反之）时材质朝系统方向、与按
    /// 背景翻转的前景 token 同色糊掉（离线对比度模拟：反向时
    /// 标签对比度跌到 1.5–2.5，强制同向后 16 档预设全 ≥7）；
    /// ②与所选背景同向的极淡衬色（深底压一层黑 0.20 / 浅底提
    /// 一层白 0.22）再兜一层；③原 v86 的 softWhite 渐变（透明
    /// 度略降，材质已自带体量），双态仍只靠它加深区分；描边 =
    /// hairline 打底 + 一道自上而下的高光渐变边（玻璃上缘
    /// 受光）。投影按 Lu v184 口径恢复极轻一份（0.10/r6/y2，
    /// 远弱于 v86 的旧值）。尺寸 / 行高 / 翻面 / 拖拽 / 点按
    /// 链路零改动，只换视觉层
    private func tile(icon: String, label: String, indicator: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .light))
                    .foregroundStyle(Color.softWhite)
                    .frame(height: 21)
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.titanium)
                RoundedRectangle(cornerRadius: 1)
                    .fill(indicator ? Color.softWhite : Color.clear)
                    .frame(width: 18, height: 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 6)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(darkBg ? Color.black.opacity(0.20)
                                     : Color.white.opacity(0.22))
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(
                            colors: indicator
                                ? [Color.softWhite.opacity(0.20), Color.softWhite.opacity(0.07)]
                                : [Color.softWhite.opacity(0.08), Color.softWhite.opacity(0.02)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(LinearGradient(
                        colors: [Color.softWhite.opacity(0.30),
                                 Color.softWhite.opacity(0.03)],
                        startPoint: .top, endPoint: .bottom), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.10), radius: 6, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            // v184：材质渲染方向跟随 App 所选背景而非系统外观
            // （见上方注①）；前景 token 本就按背景翻转，两边同向
            .environment(\.colorScheme, darkBg ? .dark : .light)
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// 空调瓷砖的生长动画源锚点（v119）：仅 id == "ac" 且命名空间存在时
/// 挂 matchedGeometryEffect(isSource: true)，其余瓷砖/缺省情形原样
/// 返回（面板目标在 HomeView 侧以同 id "acGrow" 承接）
private struct ACTileAnchor: ViewModifier {
    let tileID: String
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if tileID == "ac", let namespace {
            content.matchedGeometryEffect(id: "acGrow", in: namespace,
                                           properties: .frame, isSource: true)
        } else {
            content
        }
    }
}
