//
//  CarrierDiagnosticsView.swift
//
//  Integrated from CarrierSwitch (GPL-3.0-or-later, see NOTICE.md) into
//  3106 as CarrierFX. File access runs on 3106's worse_query / hotd0g
//  layers through CarrierAccessAdapter.m; the upstream vendor access
//  layer is not vendored.
//
//  TODO(localization): UI strings are hardcoded Chinese from upstream.
//  3106 requires four-language key parity (zh-Hans/en/vi/ko); extract
//  these into Localizable.strings before release. Hardcoded strings do
//  not break the key-parity policy test, they only bypass it.
//

import SwiftUI
import UIKit

struct CarrierDiagnosticsView: View {
    @EnvironmentObject private var model: CarrierSwitchModel
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationView {
            ZStack {
                CarrierBackground()
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        overviewCard
                        actionsCard
                        logCard
                        Text("诊断内容只在本机生成，不会自动上传。")
                            .font(.caption2)
                            .foregroundColor(Color.csMuted)
                            .padding(.horizontal, 2)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                }
            }
            .navigationTitle("信息与诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .foregroundColor(Color.csAccent)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(copied ? "已复制" : "复制") {
                        UIPasteboard.general.string = model.diagnosticsText
                        copied = true
                    }
                    .foregroundColor(Color.csAccent)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var overviewCard: some View {
        CarrierCard(padding: 17) {
            VStack(alignment: .leading, spacing: 12) {
                Text("当前环境")
                    .font(.headline)

                if let status = model.status {
                    infoRow("文件访问", value: status.accessReady ? "已就绪" : "未就绪", tint: status.accessReady ? .csGreen : .csOrange)
                    infoRow("所选卡槽", value: "\(model.selectedSlot.title) · \(model.selectedSlot.linkName)")
                    infoRow("自动识别", value: model.autoDetectionMessage)
                    if !model.autoDetectionDetail.isEmpty {
                        infoRow("识别依据", value: model.autoDetectionDetail, monospaced: true)
                    }
                    infoRow("目录权限", value: "\(status.directoryModeString) · \(status.directoryMode & 0o222 == 0 ? "已锁定" : "可写")")
                    infoRow("符号链接", value: linkKindText(status.linkKind))
                    infoRow("当前指向", value: targetText(model.currentDescriptor))
                    infoRow("目标路径", value: status.linkTargetExists ? (status.linkTargetIsDirectory ? "可读取（文件夹）" : "可读取") : "App 内无法验证")
                    infoRow("备份数量", value: "\(status.backups.count)")
                    infoRow("worse_query", value: status.worseQueryAvailable ? "可用" : "不可用", tint: status.worseQueryAvailable ? .csGreen : .csMuted)
                    infoRow("App Group", value: status.appGroupIdentifier ?? "未提供", monospaced: true)
                    infoRow("hotd0g", value: status.hotdogStatus, monospaced: true)
                    infoRow("hotd0g 通道", value: carrierStateText(status.hotdogCarrierState), tint: status.accessReady ? .csGreen : .csOrange)
                    infoRow("调度策略", value: "自动 · worse_query → hotd0g")
                    if let error = status.accessError {
                        Divider()
                        Text(error)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundColor(Color.csOrange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("正在读取文件状态…")
                            .foregroundColor(Color.csMuted)
                    }
                }

                Divider()
                infoRow("BundleLinks", value: CSCarrierBundleLinksPath, monospaced: true)
                infoRow("系统", value: "iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)")
            }
        }
    }

    private var actionsCard: some View {
        CarrierCard(padding: 15) {
            VStack(alignment: .leading, spacing: 12) {
                Text("排查操作")
                    .font(.headline)
                HStack(spacing: 10) {
                    Button {
                        model.refresh()
                    } label: {
                        Label(model.isRefreshing ? "检测中…" : "重新检测", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.csAccent))
                    }
                    .buttonStyle(CSPlainButtonStyle())
                    .disabled(model.isRefreshing)

                    if model.status?.accessReady != true {
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                model.showFolderPicker = true
                            }
                        } label: {
                            Label("手动重试访问", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.medium))
                                .foregroundColor(Color.csAccent)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(CSPlainButtonStyle())
                    }
                }

                Text("本页走 3106 内嵌的 worse_query 与 hotd0g 两条访问链：worse_query 需要签名带 App Group，优先；失败时自动用 hotd0g 的 local-swap 通道，无需选择 FileProvider 中转文件夹。诊断内容只在本机内存生成，不写文件、不上传。")
                    .font(.caption)
                    .foregroundColor(Color.csMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var logCard: some View {
        CarrierCard(padding: 15) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("访问日志")
                        .font(.headline)
                    Spacer()
                    Text("末尾 \(logTail.count) 字符")
                        .font(.caption2)
                        .foregroundColor(Color.csMuted)
                }
                Text(logTail.isEmpty ? "（暂无日志）" : logTail)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundColor(Color.csMuted)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var logTail: String {
        String(wq_log_text().suffix(6500))
    }

    private func infoRow(_ title: String, value: String, tint: Color? = nil, monospaced: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundColor(Color.csMuted)
                .frame(width: 90, alignment: .leading)
            Text(value)
                .font(monospaced ? .system(size: 11, weight: .regular, design: .monospaced)
                                 : .system(size: 13, weight: .medium))
                .foregroundColor(tint ?? .primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func linkKindText(_ kind: CSLinkKind) -> String {
        switch kind {
        case .missing: return "不存在"
        case .symbolicLink: return "符号链接"
        case .directory: return "文件夹（不是链接）"
        case .regularFile: return "普通文件（不是链接）"
        default: return "其他"
        }
    }

    private func targetText(_ descriptor: CarrierDescriptor) -> String {
        descriptor.code == "未检测" ? "未检测" : "\(descriptor.fullName) · \(descriptor.code)"
    }

    private func carrierStateText(_ state: Int) -> String {
        switch state {
        case 0: return "不可用"
        case 1: return "尚未验证"
        case 2: return "local-swap 就绪"
        default: return "未知"
        }
    }
}
