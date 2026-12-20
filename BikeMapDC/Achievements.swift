import SwiftUI
import Supabase

// MARK: - my_stats()

struct MyStats: Decodable {
    var total_km: Double = 0
    var total_rides: Int = 0
    var longest_km: Double = 0
    var month_km: Double = 0
    var month_rides: Int = 0
    var month_minutes: Int = 0
    var month_longest_km: Double = 0
    var month_active_days: Int = 0
    var points_added: Int = 0
    var checks_done: Int = 0
    var issues_reported: Int = 0
    var favorites: Int = 0
    var group_rides_joined: Int = 0
    var friends: Int = 0
    var weeks_streak: Int = 0
}

enum StatsAPI {
    struct Args: Encodable { let p_year: Int?; let p_month: Int? }

    /// my_stats(p_year, p_month) — nil = current month.
    static func myStats(year: Int? = nil, month: Int? = nil) async throws -> MyStats {
        let rows: [MyStats] = try await supabase
            .rpc("my_stats", params: Args(p_year: year, p_month: month)).execute().value
        return rows.first ?? MyStats()
    }
}

extension FriendAPI {
    /// "Este mês" km ranking — same columns as ride_ranking.
    static func rankingMonth(_ scope: String) async throws -> [RankRow] {
        try await supabase.rpc("ride_ranking_month", params: Rank(p_scope: scope)).execute().value
    }
}

/// "Este mês" / "Este ano" choice for the km ranking.
enum RankPeriod: CaseIterable, Identifiable {
    case month, year
    var rawValue: String {
        switch self {
        case .month: return L("This month", "Este mes")
        case .year: return L("This year", "Este año")
        }
    }
    var id: String { rawValue
}
}

// MARK: - Badges

struct Badge: Identifiable {
    let title: String
    let emoji: String
    let value: Double
    let goal: Double
    var id: String { title }
    var achieved: Bool { value >= goal }
    var progressText: String {
        let v = min(value, goal)
        let fmt: (Double) -> String = { $0.rounded() == $0 ? String(Int($0)) : String(format: "%.1f", $0) }
        return L("\(fmt(v)) of \(fmt(goal))", "\(fmt(v)) de \(fmt(goal))")
    }

    static func all(_ s: MyStats) -> [Badge] {
        [
            Badge(title: L("First ride", "Primer paseo"), emoji: "🚲", value: Double(s.total_rides), goal: 1),
            Badge(title: L("10 rides", "10 paseos"), emoji: "🔟", value: Double(s.total_rides), goal: 10),
            Badge(title: "100 mi", emoji: "💯", value: s.total_km * milesPerKm, goal: 100),
            Badge(title: "500 mi", emoji: "🏅", value: s.total_km * milesPerKm, goal: 500),
            Badge(title: L("Long ride", "Paseo largo"), emoji: "🛣️", value: s.longest_km * milesPerKm, goal: 20),
            Badge(title: L("4 weeks in a row", "4 semanas seguidas"), emoji: "🔥", value: Double(s.weeks_streak), goal: 4),
            Badge(title: L("Contributor", "Colaborador"), emoji: "📍", value: Double(s.points_added), goal: 1),
            Badge(title: L("Mapper", "Mapeador"), emoji: "🗺️", value: Double(s.points_added), goal: 10),
            Badge(title: L("Reviewer", "Evaluador"), emoji: "✅", value: Double(s.checks_done), goal: 5),
            Badge(title: L("Bike lane watcher", "Ojo en la ciclovía"), emoji: "👀", value: Double(s.issues_reported), goal: 3),
            Badge(title: L("Group rider", "En grupo"), emoji: "👥", value: Double(s.group_rides_joined), goal: 1),
            Badge(title: L("Crew formed", "Equipo formado"), emoji: "🤝", value: Double(s.friends), goal: 5),
        ]
    }
}

// MARK: - Perfil → "Conquistas"

struct AchievementsSection: View {
    @State private var stats: MyStats?

    private let monthGoal: Double = 60

    var body: some View {
        Section {
            if let s = stats {
                challenge(s)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                    ForEach(Badge.all(s)) { badgeView($0) }
                }
                .padding(.vertical, 6)
            } else {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        } header: {
            Text(L("Badges", "Insignias"))
        }
        .task { await load() }
    }

    private func challenge(_ s: MyStats) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("Monthly challenge: 60 mi", "Reto del mes: 60 mi")).font(.subheadline.weight(.semibold))
                Spacer()
                if s.month_km * milesPerKm >= monthGoal { Text("🎉") }
            }
            ProgressView(value: min(s.month_km * milesPerKm / monthGoal, 1))
                .tint(.green)
            Text(L("\(km(s.month_km * milesPerKm)) of 60 mi", "\(km(s.month_km * milesPerKm)) de 60 mi"))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 4)
    }

    private func km(_ v: Double) -> String {
        String(format: "%.1f", v)
    }

    private func badgeView(_ b: Badge) -> some View {
        VStack(spacing: 4) {
            Text(b.emoji)
                .font(.system(size: 30))
                .grayscale(b.achieved ? 0 : 1)
                .opacity(b.achieved ? 1 : 0.4)
                .frame(width: 54, height: 54)
                .background(Circle().fill(b.achieved ? Color.green.opacity(0.18) : Color(.systemGray5)))
            Text(b.title)
                .font(.caption2.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .foregroundStyle(b.achieved ? Color(.label) : Color(.secondaryLabel))
            if !b.achieved {
                Text(b.progressText)
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        if let s = try? await StatsAPI.myStats() { stats = s }
        else if stats == nil { stats = MyStats() }
    }
}

// MARK: - Perfil → "Mapa escuro à noite"

let nightMapKey = "nightMapEnabled"

struct NightMapToggle: View {
    @AppStorage(nightMapKey) private var enabled = true
    var body: some View {
        Toggle(isOn: $enabled) {
            Label(L("Dark map at night", "Mapa oscuro de noche"), systemImage: "moon.fill")
        }
    }
}

// MARK: - Share sheet helper

/// Presents UIActivityViewController for a rendered image.
struct ShareImageSheet: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct SharedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// Renders a SwiftUI view at an exact pixel size (scale 1).
@MainActor
func renderImage<V: View>(_ view: V, width: CGFloat, height: CGFloat) -> UIImage? {
    let r = ImageRenderer(content: view.frame(width: width, height: height))
    r.scale = 1
    r.proposedSize = .init(width: width, height: height)
    return r.uiImage
}
