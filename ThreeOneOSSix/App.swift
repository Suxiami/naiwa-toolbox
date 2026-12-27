import SwiftUI
import UIKit

@main
struct ThreeOneOSSixApp: App {
    @StateObject private var appState = AppState()
    @StateObject private var patchDraftCoordinator = PatchDraftCoordinator()
    @StateObject private var fileOperationCoordinator = FileOperationCoordinator()
    @StateObject private var patchStore = PatchProjectStore()
    @StateObject private var repositoryStore = PackageRepositoryStore()
    @StateObject private var migrationTaskCenter = MigrationTaskCenter()
    @StateObject private var respringRequestCenter = SBXRespringRequestCenter.shared
    @AppStorage(AppLanguage.storageKey) private var languageCode = AppLanguage.english.rawValue
    @State private var showOnboarding = OnboardingStore.shouldShow()
    @State private var showAttribution = false
    @State private var updateOffer: AppUpdateChecker.Offer?
    @State private var deferredUpdateOffer: AppUpdateChecker.Offer?
    @State private var configImportError: String?
    @State private var pendingJournalCount = 0
    @State private var showJournalConfirmation = false
    @State private var journalNotice: String?
    @State private var pendingConfigImports: [URL] = []
    @State private var promptedConfigPaths: Set<String> = []
    @State private var didCheckJournals = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init() {
        // Seed the UI language before the first view body runs. `@AppStorage`
        // reads UserDefaults on every access, so a write here is visible to
        // the first render. A stored value always wins — see seedIfNeeded.
        LanguageResolver.seedIfNeeded()
        setupLogCapture()
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let cpu = DeviceCPU.cpuFamily.map { String(format: "0x%X", $0) } ?? "unknown"
        log("app: 3106 \(appVersion) (\(appBuild)) launching — iOS \(AppInfo.osVersion) (\(AppInfo.osBuild)) \(AppInfo.machineName) cpu=\(cpu)")
        SandboxAccess.prepare()
        TempSpaceRegistry.purgeExpired()
        // Register MG compatibility hooks synchronously before replaying any
        // interrupted write journals so .gestalt journals are verified.
        MobileGestaltService.registerSafetyIntegrations()
        // Interrupted-write journals are NOT replayed silently at launch:
        // onAppear prompts first (see checkPendingJournals).
    }

    private var language: AppLanguage {
        AppLanguage(rawValue: languageCode) ?? .english
    }

    @discardableResult
    private func importConfigPackage(at url: URL) -> Bool {
        do {
            _ = try MigrationConfigBackupService.importPackage(at: url)
            migrationTaskCenter.refreshStoredSets()
            log("migration: config package imported — \(url.lastPathComponent)")
            return true
        } catch {
            log("migration: config package import failed — \(error)")
            configImportError = language.errorText(error)
            return false
        }
    }

    /// External .3106cfg packages (open-in / shared inbox) are queued and
    /// only imported after the user confirms the source file name. The
    /// source file is deleted only after a confirmed, successful import;
    /// cancelling keeps it (and it will be offered again next launch).
    private func queueConfigImport(at url: URL) {
        guard !pendingConfigImports.contains(url) else { return }
        pendingConfigImports.append(url)
    }

    private func checkPendingJournals() {
        guard !didCheckJournals else { return }
        didCheckJournals = true
        DispatchQueue.global(qos: .utility).async {
            let count = BackupCenter.shared.pendingJournals().count
            DispatchQueue.main.async {
                pendingJournalCount = count
                if count > 0 { showJournalConfirmation = true }
            }
        }
    }

    /// GestaltX #133: a share extension may drop packages into the App Group
    /// inbox without delivering an onOpenURL callback. Read whichever App
    /// Group the side-loaded build was actually signed with.
    private func importSharedConfigPackages() {
        guard let group = SandboxAccess.appGroup,
              let inbox = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: group)?
                .appendingPathComponent("SharedConfigInbox", isDirectory: true) else { return }
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: inbox,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        for url in urls where url.pathExtension.lowercased()
            == MigrationConfigBackupService.packageExtension {
            // Queue for confirmation; never auto-import or delete the source.
            if !promptedConfigPaths.contains(url.path) {
                promptedConfigPaths.insert(url.path)
                queueConfigImport(at: url)
            }
        }
    }

    /// Root presentations are sequenced: journal/config confirmations and
    /// their result alerts go first, an update offer waits behind them
    /// instead of competing for the same presentation slot.
    private var rootPresentationBusy: Bool {
        showOnboarding || showJournalConfirmation
            || !pendingConfigImports.isEmpty
            || journalNotice != nil || configImportError != nil
    }

    private func presentUpdateOffer(_ offer: AppUpdateChecker.Offer) {
        if rootPresentationBusy {
            deferredUpdateOffer = offer
        } else {
            updateOffer = offer
        }
    }

    private func promoteDeferredUpdateOffer() {
        guard let offer = deferredUpdateOffer, !rootPresentationBusy else { return }
        deferredUpdateOffer = nil
        updateOffer = offer
    }

    private func checkForUpdate() {
        Task {
            guard let offer = await AppUpdateChecker.check() else { return }
            await MainActor.run { presentUpdateOffer(offer) }
        }
    }

    /// Foreground-switch variant: 30-minute throttle lives in the checker
    /// (persisted), so repeated quick app switches cost nothing.
    private func checkForUpdateThrottled() {
        Task {
            guard let offer = await AppUpdateChecker.throttledForegroundCheck() else { return }
            await MainActor.run { presentUpdateOffer(offer) }
        }
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()
                    .environmentObject(appState)
                    .environmentObject(patchDraftCoordinator)
                    .environmentObject(fileOperationCoordinator)
                    .environmentObject(patchStore)
                    .environmentObject(repositoryStore)
                    .environmentObject(migrationTaskCenter)
                    .environment(\.appLanguage, language)
                    .environment(\.locale, language.locale)
                    .opacity(showOnboarding ? 0 : 1)
                    .allowsHitTesting(!showOnboarding)

                if showOnboarding {
                    OnboardingView {
                        OnboardingStore.markCompleted()
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) {
                            showOnboarding = false
                        }
                        appState.detectSupport()
                        checkForUpdate()
                    }
                    .environment(\.appLanguage, language)
                    .environment(\.locale, language.locale)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.98))
                    )
                    .zIndex(1)
                }
            }
            // Shortcut-triggered respring: presented from the root so the
            // intent works from any tab. Waits behind onboarding and the
            // sequenced root alerts instead of competing for presentation;
            // the request stays pending until they clear. Same invisible-
            // cover safety fallback as RespringButton (tap or 8 seconds).
            .fullScreenCover(isPresented: Binding(
                get: { respringRequestCenter.isRespringRequested && !rootPresentationBusy },
                set: { if !$0 { respringRequestCenter.isRespringRequested = false } }
            )) {
                RespringHTMLView()
                    .ignoresSafeArea()
                    .opacity(0.02)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        respringRequestCenter.isRespringRequested = false
                    }
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                            respringRequestCenter.isRespringRequested = false
                        }
                    }
            }
            .displayIdentityAttribution(isPresented: $showAttribution, enabled: !showOnboarding)
            .sheet(isPresented: $showAttribution) {
                DisplayAttributionSheet()
            }
            .alert(
                language.text("config.import_error.title"),
                isPresented: .init(
                    get: { configImportError != nil },
                    set: { if !$0 { configImportError = nil } }
                )
            ) {
                Button(language.text("common.ok"), role: .cancel) {
                    configImportError = nil
                }
            } message: {
                Text(configImportError ?? "")
            }
            .alert(item: $updateOffer) { offer in
                Alert(
                    title: Text(language.text("update.title")),
                    message: Text(language.text("update.message", offer.version) + "\n" + language.text("update.current", AppInfo.appVersion)),
                    primaryButton: .default(Text(language.text("update.agree"))) {
                        // Straight to the IPA when the manifest pins one;
                        // the release page is the fallback.
                        let target = (offer.downloadURL ?? offer.url)
                        UIApplication.shared.open(
                            AppUpdateChecker.validatedOfferURL(target)
                                ?? AppUpdateChecker.fallbackURL
                        )
                    },
                    secondaryButton: .cancel(Text(language.text("common.cancel"))) {}
                )
            }
            .confirmationDialog(
                language.text("backup.pending_title"),
                isPresented: .init(
                    get: {
                        showJournalConfirmation && !showOnboarding
                            && updateOffer == nil && configImportError == nil
                            && journalNotice == nil
                    },
                    set: { if !$0 { showJournalConfirmation = false } }
                ),
                titleVisibility: .visible
            ) {
                Button(language.text("backup.recover_pending")) {
                    DispatchQueue.global(qos: .utility).async {
                        let restored = BackupCenter.shared.recoverPendingJournals()
                        let remaining = BackupCenter.shared.pendingJournals().count
                        DispatchQueue.main.async {
                            var notice = language.text("backup.recovered", Int64(restored))
                            if remaining > 0 {
                                notice += "\n" + language.text(
                                    "backup.pending_message", Int64(remaining)
                                )
                            }
                            journalNotice = notice
                            pendingJournalCount = remaining
                        }
                    }
                }
                Button(language.text("common.cancel"), role: .cancel) {}
            } message: {
                Text(language.text("journal.confirm_message", Int64(pendingJournalCount)))
            }
            .confirmationDialog(
                language.text("config.import_confirm_title"),
                isPresented: .init(
                    get: {
                        !pendingConfigImports.isEmpty && !showJournalConfirmation
                            && !showOnboarding && updateOffer == nil
                            && configImportError == nil && journalNotice == nil
                    },
                    set: { if !$0 { pendingConfigImports.removeAll() } }
                ),
                titleVisibility: .visible
            ) {
                Button(language.text("config.import_confirm_action")) {
                    let queue = pendingConfigImports
                    pendingConfigImports.removeAll()
                    var failures: [String] = []
                    for url in queue {
                        if importConfigPackage(at: url) {
                            // Delete the inbox source only after confirmed import.
                            if url.path.contains("SharedConfigInbox") {
                                try? FileManager.default.removeItem(at: url)
                            }
                        } else {
                            failures.append(url.lastPathComponent)
                        }
                    }
                    if !failures.isEmpty {
                        let detail = configImportError ?? ""
                        configImportError = failures.joined(separator: ", ")
                            + (detail.isEmpty ? "" : "\n" + detail)
                    }
                }
                Button(language.text("common.cancel"), role: .cancel) {
                    pendingConfigImports.removeAll()
                }
            } message: {
                Text(language.text(
                    "config.import_confirm_message",
                    pendingConfigImports.map(\.lastPathComponent).joined(separator: ", ")
                ))
            }
            .alert(
                language.text("backup.recovered_title"),
                isPresented: .init(
                    get: { journalNotice != nil },
                    set: { if !$0 { journalNotice = nil } }
                )
            ) {
                Button(language.text("common.ok"), role: .cancel) { journalNotice = nil }
            } message: {
                Text(journalNotice ?? "")
            }
            .onChange(of: showJournalConfirmation) { _ in promoteDeferredUpdateOffer() }
            .onChange(of: pendingConfigImports) { _ in promoteDeferredUpdateOffer() }
            .onChange(of: journalNotice) { _ in promoteDeferredUpdateOffer() }
            .onChange(of: configImportError) { _ in promoteDeferredUpdateOffer() }
            .onChange(of: showOnboarding) { _ in promoteDeferredUpdateOffer() }
            .onAppear {
                checkPendingJournals()
                if !showOnboarding {
                    appState.detectSupport()
                    checkForUpdate()
                }
                migrationTaskCenter.refreshPendingResumes()
                importSharedConfigPackages()
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active, !showOnboarding else { return }
                appState.detectSupport()
                // 3.2.4: also probe for updates on foreground switches —
                // the cold-start check alone misses releases published
                // while the app idles in the background. Throttled to one
                // probe per 30 minutes; failures stay silent here.
                checkForUpdateThrottled()
            }
            .onOpenURL { url in
                // Config backup packages (.3106cfg) route to the migration
                // importer; everything else stays on the patch-package path.
                if url.isFileURL,
                   url.pathExtension.lowercased() == MigrationConfigBackupService.packageExtension {
                    queueConfigImport(at: url)
                    return
                }
                patchDraftCoordinator.presentImport(url)
            }
        }
    }
}

class AppState: ObservableObject {
    @Published var exploitStatus: ExploitStatus = .notStarted
    @Published var unsupportedMessage: String?

    /// Same storage key as the `@AppStorage` in `ThreeOneOSSixApp`. AppState
    /// is a plain class, so it cannot read the struct's property directly —
    /// it resolves the language from the shared defaults instead.
    private var language: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: AppLanguage.storageKey) ?? "")
            ?? .english
    }
    var isSupported: Bool { unsupportedMessage == nil }

    func detectSupport() {
        let v = AppInfo.versionTuple
        let supported = ExploitSupportPolicy.isSupported(
            major: v.major,
            minor: v.minor,
            patch: v.patch,
            build: AppInfo.osBuild
        )
#if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--simulate-access") {
            exploitStatus = .success(method: "Simulator preview")
        }
#endif

        if !supported {
            // The explanation lives in RejectionReason so onboarding can show
            // the identical copy without a second hand-maintained copy drifting
            // the moment a version boundary moves.
            if let reason = RejectionReason.make(
                major: v.major,
                minor: v.minor,
                patch: v.patch,
                build: AppInfo.osBuild,
                osVersion: "iOS \(AppInfo.osVersion) (\(AppInfo.osBuild))"
            ) {
                unsupportedMessage = language.text(reason.key, reason.arguments)
            }
        }
        if let unsupportedMessage {
            exploitStatus = .unsupported(unsupportedMessage)
            return
        }

        refreshAccessStatus()
    }

    private var accessProbeInFlight = false

    /// iOS 26/27 access comes from sandbox grants, not a kernel chain:
    /// verify the grant chain is still active with the cached real probe.
    /// The probe can sleep on worse_query lock backoff and wait seconds on
    /// hotd0g XPC routes, so it must never run on the main thread during
    /// cold start / foregrounding; status publishes back on main when done.
    private func refreshAccessStatus() {
        guard !accessProbeInFlight else { return }
        accessProbeInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let active = AccessActivation.hasSandboxAccess()
            DispatchQueue.main.async {
                guard let self else { return }
                self.accessProbeInFlight = false
                if active {
                    if !self.exploitStatus.isSuccess {
                        self.exploitStatus = .success(
                            method: SandboxAccess.backend.displayName
                        )
                        log("app: existing \(SandboxAccess.backend.displayName) access is still active")
                    }
                } else if self.exploitStatus.isSuccess {
                    self.exploitStatus = .notStarted
                    log("app: sandbox access is no longer active")
                }
            }
        }
    }
}
