import SwiftUI
import AVFoundation
import MapKit
import PhotosUI
import os

// Root-cause investigation of the ~1s first-keyboard-focus delay (see KeyboardPrewarmer).
// Measures: raw tap → FocusState flips → keyboardWillShow → keyboardDidShow.
// Visible in Instruments (Points of Interest) and via the printed deltas below.
enum KeyboardTiming {
    static let signposter = OSSignposter(subsystem: "com.buddyapp.app", category: "Keyboard")
    static func now() -> Double { Date().timeIntervalSince1970 }
}

// MARK: – FEEDBACK TRACKER
// Registra localmente qué matches ya respondieron la encuesta de cierre, para
// no volver a pedirla al viajero (incluso si fue el buddy quien cerró).
enum FeedbackTracker {
    private static let key = "buddy.feedbackSubmittedMatchIds"
    static func isSubmitted(_ matchId: String) -> Bool {
        (UserDefaults.standard.array(forKey: key) as? [String])?.contains(matchId) ?? false
    }
    static func markSubmitted(_ matchId: String) {
        var ids = (UserDefaults.standard.array(forKey: key) as? [String]) ?? []
        guard !ids.contains(matchId) else { return }
        ids.append(matchId)
        UserDefaults.standard.set(ids, forKey: key)
    }
}

// MARK: – CONTACTAR BUDDY SHEET

/// Backoff exponencial con tope y jitter — compartido por ContactarBuddyView y BuddyChatView.
/// Mismo patrón que ChatStore.backoff(_:).
func sseBackoff(_ attempt: inout Int) async {
    guard !Task.isCancelled else { return }
    attempt += 1
    let capped = min(Double(attempt) * 2.0, 20.0)
    let jitter = Double.random(in: 0...1.5)
    try? await Task.sleep(nanoseconds: UInt64((capped + jitter) * 1_000_000_000))
}

struct ContactarBuddyView: View {
    /// Opcional: en el flujo de la Home aún NO existe un Trip (se crea recién
    /// cuando un buddy acepta). Cuando hay Trip se pasa; si no, basta el destino.
    var journey: APIJourney? = nil
    var destinationId: String? = nil
    var destinationName: String? = nil
    var preselectedCategory: String? = nil
    /// Si viene seteado, se crea la solicitud de inmediato (la Home ya eligió
    /// categoría/texto) → el usuario aterriza directo en "buscando", sin repetir
    /// la pantalla de categorías.
    var initialRequest: (category: String, description: String?)? = nil
    /// Llamado cuando el usuario cancela el flujo completo sin confirmar un buddy.
    /// Solo se llama en flujos initialRequest — en flujos normales el usuario vuelve
    /// al selector de categoría en lugar de cerrar la sheet.
    var onCancelled: (() -> Void)? = nil

    /// Destino efectivo: del Trip si existe, o el pasado directamente.
    private var resolvedDestinationId: String? {
        journey?.destination?.id ?? journey?.destinationId ?? destinationId
    }
    private var resolvedDestinationName: String? {
        journey?.destination?.name ?? destinationName
    }

    /// Abrir ya en la conversación (CTA del carrusel) en vez del selector
    /// clásico. Solo aplica cuando no hay match ni solicitud en curso: esos dos
    /// casos mandan siempre, porque retomar lo que existe le gana a empezar.
    var startsConversation: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var router: AppRouter
    @State private var phase: Phase = .loading

    private var effectiveUserId: String? { Session.travelerId }
    @State private var match: APIMatch?
    @State private var pollTask: Task<Void, Never>?
    @State private var sseMatchTask: Task<Void, Never>? = nil
    @State private var buddyCount: Int = 0
    @State private var activeRequestId: String? = nil   // solicitud en curso (para cancelarla)
    @State private var chosenCategory: String? = nil    // apiKey elegido, para el primer msg del chat
    /// true cuando el backend ya escaló al menos una vez — cambia el copy de la UI.
    @State private var isExpandingSearch: Bool = false
    /// La solicitud espera a que aparezca un buddy (el backend no encontró a
    /// nadie que cubra la zona y la mantiene activa hasta 24 h). nil hasta la
    /// primera respuesta de /status; mientras tanto se deduce de la zona.
    @State private var enEspera: Bool? = nil
    private var esperandoBuddy: Bool { enEspera ?? (buddyCount <= 0) }
    /// Evita que el timer y el SSE disparen pollForMatch() simultáneamente.
    @State private var isPollInFlight: Bool = false

    /// Tema elegido para PINTAR la conversación pendiente. Distinto de
    /// `chosenCategory`, que es nil para "general" porque ese caso no manda
    /// tarjeta al hilo real.
    @State private var pendingCategoryKey: String? = nil

    enum Phase: Equatable {
        /// La conversación ya empezó pero todavía no se eligió tema. No es una
        /// pantalla nueva: es el mismo chat, con el sistema guiando.
        case loading, selectCategory, composing, searching, matched, error(String)
    }

    /// Eventos de la conversación pendiente. No son estados de una máquina:
    /// son cosas que fueron pasando y quedan acumuladas en el hilo.
    private var isConversation: Bool {
        phase == .composing || phase == .searching || phase == .matched
    }

    private var pendingItems: [ChatItem] {
        // Sin tema elegido todavía no hay hilo: lo que se ve es el selector.
        guard let key = pendingCategoryKey else { return [] }
        var out: [ChatItem] = [.pendingCategory(key)]
        // Dos situaciones distintas del backend, dos textos distintos: con
        // candidatos se les está avisando; sin ellos la solicitud espera (hasta
        // 24 h) a que alguien cubra la zona. Decir "contactando" en el segundo
        // caso era falso.
        if esperandoBuddy {
            out.append(.system(
                id: "waiting",
                text: "Estamos buscando un buddy en esta zona.",
                footnote: "Ahora mismo no hay buddies disponibles, pero mantendremos tu solicitud activa y te avisaremos cuando encontremos uno."))
        } else {
            out.append(.system(
                id: "contacting",
                text: "Estamos contactando buddies en esta zona.",
                footnote: "Te avisaremos cuando alguien pueda ayudarte."))
        }
        // Se cuelga de una señal real del backend (el worker de escalado), no
        // de un temporizador inventado en el cliente.
        if isExpandingSearch {
            out.append(.system(id: "expanding", text: "Avisamos a más buddies cercanos…"))
        }
        return out
    }

    var body: some View {
        let _ = dlog("🔶 [ContactarBuddyView] body — phase=\(phase)")
        NavigationStack {
            ZStack {
                Color.canvas.ignoresSafeArea()
                switch phase {
                case .loading:        loadingView
                case .selectCategory: CategoryPickerView(buddyCount: buddyCount, preselectedCategory: preselectedCategory, destinationName: resolvedDestinationName, onStartConversation: { withAnimation(.easeOut(duration: 0.25)) { phase = .composing } }, onRequest: handleRequest)
                // Misma vista para las dos: la conversación no cambia de
                // pantalla cuando se elige el tema, solo acumula un evento más.
                case .composing, .searching:
                    PendingConversationView(
                        destinationName: resolvedDestinationName,
                        buddyCount: buddyCount,
                        items: pendingItems,
                        chosenCategory: pendingCategoryKey,
                        enEspera: esperandoBuddy,
                        onPickCategory: { key in Task { await handleRequest(category: key, description: nil) } },
                        onBack: { dismiss() },
                        onCancelRequest: pendingCategoryKey == nil ? nil : cancelSearch)
                case .matched:        chatView
                case .error(let m):   errorView(m)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if phase == .selectCategory || phase == .loading {
                        Button {
                            if initialRequest != nil { onCancelled?() }
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.inkMuted)
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            // El chat ocupa la pantalla entera. Sin esto quedaba una barra de
            // navegación vacía robando ~44pt arriba del header propio del chat
            // — algo que no pasa al abrirlo desde Conexiones, porque ahí no hay
            // NavigationStack de por medio.
            .toolbar(isConversation ? .hidden : .visible, for: .navigationBar)
        }
        .task { await checkStatus() }
        .task { await loadBuddyCount() }
        .onDisappear {
            // PRINCIPIO DE PRODUCTO: una solicitud de ayuda es persistente
            // hasta que el usuario la cierra explícitamente o un buddy la
            // atiende. Navegar entre pantallas no modifica su estado.
            //
            // Antes, salir de acá con la búsqueda en curso la cancelaba en el
            // servidor. Con la conversación como modelo mental eso es
            // inaceptable: abandonar un chat nunca puede equivaler a abandonar
            // la conversación. Salir ahora solo suelta el tracking local; la
            // solicitud sigue viva y se retoma al volver (el camino de
            // recuperación por 409 active_request_exists ya existía y es
            // justamente el que la reengancha).
            //
            // Cancelar es ahora una acción consciente: el menú ⋯ de la
            // conversación.
            dlog("🚪 [onDisappear] phase=\(phase) → soltando poll+SSE; la solicitud sigue viva")
            pollTask?.cancel()
            stopSSEMatch()
        }
        // Reconexión tras volver al primer plano: el SSE del matching cae cuando iOS
        // suspende la app. Reiniciamos el SSE y consultamos el estado de inmediato
        // (sin esperar el próximo tick del timer de 30 s).
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active, phase == .searching, let requestId = activeRequestId else { return }
            stopSSEMatch()
            startSSEMatch(requestId: requestId)
            Task { await pollForMatch() }
        }
        // Dirigido por evento: el push "¡Tienes un buddy!" llega al aceptar → consulta UNA vez.
        // El timer queda solo como red de seguridad (30 s), no como mecanismo principal.
        .onReceive(NotificationCenter.default.publisher(for: .pushReceivedForeground)) { _ in
            if phase == .searching { Task { await pollForMatch() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .pushNotificationTapped)) { _ in
            if phase == .searching { Task { await pollForMatch() } }
        }
    }

    private var loadingView: some View {
        VStack(spacing: Spacing.md) {
            Spacer()
            ProgressView().tint(Color.teal)
            Text(initialRequest != nil ? "Preparando tu búsqueda…" : "Cargando…")
                .font(BT.callout)
                .foregroundStyle(Color.inkMuted)
            Spacer()
        }
    }

    private var chatView: some View {
        Group {
            if let match { BuddyChatView(match: match, journey: journey, initialCategory: chosenCategory).equatable() }
            else { loadingView }
        }
    }

    private func errorView(_ msg: String) -> some View {
        VStack(spacing: Spacing.md) {
            Spacer()
            Image(systemName: "exclamationmark.triangle").font(.system(size: 36)).foregroundStyle(Color.sand)
            Text(msg).font(BT.callout).foregroundStyle(Color.inkMuted).multilineTextAlignment(.center).padding(.horizontal, Spacing.edge)
            Button("Reintentar") { Task { await checkStatus() } }.font(BT.footnoteBold).foregroundStyle(Color.teal)
            Spacer()
        }
    }

    // MARK: Logic

    private func loadBuddyCount() async {
        let t0 = Date()
        let destIdOpt: String? = resolvedDestinationId
        guard let destId = destIdOpt else { return }
        // Sin journey (consulta desde el Home): contar por el punto del viajero.
        let gpsCount = journey == nil ? (LocationService.current?.stableLocation ?? LocationService.current?.userLocation) : nil
        if let count = try? await APIClient.shared.fetchBuddyCount(destinationId: destId,
                                                                   lat: gpsCount?.coordinate.latitude,
                                                                   lng: gpsCount?.coordinate.longitude) {
            buddyCount = count
            dlog("⏱️ [tiempo] loadBuddyCount \(Cronometro.ms(desde: t0))ms → \(count)")
        }
    }

    /// El match ACTIVO de este viajero dentro de una lista, si hay. 'pending'
    /// = buddy recién asignado (el backend crea el match así). Función pura
    /// (sin efectos) para poder usarla tanto en la lectura inicial como en la
    /// reconciliación de segundo plano, sin duplicar el criterio.
    private func matchActivo(en matches: [APIMatch], userId: String) -> APIMatch? {
        let activeStatuses = ["pending", "accepted", "active"]
        return matches.first(where: { activeStatuses.contains($0.status ?? "") && $0.travelerId == userId })
    }

    /// Confirma contra el servidor el snapshot de cache con el que la
    /// pantalla YA se pintó. La red manda: si aparece un match activo que el
    /// snapshot no tenía, la pantalla salta al chat sola. Es lo único que
    /// puede cambiar acá — las otras ramas (retomar búsqueda, tema directo,
    /// selector) dependen de /my-request, que siempre va a la red y nunca
    /// lee de este cache, así que ya están confirmadas.
    private func reconciliarMatchesEnSegundoPlano(userId: String, tCheckStatus: Date) {
        Task {
            guard let frescos = try? await MatchingStore.shared.refresh(trigger: "contactar:checkStatus/reconciliar") else { return }
            dlog("⏱️ [tiempo] checkStatus: matches reconciliados en \(Cronometro.ms(desde: tCheckStatus))ms (\(frescos.count))")
            // Ya se resolvió por otro camino (o la pantalla se cerró) — no
            // pisar un estado más nuevo con uno más viejo, y no duplicar la
            // transición si ya estaba en .matched.
            guard phase != .matched else { return }
            guard let active = matchActivo(en: frescos, userId: userId) else { return }
            dlog("🔄 [checkStatus] reconciliación: match activo apareció id=\(active.id) → saltando al chat")
            match = active
            let cat = initialRequest?.category
            chosenCategory = (cat == nil || cat == "general") ? nil : cat
            phase = .matched
        }
    }

    private func checkStatus() async {
        phase = .loading
        // Cronometro y no un Date() propio: así se puede restar contra el
        // tap en Home (mismo reloj, "ms desde el arranque") y ver cuánto de
        // la espera es de red y cuánto es la animación de presentar la hoja.
        let tCheckStatus = Date()
        dlog("🔍 [checkStatus] arranca a los \(Cronometro.desdeArranque())ms — Session.hasSession=\(Session.hasSession) travelerId=\(Session.travelerId?.prefix(8) ?? "NIL")")
        // Ensure a Traveler session exists before doing anything.
        // On a fresh install Session.travelerId is nil — this call hits /travelers/init
        // and persists the guest JWT so all subsequent guards and API calls succeed.
        if !Session.hasSession {
            do {
                try await TravelerService.shared.ensureSession()
                await MainActor.run {
                    NotificationCenter.default.post(name: .travelerSessionCreated, object: nil)
                }
                dlog("⏱️ [tiempo] checkStatus: sesión de invitado creada en \(Cronometro.ms(desde: tCheckStatus))ms → travelerId=\(Session.travelerId?.prefix(8) ?? "NIL")")
            } catch {
                phase = .error("No se pudo iniciar sesión. Verifica tu conexión.")
                return
            }
        }
        guard let userId = effectiveUserId else { phase = .error("Sin sesión."); return }
        do {
            // my-request no depende del resultado de matches, así que va en
            // paralelo (async let) sin importar de dónde salgan los matches.
            // Si ya hay match (se vuelve abajo sin usarla), Swift cancela esa
            // tarea sola al salir del scope — no se desperdicia.
            async let myRequestTask = APIClient.shared.fetchMyRequest()

            // MatchingStore.refresh() SIEMPRE va a la red a propósito (es la
            // vía de quien está esperando un buddy activamente, ver el
            // comentario en MatchingStore). Pero esta es la PRIMERA lectura,
            // antes de que exista ninguna espera: si el snapshot en memoria
            // sigue fresco (misma ventana de 3s, nada nuevo), pintar con eso
            // ahorra los 400ms–1.2s que /matching/matches puede tardar, y la
            // red se consulta de todos modos detrás (reconciliarMatchesEnSegundoPlano)
            // para no quedarse con algo viejo.
            let matches: [APIMatch]
            if let cache = MatchingStore.shared.freshSnapshot {
                matches = cache
                dlog("⏱️ [tiempo] checkStatus: matches de CACHE en \(Cronometro.ms(desde: tCheckStatus))ms (\(matches.count))")
                reconciliarMatchesEnSegundoPlano(userId: userId, tCheckStatus: tCheckStatus)
            } else {
                matches = try await MatchingStore.shared.refresh(trigger: "contactar:checkStatus")
                dlog("⏱️ [tiempo] checkStatus: matches de RED en \(Cronometro.ms(desde: tCheckStatus))ms (\(matches.count))")
            }
            dlog("🔎 [checkStatus] userId=\(userId) — \(matches.count) match(es) recibidos")
            for m in matches {
                dlog("   • match id=\(m.id) status=\(m.status ?? "nil") travelerId=\(m.travelerId) buddyId=\(m.buddyId ?? "nil")")
            }
            if let active = matchActivo(en: matches, userId: userId) {
                dlog("✅ [checkStatus] match activo encontrado id=\(active.id) status=\(active.status ?? "nil") → abriendo chat")
                match = active
                let cat = initialRequest?.category
                chosenCategory = (cat == nil || cat == "general") ? nil : cat
                phase = .matched
                dlog("⏱️ [tiempo] checkStatus completo en \(Cronometro.ms(desde: tCheckStatus))ms → matched")
                return
            }
            dlog("⚠️ [checkStatus] NINGÚN match activo para userId=\(userId) → buscando solicitudes abiertas")
            // La encuesta pendiente la presenta RootView globalmente (en cualquier
            // tab y en tiempo real), así que aquí no hace falta detectarla.
            // La solicitud PROPIA sale de /my-request. Antes se buscaba en
            // /matching/requests/:destino, que es la lista del buddy y excluye
            // las de quien pregunta: al volver a esta pantalla nunca se
            // retomaba la búsqueda y aparecían los temas otra vez.
            let mia = try await myRequestTask
            dlog("⏱️ [tiempo] checkStatus: my-request listo en \(Cronometro.ms(desde: tCheckStatus))ms")
            if let open = mia, open.isActive {
                dlog("🔄 [checkStatus] solicitud abierta encontrada id=\(open.id) cat=\(open.category) → retomando conversación")
                activeRequestId = open.id
                isExpandingSearch = false
                enEspera = nil
                // Reconstruir la conversación al volver. Sin esto la solicitud
                // seguía viva (bien) pero el hilo se dibujaba otra vez con el
                // selector de tema, como si no hubieras pedido nada — que es
                // exactamente la frustración que el principio de persistencia
                // busca evitar.
                pendingCategoryKey = open.category
                chosenCategory = open.category == "general" ? nil : open.category
                phase = .searching; startPolling(); startSSEMatch(requestId: open.id)
                dlog("⏱️ [tiempo] checkStatus completo en \(Cronometro.ms(desde: tCheckStatus))ms → retomando búsqueda")
            } else if let seed = initialRequest {
                // La Home ya eligió → crear la solicitud directamente.
                // handleRequest() requiere phase == .selectCategory; se setea antes de llamarlo.
                dlog("⚡️ [checkStatus] initialRequest=\(seed.category) → solicitando directo")
                phase = .selectCategory
                dlog("⏱️ [tiempo] checkStatus completo en \(Cronometro.ms(desde: tCheckStatus))ms → solicitando directo")
                await handleRequest(category: seed.category, description: seed.description)
            } else {
                dlog("📋 [checkStatus] sin match ni solicitud → \(startsConversation ? "conversación" : "selector de categoría")")
                phase = startsConversation ? .composing : .selectCategory
                dlog("⏱️ [tiempo] checkStatus completo en \(Cronometro.ms(desde: tCheckStatus))ms → \(startsConversation ? "conversación" : "selector")")
            }
        } catch { phase = .error(error.localizedDescription) }
    }

    func handleRequest(category: String, description: String?) async {
        dlog("📤 [handleRequest] Session.hasSession=\(Session.hasSession) travelerId=\(Session.travelerId?.prefix(8) ?? "NIL") category=\(category)")
        guard phase == .selectCategory || phase == .composing else {
            dlog("⚠️ [handleRequest] ignorado — phase ya es \(phase)")
            return
        }
        guard let userId = effectiveUserId else {
            dlog("❌ [handleRequest] effectiveUserId=nil — session missing at request time")
            return
        }
        let destIdOpt2: String? = resolvedDestinationId
        guard let destId = destIdOpt2 else { return }
        chosenCategory = category == "general" ? nil : category
        pendingCategoryKey = category
        withAnimation(.easeOut(duration: 0.25)) { phase = .searching }
        do {
            // Activate the journey so the home hero card shows it and
            // loadData can load the associated match.
            if let j = journey, j.status == "planning" {
                do {
                    try await APIClient.shared.updateJourneyStatus(journeyId: j.id, status: "active")
                } catch {
                    dlog("⚠️ [submitRequest] updateJourneyStatus(active) falló: \(error)")
                }
            }
            // Sin journey (consulta desde el Home) el punto consultado es donde
            // está el viajero. Con journey NO: puede ser un viaje a otra ciudad
            // y el GPS apuntaría al lugar equivocado.
            let gps = journey == nil ? (LocationService.current?.stableLocation ?? LocationService.current?.userLocation) : nil
            let req = try await APIClient.shared.createHelpRequest(
                destinationId: destId, journeyId: journey?.id,
                category: category, description: description, arrivalAt: journey?.arrivalAt,
                lat: gps?.coordinate.latitude, lng: gps?.coordinate.longitude)
            activeRequestId = req.id
            isExpandingSearch = false
            enEspera = nil
            startPolling(); startSSEMatch(requestId: req.id)
        } catch APIError.activeRequestExists(let requestId) {
            // Ya había una búsqueda en curso (típicamente huérfana por un
            // dismiss anterior del modal) — RETOMARLA en vez de mostrar un
            // error sin salida. El backend manda el request_id a propósito
            // para esto (espejo de Android: ActiveRequestExists).
            guard let requestId else {
                phase = .error("Ya tienes una solicitud activa. Inténtalo en un momento.")
                return
            }
            dlog("🔁 [handleRequest] 409 active_request_exists → retomando request \(requestId)")
            activeRequestId = requestId
            isExpandingSearch = false
            enEspera = nil
            pendingCategoryKey = category
            phase = .searching
            startPolling(); startSSEMatch(requestId: requestId)
        } catch { phase = .error(error.localizedDescription) }
    }

    /// Cancela la solicitud en el servidor (DELETE) y detiene el tracking.
    /// Sin tocar navegación — la usan tanto el botón explícito de cancelar
    /// (cancelSearch, que además navega) como .onDisappear (cerrar el modal
    /// de la forma que sea — swipe, tab, back — también cuenta como cancelar).
    private func cancelActiveRequestOnServer() {
        pollTask?.cancel()
        stopSSEMatch()
        guard let rid = activeRequestId else { return }
        let capturedRid = rid
        activeRequestId = nil
        Task {
            do {
                try await APIClient.shared.cancelHelpRequest(requestId: capturedRid)
                dlog("🗑️ [cancelActiveRequestOnServer] cancelado requestId=\(capturedRid)")
            } catch {
                dlog("⚠️ [cancelActiveRequestOnServer] cancelHelpRequest falló para \(capturedRid): \(error)")
            }
        }
    }

    private func cancelSearch() {
        cancelActiveRequestOnServer()
        // Si vino de la Home (sin pasar por el selector) → cerrar y volver al
        // inicio. Si vino del selector → volver a elegir categoría.
        if initialRequest != nil {
            onCancelled?()
            dismiss()
        } else if phase == .composing || phase == .searching {
            // Cancelar desde la conversación vuelve a ESA misma pantalla, con
            // el tema sin elegir. Antes saltaba al selector viejo, que tiene
            // otro diseño y otros textos.
            pendingCategoryKey = nil
            chosenCategory = nil
            isExpandingSearch = false
            enEspera = nil
            withAnimation(.easeOut(duration: 0.25)) { phase = .composing }
        } else {
            phase = .selectCategory
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        dlog("⏱️ [startPolling] iniciado — requestId=\(activeRequestId ?? "nil")")
        pollTask = Task {
            // Primera consulta enseguida (no a los 30 s): de ella sale si la
            // solicitud espera o si ya se está avisando a buddies.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { await pollForMatch(inicial: true) }
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled else {
                    dlog("⏱️ [startPolling] tick #\(tick) cancelado tras el sleep — saliendo")
                    return
                }
                tick += 1
                dlog("⏱️ [startPolling] tick #\(tick) — llamando pollForMatch() requestId=\(activeRequestId ?? "nil")")
                await pollForMatch()
            }
            dlog("⏱️ [startPolling] loop terminado (Task.isCancelled=true) tras \(tick) ticks")
        }
    }

    private func startSSEMatch(requestId: String) {
        sseMatchTask?.cancel()
        dlog("📡 [startSSEMatch] iniciado — requestId=\(requestId)")
        sseMatchTask = Task {
            // Bucle de reconexión con backoff exponencial — igual que ChatStore.startEventStream.
            var attempt = 0
            while !Task.isCancelled {
                guard let token = Session.token else {
                    try? await Task.sleep(nanoseconds: 3_000_000_000); continue
                }
                guard let url = URL(string: "\(APIClient.shared.baseURL)/matching/request/\(requestId)/stream") else { return }

                var req = URLRequest(url: url)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                req.timeoutInterval = 300

                dlog("📡 [startSSEMatch] conectando (intento \(attempt)) requestId=\(requestId)")
                guard let (stream, _) = try? await URLSession.shared.bytes(for: req) else {
                    dlog("📡 [startSSEMatch] conexión falló (intento \(attempt)) — Task.isCancelled=\(Task.isCancelled)")
                    if Task.isCancelled { return }
                    await sseBackoff(&attempt); continue
                }

                dlog("📡 [startSSEMatch] conectado requestId=\(requestId)")
                attempt = 0   // conexión exitosa
                do {
                    for try await line in stream.lines {
                        guard !Task.isCancelled else {
                            dlog("📡 [startSSEMatch] Task.isCancelled durante el stream — saliendo")
                            return
                        }
                        if line.hasPrefix("event: matched") {
                            dlog("📡 [startSSEMatch] event: matched recibido — transicionando")
                            // El SSE es la fuente de verdad primaria: cuando confirma el match
                            // transitamos directamente, sin pasar por el guard de isPollInFlight
                            // que pertenece al camino de recuperación del timer.
                            await transitionToMatched()
                            return   // tarea completada — el match está abierto
                        } else if line.hasPrefix("data:") {
                            // Línea de datos sin event header: usamos el poll de recuperación
                            // (con guard) para no duplicar si el timer también está activo.
                            await pollForMatch()
                        }
                    }
                } catch {
                    dlog("📡 [startSSEMatch] stream terminó con error: \(error)")
                }

                dlog("📡 [startSSEMatch] stream cerrado (sin error explícito) requestId=\(requestId) — reconectando")
                await sseBackoff(&attempt)
            }
            dlog("📡 [startSSEMatch] loop de reconexión terminado (Task.isCancelled=true) requestId=\(requestId)")
        }
    }


    /// Transición directa al chat, activada SOLO por el SSE cuando confirma el match.
    /// No respeta isPollInFlight porque el SSE es el mecanismo primario — su señal
    /// debe procesarse aunque el timer de recuperación esté en vuelo.
    private func transitionToMatched() async {
        let userId = effectiveUserId
        guard let matches = try? await MatchingStore.shared.refresh(trigger: "contactar:sse") else { return }
        let activeStatuses = ["pending", "accepted", "active"]
        guard let active = matches.first(where: {
            activeStatuses.contains($0.status ?? "") && $0.travelerId == userId
        }) else { return }
        pollTask?.cancel()
        match = active
        withAnimation(.spring(response: 0.5, dampingFraction: 0.75)) { phase = .matched }
        UIAccessibility.post(notification: .announcement,
            argument: "¡Encontramos tu buddy! Conectando al chat.")
        // La tarea SSE sale por sí sola vía `return` en startSSEMatch —
        // no hace falta llamar stopSSEMatch() desde aquí.
    }

    private func stopSSEMatch() {
        dlog("📡 [stopSSEMatch] cancelando sseMatchTask (era nil=\(sseMatchTask == nil))")
        sseMatchTask?.cancel()
        sseMatchTask = nil
    }

    /// - Parameter inicial: la primera consulta, segundos después de crear o
    ///   retomar la solicitud. El backend arma la cola en segundo plano, así
    ///   que "none" ahí significa "todavía no", no "no existe".
    private func pollForMatch(inicial: Bool = false) async {
        // Un solo poll en vuelo a la vez — evita llamadas paralelas del timer y del SSE.
        guard !isPollInFlight else {
            dlog("📶 [pollForMatch] ya hay un poll en vuelo — omitido")
            return
        }
        guard let requestId = activeRequestId else {
            dlog("📶 [pollForMatch] activeRequestId=nil — omitido")
            return
        }
        isPollInFlight = true
        defer { isPollInFlight = false }

        do {
            let status = try await APIClient.shared.fetchMatchingStatus(requestId: requestId)
            dlog("📶 [pollForMatch] requestId=\(requestId) → status=\(status.status) position=\(status.position?.description ?? "nil")")
            switch status.status {

            case "matched":
                // Confirmado por el backend → recuperar el objeto completo del match.
                // Solo en este caso hacemos el segundo fetch (fetchMatches); durante
                // el estado "searching" basta con el endpoint de estado (barato).
                let userId = effectiveUserId
                let matches = try await MatchingStore.shared.refresh(trigger: "buddyPolling")
                let activeStatuses = ["pending", "accepted", "active"]
                if let active = matches.first(where: {
                    activeStatuses.contains($0.status ?? "") && $0.travelerId == userId
                }) {
                    pollTask?.cancel()
                    stopSSEMatch()
                    match = active
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.75)) { phase = .matched }
                    UIAccessibility.post(notification: .announcement,
                        argument: "¡Encontramos tu buddy! Conectando al chat.")
                }

            case "waiting":
                // Sin buddies que cubran la zona: la solicitud sigue activa y
                // el backend vuelve a buscar solo. Se sigue consultando.
                enEspera = true

            case "searching":
                enEspera = false
                // El backend escala lazy si el candidato actual expiró.
                // position > 1 significa que ya estamos en el segundo candidato o más.
                if let pos = status.position { isExpandingSearch = pos > 1 }

            case "failed":
                // Se agotaron todos los candidatos del Top-N.
                pollTask?.cancel()
                stopSSEMatch()
                // Si es un flujo pioneer (desde home sin buddies), navegar a Tu trip
                if initialRequest != nil {
                    dismiss()
                    await MainActor.run { router.openMyTrips() }
                } else {
                    phase = .error("No encontramos un buddy disponible en este momento. Intenta de nuevo en unos minutos.")
                }

            case "cancelled":
                // El viajero (u operador) canceló la solicitud desde otro dispositivo.
                pollTask?.cancel()
                stopSSEMatch()
                phase = .selectCategory

            default:
                if inicial {
                    dlog("📶 [pollForMatch] primera consulta sin cola todavía — espero al siguiente tick")
                    break
                }
                // "none" → la cola no existe (solicitud inválida o borrada).
                // Tratamos como si no hubiera solicitud activa → volver al selector.
                pollTask?.cancel()
                stopSSEMatch()
                activeRequestId = nil
                phase = .selectCategory
            }
        } catch {
            dlog("⚠️ [pollForMatch] consulta falló, reintento en el siguiente tick: \(error)")
        }
    }
}

// MARK: – MESSAGE BUBBLE

struct BuddyMessageBubble: View {
    let message: APIMessage
    let isMe: Bool
    // Closure replaces @Environment(\.dismiss): DismissAction is non-Equatable,
    // so @Environment(\.dismiss) causes SwiftUI to bypass .equatable() and call
    // body on every parent re-render (inputFocused, GPS refresh, etc.).
    // Stored as a closure so == ignores it → equatable check uses only message.id+isMe.
    let onDismissSheet: (() -> Void)?

    // Phase 4: static formatters — DateFormatter and NSRegularExpression are
    // expensive to initialise (~0.5 ms each). Previously created per-bubble per
    // render; with 30 messages and frequent parent re-renders (every keystroke,
    // every SSE tick) this added up noticeably.
    // Not private so BuddyChatView.dateSeparator() — which now lives in
    // BuddyChatView.swift — can access dateSepFormatter without duplication.
    fileprivate static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.timeStyle = .short; return f
    }()
    static let dateSepFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_PE")
        f.dateFormat = "EEEE · H:mm"
        return f
    }()
    private static let urlRegex: NSRegularExpression? =
        try? NSRegularExpression(pattern: #"https?://[^\s]+"#, options: .caseInsensitive)

    // ── Rendering audit (DEBUG only) ──────────────────────────────────────────
    // Tracks how many times each bubble's body is recomputed and when it first
    // appears (onAppear = virtualization check).
    // Check the console after opening a chat to see:
    //   🔵 [render] body eval — tells you which state change caused the re-render
    //   👁 [virtual] onAppear — tells you how many cells LazyVStack actually mounted
    // If onAppear fires for all N messages at once, LazyVStack is NOT virtualizing.
    // If it fires only for ~10–15 (the visible viewport), virtualization is correct.
    #if DEBUG
    fileprivate static var _bodyEvals = 0
    static var _appears   = 0
    #endif

    var body: some View {
        #if DEBUG
        let _ = {
            BuddyMessageBubble._bodyEvals += 1
            // If you see this firing on every inputFocused/GPS update after the fix,
            // uncomment _printChanges() to see exactly which property changed:
            // Self._printChanges()
            dlog("🔵 [render] bubble body eval #\(BuddyMessageBubble._bodyEvals) id=\(message.id.prefix(6))")
        }()
        #endif

        let isAudio    = message.type == "audio" || message.type == "audio_message"
        let isImage    = message.type == "image" && message.imageUrl != nil
        let isLocation = message.content?.hasPrefix("location:") == true
        let isPlace    = message.content?.hasPrefix("place:") == true
        let isCategory = message.content?.hasPrefix("category_card:") == true

        let timeStr = message.createdAt.map { shortTime($0) }

        return HStack(spacing: 0) {
            if isMe { Spacer(minLength: 56) }

            VStack(alignment: isMe ? .trailing : .leading, spacing: 2) {
                if isAudio, let url = message.audioUrl {
                    AudioPlayerBubble(audioUrl: url, isMe: isMe, timeStr: timeStr)
                } else if isImage, let url = message.imageUrl {
                    // Image: time overlaid bottom-right inside image
                    ZStack(alignment: .bottomTrailing) {
                        imageBubble(url: url)
                        if let t = timeStr {
                            Text(t)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.35))
                                .clipShape(Capsule())
                                .padding(6)
                        }
                    }
                } else if isCategory, let content = message.content {
                    categoryCard(content: content, isMe: isMe)
                    // Cards keep time below (compact)
                    if let t = timeStr {
                        Text(t).font(.system(size: 11)).foregroundStyle(Color.inkMuted).padding(.horizontal, 2)
                    }
                } else if isPlace, let content = message.content {
                    placeCard(content: content)
                    if let t = timeStr {
                        Text(t).font(.system(size: 11)).foregroundStyle(Color.inkMuted).padding(.horizontal, 2)
                    }
                } else if isLocation, let content = message.content {
                    locationCard(content: content)
                    if let t = timeStr {
                        Text(t).font(.system(size: 11)).foregroundStyle(Color.inkMuted).padding(.horizontal, 2)
                    }
                } else {
                    // Text bubble: time embedded inside, bottom-right
                    textBubble(timeStr: timeStr)
                }
            }

            if !isMe { Spacer(minLength: 56) }
        }
    }

    private func textBubble(timeStr: String?) -> some View {
        // Restyle 19 Nov 2026 (Keyla): 16pt como el resto de la app, y la hora
        // nunca se monta sobre el texto: si cabe va al lado, si no, debajo.
        let fuente = Font.system(.callout)
        let texto = Text(linkedText(message.content ?? ""))
            .font(fuente)
            .foregroundStyle(isMe ? Color.white : Color.ink)
            .tint(isMe ? Color.white.opacity(0.85) : Color.brand)
            .environment(\.openURL, OpenURLAction { url in
                UIApplication.shared.open(url)
                return .handled
            })
            .fixedSize(horizontal: false, vertical: true)
        let hora = Text(timeStr ?? "")
            .font(.system(size: 11))
            .foregroundStyle(isMe ? Color.white.opacity(0.7) : Color.inkMuted)
            .fixedSize()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                texto.fixedSize()
                if timeStr != nil { hora }
            }
            VStack(alignment: .trailing, spacing: 2) {
                texto.frame(maxWidth: .infinity, alignment: .leading)
                if timeStr != nil { hora }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(isMe ? Color.brand : Color.surface)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(isMe ? 0 : 0.05), radius: 3, y: 1)
    }

    private func imageBubble(url: String) -> some View {
        CachedImage(urlString: url) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(Color.groupedBg)
                ProgressView().tint(Color.inkMuted)
            }
        }
        .frame(width: 220, height: 220)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func categoryCard(content: String, isMe: Bool = false) -> some View {
        // Reusa la misma tarjeta de la espera (CategoryCardBubble): un solo diseño.
        CategoryCardBubble(key: String(content.dropFirst("category_card:".count)), isMe: isMe)
    }

    private func placeCard(content: String) -> some View {
        let raw   = content.dropFirst("place:".count)
        let parts = raw.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
        let lat   = Double(parts.count > 0 ? parts[0] : "") ?? 0
        let lng   = Double(parts.count > 1 ? parts[1] : "") ?? 0
        let name  = parts.count > 2 ? String(parts[2]) : "Lugar"
        let addr  = parts.count > 3 ? String(parts[3]) : ""

        return Button {
            AppRouter.shared.openPlace(lat: lat, lng: lng, name: name)
            onDismissSheet?()
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.teal.opacity(0.12))
                        .frame(width: 42, height: 42)
                    LocationPin(size: 21)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.teal)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Locación sugerida")
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                    Text(name)
                        .font(BT.footnoteBold)
                        .foregroundStyle(Color.ink)
                        .lineLimit(2)
                    Text("Ver en el mapa")
                        .font(BT.caption1)
                        .foregroundStyle(Color.teal)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.inkMuted)
            }
            .padding(14)
            .background(Color.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.border, lineWidth: 1))
            .frame(maxWidth: 260, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Locación sugerida: \(name)")
        .accessibilityHint("Abre en Maps")
    }

    private func locationCard(content: String) -> some View {
        let coords = content.dropFirst("location:".count).split(separator: ",")
        let lat = Double(coords.first ?? "") ?? 0
        let lng = Double(coords.last  ?? "") ?? 0
        let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
        let region = MKCoordinateRegion(center: coord,
                                        span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01))

        return Button {
            if let url = URL(string: "maps://?ll=\(lat),\(lng)&q=Mi+ubicación") {
                UIApplication.shared.open(url)
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                BuddyMap(camera: .constant(.region(region)),
                         pins: [.dot(id: "yo", coordinate: coord, label: "Mi ubicación actual")],
                         showsUserLocation: false, interactive: false)
                .frame(width: 240, height: 130)
                .allowsHitTesting(false) // el toque es del botón: abre Mapas

                HStack(spacing: 6) {
                    Image(systemName: "location.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.teal)
                    Text("Mi ubicación actual")
                        .font(BT.footnoteBold)
                        .foregroundStyle(Color.ink)
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.inkMuted)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.surface)
            }
            .frame(width: 240)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ubicación compartida")
        .accessibilityHint("Abre en Maps")
    }

    private func linkedText(_ raw: String) -> AttributedString {
        var attr = AttributedString(raw)
        let nsRaw = raw as NSString
        BuddyMessageBubble.urlRegex?.enumerateMatches(
            in: raw, range: NSRange(location: 0, length: nsRaw.length)
        ) { match, _, _ in
            guard let range = match?.range,
                  let swiftRange = Range(range, in: raw),
                  let url = URL(string: String(raw[swiftRange])) else { return }
            if let attrRange = Range(swiftRange, in: attr) {
                attr[attrRange].link = url
                attr[attrRange].underlineStyle = .single
            }
        }
        return attr
    }

    private func shortTime(_ d: Date) -> String {
        BuddyMessageBubble.timeFormatter.string(from: d)
    }
}

// Equatable conformance for .equatable() — SwiftUI skips body re-evaluation
// when the parent re-renders but the bubble's message content hasn't changed.
// Messages are immutable once sent: same id → same content, same isMe → same layout.
// onDismissSheet is intentionally excluded: it's a new closure each parent render
// but DismissAction (its source) is stable for the sheet lifetime. Excluding it
// keeps == returning true so body stays blocked on every parent re-render.
extension BuddyMessageBubble: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message.id == rhs.message.id && lhs.isMe == rhs.isMe
    }
}

// MARK: – MessageBubble alias (for legacy use)
typealias MessageBubble = BuddyMessageBubble

// MARK: – Audio Recorder Service

@MainActor
final class AudioRecorderVM: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published var isRecording  = false
    @Published var isUploading  = false
    @Published var seconds      = 0
    @Published var cancelled    = false

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var fileURL: URL?

    func requestPermission() async -> Bool {
        await withCheckedContinuation { cont in
            AVAudioSession.sharedInstance().requestRecordPermission { cont.resume(returning: $0) }
        }
    }

    func start() async -> Bool {
        let permOk = await requestPermission()
        dlog("🎙️ [recVM] start() — permission=\(permOk)")
        guard permOk else { return false }
        let session = AVAudioSession.sharedInstance()
        let currentCategory = session.category
        let currentMode = session.mode
        dlog("🎙️ [recVM] AVAudioSession before setCategory — category=\(currentCategory.rawValue) mode=\(currentMode.rawValue)")
        do {
            // .mixWithOthers prevents the session from interrupting the system audio
            // (keyboard click sounds etc.) which would otherwise resign the TextField's
            // first-responder and collapse the input bar mid-gesture.
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers])
            try session.setActive(true)
            dlog("🎙️ [recVM] AVAudioSession activated ✓")
        } catch {
            dlog("🎙️ [recVM] AVAudioSession error: \(error)")
        }

        // Listen for interruptions (phone call, etc.)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification, object: session
        )

        let dir = FileManager.default.temporaryDirectory
        fileURL = dir.appendingPathComponent("audio_\(Date().timeIntervalSince1970).m4a")

        let settings: [String: Any] = [
            AVFormatIDKey:             Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey:           44100,
            AVNumberOfChannelsKey:     1,
            AVEncoderAudioQualityKey:  AVAudioQuality.high.rawValue
        ]
        guard let url = fileURL,
              let rec = try? AVAudioRecorder(url: url, settings: settings) else {
            dlog("🎙️ [recVM] AVAudioRecorder init failed — url=\(fileURL?.lastPathComponent ?? "nil")")
            return false
        }
        recorder = rec
        recorder?.delegate = self
        let started = rec.record()
        dlog("🎙️ [recVM] rec.record() → \(started)")
        isRecording = true; seconds = 0; cancelled = false

        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.seconds += 1 }
        }
        return true
    }

    func stop() -> URL? {
        dlog("🎙️ [recVM] stop() — isRecording=\(isRecording) cancelled=\(cancelled) secs=\(seconds)")
        NotificationCenter.default.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
        timer?.invalidate(); timer = nil
        recorder?.stop(); recorder = nil
        isRecording = false
        let result = cancelled ? nil : fileURL
        dlog("🎙️ [recVM] stop() → returning \(result?.lastPathComponent ?? "nil (cancelled)")")
        return result
    }

    func cancel() {
        dlog("🎙️ [recVM] cancel() — isRecording=\(isRecording) secs=\(seconds)")
        guard isRecording || recorder != nil else {
            dlog("🎙️ [recVM] cancel() — already stopped, ignoring")
            return
        }
        NotificationCenter.default.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
        cancelled = true
        timer?.invalidate(); timer = nil
        recorder?.stop(); recorder = nil
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
        fileURL = nil
        isRecording = false
    }

    // Interruption (phone call, siri, background) → cancel cleanly
    @objc private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        dlog("🎙️ [recVM] AVAudioSession interruption — type=\(type == .began ? "began" : "ended") isRecording=\(isRecording)")
        guard type == .began else { return }
        Task { @MainActor in self.cancel() }
    }

    // AVAudioRecorderDelegate: recording stopped externally
    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        dlog("🎙️ [recVM] audioRecorderDidFinishRecording — success=\(flag) isRecording=\(isRecording)")
        if !flag { Task { @MainActor in self.cancel() } }
    }

    // Upload to buddy-core storage proxy (multipart)
    // El endpoint /audio ya crea el registro en DB y devuelve el APIMessage completo
    func upload(fileURL: URL, matchId: String, clientMessageId: String) async throws -> APIMessage {
        isUploading = true
        defer { isUploading = false }

        let endpoint = "\(APIClient.shared.baseURL)/messages/\(matchId)/audio"
        guard let url = URL(string: endpoint) else { throw URLError(.badURL) }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        let boundary = "Boundary-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let token = Session.token {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let audioData = try Data(contentsOf: fileURL)
        var body = Data()
        // client_message_id enables deterministic storage path on the backend.
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"client_message_id\"\r\n\r\n".data(using: .utf8)!)
        body.append(clientMessageId.data(using: .utf8)!)
        body.append("\r\n".data(using: .utf8)!)
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"audio\"; filename=\"audio.m4a\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/mp4\r\n\r\n".data(using: .utf8)!)
        body.append(audioData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 201 else {
            throw URLError(.badServerResponse)
        }
        // El servidor devuelve el APIMessage ya creado — lo parseamos directamente
        return try JSONDecoder.buddy.decode(APIMessage.self, from: data)
    }
}

// MARK: – Audio Player Bubble

@MainActor
final class AudioPlayerVM: ObservableObject {
    @Published var isPlaying  = false
    @Published var progress   = 0.0
    @Published var duration   = 0.0
    /// true only while the AVAsset duration is being resolved after the first tap.
    /// Starts false so the bubble renders immediately without a spinner on appear.
    @Published var isLoading  = false
    @Published var hasError   = false

    // Nil until the user first taps play. This is the lazy-load sentinel —
    // no AVPlayer, AVAudioSession, or time observers exist before that point.
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    // MARK: – Public API

    /// Call this from the play button. On first call it loads the AVPlayer and
    /// starts playback automatically. On subsequent calls it toggles play/pause.
    func play(urlString: String) {
        if player == nil {
            loadAndPlay(urlString: urlString)
        } else {
            togglePlay()
        }
    }

    func seek(to ratio: Double) {
        guard let player, duration > 0 else { return }
        player.seek(to: CMTime(seconds: ratio * duration, preferredTimescale: 600))
        progress = ratio
    }

    // MARK: – Private

    private func loadAndPlay(urlString: String) {
        guard !isLoading else { return }
        guard let url = URL(string: urlString) else { hasError = true; return }

        isLoading = true
        let item = AVPlayerItem(url: url)
        let p    = AVPlayer(playerItem: item)
        player   = p

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)

        // Resolve duration, then start playback
        Task {
            do {
                let dur = try await item.asset.load(.duration)
                if dur.isValid && !dur.isIndefinite { duration = CMTimeGetSeconds(dur) }
                isLoading = false
                p.play()
                isPlaying = true
            } catch {
                isLoading = false
                hasError  = true
            }
        }

        // Time observer — 50 ms interval, only active while this instance is alive
        let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self, let dur = self.player?.currentItem?.duration,
                  dur.isValid, !dur.isIndefinite else { return }
            let total = CMTimeGetSeconds(dur)
            if self.duration == 0 { self.duration = total }
            self.progress = total > 0 ? CMTimeGetSeconds(time) / total : 0
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            self?.isPlaying = false
            self?.progress  = 0
            self?.player?.seek(to: .zero)
        }
    }

    private func togglePlay() {
        guard let player else { return }
        isPlaying ? player.pause() : player.play()
        isPlaying.toggle()
    }

    deinit {
        if let obs = timeObserver { player?.removeTimeObserver(obs) }
        if let obs = endObserver  { NotificationCenter.default.removeObserver(obs) }
    }
}

// Waveform pattern — 26 bars, reduced from 30 for a cleaner look
private let waveHeights: [CGFloat] = [4,7,12,6,14,9,17,11,6,13,9,16,5,11,8,13,6,14,8,11,5,9,15,7,11,6]

struct AudioPlayerBubble: View {
    let audioUrl: String
    let isMe: Bool
    var timeStr: String? = nil

    @StateObject private var vm = AudioPlayerVM()

    // Color aliases
    private var bubbleBg:   Color { isMe ? Color.teal  : Color.surface }
    private var playFg:     Color { isMe ? Color.teal  : Color.white }
    private var playBg:     Color { isMe ? Color.white : Color.ink }
    private var waveActive: Color { isMe ? Color.white : Color.teal }
    private var waveIdle:   Color { isMe ? Color.white.opacity(0.3) : Color.inkMuted.opacity(0.25) }
    private var metaFg:     Color { isMe ? Color.white.opacity(0.6) : Color.inkMuted }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {

            // ── Play / Pause / Loading / Error — circular button ────
            // vm.play() loads the AVPlayer lazily on first tap (Phase 3):
            // no AVPlayer/AVAudioSession/timer is created until the user taps here.
            Button { vm.play(urlString: audioUrl) } label: {
                ZStack {
                    Circle().fill(playBg).frame(width: 36, height: 36)
                    if vm.isLoading {
                        ProgressView()
                            .tint(playFg)
                            .scaleEffect(0.65)
                    } else if vm.hasError {
                        Image(systemName: "exclamationmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(playFg)
                    } else {
                        Image(systemName: vm.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(playFg)
                            .offset(x: vm.isPlaying ? 0 : 1)
                    }
                }
            }
            .disabled(vm.hasError)
            .animation(.easeInOut(duration: 0.15), value: vm.isPlaying)
            .animation(.easeInOut(duration: 0.15), value: vm.isLoading)

            // ── Waveform + meta row ─────────────────────────────────
            VStack(alignment: .leading, spacing: 5) {

                // Waveform — fills available width via GeometryReader
                GeometryReader { geo in
                    let barCount   = waveHeights.count
                    let barGap: CGFloat = 2
                    let barW = (geo.size.width - CGFloat(barCount - 1) * barGap) / CGFloat(barCount)
                    let totalW = geo.size.width

                    ZStack(alignment: .leading) {
                        HStack(alignment: .center, spacing: barGap) {
                            ForEach(0..<barCount, id: \.self) { i in
                                let passed = Double(i) / Double(barCount) < vm.progress
                                Capsule()
                                    .fill(passed ? waveActive : waveIdle)
                                    .frame(width: max(barW, 1.5), height: waveHeights[i])
                                    .animation(.easeOut(duration: 0.08), value: vm.progress)
                            }
                        }
                        // Scrub dot
                        Circle()
                            .fill(waveActive)
                            .frame(width: 10, height: 10)
                            .shadow(color: waveActive.opacity(0.35), radius: 2)
                            .offset(x: max(0, min(totalW * vm.progress - 5, totalW - 10)))
                            .animation(.easeOut(duration: 0.08), value: vm.progress)
                    }
                    .frame(width: totalW, height: 20)
                    .contentShape(Rectangle())
                    // simultaneousGesture lets the parent ScrollView receive the touch in
                    // parallel — it does NOT block vertical scroll. The directional guard
                    // ignores gestures that are more vertical than horizontal so the user
                    // can scroll the chat even when starting the drag over the waveform.
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { v in
                                guard abs(v.translation.width) > abs(v.translation.height) else { return }
                                vm.seek(to: max(0, min(1, v.location.x / totalW)))
                            }
                    )
                }
                .frame(height: 20)

                // Duration (left) · message time (right)
                HStack(spacing: 0) {
                    Text(vm.isLoading ? "—:——" : fmt(vm.isPlaying ? vm.progress * vm.duration : vm.duration))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(metaFg)
                    if let t = timeStr {
                        Spacer(minLength: 8)
                        Text(t)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(metaFg)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(bubbleBg)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .frame(minWidth: 180, maxWidth: 260)
        // Phase 3: no .task here — AVPlayer is created lazily on first tap.
    }

    private func fmt(_ s: Double) -> String {
        guard s.isFinite, s > 0 else { return "0:00" }
        let t = Int(s); return "\(t/60):\(String(format: "%02d", t%60))"
    }
}

// MARK: – Keyboard Pre-warmer
// Pays the iOS keyboard subsystem lazy-init cost (300–800ms on first becomeFirstResponder
// in a process lifetime) during the chat's own appear transition — when the user is
// already reading messages and has not yet tapped the text field.
//
// Design rationale (measured 2026-06-30):
//   tap→willShow on cold process (simulator) ≈ 116ms → scales to ~400–800ms on device.
//   Prewarming here hides that cost inside the ~1s chat-open transition, so the first
//   tap feels instant without affecting any other screen.
//
// Why inputView = UIView() instead of alpha = 0:
//   alpha = 0 hides the UITextField but NOT the system keyboard window (a separate
//   UIWindow managed by UIKit). inputView = UIView() replaces the keyboard UI with a
//   zero-size empty view — UIKit still initialises the text input service (paying the
//   init cost) but shows nothing to the user.
//
// Why here, not InicioView:
//   InicioView has no knowledge of whether the user will open a chat. Putting keyboard
//   init in the Home screen breaks architectural separation of concerns. BuddyChatView
//   knows a text field is imminent — it is the right owner of this responsibility.
struct KeyboardPrewarmer: UIViewRepresentable {
    // Once per process is enough — subsequent calls cost < 1ms (keyboard already ready).
    private static var hasWarmed = false

    func makeUIView(context: Context) -> UITextField {
        let tf = UITextField()
        tf.inputView = UIView()   // replaces keyboard window with empty UIView (0 px, invisible)
        guard !KeyboardPrewarmer.hasWarmed else {
            dlog("⌨️ [prewarmer] already warmed — skipping")
            return tf
        }
        KeyboardPrewarmer.hasWarmed = true
        // Delay 0: BuddyChatView just appeared — user is reading messages, not yet typing.
        // No need to defer further; the text-input service init runs in the background.
        DispatchQueue.main.async {
            let ok = tf.becomeFirstResponder()
            dlog("⌨️ [prewarmer] becomeFirstResponder → \(ok) (inputView=UIView, zero visual artifact)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                tf.resignFirstResponder()
                dlog("⌨️ [prewarmer] done — keyboard subsystem ready for first tap")
            }
        }
        return tf
    }
    func updateUIView(_ uiView: UITextField, context: Context) {}
}

// MARK: – Close Cycle Card

struct CloseCycleCard: View {
    let buddyName: String
    /// true si el usuario actual es quien AYUDA (buddy). Cambia el tono del copy.
    var isHelper: Bool = false
    let onClose: () -> Void
    let onKeepOpen: () -> Void

    private var title: String {
        isHelper ? "¿Pudiste ayudar a \(buddyName)?"
                 : "¿pudimos cerrar tu duda?"
    }
    private var subtitle: String {
        isHelper ? "Si ya resolviste su duda, cierra el apoyo. Podrás recibir nuevas solicitudes."
                 : "Si todo está resuelto, cierra la ayuda para que \(buddyName) pueda apoyar a otro viajero."
    }
    private var closeLabel: String { isHelper ? "Sí, resuelto" : "Sí, gracias" }
    private var keepLabel:  String { isHelper ? "Seguimos en eso" : "Tengo otra pregunta" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.ink)
                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button(action: onClose) {
                    Text(closeLabel)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.ink)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button(action: onKeepOpen) {
                    Text(keepLabel)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color.ink)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.canvas)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(Spacing.md)
        .background(Color.sandLight.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.border, lineWidth: 1))
    }
}

// MARK: – TOAST MODIFIER

extension View {
    func toast(isPresented: Binding<Bool>, message: String) -> some View {
        self.overlay(alignment: .bottom) {
            if isPresented.wrappedValue {
                Text(message)
                    .font(BT.callout)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Color.ink.opacity(0.9))
                    .clipShape(Capsule())
                    .padding(.bottom, 100)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                            withAnimation { isPresented.wrappedValue = false }
                        }
                    }
            }
        }
        .animation(.spring(response: 0.4), value: isPresented.wrappedValue)
    }
}

// MARK: – REPORT USER SHEET

struct ReportUserSheet: View {
    let buddyName: String
    let matchId: String
    let reportedUserId: String
    let onDone: () -> Void

    @State private var selectedReason: String? = nil
    @State private var details = ""
    @State private var isSending = false
    @Environment(\.dismiss) private var dismiss

    private let reasons: [(String, String, String)] = [
        ("harassment",            "Acoso o amenazas",             "exclamationmark.triangle"),
        ("commercial_pressure",   "Presión comercial",            "dollarsign.circle"),
        ("fake_profile",          "Perfil falso o suplantación",  "person.fill.questionmark"),
        ("inappropriate_content", "Contenido inapropiado",        "eye.slash"),
        ("safety_concern",        "Preocupación de seguridad",    "shield.slash"),
        ("spam",                  "Spam o publicidad",            "envelope.badge"),
        ("other",                 "Otro motivo",                  "ellipsis.circle"),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("¿Por qué reportas a \(buddyName)?")
                        .font(BT.title2)
                        .foregroundStyle(Color.ink)
                        .padding(.top, 8)

                    VStack(spacing: 8) {
                        ForEach(reasons, id: \.0) { key, label, icon in
                            Button {
                                selectedReason = key
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: icon)
                                        .font(.system(size: 16))
                                        .foregroundStyle(selectedReason == key ? Color.sand : Color.inkMuted)
                                        .frame(width: 24)
                                    Text(label)
                                        .font(BT.callout)
                                        .foregroundStyle(Color.ink)
                                    Spacer()
                                    if selectedReason == key {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(Color.sand)
                                    }
                                }
                                .padding(14)
                                .background(selectedReason == key ? Color.sand.opacity(0.08) : Color.surface)
                                .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                                .overlay(RoundedRectangle(cornerRadius: Radius.md).stroke(
                                    selectedReason == key ? Color.sand : Color.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Detalles adicionales (opcional)")
                            .font(BT.caption1)
                            .foregroundStyle(Color.inkMuted)
                        TextField("Cuéntanos qué ocurrió…", text: $details, axis: .vertical)
                            .font(BT.callout)
                            .lineLimit(4, reservesSpace: true)
                            .padding(12)
                            .background(Color.surface)
                            .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                            .overlay(RoundedRectangle(cornerRadius: Radius.md).stroke(Color.border, lineWidth: 1))
                    }

                    Text("Tu reporte es confidencial. El equipo de Buddy lo revisará en menos de 24 horas.")
                        .font(BT.caption1)
                        .foregroundStyle(Color.inkMuted)
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, Spacing.edge)
            }
            .background(Color.canvas)
            .navigationTitle("Reportar usuario")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                        .foregroundStyle(Color.inkMuted)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await sendReport() }
                    } label: {
                        if isSending {
                            ProgressView().tint(Color.sand)
                        } else {
                            Text("Enviar").fontWeight(.semibold).foregroundStyle(Color.sand)
                        }
                    }
                    .disabled(selectedReason == nil || isSending)
                }
            }
        }
    }

    private func sendReport() async {
        guard let reason = selectedReason else { return }
        isSending = true
        try? await APIClient.shared.reportUser(
            reportedUserId: reportedUserId,
            reason: reason,
            details: details.isEmpty ? nil : details,
            matchId: matchId
        )
        isSending = false
        onDone()
    }
}

// MARK: – CLOSE FEEDBACK SHEET

struct CloseFeedbackSheet: View {
    let buddyName: String
    let buddyAvatarUrl: String?
    /// true → encuesta obligatoria (el buddy cerró): sin X ni swipe.
    /// false → el viajero la inició: puede descartarla.
    var isMandatory: Bool = false
    let onClose: (_ feeling: String, _ pressure: String) -> Void
    let onDismiss: () -> Void

    private let feelings = ["cómoda", "bienvenida", "inspirada", "segura", "neutral", "incómoda"]
    private let pressures = ["nunca", "un poco", "mucha"]

    // Preseleccionados para facilitar: la mayoría cierra sin fricción.
    @State private var selectedFeeling: String? = "cómoda"
    @State private var selectedPressure: String? = "nunca"

    var body: some View {
        VStack(spacing: 0) {
            // Pull indicator
            Capsule()
                .fill(Color.secondary.opacity(0.3))
                .frame(width: 36, height: 4)
                .padding(.top, 10)
                .padding(.bottom, 20)

            // Avatar
            ZStack {
                Circle()
                    .fill(Color.sandLight)
                    .frame(width: 72, height: 72)
                    .overlay {
                        if let urlStr = buddyAvatarUrl, let url = URL(string: urlStr) {
                            AsyncImage(url: url) { img in img.resizable().scaledToFill() }
                                placeholder: { Color.sandLight }
                                .clipShape(Circle())
                        } else {
                            Image(systemName: "person.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(Color.sand)
                        }
                    }
            }
            .overlay(Circle().stroke(Color.white, lineWidth: 3))
            .shadow(color: .black.opacity(0.1), radius: 8, y: 3)
            .padding(.bottom, 20)

            Group {
                Text("Tu momento con ")
                    .font(BT.title2)
                + Text(buddyName.capitalized)
                    .font(BT.title2)
                    .foregroundColor(Color.sand)
            }
            .multilineTextAlignment(.center)
            Text("Dos cosas rápidas antes de cerrar.")
                .font(BT.footnote)
                .foregroundStyle(Color.inkMuted)
                .padding(.top, 4)
                .padding(.bottom, 24)

            // Feeling question
            VStack(spacing: 14) {
                Group {
                    Text("¿cómo te ")
                    + Text("sintió").foregroundColor(Color.sand)
                    + Text(" este momento?")
                }
                .font(.system(size: 16, weight: .medium))
                .multilineTextAlignment(.center)

                let columns = [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())]
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(feelings, id: \.self) { f in
                        Button { selectedFeeling = f } label: {
                            Text(f)
                                .font(.system(size: 14, weight: selectedFeeling == f ? .semibold : .regular))
                                .foregroundStyle(selectedFeeling == f ? .white : Color.ink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(selectedFeeling == f ? Color.sand : Color.surface)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(Color.border, lineWidth: selectedFeeling == f ? 0 : 1))
                        }
                        .buttonStyle(.plain)
                        .animation(.spring(response: 0.25), value: selectedFeeling)
                    }
                }
            }
            .padding(.bottom, 24)

            // Pressure question
            VStack(spacing: 14) {
                Group {
                    Text("¿sentiste ")
                    + Text("presión").foregroundColor(Color.sand)
                    + Text(" comercial?")
                }
                .font(.system(size: 16, weight: .medium))
                .multilineTextAlignment(.center)

                HStack(spacing: 10) {
                    ForEach(pressures, id: \.self) { p in
                        Button { selectedPressure = p } label: {
                            Text(p)
                                .font(.system(size: 14, weight: selectedPressure == p ? .semibold : .regular))
                                .foregroundStyle(selectedPressure == p ? .white : Color.ink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(selectedPressure == p ? Color.sand : Color.surface)
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(Color.border, lineWidth: selectedPressure == p ? 0 : 1))
                        }
                        .buttonStyle(.plain)
                        .animation(.spring(response: 0.25), value: selectedPressure)
                    }
                }

                Text("\(buddyName) nunca verá una calificación — solo cómo te sentiste.")
                    .font(BT.caption1)
                    .foregroundStyle(Color.inkMuted)
                    .multilineTextAlignment(.center)
            }
            .padding(.bottom, 28)

            // CTA
            Button(action: { onClose(selectedFeeling ?? "neutral", selectedPressure ?? "nunca") }) {
                Text("Continuar")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(Color.ink)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(selectedFeeling == nil || selectedPressure == nil)
            .opacity(selectedFeeling == nil || selectedPressure == nil ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.2), value: selectedFeeling == nil || selectedPressure == nil)

            Spacer(minLength: 20)
        }
        .padding(.horizontal, 24)
        // Sin reset: mantenemos los valores preseleccionados (cómoda / nunca).
        .presentationDetents([.large])
        .presentationDragIndicator(isMandatory ? .hidden : .visible)
        .interactiveDismissDisabled(isMandatory)
        // El viajero que inicia el cierre puede descartar con la X.
        .overlay(alignment: .topTrailing) {
            if !isMandatory {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.ink)
                        .frame(width: 32, height: 32)
                        .background(Color.canvas)
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                }
                .padding(.top, 16)
                .padding(.trailing, 20)
            }
        }
    }
}

// MARK: – PLACE PICKER SHEET

struct PlacePickerSheet: View {
    var destinationId: String? = nil
    let onSelect: (String, Double, Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var places: [APIPlace] = []
    @State private var filtered: [APIPlace] = []
    @State private var query = ""
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Search bar
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Color.inkMuted)
                    TextField("Filtrar lugares...", text: $query)
                        .autocorrectionDisabled()
                }
                .padding(12)
                .background(Color.groupedBg)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, Spacing.edge)
                .padding(.vertical, Spacing.md)

                if isLoading {
                    Spacer()
                    ProgressView()
                    Spacer()
                } else if filtered.isEmpty {
                    Spacer()
                    Text(query.isEmpty ? "Sin lugares para este destino" : "Sin resultados")
                        .font(BT.callout)
                        .foregroundStyle(Color.inkMuted)
                    Spacer()
                } else {
                    List(filtered) { place in
                        Button {
                            onSelect(place.name, place.lat, place.lng)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(Color.teal.opacity(0.10))
                                        .frame(width: 36, height: 36)
                                    Image(systemName: place.placeCategory?.icon ?? "mappin.fill")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(Color.teal)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.name)
                                        .font(BT.footnoteBold)
                                        .foregroundStyle(Color.ink)
                                    if let type = place.placeCategory?.name ?? place.placeType {
                                        Text(type)
                                            .font(BT.caption1)
                                            .foregroundStyle(Color.inkMuted)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color.border)
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowBackground(Color.surface)
                    }
                    .listStyle(.plain)
                }
            }
            .background(Color.canvas)
            .navigationTitle("Locaciones de la publicación")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancelar") { dismiss() }
                        .foregroundStyle(Color.inkMuted)
                }
            }
            .task { await load() }
            .onChange(of: query) { _, val in
                let q = val.trimmingCharacters(in: .whitespaces).lowercased()
                filtered = q.isEmpty ? places : places.filter { $0.name.lowercased().contains(q) }
            }
        }
    }

    private func load() async {
        guard let destId = destinationId else { isLoading = false; return }
        let fetched = (try? await APIClient.shared.fetchPlaces(destinationId: destId)) ?? []
        places = fetched
        filtered = fetched
        isLoading = false
    }
}

