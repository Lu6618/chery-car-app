# BLECapture 蓝牙抓取插件

注入目标 App 的 dylib，挂钩 CoreBluetooth 全部写 / 通知 / 连接事件
（不过滤任何特征），逐条记录到 App 的 `Documents/ble_capture.log`：

```
yyyy-MM-dd HH:mm:ss.SSS | 方向 | 特征UUID | 长度 | 十六进制字节 | 附加
```

记录内容：WRITE（含 withRsp/withoutRsp）、NOTIFY、WRITE-RSP（含 ATT 错误码）、
READ-REQ、NOTIFY-SET/STATE、扫描与广播（CHR 开头的广播带完整 advertisementData）、
连接/断开、服务与特征发现（全部 UUID + 属性）、连接时的 maximumWriteValueLength。

## 用法

1. 用 ESign 把 `BLECapture.dylib` 注入目标 App 的 IPA，重签安装。
2. 登录后到车边操作：连接、解锁、锁车、拉门把手，记下每个动作的大概时间。
3. 断开连接后日志自动复制到剪贴板并弹窗提示；把 App 切到后台也会复制。
   直接粘贴发给分析的人即可。日志文件同时保留在 Documents 里累积。

## 注意

- 重签后大概率要重新登录、重新领取钥匙。
- 若目标 App 有完整性检测，注入后数字钥匙可能不可用；那就改走
  Apple 蓝牙日志描述文件 + sysdiagnose 路线。
- 日志含会话帧，只发给可信的人，不要公开分享。
- 构建：GitHub Actions workflow `ble-capture.yml`（workflow_dispatch），
  产物 artifact `BLECapture` 里的 `BLECapture.dylib`（arm64）。
