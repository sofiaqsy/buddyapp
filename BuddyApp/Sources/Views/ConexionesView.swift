import SwiftUI
import AuthenticationServices

/// Etiquetas de categoría en un solo sitio — antes vivían duplicadas en cada
/// tarjeta y en el preview del último mensaje, y se desincronizaban al añadir
/// categorías nuevas.
let categoryLabels: [String: String] = [
    "transport": "Transporte", "food": "Comer", "shopping": "Compras",
    "translation": "Traducir", "activities": "Actividades",
    "accommodation": "Alojamiento", "emergency": "Seguridad",
    "general": "Ayuda", "recommendations": "Consejos",
]

// MARK: – CHAT STORE
// Shared observable — loads matches+messages, exposes unread count for tab badge.

final class ChatStore: ObservableObject {
    static let shared = ChatStore()

    struct ConnectionItem: Identifiable {
        let match: APIMatch
        let lastMessage: APIMessage?
        let unreadCount: Int
        var id: String { match.id }

        // When the current user is the buddy, the "other person" is the traveler.
        // match.buddyId is a traveler_id — compare against Session.travelerId, not auth_user_id.
        var isBuddyRole: Bool {
            guard let travelerId = Session.travelerId else { return false }
            return match.buddyId == travelerId
        }

        var buddyName: String {
            if isBuddyRole {
                return TravelerAlias.shortDisplayName(realName: match.traveler?.fullName,
                                                      id: match.traveler?.id ?? match.travelerId)
            }
            return TravelerAlias.shortDisplayName(realName: match.buddy?.fullName,
                                                  id: match.buddy?.id ?? match.buddyId)
        }
        var buddyAvatarUrl: String? {
            isBuddyRole ? match.traveler?.avatarUrl : match.buddy?.avatarUrl
        }

        /// Desde dónde piden ayuda, con la categoría: "Lima · Transporte".
        /// Un buddy puede estar atendiendo varias ciudades a la vez, así que
        /// sin esto dos conversaciones abiertas se ven iguales.
        var contextLine: String? {
            let place = match.helpRequest?.destination?.name
            let category = match.helpRequest?.category.map { categoryLabels[$0] ?? $0 }
            let parts = [place, category].compactMap { $0 }.filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        /// El buddy respondió y el viajero aún no ha contestado
        var pendingReply: Bool {
            guard let last = lastMessage, let travelerId = Session.travelerId else { return false }
            return last.senderId != travelerId
        }

        /// El último mensaje lo envié yo (para mostrar "Tú:" estilo WhatsApp)
        var isLastFromMe: Bool {
            guard let last = lastMessage, let travelerId = Session.travelerId else { return false }
            return last.senderId == travelerId
        }

        var lastText: String {
            guard let msg = lastMessage else { return "Aún no hay mensajes" }
            switch msg.type {
            case "audio": return "Mensaje de voz"
            default:
                let content = msg.content ?? ""
                if content.hasPrefix("location:") { return "Ubicación actual" }
                if content.hasPrefix("place:") {
                    let parts = content.dropFirst("place:".count).split(separator: "|")
                    return parts.count > 2 ? "📍 \(parts[2])" : "Lugar compartido"
                }
                if content.hasPrefix("category_card:") {
                    let key = String(content.dropFirst("category_card:".count))
                    let label = categoryLabels[key] ?? key
                    let verb = isBuddyRole ? "Necesita" : "Necesito"
                    return "\(verb) ayuda con \(label)"
                }
                return content
            }
        }

        private static let timeFormatter: DateFormatter = {
            let f = DateFormatter(); f.timeStyle = .short; return f
        }()
        private static let shortDateFormatter: DateFormatter = {
            let f = DateFormatter(); f.dateFormat = "d/M"; return f
        }()

        var lastTime: String {
            guard let date = lastMessage?.createdAt else { return "" }
            let cal = Calendar.current
            if cal.isDateInToday(date)     { return ConnectionItem.timeFormatter.string(from: date) }
            if cal.isDateInYesterday(date) { return "Ayer" }
            return ConnectionItem.shortDateFormatter.string(from: date)
        }
    }

    @Published var connections: [ConnectionItem] = []
    @Published var offers: [APIBuddyOffer] = []
    /// Solicitudes en la cobertura del buddy que no eran su oferta oficial
    /// cuando se consultó al servidor. Sin topar — el tope se aplica en
    /// `availableHelp`, después de descartar las que ya subieron a `offers`.
    @Published var availableHelpPool: [APIHelpRequest] = []
    /// Momento de la última carga de `availableHelpPool` — ancla para que las
    /// tarjetas calculen su cuenta regresiva en vivo sin volver a pedir al servidor.
    @Published var availableHelpFetchedAt: Date = .distantPast
    /// ¿Este usuario es buddy aprobado? Lo dice el propio endpoint de
    /// oportunidades — responde 403 a quien no lo es —, así que no hace falta
    /// una petición extra a /buddy/me solo para decidir si mostrar la sección.
    @Published var isApprovedBuddy = false

    /// Respaldo comunitario: lo que se muestra en "Solicitudes de ayuda".
    /// Se deriva en vez de almacenarse para que una solicitud NUNCA pueda
    /// salir en las dos secciones a la vez: si el matching escaló hacia este
    /// buddy y la solicitud ya es su oferta oficial (`offers`), desaparece de
    /// aquí en el mismo instante, sin depender de que ambas listas se hayan
    /// refrescado en el mismo ciclo.
    var availableHelp: [APIHelpRequest] {
        let mine = Set(offers.flatMap { [$0.requestId, $0.helpRequest?.id].compactMap { $0 } })
        return Array(availableHelpPool.filter { !mine.contains($0.id) }.prefix(3))
    }
    @Published var totalUnread: Int = 0
    @Published var isLoading = false
    /// Match cerrado por el buddy cuya encuesta el viajero aún no respondió.
    /// Presentado globalmente (cualquier tab) por RootView en tiempo real.
    @Published var pendingFeedbackMatch: APIMatch? = nil
    /// true tras la primera carga (con o sin resultados) — el spinner de
    /// pantalla completa solo se muestra antes de este punto
    @Published var hasLoadedOnce = false

    // ── Per-match message history cache ──────────────────────────────────────
    // BuddyChatView writes here after every fetch and after every SSE message.
    // On re-open it reads the cache first → 0ms to first message, then a
    // background fetch merges any new arrivals without resetting the array.
    // TTL: 5 min — enough to survive tab-switches but short enough to stay fresh.
    // Not @Published: no view needs to observe cache changes directly.
    var messageCache: [String: [APIMessage]] = [:]
    private var messageCacheDate: [String: Date] = [:]
    private let messageCacheTTL: TimeInterval = 300

    /// Returns cached messages if they exist and are within the TTL, else nil.
    func cachedHistory(for matchId: String) -> [APIMessage]? {
        guard let date = messageCacheDate[matchId],
              Date().timeIntervalSince(date) < messageCacheTTL else { return nil }
        return messageCache[matchId]
    }

    /// Replaces the cached history for a match (called after a full fetch).
    func updateCache(_ msgs: [APIMessage], for matchId: String) {
        messageCache[matchId] = msgs
        messageCacheDate[matchId] = Date()
    }

    /// Appends a single new message to the cache (called by SSE handler).
    /// No-ops if the match has no cache entry yet (first open, cache not built).
    func appendToCache(_ msg: APIMessage, for matchId: String) {
        guard messageCache[matchId] != nil,
              !(messageCache[matchId]!.contains(where: { $0.id == msg.id })) else { return }
        messageCache[matchId]!.append(msg)
        messageCacheDate[matchId] = Date()
    }

    /// UN solo SSE multiplexado (offer + message + match) que vive mientras el
    /// usuario está logueado, en cualquier tab. Reemplaza los dos streams previos
    /// → 1 conexión por usuario en vez de 2, y el backend usa 1 canal Realtime
    /// global compartido para todos (escala a miles de conexiones).
    private var eventStreamTask: Task<Void, Never>? = nil

    func startEventStream() {
        stopEventStream()
        guard let url = URL(string: "\(APIClient.shared.baseURL)/stream") else { return }

        eventStreamTask = Task {
            var attempt = 0
            while !Task.isCancelled {
                // Token fresco en CADA intento — evita el bucle de 401 con un
                // token expirado en sesiones largas. Cubre guest y verified.
                guard let token = Session.token else {
                    try? await Task.sleep(nanoseconds: 3_000_000_000); continue
                }
                var request = URLRequest(url: url)
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                request.timeoutInterval = 600

                guard let (stream, response) = try? await URLSession.shared.bytes(for: request) else {
                    await backoff(&attempt)
                    continue
                }
                // 401 → token expirado: refrescar y reintentar sin contar como fallo.
                // Intenta Traveler JWT primero (cubre guests), luego Supabase.
                if let http = response as? HTTPURLResponse, http.statusCode == 401 {
                    if let tid = TravelerService.shared.travelerId {
                        _ = try? await TravelerService.shared.forceRefresh(travelerId: tid)
                    } else {
                        _ = await AuthService.shared.tryRefresh()
                    }
                    await backoff(&attempt)
                    continue
                }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    await backoff(&attempt)
                    continue
                }

                // ── Reconexión exitosa: reconciliar estado ──
                // Cualquier evento perdido durante el gap se recupera con una
                // recarga completa (matches + inbox + ofertas).
                attempt = 0
                await load()

                var currentEvent = ""
                do {
                    for try await line in stream.lines {
                        guard !Task.isCancelled else { break }
                        if line.hasPrefix("event:") {
                            currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                        } else if line.hasPrefix("data:") {
                            let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            let obj = (json.data(using: .utf8)).flatMap {
                                try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
                            }
                            switch currentEvent {
                            case "message":
                                // Refresca solo esa conversación (1 llamada, no N+1)
                                if let matchId = obj?["match_id"] as? String {
                                    await refreshOne(matchId: matchId)
                                }
                            case "match", "offer":
                                // Nueva conexión / cambio de oferta → recarga completa
                                await load()
                            case "request_closed":
                                // El viajero canceló, o ya lo tomó otro buddy. La
                                // tarjeta se retira al instante y sin red: seguir
                                // ofreciendo ayuda que ya no existe es peor que
                                // esperar, porque el buddy toca y se lleva un error.
                                if let requestId = obj?["request_id"] as? String {
                                    await MainActor.run { removeAvailableHelp(requestId: requestId) }
                                }
                            default:
                                break
                            }
                        }
                    }
                } catch {
                    dlog("⚠️ [SSE] stream cerrado con error: \(error)")
                }
                // Conexión cerrada → reintentar con backoff
                await backoff(&attempt)
            }
        }
    }

    /// Backoff exponencial con tope y jitter — evita thundering herd cuando un
    /// reinicio de dyno desconecta a todos los clientes a la vez.
    private func backoff(_ attempt: inout Int) async {
        guard !Task.isCancelled else { return }
        attempt += 1
        let capped = min(Double(attempt) * 2.0, 20.0)          // 2,4,6…20s tope
        let jitter = Double.random(in: 0...1.5)
        try? await Task.sleep(nanoseconds: UInt64((capped + jitter) * 1_000_000_000))
    }

    func stopEventStream() {
        eventStreamTask?.cancel()
        eventStreamTask = nil
    }

    /// Limpia el estado privado tras un logout. El contenido público (feed de destinos,
    /// comunidad) se gestiona en InicioView y no se ve afectado.
    @MainActor
    func clearAfterLogout() {
        connections         = []
        offers              = []
        availableHelpPool   = []
        availableHelpFetchedAt = .distantPast
        totalUnread         = 0
        pendingFeedbackMatch = nil
        hasLoadedOnce       = false
    }

    /// `prefetched`: matches que el llamador ya trajo. El Home los pide para su
    /// card de buddy y luego llamaba a load(), que volvía a pedir los mismos
    /// matches — dos GET /matching/matches idénticos por carga.
    private var loadInFlight: Task<Void, Never>?
    private let loadLock = NSLock()

    /// Una carga a la vez. Al abrir la app, ContentView (app activa) y el Home
    /// (su carga) llamaban a load() casi a la vez: matches, mensajes, ofertas y
    /// solicitudes salían dos veces. La segunda llamada ahora espera a la
    /// primera y usa su resultado.
    func load(prefetched: [APIMatch]? = nil) async {
        loadLock.lock()
        if let enCurso = loadInFlight {
            loadLock.unlock()
            dlog("💬 [ChatStore] load ya en curso — espero esa en vez de repetir")
            await enCurso.value
            return
        }
        let tarea = Task { await self._loadBody(prefetched: prefetched) }
        loadInFlight = tarea
        loadLock.unlock()
        await tarea.value
        loadLock.lock(); loadInFlight = nil; loadLock.unlock()
    }

    private func _loadBody(prefetched: [APIMatch]?) async {
        guard Session.hasSession else {
            // Sin sesión todavía: no dejar el spinner colgado para siempre
            await MainActor.run { hasLoadedOnce = true }
            return
        }
        let currentTravelerId = Session.travelerId
        await MainActor.run { isLoading = true }
        do {
            let matches: [APIMatch]
            if let prefetched { matches = prefetched } else { matches = try await MatchingStore.shared.load(trigger: "conexiones:load") }
            // Capture cached connections so completed matches can reuse their last
            // known message without a network round-trip.
            let cachedConnections = await MainActor.run { connections }
            var items: [ConnectionItem] = []
            await withTaskGroup(of: ConnectionItem?.self) { group in
                for match in matches {
                    let cached = cachedConnections.first(where: { $0.match.id == match.id })
                    group.addTask {
                        // Completed matches accumulate no new messages and no unread.
                        // Reuse the cached last message to avoid N extra fetches on
                        // every ChatStore.load() cycle. For 9 completed + 2 pending
                        // matches this reduces 11 parallel fetches → 2.
                        if match.status == "completed" {
                            return ConnectionItem(
                                match: match,
                                lastMessage: cached?.lastMessage,
                                unreadCount: 0
                            )
                        }
                        let msgs = try? await APIClient.shared.fetchMessages(matchId: match.id)
                        let last = msgs?.last
                        let unread = msgs?.filter { $0.senderId != currentTravelerId && $0.readAt == nil }.count ?? 0
                        return ConnectionItem(match: match, lastMessage: last, unreadCount: unread)
                    }
                }
                for await item in group { if let item { items.append(item) } }
            }
            items = Self.sorted(items)
            // Load buddy offers in parallel with matches
            let fetchedOffers = (try? await APIClient.shared.fetchMyOffers()) ?? []
            let availableResult = await fetchAvailableHelpResult()

            await MainActor.run {
                connections = items
                offers = fetchedOffers
                if let fetchedAvailable = availableResult { applyAvailableHelp(fetchedAvailable) }
                recomputeBadge()
                isLoading = false
                hasLoadedOnce = true
                // Encuesta pendiente: un apoyo donde YO era viajero quedó cerrado
                // y no lo he calificado. Se presenta globalmente en tiempo real.
                if pendingFeedbackMatch == nil,
                   let pending = items.first(where: {
                       $0.match.status == "completed" && !$0.isBuddyRole
                           && !($0.match.feedbackSubmitted ?? false)
                           && !FeedbackTracker.isSubmitted($0.match.id)
                   }) {
                    pendingFeedbackMatch = pending.match
                }
            }
        } catch {
            await MainActor.run { isLoading = false; hasLoadedOnce = true }
            // Cancelación de SwiftUI no es un fallo real
            if (error as? URLError)?.code != .cancelled && !(error is CancellationError) {
                dlog("❌ ChatStore.load: \(error)")
            }
        }
    }

    /// Descarta la oferta oficial propia (ya vive en `offers`) y ordena las
    /// liberadas primero, luego por cercanía a liberarse. No topa a 3 aquí:
    /// eso lo hace `availableHelp` tras excluir lo que ya subió a `offers`.
    @MainActor
    private func applyAvailableHelp(_ fetched: [APIHelpRequest]) {
        availableHelpPool = fetched
            .filter { $0.isActive && $0.isPriorityForMe != true }
            .sorted { a, b in
                let aUnlocked = a.isCommunityUnlocked ?? true
                let bUnlocked = b.isCommunityUnlocked ?? true
                if aUnlocked != bUnlocked { return aUnlocked && !bUnlocked }
                return (a.communityUnlocksIn ?? 0) < (b.communityUnlocksIn ?? 0)
            }
        availableHelpFetchedAt = Date()
    }

    /// Retira una solicitud de la lista comunitaria sin ir a la red — la usa el
    /// evento `request_closed` del stream para que la tarjeta desaparezca en el
    /// momento en que el viajero cancela o alguien más la toma.
    @MainActor
    func removeAvailableHelp(requestId: String) {
        guard availableHelpPool.contains(where: { $0.id == requestId }) else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            availableHelpPool.removeAll { $0.id == requestId }
        }
    }

    /// Recarga ligera de "Solicitudes de ayuda" — solo esta lista, no matches/mensajes.
    /// Usada por el polling periódico del tab Conexiones (no hay canal push
    /// para candidatos que aún no son la oferta oficial de nadie en particular).
    func refreshAvailableHelp() async {
        guard Session.hasSession else { return }
        guard let fetched = await fetchAvailableHelpResult() else { return }
        await MainActor.run { applyAvailableHelp(fetched) }
    }

    /// Pide las oportunidades y, de paso, actualiza `isApprovedBuddy`.
    /// Devuelve nil cuando falló la red: en ese caso no se toca ni la lista ni
    /// la bandera, para no esconder la sección por un corte pasajero.
    private func fetchAvailableHelpResult() async -> [APIHelpRequest]? {
        do {
            let fetched = try await APIClient.shared.fetchAvailableHelp()
            await MainActor.run { isApprovedBuddy = true }
            return fetched
        } catch APIError.server(403, _) {
            await MainActor.run { isApprovedBuddy = false }
            return []
        } catch {
            return nil
        }
    }

    /// Refresca SOLO una conexión (1 llamada) en vez de recargar toda la lista.
    /// Es el camino caliente del chat en tiempo real — evita el storm N+1.
    func refreshOne(matchId: String) async {
        guard Session.hasSession else { return }
        let currentTravelerId = Session.travelerId
        // Si el match no está en la lista aún (conexión nueva) → carga completa
        guard connections.contains(where: { $0.match.id == matchId }) else {
            await load(); return
        }
        let msgs   = try? await APIClient.shared.fetchMessages(matchId: matchId)
        let last   = msgs?.last
        let unread = msgs?.filter { $0.senderId != currentTravelerId && $0.readAt == nil }.count ?? 0

        await MainActor.run {
            guard let idx = connections.firstIndex(where: { $0.match.id == matchId }) else { return }
            let old = connections[idx]
            connections[idx] = ConnectionItem(match: old.match, lastMessage: last, unreadCount: unread)
            connections = Self.sorted(connections)
            recomputeBadge()
        }
    }

    private static let activeStatuses = ["pending", "accepted", "active"]

    static func sorted(_ items: [ConnectionItem]) -> [ConnectionItem] {
        items.sorted {
            let aActive = activeStatuses.contains($0.match.status)
            let bActive = activeStatuses.contains($1.match.status)
            if aActive != bActive { return aActive }
            let aDate = $0.lastMessage?.createdAt ?? $0.match.createdAt ?? .distantPast
            let bDate = $1.lastMessage?.createdAt ?? $1.match.createdAt ?? .distantPast
            return aDate > bDate
        }
    }

    private func recomputeBadge() {
        totalUnread = connections
            .filter { Self.activeStatuses.contains($0.match.status) && $0.pendingReply }
            .count + offers.count
    }

    /// No leídos SOLO del rol viajero (me están ayudando). Para el botón
    /// "contactar a mi buddy" en Tu trip — no debe contar ofertas/chats donde
    /// YO soy el buddy ayudando a otros.
    var travelerUnread: Int {
        connections
            .filter { !$0.isBuddyRole && Self.activeStatuses.contains($0.match.status) && $0.pendingReply }
            .count
    }
}

// MARK: – CONEXIONES VIEW

struct ConexionesView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject var chatStore: ChatStore
    @EnvironmentObject var authState: AuthState
    @EnvironmentObject var router: AppRouter
    @State private var chatTarget: ChatStore.ConnectionItem? = nil
    @ObservedObject private var accounts = AccountStore.shared
    @State private var showIdentitySheet = false
    @State private var conexSocialLoading = false
    @State private var conexSocialError: String? = nil

    /// Toda conexión viva, sin separar por rol: da igual si YO ayudo o me
    /// ayudan, es una conversación abierta que sigue su curso.
    private var active: [ChatStore.ConnectionItem] {
        chatStore.connections.filter { ["pending","accepted","active"].contains($0.match.status) }
    }
    private var past: [ChatStore.ConnectionItem] {
        chatStore.connections.filter { $0.match.status == "completed" }
    }

    @State private var tabReloading = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                // Header — misma voz que el tab Trips
                // Mismo encabezado que Trips e Inicio (Villa Rica, 19 Nov 2026).
                // Tablero «Conexiones · Lista» (Keyla, 1 Dic 2026).
                VStack(alignment: .leading, spacing: 2) {
                    Text("CONEXIONES").font(.system(size: 11, weight: .bold)).tracking(1.2).foregroundStyle(Color.terracota600)
                    Text("Tus conexiones")
                        .font(.system(size: 32, weight: .heavy)).tracking(-0.8)
                        .foregroundStyle(Color.verde900)
                        .accessibilityAddTraits(.isHeader)
                    Text(accounts.active == nil ? "Tus conversaciones con los negocios" : "Las preguntas de los visitantes a tu negocio")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.inkMuted)
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.top, Spacing.md)

                Group {
                    // ── Modo negocio (prototipo): solo los chats del negocio ──
                    if let biz = AccountStore.shared.active {
                        BusinessInboxView(business: biz)
                    // ── Estado anónimo: el tab muestra una invitación, no está vacío ──
                    } else if !authState.isLoggedIn {
                        anonymousConnectionState
                    // Villa Rica V1 sin buddies: el visitante ve sus conversaciones
                    // con negocios, no las listas de buddies (Keyla, 23 Nov 2026).
                    } else if !HomeRowsView.showsBuddyTools {
                        BusinessInboxView(business: nil, onExplore: { router.switchTo(.inicio) })
                    // Spinner SOLO antes de la primera carga — después, vacío
                    // significa empty state y las recargas son silenciosas
                    } else if tabReloading || (!chatStore.hasLoadedOnce && chatStore.connections.isEmpty) {
                        ChatListSkeleton()
                    // Un buddy aprobado nunca ve el empty state: su sección de
                    // oportunidades es fija y tiene que estar ahí aunque hoy no
                    // haya a quién ayudar.
                    } else if !chatStore.isApprovedBuddy && chatStore.connections.isEmpty && chatStore.offers.isEmpty {
                        emptyState
                    } else {
                        connectionList
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar) // como Inicio y Comunidad: con navigationBarHidden la barra salía un instante y el título saltaba 44 pt (29 Nov 2026)
            .background(ConexionesStyle.fondo.ignoresSafeArea())
        }
        .task { if authState.isLoggedIn { await chatStore.load() } }
        // Como Inicio: tocar Conexiones otra vez recarga (Keyla, 4 Dic 2026).
        .onReceive(NotificationCenter.default.publisher(for: .tabReselected)) { note in
            guard note.object as? Int == AppTab.conexiones.rawValue, authState.isLoggedIn else { return }
            tabReloading = true   // esqueleto mientras recarga, como Inicio (Keyla, 4 Dic 2026)
            Task { async let minimo: Void = { try? await Task.sleep(nanoseconds: 600_000_000) }(); await chatStore.load(); _ = await minimo; tabReloading = false }
        }
        // "Solicitudes de ayuda" no tiene canal push propio (a diferencia de las
        // ofertas oficiales, que llegan por notificación) — se refresca sola
        // cada 20s mientras el tab está en pantalla. Se cancela solo al salir.
        // Solo con la app al frente (auditoría, 29 Nov 2026).
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, authState.isLoggedIn else { continue }
                await chatStore.refreshAvailableHelp()
            }
        }
        .onChange(of: authState.isLoggedIn) { _, loggedIn in
            if !loggedIn {
                chatTarget = nil
            } else {
                Task { await chatStore.load() }
            }
        }
        // Push de nuevo mensaje o buddy accepted tapeado → abrir el chat correcto
        .onReceive(NotificationCenter.default.publisher(for: .openChatForMatch)) { note in
            guard let matchId = note.userInfo?["match_id"] as? String else { return }
            Task {
                await chatStore.load()
                await MainActor.run {
                    if let item = chatStore.connections.first(where: { $0.match.id == matchId }) {
                        chatTarget = item
                    }
                }
            }
        }
        // Recarga ofertas en tiempo real cuando el matching elige a este buddy
        .onReceive(NotificationCenter.default.publisher(for: .helpOfferReceived)) { _ in
            Task {
                let fresh = (try? await APIClient.shared.fetchMyOffers()) ?? []
                await MainActor.run {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        chatStore.offers = fresh
                        chatStore.totalUnread = chatStore.connections
                            .filter { ["pending", "accepted", "active"].contains($0.match.status) && $0.pendingReply }
                            .count + fresh.count
                    }
                }
                // La solicitud que acaba de escalar hacia este buddy sale de la
                // lista comunitaria en cuanto entra a `offers` (lo garantiza el
                // filtro derivado), pero el resto de la lista quedó vieja: sus
                // contadores y su estado de bloqueo avanzaron mientras tanto.
                await chatStore.refreshAvailableHelp()
            }
        }
        .fullScreenCover(item: $chatTarget, onDismiss: { Task { await chatStore.load() } }) { item in
            if let journey = SyntheticJourney.make(for: item.match) {
                BuddyChatView(match: item.match, journey: journey).equatable()
            }
        }
        .sheet(isPresented: $showIdentitySheet) {
            IdentitySheet(purpose: HomeRowsView.showsBuddyTools ? .buddy : .profile) {
                Task { await chatStore.load() }
                chatStore.startEventStream()
            }
            .environmentObject(authState)
        }
    }

    // MARK: – Estado anónimo del tab Conexiones

    private var anonymousConnectionState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: "person.2")
                            .font(.system(size: 18))
                            .foregroundStyle(Color.brand)
                            .frame(width: 44, height: 44)
                            .background(Color.paleSage, in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Las personas son parte del viaje")
                                .font(BT.footnoteBold)
                                .foregroundStyle(Color.ink)
                            Text("Crea tu perfil para que Buddy recuerde a quienes estuvieron contigo en el camino.")
                                .font(BT.caption1)
                                .foregroundStyle(Color.inkMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.bottom, Spacing.lg)

                    Divider().overlay(Color.border)
                        .padding(.bottom, Spacing.lg)

                    VStack(alignment: .leading, spacing: Spacing.md) {
                        // Sin buddies en Villa Rica V1 (Keyla, 23 Nov 2026).
                        anonymousBenefit(icon: "bubble.left.and.bubble.right",
                                         title: "Tus conversaciones",
                                         subtitle: "Consulta el historial de lo que hablaste con los negocios.")
                        if HomeRowsView.showsBuddyTools {
                        anonymousBenefit(icon: "person.badge.shield.checkmark",
                                         title: "Tus buddies",
                                         subtitle: "Las personas que te ayudaron, siempre a un mensaje de distancia.")
                        anonymousBenefit(icon: "heart",
                                         title: "Tu impacto",
                                         subtitle: "Recuerda también a quienes ayudaste tú.")
                        }
                    }
                    .padding(.bottom, Spacing.md)

                    Divider().overlay(Color.border)
                        .padding(.bottom, Spacing.md)

                    Text("Continúa con")
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.bottom, Spacing.sm)

                    SignInWithAppleButton(.signIn, onRequest: { req in
                        req.requestedScopes = [.fullName, .email]
                    }, onCompletion: { result in
                        handleConexAppleResult(result)
                    })
                    .signInWithAppleButtonStyle(.black)
                    .frame(height: 50).clipShape(Capsule())
                    .opacity(conexSocialLoading ? 0.5 : 1)
                    .disabled(conexSocialLoading)
                    .padding(.bottom, Spacing.sm)

                    Button(action: { handleConexSignIn(provider: GoogleProvider()) }) {
                        ZStack {
                            if conexSocialLoading {
                                ProgressView().progressViewStyle(.circular).tint(Color.ink)
                            } else {
                                HStack(spacing: 10) {
                                    Image("google_logo").resizable().scaledToFit()
                                        .frame(width: 20, height: 20)
                                    Text("Continuar con Google")
                                        .font(BT.footnoteBold).foregroundStyle(Color.ink)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity).frame(height: 50)
                        .background(Color.canvas).clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(Color.border, lineWidth: 1))
                    }
                    .buttonStyle(.pressable)
                    .opacity(conexSocialLoading ? 0.7 : 1)
                    .disabled(conexSocialLoading)

                    if let err = conexSocialError {
                        Text(err).font(BT.caption1).foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.top, Spacing.xs)
                    }

                    Text("Al continuar confirmas que tienes **18+ años** y aceptas nuestros **términos, privacidad** y **código de conducta**")
                        .font(BT.caption1).foregroundStyle(Color.inkMuted)
                        .multilineTextAlignment(.center)
                        .padding(.top, Spacing.sm)
                }
                .padding(Spacing.lg)
                .background(Color.surface)
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
                .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
                .padding(.horizontal, Spacing.edge)
            }
            .padding(.top, Spacing.lg)
        }
        .background(Color.canvas)
    }

    // MARK: – Inline auth (anonymousConnectionState)

    private func handleConexAppleResult(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .failure(let err):
            let nsErr = err as NSError
            if nsErr.code != ASAuthorizationError.canceled.rawValue {
                conexSocialError = "Error con Apple."
            }
        case .success(let auth):
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = cred.identityToken,
                  let token = String(data: tokenData, encoding: .utf8) else {
                conexSocialError = "No se pudo leer el token de Apple."
                return
            }
            var name: String? = nil
            if let fn = cred.fullName {
                let j = [fn.givenName, fn.familyName].compactMap { $0 }
                    .joined(separator: " ").trimmingCharacters(in: .whitespaces)
                if !j.isEmpty { name = j }
            }
            handleConexSocialSignIn(credential: IdentityCredential(
                provider: .apple, identityToken: token, email: cred.email, fullName: name
            ))
        }
    }

    private func handleConexSignIn(provider: IdentityProvider) {
        conexSocialLoading = true; conexSocialError = nil
        Task {
            do {
                let result = try await AuthService.shared.signIn(with: provider)
                await finishConexAuth(result)
            } catch {
                let nsErr = error as NSError
                await MainActor.run {
                    conexSocialLoading = false
                    let cancelCodes = [ASAuthorizationError.canceled.rawValue, 1]
                    if !cancelCodes.contains(nsErr.code) {
                        conexSocialError = "No se pudo iniciar sesión."
                    }
                }
            }
        }
    }

    private func handleConexSocialSignIn(credential: IdentityCredential) {
        conexSocialLoading = true; conexSocialError = nil
        Task {
            do {
                let result = try await AuthService.shared._postToBackend(credential)
                await finishConexAuth(result)
            } catch {
                await MainActor.run {
                    conexSocialLoading = false
                    conexSocialError = "No se pudo iniciar sesión."
                }
            }
        }
    }

    @MainActor
    private func finishConexAuth(_ result: AuthResult) {
        conexSocialLoading = false
        let destination = AuthCoordinator.shared.handle(result)
        switch destination {
        case .home:
            authState.didAuthenticate()
            Task { await chatStore.load() }
            chatStore.startEventStream()
        case .needsProfileCompletion:
            let name = result.suggestedName ?? ""
            if name.trimmingCharacters(in: .whitespaces).count >= 2 {
                Task {
                    try? await AuthService.shared.completeProfileForSocialLogin(
                        fullName: name.trimmingCharacters(in: .whitespaces)
                    )
                    authState.didAuthenticate()
                    await chatStore.load()
                    chatStore.startEventStream()
                }
            } else {
                showIdentitySheet = true
            }
        }
    }

    private func anonymousBenefit(icon: String, title: String, subtitle: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            // Insignia de Inicio: forest sobre pale sage, mismo peso.
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(Color.brand)
                .frame(width: 36, height: 36)
                .background(Color.paleSage, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(BT.footnoteBold)
                    .foregroundStyle(Color.ink)
                Text(subtitle)
                    .font(BT.caption1)
                    .foregroundStyle(Color.inkMuted)
            }
            Spacer()
        }
    }

    private var connectionList: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                // Personas: un avatar por persona (como "Viajeros" en Comunidad).
                // Abre la conversación más reciente con ella.
                if people.count > 1 {
                    peopleRow
                        .padding(.top, Spacing.lg)
                }

                // A demanda: solo aparece cuando el matching te eligió.
                if !chatStore.offers.isEmpty {
                    listHeader("ASIGNADAS PARA TI", count: chatStore.offers.count, color: Color.brand)
                        .padding(.horizontal, Spacing.edge)
                        .padding(.top, Spacing.lg).padding(.bottom, Spacing.sm)

                    VStack(spacing: Spacing.sm) {
                        ForEach(chatStore.offers) { offer in
                            OfferCard(offer: offer, onAccepted: { match in
                                // Al aceptar → abrir el chat con el viajero
                                let item = ChatStore.ConnectionItem(match: match, lastMessage: nil, unreadCount: 0)
                                chatTarget = item
                            }) {
                                Task { await chatStore.load() }
                            }
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, Spacing.edge)
                }

                // OPORTUNIDADES PARA AYUDAR — respaldo comunitario: solicitudes
                // de otros buddies que, si no responden a tiempo, cualquiera
                // puede tomar. Nunca incluye la oferta oficial propia: esa ya
                // está arriba, en "ASIGNADAS PARA TI".
                // Fija para buddies aprobados: es la puerta al respaldo
                // comunitario, y si solo apareciera cuando hay algo, nadie
                // sabría que existe. A un viajero que no es buddy no le dice
                // nada, así que a ese no se le muestra.
                if chatStore.isApprovedBuddy {
                    listHeader("OPORTUNIDADES PARA AYUDAR", count: chatStore.availableHelp.count, color: Color.accent)
                        .padding(.horizontal, Spacing.edge)
                        .padding(.top, Spacing.lg).padding(.bottom, Spacing.sm)

                    if chatStore.availableHelp.isEmpty {
                        hintCard(icon: "hand.raised",
                                 title: "Nadie necesita ayuda ahora",
                                 text: "Cuando un viajero cerca de ti pida ayuda, aparecerá aquí.")
                            .padding(.horizontal, Spacing.edge)
                    }
                    VStack(spacing: Spacing.sm) {
                        ForEach(chatStore.availableHelp) { item in
                            AvailableHelpCard(
                                item: item,
                                fetchedAt: chatStore.availableHelpFetchedAt,
                                onAccepted: { match in
                                    let item = ChatStore.ConnectionItem(match: match, lastMessage: nil, unreadCount: 0)
                                    chatTarget = item
                                },
                                onHandled: { Task { await chatStore.load() } }
                            )
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, Spacing.edge)
                }

                // ACOMPAÑAMIENTO ABIERTO — toda conversación viva, ayude yo
                // o me ayuden. La fila ya dice con quién y desde dónde.
                if !active.isEmpty {
                    activeSection("ACOMPAÑAMIENTO ABIERTO", items: active, color: Color.accent)
                }

                // ENCUENTROS ANTERIORES — recuerdos: filas planas, quietas, sin cajas
                Group {
                    listHeader("ENCUENTROS ANTERIORES", count: past.count, color: Color.inkMuted)
                        .padding(.horizontal, Spacing.edge)
                        // Mismo respiro que las demás: con las secciones fijas
                        // el ritmo vertical tiene que ser uniforme.
                        .padding(.top, Spacing.lg)
                        .padding(.bottom, Spacing.sm)

                    // Una tarjeta blanca agrupada (estilo Inicio), no filas sueltas.
                    VStack(spacing: 0) {
                        ForEach(Array(past.enumerated()), id: \.element.id) { i, item in
                            if i > 0 {
                                Divider().overlay(Color.hairline).padding(.leading, 74)
                            }
                            Button { chatTarget = item } label: {
                                ConnectionRow(item: item, isActive: false)
                                    .padding(.horizontal, Spacing.md)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.pressable)
                        }
                    }
                    .background(Color.surface)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
                    .cardShadow()
                    .padding(.horizontal, Spacing.edge)
                }
            }
            .padding(.bottom, 100)
        }
        .background(Color.canvas)
        .refreshable { await chatStore.load() }
    }

    @ViewBuilder
    private func activeSection(_ title: String, items: [ChatStore.ConnectionItem], color: Color) -> some View {
        listHeader(title, count: items.count, color: color)
            .padding(.horizontal, Spacing.edge)
            .padding(.top, Spacing.lg).padding(.bottom, Spacing.sm)

        VStack(spacing: 6) {
            ForEach(items) { item in
                Button { chatTarget = item } label: {
                    ConnectionRow(item: item, isActive: true)
                        .padding(Spacing.md)
                        .background(Color.surface)
                        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
                        .cardShadow()
                }
                .buttonStyle(.pressable)
            }
        }
        .padding(.horizontal, Spacing.edge)
    }

    @ViewBuilder
    private func listHeader(_ title: String, count: Int, color: Color) -> some View {
        // Encabezado de sección como en Inicio: oración, no MAYÚSCULAS, y el
        // número en una pastilla pale sage (siempre visible, también en 0).
        let titulo = title.prefix(1).uppercased() + title.dropFirst().lowercased()
        HStack(spacing: 8) {
            Text(titulo)
                .font(.system(.title3).weight(.bold))
                .foregroundStyle(Color.brand)
                .accessibilityAddTraits(.isHeader)
            Text("\(count)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.brand)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.paleSage, in: Capsule())
            Spacer(minLength: 0)
        }
    }

    /// Una entrada por persona, con su conversación más reciente.
    private var people: [ChatStore.ConnectionItem] {
        var seen = Set<String>(); var out: [ChatStore.ConnectionItem] = []
        for item in active + past {
            let key = (item.isBuddyRole ? item.match.travelerId : item.match.buddyId) ?? item.buddyName
            if seen.insert(key).inserted { out.append(item) }
        }
        return out
    }

    private var peopleRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            listHeader("Personas", count: people.count, color: Color.brand)
                .padding(.horizontal, Spacing.edge)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(people) { item in
                        Button { Haptic.light(); chatTarget = item } label: {
                            VStack(spacing: 6) {
                                ConnectionAvatar(url: item.buddyAvatarUrl, name: item.buddyName, size: 64)
                                    .overlay(alignment: .topTrailing) {
                                        if item.unreadCount > 0 {
                                            Circle().fill(Color.brand).frame(width: 14, height: 14)
                                                .overlay(Circle().stroke(Color.canvas, lineWidth: 2))
                                        }
                                    }
                                Text(item.buddyName.components(separatedBy: " ").first ?? item.buddyName)
                                    .font(BT.caption1).foregroundStyle(Color.ink).lineLimit(1)
                            }
                            .frame(width: 72)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Abrir conversación con \(item.buddyName)")
                    }
                }
                .padding(.horizontal, Spacing.edge)
                .padding(.vertical, 4)
            }
        }
    }

    private func hintCard(icon: String, title: String, text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.brand)
                .frame(width: 40, height: 40)
                .background(Color.paleSage, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(BT.footnoteBold).foregroundStyle(Color.ink)
                Text(text).font(BT.caption1).foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .cardShadow()
    }

    private var emptyState: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: "person.2")
                .font(.system(size: 24))
                .foregroundStyle(Color.brand)
                .frame(width: 56, height: 56)
                .background(Color.paleSage, in: Circle())
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("Todavía no tienes conversaciones")
                    .font(.system(.title3).weight(.bold))
                    .foregroundStyle(Color.ink)
                Text("Pregúntale a un negocio desde su página y la conversación aparecerá aquí.")
                    .font(BT.footnote)
                    .foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.center)
            }
            Button {
                // Sin trips en Conexiones (Keyla, 23 Nov 2026): lleva a Inicio.
                router.switchTo(.inicio)
            } label: {
                Text("Explorar lugares")
                    .font(BT.footnoteBold)
                    .padding(.horizontal, Spacing.lg)
                    .frame(height: 44)
                    .background(Color.brand)
                    .foregroundStyle(Color.inkInverse)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, Spacing.sm)
        }
        .padding(.horizontal, Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: – Offer Card (buddy recibe solicitud de un viajero)

struct OfferCard: View {
    let offer: APIBuddyOffer
    var onAccepted: (APIMatch) -> Void = { _ in }
    let onHandled: () -> Void

    @State private var isAccepting = false
    @State private var isDeclining = false

    private var travelerName: String {
        TravelerAlias.shortDisplayName(realName: offer.helpRequest?.users?.fullName,
                                       id: offer.helpRequest?.users?.id)
    }
    private var travelerInitials: String {
        TravelerAlias.initials(realName: offer.helpRequest?.users?.fullName,
                               id: offer.helpRequest?.users?.id)
    }
    private var categoryLabel: String {
        let key = offer.helpRequest?.category ?? ""
        return categoryLabels[key] ?? key.capitalized
    }
    private var destinationName: String { offer.helpRequest?.destination?.name ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header — traveler + context
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.groupedBg)
                    .frame(width: 44, height: 44)
                    .overlay(
                        Text(travelerInitials)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Color.brand)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(travelerName)
                        .font(BT.headline).foregroundStyle(Color.ink)
                    HStack(spacing: 4) {
                        if !destinationName.isEmpty {
                            Text(destinationName)
                                .font(BT.caption1).foregroundStyle(Color.inkMuted)
                            Text("·")
                                .font(BT.caption1).foregroundStyle(Color.inkMuted)
                        }
                        Text(categoryLabel)
                            .font(BT.caption1).foregroundStyle(Color.brand)
                    }
                }

                Spacer()

                if let arrival = offer.helpRequest?.arrivalAt {
                    Text(relativeArrival(arrival))
                        .font(BT.caption1).foregroundStyle(Color.inkMuted)
                }
            }
            .padding(Spacing.md)

            // Message if present
            if let desc = offer.helpRequest?.description, !desc.isEmpty {
                Text("\"\(desc)\"")
                    .font(BT.callout).foregroundStyle(Color.ink)
                    .lineLimit(2)
                    .padding(.horizontal, Spacing.md)
                    .padding(.bottom, Spacing.md)
            }

            Divider().padding(.horizontal, Spacing.md)

            // CTAs
            HStack(spacing: 8) {
                Button {
                    guard !isAccepting, !isDeclining else { return }
                    isAccepting = true
                    Task {
                        defer { isAccepting = false }
                        await accept()
                    }
                } label: {
                    Group {
                        if isAccepting {
                            ProgressView().tint(.white).controlSize(.small)
                        } else {
                            Text("Acompañar")
                                .font(BT.footnoteBold).foregroundStyle(.white)
                        }
                    }
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .background(Color.brand)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(isAccepting || isDeclining)

                Button {
                    guard !isDeclining, !isAccepting else { return }
                    isDeclining = true
                    Task {
                        defer { isDeclining = false }
                        await decline()
                    }
                } label: {
                    Group {
                        if isDeclining {
                            ProgressView().tint(Color.inkMuted).controlSize(.small)
                        } else {
                            Text("Ahora no")
                                .font(BT.footnote).foregroundStyle(Color.inkMuted)
                        }
                    }
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .background(Color.canvas)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isAccepting || isDeclining)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, 12)
        }
        .background(Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.lg)
                .stroke(Color.brand.opacity(0.25), lineWidth: 1)
        )
        .cardShadow()
    }

    private func accept() async {
        guard let requestId = offer.helpRequest?.id else { return }
        do {
            let match = try await APIClient.shared.acceptRequest(requestId: requestId)
            Haptic.success()
            onAccepted(match)
            onHandled()
        } catch {
            Haptic.error()
        }
    }

    private func decline() async {
        do {
            try await APIClient.shared.declineBuddyOffer(requestId: offer.requestId)
            Haptic.light()
            onHandled()
        } catch {
            Haptic.error()
        }
    }

    private func relativeArrival(_ date: Date) -> String {
        BuddyFormat.arrival(date)
    }
}

// MARK: – Available Help Card ("Solicitudes de ayuda" — respaldo comunitario)
//
// Muestra una solicitud que NO es la oferta oficial de este buddy. Durante
// los primeros communityUnlockSeconds (30s) desde que se creó la cola, el
// candidato oficial tiene prioridad exclusiva: la tarjeta se ve pero el
// botón está deshabilitado con una cuenta regresiva. Pasada la ventana,
// cualquier buddy elegible puede tomarla — el servidor vuelve a validar
// esto en POST /matching/match, así que esta tarjeta es solo UX, no la
// única barrera.

struct AvailableHelpCard: View {
    let item: APIHelpRequest
    /// Ancla de tiempo capturada cuando se cargó la lista — junto con los
    /// segundos que mandó el servidor, permite calcular la cuenta regresiva
    /// en vivo sin volver a pedir al backend cada segundo.
    let fetchedAt: Date
    var onAccepted: (APIMatch) -> Void = { _ in }
    let onHandled: () -> Void

    @State private var isAccepting = false
    @State private var errorMessage: String?

    private var travelerName: String {
        TravelerAlias.shortDisplayName(realName: item.users?.fullName,
                                       id: item.users?.id ?? item.travelerId)
    }
    private var travelerInitials: String {
        TravelerAlias.initials(realName: item.users?.fullName,
                               id: item.users?.id ?? item.travelerId)
    }
    private var categoryLabel: String {
        categoryLabels[item.category] ?? item.category.capitalized
    }
    private var destinationName: String { item.destination?.name ?? "" }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = context.date.timeIntervalSince(fetchedAt)
            let unlocksIn = max(0, (item.communityUnlocksIn ?? 0) - Int(elapsed))
            let isUnlocked = (item.isCommunityUnlocked ?? true) && unlocksIn <= 0

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(Color.groupedBg)
                        .frame(width: 44, height: 44)
                        .overlay(
                            Text(travelerInitials)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Color.accent)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(travelerName)
                            .font(BT.headline).foregroundStyle(Color.ink)
                        HStack(spacing: 4) {
                            if !destinationName.isEmpty {
                                Text(destinationName)
                                    .font(BT.caption1).foregroundStyle(Color.inkMuted)
                                Text("·")
                                    .font(BT.caption1).foregroundStyle(Color.inkMuted)
                            }
                            Text(categoryLabel)
                                .font(BT.caption1).foregroundStyle(Color.accent)
                        }
                    }

                    Spacer()

                    if let count = item.candidateCount, count > 1 {
                        Text("\(count) buddies pueden atender")
                            .font(BT.caption1).foregroundStyle(Color.inkMuted)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 90)
                    }
                }
                .padding(Spacing.md)

                Divider().padding(.horizontal, Spacing.md)

                HStack(spacing: 10) {
                    if isUnlocked {
                        Label("Disponible ahora", systemImage: "circle.fill")
                            .font(BT.caption1).foregroundStyle(Color.green)
                    } else {
                        Label("Otro buddy tiene prioridad · \(unlocksIn)s", systemImage: "clock.fill")
                            .font(BT.caption1).foregroundStyle(Color.inkMuted)
                    }

                    Spacer()

                    if let errorMessage {
                        Text(errorMessage)
                            .font(BT.caption1).foregroundStyle(Color.errorRed)
                    }

                    Button {
                        guard !isAccepting, isUnlocked else { return }
                        isAccepting = true
                        errorMessage = nil
                        Task {
                            defer { isAccepting = false }
                            await accept()
                        }
                    } label: {
                        Group {
                            if isAccepting {
                                ProgressView().tint(.white).controlSize(.small)
                            } else {
                                Text("Ayudar")
                                    .font(BT.footnoteBold).foregroundStyle(.white)
                            }
                        }
                        .frame(width: 88, height: 36)
                        .background(isUnlocked ? Color.accent : Color.inkMuted.opacity(0.3))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .disabled(!isUnlocked || isAccepting)
                }
                .padding(.horizontal, Spacing.md)
                .padding(.vertical, 12)
            }
            .background(Color.surface)
            .clipShape(RoundedRectangle(cornerRadius: Radius.lg))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.lg)
                    .stroke(Color.accent.opacity(0.2), lineWidth: 1)
            )
            .cardShadow()
        }
    }

    private func accept() async {
        do {
            let match = try await APIClient.shared.acceptRequest(requestId: item.id)
            Haptic.success()
            onAccepted(match)
            onHandled()
        } catch APIError.alreadyTaken {
            Haptic.error()
            errorMessage = "Ya fue tomada"
            onHandled()
        } catch APIError.priorityWindowActive {
            // El reloj local iba adelantado respecto al servidor — refresca
            // la lista para recalcular la ventana real en vez de insistir.
            Haptic.error()
            onHandled()
        } catch {
            Haptic.error()
        }
    }
}

// MARK: – Connection Row (WhatsApp style)

/// Esqueleto de Conexiones (Keyla, 3 Dic 2026): filas de chat con avatar,
/// nombre, hora y último mensaje, como la lista real.
/// Esqueleto de la bandeja con negocios: misma forma que la pantalla real
/// (buscador, Todas / Sin leer, filas dentro de una tarjeta blanca de radio 22).
/// Keyla, 4 Dic 2026: el esqueleto debe parecerse a la pantalla real.
struct BusinessInboxSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.inkMuted.opacity(0.4))
                SkeletonBox(cornerRadius: 4).frame(width: 190, height: 12)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).frame(height: 48)
            .background(Color.white, in: Capsule())
            HStack(spacing: 8) {
                SkeletonBox(cornerRadius: 17).frame(width: 66, height: 34)
                SkeletonBox(cornerRadius: 17).frame(width: 76, height: 34)
            }
            VStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { i in
                    HStack(alignment: .top, spacing: 12) {
                        SkeletonBox(cornerRadius: 26).frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                SkeletonBox(cornerRadius: 4).frame(width: CGFloat([110, 140, 90][i]), height: 14)
                                Spacer()
                                SkeletonBox(cornerRadius: 4).frame(width: 34, height: 10)
                            }
                            SkeletonBox(cornerRadius: 4).frame(width: CGFloat([200, 170, 220][i]), height: 10)
                            SkeletonBox(cornerRadius: 4).frame(width: CGFloat([120, 150, 100][i]), height: 12)
                        }
                        .padding(.top, 4)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    if i < 2 { Rectangle().fill(ConexionesStyle.linea).frame(height: 1) }
                }
            }
            .background(Color.white, in: RoundedRectangle(cornerRadius: 22))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.edge).padding(.top, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cargando conversaciones")
    }
}

struct ChatListSkeleton: View {
    var showsSearch = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsSearch {
                SkeletonBox(cornerRadius: 24).frame(height: 48).padding(.bottom, 14)
            }
            ForEach(0..<6, id: \.self) { i in
                HStack(alignment: .top, spacing: 12) {
                    SkeletonBox(cornerRadius: 26).frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            SkeletonBox(cornerRadius: 4).frame(width: CGFloat([140, 110, 160][i % 3]), height: 14)
                            Spacer()
                            SkeletonBox(cornerRadius: 4).frame(width: 36, height: 10)
                        }
                        SkeletonBox(cornerRadius: 4).frame(width: CGFloat([220, 180, 240][i % 3]), height: 12)
                    }
                    .padding(.top, 6)
                }
                .padding(.vertical, 12)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.edge)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Cargando conversaciones")
    }
}

struct ConnectionRow: View {
    let item: ChatStore.ConnectionItem
    let isActive: Bool

    var body: some View {
        HStack(spacing: 12) {
            // Avatar con punto online
            ZStack(alignment: .bottomTrailing) {
                ConnectionAvatar(url: item.buddyAvatarUrl, name: item.buddyName, size: isActive ? 52 : 48)
                if isActive {
                    Circle().fill(Color.onlineGreen)
                        .frame(width: 13, height: 13)
                        .overlay(Circle().stroke(Color.canvas, lineWidth: 2))
                        .offset(x: 1, y: 1)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.buddyName)
                        .font(BT.headline)
                        .foregroundStyle(Color.ink)
                        .lineLimit(1)
                    Spacer()
                    Text(item.lastTime)
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                }

                // Desde dónde piden ayuda — mismo dato que ya muestran las
                // tarjetas de oportunidades. Sin esto, con dos ciudades
                // abiertas a la vez las conversaciones son indistinguibles.
                if let context = item.contextLine {
                    Text(context)
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                        .lineLimit(1)
                }

                HStack(alignment: .center, spacing: 4) {
                    if item.lastMessage != nil && item.isLastFromMe {
                        // Mensaje propio → "Tú:" estilo WhatsApp
                        Text("Tú:")
                            .font(BT.footnote)
                            .foregroundStyle(Color.inkMuted.opacity(0.8))
                    }
                    Text(item.lastText)
                        .font(BT.footnote)
                        // Mensaje entrante sin leer → más oscuro y con peso
                        .foregroundStyle(item.unreadCount > 0 ? Color.ink : Color.inkMuted)
                        .fontWeight(item.unreadCount > 0 ? .medium : .regular)
                        .lineLimit(1)
                    Spacer()
                    if item.unreadCount > 0 {
                        Text("\(item.unreadCount)")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, item.unreadCount > 9 ? 6 : 0)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(Color.brand)
                            .clipShape(Capsule())
                    }
                }
            }
            // Flecha centrada en la fila, no pegada a la última línea (Keyla, 19 Nov 2026).
            if item.unreadCount == 0 {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.inkMuted.opacity(0.5))
                    .frame(maxHeight: .infinity, alignment: .center)
            }
        }
    }
}

// MARK: – Synthetic Journey
// BuddyChatView requiere APIJourney — construimos uno mínimo desde JSON.

enum SyntheticJourney {
    static func make(for match: APIMatch) -> APIJourney? {
        let json: [String: Any] = [
            "id": UUID().uuidString,
            "user_id": match.travelerId,
            "status": match.status
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: json),
              let journey = try? JSONDecoder.buddy.decode(APIJourney.self, from: data)
        else { return nil }
        return journey
    }
}


/// Avatar de conexión: foto o inicial sobre sage (igual que Comunidad).
struct ConnectionAvatar: View {
    let url: String?
    let name: String
    var size: CGFloat = 48
    var body: some View {
        Circle().fill(Color.paleSage).frame(width: size, height: size)
            .overlay {
                CachedImage(urlString: url) { img in
                    img.resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
                } placeholder: {
                    Text(String(name.prefix(1)).uppercased())
                        .font(.system(size: size * 0.38, weight: .semibold))
                        .foregroundStyle(Color.brand)
                }
            }
    }
}


// MARK: – Bandeja del negocio: preguntas de los visitantes (Keyla, 20 Nov 2026)
struct BusinessInboxView: View {
    /// nil = la bandeja del VISITANTE: sus conversaciones con negocios
    /// (Keyla, 23 Nov 2026: sin buddies, Conexiones es esto).
    let business: ProtoBusiness?
    var onExplore: () -> Void = {}
    @State private var items: [BizConversation] = []
    @State private var loading = true
    @State private var errorText: String? = nil
    @State private var open: BusinessChatTarget? = nil
    @ObservedObject private var ownerPhotos = OwnerPhotoStore.shared

    var body: some View {
        Group {
            if let business, !business.isLinkedAccount {
                empty(icon: "hourglass", title: "Tu negocio está en revisión",
                      text: "Cuando lo aprobemos, aquí verás las preguntas de los visitantes.")
            } else if loading {
                BusinessInboxSkeleton()
            } else if items.isEmpty, business == nil {
                visitorEmpty
            } else if items.isEmpty, let business {
                empty(icon: "bubble.left.and.text.bubble.right", title: "Aún no hay preguntas",
                      text: errorText ?? "Cuando un visitante pregunte por \(business.name) o uno de tus productos, aparecerá aquí.")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        searchField
                        filterChips
                        let list = filtered
                        if list.isEmpty {
                            Text(query.isEmpty ? "No hay conversaciones con este filtro." : "No encontramos «\(query)».")
                                .font(.system(size: 15)).foregroundStyle(Color.inkMuted).padding(.top, 8)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(list.enumerated()), id: \.element.id) { i, c in
                                    Button {
                                        open = BusinessChatTarget(spotId: c.spotId, conversationId: c.id, title: name(c), photoUrl: ownerPhotos.businessPhoto(spotId: c.spotId, given: c.photoUrl), category: c.category, asBusiness: business != nil)
                                    } label: { row(c) }
                                    .buttonStyle(.plain)
                                    if i < list.count - 1 { Rectangle().fill(ConexionesStyle.linea).frame(height: 1) }
                                }
                            }
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 22))
                        }
                        if business == nil { tip }
                    }
                    .padding(.horizontal, Spacing.edge).padding(.top, 16).padding(.bottom, 140)
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await load() }
            }
        }
        .task(id: business?.id ?? "visitor") { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .tabReselected)) { note in
            guard note.object as? Int == AppTab.conexiones.rawValue else { return }
            loading = true   // esqueleto mientras recarga, como Inicio (Keyla, 4 Dic 2026)
            Task { async let minimo: Void = { try? await Task.sleep(nanoseconds: 600_000_000) }(); await load(); _ = await minimo; loading = false }
        }
        .navigationDestination(item: $open) { t in BusinessChatView(target: t, pushed: true) }
        // El chat se abre como pantalla nueva (no hoja que baja; Keyla, 4 Dic 2026). Al volver, recarga.
        .onChange(of: open == nil) { _, closed in if closed { Task { await load() } } }
    }

    // MARK: Lista (tablero «Conexiones · Lista»)
    @State private var query = ""
    @State private var filter = "todas"

    private func unreadCount(_ c: BizConversation) -> Int {
        if let u = c.unread { return u }
        return BizPending.pending([c], asBusiness: business != nil)
    }

    private var filtered: [BizConversation] {
        let q = query.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).trimmingCharacters(in: .whitespaces)
        return items.filter { c in
            switch filter {
            case "sinleer": if unreadCount(c) == 0 { return false }
            default: break
            }
            guard !q.isEmpty else { return true }
            let hay = [name(c), c.lastMessage ?? "", c.about ?? "", c.category ?? ""].joined(separator: " ")
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            return q.split(separator: " ").allSatisfy { hay.contains($0) }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.inkMuted)
            TextField(business == nil ? "Buscar un negocio o mensaje" : "Buscar un visitante o mensaje", text: $query)
                .font(.system(size: 15)).foregroundStyle(Color.verde900)
                .submitLabel(.search).autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkMuted) }
                    .accessibilityLabel("Borrar búsqueda")
            }
        }
        .padding(.horizontal, 16).frame(height: 48)
        .background(Color.white, in: Capsule())
    }

    private var filterChips: some View {
        let unreadTotal = items.reduce(0) { $0 + (unreadCount($1) > 0 ? 1 : 0) }
        // Solo Todas y Sin leer (Keyla, 3 Dic 2026: se quitaron Negocios y Servicios).
        let opts: [(String, String)] = [("todas", "Todas"), ("sinleer", "Sin leer")]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(opts, id: \.0) { key, label in
                    FilterPill(title: label, selected: filter == key,
                               badge: key == "sinleer" ? unreadTotal : nil) { filter = key }
                }
            }
        }
    }

    private func row(_ c: BizConversation) -> some View {
        let unread = unreadCount(c)
        let mine = c.lastSender == (business == nil ? "traveler" : "business")
        let read = mine && ConexionesStyle.isRead(lastAt: c.lastAt, readAt: c.otherReadAt)
        let sub = [c.category, c.about.map { "Sobre: \($0)" }].compactMap { $0 }.joined(separator: " · ")
        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(Color.white)
                if business == nil, let url = ownerPhotos.businessPhoto(spotId: c.spotId, given: c.photoUrl) {
                    CachedImage(urlString: url) { img in img.resizable().scaledToFill() } placeholder: { Color.paleSage }
                        .clipShape(Circle())
                } else {
                    Text(String(name(c).prefix(1))).font(.system(size: 20, weight: .bold)).foregroundStyle(Color.verde900)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paleSage, in: Circle())
                }
            }
            .frame(width: 52, height: 52)
            .task(id: c.spotId) {
                if business == nil, c.photoUrl == nil, let s = c.spotId { await ownerPhotos.loadIfNeeded(s) }
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(business == nil ? readableBusinessName(name(c)) : name(c)).font(.system(size: 16, weight: .bold)).foregroundStyle(Color.verde900).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ConexionesStyle.when(c.lastAt)).font(.system(size: 12, weight: unread > 0 ? .bold : .regular))
                        .foregroundStyle(unread > 0 ? Color.terracota600 : Color.inkMuted)
                }
                if !sub.isEmpty {
                    Text(sub).font(.system(size: 12)).foregroundStyle(Color.inkMuted).lineLimit(1)
                }
                HStack(spacing: 4) {
                    if read { ConexionesStyle.readCheck(size: 15) }
                    Text((mine ? "Tú: " : "") + (c.lastMessage ?? ""))
                        .font(.system(size: 14, weight: unread > 0 ? .semibold : .regular))
                        .foregroundStyle(unread > 0 ? Color.verde900 : Color.inkMuted).lineLimit(1)
                    Spacer(minLength: 4)
                    if unread > 0 { ConexionesStyle.badge(unread, size: 20) }
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(unread > 0 ? "\(unread) sin leer" : "")
    }

    /// Cómo empezar una conversación nueva (borde punteado, como el diseño).
    private var tip: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "text.bubble").font(.system(size: 19, weight: .medium)).foregroundStyle(Color.verde900)
            (Text("Para empezar una conversación, toca ") + Text("Escribir").bold().foregroundColor(Color.verde900)
             + Text(" o ") + Text("Preguntar").bold().foregroundColor(Color.verde900)
             + Text(" en la ficha de cualquier negocio."))
                .font(.system(size: 13)).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).foregroundStyle(Color(red: 0xCF/255, green: 0xCD/255, blue: 0xC4/255)))
        // Tocar el aviso lleva a Inicio, a la sección Negocios (Keyla, 3 Dic 2026).
        .contentShape(Rectangle())
        .onTapGesture { AppRouter.shared.openInicioNegocios() }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Abre Negocios en Inicio")
    }

    private func empty(icon: String, title: String, text: String) -> some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: icon).font(.system(size: 22)).foregroundStyle(Color.brand)
                .frame(width: 56, height: 56).background(Color.paleSage, in: Circle())
            Text(title).font(.system(.title3).weight(.bold)).foregroundStyle(Color.ink).multilineTextAlignment(.center)
            Text(text).font(BT.footnote).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
        }
        .padding(.horizontal, Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func name(_ c: BizConversation) -> String {
        business == nil ? (c.businessName ?? "Negocio") : (c.travelerName ?? "Visitante")
    }

    /// Visitante sin conversaciones: cómo empezar una.
    private var visitorEmpty: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 22)).foregroundStyle(Color.brand)
                .frame(width: 56, height: 56).background(Color.paleSage, in: Circle())
            Text("Todavía no tienes conversaciones").font(.system(.title3).weight(.bold)).foregroundStyle(Color.ink)
                .multilineTextAlignment(.center)
            Text(errorText ?? "Pregúntale a un negocio desde su página y la conversación aparecerá aquí.")
                .font(BT.footnote).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center)
            Button(action: onExplore) {
                Text("Explorar lugares").font(BT.footnoteBold).padding(.horizontal, Spacing.lg).frame(height: 44)
                    .background(Color.brand).foregroundStyle(Color.inkInverse).clipShape(Capsule())
            }
            .buttonStyle(.plain).padding(.top, Spacing.sm)
        }
        .padding(.horizontal, Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        if let business, !business.isLinkedAccount { loading = false; return }
        do {
            items = try await APIClient.shared.businessConversations(farmId: business?.id)
            BizPending.shared.update(items, asBusiness: business != nil)
            errorText = nil
        } catch {
            errorText = "No pudimos cargar las preguntas. Desliza hacia abajo para intentar de nuevo."
        }
        loading = false
    }
}

/// Conversaciones con negocios que esperan respuesta: la última palabra la
/// tiene el otro lado. Pinta el círculo rojo de Conexiones (Keyla, 25 Nov 2026).
@MainActor
final class BizPending: ObservableObject {
    static let shared = BizPending()
    @Published private(set) var count = 0

    /// En modo negocio cuenta los mensajes de visitantes; si no, las respuestas de negocios.
    static func pending(_ items: [BizConversation], asBusiness: Bool) -> Int {
        items.filter { $0.lastSender == (asBusiness ? "traveler" : "business") }.count
    }

    /// Conversaciones sin leer: el número del servidor (`unread`) cuando viene; si no,
    /// la última palabra es del otro lado. Es lo mismo que «Sin leer» en la lista.
    static func unreadConversations(_ items: [BizConversation], asBusiness: Bool) -> Int {
        items.filter { c in
            if let u = c.unread { return u > 0 }
            return c.lastSender == (asBusiness ? "traveler" : "business")
        }.count
    }

    private var items: [BizConversation] = []
    private var asBusiness = false
    /// Chats abiertos en esta sesión: ya se leyeron aunque la lista aún no se recargue.
    private var opened: Set<String> = []

    func update(_ items: [BizConversation], asBusiness: Bool) {
        self.items = items; self.asBusiness = asBusiness
        // Lo que el servidor ya da por leído deja de necesitar el ajuste local.
        opened = opened.filter { id in items.contains { $0.id == id && ($0.unread ?? 1) > 0 } }
        recount()
    }

    /// Al abrir un chat, el círculo de Conexiones baja enseguida (Keyla, 2 Dic 2026).
    func markOpened(_ conversationId: String) {
        opened.insert(conversationId)
        recount()
    }

    private func recount() {
        count = Self.unreadConversations(items.filter { !opened.contains($0.id) }, asBusiness: asBusiness)
    }

    func refresh() async {
        let biz = AccountStore.shared.active
        if let biz, !biz.isLinkedAccount { count = 0; return }
        guard let items = try? await APIClient.shared.businessConversations(farmId: biz?.id) else { return }
        update(items, asBusiness: biz != nil)
    }
}

/// Piezas compartidas de Conexiones · Lista y Chat (tableros del 1 Dic 2026).
enum ConexionesStyle {
    static let fondo = Color.lienzo
    static let linea = Color.lineaSuave
    static let leido = Color.success

    static func badge(_ n: Int, size: CGFloat) -> some View {
        Text("\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 5).frame(minWidth: size, minHeight: size)
            .background(Color.terracotta, in: Capsule())
    }

    /// Doble check verde: el otro lado ya lo leyó.
    static func readCheck(size: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Image(systemName: "checkmark").offset(x: 0)
            Image(systemName: "checkmark").offset(x: size * 0.4)
        }
        .font(.system(size: size * 0.7, weight: .bold)).foregroundStyle(leido)
        .frame(width: size * 1.1, alignment: .leading)
        .accessibilityLabel("Leído")
    }

    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        return BuddyFormat.parseISO(s)
    }

    static func isRead(lastAt: String?, readAt: String?) -> Bool {
        guard let r = parse(readAt), let l = parse(lastAt) else { return false }
        return r >= l
    }

    /// Hoy: la hora; ayer: «Ayer»; esta semana: el día; antes: la fecha.
    static func when(_ s: String?) -> String {
        guard let d = parse(s) else { return "" }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return BuddyFormat.hourMinuteES.string(from: d) }
        if cal.isDateInYesterday(d) { return "Ayer" }
        if let days = cal.dateComponents([.day], from: d, to: Date()).day, days < 7 { return BuddyFormat.weekday.string(from: d).capitalized }
        return BuddyFormat.dayShortMonth.string(from: d)
    }
}
