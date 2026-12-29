import SwiftUI

// Profile → Bytspot for business, for a place guests stay at: the welcome page
// and Wi-Fi codes, the bands and tags Bytspot assigned, and payouts.

struct NativeWelcomeFavorite: Codable, Equatable {
    var name = ""
    var note = ""
}

/// What the host types. The Wi-Fi details are not part of it, so they can't be sent.
struct NativeWelcomeDraft: Equatable {
    static let favoriteLimit = 8

    let locationID: String
    var title: String
    var welcome = ""
    var checkIn = ""
    var houseRules = ""
    var checkOut = ""
    var phone = ""
    var favorites: [NativeWelcomeFavorite] = []
    var published = true

    init(place: NativeHostProfile.Place) {
        locationID = place.id
        title = place.label
        phone = place.phone ?? ""
    }

    init(page: NativeWelcomePage) {
        locationID = page.locationId
        title = page.title
        welcome = page.welcome
        checkIn = page.checkIn
        houseRules = page.houseRules
        checkOut = page.checkOut
        phone = page.phone
        favorites = page.favorites
        published = page.published
    }

    var problem: String? {
        if Self.trimmed(title).isEmpty { return "Give the page a name." }
        if favorites.contains(where: { Self.trimmed($0.name).isEmpty && !Self.trimmed($0.note).isEmpty }) { return "Name each favorite place." }
        return nil
    }

    func jsonObject() -> [String: Any] {
        [
            "locationId": locationID,
            "title": Self.trimmed(title),
            "welcome": Self.trimmed(welcome),
            "checkIn": Self.trimmed(checkIn),
            "houseRules": Self.trimmed(houseRules),
            "checkOut": Self.trimmed(checkOut),
            "phone": Self.trimmed(phone),
            "favorites": favorites.map { ["name": Self.trimmed($0.name), "note": Self.trimmed($0.note)] }.filter { $0["name"] != "" },
            "published": published
        ]
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct NativeWelcomePage: Decodable, Equatable {
    let locationId: String
    let url: String
    let title: String
    let welcome: String
    let checkIn: String
    let houseRules: String
    let checkOut: String
    let phone: String
    let favorites: [NativeWelcomeFavorite]
    let published: Bool
    let views: Int

    /// The address on the printed code, only when it is one of ours.
    var link: URL? { NativePartyShareLink.url(from: url) }

    var viewsLine: String { views == 1 ? "Opened 1 time" : "Opened \(views) times" }
}

struct NativeWelcomePages: Decodable, Equatable {
    var pages: [NativeWelcomePage]
    /// Guests can open a page only once Bytspot has approved the business.
    let approved: Bool

    func page(for placeID: String) -> NativeWelcomePage? { pages.first { $0.locationId == placeID } }

    func statusLine(for placeID: String) -> String {
        guard let page = page(for: placeID) else { return "No page yet" }
        if !page.published { return "Off" }
        return approved ? "On" : "Waiting for Bytspot's approval"
    }
}

struct NativeHostProfile: Decodable, Equatable {
    struct Place: Decodable, Equatable, Identifiable {
        let id: String
        let label: String
        let phone: String?
    }

    struct Payout: Decodable, Equatable {
        let status: String
        let last4: String?
    }

    let businessKind: String?
    let locations: [Place]
    let payout: Payout?

    /// Hotels and rentals, and a business that has not said what it is yet.
    var showsHostCard: Bool { businessKind == nil || businessKind == "hotel" }

    var payoutLine: String {
        switch payout?.status {
        case "active": return payout?.last4.map { "Payouts are on, to the account ending \($0)." } ?? "Payouts are on."
        case "restricted": return "Stripe needs more details before it can pay you."
        case .some: return "Stripe is checking your details."
        case nil: return "Payouts aren't set up yet."
        }
    }

    /// Nil once payouts are on: there is nothing left to do here.
    var payoutAction: String? {
        switch payout?.status {
        case "active": return nil
        case .some: return "Continue on Stripe"
        case nil: return "Set up payouts"
        }
    }
}

/// An item Bytspot assigned to this business.
struct NativeBusinessBand: Decodable, Equatable, Identifiable {
    let id: String
    let serial: String
    let form: String?
    let state: String
    let place: String?
    let secured: Bool

    var isReady: Bool { state == "active" && secured }

    static func countLine(_ bands: [NativeBusinessBand]) -> String {
        let usable = bands.filter { $0.state != "lost" }
        guard !usable.isEmpty else { return "Bytspot hasn't assigned you any yet." }
        return "\(usable.count) assigned · \(usable.filter(\.isReady).count) ready"
    }
}

enum NativeHostItemForm: String, CaseIterable, Identifiable {
    case tag = "epoxy"
    case card
    case band

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tag: return "Tag"
        case .card: return "Card"
        case .band: return "Band"
        }
    }
}

struct NativeWifiDetails: Equatable {
    var name = ""
    /// Empty for a network with no password.
    var password = ""

    private var hasName: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }

    var problem: String? {
        if !hasName { return password.isEmpty ? nil : "Enter the Wi-Fi name too." }
        return !password.isEmpty && password.count < 8 ? "A Wi-Fi password has at least 8 characters." : nil
    }

    /// What a phone camera reads to join the network.
    var code: String? {
        guard hasName, problem == nil else { return nil }
        return password.isEmpty ? "WIFI:T:nopass;S:\(Self.escaped(name));;" : "WIFI:T:WPA;S:\(Self.escaped(name));P:\(Self.escaped(password));;"
    }

    private static func escaped(_ value: String) -> String {
        value.reduce(into: "") { out, character in
            if "\\;,\":".contains(character) { out.append("\\") }
            out.append(character)
        }
    }
}

enum NativeHostCardCopy {
    static let offline = "That didn't go through. Check your connection and try again."

    /// A form's words for a failure. The chip's "hold it still" makes no sense here.
    static func message(for error: Error) -> String {
        switch error as? SecureBandError {
        case .refused(let text): return text
        case .signedOut: return SecureBandError.signedOut.staffMessage
        default: return offline
        }
    }
}

extension NativeVendorAPI {
    static let profilePath = "/vendor/profile"
    static let welcomePagesPath = "/vendor/welcome-pages"
    static let bandsPath = "/vendor/bands"
    static let activatePath = "/vendor/bands/activate"
    static let payoutPath = "/vendor/payout/onboarding"
    static let refreshPath = "/vendor/auth/refresh"
    static let signOutPath = "/vendor/auth/sign-out"

    /// The body of a successful answer, or the refusal in the server's words.
    static func accepted(status: Int, data: Data) throws -> Data {
        if (200..<300).contains(status) { return data }
        if status == 401 { throw SecureBandError.signedOut }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if let blocker = (object?["blockers"] as? [String])?.first(where: { !$0.isEmpty }) { throw SecureBandError.refused(blocker) }
        throw SecureBandError.network
    }

    private func get<Value: Decodable>(_ type: Value.Type, path: String) async throws -> Value {
        var request = try client.makeRequest(path: path)
        request.timeoutInterval = 20
        if let accessToken, !accessToken.isEmpty { request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization") }
        if let sellerID, !sellerID.isEmpty { request.setValue(sellerID, forHTTPHeaderField: "x-bytspot-seller") }
        let (data, response) = try await client.urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SecureBandError.network }
        return try JSONDecoder().decode(type, from: Self.accepted(status: http.statusCode, data: data))
    }

    private func send<Value: Decodable>(_ type: Value.Type, path: String, json: [String: Any]) async throws -> Value {
        let (data, http) = try await post(path: path, json: json)
        return try JSONDecoder().decode(type, from: Self.accepted(status: http.statusCode, data: data))
    }

    func hostProfile() async throws -> NativeHostProfile { try await get(NativeHostProfile.self, path: Self.profilePath) }

    func welcomePages() async throws -> NativeWelcomePages { try await get(NativeWelcomePages.self, path: Self.welcomePagesPath) }

    func saveWelcomePage(_ draft: NativeWelcomeDraft) async throws -> NativeWelcomePage {
        struct Saved: Decodable { let page: NativeWelcomePage }
        return try await send(Saved.self, path: Self.welcomePagesPath, json: draft.jsonObject()).page
    }

    func businessBands() async throws -> [NativeBusinessBand] {
        struct List: Decodable { let bands: [NativeBusinessBand] }
        return try await get(List.self, path: Self.bandsPath).bands
    }

    static func activation(band: String, form: NativeHostItemForm, placeID: String) -> [String: Any] {
        var body: [String: Any] = ["band": band, "form": form.rawValue, "locationId": placeID]
        // A band must carry a tier. A stay has one kind of guest, so it is the plain one.
        if form == .band { body["tier"] = "green" }
        return body
    }

    func activate(band: String, form: NativeHostItemForm, placeID: String) async throws {
        struct Activated: Decodable { let band: NativeBusinessBand }
        _ = try await send(Activated.self, path: Self.activatePath, json: Self.activation(band: band, form: form, placeID: placeID))
    }

    func payoutLink() async throws -> URL {
        struct Handoff: Decodable { let url: URL }
        let url = try await send(Handoff.self, path: Self.payoutPath, json: ["returnTo": "app"]).url
        guard url.scheme == "https" else { throw SecureBandError.network }
        return url
    }

    /// A new access token for this sign-in, from the cookie the sign-in set. Nil once it has ended.
    func renewedToken() async -> String? {
        struct Renewed: Decodable { let accessToken: String }
        return try? await send(Renewed.self, path: Self.refreshPath, json: [:]).accessToken
    }

    func endSignIn() async { _ = try? await post(path: Self.signOutPath, json: [:]) }
}

extension NativeVendorSignInStore {
    /// Runs a business request. An access token lasts 15 minutes, less than a
    /// long form can take, so a lapsed one is renewed once. If the sign-in has
    /// ended, the host signs in again and finds the typed page as it was.
    func call<Value>(_ work: (NativeVendorAPI) async throws -> Value) async throws -> Value {
        guard case .signedIn(let business) = phase else { throw SecureBandError.signedOut }
        do {
            return try await work(scoped(to: business))
        } catch SecureBandError.signedOut {
            guard await renew(after: business), case .signedIn(let renewed) = phase else {
                endSession()
                throw SecureBandError.signedOut
            }
            return try await work(scoped(to: renewed))
        }
    }

    private func scoped(to business: VendorBusiness) -> NativeVendorAPI {
        var scoped = self.api
        scoped.accessToken = business.accessToken
        scoped.sellerID = business.sendsSellerHeader ? business.seller.id : nil
        return scoped
    }

    /// One renewal at a time: the server treats a second use of the same cookie as theft.
    private func renew(after business: VendorBusiness) async -> Bool {
        guard case .signedIn(let current) = phase, current.seller == business.seller else { return false }
        if current.accessToken != business.accessToken { return true }
        let task = renewal ?? Task { [api = self.api] in await api.renewedToken() }
        renewal = task
        let token = await task.value
        renewal = nil
        guard case .signedIn(let latest) = phase, latest.seller == business.seller else { return false }
        if latest.accessToken != business.accessToken { return true }
        guard let token, !token.isEmpty else { return false }
        phase = .signedIn(VendorBusiness(accessToken: token, seller: latest.seller, sendsSellerHeader: latest.sendsSellerHeader))
        return true
    }
}

/// The card itself, shown under the business name once a host is signed in.
@MainActor
struct NativeHostCard: View {
    private enum Sheet: Identifiable {
        case page(NativeWelcomeDraft)
        case codes(NativeWelcomePage)
        case items

        var id: String {
            switch self {
            case .page(let draft): return "page-\(draft.locationID)"
            case .codes(let page): return "codes-\(page.locationId)"
            case .items: return "items"
            }
        }
    }

    @ObservedObject var store: NativeVendorSignInStore
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var profile: NativeHostProfile?
    @State private var pages: NativeWelcomePages?
    @State private var bands: [NativeBusinessBand] = []
    @State private var loading = false
    @State private var openingStripe = false
    @State private var message = ""
    @State private var sheet: Sheet?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let profile, let pages {
                if profile.showsHostCard {
                    welcome(profile, pages)
                    Divider().background(Color.white.opacity(0.2))
                    items(pages)
                    Divider().background(Color.white.opacity(0.2))
                    payouts(profile)
                }
            } else if loading {
                ProgressView().tint(NativeTheme.cyan).frame(maxWidth: .infinity, minHeight: 48)
            } else {
                button("Try again", id: "native-host-card-retry") { Task { await load() } }
            }
            if !message.isEmpty {
                note(message, color: NativeTheme.orange).accessibilityIdentifier("native-host-card-message")
            }
        }
        .task { await load() }
        .onChange(of: scenePhase) { phase in if phase == .active { Task { await load() } } }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .page(let draft):
                NativeWelcomePageForm(store: store, first: draft) { saved in
                    pages?.pages.removeAll { $0.locationId == saved.locationId }
                    pages?.pages.append(saved)
                }
            case .codes(let page):
                NativeWelcomeCodesSheet(page: page)
            case .items:
                NativeHostItemsSheet(store: store, places: profile?.locations ?? [], bands: $bands)
            }
        }
        .accessibilityIdentifier("native-host-card")
    }

    private func welcome(_ profile: NativeHostProfile, _ pages: NativeWelcomePages) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Wi-Fi and welcome page", icon: "wifi")
            note("Guests scan one code to join your Wi-Fi and one to open your page. They don't need the app.")
            if profile.locations.isEmpty { note("Add your place at vendor.bytspot.app first.") }
            ForEach(profile.locations) { place in
                VStack(alignment: .leading, spacing: 6) {
                    Text(pages.page(for: place.id)?.title ?? place.label).font(.headline).foregroundColor(NativeTheme.textPrimary)
                    note([pages.statusLine(for: place.id), pages.page(for: place.id)?.viewsLine].compactMap { $0 }.joined(separator: " · "))
                    if let page = pages.page(for: place.id) {
                        button("Wi-Fi and page codes", id: "native-host-card-codes-\(place.id)", isPrimary: true) { sheet = .codes(page) }
                        button("Edit page", id: "native-host-card-edit-\(place.id)") { sheet = .page(store.drafts[place.id] ?? NativeWelcomeDraft(page: page)) }
                    } else {
                        button("Make a page", id: "native-host-card-make-\(place.id)", isPrimary: true) { sheet = .page(store.drafts[place.id] ?? NativeWelcomeDraft(place: place)) }
                    }
                }
            }
        }
    }

    private func items(_ pages: NativeWelcomePages) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Bands and tags", icon: "wave.3.right.circle.fill")
            note(NativeBusinessBand.countLine(bands))
            if !pages.approved {
                note("You can set them up once Bytspot approves your business.")
            } else if bands.contains(where: { $0.state != "lost" }) {
                note("Once set up, a tap opens your welcome page.")
                button("Set up a band or tag", id: "native-host-card-items") { sheet = .items }
            }
        }
    }

    private func payouts(_ profile: NativeHostProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Get paid", icon: "banknote.fill")
            note(profile.payoutLine)
            if let action = profile.payoutAction {
                note("You need this only to sell through Bytspot. The welcome page works without it.")
                button(openingStripe ? "Opening Stripe…" : action, id: "native-host-card-payouts") { Task { await openStripe() } }
                    .disabled(openingStripe)
            }
        }
    }

    private func heading(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon).font(.headline).foregroundColor(NativeTheme.textPrimary).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String, color: Color = NativeTheme.textSecondary) -> some View {
        Text(text).font(.subheadline).foregroundColor(color).fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ title: String, id: String, isPrimary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { NativeHostButtonLabel(title: title, isPrimary: isPrimary) }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
    }

    private func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let loadedProfile = try await store.call { try await $0.hostProfile() }
            guard loadedProfile.showsHostCard else { profile = loadedProfile; pages = NativeWelcomePages(pages: [], approved: false); return }
            let loadedPages = try await store.call { try await $0.welcomePages() }
            // Bands stay closed to a business Bytspot has not approved.
            let loadedBands = loadedPages.approved ? try await store.call { try await $0.businessBands() } : []
            profile = loadedProfile; pages = loadedPages; bands = loadedBands
            message = ""
        } catch {
            fail(error)
        }
    }

    private func openStripe() async {
        guard !openingStripe else { return }
        openingStripe = true
        defer { openingStripe = false }
        do {
            let url = try await store.call { try await $0.payoutLink() }
            message = ""
            openURL(url)
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        message = NativeHostCardCopy.message(for: error)
        // The card goes away with the sign-in, so the sign-in screen says why.
        if !store.isSignedIn { store.message = message }
    }
}

private struct NativeHostButtonLabel: View {
    let title: String
    var isPrimary = false

    var body: some View {
        Text(title).font(.headline)
            .foregroundColor(isPrimary ? .black : NativeTheme.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(isPrimary ? NativeTheme.cyan : Color.white.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

@MainActor
struct NativeWelcomePageForm: View {
    @ObservedObject var store: NativeVendorSignInStore
    let onSaved: (NativeWelcomePage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: NativeWelcomeDraft
    @State private var saving = false
    @State private var message = ""

    init(store: NativeVendorSignInStore, first: NativeWelcomeDraft, onSaved: @escaping (NativeWelcomePage) -> Void) {
        self.store = store
        self.onSaved = onSaved
        _draft = State(initialValue: first)
    }

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("Anyone with the link can read this page. Send door codes and lockbox codes to your guest privately, not here.")) {
                    TextField("Name guests see", text: $draft.title)
                    Toggle("Guests can open this page", isOn: $draft.published)
                }
                box("Welcome note", text: $draft.welcome)
                box("Check-in", text: $draft.checkIn)
                box("House rules", text: $draft.houseRules)
                box("Check-out", text: $draft.checkOut)
                Section(header: Text("Phone guests can call")) {
                    TextField("Phone number", text: $draft.phone).keyboardType(.phonePad)
                }
                Section(header: Text("Your favorite places nearby")) {
                    ForEach(draft.favorites.indices, id: \.self) { index in
                        VStack(alignment: .leading) {
                            TextField("Place name", text: favorite(index).name)
                            TextField("Why you like it", text: favorite(index).note).font(.subheadline)
                        }
                    }
                    .onDelete { draft.favorites.remove(atOffsets: $0) }
                    if draft.favorites.count < NativeWelcomeDraft.favoriteLimit {
                        Button("Add a place") { draft.favorites.append(NativeWelcomeFavorite()) }
                    }
                }
                if !message.isEmpty {
                    Section { Text(message).foregroundColor(NativeTheme.orange).accessibilityIdentifier("native-welcome-form-message") }
                }
            }
            .disabled(saving)
            .navigationTitle("Welcome page")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { store.drafts[draft.locationID] = nil; dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Saving…" : "Save") { Task { await save() } }.disabled(saving)
                        .accessibilityIdentifier("native-welcome-form-save")
                }
            }
        }
        .navigationViewStyle(.stack)
        .nativeStarfieldSheet()
        .interactiveDismissDisabled(saving)
        .onChange(of: draft) { store.drafts[$0.locationID] = $0 }
    }

    /// A row being deleted can be asked for once more, so a missing one reads as empty.
    private func favorite(_ index: Int) -> Binding<NativeWelcomeFavorite> {
        Binding(get: { draft.favorites.indices.contains(index) ? draft.favorites[index] : NativeWelcomeFavorite() },
                set: { if draft.favorites.indices.contains(index) { draft.favorites[index] = $0 } })
    }

    private func box(_ title: String, text: Binding<String>) -> some View {
        Section(header: Text(title)) {
            TextEditor(text: text).frame(minHeight: 80).accessibilityLabel(title)
        }
    }

    private func save() async {
        if let problem = draft.problem { message = problem; return }
        saving = true
        defer { saving = false }
        do {
            let sent = draft
            let page = try await store.call { try await $0.saveWelcomePage(sent) }
            store.drafts[draft.locationID] = nil
            onSaved(page)
            dismiss()
        } catch {
            message = NativeHostCardCopy.message(for: error)
            if !store.isSignedIn { store.message = message + " What you typed is kept." }
        }
    }
}

/// The codes a guest scans. The Wi-Fi details stay in this view: they are never
/// sent or saved, so the host types them again for a new card.
@MainActor
struct NativeWelcomeCodesSheet: View {
    let page: NativeWelcomePage
    @Environment(\.dismiss) private var dismiss
    @State private var wifi = NativeWifiDetails()
    @State private var message = ""

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("Bytspot never receives or saves the password. It goes only into the code, so anyone you give the card to can join. Use a guest network if your router has one.")) {
                    TextField("Wi-Fi name", text: $wifi.name)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                    TextField("Wi-Fi password", text: $wifi.password)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                    if let problem = wifi.problem { Text(problem).foregroundColor(NativeTheme.orange) }
                }
                if let code = wifi.code { codeSection("Join the Wi-Fi", value: code, detail: wifi.name) }
                if let link = page.link {
                    codeSection("Open the welcome page", value: link.absoluteString, detail: link.absoluteString)
                    Section {
                        Button("Print or share the card") { share(link) }
                            .disabled(wifi.problem != nil)
                            .accessibilityIdentifier("native-welcome-codes-share")
                        Link("See the page", destination: link)
                        if !message.isEmpty { Text(message).foregroundColor(NativeTheme.orange) }
                    }
                }
            }
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .nativeStarfieldSheet()
    }

    private func codeSection(_ title: String, value: String, detail: String) -> some View {
        Section(header: Text(title)) {
            VStack(spacing: 8) {
                Image(uiImage: NativePartyShareQR.image(value)).interpolation(.none).resizable().scaledToFit()
                    .frame(width: 180, height: 180).padding(10).background(Color.white)
                    .accessibilityLabel("\(title) code")
                Text(detail).font(.footnote).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func share(_ link: URL) {
        let card = NativeWelcomeCardImage.render(title: page.title, wifi: wifi, link: link)
        message = NativePartySharePresentation.share([card]) ? "" : "The card couldn't be shared. Try again."
    }
}

/// The printed card, drawn on white so it prints cleanly.
enum NativeWelcomeCardImage {
    static let size = CGSize(width: 1650, height: 1275)

    struct Code: Equatable {
        let title: String
        let detail: String
        let value: String
    }

    static func codes(wifi: NativeWifiDetails, link: URL) -> [Code] {
        let guide = "Check-in, house rules and places nearby"
        guard let join = wifi.code else { return [Code(title: "Open your guide", detail: guide, value: link.absoluteString)] }
        return [Code(title: "1. Join the Wi-Fi", detail: wifi.name, value: join),
                Code(title: "2. Open your guide", detail: guide, value: link.absoluteString)]
    }

    static func render(title: String, wifi: NativeWifiDetails, link: URL) -> UIImage {
        let codes = Self.codes(wifi: wifi, link: link)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            draw("Welcome to \(title)", font: .systemFont(ofSize: 72, weight: .bold), in: CGRect(x: 90, y: 90, width: size.width - 180, height: 180))
            draw("Point your phone camera at a code.", font: .systemFont(ofSize: 38), in: CGRect(x: 90, y: 290, width: size.width - 180, height: 60))
            let side: CGFloat = 520
            let gap: CGFloat = 160
            let total = CGFloat(codes.count) * side + CGFloat(codes.count - 1) * gap
            for (index, code) in codes.enumerated() {
                let x = (size.width - total) / 2 + CGFloat(index) * (side + gap)
                context.cgContext.interpolationQuality = .none
                NativePartyShareQR.image(code.value).draw(in: CGRect(x: x, y: 400, width: side, height: side))
                draw(code.title, font: .systemFont(ofSize: 44, weight: .bold), in: CGRect(x: x - 60, y: 950, width: side + 120, height: 60))
                draw(code.detail, font: .systemFont(ofSize: 34), in: CGRect(x: x - 60, y: 1015, width: side + 120, height: 100))
            }
            draw("Bytspot", font: .systemFont(ofSize: 34, weight: .semibold), in: CGRect(x: 90, y: 1170, width: size.width - 180, height: 50))
        }
    }

    private static func draw(_ text: String, font: UIFont, in rect: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        (text as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: font, .foregroundColor: UIColor.black, .paragraphStyle: paragraph], context: nil)
    }
}

/// Sets up one item per hold: it is turned on for the place, then its chip is secured.
@MainActor
struct NativeHostItemsSheet: View {
    @ObservedObject var store: NativeVendorSignInStore
    let places: [NativeHostProfile.Place]
    @Binding var bands: [NativeBusinessBand]
    @Environment(\.dismiss) private var dismiss
    @State private var placeID = ""
    @State private var form: NativeHostItemForm = .tag
    @State private var reader: NativeHostBandReader?
    @State private var message = ""
    @State private var failed = false

    private var chosenPlace: String? { places.contains { $0.id == placeID } ? placeID : places.first?.id }

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("Hold one item against the top of your iPhone until it says it's ready. After that, a guest's tap opens your welcome page.")) {
                    if places.count > 1 {
                        Picker("Place", selection: Binding(get: { chosenPlace ?? "" }, set: { placeID = $0 })) {
                            ForEach(places) { Text($0.label).tag($0.id) }
                        }
                    }
                    Picker("Type", selection: $form) {
                        ForEach(NativeHostItemForm.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if NativeSecureBandReader.isAvailable, let place = chosenPlace {
                        Button("Set up a \(form.title.lowercased())") { begin(place) }
                            .accessibilityIdentifier("native-host-items-begin")
                    } else if chosenPlace == nil {
                        Text("Add your place at vendor.bytspot.app first.")
                    } else {
                        Text("This iPhone can't read NFC, so it can't set up bands or tags.")
                    }
                    if !message.isEmpty {
                        Text(message).foregroundColor(failed ? NativeTheme.orange : NativeTheme.emerald)
                            .accessibilityIdentifier("native-host-items-message")
                    }
                }
                Section(header: Text("Yours")) {
                    ForEach(bands.filter { $0.state != "lost" }) { band in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(band.serial).font(.body.monospacedDigit())
                                if let place = band.place { Text(place).font(.footnote).foregroundColor(NativeTheme.textSecondary) }
                            }
                            Spacer()
                            Text(band.isReady ? "Ready" : "Not set up").font(.subheadline)
                                .foregroundColor(band.isReady ? NativeTheme.emerald : NativeTheme.textSecondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .navigationTitle("Bands and tags")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .nativeStarfieldSheet()
    }

    private func begin(_ placeID: String) {
        message = ""
        let store = self.store
        let form = self.form
        let reader = NativeHostBandReader(prompt: "Hold the \(form.title.lowercased()) against the top of your iPhone.", handle: { item, progress in
            try await store.call { try await $0.activate(band: item.link, form: form, placeID: placeID) }
            let relay = SecureBandRelay(send: item.send, post: { request in
                try await store.call { try await $0.secure(request) }
            }, progress: { _ in progress.say("Setting it up… keep holding it still.") })
            return "\(try await relay.run(band: item.link, uid: item.uid).serial) is ready."
        }, onDone: { answer, failure in
            failed = failure != nil
            message = failure ?? answer ?? ""
            guard store.isSignedIn else { store.message = message; return }
            if answer != nil { Task { await reload() } }
        })
        self.reader = reader
        reader.begin()
    }

    private func reload() async {
        if let loaded = try? await store.call({ try await $0.businessBands() }) { bands = loaded }
    }
}

/// The welcome page a tapped band or tag opens.
struct NativeTagWelcome: Equatable {
    static let path = "/welcome/tag"

    let title: String
    let url: URL

    /// Only a tapped chip's link carries a fresh code. A number alone opens nothing, so it isn't asked about.
    static func isTap(_ url: URL) -> Bool {
        let names = Set((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map(\.name))
        return names.isSuperset(of: ["picc_data", "cmac"])
    }

    static func parse(status: Int, data: Data) -> NativeTagWelcome? {
        guard status == 200, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let title = object["title"] as? String, !title.isEmpty,
              let url = NativePartyShareLink.url(from: object["url"] as? String) else { return nil }
        return NativeTagWelcome(title: title, url: url)
    }

    static func load(_ link: URL, client: BytspotAPIClient = BytspotAPIClient()) async -> NativeTagWelcome? {
        guard isTap(link), let body = try? JSONSerialization.data(withJSONObject: ["link": link.absoluteString]),
              let request = try? client.makeRequest(path: path, method: "POST", body: body),
              let (data, response) = try? await client.urlSession.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return parse(status: http.statusCode, data: data)
    }
}
