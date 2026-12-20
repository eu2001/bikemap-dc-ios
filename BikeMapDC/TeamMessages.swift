import SwiftUI
import Supabase

// Mensagens da equipe (FEATURES_2026-12-17 §10): admin → user, one conversation
// per user. Users can NOT message each other; they can only answer the team.
// Backed by sql/23_admin_tools.sql.

// MARK: - User side API

struct TeamMessage: Decodable, Identifiable {
    let id: UUID
    var from_admin: Bool?
    var body: String?
    var context: String?
    var created_at: Date?
}

enum TeamMessagesAPI {
    struct Reply: Encodable { let p_body: String }
    /// Also marks the team's messages as read.
    static func list() async throws -> [TeamMessage] {
        try await supabase.rpc("my_admin_messages").execute().value
    }
    static func unread() async -> Int {
        (try? await supabase.rpc("my_admin_unread").execute().value as Int) ?? 0
    }
    static func reply(_ body: String) async throws {
        try await supabase.rpc("reply_admin_message", params: Reply(p_body: body)).execute()
    }
}

// MARK: - Chat bubble

private struct ChatBubble: View {
    let text: String
    let mine: Bool
    var label: String? = nil
    var context: String? = nil
    var date: Date?
    var footer: String? = nil

    var body: some View {
        HStack {
            if mine { Spacer(minLength: 48) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if let label {
                    Text(label).font(.caption.weight(.semibold)).foregroundStyle(.purple)
                }
                if let context, !context.isEmpty {
                    Text(L("About: \(context)", "Sobre: \(context)")).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(text)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .foregroundStyle(mine ? Color.white : Color.primary)
                    .background(mine ? Color.blue : Color(.secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 16))
                HStack(spacing: 4) {
                    Text(AdminFmt.dateTime(date))
                    if let footer { Text("· \(footer)") }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            if !mine { Spacer(minLength: 48) }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

/// Text field + send button pinned at the bottom of a chat.
private struct ChatInput: View {
    let placeholder: String
    @Binding var text: String
    let sending: Bool
    var send: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...5)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                .onChange(of: text) { _, v in if v.count > 1000 { text = String(v.prefix(1000)) } }
            Button(action: send) {
                if sending { ProgressView().frame(width: 34, height: 34) }
                else {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                }
            }
            .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(L("Send", "Enviar"))
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
    }
}

// MARK: - User: "Mensagens da equipe BikeMap"

struct TeamMessagesView: View {
    @ObservedObject var appState: AppState
    @State private var messages: [TeamMessage] = []
    @State private var loading = true
    @State private var draft = ""
    @State private var sending = false
    @State private var error: String?

    private var canReply: Bool { messages.contains { $0.from_admin == true } }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List {
                    if loading && messages.isEmpty {
                        HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                    } else if messages.isEmpty {
                        Text(L("No messages. If the team needs to reach you, the message will show up here.", "No hay mensajes. Si el equipo necesita hablar contigo, el mensaje aparecerá aquí."))
                            .font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 30)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(messages) { m in
                        let team = m.from_admin == true
                        ChatBubble(text: m.body ?? "", mine: !team,
                                   label: team ? L("BikeMap team", "Equipo BikeMap") : nil,
                                   context: team ? m.context : nil,
                                   date: m.created_at)
                            .id(m.id)
                    }
                    Text(L("Only the BikeMap team can message you here.", "Solo el equipo de BikeMap puede enviarte mensajes aquí."))
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .id("footer")
                }
                .listStyle(.plain)
                .onChange(of: messages.count) { _, _ in
                    withAnimation { proxy.scrollTo("footer", anchor: .bottom) }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal).padding(.top, 4)
            }
            if canReply {
                ChatInput(placeholder: L("Reply to the team…", "Responder al equipo…"), text: $draft, sending: sending) { send() }
            }
        }
        .navigationTitle(L("BikeMap team messages", "Mensajes del equipo de BikeMap"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        if let m = try? await TeamMessagesAPI.list() { messages = m }
        loading = false
        appState.teamUnread = 0
    }

    private func send() {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        sending = true
        error = nil
        Task {
            do {
                try await TeamMessagesAPI.reply(String(body.prefix(1000)))
                draft = ""
                await load()
            } catch {
                self.error = "\(error)".contains("too_many")
                    ? L("You've sent a lot of messages today. Try again tomorrow.", "Enviaste muchos mensajes hoy. Inténtalo mañana.")
                    : L("Couldn't send. Try again.", "No se pudo enviar. Inténtalo de nuevo.")
            }
            sending = false
        }
    }
}

/// Perfil row: "Mensagens da equipe" with the unread badge.
struct TeamMessagesRow: View {
    @ObservedObject var appState: AppState

    var body: some View {
        NavigationLink {
            TeamMessagesView(appState: appState)
        } label: {
            HStack {
                Label(L("Team messages", "Mensajes del equipo"), systemImage: "envelope")
                Spacer()
                if appState.teamUnread > 0 {
                    Text("\(appState.teamUnread)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Capsule().fill(Color.red))
                }
            }
        }
        .task { appState.teamUnread = await TeamMessagesAPI.unread() }
    }
}

// MARK: - Admin: inbox

struct AdminInboxView: View {
    @EnvironmentObject private var nav: AdminNav
    @State private var rows: [AdminInboxRow] = []
    @State private var loading = true
    @State private var error: String?
    @State private var picking = false

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
            Section {
                Button { picking = true } label: {
                    Label(L("New message", "Mensaje nuevo"), systemImage: "plus.circle.fill").fontWeight(.semibold)
                }
            } footer: {
                Text(L("The user gets a notification and can only reply to you.", "El usuario recibe una notificación y solo puede responderte a ti."))
            }
            Section {
                if loading && rows.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if rows.isEmpty && error == nil {
                    Text(L("No conversations yet.", "Aún no hay conversaciones.")).foregroundStyle(.secondary)
                }
                ForEach(rows) { r in
                    NavigationLink(value: AdminRoute.chat(AdminChatTarget(userId: r.user_id, username: r.username ?? L("user", "usuario")))) {
                        HStack(spacing: 10) {
                            ProfileAvatarView(avatarUrl: r.avatar_url, assetId: r.avatar ?? "bobcat", size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(r.username ?? "—").fontWeight((r.unread ?? 0) > 0 ? .bold : .semibold)
                                    Spacer()
                                    Text(AdminFmt.ago(r.last_at)).font(.caption2).foregroundStyle(.secondary)
                                }
                                HStack {
                                    Text((r.last_from_admin == true ? L("You: ", "Tú: ") : "") + (r.last_body ?? ""))
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    Spacer()
                                    if let n = r.unread, n > 0 {
                                        Text("\(n)")
                                            .font(.caption.weight(.bold)).foregroundStyle(.white)
                                            .padding(.horizontal, 7).padding(.vertical, 2)
                                            .background(Capsule().fill(Color.orange))
                                    }
                                }
                            }
                        }
                    }
                }
            } header: { Text(L("Conversations", "Conversaciones")) }
        }
        .listStyle(.insetGrouped)
        .task { await load() }
        .onAppear { Task { await load() } }
        .refreshable { await load() }
        .sheet(isPresented: $picking) {
            NavigationStack {
                AdminUserListView { u in
                    picking = false
                    nav.open(.chat(AdminChatTarget(userId: u.user_id, username: u.username ?? L("user", "usuario"))))
                }
                .navigationTitle(L("Choose user", "Elige el usuario"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("Cancel", "Cancelar")) { picking = false } }
                }
            }
        }
    }

    private func load() async {
        do { rows = try await AdminAPI.inbox(); error = nil }
        catch { if !Task.isCancelled { self.error = L("Couldn't load the messages.", "No se pudieron cargar los mensajes.") } }
        loading = false
    }
}

// MARK: - Admin: chat with one user

struct AdminChatView: View {
    let target: AdminChatTarget
    @State private var messages: [AdminThreadMessage] = []
    @State private var loading = true
    @State private var draft = ""
    @State private var context: String
    @State private var sending = false
    @State private var error: String?

    init(target: AdminChatTarget) {
        self.target = target
        _context = State(initialValue: target.context)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List {
                    if loading && messages.isEmpty {
                        HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                    } else if messages.isEmpty {
                        Text(L("No messages yet. Write below to start the conversation.", "Aún no hay mensajes. Escribe abajo para empezar la conversación."))
                            .font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).multilineTextAlignment(.center)
                            .padding(.vertical, 24)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(messages) { m in
                        let admin = m.from_admin == true
                        ChatBubble(text: m.body ?? "", mine: admin,
                                   label: admin ? (m.admin_username ?? L("BikeMap team", "Equipo BikeMap")) : target.username,
                                   context: m.context,
                                   date: m.created_at,
                                   footer: admin && m.read_at != nil ? L("Read", "Leído") : nil)
                            .id(m.id)
                    }
                    Text(L("The user gets a notification and can only reply to you.", "El usuario recibe una notificación y solo puede responderte a ti."))
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).multilineTextAlignment(.center)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .id("footer")
                }
                .listStyle(.plain)
                .onChange(of: messages.count) { _, _ in
                    withAnimation { proxy.scrollTo("footer", anchor: .bottom) }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal).padding(.top, 4)
            }
            if !context.isEmpty {
                HStack {
                    Text(L("About: \(context)", "Sobre: \(context)")).font(.caption).lineLimit(1)
                    Spacer()
                    Button { context = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(L("Remove subject", "Quitar asunto"))
                }
                .padding(.horizontal).padding(.vertical, 6)
                .background(Color.purple.opacity(0.1))
            }
            ChatInput(placeholder: L("Message to \(target.username)…", "Mensaje para \(target.username)…"), text: $draft, sending: sending) { send() }
        }
        .navigationTitle(target.username)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { messages = try await AdminAPI.thread(target.userId); error = nil }
        catch { self.error = L("Couldn't load the conversation.", "No se pudo cargar la conversación.") }
        loading = false
    }

    private func send() {
        let body = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        sending = true
        error = nil
        Task {
            do {
                try await AdminAPI.send(to: target.userId, body: String(body.prefix(1000)),
                                        context: String(context.prefix(200)))
                draft = ""
                context = ""
                await load()
            } catch {
                self.error = L("Couldn't send. Try again.", "No se pudo enviar. Inténtalo de nuevo.")
            }
            sending = false
        }
    }
}
