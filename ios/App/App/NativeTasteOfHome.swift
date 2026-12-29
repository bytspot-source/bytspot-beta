import SwiftUI
import UIKit

/// One cultural food seller, as `food.list` sends it. The phone number is not
/// here: `food.callToOrder` sends it for one tap on Call to order.
struct NativeFoodSeller: Decodable, Equatable, Identifiable {
    struct Culture: Decodable, Equatable, Hashable {
        let id: String
        let name: String
    }

    struct Item: Decodable, Equatable {
        let name: String
        let priceCents: Int?
    }

    let id: String
    let name: String
    let culture: Culture
    let items: [Item]
    let orderDays: [Int]
    let noticeHours: Int
    let area: String
    let photoUrl: String?
    /// Georgia's wording for food made in a home kitchen. Nil for a licensed kitchen.
    let notice: String?
}

enum NativeFoodCallSurface: String {
    case home, discover, search
}

/// Taste of home: guests call the seller, then pay and pick up in person.
enum NativeTasteOfHome {
    static let title = "Taste of home"
    static let subtitle = "Call to order. Pay and pick up in person."
    static let paymentLine = "You order from and pay the seller. Bytspot takes no payment."
    static let callTitle = "Call to order"
    static let rails: Set<String> = ["eat_drink", "services"]
    static let homeLimit = 8

    /// Words that say a guest wants food, not which food.
    private static let fillerWords: Set<String> = [
        "a", "an", "and", "around", "atlanta", "buy", "cook", "cuisine", "dish", "dishes", "eat", "find", "food", "foods", "for", "from", "get",
        "i", "in", "me", "my", "near", "nearby", "of", "order", "restaurant", "restaurants", "some", "the", "to", "want", "where", "with",
    ]

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Sellers whose culture, name or foods start with every word that names something.
    static func matches(_ query: String, in sellers: [NativeFoodSeller]) -> [NativeFoodSeller] {
        let typed = words(query)
        let phrase = typed.joined(separator: " ")
        if phrase == "taste of home" || phrase == "cultural food" { return sellers }
        let wanted = typed.filter { !fillerWords.contains($0) }
        guard wanted.contains(where: { $0.count >= 3 }) else { return [] }
        return sellers.filter { seller in
            let known = words(([seller.culture.name, seller.name] + seller.items.map(\.name)).joined(separator: " "))
            return wanted.allSatisfy { word in known.contains { $0.hasPrefix(word) } }
        }
    }

    /// Cultures with a seller, by name.
    static func cultures(in sellers: [NativeFoodSeller]) -> [NativeFoodSeller.Culture] {
        Array(Set(sellers.map(\.culture))).sorted { $0.name < $1.name }
    }

    static func showsInDiscover(rail: String?, focus: NativeDiscoverTypeFocus?, sellers: [NativeFoodSeller]) -> Bool {
        guard let rail, rails.contains(rail), focus != .coffee else { return false }
        return !sellers.isEmpty
    }

    static func price(_ item: NativeFoodSeller.Item) -> String? {
        guard let cents = item.priceCents else { return nil }
        let amount = cents % 100 == 0 ? "\(cents / 100)" : String(format: "%d.%02d", cents / 100, cents % 100)
        return "from $\(amount)"
    }

    /// ISO weekdays: 1 is Monday.
    static func orderDays(_ days: [Int]) -> String {
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let valid = Array(Set(days)).sorted().filter { (1...7).contains($0) }
        return valid.count == 7 ? "Every day" : valid.map { names[$0 - 1] }.joined(separator: ", ")
    }

    static func noticeNeeded(hours: Int) -> String {
        if hours <= 0 { return "No notice needed" }
        if hours >= 48, hours % 24 == 0 { return "\(hours / 24) days ahead" }
        return hours == 1 ? "1 hour ahead" : "\(hours) hours ahead"
    }

    static func dialURL(_ phone: String) -> URL? {
        let number = phone.filter { $0.isASCII && ($0.isNumber || $0 == "+") }
        return number.isEmpty ? nil : URL(string: "tel:\(number)")
    }

    /// "+14045550142" reads as "(404) 555-0142". Other numbers read as sent.
    static func readablePhone(_ phone: String) -> String {
        let digits = phone.filter { $0.isASCII && $0.isNumber }
        guard digits.count == 11, digits.hasPrefix("1") else { return phone }
        let local = Array(digits.dropFirst())
        return "(\(String(local[0..<3]))) \(String(local[3..<6]))-\(String(local[6..<10]))"
    }
}

struct NativeFoodAPI {
    static let listPath = "/trpc/food.list"
    static let callPath = "/trpc/food.callToOrder"
    let client: BytspotAPIClient

    static func callInput(sellerID: String, surface: NativeFoodCallSurface) -> [String: Any] {
        ["listingId": sellerID, "surface": surface.rawValue]
    }

    func sellers() async throws -> [NativeFoodSeller] {
        struct Reply: Decodable { let listings: [NativeFoodSeller] }
        return try await client.trpcDecode(Reply.self, path: Self.listPath).listings
    }

    /// A mutation: the server counts every tap.
    func phone(sellerID: String, surface: NativeFoodCallSurface) async throws -> String {
        struct Reply: Decodable { let phone: String }
        return try await client.trpcDecode(Reply.self, path: Self.callPath, method: "POST",
                                           input: Self.callInput(sellerID: sellerID, surface: surface)).phone
    }
}

@MainActor
final class NativeFoodStore: ObservableObject {
    static let shared = NativeFoodStore()
    static let freshness: TimeInterval = 5 * 60
    @Published private(set) var sellers: [NativeFoodSeller] = []
    private var loadedAt: Date?
    private var isLoading = false

    /// A failed load keeps the last list, so a dropped connection does not empty the row.
    func refresh(now: Date = Date()) async {
        if let loadedAt, now.timeIntervalSince(loadedAt) < Self.freshness { return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        guard let loaded = try? await NativeFoodAPI(client: BytspotAPIClient()).sellers() else { return }
        sellers = loaded
        loadedAt = now
    }
}

private struct NativeFoodPhoto: View {
    let url: String?

    var body: some View {
        ZStack {
            LinearGradient(colors: [NativeTheme.orange.opacity(0.34), NativeTheme.purple.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let url = url.flatMap(URL.init(string:)) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
                }
            } else {
                Image(systemName: "fork.knife").font(.title2).foregroundColor(.white.opacity(0.7))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Home's row. Shows nothing until a seller is live.
struct NativeTasteOfHomeHomeSection: View {
    @ObservedObject private var store = NativeFoodStore.shared
    @State private var selected: NativeFoodSeller?

    var body: some View {
        if !store.sellers.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(NativeTasteOfHome.title).font(.system(size: 21, weight: .black)).foregroundColor(NativeTheme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(NativeTasteOfHome.subtitle).font(.system(size: 13.5, weight: .semibold)).foregroundColor(NativeTheme.textSecondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(store.sellers.prefix(NativeTasteOfHome.homeLimit)) { seller in
                            Button { nativeImpactLight(); selected = seller } label: { card(seller) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(seller.name), \(seller.culture.name) food, \(seller.area)")
                                .accessibilityIdentifier("native-home-food-\(seller.id)")
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("native-home-taste-of-home")
            .sheet(item: $selected) { NativeFoodSellerSheet(seller: $0, surface: .home) }
        }
    }

    private func card(_ seller: NativeFoodSeller) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            NativeFoodPhoto(url: seller.photoUrl)
                .frame(width: 172, height: 128)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(NativePolish.softBorder, lineWidth: 1))
            Text(seller.name).font(.system(size: 14, weight: .black)).foregroundColor(NativeTheme.textPrimary).lineLimit(1)
            Text("\(seller.culture.name) · \(seller.area)")
                .font(.system(size: 11, weight: .bold)).foregroundColor(NativeTheme.textSecondary).lineLimit(1)
        }
        .frame(width: 172, alignment: .leading)
    }
}

/// Discover's list under Eat & Drink and Services, with a culture filter.
struct NativeTasteOfHomeDiscoverSection: View {
    let sellers: [NativeFoodSeller]
    let opened: () -> Void
    @State private var cultureID: String?
    @State private var selected: NativeFoodSeller?

    private var shown: [NativeFoodSeller] {
        let filtered = sellers.filter { $0.culture.id == cultureID }
        return filtered.isEmpty ? sellers : filtered
    }

    var body: some View {
        let cultures = NativeTasteOfHome.cultures(in: sellers)
        VStack(alignment: .leading, spacing: 10) {
            Text(NativeTasteOfHome.title).font(.headline).foregroundColor(.white).accessibilityAddTraits(.isHeader)
            Text(NativeTasteOfHome.subtitle).font(.subheadline).foregroundColor(.white.opacity(0.75))
            if cultures.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("All", id: nil)
                        ForEach(cultures, id: \.id) { chip($0.name, id: $0.id) }
                    }
                }
            }
            ForEach(shown) { seller in
                NativeFoodSellerRow(seller: seller) { opened(); selected = seller }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-discover-taste-of-home")
        .sheet(item: $selected) { NativeFoodSellerSheet(seller: $0, surface: .discover) }
    }

    private func chip(_ title: String, id: String?) -> some View {
        let active = cultureID == id
        return Button { nativeImpactLight(); cultureID = id } label: {
            Text(title).font(.subheadline.weight(.semibold))
                .foregroundColor(active ? .black : .white)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(active ? Color.white : Color.white.opacity(0.10))
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .accessibilityIdentifier("native-food-culture-\(id ?? "all")")
    }
}

/// Matching sellers above the places in search.
struct NativeTasteOfHomeSearchSection: View {
    let sellers: [NativeFoodSeller]
    @State private var selected: NativeFoodSeller?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(NativeTasteOfHome.title.uppercased())
                .font(.system(size: 10.5, weight: .black)).foregroundColor(NativeTheme.textTertiary)
            ForEach(sellers) { seller in
                NativeFoodSellerRow(seller: seller) { selected = seller }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-search-taste-of-home")
        .sheet(item: $selected) { NativeFoodSellerSheet(seller: $0, surface: .search) }
    }
}

private struct NativeFoodSellerRow: View {
    let seller: NativeFoodSeller
    let open: () -> Void

    var body: some View {
        Button { nativeImpactLight(); open() } label: {
            HStack(spacing: 12) {
                NativeFoodPhoto(url: seller.photoUrl)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(seller.name).font(.subheadline.weight(.semibold)).foregroundColor(NativeTheme.textPrimary).lineLimit(2)
                    Text("\(seller.culture.name) · \(seller.area)").font(.caption).foregroundColor(NativeTheme.textSecondary).lineLimit(1)
                    Text(seller.items.map(\.name).joined(separator: ", ")).font(.caption).foregroundColor(NativeTheme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundColor(NativeTheme.textTertiary)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("native-food-seller-\(seller.id)")
    }
}

struct NativeFoodSellerSheet: View {
    let seller: NativeFoodSeller
    let surface: NativeFoodCallSurface
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var phone: String?
    @State private var isCalling = false
    @State private var message: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    NativeFoodPhoto(url: seller.photoUrl)
                        .frame(maxWidth: .infinity).frame(height: 200)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(seller.name).font(.title2.bold()).foregroundColor(NativeTheme.textPrimary).accessibilityAddTraits(.isHeader)
                        Text("\(seller.culture.name) · \(seller.area)").font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                    }
                    foods
                    VStack(alignment: .leading, spacing: 8) {
                        fact("calendar", "Orders: \(NativeTasteOfHome.orderDays(seller.orderDays))")
                        fact("clock", NativeTasteOfHome.noticeNeeded(hours: seller.noticeHours))
                        fact("dollarsign.circle", NativeTasteOfHome.paymentLine)
                    }
                    callButton
                    if let notice = seller.notice {
                        Text(notice).font(.footnote).foregroundColor(NativeTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("native-food-home-kitchen-notice")
                    }
                }
                .padding(20)
            }
            .background(NativeDeepSpaceGround())
            .navigationTitle(NativeTasteOfHome.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.frame(minWidth: 44, minHeight: 44)
                }
            }
        }
        .navigationViewStyle(.stack)
        .accessibilityIdentifier("native-food-seller-sheet")
    }

    private var foods: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(seller.items.enumerated()), id: \.offset) { entry in
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.element.name).font(.body).foregroundColor(NativeTheme.textPrimary)
                    Spacer(minLength: 12)
                    if let price = NativeTasteOfHome.price(entry.element) {
                        Text(price).font(.subheadline).foregroundColor(NativeTheme.textSecondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(16)
        .background(NativePolish.glassSurface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func fact(_ icon: String, _ text: String) -> some View {
        Label(text, systemImage: icon).font(.subheadline).foregroundColor(NativeTheme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var callButton: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                nativeImpactLight()
                Task { await call() }
            } label: {
                Label(isCalling ? "Getting the number…" : NativeTasteOfHome.callTitle, systemImage: "phone.fill")
                    .font(.headline).foregroundColor(.black)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(NativeTheme.emerald)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(isCalling)
            .accessibilityIdentifier("native-food-call")
            if let phone {
                Text(NativeTasteOfHome.readablePhone(phone)).font(.headline).foregroundColor(NativeTheme.textPrimary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("native-food-phone")
            }
            if let message {
                Text(message).font(.subheadline).foregroundColor(NativeTheme.orange)
                    .accessibilityIdentifier("native-food-call-message")
            }
        }
    }

    @MainActor private func call() async {
        guard !isCalling else { return }
        isCalling = true
        message = nil
        defer { isCalling = false }
        do {
            let number = try await NativeFoodAPI(client: BytspotAPIClient()).phone(sellerID: seller.id, surface: surface)
            phone = number
            guard let url = NativeTasteOfHome.dialURL(number) else { return }
            openURL(url) { accepted in
                if !accepted { message = "This device can't make calls. Use the number above." }
            }
        } catch {
            message = "Couldn't get the number. The seller may have stopped taking orders. Try again."
        }
    }
}
