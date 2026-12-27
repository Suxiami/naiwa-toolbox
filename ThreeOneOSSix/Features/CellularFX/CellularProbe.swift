import Foundation

// TODO(localization): page copy is Chinese-only for now, matching CarrierFX;
// entry keys in FeatureHub are fully localized. Extract before release.

/// One row of the cellular snapshot. `status` mirrors the shim:
/// ok / denied (CommCenter refused without entitlement) / unsupported
/// (selector or device lacks it) / unknown (error or empty result).
struct CellularEntry: Identifiable {
    let section: String
    let key: String
    let value: String
    let status: String
    let code: Int

    var id: String { "\(section).\(key)" }

    var label: String { CellularProbe.label(for: key) }

    var displayValue: String {
        switch status {
        case "ok":
            if value == "true" { return "是" }
            if value == "false" { return "否" }
            return value.isEmpty ? "—" : value
        case "denied":
            return "无权限（\(code)）"
        case "unsupported":
            return "不支持"
        default:
            return code == 0 ? "未知" : "未知（\(code)）"
        }
    }
}

/// On-demand only: one snapshot when the user opens the page or taps
/// refresh. No timer, no background polling, nothing persisted or logged.
enum CellularProbe {
    static func snapshot() -> [CellularEntry] {
        CellularProbeSnapshot().map { raw in
            CellularEntry(
                section: raw["section"] as? String ?? "device",
                key: raw["key"] as? String ?? "",
                value: raw["value"] as? String ?? "",
                status: raw["status"] as? String ?? "unknown",
                code: (raw["code"] as? NSNumber)?.intValue ?? 0
            )
        }
    }

    static func sectionTitle(_ section: String) -> String {
        switch section {
        case "device": return "设备"
        case "slot1": return "卡槽 1"
        case "slot2": return "卡槽 2"
        default: return section
        }
    }

    static func label(for key: String) -> String {
        labels[key] ?? key
    }

    private static let labels: [String: String] = [
        "coreTelephonyClient": "CoreTelephony 客户端",
        "airplaneMode": "飞行模式",
        "supportsCellular": "支持蜂窝网络",
        "dedicatedBearerSupport": "支持专用承载（数据可能不准确）",
        "releaseCandidateFlag": "基带 RC 固件标志",
        "anySimReady": "有 SIM 就绪",
        "needToLaunchSetUpESIM": "需要设置 eSIM",
        "shouldShowESIMTravelTip": "显示 eSIM 旅行提示",
        "shouldShowBrandedCallingInfo": "显示品牌呼叫信息（原始）",
        "packetContextCount": "Packet Context 数量（原始）",
        "cellularDataEnabled": "蜂窝数据开关",
        "connectionAvailability": "连接可用性（原始）",
        "connectionState": "连接状态（原始）",
        "slotContext": "卡槽上下文",
        "simPresent": "SIM 已插入",
        "simGood": "SIM 状态正常",
        "radioAccessTechnology": "无线接入技术 RAT",
        "dataStatus": "数据状态",
        "attached": "已附着网络",
        "dataSim": "当前数据卡",
        "inHomeCountry": "本地网络（非漫游）",
        "roamAllowed": "允许数据漫游",
        "cellularDataPossible": "蜂窝数据可用",
        "newRadioCoverage": "5G 覆盖（NR）",
        "newRadioSaCoverage": "5G SA 覆盖",
        "newRadioNsaCoverage": "5G NSA 覆盖",
        "indicator": "指示器（原始）",
        "indicatorOverride": "指示器覆盖（原始，19=5GA）",
        "radioTechnology": "无线技术编号（原始）",
        "dataMode": "数据模式编号（原始）",
        "dataBearerTechnology": "数据承载编号（原始）",
        "activeContexts": "活跃上下文数",
        "totalActiveContexts": "上下文总数",
        "reason": "原因码（原始）",
        "fiveGA": "5GA 连接",
        "homeCountryPolicy": "本地策略网络",
        "activeConnections": "当前蜂窝服务",
        "imsRegisteredBasic": "IMS 已注册（基本推断）",
        "lteIndicatorText": "4G 标识文本（运营商配置）",
        "nrMmwaveIndicatorText": "5GA/毫米波标识文本（运营商配置）",
        "show4GSwitch": "显示 LTE 切换（运营商配置）",
        "showVoLTESwitch": "显示 VoLTE 切换（运营商配置）",
        "supportedSIMs": "支持的 SIM 列表（运营商配置）",
        "carrierBookmarks": "运营商书签数量",
        "travelESIM": "旅行 eSIM",
    ]
}
