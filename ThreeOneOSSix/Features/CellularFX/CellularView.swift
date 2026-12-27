import SwiftUI
import UIKit

// TODO(localization): page copy is Chinese-only for now, matching CarrierFX;
// entry keys in FeatureHub are fully localized. Extract before release.

/// Cellular data page. Queries run only when the page appears or the user
/// taps refresh/scan — no timers, no background work. Results are kept in
/// memory; the only way out is the explicit copy button.
struct CellularView: View {
    @State private var entries: [CellularEntry] = []
    @State private var loading = false
    @State private var loadedOnce = false

    @State private var qciOutcome: QciLogSearch.Outcome?
    @State private var scanning = false
    @State private var cancelFlag: CancelFlag?

    var body: some View {
        List {
            Section {
                Text("普通签名读不到信号强度、小区信息和 QCI/5QI 本身，这里只显示无需额外权限就能读到的蜂窝数据。无权限/不支持是正常降级，不代表设备异常。iOS 27 未经上游实测，个别项可能不准。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button {
                    refresh()
                } label: {
                    Label(loading ? "查询中…" : "刷新蜂窝数据", systemImage: "arrow.clockwise")
                }
                .disabled(loading)
            }

            ForEach(groupedSections, id: \.section) { group in
                Section(CellularProbe.sectionTitle(group.section)) {
                    ForEach(group.entries) { entry in
                        LabeledContent(entry.label, value: entry.displayValue)
                            .font(.callout)
                    }
                }
            }

            Section("QCI / 5QI 日志搜索") {
                Text("只读扫描 Library/Logs/CrashReporter 里的系统日志，找 qci/5qi 字样。日志里不一定有，搜不到不代表没有 QCI；压缩格式的日志纯文本扫描也读不出来。不会修改或删除任何日志文件。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if scanning {
                    Button(role: .destructive) {
                        cancelFlag?.cancel()
                    } label: {
                        Label("取消扫描", systemImage: "stop.circle")
                    }
                } else {
                    Button {
                        startScan()
                    } label: {
                        Label("开始扫描日志", systemImage: "doc.text.magnifyingglass")
                    }
                }
                if let outcome = qciOutcome {
                    qciSummary(outcome)
                    ForEach(outcome.matches) { match in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(match.fileName) : \(match.lineNumber)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(match.context)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    if !outcome.matches.isEmpty {
                        Button {
                            copyMatches(outcome)
                        } label: {
                            Label("复制全部命中", systemImage: "doc.on.doc")
                        }
                    }
                }
            }
        }
        .navigationTitle("蜂窝数据")
        .onAppear {
            if !loadedOnce {
                loadedOnce = true
                refresh()
            }
        }
    }

    private var groupedSections: [(section: String, entries: [CellularEntry])] {
        var order: [String] = []
        var grouped: [String: [CellularEntry]] = [:]
        for entry in entries {
            if grouped[entry.section] == nil { order.append(entry.section) }
            grouped[entry.section, default: []].append(entry)
        }
        return order.map { ($0, grouped[$0] ?? []) }
    }

    @ViewBuilder
    private func qciSummary(_ outcome: QciLogSearch.Outcome) -> some View {
        if outcome.grantFailed {
            Text("拿不到日志目录授权（当前后端不可用或未签名保留 App Group），无法扫描。")
                .font(.footnote)
                .foregroundStyle(.orange)
        } else {
            Text("扫描 \(outcome.filesScanned) 个文件（跳过 \(outcome.filesSkipped) 个过大），命中 \(outcome.matches.count) 处\(outcome.cancelled ? "，已取消" : "")\(outcome.truncated ? "，已达上限截断" : "")。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if outcome.incomplete {
                Text("扫描不完整：\(outcome.filesOpenFailed) 个文件/目录在扫描中途变得不可读（授权可能被回收），结果不可靠，搜不到不代表日志里没有 QCI。请重新扫描。")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func refresh() {
        guard !loading else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = CellularProbe.snapshot()
            DispatchQueue.main.async {
                entries = result
                loading = false
            }
        }
    }

    private func startScan() {
        guard !scanning else { return }
        scanning = true
        qciOutcome = nil
        // Reference box so the background scan observes cancellation
        // without touching view state off the main thread.
        let flag = CancelFlag()
        cancelFlag = flag
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = QciLogSearch.run(isCancelled: { flag.isCancelled })
            DispatchQueue.main.async {
                qciOutcome = outcome
                scanning = false
            }
        }
    }

    private func copyMatches(_ outcome: QciLogSearch.Outcome) {
        let text = outcome.matches
            .map { "\($0.fileName):\($0.lineNumber) \($0.context)" }
            .joined(separator: "\n")
        UIPasteboard.general.string = text
    }
}

private final class CancelFlag {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}
