import Foundation
import Contacts

/// A contact-graph friend suggestion surfaced by `social.suggestions`.
/// Mirrors the server item shape (WS-Social Phase 1).
struct NativeFriendSuggestion: Identifiable, Equatable {
    let userId: String
    let name: String
    let relationshipStatus: String
    let circleIDs: [String]

    var id: String { userId }

    var reason: String {
        if relationshipStatus == "connected" { return "Connected" }
        if relationshipStatus == "invite_sent" { return "Invite sent" }
        if relationshipStatus == "invite_received" { return "Invited you" }
        return "Suggested from your contacts"
    }

    /// `social.friends.list`, in name order.
    static func friends(from response: Any) -> [NativeFriendSuggestion] {
        NativeSocialCircle.rows(from: response, keys: ["friends"]).compactMap { value in
            guard let row = value as? [String: Any], let userID = NativeSocialCircle.cleanValue(row["userId"]) else { return nil }
            return NativeFriendSuggestion(userId: userID, name: NativeSocialCircle.cleanValue(row["name"]) ?? "Bytspot member", relationshipStatus: "connected", circleIDs: [])
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Who a friend request goes to: a 6-character invite code, or an account ID.
enum NativeFriendTarget: Equatable {
    case code(String)
    case account(String)

    var type: String {
        switch self {
        case .code: return "inviteCode"
        case .account: return "user"
        }
    }

    var value: String {
        switch self {
        case .code(let value), .account(let value): return value
        }
    }
}

/// The link a member shares with people who are not on Bytspot yet. The web
/// signup reads `?ref=` as the referrer.
enum NativeFriendInviteLink {
    static let message = "Join me on Bytspot"
    static let base = "https://bytspot.app/"

    static func url(forUserID userID: String?) -> URL? {
        let trimmed = userID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return nil }
        // The id is opaque, so everything but RFC 3986 unreserved characters
        // is encoded; URLQueryItem would leave "+" and "/" as they are.
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        return URL(string: base + "?ref=" + encoded)
    }

    static func shareItems(forUserID userID: String?) -> [Any]? {
        guard let url = url(forUserID: userID) else { return nil }
        return [message, url]
    }
}

/// Adding a friend needs only the other member's invite code; a circle is
/// optional and only groups friends for inviting together.
enum NativeNetworkFriendPolicy {
    static func canAddFriend(relationship: String?) -> Bool {
        !["connected", "invite_sent", "invite_received"].contains(relationship ?? "")
    }

    static func addFriendTitle(relationship: String?) -> String {
        switch relationship {
        case "connected": return "Connected"
        case "invite_sent": return "Request sent"
        case "invite_received": return "Invited you · see Invitations"
        default: return "Add friend"
        }
    }

    /// A pasted account ID, or nil when it is empty, malformed or the caller's own.
    static func cleanID(_ raw: String, ownID: String?) -> String? {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil else { return nil }
        guard id != ownID?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return id
    }

    /// What was typed in the add field: a code in any letter case, or an
    /// account ID shared from an older version of the app.
    static func target(_ raw: String, ownCode: String?, ownID: String?) -> NativeFriendTarget? {
        if NativePendingInviteCode.isValid(raw) {
            let code = NativePendingInviteCode.normalized(raw)
            return code == ownCode?.uppercased() ? nil : .code(code)
        }
        guard let id = cleanID(raw, ownID: ownID), id.count > NativePendingInviteCode.length else { return nil }
        return .account(id)
    }

    /// What to say once the server has answered a request.
    static func sentMessage(for invitation: NativeSocialInvitation) -> String {
        switch invitation.status {
        case "accepted": return "You're already connected with \(invitation.personName)."
        case "declined": return "\(invitation.personName) declined your earlier request, so a new one wasn't sent. They can still add you."
        default: return "Friend request sent to \(invitation.personName)."
        }
    }

    static func failureMessage(_ error: Error) -> String {
        guard case let BytspotAPIClient.APIError.server(_, body) = error else { return "Couldn't reach Bytspot. Try again." }
        if body.contains("NOT_FOUND") || body.localizedCaseInsensitiveContains("not found") {
            return "No Bytspot member has that code. Check it and try again."
        }
        let said = NativePlanDemandFailure.serverMessage(in: body)
        return said.isEmpty ? "The friend request couldn't be sent. Try again." : said
    }
}

/// Sharing a member's own invite code from `auth.invite`. The user-id link
/// stays the fallback so sharing works while the server lacks invite codes.
enum NativeInviteShare {
    static func message(code: String) -> String {
        "Join me on Bytspot. My invite code is \(code)."
    }

    static func shareItems(for invite: NativeInvite) -> [Any] {
        guard let url = URL(string: invite.link) else { return [message(code: invite.code)] }
        return [message(code: invite.code), url]
    }

    static func codeLine(for invite: NativeInvite) -> String {
        invite.referralCount > 0 ? "Your invite code: \(invite.code) · \(invite.referralCount) joined" : "Your invite code: \(invite.code)"
    }

    /// What the member earns, or nil when the server does not pay for referrals.
    static func rewardLine(for invite: NativeInvite) -> String? {
        guard let points = invite.pointsPerReferral, points > 0 else { return nil }
        return "Earn \(points) points when a friend joins with your link or code and confirms their email."
    }

    static func resolveShareItems(loaded: NativeInvite?, userID: String?, fetch: () async throws -> NativeInvite) async -> [Any]? {
        if let loaded { return shareItems(for: loaded) }
        if let fetched = try? await fetch() { return shareItems(for: fetched) }
        return NativeFriendInviteLink.shareItems(forUserID: userID)
    }
}

/// What Network says after looking through contacts.
enum NativeContactSyncNotice: Equatable {
    case accessOff, failed, nobodyFound

    static func notice(phase: BytspotContactSyncStore.SyncPhase, matches: Int) -> NativeContactSyncNotice? {
        switch phase {
        case .denied: return .accessOff
        case .failed: return .failed
        case .done: return matches == 0 ? .nobodyFound : nil
        case .idle, .requesting, .syncing: return nil
        }
    }

    var message: String {
        switch self {
        case .accessOff: return "Contacts access is off. Turn it on in Settings to find friends."
        case .failed: return "Couldn't check your contacts. Try again in a little while."
        case .nobodyFound: return "No matches yet. Someone shows up here when you both have each other's email saved and have both checked contacts. Adding them by code is faster."
        }
    }
}

/// The "Find friends on Bytspot" card on Home.
enum NativeHomeFindFriendsCard {
    static let dismissedKey = "bytspot_native_home_find_friends_dismissed"
    static let title = "Find friends on Bytspot"
    static let body = "See which of your contacts are already here. Your contacts stay on your phone. Only scrambled codes are sent to match them."

    /// Members only, and only while iOS has not been asked about Contacts.
    static func isVisible(isAuthenticated: Bool, isGuest: Bool, contactsStatus: CNAuthorizationStatus, dismissed: Bool) -> Bool {
        isAuthenticated && !isGuest && contactsStatus == .notDetermined && !dismissed
    }

    static func matchedLabel(count: Int) -> String {
        count == 1 ? "1 of your contacts is on Bytspot" : "\(count) of your contacts are on Bytspot"
    }
}

/// Reads device contacts (permission-gated), hashes them with the shared
/// `BytspotContactHasher` contract, syncs the salted hashes via
/// `social.syncCloudContact`, and publishes ranked `social.suggestions`.
/// Raw contacts never leave the device — only salted SHA-256 hashes are sent.
@MainActor
final class BytspotContactSyncStore: ObservableObject {
    enum SyncPhase: Equatable { case idle, requesting, syncing, done, denied, failed }

    #if DEBUG
    static let previewSuggestionsEnvironmentKey = "BYT_NATIVE_CONTACT_PREVIEW"
    static let previewSuggestions: [NativeFriendSuggestion] = ranked([
        NativeFriendSuggestion(userId: "preview-incoming", name: "Kofi Mensah", relationshipStatus: "invite_received", circleIDs: []),
        NativeFriendSuggestion(userId: "preview-connected", name: "Nia Parker", relationshipStatus: "connected", circleIDs: ["starter-weekend"]),
        NativeFriendSuggestion(userId: "preview-suggested", name: "Ama at Akwaaba", relationshipStatus: "suggested", circleIDs: [])
    ])
    #endif

    @Published private(set) var suggestions: [NativeFriendSuggestion] = []
    @Published private(set) var phase: SyncPhase = .idle
    @Published private(set) var lastSummary: String?

    /// Load ranked suggestions for the signed-in user. Fails safe to empty.
    func refresh(sessionStore: BytspotSessionStore) async {
        guard NativeMigrationConfig.isNativeRootEnabled else {
            suggestions = []
            return
        }
        #if DEBUG
        if Self.previewSuggestionsRequested {
            suggestions = Self.previewSuggestions
            phase = .done
            lastSummary = "Preview contact graph · 3 suggestions"
            return
        }
        #endif
        guard sessionStore.isAuthenticated else {
            suggestions = []
            return
        }
        let client = BytspotAPIClient(tokenProvider: { sessionStore.canAttachBearerToken ? sessionStore.token : nil })
        do {
            let payload = try await client.json(path: "/trpc/social.suggestions")
            suggestions = Self.ranked((Self.findArray(named: "items", in: payload) ?? []).compactMap(Self.suggestion(from:)))
        } catch {
            suggestions = []
        }
    }

    /// Request Contacts access, hash the address book, sync, then refresh.
    func syncDeviceContacts(sessionStore: BytspotSessionStore) async {
        guard sessionStore.isAuthenticated else { phase = .failed; return }
        #if DEBUG
        if Self.previewSuggestionsRequested { await refresh(sessionStore: sessionStore); return }
        #endif
        let store = CNContactStore()
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .denied, .restricted:
            phase = .denied
            return
        case .notDetermined:
            phase = .requesting
            let granted = await Self.requestAccess(store)
            guard granted else { phase = .denied; return }
        default:
            break
        }

        phase = .syncing
        let hashes = await Task.detached(priority: .userInitiated) { Self.collectHashes() }.value
        let client = BytspotAPIClient(tokenProvider: { sessionStore.canAttachBearerToken ? sessionStore.token : nil })
        let body = try? JSONSerialization.data(withJSONObject: ["source": "apple", "hashes": hashes])
        do {
            let payload = try await client.json(path: "/trpc/social.syncCloudContact", method: "POST", body: body)
            let matched = Self.findInt(named: "matched", in: payload) ?? 0
            let mutual = Self.findInt(named: "mutual", in: payload) ?? 0
            lastSummary = "Scanned \(hashes.count) · matched \(matched) · \(mutual) mutual"
            phase = .done
            await refresh(sessionStore: sessionStore)
        } catch {
            phase = .failed
        }
    }

    // MARK: - Contacts → hashes (runs off the main actor)

    private nonisolated static func collectHashes() -> [String] {
        let store = CNContactStore()
        let keys = [CNContactEmailAddressesKey, CNContactPhoneNumbersKey] as [CNKeyDescriptor]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var hashes = Set<String>()
        do {
            try store.enumerateContacts(with: request) { contact, _ in
                for email in contact.emailAddresses {
                    if let h = BytspotContactHasher.hashEmail(email.value as String) { hashes.insert(h) }
                }
                for phone in contact.phoneNumbers {
                    if let h = BytspotContactHasher.hashPhone(phone.value.stringValue) { hashes.insert(h) }
                }
            }
        } catch {
            // Best-effort: sync whatever was collected before the failure.
        }
        return Array(hashes)
    }

    private nonisolated static func requestAccess(_ store: CNContactStore) async -> Bool {
        await withCheckedContinuation { continuation in
            store.requestAccess(for: .contacts) { granted, _ in continuation.resume(returning: granted) }
        }
    }

    // MARK: - tRPC envelope parsing (tolerates plain + superjson shapes)

    static func suggestion(from value: Any) -> NativeFriendSuggestion? {
        guard let item = value as? [String: Any], let userId = item["userId"] as? String else { return nil }
        return NativeFriendSuggestion(
            userId: userId,
            name: (item["name"] as? String) ?? "Bytspot member",
            relationshipStatus: ["connected", "invite_sent", "invite_received"].contains(item["relationshipStatus"] as? String ?? "") ? item["relationshipStatus"] as! String : "suggested",
            circleIDs: (item["circleIds"] as? [Any] ?? []).map(String.init(describing:))
        )
    }

    nonisolated static func ranked(_ suggestions: [NativeFriendSuggestion]) -> [NativeFriendSuggestion] {
        suggestions.sorted { lhs, rhs in
            let priority = ["invite_received": 0, "connected": 1, "suggested": 2, "invite_sent": 3]
            if priority[lhs.relationshipStatus] != priority[rhs.relationshipStatus] { return priority[lhs.relationshipStatus, default: 2] < priority[rhs.relationshipStatus, default: 2] }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    #if DEBUG
    static var previewSuggestionsRequested: Bool {
        let raw = ProcessInfo.processInfo.environment[previewSuggestionsEnvironmentKey]?.lowercased()
        return raw == "1" || raw == "true" || raw == "suggestions"
    }
    #endif

    static func findArray(named name: String, in value: Any) -> [Any]? {
        guard let dict = value as? [String: Any] else { return value as? [Any] }
        if let array = dict[name] as? [Any] { return array }
        for child in dict.values { if let found = findArray(named: name, in: child) { return found } }
        return nil
    }

    static func findInt(named name: String, in value: Any) -> Int? {
        guard let dict = value as? [String: Any] else { return nil }
        if let number = dict[name] as? NSNumber { return number.intValue }
        for child in dict.values { if let found = findInt(named: name, in: child) { return found } }
        return nil
    }
}
