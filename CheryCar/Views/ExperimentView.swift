import SwiftUI

/// 实验功能区（v191，协议全换第三步）：hajirui 的 Lion 长尾
/// 目录（control_catalog.json 29 条）在我方的落位——承他的
/// App 内口径：标题注记逐字、条目保留 liveVerified=false 的
/// 「待实车验证」标注、dangerous 条目标「需验密」并在执行
/// 前二次确认 + 强制过车控密码门（Store.runCatalog）。
/// 仅 Lion 通道显示（入口在设置页按 channel 门控）；条目级
/// 可见性走 PCCatalogEntry.visible（vehicle_standby 的
/// permissionIds 门控，fail-closed）。
struct ExperimentView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var expandedId: String?
    /// 输入暂存：键 "条目id.字段名"，值一律原文字符串
    /// （枚举点选 / 整数 / 小数 / 布尔都先落字符串，执行时
    /// 按声明类型转换，转换口径与 PCCatalog.checkType 一致）
    @State private var inputs: [String: String] = [:]
    @State private var formError: String?
    /// 待确认执行（二次确认弹窗）：条目 + 已组装参数
    @State private var pending: (entry: PCCatalogEntry, params: [String: PCCatalogValue])?

    private static let categoryTitles: [String: String] = [
        "energy": "充电与电池",
        "body": "车身",
        "cabin": "座舱",
        "assist": "辅助",
    ]

    private var visibleEntries: [PCCatalogEntry] {
        PCCatalog.entries.filter { $0.visible(grantedIds: store.grantedPermissionIdSet) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // 他的页首注记（1.0.4 字节码文案逐字）
                Text("实验功能 · 以下长尾指令尚未经实车验证，仅 Lion 通道可用；标有「需验密」的动作会经过车控密码门。")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                    .fixedSize(horizontal: false, vertical: true)
                if visibleEntries.isEmpty {
                    Text("当前车辆暂无可用长尾车控")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dimText)
                        .padding(.vertical, 8)
                }
                ForEach(PCCatalog.categories, id: \.self) { category in
                    let items = visibleEntries.filter { $0.category == category }
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(Self.categoryTitles[category] ?? category)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.titanium)
                            ForEach(items) { entry in
                                entryCard(entry)
                            }
                        }
                    }
                }
                if let formError {
                    Text(formError)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.redSoft)
                }
            }
        }
        .alert("即将执行：\(pending?.entry.label ?? "")",
               isPresented: Binding(get: { pending != nil },
                                    set: { if !$0 { pending = nil } })) {
            Button("执行", role: pending?.entry.dangerous == true ? .destructive : nil) {
                if let pending {
                    store.runCatalog(pending.entry, params: pending.params)
                }
                pending = nil
                dismiss()
            }
            Button("取消", role: .cancel) { pending = nil }
        } message: {
            if let entry = pending?.entry, entry.dangerous {
                Text("「\(entry.label)」属于危险动作，需要先验证车控密码。")
            }
        }
    }

    // MARK: 条目卡（收起 = 名称 + 标注；展开 = 参数表单）

    private func entryCard(_ entry: PCCatalogEntry) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    expandedId = expandedId == entry.id ? nil : entry.id
                    formError = nil
                }
            } label: {
                HStack(spacing: 8) {
                    Text(entry.label)
                        .font(.system(size: 15))
                        .foregroundStyle(Color.softWhite)
                    if !entry.liveVerified {
                        badge("待实车验证", color: Color.amberSoft)
                    }
                    if entry.dangerous {
                        badge("需验密", color: Color.redSoft)
                    }
                    Spacer()
                    Image(systemName: expandedId == entry.id ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.dimText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())

            if expandedId == entry.id {
                fieldForm(entry)
                Button {
                    attemptExecute(entry)
                } label: {
                    Text("执行")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.tile))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.hairline, lineWidth: 1))
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.tile))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.hairline, lineWidth: 1))
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.14)))
    }

    // MARK: 参数表单（常量字段不出现在表单：由 catalogPlan
    // 自动填充，只读展示一行）

    @ViewBuilder
    private func fieldForm(_ entry: PCCatalogEntry) -> some View {
        let editable = entry.fields.filter { entry.constant($0.name) == nil }
        let fixed = entry.fields.filter { entry.constant($0.name) != nil }
        VStack(alignment: .leading, spacing: 12) {
            ForEach(fixed, id: \.name) { f in
                HStack(spacing: 8) {
                    Text(f.name)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dimText)
                    Spacer()
                    Text(entry.constant(f.name)?.stringForm ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.titanium)
                    Text("目录常量")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.dimText)
                }
            }
            ForEach(editable, id: \.name) { f in
                fieldInput(entry, f)
            }
            if editable.isEmpty && fixed.isEmpty {
                Text("无参数，点执行直接下发")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
            }
        }
    }

    @ViewBuilder
    private func fieldInput(_ entry: PCCatalogEntry, _ f: PCCatalogField) -> some View {
        let key = "\(entry.id).\(f.name)"
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(f.name)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.titanium)
                if f.required {
                    Text("必填")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.amberSoft)
                } else {
                    Text("可选")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.dimText)
                }
            }
            if let allowed = f.allowedValues {
                HStack(spacing: 8) {
                    ForEach(allowed, id: \.self) { v in
                        Button {
                            inputs[key] = v
                        } label: {
                            Text(v)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(inputs[key] == v ? Color.softWhite : Color.dimText)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(inputs[key] == v ? Color.mint.opacity(0.25) : Color.bg1))
                                .overlay(Capsule().strokeBorder(Color.hairline, lineWidth: 1))
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
            } else if f.kind == .bool {
                HStack(spacing: 8) {
                    ForEach(["true", "false"], id: \.self) { v in
                        Button {
                            inputs[key] = v
                        } label: {
                            Text(v)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(inputs[key] == v ? Color.softWhite : Color.dimText)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(inputs[key] == v ? Color.mint.opacity(0.25) : Color.bg1))
                                .overlay(Capsule().strokeBorder(Color.hairline, lineWidth: 1))
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
            } else {
                TextField(f.name, text: Binding(
                    get: { inputs[key] ?? "" },
                    set: { inputs[key] = $0 }))
                    .font(.system(size: 14))
                    .foregroundStyle(Color.softWhite)
                    .keyboardType(f.kind == .integer ? .numberPad : (f.kind == .number ? .decimalPad : .default))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.bg1))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.hairline, lineWidth: 1))
            }
        }
    }

    // MARK: 组装与二次确认

    private func attemptExecute(_ entry: PCCatalogEntry) {
        var params: [String: PCCatalogValue] = [:]
        for f in entry.fields where entry.constant(f.name) == nil {
            let raw = (inputs["\(entry.id).\(f.name)"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                if f.required {
                    formError = "请填写必填项：\(f.name)"
                    return
                }
                continue
            }
            switch f.kind {
            case .string:
                params[f.name] = .string(raw)
            case .integer:
                guard let v = Int(raw) else {
                    formError = "字段 \(f.name) 需要整数"
                    return
                }
                params[f.name] = .int(v)
            case .number:
                guard let v = Double(raw), v.isFinite else {
                    formError = "字段 \(f.name) 需要有限数字"
                    return
                }
                params[f.name] = .number(v)
            case .bool:
                params[f.name] = .bool(raw == "true")
            }
            if let allowed = f.allowedValues,
               !allowed.contains(params[f.name]!.stringForm) {
                formError = "字段 \(f.name) 只能取 \(allowed.joined(separator: "/"))"
                return
            }
        }
        formError = nil
        pending = (entry, params)
    }
}
