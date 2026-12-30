import SwiftUI
import UIKit

enum NativeAppearanceMode: String, CaseIterable, Identifiable {
    case system, dark, light

    static let defaultsKey = "bytspot_native_appearance_mode"
    static let environmentKey = "BYT_NATIVE_APPEARANCE"
    static let panelAutorunEnvironmentKey = "BYT_NATIVE_APPEARANCE_PANEL_AUTORUN"
    static let userSelectionNotification = Notification.Name("BytspotNativeAppearanceUserSelectionDidChange")
    static let userSelectionUserInfoKey = "mode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Auto"
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }

    var chipTitle: String { "\(title) theme" }

    var subtitle: String {
        switch self {
        case .system: return "Follows your iPhone appearance and accessibility settings."
        case .dark: return "Keeps Bytspot in its premium night interface."
        case .light: return "Uses high-contrast daytime surfaces when available."
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .dark: return "moon.stars.fill"
        case .light: return "sun.max.fill"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }

    var uiUserInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .dark: return .dark
        case .light: return .light
        }
    }

    static func resolved(raw: String?) -> NativeAppearanceMode {
        NativeAppearanceMode(rawValue: raw?.lowercased() ?? "") ?? .system
    }

    static var previewOverride: NativeAppearanceMode? {
        guard NativeMigrationConfig.isNativeRootEnabled else { return nil }
        return ProcessInfo.processInfo.environment[environmentKey].map { resolved(raw: $0) }
    }

    @MainActor static func applyWindowStyle(_ mode: NativeAppearanceMode) {
        for case let windowScene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = mode.uiUserInterfaceStyle
            }
        }
        // The scene loop above is exhaustive: BytspotSceneDelegate owns the
        // only window and it is a member of its scene's `windows`.
    }

    /// The system appearance, read from a source the app does not itself
    /// overwrite.
    ///
    /// This previously consulted `AppleInterfaceStyle` in UserDefaults, which is
    /// a macOS preference key and is always nil on iOS, then fell back to the
    /// key window -- the app's own window, carrying the very
    /// `overrideUserInterfaceStyle` it had just written. So it read its own
    /// override back and could never observe the system again once any explicit
    /// mode had been chosen. The scene's trait collection is not overridden and
    /// tracks the live system setting.
    @MainActor static func currentWindowColorScheme() -> ColorScheme? {
        let style = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?
            .traitCollection.userInterfaceStyle
            ?? UIScreen.main.traitCollection.userInterfaceStyle
        switch style {
        case .dark: return .dark
        default: return .light
        }
    }

    static func postUserSelection(_ mode: NativeAppearanceMode) {
        NotificationCenter.default.post(name: userSelectionNotification, object: nil, userInfo: [userSelectionUserInfoKey: mode.rawValue])
    }
}

final class NativeAppearanceRuntimeStore: ObservableObject {
    @Published var selectedMode: NativeAppearanceMode?
    @Published var systemColorScheme: ColorScheme?

    @MainActor func applyUserSelection(_ mode: NativeAppearanceMode) {
        selectedMode = mode
        NativeAppearanceMode.applyWindowStyle(mode)
        // Reading in the same turn as the override is cleared returns the stale
        // value, which pinned Auto to whichever mode was last explicit.
        guard mode == .system else { systemColorScheme = nil; return }
        DispatchQueue.main.async { [weak self] in
            self?.systemColorScheme = NativeAppearanceMode.currentWindowColorScheme()
        }
    }

    /// Auto has to keep tracking after it is selected: nothing here observed
    /// trait changes, so a system toggle while the app was running never
    /// propagated and Auto sat on whatever it resolved once.
    @MainActor func refreshSystemColorScheme() {
        guard selectedMode == .system || selectedMode == nil else { return }
        systemColorScheme = NativeAppearanceMode.currentWindowColorScheme()
    }
}

#if DEBUG
/// A single list for real opt-in startup and XCTest. Keeping separate lists
/// allowed focused tests to pass while the next launch assertion still trapped.
@MainActor
enum NativeStartupSelfTests {
    static func run() {
        NativeAuthSeamSelfTests.runIfRequested()
        NativeAuthSplashSelfTests.runIfRequested()
        NativeLaunchQuizIntentSelfTests.runIfRequested()
        NativeJourneyThemeSelfTests.runIfRequested()
        NativePatchRouteSelfTests.runIfRequested()
        NativePatchBookingSelfTests.runIfRequested()
        NativePatchSpecialFlowSelfTests.runIfRequested()
        NativeShellThemeSelfTests.runIfRequested()
        NativeHomeParitySelfTests.runIfRequested()
        NativePostAuthIntentSelfTests.runIfRequested()
        NativeMapParitySelfTests.runIfRequested()
        NativeAccessParitySelfTests.runIfRequested()
        NativeBookingParitySelfTests.runIfRequested()
        NativeAccountParitySelfTests.runIfRequested()
        NativeDiscoverParitySelfTests.runIfRequested()
        NativeConciergeParitySelfTests.runIfRequested()
        NativePhase4TabContentSelfTests.runIfRequested()
        NativeContactSyncSelfTests.runIfRequested()
        NativeMenuParitySelfTests.runIfRequested()
    }
}
#endif

struct BytspotNativeAppRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var sessionStore = BytspotSessionStore()
    @StateObject private var bridgeStore = NativeBridgeStore()
    @StateObject private var navigation = NativeNavigationCoordinator()
    @StateObject private var authCoordinator = NativeAuthCoordinator()
    @StateObject private var apiState = NativeAPIState()
    @StateObject private var tabContentStore = NativeTabContentStore()
    @StateObject private var walletLedgerStore = NativeWalletLedgerStore()
    @StateObject private var membershipStore = NativeMembershipTierStore()
    @StateObject private var contactSyncStore = BytspotContactSyncStore()
    @StateObject private var appearanceRuntimeStore = NativeAppearanceRuntimeStore()
    @StateObject private var locationStore = NativeLocationStore()
    @StateObject private var reportRelay = NativeReportRelay()
    @AppStorage(NativeReportRelay.enabledKey) private var shareReportsNearby = false
    @AppStorage(NativeAppearanceMode.defaultsKey) private var appearanceRaw = NativeAppearanceMode.system.rawValue
    @AppStorage(NativeLaunchPersonalizationStorage.atmosphereKey) private var launchAtmosphere = ""
    @State private var didCompleteLaunchFlow = false
    @State private var showSignInAgain = false

    /// Passes reports between nearby phones only while the member has it on
    /// and the app is in front; turning it on is what asks for Local Network.
    private func updateReportRelay(enabled: Bool? = nil, phase: ScenePhase? = nil) {
        if enabled ?? shareReportsNearby, (phase ?? scenePhase) == .active { reportRelay.start() } else { reportRelay.stop() }
    }

    /// Sends reports saved on this phone whenever it is online and signed in.
    private func sendHeldReports() async {
        if sessionStore.isAuthenticated, let userID = sessionStore.authenticatedUserID {
            await reportRelay.registerKeyIfNeeded(userID: userID, api: sessionStore.mapReportsAPI)
        }
        while !Task.isCancelled {
            if sessionStore.isAuthenticated { await reportRelay.upload(using: sessionStore.mapReportsAPI) }
            try? await Task.sleep(nanoseconds: 20_000_000_000)
        }
    }

    private var effectiveAppearance: NativeAppearanceMode {
        appearanceRuntimeStore.selectedMode ?? NativeAppearanceMode.previewOverride ?? NativeAppearanceMode.resolved(raw: appearanceRaw)
    }

    init() {
        #if DEBUG
        if NativeMigrationConfig.shouldRunDebugSelfTests {
            NativeStartupSelfTests.run()
        }
        #endif
    }

    var body: some View {
        Group {
            if shouldShowLaunchFlow {
                NativeLaunchFlowView(sessionStore: sessionStore, authCoordinator: authCoordinator) { didCompleteLaunchFlow = true }
                    .preferredColorScheme(journeyPreferredColorScheme)
            } else {
                BytspotNativeShellView(bridgeStore: bridgeStore, navigation: navigation, preferHomeAfterLaunch: didCompleteLaunchFlow)
                    .preferredColorScheme(journeyPreferredColorScheme)
            }
        }
            .environmentObject(sessionStore)
            .environmentObject(authCoordinator)
            .environmentObject(apiState)
            .environmentObject(tabContentStore)
            .environmentObject(walletLedgerStore)
            .environmentObject(membershipStore)
            .environmentObject(contactSyncStore)
            .environmentObject(appearanceRuntimeStore)
            .environmentObject(locationStore)
            .environmentObject(reportRelay)
            .onAppear {
                NativeSessionRenewer.shared.sessionStore = sessionStore
                BytspotAPIClient.sessionRenewer = { refused in await NativeSessionRenewer.shared.renew(refusedToken: refused) }
                NativeAppearanceMode.applyWindowStyle(resolvedAppearance)
                navigation.drainPendingURLs()
                bridgeStore.injectPatchScanBridgeSmokeTestIfRequested()
                locationStore.startIfAuthorized()
                updateReportRelay()
                Task {
                    await NativePushService.shared.refreshAuthorizationStatus()
                    await NativePushService.shared.reconcile(sessionToken: sessionStore.canAttachBearerToken ? sessionStore.token : nil)
                }
            }
            .task {
                await NativeSessionRenewer.shared.renewIfExpiringSoon()
                await tabContentStore.refresh(sessionStore: sessionStore, location: locationStore.coordinate)
                await walletLedgerStore.refresh(sessionStore: sessionStore)
                await membershipStore.refresh(sessionStore: sessionStore)
                await contactSyncStore.refresh(sessionStore: sessionStore)
            }
            .task(id: sessionStore.authenticatedUserID) { await sendHeldReports() }
            .onChange(of: shareReportsNearby) { updateReportRelay(enabled: $0) }
            .onChange(of: sessionStore.token ?? "") { _ in
                Task {
                    await tabContentStore.refresh(sessionStore: sessionStore, location: locationStore.coordinate)
                    await walletLedgerStore.refresh(sessionStore: sessionStore)
                    await membershipStore.refresh(sessionStore: sessionStore)
                    await contactSyncStore.refresh(sessionStore: sessionStore)
                    await NativePushService.shared.reconcile(sessionToken: sessionStore.canAttachBearerToken ? sessionStore.token : nil)
                    await NativeFeedbackStore.shared.refresh(sessionToken: sessionStore.canAttachBearerToken ? sessionStore.token : nil)
                }
            }
            // APNs hands the token over after registration returns, so the
            // upload that follows a fresh grant happens here.
            .onReceive(NotificationCenter.default.publisher(for: NativePushService.tokenDidChangeNotification)) { _ in
                Task { await NativePushService.shared.reconcile(sessionToken: sessionStore.canAttachBearerToken ? sessionStore.token : nil) }
            }
            .onChange(of: scenePhase) { phase in
                updateReportRelay(phase: phase)
                guard phase == .active else { return }
                appearanceRuntimeStore.refreshSystemColorScheme()
                Task {
                    await NativeSessionRenewer.shared.renewIfExpiringSoon()
                    if sessionStore.isAuthenticated { await reportRelay.upload(using: sessionStore.mapReportsAPI) }
                    await membershipStore.refresh(sessionStore: sessionStore)
                    await NativePushService.shared.refreshAuthorizationStatus()
                    await NativePushService.shared.reconcile(sessionToken: sessionStore.canAttachBearerToken ? sessionStore.token : nil)
                    await NativeFeedbackStore.shared.refresh(sessionToken: sessionStore.canAttachBearerToken ? sessionStore.token : nil)
                }
            }
            .onChange(of: locationStore.lastLocation?.timestamp) { _ in
                tabContentStore.invalidateLocationScopedContent(for: locationStore.coordinate)
                Task { await tabContentStore.refresh(sessionStore: sessionStore, location: locationStore.coordinate) }
            }
            .onChange(of: launchAtmosphere) { _ in
                NativeAppearanceMode.applyWindowStyle(resolvedAppearance)
            }
            .onOpenURL { navigation.notifyPatchScanned(url: $0, source: .deepLink); _ = navigation.handle(url: $0) }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                if let url = activity.webpageURL {
                    navigation.notifyPatchScanned(url: url, source: .universalLink)
                    _ = navigation.handle(url: url)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NativeIncomingURLCenter.notification)) { notification in
                guard let url = notification.object as? URL else { return }
                let sourceRaw = notification.userInfo?[NativeIncomingURLCenter.scanSourceUserInfoKey] as? String
                let source = sourceRaw.flatMap(NativePatchScanSource.init(rawValue:)) ?? .universalLink
                navigation.notifyPatchScanned(url: url, source: source)
                if BytspotPatchRoute(url: url) == nil { _ = navigation.handle(url: url) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NativePushService.tokenDidChangeNotification)) { _ in
                Task { await NativePushService.shared.reconcile(sessionToken: sessionStore.canAttachBearerToken ? sessionStore.token : nil) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NativeAppearanceMode.userSelectionNotification)) { notification in
                let selected = NativeAppearanceMode.resolved(raw: notification.userInfo?[NativeAppearanceMode.userSelectionUserInfoKey] as? String)
                appearanceRuntimeStore.applyUserSelection(selected)
            }
            .onChange(of: appearanceRaw) { _ in NativeAppearanceMode.applyWindowStyle(resolvedAppearance) }
            .alert("Sign in again", isPresented: Binding(get: { sessionStore.signInAgainRequired }, set: { if !$0 { endSignInAgainPrompt() } })) {
                Button("Sign In") { endSignInAgainPrompt(); showSignInAgain = true }
                Button("Not Now", role: .cancel) { endSignInAgainPrompt() }
            } message: {
                Text("For your security, you've been signed out. Sign in to pick up where you left off.")
            }
            .fullScreenCover(isPresented: $showSignInAgain) {
                NativeAuthenticationScreen(mode: .login, sessionStore: sessionStore, authCoordinator: authCoordinator, onComplete: { showSignInAgain = false }, onBack: { showSignInAgain = false })
            }
    }

    /// Keeps the member where they were rather than restarting the launch journey.
    private func endSignInAgainPrompt() {
        didCompleteLaunchFlow = true
        sessionStore.acknowledgeSignInAgain()
    }

    /// The launch journey's nightlight atmosphere may imply dark, but only while
    /// the user has expressed no preference of their own. An explicit Appearance
    /// choice always outranks it: previously picking nightlight once wrote a
    /// defaults key that made Light permanently unreachable, with nothing in the
    /// UI to explain why the setting had stopped responding.
    private var resolvedAppearance: NativeAppearanceMode {
        guard effectiveAppearance == .system else { return effectiveAppearance }
        return NativeJourneyAtmosphere(rawValue: launchAtmosphere) == .nightlight ? .dark : .system
    }

    private var journeyPreferredColorScheme: ColorScheme? {
        resolvedAppearance.preferredColorScheme
    }

    private var shouldShowLaunchFlow: Bool {
        guard NativeMigrationConfig.isNativeRootEnabled else { return false }
        if NativeAuthLaunchContract.bypassesLaunchFlow(for: navigation.requestedDestination) { return false }
        if NativeAuthLaunchContract.autoRunsLaunchJourney, didCompleteLaunchFlow || sessionStore.hasSecureToken { return false }
        if NativeAuthLaunchContract.requestedLaunchStage != nil { return true }
        if didCompleteLaunchFlow || sessionStore.hasSecureToken || sessionStore.signInAgainRequired { return false }
        if NativeAuthLaunchContract.bypassesLaunchFlowForPreview { return false }
        return true
    }
}

enum NativeAuthLaunchContract {
    static let reactSources = ["SplashScreen.tsx", "LandingPage.tsx", "AuthenticationFlow.tsx", "AppleSignInButton.tsx", "GoogleSignInButton.tsx", "PasswordRecoveryScreen.tsx", "App.tsx onboarding quiz"]
    static let appFlow = ["intro", "main"]
    static let landingHeadline = "Know Before You Go."
    static let agreementLine = "By continuing, you agree to our Terms & Privacy"
    static let termsURL = URL(string: "https://bytspot.app/terms")!
    static let privacyURL = URL(string: "https://bytspot.app/privacy")!
    static let vibeQuestion = "What kind of night are we shaping?"
    static let vibeOptions = ["Dinner", "A good drink", "Something happening", "Date night"]
    static let walkQuestion = "How far are you comfortable going?"
    // "Easy arrival" used to sit here, but the resolver reads "arrival" as a
    // parking intent, so choosing it stored a category where a distance
    // belonged and the answer was silently lost.
    static let walkOptions = ["Right nearby", "A short walk", "Across town", "Somewhere new"]
    static let crewQuestion = "Who's coming with you?"
    static let crewOptions = ["Just me", "Two of us", "A group", "Work"]
    static let legacyAtlantaPickNames = ["Ladybird Grove & Mess Hall", "Livingston", "Lyla Lila"]
    static let legacyAtlantaPickNameTokens = legacyAtlantaPickNames.map(normalizedAtlantaPickName)
    static let authRoutes = NativeAuthRouteContract.routes
    static let authModes = ["signup", "login"]
    /// The server's `auth.signup` minimum.
    static let signupPasswordMinimum = 8
    static let reactSignupPasswordMinimum = 8
    static let emailValidationMessage = "Enter a valid email address."
    static let signupPasswordValidationMessage = "Use at least 8 characters."
    static let nameValidationMessage = "Enter your full name."
    static let signupSubmitValidationMessage = "Enter your name, a valid email address, and a password with at least 8 characters."
    static let loginSubmitValidationMessage = "Please enter a valid email address and password."

    static var requestedLaunchStage: NativeLaunchStage? {
        let env = ProcessInfo.processInfo.environment
        if truthy(env["BYT_NATIVE_PREVIEW_SPLASH"]) || truthy(env["BYT_NATIVE_PREVIEW_LANDING"]) { return .intro }
        if env["BYT_NATIVE_PREVIEW_AUTH"] != nil { return .auth }
        return nil
    }

    static var requestedAuthMode: NativeAuthMode {
        NativeAuthMode(rawValue: ProcessInfo.processInfo.environment["BYT_NATIVE_PREVIEW_AUTH"]?.lowercased() ?? "") ?? .signup
    }

    static var freezesSplash: Bool { truthy(ProcessInfo.processInfo.environment["BYT_NATIVE_PREVIEW_SPLASH"]) }
    static var autoRunsLaunchJourney: Bool { truthy(ProcessInfo.processInfo.environment["BYT_NATIVE_LAUNCH_AUTORUN"]) }

    static var bypassesLaunchFlowForPreview: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["BYT_NATIVE_PREVIEW_PROFILE"] != nil || env["BYT_NATIVE_PREVIEW_TAB"] != nil || env["BYT_NATIVE_PROFILE_PANEL_SMOKE"] != nil
    }

    /// A post-checkout Party universal link must continue directly to its
    /// verified Party Pass; first-run discovery onboarding is unrelated.
    static func bypassesLaunchFlow(for destination: NativeContextualDestination?) -> Bool {
        switch destination {
        case .party, .plan, .sale, .vendorPatch, .venue, .promo: return true
        default: return false
        }
    }

    static func isLegacyAtlantaPickName(_ name: String) -> Bool {
        legacyAtlantaPickNameTokens.contains(normalizedAtlantaPickName(name))
    }

    static func launchVenueCandidates(from venues: [NativeVenueSummary]) -> [NativeVenueSummary] {
        venues.filter { !isLegacyAtlantaPickName($0.name) }
    }

    static func normalizedAtlantaPickName(_ name: String) -> String {
        name
            .replacingOccurrences(of: "&", with: " and ")
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func truthy(_ raw: String?) -> Bool { ["1", "true", "yes"].contains(raw?.lowercased() ?? "") }
}

enum NativeLaunchStage: CaseIterable { case intro, auth }
enum NativeAuthMode: String, CaseIterable { case signup, login }

enum NativeLaunchPersonalizationStorage {
    static let atmosphereKey = "bytspot_native_launch_atmosphere"
    static let vibeKey = "bytspot_native_launch_vibe"
    static let walkKey = "bytspot_native_launch_walk"
    static let crewKey = "bytspot_native_launch_crew"
    static let completedKey = "bytspot_native_launch_completed"

    static func token(for option: String) -> String {
        let normalized = option.lowercased()
        if normalized.contains("drinks") || normalized.contains("good drink") || normalized.contains("keep the night going") || normalized.contains("keep going") { return "drinks" }
        if normalized.contains("coffee") { return "coffee" }
        if normalized.contains("dinner") { return "food" }
        if normalized.contains("food") || normalized.contains("real meal") || normalized.contains("something to eat") { return "food" }
        if normalized.contains("fitness") { return "fitness" }
        // "Somewhere quiet" is the daytime way of asking to sit and work.
        if normalized.contains("work") || normalized.contains("somewhere quiet") { return "work" }
        if normalized.contains("event") || normalized.contains("happening") { return "events" }
        if normalized.contains("parking") || normalized.contains("arrival") { return normalized.contains("covered") ? "covered_parking" : "parking" }
        if normalized.contains("place to stay") { return "sleep" }
        if normalized.contains("sleep") { return "sleep" }
        if normalized.contains("stay nearby") || normalized.contains("comfortable stay") { return "sleep" }
        if normalized.contains("ride") { return "ride" }
        if normalized.contains("5 min") || normalized.contains("short walk") { return "close" }
        if normalized.contains("10 min") || normalized.contains("across town") { return "medium" }
        if normalized.contains("open to explore") || normalized.contains("hidden gem") || normalized.contains("somewhere new") { return "far" }
        if normalized.contains("closest") || normalized.contains("right nearby") { return "closest" }
        if normalized.contains("boutique") { return "boutique" }
        if normalized.contains("hotel") { return "hotel" }
        if normalized.contains("apartment") || normalized.contains("private suite") { return "apartment" }
        if normalized.contains("short stay") || normalized.contains("tonight only") { return "short_stay" }
        if normalized.contains("just me") || normalized.contains("solo") { return "solo" }
        if normalized.contains("date") || normalized.contains("two of us") { return "date_night" }
        if normalized.contains("group") { return "group" }
        if normalized.contains("price") || normalized.contains("value") { return "price" }
        if normalized.contains("rated") || normalized.contains("reviewed") { return "rated" }
        if normalized.contains("safest") || normalized.contains("comfortable arrival") || normalized.contains("most comfortable") { return "safe" }
        return normalized.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
    }
}

/// The optional "Make it yours" card on Home asks the three questions the
/// launch quiz used to ask, one at a time, and stores the same tokens under
/// the same keys so every consumer of the launch answers keeps working.
enum NativeHomeVibeCard {
    static let dismissedKey = "bytspot_native_home_vibe_card_dismissed"
    static let eyebrow = "MAKE IT YOURS"
    static let steps: [NativePersonalizationStep] = [.vibe, .walk, .crew]

    /// Keyed off the stored vibe and the dismissal, never the completed flag.
    /// "Not now" lasts until the next launch; `AppDelegate` clears it.
    static func isVisible(vibe: String, dismissed: Bool) -> Bool {
        !hasVibe(vibe) && !dismissed
    }

    static func hasVibe(_ vibe: String) -> Bool {
        !vibe.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func progressLabel(for step: NativePersonalizationStep) -> String { "\(step.index) of \(steps.count)" }

    static func storageKey(for step: NativePersonalizationStep) -> String {
        switch step {
        case .vibe: return NativeLaunchPersonalizationStorage.vibeKey
        case .walk: return NativeLaunchPersonalizationStorage.walkKey
        case .crew: return NativeLaunchPersonalizationStorage.crewKey
        }
    }

    /// Stores the answer and returns the next step, or nil after the last one,
    /// when the picks are marked ready.
    @discardableResult
    static func record(_ option: String, for step: NativePersonalizationStep, in defaults: UserDefaults = .standard) -> NativePersonalizationStep? {
        defaults.set(NativeLaunchPersonalizationStorage.token(for: option), forKey: storageKey(for: step))
        switch step {
        case .vibe: return .walk
        case .walk: return .crew
        case .crew:
            defaults.set(true, forKey: NativeLaunchPersonalizationStorage.completedKey)
            return nil
        }
    }
}

enum NativeAuthInputValidator {
    static func emailIsValid(_ email: String) -> Bool {
        email.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil
    }

    static func passwordIsValid(_ password: String, mode: NativeAuthMode) -> Bool {
        mode == .signup ? password.count >= NativeAuthLaunchContract.signupPasswordMinimum : !password.isEmpty
    }

    static func nameIsValid(_ name: String, mode: NativeAuthMode) -> Bool {
        mode == .login || name.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }

    static func canSubmit(mode: NativeAuthMode, name: String, email: String, password: String, loading: Bool = false) -> Bool {
        !loading && emailIsValid(email) && passwordIsValid(password, mode: mode) && nameIsValid(name, mode: mode)
    }

    static func submitValidationMessage(mode: NativeAuthMode) -> String {
        mode == .signup ? NativeAuthLaunchContract.signupSubmitValidationMessage : NativeAuthLaunchContract.loginSubmitValidationMessage
    }
}

private enum NativeAuthField: Hashable { case name, invite, email, password }

private enum NativeLaunchTheme {
    static let background = Color.black
    static let panel = Color(red: 15 / 255, green: 15 / 255, blue: 27 / 255).opacity(0.88)
    static let border = Color.white.opacity(0.13)
    static let title = Color.white
    static let body = Color.white.opacity(0.68)
    static let muted = Color.white.opacity(0.36)
    static let cyan = Color(red: 0, green: 191 / 255, blue: 1)
    static let purple = Color(red: 168 / 255, green: 85 / 255, blue: 247 / 255)
    static let pink = Color(red: 217 / 255, green: 70 / 255, blue: 239 / 255)
    static let magenta = Color(red: 1, green: 0, blue: 1)
    static let azure = Color(red: 32 / 255, green: 169 / 255, blue: 251 / 255)
    static let orange = Color(red: 1, green: 69 / 255, blue: 0)
    static let emerald = Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255)
    static let red400 = Color(red: 248 / 255, green: 113 / 255, blue: 113 / 255)
    static let purple400 = Color(red: 192 / 255, green: 132 / 255, blue: 252 / 255)
    static let cyan400 = Color(red: 34 / 255, green: 211 / 255, blue: 238 / 255)
    static let cyan500 = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
    static let card = Color(red: 13 / 255, green: 13 / 255, blue: 24 / 255).opacity(0.96)
    static let gradient = LinearGradient(colors: [purple, pink, cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let ctaGradient = LinearGradient(colors: [purple, Color(red: 117 / 255, green: 155 / 255, blue: 1), cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let brandGradient = LinearGradient(colors: [cyan, purple, magenta], startPoint: .leading, endPoint: .trailing)
    static let beforeGradient = LinearGradient(colors: [purple400, cyan400], startPoint: .leading, endPoint: .trailing)
    static let landingCTAGradient = LinearGradient(colors: [purple, cyan500], startPoint: .topLeading, endPoint: .bottomTrailing)
    /// The logo lockup is defined on near-black in BrandLogo.tsx, and the mark's
    /// own gradients are the only colours it is allowed to carry. Brand surfaces
    /// read these directly instead of the journey theme, whose accents change
    /// with intent and time of day.
    static let brandBackground = LinearGradient(colors: [Color.black, Color(hex: 0x140825), Color(hex: 0x020617)], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let brandGlowPalette: [Color] = [cyan, purple, magenta]
}

enum NativeJourneyAtmosphere: String, CaseIterable {
    case daylight, nightlight

    static var current: NativeJourneyAtmosphere {
        if let raw = ProcessInfo.processInfo.environment["BYT_NATIVE_ATMOSPHERE"]?.lowercased(), let value = Self(rawValue: raw) { return value }
        let hour = Calendar.current.component(.hour, from: Date())
        return (hour >= 6 && hour < 18) ? .daylight : .nightlight
    }

    static var storedOrCurrent: NativeJourneyAtmosphere {
        if let forced = ProcessInfo.processInfo.environment["BYT_NATIVE_ATMOSPHERE"]?.lowercased(), let value = Self(rawValue: forced) { return value }
        if let stored = UserDefaults.standard.string(forKey: NativeLaunchPersonalizationStorage.atmosphereKey), let value = Self(rawValue: stored) { return value }
        return .current
    }
}

struct NativeJourneyTheme {
    let atmosphere: NativeJourneyAtmosphere
    let intent: String
    let primary: Color
    let secondary: Color
    let tertiary: Color
    let background: LinearGradient
    let ctaGradient: LinearGradient
    let glassFill: [Color]
    let glowOpacity: Double

    static func current(intent: String = "") -> NativeJourneyTheme { resolve(atmosphere: .storedOrCurrent, intent: intent) }

    static func resolve(atmosphere: NativeJourneyAtmosphere, intent rawIntent: String) -> NativeJourneyTheme {
        let intent = rawIntent.isEmpty ? "brand" : rawIntent
        let accents = accentColors(for: intent)
        let base: [Color] = atmosphere == .daylight
            ? [Color(hex: 0x071827), Color(hex: 0x092F3E), Color.black]
            : [Color.black, Color(hex: 0x140825), Color(hex: 0x020617)]
        return NativeJourneyTheme(
            atmosphere: atmosphere,
            intent: intent,
            primary: accents.0,
            secondary: accents.1,
            tertiary: atmosphere == .daylight ? NativeLaunchTheme.emerald : NativeLaunchTheme.magenta,
            background: LinearGradient(colors: base, startPoint: .topLeading, endPoint: .bottomTrailing),
            ctaGradient: LinearGradient(colors: [accents.0, accents.1], startPoint: .topLeading, endPoint: .bottomTrailing),
            glassFill: atmosphere == .daylight ? [Color.white.opacity(0.06), Color(hex: 0x082F49).opacity(0.82), Color.black.opacity(0.58)] : [Color.white.opacity(0.035), NativeLaunchTheme.card.opacity(0.98), Color.black.opacity(0.72)],
            glowOpacity: atmosphere == .daylight ? 0.18 : 0.26
        )
    }

    static func accentColors(for intent: String) -> (Color, Color) {
        switch intent {
        case "food", "dining": return (NativeLaunchTheme.orange, NativeLaunchTheme.pink)
        case "drinks", "nightlife", "events": return (NativeLaunchTheme.purple, NativeLaunchTheme.magenta)
        case "parking", "covered_parking": return (NativeLaunchTheme.emerald, NativeLaunchTheme.cyan)
        case "ride": return (NativeLaunchTheme.orange, NativeLaunchTheme.cyan)
        case "sleep", "stay": return (NativeLaunchTheme.purple400, NativeLaunchTheme.cyan)
        case "coffee", "work": return (NativeLaunchTheme.cyan, NativeLaunchTheme.emerald)
        default: return (NativeLaunchTheme.cyan, NativeLaunchTheme.purple)
        }
    }
}

extension View {
    /// CSS-style transparent card: use for landing feature pills and inner rows.
    /// No iOS Material and no dark tint; it should read as transparent over the page.
    func nativeLaunchTransparentCard(radius: CGFloat, fillOpacity: Double = 0.05, borderOpacity: Double = 0.10) -> some View {
        self
            .background(Color.white.opacity(fillOpacity))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.white.opacity(borderOpacity), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// Dark material glass: use only for primary floating surfaces like quiz/auth sheets.
    func nativeLaunchGlass(radius: CGFloat, borderOpacity: Double = 0.14, shadow: Bool = true) -> some View {
        self
            .background(
                LinearGradient(
                    colors: [Color.white.opacity(0.035), NativeLaunchTheme.card.opacity(0.98), Color.black.opacity(0.72)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .background(.ultraThinMaterial)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.white.opacity(borderOpacity), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .shadow(color: shadow ? Color.black.opacity(0.34) : .clear, radius: shadow ? 22 : 0, x: 0, y: shadow ? 14 : 0)
    }
}

private extension Color {
    init(hex: Int, alpha: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

private struct NativeLaunchFlowView: View {
    @ObservedObject var sessionStore: BytspotSessionStore
    @ObservedObject var authCoordinator: NativeAuthCoordinator
    let onComplete: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(NativeLaunchPersonalizationStorage.vibeKey) private var selectedVibe = ""
    @AppStorage(NativeLaunchPersonalizationStorage.atmosphereKey) private var launchAtmosphere = ""
    @State private var stage = NativeAuthLaunchContract.requestedLaunchStage ?? .intro
    @State private var didScheduleAutorun = false

    var body: some View {
        Group {
            switch stage {
            case .intro:
                NativeIntroScreen(sessionStore: sessionStore, authCoordinator: authCoordinator, onComplete: onComplete, onGuest: completeAsGuest, onEmail: { advance(to: .auth) })
            case .auth:
                NativeAuthenticationScreen(mode: NativeAuthLaunchContract.requestedAuthMode, sessionStore: sessionStore, authCoordinator: authCoordinator, onComplete: onComplete, onBack: { advance(to: .intro) })
            }
        }
        .background(NativeJourneyTheme.current(intent: selectedVibe).background.ignoresSafeArea())
        .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.985)))
        .onAppear { captureLaunchAtmosphereIfNeeded(); scheduleAutorunIfNeeded() }
        .onChange(of: sessionStore.token ?? "") { _ in if sessionStore.hasSecureToken { onComplete() } }
    }

    private func advance(to next: NativeLaunchStage) {
        if reduceMotion { stage = next } else { withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) { stage = next } }
    }

    private func captureLaunchAtmosphereIfNeeded() {
        let resolved = NativeJourneyAtmosphere.current.rawValue
        if launchAtmosphere != resolved { launchAtmosphere = resolved }
    }

    private func completeAsGuest() {
        sessionStore.continueAsGuest()
        onComplete()
    }

    private func scheduleAutorunIfNeeded() {
        guard NativeAuthLaunchContract.autoRunsLaunchJourney, !didScheduleAutorun else { return }
        didScheduleAutorun = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { completeAsGuest() }
    }
}

private struct NativeLaunchSizing {
    let size: CGSize
    var compactHeight: Bool { size.height < 720 }
    var narrowWidth: Bool { size.width < 380 }
    var horizontalPadding: CGFloat { narrowWidth ? 18 : 24 }
    var landingMaxWidth: CGFloat { 393 }
    var cardPadding: CGFloat { compactHeight ? 22 : 28 }
    var sheetHorizontalInset: CGFloat { narrowWidth ? 14 : 18 }
    var sheetMaxHeightFraction: CGFloat { compactHeight ? 0.80 : 0.84 }
    var questionTitle: CGFloat { compactHeight ? 23 : 26 }
    var authTopPadding: CGFloat { compactHeight ? 14 : 24 }
    var ctaHeight: CGFloat { compactHeight ? 52 : 56 }
}

#if DEBUG
enum NativeLaunchQuizIntentSelfTests {
    /// Every answer the quiz can offer must resolve to an intent, across all
    /// three steps, all three times of day, and the sleep variants. The visible
    /// label is the storage key -- token(for:) matches substrings of it -- so a
    /// copy edit silently rewrites what an answer means, and an answer that
    /// resolves to nothing stores a token no consumer reads.
    ///
    /// Pinned as an explicit table rather than by detecting fallthrough: a label
    /// can legitimately equal its own token ("Work" -> "work"), so fallthrough is
    /// not observable by comparing the token against the filtered label.
    static let pinnedIntents: [String: String] = [
        "Dinner": "food", "A good drink": "drinks", "Something happening": "events", "Date night": "date_night",
        "Coffee": "coffee", "A real meal": "food", "Somewhere quiet": "work", "Easy parking": "parking",
        "Keep going": "drinks", "Something to eat": "food", "A place to stay": "sleep", "A ride home": "ride",
        "Right nearby": "closest", "A short walk": "close", "Across town": "medium", "Somewhere new": "far",
        "Just me": "solo", "Two of us": "date_night", "A group": "group", "Work": "work",
        "Full-service hotel": "hotel", "Boutique stay": "boutique", "Private suite": "apartment", "Tonight only": "short_stay",
        "Best value": "price", "Best reviewed": "rated", "Most comfortable": "safe",
    ]

    static func runIfRequested() {
        guard NativeMigrationConfig.isNativeRootEnabled else { return }
        var offered: Set<String> = []
        for step in [NativePersonalizationStep.vibe, .walk, .crew] {
            for context in [NativeLaunchQuizContext.day, .evening, .lateNight] {
                for intent in ["", "sleep"] {
                    offered.formUnion(step.options(context: context, selectedIntent: intent))
                }
            }
        }
        for option in offered {
            guard let expected = pinnedIntents[option] else {
                preconditionFailure("NativeLaunchQuizIntentSelfTests: offered answer \"\(option)\" has no pinned intent.")
            }
            precondition(NativeLaunchPersonalizationStorage.token(for: option) == expected, "NativeLaunchQuizIntentSelfTests: offered answer \"\(option)\" resolved to \(NativeLaunchPersonalizationStorage.token(for: option)) instead of \(expected).")
        }
        // The distance step must never offer an arrival answer: the resolver
        // reads "arrival" as parking, so the distance would be silently lost.
        for context in [NativeLaunchQuizContext.day, .evening, .lateNight] {
            precondition(NativePersonalizationStep.walk.options(context: context, selectedIntent: "").allSatisfy { NativeLaunchPersonalizationStorage.token(for: $0) != "parking" }, "NativeLaunchQuizIntentSelfTests: a distance option resolved to a parking intent.")
        }
    }
}

enum NativeJourneyThemeSelfTests {
    static func runIfRequested() {
        guard NativeMigrationConfig.isNativeRootEnabled else { return }
        precondition(NativeJourneyAtmosphere.allCases.map(\.rawValue) == ["daylight", "nightlight"], "NativeJourneyThemeSelfTests: atmosphere names drifted.")
        precondition(NativeJourneyTheme.resolve(atmosphere: .daylight, intent: "parking").intent == "parking", "NativeJourneyThemeSelfTests: intent should pass through resolver.")
        precondition(NativeJourneyTheme.resolve(atmosphere: .nightlight, intent: "").intent == "brand", "NativeJourneyThemeSelfTests: empty intent should resolve to brand.")
        precondition(NativeJourneyTheme.resolve(atmosphere: .daylight, intent: "parking").glowOpacity < NativeJourneyTheme.resolve(atmosphere: .nightlight, intent: "parking").glowOpacity, "NativeJourneyThemeSelfTests: nightlight should carry stronger glow.")
        // The logo lockup carries only the mark's own colours. The journey theme
        // is deliberately intent- and time-of-day dependent, so the splash must
        // not read from it: in daylight its tertiary is emerald and its accents
        // follow the stored intent, which put a green glow and an hour-dependent
        // wordmark gradient beside a fixed cyan/purple/magenta mark.
        precondition(NativeLaunchTheme.brandGlowPalette == [NativeLaunchTheme.cyan, NativeLaunchTheme.purple, NativeLaunchTheme.magenta], "NativeJourneyThemeSelfTests: brand palette drifted from the mark.")
        precondition(![NativeLaunchTheme.orange, NativeLaunchTheme.red400, NativeLaunchTheme.emerald].contains(where: NativeLaunchTheme.brandGlowPalette.contains), "NativeJourneyThemeSelfTests: an intent accent leaked into the brand palette.")
    }
}
#endif

/// One beat of the welcome: the words that light up and the bubbles that carry them.
enum NativeIntroStep: Int, CaseIterable {
    case nearby, plan, party

    struct Bubble: Equatable {
        let title: String
        let image: String
        /// Centre of the photo as a fraction of the bubble area.
        let x: CGFloat
        let y: CGFloat
    }

    var phrase: String {
        switch self {
        case .nearby: return "Find a spot nearby"
        case .plan: return "make a plan"
        case .party: return "throw a party"
        }
    }

    /// Kinds of night, never named places: this shows before location is known.
    var bubbles: [Bubble] {
        switch self {
        case .nearby: return [
            Bubble(title: "Restaurant", image: "HomeServices/lunch", x: 0.27, y: 0.18),
            Bubble(title: "Wine bar", image: "HomeServices/host-food-drink", x: 0.72, y: 0.42),
            Bubble(title: "Coffee", image: "HomeServices/morning-coffee", x: 0.30, y: 0.71),
        ]
        case .plan: return [
            Bubble(title: "Dinner", image: "HomeServices/dinner", x: 0.27, y: 0.18),
            Bubble(title: "Live show", image: "PlanRails/events", x: 0.73, y: 0.43),
            Bubble(title: "Late drinks", image: "HomeServices/plan-night", x: 0.29, y: 0.71),
        ]
        case .party: return [
            Bubble(title: "Birthday", image: "HomeServices/host-party", x: 0.72, y: 0.20),
            Bubble(title: "Dance night", image: "HomeServices/host-nightlife", x: 0.27, y: 0.41),
            Bubble(title: "Open mic", image: "HomeServices/host-music", x: 0.70, y: 0.70),
        ]
        }
    }

    var next: NativeIntroStep { NativeIntroStep(rawValue: rawValue + 1) ?? .nearby }

    static let seconds = 2.4
    static let line = "\(nearby.phrase), \(plan.phrase),\nor \(party.phrase)."

    static func bubbleDiameter(in size: CGSize) -> CGFloat {
        min(84, max(48, min(size.width * 0.20, size.height * 0.23)))
    }
}

/// The opening as a function of time: the mark glows into focus on a night sky,
/// holds, then the mark and the name travel up to the header as the colour comes in.
struct NativeIntroOpening: Equatable {
    static let duration = 2.7
    static let seenKey = "bytspot_native_intro_opening_seen"
    /// The moment the DEBUG splash capture holds on.
    static let heroMoment = 1.3

    var markOpacity = 1.0
    var markBlur = 0.0
    var markScale = 1.0
    var markTravel = 1.0
    var wordOpacity = 1.0
    var wordTravel = 1.0
    var night = 0.0
    var halo = 0.0
    var rings = [1.0, 1.0]
    var headline = 1.0
    var line = 1.0
    var actions = 1.0

    static let settled = NativeIntroOpening()

    static func at(_ time: Double) -> NativeIntroOpening {
        guard time < duration else { return settled }
        let focus = easeOut(progress(time, from: 0, to: 0.75))
        return NativeIntroOpening(
            markOpacity: focus,
            markBlur: 16 * (1 - focus),
            markScale: 0.5 + 0.5 * focus,
            markTravel: easeInOut(progress(time, from: 1.4, to: 2.35)),
            wordOpacity: easeOut(progress(time, from: 0.55, to: 1.1)),
            wordTravel: easeInOut(progress(time, from: 1.5, to: 2.45)),
            night: 1 - easeInOut(progress(time, from: 1.45, to: duration)),
            halo: easeOut(progress(time, from: 0, to: 0.7)) * (1 - easeInOut(progress(time, from: 1.45, to: 2.3))),
            rings: [0.42, 0.75].map { easeOut(progress(time, from: $0, to: $0 + 1.3)) },
            headline: easeOut(progress(time, from: 2.3, to: duration)),
            line: easeOut(progress(time, from: 2.4, to: duration)),
            actions: progress(time, from: 0, to: 0.45)
        )
    }

    static func shouldPlay(reduceMotion: Bool, defaults: UserDefaults = .standard) -> Bool {
        !reduceMotion && !defaults.bool(forKey: seenKey)
    }

    static var playsOnThisLaunch: Bool {
        if NativeAuthLaunchContract.freezesSplash { return true }
        return NativeAuthLaunchContract.requestedLaunchStage == nil && shouldPlay(reduceMotion: UIAccessibility.isReduceMotionEnabled)
    }

    private static func progress(_ time: Double, from start: Double, to end: Double) -> Double {
        min(1, max(0, (time - start) / (end - start)))
    }

    private static func easeOut(_ value: Double) -> Double { 1 - pow(1 - value, 3) }

    private static func easeInOut(_ value: Double) -> Double {
        value < 0.5 ? 4 * pow(value, 3) : 1 - pow(-2 * value + 2, 3) / 2
    }
}

private enum NativeIntroBrandPart: Hashable { case mark, word }

private struct NativeIntroBrandKey: PreferenceKey {
    static let defaultValue: [NativeIntroBrandPart: Anchor<CGRect>] = [:]
    static func reduce(value: inout [NativeIntroBrandPart: Anchor<CGRect>], nextValue: () -> [NativeIntroBrandPart: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct NativeIntroScreen: View {
    @ObservedObject var sessionStore: BytspotSessionStore
    @ObservedObject var authCoordinator: NativeAuthCoordinator
    let onComplete: () -> Void
    let onGuest: () -> Void
    let onEmail: () -> Void
    private enum SheetChoice { case google, email }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opening = NativeIntroOpening.playsOnThisLaunch
    /// Seconds into the opening. SwiftUI animates it, so only the views that take it redraw.
    @State private var clock = 0.0
    @State private var step: NativeIntroStep?
    @State private var showOtherWays = false
    @State private var sheetChoice: SheetChoice?
    @State private var error = ""
    @State private var didComplete = false

    var body: some View {
        GeometryReader { proxy in screen(size: proxy.size) }
        .background(sky)
        .accessibilityIdentifier("native-launch-intro")
        .task { await run() }
        .sheet(isPresented: $showOtherWays, onDismiss: finishSheetChoice) {
            NativeIntroOtherWaysSheet(onGoogle: { choose(.google) }, onEmail: { choose(.email) })
        }
        .nativeProviderLinkCover(authCoordinator: authCoordinator, sessionStore: sessionStore)
        .onChange(of: authCoordinator.status) { status in
            if case .signedIn = status { completeIfReady() }
            else if let message = status.launchAuthErrorMessage { error = message }
        }
        .onChange(of: sessionStore.token ?? "") { _ in completeIfReady() }
    }

    private func screen(size: CGSize) -> some View {
        let width = min(size.width, 430)
        let brand = min(width * 0.062, size.height * 0.031)
        return VStack(spacing: 0) {
            header(size: brand)
                .opacity(opening ? 0 : 1)
            NativeLaunchHeadline(size: min(width * 0.088, size.height * 0.048))
                .padding(.top, size.height * 0.022)
                .modifier(NativeIntroReveal(clock: clock, part: \.headline))
            phrases
                .font(.system(size: min(width * 0.045, size.height * 0.0235), weight: .medium))
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding(.top, size.height * 0.012)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.5), value: step)
                .modifier(NativeIntroReveal(clock: clock, part: \.line))
                .accessibilityLabel(NativeIntroStep.line.replacingOccurrences(of: "\n", with: " "))
            NativeIntroBubbleField(step: step)
                .padding(.vertical, size.height * 0.01)
            actions(height: min(58, max(48, size.height * 0.068)))
                .modifier(NativeIntroReveal(clock: clock, part: \.actions, rise: 0))
        }
        .padding(.top, size.height * 0.02)
        .frame(width: width, height: size.height)
        .overlayPreferenceValue(NativeIntroBrandKey.self) { anchors in
            GeometryReader { proxy in
                if opening, let mark = anchors[.mark], let word = anchors[.word] {
                    NativeIntroFlyingBrand(clock: clock, mark: proxy[mark], word: proxy[word], size: proxy.size, wordSize: brand)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .background { if opening { NativeIntroNight(clock: clock).ignoresSafeArea() } }
        .contentShape(Rectangle())
        .onTapGesture { settle() }
    }

    private func header(size: CGFloat) -> some View {
        HStack(spacing: size * 0.3) {
            BytspotMark(size: size * 1.7)
                .anchorPreference(key: NativeIntroBrandKey.self, value: .bounds) { [.mark: $0] }
            Text("Bytspot")
                .font(.system(size: size, weight: .bold))
                .foregroundColor(.white)
                .anchorPreference(key: NativeIntroBrandKey.self, value: .bounds) { [.word: $0] }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bytspot")
    }

    private var phrases: Text {
        func lit(_ item: NativeIntroStep) -> Text {
            Text(item.phrase).foregroundColor(reduceMotion || step == item ? .white : NativeIntroPalette.quiet)
        }
        func plain(_ text: String) -> Text { Text(text).foregroundColor(NativeIntroPalette.quiet) }
        return lit(.nearby) + plain(", ") + lit(.plan) + plain(",\nor ") + lit(.party) + plain(".")
    }

    private func actions(height: CGFloat) -> some View {
        let connecting = authCoordinator.isAuthenticating(.apple)
        return VStack(spacing: 10) {
            if !error.isEmpty { NativeLaunchAuthErrorText(message: error) }
            Button(action: { nativeAuthImpactLight(); onGuest() }) {
                NativeIntroPill(title: "Look around", trailingIcon: "arrow.right", height: height, foreground: .white, fill: NativeIntroPalette.look)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Bytspot Home without an account. You can sign in anytime.")
            .accessibilityIdentifier("native-launch-guest")
            Button(action: { signIn(.apple) }) {
                NativeIntroPill(title: connecting ? "Connecting…" : "Continue with Apple", icon: "apple.logo", height: height, foreground: .black, fill: NativeIntroPalette.light)
            }
            .buttonStyle(.plain)
            .disabled(connecting)
            .accessibilityIdentifier("native-launch-apple")
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button(action: { nativeAuthImpactLight(); settle(); showOtherWays = true }) { smallLabel(authCoordinator.isAuthenticating(.google) ? "Connecting…" : "Other ways to sign in") }
                        .buttonStyle(.plain)
                        .accessibilityHint("Google, email, or an invite code.")
                        .accessibilityIdentifier("native-launch-other-ways")
                    Text("·").accessibilityHidden(true)
                    Link(destination: NativeAuthLaunchContract.termsURL) { smallLabel("Terms") }
                    Text("·").accessibilityHidden(true)
                    Link(destination: NativeAuthLaunchContract.privacyURL) { smallLabel("Privacy") }
                }
                Text(NativeAuthLaunchContract.agreementLine).font(.system(size: 11)).opacity(0.75)
            }
            .foregroundColor(NativeIntroPalette.quiet)
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 8)
    }

    private func smallLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .medium)).foregroundColor(NativeIntroPalette.quiet).frame(minHeight: 44).contentShape(Rectangle())
    }

    private var sky: some View {
        ZStack {
            NativeDeepSpaceGround().environment(\.colorScheme, .dark)
            RadialGradient(colors: [NativeLaunchTheme.purple.opacity(0.34), .clear], center: UnitPoint(x: 0.54, y: 0.46), startRadius: 0, endRadius: 330)
                .ignoresSafeArea()
        }
    }

    /// Plays the opening once the screen is up, then moves the bubbles on.
    @MainActor private func run() async {
        if NativeAuthLaunchContract.freezesSplash {
            clock = NativeIntroOpening.heroMoment
            return
        }
        if opening {
            UserDefaults.standard.set(true, forKey: NativeIntroOpening.seenKey)
            withAnimation(.linear(duration: NativeIntroOpening.duration)) { clock = NativeIntroOpening.duration }
            try? await Task.sleep(nanoseconds: UInt64(NativeIntroOpening.duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
        }
        settle()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(NativeIntroStep.seconds * 1_000_000_000))
            if !Task.isCancelled, !reduceMotion, !showOtherWays, let current = step { step = current.next }
        }
    }

    /// Ends the opening, early if someone taps. Past `duration` so it also cuts an animation still running.
    private func settle() {
        guard step == nil, !NativeAuthLaunchContract.freezesSplash else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            clock = NativeIntroOpening.duration + 1
            opening = false
        }
        step = .nearby
    }

    private func choose(_ choice: SheetChoice) { sheetChoice = choice; showOtherWays = false }

    /// Google's own page and the email screen can only open once the sheet is gone.
    private func finishSheetChoice() {
        let choice = sheetChoice
        sheetChoice = nil
        switch choice {
        case .google: signIn(.google)
        case .email: onEmail()
        case nil: break
        }
    }

    private func signIn(_ provider: NativeAuthProvider) { error = ""; nativeAuthImpactLight(); settle(); authCoordinator.handle(.signIn(provider), sessionStore: sessionStore) }
    private func completeIfReady() { guard !didComplete, sessionStore.isAuthenticated else { return }; didComplete = true; onComplete() }
}

private struct NativeIntroReveal: AnimatableModifier {
    var clock: Double
    let part: KeyPath<NativeIntroOpening, Double>
    var rise: CGFloat = 16
    var animatableData: Double { get { clock } set { clock = newValue } }

    func body(content: Content) -> some View {
        let shown = NativeIntroOpening.at(clock)[keyPath: part]
        content.opacity(shown).offset(y: rise * CGFloat(1 - shown))
    }
}

/// Near-black over the usual sky, with the same stars on top so they stay put as it lifts.
private struct NativeIntroNight: View, Animatable {
    var clock: Double
    var animatableData: Double { get { clock } set { clock = newValue } }

    var body: some View {
        let frame = NativeIntroOpening.at(clock)
        ZStack {
            RadialGradient(colors: [Color(hex: 0x0B0B24), Color(hex: 0x04040D)], center: UnitPoint(x: 0.5, y: 0.38), startRadius: 0, endRadius: 520)
            Canvas { context, size in NativeDeepSpaceGround.draw(in: context, size: size, time: 0, twinkling: false) }
                .opacity(frame.markOpacity)
        }
        .opacity(frame.night)
    }
}

/// The large mark and name, travelling from the middle of the sky to the header.
private struct NativeIntroFlyingBrand: View, Animatable {
    var clock: Double
    let mark: CGRect
    let word: CGRect
    let size: CGSize
    let wordSize: CGFloat
    var animatableData: Double { get { clock } set { clock = newValue } }

    var body: some View {
        let frame = NativeIntroOpening.at(clock)
        let heroMark = min(size.width * 0.52, size.height * 0.28, 250)
        let heroWord = min(wordSize * 2.1, 52)
        let centre = CGPoint(x: size.width / 2, y: size.height * 0.35)
        let below = CGPoint(x: size.width / 2, y: centre.y + heroMark * 0.5 + heroWord * 0.45)
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [NativeLaunchTheme.cyan.opacity(0.40), NativeLaunchTheme.purple.opacity(0.28), .clear], center: .center, startRadius: 0, endRadius: heroMark * 0.95))
                .frame(width: heroMark * 1.9, height: heroMark * 1.9)
                .opacity(frame.halo)
                .position(centre)
            ForEach(frame.rings.indices, id: \.self) { index in
                Circle()
                    .stroke(NativeLaunchTheme.cyan400.opacity(0.7), lineWidth: 1.5)
                    .frame(width: heroMark * 0.8, height: heroMark * 0.8)
                    .scaleEffect(0.7 + 1.6 * frame.rings[index])
                    .opacity(frame.rings[index] == 0 ? 0 : 1 - frame.rings[index])
                    .position(centre)
            }
            BytspotMark(size: heroMark)
                .blur(radius: frame.markBlur)
                .scaleEffect(CGFloat(frame.markScale) * mix(1, mark.width / heroMark, frame.markTravel))
                .opacity(frame.markOpacity)
                .position(mix(centre, CGPoint(x: mark.midX, y: mark.midY), frame.markTravel))
            Text("Bytspot")
                .font(.system(size: heroWord, weight: .bold))
                .foregroundColor(.white)
                .fixedSize()
                .scaleEffect(mix(1, wordSize / heroWord, frame.wordTravel))
                .opacity(frame.wordOpacity)
                .offset(y: 14 * (1 - frame.wordOpacity))
                .position(mix(below, CGPoint(x: word.midX, y: word.midY), frame.wordTravel))
        }
    }

    private func mix(_ from: CGFloat, _ to: CGFloat, _ amount: Double) -> CGFloat { from + (to - from) * CGFloat(amount) }
    private func mix(_ from: CGPoint, _ to: CGPoint, _ amount: Double) -> CGPoint { CGPoint(x: mix(from.x, to.x, amount), y: mix(from.y, to.y, amount)) }
}

private enum NativeIntroPalette {
    static let quiet = Color(hex: 0xB9BFE6)
    static let look = LinearGradient(colors: [Color(hex: 0x7C3AED), Color(hex: 0x4F5DF0), Color(hex: 0x0B7FA8)], startPoint: .leading, endPoint: .trailing)
    static let light = LinearGradient(colors: [Color(hex: 0xEBF8FF), .white, Color(hex: 0xF4EEFF)], startPoint: .leading, endPoint: .trailing)
}

private struct NativeIntroPill: View {
    let title: String
    var icon: String?
    var trailingIcon: String?
    let height: CGFloat
    let foreground: Color
    let fill: LinearGradient

    var body: some View {
        HStack(spacing: 9) {
            if let icon { Image(systemName: icon).accessibilityHidden(true) }
            Text(title)
            if let trailingIcon { Image(systemName: trailingIcon).accessibilityHidden(true) }
        }
        .font(.system(size: 17, weight: .semibold))
        .foregroundColor(foreground)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(fill)
        .clipShape(Capsule())
        .contentShape(Capsule())
    }
}

private struct NativeIntroBubbleField: View {
    let step: NativeIntroStep?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || step == nil)) { timeline in
            GeometryReader { proxy in
                // An error message can squeeze this area; no bubbles beats overlapping ones.
                if proxy.size.height >= 150 {
                    let time = reduceMotion ? nil : timeline.date.timeIntervalSinceReferenceDate
                    let stops = NativeIntroStep.plan.bubbles.indices.map { centre(.plan, $0, in: proxy.size, time: time) }
                    ZStack {
                        route(through: stops)
                            .stroke(NativeIntroPalette.quiet, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [2, 7]))
                            .opacity(step == .plan ? 1 : 0)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.5), value: step)
                        ForEach(NativeIntroStep.allCases, id: \.rawValue) { item in
                            ForEach(item.bubbles.indices, id: \.self) { index in
                                NativeIntroBubbleView(bubble: item.bubbles[index], diameter: NativeIntroStep.bubbleDiameter(in: proxy.size))
                                    .scaleEffect(step == item ? 1 : 0.6)
                                    .offset(y: step == item ? 0 : 30)
                                    .opacity(step == item ? 1 : 0)
                                    .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.82).delay(step == item ? Double(index) * 0.13 : 0), value: step)
                                    .position(centre(item, index, in: proxy.size, time: time))
                            }
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func centre(_ item: NativeIntroStep, _ index: Int, in size: CGSize, time: TimeInterval?) -> CGPoint {
        let bubble = item.bubbles[index]
        var point = CGPoint(x: bubble.x * size.width, y: bubble.y * size.height)
        if let time {
            let phase = time * 0.8 + Double(item.rawValue * 3 + index) * 2.1
            point.x += CGFloat(4 * sin(phase))
            point.y += CGFloat(4 * cos(phase * 0.9))
        }
        return point
    }

    private func route(through stops: [CGPoint]) -> Path {
        Path { path in
            path.move(to: stops[0])
            for (from, to) in zip(stops, stops.dropFirst()) {
                path.addCurve(to: to, control1: CGPoint(x: (from.x + to.x) / 2, y: from.y), control2: CGPoint(x: to.x, y: from.y))
            }
        }
    }
}

private struct NativeIntroBubbleView: View {
    let bubble: NativeIntroStep.Bubble
    let diameter: CGFloat

    var body: some View {
        Image(bubble.image)
            .resizable()
            .scaledToFill()
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())
            .overlay(Ellipse().fill(LinearGradient(colors: [.white.opacity(0.42), .clear], startPoint: .top, endPoint: .bottom)).frame(width: diameter * 0.76, height: diameter * 0.44).offset(y: -diameter * 0.22))
            .overlay(Circle().strokeBorder(AngularGradient(colors: [.white, NativeLaunchTheme.cyan400, NativeLaunchTheme.purple400, .white, NativeLaunchTheme.cyan400, .white], center: .center), lineWidth: max(1.5, diameter * 0.03)))
            .shadow(color: .black.opacity(0.35), radius: 10, y: 6)
            .overlay(alignment: .bottom) {
                Text(bubble.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.6), radius: 4)
                    .fixedSize()
                    .offset(y: 22)
            }
    }
}

private struct NativeIntroOtherWaysSheet: View {
    let onGoogle: () -> Void
    let onEmail: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if #available(iOS 16.0, *) {
            content.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        } else {
            content
        }
    }

    private var content: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                Text("Other ways to sign in").font(.system(size: 24, weight: .bold)).foregroundColor(.white).padding(.bottom, 8).accessibilityAddTraits(.isHeader)
                NativeSocialAuthButton(title: "Continue with Google", icon: "person.crop.circle.badge.plus", loading: false, action: onGoogle)
                Button(action: onEmail) {
                    Text("Continue with email").font(.system(size: 17, weight: .bold)).foregroundColor(.white).frame(maxWidth: .infinity).frame(minHeight: 48).nativeLaunchTransparentCard(radius: 10, fillOpacity: 0.10, borderOpacity: 0.28)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens sign up and log in with email and password.")
                .accessibilityIdentifier("native-launch-use-email")
                NativeLandingInviteCodeEntry()
                Button("Back") { dismiss() }.font(.system(size: 15, weight: .semibold)).foregroundColor(NativeIntroPalette.quiet).frame(minHeight: 44)
            }
            .frame(maxWidth: 393)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.top, 34)
        }
        .background(NativeLaunchTheme.brandBackground.ignoresSafeArea())
    }
}

/// "Have an invite code?" under the intro's other ways to sign in. The code is kept in
/// `NativePendingInviteCode` and sent with the next sign-up.
private struct NativeLandingInviteCodeEntry: View {
    @State private var expanded = NativePendingInviteCode.current() != nil
    @State private var code = NativePendingInviteCode.current() ?? ""
    @FocusState private var focused: Bool

    var body: some View {
        if expanded {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: "ticket.fill").font(.system(size: 14, weight: .bold)).foregroundColor(.white.opacity(0.42)).accessibilityHidden(true)
                    TextField("Invite code", text: $code)
                        .font(.system(size: 16, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                        .tint(NativeLaunchTheme.cyan)
                        .textInputAutocapitalization(.characters)
                        .disableAutocorrection(true)
                        .submitLabel(.done)
                        .focused($focused)
                        .accessibilityLabel("Invite code")
                        .accessibilityValue(code.isEmpty ? "Empty" : code.map(String.init).joined(separator: " "))
                        .accessibilityHint(message ?? "Six letters and numbers from the person who invited you.")
                        .accessibilityIdentifier("native-launch-invite-code-field")
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Color.white.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(isValid ? NativeLaunchTheme.emerald.opacity(0.45) : Color.white.opacity(0.16), lineWidth: 1.5))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                if let message {
                    Text(message)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(isValid ? NativeLaunchTheme.emerald : .orange.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("native-launch-invite-code-status")
                }
            }
            .onChange(of: code) { newValue in
                let limited = String(NativePendingInviteCode.normalized(newValue).prefix(NativePendingInviteCode.length))
                if limited != newValue { code = limited; return }
                NativePendingInviteCode.save(limited)
            }
            .onReceive(NotificationCenter.default.publisher(for: NativePendingInviteCode.capturedNotification)) { _ in showCaptured() }
        } else {
            Button(action: { nativeAuthImpactLight(); expanded = true; focused = true }) {
                Text("Have an invite code?").font(.system(size: 14, weight: .semibold)).foregroundColor(.white.opacity(0.62)).frame(maxWidth: .infinity).frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows a field for the invite code a friend sent you.")
            .accessibilityIdentifier("native-launch-invite-code-toggle")
            .onReceive(NotificationCenter.default.publisher(for: NativePendingInviteCode.capturedNotification)) { _ in showCaptured() }
        }
    }

    private func showCaptured() {
        guard let captured = NativePendingInviteCode.current() else { return }
        code = captured
        expanded = true
    }

    private var isValid: Bool { NativePendingInviteCode.isValid(code) }

    private var message: String? {
        if isValid { return "Code \(code) will be used when you sign up." }
        if code.count == NativePendingInviteCode.length { return "That doesn't look like an invite code." }
        return nil
    }
}

extension NativeAuthStatus {
    /// The message the launch surfaces show for a failed provider sign-in.
    var launchAuthErrorMessage: String? {
        switch self {
        case .failed(let message): return message
        case .requiresLegacyFallback(let provider): return "\(provider.title) isn't available right now. Use email or try again later."
        default: return nil
        }
    }
}

extension NativeAuthCoordinator {
    func isAuthenticating(_ provider: NativeAuthProvider) -> Bool {
        if case .authenticating(let active) = status { return active == provider }
        return false
    }
}

private struct NativeLaunchAuthErrorText: View {
    let message: String
    var body: some View { Text(message).font(.system(size: 13, weight: .bold)).foregroundColor(.red.opacity(0.92)).frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Color.red.opacity(0.16)).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).accessibilityLabel("Account error. \(message)") }
}

private extension View {
    /// "Add Apple or Google to an existing account by emailed code", shared by
    /// every surface that starts a provider sign-in.
    func nativeProviderLinkCover(authCoordinator: NativeAuthCoordinator, sessionStore: BytspotSessionStore) -> some View {
        fullScreenCover(item: Binding(get: { authCoordinator.pendingLink }, set: { if $0 == nil { authCoordinator.cancelLink() } })) { link in
            NativeProviderLinkCodeView(link: link, onSubmit: { code in await authCoordinator.confirmLink(code: code, sessionStore: sessionStore) }, onCancel: { authCoordinator.cancelLink() })
        }
    }
}

/// The bottom bar's centre needs the mark from another file. The canonical
/// drawing below stays private and unduplicated so the brand-mark geometry
/// gate keeps reading exactly one Swift surface; this only re-exports it.
struct BytspotMark: View {
    let size: CGFloat
    var showGlow: Bool = false

    var body: some View { NativeBytspotMark(size: size, showGlow: showGlow) }
}

/// The mark as a dot sphere: points distributed by the Fibonacci lattice and
/// projected orthographically, so the lattice reads as a globe rather than as a
/// grid of circles. Depth is carried by dot radius and opacity alone -- there is
/// no lighting model and nothing animates, because this draws at 38pt inside the
/// tab bar on every screen and a live sphere there costs frames for nothing.
struct BytspotDotGlobe: View {
    let size: CGFloat
    var dotCount: Int = 74
    /// Dot radius as a fraction of the globe radius. The bar centre needs a
    /// denser, fatter lattice than the standalone mark: at the default the
    /// lattice carries roughly a third of the ink of the solid glyphs beside
    /// it, which is what made it read as speckle rather than as a sphere.
    var dotScale: CGFloat = 0.105

    var body: some View {
        Canvas { context, canvasSize in
            let radius = min(canvasSize.width, canvasSize.height) / 2
            let centre = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let golden = Double.pi * (3.0 - 5.0.squareRoot())
            for index in 0..<dotCount {
                let y = 1.0 - (Double(index) / Double(dotCount - 1)) * 2.0
                let ringRadius = max(0, 1.0 - y * y).squareRoot()
                let theta = golden * Double(index)
                let x = cos(theta) * ringRadius
                let z = sin(theta) * ringRadius
                // Back hemisphere is dropped: overlapping far-side dots muddy the
                // silhouette at small sizes instead of suggesting volume.
                guard z >= 0 else { continue }
                let point = CGPoint(x: centre.x + CGFloat(x) * radius * 0.90,
                                    y: centre.y - CGFloat(y) * radius * 0.90)
                // Curvature has to come from screen-space distance to the limb,
                // not from the lattice phase: shading keyed to the spiral reads
                // as speckle that averages flat, which is what made this a
                // grille rather than a planet. Squaring the falloff darkens the
                // rim hard enough to be read as a silhouette at 38pt.
                let limb = min(1, hypot(x, y))
                let curve = max(0, 1 - limb * limb)
                // Cubed, not squared: at 38pt a gentle falloff only bit in the
                // outer fifth of the radius, so the disc measured flat across the
                // middle and read as a perforated puck.
                let depth = 0.06 + 0.94 * curve * curve.squareRoot()
                let dotRadius = radius * dotScale * (0.42 + 0.58 * curve)
                let rect = CGRect(x: point.x - dotRadius, y: point.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)
                // One achromatic mark. On a coloured ground white is the only
                // ink that stays the logo instead of joining the palette.
                context.fill(Path(ellipseIn: rect), with: .color(.white.opacity(0.28 + 0.72 * depth)))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct NativeBytspotMark: View {
    let size: CGFloat
    var showGlow: Bool = false
    private var outerRingGradient: LinearGradient {
        LinearGradient(colors: [NativeLaunchTheme.cyan, NativeLaunchTheme.cyan], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    private var middleRingGradient: LinearGradient {
        LinearGradient(colors: [NativeLaunchTheme.purple, NativeLaunchTheme.purple], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    private var hexFillGradient: LinearGradient {
        LinearGradient(colors: [NativeLaunchTheme.purple, NativeLaunchTheme.purple], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    private var hexBorderGradient: LinearGradient {
        LinearGradient(colors: [NativeLaunchTheme.azure, NativeLaunchTheme.azure], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    private var centerDotGradient: RadialGradient {
        RadialGradient(colors: [NativeLaunchTheme.cyan, Color(red: 0, green: 153 / 255, blue: 204 / 255)], center: .center, startRadius: 0, endRadius: size * 0.0665)
    }
    private var centerGlowGradient: RadialGradient {
        RadialGradient(colors: [NativeLaunchTheme.cyan.opacity(0.30), Color.clear], center: .center, startRadius: 0, endRadius: size * 0.10)
    }
    var body: some View {
        // Drawn natively to match BrandLogo.tsx (120pt viewBox). Flat rings and
        // a flat gem, as measured off the app icon: no purple midpoint in the
        // cyan ring, no magenta in the gem. The gem is 28x36 and rides 10 units
        // above the rings' centre, with the dot and glow at the gem's centre.
        // Previously: the
        // gem is 28x36 and rides 10 units above the rings' centre, with the dot
        // and glow at the gem's own centre.
        // Asset-catalog SVG rendering drops gradient fills in Release builds,
        // so the mark must not depend on the catalog image.
        ZStack {
            Circle().stroke(outerRingGradient, lineWidth: size * (3.0 / 120.0))
                .frame(width: size * (96.0 / 120.0), height: size * (96.0 / 120.0))
            Circle().stroke(middleRingGradient, lineWidth: size * (2.0 / 120.0))
                .frame(width: size * (76.0 / 120.0), height: size * (76.0 / 120.0))
                .opacity(0.4)
            Hexagon().fill(hexFillGradient)
                .frame(width: size * (28.0 / 120.0), height: size * (36.0 / 120.0))
                .opacity(0.95)
                .overlay(Hexagon().stroke(hexBorderGradient, lineWidth: size * (1.5 / 120.0)).opacity(0.8))
                .offset(y: -size * (10.0 / 120.0))
            Circle().fill(centerGlowGradient)
                .frame(width: size * (24.0 / 120.0), height: size * (24.0 / 120.0))
                .offset(y: -size * (10.0 / 120.0))
            Circle().fill(centerDotGradient)
                .frame(width: size * (16.0 / 120.0), height: size * (16.0 / 120.0))
                .offset(y: -size * (10.0 / 120.0))
        }
        .frame(width: size, height: size)
        .shadow(color: showGlow ? NativeLaunchTheme.cyan.opacity(0.40) : .clear, radius: showGlow ? size * 0.10 : 0)
        .shadow(color: showGlow ? NativeLaunchTheme.purple.opacity(0.30) : .clear, radius: showGlow ? size * 0.20 : 0)
        .accessibilityLabel("Bytspot logo")
    }
}

private struct Hexagon: Shape {
    func path(in rect: CGRect) -> Path {
        // Matches BrandLogo.tsx path: M60 32 L74 41 L74 59 L60 68 L46 59 L46 41 Z
        // Vertical-sided hexagon with vertices at (0.5w,0), (w,0.25h), (w,0.75h), (0.5w,h), (0,0.75h), (0,0.25h)
        let w = rect.width, h = rect.height
        let q = h * 0.25
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + w * 0.5, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + q))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - q))
        path.addLine(to: CGPoint(x: rect.minX + w * 0.5, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - q))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + q))
        path.closeSubpath()
        return path
    }
}

private struct NativeLaunchHeadline: View {
    let size: CGFloat
    private var font: Font { .system(size: size, weight: .bold) }
    private var goGradient: LinearGradient {
        LinearGradient(colors: [NativeLaunchTheme.purple400, NativeLaunchTheme.cyan400], startPoint: .leading, endPoint: .trailing)
    }
    var body: some View {
        HStack(spacing: 0) {
            Text("Know Before ").font(font).foregroundColor(.white)
            Text("You Go.").font(font).foregroundColor(.clear)
                .overlay(goGradient.mask(Text("You Go.").font(font)))
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Know Before You Go.")
    }
}

enum NativeLaunchQuizContext {
    case day, evening, lateNight

    static var current: NativeLaunchQuizContext {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour >= 22 || hour < 5 { return .lateNight }
        if hour >= 16 { return .evening }
        return .day
    }

    func line(for location: NativeLocationCoordinate) -> String {
        let area = NativeHomeRegionPresentation.isAtlanta(location) ? "near Midtown" : "near you"
        switch self {
        case .day: return "Daytime \(area) · coffee, food, quiet corners, and easy arrivals"
        case .evening: return "Evening \(area) · dinner, drinks, events, and easy arrivals"
        case .lateNight: return "Late night \(area) · keep going, get home, or land softly"
        }
    }
}

enum NativePersonalizationStep: Equatable {
    case vibe, walk, crew
    var index: Int { self == .vibe ? 1 : self == .walk ? 2 : 3 }

    func emoji(context: NativeLaunchQuizContext, selectedIntent: String) -> String {
        if self == .vibe { return context == .lateNight ? "🌙" : context == .day ? "☀️" : "✨" }
        if self == .walk { return Self.isSleepIntent(selectedIntent) ? "🛏️" : "🗺️" }
        return Self.isSleepIntent(selectedIntent) ? "🔒" : "👥"
    }

    func question(context: NativeLaunchQuizContext, selectedIntent: String) -> String {
        switch self {
        case .vibe:
            return context == .lateNight ? "What would make tonight easier?" : context == .day ? "What would make the next hour easier?" : NativeAuthLaunchContract.vibeQuestion
        case .walk:
            return Self.isSleepIntent(selectedIntent) ? "What kind of landing feels right?" : NativeAuthLaunchContract.walkQuestion
        case .crew:
            return Self.isSleepIntent(selectedIntent) ? "What should feel effortless?" : NativeAuthLaunchContract.crewQuestion
        }
    }

    func contextLine(context: NativeLaunchQuizContext, location: NativeLocationCoordinate) -> String? { self == .vibe ? context.line(for: location) : nil }

    func options(context: NativeLaunchQuizContext, selectedIntent: String) -> [String] {
        switch self {
        case .vibe:
            switch context {
            case .day: return ["Coffee", "A real meal", "Somewhere quiet", "Easy parking"]
            case .evening: return NativeAuthLaunchContract.vibeOptions
            case .lateNight: return ["Keep going", "Something to eat", "A place to stay", "A ride home"]
            }
        case .walk:
            return Self.isSleepIntent(selectedIntent) ? ["Full-service hotel", "Boutique stay", "Private suite", "Tonight only"] : NativeAuthLaunchContract.walkOptions
        case .crew:
            return Self.isSleepIntent(selectedIntent) ? ["Right nearby", "Best value", "Best reviewed", "Most comfortable"] : NativeAuthLaunchContract.crewOptions
        }
    }

    static func isSleepIntent(_ token: String) -> Bool { token == "sleep" || token == "stay" }
}

@MainActor enum NativeEmailAuthSessionPersistence {
    static func persist(_ response: NativeAuthResponse, in sessionStore: BytspotSessionStore) -> Bool {
        let token = response.token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let userID = response.user?.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty, !userID.isEmpty else {
            NativeSignedInIdentity.clear()
            sessionStore.signOut()
            return false
        }
        guard sessionStore.updateSession(token: token, userID: userID, refreshToken: response.refreshToken) else { return false }
        NativeSignedInIdentity.store(displayName: response.user?.name)
        NativeSignedInIdentity.recordRestoration(response.deletionCancelled == true, userID: userID)
        NativePendingInviteCode.clear()
        NativeEmailVerificationState.shared.record(emailVerified: response.emailVerified, userID: userID)
        return true
    }
}

struct NativeAuthenticationScreen: View {
    let mode: NativeAuthMode
    @ObservedObject var sessionStore: BytspotSessionStore
    @ObservedObject var authCoordinator: NativeAuthCoordinator
    let onComplete: () -> Void
    let onBack: () -> Void
    @State private var currentMode: NativeAuthMode
    @State private var name = ""
    @State private var inviteCode = NativePendingInviteCode.current() ?? ""
    @State private var email = ""
    @State private var password = ""
    @State private var loading = false
    @State private var error = ""
    @State private var showRecovery = false
    @State private var showEmailCode = false
    @State private var didCompleteAuth = false
    @State private var touchedFields = Set<NativeAuthField>()
    @AppStorage(NativeLaunchPersonalizationStorage.vibeKey) private var launchIntent = ""
    @FocusState private var focusedField: NativeAuthField?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(mode: NativeAuthMode, sessionStore: BytspotSessionStore, authCoordinator: NativeAuthCoordinator, onComplete: @escaping () -> Void, onBack: @escaping () -> Void) {
        self.mode = mode; self.sessionStore = sessionStore; self.authCoordinator = authCoordinator; self.onComplete = onComplete; self.onBack = onBack; _currentMode = State(initialValue: mode)
    }

    var body: some View {
        GeometryReader { proxy in
            let sizing = NativeLaunchSizing(size: proxy.size)
            let theme = NativeJourneyTheme.current(intent: launchIntent)
            ScrollView(showsIndicators: false) {
                VStack(spacing: sizing.compactHeight ? 15 : 18) {
                    HStack { Button(action: onBack) { Image(systemName: "chevron.left").font(.system(size: 16, weight: .black)).foregroundColor(.white).frame(width: 42, height: 42).background(NativeLaunchTheme.panel).clipShape(Circle()) }.buttonStyle(.plain).accessibilityLabel("Back").accessibilityHint("Returns to the welcome screen."); Spacer() }
                    VStack(spacing: 10) { Text("👋").font(.system(size: sizing.compactHeight ? 28 : 34)).frame(width: sizing.compactHeight ? 56 : 64, height: sizing.compactHeight ? 56 : 64).background(theme.ctaGradient).clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)).accessibilityHidden(true); Text("Welcome to Bytspot").font(.system(size: dynamicTypeSize.isAccessibilitySize ? 28 : sizing.compactHeight ? 30 : 34, weight: .black)).foregroundColor(.white).multilineTextAlignment(.center); Text(currentMode == .signup ? "Create your account to save spots, preferences, and reservations." : "Sign in to continue with your picks.").font(.system(size: 15, weight: .semibold)).foregroundColor(NativeLaunchTheme.body).multilineTextAlignment(.center) }
                    .accessibilityElement(children: .combine)
                authModeToggle
                NativeSocialAuthButton(title: "Continue with Apple", icon: "apple.logo", loading: loading || authCoordinator.isAuthenticating(.apple)) { signIn(.apple) }
                NativeSocialAuthButton(title: "Continue with Google", icon: "person.crop.circle.badge.plus", loading: loading || authCoordinator.isAuthenticating(.google)) { signIn(.google) }
                HStack { Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1); Text("or use email").font(.system(size: 12, weight: .bold)).foregroundColor(NativeLaunchTheme.muted); Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1) }.accessibilityHidden(true)
                VStack(spacing: 12) {
                    if currentMode == .signup {
                        NativeLaunchTextField(title: "Full name", icon: "person.fill", text: $name, focus: $focusedField, field: .name, submitLabel: .next, onSubmit: { advanceFocus(after: .name) })
                        if shouldShowNameValidation { validationCopy(NativeAuthLaunchContract.nameValidationMessage) }
                        NativeLaunchTextField(title: "Invite code (optional)", icon: "key.fill", text: $inviteCode, capitalization: .characters, focus: $focusedField, field: .invite, submitLabel: .next, onSubmit: { advanceFocus(after: .invite) })
                    }
                    NativeLaunchTextField(title: "Email address", icon: "envelope.fill", text: $email, keyboard: .emailAddress, capitalization: .never, focus: $focusedField, field: .email, submitLabel: .next, onSubmit: { advanceFocus(after: .email) })
                    if shouldShowEmailValidation { validationCopy(NativeAuthLaunchContract.emailValidationMessage) }
                    NativeLaunchSecureField(title: "Password", text: $password, focus: $focusedField, field: .password, submitLabel: .go, onSubmit: submitEmailAuth)
                    if shouldShowPasswordValidation { validationCopy(NativeAuthLaunchContract.signupPasswordValidationMessage) }
                    if currentMode == .login { Button("Forgot password?") { showRecovery = true }.font(.system(size: 13, weight: .bold)).foregroundColor(theme.primary).frame(maxWidth: .infinity, alignment: .trailing).accessibilityHint("Opens password recovery.") }
                    if !error.isEmpty { NativeLaunchAuthErrorText(message: error) }
                    Button(action: submitEmailAuth) { NativeLaunchCTA(title: loading ? "Connecting…" : currentMode == .signup ? "Create Account" : "Log In", color: theme.ctaGradient, foreground: .white, height: sizing.ctaHeight) }.buttonStyle(.plain).disabled(!canSubmit || loading).opacity(canSubmit ? 1 : 0.45).accessibilityHint(canSubmit ? "Submits the email authentication form." : "Complete the required fields to continue.")
                }
                Text("By continuing, you agree to our Terms of Service and Privacy Policy").font(.system(size: 11, weight: .semibold)).foregroundColor(NativeLaunchTheme.muted).multilineTextAlignment(.center)
                }
                .padding(sizing.cardPadding)
                .frame(maxWidth: sizing.landingMaxWidth)
                .nativeLaunchGlass(radius: 30, borderOpacity: 0.14)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, sizing.sheetHorizontalInset)
                .padding(.top, sizing.authTopPadding)
                .padding(.bottom, 42)
            }
        }
        .background(NativeJourneyTheme.current(intent: launchIntent).background.ignoresSafeArea())
        .accessibilityIdentifier("native-launch-auth")
        .sheet(isPresented: $showRecovery) {
            NativePasswordRecoverySheet(email: email, sessionStore: sessionStore, onSignedIn: { showRecovery = false; completeAuthIfReady() })
        }
        .fullScreenCover(isPresented: $showEmailCode) {
            NativeEmailCodeEntryView(email: email.trimmingCharacters(in: .whitespacesAndNewlines), sessionStore: sessionStore, laterTitle: "Do it later", onFinish: { showEmailCode = false; completeAuthIfReady() })
        }
        .nativeProviderLinkCover(authCoordinator: authCoordinator, sessionStore: sessionStore)
        .onAppear { focusedField = currentMode == .signup ? .name : .email }
        .onReceive(NotificationCenter.default.publisher(for: NativePendingInviteCode.capturedNotification)) { _ in inviteCode = NativePendingInviteCode.current() ?? inviteCode }
        .onChange(of: currentMode) { _ in error = ""; touchedFields.removeAll(); focusedField = currentMode == .signup ? .name : .email }
        .onChange(of: focusedField) { newValue in if let field = newValue { touchedFields.insert(field) } }
        .onChange(of: authCoordinator.status) { status in
            if case .signedIn = status { completeAuthIfReady() }
            else if let message = status.launchAuthErrorMessage { error = message }
        }
    }

    private var authModeToggle: some View { HStack(spacing: 4) { ForEach(NativeAuthMode.allCases, id: \.rawValue) { item in Button(action: { currentMode = item; error = "" }) { Text(item == .signup ? "Sign Up" : "Log In").font(.system(size: 15, weight: .black)).foregroundColor(currentMode == item ? .black : .white.opacity(0.62)).frame(maxWidth: .infinity).frame(height: 42).background(currentMode == item ? Color.white : Color.clear).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)) }.buttonStyle(.plain).accessibilityLabel(item == .signup ? "Sign Up" : "Log In").accessibilityValue(currentMode == item ? "Selected" : "Not selected") } }.padding(4).background(Color.white.opacity(0.10)).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)).accessibilityElement(children: .contain) }
    private var emailValid: Bool { NativeAuthInputValidator.emailIsValid(email) }
    private var canSubmit: Bool { NativeAuthInputValidator.canSubmit(mode: currentMode, name: name, email: email, password: password, loading: loading) }
    private var shouldShowNameValidation: Bool { currentMode == .signup && !name.isEmpty && !NativeAuthInputValidator.nameIsValid(name, mode: currentMode) }
    private var shouldShowEmailValidation: Bool { !email.isEmpty && !emailValid }
    private var shouldShowPasswordValidation: Bool { !password.isEmpty && !NativeAuthInputValidator.passwordIsValid(password, mode: currentMode) }
    private var api: NativeAuthDataAPI { NativeAuthDataAPI(client: BytspotAPIClient()) }
    private func signIn(_ provider: NativeAuthProvider) { error = ""; nativeAuthImpactLight(); authCoordinator.handle(.signIn(provider), sessionStore: sessionStore) }
    private func completeAuthIfReady() { guard !didCompleteAuth, sessionStore.isAuthenticated else { return }; didCompleteAuth = true; onComplete() }
    @ViewBuilder private func validationCopy(_ message: String) -> some View { Text(message).font(.system(size: 12, weight: .bold)).foregroundColor(.orange.opacity(0.92)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4).accessibilityLabel(message) }
    private func advanceFocus(after field: NativeAuthField) { touchedFields.insert(field); switch field { case .name: focusedField = .invite; case .invite: focusedField = .email; case .email: focusedField = .password; case .password: submitEmailAuth() } }
    private func submitEmailAuth() {
        guard canSubmit else { touchedFields.formUnion([.name, .email, .password]); error = NativeAuthInputValidator.submitValidationMessage(mode: currentMode); focusedField = firstInvalidField; nativeAuthImpactLight(); return }
        error = ""; focusedField = nil; nativeAuthImpactLight()
        loading = true; let selectedMode = currentMode
        Task {
            do {
                let response = selectedMode == .signup
                    ? try await api.signup(email: email, password: password, name: name, ref: inviteCode.isEmpty ? nil : inviteCode)
                    : try await api.login(email: email, password: password)
                await MainActor.run {
                    if NativeEmailAuthSessionPersistence.persist(response, in: sessionStore) {
                        if selectedMode == .signup && response.emailVerified == false { showEmailCode = true } else { completeAuthIfReady() }
                    } else {
                        error = "We couldn't save your sign-in. Please try again."
                    }
                    loading = false
                }
            } catch {
                let message = NativeAuthDataAPI.userMessage(for: error, mode: selectedMode)
                await MainActor.run { self.error = message; loading = false }
            }
        }
    }
    private var firstInvalidField: NativeAuthField { currentMode == .signup && !NativeAuthInputValidator.nameIsValid(name, mode: currentMode) ? .name : !emailValid ? .email : .password }
}

private struct NativeLaunchTextField: View {
    let title: String; let icon: String; @Binding var text: String; var keyboard: UIKeyboardType = .default; var capitalization: TextInputAutocapitalization = .sentences; var focus: FocusState<NativeAuthField?>.Binding? = nil; var field: NativeAuthField? = nil; var submitLabel: SubmitLabel = .next; var onSubmit: (() -> Void)? = nil
    var body: some View { HStack(spacing: 12) { Image(systemName: icon).foregroundColor(.white.opacity(0.42)).frame(width: 22).accessibilityHidden(true); TextField(title, text: $text).keyboardType(keyboard).textInputAutocapitalization(capitalization).disableAutocorrection(true).font(.system(size: 17, weight: .semibold)).foregroundColor(.white).tint(NativeLaunchTheme.cyan).submitLabel(submitLabel).onSubmit { onSubmit?() }.nativeAuthFocused(focus, equals: field) }.padding(.horizontal, 14).frame(minHeight: 52).background(Color.white.opacity(0.10)).overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(text.isEmpty ? Color.white.opacity(0.16) : NativeLaunchTheme.emerald.opacity(0.35), lineWidth: 1.5)).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)).accessibilityLabel(title) }
}

private struct NativeLaunchSecureField: View {
    let title: String; @Binding var text: String; var focus: FocusState<NativeAuthField?>.Binding? = nil; var field: NativeAuthField? = nil; var submitLabel: SubmitLabel = .go; var onSubmit: (() -> Void)? = nil
    var body: some View { HStack(spacing: 12) { Image(systemName: "lock.fill").foregroundColor(.white.opacity(0.42)).frame(width: 22).accessibilityHidden(true); SecureField(title, text: $text).font(.system(size: 17, weight: .semibold)).foregroundColor(.white).tint(NativeLaunchTheme.cyan).submitLabel(submitLabel).onSubmit { onSubmit?() }.nativeAuthFocused(focus, equals: field) }.padding(.horizontal, 14).frame(minHeight: 52).background(Color.white.opacity(0.10)).overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(text.isEmpty ? Color.white.opacity(0.16) : NativeLaunchTheme.emerald.opacity(0.35), lineWidth: 1.5)).clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)).accessibilityLabel(title) }
}

private struct NativeSocialAuthButton: View {
    let title: String; let icon: String; let loading: Bool; let action: () -> Void
    var body: some View { Button(action: action) { HStack(spacing: 10) { Image(systemName: icon).font(.system(size: 18, weight: .black)).accessibilityHidden(true); Text(loading ? "Connecting…" : title).font(.system(size: 17, weight: .black)) }.foregroundColor(.black).frame(maxWidth: .infinity).frame(minHeight: 48).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)).shadow(color: Color.black.opacity(0.24), radius: 12, x: 0, y: 8) }.buttonStyle(.plain).disabled(loading).accessibilityLabel(title).accessibilityValue(loading ? "Connecting" : "Ready").accessibilityHint("Sign in with this account. Email sign in is also available.") }
}

private extension View {
    @ViewBuilder func nativeAuthFocused(_ focus: FocusState<NativeAuthField?>.Binding?, equals field: NativeAuthField?) -> some View {
        if let focus, let field { self.focused(focus, equals: field) } else { self }
    }
}

private struct NativeLaunchCTA: View {
    let title: String; let color: LinearGradient; let foreground: Color; var height: CGFloat = 56; var cornerRadius: CGFloat = 16; var showArrow: Bool = false
    var body: some View { HStack(spacing: 8) { Text(title).font(.system(size: 17, weight: .bold)); if showArrow { Image(systemName: "arrow.right").font(.system(size: 20, weight: .semibold)) } }.foregroundColor(foreground).frame(maxWidth: .infinity).frame(height: height).background(color).clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)).shadow(color: NativeLaunchTheme.purple.opacity(0.25), radius: 18, x: 0, y: 12) }
}

/// Asks for the 6-digit code `auth.sendEmailCode` emails to a password account.
/// Sends the first code on appear. Leaving early is always allowed: browsing
/// never needs a confirmed email, only being found by friends does.
struct NativeEmailCodeEntryView: View {
    let email: String
    @ObservedObject var sessionStore: BytspotSessionStore
    let laterTitle: String
    let onFinish: () -> Void
    private let verification = NativeEmailVerificationState.shared
    @State private var code = ""
    @State private var challengeId: String?
    @State private var sending = false
    @State private var verifying = false
    @State private var message = ""
    @State private var resendAvailableAt = Date.distantPast
    @State private var didSendInitialCode = false
    @FocusState private var codeFocused: Bool

    init(email: String, sessionStore: BytspotSessionStore, laterTitle: String = "Not now", onFinish: @escaping () -> Void) {
        self.email = email; self.sessionStore = sessionStore; self.laterTitle = laterTitle; self.onFinish = onFinish
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Check your email").font(.system(size: 34, weight: .black)).foregroundColor(.white)
            Text(email.isEmpty ? "We sent a \(NativeEmailVerificationContract.codeLength)-digit code to your email." : "We sent a \(NativeEmailVerificationContract.codeLength)-digit code to \(email).")
                .font(.system(size: 15, weight: .semibold)).foregroundColor(NativeLaunchTheme.body)
            Text("Confirming it lets friends who have your email find you on Bytspot.")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeLaunchTheme.muted)
            TextField("Code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.system(size: 30, weight: .black, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundColor(.white)
                .tint(NativeLaunchTheme.cyan)
                .frame(minHeight: 60)
                .background(Color.white.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .focused($codeFocused)
                .accessibilityLabel("\(NativeEmailVerificationContract.codeLength)-digit code")
                .onChange(of: code) { newValue in
                    let cleaned = NativeEmailVerificationContract.sanitizedCode(newValue)
                    if cleaned != newValue { code = cleaned }
                    if cleaned.count == NativeEmailVerificationContract.codeLength { submit() }
                }
            if !message.isEmpty {
                Text(message).font(.system(size: 13, weight: .bold)).foregroundColor(.orange.opacity(0.92)).frame(maxWidth: .infinity, alignment: .leading).accessibilityLabel(message)
            }
            Button(action: submit) {
                NativeLaunchCTA(title: verifying ? "Checking…" : "Confirm Email", color: NativeLaunchTheme.gradient, foreground: .white)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .opacity(canSubmit ? 1 : 0.45)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let wait = max(0, Int(resendAvailableAt.timeIntervalSince(context.date).rounded(.up)))
                Button(action: sendCode) {
                    Text(sending ? "Sending…" : wait > 0 ? "Send a new code in \(wait)s" : "Send a new code")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(wait > 0 || sending ? NativeLaunchTheme.muted : NativeLaunchTheme.cyan)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .disabled(wait > 0 || sending || verifying)
            }
            Button(action: { nativeAuthImpactLight(); onFinish() }) {
                Text(laterTitle).font(.system(size: 14, weight: .bold)).foregroundColor(.white.opacity(0.62)).frame(maxWidth: .infinity).frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityHint("You can confirm your email later from Profile.")
            Spacer()
        }
        .padding(24)
        .background(NativeLaunchTheme.background.ignoresSafeArea())
        .accessibilityIdentifier("native-email-code-entry")
        .onAppear {
            codeFocused = true
            guard !didSendInitialCode else { return }
            didSendInitialCode = true
            sendCode()
        }
    }

    private var canSubmit: Bool { challengeId != nil && code.count == NativeEmailVerificationContract.codeLength && !verifying }
    private var api: NativeAuthDataAPI { NativeAuthDataAPI(client: BytspotAPIClient(tokenProvider: { sessionStore.canAttachBearerToken ? sessionStore.token : nil })) }

    private func sendCode() {
        guard !sending else { return }
        sending = true; message = ""
        Task {
            do {
                let response = try await api.sendEmailCode()
                await MainActor.run {
                    sending = false
                    if response.alreadyVerified { finishVerified(); return }
                    challengeId = response.challengeId
                    code = ""
                    resendAvailableAt = Date().addingTimeInterval(TimeInterval(response.resendInSecs ?? NativeEmailVerificationContract.defaultResendSecs))
                }
            } catch {
                let text = NativeAuthDataAPI.emailCodeMessage(for: error)
                await MainActor.run { sending = false; message = text }
            }
        }
    }

    private func submit() {
        guard canSubmit, let challengeId else { return }
        verifying = true; message = ""; codeFocused = false
        let entered = code
        Task {
            do {
                _ = try await api.verifyEmail(challengeId: challengeId, code: entered)
                await MainActor.run { verifying = false; finishVerified() }
            } catch {
                let text = NativeAuthDataAPI.emailCodeMessage(for: error)
                await MainActor.run { verifying = false; message = text; code = ""; codeFocused = true }
            }
        }
    }

    private func finishVerified() {
        verification.clear()
        nativeAuthImpactLight()
        onFinish()
    }
}

/// Asks for the code a provider sign-in emailed to the account that already
/// owns the email. Entering it adds Apple or Google to that account and signs
/// in. A new code comes from signing in with the provider again.
struct NativeProviderLinkCodeView: View {
    let link: NativeProviderLinkChallenge
    let onSubmit: (String) async -> String?
    let onCancel: () -> Void
    @State private var code = ""
    @State private var verifying = false
    @State private var message = ""
    @FocusState private var codeFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Check your email").font(.system(size: 34, weight: .black)).foregroundColor(.white)
            Text("You already have a Bytspot account. We sent a \(NativeEmailVerificationContract.codeLength)-digit code to \(link.maskedEmail). Enter it to add \(link.provider.shortName) sign-in to that account.")
                .font(.system(size: 15, weight: .semibold)).foregroundColor(NativeLaunchTheme.body)
            TextField("Code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.system(size: 30, weight: .black, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundColor(.white)
                .tint(NativeLaunchTheme.cyan)
                .frame(minHeight: 60)
                .background(Color.white.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .focused($codeFocused)
                .accessibilityLabel("\(NativeEmailVerificationContract.codeLength)-digit code")
                .onChange(of: code) { newValue in
                    let cleaned = NativeEmailVerificationContract.sanitizedCode(newValue)
                    if cleaned != newValue { code = cleaned }
                    if cleaned.count == NativeEmailVerificationContract.codeLength { submit() }
                }
            if !message.isEmpty {
                Text(message).font(.system(size: 13, weight: .bold)).foregroundColor(.orange.opacity(0.92)).frame(maxWidth: .infinity, alignment: .leading).accessibilityLabel(message)
            }
            Button(action: submit) {
                NativeLaunchCTA(title: verifying ? "Checking…" : "Add \(link.provider.shortName) Sign-In", color: NativeLaunchTheme.gradient, foreground: .white)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .opacity(canSubmit ? 1 : 0.45)
            Text("No code? Close this and continue with \(link.provider.shortName) again to get a new one.")
                .font(.system(size: 13, weight: .semibold)).foregroundColor(NativeLaunchTheme.muted)
            Button(action: { nativeAuthImpactLight(); onCancel() }) {
                Text("Cancel").font(.system(size: 14, weight: .bold)).foregroundColor(.white.opacity(0.62)).frame(maxWidth: .infinity).frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(24)
        .background(NativeLaunchTheme.background.ignoresSafeArea())
        .accessibilityIdentifier("native-provider-link-code")
        .onAppear { codeFocused = true }
    }

    private var canSubmit: Bool { code.count == NativeEmailVerificationContract.codeLength && !verifying }

    private func submit() {
        guard canSubmit else { return }
        verifying = true; message = ""; codeFocused = false
        let entered = code
        Task {
            let failure = await onSubmit(entered)
            await MainActor.run {
                verifying = false
                if let failure { message = failure; code = ""; codeFocused = true } else { nativeAuthImpactLight() }
            }
        }
    }
}

/// "Forgot password": `auth.requestPasswordReset` emails a 6-digit code, and
/// `auth.resetPassword` trades it and a new password for a signed-in session.
/// The server answers the same whether or not the email has an account, so
/// this screen never says which. An Apple or Google account uses it to add
/// email sign-in, which is how Profile offers "Set a password".
struct NativePasswordRecoverySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var email: String
    @ObservedObject var sessionStore: BytspotSessionStore
    let title: String
    let backTitle: String
    let onSignedIn: () -> Void
    @State private var challengeId: String?
    @State private var code = ""
    @State private var newPassword = ""
    @State private var sending = false
    @State private var resetting = false
    @State private var message = ""
    @State private var resendAvailableAt = Date.distantPast

    init(email: String, sessionStore: BytspotSessionStore, title: String = "Forgot your password?", backTitle: String = "Back to login", onSignedIn: @escaping () -> Void) {
        _email = State(initialValue: email.trimmingCharacters(in: .whitespacesAndNewlines)); self.sessionStore = sessionStore; self.title = title; self.backTitle = backTitle; self.onSignedIn = onSignedIn
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                Button(action: { dismiss() }) { Label(backTitle, systemImage: "chevron.left").font(.system(size: 14, weight: .bold)).foregroundColor(.white.opacity(0.72)) }.buttonStyle(.plain)
                Text(title).font(.system(size: 34, weight: .black)).foregroundColor(.white)
                if challengeId == nil { emailStep } else { codeStep }
                if !message.isEmpty {
                    Text(message).font(.system(size: 13, weight: .bold)).foregroundColor(.orange.opacity(0.92)).frame(maxWidth: .infinity, alignment: .leading).accessibilityLabel(message)
                }
            }
            .padding(24)
        }
        .background(NativeLaunchTheme.background.ignoresSafeArea())
        .accessibilityIdentifier("native-launch-password-recovery")
    }

    private var emailStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Enter your email. If it has a Bytspot account, we'll send a \(NativeEmailVerificationContract.codeLength)-digit code to set a new password.").font(.system(size: 15, weight: .semibold)).foregroundColor(NativeLaunchTheme.body)
            NativeLaunchTextField(title: "Email address", icon: "envelope.fill", text: $email, keyboard: .emailAddress, capitalization: .never, submitLabel: .send, onSubmit: sendCode)
            Button(action: sendCode) { NativeLaunchCTA(title: sending ? "Sending…" : "Send Code", color: NativeLaunchTheme.gradient, foreground: .white) }
                .buttonStyle(.plain).disabled(!canSend).opacity(canSend ? 1 : 0.45)
        }
    }

    private var codeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("If \(email) has a Bytspot account, a code is on its way. Enter it with a new password.").font(.system(size: 15, weight: .semibold)).foregroundColor(NativeLaunchTheme.body)
            TextField("Code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.system(size: 30, weight: .black, design: .monospaced))
                .multilineTextAlignment(.center)
                .foregroundColor(.white)
                .tint(NativeLaunchTheme.cyan)
                .frame(minHeight: 60)
                .background(Color.white.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityLabel("\(NativeEmailVerificationContract.codeLength)-digit code")
                .onChange(of: code) { newValue in
                    let cleaned = NativeEmailVerificationContract.sanitizedCode(newValue)
                    if cleaned != newValue { code = cleaned }
                }
            NativeLaunchSecureField(title: "New password", text: $newPassword, submitLabel: .go, onSubmit: resetPassword)
            if !newPassword.isEmpty && !newPasswordValid {
                Text("Use at least \(NativeEmailVerificationContract.newPasswordMinimum) characters.").font(.system(size: 12, weight: .bold)).foregroundColor(.orange.opacity(0.92))
            }
            Button(action: resetPassword) { NativeLaunchCTA(title: resetting ? "Resetting…" : "Reset Password", color: NativeLaunchTheme.gradient, foreground: .white) }
                .buttonStyle(.plain).disabled(!canReset).opacity(canReset ? 1 : 0.45)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let wait = max(0, Int(resendAvailableAt.timeIntervalSince(context.date).rounded(.up)))
                Button(action: sendCode) {
                    Text(sending ? "Sending…" : wait > 0 ? "Send a new code in \(wait)s" : "Send a new code")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(wait > 0 || sending ? NativeLaunchTheme.muted : NativeLaunchTheme.cyan)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                .disabled(wait > 0 || sending || resetting)
            }
            Button(action: { challengeId = nil; code = ""; message = "" }) {
                Text("Use a different email").font(.system(size: 14, weight: .bold)).foregroundColor(.white.opacity(0.62)).frame(maxWidth: .infinity).frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        }
    }

    private var newPasswordValid: Bool { newPassword.count >= NativeEmailVerificationContract.newPasswordMinimum }
    private var canSend: Bool { NativeAuthInputValidator.emailIsValid(email) && !sending }
    private var canReset: Bool { challengeId != nil && code.count == NativeEmailVerificationContract.codeLength && newPasswordValid && !resetting }
    private var api: NativeAuthDataAPI { NativeAuthDataAPI(client: BytspotAPIClient()) }

    private func sendCode() {
        guard canSend else { return }
        nativeAuthImpactLight()
        sending = true; message = ""
        let address = email
        Task {
            do {
                let response = try await api.requestPasswordReset(email: address)
                await MainActor.run {
                    sending = false
                    challengeId = response.challengeId
                    code = ""
                    resendAvailableAt = Date().addingTimeInterval(TimeInterval(response.resendInSecs ?? NativeEmailVerificationContract.defaultResendSecs))
                }
            } catch {
                let text = NativeAuthDataAPI.emailCodeMessage(for: error)
                await MainActor.run { sending = false; message = text }
            }
        }
    }

    private func resetPassword() {
        guard canReset, let challengeId else { return }
        nativeAuthImpactLight()
        resetting = true; message = ""
        let entered = code, password = newPassword
        Task {
            do {
                let response = try await api.resetPassword(challengeId: challengeId, code: entered, newPassword: password)
                await MainActor.run {
                    resetting = false
                    if NativeEmailAuthSessionPersistence.persist(response, in: sessionStore) {
                        onSignedIn()
                    } else {
                        message = "Your password was reset, but we couldn't save your sign-in. Log in with your new password."
                    }
                }
            } catch {
                let text = NativeAuthDataAPI.emailCodeMessage(for: error, fallback: "We couldn't reset your password. Please try again.")
                await MainActor.run { resetting = false; message = text; code = "" }
            }
        }
    }
}

private func nativeAuthImpactLight() {
    #if os(iOS)
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    #endif
}
