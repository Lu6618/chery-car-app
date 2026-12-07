# chery-car-app · 蓝牙钥匙模块

一个可以整个目录搬进你仓库的 Android Library（外加一套 iOS 胶水层），
实现"扫描 → 连接 → GATT → 能力查询 → 认证 → 会话 → 收状态帧"，**不含任何密钥**。

```
android/blekey/           Android 模块（Kotlin，5 个源文件 + 示例页）
ios/                      iOS 胶水层（依赖上游 CheryControl/Core 的 6 个文件）
docs/接入步骤.md           接入、顺序、排错、发布前检查
docs/vectors.json         冻结向量（5 组配对码 + 确定性会话 + 封包样本）
tools/chery-ble-tool.js   离线核对工具（Node，先跑这个再上车）
.github/workflows/build.yml  push 即构建：向量校验 / Android APK / iOS 模拟器包
```

## 30 秒了解它做什么

| 层 | 文件 | 职责 |
| --- | --- | --- |
| 算法 | `BleKeyCore.kt` | 后缀派生、类型 2 配对码、pad80、AES-CBC/ECB、RFC4493 CMAC、会话密钥、封包/验签、TLV |
| 配置 | `BleKeyConfig.kt` | 一台车的本地配置 + 逐项校验（VIN / 12 位后缀 / 自洽性 / exp） |
| 状态 | `BleKeyStatus.kt` | 提交 / 回执 / 已验证 五态，禁止合并 |
| 链路 | `GattSession.kt` | 连接、全量服务发现、MTU、单条未回执写入、通知不丢 |
| 编排 | `BleKeyClient.kt` | 扫描认车、算码、握手分片、会话派生、收帧判据、写码时机 |
| 示例 | `sample/BleKeySampleActivity.kt` | 粘 JSON → 连接 → 看状态机 |

## 先验证算法，再上车

```bash
node tools/chery-ble-tool.js selftest
```

跑过再往下走。它会用上游仓库的冻结向量和 RFC 4493 官方向量把算法钉死；
任何一条 ✗ 说明移植出错，这时上车只会浪费时间。

## 接入

看 `docs/接入步骤.md`。三步：实现 `KeyMaterialProvider` → 创建 `BleKeyClient` →
`start(config)`；界面只按 `BleKeyStatus` 说话。

## 边界

- 只实现 `bleNameType=2` / `pairCodeType=2`；其它类型明确失败，不猜。
- 不含厂商 SDK（`IngeekDK.framework` / `Ares.framework`），不含任何根密钥。
- 不含常驻服务；走近自动解锁需要你自己起前台服务（文档第 5 节）。
- 模拟器/桌面只能验算法与编译，BLE 必须实车。
- 诊断日志会含 challenge、密文、nonce，导出前自行脱敏（文档第 8 节）。