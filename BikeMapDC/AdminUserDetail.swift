import SwiftUI

// Painel do administrador → Ficha do usuário (admin_user_overview).

struct AdminUserOverview: Decodable {
    struct Profile: Decodable {
        var id: UUID?
        var username, avatar, avatar_url, city, email, provider, banned_reason: String?
        var created_at, last_sign_in_at, banned_at: Date?
        var email_confirmed, is_admin, is_owner, is_banned, is_demo, hide_from_search, rides_private, needs_setup: Bool?
    }
    struct Counts: Decodable {
        var points, points_pending, photos, rides, friends, bikes, favorites, checks, road_issues: Int?
        var group_rides, comments, reports_against, reports_filed, blocked_by, blocking: Int?
        var km: Double?
    }
    struct Point: Decodable, Identifiable {
        let id: String
        var title, type, status, city: String?
        var lat, lng: Double?
        var created_at: Date?
    }
    struct Photo: Decodable, Identifiable {
        let id: UUID
        var url, status, poi_id, poi_title: String?
        var created_at: Date?
    }
    struct Ride: Decodable, Identifiable {
        let id: UUID
        var title, visibility: String?
        var started_at: Date?
        var km: Double?
        var duration_s: Double?
    }
    struct Friend: Decodable, Identifiable {
        let id: UUID
        var username, avatar, avatar_url, status: String?
        var since: Date?
        var sent_by_user: Bool?
    }
    struct ReportAgainst: Decodable, Identifiable {
        let id: UUID
        var reason, details, resolution, content_type, reporter: String?
        var created_at, resolved_at: Date?
    }
    struct ReportFiled: Decodable, Identifiable {
        let id: String
        var kind, reason, details, target: String?
        var created_at: Date?
        enum CodingKeys: String, CodingKey { case id, kind, reason, details, target, created_at }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let u = try? c.decode(UUID.self, forKey: .id) { id = u.uuidString }
            else { id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString }
            kind = try? c.decodeIfPresent(String.self, forKey: .kind)
            reason = try? c.decodeIfPresent(String.self, forKey: .reason)
            details = try? c.decodeIfPresent(String.self, forKey: .details)
            target = try? c.decodeIfPresent(String.self, forKey: .target)
            created_at = try? c.decodeIfPresent(Date.self, forKey: .created_at)
        }
    }
    struct Bike: Decodable, Identifiable {
        let id: UUID
        var nickname, brand, color, aro, image_url: String?
        var created_at: Date?
    }
    struct GroupRide: Decodable, Identifiable {
        let id: UUID
        var title, place: String?
        var hidden: Bool?
        var created_at: Date?
    }
    struct Comment: Decodable, Identifiable {
        let id: UUID
        var body, group_title: String?
        var hidden: Bool?
        var created_at: Date?
    }
    struct Issue: Decodable, Identifiable {
        let id: UUID
        var kind, note: String?
        var lat, lng: Double?
        var hidden: Bool?
        var created_at, expires_at: Date?
    }

    var profile: Profile?
    var counts: Counts?
    var points: [Point] = []
    var photos: [Photo] = []
    var rides: [Ride] = []
    var friends: [Friend] = []
    var reports_against: [ReportAgainst] = []
    var reports_filed: [ReportFiled] = []
    var bikes: [Bike] = []
    var group_rides: [GroupRide] = []
    var comments: [Comment] = []
    var road_issues: [Issue] = []

    enum CodingKeys: String, CodingKey {
        case profile, counts, points, photos, rides, friends, reports_against, reports_filed
        case bikes, group_rides, comments, road_issues
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // One bad section never hides the rest of the file.
        profile = try? c.decodeIfPresent(Profile.self, forKey: .profile)
        counts = try? c.decodeIfPresent(Counts.self, forKey: .counts)
        points = (try? c.decodeIfPresent([Point].self, forKey: .points)) ?? []
        photos = (try? c.decodeIfPresent([Photo].self, forKey: .photos)) ?? []
        rides = (try? c.decodeIfPresent([Ride].self, forKey: .rides)) ?? []
        friends = (try? c.decodeIfPresent([Friend].self, forKey: .friends)) ?? []
        reports_against = (try? c.decodeIfPresent([ReportAgainst].self, forKey: .reports_against)) ?? []
        reports_filed = (try? c.decodeIfPresent([ReportFiled].self, forKey: .reports_filed)) ?? []
        bikes = (try? c.decodeIfPresent([Bike].self, forKey: .bikes)) ?? []
        group_rides = (try? c.decodeIfPresent([GroupRide].self, forKey: .group_rides)) ?? []
        comments = (try? c.decodeIfPresent([Comment].self, forKey: .comments)) ?? []
        road_issues = (try? c.decodeIfPresent([Issue].self, forKey: .road_issues)) ?? []
    }
}

struct AdminUserDetailView: View {
    @ObservedObject var appState: AppState
    let userId: UUID
    @EnvironmentObject private var nav: AdminNav

    @State private var o: AdminUserOverview?
    @State private var error: String?
    @State private var banning = false
    @State private var confirmUnban = false
    @State private var confirmModerator = false
    @State private var message: String?
    @State private var photo: AdminUserOverview.Photo?
    @State private var editingPOI: POI?
    @State private var expanded: Set<String> = []
    @State private var showAll: Set<String> = []

    private var p: AdminUserOverview.Profile { o?.profile ?? .init() }
    private var name: String { p.username ?? L("user", "usuario") }

    var body: some View {
        Group {
            if let o {
                List {
                    header
                    actions
                    countsGrid(o.counts ?? .init())
                    sections(o)
                }
                .listStyle(.insetGrouped)
            } else if let error {
                ContentUnavailableView(L("Couldn't load", "No se pudo cargar"), systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(p.username ?? L("User profile", "Ficha del usuario"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $banning) {
            BanUserSheet(userId: userId, username: name) { msg in
                message = msg
                Task { await load() }
            }
        }
        .sheet(item: $editingPOI) { poi in
            AdminEditPOISheet(appState: appState, poi: poi) { _ in Task { await load() } }
        }
        .fullScreenCover(item: $photo) { ph in AdminPhotoViewer(url: ph.url ?? "") }
        .alert(p.is_admin == true ? L("Remove from moderators?", "¿Quitar de los moderadores?") : L("Make moderator?", "¿Hacer moderador?"), isPresented: $confirmModerator) {
            Button(L("Cancel", "Cancelar"), role: .cancel) {}
            Button(p.is_admin == true ? L("Remove", "Quitar") : L("Make moderator", "Hacer moderador"), role: p.is_admin == true ? .destructive : nil) {
                let on = p.is_admin != true
                Task {
                    do { try await AdminAPI.setModerator(userId, on); message = on ? L("Done: now a moderator.", "Listo: ahora es moderador.") : L("Done: no longer a moderator.", "Listo: ya no es moderador.") }
                    catch { message = L("Couldn't change it. Try again.", "No se pudo cambiar. Inténtalo de nuevo.") }
                    await load()
                }
            }
        } message: {
            Text(p.is_admin == true ? L("They lose access to the panel and become a regular user again.", "La persona pierde el acceso al panel y vuelve a ser un usuario común.")
                 : L("They can do everything you do in the panel: approve, edit and delete places, see user data and ban people. Only you choose the moderators.", "Podrá hacer todo lo que tú haces en el panel: aprobar, editar y eliminar lugares, ver los datos de los usuarios y suspenderlos. Solo tú eliges a los moderadores."))
        }
        .confirmationDialog(L("Unban \(name)?", "¿Desbanear a \(name)?"), isPresented: $confirmUnban, titleVisibility: .visible) {
            Button(L("Unban", "Desbanear")) {
                Task {
                    do { try await ModerationAPI.unban(userId); message = L("\(name) can use the app again.", "\(name) puede usar la app de nuevo.") }
                    catch { message = L("Couldn't unban.", "No se pudo desbanear.") }
                    await load()
                }
            }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") {}
        }
    }

    // MARK: Header

    private var header: some View {
        Section {
            VStack(spacing: 8) {
                ProfileAvatarView(avatarUrl: p.avatar_url, assetId: p.avatar ?? "bobcat", size: 84)
                Text(name).font(.title3.weight(.bold))
                HStack(spacing: 5) {
                    if p.is_admin == true { AdminBadge(text: p.is_owner == true ? "ADMIN" : L("MODERATOR", "MODERADOR"), color: p.is_owner == true ? .purple : .indigo) }
                    if p.is_banned == true { AdminBadge(text: "BANIDO", color: .red) }
                    if p.is_demo == true { AdminBadge(text: "DEMO", color: .gray) }
                }
                if let email = p.email, !email.isEmpty {
                    Button {
                        UIPasteboard.general.string = email
                        appState.showToast(L("Email copied", "Correo copiado"))
                    } label: {
                        Label(email, systemImage: "doc.on.doc").font(.subheadline)
                    }
                    .buttonStyle(.borderless)
                }
                Text(L("Signed in with \(AdminFmt.provider(p.provider))", "Inició sesión con \(AdminFmt.provider(p.provider))")).font(.caption).foregroundStyle(.secondary)
                Text(L("Joined \(AdminFmt.date(p.created_at))", "Se unió el \(AdminFmt.date(p.created_at))") +
                     (p.last_sign_in_at.map { L(" · Last active \(AdminFmt.ago($0))", " · Última actividad \(AdminFmt.ago($0))") } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if p.is_banned == true {
                    Text(L("Banned on \(AdminFmt.date(p.banned_at))", "Baneado el \(AdminFmt.date(p.banned_at))") + ((p.banned_reason ?? "").isEmpty ? "" : ": \(p.banned_reason!)"))
                        .font(.caption).foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
                let flags = privacyFlags
                if !flags.isEmpty {
                    Text(flags.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
    }

    private var privacyFlags: [String] {
        var f: [String] = []
        if p.email_confirmed == false { f.append(L("Email not confirmed", "Correo no confirmado")) }
        if p.hide_from_search == true { f.append(L("Hidden from search", "Oculto de la búsqueda")) }
        if p.rides_private == true { f.append(L("Private rides", "Paseos privados")) }
        if p.needs_setup == true { f.append(L("Incomplete sign-up", "Registro incompleto")) }
        return f
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        Section {
            HStack(spacing: 8) {
                actionButton(L("Send message", "Enviar mensaje"), "envelope.fill", .blue) {
                    nav.open(.chat(AdminChatTarget(userId: userId, username: name)))
                }
                if p.is_banned == true {
                    actionButton(L("Unban", "Desbanear"), "checkmark.shield.fill", .green) { confirmUnban = true }
                } else {
                    actionButton(L("Ban", "Banear"), "nosign", .red) { banning = true }
                }
                actionButton(L("View activity", "Ver actividad"), "clock.arrow.circlepath", .purple) {
                    nav.showActivity(for: AdminChatTarget(userId: userId, username: name))
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            .listRowBackground(Color.clear)
        }
        // Only the admin sees this (the server also checks).
        if appState.isOwner, p.is_owner != true, p.is_admin == true || p.is_banned != true {
            Section {
                Button { confirmModerator = true } label: {
                    Label(p.is_admin == true ? L("Remove from moderators", "Quitar de los moderadores") : L("Make moderator", "Hacer moderador"),
                          systemImage: p.is_admin == true ? "person.badge.minus" : "person.badge.shield.checkmark")
                }
                .tint(p.is_admin == true ? .red : .indigo)
            }
        }
    }

    private func actionButton(_ title: String, _ icon: String, _ color: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3)
                Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(color)
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.borderless)
    }

    // MARK: Counts

    private func countsGrid(_ c: AdminUserOverview.Counts) -> some View {
        let items: [(String, String)] = [
            (L("Points", "Puntos"), "\(c.points ?? 0)"), (L("Pending", "Pendientes"), "\(c.points_pending ?? 0)"), (L("Photos", "Fotos"), "\(c.photos ?? 0)"),
            (L("Rides", "Paseos"), "\(c.rides ?? 0)"), (L("Miles", "Millas"), AdminFmt.km(c.km)), (L("Friends", "Amigos"), "\(c.friends ?? 0)"),
            (L("Bikes", "Bicis"), "\(c.bikes ?? 0)"), (L("Favorites", "Favoritos"), "\(c.favorites ?? 0)"), (L("Reviews", "Evaluaciones"), "\(c.checks ?? 0)"),
            (L("Issues", "Problemas"), "\(c.road_issues ?? 0)"), (L("Groups", "Grupos"), "\(c.group_rides ?? 0)"), (L("Comments", "Comentarios"), "\(c.comments ?? 0)"),
            (L("Reports received", "Denuncias recibidas"), "\(c.reports_against ?? 0)"), (L("Reports made", "Denuncias hechas"), "\(c.reports_filed ?? 0)"),
            (L("Blocked by", "Bloqueado por"), "\(c.blocked_by ?? 0)"), (L("Blocking", "Bloqueando"), "\(c.blocking ?? 0)"),
        ]
        return Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(items, id: \.0) { item in
                    VStack(spacing: 2) {
                        Text(item.1).font(.headline).monospacedDigit()
                            .foregroundStyle(item.0 == L("Reports received", "Denuncias recibidas") && item.1 != "0" ? .red : .primary)
                        Text(item.0).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(2).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(.vertical, 4)
        }
    }

    // MARK: Collapsible sections

    @ViewBuilder
    private func sections(_ o: AdminUserOverview) -> some View {
        collapsible("points", L("Points added", "Puntos agregados"), o.points) { pt in
            Button { Task { editingPOI = await AdminAPI.poi(pt.id) } } label: {
                HStack(spacing: 10) {
                    Text((POIType(rawValue: pt.type ?? "") ?? .secure_parking).emoji)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(pt.title ?? "—").lineLimit(1)
                        Text("\((POIType(rawValue: pt.type ?? "") ?? .secure_parking).label) · \(AdminFmt.date(pt.created_at))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    let st = AdminFmt.pointStatus(pt.status)
                    AdminBadge(text: st.0, color: st.1)
                }
            }
            .buttonStyle(.plain)
            .contextMenu {
                if let lat = pt.lat, let lng = pt.lng {
                    Button(L("View on map", "Ver en el mapa"), systemImage: "map") { showOnMap(lat, lng, id: pt.id) }
                }
            }
        }

        if !o.photos.isEmpty {
            Section {
                DisclosureGroup(isExpanded: binding("photos")) {
                    let shown = showAll.contains("photos") ? o.photos : Array(o.photos.prefix(9))
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                        ForEach(shown) { ph in
                            Button { photo = ph } label: {
                                AsyncImage(url: URL(string: ph.url ?? "")) { phase in
                                    if case .success(let img) = phase { img.resizable().scaledToFill() }
                                    else { Color(.systemGray5) }
                                }
                                .frame(minWidth: 0, maxWidth: .infinity).frame(height: 96)
                                .clipped()
                                .overlay(alignment: .bottomLeading) {
                                    if ph.status == "hidden" { AdminBadge(text: "ESCONDIDA", color: .red).padding(3) }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 4)
                    if o.photos.count > 9 { moreButton("photos") }
                } label: { sectionLabel(L("Photos uploaded", "Fotos subidas"), o.photos.count) }
            }
        }

        collapsible("rides", L("Rides", "Paseos"), o.rides) { r in
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.title ?? L("Ride", "Paseo")).lineLimit(1)
                    Text("\(AdminFmt.dateTime(r.started_at)) · \(visibilityLabel(r.visibility))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(AdminFmt.km(r.km)) mi").monospacedDigit()
                    Text(RideFormat.duration(Int(r.duration_s ?? 0))).font(.caption).foregroundStyle(.secondary)
                }
            }
        }

        collapsible("friends", L("Friends", "Amigos"), o.friends) { f in
            NavigationLink(value: AdminRoute.user(f.id)) {
                HStack(spacing: 10) {
                    ProfileAvatarView(avatarUrl: f.avatar_url, assetId: f.avatar ?? "bobcat", size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.username ?? "—")
                        Text(L("\(friendStatus(f)) · since \(AdminFmt.date(f.since))", "\(friendStatus(f)) · desde \(AdminFmt.date(f.since))"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }

        collapsible("reports_against", L("Reports received", "Denuncias recibidas"), o.reports_against) { r in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(AdminFmt.reason(r.reason ?? "")).font(.subheadline.weight(.semibold))
                    Spacer()
                    if r.resolved_at != nil {
                        AdminBadge(text: r.resolution == "banned" ? L("Banned", "Baneado") : L("Resolved", "Resuelta"), color: .green)
                    } else {
                        AdminBadge(text: L("Open", "Abierta"), color: .orange)
                    }
                }
                if let d = r.details, !d.isEmpty { Text(d).font(.caption) }
                Text(L("by \(r.reporter ?? "—") · \(AdminFmt.date(r.created_at))", "por \(r.reporter ?? "—") · \(AdminFmt.date(r.created_at))") + (r.content_type.map { " · \(contentLabel($0))" } ?? ""))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }

        collapsible("reports_filed", L("Reports made", "Denuncias hechas"), o.reports_filed) { r in
            VStack(alignment: .leading, spacing: 2) {
                Text("\((r.kind ?? "").capitalized): \(r.target ?? "—")").font(.subheadline.weight(.semibold))
                Text(AdminFmt.reason(r.reason ?? "") + ((r.details ?? "").isEmpty ? "" : " — \(r.details!)"))
                    .font(.caption)
                Text(AdminFmt.date(r.created_at)).font(.caption2).foregroundStyle(.secondary)
            }
        }

        collapsible("bikes", L("Registered bikes", "Bicis registradas"), o.bikes) { b in
            HStack(spacing: 10) {
                Group {
                    if let u = b.image_url, let url = URL(string: u) {
                        AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Color(.systemGray5) }
                    } else {
                        Color(.systemGray5).overlay { Image(systemName: "bicycle").foregroundStyle(.secondary) }
                    }
                }
                .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 1) {
                    Text(b.nickname ?? L("Bike", "Bici"))
                    Text([b.brand, b.color, b.aro].compactMap { ($0 ?? "").isEmpty ? nil : $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }

        collapsible("group_rides", L("Group rides", "Rodadas grupales"), o.group_rides) { g in
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(g.title ?? "—").lineLimit(1)
                    Text("\(g.place ?? "") · \(AdminFmt.date(g.created_at))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if g.hidden == true { AdminBadge(text: L("Hidden", "Oculto"), color: .red) }
            }
        }

        collapsible("comments", L("Comments", "Comentarios"), o.comments) { c in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(c.body ?? "").font(.subheadline).lineLimit(3)
                    Spacer()
                    if c.hidden == true { AdminBadge(text: L("Hidden", "Oculto"), color: .red) }
                }
                Text(L("in \(c.group_title ?? "—") · \(AdminFmt.date(c.created_at))", "en \(c.group_title ?? "—") · \(AdminFmt.date(c.created_at))")).font(.caption2).foregroundStyle(.secondary)
            }
        }

        collapsible("road_issues", L("Issues reported", "Problemas avisados"), o.road_issues) { i in
            let kind = RoadIssueKind(rawValue: i.kind ?? "") ?? .outro
            HStack {
                Text(kind.emoji)
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.label)
                    if let n = i.note, !n.isEmpty { Text(n).font(.caption).lineLimit(2) }
                    Text(AdminFmt.dateTime(i.created_at)).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if i.hidden == true { AdminBadge(text: L("Hidden", "Oculto"), color: .red) }
            }
            .contextMenu {
                if let lat = i.lat, let lng = i.lng {
                    Button(L("View on map", "Ver en el mapa"), systemImage: "map") { showOnMap(lat, lng, id: nil) }
                }
            }
        }
    }

    @ViewBuilder
    private func collapsible<T: Identifiable, Row: View>(_ key: String, _ title: String, _ items: [T],
                                                         @ViewBuilder row: @escaping (T) -> Row) -> some View {
        Section {
            DisclosureGroup(isExpanded: binding(key)) {
                if items.isEmpty {
                    Text(L("Nothing here.", "Nada por aquí.")).font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(showAll.contains(key) ? items : Array(items.prefix(5))) { row($0) }
                    if items.count > 5 { moreButton(key) }
                }
            } label: { sectionLabel(title, items.count) }
        }
    }

    private func sectionLabel(_ title: String, _ n: Int) -> some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            Text("\(n)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func moreButton(_ key: String) -> some View {
        Button(showAll.contains(key) ? L("Show less", "Ver menos") : L("Show more", "Ver más")) {
            if showAll.contains(key) { showAll.remove(key) } else { showAll.insert(key) }
        }
        .font(.subheadline)
        .buttonStyle(.borderless)
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(get: { expanded.contains(key) },
                set: { if $0 { expanded.insert(key) } else { expanded.remove(key) } })
    }

    private func visibilityLabel(_ v: String?) -> String {
        switch v {
        case "private": return L("Private", "Privada")
        case "friends": return L("Friends", "Amigos")
        case "public":  return L("Public", "Pública")
        default:        return v ?? "—"
        }
    }

    private func friendStatus(_ f: AdminUserOverview.Friend) -> String {
        switch f.status {
        case "accepted": return L("Friends", "Amigos")
        case "pending":  return f.sent_by_user == true ? L("Request sent", "Solicitud enviada") : L("Request received", "Solicitud recibida")
        case "declined", "rejected": return L("Declined", "Rechazada")
        default:         return f.status ?? "—"
        }
    }

    private func contentLabel(_ t: String) -> String {
        switch t {
        case "group_ride":         return L("Group ride", "Rodada grupal")
        case "group_ride_comment": return L("Comment", "Comentario")
        case "road_issue":         return L("Bike lane issue", "Problema en la ciclovía")
        default:                   return t
        }
    }

    private func showOnMap(_ lat: Double, _ lng: Double, id: String?) {
        nav.close()
        appState.selectedTab = .map
        appState.centerOnCoordinate = .init(latitude: lat, longitude: lng)
        if let id, let poi = appState.pois.first(where: { $0.id == id }) {
            appState.selectedPOI = poi
        }
    }

    private func load() async {
        do { o = try await AdminAPI.overview(userId); error = nil }
        catch { if o == nil { self.error = L("Check your connection and try again.", "Revisa tu conexión e inténtalo de nuevo.") } }
    }
}

