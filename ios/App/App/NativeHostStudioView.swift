import SwiftUI
import UIKit
import PhotosUI

struct NativePartyPassPresentation {
    private(set) var party: NativePublishedParty?
    var message = ""

    var isPartyPassVisible: Bool { party != nil }

    mutating func completePublish(with party: NativePublishedParty) {
        self.party = party
        message = ""
    }

    mutating func completeArrivalLookupFailure() {
        guard party != nil else { return }
        message = ""
    }
}

/// The disclosure step can write the door, so the rule for when that write is
/// attributed lives here as pure state rather than inside the view, where it
/// could only be checked by eye.
enum NativeHostDoorAttribution {
    /// Who last wrote the door. Two booleans could disagree; one owner cannot.
    enum Owner: String, Equatable { case host, disclosure, type }

    struct State: Equatable {
        var accessMode: NativePartyAccessMode
        var owner: Owner
    }

    /// Only `afterApproval` can move the door, and only a move it actually made
    /// is attributed. A host already on Private Approval is left alone.
    static func applyDisclosure(_ disclosure: NativePartyLocationDisclosure, to state: State) -> State {
        guard disclosure == .afterApproval else {
            // The disclosure step gives back only a door it took.
            return state.owner == .disclosure ? State(accessMode: state.accessMode, owner: .host) : state
        }
        guard state.accessMode != .privateApproval else { return state }
        return State(accessMode: .privateApproval, owner: .disclosure)
    }

    /// A door the host picked is theirs, so it is never attributed elsewhere.
    static func applyHostChoice(_ mode: NativePartyAccessMode) -> State {
        State(accessMode: mode, owner: .host)
    }

    /// A type can also move the door, because an approval-only type has exactly
    /// one legal door. A door the type took is handed back as soon as the host
    /// switches to a type that allows public formats — otherwise the House party
    /// lock follows them into Nightlife and Ticket/RSVP stay unreachable. A door
    /// the host or the disclosure step owns is never moved.
    static func applyType(allowedDoors: [NativePartyAccessMode], openingDoor: NativePartyAccessMode, to state: State) -> State {
        guard allowedDoors.contains(state.accessMode) else {
            return State(accessMode: openingDoor, owner: .type)
        }
        guard state.owner == .type, allowedDoors.count > 1 else { return state }
        return State(accessMode: openingDoor, owner: .type)
    }

    /// The note explains a choice the host did not make. It must not appear over
    /// a Private Approval door the host selected themselves.
    static func showsAttribution(_ state: State) -> Bool {
        state.owner == .disclosure && state.accessMode == .privateApproval
    }
}

@MainActor
enum NativePartySharePresentation {
    static func activityController(for items: [Any], presenter: UIViewController) -> UIActivityViewController {
        let activityController = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = activityController.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = presenter.view.bounds
            popover.permittedArrowDirections = []
        }
        return activityController
    }

    static func activityController(for url: URL, presenter: UIViewController) -> UIActivityViewController {
        activityController(for: [url], presenter: presenter)
    }

    /// Host Studio lives inside presented sheets, so presenting the share
    /// sheet from the window's root fails silently ("already presenting").
    /// Walk to the topmost presented controller and present from there.
    static func topPresenter() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return nil }
        var top = root
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    static func share(_ items: [Any]) -> Bool {
        guard let presenter = topPresenter() else { return false }
        presenter.present(activityController(for: items, presenter: presenter), animated: true)
        return true
    }
}

/// Presentation names change without changing the draft's four-stage flow.
/// Navigation never owns (or resets) any of the host's form state.
enum NativeHostStudioStep: Int, CaseIterable {
    case spark, build, door, invite

    var title: String {
        switch self {
        case .spark: return "Edition"
        case .build: return "Details"
        case .door: return "Access"
        case .invite: return "Review"
        }
    }

    var previous: Self { Self(rawValue: rawValue - 1) ?? .spark }
    var next: Self { Self(rawValue: rawValue + 1) ?? .invite }
    var primaryTitle: String { self == .invite ? "Publish party" : "Continue to \(next.title)" }

    func validationMessage(title: String, venue: String, draftMessage: String?, identityMessage: String?) -> String? {
        if self == .build && (title.trimmingCharacters(in: .whitespacesAndNewlines).count < 3 || venue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            return "Add a title and venue before setting the door."
        }
        if self == .door { return draftMessage }
        if self == .invite { return identityMessage }
        return nil
    }
}

enum NativeHostStudioPresentation {
    /// This printer has an additional required text field; its format remains
    /// optional, but its title must stay alongside the always-visible essentials.
    static func requiresReleaseTitle(for templateID: NativePartyTemplateID) -> Bool {
        templateID == .releaseParty
    }

    /// A coordinate belongs to a place the host picked, not to whatever text is
    /// in the field. Once the name is edited away from the picked place the
    /// coordinate is no longer about this venue, so it is dropped rather than
    /// shipped alongside a name it does not describe. Trailing whitespace and
    /// capitalisation are not edits.
    static func retainedVenueCoordinate(typed: String, pickedName: String?, picked: NativeLocationCoordinate?) -> NativeLocationCoordinate? {
        guard let pickedName, let picked else { return nil }
        let left = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = pickedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, left.compare(right, options: .caseInsensitive) == .orderedSame else { return nil }
        return picked
    }

    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .interpolatingSpring(mass: 0.8, stiffness: 320, damping: 30, initialVelocity: 0)
    }
}

struct NativeHostStudioView: View {
    private typealias Step = NativeHostStudioStep

    /// Host Studio is reached two ways: presented over another surface, where
    /// it owns a way back, and as the Host tab, where the bar is the way out
    /// and a back control would dismiss nothing.
    enum Presentation { case cover, tab }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var sessionStore: BytspotSessionStore
    let circles: [NativeSocialCircle]
    let membershipTier: BytspotTier
    var presentation: Presentation = .cover
    /// A Host card on Home opens the Edition step on its category.
    var handoff: NativeHostHandoff? = nil
    var consumeHandoff: () -> Void = {}

    @State private var step: Step = Self.previewInitialStep
    @State private var expandedSections: Set<String> = []
    @State private var taxonomy = NativeHostTaxonomySelection.default
    @State private var templateID: NativePartyTemplateID = NativeHostTaxonomySelection.default.type.printer
    @State private var title = ""
    // Pre-filled with the default so the host reads the exact words that will
    // publish, rather than discovering them on the invite afterwards. Clearing
    // the field publishes no subtitle at all.
    @State private var tagline = "One moment. Your people."
    @State private var startsAt = Self.defaultStart
    @State private var beatOffsets: [Int] = []
    @State private var hostSetsEnd = false
    @State private var endsAt = Self.defaultStart.addingTimeInterval(3 * 60 * 60)
    @State private var venueName = ""
    /// The place the host picked, and the name it carried. Kept together so an
    /// edit to the field can drop a coordinate that no longer describes it.
    @State private var pickedVenueName: String?
    @State private var pickedVenueCoordinate: NativeLocationCoordinate?
    @State private var venuePlaceSuggestions: [NativePlaceSearchResult] = []
    @State private var capacity = "\(NativeHostTaxonomySelection.recommendedCapacity)"
    @State private var accessMode: NativePartyAccessMode = .privateApproval
    @State private var showOnDiscoverChoice: Bool?
    @State private var musicDraft = NativePartyMusicDraft(defaultSetStart: Self.defaultStart)
    @State private var requiredTier: BytspotTier = .green
    @State private var ticketPrice = "25"
    @State private var requestNotesPerTicket = 0
    @State private var selectedCircleIDs: Set<String> = []
    @State private var teammateEmail = ""
    @State private var teammateRole: NativePartyHostRole = .cohost
    @State private var showingSessions = false
    @State private var showingLineup = false
    @State private var listeningFormat: NativeListeningPartyFormat = .listeningSession
    @State private var fanMeetupFormat: NativeFanMeetupFormat = .meetAndGreet
    @State private var releaseFormat: NativeReleaseFormat = .single
    @State private var releaseTitle = ""
    @State private var locationDisclosure: NativePartyLocationDisclosure = .public
    /// Who last wrote the door, so the door step can say why it changed. The
    /// opening door comes from the default House party type, not from the host,
    /// so it is released the moment they pick a public-capable type.
    @State private var doorOwner: NativeHostDoorAttribution.Owner = .type
    @State private var hostIdentity = NativeHostIdentity.empty
    @State private var loadedProfileDestinations = false
    /// True only after a successful profile fetch. A failed load must never
    /// persist an empty list over an existing profile.
    @State private var didLoadHostIdentity = false
    @State private var privateGuestPolicy: NativePrivatePartyGuestPolicy = .namedGuests
    @State private var isPublishing = false
    @State private var publishPresentation = NativePartyPassPresentation()
    @State private var publishTask: Task<Void, Never>?
    @State private var publishStage = "draft"
    @State private var idempotencyKey = UUID().uuidString.lowercased()
    @State private var coverMedia: NativePartyPendingImage?
    @State private var showCoverPicker = false
    @State private var showMotionPicker = false
    @State private var motionClip: NativeMotionClip?
    @State private var frameTime = 0.0
    @State private var cropPosition = 0.5
    @State private var preparingCover = false
    @State private var arrivalVenueCandidates: [NativePartyArrivalVenue] = []
    @State private var registeredVenues: [NativePartyArrivalVenue] = []
    /// The venue actually bound, from either the registered-catalog match or a
    /// place search, so the confirmation reads the same for both paths.
    @State private var boundArrivalVenue: NativePartyArrivalVenue?
    @State private var hostArrivalContext: NativePartyArrivalContext?
    @State private var arrivalPlaceQuery = ""
    @State private var arrivalPlaceResults: [NativePlaceSearchResult] = []
    @State private var isSearchingArrivalPlaces = false
    @State private var didSearchArrivalPlaces = false
    @State private var isLoadingArrivalVenues = false
    @State private var isBindingArrivalDestination = false
    @State private var showingPartyControl = false
    @State private var showingPayouts = false
    @State private var showingEmailConfirm = false

    private static var previewInitialStep: Step {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["BYT_NATIVE_PREVIEW_HOST_STEP"]?.lowercased(),
           let step = Step.allCases.first(where: { "\($0)" == raw }) { return step }
        #endif
        return .spark
    }

    private static var defaultStart: Date {
        Calendar.current.date(bySettingHour: 20, minute: 0, second: 0, of: Date().addingTimeInterval(86_400)) ?? Date().addingTimeInterval(86_400)
    }

    private var template: NativePartyTemplate {
        NativePartyTemplate.catalog.first { $0.id == templateID } ?? NativePartyTemplate.catalog[0]
    }

    private var displayTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? template.name : title }

    private var studioAnimation: Animation? { NativeHostStudioPresentation.animation(reduceMotion: reduceMotion) }
    private var choiceColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }

    var body: some View {
        ZStack {
            NativeDeepSpaceGround()
            VStack(spacing: 0) {
                header
                if let party = publishPresentation.party { partyPass(party) }
                else { studio }
            }
        }
        .foregroundColor(NativeTheme.textPrimary)
        .tint(NativeTheme.cyan)
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .task { await prefillHostIdentity() }
        .onAppear(perform: applyHandoff)
        .onChange(of: handoff) { _ in applyHandoff() }
        .accessibilityIdentifier("native-host-studio")
        .onChange(of: sessionStore.token ?? "") { _ in
            guard isPublishing else { return }
            publishTask?.cancel()
            isPublishing = false
            publishPresentation.message = NativePartyStudioError.sessionChanged.localizedDescription
        }
        .onDisappear { publishTask?.cancel() }
        .sheet(isPresented: $showCoverPicker) {
            NativePartyPhotoPicker(selectionLimit: 1) { images in setCoverImage(images.first) }
        }
        .sheet(isPresented: $showMotionPicker) {
            NativeMotionPicker { provider in
                showMotionPicker = false
                guard let provider else { return }
                preparingCover = true
                Task {
                    do {
                        let file = try await NativeMotionPicker.copyMovie(provider)
                        let clip = try await NativeMotionClip.prepare(file)
                        await selectFrame(clip, at: 0)
                    } catch {
                        publishPresentation.message = error.localizedDescription
                        preparingCover = false
                    }
                }
            }
        }
        .sheet(isPresented: $showingSessions) {
            if let party = publishPresentation.party { NativePartySessionAuthoringView(partyID: party.id).environmentObject(sessionStore) }
        }
        .sheet(isPresented: $showingLineup) {
            if let party = publishPresentation.party { NativePartyLineupHostSheet(partyID: party.id).environmentObject(sessionStore) }
        }
        .sheet(isPresented: $showingPartyControl) {
            if let party = publishPresentation.party { NativePartyControlView(partyID: party.id).environmentObject(sessionStore) }
        }
        .sheet(isPresented: $showingPayouts) {
            NativeHostPayoutsSheet().environmentObject(sessionStore)
        }
        .fullScreenCover(isPresented: $showingEmailConfirm) {
            NativeEmailCodeEntryView(email: "", sessionStore: sessionStore, laterTitle: "Not now", onFinish: finishEmailConfirm)
        }
    }

    private func finishEmailConfirm() {
        showingEmailConfirm = false
        if !NativeEmailVerificationState.shared.needsVerification(userID: sessionStore.authenticatedUserID),
           publishPresentation.message == NativePartyStudioError.emailConfirmationMessage {
            publishPresentation.message = ""
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Host Studio").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            if presentation == .cover {
                Button(action: { dismiss() }) {
                    Label("Close", systemImage: "xmark").font(.subheadline.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("native-host-studio-close")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var studio: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    progress.id("host-step-top")
                    stepContent
                }
                .padding(.horizontal, 16).padding(.vertical, 16)
            }
            .onChange(of: step) { _ in proxy.scrollTo("host-step-top", anchor: .top) }
        }
        // The shell reserves its own bar area. Inset this content, not the
        // window, so the footer sits above that bar and above the keyboard.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if !publishPresentation.message.isEmpty {
                    Text(publishPresentation.message).font(.footnote.weight(.semibold))
                        .foregroundColor(NativeTheme.orange)
                        .accessibilityIdentifier("native-host-studio-message")
                }
                if publishPresentation.message == NativeHostPayoutsContract.setupRequiredMessage {
                    Button("Set up payouts") { showingPayouts = true }
                        .font(.subheadline.weight(.bold)).foregroundColor(NativeTheme.cyan)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("native-host-studio-set-up-payouts")
                }
                navigationButtons
            }
            .padding(16).background(NativeHostStudioSurfaceFill())
        }
    }

    private var progress: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(Step.allCases, id: \.rawValue) { item in
                VStack(alignment: .leading, spacing: 8) {
                    Capsule().fill(item.rawValue <= step.rawValue ? NativeTheme.cyan : NativeTheme.surfaceStroke).frame(height: 4)
                    Text(item.title).font(.caption.weight(item == step ? .bold : .medium))
                        .foregroundColor(item == step ? NativeTheme.textPrimary : NativeTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(step.title), step \(step.rawValue + 1) of 4")
    }

    @ViewBuilder private var stepContent: some View {
        switch step {
        case .spark: sparkContent
        case .build: buildContent
        case .door: doorContent
        case .invite: inviteContent
        }
    }

    private var sparkContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            sectionHeading("Choose your edition", "Start with a category, then choose the type of gathering.")
            LazyVGrid(columns: choiceColumns, spacing: 8) {
                ForEach(NativeHostCategory.allCases) { category in
                    Button(action: { nativeImpactLight(); withAnimation(studioAnimation) { selectCategory(category) } }) {
                        NativeHostCategoryCard(category: category, selected: taxonomy.category == category)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(category.title)
                    .accessibilityValue(taxonomy.category == category ? "Selected" : "Not selected")
                    .accessibilityAddTraits(taxonomy.category == category ? .isSelected : [])
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Type").studioLabel()
                LazyVGrid(columns: choiceColumns, spacing: 8) {
                    ForEach(NativeHostType.types(in: taxonomy.category)) { type in
                        Button(action: { nativeImpactLight(); withAnimation(studioAnimation) { selectType(type) } }) {
                            Text(type.name).font(.subheadline.weight(.semibold))
                                .padding(8).frame(maxWidth: .infinity, minHeight: 44)
                                .studioSurface(selected: taxonomy.type.id == type.id)
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(taxonomy.type.id == type.id ? "Selected" : "Not selected")
                        .accessibilityAddTraits(taxonomy.type.id == type.id ? .isSelected : [])
                    }
                }
            }
            optionalSection("Format & age", icon: "slider.horizontal.3") {
                Text("Format · optional").studioLabel()
                taxonomyChipRow(titles: taxonomy.category.formats.map(\.title), selected: taxonomy.format?.title) { title in
                    let format = taxonomy.category.formats.first { $0.title == title }
                    taxonomy.format = taxonomy.format == format ? nil : format
                }
                Text("Age · optional").studioLabel()
                taxonomyChipRow(titles: NativeHostAgeRule.allCases.map(\.title), selected: taxonomy.age?.title) { title in
                    let age = NativeHostAgeRule.allCases.first { $0.title == title }
                    taxonomy.age = taxonomy.age == age ? nil : age
                }
            }
        }
    }

    private func tierOptionCard(_ tier: BytspotTier) -> some View {
        let selected = requiredTier == tier
        return Button(action: { nativeImpactLight(); requiredTier = tier }) {
            HStack(spacing: 8) {
                Text(tier.displayName).font(.subheadline.weight(.semibold))
                if selected { Image(systemName: "checkmark").foregroundColor(NativeTheme.cyan) }
            }
            .padding(8).frame(maxWidth: .infinity, minHeight: 44)
            .studioSurface(selected: selected)
        }
        .buttonStyle(.plain).accessibilityLabel("\(tier.displayName) tier")
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var buildContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            sectionHeading("Set the details", "Name your gathering and tell guests when and where.")
            VStack(alignment: .leading, spacing: 16) {
                Text("Essentials").studioLabel()
                field("Party title", text: $title, icon: "sparkles", prompt: "Give the night a name")
                VStack(alignment: .leading, spacing: 8) {
                    Text("Date & time").studioLabel()
                    DatePicker("Party date and time", selection: $startsAt, displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden().font(.body).frame(minHeight: 44)
                        .accessibilityLabel("Party date and time")
                }
                field("Party venue", text: $venueName, icon: "mappin.and.ellipse", prompt: "Venue or secret location")
                venuePlaceSuggestionList
                registeredVenueSuggestions
                locationDisclosureEditor
                // Release title is validated by the printer; never bury it in
                // an optional disclosure alongside the format controls.
                if NativeHostStudioPresentation.requiresReleaseTitle(for: templateID) {
                    field("Release title", text: $releaseTitle, icon: "music.note.list", prompt: "Single, album, mix, or video title")
                }
                // The subtitle is printed under the title on the invite and the
                // share page, so it is the host's own words or it is nothing.
                // Behind a collapsed disclosure it read as unchangeable: the
                // default shipped on every invite and the control was unfindable.
                field("Party subtitle", text: $tagline, icon: "quote.bubble.fill", prompt: "One moment. Your people.")
            }
            optionalSection("Cover", icon: "photo") {
                partyMediaEditor
            }
            optionalSection("Music", icon: "music.note") {
                NativePartyMusicEditor(draft: $musicDraft)
                    .onAppear { if !musicDraft.hasSetTime { musicDraft.setStartsAt = startsAt } }
                    .onChange(of: startsAt) { newValue in if !musicDraft.hasSetTime { musicDraft.setStartsAt = newValue } }
            }
            if templateID != .comedyNight && templateID != .premiere {
                optionalSection("Template options", icon: "slider.horizontal.3") { templateConfigurationEditor }
            }
            optionalSection("Run of show", icon: "clock") { runOfShowEditor }
            optionalSection("Host destinations", icon: "link") { officialDestinationsEditor }
        }
    }

    @ViewBuilder private var templateConfigurationEditor: some View {
        switch templateID {
        case .listeningParty:
            templatePicker("MUSIC FORMAT", selection: $listeningFormat, options: NativeListeningPartyFormat.allCases)
        case .fanMeetup:
            templatePicker("MEETUP FORMAT", selection: $fanMeetupFormat, options: NativeFanMeetupFormat.allCases)
        case .releaseParty:
            templatePicker("Release format", selection: $releaseFormat, options: NativeReleaseFormat.allCases)
        case .popUp:
            VStack(alignment: .leading, spacing: 8) {
                Text("Pop-up location").studioLabel()
                Text(locationDisclosure.recipientExplanation).font(.footnote).foregroundColor(NativeTheme.textSecondary)
            }
        case .privateParty:
            VStack(alignment: .leading, spacing: 8) {
                templatePicker("Guest list", selection: $privateGuestPolicy, options: NativePrivatePartyGuestPolicy.allCases)
                Text("Private Parties always use host approval. Named guest enforcement is introduced with the authorized guest action.").font(.footnote).foregroundColor(NativeTheme.textSecondary)
            }
        case .comedyNight, .premiere:
            EmptyView()
        }
    }

    private var locationDisclosureEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            templatePicker("Location on Party Pass", selection: $locationDisclosure, options: NativePartyLocationDisclosure.allCases)
            Text(locationDisclosure.recipientExplanation).font(.footnote).foregroundColor(NativeTheme.textSecondary)
        }
        .padding(16).studioSurface()
        // Selecting "After approval" moves the door to Private Approval because
        // only that mode has an approver. The write is recorded so the door step
        // can attribute it, rather than the host finding a choice they did not
        // make already selected.
        .onChange(of: locationDisclosure) { disclosure in
            let next = NativeHostDoorAttribution.applyDisclosure(
                disclosure,
                to: .init(accessMode: accessMode, owner: doorOwner),
            )
            accessMode = next.accessMode
            doorOwner = next.owner
        }
    }

    /// Editable Run of Show: each beat gets a wall-clock time picker on the
    /// existing party clock (offsets roll to the next day for all-day rooms),
    /// plus an optional host-set end. No second clock, no cron.
    private var runOfShowEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Times ride the party clock. A beat earlier than the start rolls to the next day.").font(.footnote).foregroundColor(NativeTheme.textSecondary)
            ForEach(Array(template.itinerary.enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(index + 1). \(item)").font(.subheadline.weight(.semibold))
                    DatePicker("", selection: beatTimeBinding(index), displayedComponents: [.hourAndMinute])
                        .labelsHidden().frame(minHeight: 44)
                        .accessibilityLabel("\(item) time")
                }
            }
            Toggle(isOn: $hostSetsEnd.animation(studioAnimation)) {
                Text("Set party end").studioLabel()
            }
            .tint(NativeTheme.cyan).frame(minHeight: 44)
            if hostSetsEnd {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Party ends").studioLabel()
                    DatePicker("Party ends", selection: $endsAt, in: startsAt.addingTimeInterval(15 * 60)..., displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden().font(.body).frame(minHeight: 44)
                        .accessibilityLabel("Party ends")
                }
            } else {
                Text("No end set: the party closes one hour after the last beat.").font(.footnote).foregroundColor(NativeTheme.textSecondary)
            }
        }
    }

    private func beatTimeBinding(_ index: Int) -> Binding<Date> {
        Binding(
            get: { NativeRunOfShowSchedule.beatDate(offsetMinutes: currentBeatOffsets[index], startsAt: startsAt) },
            set: { picked in
                var offsets = currentBeatOffsets
                offsets[index] = NativeRunOfShowSchedule.offsetMinutes(pickedTime: picked, startsAt: startsAt)
                beatOffsets = offsets
            }
        )
    }

    /// Falls back to the template's hourly cadence until the host edits a beat
    /// or the template (and its beat count) changes.
    private var currentBeatOffsets: [Int] {
        beatOffsets.count == template.itinerary.count ? beatOffsets : template.itinerary.indices.map { $0 * 60 }
    }

    /// Official Host identity editor. Horizontal pill scroll: tap adds a
    /// destination (selected state), tap again removes it. Added destinations
    /// list vertically below — reorder with arrows, star one as Primary ⭐.
    /// Socials take handles; Bytspot owns the routing. No URLs in public UI.
    private var officialDestinationsEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Official host destinations").studioLabel()
            Text("Saved to your host profile. Tap to add, tap again to remove. Guests see your verified host name — never a link.").font(.footnote).foregroundColor(NativeTheme.textSecondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(NativeHostDestinationKind.allCases) { kind in destinationPill(kind) }
                }
            }
            ForEach(Array(hostIdentity.destinations.enumerated()), id: \.element.id) { index, destination in
                destinationRow(index: index, destination: destination)
            }
        }.padding(16).studioSurface()
    }

    private func destinationPill(_ kind: NativeHostDestinationKind) -> some View {
        let isOn = hostIdentity.destinations.contains { $0.kind == kind }
        return Button(action: { toggleDestination(kind) }) {
            Label(kind.title, systemImage: kind.icon)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(NativeTheme.textPrimary)
                .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 44)
                .studioSurface(selected: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kind.title) destination")
        .accessibilityValue(isOn ? "Added" : "Not added")
        .accessibilityHint(isOn ? "Removes this destination." : "Adds this destination.")
    }

    @ViewBuilder private func destinationRow(index: Int, destination: NativeHostIdentityDestination) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            field(destination.kind.title, text: destinationValueBinding(destination.kind), icon: destination.kind.icon, prompt: destination.kind.fieldPrompt, keyboard: destination.kind.isSocial ? .default : .URL)
            HStack(spacing: 8) {
                Button(action: { setPrimary(destination.kind) }) {
                    Image(systemName: destination.primary ? "star.fill" : "star")
                        .foregroundColor(destination.primary ? NativeTheme.cyan : NativeTheme.textSecondary)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("\(destination.kind.title) primary")
                .accessibilityValue(destination.primary ? "Primary" : "Not primary")
                Spacer()
                Button(action: { moveDestination(destination.kind, by: -1) }) {
                    Image(systemName: "chevron.up").frame(minWidth: 44, minHeight: 44)
                }
                .disabled(index == 0).accessibilityLabel("Move \(destination.kind.title) up")
                Button(action: { moveDestination(destination.kind, by: 1) }) {
                    Image(systemName: "chevron.down").frame(minWidth: 44, minHeight: 44)
                }
                .disabled(index == hostIdentity.destinations.count - 1)
                .accessibilityLabel("Move \(destination.kind.title) down")
            }.font(.body.weight(.semibold)).buttonStyle(.plain)
        }
    }

    private func destinationValueBinding(_ kind: NativeHostDestinationKind) -> Binding<String> {
        Binding(
            get: { hostIdentity.destinations.first { $0.kind == kind }?.value ?? "" },
            set: { value in
                if let index = hostIdentity.destinations.firstIndex(where: { $0.kind == kind }) { hostIdentity.destinations[index].value = value }
            }
        )
    }

    private func toggleDestination(_ kind: NativeHostDestinationKind) {
        if let index = hostIdentity.destinations.firstIndex(where: { $0.kind == kind }) {
            hostIdentity.destinations.remove(at: index)
        } else {
            hostIdentity.destinations.append(NativeHostIdentityDestination(kind: kind, value: "", primary: false))
        }
    }

    private func setPrimary(_ kind: NativeHostDestinationKind) {
        for index in hostIdentity.destinations.indices {
            let isTarget = hostIdentity.destinations[index].kind == kind
            hostIdentity.destinations[index].primary = isTarget ? !hostIdentity.destinations[index].primary : false
        }
    }

    private func moveDestination(_ kind: NativeHostDestinationKind, by delta: Int) {
        guard let index = hostIdentity.destinations.firstIndex(where: { $0.kind == kind }) else { return }
        let target = index + delta
        guard hostIdentity.destinations.indices.contains(target) else { return }
        hostIdentity.destinations.swapAt(index, target)
    }

    private func prefillHostIdentity() async {
        guard !loadedProfileDestinations, sessionStore.canAttachBearerToken, let token = sessionStore.token else { return }
        loadedProfileDestinations = true
        guard let saved = try? await NativePartyStudioAPI(client: BytspotAPIClient(tokenProvider: { token })).loadHostIdentity() else { return }
        didLoadHostIdentity = true
        if hostIdentity == .empty { hostIdentity = saved }
    }

    private func templatePicker<T: CaseIterable & Identifiable & Hashable>(_ label: String, selection: Binding<T>, options: T.AllCases) -> some View where T.ID == String, T: RawRepresentable, T.RawValue == String {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).studioLabel()
            Picker(label, selection: selection) {
                ForEach(Array(options), id: \.id) { option in Text(templateOptionTitle(option)).tag(option) }
            }.pickerStyle(.menu).font(.body).frame(minHeight: 44)
        }
    }

    private func templateOptionTitle<T: RawRepresentable>(_ option: T) -> String where T.RawValue == String {
        switch option.rawValue {
        case "listening-session": return "Listen"
        case "dj-mix-premiere": return "DJ mix"
        case "live-performance": return "Live set"
        case "label-showcase": return "Label"
        case "meet-and-greet": return "Meet & greet"
        case "creator-conversation": return "Conversation"
        case "community-photo": return "Photo moment"
        case "after-approval": return "After approval"
        case "withheld": return "Withheld"
        case "named-guests": return "Named guests"
        case "named-guests-plus-one": return "Named + one"
        case "ep": return "EP"
        default: return option.rawValue.capitalized
        }
    }

    private var partyMediaEditor: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Cover").studioLabel()
            HStack(spacing: 12) {
                Button { showCoverPicker = true } label: { Label("Photo Cover", systemImage: "photo") }
                Button { showMotionPicker = true } label: { Label("Motion Cover", systemImage: "video") }
            }.buttonStyle(.bordered).disabled(preparingCover)
            if preparingCover { ProgressView("Preparing cover…") }
            Button(action: { if motionClip == nil { showCoverPicker = true } else { showMotionPicker = true } }) {
                ZStack {
                    if let coverMedia {
                        // Both layers report the size they scaled to, so they
                        // are pinned to the tile before they can widen the
                        // editor. The fill copy only covers the bars left by
                        // the fit, as the guest's hero does.
                        GeometryReader { proxy in
                            ZStack {
                                Image(uiImage: coverMedia.preview).resizable().scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                                    .blur(radius: 18, opaque: true)
                                    .overlay(Color.black.opacity(0.38))
                                Image(uiImage: coverMedia.preview).resizable().scaledToFit()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                            }
                        }
                    } else {
                        LinearGradient(colors: [NativeTheme.purple.opacity(0.7), NativeTheme.cyan.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        Label("Choose cover poster", systemImage: "photo.badge.plus").font(.headline).padding(16)
                    }
                }
                // The tile is the box a guest's hero draws: the cover's own
                // shape, clamped between 4:5 and 3:2.
                .frame(maxWidth: .infinity)
                .aspectRatio(NativePartyPendingImage.coverBoxAspectRatio(for: coverMedia?.preview.size ?? .zero), contentMode: .fit)
                .overlay { if let motionClip { NativeMotionCover(url: motionClip.url).allowsHitTesting(false) } }
                .clipped().clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(NativeTheme.surfaceStroke))
            }.buttonStyle(.plain).disabled(preparingCover).accessibilityLabel(coverMedia == nil ? "Choose cover poster" : "Change cover poster")
                .accessibilityIdentifier("native-host-studio-cover-tile")
            Text("Choose a photo or a 5–15 second video. Motion Covers loop silently until a guest turns on sound in details.")
                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
            if let coverMedia {
                HStack(spacing: 14) {
                    Image(uiImage: coverMedia.thumbnail(at: cropPosition)).resizable().frame(width: 88, height: 88)
                        .clipShape(RoundedRectangle(cornerRadius: 12)).accessibilityLabel("Thumbnail preview")
                    VStack(alignment: .leading) {
                        Text("Choose Thumbnail").font(.headline)
                        if let motionClip {
                            Slider(value: $frameTime, in: 0...motionClip.duration, onEditingChanged: { editing in
                                if !editing { Task { await selectFrame(motionClip, at: frameTime) } }
                            }).accessibilityLabel("Video frame")
                        }
                        if coverMedia.preview.size.width != coverMedia.preview.size.height {
                            Text("Adjust crop").font(.caption)
                            Slider(value: $cropPosition, in: 0...1).accessibilityLabel("Thumbnail crop")
                        }
                    }
                }.disabled(preparingCover)
            }
        }
    }

    private var doorContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeading("Choose guest access", availableDoors.count > 1 ? "Choose RSVP, a paid first drop, or host approval." : "\(taxonomy.type.name) has one door.")
            // A single-option list looks like a broken picker unless the rule
            // that produced it is stated.
            if availableDoors.count == 1, let reason = taxonomy.type.door.singleDoorExplanation {
                Label(reason, systemImage: "lock.fill")
                    .font(.footnote)
                    .foregroundColor(NativeTheme.textSecondary)
                    .padding(16).studioSurface()
                    .accessibilityIdentifier("native-host-studio-door-constrained")
            }
            ForEach(availableDoors) { mode in
                Button(action: {
                    let next = NativeHostDoorAttribution.applyHostChoice(mode)
                    accessMode = next.accessMode
                    doorOwner = next.owner
                }) {
                    HStack(spacing: 16) {
                        Image(systemName: mode == .paidTicket ? "ticket.fill" : mode == .privateApproval ? "lock.fill" : "person.badge.plus").foregroundColor(NativeTheme.cyan)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(mode.title).font(.headline)
                            Text(accessDetail(mode)).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: accessMode == mode ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(accessMode == mode ? NativeTheme.cyan : NativeTheme.textTertiary)
                    }
                    .frame(minHeight: 44).padding(16).studioSurface(selected: accessMode == mode)
                }
                .buttonStyle(.plain)
                .accessibilityValue(accessMode == mode ? "Selected" : "Not selected")
                .accessibilityAddTraits(accessMode == mode ? .isSelected : [])
            }
            if locationDisclosure == .afterApproval && accessMode != .privateApproval {
                Label("Location is set to \u{201C}After approval\u{201D} in Details. Only Private Approval can reveal it.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(NativeTheme.orange)
                    .padding(16).studioSurface()
                    .accessibilityIdentifier("native-host-studio-disclosure-conflict")
            } else if NativeHostDoorAttribution.showsAttribution(.init(accessMode: accessMode, owner: doorOwner)) {
                Label("Set to Private Approval because your location is revealed after approval. Change either one.", systemImage: "info.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(NativeTheme.cyan)
                    .padding(16).studioSurface()
                    .accessibilityIdentifier("native-host-studio-door-auto-set")
            }
            if accessMode == .privateApproval {
                NativeShowOnDiscoverToggle(isOn: Binding(get: { showOnDiscover }, set: { showOnDiscoverChoice = $0 }))
                    .padding(16).studioSurface()
                    .accessibilityIdentifier("native-host-studio-show-on-discover")
            }
            if accessMode == .paidTicket {
                field("First Drop price", text: $ticketPrice, icon: "dollarsign.circle.fill", prompt: "25", keyboard: .decimalPad)
                VStack(alignment: .leading, spacing: 8) {
                    Stepper(value: $requestNotesPerTicket, in: 0...NativePartyRequestsContract.maxPerTicket) {
                        Label(NativePartyRequestsContract.perTicketLabel(requestNotesPerTicket), systemImage: "music.quarternote.3")
                            .font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textPrimary)
                    }
                    Text("Ticket holders can send short notes to your DJ, MC or performer during the party. Nothing shows on screen until the performer or you accept it.")
                        .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                }
                .padding(16).studioSurface()
                .accessibilityIdentifier("native-host-studio-request-notes")
            }
            field("Capacity", text: $capacity, icon: "person.3.fill", prompt: "\(NativeHostTaxonomySelection.recommendedCapacity)", keyboard: .numberPad)
            VStack(alignment: .leading, spacing: 8) {
                Text("Minimum membership").studioLabel()
                LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] : Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach([BytspotTier.green, .platinum, .black], id: \.rawValue) { tier in tierOptionCard(tier) }
                }
            }
            .padding(16).studioSurface()
        }
    }

    private var inviteContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            sectionHeading("Review your party", "Check the details, choose your audience, then publish.")
            reviewSummary
            VStack(alignment: .leading, spacing: 16) {
                Label("Audience Circles", systemImage: "person.3.fill").font(.headline)
                Text("Optional. Choose the Circles you want to invite.").font(.footnote).foregroundColor(NativeTheme.textSecondary)
                if circles.isEmpty {
                    Text("No synced Circles yet. Your share link still works anywhere.").font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                } else { ForEach(circles) { circle in circleButton(circle) } }
            }.padding(16).studioSurface()
            optionalSection("Teammate · optional", icon: "person.badge.key.fill") {
                field("Co-host email", text: $teammateEmail, icon: "person.badge.key.fill", prompt: "name@email.com", keyboard: .emailAddress)
                Picker("Co-host role", selection: $teammateRole) {
                    ForEach([NativePartyHostRole.cohost, .door, .finance]) { role in Text(role.title).tag(role) }
                }.pickerStyle(.menu).frame(minHeight: 44)
                Text(roleSummary).font(.footnote).foregroundColor(NativeTheme.textSecondary)
            }
            Text("Adding a DJ or MC? Publish first, then tap DJ / MC lineup and pick them from your connections or paste their Bytspot ID. Paid sessions require an eligible seller account.")
                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
            Text("Publishing creates your Party Pass and share link.")
                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
        }
    }

    private var reviewSummary: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(displayTitle).font(.title3.weight(.bold))
            if !tagline.isEmpty { Text(tagline).font(.subheadline).foregroundColor(NativeTheme.textSecondary) }
            reviewRow("Edition", value: "\(taxonomy.category.title) · \(taxonomy.type.name)", icon: "square.grid.2x2")
            if let format = taxonomy.format { reviewRow("Format", value: format.title, icon: "tag") }
            if let age = taxonomy.age { reviewRow("Age", value: age.title, icon: "person") }
            reviewRow("When", value: startsAt.formatted(date: .abbreviated, time: .shortened), icon: "calendar")
            if hostSetsEnd { reviewRow("Ends", value: endsAt.formatted(date: .abbreviated, time: .shortened), icon: "clock") }
            reviewRow("Where", value: venueName, icon: "mappin.and.ellipse")
            Text(locationDisclosure.recipientExplanation).font(.footnote).foregroundColor(NativeTheme.textSecondary)
            reviewRow("Access", value: accessMode.title, icon: "ticket")
            reviewRow("Capacity", value: capacity, icon: "person.3")
            reviewRow("Membership", value: requiredTier.displayName, icon: "checkmark.shield")
            if accessMode == .paidTicket {
                reviewRow("First Drop price", value: "$\(ticketPrice)", icon: "dollarsign.circle")
                reviewRow("Lineup requests", value: NativePartyRequestsContract.perTicketLabel(requestNotesPerTicket), icon: "music.quarternote.3")
            }
            if templateID == .releaseParty { reviewRow("Release", value: releaseTitle, icon: "music.note.list") }
        }
        .padding(16).studioSurface()
        .accessibilityIdentifier("native-host-studio-review-summary")
    }

    private func reviewRow(_ label: String, value: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon).foregroundColor(NativeTheme.cyan).frame(width: 24)
            VStack(alignment: .leading, spacing: 8) {
                Text(label).font(.caption).foregroundColor(NativeTheme.textSecondary)
                Text(value).font(.subheadline.weight(.semibold))
            }
        }.accessibilityElement(children: .combine)
    }

    private func circleButton(_ circle: NativeSocialCircle) -> some View {
        let selected = selectedCircleIDs.contains(circle.id)
        return Button(action: { if selected { selectedCircleIDs.remove(circle.id) } else { selectedCircleIDs.insert(circle.id) } }) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(circle.name).font(.subheadline.weight(.semibold))
                    Text(circle.memberLabel).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundColor(NativeTheme.cyan)
            }.frame(minHeight: 44).padding(16).studioSurface(selected: selected)
        }
        .buttonStyle(.plain).accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func taxonomyChipRow(titles: [String], selected: String?, onTap: @escaping (String) -> Void) -> some View {
        LazyVGrid(columns: choiceColumns, alignment: .leading, spacing: 8) {
            ForEach(titles, id: \.self) { title in
                Button(action: { nativeImpactLight(); onTap(title) }) {
                    Text(title).font(.subheadline.weight(.semibold)).padding(8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .studioSurface(selected: selected == title)
                }
                .buttonStyle(.plain).accessibilityLabel(title)
                .accessibilityValue(selected == title ? "Selected" : "Not selected")
                .accessibilityAddTraits(selected == title ? .isSelected : [])
            }
        }
    }

    /// A published party keeps its pass on screen; otherwise the card's category is chosen on Edition.
    private func applyHandoff() {
        guard let handoff else { return }
        consumeHandoff()
        guard publishPresentation.party == nil, !isPublishing else { return }
        step = .spark
        selectCategory(handoff.category)
    }

    private func selectCategory(_ category: NativeHostCategory) {
        taxonomy.select(category: category)
        applyType(taxonomy.type)
    }

    private func selectType(_ type: NativeHostType) {
        taxonomy.select(type: type)
        applyType(type)
    }

    private func applyType(_ type: NativeHostType) {
        templateID = type.printer
        let next = NativeHostDoorAttribution.applyType(
            allowedDoors: type.availableDoors(for: templateConfiguration),
            openingDoor: type.openingDoor(for: templateConfiguration),
            to: .init(accessMode: accessMode, owner: doorOwner)
        )
        accessMode = next.accessMode
        doorOwner = next.owner
    }

    /// The doors this Party can actually offer: the type's policy narrowed by
    /// what its printer can express.
    private var availableDoors: [NativePartyAccessMode] {
        taxonomy.type.availableDoors(for: templateConfiguration)
    }

    private var navigationButtons: some View {
        HStack(spacing: 8) {
            if step != .spark {
                Button("Back") {
                    withAnimation(studioAnimation) { step = step.previous }
                    publishPresentation.message = ""
                }
                .studioSecondaryButton().disabled(isPublishing)
            }
            Button(action: advance) {
                HStack(spacing: 8) {
                    if isPublishing { ProgressView().tint(NativeTheme.inverseText) }
                    Text(isPublishing ? "Publishing…" : step.primaryTitle)
                    if !isPublishing { Image(systemName: step == .invite ? "checkmark" : "arrow.right") }
                }
                .font(.headline).padding(16).frame(maxWidth: .infinity, minHeight: 52)
                .foregroundColor(NativeTheme.inverseText).background(NativeTheme.cyan)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            .buttonStyle(.plain).disabled(isPublishing)
            .accessibilityIdentifier("native-host-studio-continue")
        }
    }

    private func advance() {
        guard !isPublishing, !preparingCover else { return }
        publishPresentation.message = ""
        if let message = step.validationMessage(title: title, venue: venueName, draftMessage: step == .door ? draft.validationMessage : nil, identityMessage: step == .invite ? hostIdentity.validationMessage : nil) {
            publishPresentation.message = message
            return
        }
        guard step == .invite else { withAnimation(studioAnimation) { step = step.next }; return }
        if NativeEmailVerificationState.shared.needsVerification(userID: sessionStore.authenticatedUserID) {
            publishPresentation.message = NativePartyStudioError.emailConfirmationMessage
            showingEmailConfirm = true
            return
        }
        isPublishing = true
        publishTask = Task { await publish() }
    }

    @MainActor private func publish() async {
        guard sessionStore.isAuthenticated, sessionStore.canAttachBearerToken, let publishingToken = sessionStore.token else { isPublishing = false; publishPresentation.message = "Sign in before publishing this moment."; return }
        defer { isPublishing = false; publishTask = nil }
        do {
            let api = NativePartyStudioAPI(client: BytspotAPIClient(tokenProvider: { publishingToken }))
            publishStage = "draft"
            let partyID = try await api.createDraft(draft, idempotencyKey: idempotencyKey)
            try Task.checkCancellation()
            guard sessionStore.token == publishingToken else { throw NativePartyStudioError.sessionChanged }
            publishStage = "media reset"
            publishPresentation.message = "Preparing Party media…"
            try await api.resetMedia(partyID: partyID)
            if let coverMedia {
                publishStage = "cover upload"
                publishPresentation.message = motionClip == nil ? "Uploading Photo Cover…" : "Uploading Motion Cover…"
                guard let thumbnail = coverMedia.thumbnail(at: cropPosition).jpegData(compressionQuality: 0.78) else {
                    throw NativePartyStudioError.missingPartyMedia
                }
                try await api.uploadCover(partyID: partyID, poster: coverMedia.dataURI,
                                          thumbnail: "data:image/jpeg;base64," + thumbnail.base64EncodedString(), motion: motionClip?.data)
            }
            try Task.checkCancellation()
            guard sessionStore.token == publishingToken else { throw NativePartyStudioError.sessionChanged }
            publishStage = "identity"
            // Save the Official Host identity first: publish snapshots the
            // profile onto the party, so the save must land before it.
            // Persist the current selection — including an empty list — only
            // after a successful profile load, so a transient fetch failure
            // cannot wipe a real profile and a cleared editor cannot leak
            // stale destinations onto the next publish snapshot.
            if didLoadHostIdentity { try await api.saveHostIdentity(hostIdentity) }
            publishStage = "publish"
            let result = try await api.publish(partyID: partyID, draft: draft, idempotencyKey: idempotencyKey)
            try Task.checkCancellation()
            guard sessionStore.token == publishingToken else { throw NativePartyStudioError.sessionChanged }
            publishPresentation.completePublish(with: result)
            await NativePushService.shared.offerReminderPrompt(signedIn: true, moment: .hostPublished)
            await loadArrivalVenueCandidates(for: result, token: publishingToken)
        }
        catch is CancellationError { if publishPresentation.message.isEmpty { publishPresentation.message = NativePartyStudioError.sessionChanged.localizedDescription } }
        catch {
            Self.recordPublishFailure(error, stage: publishStage)
            publishPresentation.message = NativePartyStudioError.publishUserMessage(for: error)
            if NativePartyStudioError.needsEmailConfirmation(error) {
                NativeEmailVerificationState.shared.record(emailVerified: false, userID: sessionStore.authenticatedUserID)
                showingEmailConfirm = true
            }
        }
    }

    private static func recordPublishFailure(_ error: Error, stage: String) {
        #if DEBUG
        let status: Int
        if case let BytspotAPIClient.APIError.server(httpStatus, _) = error {
            status = httpStatus
        } else {
            status = 0
        }
        UserDefaults.standard.set(stage, forKey: "bytspot_debug_party_publish_failure_stage")
        UserDefaults.standard.set(status, forKey: "bytspot_debug_party_publish_failure_status")
        #endif
    }

    /// Registered venues are a public catalog, so this needs no bearer token and
    /// is silent on failure: suggestions are an assist, and a host who typed a
    /// venue name by hand must never be blocked by a catalog fetch.
    @MainActor private func loadRegisteredVenues() async {
        guard registeredVenues.isEmpty else { return }
        registeredVenues = (try? await NativePartyArrivalAPI(client: BytspotAPIClient()).registeredVenues()) ?? []
    }

    /// Offers the exact registered spelling when the host looks like they mean a
    /// venue Bytspot already knows. Tapping one only rewrites the venue name —
    /// binding still happens after publish, against the same exact-match rule,
    /// so a suggestion can never attach an address the host did not confirm.
    /// Picking a place is what gives the Party a location. Typing a name is
    /// not: the free text is never geocoded, so a Party whose host skips this
    /// simply reaches no geographic surface rather than landing on a guess.
    @ViewBuilder private var venuePlaceSuggestionList: some View {
        let resolved = NativeHostStudioPresentation.retainedVenueCoordinate(typed: venueName, pickedName: pickedVenueName, picked: pickedVenueCoordinate)
        VStack(alignment: .leading, spacing: 8) {
            if resolved != nil {
                HStack(spacing: 8) {
                    Image(systemName: "mappin.circle.fill").foregroundColor(NativeTheme.emerald)
                    Text("Guests can find this Party near you.")
                        .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                    Spacer()
                }.frame(minHeight: 44)
            } else if !venuePlaceSuggestions.isEmpty {
                Text("Pick the place").studioLabel()
                Text("Pick your venue so guests nearby can find this Party. Skip it and the Party still works — it just won't appear on Discover.")
                    .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                ForEach(venuePlaceSuggestions) { place in
                    Button(action: {
                        venueName = place.name
                        pickedVenueName = place.name
                        pickedVenueCoordinate = place.latitude.flatMap { latitude in
                            place.longitude.map { NativeLocationCoordinate(latitude: latitude, longitude: $0, isFallback: false) }
                        }
                        venuePlaceSuggestions = []
                    }) {
                        HStack(spacing: 8) {
                            Image(systemName: "mappin.and.ellipse").foregroundColor(NativeTheme.cyan)
                            VStack(alignment: .leading, spacing: 8) {
                                Text(place.name).font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textPrimary)
                                Text(place.address).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                            }
                            Spacer()
                        }.frame(minHeight: 44).padding(16).studioSurface()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Use \(place.name), \(place.address)")
                }
            }
        }
        .task(id: venueName) { await loadVenuePlaceSuggestions() }
    }

    /// A public catalog lookup, so it needs no bearer token, and silent on
    /// failure like the registered-venue lookup beside it: a host who typed a
    /// venue by hand must never be blocked by a catalog fetch.
    @MainActor private func loadVenuePlaceSuggestions() async {
        let typed = venueName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.count >= 3,
              NativeHostStudioPresentation.retainedVenueCoordinate(typed: venueName, pickedName: pickedVenueName, picked: pickedVenueCoordinate) == nil else {
            venuePlaceSuggestions = []
            return
        }
        // The field is typed into a character at a time; searching every
        // keystroke would bill a Places request per letter.
        try? await Task.sleep(nanoseconds: 450_000_000)
        guard !Task.isCancelled else { return }
        do {
            venuePlaceSuggestions = try await NativeLiveDiscoveryAPI(client: BytspotAPIClient()).placesTextSearchAnywhere(query: typed)
        } catch {
            venuePlaceSuggestions = []
        }
    }

    @ViewBuilder private var registeredVenueSuggestions: some View {
        let suggestions = NativePartyArrivalAPI.suggestedRegisteredVenues(registeredVenues, matching: venueName)
        if !suggestions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Registered Bytspot venues").studioLabel()
                Text("Pick one to turn on arrival guidance for your guests. Keep typing to use a venue Bytspot does not know, or a secret location.")
                    .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                ForEach(suggestions) { venue in
                    Button(action: { venueName = venue.name }) {
                        HStack(spacing: 8) {
                            Image(systemName: "mappin.circle.fill").foregroundColor(NativeTheme.cyan)
                            VStack(alignment: .leading, spacing: 8) {
                                Text(venue.name).font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textPrimary)
                                Text(venue.address).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                            }
                            Spacer()
                        }.frame(minHeight: 44).padding(16).studioSurface()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Use registered venue \(venue.name), \(venue.address)")
                }
            }.task { await loadRegisteredVenues() }
        } else {
            Color.clear.frame(height: 0).task { await loadRegisteredVenues() }
        }
    }

    @MainActor private func loadArrivalVenueCandidates(for party: NativePublishedParty, token: String) async {
        isLoadingArrivalVenues = true
        defer { isLoadingArrivalVenues = false }
        do {
            arrivalVenueCandidates = try await NativePartyArrivalAPI(client: BytspotAPIClient(tokenProvider: { token })).matchingRegisteredVenues(named: party.draft.venueName)
        } catch is CancellationError {
            return
        } catch {
            arrivalVenueCandidates = []
            publishPresentation.completeArrivalLookupFailure()
        }
    }

    private var draft: NativePartyDraftInput {
        let count = Int(capacity) ?? 0
        let cents = max(0, Int(((Double(ticketPrice) ?? 0) * 100).rounded()))
        let teammate = teammateEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let venueCoordinate = NativeHostStudioPresentation.retainedVenueCoordinate(typed: venueName, pickedName: pickedVenueName, picked: pickedVenueCoordinate)
        return NativePartyDraftInput(templateID: templateID, title: title.trimmingCharacters(in: .whitespacesAndNewlines), tagline: tagline.trimmingCharacters(in: .whitespacesAndNewlines), startsAt: startsAt, endsAt: hostSetsEnd ? endsAt : nil, venueName: venueName.trimmingCharacters(in: .whitespacesAndNewlines), latitude: venueCoordinate?.latitude, longitude: venueCoordinate?.longitude, locationDisclosure: locationDisclosure, capacity: count, accessMode: accessMode, requiredMembershipTier: requiredTier, audienceCircleIDs: Array(selectedCircleIDs).sorted(), itinerary: template.itinerary.enumerated().map { NativePartyItineraryItem(title: $0.element, offsetMinutes: currentBeatOffsets[$0.offset]) }, ticketTiers: accessMode == .paidTicket ? [NativePartyTicketTier(name: "First Drop", priceCents: cents, quantity: count, requiredMembershipTier: requiredTier, requestNotes: requestNotesPerTicket)] : [], cohosts: teammate.isEmpty ? [] : [NativePartyHostAssignment(email: teammate, role: teammateRole)], templateConfiguration: templateConfiguration, taxonomy: taxonomy, showOnDiscover: accessMode == .privateApproval ? showOnDiscover : nil, music: musicDraft.music)
    }

    private var showOnDiscover: Bool {
        showOnDiscoverChoice ?? NativeShowOnDiscoverToggle.defaultValue(category: taxonomy.category)
    }

    private var templateConfiguration: NativePartyTemplateConfiguration {
        switch templateID {
        case .listeningParty: return .listeningParty(listeningFormat)
        case .fanMeetup: return .fanMeetup(fanMeetupFormat)
        case .releaseParty: return .releaseParty(releaseFormat, releaseTitle)
        case .popUp: return .popUp(NativePopUpLocationDisclosure(rawValue: locationDisclosure.rawValue) ?? .withheld)
        case .privateParty: return .privateParty(privateGuestPolicy)
        case .comedyNight, .premiere: return .standard
        }
    }

    private func partyPass(_ party: NativePublishedParty) -> some View {
        ScrollView {
            VStack(spacing: 24) {
                Image(systemName: "checkmark").font(.title.weight(.bold)).foregroundColor(NativeTheme.inverseText)
                    .frame(width: 56, height: 56).background(NativeTheme.cyan).clipShape(Circle())
                Text("Party Pass ready.").font(.title2.weight(.bold))
                VStack(alignment: .leading, spacing: 16) {
                    partyPassHeader(party)
                    Text(party.draft.title).font(.title2.weight(.bold))
                    Text("\(party.draft.startsAt.formatted(date: .abbreviated, time: .shortened)) · \(party.draft.venueName)")
                        .font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                    partyPassCode(party.passCode)
                    VStack(alignment: .leading, spacing: 16) {
                        Button(action: { sharePartyQR(party) }) { NativePartyShareQR(value: party.shareURL.absoluteString).frame(width: 96, height: 96) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Share Party QR code")
                            .accessibilityHint("Opens the share sheet with the QR image and Party link.")
                        Text("Tap the code to share it. Anyone can scan it to open the Party and RSVP, request approval, or buy a ticket. The link stops working when the Party ends.")
                            .font(.footnote).foregroundColor(NativeTheme.textSecondary)
                    }
                }.padding(16).studioSurface().accessibilityIdentifier("native-party-pass")
                arrivalDestinationControls(for: party)
                Button(action: { sharePartyLink(party.shareURL) }) {
                    Label("Share Party Link", systemImage: "square.and.arrow.up.fill").font(.headline)
                        .padding(16).frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundColor(NativeTheme.inverseText).background(NativeTheme.cyan)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }.buttonStyle(.plain)
                Button("Tables & sessions") { showingSessions = true }.studioSecondaryButton()
                Button("DJ / MC lineup") { showingLineup = true }.studioSecondaryButton()
                Button(action: { showingPartyControl = true }) {
                    Label("Open Party Control", systemImage: "person.3.sequence.fill").frame(maxWidth: .infinity)
                }.studioSecondaryButton()
                if !publishPresentation.message.isEmpty {
                    Text(publishPresentation.message).font(.footnote.weight(.semibold)).foregroundColor(NativeTheme.textSecondary)
                }
            }.padding(16)
        }
    }

    private func partyPassCode(_ code: String) -> some View {
        VStack(spacing: 8) {
            Text("Pass code").studioLabel()
            Text(code).font(.system(.title2, design: .monospaced).weight(.bold))
        }.frame(maxWidth: .infinity).padding(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(style: StrokeStyle(lineWidth: 1, dash: [5])).foregroundColor(NativeTheme.surfaceStroke))
    }

    private func partyPassHeader(_ party: NativePublishedParty) -> some View {
        let tier = party.draft.requiredMembershipTier
        return HStack {
            Text("\(tier.displayName) Party Pass").font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textSecondary)
            Spacer()
            Text(template.emoji).font(.title2)
        }
    }

    @ViewBuilder private func arrivalDestinationControls(for party: NativePublishedParty) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Authorized arrival destination").studioLabel()
            if let venue = boundArrivalVenue {
                Label("Arrival enabled for \(venue.name)", systemImage: "checkmark.seal.fill").font(.headline).foregroundColor(NativeTheme.cyan)
                Text("Guests with Party access can plan a route. Black and Platinum guests can request a provider handoff; pickup coordinates are not collected by Bytspot.").font(.footnote).foregroundColor(NativeTheme.textSecondary)
                if let hostArrivalContext, hostArrivalContext.partyId == party.id {
                    NativePartyVenueBookingSection(context: hostArrivalContext) { enabled in
                        Task { await setVenueBookingForGuests(enabled, party: party) }
                    }
                }
            } else if isLoadingArrivalVenues {
                ProgressView("Checking registered venues…").tint(NativeTheme.cyan).font(.subheadline)
            } else {
                if !arrivalVenueCandidates.isEmpty {
                    Text("Choose the matching registered venue before enabling guest arrival guidance.").font(.footnote).foregroundColor(NativeTheme.textSecondary)
                    ForEach(arrivalVenueCandidates) { venue in
                        Button(action: { Task { await bindArrivalDestination(venue, to: party) } }) {
                            arrivalResultLabel(name: venue.name, address: venue.address)
                        }.buttonStyle(.plain).disabled(isBindingArrivalDestination)
                    }
                }
                arrivalPlaceSearch(for: party)
            }
        }.padding(16).studioSurface()
        .task(id: "\(party.id)|\(boundArrivalVenue?.id ?? "")") {
            if boundArrivalVenue == nil { hostArrivalContext = nil } else { await loadHostArrivalContext(for: party) }
        }
    }

    private func arrivalResultLabel(name: String, address: String) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Text(name).font(.subheadline.weight(.semibold))
                Text(address).font(.footnote).foregroundColor(NativeTheme.textSecondary)
            }
            Spacer(minLength: 8)
            if isBindingArrivalDestination { ProgressView().tint(NativeTheme.cyan) }
            else { Image(systemName: "location.circle.fill").foregroundColor(NativeTheme.cyan) }
        }.frame(minHeight: 44).padding(16).studioSurface()
    }

    /// Real hosts rarely sit in the seeded catalog, so this is the path that
    /// actually turns the door on: search a place and bind it. The server
    /// creates a non-discoverable venue from the place and enables arrival
    /// guidance, so a place is never exposed through the public catalog.
    @ViewBuilder private func arrivalPlaceSearch(for party: NativePublishedParty) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(arrivalVenueCandidates.isEmpty
                 ? "No registered Bytspot Venue matches this Party. Search for your venue to turn on guest arrival guidance."
                 : "Or search for another venue.")
                .font(.footnote).foregroundColor(NativeTheme.textSecondary)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(NativeTheme.textSecondary)
                TextField("Search venues and places", text: $arrivalPlaceQuery)
                    .font(.body).foregroundColor(NativeTheme.textPrimary).frame(minHeight: 44)
                    .textInputAutocapitalization(.words).submitLabel(.search)
                    .onSubmit { Task { await searchArrivalPlaces() } }
                if isSearchingArrivalPlaces { ProgressView().tint(NativeTheme.cyan) }
            }.padding(16).studioSurface()
            ForEach(arrivalPlaceResults) { place in
                Button(action: { Task { await bindArrivalPlace(place, to: party) } }) {
                    arrivalResultLabel(name: place.name, address: place.address)
                }.buttonStyle(.plain).disabled(isBindingArrivalDestination)
                    .accessibilityLabel("Enable arrival for \(place.name), \(place.address)")
            }
            if didSearchArrivalPlaces && arrivalPlaceResults.isEmpty && !isSearchingArrivalPlaces {
                Text("No matching places found. Try a more specific name.").font(.footnote).foregroundColor(NativeTheme.textSecondary)
            }
        }
    }

    /// Place search is a public catalog lookup, so it needs no bearer token and
    /// stays silent on failure. Only bindable (Google-backed) rows are kept.
    @MainActor private func searchArrivalPlaces() async {
        let query = arrivalPlaceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { arrivalPlaceResults = []; return }
        isSearchingArrivalPlaces = true
        defer { isSearchingArrivalPlaces = false; didSearchArrivalPlaces = true }
        let results = (try? await NativeLiveDiscoveryAPI(client: BytspotAPIClient()).placesTextSearch(query: query)) ?? []
        arrivalPlaceResults = NativePartyArrivalAPI.bindablePlaceResults(results)
    }

    @MainActor private func loadHostArrivalContext(for party: NativePublishedParty) async {
        guard sessionStore.canAttachBearerToken, let token = sessionStore.token else { hostArrivalContext = nil; return }
        hostArrivalContext = try? await NativePartyArrivalAPI(client: BytspotAPIClient(tokenProvider: { token })).context(partyID: party.id)
    }

    @MainActor private func setVenueBookingForGuests(_ enabled: Bool, party: NativePublishedParty) async {
        guard sessionStore.canAttachBearerToken, let token = sessionStore.token else { return }
        do {
            try await NativePartyArrivalAPI(client: BytspotAPIClient(tokenProvider: { token })).setBookingForGuests(partyID: party.id, enabled: enabled)
        } catch {
            publishPresentation.message = "That setting could not be saved. Try again."
        }
        await loadHostArrivalContext(for: party)
    }

    @MainActor private func bindArrivalPlace(_ place: NativePlaceSearchResult, to party: NativePublishedParty) async {
        guard sessionStore.canAttachBearerToken, let token = sessionStore.token else { publishPresentation.message = "Sign in before enabling arrival guidance."; return }
        isBindingArrivalDestination = true
        defer { isBindingArrivalDestination = false }
        do {
            let venue = try await NativePartyArrivalAPI(client: BytspotAPIClient(tokenProvider: { token })).bindPlace(partyID: party.id, placeID: place.id)
            boundArrivalVenue = venue
        } catch {
            publishPresentation.message = "That place could not be enabled as the arrival destination. Try another."
        }
    }

    @MainActor private func bindArrivalDestination(_ venue: NativePartyArrivalVenue, to party: NativePublishedParty) async {
        guard sessionStore.canAttachBearerToken, let token = sessionStore.token else { publishPresentation.message = "Sign in before enabling arrival guidance."; return }
        isBindingArrivalDestination = true
        defer { isBindingArrivalDestination = false }
        do {
            try await NativePartyArrivalAPI(client: BytspotAPIClient(tokenProvider: { token })).bindDestination(partyID: party.id, venueID: venue.id)
            boundArrivalVenue = venue
        } catch {
            publishPresentation.message = "The authorized arrival destination could not be enabled."
        }
    }

    private func sharePartyLink(_ url: URL) {
        if !NativePartySharePresentation.share([url]) {
            publishPresentation.message = "Party link is ready to share."
        }
    }

    private func sharePartyQR(_ party: NativePublishedParty) {
        let qrImage = NativePartyShareQR.image(party.shareURL.absoluteString)
        if !NativePartySharePresentation.share([qrImage, party.shareURL]) {
            publishPresentation.message = "Party link is ready to share."
        }
    }

    private func sectionHeading(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.subheadline).foregroundColor(NativeTheme.textSecondary)
        }
    }

    private func optionalSection<Content: View>(_ title: String, icon: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        NativeHostOptionalSection(title: title, icon: icon, content: content, expanded: Binding(
            get: { expandedSections.contains(title) },
            set: { if $0 { expandedSections.insert(title) } else { expandedSections.remove(title) } }
        ))
    }

    private func field(_ label: String, text: Binding<String>, icon: String, prompt: String, keyboard: UIKeyboardType = .default) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).studioLabel()
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundColor(NativeTheme.cyan).frame(width: 24)
                TextField(prompt, text: text).keyboardType(keyboard)
                    .textInputAutocapitalization([.emailAddress, .URL].contains(keyboard) ? .never : .sentences)
                    .autocorrectionDisabled([.emailAddress, .URL].contains(keyboard))
                    .accessibilityLabel(label).frame(minHeight: 44)
            }
            .font(.body).padding(.horizontal, 16).padding(.vertical, 8).studioSurface()
        }
    }

    private func accessDetail(_ mode: NativePartyAccessMode) -> String { mode == .freeRSVP ? "Fastest way to fill the room." : mode == .paidTicket ? "Sell a limited first drop." : "You approve every guest." }
    // Finance says refund only: this build ships without a payout rail, so
    // promising payout access would be a capability the app does not have.
    private var roleSummary: String { "Saves a teammate contact and intended role only. This does not grant account access. Not for DJs or MCs: add them from DJ / MC lineup after publishing." }

    private func setCoverImage(_ image: UIImage?) {
        guard let image, let media = NativePartyPendingImage(image: image, shape: .cover) else { if image != nil { publishPresentation.message = "That cover could not be prepared." }; return }
        coverMedia = media
        motionClip = nil
        cropPosition = 0.5
        publishPresentation.message = ""
    }

    @MainActor private func selectFrame(_ clip: NativeMotionClip, at seconds: Double) async {
        preparingCover = true
        defer { preparingCover = false }
        do {
            let image = try await clip.frame(at: seconds)
            guard let media = NativePartyPendingImage(image: image, shape: .cover) else { throw NativePartyStudioError.missingPartyMedia }
            if motionClip !== clip { cropPosition = 0.5 }
            motionClip = clip
            frameTime = seconds
            coverMedia = media
            publishPresentation.message = ""
        } catch { publishPresentation.message = "Couldn’t read that frame. Choose a different frame or video." }
    }
}

struct NativePartyPendingImage: Identifiable {
    /// Long-edge ceiling in pixels. The Party banner is roughly 1170px on a 3x
    /// phone, so this leaves headroom for iPad without shipping 4K covers over
    /// cellular at the door.
    static let maxPixelDimension: CGFloat = 1600
    static let maxByteCount = 600_000

    /// The App Clip hero sizes its cover box to the cover's own shape, clamped
    /// between 4:5 and 3:2, and shows the cover whole inside it. Mirrors
    /// `ClipPartyPoster.boxAspectRatio(for:)` so the editor tile previews the
    /// box a guest gets.
    static let coverTallestAspectRatio: CGFloat = 4.0 / 5.0
    static let coverWidestAspectRatio: CGFloat = 3.0 / 2.0
    static func coverBoxAspectRatio(for size: CGSize) -> CGFloat {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return coverWidestAspectRatio }
        return min(max(size.width / size.height, coverTallestAspectRatio), coverWidestAspectRatio)
    }

    /// Album, recap photos and covers all keep the shape the host chose; the
    /// Clip fits a cover whole rather than cropping it.
    enum Shape {
        case original
        case cover
    }

    let id = UUID()
    let preview: UIImage
    let dataURI: String

    func thumbnail(at position: Double) -> UIImage {
        let size = preview.size
        let edge = min(240, size.width, size.height)
        let scale = edge / min(size.width, size.height)
        let width = size.width * scale, height = size.height * scale
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: edge, height: edge), format: format).image { _ in
            preview.draw(in: CGRect(x: (edge - width) * CGFloat(position), y: (edge - height) * CGFloat(position), width: width, height: height))
        }
    }

    init?(image: UIImage, shape: Shape = .original) {
        // `image.size` is in points and UIGraphicsImageRenderer defaults to the
        // screen scale, so a points-based cap rendered up to 3x the pixels it
        // named: a 4K photo measures 1280x720 points, cleared a 1400 point
        // ceiling untouched, and came back out at 3840x2160. Measure in pixels
        // and pin the renderer to 1x so the cap means what it says.
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        guard pixelWidth >= 1, pixelHeight >= 1 else { return nil }
        let scale = min(1, Self.maxPixelDimension / max(pixelWidth, pixelHeight))
        let size = CGSize(width: max(1, (pixelWidth * scale).rounded()), height: max(1, (pixelHeight * scale).rounded()))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        var quality: CGFloat = 0.82
        var data = rendered.jpegData(compressionQuality: quality)
        while let current = data, current.count > Self.maxByteCount, quality > 0.32 {
            quality -= 0.10
            data = rendered.jpegData(compressionQuality: quality)
        }
        guard let data, data.count <= Self.maxByteCount else { return nil }
        preview = rendered
        dataURI = "data:image/jpeg;base64," + data.base64EncodedString()
    }
}

/// Shared with the recap surface in Party Control, which needs the same
/// ordered, limited selection the cover picker uses.
struct NativePartyPhotoPicker: UIViewControllerRepresentable {
    let selectionLimit: Int
    let completion: ([UIImage]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = selectionLimit
        configuration.selection = .ordered
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let completion: ([UIImage]) -> Void
        init(completion: @escaping ([UIImage]) -> Void) { self.completion = completion }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            let group = DispatchGroup()
            var images = Array<UIImage?>(repeating: nil, count: results.count)
            for (index, result) in results.enumerated() where result.itemProvider.canLoadObject(ofClass: UIImage.self) {
                group.enter()
                result.itemProvider.loadObject(ofClass: UIImage.self) { object, _ in
                    DispatchQueue.main.async {
                        if let image = object as? UIImage { images[index] = image }
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) { self.completion(images.compactMap { $0 }) }
        }
    }
}

/// Brand identity belongs to the category, never to the host's membership.
private struct NativeHostCategoryCard: View {
    let category: NativeHostCategory
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(category.illustrationAsset).renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 32, height: 32).foregroundColor(category.brandAccent)
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(selected ? NativeTheme.cyan : NativeTheme.textTertiary)
            }
            Text(category.title).font(.subheadline.weight(.semibold))
                .foregroundColor(NativeTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
        .studioSurface(selected: selected, accent: category.brandAccent)
        .accessibilityElement(children: .ignore)
    }
}

/// Opaque navy only when transparency is reduced; otherwise the shared sky
/// remains visible through a quiet adaptive surface, without black slabs.
private struct NativeHostStudioSurfaceFill: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            Color.adaptive(lightHex: 0x252C52, darkHex: 0x151D35)
        } else {
            Color.adaptive(lightHex: 0x252C52, darkHex: 0x151D35, lightAlpha: 0.82, darkAlpha: 0.72)
        }
    }
}

private struct NativeHostStudioSurface: ViewModifier {
    let selected: Bool
    let accent: Color

    func body(content: Content) -> some View {
        content.background {
            ZStack {
                NativeHostStudioSurfaceFill()
                if selected { accent.opacity(0.10) }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(selected ? accent : NativeTheme.surfaceStroke, lineWidth: selected ? 2 : 1))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

private extension Text {
    func studioLabel() -> some View { font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textSecondary) }
}

private extension View {
    func studioSurface(selected: Bool = false, accent: Color = NativeTheme.cyan) -> some View {
        modifier(NativeHostStudioSurface(selected: selected, accent: accent))
    }
    func studioSecondaryButton() -> some View {
        buttonStyle(NativeHostStudioSecondaryButtonStyle())
    }
}

private struct NativeHostStudioSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).foregroundColor(NativeTheme.textPrimary)
            .padding(16).frame(minWidth: 44, minHeight: 52)
            .studioSurface(selected: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

/// Values and disclosure expansion both remain in Studio when a step leaves
/// the tree, so Back restores the editor exactly as the host left it.
private struct NativeHostOptionalSection<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder let content: () -> Content
    @Binding var expanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        DisclosureGroup(isExpanded: $expanded.animation(NativeHostStudioPresentation.animation(reduceMotion: reduceMotion))) {
            VStack(alignment: .leading, spacing: 16, content: content).padding(.top, 8)
        } label: {
            Label(title, systemImage: icon).font(.subheadline.weight(.semibold))
                .foregroundColor(NativeTheme.textPrimary).frame(minHeight: 44)
        }
        .padding(16).studioSurface()
    }
}

/// Approval doors only. Shared by Host Studio (create) and Party Control.
struct NativeShowOnDiscoverToggle: View {
    @Binding var isOn: Bool
    static let title = "Show on Discover"
    static let helper = "Guests see your cover and title. The address stays hidden until you approve them."

    static func defaultValue(category: NativeHostCategory) -> Bool { category == .party }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $isOn) {
                Text(Self.title).font(.headline).foregroundColor(.white)
            }
            .tint(NativeTheme.cyan).frame(minHeight: 44)
            Text(Self.helper).font(.footnote).foregroundColor(.white.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Host-side music state. `kind == nil` is "No music", which publishes nothing.
struct NativePartyMusicDraft: Equatable {
    var kind: NativeMusicKind?
    var genres: [NativeMusicGenre] = []
    var hasSetTime = false
    var setStartsAt: Date

    init(kind: NativeMusicKind? = nil, genres: [NativeMusicGenre] = [], setStartsAt: Date? = nil, defaultSetStart: Date) {
        self.kind = kind
        self.genres = genres
        self.hasSetTime = setStartsAt != nil
        self.setStartsAt = setStartsAt ?? defaultSetStart
    }

    init(music: NativePartyMusic?, defaultSetStart: Date) {
        self.init(kind: music?.kind, genres: music?.genres ?? [], setStartsAt: music?.setStartsAt, defaultSetStart: defaultSetStart)
    }

    var music: NativePartyMusic? {
        guard let kind else { return nil }
        return NativePartyMusic(kind: kind, genres: genres, setStartsAt: hasSetTime ? setStartsAt : nil)
    }

    /// Tapping a third genre is refused rather than silently dropping one.
    mutating func toggle(_ genre: NativeMusicGenre) {
        if let index = genres.firstIndex(of: genre) { genres.remove(at: index) }
        else if genres.count < NativePartyMusic.maxGenres { genres.append(genre) }
    }
}

struct NativePartyMusicEditor: View {
    @Binding var draft: NativePartyMusicDraft
    static let helper = "Parties with music can appear in \u{201C}Music tonight near you\u{201D} on Home when guests can RSVP or buy a ticket."

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Is there music?").font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textSecondary)
            Picker("Music", selection: $draft.kind) {
                Text("None").tag(NativeMusicKind?.none)
                ForEach(NativeMusicKind.allCases) { kind in
                    Text(kind.shortTitle).tag(NativeMusicKind?.some(kind))
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("native-party-music-kind")
            if draft.kind != nil {
                Text("Genre (up to \(NativePartyMusic.maxGenres))").font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textSecondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(NativeMusicGenre.allCases) { genre in
                        let selected = draft.genres.contains(genre)
                        let full = !selected && draft.genres.count >= NativePartyMusic.maxGenres
                        Button(action: { draft.toggle(genre) }) {
                            Text(genre.title)
                                .font(.footnote.weight(.semibold))
                                .foregroundColor(selected ? .black : NativeTheme.textPrimary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(selected ? NativeTheme.cyan : Color.white.opacity(0.06))
                                .clipShape(Capsule())
                                .opacity(full ? 0.45 : 1)
                        }
                        .buttonStyle(.plain)
                        .disabled(full)
                        .accessibilityValue(selected ? "Selected" : "Not selected")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                Toggle(isOn: $draft.hasSetTime) {
                    Text("Set time differs from the start").font(.subheadline).foregroundColor(NativeTheme.textPrimary)
                }
                .tint(NativeTheme.cyan).frame(minHeight: 44)
                if draft.hasSetTime {
                    DatePicker("Set starts", selection: $draft.setStartsAt, displayedComponents: [.date, .hourAndMinute])
                        .font(.subheadline).frame(minHeight: 44)
                }
                Text(Self.helper).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityIdentifier("native-party-music-editor")
    }
}
