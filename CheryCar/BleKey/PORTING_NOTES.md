# 蓝牙重建 · 移植说明（rebuild/ble-zhilian）

- 基准：`Lu6618/chery-car-app` main @ `bfb1f4f`；zhilian 方为
  `q10283245/zhilian-car-control` @ `c26482f`（2026-12-07 开源的蓝牙钥匙实现）。
- 原则：严格按 zhilian 文档（`docs/BLUETOOTH_KEY.md`）重建；旧蓝牙栈整删，
  包括三处旧扩展（ta 三件套手动导入、0A/A1 VIN 回显尾巴取挑战、notify + 轮询读
  FFF2），一律没有加回来。

## 1. 删除清单

- `CheryCar/BleKey/` 全目录 11 文件：BleKeyAutoConnect、BleKeyConfigBuilder、
  BleKeyCore、BleKeyDiagnostic、BleKeyMaterialBridge、BleKeyMaterialImport、
  BleKeyScanOnce、BleKeyService、BleKeySession、BleKeyView、IngeekKit。
- `CheryCar/BleProbe.swift`、`CheryCar/DkProbe.swift`（旧探针；领料的 HTTP
  `op 102/00/01/62/64` 流程随 DkProbe 一起删，不再保留）。
- `CheryCar/IngeekBridge.h`、`.m` 与 `CheryCar/Bridging-Header.h`（整个 ObjC
  桥接层删除；`SWIFT_OBJC_BRIDGING_HEADER` 设置已从 4 个 target 配置里去掉）。
- `CheryCar/Views/BleKeyProbeView.swift`、`docs/blekey/`、
  `.github/workflows/blekey-smoke.yml`。
- `SettingsView` 的 `.bleKey` / `.bleProbe` 入口改接新页面（见 §5）。

保留：`Frameworks/IngeekDK.framework` + `Ares.framework`（厂商桥接仍需）、
`AppInfo.plist` 的 `NSBluetoothAlwaysUsageDescription`、
`.github/workflows/ios.yml`。

## 2. 移植清单

### 2.1 SDK 包 → `Packages/CheryBLEKeySDK/`

`sdk/chery-vehicle-sdk/apple-ble` 原样 vendoring：`Package.swift` +
`Sources/CheryBLEKeySDK/` 下 26 个源文件，**不带 Tests**，`Package.swift`
里的 `testTarget` 已删。swift-tools 5.9、iOS 15+、零依赖。
含规范分片器 `IngeekBLERequestFragmenter`、严格应答重组器
`IngeekBLEResponseAssembler`、帧定义 `IngeekBLEFrame`、串行握手
`IngeekClassicHandshake`、领料客户端 `IngeekProvisioningClient` 等。
本 App target 通过本地 Swift 包依赖它（见 project.pbxproj 的
`XCLocalSwiftPackageReference`）。

### 2.2 App target → `CheryCar/BleKey/`

| 文件 | 来源 | 适配 |
|---|---|---|
| `LocalBLEConfiguration.swift` | zhilian 同名文件 | Keychain 服务名改成 `com.lu6618.cherycar.blekey.config`（用户原命名空间，不用 zhilian 的 `zhilian.ble.local-config.v1`） |
| `SelfPairing.swift` | 同名文件 | 原样 |
| `PairCode.swift` | 同名文件 | 原样（类型 2 公式，与旧 `BleKeyCore.pairCode` 逐字一致） |
| `SelfKeyChannel.swift` | 同名文件 | 见 §3（P0 适配） |
| `DigitalKeyService.swift` | 同名文件 | 会话来源改用 `CherySessionBridge`（见 §4）；`import CheryVehicleSDK` 已删 |
| `IngeekVendorBridge.swift` | 同名文件 | 两处登录态读取改用 `CherySessionBridge`（见 §4） |
| `PairingAttempt.swift` | 同名文件 | 原样 |
| `PairingWatcher.swift` | 同名文件 | 原样 |
| `SelfKeyFlowPolicy.swift` | 同名文件 | 原样 |
| `KeyMaterialReset.swift` | 同名文件 | 原样（含 wipe 会删 `Documents/ta/`——这是 zhilian 自带的排障清理，不是旧的手动导入） |
| `BroadcastSniffer.swift` | 同名文件 | 原样 |
| `GATTDump.swift` | 同名文件 | 原样 |
| `BLETrafficTap.swift` | 同名文件 | 原样 |
| `BleProbe.swift` | zhilian 同名诊断文件 | 原样（只读信号探测；与旧的同名探针不是同一个文件） |
| `NearbyKeeper.swift` | zhilian 同名文件 | 原样（GATTDump 与 IngeekVendorBridge 都依赖它，常驻近场扫描） |
| `SelfPairingConfigurationStore.swift` | 同名文件 | 去掉 `VehicleBLEMetadata`（见 §4）；`expectedName` 不再接受 metadata 参数，`record(metadata:)` 已删；`expectedName` 内原 `if let metadata, canonicalVIN(metadata.vin) != vin` 云端 VIN 交叉校验随 metadata 参数一起去掉（2026-12-10 构建 2 报错 `cannot find 'metadata' in scope` 后删，VIN 仍由 `canonicalVIN` + profile/缓存校验） |
| `VehicleShortcutError.swift` | 从 `VehicleShortcutPolicy.swift` 只抽错误类型 | 该文件其余部分依赖 CheryVehicleSDK 的 Vehicle/VehicleSnapshot，不移植 |
| `CherySessionBridge.swift` | 新写 | 见 §4 |
| `VehicleBLEMetadata.swift` | 新写（2026-12-10 自动化补回） | 本地 JSON 类型，不依赖 CheryVehicleSDK；解析车辆列表原始条目（`CheryAPI.vehicleListRaw`）里的 bleMac/rawBLEIdentifier、pairCodeType、bleNameType、modelCode/customerData，语义与 zhilian 原版一致（只认当前 VIN、来源冲突作废、至少一个蓝牙字段）；只给 BleKeyView 的「从云端车辆资料填入」用 |
| `BleKeyView.swift` | 新写 | 见 §5 |
| `BleKeyDiagnosticsView.swift` | 新写 | 见 §5 |

**没有移植的：**
- `VehicleBLEMetadata.swift` 的 zhilian 原版（依赖 CheryVehicleSDK 的
  `JSON` 类型）没有原样搬；2026-12-10 已用本地 `[String: Any]` 类型
  补回（`CheryCar/BleKey/VehicleBLEMetadata.swift`，见 §5 自动填入），
  云端车辆资料自动填配置的路已接回——但只填车辆列表实际返回的字段，
  服务地址、AppId、应用指纹、请求密钥车辆列表里没有，仍需手填。
- `VehicleShortcutPolicy.swift` 除错误类型外的部分、zhilian 的 UI
 （`SelfKeyView` / `DigitalKeyView` / `DigitalKeyBLEView` /
  `IngeekVendorView`，依赖 zhilian 的 AppModel）、`CheryVehicleSDK` 整包。
- `IngeekBLEFragmentation.swift` 与 `IngeekClassicHandshake.swift` 已在 SDK
  包里，App target 不重复放。

## 3. P0 修正（比对报告 §5 的两项，做到新实现里）

1. **认证分片走规范分片器。** `SelfKeyChannel.authenticate` 原来手写切片、
   首片写死 `0xF2`（只在恰好 2 片时与规范一致；单片也不走 `0xA1`）。
   现改走 SDK 的 `IngeekBLERequestFragmenter.fragment(body:messageID:serial:mtu:)`
   （单片 `0xA1`、首片 `0xF0+总数`、后续倒数），`mtu` 取
   `peripheral.maximumWriteValueLength(for: .withResponse) + 3`（ATT MTU），
   serial 用新增的 `frameSerial` 计数器（1 起，32767 后回 1）。
   **行为变化**：切片大小从固定 122B 改成 MTU-9（MTU 185 时 176B）；
   508B 满载荷从 5 片变成 3 片，首片标记随之从 `0xF5` 变成 `0xF3`。
   无 SDK 包时回落到原作者的手动分片（`#else` 分支，仅保证可编译）。
   会话请求（80B，`0x03/a1`）本来就是单片 `0xA1`，不动。
2. **应答重组（宽松版）。** `SelfKeyChannel` 新增 `responseAssembler`
   （SDK 的严格组装器）与两个入口：
   - `tryAssemble`：通知级先过组装器——组好了交付、首片已缓存就吞下等后
     续片；组装器拒绝（常见于 ATT 层半包）时返回 false，落到原有缓冲拼包。
   - `deliverPacket`：缓冲拼包出口再过一次组装器；严格校验拒绝时把组装
     器复位、按单帧原样交付，不丢包。
   每轮连接开始（`prepareForCycle` / `reset`）清空 `pendingFrames` 时一并
   `responseAssembler.reset()`。不校验顺序、不拒孤片：第一版只组包。
3. **配对码连上后刷新**：zhilian 原版 `authenticate` 开头已有
   `observePairingWindow`（配对时等 2.5 秒看车端换发的新鲜数），原样保留。
   旧 `BleKeyConfigBuilder.autoScanned` 的「广播名后缀当原始 ID」备选口径
   随旧栈一起删了（zhilian 明确禁止，不再提供）。
4. **重试前清缓冲**：`prepareForCycle` / `reset` 本来就清 `pendingFrames`，
   核实无改动；本重建没有方言重试循环（单次规范分片，无三方言穷举）。

## 4. 适配点：CheryVehicleSDK 依赖

zhilian 的 `DigitalKeyService` 与 `IngeekVendorBridge` 用
`KeychainStore.loadActiveCherySession()` 拿 `Session`（`sdk` / `app` 两本
JSON 字典 + `phone`）。本仓库不搬 `CheryVehicleSDK` 整包，改为新写的
`CherySessionBridge.loadActive()`，直接读本 App 现有登录态
（`CheryAPI.loadSession()`，Keychain 账号 `chery.session.v1`）：
`phone` → `Session.phone`，`sdkToken` → `Session.sdkToken`，
`dtspUserId` → `Session.dtspId`，`accessToken` → `Session.accessToken`。
`DigitalKeyService` 两处与 `IngeekVendorBridge` 两处调用点已按此改写；
找不到会话时返回 nil，调用方按「未登录」处理，不编造。

编号提醒：zhilian 的领料操作码 `00` 初始化 / `35` 状态查询 / `31` 下载
是 SDK 层编号；旧 DkProbe 的 HTTP `op 102/00/01/62/64` 是另一套编号，
不要按数字对号（见比对报告 §3）。新 `DigitalKeyService` 直接调 SDK 的
`IngeekProvisioningClient`，不再经过旧 HTTP 流。

## 5. UI

- `BleKeyView.swift`（新）：配置 JSON 粘贴 → 解码 DKProfile → 校验
  VIN / 12 位后缀 / 有效期 → `DKProfileStore.saveLocal`；领料三步
  （读账号 → 00 初始化 → 35 查询 → 31 领取）状态展示；自研通道启动 /
  常驻 / 停止 + 阶段 + 日志。状态只分 提交 / 回执 / 已验证 三档。
  模板 JSON 的 `exp` 取保存时起一年后的时间戳（用户可见、可改），
  **没有引入 2100 年默认过期**；`DKProfile.exp` 必填，过期配置保存时拒绝。
- `BleKeyView.swift` 的自动填入（2026-12-10，**只改草稿，不保存**，
  仍由用户点「保存配置」落盘）：
  - 「从云端车辆资料填入」：拉一次 `CheryAPI.vehicleListRaw`，用本地
    `VehicleBLEMetadata` 解析本车行的 bleMac/rawBLEIdentifier、
    pairCodeType、bleNameType、modelCode/customerData，写进草稿 JSON。
    能填：VIN、车型、原始 BLE ID、配对码类型、名称类型；原始 ID +
    名称类型 2 时按 SHA256 派生 bleSuffix（blePrefix CHR）。
    填完在提示里写清实际填了什么、仍需手填什么。仍需手填：
    appId/companyId/apiBase/apiPath/dkFingerprint/dkParamKey（车辆列表
    里没有）；云端没返回原始 ID 时后缀也填不了。只认当前 VIN 的行，
    找不到该车不替用户挑另一辆。
  - 「扫描附近车机」：`BroadcastSniffer.scanNames` 扫约 10 秒，列出
    CHR + 12 位十六进制的广播名（带最强 RSSI），点选填 blePrefix /
    bleSuffix。明确不推导 rawBLEIdentifier；扫不到显示「附近没扫到
    车机广播，靠近车再试」，不假装扫到。
- `BleKeyDiagnosticsView.swift`（新）：信号探测、广播观察、GATT 导出、
  配对观察、连接触发观察、GATT 抓包开关。只观察，不发控车指令。
- 首页蓝牙按钮（2026-12-10，`HomeView.bleHomeButton`，车名卡片右侧）：
  状态四档——未连接（灰）/ 连接中（白）/ 等待配对（琥珀）/ 已验证·
  已放行（绿）。未连接时点按自动走「扫描→连接→配对→已验证会话」：
  需系统配对先跑单次（配对窗口与配对码在这一轮里，配对码横幅挂在
  顶栏下，与蓝牙钥匙页同款文案），配对完成后走常驻保持会话；已验
  证或连接中时点按弹出会话状态页（会话状态、已验证帧数、状态字、
  放行状态；可断开会话、可开启常驻保持）。未保存本地配置时点按弹
  提示去「设置 → 蓝牙钥匙」保存，不静默失败。
- `SettingsView`：`.bleKey` 接 `BleKeyView`，`.bleProbe` 接
  `BleKeyDiagnosticsView`，标题「领证探针」改成「蓝牙诊断」。
- 旧 UI 里的 `appId` 字面量、ta 导入入口、SDK 体检按钮等随旧栈全部删除；
  新代码里不含任何密钥、字面量凭据与个人数据——`appId` / `companyId` /
  `dkFingerprint` / `dkParamKey` 一律来自用户自己粘贴的 DKProfile 配置。

## 6. 工程接线（project.pbxproj）

- 本项目用 `PBXFileSystemSynchronizedRootGroup`（同步组）：`CheryCar/` 下
  的 Swift 文件增删自动进编译，不用逐个加 fileRef / buildFile。
- 新增本地 Swift 包：`XCLocalSwiftPackageReference`（相对路径
  `Packages/CheryBLEKeySDK`）+ `XCSwiftPackageProductDependency`
  （`CheryBLEKeySDK`），产品已加进 app target 的 Frameworks 阶段与
  `packageProductDependencies`。
- `CheryCar` target 的 Debug / Release 加 `BLUETOOTH_KEYS_ENABLED`
  编译条件（`SWIFT_ACTIVE_COMPILATION_CONDITIONS`，跟现有写法一致）。
- 删 Bridging Header 文件的同时，去掉了 4 个 target 配置里的
  `SWIFT_OBJC_BRIDGING_HEADER` 设置（app 与 widgets 各两档）。
- 构建走 `.github/workflows/ios.yml`（macOS runner，编无签名 IPA）。

## 7. 仍需验证（未验证，不宣称已验证）

- **无实车测试**：本机无 Xcode、无法本地编译，构建以 GitHub Actions
  为准；配对、握手、会话、状态帧一律要在真车上跑过才算数。
- **首片标记边界**：508B 满载荷现在是 3 片、首片 `0xF3`（MTU 185 时）；
  旧实现是 5 片、首片 `0xF2`。车端到底认哪个、单片认证是否走 `0xA1`，
  只能实车或抓包确认。
- **切片容量**：从固定 122B 改成 MTU-9。车端是否接受 176B 单片，需实车确认。
- **领料**：需要真实官方账号 + DKProfile 配置里的 `appId` / `companyId` /
  `apiBase` / `apiPath` / `dkFingerprint` / `dkParamKey`（须由主人自己的
  互操作配置提供）；`00/35/31` 与旧 HTTP `op` 编号的对应关系未实测。
- **厂商桥接**：`IngeekVendorBridge` 是运行时适配（`NSClassFromString`），
  以 `IngeekDK.framework` / `Ares.framework` 实际链入为准；zhilian 文档
  里的原生逆向地址与二进制 SHA256 未用本仓库的 framework 核对过。
- **配置有效期**：`DKProfile.exp` 由使用者维护；模板给一年，过期需重新下发。
- **云端自动填入**：车辆列表实际是否返回 bleMac / rawBLEIdentifier /
  pairCodeType / bleNameType 未实测——取决于官方接口；没返回时按钮会
  如实提示「没有本车的蓝牙字段」，不编造。派生后缀（SHA256 前 6 字节）
  与 `SelfKeyTarget` 的校验口径一致，但云端返回的原始 ID 本身是否
  就是车端认的那一个，只能实车确认。
- **扫描点选**：未实测——附近广播名是否确为 CHR + 12 位十六进制、
  RSSI 排序、多台车同时在场时点选是否唯一。点选只填名字，不碰
  原始 ID 与配对参数。
- **诊断日志脱敏**：诊断页的日志可能含 VIN、广播原文与报文，对外分享前检查脱敏。

## 8. 首页蓝牙按钮与蓝牙车控接管（2026-12-10，未验证，不宣称已验证）

- **模型：会话在场 = 钥匙在场，不是“发解锁指令”。** zhilian 作者实车
  记录：握手通过后约 8 秒车端状态字自己变 `10010411`（已放行），期间
  手机一个字节都没写；放行是车端事件（拉门/按启动键）触发。现有开源
  材料、SDK、旧代码里都没有落锁/解锁命令字；`SelfKeyChannel` 的通用
  发送入口 `sendDataFrame(type:cmd:plaintext:)` 本次不用于发任何控车帧
  （没有取证的命令三元组），只用它已有的认证能力。
- **首页按钮 = 建立并保持已验证会话。** 点按后走常驻（`startDaemon`），
  会话在、拉门即开；断线或 35 秒没帧自动重连。单次（`start`）只在需要
  系统配对时用，配对完成后再切常驻。
- **状态字解析**：`SelfKeyChannel.handleStatusFrame` 只对 CMAC 已验证的
  明文帧解析，取 `data[statusOffset ..< statusOffset+statusLength]`
  （位置随 DKProfile 下发，默认 offset 8、length 4，与厂商路径
  `IngeekVendorBridge.parseStatusFrame` 同口径）；第 3 个字节为放行位，
  0x04 = 车端已放行。发布 `vehicleReleased` / `lastStatusWord` 供首页
  显示「已放行/未放行」；链路断开或新一轮开始时清零。只解析、不据此
  宣称车已开锁。
- **车控路由切换**（`Store.requestDoor` 顶部，`#if BLUETOOTH_KEYS_ENABLED`）：
  已验证会话在（`SelfKeyChannel.shared.isConnectionVerified`）时不走云端——
  解锁方向不发任何指令，反馈只写「蓝牙已连接，拉门即开」；落锁方向断开
  蓝牙会话，反馈只写「已断开蓝牙会话，等待车辆按自身超时落锁（实车观察）」，
  绝不显示「已上锁」。未连接时保持现有云端行为（PIN 门、确认门、A/STSP
  线）不变。快捷指令（CarIntents）本次不动，只改 App 内 UI 调用点。
  小组件深链接（unlock/lock）同样经过 `requestDoor`，接管语义与首页一致。
- **仍需实车验证的两项**：
  1. 拉门即开：已验证会话保持时，拉门是否真开（放行位 0x04 是否等于门可开）。
  2. 断开后落锁：断开会话后，车是否在自身超时（十几秒到一分钟，未证实）
     内自己落锁；若不落锁，需抓包（iOS PacketLogger 优先）找主动上锁帧，
     再决定下一步。

## 9. 从服务端拉取互操作配置（实验性实测，2026-12-10，未验证）

- **按钮**：蓝牙钥匙页「从服务端拉取互操作配置」，在「从云端车辆资料填入」
  旁边。只改草稿，不自动保存；点「保存配置」后才进钥匙串。
- **端点 1**：`GET /web/car-service/ble-authorized/getAuthorizedRecordStatus`，
  挂在 consumer 域名（mobile-consumer-sapp）下，走
  `CheryAPI.fetchBleAuthorizedRecordStatus`：明文段（vin）→ 加密段（vin）→
  加密段（phone，换参数重试，一次只带一种身份参数）。返回 data 字典原文；
  data 不是字典时返回整个顶层信封。失败抛最后一段带服务端原文的 APIError。
- **端点 2 已排除（2026-12-10 夜，抓包证实）**：`GET /web/chery/car-service/v2/car-manage/vehicleType/config`
  曾是 Dart 二进制里除 ble-authorized 外唯一的配置类端点，按钮一度改成
  依次试两个接口；用户当晚的 Loon 抓包证实官方 App 调它返回的是充电配置
  （vin、oilConsume、chargeSignal*、chargeStatusConfig），无六项字段。
  相关代码（`fetchVehicleTypeConfig`、按钮的第二次尝试）已全部删掉，不再试。
- **端点不确定含配置**：官方 App 里 ble-authorized 四个接口是授权记录管理
  （增/删/查状态/按手机号更新 accountId），配置下发的确切接口尚未定位；
  Dart 二进制里也再无其他配置类端点。若该接口不含六项，下一步是手机
  抓包（见后备路线），而不是继续猜接口。
- **键名容错**：appId/appID、companyId/companyID、apiBase/baseUrl/url、
  apiPath/path、dkFingerprint/fingerprint、dkParamKey/paramKey/secretKey；
  顶层找不到时再往下一层字典找一层。
- **值不落盘、不输出**：六项的值、accessToken、sdkToken 不出现在界面、日志
  或代码注释里；只填草稿，不自动保存。
- **后备路线**：若该接口不含配置，下一步是手机抓包——Loon 对
  mobile-consumer.chery.cn 开 MITM，打开官方 App 数字钥匙页，抓下发配置
  的那次请求/响应。
- **已知不确定**：本仓库车辆列表路径是 /web/chery/car-service/v2/...，而
  官方 App 的 ble-authorized 路径是 /web/car-service/...（无 /chery/ 段）；
  若该端点在 consumer 域名上 404，/web/chery/ 变体是下一个候选。
- **类型 1 仍未解（2026-12-10 夜复核）**：zhilian 全库、旧代码、官方
  IngeekDK 二进制里都没有 bleNameType=1 的命名规则定义，只有类型 2
  （SHA-256 派生后缀）是已恢复的方案；厂商 SDK 只把 bleNameType 当参数
  透传，不在二进制里解释它。决定性实验仍是车边扫描：扫到的后缀若等于
  88FE9CA0BE65（原始 ID 的 SHA-256 派生），就把类型改成 2 再保存；是别
  的值再想办法。没扫出来之前不放宽校验，不猜类型 1 的算法。

## 10. 六项做成模板默认值（2026-12-10 夜，用户决定：做成默认配置，一键可用）

- **决定**：六项作为「填入模板」的默认值写进草稿（可见、可改），不再留空。
  云端填入只补车辆字段，不动六项；「从服务端拉取互操作配置」按钮保留，
  若接口返回六项则覆盖默认值。分享出去的 IPA：别人登录后点「填入模板」
  →「从云端车辆资料填入」→保存→领料（00/35/31）→首页蓝牙按钮连接。
- **六项的来源（2026-12-10 夜，两份 Loon 抓包 + 二进制证实）**：
  - appId `cb54653a1e3d6f6e`：op 110 明文 publicData、App 二进制字面量、
    旧代码 DkProbe 三重证实；旧的 fallback appId `9b1668a095ad05c7` 在官方
    二进制里 0 次，是作者调试值，不用。
  - companyId `001014006`：IngeekDK 二进制字面量 + zhilian fallback 双证实。
  - apiBase `https://cloudrivechery.mychery.com`、apiPath
    `/cheryAppData/DKtrans/business`：官方 App 点蓝牙标志后实调的 DKtrans
    通道（不是 mobile-consumer）；SDK fallbackAPIPath 亦同。
  - dkParamKey：旧代码 DkProbe 的 16 位 ASCII aesKey（base64 存模板），
    AES-128-CBC 零 IV、PKCS7，已用两份抓包验证可解密全部 DKtrans 报文
    （op 04/96/01/110/102 的 parameters 与 resData）。它已在用户公开仓库
    main 分支里，不当作秘密。
  - dkFingerprint：候选值 = 官方 App 叶签名证书 SHA-1
    `11be9804df01ae44c02bf434ce9278e26728945d`（Apple 通用 App Store 签名证书）。
    iOS 抓包参数里本无 sign 字段，服务端在 iOS 上可能不校验它；若 op 00
    因此被拒，下一步是按旧代码的 8 字段形态去掉 sign（改 SDK 的 op 00 入参），
    而不是换一个猜来的指纹。
- **DKtrans 操作码（厂商 SDK 的，点蓝牙标志即发，车不在身边也会发）**：
  op 04 = 按 VIN 查状态（返回 {"status":0}）；op 96 = 取车型
  （{"vehicleModel":"M1E","vin":…}）；op 110 = 报 appId；op 102 = 空；
  op 01 = 上报设备身份（deviceId / teeUUID=RSA 公钥 / taUUID）换钥匙材料，
  返回 keyId + INGEEK 头 encKey（RSA 加密，只能由本机私钥解）+ vckInfo
  （24 小时有效期）。keyId 按会话签发、每次点标志都换（两次抓包不同），
  不进配置；自研领料走另一套 op 00→35→31。
- **类型 1 与领料解耦（已确认）**：`DigitalKeyService.resolve` 只校验
  六项 + exp，不校验 bleNameType，所以类型 1 的车也能领料（00/35/31）。
  类型 1 只卡在配对路径（`SelfPairingConfigurationStore` 的 validateProfile /
  validateCloud / derivedName 只接受 2）。领料可在手机上先测；蓝牙连接
  仍需车边扫描决定性实验（见 §9 末），没扫出来之前不放宽校验。
- **安全性说明**：六项是全车通用的固定互操作常量，不是个人凭据。
  真正的钥匙材料仍按账号+设备+车辆现取（op 01/31 返回的 encKey 由本机
  RSA 私钥解，keyId 按会话签发、24 小时过期）；没有登录会话和车辆授权，
  光有六项连不上任何车。

## 11. op 31 被 2017 拒绝 → op 01 取临时钥匙回退（2026-12-11 凌晨，实测）

- **实测经过**：2026-12-11 00:06 用户截图，00/35 跑通、钥匙状态 2，31 点亮；
  点 31 后服务端返回业务码 2017（DKtrans 信封 `code`，SDK 抛 `.business(2017)`），
  领取失败，`downloadAttempts[vin]` 记为 rejected，31 重新变灰。SDK 里没有 2017
  的对照表；App 的“可能是登录态失效”只是通用猜测，不是 2017 的确切含义。
- **决定性证据**：用户 Loon 第三次抓包（`official/capture-2026-12-11-35/`，
  解密脚本 `official/dkdec.py`）显示 op 35 返回
  `{"keyId":"fc40f4386c5543959adf910b8abf8f20","type":3,"needUpdate":0,"status":2}`，
  keyId 与官方 App 第二次抓包里 op 01 的临时钥匙 keyId **完全一致**。结论：
  服务端现在只有官方 App 创建的那把临时钥匙（24 小时有效，绑官方 App 的
  设备身份），op 31 用我们 App 的不同设备身份去领，服务端不给（2017）。
- **回退做法（偏离 zhilian SDK 的 00→35→31-only 设计）**：回退做在
  `IngeekProvisioningClient.downloadAndSave` 内部，不做独立的公开入口。
  31 抛 `.business(2017)` 时，在同一次尝试内（`recordFailure` 记账之前，
  `downloadAttempts[vin]` 仍是 "attempting"）用**完全相同的 parameters**
  改走 op 01 再请求一次；后续的载荷校验（vin、userid、deviceId 若有）、
  vckInfo/df/encKey 取字段、`IngeekAuthorizedKeyImport` 校验、store.save、
  receipt 返回全部复用同一段代码。op 01 的入参就是 targetParameters + vin
  （与 31 完全相同，官方 App 第二次抓包实测），返回的 df / encKey /
  vckInfo 与 31 的材料格式相同，由请求方设备的 RSA 公钥加密，所以存法、
  校验（RSA 解包、载体完整性、手机号）与 31 完全一致；这是官方 App 每次
  点蓝牙标志取钥匙的路子。`request()` 的操作白名单因此加了 "01"。
  回退只在业务码 == 2017 时触发，其他错误（网络、校验失败、别的业务码）
  保持原样抛错，不自动重试。
- **不绕过前置检查**：回退仍在 `downloadAndSave` 的同一道关卡内，
  freshStatus（35 新鲜状态 1/2）、`downloadAttempts[vin]` 未尝试过、
  本机无已存材料这三项前置检查一个不少；op 01 成功后
  `downloadAttempts[vin]` 照常记 "saved"，op 01 也失败则照常走
  `recordFailure` 记 "rejected"——一次失败的回退不会留出第二次 31 的口子。
- **状态文案能区分两种成功**：`IngeekProvisioningStatus` 加了
  `fallbackUsed`，走回退成功时 saved 文案写明“31 直领被服务端拒绝
  （业务码 2017），已改走 op 01 为本机身份新取到临时钥匙（24 小时有效）”，
  `DigitalKeyService.claimKey` 的成功提示同样区分；回退也失败时 2017
  的错误提示写明“31 直领与 op 01 回退均被服务端拒绝”。
- **临时钥匙的代价**：op 01 取到的是 24 小时临时钥匙（vckInfo 窗口），与官方 App
  每次点标志重新取的同一类；过期后需重新取（后续：按 downloadedAt + 24h
  判断过期并自动重取）。31 的永久钥匙路径仍保留为首选，2017 之外不触发回退。
- **前置教训**：31 每 VIN 只允许一次领取尝试，`downloadAttempts[vin]` 一旦写入
  （哪怕是失败的一次）就会让 35 的 `allowsDownloadOverride=false`，31 永久变灰，
  直到点「清理开通会话」清掉会话（不动私钥与已领材料）再重走读账号→00→35→31。
  00 本身重跑是通的（清会话后重走 00/35 均成功），2017 只发生在 31。

## 12. bleNameType=1 不再挡住已明确后缀的配对（2026-12-11 凌晨，用户实测报错）

- **现象**：本车服务端字段 `bleNameType='1'`，点「连接」时抛
  「这辆车的蓝牙名称类型尚未支持，不能套用现有配对算法。」
  （`SelfPairingConfigurationStore.ConfigurationError.unsupportedNameType`），
  在做任何蓝牙扫描之前就被拦下。
- **原因**：`validateProfile` / `validateCloud` 原来对 bleNameType 做硬性
  `== 2` 检查。但 `profileTargetName` 在后缀已明确写死时直接返回
  `blePrefix + bleSuffix`，根本不走需要类型规则的 `derivedName` 推导；
  真正决定配对码算法的是 `pairCodeType`（本车为 2，已支持），另有独立检查。
  也就是说，名称类型只在“后缀为空、必须从原始 ID 推导广播名”时才起作用，
  硬拦属于过度校验。
- **改动（偏离 zhilian 的严格 type 2 校验）**：
  `validateProfile` 只有在 `bleSuffix` 为空（名称需推导）时才要求
  `bleNameType == 2`；`validateCloud` 接受 1 或 2（云端记录的广播名同样是
  明确写死的 expectedName，不靠类型推导），其他未知类型仍抛错。
  `derivedName` 本身保持严格，type 1 仍无法从原始 ID 推导名称。
- **未断言的东西**：这个改动没有断言 type 1 的广播名就是 type 2 的规则，
  只是放行“用已保存的明确后缀去试”。后缀本身对不对仍由实车扫描验证：
  到车边扫到的后缀若与 `88FE9CA0BE65` 一致，说明命名规则与 type 2 相同；
  若不一致，type 1 有自己的命名规则，需另行处理。

## 13. 点「连接」立刻闪退：缺 bluetooth-central 后台模式（2026-12-11 凌晨，用户实测崩溃日志定位）

- **现象**：type-1 放行后（§12），点「连接（单次）」和首页蓝牙按钮都立刻闪退。
  用户提供的崩溃日志 `CheryCar-2026-12-11-015930.ips`：`EXC_CRASH` / `SIGABRT`，
  `abort() called`，主线程，`objc_exception_throw` ← `NSAssertionHandler` ←
  `-[CBCentralManager initWithDelegate:queue:options:].cold.2`。
- **定位方法**：崩溃偏移是剥离符号的二进制地址，用 capstone 反汇编定位——
  最内层调用点 `0xc57ac` 的 `bl` 落在 `objc_msgSend` stub 上，调用前
  `x3 = 0`（queue=nil）、`x4` 为选项字典，确认是 `SelfKeyChannel.ensureCentral`
  的创建点（`PairingAttempt.begin` 传的是 `queue: .main`，可排除）。
- **根因**：`ensureCentral` 传了 `CBCentralManagerOptionRestoreIdentifierKey`
  （恢复标识 `cn.local.CheryControl.selfkey.central`，用于系统杀掉后被 BLE
  事件拉起来），但 `AppInfo.plist` 的 `UIBackgroundModes` 只有 `fetch`，
  没有 `bluetooth-central`。CoreBluetooth 要求：用恢复标识必须声明
  `bluetooth-central` 后台模式，否则 `initWithDelegate:queue:options:` 在断言处
  抛 NSException。官方 App 的 Info.plist 里就有 `bluetooth-central`，
  重建时只搬了代码、没搬这项声明。
- **为什么之前没崩**：§12 之前校验把流程拦在 `resolve`，`ensureCentral` 在用户
  手机上一次都没跑过；§12 放行后第一次走到创建点就触发。这是重建引入的
  配置缺失，不是 zhilian 代码本身的问题。
- **改动**：`AppInfo.plist` 的 `UIBackgroundModes` 增加 `bluetooth-central`
  （与 `fetch` 并列）。`NearbyKeeper` 的恢复标识（`...nearby`）同样受益。
  不改代码、不动恢复标识：后台常驻拉起仍需要它。
- **验证**：新包需确认内置 `Info.plist` 的 `UIBackgroundModes` 含
  `bluetooth-central`，再点连接应进入扫描（车不在身边时报“未发现设备”，
  不再闪退）。

## 14. 认证包 224B 单包被拒：分片按车端 MTU 180 封顶（2026-12-11 凌晨，用户在车边实测）

- **现象**：闪退修好后（§13），在车边点连接：扫描到 CHR88FE9CA0BE65（-53 dBm），
  广播里取到配对码 183819（新鲜数 00 00 00 00），连接成功，GATT 就绪
  （FFF1[w] FFF2[rn]），能力帧 ff/a1 收到 90/a1 应答；但认证包 02/a1（218B
  载荷、224B 整帧）写 FFF1 时被车端拒掉：`Unknown ATT error`，日志
  「写入 FFF1 失败：车端没确认写入」。删掉手机里旧的配对记录后系统配对框
  出现了，但写还是同一个错——配对不是卡点，拒的是包本身。
- **根因**：分片用的 MTU 是 iOS 协商出来的（`maximumWriteValueLength + 3`，
  实测 ≥227），218B 载荷被算成单片（0xA1）一次性 224B 写过去；但车端在车辆
  资料里报的 iOS MTU 是 180（vendor bridge 里也是写死的 180），车端应用层
  接不住超过 180 的单包，直接用应用层错误码拒掉。证据：小包能力帧（25B）
  通，大包认证包（224B）拒；错误不是 0x05/0x0F（要配对/加密），也不是
  长度类错误该走的文案，而是一个没记下数字码的通用文案。
- **改动**：`SelfKeyChannel.authenticate` 里分片 MTU 取
  `min(协商 MTU, 180)`，218B 拆成两片（171 + 47），走标准多片格式
  （首片 F2、续片倒数）。`didWriteValueFor` 的报错文案后追加
  `（domain code=N 0x..）`，下次再拒能直接看到数字码定位。
- **附带确认**：扫到的广播名就是 CHR88FE9CA0BE65，与 SHA-256 推导的后缀
  完全一致——type-1 的命名问题实测解决，配置里的名字是对的。配对码
  183819 是拿全零新鲜数算的，不一定是车端认的码；但配对码要等会话建好、
  车端发 0x40 才写，不是当前这一步的卡点。系统配对框只在会话建好后出现，
  之前没弹是正常的；旧配对记录会压住弹框，删掉才会弹。
- **待验证**：分片后认证包能否被车端接受、走到 0x64 应答和会话建立。

## 15. 临时钥匙 24 小时过期 → 领料区「重新领取」（2026-12-11 下午，未验证）

- **背景**：op 01 取到的临时钥匙 24 小时有效。2026-12-11 01:24 取的那把约在
  12-12 01:24 过期；用户还没在车边重测 MTU 包，下次到车边时旧钥匙很可能
  已过期。而旧实现领不到新的：`downloadAndSave` 有两道一次性守卫——本机
  已有材料（`existingMaterial`）和该 VIN 已有领取记录（`alreadyAttempted`），
  `IngeekAuthorizedKeyStore` 只有 load/save，没有 delete；`KeyMaterialReset.wipe()`
  虽然能全清，但没有 UI 入口，而且连本机身份私钥一起删，代价过大。
- **改动**：只删授权材料、不动身份与会话的轻量刷新。
  - SDK：`IngeekAuthorizedKeyStore.delete()`（只删 classic-key-v1 那一项）；
    `IngeekAuthorizedKeyImport.downloadedAt`（读出领取时间，供 UI 算过期）；
    `IngeekProvisioningClient.clearDownloadAttempt(vin:)`（忘掉该 VIN 的领取
    记录并持久化；调用前必须已删材料，两个有效材料不共存）。
  - App：`DigitalKeyService.refreshKey(vin:)`——先查 35，状态 1/2 才继续
    （查不到或不允许时旧材料原样保留）；再删旧材料、清记录、走一次下载
    （31 → 2017 → op 01 新取 24h 钥匙）。`loadLocalState`/`claimKey` 都会记
    `materialDownloadedAt`；`materialExpiresAt = 领取时间 + 24h`。
  - UI：领料区材料存在时显示「临时钥匙有效期至 MM-dd HH:mm（24 小时）」，
    过期变橙字提醒；下面是「重新领取临时钥匙」按钮。
- **为什么不用 `allowsDownload` 判断**：它在已有领取记录时会被强制关掉，
  刷新里直接看 35 返回的钥匙状态（1/2 才继续）。
- **待验证**：过期后点「重新领取」能否取到新钥匙并在车边连上；以及一键连接
  里要把「过期自动重新领取」接进去（用户 12-11 02:56 定的一键目标的一部分）。
