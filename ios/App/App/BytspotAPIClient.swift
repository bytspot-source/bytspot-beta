import CryptoKit
import DeviceCheck
import Foundation
import MapKit

struct BytspotAPIClient {
    enum APIError: Error {
        case invalidURL
        case invalidResponse
        case server(status: Int, body: String)
    }

    var baseURL: URL = configuredBaseURL
    var tokenProvider: () -> String? = { nil }
    var urlSession: URLSession = .shared
    /// A write bound to one credential must not replay a 401 with the next account's token.
    private(set) var allowsSessionRenewal = true

    func pinned(to credential: String) -> Self {
        var copy = self
        copy.tokenProvider = { credential }
        copy.allowsSessionRenewal = false
        return copy
    }

    /// Installed at launch. Given a token the server refused, returns a renewed
    /// one to retry with, or nil when there is none.
    nonisolated(unsafe) static var sessionRenewer: ((String) async -> String?)?

    private static var configuredBaseURL: URL {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["BYT_API_BASE_URL"],
           let url = URL(string: raw), url.scheme?.lowercased() == "https" {
            return url
        }
        #endif
        return URL(string: "https://bytspot-api.onrender.com")!
    }

    func makeRequest(path: String, method: String = "GET", body: Data? = nil) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: baseURL) else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = path == NativeLiveContentV2Contract.partyCoverRoute ? 90 : 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // REA P5/X5: lets the API keep web-only purchases (Platinum) off iOS. Not a security boundary.
        request.setValue("ios", forHTTPHeaderField: "X-Bytspot-Client")
        if let token = tokenProvider(), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// A 401 on a request that carried a token is retried once with a renewed
    /// token, so a lapsed access token never reaches the screen.
    func data(path: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        let request = try makeRequest(path: path, method: method, body: body)
        let (data, http) = try await send(request)
        if allowsSessionRenewal, http.statusCode == 401, let renewer = Self.sessionRenewer, let refused = Self.bearerToken(in: request),
           let renewed = await renewer(refused), renewed != refused {
            var retry = request
            retry.setValue("Bearer \(renewed)", forHTTPHeaderField: "Authorization")
            let (retryData, retryHTTP) = try await send(retry)
            return try Self.checked(retryData, retryHTTP)
        }
        return try Self.checked(data, http)
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        return (data, http)
    }

    private static func checked(_ data: Data, _ http: HTTPURLResponse) throws -> Data {
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.server(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    /// Bind the citation to a reviewed revision, never the mutable vendor media route.
    /// The server rechecks review authority at fetch time and serves it no-store.
    func conciergeMenuURL(_ raw: String, dishID: String, revision: String) -> URL? {
        guard NativeConciergeCard.MenuEvidence.validID(dishID),
              revision.range(of: #"^[1-9][0-9]*\z"#, options: .regularExpression) != nil,
              raw.utf8.count <= 4_096, !raw.contains("\\"), !raw.contains("%"),
              raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let parts = URLComponents(string: raw),
              let base = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased(), !host.isEmpty,
              scheme == "https" || (scheme == "http" && host == "localhost"),
              scheme == base.scheme?.lowercased(), host == base.host?.lowercased(),
              (parts.port ?? (scheme == "https" ? 443 : 80)) == (base.port ?? (scheme == "https" ? 443 : 80)),
              parts.user == nil, parts.password == nil, base.user == nil, base.password == nil,
              parts.query == nil, parts.fragment == nil,
              base.query == nil, base.fragment == nil,
              base.path.isEmpty || base.path == "/",
              parts.percentEncodedPath == "/media/menu-evidence/\(dishID)/\(revision)" else { return nil }
        var expected = base
        expected.path = "/media/menu-evidence/\(dishID)/\(revision)"
        // Compare spelling too: alternate ports, escaping and normalization are not canonical.
        guard let url = expected.url, raw == url.absoluteString else { return nil }
        return url
    }

    static func bearerToken(in request: URLRequest) -> String? {
        guard let header = request.value(forHTTPHeaderField: "Authorization"), header.hasPrefix("Bearer ") else { return nil }
        let token = String(header.dropFirst("Bearer ".count))
        return token.isEmpty ? nil : token
    }

    func json(path: String, method: String = "GET", body: Data? = nil) async throws -> Any {
        try JSONSerialization.jsonObject(with: try await data(path: path, method: method, body: body))
    }

    func trpcPayload(path: String, method: String = "GET", input: [String: Any]? = nil) async throws -> Any {
        let body = try input.map(Self.trpcMutationBody)
        return Self.unwrapTRPCData(try await json(path: path, method: method, body: body))
    }

    static func trpcMutationBody(_ input: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: input)
    }

    func trpcQueryPayload(path: String, input: [String: Any]) async throws -> Any {
        Self.unwrapTRPCData(try await json(path: Self.trpcQueryPath(path, input: input)))
    }

    func trpcDecode<T: Decodable>(_ type: T.Type, path: String, method: String = "GET", input: [String: Any]? = nil) async throws -> T {
        let payload = try await trpcPayload(path: path, method: method, input: input)
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func unwrapTRPCData(_ value: Any) -> Any {
        guard let dict = value as? [String: Any] else { return value }
        if let result = dict["result"] { return unwrapTRPCData(result) }
        if let data = dict["data"] as? [String: Any] {
            if let json = data["json"] { return json }
            return unwrapTRPCData(data)
        }
        return value
    }

    static func trpcQueryPath(_ path: String, input: [String: Any]) throws -> String {
        let inputData = try JSONSerialization.data(withJSONObject: input)
        var components = URLComponents()
        components.path = path
        components.queryItems = [URLQueryItem(name: "input", value: String(data: inputData, encoding: .utf8) ?? "")]
        return components.string ?? path
    }
}

/// Release A is discovery only. Neither model prose nor a card grants commerce authority.
enum NativeConciergeContract {
    static let path = "/trpc/concierge.discover"
    static let maximumMessages = 10
    static let maximumMessageLength = 2_000
    static let locationRequired = "Name a city or neighborhood, or share your location for places near you."

    static func realCoordinate(_ location: NativeLocationCoordinate?) -> NativeLocationCoordinate? {
        guard let location, !location.isFallback,
              NativeVenueSummary.hasValidMapCoordinate(latitude: location.latitude, longitude: location.longitude) else { return nil }
        return location
    }

    /// Bound UTF-16 too, matching the API's JavaScript string limit without splitting a character.
    static func boundedMessage(_ text: String, limit: Int = maximumMessageLength) -> String {
        var result = ""
        var count = 0
        for character in text.trimmingCharacters(in: .whitespacesAndNewlines) {
            let size = String(character).utf16.count
            guard count + size <= limit else { break }
            result.append(character)
            count += size
        }
        return result
    }

    /// Discovery is not a check-in: a reasonably recent area fix is sufficient.
    static func searchCoordinate(location: CLLocation?, authorized: Bool, now: Date = Date()) -> NativeLocationCoordinate? {
        guard authorized, let location, (0...900).contains(now.timeIntervalSince(location.timestamp)),
              (0...1_000).contains(location.horizontalAccuracy) else { return nil }
        return realCoordinate(NativeLocationCoordinate(latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude, isFallback: false))
    }

    /// Keep the search origin through normal GPS jitter; a move over 250 m starts a new scope.
    static func stableOrigin(_ coordinate: NativeLocationCoordinate?, previous: NativeLocationCoordinate?) -> NativeLocationCoordinate? {
        guard let coordinate = realCoordinate(coordinate) else { return nil }
        guard let previous = realCoordinate(previous) else { return coordinate }
        let origin = CLLocation(latitude: previous.latitude, longitude: previous.longitude)
        let current = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return origin.distance(from: current) <= 250 ? previous : coordinate
    }

    static func exactIdentity(_ value: String) -> Bool {
        !value.isEmpty && value.utf16.count <= 512 &&
            value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    }
}

/// Phase 5: a photo only suggests dish names. The guest confirms a name, which then uses the text search.
enum NativeDishPhotoContract {
    static let path = "/trpc/concierge.identifyDish"
    static let maximumBytes = 600_000
    static let maximumNameLength = 60
    static let disclosure = "Bytspot sends this photo to OpenAI to suggest dish names. Bytspot does not save the photo."

    static func requestBody(jpeg: Data) throws -> Data {
        guard jpeg.count > 3, jpeg.count <= maximumBytes,
              jpeg.starts(with: [0xFF, 0xD8, 0xFF]) else { throw BytspotAPIClient.APIError.invalidResponse }
        return try JSONSerialization.data(withJSONObject: ["image": "data:image/jpeg;base64," + jpeg.base64EncodedString()])
    }

    static func validName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed == name && name.count <= maximumNameLength &&
            name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil &&
            name.rangeOfCharacter(from: CharacterSet(charactersIn: "<>@/:\\")) == nil
    }
}

/// Concierge answers with Bytspot's own reader. Smarter answers is the guest's opt-in to OpenAI.
enum NativeConciergeSmarterAnswers {
    static let key = "bytspot_concierge_smarter_answers"
    static let title = "Smarter answers"
    static let disclosure = "Sends your message text, not your location, to OpenAI to understand complex requests."

    static func isOn(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }
}

/// One-time, on-device permission before Smarter answers or the first dish photo.
/// Allow is remembered on this iPhone. Not now sends nothing and asks again next time.
enum NativeAIConsentFeature: String, Equatable {
    case concierge
    case dishPhoto

    var storageKey: String {
        switch self {
        case .concierge: return "bytspot_ai_consent_concierge"
        case .dishPhoto: return "bytspot_ai_consent_dish_photo"
        }
    }

    var promptTitle: String {
        switch self {
        case .concierge: return "Turn on Smarter answers?"
        case .dishPhoto: return "Send this photo to OpenAI?"
        }
    }

    var promptMessage: String {
        switch self {
        case .concierge:
            return NativeConciergeSmarterAnswers.disclosure
        case .dishPhoto:
            return NativeDishPhotoContract.disclosure
        }
    }
}

enum NativeAIConsentStore {
    static func hasAllowed(_ feature: NativeAIConsentFeature, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: feature.storageKey)
    }

    static func allow(_ feature: NativeAIConsentFeature, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: feature.storageKey)
    }
}

struct NativeDishIdentification: Decodable, Equatable {
    enum Status: String, Decodable { case identified, uncertain, notFood = "not_food", invalidPhoto = "invalid_photo", unavailable }
    enum Confidence: String, Decodable { case high, medium, low }
    struct Candidate: Decodable, Equatable, Hashable {
        let name: String
        let confidence: Confidence
    }
    let version: Int
    let status: Status
    let reply: String
    let candidates: [Candidate]

    private enum CodingKeys: String, CodingKey { case version, status, reply, candidates }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        status = try values.decode(Status.self, forKey: .status)
        reply = try values.decode(String.self, forKey: .reply)
        candidates = try values.decode([Candidate].self, forKey: .candidates)
        let names = candidates.map { $0.name.lowercased() }
        let shapeIsValid: Bool
        switch status {
        case .identified: shapeIsValid = candidates.first?.confidence == .high
        case .uncertain: shapeIsValid = true
        case .notFood, .invalidPhoto, .unavailable: shapeIsValid = candidates.isEmpty
        }
        guard version == 1, shapeIsValid, candidates.count <= 3, Set(names).count == names.count,
              candidates.allSatisfy({ NativeDishPhotoContract.validName($0.name) }),
              !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reply.count <= 300 else {
            throw DecodingError.dataCorruptedError(forKey: .candidates, in: values, debugDescription: "Invalid dish identification")
        }
    }
}

struct NativeConciergeMessage: Codable, Equatable {
    enum Role: String, Codable { case user, assistant }
    let role: Role
    let content: String
}

/// Saved avoid list and price ceiling. Sent with places.recommend and
/// concierge.discover; the server leaves out places that match an avoided
/// tag, or whose listed price is above the ceiling.
struct NativePreferenceFilter: Encodable, Equatable {
    static let avoidKey = "bytspot_pref_avoid"
    static let priceCeilingKey = "bytspot_pref_price_ceiling"
    static let avoidTags: [(id: String, label: String, icon: String)] = [
        ("nightclubs", "Night clubs", "music.note.house.fill"),
        ("bars", "Bars", "wineglass.fill"),
        ("live_music", "Live music", "music.mic"),
        ("sports_bars", "Sports bars", "sportscourt.fill"),
        ("fast_food", "Fast food", "takeoutbag.and.cup.and.straw.fill"),
        ("busy", "Busy places", "person.3.fill"),
    ]
    static let empty = NativePreferenceFilter(avoid: [], priceCeiling: nil)

    let avoid: [String]
    let priceCeiling: Int?

    init(avoid: [String], priceCeiling: Int?) {
        let known = Set(Self.avoidTags.map { $0.id })
        var seen = Set<String>()
        self.avoid = avoid.filter { known.contains($0) && seen.insert($0).inserted }
        self.priceCeiling = priceCeiling.flatMap { (1...4).contains($0) ? $0 : nil }
    }

    /// `avoid` is stored as comma-separated tags; a ceiling of 0 means none.
    init(storedAvoid: String, storedPriceCeiling: Int) {
        self.init(avoid: Self.avoidList(from: storedAvoid), priceCeiling: storedPriceCeiling)
    }

    static func saved(in defaults: UserDefaults = .standard) -> Self {
        Self(storedAvoid: defaults.string(forKey: avoidKey) ?? "", storedPriceCeiling: defaults.integer(forKey: priceCeilingKey))
    }

    static func avoidList(from stored: String) -> [String] {
        stored.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func storedAvoid(_ avoid: [String]) -> String {
        Self(avoid: avoid, priceCeiling: nil).avoid.joined(separator: ",")
    }

    var isEmpty: Bool { avoid.isEmpty && priceCeiling == nil }

    /// Words in a Bytspot venue's category, matching the server's
    /// services/preferenceFit, for the on-device Home fallback. Price is not
    /// known for these venues, so the ceiling never removes one.
    private static let categoryWords: [String: [String]] = [
        "nightclubs": ["nightclub", "night club", "club", "nightlife"],
        "bars": ["bar", "pub", "lounge", "cocktail", "brewery"],
        "live_music": ["live music", "concert", "karaoke"],
        "sports_bars": ["sports bar"],
        "fast_food": ["fast food"],
    ]

    func leavesOut(category: String, crowdLevel: Int?) -> Bool {
        let text = category.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        let words = " " + text.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }.joined(separator: " ") + " "
        return avoid.contains { tag in
            if tag == "busy" { return (crowdLevel ?? 0) >= 3 }
            return (Self.categoryWords[tag] ?? []).contains { words.contains(" \($0) ") }
        }
    }
    var requestKey: String { "\(avoid.joined(separator: ","))|\(priceCeiling ?? 0)" }

    /// Request body form. The ceiling is omitted when unset.
    var input: [String: Any] {
        var value: [String: Any] = ["avoid": avoid]
        if let priceCeiling { value["priceCeiling"] = priceCeiling }
        return value
    }
}

struct NativeConciergeBudget: Codable, Equatable {
    enum Basis: String, Codable { case total, each, ask }
    let amountCents: Int
    let basis: Basis
    var partySize: Int?
    let requests: [String]
    let days: Int?
    let transport: Bool
    let stay: Bool
    let flights: Bool
    let scope: String?

    var valid: Bool {
        (0...10_000_000).contains(amountCents) && (1...20).contains(partySize ?? 1)
            && (1...365).contains(days ?? 1) && requests.count <= 9 && requests.allSatisfy { !$0.isEmpty && $0.utf16.count <= 2000 }
            && (scope == nil || ["dining", "nightlife", "events", "coffee"].contains(scope ?? ""))
    }

    func limit(size: Int) -> Int { basis == .each ? amountCents * size : amountCents }
}

struct NativeConciergeCost: Decodable, Equatable {
    enum Source: String, Decodable { case listing, ticket, google, free }
    let source: Source
    let label: String
    let unitCents: Int
    let extrasCents: Int

    var valid: Bool {
        !label.isEmpty && label.utf16.count <= 240 && (0...10_000_000).contains(unitCents)
            && (0...10_000_000).contains(extrasCents) && (source != .free || unitCents == 0)
    }
}

struct NativeConciergeRequest: Encodable, Equatable {
    enum InputError: Error { case needsLocation, invalidMessages }
    struct Location: Encodable, Equatable { let lat: Double; let lng: Double }
    struct QuizAnswers: Encodable, Equatable {
        let vibe: String?
        let walk: String?
        let group: String?

        init(vibe: String?, walk: String?, crew: String?) {
            func clean(_ value: String?) -> String? {
                let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return text.isEmpty ? nil : NativeConciergeContract.boundedMessage(text, limit: 40)
            }
            self.vibe = clean(vibe)
            self.walk = clean(walk)
            self.group = clean(crew)
        }

        static func saved(in defaults: UserDefaults = .standard) -> Self {
            Self(vibe: defaults.string(forKey: NativeLaunchPersonalizationStorage.vibeKey),
                 walk: defaults.string(forKey: NativeLaunchPersonalizationStorage.walkKey),
                 crew: defaults.string(forKey: NativeLaunchPersonalizationStorage.crewKey))
        }
    }

    let messages: [NativeConciergeMessage]
    /// Omitted when the guest has not shared a location; the server then plans where they say.
    let location: Location?
    let quizAnswers: QuizAnswers
    /// Omitted when nothing is avoided and there is no ceiling.
    let preferences: NativePreferenceFilter?
    /// Sent only when the guest turned on Smarter answers; omitted, the server uses no AI.
    let smarter: Bool?
    let budgetContext: NativeConciergeBudget?
    /// This version shows event cards, so the server sends events as data instead of text.
    let showsEvents: Bool

    init(messages: [NativeConciergeMessage], location: NativeLocationCoordinate?, quizAnswers: QuizAnswers,
         preferences: NativePreferenceFilter = .empty, smarter: Bool = false, budgetContext: NativeConciergeBudget? = nil) throws {
        self.budgetContext = budgetContext
        showsEvents = true
        // No location is allowed. A supplied one must be a real fix, never a fallback point.
        let coordinate = NativeConciergeContract.realCoordinate(location)
        if location != nil, coordinate == nil { throw InputError.needsLocation }
        let bounded = messages.suffix(NativeConciergeContract.maximumMessages).map {
            NativeConciergeMessage(role: $0.role, content: NativeConciergeContract.boundedMessage($0.content))
        }
        guard bounded.last?.role == .user, bounded.allSatisfy({ !$0.content.isEmpty }) else { throw InputError.invalidMessages }
        self.messages = bounded
        self.location = coordinate.map { Location(lat: $0.latitude, lng: $0.longitude) }
        self.quizAnswers = quizAnswers
        self.preferences = preferences.isEmpty ? nil : preferences
        self.smarter = smarter ? true : nil
    }
}

/// Phase 6: the only actions Concierge may offer. Each runs on this device after the guest approves it.
enum NativeConciergeAction: Equatable, Hashable {
    case directions
    case website
    case bookTable(url: URL, label: String)
    /// Phase 7: adds the place to a Plan the guest chooses, as a details-only reference.
    case addToPlan
    case save

    var type: String {
        switch self {
        case .directions: return "directions"
        case .website: return "website"
        case .bookTable: return "book_table"
        case .addToPlan: return "add_to_plan"
        case .save: return "save"
        }
    }

    /// Unknown or malformed entries are dropped, so a card can never gain an action this build does not support.
    static func decode(_ fields: [String: String]) -> NativeConciergeAction? {
        switch fields["type"] ?? "" {
        case "directions" where fields.count == 1: return .directions
        case "website" where fields.count == 1: return .website
        case "save" where fields.count == 1: return .save
        case "add_to_plan" where fields.count == 1: return .addToPlan
        case "book_table" where Set(fields.keys) == ["type", "provider", "label", "url"]:
            guard let booking = NativeVenueDetailsDTO.tableBooking(["provider": fields["provider"] ?? "", "url": fields["url"] ?? ""]),
                  booking.label == fields["label"] else { return nil }
            return .bookTable(url: booking.url, label: booking.label)
        default: return nil
        }
    }
}

struct NativeConciergeProposal: Equatable {
    let type: String
    let cardId: String
}

/// A Plan Concierge proposes from shown cards. Nothing is saved until the guest
/// chooses Make it a Plan; the app then uses plans.create and plans.attach.
struct NativeConciergeProposedPlan: Decodable, Equatable {
    struct Stop: Decodable, Equatable {
        let cardId: String
        let needKind: String
        let title: String
    }
    let title: String
    let intent: String
    let needs: [String]
    let partySize: Int?
    struct Area: Decodable, Equatable {
        let label: String
        let lat: Double
        let lng: Double
        /// The IANA zone the area keeps. Older servers omit it.
        var timeZone: String? = nil
    }
    let stops: [Stop]
    let openNeeds: [String]
    /// The named area the stops were searched around. Older servers omit it.
    let area: Area?

    /// Same rules as the server schema, checked against the cards this response shows.
    func isValid(for cards: [NativeConciergeCard]) -> Bool {
        let stated = stops.map(\.needKind) + openNeeds
        let text = { (value: String, limit: Int) in
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf16.count <= limit
        }
        return text(title, 80) && text(intent, 280)
            && (1...3).contains(needs.count) && (1...3).contains(stops.count) && openNeeds.count <= 3
            && needs.allSatisfy { text($0, 40) } && Set(needs).count == needs.count
            && Set(stated).count == stated.count && Set(stated) == Set(needs)
            && Set(stops.map(\.cardId)).count == stops.count
            && stops.allSatisfy { stop in text(stop.title, 120) && cards.contains { $0.id == stop.cardId } }
            && partySize.map { (1...20).contains($0) } ?? true
            && area.map { text($0.label, 80) && NativePlanPlace(label: $0.label, latitude: $0.lat, longitude: $0.lng) != nil } ?? true
    }

    func card(for stop: Stop, in cards: [NativeConciergeCard]) -> NativeConciergeCard? {
        cards.first { $0.id == stop.cardId }
    }
}

struct NativeConciergeCard: Decodable, Identifiable, Equatable {
    enum Kind: String, Decodable { case venue, place }
    enum Source: String, Decodable { case bytspot, google, googleStale = "google-stale" }
    enum Capability: String, Decodable { case details }

    /// Only a reviewed listing, not availability, dietary safety or fulfillment authority.
    struct MenuEvidence: Decodable, Equatable {
        static let apiBaseURLKey = CodingUserInfoKey(rawValue: "conciergeAPIBaseURL")!
        let dishId: String
        let revision: String
        let dishName: String
        let source: String
        let mediaId: String
        let sourceUrl: URL
        let reviewedAt: Date
        let expiresAt: Date
        let retrievedAt: Date

        init(from decoder: Decoder) throws {
            let fields = try decoder.singleValueContainer().decode([String: String].self)
            guard Set(fields.keys) == Set(["dishId", "revision", "dishName", "source", "mediaId", "sourceUrl", "reviewedAt", "expiresAt", "retrievedAt"]),
                  let dishID = fields["dishId"], Self.validID(dishID),
                  let revision = fields["revision"],
                  let dish = fields["dishName"], !dish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  dish.utf16.count <= 300, dish.rangeOfCharacter(from: .controlCharacters) == nil,
                  fields["source"] == "vendor_menu", let mediaID = fields["mediaId"], Self.validID(mediaID),
                  let rawURL = fields["sourceUrl"],
                  let reviewed = Self.timestamp(fields["reviewedAt"]),
                  let expires = Self.timestamp(fields["expiresAt"]),
                  let retrieved = Self.timestamp(fields["retrievedAt"]),
                  reviewed <= retrieved, retrieved < expires,
                  expires.timeIntervalSince(reviewed) <= 30 * 24 * 60 * 60 else {
                throw BytspotAPIClient.APIError.invalidResponse
            }
            var client = BytspotAPIClient()
            if let baseURL = decoder.userInfo[Self.apiBaseURLKey] as? URL { client.baseURL = baseURL }
            guard let url = client.conciergeMenuURL(rawURL, dishID: dishID, revision: revision) else {
                throw BytspotAPIClient.APIError.invalidResponse
            }
            self.dishId = dishID
            self.revision = revision
            dishName = dish
            source = "vendor_menu"
            mediaId = mediaID
            sourceUrl = url
            reviewedAt = reviewed
            expiresAt = expires
            retrievedAt = retrieved
        }

        static func validID(_ value: String) -> Bool {
            value.range(of: #"^[A-Za-z0-9_-]{1,64}\z"#, options: .regularExpression) != nil
        }

        private static func timestamp(_ raw: String?) -> Date? {
            guard let raw, raw.utf8.count <= 40,
                  raw.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]{1,9})?(Z|[+-]([01][0-9]|2[0-3]):[0-5][0-9])\z"#, options: .regularExpression) != nil else { return nil }
            // Reject impossible calendar dates rather than accepting formatter rollover.
            let calendar = DateFormatter()
            calendar.locale = Locale(identifier: "en_US_POSIX")
            calendar.calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)
            calendar.dateFormat = "yyyy-MM-dd"
            calendar.isLenient = false
            let day = String(raw.prefix(10))
            guard let parsedDay = calendar.date(from: day), calendar.string(from: parsedDay) == day else { return nil }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = raw.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
            guard let date = formatter.date(from: raw), date.timeIntervalSince1970.isFinite else { return nil }
            return date
        }

        func isCurrent(at now: Date) -> Bool {
            now.timeIntervalSince1970.isFinite && retrievedAt <= now && now < expiresAt
        }
    }

    let id: String
    let kind: Kind
    let placeId: String?
    let name: String
    let address: String
    let lat: Double
    let lng: Double
    let category: String
    let rating: Double?
    let isOpen: Bool?
    let photoUrl: String?
    let reasons: [String]
    let capability: Capability
    let source: Source
    let rail: String
    let menuEvidence: [MenuEvidence]
    let websiteUrl: String?
    let actions: [NativeConciergeAction]
    let cost: NativeConciergeCost?

    private enum CodingKeys: String, CodingKey {
        case id, kind, placeId, name, address, lat, lng, category, rating, isOpen, photoUrl, crowd, reasons, capability, source, rail, menuEvidence, websiteUrl, actions, cost
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        kind = try values.decode(Kind.self, forKey: .kind)
        placeId = try values.decode(String?.self, forKey: .placeId)
        name = try values.decode(String.self, forKey: .name)
        address = try values.decode(String.self, forKey: .address)
        lat = try values.decode(Double.self, forKey: .lat)
        lng = try values.decode(Double.self, forKey: .lng)
        category = try values.decode(String.self, forKey: .category)
        rating = try values.decode(Double?.self, forKey: .rating)
        isOpen = try values.decode(Bool?.self, forKey: .isOpen)
        photoUrl = try values.decode(String?.self, forKey: .photoUrl)
        reasons = try values.decode([String].self, forKey: .reasons)
        capability = try values.decode(Capability.self, forKey: .capability)
        source = try values.decode(Source.self, forKey: .source)
        rail = try values.decode(String.self, forKey: .rail)
        let price = try? values.decode(NativeConciergeCost.self, forKey: .cost)
        cost = price?.valid == true ? price : nil
        websiteUrl = try values.decodeIfPresent(String.self, forKey: .websiteUrl)
        // Version 1 servers predating evidence omit this field. Null is not an array.
        if values.contains(.menuEvidence) {
            menuEvidence = try values.decode([MenuEvidence].self, forKey: .menuEvidence)
        } else {
            menuEvidence = []
        }
        let safeWebsite = websiteUrl.flatMap(Self.safeWebsiteURL) != nil
        let hasPlaceID = placeId != nil
        if values.contains(.actions) {
            let raw = try values.decode([[String: String]].self, forKey: .actions)
            guard raw.count <= 5 else { throw BytspotAPIClient.APIError.invalidResponse }
            var seen = Set<String>()
            actions = raw.compactMap(NativeConciergeAction.decode).filter { action in
                guard seen.insert(action.type).inserted else { return false }
                if action == .website { return safeWebsite }
                if case .bookTable = action { return hasPlaceID }
                return true
            }
        } else {
            // Servers before Phase 6 omit actions; offer only the device actions that need no server fact.
            actions = [.directions] + (safeWebsite ? [.website] : []) + [.save]
        }
        guard menuEvidence.count <= 3,
              menuEvidence.isEmpty || (kind == .venue && source == .bytspot && rail == "eat_drink"),
              Set(menuEvidence.map { $0.dishId + ":" + $0.source }).count == menuEvidence.count,
              websiteUrl.map({ Self.safeWebsiteURL($0) != nil }) ?? true,
              try values.decodeNil(forKey: .crowd),
              NativeConciergeContract.exactIdentity(id),
              placeId.map({ $0.utf16.count <= 255 && NativeVenueDetailsDTO.exactGooglePlaceID($0) == $0 }) ?? (kind == .venue),
              (kind == .venue ? source == .bytspot : source != .bytspot),
              !id.hasPrefix("suggestion-"),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf16.count <= 300,
              address.utf16.count <= 1_000, !category.isEmpty, category.utf16.count <= 100,
              NativeDiscoverBookablePresentation.railTokens.contains(rail),
              NativeVenueSummary.hasValidMapCoordinate(latitude: lat, longitude: lng),
              rating.map({ $0.isFinite && (0...5).contains($0) }) ?? true,
              photoUrl.map({ $0.utf16.count <= 4_096 }) ?? true,
              reasons.count <= 3, reasons.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf16.count <= 400 }) else {
            throw BytspotAPIClient.APIError.invalidResponse
        }
    }

    /// Reuse Home's identity conversion, but do not reuse its permissive dictionary decoder.
    /// Project the validated server rail into details: legacy provider keyword matching
    /// would otherwise turn categories such as art_gallery into nightlife.
    /// The original provider category remains on this card; it grants no authority.
    /// Media, crowd, verified patches, check-in authority and bookable supply stay absent.
    var recommendedPlace: NativeRecommendedPlace {
        NativeRecommendedPlace(id: id, isBytspotVenue: kind == .venue, googlePlaceID: placeId,
            name: name, address: address, latitude: lat, longitude: lng, category: rail,
            rating: rating, isOpen: isOpen, photoURL: nil, crowd: nil, reasons: reasons)
    }

    var venueSummary: NativeVenueSummary {
        var venue = recommendedPlace.venueSummary(distance: "—")
        venue.sourceCategory = rail
        return venue
    }
    var isFoodCard: Bool { rail == "eat_drink" }

    func currentMenuEvidence(at now: Date) -> [MenuEvidence] {
        menuEvidence.filter { $0.isCurrent(at: now) }
    }

    func menuEvidenceNotice(at now: Date) -> String? {
        isFoodCard && currentMenuEvidence(at: now).isEmpty ? "Dish unconfirmed" : nil
    }

    var ratingLabel: String? {
        // Even a merged Bytspot card carries Google's overall place rating, never a dish rating.
        rating.map { String(format: "%@ %.1f out of 5",
            isFoodCard ? "Google restaurant rating" : "Google place rating", $0) }
    }

    var websiteURL: URL? { websiteUrl.flatMap(Self.safeWebsiteURL) }
    var websiteLabel: String { isFoodCard ? "Restaurant website" : "Place website" }

    /// A supplied business website is navigation only, not reviewed menu evidence.
    /// Reuse contact URL checks without weakening them for this cold-start field.
    static func safeWebsiteURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 4_096,
              raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let url = NativeVenueDetailsDTO.safeHTTPSURL(raw),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased() else { return nil }
        // Official websites must have a public DNS name. This also excludes IP literals
        // (including encoded/short IPv4 and IPv6), without a DNS lookup or extra fetch.
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let localSuffixes = ["localhost", "local", "internal", "lan", "home", "arpa"]
        guard host.utf8.count <= 253, labels.count >= 2,
              !localSuffixes.contains(String(labels.last ?? "")),
              labels.allSatisfy({ $0.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z"#, options: .regularExpression) != nil }),
              labels.last?.range(of: #"^[a-z][a-z0-9-]*\z"#, options: .regularExpression) != nil else { return nil }
        let sensitiveKeys = ["token", "secret", "password", "credential", "authorization", "apikey", "accesskey", "signature", "session"]
        guard !(parts.queryItems ?? []).contains(where: { item in
            let key = item.name.lowercased().filter { $0.isLetter || $0.isNumber }
            return ["auth", "code", "key", "sig"].contains(key) || sensitiveKeys.contains(where: { key.contains($0) })
        }) else { return nil }
        return url
    }

    var sourceLabel: String {
        switch source {
        case .bytspot: return "Bytspot listing"
        case .google: return "Google Places"
        case .googleStale: return "Google Places · cached; details may have changed"
        }
    }
}

/// A listed airport or terminal near the guest with a hand-checked flight link (Blade, Wheels Up).
struct NativeConciergeTravelOption: Equatable, Identifiable {
    static let flightProviders: Set<String> = ["blade", "wheelsup"]
    let placeID: String?
    let name: String
    let url: URL
    let label: String
    var id: String { "\(placeID ?? name)|\(url.absoluteString)" }

    init?(fields: [String: String?]) {
        guard let provider = fields["provider"] ?? nil, Self.flightProviders.contains(provider),
              let name = (fields["name"] ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, name.count <= 120,
              let booking = NativeVenueDetailsDTO.tableBooking(["provider": provider, "url": (fields["url"] ?? nil) ?? ""]),
              booking.label == (fields["label"] ?? nil) else { return nil }
        let placeID = fields["placeId"] ?? nil
        self.placeID = placeID.flatMap { NativeVenueDetailsDTO.exactGooglePlaceID($0) }
        self.name = name
        self.url = booking.url
        self.label = booking.label
    }
}

struct NativeConciergeResponse: Decodable, Equatable {
    enum Status: String, Decodable { case ready, needsLocation = "needs_location", unavailable, empty }
    let version: Int
    let reply: String
    let status: Status
    let cards: [NativeConciergeCard]
    /// Things on near the guest. Malformed rows are dropped.
    let events: [NativeConciergeEvent]
    let refinements: [String]
    /// Only a suggestion for one shown card action. The guest must still approve it.
    let proposal: NativeConciergeProposal?
    /// A Plan built from the shown cards. Dropped, not fatal, when it does not match them.
    let proposedPlan: NativeConciergeProposedPlan?
    /// Flights to the city a request is for. Only sent for another city; malformed entries are dropped.
    let travel: [NativeConciergeTravelOption]
    let budget: NativeConciergeBudget?
    private enum CodingKeys: String, CodingKey { case version, reply, status, cards, events, refinements, proposal, proposedPlan, travel, budget }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        reply = try values.decode(String.self, forKey: .reply)
        status = try values.decode(Status.self, forKey: .status)
        cards = try values.decode([NativeConciergeCard].self, forKey: .cards)
        events = status == .ready ? NativeConciergeEvent.list(try? values.decode([NativeConciergeEvent.Lossy].self, forKey: .events)) : []
        refinements = try values.decode([String].self, forKey: .refinements)
        let context = try? values.decode(NativeConciergeBudget.self, forKey: .budget)
        budget = context?.valid == true ? context : nil
        let decodedCards = cards
        let rawProposal = (try? values.decodeIfPresent([String: String].self, forKey: .proposal)) ?? nil
        if let rawProposal, Set(rawProposal.keys) == ["type", "cardId"], let type = rawProposal["type"],
           let cardID = rawProposal["cardId"], status == .ready,
           decodedCards.contains(where: { $0.id == cardID && $0.actions.contains { $0.type == type } }) {
            proposal = NativeConciergeProposal(type: type, cardId: cardID)
        } else {
            proposal = nil
        }
        let rawPlan = (try? values.decodeIfPresent(NativeConciergeProposedPlan.self, forKey: .proposedPlan)) ?? nil
        proposedPlan = status == .ready && proposal == nil && rawPlan?.isValid(for: decodedCards) == true ? rawPlan : nil
        let rawTravel = (try? values.decodeIfPresent([[String: String?]].self, forKey: .travel)) ?? nil
        travel = status == .ready ? Array((rawTravel ?? []).compactMap(NativeConciergeTravelOption.init(fields:)).prefix(3)) : []
        guard version == 1, !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              reply.utf16.count <= 8_000, cards.count <= 3,
              Set(cards.map(\.id)).count == cards.count,
              Set(cards.compactMap(\.placeId)).count == cards.compactMap(\.placeId).count,
              (status == .ready ? !(cards.isEmpty && events.isEmpty) : cards.isEmpty),
              refinements.count <= 4,
              refinements.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf16.count <= NativeConciergeContract.maximumMessageLength }) else {
            throw BytspotAPIClient.APIError.invalidResponse
        }
    }

    var proposedAction: (card: NativeConciergeCard, action: NativeConciergeAction)? {
        guard let proposal, let card = cards.first(where: { $0.id == proposal.cardId }),
              let action = card.actions.first(where: { $0.type == proposal.type }) else { return nil }
        return (card, action)
    }

    var actionableRefinements: [String] {
        guard status == .ready || status == .empty || status == .needsLocation else { return [] }
        var seen = Set<String>()
        return Array(refinements.filter { seen.insert($0).inserted }.prefix(3))
    }
}

struct NativeConciergeAPI {
    enum AccessError: Error { case signInRequired }
    let client: BytspotAPIClient

    func makeRequest(_ request: NativeConciergeRequest) throws -> URLRequest {
        guard let authorization = client.tokenProvider(),
              !authorization.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              authorization != "guest_session" else { throw AccessError.signInRequired }
        var scopedClient = client
        scopedClient.tokenProvider = { authorization }
        return try scopedClient.makeRequest(path: NativeConciergeContract.path, method: "POST", body: JSONEncoder().encode(request))
    }

    func discover(_ request: NativeConciergeRequest) async throws -> NativeConciergeResponse {
        try Task.checkCancellation()
        let urlRequest = try makeRequest(request)
        // This private conversation must never be replayed by the global 401 renewer
        // with another account's credentials. A failed request offers an explicit retry.
        let (data, response) = try await client.urlSession.data(for: urlRequest)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { throw BytspotAPIClient.APIError.invalidResponse }
        let payload = BytspotAPIClient.unwrapTRPCData(try JSONSerialization.jsonObject(with: data))
        return try decodeResponse(JSONSerialization.data(withJSONObject: payload))
    }

    func makeIdentifyDishRequest(jpeg: Data) throws -> URLRequest {
        guard let authorization = client.tokenProvider(),
              !authorization.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              authorization != "guest_session" else { throw AccessError.signInRequired }
        var scopedClient = client
        scopedClient.tokenProvider = { authorization }
        var request = try scopedClient.makeRequest(path: NativeDishPhotoContract.path, method: "POST",
                                                   body: NativeDishPhotoContract.requestBody(jpeg: jpeg))
        // Upload plus the server's 12 s provider limit.
        request.timeoutInterval = 20
        return request
    }

    /// Same rule as discover: never replayed by the global 401 renewer; the guest retries explicitly.
    func identifyDish(jpeg: Data) async throws -> NativeDishIdentification {
        try Task.checkCancellation()
        let urlRequest = try makeIdentifyDishRequest(jpeg: jpeg)
        let (data, response) = try await client.urlSession.data(for: urlRequest)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { throw BytspotAPIClient.APIError.invalidResponse }
        let payload = BytspotAPIClient.unwrapTRPCData(try JSONSerialization.jsonObject(with: data))
        return try JSONDecoder().decode(NativeDishIdentification.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    /// Pass the requesting client's origin into nested evidence decoders, including custom API bases.
    func decodeResponse(_ data: Data) throws -> NativeConciergeResponse {
        let decoder = JSONDecoder()
        decoder.userInfo[NativeConciergeCard.MenuEvidence.apiBaseURLKey] = client.baseURL
        return try decoder.decode(NativeConciergeResponse.self, from: data)
    }

    /// Opening chips. Location is omitted until the guest has a fresh fix.
    /// Same rule as discover: a 401 is not replayed by the global renewer.
    func makeSuggestionsRequest(location: NativeLocationCoordinate?, smarter: Bool = false) throws -> URLRequest {
        guard let authorization = client.tokenProvider(),
              !authorization.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              authorization != "guest_session" else { throw AccessError.signInRequired }
        var input: [String: Any] = [:]
        if let coordinate = NativeConciergeContract.realCoordinate(location) {
            input["location"] = ["lat": coordinate.latitude, "lng": coordinate.longitude]
        }
        if smarter { input["smarter"] = true }
        var scopedClient = client
        scopedClient.tokenProvider = { authorization }
        let path = try BytspotAPIClient.trpcQueryPath(NativeConciergeSuggestionsContract.path, input: input)
        return try scopedClient.makeRequest(path: path, method: "GET")
    }

    func suggestions(location: NativeLocationCoordinate?, smarter: Bool = false) async throws -> NativeConciergeSuggestions {
        try Task.checkCancellation()
        let urlRequest = try makeSuggestionsRequest(location: location, smarter: smarter)
        let (data, response) = try await client.urlSession.data(for: urlRequest)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { throw BytspotAPIClient.APIError.invalidResponse }
        let payload = BytspotAPIClient.unwrapTRPCData(try JSONSerialization.jsonObject(with: data))
        return try decodeSuggestions(JSONSerialization.data(withJSONObject: payload))
    }

    func decodeSuggestions(_ data: Data) throws -> NativeConciergeSuggestions {
        try JSONDecoder().decode(NativeConciergeSuggestions.self, from: data)
    }
}

/// Guest-facing words for concierge.suggestions. The server writes them.
/// A crowd word is shown only beside the exact typical sentence.
enum NativeConciergeSuggestionCopy {
    static let typicalNote = "Typical for this hour in Atlanta, not a live reading."
    static let planStory = "Plan the night. Send one link. Everyone's in."
    static let nightLabel = "Plan the night"
    static let nightPrompt = "Plan dinner and drinks tonight"
    static let crowdLabels = ["Chill", "Active", "Busy", "Packed"]
    private static let scarcity = #"\b(busy right now|live crowd|spots left)\b"#

    static func isTypicalHourLabel(_ value: String) -> Bool {
        value == "around this hour" ||
            value.range(of: #"^around (1[0-2]|[1-9]) (AM|PM)$"#, options: .regularExpression) != nil
    }

    static func claimsScarcity(_ text: String) -> Bool {
        text.range(of: scarcity, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Chip label, the typical level, when that level applies, and the sentence that says it is not live.
    static func disclosureLines(for suggestions: [NativeConciergeSuggestion]) -> [String] {
        var seen = Set<String>()
        return suggestions.flatMap { suggestion in
            [suggestion.crowdDisclosure, suggestion.primePathDisclosure].compactMap { $0 }
        }.filter { seen.insert($0).inserted }
    }
}

enum NativeConciergeSuggestionsContract {
    static let path = "/trpc/concierge.suggestions"
}

/// One opening chip. `prompt` is what a tap sends. `label` is what the chip shows.
struct NativeConciergeSuggestion: Decodable, Equatable, Identifiable {
    enum Destination: String, Decodable {
        case discover
        case conciergePlan = "concierge_plan"
        case sharePlan = "share_plan"
    }

    struct Typical: Decodable, Equatable {
        let category: String
        let level: Int
        let label: String
        let source: String
        let note: String
        let hourLabel: String
    }

    struct PrimePath: Decodable, Equatable {
        let consulted: Bool
        let confirmableNeeds: [String]
        let note: String?
    }

    let id: String
    let label: String
    let prompt: String
    let reason: String
    let destination: Destination
    let startsPlan: Bool
    let planId: String?
    let typical: Typical?
    let primePath: PrimePath

    /// The crowd word only when the server marked it typical and included the fixed sentence.
    var crowdDisclosure: String? {
        guard let typical, typical.source == "typical", typical.note == NativeConciergeSuggestionCopy.typicalNote,
              NativeConciergeSuggestionCopy.crowdLabels.contains(typical.label),
              !NativeConciergeSuggestionCopy.claimsScarcity(typical.label),
              !NativeConciergeSuggestionCopy.claimsScarcity(typical.hourLabel) else { return nil }
        let line = "\(label): \(typical.label) \(typical.hourLabel). \(typical.note)"
        return NativeConciergeSuggestionCopy.claimsScarcity(line) ? nil : line
    }

    /// The only sentence that may mention Prime Path. Nil means say nothing about it.
    var primePathDisclosure: String? {
        guard let note = primePath.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty,
              !NativeConciergeSuggestionCopy.claimsScarcity(note) else { return nil }
        return note
    }
}

struct NativeConciergeSuggestions: Decodable, Equatable {
    enum Status: String, Decodable { case ok, unavailable }
    enum Source: String, Decodable { case si, curated }

    struct Area: Decodable, Equatable {
        let label: String?
        let basis: String
        let sentence: String
    }

    struct When: Decodable, Equatable {
        let timezone: String
        let hour: Int
        let dayOfWeek: Int
        let weekday: String
    }

    struct PrimePath: Decodable, Equatable {
        let status: String
        let confirmableNeeds: [String]
    }

    let version: Int
    let status: Status
    let source: Source?
    let reply: String?
    let area: Area?
    let when: When?
    let primePath: PrimePath
    let suggestions: [NativeConciergeSuggestion]

    private enum CodingKeys: String, CodingKey {
        case version, status, source, reply, area, when, primePath, suggestions
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        status = try values.decode(Status.self, forKey: .status)
        source = try values.decodeIfPresent(Source.self, forKey: .source)
        reply = try values.decodeIfPresent(String.self, forKey: .reply)
        area = try values.decodeIfPresent(Area.self, forKey: .area)
        when = try values.decodeIfPresent(When.self, forKey: .when)
        primePath = try values.decode(PrimePath.self, forKey: .primePath)
        let decoded = try values.decode([NativeConciergeSuggestion].self, forKey: .suggestions)
        suggestions = decoded
        guard version == 1 else { throw BytspotAPIClient.APIError.invalidResponse }
        switch status {
        case .unavailable:
            guard source == nil, area == nil, when == nil, suggestions.isEmpty,
                  primePath.status == "unavailable", primePath.confirmableNeeds.isEmpty,
                  reply?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                throw BytspotAPIClient.APIError.invalidResponse
            }
        case .ok:
            guard source != nil, let area, let when, (1...3).contains(suggestions.count),
                  suggestions.first?.id == "plan_the_night",
                  suggestions.contains(where: \.startsPlan),
                  Set(suggestions.map(\.id)).count == suggestions.count,
                  when.timezone == "America/New_York", (0...23).contains(when.hour), (0...6).contains(when.dayOfWeek),
                  area.basis == "coordinates" || area.basis == "launch_market",
                  !area.sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  reply == nil,
                  primePath.status == "ok" || primePath.status == "unavailable",
                  primePath.status == "ok" || primePath.confirmableNeeds.isEmpty else {
                throw BytspotAPIClient.APIError.invalidResponse
            }
            for suggestion in suggestions {
                guard Self.suggestionIsHonest(suggestion) else { throw BytspotAPIClient.APIError.invalidResponse }
            }
        }
    }

    /// Drops a chip that would show a live crowd, a wait, or a Plan prompt that is not the one the server writes.
    private static func suggestionIsHonest(_ suggestion: NativeConciergeSuggestion) -> Bool {
        let text = { (value: String, limit: Int) in
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf16.count <= limit &&
                value.rangeOfCharacter(from: .controlCharacters) == nil
        }
        let knownIDs: Set<String> = ["plan_the_night", "coffee_nearby", "lunch_nearby", "dinner_nearby",
                                      "drinks_nearby", "events_nearby", "plan_a_show", "share_plan"]
        guard knownIDs.contains(suggestion.id),
              text(suggestion.id, 40), text(suggestion.label, 40), text(suggestion.prompt, 200), text(suggestion.reason, 320),
              !NativeConciergeSuggestionCopy.claimsScarcity(suggestion.reason),
              !NativeConciergeSuggestionCopy.claimsScarcity(suggestion.label) else { return false }
        if suggestion.id == "plan_the_night" {
            guard suggestion.prompt == NativeConciergeSuggestionCopy.nightPrompt,
                  suggestion.destination == .discover, suggestion.startsPlan, suggestion.planId == nil else { return false }
        }
        switch suggestion.destination {
        case .sharePlan:
            guard !suggestion.startsPlan, let planId = suggestion.planId, text(planId, 128), suggestion.typical == nil else { return false }
        case .discover, .conciergePlan:
            guard suggestion.planId == nil else { return false }
        }
        if let typical = suggestion.typical {
            guard typical.source == "typical", typical.note == NativeConciergeSuggestionCopy.typicalNote,
                  (1...4).contains(typical.level), NativeConciergeSuggestionCopy.crowdLabels.contains(typical.label),
                  ["coffee", "restaurant", "bar", "venue"].contains(typical.category),
                  NativeConciergeSuggestionCopy.isTypicalHourLabel(typical.hourLabel),
                  suggestion.reason.contains(typical.note),
                  !NativeConciergeSuggestionCopy.claimsScarcity(typical.hourLabel) else { return false }
        }
        if let note = suggestion.primePath.note {
            guard text(note, 240), !suggestion.primePath.confirmableNeeds.isEmpty,
                  !NativeConciergeSuggestionCopy.claimsScarcity(note) else { return false }
        } else if !suggestion.primePath.confirmableNeeds.isEmpty {
            return false
        }
        return true
    }
}

/// The server's curated list when no model ran and this device has no Plan history.
/// Crowd levels stay off until the server sends `source: "typical"`.
enum NativeConciergeSuggestionFallback {
    /// 2026-11-14T00:00:00Z, 7:00 PM in America/New_York. Matches the server fixture.
    static let fridayEvening = Date(timeIntervalSince1970: 1_794_614_400)
    static let fridayMorning = Date(timeIntervalSince1970: 1_794_574_800)
    static let fridayAfternoon = Date(timeIntervalSince1970: 1_794_596_400)
    static let saturdayLate = Date(timeIntervalSince1970: 1_794_643_200)

    private static let launchSentence = "Location wasn't shared, so this assumes the launch market, Midtown Atlanta."

    static func chips(now: Date = Date(), location: NativeLocationCoordinate? = nil) -> [NativeConciergeSuggestion] {
        let hour = NativeConciergeAtlantaClock.hour(now)
        let second: (id: String, label: String, prompt: String)
        switch hour {
        case 5..<11: second = (id: "coffee_nearby", label: "Coffee nearby", prompt: "Coffee nearby")
        case 11..<16: second = (id: "lunch_nearby", label: "Lunch nearby", prompt: "Lunch nearby")
        case 16..<21: second = (id: "dinner_nearby", label: "Dinner nearby", prompt: "Dinner nearby")
        default: second = (id: "drinks_nearby", label: "Drinks nearby", prompt: "Drinks nearby")
        }
        let area = areaSentence(location)
        return [
            make(id: "plan_the_night", label: NativeConciergeSuggestionCopy.nightLabel,
                 prompt: NativeConciergeSuggestionCopy.nightPrompt,
                 reason: "\(NativeConciergeSuggestionCopy.planStory) \(area)", startsPlan: true),
            make(id: second.id, label: second.label, prompt: second.prompt,
                 reason: "\(second.label). \(area)", startsPlan: false),
            make(id: "events_nearby", label: "Something to do", prompt: "Events nearby",
                 reason: "Something to do. \(area)", startsPlan: false),
        ]
    }

    /// Server chips when the query succeeded. The local list when it failed, was closed, or was malformed.
    static func resolved(_ response: NativeConciergeSuggestions?, now: Date = Date(), location: NativeLocationCoordinate? = nil) -> [NativeConciergeSuggestion] {
        let fallback = chips(now: now, location: location)
        guard let response, response.status == .ok, response.suggestions.first?.id == "plan_the_night" else { return fallback }
        var merged = response.suggestions
        for extra in fallback where merged.count < 3 && !merged.contains(where: { $0.id == extra.id }) {
            merged.append(extra)
        }
        return Array(merged.prefix(3))
    }

    private static func areaSentence(_ location: NativeLocationCoordinate?) -> String {
        guard let location = NativeConciergeContract.realCoordinate(location) else { return launchSentence }
        let meters = NativeConciergeAtlantaClock.meters(fromLat: location.latitude, lng: location.longitude,
                                                         toLat: 33.781, toLng: -84.3833)
        if meters <= 2_500 { return "Using the location you shared in Midtown." }
        if meters <= 25_000 { return "Using the location you shared in Atlanta." }
        return "Using the location you shared."
    }

    private static func make(id: String, label: String, prompt: String, reason: String, startsPlan: Bool) -> NativeConciergeSuggestion {
        NativeConciergeSuggestion(id: id, label: label, prompt: prompt, reason: reason, destination: .discover,
                                  startsPlan: startsPlan, planId: nil, typical: nil,
                                  primePath: .init(consulted: false, confirmableNeeds: [], note: nil))
    }
}

enum NativeConciergeAtlantaClock {
    static let timeZone = TimeZone(identifier: "America/New_York") ?? TimeZone(secondsFromGMT: -5 * 3_600)!

    static func hour(_ date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.component(.hour, from: date)
    }

    static func meters(fromLat: Double, lng: Double, toLat: Double, toLng: Double) -> Double {
        let radius = 6_371_000.0
        let lat1 = fromLat * .pi / 180
        let lat2 = toLat * .pi / 180
        let dLat = (toLat - fromLat) * .pi / 180
        let dLng = (toLng - lng) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLng / 2) * sin(dLng / 2)
        return 2 * radius * asin(min(1, sqrt(a)))
    }
}

/// What a tap does once the guest can search. Share chips open a Plan link.
/// Every other chip sends `prompt` to concierge.discover, never the label.
enum NativeConciergeSuggestionChoice: Equatable {
    case sent
    case needsSignIn
    case needsLocation
    case sharePlan(String)
    case ignored
}

enum NativeConciergeSuggestionAction: Equatable {
    case discover(prompt: String, notes: [String])
    case sharePlan(String)

    static func action(for suggestion: NativeConciergeSuggestion) -> Self? {
        switch suggestion.destination {
        case .sharePlan:
            guard let planID = suggestion.planId?.trimmingCharacters(in: .whitespacesAndNewlines), !planID.isEmpty else { return nil }
            return .sharePlan(planID)
        case .discover, .conciergePlan:
            let prompt = NativeConciergeContract.boundedMessage(suggestion.prompt)
            guard !prompt.isEmpty else { return nil }
            return .discover(prompt: prompt, notes: NativeConciergeSuggestionCopy.disclosureLines(for: [suggestion]))
        }
    }
}

/// The invite link a saved or existing Plan already uses.
struct NativeConciergePlanShareLink: Equatable {
    let message: String
    let url: URL
    var activityItems: [Any] { [message, url] }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.message == rhs.message && lhs.url == rhs.url }
}

enum NativeConciergePlanShare {
    static let savedFootnote = "Saving makes a Plan. Share its link from the next step."

    static func link(planID: String, title: String, joinToken: String?) -> NativeConciergePlanShareLink? {
        let trimmedID = planID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, trimmedID.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = NativePlanDisplay.inviteLink(planId: trimmedID, token: joinToken) else { return nil }
        let named = fallbackTitle(title)
        return NativeConciergePlanShareLink(message: NativePlanDisplay.inviteMessage(title: named), url: url)
    }

    /// A share chip's label is "Share {title}". The Plan title is what the invite should name.
    static func fallbackTitle(_ title: String) -> String {
        var named = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if named.hasPrefix("Share ") {
            named = String(named.dropFirst("Share ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return named.isEmpty ? "a plan" : named
    }
}

/// A fresh generation on EVERY invalidation prevents A → B → A from reviving A's old response.
/// No credential is stored here or used as a view/accessibility identifier.
struct NativeConciergeRequestGuard {
    struct Ticket: Equatable {
        fileprivate let generation: UUID
        let accountID: String
        let location: NativeLocationCoordinate?
    }
    private var generation = UUID()
    private var active: Ticket?

    mutating func invalidate() { generation = UUID(); active = nil }

    mutating func begin(accountID: String?, location: NativeLocationCoordinate?) -> Ticket? {
        invalidate()
        guard let accountID, NativeConciergeContract.exactIdentity(accountID) else { return nil }
        let real = NativeConciergeContract.realCoordinate(location)
        if location != nil, real == nil { return nil }
        let ticket = Ticket(generation: generation, accountID: accountID, location: real)
        active = ticket
        return ticket
    }

    func isCurrent(_ ticket: Ticket) -> Bool { active == ticket && generation == ticket.generation }

    /// An answer belongs to the question as asked. A location update or sign-in refresh during the
    /// search does not discard it; only a different account, a newer question or a cancel does.
    func accepts(_ ticket: Ticket, accountID: String?, isCancelled: Bool) -> Bool {
        !isCancelled && isCurrent(ticket) && accountID == ticket.accountID
    }
}

struct NativePushDeviceRegistration: Codable, Equatable {
    let token: String
    let environment: String
    let bundleId: String

    static let productionBundleID = "com.bytspot.app"

    static func production(token: String) -> NativePushDeviceRegistration? {
        guard let normalizedToken = NativePushService.normalizedToken(token) else { return nil }
        return NativePushDeviceRegistration(token: normalizedToken, environment: "production", bundleId: productionBundleID)
    }

    var input: [String: Any] {
        ["token": token, "environment": environment, "bundleId": bundleId]
    }
}

struct NativePushDeviceAPI {
    static let registerPath = "/trpc/push.registerIosDevice"
    static let unregisterPath = "/trpc/push.unregisterIosDevice"

    let client: BytspotAPIClient

    func register(_ registration: NativePushDeviceRegistration) async throws {
        _ = try await client.trpcPayload(path: Self.registerPath, method: "POST", input: registration.input)
    }

    func unregister(token: String) async throws {
        guard let normalizedToken = NativePushService.normalizedToken(token) else { return }
        _ = try await client.trpcPayload(path: Self.unregisterPath, method: "POST", input: ["token": normalizedToken])
    }
}

struct NativeUserProfileRecord: Codable, Equatable {
    var id: String?
    var email: String?
    var name: String?
    var phone: String?
    var profileImage: String?
    var address: String?
    var birthday: String?
}

struct NativeVehicleRecord: Codable, Equatable, Identifiable {
    var id: String
    var type: String
    var make: String
    var model: String
    var year: Int
    var color: String
    var licensePlate: String
    var photo: String?
    var vin: String?
    var transmissionType: String
    var trunkCategory: String

    var title: String { [String(year), make, model].filter { !$0.isEmpty }.joined(separator: " ") }
    var subtitle: String { "\(color.isEmpty ? "Color pending" : color) · Plate \(licensePlate.isEmpty ? "pending" : licensePlate)" }
}

struct NativePaymentMethodRecord: Codable, Equatable, Identifiable {
    var id: String
    var type: String
    var brand: String?
    var last4: String?
    var expiryMonth: String?
    var expiryYear: String?
    var isDefault: Bool

    var label: String { "\((brand ?? type).capitalized) •••• \(last4 ?? "")" }
    var detail: String { [expiryMonth, expiryYear].compactMap { $0 }.joined(separator: "/") }
}

struct NativePaymentSetupSession: Codable, Equatable {
    var url: String?

    var safeSetupURLString: String? { url.flatMap(Self.normalizedSetupURL) }

    static func normalizedSetupURL(_ candidate: String) -> String? {
        guard let url = URL(string: candidate.trimmingCharacters(in: .whitespacesAndNewlines)),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              isAllowedSetupHost(host) else { return nil }
        return url.absoluteString
    }

    private static func isAllowedSetupHost(_ host: String) -> Bool {
        host == "stripe.com" || host.hasSuffix(".stripe.com") || host == "bytspot.app" || host.hasSuffix(".bytspot.app") || host == "bytspot.com" || host.hasSuffix(".bytspot.com") || host == "bytspot-api.onrender.com"
    }
}

struct NativeSocialCircle: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var ownerUserId: String?
    var memberCount: Int
    var memberIDs: [String]
    var role: String

    var memberLabel: String { "\(memberCount) member\(memberCount == 1 ? "" : "s")" }

    static func normalizeSocialCircle(_ value: Any) -> NativeSocialCircle? {
        guard let row = value as? [String: Any] else { return nil }
        guard let id = cleanValue(row["id"] ?? row["groupId"]), let name = cleanValue(row["name"] ?? row["title"]) else { return nil }
        let rawMembers = (row["memberIds"] as? [Any]) ?? (row["memberIDs"] as? [Any]) ?? []
        let memberIDs = rawMembers.compactMap { member in
            cleanValue(member) ?? (member as? [String: Any]).flatMap { cleanValue($0["userId"] ?? $0["id"]) }
        }
        return NativeSocialCircle(id: id, name: name, ownerUserId: cleanValue(row["ownerUserId"]), memberCount: intValue(row["memberCount"] ?? row["membersCount"]) ?? memberIDs.count, memberIDs: memberIDs, role: cleanValue(row["role"]) ?? "member")
    }

    /// Create is always performed by the owner. Promote a missing/legacy role
    /// so swipe-to-delete is enabled on the row that just appeared.
    static func ownedByCreator(_ circle: NativeSocialCircle) -> NativeSocialCircle {
        guard circle.role != "owner" else { return circle }
        var owned = circle
        owned.role = "owner"
        return owned
    }

    static func normalizeSocialCircles(_ response: Any) -> [NativeSocialCircle] {
        rows(from: response, keys: ["groups", "circles", "items"]).compactMap(normalizeSocialCircle)
    }

    static func cleanValue(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let double = value as? Double { return Int(double) }
        if let string = value as? String { return Int(string) }
        return nil
    }

    static func rows(from response: Any, keys: [String]) -> [Any] {
        if let array = response as? [Any] { return array }
        guard let root = response as? [String: Any] else { return [] }
        for key in keys { if let array = root[key] as? [Any] { return array } }
        return []
    }
}

struct NativeSocialCircleSnapshot: Equatable {
    enum Source: String { case backend, fallback }

    var source: Source
    var groups: [NativeSocialCircle]

    static let empty = NativeSocialCircleSnapshot(source: .fallback, groups: [])

    var totalMembers: Int { groups.reduce(0) { $0 + $1.memberCount } }
    var summaryLine: String {
        if groups.isEmpty { return "Sign in to load private circles and trusted connections." }
        return "\(groups.count) circle\(groups.count == 1 ? "" : "s") · \(totalMembers) connection\(totalMembers == 1 ? "" : "s")"
    }
}

struct NativeSocialInvitation: Equatable, Identifiable {
    var id: String
    var direction: String
    var status: String
    var personID: String
    var personName: String
    var circleID: String?
    var circleName: String?

    static func normalize(_ value: Any) -> NativeSocialInvitation? {
        guard let row = value as? [String: Any] else { return nil }
        guard let id = NativeSocialCircle.cleanValue(row["id"] ?? row["inviteId"]) else { return nil }
        let direction = NativeSocialCircle.cleanValue(row["direction"])?.lowercased() == "incoming" || (row["incoming"] as? Bool) == true ? "incoming" : "outgoing"
        let person = (row["person"] as? [String: Any]) ?? (direction == "incoming" ? row["sender"] as? [String: Any] : row["recipient"] as? [String: Any]) ?? row
        guard let personID = NativeSocialCircle.cleanValue(person["userId"] ?? person["id"]) else { return nil }
        let circle = (row["group"] as? [String: Any]) ?? (row["circle"] as? [String: Any])
        return NativeSocialInvitation(id: id, direction: direction, status: NativeSocialCircle.cleanValue(row["status"])?.lowercased() ?? "pending", personID: personID, personName: NativeSocialCircle.cleanValue(person["name"] ?? person["displayName"]) ?? "Bytspot member", circleID: NativeSocialCircle.cleanValue(row["groupId"] ?? row["circleId"] ?? circle?["id"]), circleName: NativeSocialCircle.cleanValue(row["groupName"] ?? row["circleName"] ?? circle?["name"]))
    }

    /// Requests waiting for this member's answer.
    static func awaitingAnswer(_ invitations: [NativeSocialInvitation]) -> [NativeSocialInvitation] {
        invitations.filter { $0.direction == "incoming" && $0.status == "pending" }
    }

    static func normalizeList(_ response: Any) -> [NativeSocialInvitation] {
        if let single = normalize(response) { return [single] }
        return NativeSocialCircle.rows(from: response, keys: ["invites", "invitations", "items"]).compactMap(normalize)
    }
}

/// Network swipe is only offered when a real delete/cancel/dismiss path exists.
enum NativeNetworkSwipePolicy {
    static func canDeleteRoom() -> Bool { true }
    static func canDeleteCircle(role: String) -> Bool { role == "owner" }
    static func canCancelInvitation(direction: String, status: String) -> Bool {
        direction == "outgoing" && status == "pending"
    }
    static func canDismissContact() -> Bool { true }
}

/// Horizontal reveal for Network swipe-to-delete. Trash stays off-screen
/// until a real swipe crosses the threshold, so row taps never hit delete.
enum NativeNetworkSwipeReveal {
    static let width: CGFloat = 84
    static let revealThreshold: CGFloat = -40
    static let hideThreshold: CGFloat = 40

    static func isRevealed(translation: CGFloat, currentlyRevealed: Bool) -> Bool {
        if translation <= revealThreshold { return true }
        if translation >= hideThreshold { return false }
        return currentlyRevealed
    }
}

enum NativeNetworkDismissedContacts {
    static func storageKey(userID: String?) -> String {
        "bytspot.network.dismissed-contacts.\(userID?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? "signed-out")"
    }

    static func load(userID: String?) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: storageKey(userID: userID)) ?? [])
    }

    static func save(_ ids: Set<String>, userID: String?) {
        UserDefaults.standard.set(Array(ids).sorted(), forKey: storageKey(userID: userID))
    }
}

/// One mutual opt-in from social.peopleMet.list. Fail-closed: rows without a
/// usable userId are dropped, and opt-in status decodes to false unless the
/// server explicitly says otherwise.
struct NativePeopleMetPerson: Equatable, Identifiable {
    var userId: String
    var name: String
    var inviteStatus: String?

    var id: String { userId }

    var canSendInvite: Bool { inviteStatus == nil }
    var inviteStatusLabel: String {
        switch inviteStatus {
        case "pending": return "Invite sent"
        case "accepted": return "Connected"
        case "declined": return "Invite declined"
        default: return "Met at this party"
        }
    }

    static func normalize(_ value: Any) -> NativePeopleMetPerson? {
        guard let row = value as? [String: Any] else { return nil }
        guard let userId = NativeSocialCircle.cleanValue(row["userId"] ?? row["id"]) else { return nil }
        return NativePeopleMetPerson(userId: userId, name: NativeSocialCircle.cleanValue(row["name"] ?? row["displayName"]) ?? "Bytspot member", inviteStatus: NativeSocialCircle.cleanValue(row["inviteStatus"])?.lowercased())
    }

    static func normalizeList(_ response: Any) -> [NativePeopleMetPerson] {
        NativeSocialCircle.rows(from: response, keys: ["people", "items"]).compactMap(normalize)
    }

    static func normalizeOptInStatus(_ response: Any) -> Bool {
        guard let root = response as? [String: Any] else { return false }
        return (root["optedIn"] as? Bool) ?? false
    }

    /// Accepts either a raw party ID or a pasted Party Pass share link
    /// (https://bytspot.app/party/<id>) and resolves the party ID.
    static func normalizedPartyID(_ rawValue: String) -> String? {
        guard let cleaned = NativeSocialCircle.cleanValue(rawValue) else { return nil }
        if let url = URL(string: cleaned), let host = url.host?.lowercased(),
           host == "bytspot.app" || host == "www.bytspot.app" || host == "bytspot.com" || host == "www.bytspot.com" {
            let parts = url.path.split(separator: "/").map(String.init)
            guard parts.count >= 2, parts[0] == "party" else { return nil }
            return NativeSocialCircle.cleanValue(parts[1])
        }
        guard !cleaned.contains("/"), !cleaned.contains(":") else { return nil }
        return cleaned
    }
}

enum NativePartyTemplateID: String, CaseIterable, Codable, Identifiable {
    case listeningParty = "listening-party"
    case comedyNight = "comedy-night"
    case premiere
    case privateParty = "private-party"
    case fanMeetup = "fan-meetup"
    case releaseParty = "release-party"
    case popUp = "pop-up"
    var id: String { rawValue }
}

struct NativePartyTemplate: Equatable, Identifiable {
    let id: NativePartyTemplateID
    let name: String
    let hook: String
    let emoji: String
    let itinerary: [String]

    static let catalog = [
        NativePartyTemplate(id: .listeningParty, name: "Listening Party", hook: "Drop the sound before everyone else.", emoji: "🎧", itinerary: ["Doors open", "First listen", "Artist Q&A"]),
        NativePartyTemplate(id: .comedyNight, name: "Comedy Night", hook: "Turn a room into an inside joke.", emoji: "🎤", itinerary: ["Doors open", "Warm-up set", "Headliner"]),
        NativePartyTemplate(id: .premiere, name: "Premiere", hook: "Make the first watch feel legendary.", emoji: "🎬", itinerary: ["Arrivals", "Screening", "Cast conversation"]),
        NativePartyTemplate(id: .privateParty, name: "Private Party", hook: "One room. Your people. No noise.", emoji: "🪩", itinerary: ["Guest arrival", "Main moment", "After-hours"]),
        NativePartyTemplate(id: .fanMeetup, name: "Fan Meetup", hook: "Turn followers into a real community.", emoji: "⚡️", itinerary: ["Meet the community", "Creator moment", "Group photo"]),
        NativePartyTemplate(id: .releaseParty, name: "Release Party", hook: "Give the drop its first room.", emoji: "💿", itinerary: ["Doors open", "Release premiere", "Celebration set"]),
        NativePartyTemplate(id: .popUp, name: "Pop-Up", hook: "Make the reveal the moment.", emoji: "📍", itinerary: ["Location reveal", "Drop live", "Last call"])
    ]
}

enum NativeListeningPartyFormat: String, CaseIterable, Codable, Identifiable { case listeningSession = "listening-session", djMixPremiere = "dj-mix-premiere", livePerformance = "live-performance", labelShowcase = "label-showcase"; var id: String { rawValue }; var title: String { self == .listeningSession ? "Listen" : self == .djMixPremiere ? "DJ mix" : self == .livePerformance ? "Live set" : "Label" } }
enum NativeFanMeetupFormat: String, CaseIterable, Codable, Identifiable { case meetAndGreet = "meet-and-greet", creatorConversation = "creator-conversation", communityPhoto = "community-photo"; var id: String { rawValue }; var title: String { self == .meetAndGreet ? "Meet & greet" : self == .creatorConversation ? "Conversation" : "Photo moment" } }
enum NativeReleaseFormat: String, CaseIterable, Codable, Identifiable { case single, ep, album, mix, video; var id: String { rawValue }; var title: String { rawValue.uppercased() == "EP" ? "EP" : rawValue.capitalized } }
enum NativePartyLocationDisclosure: String, CaseIterable, Codable, Identifiable {
    case `public`, afterApproval = "after-approval", withheld
    var id: String { rawValue }
    var title: String { self == .public ? "Public" : self == .afterApproval ? "After approval" : "Withheld" }
    var recipientExplanation: String { self == .public ? "The Party Pass shows the venue." : self == .afterApproval ? "The Party Pass reveals the venue only after host approval." : "The Party Pass never shows the venue." }
}
enum NativePopUpLocationDisclosure: String, CaseIterable, Codable, Identifiable { case `public`, afterApproval = "after-approval", withheld; var id: String { rawValue }; var title: String { NativePartyLocationDisclosure(rawValue: rawValue)?.title ?? rawValue } }
enum NativePrivatePartyGuestPolicy: String, CaseIterable, Codable, Identifiable { case namedGuests = "named-guests", namedGuestsPlusOne = "named-guests-plus-one"; var id: String { rawValue }; var title: String { self == .namedGuests ? "Named guests" : "Named + one" } }
enum NativePartySocialPlatform: String, CaseIterable, Codable, Identifiable {
    case instagram, tiktok, youtube, x, facebook, linkedin
    var id: String { rawValue }
    var title: String {
        switch self {
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .youtube: return "YouTube"
        case .x: return "X"
        case .facebook: return "Facebook"
        case .linkedin: return "LinkedIn"
        }
    }

    /// Round-trip decode is case-insensitive on both the rawValue and the
    /// display title, so stored payloads survive brand-capitalization drift.
    static func match(_ name: String?) -> Self? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !name.isEmpty else { return nil }
        return allCases.first { $0.rawValue == name || $0.title.lowercased() == name }
    }
}

/// Official Host destination kinds. Socials store handles — Bytspot owns the
/// routing — while music/merch/website store HTTPS URLs that never render as
/// text in any public-facing UI.
enum NativeHostDestinationKind: String, CaseIterable, Identifiable, Codable {
    case instagram, tiktok, youtube, x, facebook, linkedin, music, merch, website
    var id: String { rawValue }
    var isSocial: Bool { ![Self.music, .merch, .website].contains(self) }
    var title: String {
        switch self {
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .youtube: return "YouTube"
        case .x: return "X"
        case .facebook: return "Facebook"
        case .linkedin: return "LinkedIn"
        case .music: return "Music"
        case .merch: return "Merch"
        case .website: return "Website"
        }
    }
    var icon: String {
        switch self {
        case .instagram, .facebook, .linkedin: return "person.crop.circle.badge.checkmark"
        case .tiktok, .youtube: return "play.rectangle.fill"
        case .x: return "at"
        case .music: return "music.note"
        case .merch: return "bag.fill"
        case .website: return "globe"
        }
    }
    var fieldPrompt: String { isSocial ? "@handle" : "https://…" }
}

/// One host-selected destination. `value` is a handle for socials or an
/// HTTPS URL for links. Order is host-controlled; at most one is primary ⭐.
struct NativeHostIdentityDestination: Equatable, Identifiable {
    var kind: NativeHostDestinationKind
    var value: String
    var primary: Bool
    var id: String { kind.rawValue }

    var validationMessage: String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Add your \(kind.title) \(kind.isSocial ? "handle" : "link")." }
        if kind.isSocial {
            let handle = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
            if handle.isEmpty || handle.count > 80 || handle.rangeOfCharacter(from: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-").inverted) != nil {
                return "\(kind.title) takes a handle, not a link."
            }
        } else if URLComponents(string: trimmed)?.scheme?.lowercased() != "https" || URLComponents(string: trimmed)?.host?.isEmpty != false {
            return "\(kind.title) links must use HTTPS."
        }
        return nil
    }

    var rpcValue: [String: Any] {
        var entry: [String: Any] = ["kind": kind.rawValue, "value": value.trimmingCharacters(in: .whitespacesAndNewlines)]
        if primary { entry["primary"] = true }
        return entry
    }
}

/// The host's public identity: @handle plus the ordered destination list.
struct NativeHostIdentity: Equatable {
    var handle: String
    var destinations: [NativeHostIdentityDestination]

    static let empty = Self(handle: "", destinations: [])

    var validationMessage: String? {
        let trimmedHandle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHandle.isEmpty {
            let bare = trimmedHandle.hasPrefix("@") ? String(trimmedHandle.dropFirst()) : trimmedHandle
            if bare.count < 2 || bare.count > 30 || bare.rangeOfCharacter(from: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._").inverted) != nil {
                return "Handles are 2–30 letters, numbers, dots, or underscores."
            }
        }
        for destination in destinations {
            if let message = destination.validationMessage { return message }
        }
        return nil
    }

    var rpcInput: [String: Any] {
        var input: [String: Any] = ["destinations": destinations.map(\.rpcValue)]
        let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { input["handle"] = trimmed }
        return input
    }

    static func fromPayload(_ payload: Any) -> Self {
        guard let row = payload as? [String: Any] else { return .empty }
        let handle = (row["handle"] as? String).map { "@\($0)" } ?? ""
        let destinations: [NativeHostIdentityDestination] = ((row["destinations"] as? [[String: Any]]) ?? []).compactMap { entry in
            guard let kind = (entry["kind"] as? String).flatMap(NativeHostDestinationKind.init(rawValue:)),
                  let value = entry["value"] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return NativeHostIdentityDestination(kind: kind, value: value, primary: entry["primary"] as? Bool == true)
        }
        return Self(handle: handle, destinations: destinations)
    }
}

struct NativePartyHostDestinations: Equatable {
    let musicURL: String
    let merchURL: String
    let websiteURL: String
    let primarySocialPlatform: NativePartySocialPlatform
    let primarySocialURL: String

    static let empty = Self(musicURL: "", merchURL: "", websiteURL: "", primarySocialPlatform: .instagram, primarySocialURL: "")

    /// Legacy per-party destinations. New drafts leave this empty — the
    /// Official Host identity on the profile is snapshotted at publish — but
    /// any provided link must still be HTTPS with a primary social present.
    var validationMessage: String? {
        let anyLink = [musicURL, merchURL, websiteURL, primarySocialURL].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !anyLink { return nil }
        if primarySocialURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Add one primary social link." }
        for (label, rawURL) in [("Music", musicURL), ("Merch", merchURL), ("Website", websiteURL), (primarySocialPlatform.title, primarySocialURL)] {
            if !rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Self.secureURL(rawURL) == nil { return "\(label) links must use HTTPS." }
        }
        return nil
    }

    var isEmpty: Bool { self == .empty || rpcInput.isEmpty }

    var rpcInput: [String: Any] {
        var input: [String: Any] = [:]
        if let url = Self.secureURL(musicURL) { input["musicUrl"] = url }
        if let url = Self.secureURL(merchURL) { input["merchUrl"] = url }
        if let url = Self.secureURL(websiteURL) { input["websiteUrl"] = url }
        if let url = Self.secureURL(primarySocialURL) { input["primarySocial"] = ["platform": primarySocialPlatform.title, "url": url] }
        return input
    }

    private static func secureURL(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let components = URLComponents(string: value), components.scheme?.lowercased() == "https", components.host?.isEmpty == false else { return nil }
        return components.url?.absoluteString
    }
}

enum NativePartyTemplateConfiguration: Equatable {
    case standard
    case listeningParty(NativeListeningPartyFormat)
    case fanMeetup(NativeFanMeetupFormat)
    case releaseParty(NativeReleaseFormat, String)
    case popUp(NativePopUpLocationDisclosure)
    case privateParty(NativePrivatePartyGuestPolicy)

    var templateID: NativePartyTemplateID? {
        switch self {
        case .standard: return nil
        case .listeningParty: return .listeningParty
        case .fanMeetup: return .fanMeetup
        case .releaseParty: return .releaseParty
        case .popUp: return .popUp
        case .privateParty: return .privateParty
        }
    }

    var allowedAccessModes: [NativePartyAccessMode] {
        if case .privateParty = self { return [.privateApproval] }
        return NativePartyAccessMode.allCases
    }

    var validationMessage: String? {
        switch self {
        case .releaseParty(_, let title) where title.trimmingCharacters(in: .whitespacesAndNewlines).count < 2:
            return "Add the release title."
        default: return nil
        }
    }

    var rpcInput: [String: Any] {
        switch self {
        case .standard: return ["kind": "standard"]
        case .listeningParty(let format): return ["kind": "listening-party", "format": format.rawValue]
        case .fanMeetup(let format): return ["kind": "fan-meetup", "format": format.rawValue]
        case .releaseParty(let format, let title): return ["kind": "release-party", "releaseType": format.rawValue, "releaseTitle": title.trimmingCharacters(in: .whitespacesAndNewlines)]
        case .popUp(let disclosure): return ["kind": "pop-up", "locationDisclosure": disclosure.rawValue]
        case .privateParty(let policy): return ["kind": "private-party", "guestPolicy": policy.rawValue]
        }
    }
}

enum NativePartyAccessMode: String, CaseIterable, Codable, Identifiable {
    case freeRSVP = "free-rsvp"
    case paidTicket = "paid-ticket"
    case privateApproval = "private-approval"
    var id: String { rawValue }
    var title: String { self == .freeRSVP ? "Free RSVP" : self == .paidTicket ? "Paid Ticket" : "Private Approval" }
}

enum NativePartyHostRole: String, CaseIterable, Codable, Identifiable {
    case owner, cohost, door, finance
    var id: String { rawValue }
    var title: String { self == .cohost ? "Co-host" : rawValue.capitalized }
}

enum NativePartyMediaKind: String { case cover, album }

enum NativePartyCapability: String, CaseIterable { case edit, invite, checkIn = "check-in", refund, payouts }

enum NativePartyRoleContract {
    static let capabilities: [NativePartyHostRole: Set<NativePartyCapability>] = [
        .owner: [.edit, .invite, .checkIn, .refund, .payouts],
        .cohost: [.edit, .invite, .checkIn],
        .door: [.checkIn],
        .finance: [.refund, .payouts]
    ]

    static func can(_ role: NativePartyHostRole, _ capability: NativePartyCapability) -> Bool {
        capabilities[role]?.contains(capability) == true
    }
}

struct NativePartyItineraryItem: Equatable { let title: String; let offsetMinutes: Int }

/// Run of Show slice 1 clock math. Beats live on the party clock as offsets;
/// pickers edit wall-clock times and roll to the next day when a beat's time
/// lands before the party start (an all-day model without a second clock).
enum NativeRunOfShowSchedule {
    static func offsetMinutes(pickedTime: Date, startsAt: Date, calendar: Calendar = .current) -> Int {
        let start = calendar.dateComponents([.hour, .minute], from: startsAt)
        let picked = calendar.dateComponents([.hour, .minute], from: pickedTime)
        let minutes = ((picked.hour ?? 0) * 60 + (picked.minute ?? 0)) - ((start.hour ?? 0) * 60 + (start.minute ?? 0))
        return minutes >= 0 ? minutes : minutes + 24 * 60
    }

    static func beatDate(offsetMinutes: Int, startsAt: Date) -> Date {
        startsAt.addingTimeInterval(TimeInterval(offsetMinutes * 60))
    }

    /// "Now" for the Party Pass: latest beat at-or-before now, while the party
    /// runs. Falls back to endsAt or the last beat + 60m when no end is set.
    static func currentBeatIndex(beats: [Date], endsAt: Date?, now: Date) -> Int? {
        guard let first = beats.first, now >= first else { return nil }
        let effectiveEnd = endsAt ?? beats.last.map { $0.addingTimeInterval(60 * 60) }
        if let effectiveEnd, now >= effectiveEnd { return nil }
        return beats.lastIndex(where: { $0 <= now })
    }
}
struct NativePartyTicketTier: Equatable {
    let name: String; let priceCents: Int; let quantity: Int; let requiredMembershipTier: BytspotTier
    /// Notes to the lineup each ticket includes; 0 means none. Paid tiers only.
    var requestNotes: Int = 0
    var rpcInput: [String: Any] {
        var tier: [String: Any] = ["name": name, "priceCents": priceCents, "quantity": quantity, "requiredMembershipTier": requiredMembershipTier.rawValue]
        if requestNotes > 0 && priceCents > 0 { tier["requestNotes"] = min(requestNotes, NativePartyRequestsContract.maxPerTicket) }
        return tier
    }
}
struct NativePartyHostAssignment: Equatable { let email: String; let role: NativePartyHostRole }

struct NativePartyDraftInput: Equatable {
    let templateID: NativePartyTemplateID
    let title: String
    let tagline: String
    let startsAt: Date
    /// Optional host-set end. Nil lets the API derive it from the last
    /// itinerary beat (+60m), or leave it null when there are no beats.
    let endsAt: Date?
    let venueName: String
    /// Resolved when the host picked a place, never geocoded from the venue
    /// name above. Nil means Bytspot does not know where this Party is, so it
    /// reaches no geographic surface. Both or neither — the API refuses half
    /// a coordinate, and 0/0 is an unresolved placeholder, not a venue.
    let latitude: Double?
    let longitude: Double?
    let locationDisclosure: NativePartyLocationDisclosure
    let capacity: Int
    let accessMode: NativePartyAccessMode
    let requiredMembershipTier: BytspotTier
    let hostDestinations: NativePartyHostDestinations
    let audienceCircleIDs: [String]
    let itinerary: [NativePartyItineraryItem]
    let ticketTiers: [NativePartyTicketTier]
    let cohosts: [NativePartyHostAssignment]
    let templateConfiguration: NativePartyTemplateConfiguration
    /// Host Spark tags only. Never a new printer or a Live occupancy source.
    let taxonomy: NativeHostTaxonomySelection?
    /// Approval doors only: list cover and title on Discover, address hidden.
    let showOnDiscover: Bool?
    /// Nil means the host declares no music.
    let music: NativePartyMusic?

    init(templateID: NativePartyTemplateID, title: String, tagline: String, startsAt: Date, endsAt: Date? = nil, venueName: String, latitude: Double? = nil, longitude: Double? = nil, locationDisclosure: NativePartyLocationDisclosure = .public, capacity: Int, accessMode: NativePartyAccessMode, requiredMembershipTier: BytspotTier, hostDestinations: NativePartyHostDestinations = .empty, audienceCircleIDs: [String], itinerary: [NativePartyItineraryItem], ticketTiers: [NativePartyTicketTier], cohosts: [NativePartyHostAssignment], templateConfiguration: NativePartyTemplateConfiguration, taxonomy: NativeHostTaxonomySelection? = nil, showOnDiscover: Bool? = nil, music: NativePartyMusic? = nil) {
        self.templateID = templateID
        self.title = title
        self.tagline = tagline
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.venueName = venueName
        self.latitude = latitude
        self.longitude = longitude
        self.locationDisclosure = locationDisclosure
        self.capacity = capacity
        self.accessMode = accessMode
        self.requiredMembershipTier = requiredMembershipTier
        self.hostDestinations = hostDestinations
        self.audienceCircleIDs = audienceCircleIDs
        self.itinerary = itinerary
        self.ticketTiers = ticketTiers
        self.cohosts = cohosts
        self.templateConfiguration = templateConfiguration
        self.taxonomy = taxonomy
        self.showOnDiscover = showOnDiscover
        self.music = music
    }

    var validationMessage: String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).count < 3 { return "Add a party title." }
        if let endsAt, endsAt <= startsAt { return "Party end must be after the start." }
        if let endsAt, endsAt.timeIntervalSince(startsAt) > 7 * 24 * 60 * 60 { return "Party cannot run longer than 7 days." }
        if venueName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Add a venue." }
        if capacity < 2 { return "Capacity must be at least 2." }
        if let message = hostDestinations.validationMessage { return message }
        if let configuredTemplate = templateConfiguration.templateID, configuredTemplate != templateID { return "Choose the matching Party format." }
        if templateConfiguration.templateID == nil && ![NativePartyTemplateID.comedyNight, .premiere].contains(templateID) { return "Choose the matching Party format." }
        if let message = templateConfiguration.validationMessage { return message }
        if case .privateParty = templateConfiguration, accessMode != .privateApproval { return "Private Parties require host approval." }
        if case .popUp(.afterApproval) = templateConfiguration, (locationDisclosure != .afterApproval || accessMode != .privateApproval) { return "Hidden Pop-Up hides the venue until you approve a guest, so the door must be Private Approval. Change the format, or switch the door to Private Approval." }
        // Names both controls and the fix: the disclosure was chosen on an
        // earlier step, so a host reading this on the door screen cannot see
        // what is conflicting with the mode they just picked.
        if locationDisclosure == .afterApproval && accessMode != .privateApproval { return "Location on Party Pass is set to \u{201C}After approval\u{201D}, which needs someone to approve guests. Set it to \u{201C}Public\u{201D} on the location step, or switch the door to Private Approval." }
        if accessMode == .paidTicket && !ticketTiers.contains(where: { $0.priceCents > 0 }) { return "Paid parties need a ticket price." }
        if accessMode != .paidTicket && ticketTiers.contains(where: { $0.priceCents > 0 }) { return "Only paid parties can include paid tickets." }
        if cohosts.contains(where: { $0.role == .owner || !$0.email.contains("@") }) { return "Add a valid teammate email and role." }
        if let message = music?.validationMessage(startsAt: startsAt, endsAt: endsAt) { return message }
        return nil
    }

    var rpcInput: [String: Any] {
        var input: [String: Any] = [
            "templateId": templateID.rawValue, "title": title, "tagline": tagline,
            "startsAt": ISO8601DateFormatter().string(from: startsAt),
            "venueName": venueName,
            "locationDisclosure": locationDisclosure.rawValue,
            "capacity": capacity, "accessMode": accessMode.rawValue,
            "requiredMembershipTier": requiredMembershipTier.rawValue,
            "audienceCircleIds": audienceCircleIDs,
            "itinerary": itinerary.map { ["title": $0.title, "offsetMinutes": $0.offsetMinutes] },
            "ticketTiers": ticketTiers.map(\.rpcInput),
            "cohosts": cohosts.map { ["email": $0.email, "role": $0.role.rawValue] },
            "templateConfig": templateConfigRPC,
            "source": "host-studio"
        ]
        if let endsAt { input["endsAt"] = ISO8601DateFormatter().string(from: endsAt) }
        // Sent only as a pair, and never as the 0/0 placeholder: the API and
        // the database both refuse those, and a refused publish would read to
        // the host as the whole Party being wrong.
        if let latitude, let longitude, latitude.isFinite, longitude.isFinite,
           (-90...90).contains(latitude), (-180...180).contains(longitude),
           !(latitude == 0 && longitude == 0) {
            input["lat"] = latitude
            input["lng"] = longitude
        }
        // Legacy per-party destinations only ride when present; new drafts
        // rely on the publish-time Official Host identity snapshot.
        if !hostDestinations.isEmpty { input["hostDestinations"] = hostDestinations.rpcInput }
        if accessMode == .privateApproval, let showOnDiscover { input["showOnDiscover"] = showOnDiscover }
        if let music { input["music"] = music.rpcInput }
        return input
    }

    /// Extra hostCategory / hostType / hostFormat / hostAge keys ride on the
    /// existing passthrough templateConfig. They never change `kind`.
    private var templateConfigRPC: [String: Any] {
        var config = templateConfiguration.rpcInput
        if let taxonomy {
            for (key, value) in taxonomy.rpcTags { config[key] = value }
        }
        return config
    }
}

struct NativePublishedParty: Equatable, Identifiable {
    let id: String
    let shareURL: URL
    let passCode: String
    let draft: NativePartyDraftInput
}

enum NativePartyStudioError: LocalizedError, Equatable {
    case validation(String), missingDraft, missingPartyMedia, missingPartyPass, sessionChanged
    var errorDescription: String? {
        switch self {
        case .validation(let message): return message
        case .missingDraft: return "The party draft was not returned."
        case .missingPartyMedia: return "The party media upload was not returned."
        case .missingPartyPass: return "The Party Pass was not returned."
        case .sessionChanged: return "Your session changed. Reopen Host Studio to continue."
        }
    }

    static let emailConfirmationMessage = "Confirm your email to host a party."

    /// The server refuses hosting for an unconfirmed email with FORBIDDEN and
    /// this exact message; other FORBIDDEN refusals carry their own message.
    static func needsEmailConfirmation(_ error: Error) -> Bool {
        guard case let BytspotAPIClient.APIError.server(status, body) = error else { return false }
        guard status == 403 || body.contains("\"code\":\"FORBIDDEN\"") else { return false }
        return NativeAuthDataAPI.serverMessage(in: body) == emailConfirmationMessage
    }

    static func publishUserMessage(for error: Error) -> String {
        if let urlError = error as? URLError,
           [.timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost].contains(urlError.code) {
            return "We couldn't reach Bytspot. Check your connection and try again."
        }
        if needsEmailConfirmation(error) { return emailConfirmationMessage }
        if NativeHostPayoutsContract.needsSetup(error) { return NativeHostPayoutsContract.setupRequiredMessage }
        if case let BytspotAPIClient.APIError.server(status, _) = error {
            switch status {
            case 401: return "Your sign-in session expired. Sign in again before publishing."
            case 403: return "This account is not allowed to publish this party."
            case 404: return "Party publishing is unavailable on the current service."
            case 409: return "This party is already being published. Wait a moment and try again."
            case 422: return "Review the party setup and try again."
            case 429: return "Too many publish attempts. Wait a moment and try again."
            default: return "The service could not publish this party. Please try again."
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? "The party could not be published."
    }
}

struct NativePartyStudioAPI {
    let client: BytspotAPIClient

    func createDraft(_ draft: NativePartyDraftInput, idempotencyKey: String) async throws -> String {
        if let message = draft.validationMessage { throw NativePartyStudioError.validation(message) }
        let created = try await client.trpcPayload(path: NativeLiveContentV2Contract.partyDraftCreateRoute, method: "POST", input: Self.draftCreateInput(draft, idempotencyKey: idempotencyKey))
        guard let partyID = Self.partyID(from: created) else { throw NativePartyStudioError.missingDraft }
        return partyID
    }

    func publish(partyID: String, draft: NativePartyDraftInput, idempotencyKey: String) async throws -> NativePublishedParty {
        let published = try await client.trpcPayload(path: NativeLiveContentV2Contract.partyPublishRoute, method: "POST", input: Self.publishInput(partyID: partyID, idempotencyKey: idempotencyKey))
        guard let pass = Self.publishedParty(from: published, fallbackID: partyID, draft: draft) else { throw NativePartyStudioError.missingPartyPass }
        return pass
    }

    func uploadMedia(partyID: String, kind: NativePartyMediaKind, index: Int? = nil, dataURI: String) async throws -> URL {
        let payload = try await client.trpcPayload(path: NativeLiveContentV2Contract.partyMediaUploadRoute, method: "POST", input: Self.mediaUploadInput(partyID: partyID, kind: kind, index: index, dataURI: dataURI))
        let row = Self.objectRow(payload)
        guard let rawURL = Self.clean(row["url"]), let url = URL(string: rawURL), url.scheme?.lowercased() == "https" else { throw NativePartyStudioError.missingPartyMedia }
        return url
    }

    func uploadCover(partyID: String, poster: String, thumbnail: String, motion: Data?) async throws {
        var input = ["partyId": partyID, "poster": poster, "thumbnail": thumbnail]
        if let motion { input["motion"] = motion.base64EncodedString() }
        let result = try await client.trpcPayload(path: NativeLiveContentV2Contract.partyCoverRoute, method: "POST", input: input)
        guard let status = Self.objectRow(result)["status"] as? String, ["ready", "published"].contains(status) else {
            throw NativePartyStudioError.missingPartyMedia
        }
    }

    func resetMedia(partyID: String) async throws {
        _ = try await client.trpcPayload(path: NativeLiveContentV2Contract.partyMediaResetRoute, method: "POST", input: ["partyId": partyID])
    }

    /// The Official Host identity lives on the host profile. Host Studio
    /// prefills from here and saves back before publish; the server snapshots
    /// it onto the party.
    func loadHostIdentity() async throws -> NativeHostIdentity {
        let payload = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.hostDestinationsGetRoute, input: [:])
        return NativeHostIdentity.fromPayload(Self.objectRow(payload))
    }

    func saveHostIdentity(_ identity: NativeHostIdentity) async throws {
        if let message = identity.validationMessage { throw NativePartyStudioError.validation(message) }
        _ = try await client.trpcPayload(path: NativeLiveContentV2Contract.hostDestinationsSaveRoute, method: "POST", input: identity.rpcInput)
    }

    static func draftCreateInput(_ draft: NativePartyDraftInput, idempotencyKey: String) -> [String: Any] {
        var input = draft.rpcInput
        input["idempotencyKey"] = idempotencyKey
        return input
    }

    static func publishInput(partyID: String, idempotencyKey: String) -> [String: Any] {
        ["partyId": partyID, "idempotencyKey": idempotencyKey]
    }

    static func mediaUploadInput(partyID: String, kind: NativePartyMediaKind, index: Int?, dataURI: String) -> [String: Any] {
        var input: [String: Any] = ["partyId": partyID, "kind": kind.rawValue, "dataUri": dataURI]
        if kind == .album, let index { input["index"] = index }
        return input
    }

    static func partyID(from value: Any) -> String? {
        clean(objectRow(value)["id"] ?? objectRow(value)["partyId"])
    }

    static func publishedParty(from value: Any, fallbackID: String, draft: NativePartyDraftInput) -> NativePublishedParty? {
        let row = objectRow(value)
        guard let rawURL = clean(row["shareUrl"] ?? row["url"]), let url = safeShareURL(rawURL),
              let passCode = clean(row["passCode"] ?? row["accessCode"]) else { return nil }
        return NativePublishedParty(id: clean(row["id"] ?? row["partyId"]) ?? fallbackID, shareURL: url, passCode: passCode, draft: draft)
    }

    private static func objectRow(_ value: Any) -> [String: Any] {
        guard let row = value as? [String: Any] else { return [:] }
        if let party = row["party"] as? [String: Any] { return objectRow(party) }
        if let data = row["data"] as? [String: Any] { return objectRow(data) }
        return row
    }

    private static func clean(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func safeShareURL(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), host == "bytspot.app" || host.hasSuffix(".bytspot.app") || host == "bytspot.com" || host.hasSuffix(".bytspot.com") else { return nil }
        return url
    }
}

/// One approved Official Host link projected by `events.invite`.
/// Only canonical `host.destinations` fields ever populate this.
struct NativePartyPassDestination: Equatable, Identifiable {
    let kind: NativeHostDestinationKind
    let label: String
    let url: URL
    let primary: Bool
    var id: String { kind.rawValue }
}

struct NativePartyPassRecord: Equatable {
    let id: String
    let title: String
    let tagline: String?
    let hostName: String
    let scheduledDate: String
    let locationLabel: String
    let locationDisclosure: String
    let accessMode: String
    let capacity: Int
    let requiredTier: String
    let coverURL: URL?
    let hostDestinations: [NativePartyPassDestination]
    let hostHandle: String?
    let endsAt: Date?
    let runOfShow: [NativePartyPassBeat]
    /// Existence and a count, never recap URLs. The server reports these only
    /// to someone it would also hand the bytes to, so the pass cannot offer an
    /// album that then refuses to open.
    let recapAvailable: Bool
    let recapPhotoCount: Int
    /// What the Party sells beyond the door. Bottles are charged on top of
    /// admission, never instead of it, so a free-entry Party may still have a
    /// priced floor here.
    let sessions: [NativePartySessionOffer]
    /// Host-declared music; nil when the host listed none.
    var music: NativePartyMusic? = nil

    var motionURL: URL? = nil
    var isLocationWithheld: Bool { locationDisclosure != "public" }
}

struct NativePartyPassBeat: Equatable, Identifiable {
    let title: String
    let scheduledAt: Date
    var id: String { "\(scheduledAt.timeIntervalSince1970)-\(title)" }
}

/// Bottles and a stretch of time, sold as one unit.
///
/// Priced two ways and the vendor picks, so the number can never be shown
/// alone: under `included` the price is the whole bill, under `minimum` the
/// guest pays it and then buys bottles on top. A card that printed "$200"
/// for a minimum would quote a price nobody can pay.
///
/// `venueName` and the coordinates are nil when the session is held where the
/// Party is. Stated, they are somewhere else — the ordinary case for an
/// after-hours session, which also runs past the Party's own end.
struct NativePartySessionOffer: Equatable, Identifiable {
    enum Terms: String { case included, minimum }
    /// `full` and `passed` are different facts: one says come back for the
    /// next one, the other says this already happened.
    enum State: String { case open, full, passed }

    let id: String
    let name: String
    let kind: String
    let startsAt: Date
    let endsAt: Date?
    let venueName: String?
    let latitude: Double?
    let longitude: Double?
    let bottleCount: Int
    let terms: Terms
    let priceCents: Int
    let remaining: Int
    let state: State

    var isElsewhere: Bool { venueName != nil }
    var isAfterHours: Bool { kind == "after-hours" }

    /// Always carries its terms. An `included` price stands alone because it
    /// is the whole number; a `minimum` never does.
    var priceLabel: String {
        let amount = NativePartySessionOffer.money(cents: priceCents)
        return terms == .included ? amount : "\(amount) + bottles"
    }

    /// What the bottles are, said separately from what they cost, because
    /// under `minimum` the count is a floor the guest has to reach.
    var bottleLabel: String? {
        guard bottleCount > 0 else { return terms == .included ? "No bottles" : nil }
        let noun = bottleCount == 1 ? "bottle" : "bottles"
        return terms == .included ? "\(bottleCount) \(noun) included" : "\(bottleCount) \(noun) minimum"
    }

    /// Never a count for a session nobody can take: a number beside "Full"
    /// reads as availability.
    var availabilityLabel: String {
        switch state {
        case .passed: return "Passed"
        case .full: return "Full"
        case .open: return remaining == 1 ? "1 left" : "\(remaining) left"
        }
    }

    var isTakeable: Bool { state == .open }

    private static func money(cents: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.maximumFractionDigits = cents % 100 == 0 ? 0 : 2
        return formatter.string(from: NSNumber(value: Double(cents) / 100.0)) ?? "$\(cents / 100)"
    }
}

struct NativePartyPassAPI {
    let client: BytspotAPIClient

    func invite(partyID: String) async throws -> NativePartyPassRecord {
        let payload = try await client.trpcQueryPayload(path: "/trpc/events.invite", input: ["partyId": partyID])
        guard let record = Self.record(from: payload), record.id == partyID else { throw NativePartyStudioError.missingPartyPass }
        return record
    }

    static func record(from value: Any) -> NativePartyPassRecord? {
        let row = objectRow(value)
        guard clean(row["source"])?.lowercased() == "host-studio-party",
              let id = clean(row["id"]),
              let title = clean(row["title"]),
              let scheduledDate = clean(row["scheduledDate"]),
              let accessMode = clean(row["accessMode"]),
              let requiredTier = clean(row["tier"]) else { return nil }
        let coverURL = clean(row["heroImageURL"] ?? row["thumbnailURL"]).flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        var locationDisclosure = ["public", "after-approval", "withheld"].contains(clean(row["locationDisclosure"])?.lowercased() ?? "") ? clean(row["locationDisclosure"])!.lowercased() : "after-approval"
        // A Discover-listed approval door withholds its place from anyone the
        // host has not approved yet, whatever the host's disclosure says.
        if locationDisclosure == "public", clean(row["locationLabel"]) == nil, accessMode == NativePartyAccessMode.privateApproval.rawValue {
            locationDisclosure = "after-approval"
        }
        let safeLocationLabel: String
        if locationDisclosure == "public" {
            guard let locationLabel = clean(row["locationLabel"]) else { return nil }
            safeLocationLabel = locationLabel
        } else {
            safeLocationLabel = locationDisclosure == "withheld" ? "Location withheld by host" : "Location shared after approval"
        }
        // A count without availability is not an album, and availability
        // without a count is not one either: both have to agree before the pass
        // offers a recap at all.
        let recapPhotoCount = max(0, int(row["recapPhotoCount"]) ?? 0)
        let recapAvailable = row["recapAvailable"] as? Bool == true && recapPhotoCount > 0
        return NativePartyPassRecord(id: id, title: title, tagline: clean(row["inviteNote"]), hostName: clean(row["hostName"]) ?? "Bytspot Host", scheduledDate: scheduledDate, locationLabel: safeLocationLabel, locationDisclosure: locationDisclosure, accessMode: accessMode, capacity: int(row["capacity"]) ?? 0, requiredTier: requiredTier, coverURL: coverURL, hostDestinations: destinations(from: row), hostHandle: hostHandle(from: row), endsAt: isoDate(row["endsAt"]), runOfShow: beats(from: row), recapAvailable: recapAvailable, recapPhotoCount: recapPhotoCount, sessions: sessions(from: row), music: NativePartyMusic.decode(row["music"]), motionURL: NativeVenueDetailsDTO.safeHTTPSURL(row["motionURL"] as? String))
    }

    /// Fails closed per session: a malformed row drops that session rather
    /// than the floor, but a row missing its price, its terms or its state is
    /// dropped rather than guessed. Guessing `included` would quote a
    /// minimum as a whole price.
    static func sessions(from row: [String: Any]) -> [NativePartySessionOffer] {
        guard let rows = row["sessions"] as? [[String: Any]] else { return [] }
        return rows.compactMap { entry in
            guard let id = clean(entry["id"]),
                  let name = clean(entry["name"]),
                  let startsAt = isoDate(entry["startsAt"]),
                  let priceCents = int(entry["priceCents"]), priceCents >= 0,
                  let terms = clean(entry["bottleTerms"]).flatMap(NativePartySessionOffer.Terms.init(rawValue:)),
                  let state = clean(entry["state"]).flatMap(NativePartySessionOffer.State.init(rawValue:)) else { return nil }
            let latitude = entry["latitude"] as? Double
            let longitude = entry["longitude"] as? Double
            // Half an address cannot be put on a map, so a session that
            // states one coordinate states neither.
            let hasPlace = latitude != nil && longitude != nil
            return NativePartySessionOffer(
                id: id,
                name: name,
                kind: clean(entry["kind"]) ?? "table",
                startsAt: startsAt,
                endsAt: isoDate(entry["endsAt"]),
                venueName: clean(entry["venueName"]),
                latitude: hasPlace ? latitude : nil,
                longitude: hasPlace ? longitude : nil,
                bottleCount: max(0, int(entry["bottleCount"]) ?? 0),
                terms: terms,
                priceCents: priceCents,
                remaining: max(0, int(entry["remaining"]) ?? 0),
                state: state
            )
        }
    }

    /// Scheduled beats fail closed: a malformed row drops that beat only, and
    /// out-of-order beats are sorted so "Now" derivation stays monotonic.
    static func beats(from row: [String: Any]) -> [NativePartyPassBeat] {
        guard let rows = row["runOfShow"] as? [[String: Any]] else { return [] }
        return rows.compactMap { beat in
            guard let title = clean(beat["title"]), let scheduledAt = isoDate(beat["scheduledAt"]) else { return nil }
            return NativePartyPassBeat(title: title, scheduledAt: scheduledAt)
        }.sorted { $0.scheduledAt < $1.scheduledAt }
    }

    private static func isoDate(_ value: Any?) -> Date? {
        guard let raw = clean(value) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }

    /// Only canonical host fields reach recipients (root aliases ignored).
    /// Prefers the ordered `host.destinationList` — labels are @handles or
    /// display names, never raw URLs — and falls back to the legacy
    /// `host.destinations` object for parties published before the change.
    static func destinations(from row: [String: Any]) -> [NativePartyPassDestination] {
        guard let host = row["host"] as? [String: Any] else { return [] }
        if let list = host["destinationList"] as? [[String: Any]], !list.isEmpty {
            return list.compactMap { entry in
                guard let kind = (entry["kind"] as? String).flatMap(NativeHostDestinationKind.init(rawValue:)),
                      let label = clean(entry["label"]), !label.lowercased().hasPrefix("http"),
                      let url = secureURL(entry["url"]) else { return nil }
                return NativePartyPassDestination(kind: kind, label: label, url: url, primary: entry["primary"] as? Bool == true)
            }
        }
        guard let source = host["destinations"] as? [String: Any] else { return [] }
        var results: [NativePartyPassDestination] = []
        if let url = secureURL(source["musicUrl"]) { results.append(NativePartyPassDestination(kind: .music, label: "Listen", url: url, primary: false)) }
        if let url = secureURL(source["merchUrl"]) { results.append(NativePartyPassDestination(kind: .merch, label: "Shop", url: url, primary: false)) }
        if let url = secureURL(source["websiteUrl"]) { results.append(NativePartyPassDestination(kind: .website, label: "Visit website", url: url, primary: false)) }
        if let social = source["primarySocial"] as? [String: Any], let url = secureURL(social["url"]), let platform = clean(social["platform"]) {
            // Legacy platform text is server-stored and untrusted: only a
            // recognized platform name may render; anything else says Social.
            let kind = NativeHostDestinationKind(rawValue: platform.lowercased())
            results.append(NativePartyPassDestination(kind: kind ?? .instagram, label: kind?.title ?? "Social", url: url, primary: true))
        }
        return results
    }

    static func hostHandle(from row: [String: Any]) -> String? {
        guard let host = row["host"] as? [String: Any], let handle = clean(host["handle"]) else { return nil }
        return "@\(handle.hasPrefix("@") ? String(handle.dropFirst()) : handle)"
    }

    private static func secureURL(_ value: Any?) -> URL? {
        guard let raw = clean(value), let url = URL(string: raw),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", components.host?.isEmpty == false else { return nil }
        return url
    }

    private static func objectRow(_ value: Any) -> [String: Any] {
        guard let row = value as? [String: Any] else { return [:] }
        if let data = row["data"] { return objectRow(data) }
        return row
    }

    private static func clean(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func int(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        return clean(value).flatMap(Int.init)
    }
}

struct NativeCheckoutSession: Equatable {
    var candidates: [String] = []
    var message: String?

    init(candidates: [String] = [], message: String? = nil) {
        self.candidates = candidates
        self.message = message
    }

    init(payload: Any) {
        candidates = Self.readCandidates(payload)
        message = Self.readMessage(payload)
    }

    var checkoutURLString: String? {
        candidates.compactMap(Self.normalizedCheckoutURL).first
    }

    private static let urlKeys: Set<String> = ["url", "checkoutUrl", "stripeCheckoutUrl", "redirectUrl", "sessionUrl", "paymentUrl", "checkout_url"]
    private static let sessionIDKeys: Set<String> = ["sessionId", "checkoutSessionId", "stripeSessionId", "session_id"]
    private static let checkoutNestingKeys = ["checkout", "session", "stripe", "data", "result", "json", "response"]

    private static func readCandidates(_ value: Any, allowIDKey: Bool = false, depth: Int = 0) -> [String] {
        guard depth <= 8 else { return [] }
        if let array = value as? [Any] { return array.flatMap { readCandidates($0, allowIDKey: allowIDKey, depth: depth + 1) } }
        guard let dict = value as? [String: Any] else { return [] }
        var found: [String] = []
        for (key, value) in dict {
            if (urlKeys.contains(key) || sessionIDKeys.contains(key) || (allowIDKey && key == "id")), let string = value as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { found.append(trimmed) }
            }
        }
        for (key, value) in dict {
            guard value is [String: Any] || value is [Any] else { continue }
            let lower = key.lowercased()
            let nestedLooksLikeCheckout = checkoutNestingKeys.contains { lower.contains($0) }
            found.append(contentsOf: readCandidates(value, allowIDKey: allowIDKey || nestedLooksLikeCheckout, depth: depth + 1))
        }
        return found
    }

    private static func readMessage(_ value: Any, depth: Int = 0) -> String? {
        guard depth <= 8 else { return nil }
        if let dict = value as? [String: Any] {
            if let message = dict["message"] as? String, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return message }
            for nestedKey in checkoutNestingKeys {
                if let nested = dict[nestedKey], let message = readMessage(nested, depth: depth + 1) { return message }
            }
        }
        return nil
    }

    static func normalizedCheckoutURL(_ candidate: String) -> String? {
        if isStripeCheckoutSessionID(candidate) { return "https://checkout.stripe.com/c/pay/\(candidate)" }
        guard let url = URL(string: candidate), let components = URLComponents(url: url, resolvingAgainstBaseURL: false), components.scheme?.lowercased() == "https", let host = components.host?.lowercased(), isAllowedStripeHost(host) else { return nil }
        return url.absoluteString
    }

    private static func isStripeCheckoutSessionID(_ candidate: String) -> Bool {
        guard candidate.hasPrefix("cs_test_") || candidate.hasPrefix("cs_live_") else { return false }
        return candidate.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func isAllowedStripeHost(_ host: String) -> Bool {
        host == "stripe.com" || host.hasSuffix(".stripe.com")
    }
}

struct NativeWalletLedgerAction: Codable, Equatable, Identifiable {
    var id: String
    var title: String?
    var type: String?
    var target: String?
}

struct NativeWalletLedgerRecord: Codable, Equatable, Identifiable {
    var id: String
    var productType: String
    var title: String
    var subtitle: String?
    var venueName: String?
    var providerName: String?
    var windowLabel: String?
    var paymentState: String
    var providerState: String
    var reservationReference: String?
    var amountCents: Int?
    var currency: String?
    var source: String?
    var receiptUrl: String?
    var actions: [NativeWalletLedgerAction]?
    var createdAt: String
    var updatedAt: String?

    var displayVenue: String { venueName ?? subtitle ?? providerName ?? "Bytspot" }
    var displayWindow: String { windowLabel ?? "Pending window" }
    var paymentStateLabel: String { Self.label(paymentState) }
    var providerStateLabel: String { Self.label(providerState) }
    var amountLabel: String? { amountCents.map { Self.money(cents: $0, currency: currency ?? "usd") } }
    var displayPayment: String { [paymentStateLabel, amountLabel].compactMap { $0 }.joined(separator: " · ") }
    var displayReservation: String { reservationReference.map { "Ref \($0)" } ?? providerStateLabel }

    private static func label(_ raw: String?) -> String { (raw ?? "pending").replacingOccurrences(of: "_", with: " ").capitalized }
    private static func money(cents: Int, currency: String) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency.uppercased()
        return formatter.string(from: NSNumber(value: Double(cents) / 100.0)) ?? "$\(Double(cents) / 100.0)"
    }
}

/// Pending-deletion state for the signed-in member. `purgeAfter` is the moment
/// the account stops being recoverable.
struct NativeAccountDeletionStatus: Codable, Equatable {
    let pendingDeletion: Bool
    let purgeAfter: String?
    let graceDays: Int

    static let inactive = NativeAccountDeletionStatus(pendingDeletion: false, purgeAfter: nil, graceDays: 30)

    var purgeDate: Date? { purgeAfter.flatMap(NativeAccountDeletionFormat.date(fromISO:)) }
}

struct NativeAccountDeletionReceipt: Codable, Equatable {
    let purgeAfter: String
    let graceDays: Int

    var purgeDate: Date? { NativeAccountDeletionFormat.date(fromISO: purgeAfter) }
}

enum NativeAccountDeletionFormat {
    static func date(fromISO value: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return withFraction.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    /// Whole days remaining, rounded up: a member with 12 hours left still has
    /// "1 day", never "0 days".
    static func daysRemaining(until purgeAfter: Date, now: Date = Date()) -> Int {
        let seconds = purgeAfter.timeIntervalSince(now)
        guard seconds > 0 else { return 0 }
        return Int((seconds / 86_400).rounded(.up))
    }

    static func countdown(until purgeAfter: Date, now: Date = Date()) -> String {
        let days = daysRemaining(until: purgeAfter, now: now)
        switch days {
        case 0: return "Your account is being deleted now."
        case 1: return "1 day left to restore your account."
        default: return "\(days) days left to restore your account."
        }
    }
}

struct NativeWalletLedgerSnapshot: Codable, Equatable {
    var source: String
    var count: Int
    var items: [NativeWalletLedgerRecord]
    var note: String?

    static let empty = NativeWalletLedgerSnapshot(source: "device_local", count: 0, items: [], note: "Device-local wallet fallback is available.")
}

struct NativeNotificationPreferences: Codable, Equatable {
    struct Push: Codable, Equatable {
        var reservations: Bool
        var promotions: Bool
        var reminders: Bool
        var insider: Bool
        var nearby: Bool
        /// `push.vibe`. Off unless this member turns it on. A missing or
        /// non-boolean value stays off, matching the API.
        var vibe: Bool

        init(reservations: Bool, promotions: Bool, reminders: Bool, insider: Bool, nearby: Bool, vibe: Bool = false) {
            self.reservations = reservations
            self.promotions = promotions
            self.reminders = reminders
            self.insider = insider
            self.nearby = nearby
            self.vibe = vibe
        }

        enum CodingKeys: String, CodingKey {
            case reservations, promotions, reminders, insider, nearby, vibe
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            reservations = try container.decode(Bool.self, forKey: .reservations)
            promotions = try container.decode(Bool.self, forKey: .promotions)
            reminders = try container.decode(Bool.self, forKey: .reminders)
            insider = try container.decode(Bool.self, forKey: .insider)
            nearby = try container.decode(Bool.self, forKey: .nearby)
            vibe = (try? container.decodeIfPresent(Bool.self, forKey: .vibe)) ?? false
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(reservations, forKey: .reservations)
            try container.encode(promotions, forKey: .promotions)
            try container.encode(reminders, forKey: .reminders)
            try container.encode(insider, forKey: .insider)
            try container.encode(nearby, forKey: .nearby)
            try container.encode(vibe, forKey: .vibe)
        }
    }
    struct Email: Codable, Equatable { var reservations: Bool; var promotions: Bool; var newsletter: Bool; var receipts: Bool }
    struct SMS: Codable, Equatable { var reservations: Bool; var reminders: Bool; var emergencies: Bool }

    var push: Push
    var email: Email
    var sms: SMS

    static let webDefaults = NativeNotificationPreferences(
        push: Push(reservations: true, promotions: true, reminders: true, insider: true, nearby: false, vibe: false),
        email: Email(reservations: true, promotions: false, newsletter: true, receipts: true),
        sms: SMS(reservations: true, reminders: true, emergencies: true)
    )
}

/// The five notification switches and the full preference body they save.
///
/// Hidden keys are forced here. The server still checks each key on its own,
/// so a removed switch cannot be left at a default that would keep sending.
enum NativeNotificationSettingsMapping {
    struct Switches: Equatable {
        var bookings: Bool
        var reminders: Bool
        var vibeMatches: Bool
        var emailsFromBytspot: Bool
        var textAlerts: Bool

        static let localDefaults = Switches(bookings: true, reminders: true, vibeMatches: false, emailsFromBytspot: false, textAlerts: true)
    }

    /// A merged switch is on only when every key it writes is already on, so
    /// a save does not turn a key the member had switched off back on.
    static func switches(from preferences: NativeNotificationPreferences) -> Switches {
        Switches(
            bookings: preferences.push.reservations,
            reminders: preferences.push.reminders,
            vibeMatches: preferences.push.vibe,
            emailsFromBytspot: preferences.email.promotions && preferences.email.newsletter,
            textAlerts: preferences.sms.reservations && preferences.sms.reminders && preferences.sms.emergencies
        )
    }

    static func preferences(from switches: Switches) -> NativeNotificationPreferences {
        NativeNotificationPreferences(
            push: .init(
                reservations: switches.bookings,
                promotions: false,
                reminders: switches.reminders,
                insider: false,
                nearby: false,
                vibe: switches.vibeMatches
            ),
            email: .init(
                reservations: true,
                promotions: switches.emailsFromBytspot,
                newsletter: switches.emailsFromBytspot,
                receipts: true
            ),
            sms: .init(
                reservations: switches.textAlerts,
                reminders: switches.textAlerts,
                emergencies: switches.textAlerts
            )
        )
    }
}

struct NativeUserPreferencesRecord: Codable, Equatable {
    struct Parking: Codable, Equatable { var covered: Bool?; var evCharging: Bool?; var security: String? }
    var interests: [String]?
    var vibes: [String]?
    var cuisines: [String]?
    var parking: Parking?
    /// Nil from a server that predates the avoid list and price ceiling.
    var avoid: [String]? = nil
    var priceCeiling: Int? = nil
}

struct NativeMutationSuccess: Codable, Equatable { var success: Bool?; var ok: Bool? }

struct NativeMobilityQuoteRecord: Codable, Equatable, Identifiable {
    var id: String
    var provider: String?
    var providerQuoteId: String?
    var serviceClass: String?
    var serviceTitle: String?
    var priceLabel: String?
    var etaLabel: String?
    var pickupLabel: String?
    var dropoffLabel: String?
    var cancellationLabel: String?
    var providerBookingMode: String?
    var requiresAccountLink: Bool?
    var currency: String?
    var expiresAt: String?
}

struct NativeMobilityRideRecord: Codable, Equatable, Identifiable {
    var id: String
    var quoteId: String?
    var provider: String?
    var providerReservationId: String?
    var reservationReference: String?
    var status: String?
    var serviceClass: String?
    var serviceTitle: String?
    var priceLabel: String?
    var etaLabel: String?
    var pickupLabel: String?
    var dropoffLabel: String?
    var vehicleLabel: String?
    var driverLabel: String?
    var driverName: String?
    var vehiclePlate: String?
    var vehicleMakeModel: String?
    var vehicleColor: String?
    var trackingUrl: String?
    var createdAt: String?
    var updatedAt: String?

    var normalizedProviderReservationId: String? { Self.clean(providerReservationId) ?? Self.clean(reservationReference) }
    var normalizedStatus: String { Self.clean(status)?.lowercased().replacingOccurrences(of: " ", with: "_") ?? "pending" }
    var normalizedDriverName: String? { Self.cleanAssigned(driverName) ?? Self.cleanAssigned(driverLabel) }
    var normalizedPlateLabel: String? { Self.clean(vehiclePlate) }
    var normalizedTrackingURL: URL? { Self.clean(trackingUrl).flatMap(URL.init(string:)) }
    var normalizedVehicleLine: String? {
        let vehicle = Self.clean(vehicleMakeModel) ?? Self.clean(vehicleLabel) ?? Self.clean(serviceTitle)
        let color = Self.clean(vehicleColor)
        return [color, vehicle].compactMap { $0 }.joined(separator: " ").nilIfEmpty
    }

    init(id: String, quoteId: String? = nil, provider: String? = nil, providerReservationId: String? = nil, reservationReference: String? = nil, status: String? = nil, serviceClass: String? = nil, serviceTitle: String? = nil, priceLabel: String? = nil, etaLabel: String? = nil, pickupLabel: String? = nil, dropoffLabel: String? = nil, vehicleLabel: String? = nil, driverLabel: String? = nil, driverName: String? = nil, vehiclePlate: String? = nil, vehicleMakeModel: String? = nil, vehicleColor: String? = nil, trackingUrl: String? = nil, createdAt: String? = nil, updatedAt: String? = nil) {
        self.id = id; self.quoteId = quoteId; self.provider = provider; self.providerReservationId = providerReservationId; self.reservationReference = reservationReference; self.status = status; self.serviceClass = serviceClass; self.serviceTitle = serviceTitle; self.priceLabel = priceLabel; self.etaLabel = etaLabel; self.pickupLabel = pickupLabel; self.dropoffLabel = dropoffLabel; self.vehicleLabel = vehicleLabel; self.driverLabel = driverLabel; self.driverName = driverName; self.vehiclePlate = vehiclePlate; self.vehicleMakeModel = vehicleMakeModel; self.vehicleColor = vehicleColor; self.trackingUrl = trackingUrl; self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey { case id, quoteId, quoteID, provider, providerReservationId, providerBookingId, externalReservationId, reservationReference, reservationCode, reference, bookingReference, status, serviceClass, serviceTitle, priceLabel, etaLabel, pickupLabel, dropoffLabel, vehicleLabel, vehicleName, vehicleMakeModel, vehicleColor, vehiclePlate, licensePlate, plateLabel, plate, driverLabel, driverName, driver, assignedDriver, vendorDriver, vehicle, car, template, trackingUrl, trackingURL, trackingLink, tracking, createdAt, updatedAt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.string(.id) ?? c.string(.reservationReference) ?? c.string(.reservationCode) ?? "BYT-RIDE-\(Int(Date().timeIntervalSince1970))"
        quoteId = c.string(.quoteId) ?? c.string(.quoteID)
        provider = c.string(.provider)
        providerReservationId = c.string(.providerReservationId) ?? c.string(.providerBookingId) ?? c.string(.externalReservationId) ?? c.nestedString(.template, ["providerReservationId", "providerBookingId", "externalReservationId"])
        reservationReference = c.string(.reservationReference) ?? c.string(.reservationCode) ?? c.string(.bookingReference) ?? c.string(.reference) ?? providerReservationId
        status = c.string(.status)
        serviceClass = c.string(.serviceClass)
        serviceTitle = c.string(.serviceTitle)
        priceLabel = c.string(.priceLabel)
        etaLabel = c.string(.etaLabel)
        pickupLabel = c.string(.pickupLabel)
        dropoffLabel = c.string(.dropoffLabel)
        let decodedDriverName = c.string(.driverName) ?? c.nestedString(.driver, ["name", "displayName", "fullName", "driverName", "label"]) ?? c.nestedString(.assignedDriver, ["name", "displayName", "fullName", "driverName", "label"]) ?? c.nestedString(.vendorDriver, ["name", "displayName", "fullName", "driverName", "label"]) ?? c.nestedString(.template, ["driverName", "driverLabel"])
        driverName = decodedDriverName ?? c.nestedNestedString(.template, "driver", ["name", "displayName", "fullName", "label"])
        driverLabel = c.string(.driverLabel) ?? driverName
        vehiclePlate = c.string(.vehiclePlate) ?? c.string(.licensePlate) ?? c.string(.plateLabel) ?? c.string(.plate) ?? c.nestedString(.vehicle, ["licensePlate", "plate", "plateLabel", "vehiclePlate"]) ?? c.nestedString(.car, ["licensePlate", "plate", "plateLabel", "vehiclePlate"]) ?? c.nestedString(.template, ["vehiclePlate", "licensePlate", "plateLabel", "plate"]) ?? c.nestedNestedString(.template, "vehicle", ["licensePlate", "plate", "plateLabel"])
        vehicleColor = c.string(.vehicleColor) ?? c.nestedString(.vehicle, ["color", "vehicleColor"]) ?? c.nestedString(.car, ["color", "vehicleColor"]) ?? c.nestedNestedString(.template, "vehicle", ["color", "vehicleColor"])
        vehicleMakeModel = c.string(.vehicleMakeModel) ?? c.string(.vehicleName) ?? c.nestedString(.vehicle, ["makeModel", "label", "name", "model"]) ?? c.nestedString(.car, ["makeModel", "label", "name", "model"]) ?? c.nestedString(.template, ["vehicleMakeModel", "vehicleName"]) ?? c.nestedNestedString(.template, "vehicle", ["makeModel", "label", "name", "model"])
        vehicleLabel = c.string(.vehicleLabel) ?? vehicleMakeModel
        trackingUrl = c.string(.trackingUrl) ?? c.string(.trackingURL) ?? c.string(.trackingLink) ?? c.nestedString(.tracking, ["url", "href", "link"]) ?? c.nestedString(.template, ["trackingUrl", "trackingURL", "trackingLink"])
        createdAt = c.string(.createdAt)
        updatedAt = c.string(.updatedAt)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(quoteId, forKey: .quoteId)
        try c.encodeIfPresent(provider, forKey: .provider)
        try c.encodeIfPresent(providerReservationId, forKey: .providerReservationId)
        try c.encodeIfPresent(reservationReference, forKey: .reservationReference)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(serviceClass, forKey: .serviceClass)
        try c.encodeIfPresent(serviceTitle, forKey: .serviceTitle)
        try c.encodeIfPresent(priceLabel, forKey: .priceLabel)
        try c.encodeIfPresent(etaLabel, forKey: .etaLabel)
        try c.encodeIfPresent(pickupLabel, forKey: .pickupLabel)
        try c.encodeIfPresent(dropoffLabel, forKey: .dropoffLabel)
        try c.encodeIfPresent(vehicleLabel, forKey: .vehicleLabel)
        try c.encodeIfPresent(driverLabel, forKey: .driverLabel)
        try c.encodeIfPresent(driverName, forKey: .driverName)
        try c.encodeIfPresent(vehiclePlate, forKey: .vehiclePlate)
        try c.encodeIfPresent(vehicleMakeModel, forKey: .vehicleMakeModel)
        try c.encodeIfPresent(vehicleColor, forKey: .vehicleColor)
        try c.encodeIfPresent(trackingUrl, forKey: .trackingUrl)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }

    private static func clean(_ value: String?) -> String? { value?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
    private static func cleanAssigned(_ value: String?) -> String? {
        guard let clean = clean(value) else { return nil }
        let lower = clean.lowercased()
        return lower.contains("pending") || lower.contains("dispatch") || lower.contains("matching") || lower.contains("assigned after") ? nil : clean
    }
}

private struct NativeAnyCodingKey: CodingKey { var stringValue: String; var intValue: Int? = nil; init?(stringValue: String) { self.stringValue = stringValue }; init?(intValue: Int) { self.stringValue = "\(intValue)"; self.intValue = intValue } }

private extension KeyedDecodingContainer where Key == NativeMobilityRideRecord.CodingKeys {
    func string(_ key: Key) -> String? { (try? decodeIfPresent(String.self, forKey: key))?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
    func nestedString(_ key: Key, _ names: [String]) -> String? {
        guard let nested = try? nestedContainer(keyedBy: NativeAnyCodingKey.self, forKey: key) else { return nil }
        return nested.firstString(names)
    }
    func nestedNestedString(_ key: Key, _ child: String, _ names: [String]) -> String? {
        guard let nested = try? nestedContainer(keyedBy: NativeAnyCodingKey.self, forKey: key), let childKey = NativeAnyCodingKey(stringValue: child), let child = try? nested.nestedContainer(keyedBy: NativeAnyCodingKey.self, forKey: childKey) else { return nil }
        return child.firstString(names)
    }
}

private extension KeyedDecodingContainer where Key == NativeAnyCodingKey {
    func firstString(_ names: [String]) -> String? {
        for name in names { if let key = NativeAnyCodingKey(stringValue: name), let value = (try? decodeIfPresent(String.self, forKey: key))?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty { return value } }
        return nil
    }
}

private extension String { var nilIfEmpty: String? { isEmpty ? nil : self } }

enum NativeMobilityRouteContract {
    static let routes = ["mobility.quotes.create", "mobility.reservations.create", "mobility.reservations.cancel", "mobility.trips.status"]
}

/// Coordinate-authoritative request builder for rides originating from an
/// event card. The backend receives labels for presentation and complete
/// coordinate pairs for dispatch; neither field is inferred from a venue name.
enum NativeEventRideBookingContract {
    static let source = "native-event-discovery"
    static let bookingType = "event_ride"
    static let maximumQuotedPickupDriftMiles = 100.0 / 1_609.344

    static func quoteInput(event: NativeVenueSummary, pickup: NativeLocationCoordinate) -> [String: Any]? {
        guard event.hasKnownCoordinates, !pickup.isFallback,
              NativeVenueSummary.hasValidMapCoordinate(latitude: pickup.latitude, longitude: pickup.longitude) else { return nil }
        let pickupLabel = "Current location"
        let dropoffLabel = event.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? event.name : event.address
        return [
            "bookingType": bookingType,
            "source": source,
            "eventId": event.id,
            "eventTitle": event.name,
            "pickup": pickupLabel,
            "dropoff": dropoffLabel,
            "pickupLabel": pickupLabel,
            "dropoffLabel": dropoffLabel,
            "pickupLocation": pickup.apiPoint(),
            "dropoffLocation": ["lat": event.latitude, "lng": event.longitude],
            "pickupLat": pickup.latitude,
            "pickupLng": pickup.longitude,
            "dropoffLat": event.latitude,
            "dropoffLng": event.longitude
        ]
    }

    static func reservationInput(quote: NativeMobilityQuoteRecord, event: NativeVenueSummary, pickup: NativeLocationCoordinate) -> [String: Any]? {
        guard var input = quoteInput(event: event, pickup: pickup) else { return nil }
        input["quoteId"] = quote.id
        input["provider"] = quote.provider ?? "bytspot"
        input["serviceClass"] = quote.serviceClass ?? "standard"
        input["serviceTitle"] = quote.serviceTitle ?? "Event ride"
        input["priceLabel"] = quote.priceLabel ?? "Price pending"
        input["etaLabel"] = quote.etaLabel ?? "ETA pending"
        input["requestMode"] = "reserve"
        return input
    }

    static func quotedPickupMatchesCurrent(_ quoted: NativeLocationCoordinate, current: NativeLocationCoordinate) -> Bool {
        guard !quoted.isFallback, !current.isFallback,
              NativeVenueSummary.hasValidMapCoordinate(latitude: quoted.latitude, longitude: quoted.longitude),
              NativeVenueSummary.hasValidMapCoordinate(latitude: current.latitude, longitude: current.longitude),
              let distance = quoted.distanceMiles(toLatitude: current.latitude, longitude: current.longitude) else { return false }
        return distance <= maximumQuotedPickupDriftMiles
    }
}

struct NativeMobilityDataAPI {
    let client: BytspotAPIClient

    func createQuote(input: [String: Any]) async throws -> NativeMobilityQuoteRecord {
        try await client.trpcDecode(NativeMobilityQuoteRecord.self, path: "/trpc/mobility.quotes.create", method: "POST", input: input)
    }

    func createReservation(input: [String: Any]) async throws -> NativeMobilityRideRecord {
        try await client.trpcDecode(NativeMobilityRideRecord.self, path: "/trpc/mobility.reservations.create", method: "POST", input: input)
    }

    func createBookingRequest(input: [String: Any]) async throws -> NativeMobilityRideRecord {
        try await createReservation(input: input)
    }

    func rideStatus(id: String) async throws -> NativeMobilityRideRecord {
        try await client.trpcDecode(NativeMobilityRideRecord.self, path: "/trpc/mobility.trips.status", method: "POST", input: ["id": id])
    }

    func cancelRide(id: String, reason: String? = nil) async throws -> NativeMutationSuccess {
        var input: [String: Any] = ["id": id]
        if let reason, !reason.isEmpty { input["reason"] = reason }
        return try await client.trpcDecode(NativeMutationSuccess.self, path: "/trpc/mobility.reservations.cancel", method: "POST", input: input)
    }
}

enum NativeCheckInV2Contract {
    static let createRoute = "/trpc/checkins.create"
    static let syncRoute = "/trpc/checkins.sync"
    static let reconcilePointsRoute = "/trpc/checkins.reconcilePoints"
    static let providerCountsRoute = "/trpc/checkins.providerCounts"
    static let venueIntelligenceRoute = "/trpc/venues.intelligence"
    static let verifyRoute = "/trpc/checkins.verify"
    static let manualTrustLevel = "staticDiscovery"
    static let manualSource = "native_ios_manual"

    static func manualCreateInput(venueId: String, idempotencyKey: String, observedAt: String? = nil, patchId: String? = nil) -> [String: Any] {
        var input: [String: Any] = ["venueId": venueId, "idempotencyKey": idempotencyKey, "trustLevel": manualTrustLevel, "source": manualSource]
        if let observedAt, !observedAt.isEmpty { input["observedAt"] = observedAt }
        if let patchId, !patchId.isEmpty { input["patchId"] = patchId }
        return input
    }
}

enum NativeLiveContentV2Contract {
    static let eventsListRoute = "/trpc/events.list"
    static let partyDraftCreateRoute = "/trpc/events.drafts.create"
    static let hostDestinationsGetRoute = "/trpc/events.hostDestinations.get"
    static let hostDestinationsSaveRoute = "/trpc/events.hostDestinations.save"
    static let partyDraftDeleteRoute = "/trpc/events.drafts.delete"
    static let partyPublishRoute = "/trpc/events.publish"
    static let partyCoverRoute = "/trpc/events.media.cover"
    static let partyMediaUploadRoute = "/trpc/events.media.upload"
    static let partyMediaResetRoute = "/trpc/events.media.reset"
    static let partyRSVPRoute = "/trpc/events.rsvp.create"
    static let partyTicketCheckoutRoute = "/trpc/events.tickets.createCheckout"
    static let partyItineraryRoute = "/trpc/events.itinerary.upsert"
    static let partyRoleAssignRoute = "/trpc/events.roles.assign"
    static let partyAudienceAttachRoute = "/trpc/events.audiences.attach"
    static let partyControlHostedRoute = "/trpc/events.control.hosted"
    static let partiesNearbyRoute = "/trpc/events.nearby"
    static let ticketmasterProvider = "ticketmaster"
    static let placesTextSearchRoute = "/trpc/places.textSearch"
    static let placesNearbySearchRoute = "/trpc/places.nearbySearch"
    static let placesRecommendRoute = "/trpc/places.recommend"
    static let placesFindRoute = "/trpc/places.find"
    static let placesEnrichRoute = "/trpc/places.enrich"
    static let vendorsMatchRoute = "/trpc/vendors.match"
    static let venueIntelligenceRoute = "/trpc/venues.intelligence"
    static let googleRoutesProxyStatus = "pending_backend_route"
    static let parkingSearchRoute = "/trpc/parking.search"
    static let parkingQuoteRoute = "/trpc/parking.quote"
    static let parkingReserveRoute = "/trpc/parking.reserve"
    static let parkingAvailabilityRoute = "/trpc/parking.availability"
    static let parkingCancelRoute = "/trpc/parking.cancel"
    static let menusListRoute = "/trpc/menus.list"
    static let menusGetRoute = "/trpc/menus.get"
    static let ordersQuoteRoute = "/trpc/orders.quote"
    static let ordersCreateRoute = "/trpc/orders.create"
    static let tablesSearchRoute = "/trpc/tables.search"
    static let tablesReserveRoute = "/trpc/tables.reserve"
    static let socialGroupsListRoute = "/trpc/social.groups.list"
    static let socialGroupsCreateRoute = "/trpc/social.groups.create"
    static let socialGroupsDeleteRoute = "/trpc/social.groups.delete"
    static let socialGroupsMembersAddRoute = "/trpc/social.groups.members.add"
    static let socialGroupsMembersRemoveRoute = "/trpc/social.groups.members.remove"
    static let socialInvitesCreateRoute = "/trpc/social.invites.create"
    static let socialInvitesListRoute = "/trpc/social.invites.list"
    static let socialInvitesRespondRoute = "/trpc/social.invites.respond"
    static let socialInvitesCancelRoute = "/trpc/social.invites.cancel"
    static let socialFriendsListRoute = "/trpc/social.friends.list"
    static let socialFriendsRemoveRoute = "/trpc/social.friends.remove"
    static let socialPeopleMetOptInRoute = "/trpc/social.peopleMet.optIn"
    static let socialPeopleMetOptOutRoute = "/trpc/social.peopleMet.optOut"
    static let socialPeopleMetStatusRoute = "/trpc/social.peopleMet.status"
    static let socialPeopleMetListRoute = "/trpc/social.peopleMet.list"
    static let userPresenceSummaryRoute = "/trpc/user.presence.summary"
    static let phase1Providers = ["apple_sign_in", "mapkit_corelocation", "google_places", "google_routes", "open_meteo", "ticketmaster"]
}

/// Home header presence. The count is everyone active in the window, not the
/// people a member knows: global counts are withheld below the server's floor
/// and fall back to accounts, and `none` renders no number at all rather than a
/// small one dressed up.
struct NativePresenceSummary: Codable, Equatable {
    let scope: String
    let count: Int?
    let windowMs: Int?
    /// Named only where the server has a catalog for the cell. Elsewhere the
    /// count is real and the place is not ours to name.
    var area: String?

    static let none = NativePresenceSummary(scope: "none", count: nil, windowMs: nil, area: nil)

    /// Copy must state scope and window; a bare number implies a density that
    /// has not been measured.
    var chipLabel: String? {
        guard let count, count > 0 else { return nil }
        switch scope {
        // The window is a day and the scope is the cell the member is in, so
        // the copy says both. A bare number invites the reader to supply a
        // scope of their own, which is how "active" becomes "active here now".
        case "area": return "\(count) in \(area ?? "your area") today"
        // Accounts, not presence. Said without the noun but still with a scope,
        // because "on Bytspot" is a place to have signed up and not a claim
        // about who is out.
        case "members": return "\(count) on Bytspot"
        default: return nil
        }
    }

    /// Only a measured area count is presence. The signup fallback must not wear
    /// the pulsing dot and people icon, which read as "here, now".
    var showsPresenceGlyphs: Bool { scope == "area" }
}

struct NativeCheckInCreateResponse: Codable, Equatable {
    var checkInId: String
    var venueId: String
    var trustLevel: String
    var pointsAwarded: Int
    var pointsBalance: Int?
    var syncedAt: String?
    var providerVisible: Bool?
}

struct NativeCheckInVenueCount: Codable, Equatable, Identifiable {
    var venueId: String
    var venueName: String?
    var manual: Int
    var verified: Int
    var activeNow: Int

    var id: String { venueId }
}

struct NativeCheckInProviderCountsResponse: Codable, Equatable {
    var total: Int
    var manual: Int
    var verified: Int
    var activeNow: Int
    var pendingSync: Int
    var updatedAt: String?
    var venues: [NativeCheckInVenueCount]?
}

struct NativeCheckInPointsReconciliation: Codable, Equatable {
    var pointsBalance: Int
    var pendingPoints: Int
    var reconciledAt: String?
}

struct NativeCheckInDataAPI {
    let client: BytspotAPIClient

    func createManualCheckIn(venueId: String, idempotencyKey: String, observedAt: String? = nil, patchId: String? = nil) async throws -> NativeCheckInCreateResponse {
        try await client.trpcDecode(NativeCheckInCreateResponse.self, path: NativeCheckInV2Contract.createRoute, method: "POST", input: NativeCheckInV2Contract.manualCreateInput(venueId: venueId, idempotencyKey: idempotencyKey, observedAt: observedAt, patchId: patchId))
    }

    func sync(records: [[String: Any]]) async throws -> [NativeCheckInCreateResponse] {
        try await client.trpcDecode([NativeCheckInCreateResponse].self, path: NativeCheckInV2Contract.syncRoute, method: "POST", input: ["records": records])
    }

    func reconcilePoints() async throws -> NativeCheckInPointsReconciliation {
        try await client.trpcDecode(NativeCheckInPointsReconciliation.self, path: NativeCheckInV2Contract.reconcilePointsRoute, method: "POST", input: [:])
    }

    func providerCounts(input: [String: Any] = ["window": "today"]) async throws -> NativeCheckInProviderCountsResponse {
        try await client.trpcDecode(NativeCheckInProviderCountsResponse.self, path: NativeCheckInV2Contract.providerCountsRoute, method: "POST", input: input)
    }
}

struct NativeAuthUserRecord: Codable, Equatable {
    var id: String?
    var email: String?
    var name: String?
}

struct NativeAuthResponse: Codable, Equatable {
    var token: String?
    var user: NativeAuthUserRecord?
    var isNewUser: Bool?
    /// False until the member enters the code emailed by `auth.sendEmailCode`.
    /// Apple and Google accounts are always true. Nil from an older server.
    var emailVerified: Bool?
    /// True when this sign-in cancelled a pending account deletion. The member
    /// must be told: they are being restored, not merely signed in.
    var deletionCancelled: Bool?
    /// Traded through `auth.refresh` for a new access token. Nil from an older
    /// server, or when the server could not issue one.
    var refreshToken: String?
}

struct NativeSessionRefreshResponse: Codable, Equatable {
    var token: String
    var refreshToken: String
}

/// Renewal rules shared by the session store and the renewer.
enum NativeSessionRenewalContract {
    static let refreshRoute = "auth.refresh"
    static let signOutRoute = "auth.signOut"
    /// Renewed this long before expiry, so a member returning after a few days
    /// away is never met by a lapsed token.
    static let renewWithin: TimeInterval = 2 * 24 * 60 * 60
    /// A token this young that the server refuses was not refused for its age,
    /// so renewing would only repeat the refusal.
    static let freshTokenGrace: TimeInterval = 60

    struct Claims: Equatable {
        var issuedAt: Date?
        var expiresAt: Date?
    }

    /// Reads `iat` and `exp` from a JWT without verifying it. Only used to time
    /// renewal; the server remains the judge of whether a token is valid.
    static func claims(of token: String) -> Claims {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return Claims() }
        var base64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return Claims() }
        func date(_ key: String) -> Date? { (json[key] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } }
        return Claims(issuedAt: date("iat"), expiresAt: date("exp"))
    }
}

struct NativeEmailCodeResponse: Codable, Equatable {
    var alreadyVerified: Bool
    var challengeId: String?
    var expiresInSecs: Int?
    var resendInSecs: Int?
}

struct NativeEmailVerifyResponse: Codable, Equatable {
    var emailVerified: Bool
}

struct NativePasswordResetCodeResponse: Codable, Equatable {
    var challengeId: String
    var expiresInSecs: Int?
    var resendInSecs: Int?
}

struct NativeAuthMeResponse: Codable, Equatable {
    struct User: Codable, Equatable {
        var id: String?
        var email: String?
        var emailVerified: Bool?
    }
    var user: User?
}

enum NativeEmailVerificationContract {
    static let sendCodeRoute = "auth.sendEmailCode"
    static let verifyRoute = "auth.verifyEmail"
    static let meRoute = "auth.me"
    static let requestPasswordResetRoute = "auth.requestPasswordReset"
    static let resetPasswordRoute = "auth.resetPassword"
    static let codeLength = 6
    static let defaultResendSecs = 60
    /// The server's `auth.resetPassword` minimum.
    static let newPasswordMinimum = 8

    static func sanitizedCode(_ raw: String) -> String {
        String(raw.filter(\.isNumber).prefix(codeLength))
    }
}

/// Adding Apple or Google sign-in to an existing account: by the code a sign-in
/// CONFLICT emails, or from Profile while signed in.
enum NativeAccountLinkContract {
    static let confirmRoute = "auth.confirmLink"
    static let methodsRoute = "auth.signInMethods"
    static let linkRoute = "auth.linkProvider"
    static let unlinkRoute = "auth.unlinkProvider"
}

/// The code a provider sign-in CONFLICT emailed to the account that owns the
/// email. Present only from a server that can link; an older one sends none.
struct NativeProviderLinkChallenge: Equatable, Identifiable {
    let challengeId: String
    let maskedEmail: String
    let provider: NativeAuthProvider
    var id: String { challengeId }
}

struct NativeSignInMethods: Codable, Equatable {
    var password: Bool
    var apple: Bool
    var google: Bool

    func isLinked(_ provider: NativeAuthProvider) -> Bool { provider == .apple ? apple : google }

    /// The server refuses to remove the last way in; the app hides the button.
    func canRemove(_ provider: NativeAuthProvider) -> Bool {
        isLinked(provider) && [password, provider == .apple ? false : apple, provider == .google ? false : google].contains(true)
    }
}

/// More emails on one account. Friends find you by any of them and any of them
/// signs in; the account email is where Bytspot sends everything.
enum NativeAccountEmailsContract {
    static let listRoute = "auth.emails"
    static let addRoute = "auth.addEmail"
    static let confirmRoute = "auth.confirmAddEmail"
    static let makeAccountEmailRoute = "auth.makeAccountEmail"
    static let removeRoute = "auth.removeEmail"

    struct Request {
        let path: String
        let input: [String: Any]
    }

    static func addRequest(email: String, makeAccountEmail: Bool) -> Request {
        Request(path: "/trpc/\(addRoute)", input: ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "makeAccountEmail": makeAccountEmail])
    }

    static func confirmRequest(challengeId: String, code: String) -> Request {
        Request(path: "/trpc/\(confirmRoute)", input: ["challengeId": challengeId, "code": code])
    }

    static func makeAccountEmailRequest(email: String) -> Request {
        Request(path: "/trpc/\(makeAccountEmailRoute)", input: ["email": email])
    }

    static func removeRequest(email: String) -> Request {
        Request(path: "/trpc/\(removeRoute)", input: ["email": email])
    }
}

struct NativeAccountEmails: Codable, Equatable {
    struct AccountEmail: Codable, Equatable {
        var email: String
        var confirmed: Bool
    }

    struct ExtraEmail: Codable, Equatable, Identifiable {
        var email: String
        var addedAt: String
        var id: String { email }
    }

    var accountEmail: AccountEmail
    var extraEmails: [ExtraEmail]
    var maxExtraEmails: Int

    var canAddEmail: Bool { Self.canAddEmail(accountEmailConfirmed: accountEmail.confirmed, extraCount: extraEmails.count, maxExtraEmails: maxExtraEmails) }

    /// The server refuses to add before the account email is confirmed or past the limit.
    static func canAddEmail(accountEmailConfirmed: Bool, extraCount: Int, maxExtraEmails: Int) -> Bool {
        accountEmailConfirmed && extraCount < maxExtraEmails
    }

    /// Friends can't find a member by a Hide My Email address, so Find friends
    /// asks for a real one while there's room to add it.
    var needsRealEmailPrompt: Bool {
        Self.isHideMyEmail(accountEmail.email) && extraEmails.allSatisfy { Self.isHideMyEmail($0.email) } && canAddEmail
    }

    static func isHideMyEmail(_ email: String) -> Bool {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasSuffix("@privaterelay.appleid.com")
    }
}

/// The code `auth.addEmail` sent to the new address.
struct NativeAddEmailChallenge: Codable, Equatable {
    var challengeId: String
    var maskedEmail: String
    var expiresInSecs: Int
    var resendInSecs: Int
}

struct NativeAccountEmailsAPI {
    var client: BytspotAPIClient

    #if DEBUG
    static let fixtureEnvironmentKey = "BYT_NATIVE_ACCOUNT_EMAILS_FIXTURE"
    static let standardFixture = NativeAccountEmails(accountEmail: .init(email: "member@example.com", confirmed: true), extraEmails: [.init(email: "member.work@example.com", addedAt: "2026-10-01T12:00:00.000Z")], maxExtraEmails: 5)
    static let hideMyEmailFixture = NativeAccountEmails(accountEmail: .init(email: "x7k2p9q4m1@privaterelay.appleid.com", confirmed: true), extraEmails: [], maxExtraEmails: 5)

    static func fixture(named raw: String?) -> NativeAccountEmails {
        raw?.lowercased() == "hidemyemail" ? hideMyEmailFixture : standardFixture
    }

    nonisolated(unsafe) private static var fixtureState: NativeAccountEmails?
    nonisolated(unsafe) private static var fixturePending: (email: String, makeAccountEmail: Bool)?

    private static var currentFixture: NativeAccountEmails {
        fixtureState ?? fixture(named: ProcessInfo.processInfo.environment[fixtureEnvironmentKey])
    }

    private static func updateFixture(_ change: (inout NativeAccountEmails) -> Void) -> NativeAccountEmails {
        var emails = currentFixture
        change(&emails)
        fixtureState = emails
        return emails
    }
    #endif

    func emails() async throws -> NativeAccountEmails {
        #if DEBUG
        if NativeProfileDataAPI.authenticatedFixturesRequested { return Self.currentFixture }
        #endif
        return try await client.trpcDecode(NativeAccountEmails.self, path: "/trpc/\(NativeAccountEmailsContract.listRoute)")
    }

    func addEmail(_ email: String, makeAccountEmail: Bool) async throws -> NativeAddEmailChallenge {
        #if DEBUG
        if NativeProfileDataAPI.authenticatedFixturesRequested {
            let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
            Self.fixturePending = (address, makeAccountEmail)
            let parts = address.split(separator: "@", maxSplits: 1)
            let masked = parts.count == 2 ? "\(parts[0].prefix(1))***@\(parts[1])" : address
            return NativeAddEmailChallenge(challengeId: "chal_fixture_add", maskedEmail: masked, expiresInSecs: 600, resendInSecs: 60)
        }
        #endif
        return try await send(NativeAccountEmailsContract.addRequest(email: email, makeAccountEmail: makeAccountEmail))
    }

    func confirmAddEmail(challengeId: String, code: String) async throws -> NativeAccountEmails {
        #if DEBUG
        if NativeProfileDataAPI.authenticatedFixturesRequested {
            guard let pending = Self.fixturePending else { return Self.currentFixture }
            Self.fixturePending = nil
            return Self.updateFixture { emails in
                if pending.makeAccountEmail {
                    emails.extraEmails.append(.init(email: emails.accountEmail.email, addedAt: "2026-10-11T12:00:00.000Z"))
                    emails.accountEmail = .init(email: pending.email, confirmed: true)
                } else {
                    emails.extraEmails.append(.init(email: pending.email, addedAt: "2026-10-11T12:00:00.000Z"))
                }
            }
        }
        #endif
        return try await send(NativeAccountEmailsContract.confirmRequest(challengeId: challengeId, code: code))
    }

    func makeAccountEmail(_ email: String) async throws -> NativeAccountEmails {
        #if DEBUG
        if NativeProfileDataAPI.authenticatedFixturesRequested {
            return Self.updateFixture { emails in
                guard let index = emails.extraEmails.firstIndex(where: { $0.email == email }) else { return }
                emails.extraEmails[index] = .init(email: emails.accountEmail.email, addedAt: emails.extraEmails[index].addedAt)
                emails.accountEmail = .init(email: email, confirmed: true)
            }
        }
        #endif
        return try await send(NativeAccountEmailsContract.makeAccountEmailRequest(email: email))
    }

    func removeEmail(_ email: String) async throws -> NativeAccountEmails {
        #if DEBUG
        if NativeProfileDataAPI.authenticatedFixturesRequested {
            return Self.updateFixture { $0.extraEmails.removeAll { $0.email == email } }
        }
        #endif
        return try await send(NativeAccountEmailsContract.removeRequest(email: email))
    }

    private func send<T: Decodable>(_ request: NativeAccountEmailsContract.Request) async throws -> T {
        try await client.trpcDecode(T.self, path: request.path, method: "POST", input: request.input)
    }
}

/// App Attest proof for auth.signup: the server checks the attestation comes
/// from this app on a real Apple device. Any failure (simulator, older device,
/// Apple unreachable) signs up without it rather than blocking the member.
enum NativeAppAttest {
    static let challengePath = "/trpc/auth.attestChallenge"

    static func signupAttestation(client: BytspotAPIClient) async -> [String: String]? {
        let service = DCAppAttestService.shared
        guard service.isSupported else { return nil }
        do {
            let payload = try await client.trpcPayload(path: challengePath, method: "POST", input: [:])
            guard let challenge = (payload as? [String: Any])?["challenge"] as? String, !challenge.isEmpty else { return nil }
            let keyID = try await service.generateKey()
            let attestation = try await service.attestKey(keyID, clientDataHash: clientDataHash(for: challenge))
            return input(keyID: keyID, attestation: attestation, challenge: challenge)
        } catch {
            return nil
        }
    }

    static func clientDataHash(for challenge: String) -> Data {
        Data(SHA256.hash(data: Data(challenge.utf8)))
    }

    static func input(keyID: String, attestation: Data, challenge: String) -> [String: String] {
        ["keyId": keyID, "attestation": attestation.base64EncodedString(), "challenge": challenge]
    }
}

enum NativeAuthRouteContract {
    static let routes = ["auth.signup", "auth.login", "auth.googleSignIn", "auth.appleSignIn"]
    static let storageKeys = ["bytspot_auth_token", "bytspot_user", "bytspot_user_name"]
    // The deployed backend currently recognizes the consumer Google flow as
    // "parker"; this is an API contract rather than the operating system.
    static let googleConsumerSurface = "parker"
    static let passwordRecoveryRoutes = ["/#/forgot-password", "/forgot-password", "/#/reset-password", "/reset-password"]
}

/// A member's own invite code from `auth.invite`.
struct NativeInvite: Codable, Equatable {
    let code: String
    let link: String
    let referralCount: Int
    /// Nil from a server that does not pay for referrals.
    var pointsPerReferral: Int? = nil
}

/// An invite code entered before an account exists. It rides along on the
/// next sign-up or provider sign-in as `ref`, then is cleared.
enum NativePendingInviteCode {
    static let storageKey = "bytspot_pending_invite_code"
    static let alphabet = Set("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    static let length = 6

    static func normalized(_ raw: String) -> String {
        raw.uppercased().filter { !$0.isWhitespace }
    }

    static func isValid(_ raw: String) -> Bool {
        let code = normalized(raw)
        return code.count == length && code.allSatisfy { alphabet.contains($0) }
    }

    /// The stored code, only when it is a valid invite code.
    static func current(in defaults: UserDefaults = .standard) -> String? {
        guard let stored = defaults.string(forKey: storageKey), isValid(stored) else { return nil }
        return normalized(stored)
    }

    static func save(_ raw: String, in defaults: UserDefaults = .standard) {
        let code = normalized(raw)
        if code.isEmpty { defaults.removeObject(forKey: storageKey) } else { defaults.set(code, forKey: storageKey) }
    }

    static func clear(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey)
    }

    /// Posted when an opened link brought a code, so a sign-up form already on screen fills it in.
    static let capturedNotification = Notification.Name("BytspotPendingInviteCodeCaptured")

    /// Keeps the code an invite link carries (`https://bytspot.app/?ref=CODE`) for the next sign-up.
    @discardableResult
    static func capture(from url: URL, in defaults: UserDefaults = .standard) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let ref = components.queryItems?.first(where: { $0.name == "ref" })?.value, isValid(ref) else { return false }
        save(ref, in: defaults)
        NotificationCenter.default.post(name: capturedNotification, object: nil)
        return true
    }
}

struct NativeAuthDataAPI {
    var client: BytspotAPIClient

    #if DEBUG
    static let fixtureInvite = NativeInvite(code: "AMA7K2", link: "https://bytspot.app/?ref=AMA7K2", referralCount: 2)
    #endif

    func appleSignIn(identityToken: String, email: String?, name: String?) async throws -> NativeAuthResponse {
        let input = Self.appleSignInInput(identityToken: identityToken, email: email, name: name, pendingInviteCode: NativePendingInviteCode.current())
        return try await client.trpcDecode(NativeAuthResponse.self, path: "/trpc/auth.appleSignIn", method: "POST", input: input)
    }

    func googleSignIn(idToken: String) async throws -> NativeAuthResponse {
        try await client.trpcDecode(NativeAuthResponse.self, path: "/trpc/auth.googleSignIn", method: "POST", input: Self.googleSignInInput(idToken: idToken, pendingInviteCode: NativePendingInviteCode.current()))
    }

    func invite() async throws -> NativeInvite {
        #if DEBUG
        if NativeProfileDataAPI.authenticatedFixturesRequested { return Self.fixtureInvite }
        #endif
        return try await client.trpcDecode(NativeInvite.self, path: "/trpc/auth.invite")
    }

    static func appleSignInInput(identityToken: String, email: String?, name: String?, pendingInviteCode: String?) -> [String: Any] {
        var input: [String: Any] = ["identityToken": identityToken, "ref": pendingInviteCode ?? "native_ios"]
        if let email, !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { input["email"] = email.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { input["name"] = name.trimmingCharacters(in: .whitespacesAndNewlines) }
        return input
    }

    static func googleSignInInput(idToken: String, pendingInviteCode: String?) -> [String: Any] {
        var input: [String: Any] = ["idToken": idToken, "surface": NativeAuthRouteContract.googleConsumerSurface]
        if let pendingInviteCode { input["ref"] = pendingInviteCode }
        return input
    }

    func signup(email: String, password: String, name: String, ref: String?) async throws -> NativeAuthResponse {
        try await client.trpcDecode(NativeAuthResponse.self, path: "/trpc/auth.signup", method: "POST", input: Self.signupInput(email: email, password: password, name: name, ref: ref, appAttest: await NativeAppAttest.signupAttestation(client: client)))
    }

    func login(email: String, password: String) async throws -> NativeAuthResponse {
        try await client.trpcDecode(NativeAuthResponse.self, path: "/trpc/auth.login", method: "POST", input: Self.loginInput(email: email, password: password))
    }

    func sendEmailCode() async throws -> NativeEmailCodeResponse {
        try await client.trpcDecode(NativeEmailCodeResponse.self, path: "/trpc/\(NativeEmailVerificationContract.sendCodeRoute)", method: "POST", input: [:])
    }

    func verifyEmail(challengeId: String, code: String) async throws -> NativeEmailVerifyResponse {
        try await client.trpcDecode(NativeEmailVerifyResponse.self, path: "/trpc/\(NativeEmailVerificationContract.verifyRoute)", method: "POST", input: ["challengeId": challengeId, "code": code])
    }

    func me() async throws -> NativeAuthMeResponse {
        try await client.trpcDecode(NativeAuthMeResponse.self, path: "/trpc/\(NativeEmailVerificationContract.meRoute)")
    }

    func refresh(refreshToken: String) async throws -> NativeSessionRefreshResponse {
        try await client.trpcDecode(NativeSessionRefreshResponse.self, path: "/trpc/\(NativeSessionRenewalContract.refreshRoute)", method: "POST", input: ["refreshToken": refreshToken])
    }

    func signOut(refreshToken: String) async throws {
        _ = try await client.trpcPayload(path: "/trpc/\(NativeSessionRenewalContract.signOutRoute)", method: "POST", input: ["refreshToken": refreshToken])
    }

    func requestPasswordReset(email: String) async throws -> NativePasswordResetCodeResponse {
        try await client.trpcDecode(NativePasswordResetCodeResponse.self, path: "/trpc/\(NativeEmailVerificationContract.requestPasswordResetRoute)", method: "POST", input: ["email": email.trimmingCharacters(in: .whitespacesAndNewlines)])
    }

    func resetPassword(challengeId: String, code: String, newPassword: String) async throws -> NativeAuthResponse {
        try await client.trpcDecode(NativeAuthResponse.self, path: "/trpc/\(NativeEmailVerificationContract.resetPasswordRoute)", method: "POST", input: ["challengeId": challengeId, "code": code, "password": newPassword])
    }

    func confirmLink(challengeId: String, code: String) async throws -> NativeAuthResponse {
        try await client.trpcDecode(NativeAuthResponse.self, path: "/trpc/\(NativeAccountLinkContract.confirmRoute)", method: "POST", input: ["challengeId": challengeId, "code": code])
    }

    func signInMethods() async throws -> NativeSignInMethods {
        try await client.trpcDecode(NativeSignInMethods.self, path: "/trpc/\(NativeAccountLinkContract.methodsRoute)")
    }

    func linkProvider(_ provider: NativeAuthProvider, idToken: String) async throws -> NativeSignInMethods {
        try await client.trpcDecode(NativeSignInMethods.self, path: "/trpc/\(NativeAccountLinkContract.linkRoute)", method: "POST", input: ["provider": provider.rawValue, "idToken": idToken])
    }

    func unlinkProvider(_ provider: NativeAuthProvider) async throws -> NativeSignInMethods {
        try await client.trpcDecode(NativeSignInMethods.self, path: "/trpc/\(NativeAccountLinkContract.unlinkRoute)", method: "POST", input: ["provider": provider.rawValue])
    }

    /// The `data.link` a linking server attaches to a provider sign-in CONFLICT.
    static func linkChallenge(in error: Error) -> NativeProviderLinkChallenge? {
        guard case let BytspotAPIClient.APIError.server(status, body) = error, status == 409,
              let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data),
              let link = findLink(in: root),
              let challengeId = link["challengeId"] as? String, !challengeId.isEmpty,
              let maskedEmail = link["maskedEmail"] as? String,
              let provider = (link["provider"] as? String).flatMap(NativeAuthProvider.init(rawValue:)) else { return nil }
        return NativeProviderLinkChallenge(challengeId: challengeId, maskedEmail: maskedEmail, provider: provider)
    }

    private static func findLink(in value: Any) -> [String: Any]? {
        if let dictionary = value as? [String: Any] {
            if let link = dictionary["link"] as? [String: Any] { return link }
            for child in dictionary.values { if let link = findLink(in: child) { return link } }
        } else if let array = value as? [Any] {
            for child in array { if let link = findLink(in: child) { return link } }
        }
        return nil
    }

    /// Link and sign-in method errors. The server's own wording is shown for
    /// refusals it explains: a wrong code, an ID another account uses, the last method.
    static func signInMethodMessage(for error: Error, fallback: String) -> String {
        if case let BytspotAPIClient.APIError.server(status, body) = error {
            if status == 401 { return "Your sign-in expired. Sign in again." }
            let message = serverMessage(in: body)
            if status == 409, !message.isEmpty, !message.hasPrefix("[") { return message }
        }
        return emailCodeMessage(for: error, fallback: fallback)
    }

    static func emailCodeMessage(for error: Error, fallback: String = "We couldn't send your code. Please try again.") -> String {
        if let urlError = error as? URLError,
           [.timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost].contains(urlError.code) {
            return "We couldn't connect. Check your internet and try again."
        }
        if case let BytspotAPIClient.APIError.server(status, body) = error {
            if status == 401 { return "Your sign-in expired. Sign in again to confirm your email." }
            let message = serverMessage(in: body)
            if status == 429 { return message.hasPrefix("Wait ") ? message : "Too many attempts. Wait a moment and try again." }
            if !message.isEmpty, !message.hasPrefix("["), status == 400 || status == 412 { return message }
        }
        return fallback
    }

    static func signupInput(email: String, password: String, name: String, ref: String?, appAttest: [String: String]? = nil) -> [String: Any] {
        var input: [String: Any] = ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password, "name": name.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let ref = ref?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !ref.isEmpty { input["ref"] = ref }
        if let appAttest { input["appAttest"] = appAttest }
        return input
    }

    static func loginInput(email: String, password: String) -> [String: Any] {
        ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password]
    }

    /// True when the backend refused the provider sign-in because a Bytspot
    /// account already owns this email (HTTP 409 / tRPC CONFLICT). The server
    /// never links on a matching email alone; see `linkChallenge(in:)`.
    static func isAccountConflict(_ error: Error) -> Bool {
        guard case let BytspotAPIClient.APIError.server(status, body) = error else { return false }
        if status == 409 { return true }
        if body.contains("\"code\":\"CONFLICT\"") { return true }
        return serverMessage(in: body).lowercased().contains("already exists")
    }

    static let suspendedMessage = "This account has been suspended."

    /// The server refuses a suspended account with FORBIDDEN and says so; the
    /// app repeats it as written rather than a generic sign-in failure.
    static func isAccountSuspended(_ error: Error) -> Bool {
        guard case let BytspotAPIClient.APIError.server(status, body) = error else { return false }
        guard status == 403 || body.contains("\"code\":\"FORBIDDEN\"") else { return false }
        return serverMessage(in: body) == suspendedMessage
    }

    static func userMessage(for error: Error, mode: NativeAuthMode) -> String {
        if let urlError = error as? URLError,
           [.timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost].contains(urlError.code) {
            return "We couldn't connect. Check your internet and try again."
        }
        if isAccountSuspended(error) { return suspendedMessage }
        if case let BytspotAPIClient.APIError.server(status, body) = error {
            let message = serverMessage(in: body).lowercased()
            if status == 429 { return "Too many attempts. Wait a moment and try again." }
            if message.contains("already") || message.contains("conflict") {
                return "An account already exists for this email. Log in, use Apple or Google, or reset your password."
            }
            if message.contains("invite") { return "That invite code isn't valid. Check it or leave it blank." }
            if mode == .login && (status == 401 || message.contains("credential") || message.contains("password") || message.contains("not found")) {
                return "The email or password is incorrect."
            }
        }
        return mode == .signup ? "We couldn't create your account. Please try again." : "We couldn't log you in. Please try again."
    }

    static func serverMessage(in body: String) -> String {
        guard let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else { return "" }
        return findMessage(in: root) ?? ""
    }

    private static func findMessage(in value: Any) -> String? {
        if let dictionary = value as? [String: Any] {
            if let message = dictionary["message"] as? String { return message }
            for child in dictionary.values { if let message = findMessage(in: child) { return message } }
        } else if let array = value as? [Any] {
            for child in array { if let message = findMessage(in: child) { return message } }
        }
        return nil
    }
}

struct NativeProfileDataAPI {
    let client: BytspotAPIClient

    #if DEBUG
    static let fixtureEnvironmentKey = "BYT_NATIVE_PROFILE_DATA_FIXTURES"

    static var authenticatedFixturesRequested: Bool {
        let raw = ProcessInfo.processInfo.environment[fixtureEnvironmentKey]?.lowercased()
        return NativeMigrationConfig.isNativeRootEnabled && (raw == "1" || raw == "true" || raw == "authenticated")
    }

    private var usesAuthenticatedFixtures: Bool { Self.authenticatedFixturesRequested }

    static let fixtureProfile = NativeUserProfileRecord(id: "native-fixture-user", email: "member@example.com", name: "Preview Member", phone: "+1 555 0100", profileImage: nil, address: "Example City", birthday: "1994-04-03")
    static let fixtureVehicles = [NativeVehicleRecord(id: "veh_fixture_1", type: "sedan", make: "Tesla", model: "Model 3", year: 2026, color: "Midnight Blue", licensePlate: "BYT-424", photo: nil, vin: nil, transmissionType: "automatic", trunkCategory: "full")]
    static let fixturePaymentMethods = [NativePaymentMethodRecord(id: "pm_fixture_1", type: "card", brand: "visa", last4: "4242", expiryMonth: "04", expiryYear: "30", isDefault: true)]
    static let fixtureNotificationPreferences = NativeNotificationPreferences.webDefaults
    static let fixtureUserPreferences = NativeUserPreferencesRecord(interests: nil, vibes: ["drinks"], cuisines: nil, parking: NativeUserPreferencesRecord.Parking(covered: true, evCharging: true, security: "premium"))
    static let fixtureSocialCircles = [NativeSocialCircle(id: "circle-fixture-close", name: "Close Friends", ownerUserId: "native-fixture-user", memberCount: 8, memberIDs: [], role: "owner"), NativeSocialCircle(id: "circle-fixture-crew", name: "Creator Crew", ownerUserId: "native-fixture-user", memberCount: 5, memberIDs: [], role: "admin")]
    #endif

    func loadProfile() async throws -> NativeUserProfileRecord {
        #if DEBUG
        if usesAuthenticatedFixtures { return Self.fixtureProfile }
        #endif
        return try await client.trpcDecode(NativeUserProfileRecord.self, path: "/trpc/user.profile.get")
    }

    func updateProfile(name: String?, phone: String?, address: String?, birthday: String?) async throws -> NativeUserProfileRecord {
        #if DEBUG
        if usesAuthenticatedFixtures {
            return NativeUserProfileRecord(id: Self.fixtureProfile.id, email: Self.fixtureProfile.email, name: name ?? Self.fixtureProfile.name, phone: phone ?? Self.fixtureProfile.phone, profileImage: nil, address: address ?? Self.fixtureProfile.address, birthday: birthday ?? Self.fixtureProfile.birthday)
        }
        #endif
        return try await client.trpcDecode(NativeUserProfileRecord.self, path: "/trpc/user.profile.update", method: "POST", input: Self.profileInput(name: name, phone: phone, address: address, birthday: birthday))
    }

    /// An empty phone, address or birthday is sent so the saved one is cleared;
    /// an empty name is never sent.
    static func profileInput(name: String?, phone: String?, address: String?, birthday: String?) -> [String: Any] {
        var input: [String: Any] = [:]
        if let name, !name.isEmpty { input["name"] = name }
        if let phone { input["phone"] = phone }
        if let address { input["address"] = address }
        if let birthday { input["birthday"] = birthday }
        return input
    }

    func listVehicles() async throws -> [NativeVehicleRecord] {
        #if DEBUG
        if usesAuthenticatedFixtures { return Self.fixtureVehicles }
        #endif
        return try await client.trpcDecode([NativeVehicleRecord].self, path: "/trpc/user.vehicles.list")
    }

    func addVehicle(_ vehicle: NativeVehicleRecord) async throws -> NativeVehicleRecord {
        #if DEBUG
        if usesAuthenticatedFixtures { return NativeVehicleRecord(id: "veh_fixture_new", type: vehicle.type, make: vehicle.make, model: vehicle.model, year: vehicle.year, color: vehicle.color, licensePlate: vehicle.licensePlate, photo: vehicle.photo, vin: vehicle.vin, transmissionType: vehicle.transmissionType, trunkCategory: vehicle.trunkCategory) }
        #endif
        return try await client.trpcDecode(NativeVehicleRecord.self, path: "/trpc/user.vehicles.add", method: "POST", input: vehicleInput(vehicle, includeID: false))
    }

    func updateVehicle(_ vehicle: NativeVehicleRecord) async throws -> NativeVehicleRecord {
        #if DEBUG
        if usesAuthenticatedFixtures { return vehicle }
        #endif
        return try await client.trpcDecode(NativeVehicleRecord.self, path: "/trpc/user.vehicles.update", method: "POST", input: vehicleInput(vehicle, includeID: true))
    }

    func removeVehicle(id: String) async throws {
        #if DEBUG
        if usesAuthenticatedFixtures { return }
        #endif
        _ = try await client.trpcPayload(path: "/trpc/user.vehicles.remove", method: "POST", input: ["id": id])
    }

    func listPaymentMethods() async throws -> [NativePaymentMethodRecord] {
        #if DEBUG
        if usesAuthenticatedFixtures { return Self.fixturePaymentMethods }
        #endif
        return try await client.trpcDecode([NativePaymentMethodRecord].self, path: "/trpc/payments.listMethods")
    }

    func createPaymentSetupSession() async throws -> NativePaymentSetupSession {
        #if DEBUG
        if usesAuthenticatedFixtures { return NativePaymentSetupSession(url: nil) }
        #endif
        return try await client.trpcDecode(NativePaymentSetupSession.self, path: "/trpc/payments.setupSession", method: "POST", input: ["successPath": "/profile/payment", "cancelPath": "/profile/payment"])
    }


    func loadWalletLedger(limit: Int = 20) async throws -> NativeWalletLedgerSnapshot {
        try await client.trpcDecode(NativeWalletLedgerSnapshot.self, path: "/trpc/native.walletLedger", method: "POST", input: ["limit": limit])
    }

    func listSocialCirclesViaRpc(fallback: [NativeSocialCircle] = []) async -> NativeSocialCircleSnapshot {
        #if DEBUG
        if usesAuthenticatedFixtures { return NativeSocialCircleSnapshot(source: .backend, groups: Self.fixtureSocialCircles) }
        #endif
        do {
            let payload = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.socialGroupsListRoute, input: Self.socialCircleListInput())
            let groups = NativeSocialCircle.normalizeSocialCircles(payload)
            if !groups.isEmpty { return NativeSocialCircleSnapshot(source: .backend, groups: groups) }
        } catch {}
        return NativeSocialCircleSnapshot(source: .fallback, groups: fallback)
    }

    func createSocialCircleViaRpc(name: String) async throws -> NativeSocialCircle? {
        let response = try await client.trpcPayload(path: NativeLiveContentV2Contract.socialGroupsCreateRoute, method: "POST", input: ["name": name, "privacy": "private", "surface": "network"])
        return (NativeSocialCircle.normalizeSocialCircle(response) ?? NativeSocialCircle.normalizeSocialCircles(response).first).map(NativeSocialCircle.ownedByCreator)
    }

    func addPersonToSocialCircleViaRpc(circleID: String, userID: String) async throws {
        _ = try await client.trpcPayload(path: NativeLiveContentV2Contract.socialGroupsMembersAddRoute, method: "POST", input: ["groupId": circleID, "userId": userID, "surface": "network"])
    }

    func deleteSocialCircleViaRpc(circleID: String) async throws {
        _ = try await client.trpcPayload(path: NativeLiveContentV2Contract.socialGroupsDeleteRoute, method: "POST", input: ["groupId": circleID, "surface": "network"])
    }

    func listSocialInvitationsViaRpc() async throws -> [NativeSocialInvitation] {
        let response = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.socialInvitesListRoute, input: ["surface": "network"])
        return NativeSocialInvitation.normalizeList(response)
    }

    func listFriendsViaRpc() async throws -> [NativeFriendSuggestion] {
        let response = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.socialFriendsListRoute, input: ["surface": "network"])
        return NativeFriendSuggestion.friends(from: response)
    }

    func removeFriendViaRpc(userID: String) async throws {
        _ = try await client.trpcPayload(path: NativeLiveContentV2Contract.socialFriendsRemoveRoute, method: "POST", input: ["userId": userID, "surface": "network"])
    }

    func sendSocialInvitationViaRpc(userID: String, circleID: String?) async throws -> NativeSocialInvitation? {
        try await sendSocialInvitationViaRpc(to: .account(userID), circleID: circleID)
    }

    func sendSocialInvitationViaRpc(to target: NativeFriendTarget, circleID: String?) async throws -> NativeSocialInvitation? {
        var input: [String: Any] = ["targetType": target.type, "targetValue": target.value, "surface": "network"]
        if let circleID { input["groupId"] = circleID }
        let response = try await client.trpcPayload(path: NativeLiveContentV2Contract.socialInvitesCreateRoute, method: "POST", input: input)
        return NativeSocialInvitation.normalize(response) ?? NativeSocialInvitation.normalizeList(response).first
    }

    func respondToSocialInvitationViaRpc(id: String, response: String) async throws {
        _ = try await client.trpcPayload(path: NativeLiveContentV2Contract.socialInvitesRespondRoute, method: "POST", input: ["inviteId": id, "response": response, "surface": "network"])
    }

    func cancelSocialInvitationViaRpc(id: String) async throws {
        _ = try await client.trpcPayload(path: NativeLiveContentV2Contract.socialInvitesCancelRoute, method: "POST", input: ["inviteId": id, "surface": "network"])
    }

    /// Coordinates are sent only for a real fix: a fallback coordinate would
    /// write a member into a cell they are not standing in, which inflates the
    /// one area we can name.
    func presenceSummaryViaRpc(at coordinate: NativeLocationCoordinate?) async throws -> NativePresenceSummary {
        let route = NativeLiveContentV2Contract.userPresenceSummaryRoute
        let payload: Any
        if let fix = coordinate {
            payload = try await client.trpcQueryPayload(path: route, input: fix.apiPoint())
        } else {
            payload = try await client.trpcPayload(path: route)
        }
        return try JSONDecoder().decode(NativePresenceSummary.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    func peopleMetStatusViaRpc(partyID: String) async throws -> Bool {
        let response = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.socialPeopleMetStatusRoute, input: ["partyId": partyID])
        return NativePeopleMetPerson.normalizeOptInStatus(response)
    }

    func peopleMetOptInViaRpc(partyID: String) async throws {
        _ = try await client.trpcPayload(path: NativeLiveContentV2Contract.socialPeopleMetOptInRoute, method: "POST", input: ["partyId": partyID])
    }

    func peopleMetOptOutViaRpc(partyID: String) async throws {
        _ = try await client.trpcPayload(path: NativeLiveContentV2Contract.socialPeopleMetOptOutRoute, method: "POST", input: ["partyId": partyID])
    }

    func peopleMetListViaRpc(partyID: String) async throws -> [NativePeopleMetPerson] {
        let response = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.socialPeopleMetListRoute, input: ["partyId": partyID])
        return NativePeopleMetPerson.normalizeList(response)
    }

    func setDefaultPaymentMethod(id: String) async throws {
        #if DEBUG
        if usesAuthenticatedFixtures { return }
        #endif
        _ = try await client.trpcPayload(path: "/trpc/payments.setDefaultMethod", method: "POST", input: ["paymentMethodId": id])
    }

    func removePaymentMethod(id: String) async throws {
        #if DEBUG
        if usesAuthenticatedFixtures { return }
        #endif
        _ = try await client.trpcPayload(path: "/trpc/payments.removeMethod", method: "POST", input: ["paymentMethodId": id])
    }

    func loadNotificationPreferences() async throws -> NativeNotificationPreferences {
        #if DEBUG
        if usesAuthenticatedFixtures { return Self.fixtureNotificationPreferences }
        #endif
        return try await client.trpcDecode(NativeNotificationPreferences.self, path: "/trpc/user.notifications.getPrefs")
    }

    func updateNotificationPreferences(_ preferences: NativeNotificationPreferences) async throws {
        #if DEBUG
        if usesAuthenticatedFixtures { return }
        #endif
        _ = try await client.trpcDecode(NativeMutationSuccess.self, path: "/trpc/user.notifications.updatePrefs", method: "POST", input: Self.notificationInput(preferences))
    }

    func loadUserPreferences() async throws -> NativeUserPreferencesRecord {
        #if DEBUG
        if usesAuthenticatedFixtures { return Self.fixtureUserPreferences }
        #endif
        return try await client.trpcDecode(NativeUserPreferencesRecord.self, path: "/trpc/user.preferences.get")
    }

    func updateUserPreferenceSummary(vibeToken: String? = nil, parking: NativeUserPreferencesRecord.Parking? = nil, filter: NativePreferenceFilter? = nil) async throws -> NativeUserPreferencesRecord {
        #if DEBUG
        if usesAuthenticatedFixtures { return NativeUserPreferencesRecord(interests: nil, vibes: vibeToken.map { [$0] } ?? Self.fixtureUserPreferences.vibes, cuisines: nil, parking: parking ?? Self.fixtureUserPreferences.parking, avoid: filter?.avoid, priceCeiling: filter?.priceCeiling) }
        #endif
        return try await client.trpcDecode(NativeUserPreferencesRecord.self, path: "/trpc/user.preferences.update", method: "POST", input: Self.userPreferencesInput(vibeToken: vibeToken, parking: parking, filter: filter))
    }

    static func notificationInput(_ preferences: NativeNotificationPreferences) -> [String: Any] {
        [
            "push": ["reservations": preferences.push.reservations, "promotions": preferences.push.promotions, "reminders": preferences.push.reminders, "insider": preferences.push.insider, "nearby": preferences.push.nearby, "vibe": preferences.push.vibe],
            "email": ["reservations": preferences.email.reservations, "promotions": preferences.email.promotions, "newsletter": preferences.email.newsletter, "receipts": preferences.email.receipts],
            "sms": ["reservations": preferences.sms.reservations, "reminders": preferences.sms.reminders, "emergencies": preferences.sms.emergencies]
        ]
    }

    static func userPreferencesInput(vibeToken: String? = nil, parking: NativeUserPreferencesRecord.Parking? = nil, filter: NativePreferenceFilter? = nil) -> [String: Any] {
        var input: [String: Any] = [:]
        if let vibeToken, !vibeToken.isEmpty { input["vibes"] = [vibeToken] }
        if let filter {
            // A cleared ceiling is sent as null so the saved one is removed.
            input["avoid"] = filter.avoid
            input["priceCeiling"] = filter.priceCeiling.map { $0 as Any } ?? NSNull()
        }
        if let parking {
            var parkingInput: [String: Any] = [:]
            if let covered = parking.covered { parkingInput["covered"] = covered }
            if let evCharging = parking.evCharging { parkingInput["evCharging"] = evCharging }
            if let security = parking.security, !security.isEmpty { parkingInput["security"] = security }
            if !parkingInput.isEmpty { input["parking"] = parkingInput }
        }
        return input
    }

    static func socialCircleListInput() -> [String: Any] { ["surface": "network"] }

    func loadAccountDeletionStatus() async throws -> NativeAccountDeletionStatus {
        try await client.trpcDecode(NativeAccountDeletionStatus.self, path: "/trpc/user.account.deletionStatus")
    }

    func requestAccountDeletion(reason: String?) async throws -> NativeAccountDeletionReceipt {
        try await client.trpcDecode(NativeAccountDeletionReceipt.self, path: "/trpc/user.account.requestDeletion", method: "POST", input: Self.accountDeletionInput(reason: reason))
    }

    func cancelAccountDeletion() async throws {
        _ = try await client.trpcPayload(path: "/trpc/user.account.cancelDeletion", method: "POST", input: [:])
    }

    static func accountDeletionInput(reason: String?) -> [String: Any] {
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? [:] : ["reason": trimmed]
    }

    private func vehicleInput(_ vehicle: NativeVehicleRecord, includeID: Bool) -> [String: Any] {
        var input: [String: Any] = [
            "type": vehicle.type,
            "make": vehicle.make,
            "model": vehicle.model,
            "year": vehicle.year,
            "color": vehicle.color,
            "licensePlate": vehicle.licensePlate,
            "transmissionType": vehicle.transmissionType,
            "trunkCategory": vehicle.trunkCategory
        ]
        if includeID { input["id"] = vehicle.id }
        if let photo = vehicle.photo, !photo.isEmpty { input["photo"] = photo }
        if let vin = vehicle.vin, !vin.isEmpty { input["vin"] = vin }
        return input
    }
}

@MainActor
final class NativeWalletLedgerStore: ObservableObject {
    @Published private(set) var snapshot = NativeWalletLedgerSnapshot.empty
    @Published private(set) var isRefreshing = false

    func refresh(sessionStore: BytspotSessionStore) async {
        guard NativeMigrationConfig.isNativeRootEnabled else { return }
        guard sessionStore.isAuthenticated else {
            snapshot = NativeWalletLedgerSnapshot.empty
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        let api = NativeProfileDataAPI(client: BytspotAPIClient(tokenProvider: { sessionStore.canAttachBearerToken ? sessionStore.token : nil }))
        do {
            snapshot = try await api.loadWalletLedger(limit: 20)
        } catch {
            snapshot = NativeWalletLedgerSnapshot(source: "unavailable", count: 0, items: [], note: "Server wallet unavailable; showing device-local fallback.")
        }
    }
}

struct NativePointsBalance: Decodable, Equatable {
    let total: Int
    let lifetime: Int
    let tier: String
}

struct NativePointsHistoryItem: Decodable, Equatable, Identifiable {
    let id: String
    let type: String
    let amount: Int
    let description: String
    let category: String
    let createdAt: String

    var signedAmount: Int { type == "spend" ? -abs(amount) : amount }
    var amountLabel: String { signedAmount >= 0 ? "+\(signedAmount)" : "\(signedAmount)" }
}

struct NativePointsSnapshot: Equatable {
    var balance: NativePointsBalance?
    var checkIns: Int?
    var history: [NativePointsHistoryItem]

    static let empty = NativePointsSnapshot(balance: nil, checkIns: nil, history: [])

    static func label(_ points: Int) -> String {
        points >= 1000 ? String(format: "%.1fK", Double(points) / 1000) : "\(points)"
    }

    var pointsLabel: String { balance.map { Self.label($0.total) } ?? "—" }
    var checkInsLabel: String { checkIns.map(String.init) ?? "—" }
}

/// The member's points and check-ins as the server recorded them.
struct NativePointsAPI {
    static let balancePath = "/trpc/user.points.get"
    static let historyPath = "/trpc/user.points.history"
    static let checkInCountPath = "/trpc/user.checkins.count"
    let client: BytspotAPIClient

    private struct HistoryPage: Decodable { let items: [NativePointsHistoryItem] }

    func balance() async throws -> NativePointsBalance {
        try await client.trpcDecode(NativePointsBalance.self, path: Self.balancePath)
    }

    func history(limit: Int = 20) async throws -> [NativePointsHistoryItem] {
        let payload = try await client.trpcQueryPayload(path: Self.historyPath, input: ["limit": limit])
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(HistoryPage.self, from: data).items
    }

    func checkInCount() async throws -> Int {
        let payload = try await client.trpcPayload(path: Self.checkInCountPath)
        guard let count = Self.count(from: payload) else { throw BytspotAPIClient.APIError.invalidResponse }
        return count
    }

    static func count(from payload: Any) -> Int? {
        if let count = payload as? Int { return count }
        guard let dict = payload as? [String: Any] else { return nil }
        return (dict["data"] as? Int) ?? (dict["json"] as? Int)
    }
}

@MainActor
final class NativePointsStore: ObservableObject {
    static let shared = NativePointsStore()
    @Published private(set) var snapshot = NativePointsSnapshot.empty
    /// Bumped when a check-in is confirmed so visible totals reload.
    @Published private(set) var revision = 0
    private var owner: String?

    func checkInConfirmed() { revision += 1 }

    func refresh(sessionStore: BytspotSessionStore) async {
        guard sessionStore.isAuthenticated, let token = sessionStore.token else {
            snapshot = .empty
            owner = nil
            return
        }
        let account = sessionStore.authenticatedUserID ?? token
        if owner != account {
            snapshot = .empty
            owner = account
        }
        let api = NativePointsAPI(client: BytspotAPIClient(tokenProvider: { sessionStore.canAttachBearerToken ? sessionStore.token : nil }))
        async let balance = try? api.balance()
        async let checkIns = try? api.checkInCount()
        async let history = try? api.history()
        let (newBalance, newCheckIns, newHistory) = await (balance, checkIns, history)
        guard owner == account, sessionStore.isAuthenticated else { return }
        var next = snapshot
        if let newBalance { next.balance = newBalance }
        if let newCheckIns { next.checkIns = newCheckIns }
        if let newHistory { next.history = newHistory }
        snapshot = next
    }
}

struct NativeAPISessionSnapshot: Equatable {
    enum Mode: Equatable { case signedOut, guest, tokenPresent }

    let mode: Mode
    let baseHost: String
    let route: String
    let attachesBearerToken: Bool

    var title: String {
        switch mode {
        case .signedOut: return "API session: signed out"
        case .guest: return "API session: guest preview"
        case .tokenPresent: return "API session: token ready"
        }
    }

    var subtitle: String {
        let auth = attachesBearerToken ? "Bearer token attached" : "No bearer token attached"
        return "\(auth) · \(baseHost)\(route)"
    }
}

@MainActor
final class NativeAPIState: ObservableObject {
    @Published private(set) var snapshot = NativeAPISessionSnapshot(mode: .signedOut, baseHost: "bytspot-api.onrender.com", route: "/health", attachesBearerToken: false)

    func refresh(sessionStore: BytspotSessionStore) {
        let mode: NativeAPISessionSnapshot.Mode = sessionStore.isAuthenticated ? .tokenPresent : sessionStore.isGuest ? .guest : .signedOut
        let client = BytspotAPIClient(tokenProvider: { sessionStore.canAttachBearerToken ? sessionStore.token : nil })
        do {
            let request = try client.makeRequest(path: "/health")
            snapshot = NativeAPISessionSnapshot(
                mode: mode,
                baseHost: request.url?.host ?? "bytspot-api.onrender.com",
                route: request.url?.path.isEmpty == false ? request.url?.path ?? "/health" : "/health",
                attachesBearerToken: request.value(forHTTPHeaderField: "Authorization") != nil
            )
        } catch {
            snapshot = NativeAPISessionSnapshot(mode: mode, baseHost: "configuration pending", route: "/health", attachesBearerToken: false)
        }
    }
}

/// Live canonical-membership source for the Map Functions gate. Explicit server
/// tiers take precedence; the legacy isPremium boolean maps to Platinum.
@MainActor
final class NativeMembershipTierStore: ObservableObject {
    @Published private(set) var tier: BytspotTier = .membershipPreview
    private var refreshGeneration = 0

    func refresh(sessionStore: BytspotSessionStore) async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let expectedToken = sessionStore.token
        let expectedUserID = sessionStore.authenticatedUserID
        tier = .green
        guard NativeMigrationConfig.isNativeRootEnabled else { return }
        if BytspotTier.membershipPreview == .platinum { tier = .platinum; return }
        guard sessionStore.isAuthenticated else { return }

        let client = BytspotAPIClient(tokenProvider: { expectedToken })
        do {
            let payload = try await client.json(path: "/trpc/subscription.status")
            guard Self.canApplyRefresh(
                generation: generation, currentGeneration: refreshGeneration,
                expectedToken: expectedToken, currentToken: sessionStore.token,
                expectedUserID: expectedUserID, currentUserID: sessionStore.authenticatedUserID
            ) else { return }
            tier = Self.findString(named: "membershipTier", in: payload)
                .flatMap(BytspotTier.init(rawValue:))
                ?? (Self.findBool(named: "isPremium", in: payload) == true ? .platinum : .green)
        } catch {
            guard generation == refreshGeneration else { return }
            tier = .green
        }
    }

    nonisolated static func canApplyRefresh(
        generation: Int, currentGeneration: Int,
        expectedToken: String?, currentToken: String?,
        expectedUserID: String?, currentUserID: String?
    ) -> Bool {
        generation == currentGeneration && expectedToken == currentToken && expectedUserID == currentUserID
    }

    /// Recursively extracts a named boolean from a decoded tRPC payload, tolerating
    /// either the plain ({result:{data:{isPremium}}}) or superjson
    /// ({result:{data:{json:{isPremium}}}}) envelope shape.
    nonisolated static func findBool(named name: String, in value: Any) -> Bool? {
        guard let dict = value as? [String: Any] else { return nil }
        if let flag = dict[name] as? Bool { return flag }
        if let number = dict[name] as? NSNumber { return number.boolValue }
        for child in dict.values { if let found = findBool(named: name, in: child) { return found } }
        return nil
    }

    /// Mirrors findBool for the plain and SuperJSON tRPC envelope shapes.
    nonisolated static func findString(named name: String, in value: Any) -> String? {
        guard let dict = value as? [String: Any] else { return nil }
        if let value = dict[name] as? String { return value }
        for child in dict.values { if let found = findString(named: name, in: child) { return found } }
        return nil
    }
}

struct NativeCrowdSummary: Equatable {
    let level: Int
    let label: String
    let waitMins: Int?
    /// `bytspot` / `user_report` / `sensor` are Live. Everything else — including
    /// `typical`, leftover `simulation`, and a missing source — is a catalog.
    let source: String?
    /// When the door, host, or sensor wrote the reading. Missing is not live.
    let recordedAt: Date?

    init(level: Int, label: String, waitMins: Int?, source: String? = nil, recordedAt: Date? = nil) {
        self.level = level
        self.label = label
        self.waitMins = waitMins
        self.source = source
        self.recordedAt = recordedAt
    }

    /// Timestamp fields a crowd payload may use. Missing or unreadable means not fresh.
    static func recordedDate(in value: [String: Any]) -> Date? {
        for key in ["recordedAt", "updatedAt", "observedAt"] {
            if let raw = value[key] as? String {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if let date = ISO8601DateFormatter.partyControlDate(from: trimmed) { return date }
            }
            if let number = value[key] as? NSNumber {
                let raw = number.doubleValue
                guard raw > 0 else { continue }
                let seconds = raw > 10_000_000_000 ? raw / 1000 : raw
                return Date(timeIntervalSince1970: seconds)
            }
        }
        return nil
    }

    var isLiveOccupancy: Bool {
        NativeCollapseInstrument.occupancyKind(source: source, recordedAt: recordedAt) == .live
    }
}

struct NativeParkingSummary: Equatable {
    let totalAvailable: Int
    let priceLabel: String
    /// `false` when the venue was synthesized from a thin projection (Find,
    /// AI pick, map-pin fallback) and no real parking data was loaded.
    /// Read sites must not display `totalAvailable` when this is `false`.
    let isKnown: Bool

    init(totalAvailable: Int, priceLabel: String, isKnown: Bool = true) {
        self.totalAvailable = totalAvailable
        self.priceLabel = priceLabel
        self.isKnown = isKnown
    }

    /// Venue `parking` from the API. Counts and prices are used only when the
    /// server labels them `live`; `stale` and `unknown` parking shows no count.
    static func fromVenuePayload(_ parking: [String: Any]?, fallbackPriceLabel: String? = nil) -> Self {
        guard let parking, (parking["freshness"] as? String) == "live" else {
            return Self(totalAvailable: 0, priceLabel: fallbackPriceLabel ?? "—", isKnown: false)
        }
        let total = (parking["totalAvailable"] as? NSNumber)?.intValue ?? 0
        let firstSpot = (parking["spots"] as? [[String: Any]])?.first
        let price = (firstSpot?["pricePerHr"] as? NSNumber).map { rate -> String in
            let value = rate.doubleValue
            return value.rounded() == value ? "$\(Int(value))/hr" : String(format: "$%.2f/hr", value)
        } ?? fallbackPriceLabel ?? "—"
        return Self(totalAvailable: max(total, 0), priceLabel: price)
    }
}

/// Google place types behind a Bytspot category. Kept in one place so the
/// question asked of Places and the label shown on the card cannot drift.
enum NativeDiscoverPlaceTypes {
    /// `coffee_shop` is the tight match; `cafe` is broader and catches the
    /// places Google files as a cafe without the narrower type. Both in one
    /// request, so the pair costs a single billed call.
    static let coffee = ["coffee_shop", "cafe"]
}

enum NativeDiscoverCategoryNormalizer {
    /// Categories repeat (restaurant, bar, ...) and are read every time a card is drawn,
    /// so each answer is remembered instead of scanning the phrase lists again.
    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 2_000
        return cache
    }()

    static func type(for rawType: String) -> String {
        if let known = cache.object(forKey: rawType as NSString) { return known as String }
        let resolved = uncachedType(for: rawType)
        cache.setObject(resolved as NSString, forKey: rawType as NSString)
        return resolved
    }

    static func uncachedType(for rawType: String) -> String {
        let text = rawType.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        let tokens = Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        if tokens == ["retreat"] || tokens == ["retreats"] { return "boutique_apartment" }
        let coffeeTokens: Set<String> = ["coffee", "cafe", "cafes", "café", "cafés", "espresso"]
        if !tokens.isDisjoint(with: coffeeTokens) { return "coffee" }

        let diningPhrases = ["fine dining", "casual dining", "family style", "fast casual", "fast food", "quick service", "food court", "pop up restaurant", "ghost kitchen", "virtual kitchen", "cloud kitchen", "food truck", "street food", "coffee shop", "tea house", "ice cream", "juice bar", "smoothie bar", "wine bar", "gastropub", "brewpub", "taproom", "soul food", "cajun creole", "latin american", "middle eastern", "sri lankan", "farm to table", "gluten free", "plant based", "raw food", "hot dog", "hot dogs", "sandwich shop", "rooftop dining", "waterfront dining", "garden dining", "outdoor patio", "chef table", "chef's table", "private dining", "communal dining", "interactive dining", "dinner theater", "dinner theatre", "live music dining", "dinner cruise", "scenic dining", "themed restaurant", "pop culture restaurant", "historic restaurant", "table service", "counter service", "self service", "buffet service", "banquet service", "drive thru", "curbside pickup", "afternoon tea", "late night dining", "coffee house", "espresso bar", "tea lounge", "bubble tea", "mocktail bar", "brewery restaurant", "distillery restaurant", "dinner show", "live music restaurant", "comedy dinner club", "sports restaurant", "karaoke restaurant", "cooking experience", "tasting menu", "wine pairing", "chef tasting", "chef's tasting", "airport restaurant", "hotel restaurant", "resort restaurant", "casino restaurant", "mall restaurant", "beach restaurant", "mountain restaurant", "floating restaurant", "train dining", "cruise ship dining"]
        if diningPhrases.contains(where: { text.contains($0) }) { return "dining" }

        let eventFirstPhrases = ["art exhibition", "museum event", "gallery opening", "craft fair", "fashion show", "photography exhibition", "antique show", "holiday market", "artisan market", "vendor fair", "boxing event", "mma event", "wrestling event", "golf tournament", "fitness challenge", "adventure race", "hiking trip", "camping event", "fishing tournament", "nature walk", "bird watching", "eco tour", "meditation session", "spa event", "coding bootcamp"]
        if eventFirstPhrases.contains(where: { text.contains($0) }) { return "entertainment" }

        let parkingPhrases = ["public parking", "street parking", "parking lot", "parking garage", "municipal parking", "downtown parking", "event parking", "private parking", "residential parking", "apartment parking", "office parking", "hotel parking", "restaurant parking", "retail parking", "shopping mall parking", "airport parking", "train station parking", "bus station parking", "ferry terminal parking", "park and ride", "transit parking", "self parking", "valet parking", "covered parking", "uncovered parking", "underground parking", "multi level garage", "surface lot", "reserved parking", "assigned parking", "overflow parking", "motorcycle parking", "bicycle parking", "rv parking", "camper parking", "bus parking", "truck parking", "trailer parking", "electric vehicle parking", "ev parking", "accessible parking", "ada parking", "family parking", "senior parking", "pregnancy parking", "vip parking", "staff parking", "visitor parking", "carpool parking", "ev charging", "charging station", "charging stations", "tesla supercharger", "fast charging", "solar powered parking", "green vehicle parking", "gated parking", "secured parking", "guarded parking", "cctv monitored", "well lit parking", "24/7 parking", "free parking", "paid parking", "hourly parking", "daily parking", "monthly parking", "subscription parking", "metered parking", "mobile payment parking", "festival parking", "stadium parking", "concert parking", "convention center parking", "wedding parking", "shuttle parking", "long term parking", "short term parking", "economy parking", "hotel valet", "vehicle storage", "car wash while parked", "parking with shuttle", "automated parking"]
        if parkingPhrases.contains(where: { text.contains($0) }) || tokens.contains("parking") || tokens.contains("garage") || tokens.contains("garages") || text.contains("park and ride") { return "parking" }

        let boutiqueStayPhrases = ["boutique apartment", "boutique stay", "private suite", "yoga retreat", "meditation retreat", "wellness retreat", "spiritual retreat", "detox retreat", "bed & breakfast", "bed breakfast", "b&b", "country inn", "boutique inn", "camping", "glamping", "rv park", "caravan park", "tiny house", "treehouse", "farm stay", "ranch stay", "safari lodge", "yurt", "dome stay", "castle hotel", "palace hotel", "floating hotel", "houseboat", "overwater bungalow", "ice hotel", "cave hotel", "lighthouse stay", "luxury tent", "beach resort", "mountain resort", "ski resort", "golf resort", "spa resort", "eco resort", "wellness resort", "family resort", "all inclusive resort", "island resort", "vacation rental", "holiday home", "apartment rental", "condo rental", "serviced apartment", "townhouse rental"]
        let boutiqueStayTokens: Set<String> = ["villa", "cabin", "cottage", "chalet", "yurt", "treehouse", "houseboat", "glamping"]
        if boutiqueStayPhrases.contains(where: { text.contains($0) }) || !tokens.isDisjoint(with: boutiqueStayTokens) { return "boutique_apartment" }

        if text.contains("mobility training") { return "fitness" }

        let mobilityPhrases = ["atv rental", "utv rental", "snowmobile rental", "jet ski rental", "luxury car rental", "exotic car rental", "off road vehicle tour", "off road vehicle tours", "horseback riding", "marine transportation", "cruise ship", "yacht charter", "boat rental", "water shuttle", "sailboat charter", "kayak rental", "canoe rental", "commercial flight", "commercial flights", "charter flight", "charter flights", "private jet", "helicopter charter", "air taxi", "seaplane", "hot air balloon", "chauffeur service", "limousine service"]
        let mobilityTokens: Set<String> = ["mobility", "transportation", "transfer", "transfers", "shuttle", "chauffeur", "limousine", "seaplane"]
        if mobilityPhrases.contains(where: { text.contains($0) }) || !tokens.isDisjoint(with: mobilityTokens) { return "mobility" }

        let fitnessPhrases = ["commercial gym", "boutique fitness studio", "personal training", "functional training", "strength training", "olympic weightlifting", "circuit training", "group fitness", "walking clubs", "spin class", "spin classes", "indoor cycling", "stair climbing", "elliptical training", "triathlon training", "tai chi", "mobility training", "flexibility class", "flexibility classes", "dance fitness", "dance cardio", "hip hop fitness", "salsa fitness", "ballet fitness", "belly dance fitness", "martial arts", "muay thai", "brazilian jiu jitsu", "krav maga", "mixed martial arts", "basketball training", "soccer training", "tennis training", "golf fitness", "baseball training", "volleyball training", "football training", "track field training", "cricket training", "trail running", "rock climbing", "mountain biking", "outdoor bootcamp", "outdoor bootcamps", "adventure racing", "aqua aerobics", "lap swimming", "water polo", "synchronized swimming", "surfing lesson", "surfing lessons", "recovery center", "recovery centers", "physical therapy", "sports massage", "infrared sauna", "cold plunge", "compression therapy", "stretch therapy", "recovery lounge", "senior fitness", "women's fitness", "kids fitness", "adaptive fitness", "prenatal fitness", "postnatal fitness", "corporate wellness", "medical fitness", "nutrition coaching", "health coaching", "health club", "recreation center", "community fitness center", "university gym", "hotel gym", "apartment gym", "outdoor fitness park", "climbing gym", "trampoline park", "ninja warrior gym"]
        let fitnessTokens: Set<String> = ["gym", "gyms", "fitness", "training", "weightlifting", "powerlifting", "crossfit", "hiit", "bootcamp", "cardio", "running", "jogging", "cycling", "rowing", "swimming", "yoga", "pilates", "barre", "qigong", "meditation", "breathwork", "stretching", "zumba", "jazzercise", "boxing", "kickboxing", "judo", "karate", "taekwondo", "mma", "wrestling", "hiking", "bouldering", "kayaking", "paddleboarding", "diving", "cryotherapy", "sauna", "wellness"]
        if fitnessPhrases.contains(where: { text.contains($0) }) || !tokens.isDisjoint(with: fitnessTokens) { return "fitness" }

        let shoppingPhrases = ["party supplies", "gift wrap", "wedding supplies", "personalized gift", "personalized gifts", "gift basket", "gift baskets", "greeting card", "greeting cards", "seasonal gift", "seasonal gifts", "designer fashion", "luxury watch", "luxury watches", "fine jewelry", "luxury beauty", "premium home decor", "collectible art", "eco friendly", "handmade goods", "fair trade", "vintage item", "vintage items", "antique item", "antique items", "refurbished product", "refurbished products", "local product", "local products", "department store", "department stores", "discount store", "discount stores", "outlet store", "outlet stores", "warehouse club", "warehouse clubs", "convenience store", "convenience stores", "specialty store", "specialty stores", "shopping mall", "shopping malls", "boutique shop", "boutique shops", "online marketplace", "online marketplaces", "pop up shop", "pop up shops"]
        let shoppingTokens: Set<String> = ["shopping", "shop", "shops", "store", "stores", "mall", "malls", "marketplace", "marketplaces", "retail", "supplies", "balloons", "decorations", "costumes", "invitations", "gifts", "flowers", "souvenirs", "fashion", "watches", "jewelry", "beauty", "decor", "luxury", "handmade", "vintage", "antique", "refurbished", "outlet", "boutique", "department", "discount", "warehouse", "convenience", "supermarket", "supermarkets", "hypermarket", "hypermarkets"]
        if shoppingPhrases.contains(where: { text.contains($0) }) || !tokens.isDisjoint(with: shoppingTokens) { return "shopping" }

        let eventPhrases = ["music festival", "comedy show", "theater play", "theatre play", "movie screening", "outdoor cinema", "talent show", "open mic", "karaoke event", "club night", "dj set", "pool party", "beach party", "rooftop party", "yacht party", "house party", "silent disco", "after party", "cocktail event", "happy hour", "bar crawl", "singles mixer", "professional sports", "amateur sports", "golf tournament", "boxing event", "mma event", "yoga class", "fitness bootcamp", "adventure race", "trade show", "networking event", "business summit", "product launch", "investor meeting", "career fair", "job fair", "startup pitch", "industry forum", "award ceremony", "training session", "certification program", "panel discussion", "book talk", "science fair", "educational camp", "language exchange", "coding bootcamp", "art exhibition", "museum event", "gallery opening", "cultural festival", "heritage celebration", "craft fair", "poetry reading", "literary festival", "book signing", "film festival", "fashion show", "photography exhibition", "food festival", "wine tasting", "beer festival", "whiskey tasting", "cocktail tasting", "cooking class", "food truck festival", "farmers market", "brunch event", "bbq competition", "dessert festival", "community festival", "neighborhood gathering", "charity event", "volunteer activity", "family reunion", "community market", "town hall", "children festival", "kids workshop", "story time", "family fun day", "petting zoo", "science activity", "holiday celebration", "character meet", "carnival event", "christmas event", "halloween event", "thanksgiving celebration", "new year", "independence day", "valentine", "st patrick", "lunar new year", "diwali", "hanukkah", "ramadan", "eid", "pride celebration", "health fair", "meditation session", "wellness retreat", "spa event", "mental health workshop", "nutrition seminar", "fitness challenge", "blood drive", "worship service", "prayer meeting", "religious festival", "tech conference", "lan party", "gaming tournament", "esports competition", "vr experience", "robotics competition", "product demo", "car show", "motorcycle rally", "racing event", "auto expo", "classic car meet", "off road event", "hiking trip", "camping event", "fishing tournament", "nature walk", "rock climbing", "bird watching", "eco tour", "flea market", "artisan market", "craft market", "antique show", "holiday market", "vendor fair", "engagement party", "bridal shower", "baby shower", "gender reveal", "birthday party", "anniversary celebration", "graduation party", "retirement party", "campaign event", "public hearing", "civic meeting", "voter registration", "virtual conference", "online workshop", "live stream", "virtual meetup", "online class", "virtual networking", "hybrid conference", "anime convention", "comic convention", "fan meetup", "collector show", "hobby club", "pet show", "home garden show", "boat show", "rv show", "maker faire", "cosplay event"]
        let eventTokens: Set<String> = ["event", "events", "concert", "concerts", "festival", "festivals", "show", "shows", "play", "plays", "musical", "musicals", "opera", "ballet", "circus", "screening", "screenings", "performance", "performances", "tournament", "tournaments", "marathon", "marathons", "triathlon", "triathlons", "conference", "conferences", "seminar", "seminars", "workshop", "workshops", "summit", "summits", "expo", "expos", "webinar", "webinars", "lecture", "lectures", "class", "classes", "training", "panel", "fair", "fairs", "exhibition", "exhibitions", "opening", "openings", "celebration", "celebrations", "fundraiser", "fundraisers", "meetup", "meetups", "retreat", "retreats", "hackathon", "hackathons", "rally", "rallies", "race", "races", "tour", "tours", "wedding", "weddings", "quinceanera", "quinceañera", "mitzvah", "debate", "debates", "convention", "conventions", "cosplay", "ticketed", "recurring", "virtual", "hybrid"]
        if eventPhrases.contains(where: { text.contains($0) }) || !tokens.isDisjoint(with: eventTokens) { return "entertainment" }

        let diningTokens: Set<String> = ["restaurant", "restaurants", "food", "dining", "diner", "bistro", "brasserie", "buffet", "cafeteria", "qsr", "kitchen", "vendor", "bakery", "patisserie", "dessert", "creamery", "juice", "smoothie", "american", "southern", "cajun", "creole", "bbq", "mexican", "tex", "mex", "caribbean", "italian", "french", "spanish", "portuguese", "greek", "mediterranean", "turkish", "lebanese", "israeli", "indian", "pakistani", "bangladeshi", "nepalese", "chinese", "japanese", "korean", "thai", "vietnamese", "filipino", "malaysian", "indonesian", "singaporean", "taiwanese", "mongolian", "african", "ethiopian", "moroccan", "nigerian", "brazilian", "peruvian", "argentine", "hawaiian", "fusion", "international", "seafood", "steakhouse", "sushi", "ramen", "noodle", "pizza", "burger", "sandwich", "deli", "chicken", "wings", "taco", "tacos", "burrito", "burritos", "hotdog", "hotdogs", "breakfast", "brunch", "pancake", "creperie", "salad", "soup", "vegan", "vegetarian", "organic", "halal", "kosher", "takeout", "delivery", "catering", "lunch", "dinner", "snacks"]
        if !tokens.isDisjoint(with: diningTokens) { return "dining" }

        let phrases = ["after hours", "after dark", "open late", "live entertainment", "open mic", "night market", "beach party", "house party", "yacht party", "private club", "thermal bath", "holiday light", "ice rink", "outdoor concert", "street festival", "music festival", "mini golf", "entertainment complex", "entertainment center"]
        let nightlifeTokens: Set<String> = ["nightlife", "night", "nightclub", "nightclubs", "pub", "pubs", "club", "clubs", "lounge", "lounges", "cocktail", "cocktails", "strip", "adult", "gentlemen", "speakeasy", "tavern", "brewery", "wine", "whiskey", "beer", "rooftop", "edm", "hip", "hop", "latin", "lgbtq", "dance", "salsa", "bachata", "swing", "ballroom", "music", "concert", "concerts", "jazz", "blues", "rock", "comedy", "improv", "karaoke", "casino", "casinos", "gaming", "poker", "cabaret", "burlesque", "theater", "theaters", "theatre", "theatres", "musical", "musicals", "museum", "museums", "gallery", "galleries", "festival", "festivals", "arcade", "arcades", "vr", "esports", "bowling", "billiards", "trivia", "escape", "axe", "hookah", "shisha", "cigar"]
        if phrases.contains(where: { text.contains($0) }) || !tokens.isDisjoint(with: nightlifeTokens) { return "nightlife" }
        if tokens.contains("bar") || tokens.contains("bars") { return "nightlife" }
        if tokens.contains("parking") || tokens.contains("garage") { return "parking" }
        if tokens.contains("shopping") || tokens.contains("shop") || tokens.contains("shops") || tokens.contains("store") || tokens.contains("mall") || tokens.contains("market") { return "shopping" }
        if tokens.contains("event") || tokens.contains("events") || tokens.contains("stadium") { return "entertainment" }
        if tokens.contains("gym") || tokens.contains("fitness") || tokens.contains("wellness") { return "fitness" }
        if tokens.contains("park") || tokens.contains("parks") { return "venue" }
        if tokens.contains("mobility") || tokens.contains("transfer") || tokens.contains("ride") || tokens.contains("transport") { return "mobility" }
        if tokens.contains("service") || tokens.contains("services") { return "service" }
        if text.contains("boutique apartment") || text.contains("boutique stay") || text.contains("private suite") { return "boutique_apartment" }
        return rawType.isEmpty ? "venue" : rawType
    }
}

/// Supplied descriptive facts only. None of these fields grants booking,
/// check-in, vendor control, or live-availability authority.
/// A Google photograph with the photographer credit Google requires beside it.
struct NativeGooglePhoto: Equatable {
    let url: URL
    let attribution: String?
}

struct NativeVenueRichDetails: Equatable {
    enum Source: Equatable {
        case venue
        case googlePlaces(placeID: String)
    }

    var source: Source = .venue
    var supplementarySource: Source? = nil
    var description: String? = nil
    var photoURLs: [URL]? = nil
    /// Travels with `photoURLs`, so borrowed imagery can never be mistaken for
    /// supplied media once details are merged.
    var photoProvenance: NativeVenuePhotoProvenance = .borrowed
    var vibeVideoURL: URL? = nil
    var phone: String? = nil
    var menuURL: URL? = nil
    var websiteURL: URL? = nil
    var hours: [String]? = nil
    var amenities: [String]? = nil
    var accessibility: [String]? = nil
    var rules: [String]? = nil
    var cancellationPolicy: String? = nil
    var price: String? = nil
    var vendorName: String? = nil
    /// A hand-checked OpenTable or Resy handoff. Travels with its provider
    /// label so the button always names where the guest is going.
    var tableBookingURL: URL? = nil
    var tableBookingProvider: String? = nil
    /// The restaurant's own ordering page, checked by an admin. The guest orders
    /// and pays there. No provider means the page is on its own website.
    var orderingURL: URL? = nil
    var orderingProvider: String? = nil
    /// Set only from places.details. A listed place shows these as its cover;
    /// a Bytspot-controlled venue never does.
    var googlePhotos: [NativeGooglePhoto]? = nil

    var phoneURL: URL? { NativeVenueDetailsDTO.safePhoneURL(phone) }
    var hasGoogleFacts: Bool {
        if case .googlePlaces = source { return true }
        if case .googlePlaces? = supplementarySource { return true }
        return false
    }

    /// Fill missing descriptive facts, never replace supplied venue facts or
    /// attach provider fulfillment authority. Keep both source labels.
    func supplementing(with extra: NativeVenueRichDetails) -> NativeVenueRichDetails {
        var result = self
        result.supplementarySource = extra.source
        result.description = description ?? extra.description
        result.photoURLs = photoURLs ?? extra.photoURLs
        result.photoProvenance = photoURLs == nil ? extra.photoProvenance : photoProvenance
        result.googlePhotos = googlePhotos ?? extra.googlePhotos
        result.phone = phone ?? extra.phone
        result.websiteURL = websiteURL ?? extra.websiteURL
        result.hours = hours ?? extra.hours
        result.price = price ?? extra.price
        if tableBookingURL == nil {
            result.tableBookingURL = extra.tableBookingURL
            result.tableBookingProvider = extra.tableBookingProvider
        }
        if orderingURL == nil {
            result.orderingURL = extra.orderingURL
            result.orderingProvider = extra.orderingProvider
        }
        return result
    }

    fileprivate var hasSuppliedFacts: Bool {
        description != nil || photoURLs != nil || vibeVideoURL != nil
            || phone != nil || menuURL != nil || websiteURL != nil || hours != nil
            || amenities != nil || accessibility != nil || rules != nil
            || cancellationPolicy != nil || price != nil || vendorName != nil
            || tableBookingURL != nil || orderingURL != nil
    }
}

/// Pure, source-specific parsing. Do not use Places search/name matching to
/// attach details, or treat a venue's display ID as a Google identifier.
enum NativeVenueDetailsDTO {
    static func safeHTTPSURL(_ value: String?) -> URL? {
        guard let value else { return nil }
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty,
              raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let decoded = raw.removingPercentEncoding,
              decoded.rangeOfCharacter(from: .controlCharacters) == nil,
              !decoded.contains("\\"),
              let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              let host = components.host, !host.isEmpty,
              host.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              !host.contains("@"),
              let url = components.url else { return nil }
        return url
    }

    /// Accept ordinary formatted phone numbers, not dial commands, extensions,
    /// USSD codes, or URLs supplied by the server.
    static func safePhoneURL(_ value: String?) -> URL? {
        guard let value else { return nil }
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "+0123456789 ()-.")
        guard !raw.isEmpty, raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let normalized = raw.filter { "+0123456789".contains($0) }
        let digits = normalized.filter { "0123456789".contains($0) }
        guard (7...15).contains(digits.count),
              normalized == digits || normalized == "+" + digits else { return nil }
        return URL(string: "tel:" + normalized)
    }

    /// Preserve the source's exact opaque ID; never trim, case-fold or derive it.
    static func exactGooglePlaceID(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty,
              value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").contains($0) }) else { return nil }
        return value
    }

    /// Optional internal fields are read only when explicitly supplied. Today's
    /// venues.list has entryPrice, but no description/contact/amenity contract.
    static func venueDetails(from item: [String: Any]) -> NativeVenueRichDetails? {
        var details = NativeVenueRichDetails()
        details.description = text(item["description"])
        details.photoURLs = photos(item["photoUrls"])
        details.photoProvenance = NativeVenuePhotoProvenance.parse(item["photoProvenance"] ?? item["photo_provenance"])
        details.vibeVideoURL = safeHTTPSURL(item["vibeVideoUrl"] as? String)
        details.phone = safePhoneURL(item["phone"] as? String) == nil ? nil : text(item["phone"])
        details.menuURL = safeHTTPSURL(item["menuUrl"] as? String)
        details.websiteURL = safeHTTPSURL(item["websiteUrl"] as? String)
        details.hours = strings(item["openingHours"])
        details.amenities = strings(item["amenities"])
        details.accessibility = strings(item["accessibility"])
        details.rules = strings(item["rules"])
        details.cancellationPolicy = text(item["cancellationPolicy"])
        details.price = text(item["entryPrice"])
        details.vendorName = text(item["vendorName"])
        (details.orderingURL, details.orderingProvider) = ordering(item["ordering"])
        return details.hasSuppliedFacts ? details : nil
    }

    /// Maps the actual places.details { place } DTO, not Google's upstream DTO.
    /// A missing/null place or a mismatched placeId can never enrich this venue.
    static func placeDetails(from payload: Any, googlePlaceID: String) -> NativeVenueRichDetails? {
        guard exactGooglePlaceID(googlePlaceID) == googlePlaceID,
              let root = BytspotAPIClient.unwrapTRPCData(payload) as? [String: Any],
              let place = root["place"] as? [String: Any],
              place["placeId"] as? String == googlePlaceID else { return nil }
        var details = NativeVenueRichDetails(source: .googlePlaces(placeID: googlePlaceID))
        details.description = text(place["editorialSummary"])
        details.photoURLs = photos(place["photoUrls"])
        details.googlePhotos = googlePhotos(place["photoUrls"], attributions: place["photoAttributions"])
        details.websiteURL = safeHTTPSURL(place["websiteUri"] as? String)
        details.phone = safePhoneURL(place["phone"] as? String) == nil ? nil : text(place["phone"])
        details.hours = strings(place["openingHours"])
        let priceLabels = ["PRICE_LEVEL_FREE": "Free (provider price category)", "PRICE_LEVEL_INEXPENSIVE": "Inexpensive",
                           "PRICE_LEVEL_MODERATE": "Moderate", "PRICE_LEVEL_EXPENSIVE": "Expensive",
                           "PRICE_LEVEL_VERY_EXPENSIVE": "Very expensive"]
        details.price = text(place["priceLevel"]).flatMap { priceLabels[$0] }
        // isOpen, reviews, types and websiteUri do not imply availability,
        // amenities, vendor ownership, a menu, or an external booking action.
        // Only the server's hand-checked `booking` list names a handoff.
        if let booking = tableBooking(place["booking"]) {
            details.tableBookingURL = booking.url
            details.tableBookingProvider = booking.label
        }
        (details.orderingURL, details.orderingProvider) = ordering(place["ordering"])
        return details.hasSuppliedFacts ? details : nil
    }

    /// A booking link from the server's hand-checked list, re-checked so a
    /// malformed or foreign link can never become a button.
    static func tableBooking(_ value: Any?) -> (url: URL, label: String)? {
        guard let booking = value as? [String: Any], let provider = booking["provider"] as? String,
              let raw = booking["url"] as? String, let url = safeHTTPSURL(raw),
              let host = url.host?.lowercased(),
              let rule = NativeBookingProviders.all[provider], rule.hosts.contains(host) else { return nil }
        return (url, rule.label)
    }

    /// Only the server's admin-checked ordering page, and only over https.
    static func ordering(_ value: Any?) -> (URL?, String?) {
        guard let link = value as? [String: Any], let url = safeHTTPSURL(link["url"] as? String) else { return (nil, nil) }
        return (url, text(link["label"]))
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func strings(_ value: Any?) -> [String]? {
        guard let values = value as? [String] else { return nil }
        let cleaned = values.compactMap { text($0) }
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func photos(_ value: Any?) -> [URL]? {
        guard let values = value as? [String] else { return nil }
        let urls = values.compactMap { safeHTTPSURL($0) }
        return urls.isEmpty ? nil : urls
    }

    /// Credits are paired by position before any URL is dropped, so a refused
    /// URL can never shift a photographer's name onto someone else's photo.
    static func googlePhotos(_ value: Any?, attributions: Any?) -> [NativeGooglePhoto]? {
        guard let values = value as? [String] else { return nil }
        let credits = attributions as? [Any] ?? []
        let result = values.enumerated().compactMap { index, raw -> NativeGooglePhoto? in
            guard let url = safeHTTPSURL(raw) else { return nil }
            return NativeGooglePhoto(url: url, attribution: index < credits.count ? text(credits[index]) : nil)
        }
        return result.isEmpty ? nil : result
    }
}

/// Dormant until explicitly invoked for a source-bound Google ID. Uses only the
/// existing Bytspot route; no additional provider integration or name lookup.
struct NativeVenueDetailsAPI {
    static let detailsPath = "/trpc/places.details"
    let client: BytspotAPIClient

    func details(googlePlaceID: String) async throws -> NativeVenueRichDetails? {
        guard NativeVenueDetailsDTO.exactGooglePlaceID(googlePlaceID) == googlePlaceID else { return nil }
        let payload = try await client.trpcQueryPayload(path: Self.detailsPath, input: ["placeId": googlePlaceID])
        return NativeVenueDetailsDTO.placeDetails(from: payload, googlePlaceID: googlePlaceID)
    }

    /// Keep existing supplied facts and their provenance intact. Enrichment does
    /// not replace primary media, coordinates, crowd, identity, or authority.
    func enrich(_ venue: NativeVenueSummary) async throws -> NativeVenueSummary {
        guard let googlePlaceID = venue.googlePlaceID else { return venue }
        guard let additional = try await details(googlePlaceID: googlePlaceID) else { return venue }
        var enriched = venue
        enriched.richDetails = venue.richDetails.map { $0.supplementing(with: additional) } ?? additional
        return enriched
    }
}

/// Open or closed now, from `places.openStatus`. Unknown is said, never guessed.
struct NativeOpenStatus: Equatable {
    enum Tone: Equatable { case open, closingSoon, closed, unknown }

    let isOpen: Bool?
    let closesAt: Date?
    let opensAt: Date?
    /// The place's own UTC offset, so "closes 11 PM" reads in its local clock.
    let utcOffsetMinutes: Int?

    static let unknown = NativeOpenStatus(isOpen: nil, closesAt: nil, opensAt: nil, utcOffsetMinutes: nil)

    /// A change time already behind us means the answer is out of date.
    func isCurrent(now: Date = Date()) -> Bool {
        guard isOpen != nil else { return true }
        if let closesAt, closesAt <= now { return false }
        if let opensAt, opensAt <= now { return false }
        return true
    }

    func tone(now: Date = Date()) -> Tone {
        guard let isOpen, isCurrent(now: now) else { return .unknown }
        guard isOpen else { return .closed }
        if let closesAt, closesAt.timeIntervalSince(now) <= 3600 { return .closingSoon }
        return .open
    }

    func label(now: Date = Date()) -> String {
        guard let isOpen, isCurrent(now: now) else { return "Hours unknown" }
        if isOpen {
            guard let closesAt else { return "Open now" }
            let minutes = Int((closesAt.timeIntervalSince(now) / 60).rounded(.up))
            if minutes <= 60 { return "Open · closes in \(max(1, minutes)) min" }
            return "Open · closes \(when(closesAt, now: now))"
        }
        guard let opensAt else { return "Closed now" }
        return "Closed · opens \(when(opensAt, now: now))"
    }

    private var timeZone: TimeZone {
        utcOffsetMinutes.flatMap { TimeZone(secondsFromGMT: $0 * 60) } ?? .current
    }

    /// "11 PM" today or overnight, "tomorrow 9 AM", or "Mon 9 AM" further out.
    private func when(_ date: Date, now: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = calendar.component(.minute, from: date) == 0 ? "h a" : "h:mm a"
        let time = formatter.string(from: date)
        let hours = date.timeIntervalSince(now) / 3600
        if calendar.isDate(date, inSameDayAs: now) || (hours < 12 && calendar.component(.hour, from: date) < 6) { return time }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "tomorrow \(time)" }
        formatter.dateFormat = "EEE"
        return "\(formatter.string(from: date)) \(time)"
    }
}

enum NativeOpenStatusDecoder {
    static func statuses(from payload: Any) -> [String: NativeOpenStatus] {
        let rows = (payload as? [String: Any])?["statuses"] as? [Any] ?? []
        var result: [String: NativeOpenStatus] = [:]
        for case let row as [String: Any] in rows {
            guard let id = row["placeId"] as? String, !id.isEmpty else { continue }
            let offset = (row["utcOffsetMinutes"] as? Int) ?? (row["utcOffsetMinutes"] as? Double).map { Int($0) }
            result[id] = NativeOpenStatus(
                isOpen: row["isOpen"] as? Bool,
                closesAt: (row["closesAt"] as? String).flatMap(NativeAccountDeletionFormat.date(fromISO:)),
                opensAt: (row["opensAt"] as? String).flatMap(NativeAccountDeletionFormat.date(fromISO:)),
                utcOffsetMinutes: offset
            )
        }
        return result
    }
}

/// One shared answer per place, so a list, its map pin and its card agree and
/// Google is asked once. Kept five minutes, and never past the next change.
@MainActor
final class NativeOpenStatusStore: ObservableObject {
    static let shared = NativeOpenStatusStore()
    static let path = "/trpc/places.openStatus"
    static let freshFor: TimeInterval = 5 * 60
    static let retryAfter: TimeInterval = 60
    static let batchSize = 25

    @Published private(set) var statuses: [String: NativeOpenStatus] = [:]
    private var checkedAt: [String: Date] = [:]
    private var inFlight: Set<String> = []

    var fetch: @MainActor ([String]) async throws -> [String: NativeOpenStatus] = { ids in
        let store = NativeSessionRenewer.shared.sessionStore
        let token = (store?.canAttachBearerToken ?? false) ? store?.token : nil
        let payload = try await BytspotAPIClient(tokenProvider: { token }).trpcQueryPayload(path: NativeOpenStatusStore.path, input: ["placeIds": ids])
        return NativeOpenStatusDecoder.statuses(from: payload)
    }

    func status(for placeID: String?) -> NativeOpenStatus? {
        guard let placeID else { return nil }
        return statuses[placeID]
    }

    func load(_ placeIDs: [String?], now: Date = Date()) async {
        var seen = Set<String>()
        let wanted = placeIDs.compactMap { $0 }.filter { id in
            guard NativeVenueDetailsDTO.exactGooglePlaceID(id) == id, seen.insert(id).inserted, !inFlight.contains(id) else { return false }
            if let status = statuses[id], !status.isCurrent(now: now) { return true }
            guard let checked = checkedAt[id] else { return true }
            return now.timeIntervalSince(checked) >= (statuses[id] == nil ? Self.retryAfter : Self.freshFor)
        }
        guard !wanted.isEmpty else { return }
        inFlight.formUnion(wanted)
        defer { inFlight.subtract(wanted) }
        for start in stride(from: 0, to: wanted.count, by: Self.batchSize) {
            let batch = Array(wanted[start..<min(start + Self.batchSize, wanted.count)])
            let answered = try? await fetch(batch)
            for id in batch {
                checkedAt[id] = now
                if let answered { statuses[id] = answered[id] ?? .unknown }
            }
        }
    }
}

struct NativePlaceCardFacts: Equatable {
    var photoURL: URL?
    var photoAttribution: String?
    var price: String?
    var rating: Double?
    static let none = NativePlaceCardFacts()

    static func decode(_ payload: Any) -> [String: NativePlaceCardFacts] {
        let rows = (payload as? [String: Any])?["places"] as? [Any] ?? []
        var result: [String: NativePlaceCardFacts] = [:]
        for case let row as [String: Any] in rows {
            guard let id = row["placeId"] as? String, !id.isEmpty else { continue }
            let price = (row["price"] as? String).flatMap { $0.allSatisfy { $0 == "$" } && !$0.isEmpty ? $0 : nil }
            let rating = (row["rating"] as? Double).flatMap { (0...5).contains($0) ? $0 : nil }
            result[id] = NativePlaceCardFacts(photoURL: (row["photoUrl"] as? String).flatMap(URL.init(string:)),
                                              photoAttribution: row["photoAttribution"] as? String, price: price, rating: rating)
        }
        return result
    }
}

/// Google's photo, price and rating for a listed place's browse card. Asked once
/// per place a session; a failed batch is retried after a minute.
@MainActor
final class NativePlaceCardFactsStore: ObservableObject {
    static let shared = NativePlaceCardFactsStore()
    static let path = "/trpc/places.cardFacts"
    static let retryAfter: TimeInterval = 60
    static let batchSize = 25

    @Published private(set) var facts: [String: NativePlaceCardFacts] = [:]
    private var failedAt: [String: Date] = [:]
    private var inFlight: Set<String> = []

    var fetch: @MainActor ([String]) async throws -> [String: NativePlaceCardFacts] = { ids in
        let store = NativeSessionRenewer.shared.sessionStore
        let token = (store?.canAttachBearerToken ?? false) ? store?.token : nil
        let payload = try await BytspotAPIClient(tokenProvider: { token }).trpcQueryPayload(path: NativePlaceCardFactsStore.path, input: ["placeIds": ids])
        return NativePlaceCardFacts.decode(payload)
    }

    func facts(for placeID: String?) -> NativePlaceCardFacts? {
        guard let placeID else { return nil }
        return facts[placeID]
    }

    func load(_ placeIDs: [String?], now: Date = Date()) async {
        var seen = Set<String>()
        let wanted = placeIDs.compactMap { $0 }.filter { id in
            guard NativeVenueDetailsDTO.exactGooglePlaceID(id) == id, seen.insert(id).inserted,
                  !inFlight.contains(id), facts[id] == nil else { return false }
            return failedAt[id].map { now.timeIntervalSince($0) >= Self.retryAfter } ?? true
        }
        guard !wanted.isEmpty else { return }
        inFlight.formUnion(wanted)
        defer { inFlight.subtract(wanted) }
        for start in stride(from: 0, to: wanted.count, by: Self.batchSize) {
            let batch = Array(wanted[start..<min(start + Self.batchSize, wanted.count)])
            guard let answered = try? await fetch(batch) else {
                batch.forEach { failedAt[$0] = now }
                continue
            }
            for id in batch { facts[id] = answered[id] ?? .none }
        }
    }
}

/// The outside booking sites a listed place may link to, and each one's exact hosts.
/// Same table as the API's services/bookingProviders.ts; keep the two in step.
enum NativeBookingProviders {
    struct Rule: Equatable { let label: String; let hosts: Set<String> }

    static let all: [String: Rule] = [
        "opentable": Rule(label: "OpenTable", hosts: ["opentable.com", "www.opentable.com"]),
        "resy": Rule(label: "Resy", hosts: ["resy.com"]),
        "tock": Rule(label: "Tock", hosts: ["exploretock.com", "www.exploretock.com"]),
        "sevenrooms": Rule(label: "SevenRooms", hosts: ["sevenrooms.com", "www.sevenrooms.com"]),
        "fareharbor": Rule(label: "FareHarbor", hosts: ["fareharbor.com"]),
        "peek": Rule(label: "Peek", hosts: ["book.peek.com", "peek.com", "www.peek.com"]),
        "xola": Rule(label: "Xola", hosts: ["checkout.xola.com", "xola.com", "www.xola.com"]),
        "bookeo": Rule(label: "Bookeo", hosts: ["bookeo.com", "www.bookeo.com"]),
        "vagaro": Rule(label: "Vagaro", hosts: ["vagaro.com", "www.vagaro.com"]),
        "booksy": Rule(label: "Booksy", hosts: ["booksy.com"]),
        "fresha": Rule(label: "Fresha", hosts: ["fresha.com", "www.fresha.com"]),
        "mindbody": Rule(label: "Mindbody", hosts: ["mindbodyonline.com", "www.mindbodyonline.com", "clients.mindbodyonline.com"]),
        "eventbrite": Rule(label: "Eventbrite", hosts: ["eventbrite.com", "www.eventbrite.com"]),
        "dice": Rule(label: "DICE", hosts: ["dice.fm"]),
        "parkwhiz": Rule(label: "ParkWhiz", hosts: ["parkwhiz.com", "www.parkwhiz.com"]),
        "spothero": Rule(label: "SpotHero", hosts: ["spothero.com"]),
        "blade": Rule(label: "Blade", hosts: ["blade.com", "www.blade.com"]),
        "wheelsup": Rule(label: "Wheels Up", hosts: ["wheelsup.com", "www.wheelsup.com"]),
        "airbnb": Rule(label: "Airbnb", hosts: ["airbnb.com", "www.airbnb.com"]),
        "hipcamp": Rule(label: "Hipcamp", hosts: ["hipcamp.com", "www.hipcamp.com"]),
        "bookingcom": Rule(label: "Booking.com", hosts: ["booking.com", "www.booking.com"]),
        "bookretreats": Rule(label: "BookRetreats", hosts: ["bookretreats.com", "www.bookretreats.com"]),
    ]
}

/// Counts a tap on an admin-listed booking link, for the numbers
/// Bytspot shows the restaurant. Fire and forget: a failed count never blocks
/// the handoff.
struct NativeTableBookingTapAPI {
    enum Surface: String { case venue, plan, concierge, party }
    let client: BytspotAPIClient

    static func input(placeID: String, surface: Surface) -> [String: Any]? {
        guard let id = NativeVenueDetailsDTO.exactGooglePlaceID(placeID) else { return nil }
        return ["placeId": id, "surface": surface.rawValue]
    }

    func record(placeID: String, surface: Surface) async {
        guard let input = Self.input(placeID: placeID, surface: surface) else { return }
        _ = try? await client.trpcPayload(path: "/trpc/places.bookingTap", method: "POST", input: input)
    }
}

struct NativeVenueSummary: Identifiable, Equatable {
    let id: String
    let name: String
    let category: String
    let address: String
    let distance: String
    let rating: Double?
    let latitude: Double
    let longitude: Double
    let crowd: NativeCrowdSummary?
    let parking: NativeParkingSummary
    let verifiedPatchId: String?
    let imageUrl: URL?

    /// Set only by the canonical venues API decoder, never by display-ID inference.
    var checkInVenueID: String? = nil
    /// Exact source binding, not the display ID or a name-based match.
    var googlePlaceID: String? = nil
    var richDetails: NativeVenueRichDetails? = nil
    /// The category the supply itself asserted, kept alongside the normalized
    /// type so a detail screen resolves the same browse rail as its card.
    var sourceCategory: String? = nil
    /// Supplied by the venues contract. Absent reads as borrowed, which keeps
    /// `imageUrl` out of the hero until provenance is actually asserted.
    var photoProvenance: NativeVenuePhotoProvenance = .borrowed
    /// Supplied by the venues contract. Absent reads as listed, so only a venue
    /// the Bytspot team approved gets the Bytspot display.
    var control: NativeVenueControl = .listed
    /// The venues slug, when the payload sent one. Database ids are not slugs.
    var slug: String? = nil
    /// Present only when this payload already included `bestTimeToGo`.
    var bestTimeToGo: NativeBestTimeToGo? = nil

    func withDistance(_ distance: String) -> NativeVenueSummary {
        var copy = NativeVenueSummary(id: id, name: name, category: category, address: address, distance: distance, rating: rating, latitude: latitude, longitude: longitude, crowd: crowd, parking: parking, verifiedPatchId: verifiedPatchId, imageUrl: imageUrl, checkInVenueID: checkInVenueID, googlePlaceID: googlePlaceID, richDetails: richDetails, sourceCategory: sourceCategory, photoProvenance: photoProvenance, control: control)
        copy.slug = slug
        copy.bestTimeToGo = bestTimeToGo
        return copy
    }

    var discoverType: String {
        NativeDiscoverCategoryNormalizer.type(for: category)
    }

    var hasKnownCoordinates: Bool {
        Self.hasValidMapCoordinate(latitude: latitude, longitude: longitude)
    }

    static func hasValidMapCoordinate(latitude: Double, longitude: Double) -> Bool {
        latitude.isFinite && longitude.isFinite
            && (-90...90).contains(latitude)
            && (-180...180).contains(longitude)
            && (latitude != 0 || longitude != 0)
    }
}

/// Provenance retained only by the events.nearby decoder. The endpoint has
/// already checked membership, circles, publication, disclosure and geography.
/// This is invitation identity, NOT a plans.bookables selection or a pass.
struct NativeNearbyParty: Equatable, Identifiable {
    var id: String { partyID }
    let partyID: String
    let startsAt: Date
    let spacesRemaining: Int?
    let hostCategory: NativeHostCategory?
    let hostType: String?
    /// Host approves every guest; the address stays hidden until then.
    let requiresApproval: Bool

    var motionURL: URL? = nil
    var thumbnailURL: URL? = nil
    var locationHidden: Bool { requiresApproval }
    var discoverRail: String? { hostCategory?.discoverRail }

    fileprivate init(partyID: String, startsAt: Date, spacesRemaining: Int?,
                     hostCategory: NativeHostCategory? = nil, hostType: String? = nil, requiresApproval: Bool = false) {
        self.partyID = partyID
        self.startsAt = startsAt
        self.spacesRemaining = spacesRemaining
        self.hostCategory = hostCategory
        self.hostType = hostType
        self.requiresApproval = requiresApproval
    }
}

// MARK: - Party music

/// What kind of music a host declares. Absent means the host said nothing,
/// and the Party reaches no music surface.
enum NativeMusicKind: String, CaseIterable, Identifiable, Equatable {
    case live, dj, both
    var id: String { rawValue }
    var title: String {
        switch self {
        case .live: return "Live performers"
        case .dj: return "DJ"
        case .both: return "Live + DJ"
        }
    }
    var shortTitle: String {
        switch self {
        case .live: return "Live"
        case .dj: return "DJ"
        case .both: return "Live + DJ"
        }
    }
}

/// The API's fixed list, in the API's order. At most two per Party.
enum NativeMusicGenre: String, CaseIterable, Identifiable, Equatable {
    case afrobeats, amapiano
    case hipHop = "hip-hop"
    case rnb = "r-and-b"
    case jazz
    case reggaeDancehall = "reggae-dancehall"
    case house, gospel, latin
    case liveBand = "live-band"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .afrobeats: return "Afrobeats"
        case .amapiano: return "Amapiano"
        case .hipHop: return "Hip-hop"
        case .rnb: return "R&B"
        case .jazz: return "Jazz"
        case .reggaeDancehall: return "Reggae/Dancehall"
        case .house: return "House"
        case .gospel: return "Gospel"
        case .latin: return "Latin"
        case .liveBand: return "Live band"
        }
    }
}

struct NativePartyMusic: Equatable {
    static let maxGenres = 2
    let kind: NativeMusicKind
    let genres: [NativeMusicGenre]
    let setStartsAt: Date?

    var summaryLine: String {
        ([kind.shortTitle] + [genres.map(\.title).joined(separator: ", ")].filter { !$0.isEmpty }).joined(separator: " · ")
    }

    var rpcInput: [String: Any] {
        var input: [String: Any] = ["kind": kind.rawValue, "genres": genres.map(\.rawValue)]
        if let setStartsAt { input["setStartsAt"] = ISO8601DateFormatter().string(from: setStartsAt) }
        return input
    }

    /// Nil when the set time fits the Party; the server re-checks against the
    /// end it actually stores.
    func validationMessage(startsAt: Date, endsAt: Date?) -> String? {
        if genres.isEmpty { return "Pick at least one music genre, or set music to None." }
        if genres.count > Self.maxGenres { return "Pick up to two music genres." }
        if let setStartsAt {
            if setStartsAt < startsAt { return "The set cannot start before the Party." }
            if let endsAt, setStartsAt >= endsAt { return "The set has to start before the Party ends." }
        }
        return nil
    }

    /// Unknown kinds fail closed; unknown genres are dropped rather than shown.
    static func decode(_ value: Any?) -> NativePartyMusic? {
        guard let object = value as? [String: Any],
              let kind = (object["kind"] as? String).flatMap(NativeMusicKind.init(rawValue:)) else { return nil }
        var genres: [NativeMusicGenre] = []
        for raw in object["genres"] as? [String] ?? [] {
            if let genre = NativeMusicGenre(rawValue: raw), !genres.contains(genre) { genres.append(genre) }
        }
        guard !genres.isEmpty else { return nil }
        let setStartsAt = (object["setStartsAt"] as? String).flatMap(NativeAccountDeletionFormat.date(fromISO:))
        return NativePartyMusic(kind: kind, genres: Array(genres.prefix(maxGenres)), setStartsAt: setStartsAt)
    }
}

/// A public Party that declared music, as `events.nearby` answers it for a
/// music window. Only open doors with a known place qualify.
struct NativeMusicListing: Identifiable, Equatable {
    enum Entry: Equatable { case free, ticket(fromCents: Int?) }
    struct Performer: Equatable { let displayName: String; let role: String }

    var id: String { partyID }
    let partyID: String
    let title: String
    let venueName: String
    let startsAt: Date
    let endsAt: Date?
    let latitude: Double
    let longitude: Double
    let distanceMiles: Double?
    let music: NativePartyMusic
    let entry: Entry
    let performers: [Performer]
    let coverURL: URL?
    var motionURL: URL? = nil

    /// The Home sheet only needs the identity; the detail re-reads everything.
    var invitation: NativeNearbyParty { NativeNearbyParty(partyID: partyID, startsAt: startsAt, spacesRemaining: nil) }

    var confirmationLine: String {
        performers.isEmpty ? "Host-published" : "Host-published · Performer confirmed"
    }

    var performerLine: String? {
        guard !performers.isEmpty else { return nil }
        return "With " + performers.prefix(3).map(\.displayName).joined(separator: ", ")
    }

    var entryLine: String {
        switch entry {
        case .free: return "Free"
        case .ticket(let cents?): return "Tickets from \(NativeMusicListing.dollars(cents))"
        case .ticket(nil): return "Tickets"
        }
    }

    var distanceLine: String? {
        guard let distanceMiles, distanceMiles.isFinite, distanceMiles >= 0 else { return nil }
        if distanceMiles < 0.12 { return "Here" }
        return distanceMiles < 10 ? String(format: "%.1f mi", distanceMiles) : String(format: "%.0f mi", distanceMiles)
    }

    /// The set time when the host gave one, otherwise the Party's start.
    /// Never "playing now": a schedule is not proof the music is on.
    func timeLine(now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm a"
        let anchor = music.setStartsAt ?? startsAt
        let started = anchor <= now
        let noun = music.setStartsAt == nil ? "Starts" : "Set starts"
        let pastNoun = music.setStartsAt == nil ? "Started" : "Set started"
        let time = formatter.string(from: anchor)
        guard !calendar.isDate(anchor, inSameDayAs: now) && !started else {
            return "\(started ? pastNoun : noun) \(time)"
        }
        formatter.dateFormat = "EEE"
        return "\(formatter.string(from: anchor)) · \(noun) \(time)"
    }

    private static func dollars(_ cents: Int) -> String {
        cents % 100 == 0 ? "$\(cents / 100)" : String(format: "$%.2f", Double(cents) / 100)
    }

    static func decode(_ item: [String: Any]) -> NativeMusicListing? {
        let allowedID = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        guard let id = item["id"] as? String, !id.isEmpty, id.unicodeScalars.allSatisfy({ allowedID.contains($0) }),
              let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              let venueName = (item["venueName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !venueName.isEmpty,
              let startsAt = (item["startsAt"] as? String).flatMap(NativeAccountDeletionFormat.date(fromISO:)),
              item["door"] as? String == "open", item["locationHidden"] as? Bool == false,
              let latitude = item["latitude"] as? Double, let longitude = item["longitude"] as? Double,
              NativeVenueSummary.hasValidMapCoordinate(latitude: latitude, longitude: longitude),
              let music = NativePartyMusic.decode(item["music"]) else { return nil }
        let entryObject = item["entry"] as? [String: Any]
        let entry: Entry = entryObject?["kind"] as? String == "ticket"
            ? .ticket(fromCents: (entryObject?["fromCents"] as? Int).flatMap { $0 > 0 ? $0 : nil })
            : .free
        let performers: [Performer] = (item["performers"] as? [[String: Any]] ?? []).compactMap { row in
            guard let name = (row["displayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let role = row["role"] as? String else { return nil }
            return Performer(displayName: name, role: role)
        }
        let coverURL = (item["coverURL"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        return NativeMusicListing(
            partyID: id, title: title, venueName: venueName, startsAt: startsAt,
            endsAt: (item["endsAt"] as? String).flatMap(NativeAccountDeletionFormat.date(fromISO:)),
            latitude: latitude, longitude: longitude, distanceMiles: item["distanceMiles"] as? Double,
            music: music, entry: entry, performers: performers, coverURL: coverURL,
            motionURL: NativeVenueDetailsDTO.safeHTTPSURL(item["motionURL"] as? String)
        )
    }
}

/// Guest-side filter chips. A Party with both kinds answers Live and DJ.
struct NativeMusicFilter: Equatable {
    var kind: NativeMusicKind? = nil
    var genre: NativeMusicGenre? = nil

    func apply(_ listings: [NativeMusicListing]) -> [NativeMusicListing] {
        listings.filter { listing in
            if let kind, listing.music.kind != .both, listing.music.kind != kind { return false }
            if let genre, !listing.music.genres.contains(genre) { return false }
            return true
        }
    }

    /// Only genres something on screen actually carries, in the fixed order.
    static func availableGenres(in listings: [NativeMusicListing]) -> [NativeMusicGenre] {
        let present = Set(listings.flatMap(\.music.genres))
        return NativeMusicGenre.allCases.filter(present.contains)
    }
}

/// "Tonight" runs to 4 AM; "this weekend" is Friday 5 PM to Monday 4 AM.
enum NativeMusicWindow: Equatable {
    case tonight, weekend

    var title: String {
        switch self {
        case .tonight: return "Music tonight near you"
        case .weekend: return "Music this weekend near you"
        }
    }

    func interval(now: Date = Date(), calendar: Calendar = .current) -> DateInterval {
        switch self {
        case .tonight:
            let fourToday = calendar.date(bySettingHour: 4, minute: 0, second: 0, of: now) ?? now
            let until = fourToday > now ? fourToday : (calendar.date(byAdding: .day, value: 1, to: fourToday) ?? now)
            return DateInterval(start: now, end: until)
        case .weekend:
            let weekday = calendar.component(.weekday, from: now) // 1 = Sunday
            let hour = calendar.component(.hour, from: now)
            // Saturday, Sunday or early Monday: this weekend has already begun.
            let daysToFriday: Int
            switch weekday {
            case 7: daysToFriday = -1
            case 1: daysToFriday = -2
            case 2 where hour < 4: daysToFriday = -3
            default: daysToFriday = (6 - weekday + 7) % 7
            }
            let friday = calendar.date(byAdding: .day, value: daysToFriday, to: now) ?? now
            let fridayStart = calendar.date(bySettingHour: 17, minute: 0, second: 0, of: friday) ?? friday
            let mondayEnd = calendar.date(bySettingHour: 4, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: 3, to: fridayStart) ?? fridayStart) ?? fridayStart
            return DateInterval(start: max(now, fridayStart), end: max(mondayEnd, now.addingTimeInterval(60)))
        }
    }

    /// Monday through Thursday, an empty tonight can fall back to the weekend.
    static func offersWeekendFallback(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        (2...5).contains(calendar.component(.weekday, from: now))
    }
}

struct NativeMusicTonightAPI {
    let client: BytspotAPIClient

    func listings(near location: NativeLocationCoordinate, during interval: DateInterval) async throws -> [NativeMusicListing] {
        let formatter = ISO8601DateFormatter()
        let payload = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.partiesNearbyRoute, input: [
            "lat": location.latitude, "lng": location.longitude, "radiusMiles": 15, "limit": 30,
            "music": ["from": formatter.string(from: interval.start), "until": formatter.string(from: interval.end)],
        ])
        let rows = (payload as? [String: Any])?["parties"] as? [[String: Any]] ?? []
        return rows.compactMap(NativeMusicListing.decode)
    }
}

struct NativeDiscoverSummary: Identifiable, Equatable {
    let id: String
    let type: String
    let title: String
    let subtitle: String
    let distance: String
    let rating: String
    let icon: String
    let verified: Bool
    let entryType: String
    let cta: String
    let imageUrl: URL?
    let categoryLabel: String
    let badgeText: String
    let metadataLine: String
    let features: [String]
    let vibeScore: Int
    let availability: String
    let membershipRequired: Bool
    let control: String
    let latitude: Double?
    let longitude: Double?

    /// A source-provided address, never inferred from marketing subtitle text.
    let address: String?
    fileprivate(set) var nearbyParty: NativeNearbyParty? = nil
    /// Facts sent to places.rankDiscover. Nil for cards with none to send.
    var rankFacts: NativeDiscoverRankFacts? = nil

    init(id: String, type: String, title: String, subtitle: String, distance: String, rating: String, icon: String, verified: Bool, entryType: String, cta: String, imageUrl: URL?, categoryLabel: String, badgeText: String, metadataLine: String, features: [String], vibeScore: Int, availability: String, membershipRequired: Bool, control: String = NativeDiscoverCardControl.local, latitude: Double? = nil, longitude: Double? = nil, address: String? = nil) {
        self.id = id
        self.type = type
        self.title = title
        self.subtitle = subtitle
        self.distance = distance
        self.rating = rating
        self.icon = icon
        self.verified = verified
        self.entryType = entryType
        self.cta = cta
        self.imageUrl = imageUrl
        self.categoryLabel = categoryLabel
        self.badgeText = badgeText
        self.metadataLine = metadataLine
        self.features = features
        self.vibeScore = vibeScore
        self.availability = availability
        self.membershipRequired = membershipRequired
        self.control = control
        self.latitude = latitude
        self.longitude = longitude
        self.address = address
    }

    var hasKnownCoordinates: Bool {
        guard let latitude, let longitude else { return false }
        return NativeVenueSummary.hasValidMapCoordinate(latitude: latitude, longitude: longitude)
    }
}

extension NativeDiscoverSummary {
    func withRankFacts(_ facts: NativeDiscoverRankFacts?) -> NativeDiscoverSummary {
        var card = self
        card.rankFacts = facts
        return card
    }
}

/// What places.rankDiscover is told about a card. Only facts a source
/// supplied; anything unknown is left out rather than guessed.
struct NativeDiscoverRankFacts: Equatable {
    var category: String? = nil
    var types: [String] = []
    var primaryType: String? = nil
    var priceLevel: String? = nil
    var ratingCount: Int? = nil
    var isOpen: Bool? = nil
    var crowdLevel: Int? = nil
}

/// One Discover card as places.rankDiscover takes it.
struct NativeDiscoverRankCandidate: Equatable {
    enum Kind: String { case place, venue, event, party, offering }
    let id: String
    let kind: Kind
    let rail: String
    var rating: Double? = nil
    var latitude: Double? = nil
    var longitude: Double? = nil
    var actionable = false
    var facts = NativeDiscoverRankFacts()

    var input: [String: Any] {
        var row: [String: Any] = ["id": String(id.prefix(200)), "kind": kind.rawValue]
        func put(_ key: String, _ value: String?, max: Int) {
            if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { row[key] = String(value.prefix(max)) }
        }
        put("rail", rail, max: 40)
        put("category", facts.category, max: 80)
        put("primaryType", facts.primaryType, max: 60)
        put("priceLevel", facts.priceLevel, max: 40)
        let types = facts.types.filter { !$0.isEmpty && $0.count <= 60 }.prefix(20)
        if !types.isEmpty { row["types"] = Array(types) }
        if let rating, rating.isFinite, (0...5).contains(rating) { row["rating"] = rating }
        if let count = facts.ratingCount, count >= 0 { row["ratingCount"] = count }
        if let isOpen = facts.isOpen { row["isOpen"] = isOpen }
        if let latitude, let longitude, NativeVenueSummary.hasValidMapCoordinate(latitude: latitude, longitude: longitude) {
            row["lat"] = latitude
            row["lng"] = longitude
        }
        if let level = facts.crowdLevel, (0...5).contains(level) { row["crowdLevel"] = level }
        if actionable { row["actionable"] = true }
        return row
    }
}

/// The server's Discover order. `order` lists kept ids best first; `hidden`
/// are cards the guest's avoid list or price ceiling leaves out.
struct NativeDiscoverServerRanking: Equatable {
    let order: [String]
    let hidden: Set<String>

    var positions: [String: Int] {
        Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    static func decode(from payload: Any) -> NativeDiscoverServerRanking? {
        guard let object = payload as? [String: Any], let order = object["order"] as? [String] else { return nil }
        let hidden = (object["hidden"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        return NativeDiscoverServerRanking(order: order, hidden: Set(hidden))
    }
}

struct NativeDiscoverRankAPI {
    static let route = "/trpc/places.rankDiscover"
    static let maxCandidates = 150
    /// The API refuses a request whose URL and headers pass about 16 KB (HTTP 431).
    /// A deck that would not fit is sent in a POST body instead, which has no such limit.
    static let maxQueryPathBytes = 8_000
    let client: BytspotAPIClient

    struct Request: Equatable {
        let path: String
        let method: String
        let body: Data?
    }

    static func request(input: [String: Any]) throws -> Request {
        let query = try BytspotAPIClient.trpcQueryPath(route, input: input)
        if query.utf8.count <= maxQueryPathBytes { return Request(path: query, method: "GET", body: nil) }
        return Request(path: route, method: "POST", body: try BytspotAPIClient.trpcMutationBody(input))
    }

    static func input(candidates: [NativeDiscoverRankCandidate], location: NativeLocationCoordinate, vibe: String, walk: String, crew: String, hour: Int, preferences: NativePreferenceFilter) -> [String: Any]? {
        guard !location.isFallback, !candidates.isEmpty else { return nil }
        var input: [String: Any] = [
            "lat": location.latitude, "lng": location.longitude, "hour": max(0, min(23, hour)),
            "candidates": candidates.prefix(maxCandidates).map(\.input),
        ]
        if !preferences.isEmpty { input["preferences"] = preferences.input }
        for (key, value) in [("vibe", vibe), ("walk", walk), ("group", crew)] {
            let token = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            if !token.isEmpty { input[key] = token }
        }
        return input
    }

    func rank(candidates: [NativeDiscoverRankCandidate], location: NativeLocationCoordinate, vibe: String, walk: String, crew: String, hour: Int, preferences: NativePreferenceFilter) async throws -> NativeDiscoverServerRanking? {
        guard let input = Self.input(candidates: candidates, location: location, vibe: vibe, walk: walk, crew: crew, hour: hour, preferences: preferences) else { return nil }
        let request = try Self.request(input: input)
        let payload = BytspotAPIClient.unwrapTRPCData(try await client.json(path: request.path, method: request.method, body: request.body))
        return NativeDiscoverServerRanking.decode(from: payload)
    }
}

/// Controlled-vendor gate for the Discover card contract. A card or venue is
/// Bytspot-controlled (Mode B: menus, booking, checkout chrome) only when it
/// is a canonical Bytspot vendor or carries a real hardware patch. The
/// "DISCOVER-VERIFIED" pseudo-badge and every Google/Apple/Ticketmaster,
/// coverage-clone, or curated card stays local (Mode A: details + route only).
enum NativeDiscoverCardControl {
    static let local = "local"
    static let vendor = "vendor"

    /// No listing is controlled by its ID alone; only real supplied authorization may grant control.
    static let controlledCardIDs: Set<String> = []

    static func isControlled(cardID: String) -> Bool { controlledCardIDs.contains(cardID) }

    static func isControlled(venue: NativeVenueSummary) -> Bool {
        if controlledCardIDs.contains(venue.id) { return true }
        guard let patch = venue.verifiedPatchId?.trimmingCharacters(in: .whitespacesAndNewlines), !patch.isEmpty else { return false }
        return patch.uppercased() != "DISCOVER-VERIFIED"
    }
}

struct NativeLocationCoordinate: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let isFallback: Bool

    static let midtown = NativeLocationCoordinate(latitude: 33.7866, longitude: -84.3833, isFallback: true)
    static let verifiedMidtown = NativeLocationCoordinate(latitude: 33.7866, longitude: -84.3833, isFallback: false)

    var displayName: String { isFallback ? "your area" : "your location" }
    var shortLabel: String { "Near you" }

    func apiPoint() -> [String: Any] { ["lat": latitude, "lng": longitude] }

    func distanceLabel(toLatitude targetLat: Double?, longitude targetLng: Double?) -> String? {
        guard let miles = distanceMiles(toLatitude: targetLat, longitude: targetLng) else { return nil }
        if miles < 0.12 { return "Here" }
        if miles < 10 { return String(format: "%.1f mi", miles) }
        return String(format: "%.0f mi", miles)
    }

    func distanceMiles(toLatitude targetLat: Double?, longitude targetLng: Double?) -> Double? {
        guard let targetLat, let targetLng else { return nil }
        return Self.haversineMiles(fromLat: latitude, lng: longitude, toLat: targetLat, lng: targetLng)
    }

    private static func haversineMiles(fromLat: Double, lng fromLng: Double, toLat: Double, lng toLng: Double) -> Double {
        let radiusMiles = 3958.7613
        let lat1 = fromLat * .pi / 180
        let lat2 = toLat * .pi / 180
        let dLat = (toLat - fromLat) * .pi / 180
        let dLng = (toLng - fromLng) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLng / 2) * sin(dLng / 2)
        return radiusMiles * 2 * atan2(sqrt(a), sqrt(1 - a))
    }
}

struct NativeLiveValueOption: Identifiable, Equatable {
    let id: String
    let productType: String
    let title: String
    let providerName: String
    let source: String
    let estimatedTotalCents: Int?
    let marketReferenceCents: Int?
    let distanceMeters: Double?
    let availability: String
    let priceParityScore: Int
    let valueScore: Int
    let eligible: Bool
    let explanation: [String]
}

struct NativeWeatherSnapshot: Equatable {
    enum Source: String { case live, cached, fallback }
    let temperatureF: Int
    let feelsLikeF: Int
    let humidity: Int
    let windMph: Int
    let precipitationIn: Double
    let weatherCode: Int
    let isDay: Bool
    let updatedAt: Date
    let source: Source

    static let fallback = NativeWeatherSnapshot(temperatureF: 72, feelsLikeF: 72, humidity: 58, windMph: 6, precipitationIn: 0, weatherCode: 1, isDay: true, updatedAt: Date(timeIntervalSince1970: 0), source: .fallback)

    var conditionLabel: String {
        if weatherCode == 0 { return "Clear" }
        if [1, 2].contains(weatherCode) { return "Partly cloudy" }
        if weatherCode == 3 { return "Cloudy" }
        if [45, 48].contains(weatherCode) { return "Foggy" }
        if (51...67).contains(weatherCode) || (80...82).contains(weatherCode) { return "Rain nearby" }
        if (71...77).contains(weatherCode) || (85...86).contains(weatherCode) { return "Snowy" }
        if weatherCode >= 95 { return "Storm watch" }
        return "Updated"
    }

    var emoji: String {
        if weatherCode >= 95 { return "⛈️" }
        if (51...67).contains(weatherCode) || weatherCode >= 80 { return "🌧️" }
        if (45...48).contains(weatherCode) { return "🌫️" }
        if weatherCode >= 3 { return "☁️" }
        return isDay ? "☀️" : "🌙"
    }

    var parkingTip: String {
        let wet = precipitationIn > 0 || weatherCode >= 51
        if weatherCode >= 95 { return "Storms possible — prioritize valet or covered parking." }
        if wet { return "Rain in the mix — look for covered parking and shorter walks." }
        if temperatureF >= 88 { return "Hot out — choose shaded parking and quick indoor stops." }
        if temperatureF <= 42 { return "Cold conditions — keep walks short and routes direct." }
        if windMph >= 18 { return "Windy right now — secure light gear before you park." }
        return "Good conditions for parking, walking, and exploring nearby."
    }
}

struct NativePlaceSearchResult: Identifiable, Equatable {
    let id: String
    let name: String
    let address: String
    let category: String
    let latitude: Double?
    let longitude: Double?
    let rating: Double?
    let photoUrl: URL?
    let provider: String
    /// Google's own facts, used only to order and filter the Discover deck.
    var facts = NativeDiscoverRankFacts()
}

/// A place `places.recommend` picked for the guest from their answers and
/// position. Every reason comes from the place's own data on the server.
struct NativeRecommendedPlace: Identifiable, Equatable {
    let id: String
    let isBytspotVenue: Bool
    let googlePlaceID: String?
    let name: String
    let address: String
    let latitude: Double
    let longitude: Double
    let category: String
    let rating: Double?
    let isOpen: Bool?
    let photoURL: URL?
    let crowd: NativeCrowdSummary?
    let reasons: [String]

    /// The reasons worth showing under a name; the section already says it fits the vibe.
    var detail: String {
        reasons.filter { !$0.hasPrefix("Fits ") && !$0.hasPrefix("Good for ") }.joined(separator: " · ")
    }

    var badge: String {
        if let crowd { return crowd.label }
        if isOpen == true { return "Open now" }
        if let rating { return String(format: "%.1f★", rating) }
        return "Nearby"
    }

    func venueSummary(distance: String) -> NativeVenueSummary {
        var venue = NativeVenueSummary(
            id: isBytspotVenue ? id : "suggestion-\(id)", name: name, category: category, address: address,
            distance: distance, rating: rating, latitude: latitude, longitude: longitude, crowd: crowd,
            parking: NativeParkingSummary(totalAvailable: 0, priceLabel: "", isKnown: false), verifiedPatchId: nil, imageUrl: photoURL
        )
        venue.googlePlaceID = googlePlaceID
        return venue
    }
}

struct NativeRecommendations: Equatable {
    let forYou: [NativeRecommendedPlace]
    let explore: [NativeRecommendedPlace]
    let placesSource: String?

    static let empty = NativeRecommendations(forYou: [], explore: [], placesSource: nil)

    static func decode(from payload: Any) -> NativeRecommendations {
        guard let dict = payload as? [String: Any] else { return .empty }
        func rows(_ key: String) -> [NativeRecommendedPlace] {
            ((dict[key] as? [Any]) ?? []).compactMap(place)
        }
        return NativeRecommendations(forYou: rows("forYou"), explore: rows("explore"), placesSource: dict["placesSource"] as? String)
    }

    static func place(_ value: Any) -> NativeRecommendedPlace? {
        guard let item = value as? [String: Any],
              let id = (item["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty,
              let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              let latitude = number(item["lat"]), let longitude = number(item["lng"]),
              NativeVenueSummary.hasValidMapCoordinate(latitude: latitude, longitude: longitude) else { return nil }
        let crowd = (item["crowd"] as? [String: Any]).flatMap { value -> NativeCrowdSummary? in
            guard let label = (value["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
            return NativeCrowdSummary(level: Int(number(value["level"]) ?? 1), label: label, waitMins: nil, source: value["source"] as? String, recordedAt: NativeCrowdSummary.recordedDate(in: value))
        }
        return NativeRecommendedPlace(
            id: id,
            isBytspotVenue: (item["kind"] as? String) == "venue",
            googlePlaceID: NativeVenueDetailsDTO.exactGooglePlaceID(item["placeId"]),
            name: name,
            address: (item["address"] as? String) ?? "",
            latitude: latitude,
            longitude: longitude,
            category: (item["category"] as? String) ?? "venue",
            rating: number(item["rating"]),
            isOpen: item["isOpen"] as? Bool,
            photoURL: (item["photoUrl"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil },
            crowd: crowd,
            reasons: ((item["reasons"] as? [Any]) ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
        )
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }
}

/// A Find (Home search) result. Mirrors the server contract: every result
/// declares its provenance, and a resolved-only place is DETAILS — it carries no
/// Book/Request action because it has no supply behind it.
struct NativeFindResult: Identifiable, Equatable {
    enum Origin: String { case index, resolved }
    let origin: Origin
    let id: String
    let slug: String?
    let googlePlaceId: String?
    let name: String
    let address: String
    let latitude: Double?
    let longitude: Double?
    let category: String?
    let imageURL: URL?
    /// The server sends the literal "details" today; kept for forward compatibility.
    let capability: String
}

enum NativeFindDecoder {
    static func rows(from payload: Any) -> [NativeFindResult] {
        let list = (payload as? [String: Any])?["results"] as? [Any] ?? (payload as? [Any]) ?? []
        return list.compactMap(result)
    }

    static func result(_ value: Any) -> NativeFindResult? {
        guard let item = value as? [String: Any], let id = str(item["id"]), let name = str(item["name"]) else { return nil }
        return NativeFindResult(
            origin: NativeFindResult.Origin(rawValue: str(item["origin"]) ?? "resolved") ?? .resolved,
            id: id,
            slug: str(item["slug"]),
            googlePlaceId: str(item["googlePlaceId"]),
            name: name,
            address: str(item["address"]) ?? "",
            latitude: dbl(item["lat"]),
            longitude: dbl(item["lng"]),
            category: str(item["category"]),
            imageURL: str(item["imageUrl"]).flatMap(URL.init(string:)),
            capability: str(item["capability"]) ?? "details"
        )
    }

    private static func str(_ value: Any?) -> String? {
        guard let s = value as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func dbl(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String { return Double(s) }
        return nil
    }
}

/// Pure presentation for a Find row. The DETAILS-lock lives here: no Find result
/// — index or resolved — ever offers Book/Request in v0, because none carries
/// attached supply. Provenance is shown honestly so a web result is never
/// dressed as a Bytspot place.
enum NativeFindPresentation {
    static func provenanceBadge(for result: NativeFindResult) -> String {
        result.origin == .index ? "In Bytspot" : "From the web"
    }

    static func actionLabel(for result: NativeFindResult) -> String { "Details" }

    /// The lock. Actionability is earned only when real supply is attached,
    /// which no Find result has — so this is always false.
    static func showsBookOrRequest(for result: NativeFindResult) -> Bool { false }
}

struct NativeNavigationEstimate: Equatable {
    let distanceText: String
    let durationText: String
    let provider: String
}

struct NativeLiveDiscoveryAPI {
    let client: BytspotAPIClient
    let urlSession: URLSession = .shared

    func weather(lat: Double = 33.7866, lng: Double = -84.3833) async throws -> NativeWeatherSnapshot {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(lat)),
            URLQueryItem(name: "longitude", value: String(lng)),
            URLQueryItem(name: "current", value: "temperature_2m,relative_humidity_2m,apparent_temperature,precipitation,weather_code,wind_speed_10m,is_day"),
            URLQueryItem(name: "temperature_unit", value: "fahrenheit"),
            URLQueryItem(name: "wind_speed_unit", value: "mph"),
            URLQueryItem(name: "precipitation_unit", value: "inch"),
            URLQueryItem(name: "timezone", value: "auto")
        ]
        guard let url = components.url else { throw BytspotAPIClient.APIError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw BytspotAPIClient.APIError.invalidResponse }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], let current = root["current"] as? [String: Any] else { throw BytspotAPIClient.APIError.invalidResponse }
        return try Self.weatherSnapshot(from: current)
    }

    static func weatherSnapshot(from current: [String: Any], updatedAt: Date = Date()) throws -> NativeWeatherSnapshot {
        guard let temperature = Self.double(current["temperature_2m"]), temperature.isFinite,
              let apparentTemperature = Self.double(current["apparent_temperature"]), apparentTemperature.isFinite,
              let humidity = Self.double(current["relative_humidity_2m"]), humidity.isFinite,
              let precipitation = Self.double(current["precipitation"]), precipitation.isFinite,
              let weatherCode = Self.double(current["weather_code"]), weatherCode.isFinite,
              let windSpeed = Self.double(current["wind_speed_10m"]), windSpeed.isFinite,
              let isDay = Self.double(current["is_day"]), isDay.isFinite else {
            throw BytspotAPIClient.APIError.invalidResponse
        }
        return NativeWeatherSnapshot(
            temperatureF: Int(temperature.rounded()),
            feelsLikeF: Int(apparentTemperature.rounded()),
            humidity: Int(humidity.rounded()),
            windMph: Int(windSpeed.rounded()),
            precipitationIn: precipitation,
            weatherCode: Int(weatherCode.rounded()),
            isDay: isDay != 0,
            updatedAt: updatedAt,
            source: .live
        )
    }

    /// Venue lookup for Host Studio, which is not a proximity question: a host
    /// naming their own venue may be planning a party in another city, so the
    /// 30-mile locality ring `placesTextSearch` applies would silently return
    /// nothing. Coordinates are still sanity-checked — off-Earth values and the
    /// 0/0 placeholder are dropped rather than carried into a published Party.
    func placesTextSearchAnywhere(query: String, maxResults: Int = 5) async throws -> [NativePlaceSearchResult] {
        let payload = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.placesTextSearchRoute, input: ["query": query, "maxResults": maxResults])
        return Self.placeRows(from: payload).enumerated().compactMap(Self.placeResult).filter { place in
            guard let latitude = place.latitude, let longitude = place.longitude,
                  latitude.isFinite, longitude.isFinite,
                  (-90...90).contains(latitude), (-180...180).contains(longitude),
                  !(latitude == 0 && longitude == 0) else { return false }
            return true
        }
    }

    func placesTextSearch(query: String, lat: Double = 33.7866, lng: Double = -84.3833, maxResults: Int = 10) async throws -> [NativePlaceSearchResult] {
        let payload = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.placesTextSearchRoute, input: ["query": query, "lat": lat, "lng": lng, "maxResults": maxResults])
        let places = Self.placeRows(from: payload).enumerated().compactMap(Self.placeResult)
        return Self.validatedLocalPlaces(places, origin: NativeLocationCoordinate(latitude: lat, longitude: lng, isFallback: false))
    }

    /// Find — index-first Home search. Our own indexed places lead, the provider
    /// only fills a short page, and resolved-only rows stay DETAILS. Public
    /// catalog lookup, so it needs no bearer and stays silent on failure.
    func placesFind(query: String, maxResults: Int = 10) async throws -> [NativeFindResult] {
        let payload = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.placesFindRoute, input: ["query": query, "maxResults": maxResults])
        return NativeFindDecoder.rows(from: payload)
    }

    /// `types` asks Google for several categories in one billed request. A
    /// category like coffee spans more than one Google type, and one call per
    /// type would multiply the Places bill for a single row of cards.
    func placesNearbySearch(type: String?, types: [String] = [], lat: Double = 33.7866, lng: Double = -84.3833, maxResults: Int = 10) async throws -> [NativePlaceSearchResult] {
        var input: [String: Any] = ["lat": lat, "lng": lng, "maxResults": maxResults]
        if let type, !type.isEmpty { input["type"] = type }
        if !types.isEmpty { input["types"] = types }
        let payload = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.placesNearbySearchRoute, input: input)
        let places = Self.placeRows(from: payload).enumerated().compactMap(Self.placeResult)
        return Self.validatedLocalPlaces(places, origin: NativeLocationCoordinate(latitude: lat, longitude: lng, isFallback: false))
    }

    /// Only a real fix is sent: recommendations for an assumed city would be
    /// someone else's neighbourhood.
    func placesRecommend(location: NativeLocationCoordinate, vibe: String, walk: String, crew: String, hour: Int, preferences: NativePreferenceFilter = .empty) async throws -> NativeRecommendations {
        guard !location.isFallback else { return .empty }
        var input: [String: Any] = ["lat": location.latitude, "lng": location.longitude, "hour": max(0, min(23, hour))]
        if !preferences.isEmpty { input["preferences"] = preferences.input }
        for (key, value) in [("vibe", vibe), ("walk", walk), ("group", crew)] {
            let token = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
            if !token.isEmpty { input[key] = token }
        }
        let payload = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.placesRecommendRoute, input: input)
        return NativeRecommendations.decode(from: payload)
    }

    func localNightlifeSearch(location: NativeLocationCoordinate, maxResults: Int = 12) async throws -> [NativePlaceSearchResult] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = "bars nightclubs live music"
        request.resultTypes = .pointOfInterest
        request.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude),
            span: MKCoordinateSpan(latitudeDelta: 0.65, longitudeDelta: 0.65)
        )
        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.compactMap { item in
            let coordinate = item.placemark.coordinate
            guard location.distanceMiles(toLatitude: coordinate.latitude, longitude: coordinate.longitude).map({ $0 <= NativeTabContentStore.nightlifeRadiusMiles }) == true else { return nil }
            let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return nil }
            return NativePlaceSearchResult(
                id: "apple-\(name.lowercased())-\(coordinate.latitude)-\(coordinate.longitude)",
                name: name,
                address: item.placemark.title ?? "Nearby",
                category: "nightlife",
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                rating: nil,
                photoUrl: nil,
                provider: "apple_maps"
            )
        }.prefix(maxResults).map { $0 }
    }

    func localTravelEstimate(origin: NativeLocationCoordinate, destinationLat: Double?, destinationLng: Double?) -> NativeNavigationEstimate? {
        guard let distance = origin.distanceMiles(toLatitude: destinationLat, longitude: destinationLng) else { return nil }
        let minutes = max(2, Int((distance / 18.0 * 60.0).rounded()))
        let distanceText = distance < 10 ? String(format: "%.1f mi", distance) : String(format: "%.0f mi", distance)
        return NativeNavigationEstimate(distanceText: distanceText, durationText: "~\(minutes) min", provider: "local_distance")
    }

    static func validatedLocalPlaces(_ places: [NativePlaceSearchResult], origin: NativeLocationCoordinate) -> [NativePlaceSearchResult] {
        places.filter { place in
            guard let latitude = place.latitude, let longitude = place.longitude,
                  latitude.isFinite, longitude.isFinite,
                  (-90...90).contains(latitude), (-180...180).contains(longitude),
                  !(latitude == 0 && longitude == 0),
                  let miles = origin.distanceMiles(toLatitude: latitude, longitude: longitude),
                  miles.isFinite, miles <= NativeTabContentStore.localVenueRadiusMiles else { return false }
            return true
        }
    }

    private static func placeRows(from value: Any) -> [Any] {
        if let array = value as? [Any] { return array }
        guard let dict = value as? [String: Any] else { return [] }
        if let places = dict["places"] as? [Any] { return places }
        if let results = dict["results"] as? [Any] { return results }
        return []
    }

    static func placeResult(_ pair: EnumeratedSequence<[Any]>.Element) -> NativePlaceSearchResult? {
        let (index, value) = pair
        guard let item = value as? [String: Any] else { return nil }
        let location = item["location"] as? [String: Any]
        let geometry = item["geometry"] as? [String: Any]
        let geoLocation = geometry?["location"] as? [String: Any]
        return NativePlaceSearchResult(
            id: string(item["id"]) ?? string(item["placeId"]) ?? string(item["place_id"]) ?? "place-\(index)",
            name: string(item["name"]) ?? string(item["title"]) ?? "Nearby place",
            address: string(item["address"]) ?? string(item["formattedAddress"]) ?? string(item["formatted_address"]) ?? "Address unavailable",
            category: string(item["category"]) ?? string(item["type"]) ?? "venue",
            latitude: double(item["lat"]) ?? double(item["latitude"]) ?? double(location?["lat"]) ?? double(geoLocation?["lat"]),
            longitude: double(item["lng"]) ?? double(item["longitude"]) ?? double(location?["lng"]) ?? double(geoLocation?["lng"]),
            rating: double(item["rating"]),
            photoUrl: string(item["photoUrl"]).flatMap(URL.init(string:)) ?? string(item["imageUrl"]).flatMap(URL.init(string:)),
            provider: string(item["provider"]) ?? "google_places",
            facts: NativeDiscoverRankFacts(
                types: (item["types"] as? [Any])?.compactMap { string($0) } ?? [],
                primaryType: string(item["primaryType"]),
                priceLevel: string(item["priceLevel"]),
                ratingCount: item["ratingCount"] as? Int,
                isOpen: item["isOpen"] as? Bool
            )
        )
    }

    private static func string(_ value: Any?) -> String? {
        guard let value = value as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func double(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? String { return Double(value) }
        return nil
    }
}

struct NativeEventSummary: Identifiable, Equatable {
    let id: String
    let title: String
    let venue: String
    let time: String
    let price: String
    let emoji: String
    let imageUrl: URL?
    let category: String
    /// Optional verified destination data. Event labels alone are never used to
    /// infer a Map route because a venue name can be ambiguous.
    let address: String?
    let latitude: Double?
    let longitude: Double?
    /// "2026-12-31" at the venue. Nil when the listing has no date yet.
    let day: String?
    let ticketURL: URL?

    init(id: String, title: String, venue: String, time: String, price: String, emoji: String, imageUrl: URL?, category: String = "event", address: String? = nil, latitude: Double? = nil, longitude: Double? = nil, day: String? = nil, ticketURL: URL? = nil) {
        self.id = id
        self.title = title
        self.venue = venue
        self.time = time
        self.price = price
        self.emoji = emoji
        self.imageUrl = imageUrl
        self.category = category
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.day = day
        self.ticketURL = ticketURL
    }

    var hasKnownCoordinates: Bool {
        guard let latitude, let longitude else { return false }
        return NativeVenueSummary.hasValidMapCoordinate(latitude: latitude, longitude: longitude)
    }
}

struct NativeTabContentSnapshot: Equatable {
    enum Source: String { case fallback, live, mixed }
    let venues: [NativeVenueSummary]
    let discoverCards: [NativeDiscoverSummary]
    let events: [NativeEventSummary]
    let source: Source
    let lastUpdated: Date?
    let errorMessage: String?
    var bestValueOptions: [NativeLiveValueOption] = []
    var hasLiveVenueInventory = false
    var hasLiveEventInventory = false

    /// The area answered, even if it has nothing. False while loading and after a failure.
    var hasLoaded: Bool { lastUpdated != nil && errorMessage == nil }

    var trustworthyLiveVenues: [NativeVenueSummary] {
        guard hasLiveVenueInventory, source != .fallback, errorMessage == nil else { return [] }
        return venues.filter { !Self.isFallbackVenueFixture($0) }
    }

    var hasTrustworthyLiveVenueInventory: Bool {
        !trustworthyLiveVenues.isEmpty
    }

    var trustworthyLiveEvents: [NativeEventSummary] {
        guard hasLiveEventInventory, source != .fallback, errorMessage == nil else { return [] }
        return events.filter { !Self.isFallbackEventFixture($0) }
    }

    var hasTrustworthyLiveEventInventory: Bool {
        !trustworthyLiveEvents.isEmpty
    }

    var trustworthyNearbyPartyCards: [NativeDiscoverSummary] {
        guard source != .fallback, errorMessage == nil else { return [] }
        return discoverCards.filter { card in
            guard let party = card.nearbyParty else { return false }
            return card.id == "party-\(party.partyID)"
        }
    }

    /// Identities of the retired offline fixtures. Seeded copies can still
    /// arrive from the API and must not pass as live inventory.
    private static let retiredFixtureVenues: [(id: String, name: String, latitude: Double, longitude: Double)] = [
        ("midtown-smart-parking", "Midtown Smart Parking", 33.7900, -84.3890),
        ("arts-center-access", "Arts Center Access", 33.7790, -84.3760),
    ]
    private static let retiredFixtureEvents: [(id: String, title: String, venue: String)] = [
        ("fifa-gh", "GH Akwaaba FIFA Matchday", "Mercedes-Benz Stadium"),
        ("midtown-live", "Midtown Live Lounge", "Colony Square"),
    ]

    static func isFallbackVenueFixture(_ venue: NativeVenueSummary) -> Bool {
        retiredFixtureVenues.contains { fixture in
            venue.id.caseInsensitiveCompare(fixture.id) == .orderedSame
                || (venue.name.caseInsensitiveCompare(fixture.name) == .orderedSame
                    && abs(venue.latitude - fixture.latitude) < 0.000_001
                    && abs(venue.longitude - fixture.longitude) < 0.000_001)
        }
    }

    static func isFallbackEventFixture(_ event: NativeEventSummary) -> Bool {
        retiredFixtureEvents.contains { fixture in
            event.id.caseInsensitiveCompare(fixture.id) == .orderedSame
                || (event.title.caseInsensitiveCompare(fixture.title) == .orderedSame
                    && event.venue.caseInsensitiveCompare(fixture.venue) == .orderedSame)
        }
    }

    var statusLabel: String {
        switch source {
        case .live: return "LIVE API"
        case .mixed: return "MIXED"
        case .fallback: return "CURATED"
        }
    }
}

@MainActor
final class NativeTabContentStore: ObservableObject {
    @Published private(set) var snapshot = NativeTabContentSnapshot.unresolved
    @Published private(set) var isRefreshing = false
    private var refreshGeneration = 0
    private var snapshotOrigin: NativeLocationCoordinate?
    private var bestValueOrigin: NativeLocationCoordinate?
    private var nearbyPartyUserID: String?
    private var snapshotUserID: String?
    private var snapshotLoadedAt: Date?
    private var inFlightRefresh: (id: UUID, origin: NativeLocationCoordinate, userID: String?, task: Task<Void, Never>)?

    /// Tab visits and location ticks inside this window reuse what is loaded.
    nonisolated static let freshnessInterval: TimeInterval = 120

    /// Nearby can contain circle-scoped invitations. Clear them synchronously
    /// on account/session changes, before any replacement network response.
    func synchronizeAccount(userID: String?, forceReset: Bool = false) {
        guard forceReset || nearbyPartyUserID != userID else { return }
        nearbyPartyUserID = userID
        refreshGeneration += 1
        isRefreshing = false
        inFlightRefresh = nil
        snapshot = NativeTabContentSnapshot(venues: snapshot.venues,
            discoverCards: snapshot.discoverCards.filter { $0.nearbyParty == nil },
            events: snapshot.events, source: snapshot.source, lastUpdated: snapshot.lastUpdated,
            errorMessage: snapshot.errorMessage, bestValueOptions: snapshot.bestValueOptions,
            hasLiveVenueInventory: snapshot.hasLiveVenueInventory, hasLiveEventInventory: snapshot.hasLiveEventInventory)
    }

    func snapshot(for location: NativeLocationCoordinate) -> NativeTabContentSnapshot {
        Self.locationSafeSnapshot(snapshot, origin: snapshotOrigin, bestValueOrigin: bestValueOrigin, current: location)
    }

    func bestValueOptions(for location: NativeLocationCoordinate) -> [NativeLiveValueOption] {
        snapshot(for: location).bestValueOptions
    }

    func invalidateLocationScopedContent(for location: NativeLocationCoordinate) {
        // A read already under way for this area still answers it; only a
        // move out of the area discards it.
        if let inFlightRefresh, !Self.canPresentLocationScopedContent(origin: inFlightRefresh.origin, current: location) {
            refreshGeneration += 1
            isRefreshing = false
            self.inFlightRefresh = nil
        }
        guard Self.canPresentLocationScopedContent(origin: snapshotOrigin, current: location) else {
            snapshotOrigin = nil
            snapshotLoadedAt = nil
            bestValueOrigin = nil
            snapshot = .unresolved
            return
        }
        guard Self.canPresentLocationScopedContent(origin: bestValueOrigin, current: location) else {
            bestValueOrigin = nil
            snapshot = Self.removingLocationScopedContent(from: snapshot)
            return
        }
    }

    nonisolated static func canReuseSnapshot(loadedAt: Date?, origin: NativeLocationCoordinate?, loadedUserID: String?, currentUserID: String?, hasError: Bool, location: NativeLocationCoordinate, now: Date = Date()) -> Bool {
        guard let loadedAt, !hasError, loadedUserID == currentUserID,
              canPresentLocationScopedContent(origin: origin, current: location) else { return false }
        let age = now.timeIntervalSince(loadedAt)
        return age >= 0 && age < freshnessInterval
    }

    /// `force` is for pull to refresh. Otherwise a fresh snapshot for this
    /// account and area is kept, and a read already running for it is joined.
    func refresh(sessionStore: BytspotSessionStore, location: NativeLocationCoordinate = .midtown, force: Bool = false) async {
        guard NativeMigrationConfig.isNativeRootEnabled else { return }
        let userID = sessionStore.canAttachBearerToken ? sessionStore.authenticatedUserID : nil
        synchronizeAccount(userID: userID)
        if !force, !location.isFallback {
            if Self.canReuseSnapshot(loadedAt: snapshotLoadedAt, origin: snapshotOrigin, loadedUserID: snapshotUserID, currentUserID: userID, hasError: snapshot.errorMessage != nil, location: location) { return }
            if let inFlightRefresh, inFlightRefresh.userID == userID,
               Self.canPresentLocationScopedContent(origin: inFlightRefresh.origin, current: location) {
                await inFlightRefresh.task.value
                return
            }
        }
        let id = UUID()
        let task = Task { await self.load(sessionStore: sessionStore, location: location, userID: userID) }
        inFlightRefresh = location.isFallback ? nil : (id, location, userID, task)
        await task.value
        if inFlightRefresh?.id == id { inFlightRefresh = nil }
    }

    private func load(sessionStore: BytspotSessionStore, location: NativeLocationCoordinate, userID: String?) async {
        invalidateLocationScopedContent(for: location)
        refreshGeneration += 1
        let generation = refreshGeneration
        isRefreshing = true
        defer { if generation == refreshGeneration { isRefreshing = false } }
        guard !location.isFallback else {
            snapshotOrigin = nil
            bestValueOrigin = nil
            snapshotLoadedAt = nil
            snapshot = .unresolved
            return
        }

        let client = BytspotAPIClient(tokenProvider: { sessionStore.canAttachBearerToken ? sessionStore.token : nil })
        do {
            async let venues = fetchVenues(client: client)
            async let eventsRequest = fetchEvents(client: client, location: location)
            async let placeDiscoveryCards = fetchPlaceDiscoveryCards(client: client, location: location)
            async let nearbyParties = fetchNearbyParties(client: client, location: location)
            let liveVenues = Self.locationAwareVenues(try await venues, location: location).filter { !NativeTabContentSnapshot.isFallbackVenueFixture($0) }
            let livePlaceCards = (try? await placeDiscoveryCards) ?? []
            let liveEvents = (try? await eventsRequest) ?? []
            let liveParties = (try? await nearbyParties) ?? []
            let cards = Self.liveDiscoverCards(apiCards: [], venues: liveVenues, events: liveEvents, services: [], placeCards: livePlaceCards, parties: liveParties, valueOptions: [], location: location)
            guard generation == refreshGeneration else { return }
            snapshotOrigin = location
            bestValueOrigin = nil
            snapshotUserID = userID
            snapshotLoadedAt = Date()
            snapshot = NativeTabContentSnapshot(
                venues: liveVenues,
                discoverCards: cards,
                events: Self.visibleEvents(liveEvents, location: location),
                source: Self.source(forVisibleDeck: cards, hasLiveInputs: !liveVenues.isEmpty || !livePlaceCards.isEmpty || !liveEvents.isEmpty || !liveParties.isEmpty),
                lastUpdated: Date(),
                errorMessage: nil,
                hasLiveVenueInventory: !liveVenues.isEmpty,
                hasLiveEventInventory: !liveEvents.isEmpty
            )
        } catch {
            guard generation == refreshGeneration else { return }
            snapshotOrigin = location
            bestValueOrigin = nil
            let fallback = Self.locationAwareSnapshot(.fallback, location: location)
            snapshot = NativeTabContentSnapshot(venues: [], discoverCards: fallback.discoverCards, events: Self.visibleEvents([], location: location), source: .fallback, lastUpdated: Date(), errorMessage: "Picks near you aren't available right now. Try again shortly.")
        }
    }

    #if DEBUG
    static let partyFixtureEnvironmentKey = "BYT_NATIVE_DISCOVER_PARTY_FIXTURE"

    /// One open and one approval party per host-category rail, shaped like events.nearby rows.
    static func partyFixtureRows(near location: NativeLocationCoordinate) -> [[String: Any]] {
        let types: [(String, String, String)] = [
            ("nightlife", "club", "Rooftop DJ Night"), ("music", "live-set", "Backyard Jazz Set"),
            ("outdoor", "hike", "Sunrise Ridge Hike"), ("food-drink", "dinner", "Supper Club"),
            ("social", "meetup", "Board Game Night"), ("cars", "garage-meet", "Cars & Coffee"),
            ("party", "house", "House Party"),
        ]
        let startsAt = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3 * 3600))
        return types.enumerated().flatMap { index, entry -> [[String: Any]] in
            let (category, type, title) = entry
            let cover = "https://picsum.photos/seed/bytspot-\(category)/800/600"
            let open: [String: Any] = [
                "id": "fixture-open-\(index)", "title": title, "startsAt": startsAt, "status": "published",
                "door": "open", "locationHidden": false, "accessMode": "free-rsvp", "capability": "rsvp",
                "hostCategory": category, "hostType": type, "coverURL": cover, "venueName": "Ponce City Market",
                "latitude": location.latitude + 0.002 * Double(index), "longitude": location.longitude,
                "distanceMiles": 0.4 + 0.3 * Double(index), "spacesRemaining": 12,
            ]
            let approval: [String: Any] = [
                "id": "fixture-approval-\(index)", "title": "\(title) (Invite)", "startsAt": startsAt, "status": "published",
                "door": "approval", "locationHidden": true, "accessMode": NativePartyAccessMode.privateApproval.rawValue,
                "capability": "request", "hostCategory": category, "hostType": type, "coverURL": cover,
                "venueName": NSNull(), "latitude": NSNull(), "longitude": NSNull(), "distanceMiles": NSNull(),
            ]
            return [open, approval]
        }
    }
    #endif

    /// Parties a guest can browse to. The endpoint is membership-gated and
    /// measures distance itself, so what comes back is already the set this
    /// caller may see; nothing here re-decides that.
    private func fetchNearbyParties(client: BytspotAPIClient, location: NativeLocationCoordinate) async throws -> [NativeDiscoverSummary] {
        #if DEBUG
        if let fixture = ProcessInfo.processInfo.environment[Self.partyFixtureEnvironmentKey], ["1", "open", "approval"].contains(fixture) {
            return Self.partyFixtureRows(near: location)
                .filter { fixture == "1" || $0["door"] as? String == fixture }
                .compactMap(Self.partyDiscoverCard(from:))
        }
        #endif
        let payload = try await client.trpcQueryPayload(
            path: NativeLiveContentV2Contract.partiesNearbyRoute,
            input: ["lat": location.latitude, "lng": location.longitude, "radiusMiles": 10, "limit": 20]
        )
        guard let rows = Self.findArray(named: "parties", in: payload) else { return [] }
        return rows.compactMap { value -> NativeDiscoverSummary? in
            guard let item = value as? [String: Any] else { return nil }
            return Self.partyDiscoverCard(from: item)
        }
    }

    private func fetchVenues(client: BytspotAPIClient) async throws -> [NativeVenueSummary] {
        let payload = try await client.json(path: "/trpc/venues.list")
        guard let rows = Self.findArray(named: "venues", in: payload) else { return [] }
        return rows.compactMap(Self.canonicalVenue(from:))
    }

    private func fetchEvents(client: BytspotAPIClient, location: NativeLocationCoordinate) async throws -> [NativeEventSummary] {
        guard Self.canUseCurrentEventFeed(at: location) else { return [] }
        let payload = try await client.trpcQueryPayload(path: NativeLiveContentV2Contract.eventsListRoute, input: Self.eventQueryInput(location: location))
        guard let rows = Self.findArray(named: "events", in: payload) else { return [] }
        return rows.enumerated().compactMap(Self.event(from:))
    }

    nonisolated static let nightlifeRadiusMiles = 30.0
    nonisolated static let localVenueRadiusMiles = 30.0
    nonisolated static let locationScopedContentOriginToleranceMiles = 1.0

    nonisolated static func canPresentLocationScopedContent(origin: NativeLocationCoordinate?, current: NativeLocationCoordinate) -> Bool {
        guard let origin, !origin.isFallback, !current.isFallback else { return false }
        return current.distanceMiles(toLatitude: origin.latitude, longitude: origin.longitude)
            .map { $0 <= locationScopedContentOriginToleranceMiles } ?? false
    }

    static func locationSafeSnapshot(_ snapshot: NativeTabContentSnapshot, origin: NativeLocationCoordinate?, bestValueOrigin: NativeLocationCoordinate?, current: NativeLocationCoordinate) -> NativeTabContentSnapshot {
        guard canPresentLocationScopedContent(origin: origin, current: current) else { return .unresolved }
        return canPresentLocationScopedContent(origin: bestValueOrigin, current: current)
            ? snapshot
            : removingLocationScopedContent(from: snapshot)
    }

    static func removingLocationScopedContent(from snapshot: NativeTabContentSnapshot) -> NativeTabContentSnapshot {
        let cards = snapshot.discoverCards.filter {
            !$0.id.hasPrefix("best-value-") && !$0.badgeText.localizedCaseInsensitiveContains("BEST VALUE")
        }
        guard cards.count != snapshot.discoverCards.count || !snapshot.bestValueOptions.isEmpty else { return snapshot }
        return NativeTabContentSnapshot(venues: snapshot.venues, discoverCards: cards, events: snapshot.events, source: source(forVisibleDeck: cards, hasLiveInputs: snapshot.source != .fallback), lastUpdated: snapshot.lastUpdated, errorMessage: snapshot.errorMessage, hasLiveVenueInventory: snapshot.hasLiveVenueInventory, hasLiveEventInventory: snapshot.hasLiveEventInventory)
    }

    nonisolated static func localValueOptions(_ options: [NativeLiveValueOption]) -> [NativeLiveValueOption] {
        let radiusMeters = localVenueRadiusMiles * 1_609.344
        return options.filter { option in
            guard let distance = option.distanceMeters else { return false }
            return distance.isFinite && distance >= 0 && distance <= radiusMeters
        }
    }

    nonisolated static func eventQueryInput(location: NativeLocationCoordinate) -> [String: Any] {
        [
            "location": ["lat": location.latitude, "lng": location.longitude, "radiusMiles": nightlifeRadiusMiles],
            "providers": [NativeLiveContentV2Contract.ticketmasterProvider, "bytspot_curated"],
            "limit": 30
        ]
    }

    nonisolated static func canUseCurrentEventFeed(at location: NativeLocationCoordinate) -> Bool {
        guard !location.isFallback else { return false }
        return location.distanceMiles(toLatitude: NativeLocationCoordinate.midtown.latitude, longitude: NativeLocationCoordinate.midtown.longitude).map { $0 <= nightlifeRadiusMiles } ?? false
    }

    private func fetchPlaceDiscoveryCards(client: BytspotAPIClient, location: NativeLocationCoordinate) async throws -> [NativeDiscoverSummary] {
        let api = NativeLiveDiscoveryAPI(client: client)
        async let generalRequest = try? api.placesNearbySearch(type: nil, lat: location.latitude, lng: location.longitude, maxResults: 8)
        async let clubsRequest = try? api.placesNearbySearch(type: "night_club", lat: location.latitude, lng: location.longitude, maxResults: 8)
        async let barsRequest = try? api.placesNearbySearch(type: "bar", lat: location.latitude, lng: location.longitude, maxResults: 8)
        // Coffee was previously only ever a keyword filter over the nightlife
        // queries above, so the category was near-empty and fell back to a
        // hardcoded card. Google is now actually asked the coffee question.
        async let coffeeRequest = try? api.placesNearbySearch(type: nil, types: NativeDiscoverPlaceTypes.coffee, lat: location.latitude, lng: location.longitude, maxResults: 8)
        async let localNightlifeRequest = try? api.localNightlifeSearch(location: location)
        async let searchesRequest = Self.googleSearches(api: api, location: location)
        let (general, clubs, bars, coffee, localNightlife) = await (generalRequest, clubsRequest, barsRequest, coffeeRequest, localNightlifeRequest)
        let searched = await searchesRequest
        let generalPlaces: [NativePlaceSearchResult] = general ?? []
        let clubPlaces: [NativePlaceSearchResult] = clubs ?? []
        let barPlaces: [NativePlaceSearchResult] = bars ?? []
        let coffeePlaces: [NativePlaceSearchResult] = coffee ?? []
        let nightlifePlaces: [NativePlaceSearchResult] = localNightlife ?? []
        // Coffee leads: the de-dupe below keeps the first sighting of a place,
        // and a cafe that also carries a nightlife type would otherwise be
        // filed under the query that happened to run first.
        let placeSources: [[NativePlaceSearchResult]] = [coffeePlaces, generalPlaces, clubPlaces, barPlaces, nightlifePlaces] + searched.map { $0.places }
        var filedAs: [String: String] = [:]
        for group in searched { for place in group.places where filedAs[place.id] == nil { filedAs[place.id] = group.type } }
        var places: [NativePlaceSearchResult] = []
        for source in placeSources {
            for place in source where !places.contains(where: { $0.id == place.id }) {
                places.append(place)
            }
        }
        let localPlaces = NativeLiveDiscoveryAPI.validatedLocalPlaces(places, origin: location)
        var cards: [NativeDiscoverSummary] = []
        for pair in localPlaces.enumerated() {
            let place = pair.element
            let eta = pair.offset < 3 ? api.localTravelEstimate(origin: location, destinationLat: place.latitude, destinationLng: place.longitude) : nil
            if let card = Self.discoverCard(fromPlace: pair, filedAs: filedAs[place.id], location: location, eta: eta) { cards.append(card) }
        }
        return cards
    }

    /// Each search by itself, so one that fails leaves the others.
    private static func googleSearches(api: NativeLiveDiscoveryAPI, location: NativeLocationCoordinate) async -> [(type: String, places: [NativePlaceSearchResult])] {
        await withTaskGroup(of: (Int, [NativePlaceSearchResult]).self) { group in
            for (index, search) in NativeDiscoverGoogle.searches.enumerated() {
                group.addTask {
                    let found = try? await api.placesTextSearch(query: search.query, lat: location.latitude, lng: location.longitude, maxResults: NativeDiscoverGoogle.searchLimit)
                    return (index, (found ?? []).filter(NativeDiscoverGoogle.isWorthACard))
                }
            }
            var found: [Int: [NativePlaceSearchResult]] = [:]
            for await (index, places) in group { found[index] = places }
            return NativeDiscoverGoogle.searches.enumerated().map { ($0.element.type, found[$0.offset] ?? []) }
        }
    }

    static func discoverCards(from venues: [NativeVenueSummary], services: [NativeDiscoverSummary] = []) -> [NativeDiscoverSummary] {
        let venueCards = venueDiscoverCards(from: venues)
        return Array(services + venueCards)
    }

    static func homeDiscoverCards(venues: [NativeVenueSummary], events: [NativeEventSummary]) -> [NativeDiscoverSummary] {
        var cards: [NativeDiscoverSummary] = []
        appendUnique(venueDiscoverCards(from: venues), to: &cards)
        appendUnique(categoryCompanionCards(from: venues), to: &cards)
        appendUnique(eventDiscoverCards(from: events), to: &cards)
        appendUnique(nightlifeEventDiscoverCards(from: events), to: &cards)
        return cards
    }

    static func liveDiscoverCards(apiCards: [NativeDiscoverSummary], venues: [NativeVenueSummary], events: [NativeEventSummary] = [], services: [NativeDiscoverSummary] = [], placeCards: [NativeDiscoverSummary] = [], parties: [NativeDiscoverSummary] = [], valueOptions: [NativeLiveValueOption] = [], location: NativeLocationCoordinate = .midtown) -> [NativeDiscoverSummary] {
        guard !location.isFallback else { return [] }
        var merged: [NativeDiscoverSummary] = []
        // Open-door gatherings lead on scarcity, not preference: a venue is
        // still there tomorrow, a gathering has finite seats and ends tonight.
        // They are merged rather than railed, so a night with none is simply a
        // shorter deck instead of an empty shelf claiming supply that does not
        // exist.
        appendUnique(parties, to: &merged)
        // A place on Bytspot keeps its own card, with its booking link and
        // check-in. Google's card for the same place is left out by its Google
        // id, or by its name when the listing has none.
        let venueCards = venueDiscoverCards(from: venues)
        let partnerCardIDs = Set(venues.filter { $0.control == .bytspot }.map { "venue-\($0.id)" })
        let listedGoogleIDs = Set(venues.compactMap(\.googlePlaceID))
        appendUnique(venueCards.filter { partnerCardIDs.contains($0.id) }, to: &merged)
        appendUnique(venueCards, to: &merged)
        appendUnique(placeCards.filter { card in
            NativeDiscoverGoogle.placeID(cardID: card.id, badgeText: card.badgeText).map { !listedGoogleIDs.contains($0) } ?? true
        }, to: &merged)
        appendUnique(apiCards, to: &merged)
        appendUnique(categoryCompanionCards(from: venues), to: &merged)
        appendUnique(eventDiscoverCards(from: events), to: &merged)
        appendUnique(nightlifeEventDiscoverCards(from: events), to: &merged)
        appendUnique(services, to: &merged)
        let complete = mergeBestValueCards(valueOptions, into: withRideHandoff(merged))
        return locationAwareCards(complete, sourceVenues: venues, location: location)
    }

    static func source(forVisibleDeck cards: [NativeDiscoverSummary], hasLiveInputs: Bool) -> NativeTabContentSnapshot.Source {
        let hasLiveCards = hasLiveInputs || cards.contains { card in
            card.badgeText.localizedCaseInsensitiveContains("LIVE")
                || card.badgeText.localizedCaseInsensitiveContains("APPLE MAPS")
                || card.badgeText.localizedCaseInsensitiveContains("GOOGLE")
                || card.badgeText.localizedCaseInsensitiveContains("BEST VALUE")
        }
        let hasCuratedCards = cards.contains { $0.badgeText.localizedCaseInsensitiveContains("CURATED") }
        if hasLiveCards && hasCuratedCards { return .mixed }
        if hasLiveCards { return .live }
        return hasCuratedCards || !cards.isEmpty ? .fallback : .fallback
    }

    /// Categories are never padded with generated cards. The one exception is
    /// Mobility: with no ride listings, it offers the Uber / Lyft handoff,
    /// which is an action rather than a listing.
    nonisolated static let rideHandoffCardID = "starter-mobility-1"

    nonisolated static var rideHandoffCard: NativeDiscoverSummary {
        NativeDiscoverSummary(id: rideHandoffCardID, type: "mobility", title: "Get a Ride", subtitle: "Open Uber or Lyft with your pickup and drop-off.", distance: "Nearby", rating: "Uber · Lyft", icon: icon(for: "mobility"), verified: false, entryType: "free", cta: "Get a ride", imageUrl: nil, categoryLabel: "Mobility", badgeText: "UBER · LYFT", metadataLine: "Ride handoff", features: ["Mobility", "Uber", "Lyft"], vibeScore: 6, availability: "Available", membershipRequired: false)
    }

    private static func withRideHandoff(_ cards: [NativeDiscoverSummary]) -> [NativeDiscoverSummary] {
        cards.contains(where: { $0.type == "mobility" }) ? cards : cards + [rideHandoffCard]
    }

    private static func appendUnique(_ cards: [NativeDiscoverSummary], to merged: inout [NativeDiscoverSummary]) {
        for card in cards where !merged.contains(where: {
            if let party = card.nearbyParty { return $0.nearbyParty?.partyID == party.partyID }
            if $0.nearbyParty != nil { return false }
            return $0.id == card.id || $0.title.caseInsensitiveCompare(card.title) == .orderedSame
        }) {
            merged.append(card)
        }
    }

    private static func mergeEvents(_ primary: [NativeEventSummary], with fallback: [NativeEventSummary]) -> [NativeEventSummary] {
        var merged = primary
        for event in fallback where !merged.contains(where: { $0.id == event.id || $0.title.caseInsensitiveCompare(event.title) == .orderedSame }) {
            merged.append(event)
        }
        return merged
    }

    /// A gathering is the one thing in the deck a named host committed to,
    /// with finite seats, that stops existing after tonight. A full one still
    /// shows and says it is full: being full is a fact about the gathering,
    /// not a reason to imply it does not exist.
    ///
    /// An open-door row carries a public place. An approval row is a host who
    /// opted in to show cover and title only: it never carries a place, a
    /// distance or coordinates, and the address follows approval.
    static func partyDiscoverCard(from item: [String: Any]) -> NativeDiscoverSummary? {
        let allowedID = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        guard let id = item["id"] as? String, !id.isEmpty,
              id.unicodeScalars.allSatisfy({ allowedID.contains($0) }),
              let title = item["title"] as? String, !title.isEmpty,
              let startsAtRaw = item["startsAt"] as? String,
              let startsAt = NativeAccountDeletionFormat.date(fromISO: startsAtRaw) else { return nil }
        let door = item["door"] as? String ?? "open"
        let locationHidden = item["locationHidden"] as? Bool ?? false
        guard ["open", "approval"].contains(door), locationHidden == (door == "approval") else { return nil }
        let requiresApproval = door == "approval"
        if requiresApproval {
            let placed = ["venueName", "latitude", "longitude", "distanceMiles"].contains { key in
                guard let value = item[key], !(value is NSNull) else { return false }
                return !((value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? false)
            }
            if placed { return nil }
            if let accessMode = item["accessMode"] as? String, accessMode != NativePartyAccessMode.privateApproval.rawValue { return nil }
        } else {
            guard let accessMode = item["accessMode"] as? String, ["free-rsvp", "paid-ticket"].contains(accessMode) else { return nil }
            // Never accept a contradictory private row on the open door.
            if let disclosure = item["locationDisclosure"] as? String, disclosure != "public" { return nil }
            if item["templateId"] as? String == "private-party" { return nil }
        }
        if let status = item["status"] as? String, status != "published" { return nil }
        let accessMode = item["accessMode"] as? String ?? NativePartyAccessMode.privateApproval.rawValue
        let hostType = (item["hostType"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let hostCategory = (item["hostCategory"] as? String).flatMap(NativeHostCategory.init(rawValue:))
            ?? hostType.flatMap(NativeHostType.type(id:))?.category
        let capability = requiresApproval ? "request" : item["capability"] as? String ?? "details"
        let tier = (item["requiredMembershipTier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let venueName = (item["venueName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let spacesRemaining = item["spacesRemaining"] as? Int
        let isFull = spacesRemaining == 0
        let timeLabel = partyTimeLabel(startsAt)
        let seatsLabel = spacesRemaining.map { $0 == 0 ? "Full" : "\($0) left" }
        // The host's own cover, the same one the detail shows. Only https is
        // drawn; anything else keeps the placeholder.
        let coverURL = ["coverURL", "heroImageURL", "thumbnailURL"].lazy
            .compactMap { (item[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
            .flatMap(URL.init(string:))
            .flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        if requiresApproval {
            var card = NativeDiscoverSummary(
                id: "party-\(id)", type: "event", title: title,
                subtitle: approvalSubtitle, distance: "", rating: "", icon: "person.3.fill", verified: true,
                entryType: "free", cta: approvalCTA, imageUrl: coverURL,
                categoryLabel: approvalCategoryLabel, badgeText: "REQUEST",
                metadataLine: timeLabel,
                features: [approvalCategoryLabel] + (tier.isEmpty ? [] : ["\(tier.capitalized) members"]),
                vibeScore: 8, availability: timeLabel, membershipRequired: !tier.isEmpty,
                control: NativeDiscoverCardControl.vendor, latitude: nil, longitude: nil)
            card.nearbyParty = NativeNearbyParty(partyID: id, startsAt: startsAt, spacesRemaining: nil,
                hostCategory: hostCategory, hostType: hostType, requiresApproval: true)
            card.nearbyParty?.motionURL = NativeVenueDetailsDTO.safeHTTPSURL(item["motionURL"] as? String)
            card.nearbyParty?.thumbnailURL = NativeVenueDetailsDTO.safeHTTPSURL(item["thumbnailURL"] as? String)
            return card
        }
        var card = NativeDiscoverSummary(
            id: "party-\(id)",
            // Time-bound, host-supplied events keep the Events rail; the host
            // category adds its own rail on top (see NativeHostCategory.discoverRail).
            type: "event",
            title: title,
            // The host's own words for where it is. Never a guess.
            subtitle: venueName.isEmpty ? "Hosted gathering" : venueName,
            distance: (item["distanceMiles"] as? Double).map { String(format: "%.1f mi", $0) } ?? "",
            // A gathering has no rating. The slot stays empty rather than
            // holding a word where a number is expected, the day something
            // draws this row.
            rating: "",
            icon: "person.3.fill",
            verified: true,
            entryType: accessMode == "paid-ticket" ? "paid" : "free",
            // The capability word is the server's assertion, spoken in the
            // shared vocabulary so it cannot drift from the rest of Discover.
            cta: isFull ? "Full" : partyCapabilityLabel(capability),
            imageUrl: coverURL,
            categoryLabel: "Open door",
            badgeText: isFull ? "FULL" : "OPEN DOOR",
            metadataLine: [timeLabel, seatsLabel].compactMap { $0 }.joined(separator: " \u{2022} "),
            features: (["Open door"] + (tier.isEmpty ? [] : ["\(tier.capitalized) members"])),
            vibeScore: 8,
            availability: timeLabel,
            membershipRequired: !tier.isEmpty,
            control: capability == "details" ? NativeDiscoverCardControl.local : NativeDiscoverCardControl.vendor,
            latitude: item["latitude"] as? Double,
            longitude: item["longitude"] as? Double
        )
        card.nearbyParty = NativeNearbyParty(partyID: id, startsAt: startsAt, spacesRemaining: spacesRemaining,
            hostCategory: hostCategory, hostType: hostType)
        card.nearbyParty?.motionURL = NativeVenueDetailsDTO.safeHTTPSURL(item["motionURL"] as? String)
        card.nearbyParty?.thumbnailURL = NativeVenueDetailsDTO.safeHTTPSURL(item["thumbnailURL"] as? String)
        return card
    }

    static let approvalCategoryLabel = "Host approves guests"
    static let approvalCTA = "Request to join"
    static let approvalSubtitle = "Location after approval"

    static func partyCapabilityLabel(_ capability: String) -> String {
        switch capability {
        case "book": return NativeDiscoverBookableCapability.book.statusLabel
        case "request": return NativeDiscoverBookableCapability.request.statusLabel
        default: return NativeDiscoverBookableCapability.details.statusLabel
        }
    }

    // Formats its arguments and reads no store state, so the browse card can
    // name an hour without hopping to the main actor.
    nonisolated static func partyTimeLabel(_ startsAt: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = DateFormatter()
        time.locale = .current
        time.dateFormat = "h:mm a"
        let clock = time.string(from: startsAt)
        if calendar.isDateInToday(startsAt) { return "Tonight \(clock)" }
        if calendar.isDateInTomorrow(startsAt) { return "Tomorrow \(clock)" }
        let day = DateFormatter()
        day.locale = .current
        day.dateFormat = "EEE d MMM"
        return "\(day.string(from: startsAt)) \(clock)"
    }

    /// Every listed venue gets a card: the API sends them by name, so a cap here
    /// would drop places late in the alphabet from their pill.
    private static func venueDiscoverCards(from venues: [NativeVenueSummary]) -> [NativeDiscoverSummary] {
        venues.map { venue in
            let type = NativeDiscoverFiling.type(category: venue.sourceCategory ?? venue.category)
            let spots = venue.parking.totalAvailable
            let meta = spots > 0 ? "\(venue.parking.priceLabel) • \(spots) spots" : venue.parking.priceLabel
            let vibe = min(max((venue.crowd?.level ?? 2) * 2, 1), 10)
            return NativeDiscoverSummary(
                id: "venue-\(venue.id)",
                type: type,
                title: venue.name,
                subtitle: venue.address.isEmpty ? "Live venue from bytspot-api" : venue.address,
                distance: venue.distance,
                // An unrated venue is unrated. Inventing 4.5 parks a number
                // nobody measured in a numeric slot, waiting for the day a
                // rating row is drawn.
                rating: venue.rating.map { String(format: "%.1f", $0) } ?? "",
                icon: NativeDiscoverFiling.icon(type: type),
                verified: venue.verifiedPatchId != nil,
                entryType: "free",
                cta: venue.verifiedPatchId == nil ? "Open details" : "Tap verified",
                imageUrl: venue.imageUrl,
                categoryLabel: NativeDiscoverFiling.label(type: type, reading: label(for:)),
                badgeText: "LIVE API",
                metadataLine: meta,
                features: venueFeatureChips(venue),
                vibeScore: vibe,
                availability: venue.crowd?.label ?? "Open",
                membershipRequired: false,
                control: NativeDiscoverCardControl.isControlled(venue: venue) ? NativeDiscoverCardControl.vendor : NativeDiscoverCardControl.local,
                latitude: venue.latitude,
                longitude: venue.longitude,
                address: venue.address
            ).withRankFacts(NativeDiscoverRankFacts(category: venue.sourceCategory ?? venue.category, crowdLevel: venue.crowd?.level))
        }
    }

    private static func categoryCompanionCards(from venues: [NativeVenueSummary]) -> [NativeDiscoverSummary] {
        venues.prefix(24).compactMap { venue in
            let type = venue.discoverType
            let prefix: String
            let cta: String
            switch type {
            case "dining": prefix = "Dinner plan"; cta = "Plan Dining"
            case "nightlife": prefix = "Night out"; cta = "Plan Night"
            case "shopping": prefix = "Shop stop"; cta = "Explore Shops"
            case "parking": prefix = "Parking option"; cta = "Route"
            case "coffee": prefix = "Coffee stop"; cta = "Open details"
            case "fitness": prefix = "Fitness stop"; cta = "Open details"
            case "boutique_apartment": prefix = "Stay option"; cta = "View Stay"
            case "mobility": prefix = "Mobility option"; cta = "Request"
            case "entertainment": prefix = "Event-side pick"; cta = "View Event"
            default:
                guard venue.parking.totalAvailable > 0 else { return nil }
                prefix = "Parking nearby"; cta = "Route"
            }
            let cardType = type == "venue" ? "parking" : type
            let meta = venue.parking.totalAvailable > 0 ? "\(venue.parking.totalAvailable) parking spots nearby" : (venue.crowd?.label ?? "Live API venue")
            return NativeDiscoverSummary(id: "companion-\(cardType)-\(venue.id)", type: cardType, title: "\(prefix): \(venue.name)", subtitle: venue.address.isEmpty ? "Live API venue" : venue.address, distance: venue.distance, rating: venue.rating.map { String(format: "%.1f", $0) } ?? "", icon: icon(for: cardType), verified: venue.verifiedPatchId != nil, entryType: cardType == "parking" ? "paid" : "free", cta: cta, imageUrl: venue.imageUrl, categoryLabel: label(for: cardType), badgeText: "LIVE API", metadataLine: meta, features: [label(for: cardType), meta, "API powered"], vibeScore: max(5, min(10, (venue.crowd?.level ?? 2) * 2 + 2)), availability: venue.crowd?.label ?? "Open", membershipRequired: false, latitude: venue.latitude, longitude: venue.longitude)
        }
    }

    private static func eventDiscoverCards(from events: [NativeEventSummary]) -> [NativeDiscoverSummary] {
        events.prefix(20).map { event in
            NativeDiscoverSummary(id: "event-\(event.id)", type: "entertainment", title: event.title, subtitle: event.venue, distance: event.time, rating: "", icon: "ticket.fill", verified: true, entryType: event.price.localizedCaseInsensitiveContains("free") ? "free" : "paid", cta: event.hasKnownCoordinates ? "Book Ride" : "View Event", imageUrl: event.imageUrl, categoryLabel: "Events", badgeText: "LIVE EVENT", metadataLine: "\(event.time) • \(event.price)", features: ["Events", event.category.capitalized, event.venue, event.emoji], vibeScore: 8, availability: event.time, membershipRequired: false, latitude: event.latitude, longitude: event.longitude, address: event.address)
        }
    }

    private static func nightlifeEventDiscoverCards(from events: [NativeEventSummary]) -> [NativeDiscoverSummary] {
        events.prefix(20).filter(isNightlifeAdjacentEvent).map { event in
            NativeDiscoverSummary(id: "nightlife-event-\(event.id)", type: "nightlife", title: "Night out: \(event.title)", subtitle: event.venue, distance: event.time, rating: "", icon: "music.note", verified: true, entryType: event.price.localizedCaseInsensitiveContains("free") ? "free" : "paid", cta: event.hasKnownCoordinates ? "Book Ride" : "View Event", imageUrl: event.imageUrl, categoryLabel: "Nightlife", badgeText: "LIVE EVENT", metadataLine: "\(event.time) • \(event.price)", features: ["Live music", event.category.capitalized, event.venue], vibeScore: 9, availability: event.time, membershipRequired: false, latitude: event.latitude, longitude: event.longitude, address: event.address)
        }
    }

    private static func isNightlifeAdjacentEvent(_ event: NativeEventSummary) -> Bool {
        let text = [event.title, event.venue, event.category].joined(separator: " ").lowercased()
        return ["concert", "music", "live", "club", "lounge", "bar", "night", "dj", "comedy", "karaoke", "masquerade", "vinyl", "theatre", "theater", "purgatory", "hell", "buckhead theatre"].contains { text.contains($0) }
    }

    private static func enrichedSnapshot(_ snapshot: NativeTabContentSnapshot, valueOptions: [NativeLiveValueOption]) -> NativeTabContentSnapshot {
        NativeTabContentSnapshot(venues: snapshot.venues, discoverCards: mergeBestValueCards(valueOptions, into: snapshot.discoverCards), events: snapshot.events, source: valueOptions.isEmpty ? snapshot.source : .mixed, lastUpdated: snapshot.lastUpdated, errorMessage: snapshot.errorMessage, bestValueOptions: valueOptions, hasLiveVenueInventory: snapshot.hasLiveVenueInventory, hasLiveEventInventory: snapshot.hasLiveEventInventory)
    }

    private static func mergeBestValueCards(_ options: [NativeLiveValueOption], into cards: [NativeDiscoverSummary]) -> [NativeDiscoverSummary] {
        var merged = cards
        for card in options.prefix(3).map(bestValueCard(from:)).reversed() where !merged.contains(where: { $0.id == card.id || $0.title.caseInsensitiveCompare(card.title) == .orderedSame }) {
            merged.insert(card, at: 0)
        }
        return merged
    }

    private static func mergePlaceCards(_ places: [NativeDiscoverSummary], into cards: [NativeDiscoverSummary]) -> [NativeDiscoverSummary] {
        var merged = cards
        for card in places where !merged.contains(where: { $0.id == card.id || $0.title.caseInsensitiveCompare(card.title) == .orderedSame }) {
            merged.append(card)
        }
        return merged
    }

    private static func locationAwareSnapshot(_ snapshot: NativeTabContentSnapshot, location: NativeLocationCoordinate) -> NativeTabContentSnapshot {
        let venues = locationAwareVenues(snapshot.venues, location: location)
        let cards = locationAwareCards(snapshot.discoverCards, sourceVenues: snapshot.venues, location: location)
        return NativeTabContentSnapshot(venues: venues, discoverCards: cards, events: visibleEvents(snapshot.events, location: location), source: snapshot.source, lastUpdated: snapshot.lastUpdated, errorMessage: snapshot.errorMessage, bestValueOptions: location.isFallback ? [] : snapshot.bestValueOptions, hasLiveVenueInventory: snapshot.hasLiveVenueInventory, hasLiveEventInventory: snapshot.hasLiveEventInventory)
    }

    static func locationAwareVenues(_ venues: [NativeVenueSummary], location: NativeLocationCoordinate) -> [NativeVenueSummary] {
        venues.compactMap { venue in
            guard let miles = location.distanceMiles(toLatitude: venue.latitude, longitude: venue.longitude),
                  miles <= localVenueRadiusMiles else { return nil }
            let distance = location.distanceLabel(toLatitude: venue.latitude, longitude: venue.longitude) ?? venue.distance
            return venue.withDistance(distance)
        }
    }

    static func locationAwareCards(_ cards: [NativeDiscoverSummary], sourceVenues: [NativeVenueSummary], location: NativeLocationCoordinate) -> [NativeDiscoverSummary] {
        let isAtlantaRegion = canUseCurrentEventFeed(at: location)
        return cards.compactMap { card in
            // Nearby is already a geographic query; validate its coordinates
            // without matching it to an unrelated venue by title or ID fragment.
            if let party = card.nearbyParty {
                // An approval row is placed by the server's own radius query
                // and must never acquire coordinates on the device.
                if party.locationHidden {
                    return location.isFallback || card.latitude != nil || card.longitude != nil ? nil : card
                }
                guard !location.isFallback, card.hasKnownCoordinates,
                      let miles = location.distanceMiles(toLatitude: card.latitude, longitude: card.longitude),
                      miles.isFinite, miles <= localVenueRadiusMiles else { return nil }
                return card
            }
            if card.id == rideHandoffCardID { return location.isFallback ? nil : card }
            let hasPlaceProviderBadge = card.badgeText.localizedCaseInsensitiveContains("APPLE MAPS") || card.badgeText.localizedCaseInsensitiveContains("GOOGLE PLACES")
            let isLocalPlaceCard = hasPlaceProviderBadge && hasMeasuredLocalDistance(card.distance)
            let isLocationQueriedValueCard = card.badgeText.localizedCaseInsensitiveContains("BEST VALUE")
            if location.isFallback { return nil }
            let venue = sourceVenues.first { $0.name.caseInsensitiveCompare(card.title) == .orderedSame || card.id.contains($0.id) }
            if let venue {
                guard let miles = location.distanceMiles(toLatitude: venue.latitude, longitude: venue.longitude),
                      miles <= localVenueRadiusMiles else { return nil }
            }
            let isTrustedAtlantaNightlifeSuggestion = isAtlantaRegion
                && (card.id.hasPrefix("nightlife-event-") || card.id.hasPrefix("starter-") || card.badgeText.localizedCaseInsensitiveContains("CURATED"))
            if card.type == "nightlife", !isLocalPlaceCard, !isTrustedAtlantaNightlifeSuggestion {
                guard let venue,
                      let miles = location.distanceMiles(toLatitude: venue.latitude, longitude: venue.longitude),
                      miles <= nightlifeRadiusMiles else { return nil }
            }
            if !isAtlantaRegion, venue == nil, !isLocalPlaceCard, !isLocationQueriedValueCard { return nil }
            guard let venue, let distance = location.distanceLabel(toLatitude: venue.latitude, longitude: venue.longitude) else { return card }
            return NativeDiscoverSummary(id: card.id, type: card.type, title: card.title, subtitle: card.subtitle, distance: distance, rating: card.rating, icon: card.icon, verified: card.verified, entryType: card.entryType, cta: card.cta, imageUrl: card.imageUrl, categoryLabel: card.categoryLabel, badgeText: card.badgeText, metadataLine: card.metadataLine, features: card.features, vibeScore: card.vibeScore, availability: card.availability, membershipRequired: card.membershipRequired, control: card.control, latitude: card.latitude, longitude: card.longitude, address: card.address).withRankFacts(card.rankFacts)
        }
    }

    private static func hasMeasuredLocalDistance(_ value: String) -> Bool {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.caseInsensitiveCompare("Here") == .orderedSame { return true }
        guard normalized.lowercased().hasSuffix(" mi"),
              let miles = Double(normalized.dropLast(3).trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return miles.isFinite && miles >= 0 && miles <= localVenueRadiusMiles
    }

    private static func visibleEvents(_ events: [NativeEventSummary], location: NativeLocationCoordinate) -> [NativeEventSummary] {
        guard !location.isFallback else { return [] }
        return events
    }

    /// One Google place as a card, for tests.
    static func googleCard(_ place: NativePlaceSearchResult, filedAs: String? = nil, location: NativeLocationCoordinate) -> NativeDiscoverSummary? {
        discoverCard(fromPlace: (offset: 0, element: place), filedAs: filedAs, location: location, eta: nil)
    }

    private static func discoverCard(fromPlace pair: EnumeratedSequence<[NativePlaceSearchResult]>.Element, filedAs: String? = nil, location: NativeLocationCoordinate, eta: NativeNavigationEstimate?) -> NativeDiscoverSummary? {
        let (index, place) = pair
        // Google sends no category of its own, only its kinds of place.
        let type = filedAs ?? NativeDiscoverGoogle.type(for: place.facts) ?? discoverType(forPlaceCategory: place.category)
        let categoryLabel = NativeDiscoverFiling.label(type: type, reading: label(for:))
        guard let miles = location.distanceMiles(toLatitude: place.latitude, longitude: place.longitude),
              miles.isFinite, miles <= localVenueRadiusMiles,
              let distance = location.distanceLabel(toLatitude: place.latitude, longitude: place.longitude) else { return nil }
        let etaLine = eta.map { " · \($0.durationText) approx" } ?? ""
        return NativeDiscoverSummary(
            id: "place-\(place.id)",
            type: type,
            title: place.name,
            subtitle: place.address,
            distance: distance,
            rating: place.rating.map { String(format: "%.1f", $0) } ?? "Nearby",
            icon: NativeDiscoverFiling.icon(type: type),
            verified: false,
            entryType: "free",
            cta: type == "parking" ? "Route" : "Open details",
            imageUrl: place.photoUrl,
            categoryLabel: categoryLabel,
            badgeText: place.provider == "apple_maps" ? "APPLE MAPS" : "GOOGLE PLACES",
            metadataLine: "Live place · \(place.provider.replacingOccurrences(of: "_", with: " ").capitalized)\(etaLine)",
            features: Array([categoryLabel, distance, index < 3 ? "Nearby" : "Explore"].prefix(3)),
            vibeScore: max(4, min(8, Int((place.rating ?? 4.3).rounded() + 2))),
            availability: "Live place",
            membershipRequired: false,
            latitude: place.latitude,
            longitude: place.longitude,
            address: place.address
        ).withRankFacts(place.facts)
    }

    private static func bestValueCard(from option: NativeLiveValueOption) -> NativeDiscoverSummary {
        let type = discoverType(forProductType: option.productType)
        let price = option.estimatedTotalCents.map(formatCurrency(cents:)) ?? "Price pending"
        let market = option.marketReferenceCents.map(formatCurrency(cents:)) ?? "market pending"
        let distance = option.distanceMeters.map(distanceLabel(meters:)) ?? "Nearby"
        return NativeDiscoverSummary(id: "best-value-\(option.id)", type: type, title: option.title, subtitle: "\(option.providerName) · ranked by price parity", distance: distance, rating: "Value \(option.valueScore)", icon: icon(for: type), verified: option.eligible, entryType: option.estimatedTotalCents == 0 ? "free" : "paid", cta: cta(forProductType: option.productType), imageUrl: nil, categoryLabel: label(for: type), badgeText: "BEST VALUE", metadataLine: "\(price) · vs \(market) · score \(option.valueScore)", features: bestValueFeatures(option), vibeScore: max(1, min(10, Int(ceil(Double(option.valueScore) / 10.0)))), availability: option.availability, membershipRequired: option.estimatedTotalCents != 0)
    }

    private static func event(from pair: EnumeratedSequence<[Any]>.Element) -> NativeEventSummary? {
        let (index, value) = pair
        guard let item = value as? [String: Any] else { return nil }
        return event(from: item, index: index)
    }

    static func event(from item: [String: Any], index: Int = 0) -> NativeEventSummary? {
        let embedded = item["_embedded"] as? [String: Any]
        let venueRecord = (embedded?["venues"] as? [Any])?.first as? [String: Any]
        let venueLocation = venueRecord?["location"] as? [String: Any]
        let venueAddress = venueRecord?["address"] as? [String: Any]
        let venueCity = venueRecord?["city"] as? [String: Any]
        let venueState = venueRecord?["state"] as? [String: Any]
        let coordinates = coordinatePair(
            latitude: double(item, ["lat", "latitude"]),
            longitude: double(item, ["lng", "longitude"])
        ) ?? coordinatePair(
            latitude: double(venueLocation, ["lat", "latitude"]),
            longitude: double(venueLocation, ["lng", "longitude"])
        ) ?? coordinatePair(
            latitude: double(venueRecord, ["lat", "latitude"]),
            longitude: double(venueRecord, ["lng", "longitude"])
        )
        let venue = string(item, ["venue", "venueName", "location"])
            ?? string(venueRecord, ["name"])
            ?? "Midtown"
        let address = string(item, ["address", "venueAddress", "locationAddress", "formattedAddress", "venue_address"])
            ?? joinedAddress([
                string(venueRecord, ["address", "formattedAddress"]),
                string(venueAddress, ["line1", "line2"]),
                string(venueCity, ["name"]),
                string(venueState, ["stateCode", "name"]),
                string(venueRecord, ["postalCode", "zip"])
            ])
        return NativeEventSummary(
            id: string(item, ["id"]) ?? "event-\(index)",
            title: string(item, ["title", "name"]) ?? "Tonight's Event",
            venue: venue,
            time: NativeEventTiming.label(day: string(item, ["date"]), clock: string(item, ["time"])) ?? string(item, ["time", "startsAt"]) ?? "",
            price: string(item, ["price", "priceLabel"]) ?? NativeEventTiming.unknownPrice,
            emoji: string(item, ["emoji"]) ?? "🎭",
            imageUrl: url(item, ["imageUrl", "image_url", "photoUrl", "image", "heroImage"]),
            category: string(item, ["category", "type", "classification", "genre"]) ?? "event",
            address: address,
            latitude: coordinates?.latitude,
            longitude: coordinates?.longitude,
            day: NativeEventTiming.validDay(string(item, ["date"])),
            ticketURL: NativeEventTiming.ticketURL(string(item, ["url"]))
        )
    }

    private static func coordinatePair(latitude: Double?, longitude: Double?) -> (latitude: Double, longitude: Double)? {
        guard let latitude, let longitude,
              NativeVenueSummary.hasValidMapCoordinate(latitude: latitude, longitude: longitude) else { return nil }
        return (latitude, longitude)
    }

    private static func joinedAddress(_ parts: [String?]) -> String? {
        let resolved = parts.compactMap { value -> String? in
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        return resolved.isEmpty ? nil : resolved.joined(separator: ", ")
    }

    private static func venueFeatureChips(_ venue: NativeVenueSummary) -> [String] {
        var chips = [label(for: venue.discoverType)] + [venue.crowd?.label].compactMap { $0 }
        if venue.parking.totalAvailable > 0 { chips.append("\(venue.parking.totalAvailable) spots") }
        if venue.verifiedPatchId != nil { chips.append("Bytspot verified") }
        return Array(chips.prefix(4))
    }

    private static func formatCurrency(cents: Int) -> String {
        let dollars = Double(cents) / 100.0
        return dollars.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "$%.0f", dollars) : String(format: "$%.2f", dollars)
    }

    private static func discoverType(forProductType productType: String) -> String {
        switch productType {
        case "parking": return "parking"
        case "airport_transfer": return "mobility"
        case "menu_order": return "service"
        case "event_pass": return "entertainment"
        default: return "service"
        }
    }

    private static func discoverType(forPlaceCategory category: String) -> String {
        NativeDiscoverCategoryNormalizer.type(for: category)
    }

    private static func cta(forProductType productType: String) -> String {
        switch productType {
        case "parking": return "View Parking"
        case "airport_transfer": return "Request Transfer"
        case "menu_order": return "View Menu"
        case "event_pass": return "View Pass"
        default: return "Open details"
        }
    }

    private static func distanceLabel(meters: Double) -> String {
        let miles = meters / 1609.344
        return miles < 0.1 ? "\(Int(meters.rounded())) m" : String(format: "%.1f mi", miles)
    }

    private static func bestValueFeatures(_ option: NativeLiveValueOption) -> [String] {
        let price = option.estimatedTotalCents.map(formatCurrency(cents:)) ?? "Price pending"
        let parity = "Parity \(option.priceParityScore)/100"
        let source = option.source.replacingOccurrences(of: "_", with: " ").capitalized
        return Array(([price, parity, source] + Array(option.explanation.prefix(1))).prefix(4))
    }

    private static func label(for type: String) -> String {
        switch NativeDiscoverCategoryNormalizer.type(for: type) {
        case "dining": return "Dining"
        case "nightlife": return "Nightlife"
        case "coffee": return "Coffee"
        case "parking": return "Parking"
        case "entertainment": return "Events"
        case "fitness": return "Fitness"
        case "shopping": return "Shopping"
        case "boutique_apartment": return "Boutique Stay"
        case "mobility": return "Mobility"
        case "service": return "Services"
        default: return "Nearby"
        }
    }

    /// Only rows decoded at the canonical venues.list boundary gain check-in
    /// identity. Bootstrap, curated, and synthetic summaries remain unbound.
    static func canonicalVenue(from value: Any) -> NativeVenueSummary? {
        guard let item = value as? [String: Any], var venue = venue(from: item) else { return nil }
        if let id = item["id"] as? String, !id.isEmpty,
           id.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil {
            venue.checkInVenueID = id
        }
        return venue
    }

    static func venue(from value: Any) -> NativeVenueSummary? {
        guard let item = value as? [String: Any] else { return nil }
        let location = item["location"] as? [String: Any]
        guard let latitude = double(item, ["lat", "latitude"]) ?? double(location, ["lat", "latitude"]),
              let longitude = double(item, ["lng", "longitude"]) ?? double(location, ["lng", "longitude"]),
              NativeVenueSummary.hasValidMapCoordinate(latitude: latitude, longitude: longitude) else { return nil }
        let id = string(item, ["id", "slug", "name"]) ?? UUID().uuidString
        let parking = NativeParkingSummary.fromVenuePayload(item["parking"] as? [String: Any], fallbackPriceLabel: string(item, ["price", "entryPrice"]))
        let crowdDict = item["crowd"] as? [String: Any]
        let crowd = crowdDict.flatMap { value -> NativeCrowdSummary? in
            guard let rawLabel = string(value, ["label"]) else { return nil }
            let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { return nil }
            return NativeCrowdSummary(level: int(value, ["level"]) ?? 1, label: label, waitMins: int(value, ["waitMins"]), source: string(value, ["source"]), recordedAt: NativeCrowdSummary.recordedDate(in: value))
        }
        let patch = (item["hardwarePatch"] as? [String: Any]).flatMap { string($0, ["id", "patchId"]) }
        return NativeVenueSummary(
            id: id,
            name: string(item, ["name"]) ?? "Bytspot Venue",
            category: string(item, ["category"]) ?? "venue",
            address: string(item, ["address", "location"]) ?? "Address unavailable",
            distance: "—",
            rating: double(item, ["rating"]),
            latitude: latitude,
            longitude: longitude,
            crowd: crowd,
            parking: parking,
            verifiedPatchId: patch,
            imageUrl: url(item, ["imageUrl", "image_url", "photoUrl", "image", "heroImage"]),
            googlePlaceID: NativeVenueDetailsDTO.exactGooglePlaceID(item["googlePlaceId"]),
            richDetails: NativeVenueDetailsDTO.venueDetails(from: item),
            photoProvenance: NativeVenuePhotoProvenance.parse(item["photoProvenance"] ?? item["photo_provenance"]),
            control: NativeVenueControl.parse(item["control"]),
            slug: NativeBestTimeToGo.slug(item["slug"]),
            bestTimeToGo: NativeBestTimeToGo.decode(item["bestTimeToGo"])
        )
    }

    private static func url(_ dict: [String: Any]?, _ keys: [String]) -> URL? {
        guard let raw = string(dict, keys) else { return nil }
        return URL(string: raw)
    }

    private static func findArray(named name: String, in value: Any) -> [Any]? {
        if let array = value as? [Any] { return array }
        guard let dict = value as? [String: Any] else { return nil }
        if let array = dict[name] as? [Any] { return array }
        for child in dict.values { if let found = findArray(named: name, in: child) { return found } }
        return nil
    }

    private static func string(_ dict: [String: Any]?, _ keys: [String]) -> String? {
        guard let dict else { return nil }
        for key in keys { if let value = dict[key] as? String, !value.isEmpty { return value } }
        return nil
    }

    private static func int(_ dict: [String: Any]?, _ keys: [String]) -> Int? {
        guard let dict else { return nil }
        for key in keys {
            if let value = dict[key] as? Int { return value }
            if let value = dict[key] as? Double { return Int(value) }
            if let value = dict[key] as? String, let parsed = Int(value) { return parsed }
        }
        return nil
    }

    private static func double(_ dict: [String: Any]?, _ keys: [String]) -> Double? {
        guard let dict else { return nil }
        for key in keys {
            if let value = dict[key] as? Double { return value }
            if let value = dict[key] as? Int { return Double(value) }
            if let value = dict[key] as? String, let parsed = Double(value) { return parsed }
        }
        return nil
    }

    private static func bool(_ dict: [String: Any]?, _ keys: [String]) -> Bool? {
        guard let dict else { return nil }
        for key in keys {
            if let value = dict[key] as? Bool { return value }
            if let value = dict[key] as? Int { return value != 0 }
            if let value = dict[key] as? String {
                let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if ["true", "1", "yes"].contains(normalized) { return true }
                if ["false", "0", "no"].contains(normalized) { return false }
            }
        }
        return nil
    }

    private static func date(_ dict: [String: Any]?, _ keys: [String]) -> Date? {
        guard let raw = string(dict, keys) else { return nil }
        return ISO8601DateFormatter().date(from: raw)
    }

    private static func arrayOfStrings(_ value: Any?) -> [String]? {
        if let strings = value as? [String] { return strings.filter { !$0.isEmpty } }
        if let values = value as? [Any] {
            let strings = values.compactMap { $0 as? String }.filter { !$0.isEmpty }
            return strings.isEmpty ? nil : strings
        }
        return nil
    }

    nonisolated static func icon(for type: String) -> String {
        switch NativeDiscoverCategoryNormalizer.type(for: type) {
        case "dining": return "fork.knife"
        case "nightlife": return "music.note"
        case "coffee": return "cup.and.saucer.fill"
        case "parking": return "parkingsign.circle.fill"
        case "boutique_apartment": return "house.fill"
        case "entertainment": return "ticket.fill"
        case "fitness": return "figure.mind.and.body"
        case "shopping": return "bag.fill"
        case "mobility": return "car.side.fill"
        case "service": return "checkmark.seal.fill"
        default: return "mappin.and.ellipse"
        }
    }
}

/// `venues.getBySlug`. A vibe-match tap opens this place from the slug in
/// the push URL. A payload that is not a venue returns nil.
enum NativeVenueBySlug {
    static let path = "/trpc/venues.getBySlug"

    static func input(slug: String) -> [String: Any]? {
        guard let slug = NativeBestTimeToGo.slug(slug) else { return nil }
        return ["slug": slug]
    }

    @MainActor
    static func summary(from payload: Any) -> NativeVenueSummary? {
        guard var item = payload as? [String: Any] else { return nil }
        if let crowd = item["crowd"] as? [String: Any],
           crowd["label"] == nil,
           let current = crowd["current"] as? [String: Any] {
            item["crowd"] = current
        }
        return NativeTabContentStore.canonicalVenue(from: item)
    }
}

extension NativeTabContentSnapshot {
    // Bytspot ships no invented venues, cards or events: with nothing live, the deck is empty.
    static let fallbackVenues: [NativeVenueSummary] = []
    static let fallbackDiscoverCards: [NativeDiscoverSummary] = []
    static let fallbackEvents: [NativeEventSummary] = []

    static let fallback = NativeTabContentSnapshot(venues: fallbackVenues, discoverCards: fallbackDiscoverCards, events: fallbackEvents, source: .fallback, lastUpdated: nil, errorMessage: nil)
    static let unresolved = NativeTabContentSnapshot(venues: [], discoverCards: [], events: [], source: .fallback, lastUpdated: nil, errorMessage: nil)
}

/// A Traffic Intel report from `mapReports`. Never says who reported or voted;
/// `mine` and `myVote` are only set for the signed-in member reading the list.
struct NativeMapReport: Codable, Equatable, Identifiable {
    let id: String
    let kind: String
    let lat: Double
    let lng: Double
    let venueId: String?
    let venueName: String?
    let status: String
    let agreeCount: Int
    let goneCount: Int
    let createdAt: String
    let expiresAt: String
    var mine: Bool?
    var myVote: String?
    /// The named neighbourhood, e.g. "Midtown". Nil outside the mapped ones.
    var area: String? = nil
    /// The web page for sharing the report, readable without the app.
    var shareUrl: String? = nil

    var isConfirmed: Bool { status == "confirmed" }
    var shareURL: URL? { NativeVenueDetailsDTO.safeHTTPSURL(shareUrl) }
    var createdDate: Date? { Self.date(createdAt) }
    var expiresDate: Date? { Self.date(expiresAt) }

    func isActive(at now: Date) -> Bool {
        guard let expires = expiresDate else { return false }
        return expires > now
    }

    static func date(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }
}

/// One message from `/map/reports/stream`.
enum NativeMapReportChange: Equatable {
    case snapshot([NativeMapReport])
    case upsert(NativeMapReport)
    case remove(String)

    static func decode(line: String) -> NativeMapReportChange? {
        guard line.hasPrefix("data:") else { return nil }
        let json = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
        struct Envelope: Decodable {
            let type: String
            let reports: [NativeMapReport]?
            let report: NativeMapReport?
            let id: String?
        }
        guard let data = json.data(using: .utf8), let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { return nil }
        switch envelope.type {
        case "snapshot": return envelope.reports.map { .snapshot($0) }
        case "upsert": return envelope.report.map { .upsert($0) }
        case "remove": return envelope.id.map { .remove($0) }
        default: return nil
        }
    }

    /// The stream carries no viewer fields, so a report already in the list
    /// keeps its `mine` and `myVote`.
    func applied(to reports: [NativeMapReport]) -> [NativeMapReport] {
        let previous = Dictionary(reports.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func keepingViewer(_ report: NativeMapReport) -> NativeMapReport {
            var merged = report
            if let old = previous[report.id] {
                merged.mine = merged.mine ?? old.mine
                merged.myVote = merged.myVote ?? old.myVote
            }
            return merged
        }
        switch self {
        case .snapshot(let fresh):
            return fresh.map(keepingViewer)
        case .upsert(let report):
            let updated = keepingViewer(report)
            guard reports.contains(where: { $0.id == report.id }) else { return [updated] + reports }
            return reports.map { $0.id == report.id ? updated : $0 }
        case .remove(let id):
            return reports.filter { $0.id != id }
        }
    }
}

struct NativeMapReportResult: Decodable, Equatable {
    let report: NativeMapReport
    let removed: Bool
    let merged: Bool?
}

/// One answer from `mapReports.relay`.
struct NativeRelayResult: Decodable, Equatable {
    let clientReportId: String?
    let status: String
    let report: NativeMapReport?
    let removed: Bool?
    let message: String?

    var isAccepted: Bool { status == "accepted" }
}

/// From `mapReports.standing`: the member's confirmed reports this week, and
/// "Top Midtown reporter" when they have the most there.
struct NativeMapReportStanding: Decodable, Equatable {
    let confirmedThisWeek: Int
    let badge: String?
}

struct NativeMapReportsAPI {
    let client: BytspotAPIClient

    static let radiusMiles = 1.0
    static let listPath = "/trpc/mapReports.list"
    static let submitPath = "/trpc/mapReports.submit"
    static let votePath = "/trpc/mapReports.vote"
    static let standingPath = "/trpc/mapReports.standing"
    static let registerRelayKeyPath = "/trpc/mapReports.registerRelayKey"
    static let relayPath = "/trpc/mapReports.relay"
    /// The most reports the server takes in one `relay` call.
    static let relayBatchSize = 25

    static func listInput(latitude: Double, longitude: Double) -> [String: Any] {
        ["lat": latitude, "lng": longitude, "radiusMiles": radiusMiles]
    }

    /// `venueID` is required for `packed` and `long_line`: those are about a Bytspot venue.
    static func submitInput(kind: String, latitude: Double, longitude: Double, clientReportID: String, venueID: String? = nil) -> [String: Any] {
        var input: [String: Any] = ["kind": kind, "lat": latitude, "lng": longitude, "clientReportId": clientReportID]
        if let venueID { input["venueId"] = venueID }
        return input
    }

    static func voteInput(reportID: String, stillThere: Bool) -> [String: Any] {
        ["reportId": reportID, "vote": stillThere ? "still" : "gone"]
    }

    static func streamPath(latitude: Double, longitude: Double) -> String {
        var components = URLComponents()
        components.path = "/map/reports/stream"
        components.queryItems = [
            URLQueryItem(name: "lat", value: String(latitude)),
            URLQueryItem(name: "lng", value: String(longitude)),
            URLQueryItem(name: "radiusMiles", value: String(radiusMiles)),
        ]
        return components.string ?? components.path
    }

    func list(latitude: Double, longitude: Double) async throws -> [NativeMapReport] {
        struct List: Decodable { let reports: [NativeMapReport] }
        let payload = try await client.trpcQueryPayload(path: Self.listPath, input: Self.listInput(latitude: latitude, longitude: longitude))
        return try JSONDecoder().decode(List.self, from: JSONSerialization.data(withJSONObject: payload)).reports
    }

    func submit(kind: String, latitude: Double, longitude: Double, clientReportID: String, venueID: String? = nil) async throws -> NativeMapReportResult {
        try await client.trpcDecode(NativeMapReportResult.self, path: Self.submitPath, method: "POST",
                                    input: Self.submitInput(kind: kind, latitude: latitude, longitude: longitude, clientReportID: clientReportID, venueID: venueID))
    }

    func vote(reportID: String, stillThere: Bool) async throws -> NativeMapReportResult {
        try await client.trpcDecode(NativeMapReportResult.self, path: Self.votePath, method: "POST",
                                    input: Self.voteInput(reportID: reportID, stillThere: stillThere))
    }

    func standing() async throws -> NativeMapReportStanding {
        try await client.trpcDecode(NativeMapReportStanding.self, path: Self.standingPath)
    }

    func registerRelayKey(publicKey: String) async throws -> String {
        struct Registered: Decodable { let keyId: String }
        return try await client.trpcDecode(Registered.self, path: Self.registerRelayKeyPath, method: "POST", input: ["publicKey": publicKey]).keyId
    }

    static func relayInput(_ reports: [NativeRelayedReport]) -> [String: Any] {
        ["reports": reports.map { ["keyId": $0.keyId, "payload": $0.payload, "signature": $0.signature] }]
    }

    /// Uploads held reports. Each is answered in order, accepted or rejected.
    func relay(_ reports: [NativeRelayedReport]) async throws -> [NativeRelayResult] {
        struct Relayed: Decodable { let results: [NativeRelayResult] }
        return try await client.trpcDecode(Relayed.self, path: Self.relayPath, method: "POST", input: Self.relayInput(reports)).results
    }

    /// Live changes around a point until the connection drops. The server
    /// pings every 25 s, so the request waits longer than that between bytes.
    func changes(latitude: Double, longitude: Double) -> AsyncThrowingStream<NativeMapReportChange, Error> {
        let client = self.client
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = try client.makeRequest(path: Self.streamPath(latitude: latitude, longitude: longitude))
                    request.timeoutInterval = 60
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await client.urlSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                        throw BytspotAPIClient.APIError.invalidResponse
                    }
                    for try await line in bytes.lines {
                        if let change = NativeMapReportChange.decode(line: line) { continuation.yield(change) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static let offlineMessage = "Couldn't reach Bytspot. Check your connection and try again."

    /// The request never reached Bytspot, as opposed to Bytspot refusing it.
    static func isNoSignal(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return urlError.code != .cancelled
    }
    static let tooManyMessage = "You've sent a lot of reports. Try again later."
    static let expiredMessage = "That report has expired."

    /// A refusal that names what to fix (confirm your email, your own report)
    /// is shown as written.
    static func message(for error: Error) -> String {
        guard case let BytspotAPIClient.APIError.server(status, body) = error else { return offlineMessage }
        if status == 429 { return tooManyMessage }
        if status == 404 { return expiredMessage }
        let said = NativePlanDemandFailure.serverMessage(in: body)
        if status == 400 || status == 403, !said.isEmpty, !said.hasPrefix("[") { return said }
        return offlineMessage
    }
}

extension BytspotSessionStore {
    var mapReportsAPI: NativeMapReportsAPI {
        let bearer = canAttachBearerToken ? self.token : nil
        return NativeMapReportsAPI(client: BytspotAPIClient(tokenProvider: { bearer }))
    }
}
