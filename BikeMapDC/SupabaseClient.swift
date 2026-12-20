import Foundation
import Supabase

// MARK: - Shared client

// Shared BikeMap database (SP, SJC and DC). The x-app-city header makes the
// database return only SP's map points, lanes and notifications (the server
// also defaults to "sp").
let appCity = "dc"

let supabase: SupabaseClient = {
    let urlString = "https://dcxnctllnmhxferekyfg.supabase.co"
    let anonKey   = "sb_publishable_6KGYhPCwYUrqtm76iKrZwg_KQi0SwGi"
    return SupabaseClient(
        supabaseURL: URL(string: urlString)!,
        supabaseKey: anonKey,
        options: SupabaseClientOptions(
            global: SupabaseClientOptions.GlobalOptions(headers: ["x-app-city": appCity])
        )
    )
}()

// Google sign-in opens Google's page in a secure browser sheet and comes back
// to the app at this address. It must be in Supabase → Authentication →
// URL Configuration → Redirect URLs.
let oauthRedirectURL = URL(string: "bikemapdc://login-callback")!

// Turn on once the Google provider is enabled in Supabase (bikemap-sp).
// While false the "Continuar com Google" button is hidden.
let googleSignInEnabled = true

// Turn on after adding the "Sign in with Apple" capability to the SP target
// (Xcode → Signing & Capabilities; it also adds com.apple.developer.applesignin
// to BikeMapDC.entitlements) and listing the bundle id in Supabase → Auth →
// Apple → Client IDs. While false the Apple button is hidden.
let appleSignInEnabled = true

// MARK: - Database row types

struct ProfileRow: Codable {
    let id: UUID
    var username: String
    var avatar: String
    /// Uploaded profile photo (`profile-photos` bucket); nil = use `avatar`.
    var avatarUrl: String?
    var contributionCount: Int
    var isPremium: Bool
    /// Admin or moderator: same powers, but only the admin chooses moderators.
    var isAdmin: Bool
    var isOwner: Bool = false
    var isBlocked: Bool
    /// Why an admin banned this account (shown to the person).
    var blockedReason: String?
    /// True for Google/Apple accounts until the one-time username screen is done.
    var needsSetup: Bool = false
    /// Privacy: not found in search or suggestions.
    var hideFromSearch: Bool = false
    /// Privacy: nobody ever sees my rides, km or activity.
    var ridesPrivate: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, username, avatar
        case avatarUrl         = "avatar_url"
        case blockedReason     = "blocked_reason"
        case needsSetup        = "needs_setup"
        case hideFromSearch    = "hide_from_search"
        case ridesPrivate      = "rides_private"
        case contributionCount = "contribution_count"
        case isPremium = "is_premium"
        case isAdmin   = "is_admin"
        case isOwner   = "is_owner"
        case isBlocked = "is_blocked"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id                 = try c.decode(UUID.self,   forKey: .id)
        username           = try c.decode(String.self, forKey: .username)
        avatar             = try c.decode(String.self, forKey: .avatar)
        contributionCount  = try c.decode(Int.self,    forKey: .contributionCount)
        isPremium          = try c.decode(Bool.self,   forKey: .isPremium)
        isAdmin            = try c.decode(Bool.self,   forKey: .isAdmin)
        isOwner            = (try? c.decode(Bool.self, forKey: .isOwner)) ?? false
        // Tolerate older rows that don't yet have `is_blocked` (e.g. before migration).
        isBlocked          = (try? c.decode(Bool.self, forKey: .isBlocked)) ?? false
        avatarUrl          = try? c.decodeIfPresent(String.self, forKey: .avatarUrl)
        blockedReason      = try? c.decodeIfPresent(String.self, forKey: .blockedReason)
        needsSetup         = (try? c.decode(Bool.self, forKey: .needsSetup)) ?? false
        hideFromSearch     = (try? c.decode(Bool.self, forKey: .hideFromSearch)) ?? false
        ridesPrivate       = (try? c.decode(Bool.self, forKey: .ridesPrivate)) ?? false
    }
}

struct BikeRow: Codable, Identifiable, Hashable {
    let id: UUID
    var userId: UUID
    var nickname: String
    var brand: String
    var color: String
    var aro: String
    var serialNumber: String
    var details: String
    var imageUrl: String?
    var createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case userId       = "user_id"
        case nickname, brand, color, aro, details
        case serialNumber = "serial_number"
        case imageUrl     = "image_url"
        case createdAt    = "created_at"
    }
}

struct POIRow: Codable, Identifiable {
    let id: String
    var type: String
    var lat: Double
    var lng: Double
    var title: String
    var description: String
    var authorUsername: String
    var authorId: UUID?
    var createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, type, lat, lng, title, description
        case authorUsername = "author_username"
        case authorId       = "author_id"
        case createdAt      = "created_at"
    }

    var asPOI: POI {
        POI(id: id, type: type, lat: lat, lng: lng,
            title: title, description: description,
            author: authorUsername, createdAt: createdAt, authorId: authorId)
    }
}
