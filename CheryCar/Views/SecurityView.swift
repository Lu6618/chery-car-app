import SwiftUI

/// 安全性页 v5：PIN 机制说明 + 当前安全相关状态（均为真实状态/本地事实，不虚构）。
struct SecurityView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 0) {
                    StatusRow(label: "车门锁", value: doorLockText(store),
                              valueColor: doorLockText(store) == "已锁" ? .titanium : .amberSoft)
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "车控 PIN", value: store.pinVerified ? "已验证（有效期内）" : "未验证",
                              valueColor: store.pinVerified ? .mint : .titanium)
                    Divider().overlay(Color.hairline)
                    StatusRow(label: "车辆在线", value: store.isOnline ? "在线" : "离线",
                              valueColor: store.isOnline ? .mint : .titanium)
                }
                .padding(.horizontal, 12)
                .frostedPanel(radius: 16)
                .entrance(0)

                VStack(alignment: .leading, spacing: 12) {
                    note("车控密码保护",
                         "上锁/解锁需先验证与官方 App 相同的车控 PIN。PIN 只在本机内存中使用，验证后约 10 分钟内免重复输入，永不写入存储。")
                    note("远程网络控制",
                         "全部控制经雄狮智云 cloudrive 通道下发（与官方 App 相同通道），请求带登录凭证与签名校验。")
                    note("登录凭证",
                         "登录会话保存在系统钥匙串中；退出登录即清除。短信验证码与 PIN 都不会被记录。")
                }
                .padding(14)
                .frostedPanel(radius: 16)
                .padding(.top, 12)
                .entrance(1)
            }
            .padding(.horizontal, Space.pagePad)
            .padding(.top, 8)
            .padding(.bottom, 34)
        }
    }

    private func note(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.softWhite)
            Text(body)
                .font(.system(size: 13))
                .foregroundStyle(Color.dimText)
                .lineSpacing(4)
        }
    }
}
