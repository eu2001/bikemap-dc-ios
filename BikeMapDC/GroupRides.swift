import SwiftUI
import Supabase

// Amigos → Grupos de pedal: a small forum where people share group rides
// (place, days, time), like them, comment, ask to join and see who takes part.
// Backed by sql/22_community_features.sql. Everything can be reported.

// MARK: - Data

struct GroupRide: Decodable, Identifiable, Equatable {
    let id: UUID
    let author_id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    let is_mine: Bool
    let title: String
    let place: String
    let days: [String]?
    let time_of_day: String?
    let details: String?
    let created_at: Date
    var like_count: Int
    var liked_by_me: Bool
    var comment_count: Int
    var member_count: Int
    var my_status: String?          // owner | pending | accepted | nil
    var pending_count: Int?

    var name: String { is_mine ? L("You", "Tú") : (username ?? L("Rider", "Ciclista")) }
}

struct GroupRidePerson: Decodable, Identifiable, Equatable {
    let user_id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    var status: String              // owner | accepted | pending
    let is_me: Bool
    var is_friend: Bool
    var request_pending: Bool
    var id: UUID { user_id }
}

struct GroupRideComment: Decodable, Identifiable, Equatable {
    let id: UUID
    let author_id: UUID
    let username: String?
    let avatar: String?
    let avatar_url: String?
    let is_mine: Bool
    let body: String
    let created_at: Date
}

/// Reasons for report_content (labels from the spec).
enum ContentReportReason: String, CaseIterable, Identifiable {
    case harassment, inappropriate, spam, fake, other
    var id: String { rawValue }
    var label: String {
        switch self {
        case .harassment:    return L("Harassment or abuse", "Acoso u ofensa")
        case .inappropriate: return L("Inappropriate content", "Contenido inapropiado")
        case .spam:          return L("Spam or advertising", "Spam o publicidad")
        case .fake:          return L("False information", "Información falsa")
        case .other:         return L("Other reason", "Otro motivo")
        }
    }
}

enum GroupRideDays {
    static let all: [(code: String, label: String)] = [
        ("dom", L("Sun", "Dom")), ("seg", L("Mon", "Lun")), ("ter", L("Tue", "Mar")), ("qua", L("Wed", "Mié")),
        ("qui", L("Thu", "Jue")), ("sex", L("Fri", "Vie")), ("sab", L("Sat", "Sáb")),
    ]
    /// Week order, labels: ["Seg", "Qua", "Sex"]
    static func labels(_ codes: [String]?) -> [String] {
        let set = Set(codes ?? [])
        return all.filter { set.contains($0.code) }.map(\.label)
    }
}

enum GroupRideAPI {
    struct Feed: Encodable { let p_limit: Int; let p_before: Date? }
    struct Create: Encodable { let p_title: String; let p_place: String; let p_days: [String]; let p_time: String; let p_details: String }
    struct ID: Encodable { let p_id: UUID }
    struct Comment: Encodable { let p_id: UUID; let p_body: String }
    struct Answer: Encodable { let p_id: UUID; let p_user: UUID; let p_accept: Bool }
    struct Report: Encodable { let p_type: String; let p_id: UUID; let p_reason: String; let p_details: String }

    static func feed(limit: Int = 30, before: Date? = nil) async throws -> [GroupRide] {
        try await supabase.rpc("group_rides_feed", params: Feed(p_limit: limit, p_before: before)).execute().value
    }
    static func create(title: String, place: String, days: [String], time: String, details: String) async throws -> UUID {
        try await supabase.rpc("create_group_ride",
            params: Create(p_title: title, p_place: place, p_days: days, p_time: time, p_details: details)).execute().value
    }
    static func delete(_ id: UUID) async throws {
        try await supabase.rpc("delete_group_ride", params: ID(p_id: id)).execute()
    }
    static func toggleLike(_ id: UUID) async throws -> Bool {
        try await supabase.rpc("toggle_group_ride_like", params: ID(p_id: id)).execute().value
    }
    static func comments(_ id: UUID) async throws -> [GroupRideComment] {
        try await supabase.rpc("group_ride_comments_list", params: ID(p_id: id)).execute().value
    }
    static func addComment(_ id: UUID, body: String) async throws -> UUID {
        try await supabase.rpc("add_group_ride_comment", params: Comment(p_id: id, p_body: body)).execute().value
    }
    static func deleteComment(_ id: UUID) async throws {
        try await supabase.rpc("delete_group_ride_comment", params: ID(p_id: id)).execute()
    }
    static func requestJoin(_ id: UUID) async throws -> String {
        try await supabase.rpc("request_join_group_ride", params: ID(p_id: id)).execute().value
    }
    static func leave(_ id: UUID) async throws {
        try await supabase.rpc("leave_group_ride", params: ID(p_id: id)).execute()
    }
    static func answer(_ id: UUID, user: UUID, accept: Bool) async throws {
        try await supabase.rpc("answer_group_ride_member", params: Answer(p_id: id, p_user: user, p_accept: accept)).execute()
    }
    /// The creator or an admin takes someone out of the group.
    static func removeMember(_ id: UUID, user: UUID) async throws {
        struct Args: Encodable { let p_id, p_user: UUID }
        try await supabase.rpc("remove_group_ride_member", params: Args(p_id: id, p_user: user)).execute()
    }
    static func people(_ id: UUID) async throws -> [GroupRidePerson] {
        try await supabase.rpc("group_ride_people", params: ID(p_id: id)).execute().value
    }
    /// p_type: group_ride | group_ride_comment | road_issue
    static func report(type: String, id: UUID, reason: ContentReportReason, details: String) async throws {
        try await supabase.rpc("report_content",
            params: Report(p_type: type, p_id: id, p_reason: reason.rawValue, p_details: details)).execute()
    }
}

private func plural(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

// MARK: - Feed

struct GroupRidesView: View {
    @ObservedObject var appState: AppState
    @State private var rides: [GroupRide] = []
    @State private var loading = true
    @State private var canLoadMore = false
    @State private var loadingMore = false
    @State private var creating = false
    private let pageSize = 30

    var body: some View {
        List {
            introCard.groupRow()
            if loading && rides.isEmpty {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            } else if rides.isEmpty {
                Text(L("No group rides here yet. Be the first to share one!", "Aún no hay rodadas grupales por aquí. ¡Sé el primero en compartir una!"))
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).multilineTextAlignment(.center)
                    .groupRow()
            } else {
                ForEach($rides) { $ride in
                    ZStack {
                        NavigationLink {
                            GroupRideDetailView(initial: ride, isAdmin: appState.isAdmin,
                                                onUpdate: { updated in replace(updated) },
                                                onRemoved: { id in rides.removeAll { $0.id == id } })
                        } label: { EmptyView() }
                        .opacity(0)
                        GroupRideCard(ride: $ride, lineLimit: 3, isAdmin: appState.isAdmin,
                                      onRemoved: { rides.removeAll { $0.id == ride.id } },
                                      onBlocked: { Task { await load() } })
                    }
                    .groupRow()
                    .onAppear { if ride.id == rides.last?.id { Task { await loadMore() } } }
                }
                if loadingMore {
                    HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $creating) {
            NewGroupRideSheet { Task { await load() } }
        }
    }

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Know of a group ride?", "¿Conoces una rodada grupal?")).font(.headline)
            Text(L("Share the place, time and days of the week so other cyclists can find it.", "Cuenta el lugar, el horario y los días de la semana para que otros ciclistas la conozcan."))
                .font(.subheadline).foregroundStyle(.secondary)
            Button { creating = true } label: {
                Label(L("Share a group ride", "Compartir una rodada grupal"), systemImage: "plus")
                    .labelStyle(WhiteIconLabelStyle())
                    .fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(.green)
            .padding(.top, 4)
        }
        .padding(14)
        .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
    }

    private func replace(_ r: GroupRide) {
        if let i = rides.firstIndex(where: { $0.id == r.id }) { rides[i] = r }
    }

    private func load() async {
        if let f = try? await GroupRideAPI.feed(limit: pageSize) {
            rides = f
            canLoadMore = f.count >= pageSize
        }
        loading = false
    }

    private func loadMore() async {
        guard canLoadMore, !loadingMore, let last = rides.last else { return }
        loadingMore = true
        if let more = try? await GroupRideAPI.feed(limit: pageSize, before: last.created_at) {
            let known = Set(rides.map(\.id))
            rides += more.filter { !known.contains($0.id) }
            canLoadMore = more.count >= pageSize
        }
        loadingMore = false
    }
}

private extension View {
    func groupRow() -> some View {
        self.listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

// MARK: - Card

struct GroupRideCard: View {
    @Binding var ride: GroupRide
    var lineLimit: Int? = 3
    /// Admins can delete anyone's post (with confirmation).
    var isAdmin = false
    var onRemoved: () -> Void = {}
    var onBlocked: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProfileAvatarView(avatarUrl: ride.avatar_url, assetId: ride.avatar ?? "bobcat", size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(ride.name).fontWeight(.semibold)
                    Text(RideFormat.relative(ride.created_at)).font(.caption).foregroundStyle(Color(.secondaryLabel))
                }
                Spacer()
                GroupRideMenu(ride: ride, isAdmin: isAdmin, onRemoved: onRemoved, onBlocked: onBlocked)
            }
            Text(ride.title).font(.headline)
            Text("📍 \(ride.place)").font(.subheadline)
            let days = GroupRideDays.labels(ride.days)
            if !days.isEmpty || ride.time_of_day != nil {
                HStack(spacing: 6) {
                    if !days.isEmpty {
                        Text("🗓").font(.subheadline)
                        Text(days.joined(separator: " · "))
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.green.opacity(0.15), in: Capsule())
                    }
                    if let t = ride.time_of_day.map(clock12), !t.isEmpty {
                        Text("🕖 \(t)").font(.subheadline.weight(.semibold)).monospacedDigit()
                            .padding(.leading, days.isEmpty ? 0 : 6)
                    }
                }
            }
            if let d = ride.details, !d.isEmpty {
                Text(d).font(.subheadline).foregroundStyle(Color(.secondaryLabel)).lineLimit(lineLimit)
            }
            HStack(spacing: 14) {
                GroupRideLikeButton(ride: $ride)
                Label("\(ride.comment_count)", systemImage: "bubble.right")
                    .font(.subheadline).foregroundStyle(Color(.secondaryLabel))
                Label(plural(ride.member_count, L("rider", "participante"), L("riders", "participantes")), systemImage: "person.2")
                    .font(.subheadline).foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            GroupRideJoinButton(ride: $ride)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}

/// ♥ count, optimistic.
struct GroupRideLikeButton: View {
    @Binding var ride: GroupRide
    @State private var busy = false
    @State private var bounce = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 4) {
                Image(systemName: ride.liked_by_me ? "heart.fill" : "heart")
                    .foregroundStyle(ride.liked_by_me ? .red : .primary)
                    .scaleEffect(bounce ? 1.35 : 1)
                Text("\(ride.like_count)").monospacedDigit().foregroundStyle(Color(.secondaryLabel))
            }
            .font(.subheadline)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(ride.liked_by_me ? L("Unlike", "Quitar me gusta") : L("Like", "Me gusta"))
        .sensoryFeedback(.impact(weight: .light), trigger: ride.liked_by_me)
    }

    private func toggle() {
        guard !busy else { return }
        busy = true
        let wasLiked = ride.liked_by_me
        ride.liked_by_me.toggle()
        ride.like_count += wasLiked ? -1 : 1
        withAnimation(.spring(response: 0.25, dampingFraction: 0.45)) { bounce = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { withAnimation(.spring) { bounce = false } }
        let id = ride.id
        Task {
            do {
                let liked = try await GroupRideAPI.toggleLike(id)
                if liked != ride.liked_by_me {
                    ride.like_count += liked ? 1 : -1
                    ride.liked_by_me = liked
                }
            } catch {
                ride.liked_by_me = wasLiked
                ride.like_count += wasLiked ? 1 : -1
            }
            busy = false
        }
    }
}

/// "Quero participar" (joins right away) / "Participando ✓" / "Seu grupo".
struct GroupRideJoinButton: View {
    @Binding var ride: GroupRide
    @State private var busy = false
    @State private var confirmCancel = false
    @State private var confirmLeave = false
    @State private var error: String?

    var body: some View {
        Group {
            switch ride.my_status {
            case "owner":
                HStack(spacing: 8) {
                    Label(L("Your group", "Tu grupo"), systemImage: "star.fill").font(.subheadline.weight(.semibold))
                        .foregroundStyle(.green)
                    if let n = ride.pending_count, n > 0 {
                        Text(plural(n, L("request", "pedido"), L("requests", "pedidos")))
                            .font(.caption.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.orange, in: Capsule())
                    }
                    Spacer()
                }
            case "pending":
                Button(L("Request sent", "Solicitud enviada")) { confirmCancel = true }
                    .buttonStyle(.bordered).tint(.secondary)
            case "accepted":
                Button(L("Joined ✓", "Participando ✓")) { confirmLeave = true }
                    .buttonStyle(.bordered).tint(.green)
            default:
                Button(L("I want to join", "Quiero participar")) { join() }
                    .buttonStyle(.borderedProminent).tint(.green)
            }
        }
        .controlSize(.small)
        .buttonStyle(.borderless)
        .disabled(busy)
        .confirmationDialog(L("Cancel request?", "¿Cancelar solicitud?"), isPresented: $confirmCancel, titleVisibility: .visible) {
            Button(L("Cancel request", "Cancelar solicitud"), role: .destructive) { leave() }
            Button(L("Back", "Volver"), role: .cancel) {}
        }
        .confirmationDialog(L("Leave the group?", "¿Salir del grupo?"), isPresented: $confirmLeave, titleVisibility: .visible) {
            Button(L("Leave group", "Salir del grupo"), role: .destructive) { leave() }
            Button(L("Back", "Volver"), role: .cancel) {}
        }
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        }
    }

    private func join() {
        busy = true
        let id = ride.id
        Task {
            do {
                // No approval: whoever wants to join is in.
                let status = try await GroupRideAPI.requestJoin(id)
                if status == "accepted" && ride.my_status != "accepted" { ride.member_count += 1 }
                ride.my_status = status
            } catch { self.error = L("Couldn't join the group. Try again.", "No se pudo unir al grupo. Inténtalo de nuevo.") }
            busy = false
        }
    }

    private func leave() {
        busy = true
        let id = ride.id
        let wasAccepted = ride.my_status == "accepted"
        Task {
            do {
                try await GroupRideAPI.leave(id)
                ride.my_status = nil
                if wasAccepted { ride.member_count = max(1, ride.member_count - 1) }
            } catch { self.error = L("Something went wrong. Try again.", "Algo salió mal. Inténtalo de nuevo.") }
            busy = false
        }
    }
}

/// "…" on a post: Excluir (mine) or Denunciar publicação / usuário, Bloquear usuário.
struct GroupRideMenu: View {
    let ride: GroupRide
    var isAdmin = false
    var onRemoved: () -> Void = {}
    var onBlocked: () -> Void = {}
    @State private var confirmDelete = false
    @State private var reportingPost = false
    @State private var reportingUser = false
    @State private var confirmBlock = false
    @State private var done: String?

    var body: some View {
        Menu {
            if ride.is_mine || isAdmin {
                Button(L("Delete", "Eliminar"), systemImage: "trash", role: .destructive) { confirmDelete = true }
            }
            if !ride.is_mine {
                Button(L("Report post", "Denunciar publicación"), systemImage: "flag") { reportingPost = true }
                Button(L("Report user", "Denunciar usuario"), systemImage: "exclamationmark.bubble") { reportingUser = true }
                Button(L("Block user", "Bloquear usuario"), systemImage: "hand.raised", role: .destructive) { confirmBlock = true }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(L("More options", "Más opciones"))
        .confirmationDialog(ride.is_mine ? L("Delete this group ride?", "¿Eliminar esta rodada grupal?") : L("Delete post?", "¿Eliminar publicación?"),
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L("Delete", "Eliminar"), role: .destructive) {
                Task {
                    do { try await GroupRideAPI.delete(ride.id); onRemoved() }
                    catch { done = L("Couldn't delete. Try again.", "No se pudo eliminar. Inténtalo de nuevo.") }
                }
            }
        } message: {
            if !ride.is_mine { Text(L("You're deleting as an administrator.", "Estás eliminando como administrador.")) }
        }
        .sheet(isPresented: $reportingPost) {
            ContentReportSheet(type: "group_ride", id: ride.id, title: L("Report post", "Denunciar publicación")) { done = $0 }
        }
        .modifier(UserActionsSheets(userId: ride.author_id, username: ride.username ?? L("Rider", "Ciclista"),
                                    reporting: $reportingUser, confirmBlock: $confirmBlock,
                                    done: $done, onBlocked: { onBlocked(); onRemoved() }))
    }
}

// MARK: - Report content

/// report_content(p_type, p_id, p_reason, p_details). Shows "Obrigado. Um administrador vai analisar." after.
struct ContentReportSheet: View {
    let type: String
    let id: UUID
    var title: String = L("Report", "Denunciar")
    var onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason: ContentReportReason = .harassment
    @State private var details = ""
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("Reason", "Motivo"), selection: $reason) {
                        ForEach(ContentReportReason.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: { Text(L("What happened?", "¿Qué pasó?")) }
                Section {
                    TextField(L("Tell us more (optional)", "Cuéntanos más (opcional)"), text: $details, axis: .vertical)
                        .lineLimit(3...6)
                } footer: {
                    Text(L("Reports are anonymous.", "La denuncia es anónima."))
                }
                if let error { Section { Text(error).foregroundStyle(.red).font(.caption) } }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel", "Cancelar")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Send", "Enviar")) { send() }.disabled(sending)
                }
            }
        }
        .presentationDetents([.large])
    }

    private func send() {
        sending = true
        Task {
            do {
                try await GroupRideAPI.report(type: type, id: id, reason: reason,
                                              details: details.trimmingCharacters(in: .whitespacesAndNewlines))
                dismiss()
                onDone(L("Thank you. An administrator will review it.", "Gracias. Un administrador lo revisará."))
            } catch {
                self.error = L("Couldn't send. Try again.", "No se pudo enviar. Inténtalo de nuevo.")
                sending = false
            }
        }
    }
}

// MARK: - New post

struct NewGroupRideSheet: View {
    var onCreated: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var place = ""
    @State private var days: Set<String> = []
    @State private var time: Date = Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: Date()) ?? Date()
    @State private var details = ""
    @State private var sending = false
    @State private var error: String?

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedPlace: String { place.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        (3...80).contains(trimmedTitle.count) && (3...120).contains(trimmedPlace.count) && details.count <= 1000
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(L("Group ride name", "Nombre de la rodada")) {
                    TextField(L("Group ride name", "Nombre de la rodada"), text: $title)
                        .onChange(of: title) { if title.count > 80 { title = String(title.prefix(80)) } }
                }
                Section(L("Meeting place", "Punto de encuentro")) {
                    TextField(L("Meeting place", "Punto de encuentro"), text: $place)
                        .onChange(of: place) { if place.count > 120 { place = String(place.prefix(120)) } }
                }
                Section(L("Days of the week", "Días de la semana")) {
                    HStack(spacing: 6) {
                        ForEach(GroupRideDays.all, id: \.code) { d in
                            let on = days.contains(d.code)
                            Button {
                                if on { days.remove(d.code) } else { days.insert(d.code) }
                            } label: {
                                Text(d.label)
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 32)
                                    .foregroundStyle(on ? .white : .primary)
                                    .background(on ? Color.green : Color(.tertiarySystemFill), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                Section {
                    DatePicker(L("Time", "Horario"), selection: $time, displayedComponents: .hourAndMinute)
                        .environment(\.locale, Locale.app)
                }
                Section {
                    TextField(L("Details (optional)", "Detalles (opcional)"), text: $details, axis: .vertical)
                        .lineLimit(3...8)
                        .onChange(of: details) { if details.count > 1000 { details = String(details.prefix(1000)) } }
                } header: { Text(L("Details", "Detalles")) } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Pace, distance, level, group contact…", "Ritmo, distancia, nivel, contacto del grupo…"))
                        Text(L("Don't include phone numbers or home addresses. Posts can be reported.", "No pongas teléfono ni dirección personal. Las publicaciones pueden denunciarse."))
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red).font(.caption) } }
            }
            .navigationTitle(L("New group ride", "Nueva rodada grupal"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel", "Cancelar")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Post", "Publicar")) { send() }.disabled(sending || !valid)
                }
            }
        }
    }

    private func send() {
        sending = true
        error = nil
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        let orderedDays = GroupRideDays.all.map(\.code).filter { days.contains($0) }
        Task {
            do {
                _ = try await GroupRideAPI.create(title: trimmedTitle, place: trimmedPlace, days: orderedDays,
                                                  time: f.string(from: time),
                                                  details: details.trimmingCharacters(in: .whitespacesAndNewlines))
                dismiss()
                onCreated()
            } catch {
                self.error = "\(error)".contains("too_many_posts")
                    ? L("You've already posted 5 groups today. Try again tomorrow.", "Ya publicaste 5 grupos hoy. Inténtalo mañana.")
                    : L("Couldn't post. Try again.", "No se pudo publicar. Inténtalo de nuevo.")
                sending = false
            }
        }
    }
}

// MARK: - Detail

struct GroupRideDetailView: View {
    var isAdmin = false
    var onUpdate: (GroupRide) -> Void
    var onRemoved: (UUID) -> Void
    @State private var ride: GroupRide
    @State private var people: [GroupRidePerson] = []
    @State private var comments: [GroupRideComment] = []
    @State private var loading = true
    @State private var draft = ""
    @State private var sending = false
    @State private var error: String?
    @FocusState private var inputFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(initial: GroupRide, isAdmin: Bool = false,
         onUpdate: @escaping (GroupRide) -> Void, onRemoved: @escaping (UUID) -> Void) {
        _ride = State(initialValue: initial)
        self.isAdmin = isAdmin
        self.onUpdate = onUpdate
        self.onRemoved = onRemoved
    }

    private var iOwn: Bool { ride.is_mine }

    var body: some View {
        List {
            GroupRideCard(ride: $ride, lineLimit: nil, isAdmin: isAdmin,
                          onRemoved: { onRemoved(ride.id); dismiss() },
                          onBlocked: {})
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            Section(L("Participants", "Participantes")) {
                if loading && people.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
                ForEach($people) { $p in
                    GroupRidePersonRow(person: $p, rideId: ride.id, iOwnRide: iOwn, isAdmin: isAdmin,
                                       onAnswered: { accepted in answered(p.user_id, accepted: accepted) },
                                       onRemoved: {
                                           let user = p.user_id
                                           people.removeAll { $0.user_id == user }
                                           ride.member_count = max(1, ride.member_count - 1)
                                       },
                                       onBlocked: { Task { await load() } })
                }
            }

            Section(L("Comments", "Comentarios")) {
                if !loading && comments.isEmpty {
                    Text(L("No comments yet.", "Aún no hay comentarios.")).font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(comments) { c in
                    GroupRideCommentRow(comment: c, iOwnRide: iOwn, isAdmin: isAdmin,
                                        onDeleted: { removeComment(c.id) },
                                        onBlocked: { Task { await load() } })
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(L("Group ride", "Rodada grupal"))
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { inputBar }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: ride) { onUpdate(ride) }
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(L("Write about the group ride…", "Escribe sobre la rodada grupal…"), text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 18))
                    .onChange(of: draft) { if draft.count > 500 { draft = String(draft.prefix(500)) } }
                Button(action: send) {
                    if sending { ProgressView().frame(width: 34, height: 34) }
                    else {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                            .foregroundStyle(canSend ? .green : Color(.tertiaryLabel))
                    }
                }
                .disabled(!canSend || sending)
                .accessibilityLabel(L("Send comment", "Enviar comentario"))
            }
            Text(L("Group ride topics only. Comments can be reported.", "Solo temas de la rodada grupal. Los comentarios pueden denunciarse."))
                .font(.caption2).foregroundStyle(.secondary)
                .padding(.leading, 4)
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)
        .background(.bar)
    }

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send() {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        sending = true
        Task {
            do {
                _ = try await GroupRideAPI.addComment(ride.id, body: body)
                draft = ""
                inputFocused = false
                await loadComments()
            } catch {
                self.error = "\(error)".contains("too_many_comments")
                    ? L("You've commented too many times. Try again later.", "Comentaste demasiadas veces. Inténtalo más tarde.")
                    : L("Couldn't comment. Try again.", "No se pudo comentar. Inténtalo de nuevo.")
            }
            sending = false
        }
    }

    private func removeComment(_ id: UUID) {
        comments.removeAll { $0.id == id }
        ride.comment_count = comments.count
    }

    private func answered(_ user: UUID, accepted: Bool) {
        if accepted {
            if let i = people.firstIndex(where: { $0.user_id == user }) { people[i].status = "accepted" }
            ride.member_count += 1
        } else {
            people.removeAll { $0.user_id == user }
        }
        if let n = ride.pending_count { ride.pending_count = max(0, n - 1) }
    }

    private func load() async {
        async let p = try? GroupRideAPI.people(ride.id)
        async let c = try? GroupRideAPI.comments(ride.id)
        if let p = await p {
            people = p
            if iOwn { ride.pending_count = p.filter { $0.status == "pending" }.count }
            ride.member_count = max(1, p.filter { $0.status != "pending" }.count)
        }
        if let c = await c {
            comments = c
            ride.comment_count = c.count
        }
        loading = false
    }

    private func loadComments() async {
        if let c = try? await GroupRideAPI.comments(ride.id) {
            comments = c
            ride.comment_count = c.count
        }
    }
}

private struct GroupRidePersonRow: View {
    @Binding var person: GroupRidePerson
    let rideId: UUID
    let iOwnRide: Bool
    var isAdmin = false
    var onAnswered: (Bool) -> Void
    var onRemoved: () -> Void
    var onBlocked: () -> Void
    @State private var busy = false
    @State private var confirmRemove = false
    @State private var error: String?

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                ProfileAvatarView(avatarUrl: person.avatar_url, assetId: person.avatar ?? "bobcat", size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(person.is_me ? L("You", "Tú") : (person.username ?? L("Rider", "Ciclista"))).fontWeight(.semibold)
                    if person.status == "owner" {
                        Text(L("Organizer", "Organizador")).font(.caption).foregroundStyle(.green)
                    } else if person.status == "pending" {
                        Text(L("Request to join", "Solicitud para unirse")).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
            }
            .opensUserSummary(person.user_id, person.username, person.avatar, person.avatar_url, enabled: !person.is_me)
            if !person.is_me {
                if iOwnRide && person.status == "pending" {
                    Button(L("Decline", "Rechazar")) { answer(false) }.buttonStyle(.bordered).tint(.secondary)
                    Button(L("Accept", "Aceptar")) { answer(true) }.buttonStyle(.borderedProminent).tint(.green)
                } else if person.is_friend {
                    Label(L("Friends", "Amigos"), systemImage: "checkmark").font(.caption).foregroundStyle(.green)
                } else if person.request_pending {
                    Text(L("Request sent", "Solicitud enviada")).font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(L("Add", "Agregar")) { addFriend() }.buttonStyle(.borderedProminent)
                }
                UserActionsMenu(userId: person.user_id, username: person.username ?? L("Rider", "Ciclista"), onBlocked: onBlocked,
                                onRemoveFromGroup: person.status == "accepted" && (iOwnRide || isAdmin)
                                    ? { confirmRemove = true } : nil)
            }
        }
        .controlSize(.small)
        .buttonStyle(.borderless)
        .disabled(busy)
        .confirmationDialog(L("Remove \(person.username ?? "Cyclist") from the group?", "¿Quitar a \(person.username ?? "Ciclista") del grupo?"), isPresented: $confirmRemove, titleVisibility: .visible) {
            Button(L("Remove", "Quitar"), role: .destructive) { remove() }
            Button(L("Cancel", "Cancelar"), role: .cancel) {}
        }
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        }
    }

    private func remove() {
        busy = true
        let user = person.user_id
        Task {
            do { try await GroupRideAPI.removeMember(rideId, user: user); onRemoved() }
            catch { self.error = L("Couldn't remove from the group. Try again.", "No se pudo quitar del grupo. Inténtalo de nuevo.") }
            busy = false
        }
    }

    private func answer(_ accept: Bool) {
        busy = true
        let user = person.user_id
        Task {
            do {
                try await GroupRideAPI.answer(rideId, user: user, accept: accept)
                onAnswered(accept)
            } catch { self.error = L("Something went wrong. Try again.", "Algo salió mal. Inténtalo de nuevo.") }
            busy = false
        }
    }

    private func addFriend() {
        busy = true
        let user = person.user_id
        Task {
            do {
                let r = try await FriendAPI.send(user)
                if r == "friends" { person.is_friend = true } else { person.request_pending = true }
            } catch {
                self.error = "\(error)".contains("blocked")
                    ? L("This person can't be added.", "No se puede agregar a esta persona.")
                    : L("Couldn't send the request. Try again later.", "No se pudo enviar la solicitud. Inténtalo más tarde.")
            }
            busy = false
        }
    }
}

private struct GroupRideCommentRow: View {
    let comment: GroupRideComment
    let iOwnRide: Bool
    var isAdmin = false
    var onDeleted: () -> Void
    var onBlocked: () -> Void
    @State private var confirmDelete = false
    @State private var reportingComment = false
    @State private var reportingUser = false
    @State private var confirmBlock = false
    @State private var done: String?

    private var canDelete: Bool { comment.is_mine || iOwnRide || isAdmin }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProfileAvatarView(avatarUrl: comment.avatar_url, assetId: comment.avatar ?? "bobcat", size: 30)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(comment.is_mine ? L("You", "Tú") : (comment.username ?? L("Rider", "Ciclista"))).font(.subheadline.weight(.semibold))
                    Text(RideFormat.relative(comment.created_at)).font(.caption).foregroundStyle(Color(.secondaryLabel))
                }
                Text(comment.body).font(.subheadline)
            }
            Spacer(minLength: 0)
            Menu { menuItems } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L("More options", "Más opciones"))
        }
        .contextMenu { menuItems }
        .confirmationDialog(L("Delete comment?", "¿Eliminar comentario?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(L("Delete", "Eliminar"), role: .destructive) {
                Task {
                    do { try await GroupRideAPI.deleteComment(comment.id); onDeleted() }
                    catch { done = L("Couldn't delete. Try again.", "No se pudo eliminar. Inténtalo de nuevo.") }
                }
            }
        } message: {
            if isAdmin && !comment.is_mine && !iOwnRide { Text(L("You're deleting as an administrator.", "Estás eliminando como administrador.")) }
        }
        .sheet(isPresented: $reportingComment) {
            ContentReportSheet(type: "group_ride_comment", id: comment.id, title: L("Report comment", "Denunciar comentario")) { done = $0 }
        }
        .modifier(UserActionsSheets(userId: comment.author_id, username: comment.username ?? L("Rider", "Ciclista"),
                                    reporting: $reportingUser, confirmBlock: $confirmBlock,
                                    done: $done, onBlocked: onBlocked))
    }

    @ViewBuilder private var menuItems: some View {
        if canDelete {
            Button(L("Delete", "Eliminar"), systemImage: "trash", role: .destructive) { confirmDelete = true }
        }
        if !comment.is_mine {
            Button(L("Report comment", "Denunciar comentario"), systemImage: "flag") { reportingComment = true }
            Button(L("Report user", "Denunciar usuario"), systemImage: "exclamationmark.bubble") { reportingUser = true }
            Button(L("Block user", "Bloquear usuario"), systemImage: "hand.raised", role: .destructive) { confirmBlock = true }
        }
    }
}

/// Icon and text both white on a filled button (the tab's blue tint would
/// otherwise color the icon).
private struct WhiteIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(.white)
            configuration.title.foregroundStyle(.white)
        }
    }
}

/// "19:00" from the server as "7:00 PM".
private func clock12(_ s: String) -> String {
    let p = s.split(separator: ":")
    guard p.count >= 2, let h = Int(p[0]) else { return s }
    return "\(h % 12 == 0 ? 12 : h % 12):\(p[1]) \(h < 12 ? "AM" : "PM")"
}
