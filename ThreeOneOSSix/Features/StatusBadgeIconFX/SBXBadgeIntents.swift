import AppIntents
import Foundation
import SwiftUI

/// Bridges AppIntents to the root view: the respring method needs a live
/// WebKit view, so these intents open the app and the root presents
/// `RespringHTMLView` (same 8-second safety fallback as `RespringButton`).
/// State lives on the singleton so a request fired before the root view
/// appears is still honoured on appear.
final class SBXRespringRequestCenter: ObservableObject {
    static let shared = SBXRespringRequestCenter()

    @Published var isRespringRequested = false

    private init() {}

    func requestRespring() {
        DispatchQueue.main.async { [weak self] in
            self?.isRespringRequested = true
        }
    }
}

@available(iOS 16.0, *)
struct SBXBadgeAppEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = TypeDisplayRepresentation(name: "App")
    static var defaultQuery = SBXBadgeAppEntityQuery()

    let id: String
    let displayName: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(displayName)", subtitle: "\(id)")
    }
}

@available(iOS 16.0, *)
struct SBXBadgeAppEntityQuery: EntityStringQuery {
    private func loadAll() async -> [SBXBadgeAppEntity] {
        await Task.detached(priority: .userInitiated) { () -> [SBXBadgeAppEntity] in
            let raw = installedAppInfo()
            let dict = raw as? [String: [String: Any]] ?? [:]
            var entities: [SBXBadgeAppEntity] = dict.map { bundleID, info in
                let name = (info["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (bundleID.split(separator: ".").last.map(String.init) ?? bundleID)
                return SBXBadgeAppEntity(id: bundleID, displayName: name)
            }
            if entities.isEmpty {
                // Fallback to badge-bearing DB identifiers if LaunchServices lookup failed.
                let badgeItems = (try? SBXBadgeStore.shared.loadBadges().badges) ?? []
                entities = badgeItems.map { SBXBadgeAppEntity(id: $0.bundleID, displayName: $0.displayName) }
            }
            return entities.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        }.value
    }

    func entities(for identifiers: [String]) async throws -> [SBXBadgeAppEntity] {
        let all = await loadAll()
        let map = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.map { id in
            map[id] ?? SBXBadgeAppEntity(
                id: id,
                displayName: id.split(separator: ".").last.map(String.init) ?? id
            )
        }
    }

    func entities(matching string: String) async throws -> [SBXBadgeAppEntity] {
        let all = await loadAll()
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter {
            $0.displayName.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
    }

    func suggestedEntities() async throws -> [SBXBadgeAppEntity] {
        await loadAll()
    }
}

@available(iOS 16.0, *)
struct SBXClearAppBadgeIntent: AppIntent {
    static var title: LocalizedStringResource = "Clear App Badge"
    static var description = IntentDescription("Clears the Home Screen red notification badge for a single app.")
    static let openAppWhenRun = false

    @Parameter(title: "App")
    var app: SBXBadgeAppEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Clear badge for \(\.$app)")
    }

    init() {}

    init(app: SBXBadgeAppEntity) {
        self.app = app
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let bundleID = app.id
        try SBXBadgeStore.shared.setBadge(input: "", for: bundleID)
        return .result(dialog: IntentDialog(stringLiteral: "Badge data cleared. Refresh the Home Screen to apply."))
    }
}

@available(iOS 16.0, *)
struct SBXClearAllBadgesIntent: AppIntent {
    static var title: LocalizedStringResource = "Clear All App Badges"
    static var description = IntentDescription("Clears all Home Screen red notification badges.")
    static let openAppWhenRun = false

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try SBXBadgeStore.shared.clearAllBadges()
        return .result(dialog: IntentDialog(stringLiteral: "All badge data cleared. Refresh the Home Screen to apply."))
    }
}

@available(iOS 16.0, *)
struct SBXClearAllBadgesAndRespringIntent: AppIntent {
    static var title: LocalizedStringResource = "Clear All Badges and Respring"
    static var description = IntentDescription("Clears all Home Screen red notification badges, then resprings so the change applies immediately.")
    // Respring needs the in-app WebKit view; opening the app is required.
    static let openAppWhenRun = true

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        // Clear first: if clearing throws, do not respring on stale data.
        try SBXBadgeStore.shared.clearAllBadges()
        SBXRespringRequestCenter.shared.requestRespring()
        return .result(dialog: IntentDialog(stringLiteral: "All badge data cleared. Respringing to apply."))
    }
}

@available(iOS 16.0, *)
struct SBXRespringIntent: AppIntent {
    static var title: LocalizedStringResource = "Respring"
    static var description = IntentDescription("Resprings the Home Screen without rebooting the device.")
    static let openAppWhenRun = true

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        SBXRespringRequestCenter.shared.requestRespring()
        return .result(dialog: IntentDialog(stringLiteral: "Respringing."))
    }
}

@available(iOS 16.0, *)
struct SBXBadgeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SBXClearAppBadgeIntent(),
            phrases: [
                "Clear app badge in \(.applicationName)",
                "Clear an icon badge with \(.applicationName)",
            ],
            shortTitle: "Clear App Badge",
            systemImageName: "app.badge"
        )
        AppShortcut(
            intent: SBXClearAllBadgesIntent(),
            phrases: [
                "Clear all app badges in \(.applicationName)",
                "Clear all badges with \(.applicationName)",
            ],
            shortTitle: "Clear All App Badges",
            systemImageName: "bell.slash"
        )
        AppShortcut(
            intent: SBXClearAllBadgesAndRespringIntent(),
            phrases: [
                "Clear all badges and respring in \(.applicationName)",
                "Clear badges and respring with \(.applicationName)",
            ],
            shortTitle: "Clear Badges + Respring",
            systemImageName: "checkmark.circle"
        )
        AppShortcut(
            intent: SBXRespringIntent(),
            phrases: [
                "Respring in \(.applicationName)",
                "Respring with \(.applicationName)",
            ],
            shortTitle: "Respring",
            systemImageName: "arrow.triangle.2.circlepath"
        )
    }
}
